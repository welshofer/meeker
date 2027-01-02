// Meeker v2.6.0 "Bring Your Own Sources" (BYOS) ingestion service.
// Securely ingests URLs, YouTube videos, PDFs, images, PowerPoint (.pptx), Word (.docx),
// lecture audio, text, and Markdown into completed Research Items + WhitePaperReports
// (ready for White Paper Upgrade, Google Slides, Google Sheets, Infographics, Podcasts,
// Video Overviews, Tutorial Studio, and Study Decks), or attaches additional sources to
// existing reports with ironclad SSRF, zip-bomb, & magic-byte guards.
// Self-check: TZ=UTC npx tsx src/services/source-ingestion.ts
import assert from "node:assert/strict";
import crypto from "node:crypto";
import dns from "node:dns";
import http from "node:http";
import https from "node:https";
import net from "node:net";
import { fileURLToPath } from "node:url";
import zlib from "node:zlib";
import { GoogleGenAI, ThinkingLevel } from "@google/genai";
import type {
  ActionItemRecord,
  GroundingSource,
  ProjectOriginKind,
  RequestedArtifactKind,
  TutorialCoachingMode,
  TutorialSubject,
  UserSourceAttachment,
  UserSourceKind,
  WhitePaperMetric,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { generateParallaxStoryForReport } from "./parallax-studio";
import type { generateWhitePaperVariantForReport } from "./whitepaper";
import { emitUserSyncEvent, subscribeToUserSyncEvents, type UserSyncEvent } from "./sync-events";
import { withRetry } from "../utils/resilience";
import {
  CLOUD_RUN_HTTP1_MAX_REQUEST_BYTES,
  LARGE_JSON_BODY_LIMIT_BYTES,
  base64EncodedLength,
  cleanJsonString,
  safeSeg,
} from "../utils/server-utils";

export const MAX_USER_SOURCE_BYTES = 18 * 1024 * 1024;
// 22 MiB raw audio encodes to ~29.33 MiB base64 (30,758,232 chars), fitting inside both
// MAX_INGEST_SOURCE_BASE64_CHARS, the 30 MiB large JSON parser, and Cloud Run's 32 MiB HTTP/1.1 ceiling.
export const MAX_AUDIO_SOURCE_BYTES = 22 * 1024 * 1024;
export const MAX_INGEST_SOURCE_BASE64_CHARS = base64EncodedLength(MAX_AUDIO_SOURCE_BYTES) + 128;
export const MAX_SOURCES_PER_REPORT = 25;

// Hardened OOXML ZIP parser security bounds
const MAX_ZIP_ENTRIES = 400;
const MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES = 8 * 1024 * 1024;
const MAX_ZIP_TOTAL_XML_BYTES = 24 * 1024 * 1024;
const MAX_DOCX_HEADER_XML_BYTES = 64 * 1024;
const ZIP_LOCAL_FILE_HEADER_SIG = 0x04034b50;
const ZIP_CENTRAL_DIR_HEADER_SIG = 0x02014b50;
const ZIP_EOCD_SIG = 0x06054b50;

const PPTX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.presentation";
const DOCX_MIME = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";

const SUPPORTED_AUDIO_MIMES = new Set([
  "audio/mp4",
  "audio/m4a",
  "audio/x-m4a",
  "audio/mpeg",
  "audio/mp3",
  "audio/wav",
  "audio/x-wav",
  "audio/wave",
  "audio/aac",
  "audio/x-aac",
  "audio/ogg",
  "audio/webm",
  "audio/flac",
]);

// Transient side-channel mapping extracted binary attachments to their verified raw bytes so
// ingestUserSourceToNewResearch / attachUserSourceToReport can persist original image/PDF blobs
// without mutating serialized JSON or requiring a second base64 decode pass.
const extractedBinaryBlobs = new WeakMap<
  UserSourceAttachment,
  { data: Buffer; mimeType: string; fileName: string }
>();

export function userSourceBlobAssetId(sourceId: string): string {
  return `usrc_${safeSeg(sourceId, "src")}`.slice(0, 64);
}

const MAX_WEB_RESPONSE_BYTES = 4 * 1024 * 1024;
const MAX_WEB_REDIRECT_HOPS = 4;
const WEB_FETCH_TIMEOUT_MS = 15_000;
const DNS_LOOKUP_TIMEOUT_MS = 5_000;
const YOUTUBE_OEMBED_TIMEOUT_MS = 5_000;
const MAX_WEB_TEXT_CHARS = 35_000;
const MAX_TEXT_SOURCE_CHARS = 80_000;
const MAX_STORED_EXCERPT_CHARS = 18_000;
const MAX_ATTACHED_SECTION_EXCERPT_CHARS = 14_000;
const MAX_URL_LENGTH = 2_048;

const SOURCE_FAST_MODEL = process.env.GEMINI_MODEL || "gemini-4-hydrogen";
const SOURCE_PRO_MODEL = process.env.GEMINI_WHITEPAPER_AUTHOR_MODEL || "gemini-4-neon";

export class SourceIngestionError extends Error {
  readonly statusCode: number;

  constructor(message: string, statusCode = 400) {
    super(message);
    this.name = "SourceIngestionError";
    this.statusCode = statusCode;
  }
}

export type SourceAutoLaunchArtifact = RequestedArtifactKind | "audio";

export interface IngestSourceInput {
  kind?: UserSourceKind;
  url?: string;
  fileName?: string;
  mimeType?: string;
  dataBase64?: string;
  text?: string;
  title?: string;
  instructions?: string;
  autoLaunchArtifact?: SourceAutoLaunchArtifact;
  visualThemeId?: string;
  tutorialLearnerName?: string;
  tutorialSubject?: TutorialSubject;
  tutorialCoachingMode?: TutorialCoachingMode;
}

function createGenAIClient(): GoogleGenAI {
  const useVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false";
  if (useVertex) {
    const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
    const location = process.env.GOOGLE_CLOUD_LOCATION || "global";
    return new GoogleGenAI({ vertexai: true, project, location, httpOptions: { timeout: 90_000 } });
  }
  return new GoogleGenAI({ apiKey: process.env.GEMINI_API_KEY, httpOptions: { timeout: 90_000 } });
}

function countWords(text: string): number {
  const trimmed = (text || "").trim();
  return trimmed ? trimmed.split(/\s+/).length : 0;
}

function cleanSingleLine(raw: string | undefined | null, maxLen: number): string {
  return String(raw || "")
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, maxLen);
}

function sanitizeFileName(raw?: string): string | undefined {
  if (!raw || typeof raw !== "string") return undefined;
  const base = raw.split(/[\\/]/).pop() || "";
  const cleaned = base
    .replace(/[\u0000-\u001F\u007F<>:"|?*]/g, "")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 160);
  return cleaned || undefined;
}

function truncateCleanly(text: string, maxChars: number): string {
  const trimmed = (text || "").trim();
  if (trimmed.length <= maxChars) return trimmed;
  const slice = trimmed.slice(0, Math.max(0, maxChars - 1)).trimEnd();
  return `${slice}…`;
}

function consumeMarkdownFenceState(
  trimmedLine: string,
  fence: { char: string; len: number } | null,
): { char: string; len: number } | null {
  const match = trimmedLine.match(/^(`{3,}|~{3,})/);
  if (!match) return fence;
  const ch = match[1][0];
  const len = match[1].length;
  if (!fence) {
    // CommonMark §4.5: backtick fence info strings cannot contain backticks (prevents ```foo``` inline spans opening a fence).
    if (ch === "`" && trimmedLine.slice(len).includes("`")) return null;
    return { char: ch, len };
  }
  if (fence.char === ch && len >= fence.len && trimmedLine.slice(len).trim() === "") {
    return null;
  }
  return fence;
}

function demoteMarkdownHeadings(markdown: string): string {
  // Demote # and ## headings inside embedded source bodies (outside fenced code blocks)
  // so top-level report sections stay unambiguous without corrupting fenced code samples.
  const lines = (markdown || "").replace(/\r\n?/g, "\n").split("\n");
  let fence: { char: string; len: number } | null = null;
  return lines
    .map(line => {
      const trimmed = line.trim();
      const nextFence = consumeMarkdownFenceState(trimmed, fence);
      if (nextFence !== fence) {
        fence = nextFence;
        return line;
      }
      if (fence) return line;
      return line.replace(/^(#{1,2})(\s+)/, (_m, hashes: string, sp: string) => {
        const nextLevel = Math.min(4, hashes.length + 2);
        return `${"#".repeat(nextLevel)}${sp}`;
      });
    })
    .join("\n");
}

function formatSourceKindLabel(kind: UserSourceKind): string {
  switch (kind) {
    case "url":
      return "Web Article";
    case "youtube":
      return "YouTube Video";
    case "pdf":
      return "PDF Document";
    case "image":
      return "Image / Document Scan";
    case "pptx":
      return "PowerPoint Deck";
    case "docx":
      return "Word Document";
    case "audio":
      return "Lecture Audio";
    case "markdown":
      return "Markdown Note";
    case "text":
      return "Text Note";
  }
}

export function sourceReportIdForItem(actionItemId: string): string {
  return `wp_src_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

// ---- 1. Ironclad SSRF Protection -------------------------------------------

function parseIpv4Octets(ip: string): [number, number, number, number] | null {
  const parts = ip.split(".");
  if (parts.length !== 4) return null;
  const nums: number[] = [];
  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part)) return null;
    if (part.length > 1 && part.startsWith("0")) return null;
    const n = Number(part);
    if (!Number.isInteger(n) || n < 0 || n > 255) return null;
    nums.push(n);
  }
  return [nums[0], nums[1], nums[2], nums[3]];
}

function isPrivateOrReservedIpv4Octets(octets: [number, number, number, number]): boolean {
  const [a, b] = octets;
  if (a === 0) return true; // 0.0.0.0/8 ("this network")
  if (a === 10) return true; // 10.0.0.0/8 (RFC1918 private)
  if (a === 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10 (CGNAT RFC6598)
  if (a === 127) return true; // 127.0.0.0/8 (loopback)
  if (a === 169 && b === 254) return true; // 169.254.0.0/16 (link-local & cloud metadata)
  if (a === 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 (RFC1918 private)
  if (a === 192 && b === 168) return true; // 192.168.0.0/16 (RFC1918 private)
  if (a >= 224) return true; // 224.0.0.0/4 (multicast) & 240.0.0.0/4 (reserved/broadcast)
  return false;
}

function parseIpv6Groups(raw: string): number[] | null {
  let addr = raw.toLowerCase();
  const lastColon = addr.lastIndexOf(":");
  let ipv4Groups: [number, number] | null = null;

  if (lastColon !== -1 && addr.slice(lastColon + 1).includes(".")) {
    const octets = parseIpv4Octets(addr.slice(lastColon + 1));
    if (!octets) return null;
    ipv4Groups = [(octets[0] << 8) | octets[1], (octets[2] << 8) | octets[3]];
    addr = addr.slice(0, lastColon);
    // Preserve trailing "::" when embedded IPv4 directly follows "::" (e.g. "::127.0.0.1" or "64:ff9b::169.254.169.254")
    if (addr.endsWith(":")) addr += ":";
  }

  const targetGroups = ipv4Groups ? 6 : 8;
  const doubleColonParts = addr.split("::");
  if (doubleColonParts.length > 2) return null;

  const parseSide = (side: string): number[] | null => {
    if (!side) return [];
    const tokens = side.split(":");
    const out: number[] = [];
    for (const tok of tokens) {
      if (!/^[0-9a-f]{1,4}$/.test(tok)) return null;
      out.push(parseInt(tok, 16));
    }
    return out;
  };

  let groups: number[];
  if (doubleColonParts.length === 2) {
    const left = parseSide(doubleColonParts[0]);
    const right = parseSide(doubleColonParts[1]);
    if (!left || !right) return null;
    const missing = targetGroups - (left.length + right.length);
    if (missing < 1) return null;
    groups = [...left, ...new Array<number>(missing).fill(0), ...right];
  } else {
    const all = parseSide(doubleColonParts[0]);
    if (!all || all.length !== targetGroups) return null;
    groups = all;
  }

  if (ipv4Groups) {
    groups.push(ipv4Groups[0], ipv4Groups[1]);
  }
  return groups.length === 8 ? groups : null;
}

export function isPrivateOrReservedIp(ip: string): boolean {
  let clean = String(ip || "").trim().toLowerCase();
  if (clean.startsWith("[") && clean.endsWith("]")) {
    clean = clean.slice(1, -1);
  }
  // Strip IPv6 zone identifier (e.g. fe80::1%en0)
  const pctIdx = clean.indexOf("%");
  if (pctIdx !== -1) {
    clean = clean.slice(0, pctIdx);
  }
  if (!clean) return true;

  const ipVersion = net.isIP(clean);
  if (ipVersion === 4) {
    const octets = parseIpv4Octets(clean);
    return octets ? isPrivateOrReservedIpv4Octets(octets) : true;
  }
  if (ipVersion === 6) {
    const groups = parseIpv6Groups(clean);
    if (!groups) return true;

    // :: (unspecified)
    if (groups.every(g => g === 0)) return true;
    // ::1 (loopback)
    if (groups.slice(0, 7).every(g => g === 0) && groups[7] === 1) return true;

    // IPv4-mapped IPv6 ::ffff:0:0/96 -> enforce IPv4 rules!
    if (
      groups[0] === 0
      && groups[1] === 0
      && groups[2] === 0
      && groups[3] === 0
      && groups[4] === 0
      && groups[5] === 0xffff
    ) {
      return isPrivateOrReservedIpv4Octets([
        (groups[6] >> 8) & 0xff,
        groups[6] & 0xff,
        (groups[7] >> 8) & 0xff,
        groups[7] & 0xff,
      ]);
    }

    // IPv4-translated ::ffff:0:0:0/96 -> enforce IPv4 rules
    if (
      groups[0] === 0
      && groups[1] === 0
      && groups[2] === 0
      && groups[3] === 0
      && groups[4] === 0xffff
      && groups[5] === 0
    ) {
      return isPrivateOrReservedIpv4Octets([
        (groups[6] >> 8) & 0xff,
        groups[6] & 0xff,
        (groups[7] >> 8) & 0xff,
        groups[7] & 0xff,
      ]);
    }

    // Deprecated IPv4-compatible ::/96
    if (
      groups[0] === 0
      && groups[1] === 0
      && groups[2] === 0
      && groups[3] === 0
      && groups[4] === 0
      && groups[5] === 0
    ) {
      return true;
    }

    // NAT64 64:ff9b::/96 & 64:ff9b:1::/48
    if (groups[0] === 0x0064 && groups[1] === 0xff9b) {
      if (groups[2] === 0 && groups[3] === 0 && groups[4] === 0 && groups[5] === 0) {
        return isPrivateOrReservedIpv4Octets([
          (groups[6] >> 8) & 0xff,
          groups[6] & 0xff,
          (groups[7] >> 8) & 0xff,
          groups[7] & 0xff,
        ]);
      }
      if (groups[2] === 1) return true;
    }

    // 6to4 2002::/16 -> check embedded IPv4
    if (groups[0] === 0x2002) {
      return isPrivateOrReservedIpv4Octets([
        (groups[1] >> 8) & 0xff,
        groups[1] & 0xff,
        (groups[2] >> 8) & 0xff,
        groups[2] & 0xff,
      ]);
    }

    // Unique Local Addresses fc00::/7
    if ((groups[0] & 0xfe00) === 0xfc00) return true;
    // Link-local fe80::/10
    if ((groups[0] & 0xffc0) === 0xfe80) return true;
    // Deprecated site-local fec0::/10
    if ((groups[0] & 0xffc0) === 0xfec0) return true;
    // Multicast ff00::/8
    if ((groups[0] & 0xff00) === 0xff00) return true;
    // Discard-only 100::/64
    if (groups[0] === 0x0100 && groups[1] === 0 && groups[2] === 0 && groups[3] === 0) return true;
    // Documentation 2001:db8::/32
    if (groups[0] === 0x2001 && groups[1] === 0x0db8) return true;

    return false;
  }

  // Fail closed on unparseable / malformed IP strings
  return true;
}

const BLOCKED_EXACT_HOSTS = new Set([
  "localhost",
  "localhost.localdomain",
  "ip6-localhost",
  "ip6-loopback",
  "metadata",
  "metadata.google.internal",
  "metadata.goog",
]);

const BLOCKED_HOST_SUFFIXES = [
  ".internal",
  ".local",
  ".localhost",
  ".localdomain",
  ".home.arpa",
  ".metadata.google.internal",
];

export interface ValidatedExternalAddress {
  address: string;
  family: 4 | 6;
}

export type ExternalDnsLookupFn = (hostname: string) => Promise<dns.LookupAddress[]>;

export interface ValidatedExternalUrlResult {
  url: URL;
  addresses: ValidatedExternalAddress[];
}

export type PinnedLookupCallback = (
  hostname: string,
  options:
    | dns.LookupOneOptions
    | dns.LookupAllOptions
    | number
    | ((err: NodeJS.ErrnoException | null, address?: string | dns.LookupAddress[], family?: number) => void),
  callback?: (err: NodeJS.ErrnoException | null, address?: string | dns.LookupAddress[], family?: number) => void,
) => void;

export interface PinnedHttpResponse {
  statusCode: number;
  headers: http.IncomingHttpHeaders;
  body: AsyncIterable<Buffer | Uint8Array | string> | Buffer;
  destroy?: () => void;
}

export type PinnedRequestFn = (
  url: URL,
  addresses: ValidatedExternalAddress[],
  init: {
    headers: Record<string, string>;
    signal: AbortSignal;
    lookup: PinnedLookupCallback;
  },
) => Promise<PinnedHttpResponse>;

async function lookupHostAddressesWithTimeout(
  hostname: string,
  timeoutMs = DNS_LOOKUP_TIMEOUT_MS,
  dnsLookup?: ExternalDnsLookupFn,
): Promise<dns.LookupAddress[]> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const lookupPromise = dnsLookup
      ? Promise.resolve().then(() => dnsLookup(hostname))
      : dns.promises.lookup(hostname, { all: true, verbatim: true });
    lookupPromise.catch(() => {});
    const timeoutPromise = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => reject(new SourceIngestionError("DNS lookup timed out", 502)), timeoutMs);
    });
    return await Promise.race([lookupPromise, timeoutPromise]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

export async function validateSafeExternalUrlWithAddresses(
  rawUrl: string,
  opts?: { skipDnsLookup?: boolean; dnsLookup?: ExternalDnsLookupFn },
): Promise<ValidatedExternalUrlResult> {
  if (typeof rawUrl !== "string") {
    throw new SourceIngestionError("URL must be a string", 400);
  }
  // Reject non-standard control characters anywhere in the raw URL
  if (/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/.test(rawUrl)) {
    throw new SourceIngestionError("URL contains disallowed control characters", 400);
  }
  const trimmed = rawUrl.trim();
  if (!trimmed || trimmed.length > MAX_URL_LENGTH) {
    throw new SourceIngestionError("URL is empty or exceeds maximum allowed length", 400);
  }
  if (/[\u0000-\u001F\u007F]/.test(trimmed)) {
    throw new SourceIngestionError("URL contains disallowed control characters", 400);
  }

  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    throw new SourceIngestionError("Invalid URL format", 400);
  }

  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new SourceIngestionError(`Unsupported URL protocol: ${parsed.protocol}`, 400);
  }

  // Reject embedded credentials (including empty userinfo like http://@host/)
  if (parsed.username || parsed.password || /^https?:\/\/[^/?#]*@/i.test(trimmed)) {
    throw new SourceIngestionError("URLs with embedded credentials are not allowed", 400);
  }

  if (parsed.port === "0") {
    throw new SourceIngestionError("Invalid URL port", 400);
  }

  const rawHost = parsed.hostname.toLowerCase();
  const host = rawHost.replace(/\.+$/, "");
  if (!host) {
    throw new SourceIngestionError("URL hostname is empty", 400);
  }

  const unbracketed = host.startsWith("[") && host.endsWith("]") ? host.slice(1, -1) : host;
  if (
    BLOCKED_EXACT_HOSTS.has(unbracketed)
    || BLOCKED_HOST_SUFFIXES.some(suffix => unbracketed.endsWith(suffix))
  ) {
    throw new SourceIngestionError(`Blocked internal or restricted hostname: ${host}`, 400);
  }

  const literalFamily = net.isIP(unbracketed);
  if (literalFamily !== 0) {
    if (isPrivateOrReservedIp(unbracketed)) {
      throw new SourceIngestionError(`Blocked private or reserved IP address: ${unbracketed}`, 400);
    }
    return {
      url: parsed,
      addresses: [{ address: unbracketed, family: literalFamily === 6 ? 6 : 4 }],
    };
  }

  // Reject single-label non-FQDN hostnames (e.g. http://redis/, http://intranet/)
  if (!unbracketed.includes(".")) {
    throw new SourceIngestionError(`Blocked non-public hostname: ${host}`, 400);
  }

  if (opts?.skipDnsLookup) {
    return { url: parsed, addresses: [] };
  }

  let records: dns.LookupAddress[];
  try {
    records = await lookupHostAddressesWithTimeout(unbracketed, DNS_LOOKUP_TIMEOUT_MS, opts?.dnsLookup);
  } catch (err) {
    if (err instanceof SourceIngestionError) throw err;
    throw new SourceIngestionError(`Could not resolve hostname: ${host}`, 400);
  }
  if (!records || records.length === 0) {
    throw new SourceIngestionError(`Hostname resolved to no IP addresses: ${host}`, 400);
  }

  const addresses: ValidatedExternalAddress[] = [];
  const seen = new Set<string>();
  for (const rec of records) {
    const addr = String(rec?.address || "").trim();
    const detectedFamily = net.isIP(addr);
    if ((detectedFamily !== 4 && detectedFamily !== 6) || isPrivateOrReservedIp(addr)) {
      throw new SourceIngestionError(`Blocked private or reserved destination for ${host}`, 400);
    }
    const key = `${detectedFamily}:${addr}`;
    if (!seen.has(key)) {
      seen.add(key);
      addresses.push({ address: addr, family: detectedFamily });
    }
  }
  if (addresses.length === 0) {
    throw new SourceIngestionError(`Hostname resolved to no valid public IP addresses: ${host}`, 400);
  }

  return { url: parsed, addresses };
}

export async function validateSafeExternalUrl(
  rawUrl: string,
  opts?: { skipDnsLookup?: boolean; dnsLookup?: ExternalDnsLookupFn },
): Promise<URL> {
  const { url } = await validateSafeExternalUrlWithAddresses(rawUrl, opts);
  return url;
}

export function createPinnedDnsLookup(
  expectedHost: string,
  pinnedAddresses: ReadonlyArray<ValidatedExternalAddress>,
): PinnedLookupCallback {
  const normalizedExpected = expectedHost.toLowerCase().replace(/\.+$/, "").replace(/^\[|\]$/g, "");
  // Fail closed: re-verify every pinned IP so this lookup can never emit a private/reserved address.
  const safeList: ValidatedExternalAddress[] = [];
  for (const entry of pinnedAddresses) {
    const addr = String(entry?.address || "").trim();
    const family = net.isIP(addr);
    if ((family === 4 || family === 6) && !isPrivateOrReservedIp(addr)) {
      safeList.push({ address: addr, family });
    }
  }

  return (hostname, optionsOrCb, maybeCb) => {
    const cb = typeof optionsOrCb === "function" ? optionsOrCb : maybeCb;
    const opts = typeof optionsOrCb === "function"
      ? {}
      : typeof optionsOrCb === "number"
        ? { family: optionsOrCb }
        : (optionsOrCb || {});
    if (typeof cb !== "function") return;

    const normalizedReq = String(hostname || "").toLowerCase().replace(/\.+$/, "").replace(/^\[|\]$/g, "");
    if (normalizedReq !== normalizedExpected) {
      const err = new SourceIngestionError(
        `Pinned DNS hostname mismatch: expected ${normalizedExpected}, got ${normalizedReq}`,
        400,
      ) as NodeJS.ErrnoException;
      process.nextTick(() => cb(err));
      return;
    }

    const requestedFamily = opts.family === 4 || opts.family === 6 ? opts.family : undefined;
    const matching = requestedFamily
      ? safeList.filter(a => a.family === requestedFamily)
      : safeList;

    if (matching.length === 0) {
      const err = new SourceIngestionError(
        `No validated public IP addresses available for ${normalizedExpected}`,
        400,
      ) as NodeJS.ErrnoException;
      process.nextTick(() => cb(err));
      return;
    }

    if ((opts as dns.LookupAllOptions).all) {
      process.nextTick(() => cb(null, matching.map(a => ({ address: a.address, family: a.family }))));
      return;
    }

    const primary = matching[0];
    process.nextTick(() => cb(null, primary.address, primary.family));
  };
}

const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);

function readSingleHeader(headers: http.IncomingHttpHeaders, name: string): string | undefined {
  const raw = headers[name.toLowerCase()];
  if (Array.isArray(raw)) return raw[0];
  return typeof raw === "string" ? raw : undefined;
}

function waitForDecoderDrain(
  decoder: zlib.Gunzip | zlib.Inflate | zlib.BrotliDecompress,
  signal: AbortSignal,
): Promise<void> {
  if (decoder.destroyed || decoder.writableEnded || signal.aborted) {
    return Promise.resolve();
  }
  return new Promise<void>(resolve => {
    const settle = () => {
      decoder.off("drain", settle);
      decoder.off("close", settle);
      decoder.off("error", settle);
      signal.removeEventListener("abort", settle);
      resolve();
    };
    decoder.once("drain", settle);
    decoder.once("close", settle);
    decoder.once("error", settle);
    signal.addEventListener("abort", settle, { once: true });
  });
}

