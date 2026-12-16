import type { LiveServerContent } from "@google/genai";
import type { SessionRecord } from "../types";
import { deriveSessionTitle } from "../utils/server-utils";
import type { DataStore } from "./firebase";

type Turn = { role: "user" | "assistant"; text: string };
const clean = (text: string) => text.replace(/\s+/g, " ").trim();

/** One archive per socket. Only final transcript text and a camera context marker are retained. */
export class LiveTranscript {
  private readonly createdAt = new Date().toISOString();
  private readonly turns: Turn[] = [];
  private input = "";
  private output = "";
  private fallback = "";
  private sawFrame = false;
  private checkpointTime = 0;
  private checkpoint?: Promise<void>;
  private saved?: SessionRecord | null;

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
    this.turns.push({ role: "user", text: clean(text) });
    this.emit({ type: "transcript", role: "user", text, interim: false, newTurn: true });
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

  private flush() {
    const input = clean(this.input);
    const output = clean(this.output) || clean(this.fallback);
    if (input) this.turns.push({ role: "user", text: input });
    if (output) {
      if (!this.output.trim()) {
        this.emit({ type: "transcript", role: "assistant", text: output, interim: false, newTurn: true });
      }
      this.turns.push({ role: "assistant", text: (this.sawFrame ? "[Camera active] " : "") + output });
    }
    this.input = this.output = this.fallback = "";
    this.sawFrame = false;
  }

  /** Keep completed turns recoverable if a long-running connection or its host disappears. */
  checkpointIfDue() {
    if (!this.turns.length || this.saved === null || this.checkpoint || Date.now() - this.checkpointTime < 15_000) return;
    this.checkpointTime = Date.now();
    this.checkpoint = this.save()
      .then(() => {})
      .catch(() => { console.warn("[live-companion] Transcript checkpoint failed. Will retry on next save."); })
      .finally(() => { this.checkpoint = undefined; });
    return this.checkpoint;
  }

  async finish() {
    this.flush();
    await this.checkpoint;
    return this.save();
  }

  private async save(): Promise<SessionRecord | null> {
    if (!this.turns.length && !this.actionIds.size) return null;
    const rawText = this.turns.map(t => `${t.role === "user" ? "You" : "Meeker"}: ${t.text}`).join("\n");
    const summary = this.turns.filter(t => t.role === "assistant").slice(-4).map(t => `- ${t.text}`).join("\n");
    const fields = {
      title: deriveSessionTitle(this.turns.find(t => t.role === "user")?.text || rawText, summary),
      rawText,
      correctedText: rawText,
      liveSummary: summary || "- Hands-free Gemini 4 Live session",
      ideasSummary: summary || "- Live Companion conversation",
      actionItemIds: Array.from(this.actionIds),
      wordCount: rawText.split(/\s+/).filter(Boolean).length,
    };
    if (this.saved === undefined) {
      this.saved = await this.store.upsertSession({
        id: this.sessionId, userId: this.userId, createdAt: this.createdAt, updatedAt: this.createdAt, ...fields,
      });
    } else if (this.saved) {
      // The archive may already have been edited or deleted on another device.
      this.saved = await this.store.updateSession(this.userId, this.sessionId, fields, this.saved.updatedAt);
    }
    if (!this.saved) throw new Error("Live transcript was edited or deleted.");
    return this.saved;
  }
}
