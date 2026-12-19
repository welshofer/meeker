// Google Cloud Speech-to-Text provider with acoustic speaker diarization + flicker smoothing.
// Extended for iOS native audio formats (wav/linear16, flac, mp4/m4a fallback via Gemini multimodal).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

export interface DiarizedWord {
  word: string;
  speaker: string;
  startMs?: number;
  endMs?: number;
  confidence?: number;
}

export interface SpeakerTurn {
  speaker: string;
  text: string;
  startMs?: number;
  endMs?: number;
  words: DiarizedWord[];
}

export const DEFAULT_MAX_SPEAKERS = 1;

export interface CloudSttOptions {
  mimeType?: string;
  enableDiarization?: boolean;
  minSpeakers?: number;
  maxSpeakers?: number;
  languageCode?: string;
  audioChannelCount?: number;
}

export interface CloudSttResult {
  text: string;
  speakerTurns: SpeakerTurn[];
  words: DiarizedWord[];
  speakerCount: number;
  provider: "google_cloud_stt";
}

export function parseOffsetMs(offset?: string | number): number | undefined {
  if (typeof offset === "number") return Math.round(offset * 1000);
  const match = offset?.match(/^([\d.]+)\s*s?$/);
  return match ? Math.round(parseFloat(match[1]) * 1000) : undefined;
}

const FLICKER_MAX_WORDS = 2;
const FLICKER_MAX_GAP_MS = 200;

function gapMs(a: DiarizedWord, b: DiarizedWord): number | undefined {
  const end = a?.endMs ?? a?.startMs, start = b?.startMs;
  return end === undefined || start === undefined ? undefined : Math.max(0, start - end);
}

export function smoothSpeakerFlickers(words: DiarizedWord[]): DiarizedWord[] {
  if (!words || words.length < 3) return words;
  const runs: { speaker: string; from: number; to: number }[] = [];
  for (let i = 0; i < words.length; i++) {
    const speaker = words[i].speaker || "Speaker 1";
    const last = runs[runs.length - 1];
    if (last && last.speaker === speaker) last.to = i + 1;
    else runs.push({ speaker, from: i, to: i + 1 });
  }
  let out: DiarizedWord[] | null = null;
  for (let r = 1; r < runs.length - 1; r++) {
    const run = runs[r];
    const prevSpeaker = runs[r - 1].speaker;
    const next = runs[r + 1];
    if (prevSpeaker !== next.speaker) continue;
    if (run.to - run.from > FLICKER_MAX_WORDS) continue;
    const gapBefore = gapMs(words[run.from - 1], words[run.from]);
    const gapAfter = gapMs(words[run.to - 1], words[run.to]);
    if (gapBefore === undefined || gapAfter === undefined) continue;
    if (gapBefore > FLICKER_MAX_GAP_MS || gapAfter > FLICKER_MAX_GAP_MS) continue;
    out ??= words.slice();
    for (let i = run.from; i < run.to; i++) out[i] = { ...out[i], speaker: prevSpeaker };
    run.speaker = prevSpeaker;
  }
  return out ?? words;
}

export function groupWordsIntoSpeakerTurns(
  words: DiarizedWord[],
  options?: { alwaysPrefixSpeaker?: boolean },
): { text: string; turns: SpeakerTurn[]; words: DiarizedWord[] } {
  if (!words?.length) return { text: "", turns: [], words: [] };
  words = smoothSpeakerFlickers(words);
  const turns: SpeakerTurn[] = [];
  for (const w of words) {
    const speaker = w.speaker || "Speaker 1";
    const last = turns[turns.length - 1];
    if (last?.speaker === speaker) last.words.push(w);
    else turns.push({ speaker, text: "", startMs: w.startMs, words: [w] });
  }
  for (const t of turns) {
    const end = t.words[t.words.length - 1];
    t.text = t.words.map(w => w.word).join(" ").trim();
    t.endMs = end.endMs ?? end.startMs;
  }
  const multi = turns.length > 1 && new Set(turns.map(t => t.speaker)).size > 1;
  const text = multi || options?.alwaysPrefixSpeaker
    ? turns.map(t => `${t.speaker}: ${t.text}`).join("\n\n")
    : turns.map(t => t.text).join(" ").trim();
  return { text, turns, words };
}

export function formatSpeakerTag(rawLabel?: string | number): string {
  const str = String(rawLabel ?? "").trim();
  return !str ? "Speaker 1" : /^\d+$/.test(str) ? `Speaker ${str}` : str;
}

const ENCODINGS: [RegExp, string, number?][] = [
  [/webm/, "WEBM_OPUS", 48000],
  [/ogg|opus/, "OGG_OPUS", 48000],
  [/wav|linear16|pcm/, "LINEAR16"],
  [/mp3/, "MP3"],
  [/flac/, "FLAC"],
];

export function buildV1Config(options: CloudSttOptions) {
  const enableDiarization = options.enableDiarization !== false;
  const minSpeakerCount = Math.max(1, options.minSpeakers ?? 1);
  const maxSpeakerCount = Math.max(minSpeakerCount, options.maxSpeakers ?? DEFAULT_MAX_SPEAKERS);
  const [, encoding, sampleRateHertz] = ENCODINGS.find(([re]) => re.test((options.mimeType || "").toLowerCase())) ?? [];
  return {
    languageCode: options.languageCode || "en-US",
    enableAutomaticPunctuation: true,
    enableWordTimeOffsets: true,
    ...(encoding ? { encoding, sampleRateHertz } : {}),
    ...((options.audioChannelCount ?? 1) > 1
      ? { audioChannelCount: options.audioChannelCount, ...(enableDiarization ? { enableSeparateRecognitionPerChannel: true } : {}) }
      : {}),
    diarizationConfig: enableDiarization ? { enableSpeakerDiarization: true, minSpeakerCount, maxSpeakerCount } : undefined,
  };
}

