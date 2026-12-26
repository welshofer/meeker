import type { LiveServerContent } from "@google/genai";
import type { SessionMathExpression, SessionRecord, SessionVisualRecord } from "../types";
import { deriveSessionTitle } from "../utils/server-utils";
import type { DataStore } from "./firebase";

type Turn = { role: "user" | "assistant"; text: string; kind?: "speech" | "math" | "visual" };

export interface LiveVisualInput {
  id: string;
  title: string;
  caption?: string;
  prompt?: string;
  mode: "graph" | "camera_remix" | "illustration";
  mimeType: string;
  imageBase64: string;
  aspectRatio?: "1:1" | "4:3" | "3:4" | "16:9";
  model?: string;
  createdAt?: string;
}

const clean = (text: string) => text.replace(/\s+/g, " ").trim();

const stripMathDelimiters = (raw: string): string => {
  let s = raw.trim();
  if (s.startsWith("$$") && s.endsWith("$$") && s.length >= 4) s = s.slice(2, -2);
  else if (s.startsWith("\\[") && s.endsWith("\\]") && s.length >= 4) s = s.slice(2, -2);
  else if (s.startsWith("\\(") && s.endsWith("\\)") && s.length >= 4) s = s.slice(2, -2);
  else if (s.startsWith("$") && s.endsWith("$") && s.length >= 2) s = s.slice(1, -1);
  return s.replace(/\s*\n+\s*/g, " ").trim();
};

const inlineMath = (latex: string): string => {
  const s = stripMathDelimiters(latex);
  return s ? `$${s}$` : "";
};

const blockMath = (latex: string): string => {
  const s = stripMathDelimiters(latex);
  return s ? `$$${s}$$` : "";
};

const visualModeLabel = (mode: LiveVisualInput["mode"]): string => {
  if (mode === "graph") return "Graph";
  if (mode === "camera_remix") return "Camera Remix";
  return "Generated Image";
};

const sanitizeMathForStore = (expr: SessionMathExpression): SessionMathExpression => {
  const out: SessionMathExpression = {
    id: expr.id,
    title: expr.title,
    resultLatex: expr.resultLatex,
    steps: (expr.steps || []).map(step => {
      const s: { id?: string; explanation: string; latex: string; mathML?: string } = {
        explanation: step.explanation || "",
        latex: step.latex || "",
      };
      if (step.id) s.id = step.id;
      if (step.mathML) s.mathML = step.mathML;
      return s;
    }),
  };
  if (expr.problemLatex) out.problemLatex = expr.problemLatex;
  if (expr.problemMathML) out.problemMathML = expr.problemMathML;
  if (expr.resultMathML) out.resultMathML = expr.resultMathML;
  if (expr.note) out.note = expr.note;
  if (expr.createdAt) out.createdAt = expr.createdAt;
  return out;
};

const formatMathTurnText = (expr: SessionMathExpression): string => {
  const lines: string[] = [`**${expr.title}**`];
  if (expr.problemLatex?.trim()) {
    lines.push(`Problem: ${inlineMath(expr.problemLatex)}`);
  }
  expr.steps.forEach((step, idx) => {
    const exp = clean(step.explanation || "");
    const eq = step.latex?.trim() ? inlineMath(step.latex) : "";
    if (exp && eq) lines.push(`${idx + 1}. ${exp}: ${eq}`);
    else if (eq) lines.push(`${idx + 1}. ${eq}`);
    else if (exp) lines.push(`${idx + 1}. ${exp}`);
  });
  if (expr.resultLatex?.trim()) {
    lines.push(`Result: ${blockMath(expr.resultLatex)}`);
  }
  if (expr.note?.trim()) {
    lines.push(clean(expr.note));
  }
  return lines.join("\n");
};

const mathSignature = (expr: SessionMathExpression): string =>
  `${(expr.problemLatex || "").replace(/\s+/g, "")}|${(expr.resultLatex || "").replace(/\s+/g, "")}`;

/**
 * One archive per Live Companion socket.
 * Records the complete chronological conversation — spoken/typed turns, displayed MathML
 * problems & step-by-step derivations, generated graphs/camera remixes, structured Notes,
 * and Key Takeaways — while excluding interim hypotheses, raw thoughts, and raw audio.
 */