async function readPinnedResponseBodyWithLimit(
  res: PinnedHttpResponse,
  maxBytes: number,
  signal: AbortSignal,
  timeoutMs: number,
): Promise<Buffer> {
  const limitMb = Math.max(1, Math.round(maxBytes / (1024 * 1024)));
  const limitErr = () => new SourceIngestionError(`Remote response exceeds ${limitMb} MB limit`, 413);
  const abortErr = () => {
    const reason = signal.reason;
    if (reason instanceof SourceIngestionError) return reason;
    return new SourceIngestionError(`Timed out fetching URL after ${Math.round(timeoutMs / 1000)}s`, 502);
  };

  const declaredLen = readSingleHeader(res.headers, "content-length");
  if (declaredLen) {
    const parsedLen = Number(declaredLen);
    if (Number.isFinite(parsedLen) && parsedLen > maxBytes) {
      res.destroy?.();
      throw limitErr();
    }
  }

  const encoding = (readSingleHeader(res.headers, "content-encoding") || "")
    .split(",")[0]
    .trim()
    .toLowerCase();

  if (Buffer.isBuffer(res.body)) {
    if (res.body.byteLength > maxBytes) throw limitErr();
    if (!encoding || encoding === "identity") return res.body;
    const rawStream = (async function* () {
      yield res.body as Buffer;
    })();
    return readPinnedResponseBodyWithLimit(
      { ...res, body: rawStream },
      maxBytes,
      signal,
      timeoutMs,
    );
  }

  let decompressor: zlib.Gunzip | zlib.Inflate | zlib.BrotliDecompress | null = null;
  if (encoding === "gzip" || encoding === "x-gzip") {
    decompressor = zlib.createGunzip();
  } else if (encoding === "deflate") {
    decompressor = zlib.createInflate();
  } else if (encoding === "br") {
    decompressor = zlib.createBrotliDecompress();
  }

  const onAbort = () => {
    res.destroy?.();
    if (decompressor && !decompressor.destroyed) {
      decompressor.destroy(abortErr());
    }
  };
  if (signal.aborted) {
    onAbort();
    throw abortErr();
  }
  signal.addEventListener("abort", onAbort, { once: true });

  try {
    if (!decompressor) {
      const chunks: Buffer[] = [];
      let total = 0;
      for await (const chunk of res.body) {
        if (signal.aborted) break;
        const buf = Buffer.isBuffer(chunk)
          ? chunk
          : typeof chunk === "string"
            ? Buffer.from(chunk, "utf8")
            : Buffer.from(chunk.buffer, chunk.byteOffset, chunk.byteLength);
        if (buf.byteLength === 0) continue;
        total += buf.byteLength;
        if (total > maxBytes) {
          res.destroy?.();
          throw limitErr();
        }
        chunks.push(buf);
      }
      if (signal.aborted) throw abortErr();
      return Buffer.concat(chunks, total);
    }

    // Stream through decompressor while enforcing maxBytes on BOTH compressed and decoded bytes
    // so compressed zip-bombs cannot exceed memory bounds.
    const decoder = decompressor;
    const decodedChunks: Buffer[] = [];
    let decodedTotal = 0;
    let rawTotal = 0;

    const decodePromise = new Promise<Buffer>((resolve, reject) => {
      let settled = false;
      const fail = (err: Error) => {
        if (settled) return;
        settled = true;
        res.destroy?.();
        reject(
          err instanceof SourceIngestionError
            ? err
            : new SourceIngestionError(`Failed to decode response: ${err.message}`, 502),
        );
      };
      decoder.on("data", (outChunk: Buffer) => {
        decodedTotal += outChunk.byteLength;
        if (decodedTotal > maxBytes) {
          res.destroy?.();
          decoder.destroy(limitErr());
          return;
        }
        decodedChunks.push(outChunk);
      });
      decoder.once("error", fail);
      decoder.once("end", () => {
        if (settled) return;
        settled = true;
        resolve(Buffer.concat(decodedChunks, decodedTotal));
      });
      decoder.once("close", () => {
        if (settled) return;
        settled = true;
        res.destroy?.();
        reject(
          signal.aborted
            ? abortErr()
            : new SourceIngestionError("Response decompression stream closed unexpectedly", 502),
        );
      });
    });
    // Attach a rejection handler before the write loop so early decoder teardown
    // during backpressure never triggers an unhandledRejection before await decodePromise.
    decodePromise.catch(() => {});

    try {
      for await (const chunk of res.body) {
        if (decoder.destroyed || signal.aborted) break;
        const buf = Buffer.isBuffer(chunk)
          ? chunk
          : typeof chunk === "string"
            ? Buffer.from(chunk, "utf8")
            : Buffer.from(chunk.buffer, chunk.byteOffset, chunk.byteLength);
        if (buf.byteLength === 0) continue;
        rawTotal += buf.byteLength;
        if (rawTotal > maxBytes) {
          res.destroy?.();
          decoder.destroy(limitErr());
          break;
        }
        if (decoder.destroyed || signal.aborted) break;
        if (!decoder.write(buf)) {
          await waitForDecoderDrain(decoder, signal);
          if (decoder.destroyed || signal.aborted) break;
        }
      }
      if (!decoder.destroyed && !signal.aborted) decoder.end();
    } catch (err) {
      res.destroy?.();
      if (!decoder.destroyed) decoder.destroy(err instanceof Error ? err : new Error(String(err)));
    }

    return await decodePromise;
  } catch (err: any) {
    if (err instanceof SourceIngestionError) throw err;
    if (signal.aborted) throw abortErr();
    throw new SourceIngestionError(`Failed reading response body: ${err?.message || String(err)}`, 502);
  } finally {
    signal.removeEventListener("abort", onAbort);
  }
}

function performPinnedHttpRequest(
  url: URL,
  _addresses: ValidatedExternalAddress[],
  init: {
    headers: Record<string, string>;
    signal: AbortSignal;
    lookup: PinnedLookupCallback;
  },
): Promise<PinnedHttpResponse> {
  return new Promise<PinnedHttpResponse>((resolve, reject) => {
    const isHttps = url.protocol === "https:";
    const transport = isHttps ? https : http;
    const unbracketedHost = url.hostname.startsWith("[") && url.hostname.endsWith("]")
      ? url.hostname.slice(1, -1)
      : url.hostname;
    const port = url.port ? Number(url.port) : (isHttps ? 443 : 80);
    const pathAndQuery = `${url.pathname || "/"}${url.search || ""}`;

    const reqOptions: https.RequestOptions = {
      protocol: url.protocol,
      hostname: unbracketedHost,
      port,
      path: pathAndQuery,
      method: "GET",
      headers: {
        Host: url.host,
        ...init.headers,
      },
      // Disable global connection pooling so every hop strictly uses this request's pinned lookup.
      agent: false,
      signal: init.signal,
      lookup: init.lookup as unknown as net.LookupFunction,
      // Preserve TLS SNI + certificate hostname verification for domain names (omit for IP literals per RFC 6066).
      ...(isHttps && net.isIP(unbracketedHost) === 0 ? { servername: unbracketedHost } : {}),
    };

    const req = transport.request(reqOptions, res => {
      resolve({
        statusCode: res.statusCode ?? 0,
        headers: res.headers,
        body: res,
        destroy: () => {
          try { res.destroy(); } catch {}
          try { req.destroy(); } catch {}
        },
      });
    });

    req.once("error", err => {
      reject(err);
    });
    req.end();
  });
}

export async function fetchSafeExternalUrl(
  rawUrl: string,
  opts?: {
    timeoutMs?: number;
    maxBytes?: number;
    maxRedirects?: number;
    dnsLookup?: ExternalDnsLookupFn;
    requestFn?: PinnedRequestFn;
  },
): Promise<{ finalUrl: string; contentType: string; body: Buffer }> {
  const timeoutMs = Math.max(1_000, opts?.timeoutMs ?? WEB_FETCH_TIMEOUT_MS);
  const maxBytes = Math.max(1_024, opts?.maxBytes ?? MAX_WEB_RESPONSE_BYTES);
  const maxRedirects = Math.max(0, opts?.maxRedirects ?? MAX_WEB_REDIRECT_HOPS);
  const requestImpl = opts?.requestFn ?? performPinnedHttpRequest;

  const controller = new AbortController();
  const timer = setTimeout(() => {
    controller.abort(new SourceIngestionError(`Timed out fetching URL after ${Math.round(timeoutMs / 1000)}s`, 502));
  }, timeoutMs);

  let currentUrl = rawUrl;
  try {
    for (let hop = 0; hop <= maxRedirects; hop++) {
      const { url: safeUrl, addresses } = await validateSafeExternalUrlWithAddresses(currentUrl, {
        dnsLookup: opts?.dnsLookup,
      });
      const pinnedLookup = createPinnedDnsLookup(safeUrl.hostname, addresses);
      let res: PinnedHttpResponse;
      try {
        res = await requestImpl(safeUrl, addresses, {
          signal: controller.signal,
          lookup: pinnedLookup,
          headers: {
            "User-Agent": "MeekerResearchBot/2.6 (+https://meeker.app)",
            Accept: "text/html,application/xhtml+xml,text/plain,text/markdown,application/pdf;q=0.9,*/*;q=0.5",
            "Accept-Language": "en-US,en;q=0.9",
            "Accept-Encoding": "gzip, deflate",
          },
        });
      } catch (err: any) {
        if (err instanceof SourceIngestionError) throw err;
        if (controller.signal.aborted) {
          const reason = controller.signal.reason;
          if (reason instanceof SourceIngestionError) throw reason;
          throw new SourceIngestionError(`Timed out fetching URL after ${Math.round(timeoutMs / 1000)}s`, 502);
        }
        throw new SourceIngestionError(`Failed to fetch URL: ${err?.message || String(err)}`, 502);
      }

      if (REDIRECT_STATUSES.has(res.statusCode)) {
        res.destroy?.();
        const location = readSingleHeader(res.headers, "location");
        if (!location) {
          throw new SourceIngestionError(`Upstream redirect (${res.statusCode}) missing Location header`, 502);
        }
        if (hop >= maxRedirects) {
          throw new SourceIngestionError(`Too many redirects (max ${maxRedirects})`, 400);
        }
        try {
          currentUrl = new URL(location, safeUrl).toString();
        } catch {
          throw new SourceIngestionError("Invalid redirect Location URL", 400);
        }
        continue;
      }

      if (res.statusCode < 200 || res.statusCode >= 300) {
        res.destroy?.();
        throw new SourceIngestionError(`Remote server returned HTTP ${res.statusCode}`, 502);
      }

      const contentType = (readSingleHeader(res.headers, "content-type") || "text/html")
        .split(";")[0]
        .trim()
        .toLowerCase();
      const body = await readPinnedResponseBodyWithLimit(res, maxBytes, controller.signal, timeoutMs);
      return { finalUrl: safeUrl.toString(), contentType, body };
    }

    throw new SourceIngestionError(`Too many redirects (max ${maxRedirects})`, 400);
  } finally {
    clearTimeout(timer);
  }
}

// ---- 2. YouTube Detection & Canonicalization -------------------------------

const YOUTUBE_VIDEO_ID_RE = /^[A-Za-z0-9_-]{11}$/;
const YOUTUBE_HOSTS = new Set([
  "youtube.com",
  "www.youtube.com",
  "m.youtube.com",
  "music.youtube.com",
  "youtube-nocookie.com",
  "www.youtube-nocookie.com",
]);
const YOUTU_BE_HOSTS = new Set(["youtu.be", "www.youtu.be"]);

export function detectYouTubeVideoId(rawUrl: string): string | null {
  if (typeof rawUrl !== "string") return null;
  const trimmed = rawUrl.trim();
  if (!trimmed) return null;

  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return null;
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;

  const host = parsed.hostname.toLowerCase().replace(/\.+$/, "");
  const segments = parsed.pathname.split("/").filter(Boolean);

  if (YOUTU_BE_HOSTS.has(host)) {
    const candidate = segments[0] || "";
    return YOUTUBE_VIDEO_ID_RE.test(candidate) ? candidate : null;
  }

  if (YOUTUBE_HOSTS.has(host)) {
    const vParam = parsed.searchParams.get("v") || "";
    if (YOUTUBE_VIDEO_ID_RE.test(vParam)) return vParam;

    if (segments.length >= 2) {
      const prefix = segments[0].toLowerCase();
      const candidate = segments[1];
      if (
        (prefix === "shorts" || prefix === "live" || prefix === "embed" || prefix === "v")
        && YOUTUBE_VIDEO_ID_RE.test(candidate)
      ) {
        return candidate;
      }
    }
  }

  return null;
}

export function canonicalYouTubeUrl(videoId: string): string {
  return `https://www.youtube.com/watch?v=${videoId}`;
}

async function fetchYouTubeOEmbed(canonicalUrl: string): Promise<{ title?: string; authorName?: string } | null> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), YOUTUBE_OEMBED_TIMEOUT_MS);
  try {
    const endpoint = `https://www.youtube.com/oembed?url=${encodeURIComponent(canonicalUrl)}&format=json`;
    const res = await fetch(endpoint, {
      method: "GET",
      signal: controller.signal,
      headers: { Accept: "application/json" },
    });
    if (!res.ok) return null;
    const data = (await res.json()) as { title?: unknown; author_name?: unknown };
    const title = typeof data?.title === "string" ? cleanSingleLine(data.title, 180) : undefined;
    const authorName = typeof data?.author_name === "string" ? cleanSingleLine(data.author_name, 100) : undefined;
    return { title: title || undefined, authorName: authorName || undefined };
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

// ---- 3. HTML Stripping & Entity Decoding -----------------------------------

const NAMED_HTML_ENTITIES: Readonly<Record<string, string>> = Object.freeze({
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: " ",
  mdash: "—",
  ndash: "–",
  hellip: "…",
  lsquo: "‘",
  rsquo: "’",
  ldquo: "“",
  rdquo: "”",
  copy: "©",
  reg: "®",
  trade: "™",
  bull: "•",
  middot: "·",
  times: "×",
  divide: "÷",
  euro: "€",
  pound: "£",
  yen: "¥",
  cent: "¢",
  laquo: "«",
  raquo: "»",
});

function decodeHtmlEntities(raw: string): string {
  if (!raw || !raw.includes("&")) return raw || "";
  // Single-pass decode prevents double-unescaping sequences like &amp;lt;
  return raw.replace(/&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);/g, (match, body: string) => {
    if (body.startsWith("#x") || body.startsWith("#X")) {
      const code = parseInt(body.slice(2), 16);
      if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
        return code === 160 ? " " : String.fromCodePoint(code);
      }
      return match;
    }
    if (body.startsWith("#")) {
      const code = parseInt(body.slice(1), 10);
      if (Number.isInteger(code) && code >= 0 && code <= 0x10ffff) {
        return code === 160 ? " " : String.fromCodePoint(code);
      }
      return match;
    }
    const mapped = NAMED_HTML_ENTITIES[body.toLowerCase()];
    return mapped !== undefined ? mapped : match;
  });
}

