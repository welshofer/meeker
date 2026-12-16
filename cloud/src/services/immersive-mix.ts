// Original instrumental score and sound design. Only the short score loop and
// 10 ms sidechain are kept in memory alongside the episode's 16-bit master.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";
import { ensureWavBuffer, extractPcmFromWav } from "./tts";

type Segment = { wav: Buffer; pauseAfterMs: number; transition?: boolean };
type MixOptions = {
  music: "off" | "ambient" | "cinematic" | "pulse";
  mood?: "bright" | "reflective" | "tense";
  effects: boolean;
  preview: boolean;
  seed: string;
};

export type ImmersiveMix = { segments: Segment[]; options: MixOptions };

const RATE = 24_000;
const BLOCK = RATE / 100;
const frames = (seconds: number) => Math.round(seconds * RATE);

// Soft knee starting at -4 dBFS, leaving headroom for AAC intersample peaks.
function limit(x: number): number {
  const over = Math.abs(x) - 0.63;
  return over > 0 ? Math.sign(x) * (0.63 + 0.24 * over / (0.24 + over)) : x;
}

function monoSpeech(wav: Buffer, maxFrames: number): Int16Array {
  const { pcm, sampleRate, channels } = extractPcmFromWav(wav);
  const count = pcm.length / (2 * channels);
  if (!Number.isInteger(count) || !count || sampleRate < 8000 || sampleRate > 96000 || channels > 2) {
    throw new Error("Expected mono or stereo PCM16 speech.");
  }
  const length = Math.min(maxFrames, Math.round(count * RATE / sampleRate));
  if (sampleRate === RATE && channels === 1 && pcm.byteOffset % 2 === 0) {
    return new Int16Array(pcm.buffer, pcm.byteOffset, length);
  }

  // Some speech providers supply stereo WAVs or a different sample rate.
  const mono = (i: number) => channels === 1 ? pcm.readInt16LE(i * 2)
    : (pcm.readInt16LE(i * 4) + pcm.readInt16LE(i * 4 + 2)) / 2;
  const speech = new Int16Array(length);
  for (let i = 0; i < length; i++) {
    const position = i * sampleRate / RATE;
    const left = Math.floor(position);
    const a = mono(left);
    speech[i] = a + (mono(Math.min(count - 1, left + 1)) - a) * (position - left);
  }
  return speech;
}

function rms(samples: Int16Array, start = 0, end = samples.length): number {
  let power = 0;
  for (let i = start; i < end; i++) power += samples[i] * samples[i];
  return Math.sqrt(power / (end - start)) / 32768;
}

// Match the speakers by active level, ignoring pauses and limiting gain on
// nearly silent takes. Short ramps avoid clicks when adjoining two voices.
function placeVoice(master: Int16Array, voice: Int16Array, start: number): void {
  let power = 0;
  let active = 0;
  for (let i = 0; i < voice.length; i += BLOCK) {
    const level = rms(voice, i, Math.min(i + BLOCK, voice.length));
    if (level > 0.008) {
      power += level * level;
      active++;
    }
  }
  const gain = active ? Math.min(4, 0.15 / Math.sqrt(power / active)) : 1;
  for (let i = 0; i < voice.length; i++) {
    const ramp = Math.min(1, i / 120, (voice.length - 1 - i) / 120);
    master[start + i] = 32767 * limit(voice[i] / 32768 * gain * ramp);
  }
}

// End an overlong take in a natural break when possible. Continuous speech
// gets a longer fade, leaving space for the closing sound.
function endPreview(speech: Int16Array, tail: number): void {
  const end = speech.length - tail;
  const earliest = end - frames(tail ? 4 : 1.5);
  let quiet = 0;
  for (let i = end; i > earliest; i -= BLOCK) {
    quiet = rms(speech, i - BLOCK, i) < 0.006 ? quiet + 1 : 0;
    if (quiet >= 12) {
      speech.fill(0, i + 6 * BLOCK);
      return;
    }
  }
  const fade = frames(0.6);
  for (let i = 1; i <= fade; i++) speech[end - i] *= (i - 1) / fade;
  speech.fill(0, end);
}

// A look-ahead envelope follows the actual speech, including pauses within
// a turn. Fast attack and a slower release keep the score out of syllables.
function ducking(speech: Int16Array): Float32Array {
  const levels = new Float32Array(Math.ceil(speech.length / BLOCK) + 1);
  for (let n = 0; n * BLOCK < speech.length; n++) {
    const level = rms(speech, n * BLOCK, Math.min((n + 1) * BLOCK, speech.length));
    levels[n] = Math.min(1, level / 0.035);
  }
  for (let n = levels.length - 2; n >= 0; n--) {
    levels[n] = Math.max(levels[n], levels[n + 1] - 0.12);
  }
  for (let n = 1; n < levels.length; n++) {
    levels[n] = Math.max(levels[n], levels[n - 1] * 0.97);
  }
  return levels;
}