export class LiveTranscript {
  private readonly createdAt = new Date().toISOString();
  private readonly turns: Turn[] = [];
  private readonly mathExpressions: SessionMathExpression[] = [];
  private readonly visuals: SessionVisualRecord[] = [];
  private readonly failedVisualAssetIds = new Set<string>();
  private readonly pendingVisualSaves: Array<Promise<void>> = [];
  private input = "";
  private output = "";
  private fallback = "";
  private sawFrame = false;
  private checkpointTime = 0;
  private checkpoint?: Promise<void>;
  private saved?: SessionRecord | null;
  private dirty = false;
  private finished = false;

  constructor(
    private readonly store: DataStore,
    private readonly userId: string,
    private readonly sessionId: string,
    private readonly actionIds: Set<string>,
    private readonly emit: (payload: Record<string, unknown>) => void,
  ) {}

  receivedFrame() {
    this.sawFrame = true;
  }

  typed(text: string) {
    if (this.input || this.output || this.fallback) this.flush();
    this.turns.push({ role: "user", text: clean(text), kind: "speech" });
    this.dirty = true;
    this.emit({ type: "transcript", role: "user", text, interim: false, newTurn: true });
  }

  /** Record a displayed mathematical solution (direct tool call or backstop) into transcript, notes, and structured cards. */
  recordMath(rawExpr: SessionMathExpression) {
    // Ensure the user prompt that requested this equation lands before the solution in the transcript.
    this.flushInputOnly();
    const expr = sanitizeMathForStore(rawExpr);
    const sig = mathSignature(expr);
    const existingIdx = this.mathExpressions.findIndex(e => mathSignature(e) === sig);
    if (existingIdx >= 0) {
      if (expr.steps.length <= this.mathExpressions[existingIdx].steps.length) {
        return;
      }
      this.mathExpressions[existingIdx] = expr;
    } else if (this.mathExpressions.length < 24) {
      this.mathExpressions.push(expr);
    }
    this.turns.push({ role: "assistant", text: formatMathTurnText(expr), kind: "math" });
    this.dirty = true;
  }

  /** Record a generated graph, camera remix, or visual and persist its binary image blob for Memory playback. */
  recordVisual(img: LiveVisualInput) {
    this.flushInputOnly();
    if (this.visuals.length >= 16) return;
    const normTitle = img.title
      .replace(/[²]/g, "^2")
      .replace(/[³]/g, "^3")
      .replace(/[−–—]/g, "-")
      .replace(/\s+/g, "")
      .toLowerCase();
    const nowMs = Date.now();
    const duplicate = this.visuals.find(existing => {
      if (existing.id === img.id) return true;
      if (existing.mode !== img.mode) return false;
      const existingTitle = existing.title
        .replace(/[²]/g, "^2")
        .replace(/[³]/g, "^3")
        .replace(/[−–—]/g, "-")
        .replace(/\s+/g, "")
        .toLowerCase();
      const existingAt = Date.parse(existing.createdAt || "");
      return existingTitle === normTitle && Number.isFinite(existingAt) && (nowMs - existingAt) < 45_000;
    });
    if (duplicate) return;
    const ext = img.mimeType.includes("png") ? "png" : img.mimeType.includes("webp") ? "webp" : "jpg";
    const assetId = `live_vis_${this.visuals.length + 1}_${img.id.replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 16) || Date.now()}`;
    const record: SessionVisualRecord = {
      id: img.id,
      assetId,
      title: img.title,
      mode: img.mode,
      mimeType: img.mimeType || "image/jpeg",
      createdAt: img.createdAt || new Date().toISOString(),
    };
    if (img.caption?.trim()) record.caption = clean(img.caption);
    if (img.prompt?.trim()) record.prompt = img.prompt.trim().slice(0, 600);
    if (img.aspectRatio) record.aspectRatio = img.aspectRatio;
    if (img.model) record.model = img.model;

    const modeLabel = visualModeLabel(img.mode);
    const turnLine = record.caption
      ? `[${modeLabel}: ${record.title}] ${record.caption}`
      : `[${modeLabel}: ${record.title}]`;
    this.turns.push({ role: "assistant", text: turnLine, kind: "visual" });
    this.dirty = true;

    if (img.imageBase64?.trim()) {
      const buf = Buffer.from(img.imageBase64, "base64");
      if (buf.length > 0 && buf.length <= 12 * 1024 * 1024) {
        this.visuals.push(record);
        const writeTask = this.store
          .saveWhitePaperAssetBlob(this.userId, this.sessionId, {
            assetId,
            fileName: `${assetId}.${ext}`,
            mimeType: record.mimeType,
            data: buf,
          })
          .catch(err => {
            // Drop failed blob metadata so Memory never persists a dangling assetId that 404s.
            this.failedVisualAssetIds.add(assetId);
            const idx = this.visuals.findIndex(v => v.assetId === assetId);
            if (idx >= 0) this.visuals.splice(idx, 1);
            this.dirty = true;
            console.warn(
              `[live-companion] Failed to persist live visual blob ${assetId}:`,
              err instanceof Error ? err.message : String(err),
            );
          });
        this.pendingVisualSaves.push(writeTask);
      }
    }
  }