function extractMetaContent(html: string, attrName: "name" | "property", attrValue: string): string {
  const escaped = attrValue.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const metaTagRe = /<meta\b[^>]*>/gi;
  const keyRe = new RegExp(`\\b${attrName}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, "i");
  const contentRe = /\bcontent\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i;

  let m: RegExpExecArray | null;
  while ((m = metaTagRe.exec(html)) !== null) {
    const tag = m[0];
    const km = tag.match(keyRe);
    const matchedVal = (km?.[1] ?? km?.[2] ?? km?.[3] ?? "").trim().toLowerCase();
    if (matchedVal !== attrValue.toLowerCase() && !new RegExp(`^${escaped}$`, "i").test(matchedVal)) {
      continue;
    }
    const cm = tag.match(contentRe);
    const val = cm?.[1] ?? cm?.[2] ?? cm?.[3] ?? "";
    const decoded = cleanSingleLine(decodeHtmlEntities(val), 500);
    if (decoded) return decoded;
  }
  return "";
}

export function stripHtmlToReadableText(html: string): {
  title: string;
  description: string;
  text: string;
} {
  const source = String(html || "");
  if (!source.trim()) {
    return { title: "", description: "", text: "" };
  }

  const ogTitle = extractMetaContent(source, "property", "og:title")
    || extractMetaContent(source, "name", "twitter:title");
  const titleTagMatch = source.match(/<title\b[^>]*>([\s\S]*?)<\/title>/i);
  const titleTag = cleanSingleLine(decodeHtmlEntities(titleTagMatch?.[1] || ""), 200);
  const title = ogTitle || titleTag;

  const description = extractMetaContent(source, "name", "description")
    || extractMetaContent(source, "property", "og:description")
    || extractMetaContent(source, "name", "twitter:description");

  let body = source
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<head\b[^>]*>[\s\S]*?<\/head>/gi, " ")
    .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, " ")
    .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, " ")
    .replace(/<noscript\b[^>]*>[\s\S]*?<\/noscript>/gi, " ")
    .replace(/<svg\b[^>]*>[\s\S]*?<\/svg>/gi, " ")
    .replace(/<nav\b[^>]*>[\s\S]*?<\/nav>/gi, " ")
    .replace(/<footer\b[^>]*>[\s\S]*?<\/footer>/gi, " ")
    .replace(/<aside\b[^>]*>[\s\S]*?<\/aside>/gi, " ")
    .replace(/<template\b[^>]*>[\s\S]*?<\/template>/gi, " ")
    .replace(/<iframe\b[^>]*>[\s\S]*?<\/iframe>/gi, " ");

  // Insert clean structural line breaks before stripping tags
  body = body
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<li\b[^>]*>/gi, "\n- ")
    .replace(/<\/(?:p|div|section|article|main|blockquote|pre|tr|h[1-6]|li|ul|ol|dl|dt|dd|figure|figcaption|header)>/gi, "\n")
    .replace(/<(?:p|h[1-6]|blockquote|section|article)\b[^>]*>/gi, "\n")
    .replace(/<\/(?:td|th)>/gi, " | ")
    .replace(/<[^>]+>/g, " ");

  const decoded = decodeHtmlEntities(body);
  const normalized = decoded
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .map(line => line.replace(/[ \t\f\v]+/g, " ").trim())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();

  return {
    title,
    description,
    text: normalized.slice(0, MAX_WEB_TEXT_CHARS).trim(),
  };
}

// ---- 4. Binary Magic-Byte Validation (PDF & Image) -------------------------

const HEIC_HEIF_BRANDS = new Set([
  "heic",
  "heix",
  "hevc",
  "hevx",
  "heif",
  "heim",
  "heis",
  "hevm",
  "hevs",
  "mif1",
  "msf1",
]);

const AVIF_BRANDS = new Set(["avif", "avis"]);

export function detectBinarySourceMime(
  buf: Buffer,
  declaredMime?: string,
): { kind: "pdf" | "image"; mimeType: string } | null {
  if (!Buffer.isBuffer(buf) || buf.length < 4) return null;

  // PDF: "%PDF-" (25 50 44 46 2D)
  if (
    buf.length >= 5
    && buf[0] === 0x25
    && buf[1] === 0x50
    && buf[2] === 0x44
    && buf[3] === 0x46
    && buf[4] === 0x2d
  ) {
    return { kind: "pdf", mimeType: "application/pdf" };
  }

  // PNG: 89 50 4E 47
  if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47) {
    return { kind: "image", mimeType: "image/png" };
  }

  // JPEG: FF D8 FF
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) {
    return { kind: "image", mimeType: "image/jpeg" };
  }

  // WebP: RIFF....WEBP
  if (
    buf.length >= 12
    && buf[0] === 0x52
    && buf[1] === 0x49
    && buf[2] === 0x46
    && buf[3] === 0x46
    && buf[8] === 0x57
    && buf[9] === 0x45
    && buf[10] === 0x42
    && buf[11] === 0x50
  ) {
    return { kind: "image", mimeType: "image/webp" };
  }

  // ISO BMFF (HEIC / HEIF / AVIF): bytes 4..7 === "ftyp"
  if (
    buf.length >= 12
    && buf[4] === 0x66
    && buf[5] === 0x74
    && buf[6] === 0x79
    && buf[7] === 0x70
  ) {
    const majorBrand = buf.subarray(8, 12).toString("ascii").toLowerCase();
    if (AVIF_BRANDS.has(majorBrand)) {
      return { kind: "image", mimeType: "image/avif" };
    }
    if (HEIC_HEIF_BRANDS.has(majorBrand)) {
      // Compatible brand scan (up to box size / 64 bytes) to disambiguate generic mif1/msf1 containers
      const scanEnd = Math.min(buf.length, 64);
      const compatBrands: string[] = [];
      for (let off = 16; off + 4 <= scanEnd; off += 4) {
        compatBrands.push(buf.subarray(off, off + 4).toString("ascii").toLowerCase());
      }
      if (compatBrands.some(b => AVIF_BRANDS.has(b))) {
        return { kind: "image", mimeType: "image/avif" };
      }
      const lowerDeclared = (declaredMime || "").split(";")[0].trim().toLowerCase();
      if ((majorBrand === "mif1" || majorBrand === "msf1") && lowerDeclared === "image/avif") {
        return { kind: "image", mimeType: "image/avif" };
      }
      if (majorBrand === "heif" || lowerDeclared === "image/heif") {
        return { kind: "image", mimeType: "image/heif" };
      }
      return { kind: "image", mimeType: "image/heic" };
    }
  }

  return null;
}

export function detectAudioSourceMime(
  buf: Buffer,
  declaredMime?: string,
): { kind: "audio"; mimeType: string } | null {
  if (!Buffer.isBuffer(buf) || buf.length < 3) return null;

  // WAV: RIFF....WAVE
  if (
    buf.length >= 12
    && buf[0] === 0x52
    && buf[1] === 0x49
    && buf[2] === 0x46
    && buf[3] === 0x46
    && buf[8] === 0x57
    && buf[9] === 0x41
    && buf[10] === 0x56
    && buf[11] === 0x45
  ) {
    return { kind: "audio", mimeType: "audio/wav" };
  }

  // OGG: "OggS"
  if (
    buf.length >= 4
    && buf[0] === 0x4f
    && buf[1] === 0x67
    && buf[2] === 0x67
    && buf[3] === 0x53
  ) {
    return { kind: "audio", mimeType: "audio/ogg" };
  }

  // WebM / Matroska EBML header: 1A 45 DF A3
  if (
    buf.length >= 4
    && buf[0] === 0x1a
    && buf[1] === 0x45
    && buf[2] === 0xdf
    && buf[3] === 0xa3
  ) {
    return { kind: "audio", mimeType: "audio/webm" };
  }

  // FLAC: "fLaC"
  if (
    buf.length >= 4
    && buf[0] === 0x66
    && buf[1] === 0x4c
    && buf[2] === 0x61
    && buf[3] === 0x43
  ) {
    return { kind: "audio", mimeType: "audio/flac" };
  }

  // ISO BMFF (M4A / MP4 audio): bytes 4..7 === "ftyp" (excluding HEIC/HEIF/AVIF image brands)
  if (
    buf.length >= 12
    && buf[4] === 0x66
    && buf[5] === 0x74
    && buf[6] === 0x79
    && buf[7] === 0x70
  ) {
    const majorBrand = buf.subarray(8, 12).toString("ascii").toLowerCase();
    if (!HEIC_HEIF_BRANDS.has(majorBrand) && !AVIF_BRANDS.has(majorBrand)) {
      const scanEnd = Math.min(buf.length, 64);
      let isImageBrand = false;
      for (let off = 16; off + 4 <= scanEnd; off += 4) {
        const compat = buf.subarray(off, off + 4).toString("ascii").toLowerCase();
        if (HEIC_HEIF_BRANDS.has(compat) || AVIF_BRANDS.has(compat)) {
          isImageBrand = true;
          break;
        }
      }
      if (!isImageBrand) {
        const lowerDeclared = (declaredMime || "").split(";")[0].trim().toLowerCase();
        // Gemini multimodal inlineData accepts "audio/mp4" for M4A/MP4 audio tracks.
        if (lowerDeclared === "audio/mp4" || lowerDeclared === "audio/m4a" || lowerDeclared === "audio/x-m4a" || !lowerDeclared) {
          return { kind: "audio", mimeType: "audio/mp4" };
        }
        return { kind: "audio", mimeType: "audio/mp4" };
      }
    }
  }

  // MP3 with ID3v2 header: "ID3"
  if (buf[0] === 0x49 && buf[1] === 0x44 && buf[2] === 0x33) {
    return { kind: "audio", mimeType: "audio/mpeg" };
  }

  // MP3 raw MPEG Audio Layer III frame sync: 0xFF followed by 0xFB / 0xFA / 0xF3 / 0xF2
  if (
    buf[0] === 0xff
    && (buf[1] === 0xfb || buf[1] === 0xfa || buf[1] === 0xf3 || buf[1] === 0xf2)
  ) {
    return { kind: "audio", mimeType: "audio/mpeg" };
  }

  // AAC ADTS frame sync: 12-bit 0xFFF syncword with layer bits == 00 (0xF0 / 0xF1 / 0xF8 / 0xF9)
  if (buf[0] === 0xff && (buf[1] & 0xf6) === 0xf0) {
    return { kind: "audio", mimeType: "audio/aac" };
  }

  return null;
}

// ---- 4b. Zero-Dependency Hardened OOXML ZIP Reader (.pptx / .docx) ---------

function hasZipMagicBytes(buf: Buffer): boolean {
  if (!Buffer.isBuffer(buf) || buf.length < 4) return false;
  const sig = buf.readUInt32LE(0);
  return sig === ZIP_LOCAL_FILE_HEADER_SIG || sig === ZIP_EOCD_SIG;
}

function validateAndNormalizeZipEntryPath(rawName: string): string {
  if (!rawName || rawName.length > 512) {
    throw new SourceIngestionError("Invalid or overly long entry path inside Office archive", 400);
  }
  if (/[\u0000-\u001F\u007F]/.test(rawName)) {
    throw new SourceIngestionError("Disallowed control character in Office archive entry path", 400);
  }
  if (rawName.startsWith("/") || rawName.startsWith("\\") || /^[A-Za-z]:/.test(rawName)) {
    throw new SourceIngestionError(`Absolute path rejected in Office archive: ${rawName}`, 400);
  }
  const normalized = rawName.replace(/\\/g, "/");
  const segments = normalized.split("/");
  for (const seg of segments) {
    if (seg === "..") {
      throw new SourceIngestionError(`Path traversal rejected in Office archive: ${rawName}`, 400);
    }
  }
  return normalized;
}

function readOoxmlZipEntries(
  buf: Buffer,
  shouldExtract?: (normalizedName: string) => boolean,
): Map<string, Buffer> {
  if (!Buffer.isBuffer(buf) || buf.length < 22) {
    throw new SourceIngestionError("Invalid or truncated Office ZIP archive", 400);
  }
  if (!hasZipMagicBytes(buf)) {
    throw new SourceIngestionError("Invalid Office file: missing ZIP magic bytes", 400);
  }

  // Locate End of Central Directory (EOCD) record scanning backwards up to max 64 KiB comment size
  const minEocdPos = Math.max(0, buf.length - 22 - 65_535);
  let eocdPos = -1;
  for (let pos = buf.length - 22; pos >= minEocdPos; pos--) {
    if (buf.readUInt32LE(pos) !== ZIP_EOCD_SIG) continue;
    const commentLen = buf.readUInt16LE(pos + 20);
    if (pos + 22 + commentLen !== buf.length) continue;
    const candidateCdSize = buf.readUInt32LE(pos + 12);
    const candidateCdOffset = buf.readUInt32LE(pos + 16);
    if (candidateCdOffset + candidateCdSize <= pos) {
      eocdPos = pos;
      break;
    }
  }
  if (eocdPos === -1) {
    throw new SourceIngestionError("Corrupt Office ZIP archive: missing End of Central Directory", 400);
  }

  const diskNumber = buf.readUInt16LE(eocdPos + 4);
  const cdStartDisk = buf.readUInt16LE(eocdPos + 6);
  const entriesOnDisk = buf.readUInt16LE(eocdPos + 8);
  const totalEntries = buf.readUInt16LE(eocdPos + 10);
  const cdSize = buf.readUInt32LE(eocdPos + 12);
  const cdOffset = buf.readUInt32LE(eocdPos + 16);

  if (diskNumber !== 0 || cdStartDisk !== 0 || entriesOnDisk !== totalEntries) {
    throw new SourceIngestionError("Unsupported multi-disk Office ZIP archive", 400);
  }
  if (totalEntries === 0xffff || cdSize === 0xffffffff || cdOffset === 0xffffffff) {
    throw new SourceIngestionError("Unsupported ZIP64 Office archive", 400);
  }
  if (totalEntries > MAX_ZIP_ENTRIES) {
    throw new SourceIngestionError(
      `Office archive exceeds maximum of ${MAX_ZIP_ENTRIES} entries`,
      400,
    );
  }
  if (cdOffset + cdSize > eocdPos) {
    throw new SourceIngestionError("Corrupt Office ZIP Central Directory bounds", 400);
  }

  const extracted = new Map<string, Buffer>();
  let totalUncompressedXmlBytes = 0;
  let cursor = cdOffset;
  const cdEnd = cdOffset + cdSize;

  for (let i = 0; i < totalEntries; i++) {
    if (cursor + 46 > cdEnd || buf.readUInt32LE(cursor) !== ZIP_CENTRAL_DIR_HEADER_SIG) {
      throw new SourceIngestionError("Corrupt Office ZIP Central Directory header", 400);
    }

    const flags = buf.readUInt16LE(cursor + 8);
    const method = buf.readUInt16LE(cursor + 10);
    const compressedSize = buf.readUInt32LE(cursor + 20);
    const uncompressedSize = buf.readUInt32LE(cursor + 24);
    const nameLen = buf.readUInt16LE(cursor + 28);
    const extraLen = buf.readUInt16LE(cursor + 30);
    const commentLen = buf.readUInt16LE(cursor + 32);
    const localHeaderOffset = buf.readUInt32LE(cursor + 42);

    const nextCursor = cursor + 46 + nameLen + extraLen + commentLen;
    if (nextCursor > cdEnd) {
      throw new SourceIngestionError("Truncated Office ZIP Central Directory entry", 400);
    }

    const rawName = buf.subarray(cursor + 46, cursor + 46 + nameLen).toString("utf8");
    cursor = nextCursor;

    const normalizedName = validateAndNormalizeZipEntryPath(rawName);
    if (uncompressedSize > MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES) {
      throw new SourceIngestionError(
        `Office archive entry "${normalizedName}" exceeds 8 MB uncompressed safety limit`,
        400,
      );
    }
    if (compressedSize > buf.length) {
      throw new SourceIngestionError("Corrupt Office ZIP compressed entry size", 400);
    }

    // Skip directory entries
    if (normalizedName.endsWith("/")) continue;

    if (shouldExtract && !shouldExtract(normalizedName)) continue;

    if ((flags & 0x01) !== 0) {
      throw new SourceIngestionError("Password-protected or encrypted Office files are not supported", 400);
    }

    if (
      localHeaderOffset + 30 > buf.length
      || buf.readUInt32LE(localHeaderOffset) !== ZIP_LOCAL_FILE_HEADER_SIG
    ) {
      throw new SourceIngestionError("Corrupt Office ZIP local file header", 400);
    }

    const localNameLen = buf.readUInt16LE(localHeaderOffset + 26);
    const localExtraLen = buf.readUInt16LE(localHeaderOffset + 28);
    const dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen;
    const dataEnd = dataStart + compressedSize;
    if (dataStart > buf.length || dataEnd > buf.length || dataEnd > cdOffset) {
      throw new SourceIngestionError("Office ZIP entry payload exceeds archive bounds", 400);
    }

    const compressedSlice = buf.subarray(dataStart, dataEnd);
    const remainingXmlBudget = MAX_ZIP_TOTAL_XML_BYTES - totalUncompressedXmlBytes;
    if (remainingXmlBudget <= 0) {
      throw new SourceIngestionError(
        "Office archive exceeded 24 MB total uncompressed XML safety limit (zip-bomb guard)",
        400,
      );
    }

    let content: Buffer;
    if (method === 0) {
      if (compressedSize !== uncompressedSize) {
        throw new SourceIngestionError("Corrupt stored entry in Office ZIP archive", 400);
      }
      if (compressedSlice.byteLength > MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES || compressedSlice.byteLength > remainingXmlBudget) {
        throw new SourceIngestionError(
          "Office archive exceeded safe uncompressed XML size limit (zip-bomb guard)",
          400,
        );
      }
      content = Buffer.from(compressedSlice);
    } else if (method === 8) {
      const maxOutputLength = Math.min(MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES, remainingXmlBudget);
      try {
        content = zlib.inflateRawSync(compressedSlice, { maxOutputLength });
      } catch (err: any) {
        if (err?.code === "ERR_BUFFER_TOO_LARGE") {
          throw new SourceIngestionError(
            "Office archive exceeded safe uncompressed XML size limit (zip-bomb guard)",
            400,
          );
        }
        throw new SourceIngestionError("Corrupt deflate stream inside Office ZIP archive", 400);
      }
    } else {
      throw new SourceIngestionError(
        `Unsupported ZIP compression method (${method}) in Office archive`,
        400,
      );
    }

    if (content.byteLength > MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES) {
      throw new SourceIngestionError(
        `Office archive entry "${normalizedName}" exceeded 8 MB uncompressed safety limit`,
        400,
      );
    }
    totalUncompressedXmlBytes += content.byteLength;
    if (totalUncompressedXmlBytes > MAX_ZIP_TOTAL_XML_BYTES) {
      throw new SourceIngestionError(
        "Office archive exceeded 24 MB total uncompressed XML safety limit (zip-bomb guard)",
        400,
      );
    }

    extracted.set(normalizedName, content);
  }

  return extracted;
}

function sniffOoxmlZipKind(buf: Buffer): "pptx" | "docx" | null {
  if (!hasZipMagicBytes(buf)) return null;
  try {
    const markers = readOoxmlZipEntries(
      buf,
      name => /^ppt\/(?:presentation\.xml|slides\/slide\d+\.xml)$/i.test(name) || /^word\/document\.xml$/i.test(name),
    );
    for (const key of markers.keys()) {
      if (/^ppt\//i.test(key)) return "pptx";
      if (/^word\/document\.xml$/i.test(key)) return "docx";
    }
    return null;
  } catch {
    return null;
  }
}

interface XmlElementMatch {
  tag: string;
  openTag: string;
  inner: string;
}

interface XmlElementSpan {
  tag: string;
  start: number;
  openEnd: number;
  closeStart: number;
  closeEnd: number;
  selfClosing: boolean;
}

const DRAWINGML_SLIDENUM_FIELD_TAGS: ReadonlySet<string> = new Set(["a:fld"]);
const DRAWINGML_BLOCK_TAGS: ReadonlySet<string> = new Set(["a:tbl", "a:p"]);
const DRAWINGML_TR_TAGS: ReadonlySet<string> = new Set(["a:tr"]);
const DRAWINGML_TC_TAGS: ReadonlySet<string> = new Set(["a:tc"]);
const DRAWINGML_P_TAGS: ReadonlySet<string> = new Set(["a:p"]);
const DRAWINGML_INLINE_TAGS: ReadonlySet<string> = new Set(["a:t", "a:br", "a:tab"]);

const WORDML_BODY_TAGS: ReadonlySet<string> = new Set(["w:body"]);
const WORDML_BLOCK_TAGS: ReadonlySet<string> = new Set(["w:tbl", "w:p"]);
const WORDML_TR_TAGS: ReadonlySet<string> = new Set(["w:tr"]);
const WORDML_TC_TAGS: ReadonlySet<string> = new Set(["w:tc"]);
const WORDML_P_TAGS: ReadonlySet<string> = new Set(["w:p"]);
const WORDML_PPR_TAGS: ReadonlySet<string> = new Set(["w:ppr"]);
const WORDML_INLINE_TAGS: ReadonlySet<string> = new Set(["w:t", "w:br", "w:cr", "w:tab"]);

function isXmlNameChar(code: number): boolean {
  return (
    (code >= 48 && code <= 57) // 0-9
    || (code >= 65 && code <= 90) // A-Z
    || (code >= 97 && code <= 122) // a-z
    || code === 58 // :
    || code === 95 // _
    || code === 45 // -
    || code === 46 // .
  );
}

function isXmlWhitespace(code: number): boolean {
  return code === 32 || code === 9 || code === 10 || code === 13 || code === 12;
}

function isXmlTagNameBoundary(code: number): boolean {
  return code === 62 || code === 47 || isXmlWhitespace(code);
}

function findXmlTagCloseIndex(xml: string, openPos: number): number {
  let quote: string | null = null;
  for (let i = openPos + 1; i < xml.length; i++) {
    const ch = xml[i];
    if (quote) {
      if (ch === quote) quote = null;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === ">") {
      return i;
    }
  }
  return -1;
}

function getXmlTagAttribute(
  xml: string,
  tagStart: number,
  tagEnd: number,
  attrNameLower: string,
): string | null {
  let i = tagStart + 1;
  while (i < tagEnd && isXmlNameChar(xml.charCodeAt(i))) {
    i++;
  }

  let limit = tagEnd - 1; // exclude trailing '>'
  if (limit > i && xml.charCodeAt(limit - 1) === 47) {
    limit--; // exclude self-closing '/'
  }

  while (i < limit) {
    while (i < limit && isXmlWhitespace(xml.charCodeAt(i))) i++;
    if (i >= limit) break;

    const nameStart = i;
    while (i < limit && isXmlNameChar(xml.charCodeAt(i))) i++;
    if (i === nameStart) {
      i++;
      continue;
    }
    const attrName = xml.slice(nameStart, i);

    while (i < limit && isXmlWhitespace(xml.charCodeAt(i))) i++;
    if (i >= limit || xml.charCodeAt(i) !== 61) continue; // '='
    i++;

    while (i < limit && isXmlWhitespace(xml.charCodeAt(i))) i++;
    if (i >= limit) break;

    const quoteCode = xml.charCodeAt(i);
    if (quoteCode === 34 || quoteCode === 39) {
      i++;
      const valStart = i;
      while (i < limit && xml.charCodeAt(i) !== quoteCode) i++;
      const valEnd = i;
      if (i < limit) i++;
      if (attrName.toLowerCase() === attrNameLower) {
        return xml.slice(valStart, valEnd);
      }
    } else {
      while (i < limit && !isXmlWhitespace(xml.charCodeAt(i))) i++;
    }
  }

  return null;
}

function findFirstXmlTagAttribute(
  xml: string,
  targetTagLower: string,
  attrNameLower: string,
): string | null {
  const len = xml.length;
  let pos = 0;

  while (pos < len) {
    const lt = xml.indexOf("<", pos);
    if (lt === -1) break;

    if (xml.startsWith("<!--", lt)) {
      const end = xml.indexOf("-->", lt + 4);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (xml.startsWith("<![CDATA[", lt)) {
      const end = xml.indexOf("]]>", lt + 9);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (xml.startsWith("<?", lt)) {
      const end = xml.indexOf("?>", lt + 2);
      pos = end === -1 ? len : end + 2;
      continue;
    }

    const gt = findXmlTagCloseIndex(xml, lt);
    if (gt === -1) break;
    pos = gt + 1;

    const nextCh = xml[lt + 1];
    if (nextCh === "/" || nextCh === "!") continue;

    let nameEnd = lt + 1;
    while (nameEnd < gt && isXmlNameChar(xml.charCodeAt(nameEnd))) {
      nameEnd++;
    }
    if (nameEnd === lt + 1) continue;
    if (nameEnd < gt && !isXmlTagNameBoundary(xml.charCodeAt(nameEnd))) continue;
    if (xml.slice(lt + 1, nameEnd).toLowerCase() !== targetTagLower) continue;

    const val = getXmlTagAttribute(xml, lt, gt + 1, attrNameLower);
    if (val !== null) return val;
  }

  return null;
}

// Single-pass O(n) XML tag tokenizer & LIFO stack matcher.
// Every character of `xml` is scanned at most once, so repeated unclosed tags cannot trigger
// quadratic rescans while preserving exact nested same-name and unmatched-outer semantics.
function scanMatchedXmlElementSpans(
  xml: string,
  tagNames: ReadonlySet<string>,
  opts?: { caseInsensitive?: boolean },
): XmlElementSpan[] {
  const spans: XmlElementSpan[] = [];
  const openStacks = new Map<string, number[]>();
  const caseInsensitive = opts?.caseInsensitive === true;
  const len = xml.length;
  let pos = 0;

  while (pos < len) {
    const lt = xml.indexOf("<", pos);
    if (lt === -1) break;

    if (xml.startsWith("<!--", lt)) {
      const end = xml.indexOf("-->", lt + 4);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (xml.startsWith("<![CDATA[", lt)) {
      const end = xml.indexOf("]]>", lt + 9);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (xml.startsWith("<?", lt)) {
      const end = xml.indexOf("?>", lt + 2);
      pos = end === -1 ? len : end + 2;
      continue;
    }

    const gt = findXmlTagCloseIndex(xml, lt);
    if (gt === -1) break;
    pos = gt + 1;

    const nextCh = xml[lt + 1];
    if (nextCh === "!") continue;

    const isClosing = nextCh === "/";
    const nameStart = isClosing ? lt + 2 : lt + 1;
    let nameEnd = nameStart;
    while (nameEnd < gt && isXmlNameChar(xml.charCodeAt(nameEnd))) {
      nameEnd++;
    }
    if (nameEnd === nameStart) continue;
    if (nameEnd < gt && !isXmlTagNameBoundary(xml.charCodeAt(nameEnd))) continue;

    const rawName = xml.slice(nameStart, nameEnd);
    const key = caseInsensitive ? rawName.toLowerCase() : rawName;
    if (!tagNames.has(key)) continue;

    if (isClosing) {
      const stack = openStacks.get(key);
      if (stack && stack.length > 0) {
        const openIdx = stack.pop()!;
        spans[openIdx].closeStart = lt;
        spans[openIdx].closeEnd = gt + 1;
      }
      continue;
    }

    if (gt > lt && xml[gt - 1] === "/") {
      spans.push({
        tag: rawName,
        start: lt,
        openEnd: gt + 1,
        closeStart: -1,
        closeEnd: gt + 1,
        selfClosing: true,
      });
      continue;
    }

    const spanIdx = spans.length;
    spans.push({
      tag: rawName,
      start: lt,
      openEnd: gt + 1,
      closeStart: -1,
      closeEnd: -1,
      selfClosing: false,
    });
    let stack = openStacks.get(key);
    if (!stack) {
      stack = [];
      openStacks.set(key, stack);
    }
    stack.push(spanIdx);
  }

  return spans;
}

function extractTopLevelXmlElements(
  xml: string,
  tagNames: ReadonlySet<string>,
): XmlElementMatch[] {
  const spans = scanMatchedXmlElementSpans(xml, tagNames);
  const results: XmlElementMatch[] = [];
  let skipUntil = 0;

  for (let i = 0; i < spans.length; i++) {
    const span = spans[i];
    if (span.start < skipUntil) continue;
    if (span.selfClosing) {
      results.push({ tag: span.tag, openTag: xml.slice(span.start, span.openEnd), inner: "" });
      skipUntil = span.openEnd;
    } else if (span.closeStart !== -1) {
      results.push({
        tag: span.tag,
        openTag: xml.slice(span.start, span.openEnd),
        inner: xml.slice(span.openEnd, span.closeStart),
      });
      skipUntil = span.closeEnd;
    }
  }

  return results;
}

function formatMarkdownPipeTable(rows: string[][]): string {
  const cleanedRows = rows
    .map(row =>
      row.map(cell =>
        cell
          .replace(/\r\n?/g, " ")
          .replace(/[\n\t]+/g, " ")
          .replace(/[ ]{2,}/g, " ")
          .replace(/\|/g, "\\|")
          .trim(),
      ),
    )
    .filter(row => row.some(cell => cell.length > 0));

  if (cleanedRows.length === 0) return "";
  const colCount = Math.max(1, ...cleanedRows.map(r => r.length));
  const padded = cleanedRows.map(r => {
    const out = r.slice(0, colCount);
    while (out.length < colCount) out.push("");
    return out;
  });

  const lines: string[] = [
    `| ${padded[0].join(" | ")} |`,
    `| ${padded[0].map(() => "---").join(" | ")} |`,
  ];
  for (let i = 1; i < padded.length; i++) {
    lines.push(`| ${padded[i].join(" | ")} |`);
  }
  return lines.join("\n");
}

function extractParagraphInlineText(
  pXml: string,
  inlineTags: ReadonlySet<string>,
  textTag: string,
  tabTag: string,
): string {
  const spans = scanMatchedXmlElementSpans(pXml, inlineTags);
  const chunks: string[] = [];
  let skipUntil = 0;

  for (let i = 0; i < spans.length; i++) {
    const span = spans[i];
    if (span.start < skipUntil) continue;
    if (span.tag === textTag) {
      if (span.selfClosing) {
        skipUntil = span.openEnd;
      } else if (span.closeStart !== -1) {
        chunks.push(decodeHtmlEntities(pXml.slice(span.openEnd, span.closeStart)));
        skipUntil = span.closeEnd;
      }
    } else if (span.tag === tabTag) {
      chunks.push("\t");
      skipUntil = span.openEnd;
    } else {
      chunks.push("\n");
      skipUntil = span.openEnd;
    }
  }

  return chunks.join("");
}

function extractDrawingMlParagraphText(pXml: string): string {
  const out = extractParagraphInlineText(pXml, DRAWINGML_INLINE_TAGS, "a:t", "a:tab");
  return out
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .map(line => line.replace(/[ ]{2,}/g, " ").trim())
    .join("\n")
    .trim();
}

function stripDrawingMlSlideNumFields(xml: string): string {
  const spans = scanMatchedXmlElementSpans(xml, DRAWINGML_SLIDENUM_FIELD_TAGS, { caseInsensitive: true });
  if (spans.length === 0) return xml;

  const parts: string[] = [];
  let skipUntil = 0;
  let lastCopied = 0;

  for (let i = 0; i < spans.length; i++) {
    const span = spans[i];
    if (span.start < skipUntil) continue;
    if (span.selfClosing || span.closeEnd === -1) continue;
    const fieldType = getXmlTagAttribute(xml, span.start, span.openEnd, "type");
    if (fieldType !== null && fieldType.toLowerCase() === "slidenum") {
      parts.push(xml.slice(lastCopied, span.start));
      lastCopied = span.closeEnd;
      skipUntil = span.closeEnd;
    }
  }

  if (parts.length === 0) return xml;
  parts.push(xml.slice(lastCopied));
  return parts.join("");
}

function extractDrawingMlXmlText(xml: string, opts?: { stripSlideNumField?: boolean }): string {
  const cleanedXml = opts?.stripSlideNumField ? stripDrawingMlSlideNumFields(xml) : xml;

  const blocks = extractTopLevelXmlElements(cleanedXml, DRAWINGML_BLOCK_TAGS);
  const parts: string[] = [];

  for (const block of blocks) {
    if (block.tag === "a:tbl") {
      const rows = extractTopLevelXmlElements(block.inner, DRAWINGML_TR_TAGS).map(tr =>
        extractTopLevelXmlElements(tr.inner, DRAWINGML_TC_TAGS).map(tc =>
          extractTopLevelXmlElements(tc.inner, DRAWINGML_P_TAGS)
            .map(p => extractDrawingMlParagraphText(p.inner))
            .filter(Boolean)
            .join(" "),
        ),
      );
      const mdTable = formatMarkdownPipeTable(rows);
      if (mdTable) parts.push(mdTable);
    } else {
      const text = extractDrawingMlParagraphText(block.inner);
      if (text) parts.push(text);
    }
  }

  return parts.join("\n").trim();
}

function resolveOoxmlRelativePath(baseDir: string, target: string): string | null {
  const trimmed = target.trim().replace(/\\/g, "/");
  if (!trimmed || /^[a-z]+:/i.test(trimmed)) return null;
  const rawParts = trimmed.startsWith("/")
    ? trimmed.slice(1).split("/")
    : [...baseDir.split("/").filter(Boolean), ...trimmed.split("/")];
  const stack: string[] = [];
  for (const seg of rawParts) {
    if (!seg || seg === ".") continue;
    if (seg === "..") {
      if (stack.length === 0) return null;
      stack.pop();
    } else {
      stack.push(seg);
    }
  }
  return stack.length > 0 ? stack.join("/") : null;
}

function resolveSlideNotesTargetFromRels(relsXml: string): string | null {
  const len = relsXml.length;
  let pos = 0;

  while (pos < len) {
    const lt = relsXml.indexOf("<", pos);
    if (lt === -1) break;

    if (relsXml.startsWith("<!--", lt)) {
      const end = relsXml.indexOf("-->", lt + 4);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (relsXml.startsWith("<![CDATA[", lt)) {
      const end = relsXml.indexOf("]]>", lt + 9);
      pos = end === -1 ? len : end + 3;
      continue;
    }
    if (relsXml.startsWith("<?", lt)) {
      const end = relsXml.indexOf("?>", lt + 2);
      pos = end === -1 ? len : end + 2;
      continue;
    }

    const gt = findXmlTagCloseIndex(relsXml, lt);
    if (gt === -1) break;
    pos = gt + 1;

    const nextCh = relsXml[lt + 1];
    if (nextCh === "/" || nextCh === "!") continue;

    let nameEnd = lt + 1;
    while (nameEnd < gt && isXmlNameChar(relsXml.charCodeAt(nameEnd))) {
      nameEnd++;
    }
    if (nameEnd === lt + 1) continue;
    if (nameEnd < gt && !isXmlTagNameBoundary(relsXml.charCodeAt(nameEnd))) continue;
    if (relsXml.slice(lt + 1, nameEnd).toLowerCase() !== "relationship") continue;

    const relType = (getXmlTagAttribute(relsXml, lt, gt + 1, "type") ?? "").toLowerCase();
    if (!relType.includes("notesslide")) continue;

    const target = getXmlTagAttribute(relsXml, lt, gt + 1, "target") ?? "";
    const resolved = resolveOoxmlRelativePath("ppt/slides", target);
    if (resolved) return resolved;
  }

  return null;
}

export function extractPptxArchive(buf: Buffer): {
  slides: Array<{ index: number; text: string; notes?: string }>;
  fullText: string;
  slideCount: number;
  notesCount: number;
} {
  const entries = readOoxmlZipEntries(buf, name =>
    /^(?:ppt\/(?:slides\/slide\d+\.xml|slides\/_rels\/slide\d+\.xml\.rels|notesSlides\/notesSlide\d+\.xml|presentation\.xml)|\[Content_Types\]\.xml)$/i.test(
      name,
    ),
  );

  const lowerLookup = new Map<string, Buffer>();
  const slideEntries: Array<{ num: number; name: string; data: Buffer }> = [];
  let hasPresentationXml = false;

  for (const [name, data] of entries.entries()) {
    lowerLookup.set(name.toLowerCase(), data);
    if (/^ppt\/presentation\.xml$/i.test(name)) {
      hasPresentationXml = true;
    }
    const sm = name.match(/^ppt\/slides\/slide(\d+)\.xml$/i);
    if (sm) {
      slideEntries.push({ num: Number(sm[1]), name, data });
    }
  }

  if (slideEntries.length === 0 && !hasPresentationXml) {
    throw new SourceIngestionError(
      "Invalid or corrupt PowerPoint (.pptx) file: missing slide XML entries",
      400,
    );
  }

  slideEntries.sort((a, b) => a.num - b.num);

  const slides: Array<{ index: number; text: string; notes?: string }> = [];
  const sections: string[] = [];
  let notesCount = 0;

  for (let i = 0; i < slideEntries.length; i++) {
    const entry = slideEntries[i];
    const slideIndex = i + 1;
    const slideText = extractDrawingMlXmlText(entry.data.toString("utf8"));

    // Resolve speaker notes via ppt/slides/_rels/slide{N}.xml.rels first, falling back to numeric index match
    let notesXmlBuf: Buffer | undefined;
    const relsBuf = lowerLookup.get(`ppt/slides/_rels/slide${entry.num}.xml.rels`);
    if (relsBuf) {
      const targetPath = resolveSlideNotesTargetFromRels(relsBuf.toString("utf8"));
      if (targetPath) {
        notesXmlBuf = lowerLookup.get(targetPath.toLowerCase());
      }
    }
    if (!notesXmlBuf) {
      notesXmlBuf = lowerLookup.get(`ppt/notesslides/notesslide${entry.num}.xml`);
    }

    const notesText = notesXmlBuf
      ? extractDrawingMlXmlText(notesXmlBuf.toString("utf8"), { stripSlideNumField: true })
      : "";

    if (notesText) notesCount++;

    slides.push({
      index: slideIndex,
      text: slideText,
      ...(notesText ? { notes: notesText } : {}),
    });

    const sectionLines = [`## Slide ${slideIndex}`];
    if (slideText) {
      sectionLines.push(slideText);
    }
    if (notesText) {
      sectionLines.push(`[Speaker Notes]: ${notesText}`);
    }
    sections.push(sectionLines.join("\n"));
  }

  return {
    slides,
    fullText: sections.join("\n\n").trim(),
    slideCount: slides.length,
    notesCount,
  };
}

function extractWordMlHeadingPrefix(pXml: string): string {
  const pPrSpans = scanMatchedXmlElementSpans(pXml, WORDML_PPR_TAGS, { caseInsensitive: true });
  let firstClosedPPr: XmlElementSpan | undefined;
  for (let i = 0; i < pPrSpans.length; i++) {
    const span = pPrSpans[i];
    if (!span.selfClosing && span.closeStart !== -1) {
      firstClosedPPr = span;
      break;
    }
  }
  if (!firstClosedPPr) return "";

  const pPrInner = pXml.slice(firstClosedPPr.openEnd, firstClosedPPr.closeStart);
  const styleVal = (findFirstXmlTagAttribute(pPrInner, "w:pstyle", "w:val") ?? "").trim().toLowerCase();
  if (styleVal === "title" || styleVal === "heading1" || styleVal === "heading 1" || styleVal === "1") {
    return "# ";
  }
  if (styleVal === "subtitle" || styleVal === "heading2" || styleVal === "heading 2" || styleVal === "2") {
    return "## ";
  }
  if (styleVal === "heading3" || styleVal === "heading 3" || styleVal === "heading4" || styleVal === "3") {
    return "### ";
  }
  return "";
}

function extractWordMlParagraphText(pXml: string, opts?: { includeHeadingPrefix?: boolean }): string {
  const headingPrefix = opts?.includeHeadingPrefix ? extractWordMlHeadingPrefix(pXml) : "";
  const out = extractParagraphInlineText(pXml, WORDML_INLINE_TAGS, "w:t", "w:tab");

  const cleaned = out
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .map(line => line.replace(/[ ]{2,}/g, " ").replace(/^ +| +$/g, ""))
    .join("\n")
    .trim();

  if (!cleaned) return "";
  if (headingPrefix && !cleaned.includes("\n") && !cleaned.startsWith("#")) {
    return `${headingPrefix}${cleaned}`;
  }
  return cleaned;
}

export function extractDocxArchive(buf: Buffer): {
  fullText: string;
  paragraphCount: number;
  tableCount: number;
} {
  const entries = readOoxmlZipEntries(buf, name =>
    /^(?:word\/(?:document\.xml|header\d*\.xml)|\[Content_Types\]\.xml)$/i.test(name),
  );

  let documentBuf: Buffer | undefined;
  const headerEntries: Array<{ num: number; data: Buffer }> = [];

  for (const [name, data] of entries.entries()) {
    if (/^word\/document\.xml$/i.test(name)) {
      documentBuf = data;
      continue;
    }
    const hm = name.match(/^word\/header(\d*)\.xml$/i);
    if (hm && data.byteLength <= MAX_DOCX_HEADER_XML_BYTES) {
      headerEntries.push({ num: hm[1] ? Number(hm[1]) : 0, data });
    }
  }

  if (!documentBuf) {
    throw new SourceIngestionError(
      "Invalid or corrupt Word (.docx) file: missing word/document.xml",
      400,
    );
  }

  const blocksOut: string[] = [];
  let paragraphCount = 0;
  let tableCount = 0;

  // Include compact unique document headers (e.g. course code, semester, instructor)
  headerEntries.sort((a, b) => a.num - b.num);
  const seenHeaders = new Set<string>();
  for (const hdr of headerEntries) {
    const hdrParagraphs = extractTopLevelXmlElements(hdr.data.toString("utf8"), WORDML_P_TAGS)
      .map(p => extractWordMlParagraphText(p.inner))
      .filter(Boolean);
    const hdrText = hdrParagraphs.join(" · ").trim();
    if (hdrText && !seenHeaders.has(hdrText)) {
      seenHeaders.add(hdrText);
      blocksOut.push(hdrText);
    }
  }

  const docXml = documentBuf.toString("utf8");
  const bodyElems = extractTopLevelXmlElements(docXml, WORDML_BODY_TAGS);
  const bodyXml = bodyElems.length > 0 ? bodyElems[0].inner : docXml;

  const topElements = extractTopLevelXmlElements(bodyXml, WORDML_BLOCK_TAGS);
  for (const elem of topElements) {
    if (elem.tag === "w:tbl") {
      const rows = extractTopLevelXmlElements(elem.inner, WORDML_TR_TAGS).map(tr =>
        extractTopLevelXmlElements(tr.inner, WORDML_TC_TAGS).map(tc =>
          extractTopLevelXmlElements(tc.inner, WORDML_P_TAGS)
            .map(p => extractWordMlParagraphText(p.inner))
            .filter(Boolean)
            .join(" "),
        ),
      );
      const mdTable = formatMarkdownPipeTable(rows);
      if (mdTable) {
        tableCount++;
        blocksOut.push(mdTable);
      }
    } else {
      const text = extractWordMlParagraphText(elem.inner, { includeHeadingPrefix: true });
      if (text) {
        paragraphCount++;
        blocksOut.push(text);
      }
    }
  }

  return {
    fullText: blocksOut.join("\n\n").trim(),
    paragraphCount,
    tableCount,
  };
}

