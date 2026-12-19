// Gemini 3.8 Flash TTS service — converts Daily Briefings and Research Reports into
// studio-grade spoken audio (WAV) with natural pacing and bounded LRU caching.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import { GoogleGenAI, Modality } from "@google/genai";
import { normalizeVoiceName, DEFAULT_VOICE_NAME } from "./live-companion";

export const TTS_MODEL = process.env.GEMINI_TTS_MODEL || "gemini-3.8-flash-tts";
export const MAX_TTS_INPUT_CHARS = 3_200;

interface CachedAudio {
  wav: Buffer;
  voiceName: string;
  model: string;
  createdAtMs: number;
}

const MAX_CACHE_ENTRIES = 48;
export const MAX_AUDIO_CACHE_BYTES = 48 * 1024 * 1024; // 48 MiB total cached WAV RAM budget
export const TTS_SYNTHESIS_TIMEOUT_MS = Math.max(
  5_000,
  Number(process.env.TTS_SYNTHESIS_TIMEOUT_MS) || 45_000,
);
const CACHE_TTL_MS = 60 * 60_000;

export class BoundedAudioLruCache {
  private readonly entries = new Map<string, CachedAudio>();
  private totalBytes = 0;

  constructor(
    private readonly maxEntries = MAX_CACHE_ENTRIES,
    private readonly maxBytes = MAX_AUDIO_CACHE_BYTES,
    private readonly ttlMs = CACHE_TTL_MS,
  ) {}

  get size(): number {
    return this.entries.size;
  }

  get bytes(): number {
    return this.totalBytes;
  }

  delete(key: string): void {
    const existing = this.entries.get(key);
    if (!existing) return;
    this.entries.delete(key);
    this.totalBytes = Math.max(0, this.totalBytes - existing.wav.byteLength);
  }

  clear(): void {
    this.entries.clear();
    this.totalBytes = 0;
  }

  get(key: string, nowMs = Date.now()): CachedAudio | null {
    const hit = this.entries.get(key);
    if (!hit) return null;
    if (nowMs - hit.createdAtMs > this.ttlMs) {
      this.delete(key);
      return null;
    }
    // Refresh LRU recency (byte total unchanged)
    this.entries.delete(key);
    this.entries.set(key, hit);
    return hit;
  }

  set(key: string, entry: CachedAudio, nowMs = Date.now()): boolean {
    const entryBytes = entry.wav.byteLength;
    if (entryBytes > this.maxBytes) {
      // Single WAV exceeds entire RAM budget: never cache it, and remove any older version under the same key.
      this.delete(key);
      return false;
    }

    this.delete(key);

    // Opportunistically drop expired entries first if approaching limits
    if (this.entries.size >= this.maxEntries || this.totalBytes + entryBytes > this.maxBytes) {
      for (const [k, v] of [...this.entries.entries()]) {
        if (nowMs - v.createdAtMs > this.ttlMs) {
          this.delete(k);
        }
      }
    }

    // Evict oldest LRU entries until both entry-count and byte budgets are satisfied
    while (
      this.entries.size > 0
      && (this.entries.size >= this.maxEntries || this.totalBytes + entryBytes > this.maxBytes)
    ) {
      const oldest = this.entries.keys().next().value;
      if (oldest !== undefined) this.delete(oldest);
      else break;
    }

    this.entries.set(key, entry);
    this.totalBytes += entryBytes;
    return true;
  }
}

const audioCache = new BoundedAudioLruCache(MAX_CACHE_ENTRIES, MAX_AUDIO_CACHE_BYTES, CACHE_TTL_MS);
const inflightAudio = new Map<string, Promise<CachedAudio>>();

/**
 * Cleans Markdown (figures, headings, links, citations, tables, bold/italic markers, URLs)
 * into clean, natural spoken prose for Gemini 3.8 Flash TTS with zero meta-instructions or tags.
 */
