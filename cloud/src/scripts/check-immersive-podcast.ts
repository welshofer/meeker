// Exercise the SDK request shape, preview, job, storage and cache without credentials.
// Only the Gemini transport is stubbed. The actual WAV mixer and AAC encoder run.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { setTimeout as wait } from "node:timers/promises";
import { InMemoryStore } from "../services/firebase";
import { ImmersiveSettingsSchema } from "../services/immersive-podcast";
import { ensureWavBuffer } from "../services/tts";
import { FULL_AUDIO_ASSET_ID, previewImmersivePodcast, startFullWhitePaperAudioJob } from "../services/whitepaper-extras";

const store = new InMemoryStore();
const userId = "audio-test";
const reportId = "wp_river";
const immersive = ImmersiveSettingsSchema.parse({
  cast: [
    { voiceName: "Kore", personality: "analytical", accent: "british" },
    { voiceName: "Puck", personality: "curious", accent: "natural" },
    { voiceName: "Aoede", personality: "warm", accent: "natural" },
  ],
  language: "spanish", pace: "relaxed", effects: true, music: "ambient", instructions: "Discuss the river first.",
});
for (const invalid of [
  { cast: [] }, { cast: [immersive.cast[0], immersive.cast[0]] }, { cast: [...immersive.cast, immersive.cast[0]] },
  { music: "random" }, { pace: "fastest" }, { instructions: "x".repeat(601) },
]) assert.equal(ImmersiveSettingsSchema.safeParse({ ...immersive, ...invalid }).success, false);

const opts = {
  userId, reportId, store, immersive, format: "immersive" as const, podcastStyle: "educational" as const,
  signal: new AbortController().signal,
  fallbackReport: { title: "River study", markdown: "The river is five miles long." },
};

process.env.GOOGLE_GENAI_USE_VERTEXAI = "false";
process.env.GEMINI_API_KEY = "test-only";
const calls: Array<{ voice: string; text: string; style: string }> = [];
const prompts: string[] = [];
const pcm = new Int16Array(24_000 * 7);
for (let i = 0; i < pcm.length; i++) pcm[i] = Math.sin(i * 2 * Math.PI * 240 / 24_000) * 8_000;
const data = ensureWavBuffer(Buffer.from(pcm.buffer)).toString("base64");
const originalFetch = globalThis.fetch;
globalThis.fetch = async (input, init) => {
  const request = new Request(input, init);
  const body = await request.json() as {
    generationConfig: { speechConfig?: { voiceConfig: { prebuiltVoiceConfig: { voiceName: string } } } };
    contents: Array<{ parts: Array<{ text: string; speechMetadata: { style: string } }> }>;
  };
  const config = body.generationConfig;
  const part = body.contents[0].parts[0];
  const response = (value: unknown) => Response.json({ candidates: [{ content: { role: "model", parts: [value] } }] });
  if (config.speechConfig) {
    const { voiceName } = config.speechConfig.voiceConfig.prebuiltVoiceConfig;
    calls.push({ voice: voiceName, text: part.text, style: part.speechMetadata.style });
    return response({ inlineData: { data, mimeType: "audio/wav" } });
  }
  prompts.push(part.text);
  if (part.text.includes("invalid-script")) return response({ text: "{}" });
  const turns = Array.from({ length: 9 }, (_, index) => ({
    speaker: ["Host", "Cohost", "Guest"][index % 3],
    text: `[music] El río recorre cinco millas. Parte ${index}. [1] https://example.org`,
    transition: index === 2,
  }));
  return response({ text: JSON.stringify({ mood: "bright", turns }) });
};

async function completed() {
  for (let attempt = 0; attempt < 200; attempt++) {
    const report = await store.getWhitePaperReport(userId, reportId);
    assert.notEqual(report?.fullAudioStatus, "failed", report?.fullAudioError);
    if (report?.fullAudioStatus === "completed") return report;
    await wait(50);
  }
  throw new Error("Audio job did not finish.");
}