export function decodeBase64Payload(
  rawInput: string,
  maxBytes = MAX_USER_SOURCE_BYTES,
): { buffer: Buffer; cleanBase64: string; dataUrlMime?: string } {
  const trimmed = String(rawInput || "").trim();
  if (!trimmed) {
    throw new SourceIngestionError("Base64 payload is empty", 400);
  }

  let dataUrlMime: string | undefined;
  let body = trimmed;
  const dataUrlMatch = trimmed.match(/^data:([^;,]+)(?:;[^;,]*)*;base64,([\s\S]+)$/i);
  if (dataUrlMatch) {
    dataUrlMime = dataUrlMatch[1].trim().toLowerCase();
    body = dataUrlMatch[2];
  }

  const cleanBase64 = body.replace(/\s+/g, "");
  if (!cleanBase64) {
    throw new SourceIngestionError("Base64 payload is empty", 400);
  }

  const maxBase64Chars = Math.ceil((maxBytes * 4) / 3) + 64;
  if (cleanBase64.length > maxBase64Chars) {
    throw new SourceIngestionError(`Source file exceeds ${Math.round(maxBytes / (1024 * 1024))} MB limit`, 413);
  }

  if (cleanBase64.length % 4 === 1 || !/^[A-Za-z0-9+/]*={0,2}$/.test(cleanBase64)) {
    throw new SourceIngestionError("Invalid base64 payload encoding", 400);
  }

  const buffer = Buffer.from(cleanBase64, "base64");
  if (buffer.length === 0) {
    throw new SourceIngestionError("Decoded source payload is empty", 400);
  }
  if (buffer.length > maxBytes) {
    throw new SourceIngestionError(`Source file exceeds ${Math.round(maxBytes / (1024 * 1024))} MB limit`, 413);
  }

  return { buffer, cleanBase64, dataUrlMime };
}

// ---- 5. Deterministic Text Synthesis & LLM Extraction Helpers --------------

interface StructuredExtraction {
  title: string;
  summary: string;
  keyPoints: string[];
  extractedMarkdown?: string;
}

function deriveTitleFromUrl(rawUrl: string): string {
  try {
    const u = new URL(rawUrl);
    const host = u.hostname.replace(/^www\./i, "");
    const lastSeg = u.pathname.split("/").filter(Boolean).pop();
    if (lastSeg) {
      const readable = decodeURIComponent(lastSeg)
        .replace(/\.[a-z0-9]{1,5}$/i, "")
        .replace(/[-_]+/g, " ")
        .trim();
      if (readable.length >= 3) {
        return cleanSingleLine(`${readable} (${host})`, 120);
      }
    }
    return cleanSingleLine(host, 120) || "Web Source";
  } catch {
    return "Web Source";
  }
}

function deriveTitleFromText(text: string, fallback: string): string {
  const lines = (text || "")
    .replace(/\r\n?/g, "\n")
    .split("\n")
    .map(l => l.trim())
    .filter(Boolean);

  const heading = lines.find(l => /^#{1,3}\s+/.test(l));
  if (heading) {
    const clean = cleanSingleLine(heading.replace(/^#{1,3}\s+/, "").replace(/[*_`]/g, ""), 100);
    if (clean.length >= 3) return clean;
  }

  const firstLine = lines[0]?.replace(/^[-*•\d.)\s]+/, "").replace(/[*_`]/g, "").trim() || "";
  if (firstLine.length >= 4) {
    const firstSentence = firstLine.split(/(?<=[.!?])\s+/)[0] || firstLine;
    return firstSentence.length > 96
      ? `${firstSentence.slice(0, 93).trimEnd()}...`
      : firstSentence;
  }

  return fallback;
}

function deterministicSummarizeText(
  text: string,
  opts?: { preferredTitle?: string; description?: string; fallbackTitle?: string },
): StructuredExtraction {
  const cleanedText = (text || "").trim();
  const title = cleanSingleLine(opts?.preferredTitle, 140)
    || deriveTitleFromText(cleanedText, opts?.fallbackTitle || "Imported Source");

  const plainForSentences = cleanedText
    .replace(/^#{1,6}\s+/gm, "")
    .replace(/^[-*•]\s+/gm, "")
    .replace(/\s+/g, " ")
    .trim();

  const sentences = plainForSentences
    .split(/(?<=[.!?])\s+/)
    .map(s => s.trim())
    .filter(s => s.length >= 20);

  let summary = cleanSingleLine(opts?.description, 420);
  if (summary.length < 24) {
    if (sentences.length > 0) {
      summary = truncateCleanly(sentences.slice(0, 2).join(" "), 420);
    } else if (plainForSentences) {
      summary = truncateCleanly(plainForSentences, 420);
    } else {
      summary = `Imported source: ${title}.`;
    }
  }

  // Prefer explicit Markdown bullets if present, otherwise top substantive sentences
  const mdBullets = cleanedText
    .split("\n")
    .map(l => l.trim())
    .filter(l => /^[-*•]\s+\S/.test(l))
    .map(l => cleanSingleLine(l.replace(/^[-*•]\s+/, ""), 240))
    .filter(b => b.length >= 10);

  const keyPoints = (mdBullets.length >= 2 ? mdBullets : sentences)
    .map(p => truncateCleanly(cleanSingleLine(p, 260), 240))
    .filter((p, idx, arr) => Boolean(p) && arr.indexOf(p) === idx)
    .slice(0, 5);

  if (keyPoints.length === 0 && summary) {
    keyPoints.push(truncateCleanly(summary, 240));
  }

  return { title, summary, keyPoints };
}

function parseStructuredExtractionJson(
  rawText: string,
  fallback: StructuredExtraction,
  opts?: { allowExtractedMarkdown?: boolean },
): StructuredExtraction {
  const raw = (rawText || "").trim();
  if (!raw) return fallback;

  try {
    const parsed = JSON.parse(cleanJsonString(raw)) as Record<string, unknown>;
    const title = cleanSingleLine(typeof parsed.title === "string" ? parsed.title : "", 150) || fallback.title;
    const summary = cleanSingleLine(typeof parsed.summary === "string" ? parsed.summary : "", 600) || fallback.summary;
    const rawPoints = Array.isArray(parsed.keyPoints) ? parsed.keyPoints : [];
    const keyPoints = rawPoints
      .map(p => cleanSingleLine(typeof p === "string" ? p : "", 280))
      .filter(Boolean)
      .slice(0, 8);
    const extractedMarkdown = opts?.allowExtractedMarkdown && typeof parsed.extractedMarkdown === "string"
      ? parsed.extractedMarkdown.trim()
      : undefined;

    return {
      title,
      summary,
      keyPoints: keyPoints.length > 0 ? keyPoints : fallback.keyPoints,
      ...(extractedMarkdown ? { extractedMarkdown } : {}),
    };
  } catch {
    // Graceful recovery if Gemini returned clean prose/markdown instead of strict JSON
    if (opts?.allowExtractedMarkdown && raw.length >= 30) {
      const recovered = deterministicSummarizeText(raw, { preferredTitle: fallback.title });
      return {
        ...recovered,
        extractedMarkdown: raw,
      };
    }
    return fallback;
  }
}

async function summarizeTextWithGemini(params: {
  kind: "url" | "text" | "markdown" | "pptx" | "docx";
  text: string;
  hintTitle?: string;
  url?: string;
  instructions?: string;
  fallback: StructuredExtraction;
}): Promise<StructuredExtraction> {
  const focusLine = params.instructions?.trim()
    ? `User focus / instructions: ${cleanSingleLine(params.instructions, 400)}`
    : "";
  const formatHint = params.kind === "pptx"
    ? "Pay special attention to slide headings, formulas, definitions, and [Speaker Notes] where professors often share exam hints."
    : params.kind === "docx"
      ? "Preserve key tables, course schedules, grading policies, formulas, and structured takeaways faithfully."
      : "";

  const prompt = [
    `You are Meeker's research ingestion analyst processing a user-provided ${formatSourceKindLabel(params.kind)}.`,
    params.url ? `Source URL: ${params.url}` : "",
    params.hintTitle ? `Hint Title: ${params.hintTitle}` : "",
    focusLine,
    formatHint,
    "",
    "Extract a crisp, factual executive summary and key takeaways faithfully grounded ONLY in the source content below.",
    "Preserve exact metrics, dates, names, technical specs, and conclusions — never fabricate details.",
    'Return ONLY valid JSON: { "title": "concise descriptive title (<= 110 chars)", "summary": "2-3 sentence executive summary (<= 450 chars)", "keyPoints": ["crisp takeaway 1", "...up to 6 takeaways"] }',
    "",
    "SOURCE CONTENT:",
    params.text.slice(0, params.kind === "url" ? MAX_WEB_TEXT_CHARS : MAX_TEXT_SOURCE_CHARS),
  ].filter(Boolean).join("\n");

  try {
    const ai = createGenAIClient();
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model: SOURCE_FAST_MODEL,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 32_768,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 500, maxDelayMs: 4_000, timeoutMs: 45_000, label: `source-${params.kind}` },
    );
    return parseStructuredExtractionJson(res.text || "", params.fallback);
  } catch (err: any) {
    console.warn(`[source-ingestion] Gemini ${params.kind} summarization fallback:`, err?.message || err);
    return params.fallback;
  }
}

// ---- 6. Per-Kind Extractors ------------------------------------------------

async function extractYouTubeSource(input: IngestSourceInput, videoId: string): Promise<UserSourceAttachment> {
  const canonicalUrl = canonicalYouTubeUrl(videoId);
  const oembed = await fetchYouTubeOEmbed(canonicalUrl);
  const preferredTitle = cleanSingleLine(input.title, 150) || oembed?.title || `YouTube Video (${videoId})`;
  const authorNote = oembed?.authorName ? `Channel / Author: ${oembed.authorName}` : "";
  const focusLine = input.instructions?.trim()
    ? `User focus / instructions: ${cleanSingleLine(input.instructions, 400)}`
    : "";

  const multimodalPrompt = [
    "You are Meeker's senior multimedia research analyst.",
    `Analyze this YouTube video (${canonicalUrl}) thoroughly.`,
    oembed?.title ? `Video Title: ${oembed.title}` : "",
    authorNote,
    focusLine,
    "",
    "Extract:",
    "1. A crisp, accurate title",
    "2. A 2-3 sentence executive summary",
    "3. 5-8 concrete key takeaways (preserving numbers, claims, and frameworks)",
    "4. Detailed structured Markdown study notes covering core concepts, notable quotes, key timestamps/sections, and actionable insights",
    "",
    'Return ONLY valid JSON: { "title": "...", "summary": "...", "keyPoints": ["..."], "extractedMarkdown": "### Core Concepts\\n...\\n### Notable Quotes & Insights\\n...\\n### Detailed Notes\\n..." }',
  ].filter(Boolean).join("\n");

  const fallbackBase: StructuredExtraction = {
    title: preferredTitle,
    summary: oembed?.title
      ? `YouTube video "${oembed.title}"${oembed.authorName ? ` by ${oembed.authorName}` : ""} (${canonicalUrl}).`
      : `YouTube video source (${canonicalUrl}).`,
    keyPoints: [
      oembed?.title ? `Video: ${oembed.title}` : `YouTube Video ID: ${videoId}`,
      ...(oembed?.authorName ? [`Channel: ${oembed.authorName}`] : []),
      `Canonical URL: ${canonicalUrl}`,
    ],
    extractedMarkdown: [
      `Video: ${preferredTitle}`,
      ...(oembed?.authorName ? [`Channel: ${oembed.authorName}`] : []),
      `URL: ${canonicalUrl}`,
    ].join("\n"),
  };

  let extracted: StructuredExtraction | null = null;
  let ai: GoogleGenAI | null = null;
  try {
    ai = createGenAIClient();
  } catch (err: any) {
    console.warn(`[source-ingestion] GenAI client unavailable for YouTube extraction:`, err?.message || err);
  }

  // Read the supplied video directly, trying the fast model first.
  if (ai) {
    const client = ai;
    const multimodalModels = Array.from(new Set([SOURCE_FAST_MODEL, SOURCE_PRO_MODEL]));
    for (const model of multimodalModels) {
      try {
        const res = await withRetry(
          () =>
            client.models.generateContent({
              model,
              contents: [
                {
                  role: "user",
                  parts: [
                    { fileData: { fileUri: canonicalUrl, mimeType: "video/mp4" } },
                    { text: multimodalPrompt },
                  ],
                },
              ],
              config: {
                responseMimeType: "application/json",
                thinkingConfig: {
                  thinkingLevel: model === SOURCE_FAST_MODEL ? ThinkingLevel.LOW : ThinkingLevel.MEDIUM,
                },
                maxOutputTokens: 32_768,
              },
            }),
          { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 4_000, timeoutMs: 60_000, label: `source-youtube-${model}` },
        );
        const parsed = parseStructuredExtractionJson(res.text || "", fallbackBase, { allowExtractedMarkdown: true });
        if (parsed.extractedMarkdown && parsed.extractedMarkdown.length >= 40) {
          extracted = parsed;
          break;
        }
        if (parsed.summary !== fallbackBase.summary) {
          extracted = parsed;
          break;
        }
      } catch (err: any) {
        console.warn(`[source-ingestion] YouTube fileData failed on ${model}:`, err?.message || err);
      }
    }
  }

  // A failed video read must not opt the user into web research.
  const final = extracted ?? {
    ...fallbackBase,
    summary: `${fallbackBase.summary} Only video details were available. Add a transcript for a full brief.`,
  };
  const fullContent = (final.extractedMarkdown || final.summary || "").trim();
  const now = new Date().toISOString();

  return {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind: "youtube",
    title: cleanSingleLine(input.title, 150) || final.title,
    url: canonicalUrl,
    mimeType: "video/mp4",
    summary: final.summary,
    keyPoints: final.keyPoints,
    extractedExcerpt: truncateCleanly(fullContent, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(fullContent)),
    addedAt: now,
  };
}

async function extractWebUrlSource(input: IngestSourceInput): Promise<UserSourceAttachment> {
  const rawUrl = String(input.url || "").trim();
  const fetched = await fetchSafeExternalUrl(rawUrl);

  // If the remote URL directly serves a PDF (verified via magic bytes), route to binary PDF extraction
  const binaryCheck = detectBinarySourceMime(fetched.body, fetched.contentType);
  if (binaryCheck?.kind === "pdf") {
    return extractBinarySource({
      ...input,
      kind: "pdf",
      url: fetched.finalUrl,
      mimeType: "application/pdf",
      dataBase64: fetched.body.toString("base64"),
      fileName: input.fileName || sanitizeFileName(new URL(fetched.finalUrl).pathname.split("/").pop()),
    });
  }

  // If the remote URL directly serves a .pptx or .docx Office archive (verified via ZIP structure), route natively
  const remotePathLower = new URL(fetched.finalUrl).pathname.toLowerCase();
  if (
    hasZipMagicBytes(fetched.body)
    && (
      fetched.contentType === PPTX_MIME
      || fetched.contentType === DOCX_MIME
      || remotePathLower.endsWith(".pptx")
      || remotePathLower.endsWith(".docx")
    )
  ) {
    const officeKind: "pptx" | "docx" | null =
      fetched.contentType === PPTX_MIME || remotePathLower.endsWith(".pptx")
        ? "pptx"
        : fetched.contentType === DOCX_MIME || remotePathLower.endsWith(".docx")
          ? "docx"
          : sniffOoxmlZipKind(fetched.body);
    if (officeKind) {
      return extractOfficeSource(
        {
          ...input,
          kind: officeKind,
          url: fetched.finalUrl,
          mimeType: officeKind === "pptx" ? PPTX_MIME : DOCX_MIME,
          dataBase64: fetched.body.toString("base64"),
          fileName: input.fileName || sanitizeFileName(new URL(fetched.finalUrl).pathname.split("/").pop()),
        },
        officeKind,
      );
    }
  }

  const rawTextBody = fetched.body.toString("utf8");
  const isPlainOrMarkdown = fetched.contentType === "text/plain" || fetched.contentType === "text/markdown";

  let extractedTitle = "";
  let extractedDescription = "";
  let readableText = "";

  if (isPlainOrMarkdown) {
    readableText = rawTextBody.replace(/\r\n?/g, "\n").trim().slice(0, MAX_WEB_TEXT_CHARS);
    extractedTitle = deriveTitleFromText(readableText, deriveTitleFromUrl(fetched.finalUrl));
  } else {
    const stripped = stripHtmlToReadableText(rawTextBody);
    extractedTitle = stripped.title;
    extractedDescription = stripped.description;
    readableText = stripped.text;
  }

  if (!readableText && !extractedDescription) {
    throw new SourceIngestionError("Could not extract readable text from the provided URL", 422);
  }

  const effectiveText = readableText || extractedDescription;
  const preferredTitle = cleanSingleLine(input.title, 150) || extractedTitle || deriveTitleFromUrl(fetched.finalUrl);
  const fallback = deterministicSummarizeText(effectiveText, {
    preferredTitle,
    description: extractedDescription,
    fallbackTitle: deriveTitleFromUrl(fetched.finalUrl),
  });

  const structured = await summarizeTextWithGemini({
    kind: "url",
    text: effectiveText,
    hintTitle: preferredTitle,
    url: fetched.finalUrl,
    instructions: input.instructions,
    fallback,
  });

  const now = new Date().toISOString();
  return {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind: "url",
    title: cleanSingleLine(input.title, 150) || structured.title,
    url: fetched.finalUrl,
    mimeType: fetched.contentType || "text/html",
    summary: structured.summary,
    keyPoints: structured.keyPoints,
    extractedExcerpt: truncateCleanly(effectiveText, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(effectiveText)),
    byteSize: fetched.body.byteLength,
    addedAt: now,
  };
}

async function extractBinarySource(input: IngestSourceInput): Promise<UserSourceAttachment> {
  const { buffer, cleanBase64, dataUrlMime } = decodeBase64Payload(input.dataBase64 || "", MAX_USER_SOURCE_BYTES);
  const detected = detectBinarySourceMime(buffer, input.mimeType || dataUrlMime);
  if (!detected) {
    throw new SourceIngestionError(
      "Unsupported or invalid binary file format. Allowed binary types: PDF, PNG, JPEG, WebP, HEIC, AVIF.",
      400,
    );
  }

  const fileName = sanitizeFileName(input.fileName);
  const defaultTitle = cleanSingleLine(input.title, 150)
    || (fileName ? fileName.replace(/\.[a-z0-9]{1,6}$/i, "").replace(/[-_]+/g, " ").trim() : "")
    || (detected.kind === "pdf" ? "Uploaded PDF Document" : "Uploaded Image Source");
  const focusLine = input.instructions?.trim()
    ? `User focus / instructions: ${cleanSingleLine(input.instructions, 400)}`
    : "";

  const prompt = [
    `You are Meeker's high-precision document & visual extraction specialist analyzing a user-uploaded ${formatSourceKindLabel(detected.kind)}.`,
    fileName ? `Original File Name: ${fileName}` : "",
    focusLine,
    "",
    "Extract ALL substantive facts, headings, numbers, percentages, dates, tables (as clean GFM tables), charts/diagram labels, and conclusions faithfully.",
    "Do NOT omit important figures or invent facts not visible in the document/image.",
    'Return ONLY valid JSON: { "title": "descriptive document title (<= 110 chars)", "summary": "2-3 sentence executive summary (<= 450 chars)", "keyPoints": ["key finding 1", "...up to 8 findings"], "extractedMarkdown": "faithful structured GFM extraction of all headings, facts, tables, and key prose" }',
  ].filter(Boolean).join("\n");

  let rawOutput = "";
  try {
    const ai = createGenAIClient();
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model: SOURCE_FAST_MODEL,
          contents: [
            {
              role: "user",
              parts: [
                { inlineData: { data: cleanBase64, mimeType: detected.mimeType } },
                { text: prompt },
              ],
            },
          ],
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 32_768,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 5_000, timeoutMs: 60_000, label: `source-${detected.kind}` },
    );
    rawOutput = (res.text || "").trim();
  } catch (err: any) {
    throw new SourceIngestionError(
      `Failed to analyze ${detected.kind.toUpperCase()} document: ${err?.message || String(err)}`,
      502,
    );
  }

  const fallback: StructuredExtraction = {
    title: defaultTitle,
    summary: `Extracted content from ${fileName || defaultTitle}.`,
    keyPoints: [`Source file: ${fileName || defaultTitle}`],
    extractedMarkdown: "",
  };

  const structured = parseStructuredExtractionJson(rawOutput, fallback, { allowExtractedMarkdown: true });
  const extractedContent = (structured.extractedMarkdown || structured.summary || "").trim();
  const now = new Date().toISOString();

  const attachment: UserSourceAttachment = {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind: detected.kind,
    title: cleanSingleLine(input.title, 150) || structured.title,
    ...(input.url ? { url: input.url } : {}),
    ...(fileName ? { fileName } : {}),
    mimeType: detected.mimeType,
    summary: structured.summary,
    keyPoints: structured.keyPoints,
    extractedExcerpt: truncateCleanly(extractedContent, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(extractedContent)),
    byteSize: buffer.byteLength,
    addedAt: now,
  };
  const fallbackExt = detected.kind === "pdf"
    ? "pdf"
    : detected.mimeType.split("/")[1]?.replace("jpeg", "jpg") || "bin";
  extractedBinaryBlobs.set(attachment, {
    data: buffer,
    mimeType: detected.mimeType,
    fileName: fileName || `${attachment.id}.${fallbackExt}`,
  });
  return attachment;
}

