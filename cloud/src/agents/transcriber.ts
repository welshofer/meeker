// Proofread pass: indexes tokens for the LLM proofreader, parses corrections/flags/deletions,
// and applies deterministic disfluency & phrase-restart guards.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { Correction, Word } from "../types";
import { applyCorrections, cleanJsonString } from "../utils/server-utils";

type Token = { text: string; start: number; end: number };

const tokenize = (text: string): Token[] =>
  [...text.matchAll(/\S+/g)].map(m => ({ text: m[0], start: m.index!, end: m.index! + m[0].length }));

export const PROOFREAD_CORRECT_INSTRUCTION = `You are a transcription proofreader for spoken brain-dumps. Each word is indexed from 0.
This is raw speech-to-text: restore capitalization and sentence-ending punctuation on every call. Put each fix in "corrections":
- Capitalize the first word of every sentence, and every standalone "i".
- End every clearly finished sentence with a period or question mark attached to its LAST word. Leave an unfinished trailing clause unpunctuated.
- Add a comma only at an unambiguous clause break.
Route each suspect word to EXACTLY ONE of three actions:
1. CORRECT — an OBVIOUS typo or grammatical slip ("tomorow"->"tomorrow", "she dont"->"she doesn't"). Put in "corrections".
2. FLAG — a real, correctly-spelled word that is likely MISHEARD in context ("peer" vs "pier", "bored" vs "board"). Put in "flagged" with confidence 0..1 and suggestions. Do NOT auto-correct these.
3. DELETE — a STRAY speech-recognizer artifact next to the intended word (false start "stork store", phonetic near-duplicate "reeling reading", stutter "to to", or whole-clause restart). NEVER delete deliberate repetition ("very very cold") or speaker labels ("Speaker 1:", "Alice:").
Return ONLY JSON:
{ "corrections": [ { "index": <int>, "from": "<as transcribed>", "to": "<corrected>" } ],
  "flagged":     [ { "index": <int>, "word": "<as transcribed>", "confidence": <0..1>, "suggestions": ["<intended>", ...] } ],
  "deletions":   [ { "index": <int>, "word": "<as transcribed>" } ] }`;

export type ProofPrompt = { tokens: Token[]; words: Word[]; contents: string };

export function buildProofreadPrompt(text: string): ProofPrompt {
  const tokens = tokenize(text);
  return {
    tokens,
    words: tokens.map(t => ({ ...t, confidence: 1 })),
    contents: `Indexed transcript:\n${tokens.map((t, i) => `${i}:${t.text}`).join(" ")}`,
  };
}

function looseEq(a: string, b: string): boolean {
  return a.replace(/\W/g, "").toLowerCase() === String(b ?? "").replace(/\W/g, "").toLowerCase();
}

function locate(list: { text: string }[], index: number, text: string): number {
  return list[index] && looseEq(list[index].text, text) ? index : list.findIndex(t => looseEq(t.text, text));
}

function editDistance(a: string, b: string): number {
  let prev = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) {
      cur[j] = a[i - 1] === b[j - 1] ? prev[j - 1] : 1 + Math.min(prev[j], cur[j - 1], prev[j - 1]);
    }
    prev = cur;
  }
  return prev[b.length];
}

function isPhraseRestart(span: string[], next: string[]): boolean {
  if (span.length < 2 || span.length !== next.length) return false;
  let mismatches = 0;
  for (let k = 0; k < span.length; k++) if (!looseEq(span[k], next[k])) mismatches++;
  return mismatches > 0 && mismatches <= Math.max(1, Math.floor(span.length / 3));
}

const sharesEdge = (a: string, b: string): boolean => {
  let p = 0;
  while (p < a.length && p < b.length && a[p] === b[p]) p++;
  return p >= 2;
};
const reverse = (s: string): string => [...s].reverse().join("");
const isFiller = (w?: string): boolean => !!w && /^(a|an|the|um|uh)$/i.test(w.replace(/\W/g, ""));