export function prepareSpokenScript(raw: string, maxChars = 1_600): string {
  let text = String(raw || "")
    // Strip fenced code blocks completely
    .replace(/```[\s\S]*?```/g, " ")
    // Strip standalone Markdown image embeds ![Figure 1: ...](assets/...)
    .replace(/!\[[^\]]*\]\([^)]+\)/g, " ")
    // Strip standalone italic figure caption lines (*Figure 1: ...*)
    .replace(/^\s*\*Figure\s+\d+:[^*\n]*\*\s*$/gim, " ")
    // Convert Markdown links [Label](https://...) -> Label
    .replace(/\[([^\]]+)\]\((?:https?:\/\/[^)]+)\)/g, "$1")
    // Strip inline numeric citations like [1], [2][4], [1, 3]
    .replace(/\[\d+(?:\s*,\s*\d+)*\]/g, "")
    // Remove raw URLs
    .replace(/https?:\/\/\S+/g, "")
    // Strip any legacy spoken-pause tags if supplied by older clients
    .replace(/<\s*short\s+pause\s*>/gi, ". ")
    // Remove Markdown table separator rows
    .replace(/^\s*\|?[\s:-]+\|[\s|:-]*$/gm, "")
    // Convert Markdown table pipes into comma pauses
    .replace(/\|/g, ", ")
    // Turn Markdown headings into clean sentence transitions
    .replace(/^\s{0,3}#{1,6}\s+(.+)$/gm, "\n$1.\n")
    // Clean bullet markers
    .replace(/^\s*[-*•]\s+/gm, "")
    // Strip bold/italic/inline-code punctuation
    .replace(/[*_`~>]/g, "")
    // Collapse excess punctuation & whitespace
    .replace(/,\s*,+/g, ",")
    .replace(/\.\s*\.+/g, ".")
    .replace(/\n{2,}/g, "\n\n")
    .replace(/[ \t]+/g, " ")
    .replace(/\n /g, "\n")
    .trim();

  if (text.length > maxChars) {
    const cut = text.slice(0, maxChars);
    const lastPeriod = Math.max(cut.lastIndexOf(". "), cut.lastIndexOf("! "), cut.lastIndexOf("? "));
    text = (lastPeriod > maxChars * 0.6 ? cut.slice(0, lastPeriod + 1) : cut.trim());
  }
  return text;
}

/**
 * Guarantees a valid RIFF/WAV buffer so iOS AVAudioPlayer can play immediately,
 * whether Gemini returns WAV directly or headerless 24kHz mono 16-bit PCM.
 */
export function ensureWavBuffer(raw: Buffer, sampleRate = 24_000, channels = 1): Buffer {
  if (
    raw.length >= 12 &&
    raw.subarray(0, 4).toString("ascii") === "RIFF" &&
    raw.subarray(8, 12).toString("ascii") === "WAVE"
  ) {
    return raw;
  }
  const bitsPerSample = 16;
  const byteRate = sampleRate * channels * (bitsPerSample / 8);
  const blockAlign = channels * (bitsPerSample / 8);
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, 4, "ascii");
  header.writeUInt32LE(36 + raw.length, 4);
  header.write("WAVE", 8, 4, "ascii");
  header.write("fmt ", 12, 4, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20); // PCM
  header.writeUInt16LE(channels, 22);
  header.writeUInt32LE(sampleRate, 24);
  header.writeUInt32LE(byteRate, 28);
  header.writeUInt16LE(blockAlign, 32);
  header.writeUInt16LE(bitsPerSample, 34);
  header.write("data", 36, 4, "ascii");
  header.writeUInt32LE(raw.length, 40);
  return Buffer.concat([header, raw]);
}

/**
 * Extracts raw PCM sample bytes + format metadata from a RIFF/WAV buffer safely
 * (properly scans subchunks instead of assuming a fixed 44-byte offset).
 */
export function extractPcmFromWav(wav: Buffer): { pcm: Buffer; sampleRate: number; channels: number } {
  if (
    wav.length < 44
    || wav.subarray(0, 4).toString("ascii") !== "RIFF"
    || wav.subarray(8, 12).toString("ascii") !== "WAVE"
  ) {
    return { pcm: wav, sampleRate: 24_000, channels: 1 };
  }
  let sampleRate = 24_000;
  let channels = 1;
  let offset = 12;
  while (offset + 8 <= wav.length) {
    const id = wav.subarray(offset, offset + 4).toString("ascii");
    const size = wav.readUInt32LE(offset + 4);
    const dataStart = offset + 8;
    const dataEnd = Math.min(wav.length, dataStart + size);
    if (id === "fmt " && size >= 16 && dataStart + 16 <= wav.length) {
      channels = wav.readUInt16LE(dataStart + 2) || 1;
      sampleRate = wav.readUInt32LE(dataStart + 4) || 24_000;
    } else if (id === "data") {
      return { pcm: wav.subarray(dataStart, dataEnd), sampleRate, channels };
    }
    offset = dataStart + size + (size % 2); // RIFF word-alignment padding
  }
  return { pcm: wav.subarray(44), sampleRate, channels };
}

let cachedTtsClientKey = "";
let cachedTtsClient: GoogleGenAI | null = null;

function resolveTTSGenAIClient(): GoogleGenAI {
  const useVertex = process.env.GOOGLE_GENAI_USE_VERTEXAI !== "false";
  if (useVertex) {
    const project = process.env.GOOGLE_CLOUD_PROJECT || process.env.FIREBASE_PROJECT_ID || "";
    // Gemini 3.8 Flash TTS is served on Vertex AI's global endpoint.
    const location = process.env.GEMINI_TTS_LOCATION || process.env.GOOGLE_CLOUD_LOCATION || "global";
    const key = `vertex|${project}|${location}|${TTS_SYNTHESIS_TIMEOUT_MS}`;
    if (cachedTtsClient && cachedTtsClientKey === key) return cachedTtsClient;
    cachedTtsClientKey = key;
    cachedTtsClient = new GoogleGenAI({
      vertexai: true,
      project,
      location,
      httpOptions: { timeout: TTS_SYNTHESIS_TIMEOUT_MS },
    });
    return cachedTtsClient;
  }
  const apiKey = process.env.GEMINI_API_KEY || "";
  const key = `apikey|${apiKey}|${TTS_SYNTHESIS_TIMEOUT_MS}`;
  if (cachedTtsClient && cachedTtsClientKey === key) return cachedTtsClient;
  cachedTtsClientKey = key;
  cachedTtsClient = new GoogleGenAI({
    apiKey,
    httpOptions: { apiVersion: "v1beta", timeout: TTS_SYNTHESIS_TIMEOUT_MS },
  });
  return cachedTtsClient;
}

function cacheKeyFor(script: string, voiceName: string, style: string): string {
  return crypto.createHash("sha256").update(`${voiceName}|${style}|${script}`).digest("hex");
}

function getCached(key: string): CachedAudio | null {
  return audioCache.get(key);
}

function putCached(key: string, entry: CachedAudio): void {
  audioCache.set(key, entry);
}

async function withBoundedTimeout<T>(
  promise: Promise<T>,
  timeoutMs: number,
  label: string,
): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  // Prevent unhandled rejection if timeout rejects first and the underlying request settles later
  promise.catch(() => {});
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => {
          const timeoutErr = Object.assign(
            new Error(`${label} timed out after ${timeoutMs}ms`),
            { name: "TimeoutError", code: "ETIMEDOUT", isTimeout: true },
          );
          reject(timeoutErr);
        }, timeoutMs);
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

export async function synthesizeSpeechWav(opts: {
  text: string;
  voiceName?: string;
  style?: "briefing" | "research" | "neutral";
  /** Delivery notes belong in speech metadata, never in the verbatim text. */
  delivery?: string;
  /** Optional synthesis timeout override (defaults to TTS_SYNTHESIS_TIMEOUT_MS). */
  timeoutMs?: number;
  /** Optional dependency injection seam for deterministic unit testing. */
  generateContent?: (params: any) => Promise<any>;
}): Promise<{ wav: Buffer; voiceName: string; model: string; cached: boolean; scriptChars: number }> {
  const voiceName = normalizeVoiceName(opts.voiceName || DEFAULT_VOICE_NAME);
  const style = opts.style || "briefing";
  const script = prepareSpokenScript(opts.text);
  if (!script) {
    throw new Error("No speakable text provided.");
  }

  const key = cacheKeyFor(script, voiceName, JSON.stringify([style, opts.delivery]));
  const cached = getCached(key);
  if (cached) {
    return {
      wav: cached.wav,
      voiceName: cached.voiceName,
      model: cached.model,
      cached: true,
      scriptChars: script.length,
    };
  }

  const existingInflight = inflightAudio.get(key);
  if (existingInflight) {
    const joined = await existingInflight;
    return {
      wav: joined.wav,
      voiceName: joined.voiceName,
      model: joined.model,
      cached: true,
      scriptChars: script.length,
    };
  }

  const timeoutMs = Math.max(10, Math.floor(opts.timeoutMs ?? TTS_SYNTHESIS_TIMEOUT_MS));

  // IMPORTANT: gemini-3.8-flash-tts is a pure text-to-speech model — NEVER prepend style
  // instructions like "Speak like a..." into `contents`, or the model reads them aloud!
  const synthPromise = (async (): Promise<CachedAudio> => {
    const requestParams = {
      model: TTS_MODEL,
      contents: opts.delivery
        ? [{ role: "user", parts: [{ text: script, speechMetadata: { style: opts.delivery } }] }]
        : script,
      config: {
        responseModalities: [Modality.AUDIO],
        speechConfig: {
          voiceConfig: {
            prebuiltVoiceConfig: {
              voiceName,
            },
          },
        },
      },
    };
    const generate = opts.generateContent
      ? () => opts.generateContent!(requestParams)
      : () => resolveTTSGenAIClient().models.generateContent(requestParams);

    const response = await withBoundedTimeout(
      Promise.resolve().then(generate),
      timeoutMs,
      `TTS synthesis (${TTS_MODEL})`,
    );

    const parts = response.candidates?.[0]?.content?.parts || [];
    const audioPart = parts.find((p: any) => p.inlineData?.data && (p.inlineData.mimeType || "").startsWith("audio/"));
    if (!audioPart?.inlineData?.data) {
      throw new Error(`TTS model ${TTS_MODEL} returned no audio bytes.`);
    }

    const rawBuf = Buffer.from(audioPart.inlineData.data, "base64");
    const mime = audioPart.inlineData.mimeType || "";
    const rateMatch = mime.match(/rate=(\d+)/i);
    const sampleRate = rateMatch ? Number(rateMatch[1]) : 24_000;
    const wav = ensureWavBuffer(rawBuf, sampleRate, 1);

    const entry: CachedAudio = {
      wav,
      voiceName,
      model: TTS_MODEL,
      createdAtMs: Date.now(),
    };
    putCached(key, entry);
    return entry;
  })();

  inflightAudio.set(key, synthPromise);
  try {
    const result = await synthPromise;
    return {
      wav: result.wav,
      voiceName: result.voiceName,
      model: result.model,
      cached: false,
      scriptChars: script.length,
    };
  } finally {
    if (inflightAudio.get(key) === synthPromise) {
      inflightAudio.delete(key);
    }
  }
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const cleaned = prepareSpokenScript(
      "## Overview\n\nCheck [SmartEX](https://smart-ex.jp) for **¥28,340** tickets [1][2].\n\n![Figure 1: Prices](assets/fig-1.svg)\n*Figure 1: Rail prices.*\n\n| Option | Cost |\n| --- | --- |\n| JR Pass | ¥50,000 |\n",
    );
    assert.ok(!cleaned.includes("https://"));
    assert.ok(!cleaned.includes("**"));
    assert.ok(!cleaned.includes("[1]"));
    assert.ok(!cleaned.includes("assets/fig-1.svg"));
    assert.ok(!cleaned.includes("<short pause>"));
    assert.ok(!cleaned.toLowerCase().includes("speak like"));
    assert.ok(cleaned.includes("SmartEX"));

    const pcm = Buffer.alloc(480, 0);
    const wav = ensureWavBuffer(pcm, 24_000, 1);
    assert.equal(wav.length, 44 + 480);
    assert.equal(wav.subarray(0, 4).toString("ascii"), "RIFF");
    assert.equal(wav.subarray(8, 12).toString("ascii"), "WAVE");
    assert.equal(wav.readUInt32LE(24), 24_000);
    // Passing an already-wrapped WAV must pass through untouched
    assert.equal(ensureWavBuffer(wav).length, wav.length);

    // Byte-budget LRU cache eviction & oversized WAV skip
    const now = Date.now();
    const budgetCache = new BoundedAudioLruCache(10, 1_000, 60_000);
    const makeEntry = (bytes: number): CachedAudio => ({
      wav: Buffer.alloc(bytes, 1),
      voiceName: DEFAULT_VOICE_NAME,
      model: TTS_MODEL,
      createdAtMs: now,
    });
    assert.equal(budgetCache.set("a", makeEntry(400), now), true);
    assert.equal(budgetCache.set("b", makeEntry(400), now), true);
    assert.equal(budgetCache.bytes, 800);
    // Access "a" to refresh its LRU recency so "b" is evicted next
    assert.ok(budgetCache.get("a", now));
    assert.equal(budgetCache.set("c", makeEntry(400), now), true);
    assert.equal(budgetCache.bytes, 800);
    assert.ok(budgetCache.get("a", now));
    assert.equal(budgetCache.get("b", now), null);
    assert.ok(budgetCache.get("c", now));
    // Single WAV larger than total budget must be skipped without clearing existing entries
    assert.equal(budgetCache.set("huge", makeEntry(1_500), now), false);
    assert.equal(budgetCache.get("huge", now), null);
    assert.equal(budgetCache.bytes, 800);
    assert.equal(budgetCache.size, 2);

    // Bounded timeout on synthesizeSpeechWav must reject stalled calls and clean up inflightAudio
    const uniqueScript = `Timeout test script ${Date.now()}`;
    await assert.rejects(
      synthesizeSpeechWav({
        text: uniqueScript,
        timeoutMs: 30,
        generateContent: () => new Promise(() => {}), // hangs forever
      }),
      /timed out after 30ms/,
    );
    assert.equal(inflightAudio.size, 0);

    // Immediately retrying the same script after timeout must NOT hang on a stale inflight entry
    const recovered = await synthesizeSpeechWav({
      text: uniqueScript,
      timeoutMs: 500,
      generateContent: async () => ({
        candidates: [{
          content: {
            parts: [{
              inlineData: {
                mimeType: "audio/L16;rate=24000",
                data: Buffer.alloc(160, 0).toString("base64"),
              },
            }],
          },
        }],
      }),
    });
    assert.equal(recovered.cached, false);
    assert.equal(recovered.wav.length, 44 + 160);
    assert.equal(inflightAudio.size, 0);

    // Second call hits cache
    const cachedHit = await synthesizeSpeechWav({
      text: uniqueScript,
      timeoutMs: 500,
      generateContent: async () => {
        throw new Error("should not be called on cache hit");
      },
    });
    assert.equal(cachedHit.cached, true);
    audioCache.clear();

    console.log("tts.ts: all checks passed!");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