async function extractTextOrMarkdownSource(
  input: IngestSourceInput,
  kind: "text" | "markdown",
): Promise<UserSourceAttachment> {
  let rawText = typeof input.text === "string" ? input.text : "";
  let byteSize: number | undefined;

  if (!rawText.trim() && input.dataBase64) {
    const decoded = decodeBase64Payload(input.dataBase64, MAX_USER_SOURCE_BYTES);
    byteSize = decoded.buffer.byteLength;
    rawText = decoded.buffer.toString("utf8");
  }

  const cleaned = rawText
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .replace(/\r\n?/g, "\n")
    .trim()
    .slice(0, MAX_TEXT_SOURCE_CHARS);

  if (!cleaned) {
    throw new SourceIngestionError("Text source content is empty", 400);
  }

  const fileName = sanitizeFileName(input.fileName);
  const fileStemTitle = fileName ? fileName.replace(/\.[a-z0-9]{1,6}$/i, "").replace(/[-_]+/g, " ").trim() : "";
  const firstHeadingMatch = cleaned.match(/^#{1,3}\s+(.+)$/m);
  const headingTitle = firstHeadingMatch
    ? cleanSingleLine(firstHeadingMatch[1].replace(/[*_`]/g, ""), 120)
    : "";
  const preferredTitle = cleanSingleLine(input.title, 150) || headingTitle || fileStemTitle || undefined;
  const fallback = deterministicSummarizeText(cleaned, {
    preferredTitle,
    fallbackTitle: kind === "markdown" ? "Markdown Source" : "Text Source",
  });

  // Skip LLM call for very short notes so quick pastes stay instant and deterministic
  const structured = cleaned.length >= 160
    ? await summarizeTextWithGemini({
        kind,
        text: cleaned,
        hintTitle: preferredTitle || fallback.title,
        instructions: input.instructions,
        fallback,
      })
    : fallback;

  const now = new Date().toISOString();
  return {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind,
    title: cleanSingleLine(input.title, 150) || structured.title,
    ...(fileName ? { fileName } : {}),
    mimeType: kind === "markdown" ? "text/markdown" : "text/plain",
    summary: structured.summary,
    keyPoints: structured.keyPoints,
    extractedExcerpt: truncateCleanly(cleaned, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(cleaned)),
    byteSize: byteSize ?? Buffer.byteLength(cleaned, "utf8"),
    addedAt: now,
  };
}

async function extractOfficeSource(
  input: IngestSourceInput,
  kind: "pptx" | "docx",
): Promise<UserSourceAttachment> {
  const { buffer } = decodeBase64Payload(input.dataBase64 || "", MAX_USER_SOURCE_BYTES);
  const fileName = sanitizeFileName(input.fileName);
  const fileStemTitle = fileName
    ? fileName.replace(/\.[a-z0-9]{1,6}$/i, "").replace(/[-_]+/g, " ").trim()
    : "";

  let extractedText = "";
  let metadataPoints: string[] = [];
  let defaultSummaryFallback = "";

  if (kind === "pptx") {
    const parsed = extractPptxArchive(buffer);
    extractedText = parsed.fullText.trim();
    metadataPoints = [
      `Slides: ${parsed.slideCount}`,
      ...(parsed.notesCount > 0 ? [`Speaker notes preserved on ${parsed.notesCount} slide${parsed.notesCount === 1 ? "" : "s"}`] : []),
    ];
    if (!extractedText) {
      extractedText = `PowerPoint deck (${parsed.slideCount} slide${parsed.slideCount === 1 ? "" : "s"}) with no extractable text (slides may contain scanned images).`;
    }
    defaultSummaryFallback = `PowerPoint deck (${parsed.slideCount} slide${parsed.slideCount === 1 ? "" : "s"}${parsed.notesCount > 0 ? `, ${parsed.notesCount} with speaker notes` : ""}).`;
  } else {
    const parsed = extractDocxArchive(buffer);
    extractedText = parsed.fullText.trim();
    metadataPoints = [
      `Paragraphs: ${parsed.paragraphCount}`,
      ...(parsed.tableCount > 0 ? [`Tables preserved: ${parsed.tableCount}`] : []),
    ];
    if (!extractedText) {
      extractedText = "Word document with no extractable text (document may contain embedded images only).";
    }
    defaultSummaryFallback = `Word document (${parsed.paragraphCount} paragraphs${parsed.tableCount > 0 ? `, ${parsed.tableCount} table${parsed.tableCount === 1 ? "" : "s"}` : ""}).`;
  }

  const preferredTitle = cleanSingleLine(input.title, 150)
    || fileStemTitle
    || (kind === "pptx" ? "PowerPoint Lecture Deck" : "Word Document");

  const det = deterministicSummarizeText(extractedText, {
    preferredTitle,
    description: extractedText.length < 40 ? defaultSummaryFallback : undefined,
    fallbackTitle: kind === "pptx" ? "PowerPoint Lecture Deck" : "Word Document",
  });
  const fallback: StructuredExtraction = {
    title: det.title,
    summary: det.summary || defaultSummaryFallback,
    keyPoints: Array.from(new Set([...det.keyPoints, ...metadataPoints])).slice(0, 6),
  };

  const hasAiCreds = process.env.GOOGLE_GENAI_USE_VERTEXAI === "false"
    ? Boolean(process.env.GEMINI_API_KEY)
    : Boolean(process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID);

  const structured = extractedText.length >= 160 && hasAiCreds
    ? await summarizeTextWithGemini({
        kind,
        text: extractedText,
        hintTitle: preferredTitle,
        url: input.url,
        instructions: input.instructions,
        fallback,
      })
    : fallback;

  const now = new Date().toISOString();
  return {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind,
    title: cleanSingleLine(input.title, 150) || structured.title,
    ...(input.url ? { url: input.url } : {}),
    ...(fileName ? { fileName } : {}),
    mimeType: kind === "pptx" ? PPTX_MIME : DOCX_MIME,
    summary: structured.summary,
    keyPoints: structured.keyPoints,
    extractedExcerpt: truncateCleanly(extractedText, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(extractedText)),
    byteSize: buffer.byteLength,
    addedAt: now,
  };
}

async function extractAudioSource(input: IngestSourceInput): Promise<UserSourceAttachment> {
  const { buffer, cleanBase64, dataUrlMime } = decodeBase64Payload(
    input.dataBase64 || "",
    MAX_AUDIO_SOURCE_BYTES,
  );
  const detected = detectAudioSourceMime(buffer, input.mimeType || dataUrlMime);
  if (!detected) {
    throw new SourceIngestionError(
      "Unsupported or invalid audio file format. Allowed audio types: M4A/MP4, MP3, WAV, AAC, OGG, WebM, FLAC.",
      400,
    );
  }

  const fileName = sanitizeFileName(input.fileName);
  const defaultTitle = cleanSingleLine(input.title, 150)
    || (fileName ? fileName.replace(/\.[a-z0-9]{1,6}$/i, "").replace(/[-_]+/g, " ").trim() : "")
    || "Lecture Audio Recording";
  const focusLine = input.instructions?.trim()
    ? `User focus / instructions: ${cleanSingleLine(input.instructions, 400)}`
    : "";

  const prompt = [
    "You are Meeker's precision classroom & lecture audio analyst.",
    fileName ? `Original File Name: ${fileName}` : "",
    focusLine,
    "",
    "Listen carefully to this audio recording and produce structured, faithful study notes grounded ONLY in what was actually spoken:",
    "1. A concise, descriptive lecture/recording title",
    "2. A 2-4 sentence executive summary of the lecture or discussion",
    "3. 5-8 concrete key takeaways (prioritizing exam hints, definitions, quantitative claims, and announced deadlines)",
    "4. Structured Markdown notes (`extractedMarkdown`) with:",
    "   - `### Key Concepts & Definitions` (verbatim definitions and terminology)",
    "   - `### Formulas, Equations & Protocol Steps` (preserve verbatim equations, constants, units, and ordered clinical/lab steps if spoken)",
    "   - `### Exam Hints & Deadlines Mentioned` (highlight anything emphasized for exams, quizzes, checkoffs, or assignments)",
    "   - `### Cleaned Transcript Excerpt` (faithful cleaned transcript of the most substantive segments)",
    "",
    'Return ONLY valid JSON: { "title": "descriptive title (<= 110 chars)", "summary": "2-4 sentence summary (<= 550 chars)", "keyPoints": ["takeaway 1", "...up to 8"], "extractedMarkdown": "### Key Concepts & Definitions\\n...\\n### Formulas, Equations & Protocol Steps\\n...\\n### Exam Hints & Deadlines Mentioned\\n...\\n### Cleaned Transcript Excerpt\\n..." }',
  ].filter(Boolean).join("\n");

  let rawOutput = "";
  try {
    const ai = createGenAIClient();
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model: SOURCE_FAST_MODEL,
          contents: [
            {
              role: "user",
              parts: [
                { inlineData: { data: cleanBase64, mimeType: detected.mimeType } },
                { text: prompt },
              ],
            },
          ],
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 32_768,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 600, maxDelayMs: 5_000, timeoutMs: 90_000, label: "source-audio" },
    );
    rawOutput = (res.text || "").trim();
  } catch (err: any) {
    throw new SourceIngestionError(
      `Failed to analyze lecture audio recording: ${err?.message || String(err)}`,
      502,
    );
  }

  const fallback: StructuredExtraction = {
    title: defaultTitle,
    summary: `Lecture audio recording analyzed from ${fileName || defaultTitle}.`,
    keyPoints: [`Audio file: ${fileName || defaultTitle}`],
    extractedMarkdown: "",
  };

  const structured = parseStructuredExtractionJson(rawOutput, fallback, { allowExtractedMarkdown: true });
  const extractedContent = (structured.extractedMarkdown || structured.summary || "").trim();
  const now = new Date().toISOString();

  return {
    id: `src_${crypto.randomUUID().slice(0, 12)}`,
    kind: "audio",
    title: cleanSingleLine(input.title, 150) || structured.title,
    ...(input.url ? { url: input.url } : {}),
    ...(fileName ? { fileName } : {}),
    mimeType: detected.mimeType,
    summary: structured.summary,
    keyPoints: structured.keyPoints,
    extractedExcerpt: truncateCleanly(extractedContent, MAX_STORED_EXCERPT_CHARS),
    wordCount: Math.max(1, countWords(extractedContent)),
    byteSize: buffer.byteLength,
    addedAt: now,
  };
}

export async function extractUserSource(input: IngestSourceInput): Promise<UserSourceAttachment> {
  if (!input || typeof input !== "object") {
    throw new SourceIngestionError("Source payload is required", 400);
  }

  const rawUrl = typeof input.url === "string" ? input.url.trim() : "";
  if (rawUrl) {
    const ytId = detectYouTubeVideoId(rawUrl);
    if (ytId) {
      return extractYouTubeSource(input, ytId);
    }
    if (input.kind === "youtube") {
      throw new SourceIngestionError("Provided URL is not a valid YouTube video link", 400);
    }
    return extractWebUrlSource(input);
  }

  if (typeof input.dataBase64 === "string" && input.dataBase64.trim()) {
    const dataUrlMimeMatch = input.dataBase64.trim().match(/^data:([^;,]+)(?:;[^;,]*)*;base64,/i);
    const lowerMime = (input.mimeType || dataUrlMimeMatch?.[1] || "").split(";")[0].trim().toLowerCase();
    const lowerName = (input.fileName || "").toLowerCase();

    const isExplicitTextUpload =
      input.kind === "text"
      || input.kind === "markdown"
      || lowerMime === "text/plain"
      || lowerMime === "text/markdown"
      || lowerName.endsWith(".md")
      || lowerName.endsWith(".markdown")
      || lowerName.endsWith(".txt");

    if (isExplicitTextUpload) {
      const resolvedTextKind: "text" | "markdown" =
        input.kind === "markdown" || lowerMime === "text/markdown" || lowerName.endsWith(".md") || lowerName.endsWith(".markdown")
          ? "markdown"
          : "text";
      return extractTextOrMarkdownSource(input, resolvedTextKind);
    }

    if (input.kind === "pptx" || lowerMime === PPTX_MIME || lowerName.endsWith(".pptx")) {
      return extractOfficeSource(input, "pptx");
    }

    if (input.kind === "docx" || lowerMime === DOCX_MIME || lowerName.endsWith(".docx")) {
      return extractOfficeSource(input, "docx");
    }

    const isAudioUpload =
      input.kind === "audio"
      || SUPPORTED_AUDIO_MIMES.has(lowerMime)
      || lowerMime.startsWith("audio/")
      || /\.(m4a|mp3|wav|aac|ogg|flac)$/i.test(lowerName)
      || (lowerName.endsWith(".webm") && lowerMime === "audio/webm");

    if (isAudioUpload) {
      return extractAudioSource(input);
    }

    // If kind wasn't explicitly constrained to PDF/image, sniff ZIP OOXML or audio magic bytes before falling back to PDF/image
    if (input.kind !== "pdf" && input.kind !== "image") {
      const { buffer, dataUrlMime } = decodeBase64Payload(input.dataBase64, MAX_AUDIO_SOURCE_BYTES);
      if (hasZipMagicBytes(buffer)) {
        const sniffedOffice = sniffOoxmlZipKind(buffer);
        if (sniffedOffice) {
          return extractOfficeSource(input, sniffedOffice);
        }
      }
      if (!detectBinarySourceMime(buffer, lowerMime || dataUrlMime)) {
        const sniffedAudio = detectAudioSourceMime(buffer, lowerMime || dataUrlMime);
        if (sniffedAudio) {
          return extractAudioSource(input);
        }
      }
    }

    return extractBinarySource(input);
  }

  if (typeof input.text === "string" && input.text.trim()) {
    const lowerMime = (input.mimeType || "").split(";")[0].trim().toLowerCase();
    const lowerName = (input.fileName || "").toLowerCase();
    const resolvedKind: "text" | "markdown" =
      input.kind === "markdown"
      || lowerMime === "text/markdown"
      || lowerName.endsWith(".md")
      || lowerName.endsWith(".markdown")
        ? "markdown"
        : "text";
    return extractTextOrMarkdownSource(input, resolvedKind);
  }

  throw new SourceIngestionError("Source input must include url, dataBase64, or text", 400);
}

// ---- 7. Markdown Assembly & Persistence Contract ---------------------------

function normalizeSourceAttachment(raw: UserSourceAttachment): UserSourceAttachment {
  const now = new Date().toISOString();
  const excerpt = truncateCleanly((raw.extractedExcerpt || "").trim(), MAX_STORED_EXCERPT_CHARS);
  const summary = cleanSingleLine(raw.summary, 600) || truncateCleanly(excerpt, 360) || raw.title;
  const keyPoints = Array.isArray(raw.keyPoints)
    ? raw.keyPoints.map(k => cleanSingleLine(k, 280)).filter(Boolean).slice(0, 8)
    : undefined;

  return {
    ...raw,
    id: raw.id?.trim() || `src_${crypto.randomUUID().slice(0, 12)}`,
    title: cleanSingleLine(raw.title, 160) || formatSourceKindLabel(raw.kind),
    summary,
    ...(keyPoints && keyPoints.length > 0 ? { keyPoints } : {}),
    extractedExcerpt: excerpt,
    wordCount: typeof raw.wordCount === "number" && raw.wordCount > 0 ? raw.wordCount : Math.max(1, countWords(excerpt || summary)),
    addedAt: raw.addedAt || now,
  };
}

function buildPrimarySourceMarkdown(source: UserSourceAttachment, instructions?: string): string {
  const lines: string[] = [
    "## Executive Summary",
    "",
    source.summary,
    "",
  ];

  const cleanInstructions = cleanSingleLine(instructions, 400);
  if (cleanInstructions) {
    lines.push(`> **Research Focus:** ${cleanInstructions}`, "");
  }

  if (source.keyPoints && source.keyPoints.length > 0) {
    lines.push("## Key Takeaways", "");
    for (const pt of source.keyPoints) {
      lines.push(`- ${pt}`);
    }
    lines.push("");
  }

  lines.push("## Extracted Source Content", "");
  const provenanceParts: string[] = [formatSourceKindLabel(source.kind)];
  if (source.url) provenanceParts.push(`[${source.url}](${source.url})`);
  else if (source.fileName) provenanceParts.push(source.fileName);
  lines.push(`> **Source:** ${source.title} · ${provenanceParts.join(" · ")}`, "");

  const body = demoteMarkdownHeadings(truncateCleanly(source.extractedExcerpt || source.summary, MAX_STORED_EXCERPT_CHARS));
  lines.push(body);

  return lines.join("\n").trim();
}

function attachedSourceMarker(sourceId: string): string | null {
  const cleanId = sourceId.replace(/[^A-Za-z0-9_-]/g, "");
  return cleanId ? `<!-- meeker-source:${cleanId} -->` : null;
}

function buildAttachedSourceMarkdownSection(source: UserSourceAttachment): string {
  const marker = attachedSourceMarker(source.id);
  const lines: string[] = [
    `## Attached Source: ${source.title}`,
    ...(marker ? [marker] : []),
    "",
  ];

  const metaParts: string[] = [formatSourceKindLabel(source.kind)];
  if (source.url) metaParts.push(`[${source.url}](${source.url})`);
  else if (source.fileName) metaParts.push(source.fileName);
  lines.push(`> **Source:** ${metaParts.join(" · ")}`, "");

  if (source.summary) {
    lines.push(source.summary, "");
  }

  if (source.keyPoints && source.keyPoints.length > 0) {
    lines.push("### Key Takeaways", "");
    for (const pt of source.keyPoints) {
      lines.push(`- ${pt}`);
    }
    lines.push("");
  }

  if (source.extractedExcerpt) {
    lines.push("### Extracted Notes", "");
    lines.push(
      demoteMarkdownHeadings(
        truncateCleanly(source.extractedExcerpt, MAX_ATTACHED_SECTION_EXCERPT_CHARS),
      ),
    );
  }

  return lines.join("\n").trim();
}

function removeAttachedSourceSectionFromMarkdown(
  markdown: string,
  sourceTitle: string,
  sourceId?: string,
): string {
  const lines = (markdown || "").replace(/\r\n?/g, "\n").split("\n");
  const marker = sourceId ? attachedSourceMarker(sourceId) : null;
  let startIdx = -1;

  if (marker) {
    let fence: { char: string; len: number } | null = null;
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      const nextFence = consumeMarkdownFenceState(trimmed, fence);
      if (nextFence !== fence) {
        fence = nextFence;
        continue;
      }
      if (!fence && trimmed === marker) {
        let prevIdx = i - 1;
        while (prevIdx >= 0 && lines[prevIdx].trim() === "") prevIdx--;
        startIdx = prevIdx >= 0 && lines[prevIdx].trim().startsWith("## Attached Source:") ? prevIdx : i;
        break;
      }
    }
  }

  if (startIdx === -1) {
    const heading = `## Attached Source: ${sourceTitle}`;
    let fence: { char: string; len: number } | null = null;
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      const nextFence = consumeMarkdownFenceState(trimmed, fence);
      if (nextFence !== fence) {
        fence = nextFence;
        continue;
      }
      if (!fence && trimmed === heading) {
        startIdx = i;
        break;
      }
    }
  }

  if (startIdx === -1) return markdown;

  let endIdx = lines.length;
  let fence: { char: string; len: number } | null = null;
  for (let i = startIdx + 1; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    const nextFence = consumeMarkdownFenceState(trimmed, fence);
    if (nextFence !== fence) {
      fence = nextFence;
      continue;
    }
    if (!fence && /^##\s+/.test(trimmed)) {
      endIdx = i;
      break;
    }
  }

  const before = lines.slice(0, startIdx).join("\n").trimEnd();
  const after = lines.slice(endIdx).join("\n").trimStart();
  if (before && after) return `${before}\n\n${after}`;
  return (before || after).trim();
}

function mergeGroundingSources(existing: GroundingSource[], source: UserSourceAttachment): GroundingSource[] {
  if (!source.url) return existing;
  const normalizedUrl = source.url.trim();
  if (!normalizedUrl) return existing;
  if (existing.some(s => s.uri.trim() === normalizedUrl)) return existing;
  return [...existing, { uri: normalizedUrl, title: source.title }];
}

function pruneDeletedSourceFromGroundingSources(
  existing: GroundingSource[],
  remainingUserSources: UserSourceAttachment[],
  deletedSource: UserSourceAttachment,
): GroundingSource[] {
  const deletedUrl = deletedSource.url?.trim();
  if (!deletedUrl) return existing;
  const stillReferenced = remainingUserSources.some(s => s.url?.trim() === deletedUrl);
  if (stillReferenced) return existing;
  return existing.filter(s => s.uri.trim() !== deletedUrl);
}

function buildSourceSubtitle(source: UserSourceAttachment): string {
  const kindLabel = formatSourceKindLabel(source.kind);
  if (source.url) {
    try {
      const host = new URL(source.url).hostname.replace(/^www\./i, "");
      return `${kindLabel} · ${host}`;
    } catch {
      return kindLabel;
    }
  }
  if (source.fileName) {
    return `${kindLabel} · ${source.fileName}`;
  }
  return `${kindLabel} · ${source.wordCount.toLocaleString("en-US")} words`;
}

// Keep each import independently editable. Attaching another document must never
// reindex an earlier source over a user's corrections or restore a deleted memory.
async function archiveSourceMemory(store: DataStore, userId: string, source: UserSourceAttachment, instructions?: string) {
  const focus = cleanSingleLine(instructions, 1_500);
  const rawText = [
    `Imported ${formatSourceKindLabel(source.kind)} · ${source.title}`,
    focus && `Your instructions\n${focus}`,
    `Source text\n${source.extractedExcerpt || source.summary}`,
  ].filter(Boolean).join("\n\n");
  const session = await store.upsertSession({
    id: source.id,
    userId,
    title: truncateCleanly(source.title, 120),
    rawText,
    liveSummary: (source.keyPoints ?? []).map(point => `- ${point}`).join("\n"),
    ideasSummary: source.summary,
    actionItemIds: [],
    wordCount: countWords(rawText),
    createdAt: source.addedAt,
    updatedAt: source.addedAt,
  });
  emitUserSyncEvent(userId, { type: "session_upsert", session });
}

function resolveBinaryBlobForPersistence(
  rawSource: UserSourceAttachment,
  input: IngestSourceInput,
): { data: Buffer; mimeType: string; fileName: string } | null {
  const attached = extractedBinaryBlobs.get(rawSource);
  if (attached && attached.data.byteLength > 0) return attached;
  if (rawSource.kind !== "image" && rawSource.kind !== "pdf") return null;
  if (typeof input.dataBase64 !== "string" || !input.dataBase64.trim()) return null;
  try {
    const { buffer, dataUrlMime } = decodeBase64Payload(input.dataBase64, MAX_USER_SOURCE_BYTES);
    const detected = detectBinarySourceMime(buffer, input.mimeType || dataUrlMime || rawSource.mimeType);
    if (!detected) return null;
    const fallbackExt = detected.kind === "pdf"
      ? "pdf"
      : detected.mimeType.split("/")[1]?.replace("jpeg", "jpg") || "bin";
    return {
      data: buffer,
      mimeType: detected.mimeType,
      fileName: sanitizeFileName(input.fileName || rawSource.fileName) || `${rawSource.id}.${fallbackExt}`,
    };
  } catch {
    return null;
  }
}

export interface StudyDeckAutoLaunchOptions {
  store: DataStore;
  userId: string;
  reportId: string;
  visualThemeId?: string;
  subject?: TutorialSubject;
  instructions?: string;
  protocolStandard?: string;
}