// Damped partials with separate attack and release. A two-sample oscillator
// avoids per-sample trig. Notes ringing past the loop wrap into the next bar.
function tone(
  track: Float32Array, start: number, length: number, pitch: number,
  volume: number, attack: number, decay: number,
): void {
  const phase = 2 * Math.PI * 440 * 2 ** ((pitch - 69) / 12) / RATE;
  const loss = Math.exp(-1 / (RATE * decay));
  const a = 2 * Math.cos(phase) * loss;
  const b = loss * loss;
  const rise = 1 / frames(attack);
  const release = 1 / Math.min(length * 0.3, frames(0.22));
  let previous = -volume * Math.sin(phase);
  let value = 0;
  let p = start % track.length;
  for (let i = 0; i < length; i++) {
    track[p] += value * Math.min(1, i * rise, (length - 1 - i) * release);
    const next = a * value - b * previous;
    previous = value;
    value = next;
    if (++p === track.length) p = 0;
  }
}

// A soft key strike. Slightly stretched upper partials die away first. The
// neighbouring string beats against the fundamental as the note rings out.
function keys(track: Float32Array, at: number, length: number, pitch: number, strength: number): void {
  tone(track, at, length, pitch, strength * 0.67, 0.008, 0.68);
  tone(track, at, length, pitch + 0.055, strength * 0.35, 0.015, 0.91);
  tone(track, at, length, pitch + 12.02, strength * 0.29, 0.006, 0.37);
  tone(track, at, length, pitch + 19.05, strength * 0.17, 0.004, 0.18);
  tone(track, at, length, pitch + 24.08, strength * 0.1, 0.003, 0.09);
}

const arrangements = {
  // Bass and close voicings of seventh and suspended chords in A minor.
  ambient:   { bpm: 64,  chords: [[41, 52, 57, 60], [45, 52, 55, 60], [43, 50, 55, 59], [36, 52, 55, 62]] },
  cinematic: { bpm: 76,  chords: [[33, 52, 59, 60], [41, 52, 57, 60], [36, 52, 55, 60], [43, 50, 55, 57]] },
  pulse:     { bpm: 104, chords: [[38, 53, 57, 60], [41, 52, 57, 60], [45, 52, 55, 60], [43, 50, 55, 59]] },
};

function score(style: keyof typeof arrangements, mood: MixOptions["mood"], key: number, random: () => number): Float32Array {
  // Keep the selected instrumentation. Script direction changes the harmonic
  // center to C major for bright material or introduces E7 for suspense.
  const { bpm: base, chords: voicings } = arrangements[style];
  const chords = mood === "bright" ? [[36, 52, 55, 60], [43, 50, 55, 59], [45, 52, 55, 60], [41, 52, 57, 60]]
    : mood === "tense" ? [[33, 52, 59, 60], [38, 53, 57, 60], [41, 52, 57, 60], [40, 50, 56, 59]]
    : voicings;
  const bpm = base + (mood === "reflective" ? -6 : mood === "tense" ? 6 : 0);
  const beat = frames(60 / bpm);
  const bed = new Float32Array(32 * beat);
  for (let bar = 0; bar < 8; bar++) {
    const start = bar * beat * 4;
    const [root, ...chord] = chords[bar % 4].map(note => note + key);
    // Sustained bass, gently detuned strings, and felt piano with a short
    // bright attack and a delayed, softer reflection.
    tone(bed, start, 4 * beat, root, 0.54, 0.04, 2.1);
    tone(bed, start, 4 * beat, root + 12, 0.22, 0.02, 1.1);
    tone(bed, start, 3 * beat, root + 19, 0.08, 0.01, 0.6);
    for (const pitch of chord) {
      tone(bed, start, 5 * beat, pitch, 0.21, 0.34, 3);
      tone(bed, start, 5 * beat, pitch + 0.07, 0.15, 0.5, 3);
      if (style === "cinematic") {
        // Slow string swells above a low drum.
        tone(bed, start, 5 * beat, pitch + 11.94, 0.18, 1.8, 4);
        tone(bed, start, 5 * beat, pitch + 12.02, 0.14, 2.2, 4);
        tone(bed, start, 5 * beat, pitch + 19, 0.085, 1.3, 3);
      }
    }
    const pattern = style === "pulse" ? [0, 1.5, 2.5, 3] : style === "ambient" ? [0.5, 3] : [0, 1.5, 2];
    for (const tick of pattern) {
      const pitch = chord[Math.floor(random() * chord.length)] + (style === "cinematic" ? 0 : 12);
      const at = start + Math.round(tick * beat);
      keys(bed, at, 3 * beat, pitch, 0.30 + 0.08 * random());
      keys(bed, at + Math.round(beat * 0.75), 2 * beat, pitch, 0.075);
    }
    if (style === "ambient") continue;
    // Low drum with a falling pitch, plus brushed offbeats on the pulse bed.
    for (let at = start; at < start + 4 * beat; at += (style === "pulse" ? 2 : 4) * beat) {
      for (let i = 0; i < frames(0.34); i++) {
        const t = i / RATE;
        const phase = 2 * Math.PI * (55 * t + 2 * (1 - Math.exp(-30 * t)));
        bed[at + i] += (Math.sin(phase) + 0.42 * Math.sin(phase * 2)) * Math.exp(-16 * t);
      }
    }
    if (style === "pulse") {
      keys(bed, start + Math.round(1.5 * beat), beat, root + 12, 0.44);
      keys(bed, start + 3 * beat, beat, root + 19, 0.31);
      for (let tick = 0.5; tick < 4; tick++) {
        const at = start + Math.round(beat * tick);
        let last = 0;
        for (let i = 0; i < frames(0.08); i++) {
          const noise = random() - 0.5;
          bed[at + i] += (noise - last) * 0.32 * Math.exp(-53 * i / RATE);
          last = noise;
        }
      }
    }
  }
  return bed;
}