try {
  const sample = await previewImmersivePodcast(opts);
  assert.equal(sample.durationSeconds, 30);
  assert.equal(sample.mimeType, "audio/mp4");
  const seconds = Number(execFileSync("ffprobe", [
    "-v", "error", "-count_packets", "-show_entries", "format=duration", "-of", "csv=p=0", "pipe:0",
  ], { input: sample.data }).toString());
  assert.ok(Math.abs(seconds - 30) < 0.05, `Expected a 30-second M4A, got ${seconds}`);
  assert.equal(await store.getWhitePaperReport(userId, reportId), null);
  assert.equal(await store.getWhitePaperAssetBlob(userId, reportId, FULL_AUDIO_ASSET_ID), null);
  assert.match(prompts[0], /river is five miles/);
  assert.match(prompts[0], /Discuss the river first/);
  assert.equal(calls.length, 4);
  assert.deepEqual(new Set(calls.map(c => c.voice)), new Set(["Aoede", "Kore", "Puck"]));
  assert.match(calls.find(c => c.voice === "Kore")!.style, /analytical.*relaxed.*spanish.*british/);
  assert.ok(calls.every(c => !/music|\[1\]|https|british/.test(c.text)));

  assert.equal((await startFullWhitePaperAudioJob(opts)).fullAudioStatus, "queued");
  const full = await completed();
  assert.equal(prompts.length, 1, "The approved preview script should be reused");
  assert.equal(calls.length, 9, "Opening turns should use the TTS cache");
  assert.deepEqual(full.fullAudioImmersive, immersive);
  assert.equal(full.fullAudioFormat, "immersive");
  assert.equal(full.fullAudioVoiceName, "Kore");
  assert.equal(full.fullAudioCohostVoiceName, "Puck");
  assert.ok(full.fullAudioDurationSeconds! > 60);
  assert.match(full.fullAudioFileName!, /-immersive-.*\.m4a$/);
  assert.ok(full.fullAudioAssetId && full.fullAudioAssetId.startsWith("audio-aud_"));
  assert.equal(full.audioVariants?.length, 1);
  assert.ok(full.audioVariants?.[0].transcriptAssetId);
  const savedTranscript = await store.getWhitePaperAssetBlob(userId, reportId, full.audioVariants![0].transcriptAssetId!);
  assert.ok(savedTranscript && savedTranscript.data.byteLength > 20);
  const parsedTranscript = JSON.parse(savedTranscript.data.toString("utf8"));
  assert.equal(parsedTranscript.turns.length, 9);
  assert.ok(parsedTranscript.chapters.length >= 2);
  const saved = await store.getWhitePaperAssetBlob(userId, reportId, full.fullAudioAssetId);
  assert.ok(saved && saved.data.length > sample.data.length);
  assert.equal((await startFullWhitePaperAudioJob(opts)).fullAudioStatus, "completed");

  const changed = structuredClone(immersive);
  changed.cast[0].accent = "australian";
  const edited = await previewImmersivePodcast({ ...opts, immersive: changed });
  assert.equal(edited.durationSeconds, 30);
  assert.equal(calls.filter(c => c.style.includes("australian")).length, 2);
  await assert.rejects(previewImmersivePodcast({
    ...opts, immersive: { ...immersive, instructions: "invalid-script" },
  }), /Could not write/);
  assert.deepEqual(await store.getWhitePaperReport(userId, reportId), full);
  assert.deepEqual(await store.getWhitePaperAssetBlob(userId, reportId, full.fullAudioAssetId), saved);
  assert.equal((await startFullWhitePaperAudioJob({ ...opts, immersive: changed })).fullAudioStatus, "queued");
  const replacement = await completed();
  assert.notEqual(full.fullAudioFileName, replacement.fullAudioFileName);
  assert.deepEqual(replacement.fullAudioImmersive, changed);
  assert.equal(replacement.audioVariants?.length, 2, "Multi-variant audio studio preserves prior editions");
  assert.deepEqual(await store.getWhitePaperAssetBlob(userId, reportId, full.fullAudioAssetId), saved);
  // An immediate change during an active render must supersede the old run.
  const first = await startFullWhitePaperAudioJob({ ...opts, force: true });
  const final = await startFullWhitePaperAudioJob({
    ...opts, immersive: { ...immersive, effects: false, music: "off" }, force: true,
  });
  const latest = await completed();
  assert.notEqual(first.fullAudioRunId, final.fullAudioRunId);
  assert.equal(latest.fullAudioRunId, final.fullAudioRunId);
  assert.equal(latest.fullAudioImmersive?.music, "off");
  assert.equal(latest.fullAudioImmersive?.effects, false);
  console.log("Immersive podcast checks passed (30-second AAC, preview isolation, cast, caching, full render and replacement)");
} finally {
  globalThis.fetch = originalFetch;
}