export async function ingestUserSourceToNewResearch(opts: {
  store: DataStore;
  userId: string;
  input: IngestSourceInput;
  autoLaunchArtifact?: SourceAutoLaunchArtifact;
  visualThemeId?: string;
  googleAccessToken?: string;
  publicBaseUrl?: string;
  collectionName?: string;
  targetDate?: string;
  targetDateLabel?: string;
  extraTags?: string[];
  extractOverride?: (input: IngestSourceInput) => Promise<UserSourceAttachment>;
  launchParallaxStoryOverride?: typeof generateParallaxStoryForReport;
  launchWhitePaperVariantOverride?: typeof generateWhitePaperVariantForReport;
  launchStudyDeckOverride?: (opts: StudyDeckAutoLaunchOptions) => Promise<unknown>;
}): Promise<{ item: ActionItemRecord; report: WhitePaperReport; source: UserSourceAttachment }> {
  const { store, userId, input, extractOverride } = opts;
  const rawSource = extractOverride ? await extractOverride(input) : await extractUserSource(input);
  let source = normalizeSourceAttachment(rawSource);
  const autoLaunchArtifact = opts.autoLaunchArtifact ?? input.autoLaunchArtifact;
  const visualThemeId = (opts.visualThemeId ?? input.visualThemeId)?.trim() || undefined;
  const collectionName = cleanSingleLine(opts.collectionName, 64) || undefined;
  const targetDate = cleanSingleLine(opts.targetDate, 32) || undefined;
  const targetDateLabel = cleanSingleLine(opts.targetDateLabel, 48) || undefined;
  const mergedTags = Array.from(
    new Set(
      ["source", source.kind, ...(opts.extraTags || []).map(t => cleanSingleLine(t, 40)).filter(Boolean)],
    ),
  );

  const prefs = await store.getPreferences(userId).catch(() => null);
  const now = new Date().toISOString();
  const actionItemId = `act_src_${crypto.randomUUID().slice(0, 12)}`;
  const reportId = sourceReportIdForItem(actionItemId);
  const sessionId = `src_${crypto.randomUUID().slice(0, 10)}`;

  // Preserve original image/PDF bytes so multimodal artifacts (especially Tutorial Studio)
  // can inspect pixels directly rather than relying solely on lossy text summaries.
  const binaryPayload = resolveBinaryBlobForPersistence(rawSource, input);
  if (binaryPayload) {
    const blobAssetId = userSourceBlobAssetId(source.id);
    try {
      await store.saveWhitePaperAssetBlob(userId, reportId, {
        assetId: blobAssetId,
        fileName: binaryPayload.fileName,
        mimeType: binaryPayload.mimeType,
        data: binaryPayload.data,
      });
      source = { ...source, blobAssetId };
    } catch (err: any) {
      console.warn(`[source-ingestion] Could not persist source blob ${blobAssetId}:`, err?.message || err);
    }
  }

  const markdown = buildPrimarySourceMarkdown(source, input.instructions);
  const wordCount = Math.max(1, countWords(markdown));
  const estimatedReadMinutes = Math.max(1, Math.ceil(wordCount / 220));
  const groundingSources: GroundingSource[] = source.url
    ? [{ uri: source.url, title: source.title }]
    : [];

  const keyMetrics: WhitePaperMetric[] = [
    { label: "Source Type", value: formatSourceKindLabel(source.kind) },
    { label: "Source Words", value: source.wordCount.toLocaleString("en-US") },
    { label: "Key Takeaways", value: String(source.keyPoints?.length || 0) },
  ];

  const reportDraft: WhitePaperReport = {
    id: reportId,
    userId,
    actionItemId,
    query: cleanSingleLine(input.instructions, 300) || source.title,
    title: source.title,
    subtitle: buildSourceSubtitle(source),
    abstract: source.summary,
    keyMetrics,
    markdown,
    sources: groundingSources,
    userSources: [source],
    assets: [],
    style: prefs?.reportStyle || "editorial",
    ...(prefs?.editorialVoice ? { editorialVoice: prefs.editorialVoice } : {}),
    originKind: "user_sources",
    engine: "source-ingestion",
    status: "completed",
    stageLabel: "Complete",
    progressPercent: 100,
    wordCount,
    estimatedReadMinutes,
    createdAt: now,
    updatedAt: now,
  };

  const itemDraft: ActionItemRecord = {
    id: actionItemId,
    userId,
    sessionId,
    kind: "searchQuery",
    title: source.title,
    notes: cleanSingleLine(input.instructions, 400) || buildSourceSubtitle(source),
    status: "completed",
    uncertain: false,
    explicitCommand: true,
    sourceText: source.url || source.fileName || source.title,
    condensedAnswer: source.summary,
    detailedAnswer: markdown,
    sources: groundingSources,
    whitePaperId: reportId,
    whitePaperStatus: "completed",
    whitePaperStage: "Complete",
    whitePaperProgress: 100,
    whitePaperFigureCount: 0,
    whitePaperWordCount: wordCount,
    userSourceCount: 1,
    ...(autoLaunchArtifact && autoLaunchArtifact !== "audio" && autoLaunchArtifact !== "research"
      ? { requestedArtifact: autoLaunchArtifact }
      : {}),
    ...(input.instructions?.trim()
      ? { deliverableInstructions: cleanSingleLine(input.instructions, 600) }
      : {}),
    ...(collectionName ? { collectionName } : {}),
    ...(targetDate ? { targetDate } : {}),
    ...(targetDateLabel ? { targetDateLabel } : {}),
    tags: mergedTags,
    createdAt: now,
    updatedAt: now,
  };

  const report = await store.upsertWhitePaperReport(reportDraft);
  const item = await store.upsertActionItem(itemDraft);

  emitUserSyncEvent(userId, { type: "report_update", report });
  emitUserSyncEvent(userId, { type: "action_upsert", item });
  await archiveSourceMemory(store, userId, source, input.instructions);

  // Optional non-blocking Studio auto-launch right after BYOS ingestion
  if (autoLaunchArtifact && autoLaunchArtifact !== "research") {
    const cleanToken = opts.googleAccessToken && opts.googleAccessToken !== "sandbox"
      ? opts.googleAccessToken
      : undefined;
    void (async () => {
      try {
        if (autoLaunchArtifact === "parallax_story") {
          const launchParallax = opts.launchParallaxStoryOverride || generateParallaxStoryForReport;
          await launchParallax({
            store,
            userId,
            reportId: report.id,
            style: report.style,
            visualThemeId,
          });
        } else if (autoLaunchArtifact === "video") {
          const { startWhitePaperVideo } = await import("./video-studio");
          await startWhitePaperVideo({
            store,
            userId,
            reportId: report.id,
            mode: prefs?.defaultVideoMode,
            aspectRatio: prefs?.defaultVideoAspectRatio,
            burnCaptions: prefs?.defaultVideoBurnCaptions,
            style: report.style,
            visualTheme: visualThemeId || prefs?.defaultVideoThemeId,
            voiceName: prefs?.voiceName,
            googleAccessToken: cleanToken,
            brandKit: prefs?.brandKit,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "infographic") {
          const { startWhitePaperInfographic } = await import("./infographic-studio");
          await startWhitePaperInfographic({
            store,
            userId,
            reportId: report.id,
            orientation: prefs?.defaultInfographicOrientation,
            style: report.style,
            visualTheme: visualThemeId || prefs?.defaultInfographicThemeId,
            googleAccessToken: cleanToken,
            brandKit: prefs?.brandKit,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "slides") {
          const { startGoogleSlidesJob } = await import("./slides-studio");
          await startGoogleSlidesJob({
            store,
            userId,
            reportId: report.id,
            googleAccessToken: cleanToken,
            publicBaseUrl: opts.publicBaseUrl || process.env.PUBLIC_BASE_URL || "http://127.0.0.1:8080",
            style: report.style,
            visualTheme: visualThemeId || prefs?.defaultSlidesThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "sheet") {
          const { startGoogleSheetJob } = await import("./sheets-studio");
          await startGoogleSheetJob({
            store,
            userId,
            reportId: report.id,
            googleAccessToken: cleanToken,
            style: report.style,
            visualTheme: visualThemeId,
            refinementInstructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "whitepaper") {
          const launchWhitePaper = opts.launchWhitePaperVariantOverride
            || (await import("./whitepaper")).generateWhitePaperVariantForReport;
          await launchWhitePaper({
            store,
            userId,
            reportId: report.id,
            style: report.style,
            editorialVoice: prefs?.editorialVoice,
            visualThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "tutorial") {
          const { generateTutorialForReport } = await import("./tutorial-studio");
          await generateTutorialForReport({
            store,
            userId,
            reportId: report.id,
            style: report.style,
            visualThemeId: visualThemeId || prefs?.defaultTutorialThemeId,
            learnerName: input.tutorialLearnerName || prefs?.defaultTutorialLearnerName,
            subject: input.tutorialSubject,
            coachingMode: input.tutorialCoachingMode || prefs?.defaultTutorialCoachingMode,
            instructions: input.instructions,
            googleAccessToken: cleanToken,
          });
        } else if (autoLaunchArtifact === "study_deck") {
          const launchStudyDeck = opts.launchStudyDeckOverride
            || (await import("./study-deck-studio")).generateStudyDeckForReport;
          await launchStudyDeck({
            store,
            userId,
            reportId: report.id,
            visualThemeId: visualThemeId || prefs?.defaultTutorialThemeId,
            subject: input.tutorialSubject,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "interactive_explainer") {
          const { generateInteractiveExplainerForReport } = await import("./explainer-studio");
          await generateInteractiveExplainerForReport({
            store,
            userId,
            reportId: report.id,
            visualThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "knowledge_map") {
          const { startKnowledgeMapJob } = await import("./knowledge-map-studio");
          await startKnowledgeMapJob({
            store,
            userId,
            reportId: report.id,
            visualTheme: visualThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "practice_exam") {
          const { startPracticeExamJob } = await import("./practice-exam-studio");
          await startPracticeExamJob({
            store,
            userId,
            reportId: report.id,
            subject: input.tutorialSubject,
            visualTheme: visualThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "decision_matrix") {
          const { startDecisionMatrixJob } = await import("./decision-matrix-studio");
          await startDecisionMatrixJob({
            store,
            userId,
            reportId: report.id,
            visualTheme: visualThemeId,
            instructions: input.instructions,
          });
        } else if (autoLaunchArtifact === "audio") {
          const { startFullWhitePaperAudioJob } = await import("./whitepaper-extras");
          await startFullWhitePaperAudioJob({
            store,
            userId,
            reportId: report.id,
            voiceName: prefs?.voiceName,
          });
        }
      } catch (err: any) {
        console.warn(
          `[source-ingestion] Auto-launch "${autoLaunchArtifact}" failed for ${report.id}:`,
          err?.message || err,
        );
      }
    })();
  }

  return { item, report, source };
}

// Per-report async FIFO lock to prevent concurrent attach/delete read-modify-write lost updates
// and MAX_SOURCES_PER_REPORT cap bypasses while allowing slow extraction work to run in parallel.
const reportSourceMutationLocks = new Map<string, Promise<void>>();

async function withReportSourceMutationLock<T>(
  userId: string,
  reportId: string,
  fn: () => Promise<T>,
): Promise<T> {
  const key = `${userId}\0${reportId}`;
  const prev = reportSourceMutationLocks.get(key) ?? Promise.resolve();
  let release!: () => void;
  const next = new Promise<void>(resolve => {
    release = resolve;
  });
  const chained = prev.then(() => next);
  reportSourceMutationLocks.set(key, chained);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (reportSourceMutationLocks.get(key) === chained) {
      reportSourceMutationLocks.delete(key);
    }
  }
}

export async function attachUserSourceToReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  input: IngestSourceInput;
  extractOverride?: (input: IngestSourceInput) => Promise<UserSourceAttachment>;
}): Promise<{ report: WhitePaperReport; source: UserSourceAttachment }> {
  const { store, userId, reportId, input, extractOverride } = opts;

  // Fast-fail preflight outside the lock so we don't waste extraction work on missing/full reports.
  const preflight = await store.getWhitePaperReport(userId, reportId);
  if (!preflight) {
    throw new SourceIngestionError("Research report not found", 404);
  }
  const preflightSources = Array.isArray(preflight.userSources) ? preflight.userSources : [];
  if (preflightSources.length >= MAX_SOURCES_PER_REPORT) {
    throw new SourceIngestionError(
      `Maximum of ${MAX_SOURCES_PER_REPORT} attached sources per report reached`,
      400,
    );
  }

  // Run extraction outside the lock so multi-source uploads extract concurrently.
  const rawSource = extractOverride ? await extractOverride(input) : await extractUserSource(input);
  let source = normalizeSourceAttachment(rawSource);
  const binaryPayload = resolveBinaryBlobForPersistence(rawSource, input);

  const { updatedReport, updatedItem } = await withReportSourceMutationLock(userId, reportId, async () => {
    const existing = await store.getWhitePaperReport(userId, reportId);
    if (!existing) {
      throw new SourceIngestionError("Research report not found", 404);
    }

    const currentSources = Array.isArray(existing.userSources) ? existing.userSources : [];
    if (currentSources.length >= MAX_SOURCES_PER_REPORT) {
      throw new SourceIngestionError(
        `Maximum of ${MAX_SOURCES_PER_REPORT} attached sources per report reached`,
        400,
      );
    }

    if (binaryPayload) {
      const blobAssetId = userSourceBlobAssetId(source.id);
      try {
        await store.saveWhitePaperAssetBlob(userId, reportId, {
          assetId: blobAssetId,
          fileName: binaryPayload.fileName,
          mimeType: binaryPayload.mimeType,
          data: binaryPayload.data,
        });
        source = { ...source, blobAssetId };
      } catch (err: any) {
        console.warn(`[source-ingestion] Could not persist attached source blob ${blobAssetId}:`, err?.message || err);
      }
    }

    const attachedSection = buildAttachedSourceMarkdownSection(source);
    const now = new Date().toISOString();

    const persistedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
      const latestUserSources = [...(latest.userSources || []), source];
      const latestBaseMarkdown = (latest.markdown || "").trimEnd();
      const latestMarkdown = latestBaseMarkdown ? `${latestBaseMarkdown}\n\n${attachedSection}` : attachedSection;
      const latestWordCount = Math.max(1, countWords(latestMarkdown));
      const latestReadMinutes = Math.max(1, Math.ceil(latestWordCount / 220));
      const latestGroundingSources = mergeGroundingSources(latest.sources || [], source);
      const latestIsUserSourcesOnly =
        latest.originKind === "user_sources"
        || (!latest.originKind && (latest.engine === "source-ingestion" || latest.engine === "byos-source-ingest"));
      const latestOriginKind: ProjectOriginKind = latestIsUserSourcesOnly
        ? "user_sources"
        : (latest.originKind === "web_research" || latest.originKind === "hybrid" || (latest.sources?.length ?? 0) > 0)
          ? "hybrid"
          : "user_sources";
      return {
        ...latest,
        originKind: latestOriginKind,
        markdown: latestMarkdown,
        sources: latestGroundingSources,
        userSources: latestUserSources,
        wordCount: latestWordCount,
        estimatedReadMinutes: latestReadMinutes,
        updatedAt: now,
      };
    })) || existing;

    let persistedItem: ActionItemRecord | null = null;
    if (persistedReport.actionItemId) {
      persistedItem = await store.updateActionItem(userId, persistedReport.actionItemId, {
        userSourceCount: (persistedReport.userSources || []).length,
        whitePaperWordCount: persistedReport.wordCount,
        detailedAnswer: persistedReport.markdown,
        sources: persistedReport.sources,
      });
    }

    return { updatedReport: persistedReport, updatedItem: persistedItem };
  });

  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  if (updatedItem) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
  }
  await archiveSourceMemory(store, userId, source, input.instructions);

  return { report: updatedReport, source };
}

export async function deleteUserSourceFromReport(opts: {
  store: DataStore;
  userId: string;
  reportId: string;
  sourceId: string;
}): Promise<WhitePaperReport> {
  const { store, userId, reportId, sourceId } = opts;

  const { updatedReport, updatedItem, deletedSessionId } = await withReportSourceMutationLock(
    userId,
    reportId,
    async () => {
      const existing = await store.getWhitePaperReport(userId, reportId);
      if (!existing) {
        throw new SourceIngestionError("Research report not found", 404);
      }

      const currentSources = Array.isArray(existing.userSources) ? existing.userSources : [];
      const target = currentSources.find(s => s.id === sourceId);
      if (!target) {
        throw new SourceIngestionError("Attached source not found", 404);
      }

      // Clear recall before dropping the reference needed to retry a failed delete.
      let sessionToNotify: string | null = null;
      if (target.id.startsWith("src_")) {
        await store.deleteSession(userId, target.id);
        sessionToNotify = target.id;
      }

      const now = new Date().toISOString();

      const persistedReport = (await store.updateWhitePaperReport(userId, reportId, latest => {
        const latestSources = Array.isArray(latest.userSources) ? latest.userSources : [];
        const latestNextUserSources = latestSources.filter(s => s.id !== sourceId);
        const latestNextMarkdown = removeAttachedSourceSectionFromMarkdown(
          latest.markdown || "",
          target.title,
          target.id,
        );
        const latestNextGroundingSources = pruneDeletedSourceFromGroundingSources(
          latest.sources || [],
          latestNextUserSources,
          target,
        );
        const latestWordCount = Math.max(1, countWords(latestNextMarkdown));
        const latestReadMinutes = Math.max(1, Math.ceil(latestWordCount / 220));
        return {
          ...latest,
          markdown: latestNextMarkdown,
          sources: latestNextGroundingSources,
          userSources: latestNextUserSources,
          wordCount: latestWordCount,
          estimatedReadMinutes: latestReadMinutes,
          updatedAt: now,
        };
      })) || existing;

      let persistedItem: ActionItemRecord | null = null;
      if (persistedReport.actionItemId) {
        persistedItem = await store.updateActionItem(userId, persistedReport.actionItemId, {
          userSourceCount: (persistedReport.userSources || []).length,
          whitePaperWordCount: persistedReport.wordCount,
          detailedAnswer: persistedReport.markdown,
          sources: persistedReport.sources,
        });
      }

      return {
        updatedReport: persistedReport,
        updatedItem: persistedItem,
        deletedSessionId: sessionToNotify,
      };
    },
  );

  if (deletedSessionId) {
    emitUserSyncEvent(userId, { type: "session_delete", sessionId: deletedSessionId });
  }
  emitUserSyncEvent(userId, { type: "report_update", report: updatedReport });
  if (updatedItem) {
    emitUserSyncEvent(userId, { type: "action_upsert", item: updatedItem });
  }

  return updatedReport;
}

// ---- 8. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    // 1. SSRF IP classification (private/reserved vs public)
    const blockedIps = [
      "127.0.0.1",
      "10.0.0.5",
      "100.64.0.1",
      "169.254.169.254",
      "172.16.0.1",
      "172.31.255.254",
      "192.168.1.1",
      "0.0.0.0",
      "224.0.0.1",
      "240.0.0.1",
      "::",
      "::1",
      "fc00::1",
      "fd12:3456:789a::1",
      "fe80::1",
      "fe80::1%en0",
      "ff02::1",
      "::ffff:169.254.169.254",
      "::ffff:a9fe:a9fe",
      "::ffff:127.0.0.1",
      "64:ff9b::169.254.169.254",
      "not-an-ip",
    ];
    for (const ip of blockedIps) {
      assert.equal(isPrivateOrReservedIp(ip), true, `Expected ${ip} to be blocked`);
    }

    const allowedIps = [
      "93.184.216.34",
      "2606:2800:220:1::1",
      "8.8.8.8",
      "172.32.0.1",
      "100.128.0.1",
      "::ffff:93.184.216.34",
    ];
    for (const ip of allowedIps) {
      assert.equal(isPrivateOrReservedIp(ip), false, `Expected ${ip} to be allowed`);
    }

    // 2. SSRF URL validator
    const badUrls = [
      "file:///etc/passwd",
      "ftp://example.com/report.pdf",
      "data:text/html,<script>alert(1)</script>",
      "javascript:alert(1)",
      "https://user:pass@example.com/secret",
      "https://@example.com/secret",
      "http://metadata.google.internal/",
      "http://metadata/computeMetadata/v1/",
      "http://service.local/api",
      "http://db.internal/status",
      "http://localhost:8080",
      "http://app.localhost:3000",
      "http://169.254.169.254/latest/meta-data/",
      "http://[::ffff:169.254.169.254]/latest/meta-data/",
      "http://2130706433/",
      "https://example.com/path\r\nX-Injected: 1",
    ];
    for (const u of badUrls) {
      await assert.rejects(
        () => validateSafeExternalUrl(u, { skipDnsLookup: true }),
        `Expected unsafe URL to be rejected: ${u}`,
      );
    }

    const safeDomainUrl = await validateSafeExternalUrl("https://example.com/research/2026", { skipDnsLookup: true });
    assert.equal(safeDomainUrl.hostname, "example.com");
    const safeIpResult = await validateSafeExternalUrlWithAddresses("https://93.184.216.34/doc");
    assert.equal(safeIpResult.url.hostname, "93.184.216.34");
    assert.deepEqual(safeIpResult.addresses, [{ address: "93.184.216.34", family: 4 }]);
    const safeIpUrl = await validateSafeExternalUrl("https://93.184.216.34/doc");
    assert.equal(safeIpUrl.hostname, "93.184.216.34");

    // 2b. SEC-4: DNS-rebinding TOCTOU SSRF pinning verification
    {
      let dnsCalls = 0;
      const rebindingResolver: ExternalDnsLookupFn = async () => {
        dnsCalls++;
        if (dnsCalls === 1) {
          return [{ address: "93.184.216.34", family: 4 }];
        }
        // Simulate attacker low-TTL DNS flip to loopback on any second resolution!
        return [{ address: "127.0.0.1", family: 4 }];
      };

      const dialedOne: Array<{ address: string; family: number }> = [];
      const dialedAll: dns.LookupAddress[][] = [];

      const fetched = await fetchSafeExternalUrl("https://rebind.example/brief", {
        dnsLookup: rebindingResolver,
        requestFn: async (_url, addresses, init) => {
          assert.deepEqual(addresses, [{ address: "93.184.216.34", family: 4 }]);
          // Exercise both single-address and all-address lookup callbacks (Node 22 autoSelectFamily uses all:true)
          const single = await new Promise<{ address: string; family: number }>((resolve, reject) => {
            init.lookup("rebind.example", {}, (err, address, family) => {
              if (err) reject(err);
              else resolve({ address: String(address), family: Number(family) });
            });
          });
          dialedOne.push(single);

          const all = await new Promise<dns.LookupAddress[]>((resolve, reject) => {
            init.lookup("rebind.example", { all: true }, (err, list) => {
              if (err) reject(err);
              else resolve(list as dns.LookupAddress[]);
            });
          });
          dialedAll.push(all);

          // Simulate a gzipped response to verify decompression + maxBytes safety
          const gzBody = zlib.gzipSync(Buffer.from("<html><body>Pinned OK</body></html>", "utf8"));
          return {
            statusCode: 200,
            headers: { "content-type": "text/html; charset=utf-8", "content-encoding": "gzip" },
            body: gzBody,
          };
        },
      });

      assert.equal(dnsCalls, 1, "fetchSafeExternalUrl must resolve DNS once per hop and never re-resolve on connect");
      assert.deepEqual(dialedOne, [{ address: "93.184.216.34", family: 4 }]);
      assert.deepEqual(dialedAll, [[{ address: "93.184.216.34", family: 4 }]]);
      assert.equal(fetched.finalUrl, "https://rebind.example/brief");
      assert.equal(fetched.contentType, "text/html");
      assert.equal(fetched.body.toString("utf8"), "<html><body>Pinned OK</body></html>");

      // Private IP (or mixed public + private) must fail BEFORE connecting
      let blockedConnects = 0;
      await assert.rejects(
        () =>
          fetchSafeExternalUrl("https://mixed-private.example/secret", {
            dnsLookup: async () => [
              { address: "93.184.216.34", family: 4 },
              { address: "127.0.0.1", family: 4 },
            ],
            requestFn: async () => {
              blockedConnects++;
              return { statusCode: 200, headers: {}, body: Buffer.from("should never run") };
            },
          }),
        /Blocked private or reserved destination/,
      );
      assert.equal(blockedConnects, 0, "Socket connect must never run when DNS includes a private IP");

      // Redirect hop to a private-resolving host must also fail before connecting to hop 2
      let hopConnects = 0;
      await assert.rejects(
        () =>
          fetchSafeExternalUrl("https://hop1.example/go", {
            dnsLookup: async host => {
              if (host === "hop1.example") return [{ address: "93.184.216.34", family: 4 }];
              return [{ address: "169.254.169.254", family: 4 }];
            },
            requestFn: async url => {
              hopConnects++;
              if (url.hostname === "hop1.example") {
                return {
                  statusCode: 302,
                  headers: { location: "https://evil-hop2.example/meta" },
                  body: Buffer.alloc(0),
                };
              }
              return { statusCode: 200, headers: {}, body: Buffer.from("should never connect") };
            },
          }),
        /Blocked private or reserved destination/,
      );
      assert.equal(hopConnects, 1, "Redirect hop resolving to metadata IP must be blocked before dialing hop 2");

      // Pinned lookup fails closed on hostname mismatch or private IP injection
      const defensiveLookup = createPinnedDnsLookup("allowed.example", [
        { address: "127.0.0.1", family: 4 },
        { address: "93.184.216.35", family: 4 },
      ]);
      await assert.rejects(
        () =>
          new Promise<void>((resolve, reject) => {
            defensiveLookup("other.example", {}, err => (err ? reject(err) : resolve()));
          }),
        /Pinned DNS hostname mismatch/,
      );
      const filteredAddr = await new Promise<string>((resolve, reject) => {
        defensiveLookup("allowed.example", {}, (err, addr) => (err ? reject(err) : resolve(String(addr))));
      });
      assert.equal(filteredAddr, "93.184.216.35", "Pinned lookup must defensively filter out any private IP");

      // Enforce maxBytes even against high-ratio gzipped bodies (zip-bomb protection)
      await assert.rejects(
        () =>
          fetchSafeExternalUrl("https://zipbomb.example/big", {
            maxBytes: 2_048,
            dnsLookup: async () => [{ address: "93.184.216.34", family: 4 }],
            requestFn: async () => ({
              statusCode: 200,
              headers: { "content-type": "text/plain", "content-encoding": "gzip" },
              body: zlib.gzipSync(Buffer.alloc(32_768, 0x41)),
            }),
          }),
        /exceeds .* limit/,
      );

      // Backpressured compressed stream teardown: oversized, corrupt, abort mid-backpressure, and valid large gzip
      {
        const unhandled: unknown[] = [];
        const onUnhandled = (reason: unknown) => {
          unhandled.push(reason);
        };
        process.on("unhandledRejection", onUnhandled);
        const origGunzipWrite = zlib.Gunzip.prototype.write;
        let backpressureHits = 0;
        let onNextBackpressure: ((decoder: zlib.Gunzip) => void) | null = null;
        zlib.Gunzip.prototype.write = function (this: zlib.Gunzip, ...args: any[]) {
          const ok = origGunzipWrite.apply(this, args as any);
          if (!ok) {
            backpressureHits++;
            const cb = onNextBackpressure;
            if (cb) {
              onNextBackpressure = null;
              cb(this);
            }
          }
          return ok;
        } as typeof zlib.Gunzip.prototype.write;
        try {
          const withDeadline = async <T>(label: string, p: Promise<T>, ms = 1_000): Promise<T> => {
            let timer: NodeJS.Timeout | undefined;
            try {
              return await Promise.race([
                p,
                new Promise<never>((_, reject) => {
                  timer = setTimeout(() => reject(new Error(`${label} hung past ${ms}ms`)), ms);
                }),
              ]);
            } finally {
              if (timer) clearTimeout(timer);
            }
          };

          // Build a deterministic >64KB compressed payload (exceeds Node zlib writableHighWaterMark)
          // whose decompressed output exceeds maxBytes (96KB)
          const pseudoRandom = Buffer.alloc(72 * 1024);
          let seed = 0x12345678;
          for (let i = 0; i < pseudoRandom.byteLength; i++) {
            seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
            pseudoRandom[i] = (seed >>> 24) & 0xff;
          }
          const backpressuredBombGz = zlib.gzipSync(Buffer.concat([pseudoRandom, Buffer.alloc(64 * 1024, 0)]));
          assert.ok(backpressuredBombGz.byteLength > 65_536, "Compressed test chunk must exceed zlib highWaterMark");

          const hitsBeforeBomb = backpressureHits;
          await assert.rejects(
            () =>
              withDeadline(
                "backpressured zip-bomb",
                readPinnedResponseBodyWithLimit(
                  {
                    statusCode: 200,
                    headers: { "content-type": "text/plain", "content-encoding": "gzip" },
                    body: (async function* () {
                      yield backpressuredBombGz;
                    })(),
                    destroy: () => {},
                  },
                  96 * 1024,
                  new AbortController().signal,
                  1_000,
                ),
              ),
            (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 413,
          );
          assert.ok(backpressureHits > hitsBeforeBomb, "zip-bomb sub-test must trigger decoder backpressure");

          // Backpressured corrupt gzip (>64KB chunk) must reject with 502 without hanging
          const backpressuredCorrupt = Buffer.concat([
            Buffer.from([0x1f, 0x8b, 0x08, 0x00]),
            Buffer.alloc(70 * 1024, 0xff),
          ]);
          const hitsBeforeCorrupt = backpressureHits;
          await assert.rejects(
            () =>
              withDeadline(
                "backpressured corrupt gzip",
                readPinnedResponseBodyWithLimit(
                  {
                    statusCode: 200,
                    headers: { "content-type": "text/plain", "content-encoding": "gzip" },
                    body: (async function* () {
                      yield backpressuredCorrupt;
                    })(),
                    destroy: () => {},
                  },
                  256 * 1024,
                  new AbortController().signal,
                  1_000,
                ),
              ),
            (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 502,
          );
          assert.ok(backpressureHits > hitsBeforeCorrupt, "corrupt gzip sub-test must trigger decoder backpressure");

          // AbortSignal firing strictly while waitForDecoderDrain is awaiting backpressure must settle <1s with 502
          const abortCtrl = new AbortController();
          const partialGz = zlib.gzipSync(pseudoRandom).subarray(0, 70 * 1024);
          assert.ok(partialGz.byteLength > 65_536, "Partial gzip chunk must exceed zlib highWaterMark");
          let releaseBody: (() => void) | undefined;
          let abortedWhileAwaitingDrain = false;
          const hitsBeforeAbort = backpressureHits;
          onNextBackpressure = decoder => {
            // Fires right after decoder.write() returns false and waitForDecoderDrain attaches its listeners.
            queueMicrotask(() => {
              abortedWhileAwaitingDrain = decoder.writableNeedDrain && !decoder.destroyed;
              abortCtrl.abort();
            });
          };
          await assert.rejects(
            () =>
              withDeadline(
                "backpressured abort",
                readPinnedResponseBodyWithLimit(
                  {
                    statusCode: 200,
                    headers: { "content-type": "text/plain", "content-encoding": "gzip" },
                    body: (async function* () {
                      yield partialGz;
                      await new Promise<void>(resolve => {
                        releaseBody = resolve;
                      });
                    })(),
                    destroy: () => {
                      releaseBody?.();
                    },
                  },
                  256 * 1024,
                  abortCtrl.signal,
                  1_000,
                ),
              ),
            (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 502,
          );
          assert.ok(backpressureHits > hitsBeforeAbort, "abort sub-test must trigger decoder backpressure");
          assert.equal(abortedWhileAwaitingDrain, true, "abort must fire while decoder is actively awaiting drain");

          // Preservation check: valid >64KB compressed payload under maxBytes still decodes identically
          const validLargeGz = zlib.gzipSync(pseudoRandom);
          assert.ok(validLargeGz.byteLength > 65_536, "Valid large gzip chunk must exercise backpressure drain");
          const hitsBeforeValid = backpressureHits;
          const decodedLarge = await withDeadline(
            "valid large gzip",
            readPinnedResponseBodyWithLimit(
              {
                statusCode: 200,
                headers: { "content-type": "application/octet-stream", "content-encoding": "gzip" },
                body: (async function* () {
                  yield validLargeGz;
                })(),
                destroy: () => {},
              },
              256 * 1024,
              new AbortController().signal,
              1_000,
            ),
          );
          assert.ok(backpressureHits > hitsBeforeValid, "valid large gzip sub-test must trigger decoder backpressure");
          assert.ok(decodedLarge.equals(pseudoRandom), "Valid backpressured gzip must decode identically");

          // Let pending microtasks/timers flush and assert zero unhandled rejections
          await new Promise(resolve => setImmediate(resolve));
          assert.equal(unhandled.length, 0, `Expected zero unhandledRejection events, got ${unhandled.length}`);
        } finally {
          onNextBackpressure = null;
          zlib.Gunzip.prototype.write = origGunzipWrite;
          process.off("unhandledRejection", onUnhandled);
        }
      }
    }

    // 3. YouTube ID detection across all URL forms
    assert.equal(detectYouTubeVideoId("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s"), "dQw4w9WgXcQ");
    assert.equal(detectYouTubeVideoId("https://m.youtube.com/watch?v=dQw4w9WgXcQ"), "dQw4w9WgXcQ");
    assert.equal(detectYouTubeVideoId("https://youtu.be/dQw4w9WgXcQ?si=abc"), "dQw4w9WgXcQ");
    assert.equal(detectYouTubeVideoId("https://www.youtube.com/shorts/abc123XYZ_-"), "abc123XYZ_-");
    assert.equal(detectYouTubeVideoId("https://youtube.com/live/Zz99_-Aa11B?feature=share"), "Zz99_-Aa11B");
    assert.equal(detectYouTubeVideoId("https://example.com/watch?v=dQw4w9WgXcQ"), null);
    assert.equal(detectYouTubeVideoId("https://youtube.com/watch?v=tooShort"), null);

    // 4. HTML stripping & entity decoding
    const htmlSample = `
      <!doctype html>
      <html>
        <head>
          <title>Fallback Title</title>
          <meta property="og:title" content="AI Energy &amp; Grid Scale &mdash; 2026" />
          <meta name="description" content="How grid-scale batteries cut peak costs by 38%." />
          <style>.hero { color: red; }</style>
        </head>
        <body>
          <nav><a href="/">Home</a> <a href="/pricing">Pricing</a></nav>
          <main>
            <h1>AI Energy &amp; Grid Scale</h1>
            <p>Utility batteries reached &gt;120 GWh &amp;lt;verified&amp;gt; in 2026&#39;s Q1.</p>
            <script>window.__secret = "never-include-me";</script>
            <noscript>Enable JavaScript</noscript>
            <svg><text>SVG NOISE</text></svg>
            <ul><li>Peak shaving saves &#x24;4.2B annually.</li></ul>
          </main>
          <aside>Subscribe to our newsletter</aside>
          <footer>Copyright 2026</footer>
        </body>
      </html>
    `;
    const stripped = stripHtmlToReadableText(htmlSample);
    assert.equal(stripped.title, "AI Energy & Grid Scale — 2026");
    assert.equal(stripped.description, "How grid-scale batteries cut peak costs by 38%.");
    assert.ok(stripped.text.includes("Utility batteries reached >120 GWh &lt;verified&gt; in 2026's Q1."));
    assert.ok(stripped.text.includes("Peak shaving saves $4.2B annually."));
    assert.ok(!stripped.text.includes("never-include-me"));
    assert.ok(!stripped.text.includes("SVG NOISE"));
    assert.ok(!stripped.text.includes("Pricing"));
    assert.ok(!stripped.text.includes("Subscribe to our newsletter"));
    assert.ok(!stripped.text.includes("Copyright 2026"));

    // 5. Binary magic-byte validation
    const pdfBuf = Buffer.from("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n", "ascii");
    const pngBuf = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d]);
    const jpegBuf = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46]);
    const webpBuf = Buffer.concat([Buffer.from("RIFF"), Buffer.from([0x24, 0, 0, 0]), Buffer.from("WEBP"), Buffer.from("VP8 ")]);
    const heicBuf = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from("ftypheic"), Buffer.from([0, 0, 0, 0])]);
    const avifBuf = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from("ftypavif"), Buffer.from([0, 0, 0, 0])]);
    const bogusPdfBuf = Buffer.from("Hello world, definitely not a real PDF document.", "utf8");

    assert.deepEqual(detectBinarySourceMime(pdfBuf, "application/pdf"), { kind: "pdf", mimeType: "application/pdf" });
    assert.deepEqual(detectBinarySourceMime(pngBuf, "application/octet-stream"), { kind: "image", mimeType: "image/png" });
    assert.deepEqual(detectBinarySourceMime(jpegBuf), { kind: "image", mimeType: "image/jpeg" });
    assert.deepEqual(detectBinarySourceMime(webpBuf), { kind: "image", mimeType: "image/webp" });
    assert.deepEqual(detectBinarySourceMime(heicBuf), { kind: "image", mimeType: "image/heic" });
    assert.deepEqual(detectBinarySourceMime(avifBuf), { kind: "image", mimeType: "image/avif" });
    assert.equal(detectBinarySourceMime(bogusPdfBuf, "application/pdf"), null);
    assert.equal(detectBinarySourceMime(Buffer.from("tiny")), null);

    // 6. Report ID helper & offline extractor validation
    assert.equal(sourceReportIdForItem("act_123"), "wp_src_act_123");
    assert.ok(sourceReportIdForItem("a".repeat(90)).length <= 64);

    const mdSource = await extractUserSource({
      kind: "markdown",
      fileName: "notes.md",
      text: "# Q3 Architecture Notes\n- Cut P99 latency to 140ms\n- Keep zero-trust SSRF validation",
    });
    assert.equal(mdSource.kind, "markdown");
    assert.equal(mdSource.title, "Q3 Architecture Notes");
    assert.equal(mdSource.mimeType, "text/markdown");
    assert.ok((mdSource.keyPoints?.length ?? 0) >= 2);

    await assert.rejects(
      () =>
        extractUserSource({
          kind: "pdf",
          mimeType: "application/pdf",
          dataBase64: `data:application/pdf;base64,${bogusPdfBuf.toString("base64")}`,
        }),
      /Unsupported or invalid binary file format/,
    );

    // 7. End-to-end persistence & SSE sync against InMemoryStore with extractOverride
    const { InMemoryStore } = await import("./firebase");
    const store = new InMemoryStore();
    const userId = "user_byos_test";
    const events: UserSyncEvent[] = [];
    const unsub = subscribeToUserSyncEvents(userId, ev => events.push(ev));

    try {
      const created = await ingestUserSourceToNewResearch({
        store,
        userId,
        input: { kind: "url", url: "https://example.com/solid-state-2026", instructions: "Focus on energy density" },
        extractOverride: async () => ({
          id: "src_primary_1",
          kind: "url",
          title: "Solid-State Batteries in 2026",
          url: "https://example.com/solid-state-2026",
          mimeType: "text/html",
          summary: "Commercial solid-state cells hit 450 Wh/kg in pilot automotive lines in 2026.",
          keyPoints: [
            "450 Wh/kg pack-adjacent cell energy density verified in pilot runs.",
            "10-to-80% fast charge achieved in 11 minutes.",
          ],
          extractedExcerpt: "## Pilot Results\nPilot lines delivered 450 Wh/kg cells with 1,200 cycle retention.",
          wordCount: 14,
          byteSize: 2048,
          addedAt: "2026-12-15T00:00:00.000Z",
        }),
      });

      assert.equal(created.item.kind, "searchQuery");
      assert.equal(created.item.status, "completed");
      assert.equal(created.item.whitePaperId, created.report.id);
      assert.equal(created.item.whitePaperStatus, "completed");
      assert.equal(created.item.whitePaperProgress, 100);
      assert.equal(created.item.userSourceCount, 1);
      assert.equal(created.item.condensedAnswer, created.source.summary);
      assert.equal(created.report.engine, "source-ingestion");
      assert.equal(created.report.originKind, "user_sources");
      assert.equal(created.report.status, "completed");
      assert.equal(created.report.userSources?.length, 1);
      assert.equal(created.report.sources.length, 1);
      assert.equal(created.report.sources[0].uri, "https://example.com/solid-state-2026");
      assert.ok(created.report.markdown.includes("## Executive Summary"));
      assert.ok(created.report.markdown.includes("## Key Takeaways"));
      assert.ok(created.report.markdown.includes("## Extracted Source Content"));
      assert.deepEqual(events.map(e => e.type), ["report_update", "action_upsert", "session_upsert"]);
      const primary = await store.getSession(userId, created.source.id);
      assert.ok(primary);
      assert.notEqual(primary.id, created.item.sessionId);
      assert.deepEqual(primary.actionItemIds, []);
      assert.ok(primary.rawText.includes(created.source.title));
      assert.ok(primary.rawText.includes("Focus on energy density"));
      assert.ok(primary.rawText.includes(created.source.extractedExcerpt));
      assert.equal(primary.wordCount, countWords(primary.rawText));
      assert.equal((await store.searchMemoryMirror(userId, "cycle retention"))[0]?.sessionId, primary.id);
      assert.deepEqual(await store.searchMemoryMirror("another_user", "cycle retention"), []);
      const edited = await store.updateSession(userId, primary.id, {
        rawText: primary.rawText.replace("1,200 cycle", "1,400 cycle"),
      });

      // Attach a second source (YouTube)
      const attached = await attachUserSourceToReport({
        store,
        userId,
        reportId: created.report.id,
        input: { kind: "youtube", url: "https://youtu.be/dQw4w9WgXcQ", instructions: "Find production costs" },
        extractOverride: async () => ({
          id: "src_second_2",
          kind: "youtube",
          title: "Battery Teardown Keynote",
          url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
          mimeType: "video/mp4",
          summary: "Factory teardown reveals dry-electrode manufacturing cuts cathode cost by 19%.",
          keyPoints: ["Dry-electrode coating cuts cathode cost by 19%."],
          extractedExcerpt: "Detailed factory walkthrough confirming dry-electrode line throughput.",
          wordCount: 9,
          addedAt: "2026-12-15T00:05:00.000Z",
        }),
      });

      assert.equal(attached.report.userSources?.length, 2);
      assert.equal(attached.report.sources.length, 2);
      assert.equal(attached.report.originKind, "user_sources");
      assert.ok(attached.report.markdown.includes("## Attached Source: Battery Teardown Keynote"));
      assert.ok(attached.report.wordCount > created.report.wordCount);

      const mirroredItemAfterAttach = await store.getActionItem(userId, created.item.id);
      assert.equal(mirroredItemAfterAttach?.userSourceCount, 2);
      assert.deepEqual(events.slice(3).map(e => e.type), ["report_update", "action_upsert", "session_upsert"]);
      const attachment = await store.getSession(userId, attached.source.id);
      assert.ok(attachment?.rawText.includes("Find production costs"));
      assert.ok(attachment?.rawText.includes(attached.source.extractedExcerpt));
      assert.deepEqual(await store.getSession(userId, primary.id), edited);
      assert.equal((await store.searchMemoryMirror(userId, "throughput"))[0]?.sessionId, attached.source.id);

      // Delete the second source
      const afterDelete = await deleteUserSourceFromReport({
        store,
        userId,
        reportId: created.report.id,
        sourceId: "src_second_2",
      });

      assert.equal(afterDelete.userSources?.length, 1);
      assert.equal(afterDelete.userSources?.[0].id, "src_primary_1");
      assert.ok(!afterDelete.markdown.includes("## Attached Source: Battery Teardown Keynote"));
      assert.ok(afterDelete.markdown.includes("## Executive Summary"));

      const mirroredItemAfterDelete = await store.getActionItem(userId, created.item.id);
      assert.equal(mirroredItemAfterDelete?.userSourceCount, 1);
      assert.deepEqual(events.slice(6).map(e => e.type), ["session_delete", "report_update", "action_upsert"]);
      assert.equal(await store.getSession(userId, attached.source.id), null);
      assert.deepEqual(await store.searchMemoryMirror(userId, "throughput"), []);
      assert.deepEqual(await store.getSession(userId, primary.id), edited);

      // Enforce MAX_SOURCES_PER_REPORT (10)
      for (let i = 2; i <= MAX_SOURCES_PER_REPORT; i++) {
        await attachUserSourceToReport({
          store,
          userId,
          reportId: created.report.id,
          input: { kind: "text", text: `Extra note ${i}` },
          extractOverride: async () => ({
            id: `src_extra_${i}`,
            kind: "text",
            title: `Extra Note ${i}`,
            summary: `Summary for extra note ${i}.`,
            extractedExcerpt: `Body for extra note ${i}.`,
            wordCount: 5,
            addedAt: "2026-12-15T00:10:00.000Z",
          }),
        });
      }
      await assert.rejects(
        () =>
          attachUserSourceToReport({
            store,
            userId,
            reportId: created.report.id,
            input: { kind: "text", text: "11th source should fail" },
            extractOverride: async () => ({
              id: "src_overflow",
              kind: "text",
              title: "Overflow",
              summary: "Overflow",
              extractedExcerpt: "Overflow",
              wordCount: 1,
              addedAt: "2026-12-15T00:11:00.000Z",
            }),
          }),
        new RegExp(`Maximum of ${MAX_SOURCES_PER_REPORT} attached sources`),
      );

      // Verify non-blocking BYOS autoLaunchArtifact: "parallax_story"
      const parallaxLaunchCalls: Array<{ reportId: string; style?: string; visualThemeId?: string }> = [];
      const autoParallax = await ingestUserSourceToNewResearch({
        store,
        userId,
        input: {
          kind: "text",
          text: "Grid-scale thermal storage cuts industrial heat emissions by 62%.",
          title: "Thermal Storage Brief",
          autoLaunchArtifact: "parallax_story",
          visualThemeId: "eclipse_dark",
        },
        extractOverride: async () => ({
          id: "src_pstory_1",
          kind: "text",
          title: "Thermal Storage Brief",
          summary: "Grid-scale thermal storage cuts industrial heat emissions by 62%.",
          extractedExcerpt: "Grid-scale thermal storage cuts industrial heat emissions by 62% across pilot plants.",
          wordCount: 12,
          addedAt: "2026-12-15T00:12:00.000Z",
        }),
        launchParallaxStoryOverride: async launchOpts => {
          parallaxLaunchCalls.push({
            reportId: launchOpts.reportId,
            style: launchOpts.style,
            visualThemeId: launchOpts.visualThemeId,
          });
          return { report: created.report, status: "queued" };
        },
      });
      await new Promise(resolve => setTimeout(resolve, 15));
      assert.equal(autoParallax.item.requestedArtifact, "parallax_story");
      assert.equal(parallaxLaunchCalls.length, 1);
      assert.equal(parallaxLaunchCalls[0].reportId, autoParallax.report.id);
      assert.equal(parallaxLaunchCalls[0].style, autoParallax.report.style);
      assert.equal(parallaxLaunchCalls[0].visualThemeId, "eclipse_dark");

      // Verify attaching a user source to an existing web-research project transitions originKind -> "hybrid"
      const webReport = await store.upsertWhitePaperReport({
        id: "wp_web_existing",
        userId,
        actionItemId: "act_web_existing",
        query: "Grid storage economics",
        title: "Grid Storage Economics",
        abstract: "Utility storage costs declined sharply.",
        markdown: "## 1. Overview\n\nGrid storage reached parity in 2026 [1].",
        sources: [{ uri: "https://example.com/grid-2026", title: "Grid Report" }],
        assets: [],
        style: "consulting",
        engine: "vertex-adk-multi-agent",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount: 250,
        estimatedReadMinutes: 2,
        createdAt: "2026-12-15T00:00:00.000Z",
        updatedAt: "2026-12-15T00:00:00.000Z",
      });
      const attachedToWeb = await attachUserSourceToReport({
        store,
        userId,
        reportId: webReport.id,
        input: { kind: "text", text: "Internal plant telemetry shows 94% round-trip efficiency." },
        extractOverride: async () => ({
          id: "src_internal_1",
          kind: "text",
          title: "Plant Telemetry Memo",
          summary: "Internal plant telemetry shows 94% round-trip efficiency.",
          extractedExcerpt: "Internal plant telemetry shows 94% round-trip efficiency.",
          wordCount: 9,
          addedAt: "2026-12-15T00:15:00.000Z",
        }),
      });
      assert.equal(attachedToWeb.report.originKind, "hybrid");

      // Scans only contribute their extracted text. The original file stays out of memory and SSE.
      const encoded = pngBuf.toString("base64");
      const scan = await attachUserSourceToReport({
        store, userId, reportId: webReport.id,
        input: { kind: "image", dataBase64: encoded },
        extractOverride: async () => ({
          id: "src_scan", kind: "image", title: "Telemetry ".repeat(15), wordCount: 4,
          summary: "Chart", extractedExcerpt: "Nominal capacity 92 MWh.", addedAt: new Date().toISOString(),
        }),
      });
      const scanMemory = await store.getSession(userId, scan.source.id);
      assert.ok(scanMemory && scanMemory.title.length <= 120);
      assert.ok(scanMemory.rawText.includes(scan.source.extractedExcerpt));
      assert.ok(!JSON.stringify(scanMemory).includes(encoded));
      assert.ok(!JSON.stringify(events.at(-1)).includes(encoded));

      // Verify non-blocking BYOS autoLaunchArtifact: "whitepaper" invokes generateWhitePaperVariantForReport
      const wpLaunchCalls: Array<{ reportId: string; style?: string; visualThemeId?: string; instructions?: string }> = [];
      const autoWp = await ingestUserSourceToNewResearch({
        store,
        userId,
        input: {
          kind: "text",
          text: "Private Q4 operating review notes for executive white paper.",
          title: "Q4 Operating Review",
          instructions: "Highlight margin drivers",
          autoLaunchArtifact: "whitepaper",
          visualThemeId: "executive_summary",
        },
        extractOverride: async () => ({
          id: "src_wp_auto_1",
          kind: "text",
          title: "Q4 Operating Review",
          summary: "Private Q4 operating review notes highlighting margin expansion.",
          extractedExcerpt: "Private Q4 operating review notes for executive white paper.",
          wordCount: 10,
          addedAt: "2026-12-15T00:20:00.000Z",
        }),
        launchWhitePaperVariantOverride: async launchOpts => {
          wpLaunchCalls.push({
            reportId: launchOpts.reportId,
            style: launchOpts.style,
            visualThemeId: launchOpts.visualThemeId,
            instructions: launchOpts.instructions,
          });
          return { report: created.report, status: "queued" };
        },
      });
      await new Promise(resolve => setTimeout(resolve, 15));
      assert.equal(autoWp.report.originKind, "user_sources");
      assert.equal(autoWp.item.requestedArtifact, "whitepaper");
      assert.equal(wpLaunchCalls.length, 1);
      assert.equal(wpLaunchCalls[0].reportId, autoWp.report.id);
      assert.equal(wpLaunchCalls[0].style, autoWp.report.style);
      assert.equal(wpLaunchCalls[0].visualThemeId, "executive_summary");
      assert.equal(wpLaunchCalls[0].instructions, "Highlight margin drivers");

      // REL-2: Concurrent attach serialization, MAX_SOURCES_PER_REPORT enforcement under races,
      // deterministic source-ID markdown deletion (duplicate titles + legacy fallback), and URL citation cleanup
      {
        const concReportId = "wp_rel2_conc";
        const concItemId = "act_rel2_conc";
        await store.upsertActionItem({
          id: concItemId,
          userId,
          sessionId: "sess_rel2",
          kind: "searchQuery",
          title: "Concurrency Study",
          notes: "",
          status: "created",
          uncertain: false,
          explicitCommand: true,
          sources: [{ uri: "https://example.com/shared-url", title: "Shared Ref" }],
          createdAt: "2026-12-24T00:00:00.000Z",
          updatedAt: "2026-12-24T00:00:00.000Z",
        });
        await store.upsertWhitePaperReport({
          id: concReportId,
          userId,
          actionItemId: concItemId,
          query: "Concurrency Study",
          title: "Concurrency Study",
          abstract: "Base report",
          markdown: "## Overview\nBase overview text.\n\n## Attached Source: Legacy Notes\n\nLegacy content without marker.",
          sources: [{ uri: "https://example.com/shared-url", title: "Shared Ref" }],
          userSources: [
            {
              id: "src_legacy_0",
              kind: "text",
              title: "Legacy Notes",
              summary: "Legacy summary",
              extractedExcerpt: "Legacy content without marker.",
              wordCount: 4,
              addedAt: "2026-12-24T00:00:00.000Z",
            },
          ],
          assets: [],
          style: "editorial",
          engine: "source-ingestion",
          originKind: "user_sources",
          status: "completed",
          stageLabel: "Complete",
          progressPercent: 100,
          wordCount: 12,
          estimatedReadMinutes: 1,
          createdAt: "2026-12-24T00:00:00.000Z",
          updatedAt: "2026-12-24T00:00:00.000Z",
        });

        // 1. Two concurrent attaches with the EXACT SAME title ("Meeting Notes") must BOTH persist without lost updates
        const [dupA, dupB] = await Promise.all([
          attachUserSourceToReport({
            store,
            userId,
            reportId: concReportId,
            input: { kind: "url", url: "https://example.com/unique-a" },
            extractOverride: async () => {
              await new Promise(r => setTimeout(r, 25));
              return {
                id: "src_dup_a",
                kind: "url",
                title: "Meeting Notes",
                url: "https://example.com/unique-a",
                summary: "Alpha body content",
                extractedExcerpt: "```inline``` span does not open a fence.\nAlpha unique excerpt payload.",
                wordCount: 9,
                addedAt: "2026-12-24T00:01:00.000Z",
              };
            },
          }),
          attachUserSourceToReport({
            store,
            userId,
            reportId: concReportId,
            input: { kind: "url", url: "https://example.com/unique-b" },
            extractOverride: async () => {
              await new Promise(r => setTimeout(r, 10));
              return {
                id: "src_dup_b",
                kind: "url",
                title: "Meeting Notes",
                url: "https://example.com/unique-b",
                summary: "Beta body content",
                extractedExcerpt: "```md\n## Fake Heading Inside Fence\n```\nBeta unique excerpt payload.",
                wordCount: 8,
                addedAt: "2026-12-24T00:01:01.000Z",
              };
            },
          }),
        ]);
        assert.ok(dupA.source.id === "src_dup_a" && dupB.source.id === "src_dup_b");
        const afterConc = (await store.getWhitePaperReport(userId, concReportId))!;
        assert.equal(afterConc.userSources?.length, 3, "Concurrent attaches must not lose updates");
        assert.ok(afterConc.markdown.includes("<!-- meeker-source:src_dup_a -->"));
        assert.ok(afterConc.markdown.includes("<!-- meeker-source:src_dup_b -->"));
        assert.ok(
          afterConc.markdown.includes("\n## Fake Heading Inside Fence\n"),
          "demoteMarkdownHeadings must preserve literal ## headings inside fenced code blocks",
        );
        assert.ok(afterConc.markdown.includes("Alpha unique excerpt payload."));
        assert.ok(afterConc.markdown.includes("Beta unique excerpt payload."));

        // Blank-line-separated marker removes preceding ## Attached Source heading cleanly
        const blankSeparated = removeAttachedSourceSectionFromMarkdown(
          "## Overview\nKeep me.\n\n## Attached Source: Blank Gap\n\n<!-- meeker-source:src_blank_gap -->\n\nDrop me.\n\n## Next\nStill here.",
          "Blank Gap",
          "src_blank_gap",
        );
        assert.ok(!blankSeparated.includes("## Attached Source: Blank Gap"));
        assert.ok(!blankSeparated.includes("Drop me."));
        assert.ok(blankSeparated.includes("Keep me.") && blankSeparated.includes("## Next\nStill here."));

        // 2. Deleting src_dup_b (duplicate title + fenced `## ` heading inside excerpt) removes ONLY src_dup_b and prunes its exclusive URL
        const afterDeleteB = await deleteUserSourceFromReport({
          store,
          userId,
          reportId: concReportId,
          sourceId: "src_dup_b",
        });
        assert.ok(afterDeleteB.markdown.includes("<!-- meeker-source:src_dup_a -->"), "First duplicate-titled source must stay intact");
        assert.ok(afterDeleteB.markdown.includes("Alpha unique excerpt payload."));
        assert.ok(!afterDeleteB.markdown.includes("<!-- meeker-source:src_dup_b -->"));
        assert.ok(!afterDeleteB.markdown.includes("Beta unique excerpt payload."), "Fenced ## inside excerpt must not truncate deletion");
        assert.ok(!afterDeleteB.sources.some(s => s.uri === "https://example.com/unique-b"), "Exclusive deleted URL must be pruned from report.sources");
        assert.ok(afterDeleteB.sources.some(s => s.uri === "https://example.com/unique-a"), "Remaining source URL must stay in report.sources");
        const itemAfterDeleteB = (await store.getActionItem(userId, concItemId))!;
        assert.ok(!(itemAfterDeleteB.sources || []).some(s => s.uri === "https://example.com/unique-b"), "ActionItem sources must also prune deleted URL");

        // 3. Negative control: deleting one of two sources sharing the same URL retains that URL in report.sources
        await attachUserSourceToReport({
          store,
          userId,
          reportId: concReportId,
          input: { kind: "url", url: "https://example.com/shared-two" },
          extractOverride: async () => ({
            id: "src_shared_1",
            kind: "url",
            title: "Shared Link One",
            url: "https://example.com/shared-two",
            summary: "Shared 1",
            extractedExcerpt: "Shared 1 text",
            wordCount: 3,
            addedAt: "2026-12-24T00:02:00.000Z",
          }),
        });
        await attachUserSourceToReport({
          store,
          userId,
          reportId: concReportId,
          input: { kind: "url", url: "https://example.com/shared-two" },
          extractOverride: async () => ({
            id: "src_shared_2",
            kind: "url",
            title: "Shared Link Two",
            url: "https://example.com/shared-two",
            summary: "Shared 2",
            extractedExcerpt: "Shared 2 text",
            wordCount: 3,
            addedAt: "2026-12-24T00:02:01.000Z",
          }),
        });
        const afterSharedDel = await deleteUserSourceFromReport({
          store,
          userId,
          reportId: concReportId,
          sourceId: "src_shared_1",
        });
        assert.ok(afterSharedDel.sources.some(s => s.uri === "https://example.com/shared-two"), "URL still referenced by another userSource must be retained");

        // 4. Legacy unmarked section still deletes cleanly via heading fallback
        const afterLegacyDel = await deleteUserSourceFromReport({
          store,
          userId,
          reportId: concReportId,
          sourceId: "src_legacy_0",
        });
        assert.ok(!afterLegacyDel.markdown.includes("Legacy content without marker."));
        assert.ok(afterLegacyDel.markdown.includes("Base overview text."));

        // 5. Concurrent cap race: report currently has 2 userSources (src_dup_a, src_shared_2); firing MAX_SOURCES_PER_REPORT + 2 concurrent attaches must cap at MAX_SOURCES_PER_REPORT
        const raceResults = await Promise.allSettled(
          Array.from({ length: MAX_SOURCES_PER_REPORT + 2 }, (_, idx) =>
            attachUserSourceToReport({
              store,
              userId,
              reportId: concReportId,
              input: { kind: "text", text: `Concurrent note ${idx}` },
              extractOverride: async () => {
                await new Promise(r => setTimeout(r, 5 + (idx % 4) * 5));
                return {
                  id: `src_race_${idx}`,
                  kind: "text",
                  title: `Race Source ${idx}`,
                  summary: `Race ${idx}`,
                  extractedExcerpt: `Race excerpt ${idx}`,
                  wordCount: 3,
                  addedAt: "2026-12-24T00:03:00.000Z",
                };
              },
            }),
          ),
        );
        const fulfilled = raceResults.filter(r => r.status === "fulfilled");
        const rejected = raceResults.filter(r => r.status === "rejected");
        assert.equal(fulfilled.length, MAX_SOURCES_PER_REPORT - 2, "Exactly remaining slots up to MAX_SOURCES_PER_REPORT should succeed");
        assert.equal(rejected.length, 4, "Overflow concurrent attaches must fail with 400 cap error");
        const finalConc = (await store.getWhitePaperReport(userId, concReportId))!;
        assert.equal(finalConc.userSources?.length, MAX_SOURCES_PER_REPORT);
        assert.equal(reportSourceMutationLocks.size, 0, "Per-report lock map must drain cleanly after settlement");
      }

      // 8. Classroom Ingestion: Hardened OOXML ZIP parser (.pptx + .docx), audio magic bytes, & study_deck auto-launch
      {
        const { buildZipArchive } = await import("./zip-builder");

        // Helper to craft raw (un-sanitized) ZIP buffers for security boundary tests (traversal, absolute, zip-bomb)
        const buildRawUnsafeZip = (
          entries: Array<{ name: string; rawData: Buffer; deflate?: boolean; spoofUncompressedSize?: number }>,
        ): Buffer => {
          const localParts: Buffer[] = [];
          const centralParts: Buffer[] = [];
          let offset = 0;
          for (const e of entries) {
            const nameBuf = Buffer.from(e.name, "utf8");
            const method = e.deflate ? 8 : 0;
            const payload = e.deflate ? zlib.deflateRawSync(e.rawData) : e.rawData;
            const declaredUncompressed = e.spoofUncompressedSize ?? e.rawData.length;

            const lh = Buffer.alloc(30);
            lh.writeUInt32LE(ZIP_LOCAL_FILE_HEADER_SIG, 0);
            lh.writeUInt16LE(20, 4);
            lh.writeUInt16LE(method, 8);
            lh.writeUInt32LE(payload.length, 18);
            lh.writeUInt32LE(declaredUncompressed, 22);
            lh.writeUInt16LE(nameBuf.length, 26);
            localParts.push(lh, nameBuf, payload);

            const ch = Buffer.alloc(46);
            ch.writeUInt32LE(ZIP_CENTRAL_DIR_HEADER_SIG, 0);
            ch.writeUInt16LE(20, 4);
            ch.writeUInt16LE(20, 6);
            ch.writeUInt16LE(method, 10);
            ch.writeUInt32LE(payload.length, 20);
            ch.writeUInt32LE(declaredUncompressed, 24);
            ch.writeUInt16LE(nameBuf.length, 28);
            ch.writeUInt32LE(offset, 42);
            centralParts.push(ch, nameBuf);
            offset += lh.length + nameBuf.length + payload.length;
          }
          const cdSize = centralParts.reduce((s, b) => s + b.length, 0);
          const eocd = Buffer.alloc(22);
          eocd.writeUInt32LE(ZIP_EOCD_SIG, 0);
          eocd.writeUInt16LE(entries.length, 8);
          eocd.writeUInt16LE(entries.length, 10);
          eocd.writeUInt32LE(cdSize, 12);
          eocd.writeUInt32LE(offset, 16);
          return Buffer.concat([...localParts, ...centralParts, eocd]);
        };

        // 8a. Valid synthetic .pptx (2 slides + speaker notes mapped via _rels & numeric fallback + entities)
        const syntheticPptx = buildZipArchive([
          { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
          { name: "ppt/presentation.xml", data: `<?xml version="1.0" encoding="UTF-8"?><p:presentation/>` },
          {
            name: "ppt/slides/slide1.xml",
            data: [
              `<?xml version="1.0" encoding="UTF-8"?>`,
              `<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">`,
              `<p:cSld><p:spTree><p:sp><p:txBody>`,
              `<a:p><a:r><a:t>CHEM 110 &amp; Quantum Orbitals &#x2014; Lecture 4</a:t></a:r></a:p>`,
              `<a:p><a:r><a:t>Energy: E &lt; 0 for bound states</a:t></a:r><a:br/><a:r><a:t>n = 1, 2, 3</a:t></a:r></a:p>`,
              `</p:txBody></p:sp></p:spTree></p:cSld></p:sld>`,
            ].join(""),
          },
          {
            // Explicitly map slide1 -> notesSlide9 via _rels (tests rels resolution over numeric match!)
            name: "ppt/slides/_rels/slide1.xml.rels",
            data: `<?xml version="1.0" encoding="UTF-8"?><Relationships><Relationship Id="rId1" Target="../notesSlides/notesSlide9.xml" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide"/></Relationships>`,
          },
          {
            name: "ppt/notesSlides/notesSlide9.xml",
            data: `<p:notes><a:p><a:r><a:t>Exam 1 hint: memorize Rydberg &amp; de Broglie equations!</a:t></a:r></a:p><a:p><a:fld type="slidenum"><a:t>1</a:t></a:fld></a:p></p:notes>`,
          },
          {
            name: "ppt/slides/slide2.xml",
            data: `<p:sld><a:p><a:r><a:t>Photoelectric Effect</a:t></a:r></a:p><a:p><a:r><a:t>KE_max = h&#x3BD; - &#x3A6;</a:t></a:r></a:p></p:sld>`,
          },
          {
            // Numeric index fallback (no slide2.xml.rels)
            name: "ppt/notesSlides/notesSlide2.xml",
            data: `<p:notes><a:p><a:r><a:t>Work function is metal-specific.</a:t></a:r></a:p></p:notes>`,
          },
          {
            // Slide 10 tests numeric sorting (must come after slide 2, not before!)
            name: "ppt/slides/slide10.xml",
            data: `<p:sld><a:p><a:r><a:t>Summary &amp; Recitation Prep</a:t></a:r></a:p></p:sld>`,
          },
        ]);

        const pptxParsed = extractPptxArchive(syntheticPptx);
        assert.equal(pptxParsed.slideCount, 3);
        assert.equal(pptxParsed.notesCount, 2);
        assert.equal(pptxParsed.slides[0].index, 1);
        assert.ok(pptxParsed.slides[0].text.includes("CHEM 110 & Quantum Orbitals — Lecture 4"));
        assert.ok(pptxParsed.slides[0].text.includes("Energy: E < 0 for bound states\nn = 1, 2, 3"));
        assert.equal(pptxParsed.slides[0].notes, "Exam 1 hint: memorize Rydberg & de Broglie equations!");
        assert.ok(pptxParsed.slides[1].text.includes("KE_max = hν - Φ"));
        assert.equal(pptxParsed.slides[1].notes, "Work function is metal-specific.");
        assert.ok(pptxParsed.slides[2].text.includes("Summary & Recitation Prep"));
        assert.ok(pptxParsed.fullText.includes("## Slide 1\n"));
        assert.ok(pptxParsed.fullText.includes("[Speaker Notes]: Exam 1 hint: memorize Rydberg & de Broglie equations!"));
        assert.ok(pptxParsed.fullText.includes("## Slide 3\nSummary & Recitation Prep"));

        // 8b. Valid synthetic .docx (header + headings + tabs/breaks + Markdown pipe table)
        const syntheticDocx = buildZipArchive([
          { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
          {
            name: "word/header1.xml",
            data: `<w:hdr><w:p><w:r><w:t>CHEM 110 · Fall 2026</w:t></w:r></w:p></w:hdr>`,
          },
          {
            name: "word/document.xml",
            data: [
              `<?xml version="1.0" encoding="UTF-8"?>`,
              `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>`,
              `<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Chemical Principles I Syllabus</w:t></w:r></w:p>`,
              `<w:p><w:r><w:t>Instructor:</w:t><w:tab/><w:t>Dr. Christopher Rumble</w:t><w:br/><w:t>Room: Science 117 &amp; Recitation 103</w:t></w:r></w:p>`,
              `<w:tbl>`,
              `<w:tr><w:tc><w:p><w:r><w:t>Assessment</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Date</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Weight</w:t></w:r></w:p></w:tc></w:tr>`,
              `<w:tr><w:tc><w:p><w:r><w:t>Midterm 1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Oct 14, 2026</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>15%</w:t></w:r></w:p></w:tc></w:tr>`,
              `<w:tr><w:tc><w:p><w:r><w:t>Final Exam</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Dec 15, 2026</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>25%</w:t></w:r></w:p></w:tc></w:tr>`,
              `</w:tbl>`,
              `</w:body></w:document>`,
            ].join(""),
          },
        ]);

        const docxParsed = extractDocxArchive(syntheticDocx);
        assert.equal(docxParsed.paragraphCount, 2);
        assert.equal(docxParsed.tableCount, 1);
        assert.ok(docxParsed.fullText.includes("CHEM 110 · Fall 2026"));
        assert.ok(docxParsed.fullText.includes("# Chemical Principles I Syllabus"));
        assert.ok(docxParsed.fullText.includes("Instructor:\tDr. Christopher Rumble\nRoom: Science 117 & Recitation 103"));
        assert.ok(docxParsed.fullText.includes("| Assessment | Date | Weight |"));
        assert.ok(docxParsed.fullText.includes("| --- | --- | --- |"));
        assert.ok(docxParsed.fullText.includes("| Midterm 1 | Oct 14, 2026 | 15% |"));

        // 8c. Security rejections: path traversal, absolute path, entry cap (>400), zip-bomb (>8MB), & corrupt payloads
        const traversalZip = buildRawUnsafeZip([
          { name: "../evil.xml", rawData: Buffer.from("<x/>") },
          { name: "word/document.xml", rawData: Buffer.from("<w:document><w:body/></w:document>") },
        ]);
        assert.throws(
          () => extractDocxArchive(traversalZip),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /traversal/i.test(err.message),
        );

        const absolutePathZip = buildRawUnsafeZip([
          { name: "/etc/passwd", rawData: Buffer.from("root:x:0:0") },
          { name: "ppt/presentation.xml", rawData: Buffer.from("<p:presentation/>") },
        ]);
        assert.throws(
          () => extractPptxArchive(absolutePathZip),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /Absolute path/i.test(err.message),
        );

        const tooManyEntriesZip = buildRawUnsafeZip(
          Array.from({ length: MAX_ZIP_ENTRIES + 1 }, (_, i) => ({
            name: `ppt/slides/slide${i + 1}.xml`,
            rawData: Buffer.from("<p:sld/>"),
          })),
        );
        assert.throws(
          () => extractPptxArchive(tooManyEntriesZip),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /maximum of 400 entries/i.test(err.message),
        );

        // Deflate zip-bomb: small compressed payload (~9 KB) expanding past 8 MB with spoofed small uncompressedSize
        const zipBombRaw = Buffer.alloc(MAX_ZIP_ENTRY_UNCOMPRESSED_BYTES + 65_536, 0x41);
        const zipBombArchive = buildRawUnsafeZip([
          { name: "word/document.xml", rawData: zipBombRaw, deflate: true, spoofUncompressedSize: 128 },
        ]);
        assert.ok(zipBombArchive.byteLength < 64_000, "Zip-bomb payload should compress tightly");
        assert.throws(
          () => extractDocxArchive(zipBombArchive),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /zip-bomb/i.test(err.message),
        );

        // Multi-entry cumulative zip-bomb: 4 slides x 7 MB (each under 8 MB single-entry cap, total 28 MB > 24 MB XML cap)
        const sevenMbSlide = Buffer.alloc(7 * 1024 * 1024, 0x20);
        const totalCapBombZip = buildRawUnsafeZip([
          { name: "ppt/slides/slide1.xml", rawData: sevenMbSlide, deflate: true },
          { name: "ppt/slides/slide2.xml", rawData: sevenMbSlide, deflate: true },
          { name: "ppt/slides/slide3.xml", rawData: sevenMbSlide, deflate: true },
          { name: "ppt/slides/slide4.xml", rawData: sevenMbSlide, deflate: true },
        ]);
        assert.throws(
          () => extractPptxArchive(totalCapBombZip),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /zip-bomb/i.test(err.message),
        );

        // Empty-slide PPTX must never fail (e.g. image-only lecture slides)
        const emptySlidesPptx = buildZipArchive([
          { name: "ppt/presentation.xml", data: `<p:presentation/>` },
          { name: "ppt/slides/slide1.xml", data: `<p:sld><p:cSld><p:spTree/></p:cSld></p:sld>` },
        ]);
        const emptyPptxParsed = extractPptxArchive(emptySlidesPptx);
        assert.equal(emptyPptxParsed.slideCount, 1);
        assert.equal(emptyPptxParsed.slides[0].text, "");
        const emptyPptxSource = await extractUserSource({
          fileName: "ImageOnlyDeck.pptx",
          dataBase64: emptySlidesPptx.toString("base64"),
        });
        assert.equal(emptyPptxSource.kind, "pptx");
        assert.ok(emptyPptxSource.extractedExcerpt.length > 0);

        assert.throws(
          () => extractPptxArchive(Buffer.from("not a zip archive at all")),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400,
        );
        assert.throws(
          () => extractDocxArchive(syntheticPptx),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400 && /word\/document\.xml/i.test(err.message),
        );

        // 8d. Audio magic-byte validation
        const m4aBuf = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from("ftypM4A "), Buffer.from([0, 0, 0, 0])]);
        const mp3Id3Buf = Buffer.from([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00]);
        const mp3SyncBuf = Buffer.from([0xff, 0xfb, 0x90, 0x64, 0x00, 0x00]);
        const wavBuf = Buffer.concat([Buffer.from("RIFF"), Buffer.from([0x24, 0, 0, 0]), Buffer.from("WAVE"), Buffer.from("fmt ")]);
        const oggBuf = Buffer.from("OggS\x00\x02\x00\x00", "latin1");
        const aacAdtsBuf = Buffer.from([0xff, 0xf1, 0x50, 0x80, 0x02, 0x1f]);
        const webmBuf = Buffer.from([0x1a, 0x45, 0xdf, 0xa3, 0x9f, 0x42]);
        assert.deepEqual(detectAudioSourceMime(m4aBuf, "audio/m4a"), { kind: "audio", mimeType: "audio/mp4" });
        assert.deepEqual(detectAudioSourceMime(mp3Id3Buf), { kind: "audio", mimeType: "audio/mpeg" });
        assert.deepEqual(detectAudioSourceMime(mp3SyncBuf), { kind: "audio", mimeType: "audio/mpeg" });
        assert.deepEqual(detectAudioSourceMime(wavBuf), { kind: "audio", mimeType: "audio/wav" });
        assert.deepEqual(detectAudioSourceMime(oggBuf), { kind: "audio", mimeType: "audio/ogg" });
        assert.deepEqual(detectAudioSourceMime(aacAdtsBuf), { kind: "audio", mimeType: "audio/aac" });
        assert.deepEqual(detectAudioSourceMime(webmBuf), { kind: "audio", mimeType: "audio/webm" });
        assert.equal(detectAudioSourceMime(heicBuf), null, "HEIC ftyp image must never be classified as audio");
        assert.equal(detectAudioSourceMime(pdfBuf), null);
        assert.equal(detectAudioSourceMime(Buffer.from("plain text not audio")), null);

        // 8e. End-to-end extractUserSource for .pptx & .docx (offline safe fallback) + invalid audio rejection
        const extractedPptxSource = await extractUserSource({
          fileName: "CHEM110_Lecture04.pptx",
          mimeType: PPTX_MIME,
          dataBase64: syntheticPptx.toString("base64"),
        });
        assert.equal(extractedPptxSource.kind, "pptx");
        assert.equal(extractedPptxSource.mimeType, PPTX_MIME);
        assert.ok(extractedPptxSource.extractedExcerpt.includes("[Speaker Notes]: Exam 1 hint"));

        const extractedDocxSource = await extractUserSource({
          fileName: "CHEM110_Syllabus.docx",
          dataBase64: syntheticDocx.toString("base64"),
        });
        assert.equal(extractedDocxSource.kind, "docx");
        assert.equal(extractedDocxSource.mimeType, DOCX_MIME);
        assert.ok(extractedDocxSource.extractedExcerpt.includes("| Midterm 1 | Oct 14, 2026 | 15% |"));

        await assert.rejects(
          () =>
            extractUserSource({
              kind: "audio",
              fileName: "fake_lecture.m4a",
              dataBase64: Buffer.from("not valid audio bytes").toString("base64"),
            }),
          (err: unknown) => err instanceof SourceIngestionError && err.statusCode === 400,
        );

        // 8f. Verify autoLaunchArtifact: "study_deck" and optional course metadata on ingestUserSourceToNewResearch
        const studyDeckLaunchCalls: Array<{ reportId: string; subject?: string; visualThemeId?: string }> = [];
        const autoDeck = await ingestUserSourceToNewResearch({
          store,
          userId,
          input: {
            kind: "pptx",
            fileName: "CHEM110_Lecture04.pptx",
            dataBase64: syntheticPptx.toString("base64"),
            autoLaunchArtifact: "study_deck",
            tutorialSubject: "chemistry",
            visualThemeId: "academic_clean",
          },
          collectionName: "CHEM 110 — Chemical Principles I",
          targetDate: "2026-10-14",
          targetDateLabel: "Midterm 1",
          extraTags: ["syllabus", "CHEM 110"],
          launchStudyDeckOverride: async launchOpts => {
            studyDeckLaunchCalls.push({
              reportId: launchOpts.reportId,
              subject: launchOpts.subject,
              visualThemeId: launchOpts.visualThemeId,
            });
          },
        });
        await new Promise(resolve => setTimeout(resolve, 15));
        assert.equal(autoDeck.source.kind, "pptx");
        assert.equal(autoDeck.item.requestedArtifact, "study_deck");
        assert.equal(autoDeck.item.collectionName, "CHEM 110 — Chemical Principles I");
        assert.equal(autoDeck.item.targetDate, "2026-10-14");
        assert.equal(autoDeck.item.targetDateLabel, "Midterm 1");
        assert.ok(autoDeck.item.tags?.includes("CHEM 110"));
        assert.equal(studyDeckLaunchCalls.length, 1);
        assert.equal(studyDeckLaunchCalls[0].reportId, autoDeck.report.id);
        assert.equal(studyDeckLaunchCalls[0].subject, "chemistry");
        assert.equal(studyDeckLaunchCalls[0].visualThemeId, "academic_clean");

        // 8g. SEC-1: Adversarial unclosed-tag O(n) deadline-bounded checks (.docx + .pptx)
        {
          const UNCLOSED_TAG_COUNT = 25_000;
          const MAX_LINEAR_PARSE_MS = 500;

          // (1a) .docx with 25,000 unclosed <w:p> tags inside <w:body> followed by a valid closed paragraph
          const unclosedWpDocx = buildZipArchive([
            { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
            {
              name: "word/document.xml",
              data: `<w:document><w:body>${"<w:p>".repeat(UNCLOSED_TAG_COUNT)}<w:p><w:r><w:t>OK</w:t></w:r></w:p></w:body></w:document>`,
            },
          ]);
          const tDocxUnclosedStart = performance.now();
          const unclosedWpParsed = extractDocxArchive(unclosedWpDocx);
          const docxUnclosedElapsedMs = performance.now() - tDocxUnclosedStart;
          assert.ok(
            docxUnclosedElapsedMs < MAX_LINEAR_PARSE_MS,
            `Expected unclosed <w:p> .docx extraction < ${MAX_LINEAR_PARSE_MS}ms, took ${docxUnclosedElapsedMs.toFixed(1)}ms`,
          );
          assert.equal(unclosedWpParsed.fullText, "OK");
          assert.equal(unclosedWpParsed.paragraphCount, 1);

          // (1b) .pptx with 25,000 unclosed <a:p> + 25,000 unclosed <a:fld type="slidenum"> in slide1,
          // plus 25,000 unclosed <a:fld type="slidenum"> in notesSlide1 (exercises stripSlideNumField: true)
          // and 25,000 unclosed <Relationship in slide2.xml.rels
          const unclosedPptx = buildZipArchive([
            { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
            { name: "ppt/presentation.xml", data: `<p:presentation/>` },
            {
              name: "ppt/slides/slide1.xml",
              data: [
                `<p:sld>`,
                "<a:p>".repeat(UNCLOSED_TAG_COUNT),
                `<a:fld type="slidenum">`.repeat(UNCLOSED_TAG_COUNT),
                `<a:p><a:r><a:t>Slide OK</a:t></a:r></a:p></p:sld>`,
              ].join(""),
            },
            {
              name: "ppt/notesSlides/notesSlide1.xml",
              data: [
                `<p:notes>`,
                `<a:fld type="slidenum">`.repeat(UNCLOSED_TAG_COUNT),
                `<a:p><a:fld type="slidenum"><a:t>99</a:t></a:fld><a:r><a:t>Notes OK</a:t></a:r></a:p></p:notes>`,
              ].join(""),
            },
            {
              name: "ppt/slides/_rels/slide2.xml.rels",
              data: `<Relationships>${"<Relationship ".repeat(UNCLOSED_TAG_COUNT)}`,
            },
            {
              name: "ppt/slides/slide2.xml",
              data: `<p:sld><a:p><a:r><a:t>Slide 2 OK</a:t></a:r></a:p></p:sld>`,
            },
          ]);
          const tPptxUnclosedStart = performance.now();
          const unclosedPptxParsed = extractPptxArchive(unclosedPptx);
          const pptxUnclosedElapsedMs = performance.now() - tPptxUnclosedStart;
          assert.ok(
            pptxUnclosedElapsedMs < MAX_LINEAR_PARSE_MS,
            `Expected unclosed <a:p>/<a:fld> .pptx extraction < ${MAX_LINEAR_PARSE_MS}ms, took ${pptxUnclosedElapsedMs.toFixed(1)}ms`,
          );
          assert.equal(unclosedPptxParsed.slideCount, 2);
          assert.equal(unclosedPptxParsed.slides[0].text, "Slide OK");
          assert.equal(unclosedPptxParsed.slides[0].notes, "Notes OK");
          assert.equal(unclosedPptxParsed.slides[1].text, "Slide 2 OK");

          // (2a) .docx where closed <w:p> wraps 25,000 unclosed <w:pPr> and 25,000 unclosed <w:t> tags before closed <w:t>Tail</w:t>
          const wrappedWordDocx = buildZipArchive([
            { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
            {
              name: "word/document.xml",
              data: [
                `<w:document><w:body>`,
                `<w:p>${"<w:pPr>".repeat(UNCLOSED_TAG_COUNT)}${"<w:t>".repeat(UNCLOSED_TAG_COUNT)}<w:t>Tail</w:t></w:p>`,
                `<w:p>${"<w:pPr>".repeat(UNCLOSED_TAG_COUNT)}<w:pPr><w:pStyle w:val="Heading2"/></w:pPr>${"<w:t>".repeat(UNCLOSED_TAG_COUNT)}<w:t>Headed Tail</w:t></w:p>`,
                `</w:body></w:document>`,
              ].join(""),
            },
          ]);
          const tWrappedDocxStart = performance.now();
          const wrappedDocxParsed = extractDocxArchive(wrappedWordDocx);
          const wrappedDocxElapsedMs = performance.now() - tWrappedDocxStart;
          assert.ok(
            wrappedDocxElapsedMs < MAX_LINEAR_PARSE_MS,
            `Expected wrapped unclosed <w:pPr>/<w:t> .docx extraction < ${MAX_LINEAR_PARSE_MS}ms, took ${wrappedDocxElapsedMs.toFixed(1)}ms`,
          );
          assert.equal(wrappedDocxParsed.paragraphCount, 2);
          assert.equal(wrappedDocxParsed.fullText, "Tail\n\n## Headed Tail");

          // (2b) .pptx where closed <a:p> wraps 25,000 unclosed <a:t> tags before closed <a:t>Tail</a:t>
          const wrappedDrawingPptx = buildZipArchive([
            { name: "[Content_Types].xml", data: `<?xml version="1.0" encoding="UTF-8"?><Types/>` },
            { name: "ppt/presentation.xml", data: `<p:presentation/>` },
            {
              name: "ppt/slides/slide1.xml",
              data: `<p:sld><a:p>${"<a:t>".repeat(UNCLOSED_TAG_COUNT)}<a:t>Tail</a:t></a:p></p:sld>`,
            },
          ]);
          const tWrappedPptxStart = performance.now();
          const wrappedPptxParsed = extractPptxArchive(wrappedDrawingPptx);
          const wrappedPptxElapsedMs = performance.now() - tWrappedPptxStart;
          assert.ok(
            wrappedPptxElapsedMs < MAX_LINEAR_PARSE_MS,
            `Expected wrapped unclosed <a:t> .pptx extraction < ${MAX_LINEAR_PARSE_MS}ms, took ${wrappedPptxElapsedMs.toFixed(1)}ms`,
          );
          assert.equal(wrappedPptxParsed.slides[0].text, "Tail");
        }

        // 8h. SEC-1: XML edge-case & semantic preservation checks
        {
          // Nested matching same-name tags keep the outer match and skip nested inner match
          const nestedMatched = extractTopLevelXmlElements("<w:p><w:p>inner</w:p></w:p>", WORDML_P_TAGS);
          assert.deepEqual(nestedMatched, [
            { tag: "w:p", openTag: "<w:p>", inner: "<w:p>inner</w:p>" },
          ]);

          // Unclosed outer tag does not mask a closed inner target tag
          const unclosedOuter = extractTopLevelXmlElements("<w:p><w:p>ok</w:p>", WORDML_P_TAGS);
          assert.deepEqual(unclosedOuter, [
            { tag: "w:p", openTag: "<w:p>", inner: "ok" },
          ]);

          // Self-closing target tags (<w:p/>, <w:t/>, <a:t/>)
          const selfClosingElems = extractTopLevelXmlElements("<w:p/><w:p>after</w:p>", WORDML_P_TAGS);
          assert.deepEqual(selfClosingElems, [
            { tag: "w:p", openTag: "<w:p/>", inner: "" },
            { tag: "w:p", openTag: "<w:p>", inner: "after" },
          ]);
          assert.equal(
            extractWordMlParagraphText('<w:r><w:t/><w:t xml:space="preserve">Alpha</w:t><w:t xml:space="preserve"/><w:cr/><w:t>Beta</w:t></w:r>'),
            "Alpha\nBeta",
          );
          assert.equal(
            extractDrawingMlParagraphText('<a:r><a:t/><a:t xml:space="preserve">One</a:t><a:tab/><a:t>Two</a:t><a:br><a:rPr lang="en-US"/></a:br><a:t>Three</a:t></a:r>'),
            "One\tTwo\nThree",
          );

          // Attributes containing '>' in single or double quotes
          const quotedGt = extractTopLevelXmlElements('<w:p attr="a>b" other=\'c>d\'>body</w:p>', WORDML_P_TAGS);
          assert.deepEqual(quotedGt, [
            { tag: "w:p", openTag: '<w:p attr="a>b" other=\'c>d\'>', inner: "body" },
          ]);
          assert.equal(
            extractWordMlParagraphText(
              '<w:pPr><w:pStyle w:note="a>b" w:val="Heading3"/></w:pPr><w:r><w:t w:note="1>0">Quoted &gt; Heading</w:t></w:r>',
              { includeHeadingPrefix: true },
            ),
            "### Quoted > Heading",
          );

          // Comments, CDATA, and processing instructions containing fake closing/opening tags
          const commentCdataPi = extractTopLevelXmlElements(
            "<!-- <w:p>fake</w:p> --><w:p><!-- </w:p> --><![CDATA[</w:p>]]><?pi </w:p> ?>ok</w:p>",
            WORDML_P_TAGS,
          );
          assert.deepEqual(commentCdataPi, [
            {
              tag: "w:p",
              openTag: "<w:p>",
              inner: "<!-- </w:p> --><![CDATA[</w:p>]]><?pi </w:p> ?>ok",
            },
          ]);
          assert.equal(
            extractWordMlParagraphText("<!-- <w:t>FAKE</w:t> --><![CDATA[<w:t>NO</w:t>]]><?pi <w:t>NO</w:t> ?><w:r><w:t>Real</w:t></w:r>"),
            "Real",
          );

          // Target tags inside a matched outer block do not leak; unclosed outer block still recovers inner target tags
          const tablePlusPara = extractTopLevelXmlElements(
            "<w:tbl><w:p>inside</w:p></w:tbl><w:p>outside</w:p>",
            WORDML_BLOCK_TAGS,
          );
          assert.deepEqual(tablePlusPara, [
            { tag: "w:tbl", openTag: "<w:tbl>", inner: "<w:p>inside</w:p>" },
            { tag: "w:p", openTag: "<w:p>", inner: "outside" },
          ]);
          const unclosedTablePlusPara = extractTopLevelXmlElements(
            "<w:tbl><w:p>recovered</w:p>",
            WORDML_BLOCK_TAGS,
          );
          assert.deepEqual(unclosedTablePlusPara, [
            { tag: "w:p", openTag: "<w:p>", inner: "recovered" },
          ]);

          // DrawingML slidenum stripping (quoted '>', mixed case, single quotes, preserves non-slidenum fields) + DrawingML GFM tables
          const notesWithEdgeFields = extractDrawingMlXmlText(
            `<p:notes><a:p><a:fld title="x>y" TYPE='SlideNum'><a:t>42</a:t></a:fld><a:fld type="datetime"><a:t>2026-10-14</a:t></a:fld><a:r><a:t> Note</a:t></a:r></a:p></p:notes>`,
            { stripSlideNumField: true },
          );
          assert.equal(notesWithEdgeFields, "2026-10-14 Note");

          const tablePptx = buildZipArchive([
            { name: "ppt/presentation.xml", data: `<p:presentation/>` },
            {
              name: "ppt/slides/slide1.xml",
              data: [
                `<p:sld><a:tbl>`,
                `<a:tr><a:tc><a:p><a:t>Metric</a:t></a:p></a:tc><a:tc><a:p><a:t>Value</a:t></a:p></a:tc></a:tr>`,
                `<a:tr><a:tc><a:p><a:t>Latency</a:t></a:p></a:tc><a:tc><a:p><a:t>&lt;10ms</a:t></a:p></a:tc></a:tr>`,
                `</a:tbl></p:sld>`,
              ].join(""),
            },
          ]);
          const tablePptxParsed = extractPptxArchive(tablePptx);
          assert.ok(tablePptxParsed.slides[0].text.includes("| Metric | Value |"));
          assert.ok(tablePptxParsed.slides[0].text.includes("| Latency | <10ms |"));
        }

        // FUNC-1: Verify MAX_AUDIO_SOURCE_BYTES base64 size aligns with schema & largeJsonParser within Cloud Run 32 MiB ceiling
        const maxAudioB64Chars = base64EncodedLength(MAX_AUDIO_SOURCE_BYTES);
        assert.ok(
          maxAudioB64Chars <= MAX_INGEST_SOURCE_BASE64_CHARS,
          "MAX_AUDIO_SOURCE_BYTES base64 payload must fit inside MAX_INGEST_SOURCE_BASE64_CHARS",
        );
        assert.ok(
          MAX_INGEST_SOURCE_BASE64_CHARS + 200_000 <= LARGE_JSON_BODY_LIMIT_BYTES,
          "MAX_INGEST_SOURCE_BASE64_CHARS plus JSON wrapper/text headroom must fit inside LARGE_JSON_BODY_LIMIT_BYTES",
        );
        assert.ok(
          LARGE_JSON_BODY_LIMIT_BYTES < CLOUD_RUN_HTTP1_MAX_REQUEST_BYTES,
          "LARGE_JSON_BODY_LIMIT_BYTES must stay strictly under Cloud Run's 32 MiB HTTP/1.1 limit",
        );
        assert.ok(
          base64EncodedLength(MAX_USER_SOURCE_BYTES) <= MAX_INGEST_SOURCE_BASE64_CHARS,
          "MAX_USER_SOURCE_BYTES base64 payload must fit inside MAX_INGEST_SOURCE_BASE64_CHARS",
        );
      }
    } finally {
      unsub();
    }

    console.log("source-ingestion self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