  receive(content: LiveServerContent) {
    if (content.interrupted) this.flush();
    const interim = content.interimInputTranscription?.text;
    if (interim) this.emit({ type: "transcript", role: "user", text: interim, interim: true });

    // Deltas can split a single word, including a person's name. Preserve their own spacing.
    const input = content.inputTranscription?.text;
    if (input) {
      this.emit({ type: "transcript", role: "user", text: input, interim: false, newTurn: !this.input });
      this.input += input;
    }
    const output = content.outputTranscription?.text;
    if (output) {
      this.emit({ type: "transcript", role: "assistant", text: output, interim: false, newTurn: !this.output });
      this.output += output;
    }
    // Some providers return response text on the part instead. Never copy internal
    // thoughts, tool arguments, media, or a second rendition of a spoken answer.
    for (const part of content.modelTurn?.parts ?? []) {
      if (!part.thought) this.fallback += part.audioTranscription?.text || part.text || "";
    }
    if (content.turnComplete || content.interactionStatus === "IDLE") this.flush();
  }

  private flushInputOnly() {
    const input = clean(this.input);
    if (input) {
      this.turns.push({ role: "user", text: input, kind: "speech" });
      this.input = "";
      this.dirty = true;
    }
  }

  private flush() {
    const input = clean(this.input);
    const output = clean(this.output) || clean(this.fallback);
    if (input) {
      this.turns.push({ role: "user", text: input, kind: "speech" });
      this.dirty = true;
    }
    if (output) {
      if (!this.output.trim()) {
        this.emit({ type: "transcript", role: "assistant", text: output, interim: false, newTurn: true });
      }
      this.turns.push({
        role: "assistant",
        text: (this.sawFrame ? "[Camera active] " : "") + output,
        kind: "speech",
      });
      this.dirty = true;
    }
    this.input = this.output = this.fallback = "";
    this.sawFrame = false;
  }

  /** Keep completed turns recoverable if a long-running connection or its host disappears. */
  checkpointIfDue(nowMs = Date.now()) {
    if (
      this.finished
      || !this.dirty
      || !this.turns.length
      || this.saved === null
      || this.checkpoint
      || nowMs - this.checkpointTime < 15_000
    ) {
      return;
    }
    this.checkpointTime = nowMs;
    this.checkpoint = this.save()
      .then(() => {})
      .catch(() => { console.warn("[live-companion] Transcript checkpoint failed. Will retry on next save."); })
      .finally(() => { this.checkpoint = undefined; });
    return this.checkpoint;
  }

  async finish() {
    this.finished = true;
    this.flush();
    if (this.pendingVisualSaves.length) {
      await Promise.allSettled(this.pendingVisualSaves);
    }
    await this.checkpoint;
    return this.save();
  }

  private buildKeyTakeaways(speechSummaryLines: string[]): string {
    const bullets: string[] = [];
    for (const expr of this.mathExpressions) {
      const prob = expr.problemLatex?.trim() ? inlineMath(expr.problemLatex) : "";
      const res = expr.resultLatex?.trim() ? inlineMath(expr.resultLatex) : "";
      if (prob && res) {
        bullets.push(`- **${expr.title}:** ${prob} → ${res}`);
      } else if (res) {
        bullets.push(`- **${expr.title}:** ${res}`);
      }
    }
    for (const v of this.visuals) {
      const label = visualModeLabel(v.mode);
      bullets.push(v.caption ? `- **${label}:** ${v.title} — ${v.caption}` : `- **${label}:** ${v.title}`);
    }
    if (bullets.length > 0) {
      // Keep concise key spoken takeaways alongside math/visual highlights.
      const extraSpeech = speechSummaryLines.slice(-2);
      return [...bullets, ...extraSpeech].join("\n");
    }
    return speechSummaryLines.join("\n") || "- Live Companion conversation";
  }