let cachedCloudSttAuth: {
  getClient: () => Promise<{ getAccessToken: () => Promise<string | { token?: string | null }> }>;
  getProjectId: () => Promise<string>;
} | null = null;

async function getGoogleAuthClient(): Promise<{ token: string; projectId: string }> {
  if (!cachedCloudSttAuth) {
    const { GoogleAuth } = await import("google-auth-library");
    cachedCloudSttAuth = new GoogleAuth({ scopes: ["https://www.googleapis.com/auth/cloud-platform"] });
  }
  const res = await (await cachedCloudSttAuth.getClient()).getAccessToken();
  const token = typeof res === "string" ? res : res.token;
  const projectId =
    process.env.GOOGLE_CLOUD_PROJECT
    || process.env.GCP_PROJECT
    || (await cachedCloudSttAuth.getProjectId().catch(() => null));
  if (!token || !projectId) throw new Error("GCP ADC credentials / GOOGLE_CLOUD_PROJECT required for Cloud STT.");
  return { token, projectId };
}

/** Inspects a RIFF/WAVE header (first ~128 bytes) to extract channel count without decoding the whole audio payload. */
function detectWavChannelCountFromBase64(cleanAudioBase64: string): number | undefined {
  const prefix = cleanAudioBase64.slice(0, 176); // >= 128 decoded bytes
  if (prefix.length < 60) return undefined;
  const header = Buffer.from(prefix, "base64");
  if (
    header.length < 24
    || header.subarray(0, 4).toString("ascii") !== "RIFF"
    || header.subarray(8, 12).toString("ascii") !== "WAVE"
  ) {
    return undefined;
  }
  let offset = 12;
  while (offset + 8 <= header.length) {
    const id = header.subarray(offset, offset + 4).toString("ascii");
    const size = header.readUInt32LE(offset + 4);
    const dataStart = offset + 8;
    if (id === "fmt " && size >= 4 && dataStart + 4 <= header.length) {
      const ch = header.readUInt16LE(dataStart + 2);
      return ch >= 1 && ch <= 8 ? ch : undefined;
    }
    offset = dataStart + size + (size % 2);
  }
  return undefined;
}

const CLOUD_STT_TIMEOUT_MS = Number(process.env.CLOUD_STT_TIMEOUT_MS) || 30_000;

export async function transcribeWithCloudStt(audioBase64: string, options: CloudSttOptions = {}): Promise<CloudSttResult> {
  const { token, projectId } = await getGoogleAuthClient();
  const cleanAudio = audioBase64.replace(/^data:audio\/[^;]+;base64,/, "");
  let effectiveOptions = options;
  if (options.audioChannelCount === undefined && /wav|linear16|pcm/i.test(options.mimeType || "audio/wav")) {
    const detectedChannels = detectWavChannelCountFromBase64(cleanAudio);
    if (detectedChannels && detectedChannels > 1) {
      effectiveOptions = { ...options, audioChannelCount: detectedChannels };
    }
  }
  const config = buildV1Config(effectiveOptions);
  const response = await fetch("https://speech.googleapis.com/v1/speech:recognize", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}`, "x-goog-user-project": projectId },
    body: JSON.stringify({ config, audio: { content: cleanAudio } }),
    signal: AbortSignal.timeout(CLOUD_STT_TIMEOUT_MS),
  });
  if (!response.ok) throw new Error(`Google Cloud STT API error (${response.status}): ${await response.text()}`);
  const data: any = await response.json();
  const results: any[] = data.results || [];
  const last = results.at(-1)?.alternatives?.[0];
  const alts = last?.words?.length ? [last] : results.map((r: any) => r.alternatives?.[0]).filter(Boolean);
  const words: DiarizedWord[] = alts.flatMap((a: any) => (a.words || []).map((w: any) => ({
    word: w.word,
    speaker: formatSpeakerTag(w.speakerTag || w.speakerLabel),
    startMs: parseOffsetMs(w.startTime ?? w.startOffset),
    endMs: parseOffsetMs(w.endTime ?? w.endOffset),
    confidence: w.confidence,
  })));
  const prefix = Boolean(options.enableDiarization);
  if (!words.length) {
    const raw = results.map((r: any) => r.alternatives?.[0]?.transcript).filter(Boolean).join(" ").trim();
    return {
      text: prefix && raw ? `Speaker 1: ${raw}` : raw,
      speakerTurns: raw ? [{ speaker: "Speaker 1", text: raw, words: [] }] : [],
      words: [],
      speakerCount: raw ? 1 : 0,
      provider: "google_cloud_stt",
    };
  }
  const { text, turns, words: diarized } = groupWordsIntoSpeakerTurns(words, { alwaysPrefixSpeaker: prefix });
  return { text, speakerTurns: turns, words: diarized, speakerCount: new Set(diarized.map(w => w.speaker)).size, provider: "google_cloud_stt" };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const flicker: DiarizedWord[] = [
    { word: "so", speaker: "Speaker 1", startMs: 0, endMs: 300 },
    { word: "then", speaker: "Speaker 1", startMs: 350, endMs: 600 },
    { word: "we", speaker: "Speaker 2", startMs: 650, endMs: 800 },
    { word: "ship", speaker: "Speaker 1", startMs: 850, endMs: 1200 },
  ];
  assert.equal(groupWordsIntoSpeakerTurns(flicker).turns.length, 1);
  assert.equal(buildV1Config({ mimeType: "audio/wav" }).encoding, "LINEAR16");
  console.log("cloud-stt self-check ✓");
}
