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

export interface CloudSttV1Word {
  word?: string;
  speakerTag?: number | string;
  speakerLabel?: string;
  startTime?: string | number;
  startOffset?: string | number;
  endTime?: string | number;
  endOffset?: string | number;
  confidence?: number;
}

export interface CloudSttV1Alternative {
  transcript?: string;
  confidence?: number;
  words?: CloudSttV1Word[];
}

export interface CloudSttV1ResultItem {
  alternatives?: CloudSttV1Alternative[];
  channelTag?: number | string;
  resultEndTime?: string | number;
  languageCode?: string;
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

function buildSpeakerTurns(
  words: DiarizedWord[],
  options?: { alwaysPrefixSpeaker?: boolean },
): { text: string; turns: SpeakerTurn[]; words: DiarizedWord[] } {
  if (!words?.length) return { text: "", turns: [], words: [] };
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

export function groupWordsIntoSpeakerTurns(
  words: DiarizedWord[],
  options?: { alwaysPrefixSpeaker?: boolean },
): { text: string; turns: SpeakerTurn[]; words: DiarizedWord[] } {
  if (!words?.length) return { text: "", turns: [], words: [] };
  return buildSpeakerTurns(smoothSpeakerFlickers(words), options);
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
const CUMULATIVE_TIME_TOLERANCE_MS = 50;

function parseChannelTag(raw?: number | string): number | undefined {
  if (typeof raw === "number") return Number.isInteger(raw) && raw > 0 ? raw : undefined;
  if (typeof raw === "string") {
    const trimmed = raw.trim();
    if (/^\d+$/.test(trimmed)) {
      const n = Number(trimmed);
      return Number.isSafeInteger(n) && n > 0 ? n : undefined;
    }
  }
  return undefined;
}

function hasExplicitSpeakerTag(w: CloudSttV1Word): boolean {
  if (typeof w.speakerTag === "number") return Number.isFinite(w.speakerTag) && w.speakerTag > 0;
  if (typeof w.speakerTag === "string" && /^\d+$/.test(w.speakerTag.trim())) return Number(w.speakerTag.trim()) > 0;
  return Boolean(typeof w.speakerLabel === "string" && w.speakerLabel.trim());
}

function normalizeWordToken(word?: string): string {
  return String(word ?? "")
    .trim()
    .toLowerCase()
    .replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "");
}

function coversWordSequence(earlierWords: CloudSttV1Word[], lastWords: CloudSttV1Word[]): boolean {
  const earlierTokens = earlierWords.map(w => normalizeWordToken(w.word)).filter(Boolean);
  if (!earlierTokens.length) return false;
  const lastTokens = lastWords.map(w => normalizeWordToken(w.word)).filter(Boolean);
  if (lastTokens.length < earlierTokens.length) return false;
  let ei = 0;
  for (const tok of lastTokens) {
    if (tok === earlierTokens[ei]) {
      ei++;
      if (ei === earlierTokens.length) return true;
    }
  }
  return false;
}

function wordTimeRange(words: CloudSttV1Word[]): { startMs: number; endMs: number } | undefined {
  let minStart = Number.POSITIVE_INFINITY;
  let maxEnd = Number.NEGATIVE_INFINITY;
  for (const w of words) {
    const start = parseOffsetMs(w.startTime ?? w.startOffset);
    const end = parseOffsetMs(w.endTime ?? w.endOffset) ?? start;
    if (start !== undefined && start < minStart) minStart = start;
    if (end !== undefined && end > maxEnd) maxEnd = end;
  }
  if (!Number.isFinite(minStart) || !Number.isFinite(maxEnd)) return undefined;
  return { startMs: minStart, endMs: maxEnd };
}

function isCumulativeChannelResult(
  earlierAlts: Array<{ words: CloudSttV1Word[] }>,
  lastAlt: { words: CloudSttV1Word[] },
): boolean {
  const lastWords = lastAlt.words.filter(w => Boolean(w?.word));
  if (!lastWords.some(hasExplicitSpeakerTag)) return false;

  const earlierWordLists = earlierAlts.map(a => a.words.filter(w => Boolean(w?.word)));
  const earlierWords = earlierWordLists.flat();
  if (!earlierWords.length) return true;

  const earlierRange = wordTimeRange(earlierWords);
  const lastRange = wordTimeRange(lastWords);

  if (earlierRange && lastRange) {
    const coversTime =
      lastRange.startMs <= earlierRange.startMs + CUMULATIVE_TIME_TOLERANCE_MS
      && lastRange.endMs + CUMULATIVE_TIME_TOLERANCE_MS >= earlierRange.endMs;
    if (!coversTime) return false;

    const maxEarlierLen = Math.max(...earlierWordLists.map(list => list.length));
    const coversAllWords =
      (lastWords.length >= earlierWords.length && coversWordSequence(earlierWords, lastWords))
      || (lastWords.length >= maxEarlierLen && earlierWordLists.every(list => !list.length || coversWordSequence(list, lastWords)));
    return coversAllWords || (!earlierWords.some(hasExplicitSpeakerTag) && lastWords.length >= earlierWords.length);
  }

  return lastWords.length >= earlierWords.length && coversWordSequence(earlierWords, lastWords);
}

function compareSpeakerLabels(a: string, b: string): number {
  const am = a.match(/^Speaker\s+(\d+)$/);
  const bm = b.match(/^Speaker\s+(\d+)$/);
  if (am && bm) return Number(am[1]) - Number(bm[1]);
  if (am) return -1;
  if (bm) return 1;
  return a.localeCompare(b);
}

function toDiarizedWord(w: CloudSttV1Word, speaker?: string): DiarizedWord {
  const rawSpeaker =
    (typeof w.speakerTag === "number" ? (w.speakerTag > 0 ? w.speakerTag : undefined) : undefined)
    ?? (typeof w.speakerTag === "string" && w.speakerTag.trim() && w.speakerTag.trim() !== "0" ? w.speakerTag : undefined)
    ?? w.speakerLabel;
  return {
    word: w.word!,
    speaker: speaker ?? formatSpeakerTag(rawSpeaker),
    startMs: parseOffsetMs(w.startTime ?? w.startOffset),
    endMs: parseOffsetMs(w.endTime ?? w.endOffset),
    confidence: w.confidence,
  };
}

export function parseCloudSttV1Results(
  rawResults: CloudSttV1ResultItem[] | undefined | null,
  options: CloudSttOptions = {},
): CloudSttResult {
  const results = Array.isArray(rawResults) ? rawResults.filter(Boolean) : [];
  const prefix = options.enableDiarization !== false;

  const explicitChannelTags = new Set<number>();
  for (const r of results) {
    const ch = parseChannelTag(r.channelTag);
    if (ch !== undefined) explicitChannelTags.add(ch);
  }
  const isMultiChannel = explicitChannelTags.size > 1;

  if (!isMultiChannel) {
    const last = results.at(-1)?.alternatives?.[0];
    const alts = last?.words?.length
      ? [last]
      : results.map(r => r.alternatives?.[0]).filter((a): a is CloudSttV1Alternative => Boolean(a));
    const words: DiarizedWord[] = alts.flatMap(a =>
      (a.words || [])
        .filter(w => typeof w?.word === "string" && w.word.length > 0)
        .map(w => toDiarizedWord(w)),
    );
    if (!words.length) {
      const raw = results
        .map(r => r.alternatives?.[0]?.transcript?.trim())
        .filter((t): t is string => Boolean(t))
        .join(" ")
        .trim();
      return {
        text: prefix && raw ? `Speaker 1: ${raw}` : raw,
        speakerTurns: raw ? [{ speaker: "Speaker 1", text: raw, words: [] }] : [],
        words: [],
        speakerCount: raw ? 1 : 0,
        provider: "google_cloud_stt",
      };
    }
    const { text, turns, words: diarized } = groupWordsIntoSpeakerTurns(words, { alwaysPrefixSpeaker: prefix });
    return {
      text,
      speakerTurns: turns,
      words: diarized,
      speakerCount: new Set(diarized.map(w => w.speaker)).size,
      provider: "google_cloud_stt",
    };
  }

  // Multi-channel: retain per-channel words without dropping earlier channels,
  // avoid speakerTag collisions across physical tracks, and interleave chronologically.
  const resultsByChannel = new Map<number, CloudSttV1ResultItem[]>();
  for (const r of results) {
    const ch = parseChannelTag(r.channelTag) ?? 1;
    const bucket = resultsByChannel.get(ch);
    if (bucket) bucket.push(r);
    else resultsByChannel.set(ch, [r]);
  }

  const sortedChannels = [...resultsByChannel.keys()].sort((a, b) => a - b);
  const perChannelWords = new Map<number, Array<{ word: DiarizedWord; originalIndex: number }>>();
  let nextOriginalIndex = 0;

  for (const ch of sortedChannels) {
    const channelResults = resultsByChannel.get(ch) || [];
    const wordAlts = channelResults
      .map(r => r.alternatives?.[0])
      .filter((a): a is CloudSttV1Alternative & { words: CloudSttV1Word[] } =>
        Boolean(a && Array.isArray(a.words) && a.words.some(w => typeof w?.word === "string" && w.word.length > 0)),
      );
    if (!wordAlts.length) continue;

    const selectedAlts = wordAlts.length > 1 && isCumulativeChannelResult(wordAlts.slice(0, -1), wordAlts[wordAlts.length - 1])
      ? [wordAlts[wordAlts.length - 1]]
      : wordAlts;

    const rawChannelEntries: Array<{ word: DiarizedWord; originalIndex: number }> = [];
    for (const alt of selectedAlts) {
      for (const w of alt.words) {
        if (typeof w?.word !== "string" || !w.word.length) continue;
        rawChannelEntries.push({
          word: toDiarizedWord(w),
          originalIndex: nextOriginalIndex++,
        });
      }
    }
    if (!rawChannelEntries.length) continue;

    rawChannelEntries.sort((a, b) => {
      const aStart = a.word.startMs ?? Number.POSITIVE_INFINITY;
      const bStart = b.word.startMs ?? Number.POSITIVE_INFINITY;
      if (aStart !== bStart) return aStart < bStart ? -1 : 1;
      return a.originalIndex - b.originalIndex;
    });

    // Smooth acoustic flickers strictly within each physical channel before cross-channel interleaving.
    const smoothed = smoothSpeakerFlickers(rawChannelEntries.map(e => e.word));
    perChannelWords.set(
      ch,
      rawChannelEntries.map((e, i) => ({ word: smoothed[i], originalIndex: e.originalIndex })),
    );
  }

  const activeWordChannels = [...perChannelWords.keys()].sort((a, b) => a - b);
  if (!activeWordChannels.length) {
    const fallbackTurns: SpeakerTurn[] = [];
    for (const r of results) {
      const transcript = r.alternatives?.[0]?.transcript?.trim();
      if (!transcript) continue;
      const ch = parseChannelTag(r.channelTag) ?? 1;
      const speaker = formatSpeakerTag(ch);
      const lastTurn = fallbackTurns[fallbackTurns.length - 1];
      if (lastTurn?.speaker === speaker) {
        lastTurn.text = `${lastTurn.text} ${transcript}`.trim();
      } else {
        fallbackTurns.push({ speaker, text: transcript, words: [] });
      }
    }
    if (!fallbackTurns.length) {
      return { text: "", speakerTurns: [], words: [], speakerCount: 0, provider: "google_cloud_stt" };
    }
    const speakerCount = new Set(fallbackTurns.map(t => t.speaker)).size;
    const multi = fallbackTurns.length > 1 && speakerCount > 1;
    const text = multi || prefix
      ? fallbackTurns.map(t => `${t.speaker}: ${t.text}`).join("\n\n")
      : fallbackTurns.map(t => t.text).join(" ").trim();
    return {
      text,
      speakerTurns: fallbackTurns,
      words: [],
      speakerCount,
      provider: "google_cloud_stt",
    };
  }

  const usedSpeakerLabels = new Set<string>(activeWordChannels.map(ch => formatSpeakerTag(ch)));
  let nextExtraSpeakerNum = Math.max(...activeWordChannels) + 1;
  const interleavedEntries: Array<{ word: DiarizedWord; channelTag: number; originalIndex: number }> = [];

  for (const ch of activeWordChannels) {
    const entries = perChannelWords.get(ch)!;
    const distinctIntra = [...new Set(entries.map(e => e.word.speaker || "Speaker 1"))].sort(compareSpeakerLabels);
    const channelSpeakerMap = new Map<string, string>();
    distinctIntra.forEach((intra, idx) => {
      const isNumericSpeaker = /^Speaker\s+\d+$/.test(intra);
      if (idx === 0) {
        if (!isNumericSpeaker && !usedSpeakerLabels.has(intra)) {
          channelSpeakerMap.set(intra, intra);
          usedSpeakerLabels.add(intra);
        } else {
          channelSpeakerMap.set(intra, formatSpeakerTag(ch));
        }
      } else if (!isNumericSpeaker && !usedSpeakerLabels.has(intra)) {
        channelSpeakerMap.set(intra, intra);
        usedSpeakerLabels.add(intra);
      } else {
        let candidate = `Speaker ${nextExtraSpeakerNum++}`;
        while (usedSpeakerLabels.has(candidate)) {
          candidate = `Speaker ${nextExtraSpeakerNum++}`;
        }
        usedSpeakerLabels.add(candidate);
        channelSpeakerMap.set(intra, candidate);
      }
    });

    for (const entry of entries) {
      const mappedSpeaker = channelSpeakerMap.get(entry.word.speaker || "Speaker 1") || formatSpeakerTag(ch);
      interleavedEntries.push({
        word: mappedSpeaker === entry.word.speaker ? entry.word : { ...entry.word, speaker: mappedSpeaker },
        channelTag: ch,
        originalIndex: entry.originalIndex,
      });
    }
  }

  interleavedEntries.sort((a, b) => {
    const aStart = a.word.startMs ?? Number.POSITIVE_INFINITY;
    const bStart = b.word.startMs ?? Number.POSITIVE_INFINITY;
    if (aStart !== bStart) return aStart < bStart ? -1 : 1;
    if (a.channelTag !== b.channelTag) return a.channelTag - b.channelTag;
    return a.originalIndex - b.originalIndex;
  });

  const interleavedWords = interleavedEntries.map(e => e.word);
  const { text, turns, words: diarized } = buildSpeakerTurns(interleavedWords, { alwaysPrefixSpeaker: prefix });
  return {
    text,
    speakerTurns: turns,
    words: diarized,
    speakerCount: new Set(diarized.map(w => w.speaker)).size,
    provider: "google_cloud_stt",
  };
}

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
  const data = (await response.json()) as { results?: CloudSttV1ResultItem[] } | null | undefined;
  return parseCloudSttV1Results(data?.results || [], effectiveOptions);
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

  // 1. Stereo multi-channel: collision avoidance (both channels speakerTag: 1) + chronological interleaving + overlap preservation
  const stereoColliding = parseCloudSttV1Results([
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Hey team ready",
        words: [
          { word: "Hey", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 },
          { word: "team", startTime: "0.5s", endTime: "0.9s", speakerTag: 1 },
          { word: "ready", startTime: "1.5s", endTime: "2.0s", speakerTag: 1 },
        ],
      }],
    },
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Yes totally",
        words: [
          { word: "Yes", startTime: "1.0s", endTime: "1.4s", speakerTag: 1 },
          { word: "totally", startTime: "2.2s", endTime: "3.0s", speakerTag: 1 },
        ],
      }],
    },
  ]);
  assert.equal(stereoColliding.speakerCount, 2);
  assert.deepEqual(stereoColliding.words.map(w => w.word), ["Hey", "team", "Yes", "ready", "totally"]);
  assert.deepEqual(stereoColliding.words.map(w => w.speaker), ["Speaker 1", "Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2"]);
  assert.equal(
    stereoColliding.text,
    "Speaker 1: Hey team\n\nSpeaker 2: Yes\n\nSpeaker 1: ready\n\nSpeaker 2: totally",
  );

  // 2. Stereo multi-channel with omitted speakerTag + deterministic tie-breaking by (startMs, channelTag, originalIndex)
  const stereoUntaggedTies = parseCloudSttV1Results([
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Right tie",
        words: [
          { word: "Right", startTime: "1.0s", endTime: "1.4s" },
          { word: "tie", startTime: "1.0s", endTime: "1.6s" },
        ],
      }],
    },
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Left first",
        words: [
          { word: "Left", startTime: "1.0s", endTime: "1.3s" },
          { word: "first", startTime: "1.0s", endTime: "1.5s" },
        ],
      }],
    },
  ], { enableDiarization: true });
  assert.equal(stereoUntaggedTies.speakerCount, 2);
  assert.deepEqual(stereoUntaggedTies.words.map(w => w.word), ["Left", "first", "Right", "tie"]);
  assert.deepEqual(stereoUntaggedTies.words.map(w => w.speaker), ["Speaker 1", "Speaker 1", "Speaker 2", "Speaker 2"]);

  // 3. Stereo cumulative-per-channel: retains both channels without duplicating earlier partial utterances
  const stereoCumulative = parseCloudSttV1Results([
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Good",
        words: [{ word: "Good", startTime: "0.0s", endTime: "0.4s" }],
      }],
    },
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Good morning",
        words: [
          { word: "Good", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 },
          { word: "morning", startTime: "0.5s", endTime: "1.0s", speakerTag: 1 },
        ],
      }],
    },
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Hi",
        words: [{ word: "Hi", startTime: "0.8s", endTime: "1.1s" }],
      }],
    },
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Hi there",
        words: [
          { word: "Hi", startTime: "0.8s", endTime: "1.1s", speakerTag: 1 },
          { word: "there", startTime: "1.2s", endTime: "1.8s", speakerTag: 1 },
        ],
      }],
    },
  ], { enableDiarization: true });
  assert.equal(stereoCumulative.speakerCount, 2);
  assert.deepEqual(stereoCumulative.words.map(w => w.word), ["Good", "morning", "Hi", "there"]);
  assert.equal(stereoCumulative.text, "Speaker 1: Good morning\n\nSpeaker 2: Hi there");

  // 4. Stereo disjoint multi-utterance: two disjoint utterances on channel 1 + one on channel 2 (even with speakerTag: 1)
  const stereoDisjoint = parseCloudSttV1Results([
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Good morning",
        words: [
          { word: "Good", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 },
          { word: "morning", startTime: "0.5s", endTime: "1.0s", speakerTag: 1 },
        ],
      }],
    },
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Let's ship today",
        words: [
          { word: "Let's", startTime: "2.5s", endTime: "2.9s", speakerTag: 1 },
          { word: "ship", startTime: "3.0s", endTime: "3.4s", speakerTag: 1 },
          { word: "today", startTime: "3.5s", endTime: "4.0s", speakerTag: 1 },
        ],
      }],
    },
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Sounds great",
        words: [
          { word: "Sounds", startTime: "1.2s", endTime: "1.5s", speakerTag: 1 },
          { word: "great", startTime: "1.6s", endTime: "2.0s", speakerTag: 1 },
        ],
      }],
    },
  ]);
  assert.equal(stereoDisjoint.speakerCount, 2);
  assert.deepEqual(stereoDisjoint.words.map(w => w.word), ["Good", "morning", "Sounds", "great", "Let's", "ship", "today"]);
  assert.deepEqual(stereoDisjoint.speakerTurns.map(t => `${t.speaker}: ${t.text}`), [
    "Speaker 1: Good morning",
    "Speaker 2: Sounds great",
    "Speaker 1: Let's ship today",
  ]);

  // 5. Multi-channel with multiple intra-channel speakers (e.g. local mic on ch 1, two remote speakers on ch 2)
  const stereoMultiIntra = parseCloudSttV1Results([
    {
      channelTag: 1,
      alternatives: [{
        transcript: "Local",
        words: [{ word: "Local", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 }],
      }],
    },
    {
      channelTag: 2,
      alternatives: [{
        transcript: "Alice Bob",
        words: [
          { word: "Alice", startTime: "0.6s", endTime: "1.0s", speakerTag: 1 },
          { word: "Bob", startTime: "1.5s", endTime: "2.0s", speakerTag: 2 },
        ],
      }],
    },
  ]);
  assert.equal(stereoMultiIntra.speakerCount, 3);
  assert.deepEqual(stereoMultiIntra.words.map(w => w.speaker), ["Speaker 1", "Speaker 2", "Speaker 3"]);

  // 6. Multi-channel empty-words transcript fallback attributes each channel by channelTag
  const stereoEmptyWords = parseCloudSttV1Results([
    { channelTag: 1, alternatives: [{ transcript: "Left channel speaking.", words: [] }] },
    { channelTag: 2, alternatives: [{ transcript: "Right channel replying.", words: [] }] },
  ]);
  assert.equal(stereoEmptyWords.words.length, 0);
  assert.equal(stereoEmptyWords.speakerCount, 2);
  assert.deepEqual(stereoEmptyWords.speakerTurns, [
    { speaker: "Speaker 1", text: "Left channel speaking.", words: [] },
    { speaker: "Speaker 2", text: "Right channel replying.", words: [] },
  ]);
  assert.equal(stereoEmptyWords.text, "Speaker 1: Left channel speaking.\n\nSpeaker 2: Right channel replying.");

  // 7. Single-channel cumulative diarization: selects final cumulative result without duplicating earlier partial
  const singleChannelCumulative = parseCloudSttV1Results([
    {
      alternatives: [{
        transcript: "hello",
        words: [{ word: "hello", startTime: "0.0s", endTime: "0.4s" }],
      }],
    },
    {
      alternatives: [{
        transcript: "hello world",
        words: [
          { word: "hello", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 },
          { word: "world", startTime: "0.8s", endTime: "1.2s", speakerTag: 2 },
        ],
      }],
    },
  ], { enableDiarization: true });
  assert.equal(singleChannelCumulative.words.length, 2);
  assert.equal(singleChannelCumulative.speakerCount, 2);
  assert.deepEqual(singleChannelCumulative.speakerTurns.map(t => `${t.speaker}: ${t.text}`), [
    "Speaker 1: hello",
    "Speaker 2: world",
  ]);
  assert.equal(singleChannelCumulative.text, "Speaker 1: hello\n\nSpeaker 2: world");

  // 8. Speaker-prefix default aligns with buildV1Config (omitted => true, explicit false => omit prefix)
  const singleSpeakerWordsFixture: CloudSttV1ResultItem[] = [
    {
      alternatives: [{
        transcript: "Let us ship Friday",
        words: [
          { word: "Let", startTime: "0.0s", endTime: "0.2s", speakerTag: 1 },
          { word: "us", startTime: "0.2s", endTime: "0.4s", speakerTag: 1 },
          { word: "ship", startTime: "0.4s", endTime: "0.7s", speakerTag: 1 },
          { word: "Friday", startTime: "0.7s", endTime: "1.1s", speakerTag: 1 },
        ],
      }],
    },
  ];
  assert.equal(parseCloudSttV1Results(singleSpeakerWordsFixture, {}).text, "Speaker 1: Let us ship Friday");
  assert.equal(parseCloudSttV1Results(singleSpeakerWordsFixture, { enableDiarization: false }).text, "Let us ship Friday");

  const singleSpeakerNoWordsFixture: CloudSttV1ResultItem[] = [
    { alternatives: [{ transcript: "Let us ship Friday", words: [] }] },
  ];
  assert.equal(parseCloudSttV1Results(singleSpeakerNoWordsFixture, {}).text, "Speaker 1: Let us ship Friday");
  assert.equal(parseCloudSttV1Results(singleSpeakerNoWordsFixture, { enableDiarization: false }).text, "Let us ship Friday");

  // 9. Single distinct channelTag (channelTag: 1 only) preserves single-channel cumulative diarization
  const singleExplicitChannelCumulative = parseCloudSttV1Results([
    {
      channelTag: 1,
      alternatives: [{
        transcript: "hello",
        words: [{ word: "hello", startTime: "0.0s", endTime: "0.4s" }],
      }],
    },
    {
      channelTag: 1,
      alternatives: [{
        transcript: "hello world",
        words: [
          { word: "hello", startTime: "0.0s", endTime: "0.4s", speakerTag: 1 },
          { word: "world", startTime: "0.8s", endTime: "1.2s", speakerTag: 2 },
        ],
      }],
    },
  ]);
  assert.equal(singleExplicitChannelCumulative.words.length, 2);
  assert.equal(singleExplicitChannelCumulative.text, "Speaker 1: hello\n\nSpeaker 2: world");

  // 10. Empty results response returns canonical empty CloudSttResult
  assert.deepEqual(parseCloudSttV1Results([]), {
    text: "",
    speakerTurns: [],
    words: [],
    speakerCount: 0,
    provider: "google_cloud_stt",
  });

  console.log("cloud-stt self-check ✓");
}
