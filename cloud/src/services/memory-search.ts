import type { SessionRecord } from "../types";
import type { MemoryMirrorEntry } from "./firebase";

// Keep question scaffolding out of the index. Match words, not substrings
// ("Ann" must not find "planning"). Use the same normalization at read and write.
const filler = new Set((
  "a about am an and any are as ask at be been by can could did do does done for from had has have " +
  "hey how i in is it its know kind kinds last me meeker memory my of on or our please recall remember " +
  "said say see show showed so some tell that the their them there these they this those to told type " +
  "was we were what when where which who why will with would you your yesterday"
).split(" "));

function normalize(word: string): string {
  const token = word.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase();
  if (token.length < 2 || token.length > 64 || filler.has(token)) return "";
  if (token.endsWith("ves")) return token.slice(0, -3) + "f";
  if (token.endsWith("fe")) return token.slice(0, -1);
  if (/(?:ss|sh|ch|x)es$/.test(token)) return token.slice(0, -2);
  if (token.endsWith("ies") && token.length > 4) return token.slice(0, -3) + "y";
  if (token.length > 3 && /[^sui]s$/.test(token)) return token.slice(0, -1);
  return token;
}

export function memoryTerms(text: string): string[] {
  const words = text.match(/[\p{L}\p{M}\p{N}]+/gu) ?? [];
  return [...new Set(words.map(normalize).filter(Boolean))];
}

export function sessionMemory(session: SessionRecord): MemoryMirrorEntry {
  const text = session.correctedText?.trim() || session.rawText.trim();
  const author = session.id.startsWith("src_") ? "Imported source"
    : session.id.startsWith("project_") ? "Project message"
    : session.id.startsWith("sess_live_") ? "Live conversation"
    : session.id.startsWith("mtg_") ? "Meeting" : "You";
  return {
    id: session.id, sessionId: session.id, userId: session.userId, text, author,
    timestamp: session.updatedAt, origin: "session",
    ...(session.memoryEditedAt && { editedAt: session.memoryEditedAt }),
  };
}

export function indexedMemory(entry: MemoryMirrorEntry) {
  return { ...entry, terms: memoryTerms(entry.text).slice(0, 4096) };
}

// Anchor a passage on the densest cluster of matching words, including the
// neighboring turn. The relevant observation may be far from either end of a call.
function passage(text: string, terms: Set<string>) {
  const hits: { start: number; term: string }[] = [];
  const counts = new Map<string, number>();
  let first = 0, best = 0, center = 0;
  for (const word of text.matchAll(/[\p{L}\p{M}\p{N}]+/gu)) {
    const term = normalize(word[0]);
    if (!terms.has(term)) continue;
    const start = word.index;
    hits.push({ start, term });
    counts.set(term, (counts.get(term) ?? 0) + 1);
    while (start - hits[first].start > 540) {
      const old = hits[first++].term;
      const remaining = counts.get(old)! - 1;
      if (remaining) counts.set(old, remaining);
      else counts.delete(old);
    }
    if (counts.size >= best) {
      best = counts.size;
      center = Math.floor((start + hits[first].start) / 2);
    }
  }
  if (!best) return null;
  let start = Math.max(0, center - 520);
  let end = Math.min(text.length, center + 1000);
  const lineStart = text.lastIndexOf("\n", start);
  const lineEnd = text.indexOf("\n", end);
  if (lineStart >= start - 240) start = lineStart + 1;
  if (lineEnd >= 0 && lineEnd - end < 240) end = lineEnd;
  const excerpt = (start ? "…" : "") + text.slice(start, end).trim() + (end < text.length ? "…" : "");
  return { text: excerpt, score: best };
}

export function rankMemory(entries: MemoryMirrorEntry[], query: string, limit: number, hints: string[] = []) {
  const words = memoryTerms(query);
  const specific = words.filter(w => !["name", "brand", "time", "own", "many"].includes(w));
  const terms = new Set(specific.length ? specific : words);
  // Vertex can suggest a matching passage for a paraphrase, but has no reliable
  // source ID or revision. Never return its text without current archive evidence.
  const phrases = hints.map(h => h.trim().toLowerCase()).filter(h => h.length >= 12 && h.length <= 512);
  return entries.flatMap(entry => {
    // Keep a question paired with an actual Live reply for context. A lone
    // repeated recall question is not evidence of the fact being asked about.
    const lines = entry.text.trim().split(/\n+/);
    const text = lines.filter((line, i) => {
      if (!line.trim().endsWith("?") || /[.!]\s/.test(line)) return true;
      return line.startsWith("You:") && lines[i + 1]?.startsWith("Meeker:");
    }).join("\n").trim();
    if (!text) return [];
    const direct = passage(text, terms);
    const lower = text.toLowerCase();
    const phrase = phrases.find(p => lower.includes(p));
    const hit = direct ?? (phrase && passage(text, new Set(memoryTerms(phrase))));
    if (!hit) return [];
    return [{ entry: { ...entry, text: hit.text }, score: direct?.score ?? 0, semantic: !!phrase }];
  }).sort((a, b) =>
    b.score - a.score || (b.entry.editedAt ?? "").localeCompare(a.entry.editedAt ?? "") ||
    Number(b.semantic) - Number(a.semantic) || b.entry.timestamp.localeCompare(a.entry.timestamp)
  ).slice(0, limit).map(result => result.entry);
}