  private buildDetailedNotes(speechSummaryLines: string[]): string {
    const sections: string[] = [];
    for (const expr of this.mathExpressions) {
      const block: string[] = [`### ${expr.title}`];
      if (expr.problemLatex?.trim()) {
        block.push(`- **Problem:** ${inlineMath(expr.problemLatex)}`);
      }
      expr.steps.forEach((step, idx) => {
        const exp = clean(step.explanation || "");
        const eq = step.latex?.trim() ? inlineMath(step.latex) : "";
        if (exp && eq) block.push(`${idx + 1}. ${exp}: ${eq}`);
        else if (eq) block.push(`${idx + 1}. ${eq}`);
        else if (exp) block.push(`${idx + 1}. ${exp}`);
      });
      if (expr.resultLatex?.trim()) {
        block.push(`- **Result:** ${inlineMath(expr.resultLatex)}`);
      }
      if (expr.note?.trim()) {
        block.push(`- ${clean(expr.note)}`);
      }
      sections.push(block.join("\n"));
    }

    if (this.visuals.length > 0) {
      const visBlock: string[] = ["### Visuals & Graphs"];
      for (const v of this.visuals) {
        const label = visualModeLabel(v.mode);
        visBlock.push(v.caption ? `- **${label} — ${v.title}:** ${v.caption}` : `- **${label}:** ${v.title}`);
      }
      sections.push(visBlock.join("\n"));
    }

    if (speechSummaryLines.length > 0) {
      if (sections.length > 0) {
        sections.push(["### Discussion Notes", ...speechSummaryLines].join("\n"));
      } else {
        sections.push(speechSummaryLines.join("\n"));
      }
    }

    return sections.join("\n\n") || "- Hands-free Gemini Live session";
  }

  private deriveTitle(rawText: string, summary: string): string {
    const firstUser = this.turns.find(t => t.role === "user")?.text || "";
    const isGenericMathPrompt = /^(hey|hi|ok|okay|can you|could you|please|help me)?\s*(solve|factor|graph|plot|calculate|compute|simplify|evaluate|integrate|differentiate|do|explain|work out|show me)?\s*(this|that|it|the)?\s*(equation|problem|integral|derivative|formula|math|one|graph|image|picture)?[\s?!.,]*$/i.test(firstUser);
    if (isGenericMathPrompt && this.mathExpressions.length > 0) {
      return this.mathExpressions[0].title.slice(0, 100);
    }
    if (isGenericMathPrompt && this.visuals.length > 0) {
      return this.visuals[0].title.slice(0, 100);
    }
    return deriveSessionTitle(firstUser || rawText, summary);
  }

  private async save(): Promise<SessionRecord | null> {
    if (!this.turns.length && !this.actionIds.size && !this.mathExpressions.length && !this.visuals.length) return null;
    const rawText = this.turns.map(t => `${t.role === "user" ? "You" : "Meeker"}: ${t.text}`).join("\n");
    const speechSummaryLines = this.turns
      .filter(t => t.role === "assistant" && (t.kind ?? "speech") === "speech")
      .slice(-4)
      .map(t => `- ${t.text}`);

    const ideasSummary = this.buildKeyTakeaways(speechSummaryLines);
    const liveSummary = this.buildDetailedNotes(speechSummaryLines);
    const persistedVisuals = this.visuals.filter(v => !this.failedVisualAssetIds.has(v.assetId));
    const fields = {
      title: this.deriveTitle(rawText, ideasSummary),
      rawText,
      correctedText: rawText,
      liveSummary,
      ideasSummary,
      actionItemIds: Array.from(this.actionIds),
      ...(this.mathExpressions.length > 0 ? { mathExpressions: [...this.mathExpressions] } : {}),
      ...(persistedVisuals.length > 0 ? { visuals: persistedVisuals } : {}),
      wordCount: rawText.split(/\s+/).filter(Boolean).length,
    };
    this.dirty = false;
    try {
      if (this.saved === undefined) {
        this.saved = await this.store.upsertSession({
          id: this.sessionId, userId: this.userId, createdAt: this.createdAt, updatedAt: this.createdAt, ...fields,
        });
      } else if (this.saved) {
        // The archive may already have been edited or deleted on another device.
        this.saved = await this.store.updateSession(this.userId, this.sessionId, fields, this.saved.updatedAt);
      }
    } catch (err) {
      // Restore dirty so checkpointIfDue() retries after transient persistence errors while
      // leaving permanent suppression intact when updateSession returns null (edited/deleted elsewhere).
      this.dirty = true;
      throw err;
    }
    if (!this.saved) throw new Error("Live transcript was edited or deleted.");
    return this.saved;
  }
}
