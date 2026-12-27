// Meeker v2.6.0 "Bring Your Own Sources" (BYOS) ingestion service.
// Securely ingests URLs, YouTube videos, PDFs, images, text, and Markdown into
// completed Research Items + WhitePaperReports (ready for White Paper Upgrade,
// Google Slides, Google Sheets, Infographics, Podcasts, and Video Overviews),
// or attaches additional sources to existing reports with ironclad SSRF & magic-byte guards.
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
import { cleanJsonString, safeSeg } from "../utils/server-utils";

export const MAX_USER_SOURCE_BYTES = 18 * 1024 * 1024;
export const MAX_SOURCES_PER_REPORT = 25;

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

function decodeBase64Payload(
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
  kind: "url" | "text" | "markdown";
  text: string;
  hintTitle?: string;
  url?: string;
  instructions?: string;
  fallback: StructuredExtraction;
}): Promise<StructuredExtraction> {
  const focusLine = params.instructions?.trim()
    ? `User focus / instructions: ${cleanSingleLine(params.instructions, 400)}`
    : "";

  const prompt = [
    `You are Meeker's research ingestion analyst processing a user-provided ${formatSourceKindLabel(params.kind)}.`,
    params.url ? `Source URL: ${params.url}` : "",
    params.hintTitle ? `Hint Title: ${params.hintTitle}` : "",
    focusLine,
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
    const lowerMime = (input.mimeType || "").split(";")[0].trim().toLowerCase();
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

export async function ingestUserSourceToNewResearch(opts: {
  store: DataStore;
  userId: string;
  input: IngestSourceInput;
  autoLaunchArtifact?: SourceAutoLaunchArtifact;
  visualThemeId?: string;
  googleAccessToken?: string;
  publicBaseUrl?: string;
  extractOverride?: (input: IngestSourceInput) => Promise<UserSourceAttachment>;
  launchParallaxStoryOverride?: typeof generateParallaxStoryForReport;
  launchWhitePaperVariantOverride?: typeof generateWhitePaperVariantForReport;
}): Promise<{ item: ActionItemRecord; report: WhitePaperReport; source: UserSourceAttachment }> {
  const { store, userId, input, extractOverride } = opts;
  const rawSource = extractOverride ? await extractOverride(input) : await extractUserSource(input);
  let source = normalizeSourceAttachment(rawSource);
  const autoLaunchArtifact = opts.autoLaunchArtifact ?? input.autoLaunchArtifact;
  const visualThemeId = (opts.visualThemeId ?? input.visualThemeId)?.trim() || undefined;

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
    tags: ["source", source.kind],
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
        } else if (autoLaunchArtifact === "slides" && cleanToken) {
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
        } else if (autoLaunchArtifact === "sheet" && cleanToken) {
          const { startGoogleSheetJob } = await import("./sheets-studio");
          await startGoogleSheetJob({
            store,
            userId,
            reportId: report.id,
            googleAccessToken: cleanToken,
            style: report.style,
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
    const baseMarkdown = (existing.markdown || "").trimEnd();
    const nextMarkdown = baseMarkdown ? `${baseMarkdown}\n\n${attachedSection}` : attachedSection;
    const nextWordCount = Math.max(1, countWords(nextMarkdown));
    const nextReadMinutes = Math.max(1, Math.ceil(nextWordCount / 220));
    const nextUserSources = [...currentSources, source];
    const nextGroundingSources = mergeGroundingSources(existing.sources || [], source);
    const existingIsUserSourcesOnly =
      existing.originKind === "user_sources"
      || (!existing.originKind && (existing.engine === "source-ingestion" || existing.engine === "byos-source-ingest"));
    const nextOriginKind: ProjectOriginKind = existingIsUserSourcesOnly
      ? "user_sources"
      : (existing.originKind === "web_research" || existing.originKind === "hybrid" || (existing.sources?.length ?? 0) > 0)
        ? "hybrid"
        : "user_sources";
    const now = new Date().toISOString();

    const persistedReport = await store.upsertWhitePaperReport({
      ...existing,
      originKind: nextOriginKind,
      markdown: nextMarkdown,
      sources: nextGroundingSources,
      userSources: nextUserSources,
      wordCount: nextWordCount,
      estimatedReadMinutes: nextReadMinutes,
      updatedAt: now,
    });

    let persistedItem: ActionItemRecord | null = null;
    if (existing.actionItemId) {
      persistedItem = await store.updateActionItem(userId, existing.actionItemId, {
        userSourceCount: nextUserSources.length,
        whitePaperWordCount: nextWordCount,
        detailedAnswer: nextMarkdown,
        sources: nextGroundingSources,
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

      const nextUserSources = currentSources.filter(s => s.id !== sourceId);
      const nextMarkdown = removeAttachedSourceSectionFromMarkdown(
        existing.markdown || "",
        target.title,
        target.id,
      );
      const nextGroundingSources = pruneDeletedSourceFromGroundingSources(
        existing.sources || [],
        nextUserSources,
        target,
      );
      const nextWordCount = Math.max(1, countWords(nextMarkdown));
      const nextReadMinutes = Math.max(1, Math.ceil(nextWordCount / 220));
      const now = new Date().toISOString();

      const persistedReport = await store.upsertWhitePaperReport({
        ...existing,
        markdown: nextMarkdown,
        sources: nextGroundingSources,
        userSources: nextUserSources,
        wordCount: nextWordCount,
        estimatedReadMinutes: nextReadMinutes,
        updatedAt: now,
      });

      let persistedItem: ActionItemRecord | null = null;
      if (existing.actionItemId) {
        persistedItem = await store.updateActionItem(userId, existing.actionItemId, {
          userSourceCount: nextUserSources.length,
          whitePaperWordCount: nextWordCount,
          detailedAnswer: nextMarkdown,
          sources: nextGroundingSources,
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
    } finally {
      unsub();
    }

    console.log("source-ingestion self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