// The same three-note motif opens and closes the show. A filtered noise swell
// bridges chapters without suggesting fabricated real-world events.
function cue(kind: "open" | "close" | "chapter", key: number, random: () => number): Float32Array {
  const effect = new Float32Array(frames(1.2));
  let air = 0;
  for (let i = 0; i < effect.length; i++) {
    air += (random() - 0.5 - air) * 0.08;
    const t = i / RATE;
    effect[i] = air * 0.15 * Math.sin(Math.PI * t / 1.2) ** 4;
  }
  const notes = kind === "chapter" ? [52] : kind === "open" ? [52, 57, 64] : [64, 57, 52];
  notes.forEach((pitch, index) => {
    const start = frames(0.12 + index * 0.135);
    keys(effect, start, effect.length - start, pitch + key, 0.072);
  });
  return effect;
}

export function mixImmersiveAudio(segments: Segment[], options: MixOptions): Buffer {
  if (!segments.length) throw new Error("No speech to mix.");
  const scored = options.music !== "off" || options.effects;
  const previewLength = frames(30);
  let cursor = scored ? frames(0.9) : 0;
  const turns: Array<{ start: number; voice: Int16Array }> = [];
  const chapters: number[] = [];
  for (const [index, segment] of segments.entries()) {
    if (options.preview && cursor >= previewLength) break;
    const voice = monoSpeech(segment.wav, options.preview ? previewLength - cursor : Infinity);
    turns.push({ start: cursor, voice });
    cursor += voice.length;
    const chapter = options.effects && segment.transition && index < segments.length - 1;
    if (chapter) chapters.push(cursor);
    cursor += Math.max(chapter ? frames(0.72) : 0, frames(Math.max(0, segment.pauseAfterMs) / 1000));
  }
  const length = options.preview ? previewLength : cursor + (scored ? frames(1.6) : 0);
  const pcm = Buffer.alloc(length * 2);
  const master = new Int16Array(pcm.buffer, pcm.byteOffset, length);
  for (const turn of turns) placeVoice(master, turn.voice, turn.start);
  const last = turns[turns.length - 1];
  if (options.preview && last.start + last.voice.length >= previewLength) {
    endPreview(master, scored ? frames(1.2) : 0);
  }
  if (!scored) return ensureWavBuffer(pcm, RATE, 1);

  // Reuse the key, arrangement and timbres across previews and the full show.
  let state = createHash("sha256").update(options.seed).digest().readUInt32LE();
  const key = state % 5 - 2;
  const random = () => (state = (Math.imul(state, 1664525) + 1013904223) >>> 0) / 2 ** 32;
  const sidechain = ducking(master);
  // Score the music before effects so toggling cues keeps the melody intact.
  const music = options.music === "off" ? undefined : score(options.music, options.mood, key, random);
  if (options.effects) {
    const addCue = (at: number, effect: Float32Array) => {
      for (let i = 0; i < effect.length; i++) {
        const duck = 1 - 0.72 * sidechain[Math.floor((at + i) / BLOCK)];
        master[at + i] = limit(master[at + i] / 32768 + effect[i] * duck) * 32767;
      }
    };
    addCue(0, cue("open", key, random));
    const transition = cue("chapter", key, random);
    for (const at of chapters) if (at + 2 * transition.length < length) addCue(at, transition);
    const close = cue("close", key, random);
    addCue(length - close.length, close);
  }
  let air = 0;
  for (let i = 0; i < length; i++) {
    const block = Math.floor(i / BLOCK);
    const level = sidechain[block] + (sidechain[block + 1] - sidechain[block]) * (i % BLOCK) / BLOCK;
    if (options.effects) air += (random() - 0.5 - air) * 0.04;
    const background = (music ? music[i % music.length] * 0.10 : 0) + air * 0.045;
    const fade = Math.min(1, i / frames(0.12), (length - 1 - i) / frames(0.8));
    master[i] = limit(master[i] / 32768 + background * (1 - 0.77 * level) * fade) * 32767;
  }
  return ensureWavBuffer(pcm, RATE, 1);
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const dry: MixOptions = { music: "off", effects: false, seed: "test", preview: false };
  const take = (seconds: number, amplitude: number, pauseAfterMs = 0): Segment => {
    const samples = new Int16Array(frames(seconds));
    for (let i = 0; i < samples.length; i++) samples[i] = amplitude * Math.sin(i * 2 * Math.PI * 220 / RATE);
    return { wav: ensureWavBuffer(Buffer.from(samples.buffer)), pauseAfterMs };
  };
  const render = (segments: Segment[], options: Partial<MixOptions>) => {
    const result = extractPcmFromWav(mixImmersiveAudio(segments, { ...dry, ...options }));
    assert.equal(result.channels, 1);
    assert.equal(result.sampleRate, RATE);
    return new Int16Array(result.pcm.buffer, result.pcm.byteOffset, result.pcm.length / 2);
  };
  assert.throws(() => render([], {}), /No speech/);
  const stereo = ensureWavBuffer(Buffer.alloc(16_000 * 4), 16_000, 2);
  assert.equal(render([{ wav: stereo, pauseAfterMs: 0 }], {}).length, RATE);
  const sharp = take(1, 1800);
  sharp.wav.writeInt16LE(32767, 44 + RATE);
  const peak = render([sharp], {})[RATE / 2] / 32768;
  assert.ok(peak > 0.80 && peak < 0.88);
  const voices = render([take(1, 31000, 500), take(1, 2400)], {});
  assert.equal(voices.length, frames(2.5));
  assert.ok(Math.abs(rms(voices, 0, RATE) - rms(voices, frames(1.5))) < 0.005);
  assert.equal(rms(voices, RATE, frames(1.5)), 0);

  // Isolate the music in the mixed track by subtracting the dry voice.
  // Compare with the same score under silence, both during and after speech.
  const voice = take(3, 20000, 2000);
  const speech = render([voice], {});
  const wet = render([voice], { music: "ambient" });
  const bed = render([take(5, 0)], { music: "ambient" });
  assert.equal(wet.length, frames(0.9 + 5 + 1.6));
  for (let i = 0; i < speech.length; i++) wet[i + frames(0.9)] -= speech[i];
  const ratio = (start: number, end: number) =>
    rms(wet, frames(start), frames(end)) / rms(bed, frames(start), frames(end));
  assert.ok(ratio(1.2, 3.5) > 0.2 && ratio(1.2, 3.5) < 0.3);
  assert.ok(ratio(5.4, 5.8) > 0.95);
  assert.deepEqual(render([take(5, 0)], { music: "ambient" }), bed);
  for (const options of [{ seed: "other" }, { mood: "tense" }, { mood: "bright" }] as const) {
    assert.notDeepEqual(render([take(5, 0)], { music: "ambient", ...options }), bed);
  }

  const fx = render([{ ...take(2, 0), transition: true }, take(2, 0)], { effects: true });
  assert.ok(rms(fx, 0, frames(0.8)) > 0.01);
  assert.ok(rms(fx, frames(2.9), frames(3.6)) > 0.01);
  assert.ok(rms(fx, fx.length - RATE) > 0.01);
  const preview = render([take(29, 12000, 250), take(8, 30000)], { preview: true });
  assert.equal(preview.length, frames(30));
  assert.equal(rms(preview, frames(29.4)), 0);
  const longShow = render([take(48, 0)], { music: "pulse" });
  assert.equal(longShow.length, frames(48 + 0.9 + 1.6));
  assert.ok(rms(longShow, frames(43), frames(47)) > 0.01);
  for (const music of ["ambient", "cinematic", "pulse"] as const) {
    const clip = render([take(music === "ambient" ? 1 : 40, 32767)], { music, effects: true, preview: true });
    assert.equal(clip.length, frames(30));
    assert.ok(clip.every(value => Math.abs(value) < 0.88 * 32768));
    assert.equal(clip[0], 0);
    assert.equal(clip.at(-1), 0);
    assert.ok(rms(clip, frames(28.8)) > 0.005);
  }
  console.log("Immersive mixer checks passed.");
}