export function isDisfluency(word: string, neighbours: (string | undefined)[]): boolean {
  const a = word.replace(/\W/g, "").toLowerCase();
  if (!a) return false;
  return neighbours.some(raw => {
    const b = (raw ?? "").replace(/\W/g, "").toLowerCase();
    if (!b) return false;
    if (a === b) return true;
    if (!sharesEdge(a, b) && !sharesEdge(reverse(a), reverse(b))) return false;
    return editDistance(a, b) <= Math.floor(Math.min(a.length, b.length) / 2);
  });
}

export function parseProofread(rawText: string, prompt: ProofPrompt): { corrections: Correction[]; words: Word[] } {
  const { tokens, words } = prompt;
  if (tokens.length === 0) return { corrections: [], words };

  let parsed: any = {};
  try { parsed = JSON.parse(cleanJsonString(rawText || "")); } catch { /* keep clean */ }

  const corrections: Correction[] = [];
  const deleteIdx: number[] = [];
  const proposeDelete = (i: number) => {
    if (i >= 0 && tokens[i] && !deleteIdx.includes(i) && !corrections.some(c => c.index === i)) deleteIdx.push(i);
  };

  for (const c of parsed.corrections || []) {
    const i = locate(tokens, c.index, c.from);
    if (i < 0) continue;
    if (c.to) corrections.push({ index: i, from: tokens[i].text, to: String(c.to) });
    else proposeDelete(i);
  }
  for (const d of parsed.deletions || []) proposeDelete(locate(tokens, d.index, d.word));
  deleteIdx.sort((a, b) => a - b);

  const runs: number[][] = [];
  for (const i of deleteIdx) {
    const last = runs[runs.length - 1];
    if (last && last[last.length - 1] === i - 1) last.push(i);
    else runs.push([i]);
  }

  for (const run of runs) {
    if (run.length >= 2) {
      const span = run.map(i => tokens[i].text);
      const next = tokens.slice(run[run.length - 1] + 1, run[run.length - 1] + 1 + run.length).map(t => t.text);
      if (isPhraseRestart(span, next)) {
        for (const i of run) corrections.push({ index: i, from: tokens[i].text, to: "" });
        continue;
      }
    }
    for (const i of run) {
      const word = tokens[i].text;
      const before = tokens[i - 1]?.text;
      const after = tokens[i + 1]?.text;
      let extra = -1;
      let match = isDisfluency(word, [before, after]);
      if (!match && isFiller(after) && isDisfluency(word, [tokens[i + 2]?.text])) {
        match = true;
        if (isFiller(before)) extra = i - 1;
      } else if (!match && isFiller(before) && isDisfluency(word, [tokens[i - 2]?.text])) {
        match = true;
        if (isFiller(after)) extra = i + 1;
      }
      if (!match) continue;
      corrections.push({ index: i, from: word, to: "" });
      if (extra >= 0 && !corrections.some(c => c.index === extra)) {
        corrections.push({ index: extra, from: tokens[extra].text, to: "" });
      }
    }
  }

  for (const s of parsed.flagged || []) {
    const i = locate(words, s.index, s.word);
    if (i < 0) continue;
    words[i].confidence = Math.max(0, Math.min(1, s.confidence ?? 0.5));
    if (s.suggestions?.length) words[i].alternatives = s.suggestions;
  }
  return { corrections, words };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const proofread = (text: string, reply: object) => parseProofread(JSON.stringify(reply), buildProofreadPrompt(text));
  const filler = proofread("Today in the park I saw a log a dog", { corrections: [], flagged: [], deletions: [{ index: 7, word: "log" }] });
  const applied = applyCorrections("Today in the park I saw a log a dog", buildProofreadPrompt("Today in the park I saw a log a dog").words, filler.corrections);
  assert.equal(applied.text, "Today in the park I saw a dog");

  const refused = proofread("I went to the elephant store", { corrections: [], flagged: [], deletions: [{ index: 4, word: "elephant" }] });
  assert.deepEqual(refused.corrections, []);

  console.log("transcriber self-check ✓");
}
