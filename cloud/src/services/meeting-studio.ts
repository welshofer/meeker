// Real-Time Live Meeting Mode Studio — long-form chunked diarized transcription,
// incremental speaker-attributed action/decision extraction, speaker renaming,
// and end-of-meeting Minutes + Google Docs / Slides Studio v2 recap synthesis.
import assert from "node:assert/strict";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";
import type {
  ActionItemRecord,
  MeetingSegmentRecord,
  MeetingSessionRecord,
  SessionRecord,
  WhitePaperReport,
} from "../types";
import type { DataStore } from "./firebase";
import { askAgent, audioTranscriber } from "../agents/agents";
import { transcribeWithCloudStt } from "./cloud-stt";
import { emitDecisionTelemetry, isDecisionsApiEnabled, triageMeetingChunkWithDecisions } from "./decisions";
import { ingestTranscriptToMemoryBank } from "./memory";
import { cleanJsonString, isSameishText, safeSeg } from "../utils/server-utils";

export const MAX_MEETING_CHUNK_BASE64_CHARS = 8_500_000; // ~6.2 MB bounded per 30s WAV/M4A chunk

export function meetingReportIdForMeeting(meetingId: string): string {
  return `meeting_${safeSeg(meetingId, "mtg")}`.slice(0, 64);
}

export function applySpeakerNamesToText(text: string, speakerNames: Record<string, string>): string {
  let out = text;
  // Longest keys first so "Speaker 10" is matched before "Speaker 1".
  const entries = Object.entries(speakerNames).sort((a, b) => b[0].length - a[0].length);
  for (const [rawId, displayName] of entries) {
    const cleanKey = rawId.trim();
    const cleanName = displayName.trim();
    if (!cleanKey || !cleanName || cleanName === cleanKey) continue;
    const escaped = cleanKey.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    out = out.replace(
      new RegExp(`(^|[^A-Za-z0-9_])${escaped}(?=$|[^A-Za-z0-9_])`, "g"),
      (_match, lead: string) => `${lead}${cleanName}`,
    );
  }
  return out;
}

export function parseDiarizedLines(
  transcript: string,
  chunkIndex: number,
  startSeconds: number,
  durationSeconds: number,
  speakerNames: Record<string, string>,
): MeetingSegmentRecord[] {
  const lines = (transcript || "")
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map(l => l.trim())
    .filter(Boolean);
  if (!lines.length) return [];

  const now = new Date().toISOString();
  const perLineDur = Math.max(1, Math.round(Math.max(1, durationSeconds) / lines.length));
  const out: MeetingSegmentRecord[] = [];

  lines.forEach((line, idx) => {
    const m = line.match(/^(Speaker\s*\d+|[A-Z][a-zA-Z0-9 ._-]{1,24})\s*:\s*(.+)$/);
    const rawSpeaker = m ? m[1].trim() : "Speaker 1";
    const text = (m ? m[2] : line).trim();
    if (!text) return;
    const label = speakerNames[rawSpeaker]?.trim() || rawSpeaker;
    const segStart = Math.round(startSeconds + idx * perLineDur);
    const segEnd = Math.round(startSeconds + (idx + 1) * perLineDur);
    out.push({
      id: `seg_${chunkIndex}_${idx}_${crypto.randomUUID().slice(0, 6)}`,
      chunkIndex,
      speakerId: rawSpeaker,
      speakerLabel: label,
      startSeconds: segStart,
      endSeconds: segEnd,
      text,
      createdAt: now,
    });
  });

  return out;
}

export function formatMeetingDurationLabel(seconds: number): string {
  const safe = Math.max(0, Math.round(seconds));
  const mins = Math.floor(safe / 60);
  const secs = safe % 60;
  return `${mins}m ${String(secs).padStart(2, "0")}s`;
}

export function compileDeterministicMinutesMarkdown(
  meeting: MeetingSessionRecord,
  actionItems: ActionItemRecord[],
): string {
  const activeItems = actionItems.filter(i => i.status !== "dismissed" && i.status !== "undone");
  const speakers = [...new Set(meeting.segments.map(s => meeting.speakerNames[s.speakerId] || s.speakerLabel))];
  const lines: string[] = [
    `## 1. Meeting Overview`,
    `- **Duration:** ${formatMeetingDurationLabel(meeting.durationSeconds)}`,
    `- **Participants:** ${speakers.length > 0 ? speakers.join(", ") : "Recorded Session"}`,
    `- **Segments Captured:** ${meeting.segments.length}`,
    "",
  ];

  if (meeting.decisions.length > 0) {
    lines.push("## 2. Key Decisions");
    for (const d of meeting.decisions) lines.push(`- **Decision:** ${d}`);
    lines.push("");
  }

  if (activeItems.length > 0) {
    lines.push(`## ${meeting.decisions.length > 0 ? "3" : "2"}. Action Items by Owner`);
    lines.push("| Owner | Action Item | Type | Due / Time |");
    lines.push("| :--- | :--- | :--- | :--- |");
    for (const item of activeItems) {
      const owner = item.assignee || item.speaker || "Unassigned";
      const when = item.dueDate || (item.start ? item.start.slice(0, 16).replace("T", " ") : "—");
      const safeTitle = item.title.replace(/\|/g, "\\|");
      lines.push(`| ${owner.replace(/\|/g, "\\|")} | ${safeTitle} | ${item.kind} | ${when} |`);
    }
    lines.push("");
  }

  if (meeting.openQuestions.length > 0) {
    lines.push("## Open Questions & Follow-Ups");
    for (const q of meeting.openQuestions) lines.push(`- ${q}`);
    lines.push("");
  }

  if (meeting.segments.length > 0) {
    lines.push("## Diarized Transcript Excerpt");
    for (const seg of meeting.segments.slice(-40)) {
      const mm = String(Math.floor(seg.startSeconds / 60)).padStart(2, "0");
      const ss = String(seg.startSeconds % 60).padStart(2, "0");
      const name = meeting.speakerNames[seg.speakerId] || seg.speakerLabel;
      lines.push(`- **[${mm}:${ss}] ${name}:** ${seg.text}`);
    }
  }

  return lines.join("\n").trim();
}

export async function startMeetingSession(opts: {
  store: DataStore;
  userId: string;
  title?: string;
}): Promise<MeetingSessionRecord> {
  const now = new Date().toISOString();
  const id = `mtg_${crypto.randomUUID().slice(0, 12)}`;
  const cleanTitle = String(opts.title || "").trim().slice(0, 120) || `Live Meeting · ${now.slice(0, 10)}`;
  const record: MeetingSessionRecord = {
    id,
    userId: opts.userId,
    title: cleanTitle,
    status: "recording",
    speakerNames: {},
    segments: [],
    decisions: [],
    openQuestions: [],
    actionItemIds: [],
    durationSeconds: 0,
    createdAt: now,
    updatedAt: now,
  };
  return await opts.store.upsertMeetingSession(record);
}

interface ExtractedChunkTask {
  title: string;
  notes: string;
  rawAssignee: string;
  dueDate?: string;
}

export async function ingestMeetingChunk(opts: {
  store: DataStore;
  userId: string;
  meetingId: string;
  chunkIndex: number;
  startSeconds: number;
  durationSeconds: number;
  audioBase64?: string;
  mimeType?: string;
  transcriptText?: string;
  maxSpeakers?: number;
  extractChunk?: (dialogue: string) => Promise<{
    decisions?: unknown[];
    openQuestions?: unknown[];
    tasks?: unknown[];
  }>;
}): Promise<{
  meeting: MeetingSessionRecord;
  newSegments: MeetingSegmentRecord[];
  newActionItems: ActionItemRecord[];
}> {
  const { store, userId, meetingId, chunkIndex, startSeconds, durationSeconds } = opts;
  const meeting = await store.getMeetingSession(userId, meetingId);
  if (!meeting) throw new Error("Meeting session not found");
  if (meeting.status === "finalized") {
    return { meeting, newSegments: [], newActionItems: [] };
  }

  let rawTranscript = String(opts.transcriptText || "").trim();

  if (!rawTranscript && opts.audioBase64) {
    const mime = opts.mimeType || "audio/wav";
    const maxSpeakers = Math.max(2, Math.min(8, Number(opts.maxSpeakers) || 4));
    // Prefer Cloud STT diarization when configured; fall back seamlessly to Gemini 3.8 Flash multimodal diarization
    try {
      const stt = await transcribeWithCloudStt(opts.audioBase64, {
        mimeType: mime,
        maxSpeakers,
      });
      if (stt?.text?.trim()) {
        rawTranscript = stt.text.trim();
      }
    } catch (err) {
      console.warn(
        `[meeting-studio] Cloud STT chunk #${chunkIndex} failed (falling back to Gemini):`,
        err instanceof Error ? err.message : String(err),
      );
    }

    if (!rawTranscript) {
      const prompt = [
        `Transcribe this meeting audio segment with speaker diarization (up to ${maxSpeakers} distinct speakers).`,
        "Format each speaker turn on its own line as: Speaker 1: <spoken text>",
        "Preserve names, dates, numbers, and commitments accurately. Output ONLY the diarized transcript.",
      ].join("\n");
      const res = await askAgent(
        audioTranscriber,
        [
          { text: prompt },
          { inlineData: { mimeType: mime, data: opts.audioBase64 } },
        ] as any,
        { userId },
      );
      rawTranscript = (res.text || "").trim();
    }
  }

  const newSegments = parseDiarizedLines(
    rawTranscript,
    chunkIndex,
    startSeconds,
    durationSeconds,
    meeting.speakerNames,
  );

  const extractedDecisions: string[] = [];
  const extractedQuestions: string[] = [];
  const candidateTasks: ExtractedChunkTask[] = [];

  if (newSegments.length > 0) {
    const chunkDialogue = newSegments.map(s => `${s.speakerLabel}: ${s.text}`).join("\n");
    let shouldExtract = true;
    if (!opts.extractChunk && isDecisionsApiEnabled()) {
      try {
        const triage = await triageMeetingChunkWithDecisions(chunkDialogue);
        if (triage) {
          emitDecisionTelemetry(
            "meeting_chunk_triage",
            triage.shouldRunExtraction
              ? `Meeting chunk #${chunkIndex} routed to extraction (action=${triage.hasActionItemProb.toFixed(2)}, decision=${triage.hasDecisionProb.toFixed(2)}, ${triage.latencyMs}ms)`
              : `Meeting chunk #${chunkIndex} skipped as small talk (smallTalk=${triage.isSmallTalkProb.toFixed(2)}, ${triage.latencyMs}ms)`,
            {
              chunkIndex,
              shouldRunExtraction: triage.shouldRunExtraction,
              hasDecisionProb: Number(triage.hasDecisionProb.toFixed(2)),
              hasActionItemProb: Number(triage.hasActionItemProb.toFixed(2)),
              isSmallTalkProb: Number(triage.isSmallTalkProb.toFixed(2)),
              latencyMs: triage.latencyMs,
            },
            userId,
          );
        }
        if (triage && !triage.shouldRunExtraction) {
          shouldExtract = false;
          console.log(
            `[meeting-studio] Decisions API triage skipped filler chunk #${chunkIndex} (smallTalk=${triage.isSmallTalkProb.toFixed(2)}, ${triage.latencyMs}ms)`,
          );
        }
      } catch {
        // Non-fatal: fall through to generative extraction
      }
    }
    if (shouldExtract) {
      try {
        const parsed = opts.extractChunk
          ? await opts.extractChunk(chunkDialogue)
          : JSON.parse(
              cleanJsonString(
                (
                  await askAgent(
                    audioTranscriber,
                    [
                      "Extract concrete commitments, decisions, and open questions from this meeting excerpt.",
                      "Return ONLY valid JSON: { \"decisions\": [\"...\"], \"openQuestions\": [\"...\"], \"tasks\": [{\"title\":\"...\",\"assignee\":\"Speaker or name\",\"dueDate\":\"YYYY-MM-DD optional\",\"notes\":\"...\"}] }",
                      "Keep lists empty if none exist. Never invent items.",
                      "",
                      chunkDialogue,
                    ].join("\n"),
                    { userId },
                  )
                ).text || "{}",
              ),
            );
        if (Array.isArray(parsed?.decisions)) {
          for (const d of parsed.decisions.slice(0, 4)) {
            const clean = String(d || "").trim().slice(0, 220);
            if (clean) extractedDecisions.push(clean);
          }
        }
        if (Array.isArray(parsed?.openQuestions)) {
          for (const q of parsed.openQuestions.slice(0, 4)) {
            const clean = String(q || "").trim().slice(0, 220);
            if (clean) extractedQuestions.push(clean);
          }
        }
        if (Array.isArray(parsed?.tasks)) {
          for (const rawTask of parsed.tasks.slice(0, 5)) {
            const t = rawTask as Record<string, unknown> | null | undefined;
            const title = String(t?.title || "").trim().slice(0, 180);
            if (!title) continue;
            candidateTasks.push({
              title,
              notes: String(t?.notes || "").trim().slice(0, 400),
              rawAssignee: String(t?.assignee || "").trim().slice(0, 64),
              dueDate: typeof t?.dueDate === "string" && /^\d{4}-\d{2}-\d{2}/.test(t.dueDate) ? t.dueDate.slice(0, 10) : undefined,
            });
          }
        }
      } catch {
        // Non-fatal: still save the diarized transcript segments cleanly
      }
    }
  }

  // Re-read the latest meeting record right before committing (serialized per-meeting to prevent
  // concurrent chunk uploads, speaker renames, or finalization from clobbering state or writing
  // orphaned action items after finalization).
  let skippedFinalized = false;
  let committedSegments: MeetingSegmentRecord[] = [];
  const committedActionItems: ActionItemRecord[] = [];
  const updated = await withMeetingWriteLock(`${userId}:${meetingId}`, async () => {
    const latest = (await store.getMeetingSession(userId, meetingId)) ?? meeting;
    if (latest.status === "finalized") {
      skippedFinalized = true;
      return latest;
    }
    // Relabel newly extracted segments using any concurrent speaker renames committed while STT/LLM ran.
    const syncedNewSegments = newSegments.map(seg => ({
      ...seg,
      speakerLabel: latest.speakerNames[seg.speakerId] || seg.speakerLabel,
    }));
    committedSegments = syncedNewSegments;

    // Deduplicate & persist candidate tasks under the per-meeting lock using the latest speakerNames.
    if (candidateTasks.length > 0) {
      const existingActions = await store.listActionItems(userId, { sessionId: latest.id });
      const now = new Date().toISOString();
      for (const task of candidateTasks) {
        if (
          existingActions.some(ex => isSameishText(ex.title, task.title)) ||
          committedActionItems.some(ex => isSameishText(ex.title, task.title))
        ) {
          continue;
        }
        const resolvedAssignee = task.rawAssignee
          ? (latest.speakerNames[task.rawAssignee] || task.rawAssignee)
          : undefined;
        const record: ActionItemRecord = {
          id: `act_mtg_${crypto.randomUUID().slice(0, 10)}`,
          userId,
          sessionId: latest.id,
          kind: "task",
          title: task.title,
          notes: task.notes,
          status: "pending",
          dueDate: task.dueDate,
          speaker: resolvedAssignee,
          assignee: resolvedAssignee,
          uncertain: false,
          explicitCommand: true,
          tags: ["meeting"],
          createdAt: now,
          updatedAt: now,
        };
        await store.upsertActionItem(record);
        committedActionItems.push(record);
      }
    }

    // Idempotent per chunkIndex: replace prior segments from this exact chunkIndex (handles retries cleanly)
    // and sort chronologically by (chunkIndex, startSeconds) so out-of-order arrivals never scramble transcripts.
    const existingOtherChunks = latest.segments.filter(s => s.chunkIndex !== chunkIndex);
    const mergedSegments = [...existingOtherChunks, ...syncedNewSegments]
      .sort((a, b) => (a.chunkIndex !== b.chunkIndex ? a.chunkIndex - b.chunkIndex : a.startSeconds - b.startSeconds))
      .slice(-600);
    const mergedDecisions = [...latest.decisions];
    for (const d of extractedDecisions) {
      if (!mergedDecisions.some(ex => isSameishText(ex, d))) {
        mergedDecisions.push(d);
      }
    }
    const mergedQuestions = [...latest.openQuestions];
    for (const q of extractedQuestions) {
      if (!mergedQuestions.some(ex => isSameishText(ex, q))) {
        mergedQuestions.push(q);
      }
    }
    const nextDuration = Math.max(latest.durationSeconds, Math.round(startSeconds + durationSeconds));
    return store.upsertMeetingSession({
      ...latest,
      segments: mergedSegments,
      decisions: mergedDecisions.slice(0, 40),
      openQuestions: mergedQuestions.slice(0, 30),
      actionItemIds: [...new Set([...latest.actionItemIds, ...committedActionItems.map(a => a.id)])],
      durationSeconds: nextDuration,
    });
  });

  if (skippedFinalized) {
    return { meeting: updated, newSegments: [], newActionItems: [] };
  }
  return { meeting: updated, newSegments: committedSegments, newActionItems: committedActionItems };
}

const meetingWriteLocks = new Map<string, Promise<unknown>>();

async function withMeetingWriteLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prior = meetingWriteLocks.get(key) ?? Promise.resolve();
  let release!: () => void;
  const next = new Promise<void>(resolve => { release = resolve; });
  const chained = prior.then(() => next);
  meetingWriteLocks.set(key, chained);
  await prior;
  try {
    return await fn();
  } finally {
    release();
    if (meetingWriteLocks.get(key) === chained) {
      meetingWriteLocks.delete(key);
    }
  }
}

export async function renameMeetingSpeakers(opts: {
  store: DataStore;
  userId: string;
  meetingId: string;
  speakerNames: Record<string, string>;
}): Promise<MeetingSessionRecord> {
  const { store, userId, meetingId, speakerNames } = opts;
  return withMeetingWriteLock(`${userId}:${meetingId}`, async () => {
    const meeting = await store.getMeetingSession(userId, meetingId);
    if (!meeting) throw new Error("Meeting session not found");

    const mergedNames: Record<string, string> = { ...meeting.speakerNames };
    for (const [k, v] of Object.entries(speakerNames)) {
      const cleanKey = k.trim().slice(0, 40);
      const cleanVal = v.trim().slice(0, 60);
      if (cleanKey && cleanVal) mergedNames[cleanKey] = cleanVal;
    }

    const relabeledSegments = meeting.segments.map(s => ({
      ...s,
      speakerLabel: mergedNames[s.speakerId] || s.speakerLabel,
    }));

    // Also update assignees on extracted meeting action items so owner names match immediately
    const meetingActions = await store.listActionItems(userId, { sessionId: meeting.id });
    await Promise.all(
      meetingActions.map(async item => {
        const nextAssignee = item.assignee && mergedNames[item.assignee] ? mergedNames[item.assignee] : item.assignee;
        const nextSpeaker = item.speaker && mergedNames[item.speaker] ? mergedNames[item.speaker] : item.speaker;
        if (nextAssignee !== item.assignee || nextSpeaker !== item.speaker) {
          await store.updateActionItem(userId, item.id, {
            assignee: nextAssignee,
            speaker: nextSpeaker,
          }).catch(() => {});
        }
      }),
    );

    return store.upsertMeetingSession({
      ...meeting,
      speakerNames: mergedNames,
      segments: relabeledSegments,
    });
  });
}

export interface FinalizeMeetingResult {
  meeting: MeetingSessionRecord;
  session: SessionRecord;
  report: WhitePaperReport;
  actionItems: ActionItemRecord[];
}

const finalizeInFlight = new Map<string, Promise<FinalizeMeetingResult>>();

export async function finalizeMeetingSession(opts: {
  store: DataStore;
  userId: string;
  meetingId: string;
  title?: string;
}): Promise<FinalizeMeetingResult> {
  const lockKey = `${opts.userId}:${opts.meetingId}`;
  const existingRun = finalizeInFlight.get(lockKey);
  if (existingRun) {
    return existingRun;
  }

  const run = finalizeMeetingSessionImpl(opts, lockKey);
  finalizeInFlight.set(lockKey, run);
  try {
    return await run;
  } finally {
    if (finalizeInFlight.get(lockKey) === run) {
      finalizeInFlight.delete(lockKey);
    }
  }
}

async function finalizeMeetingSessionImpl(
  opts: {
    store: DataStore;
    userId: string;
    meetingId: string;
    title?: string;
  },
  lockKey: string,
): Promise<FinalizeMeetingResult> {
  const { store, userId, meetingId } = opts;
  const meeting = await store.getMeetingSession(userId, meetingId);
  if (!meeting) throw new Error("Meeting session not found");

  const finalTitle = String(opts.title || "").trim().slice(0, 120) || meeting.title;
  const prefs = await store.getPreferences(userId).catch(() => null);

  const initialTranscript = meeting.segments
    .map(s => `${meeting.speakerNames[s.speakerId] || s.speakerLabel}: ${s.text}`)
    .join("\n");

  let synthesizedAbstract: string | null = null;
  let synthesizedMinutes: string | null = null;

  if (initialTranscript.length >= 60) {
    try {
      const synth = await askAgent(
        audioTranscriber,
        [
          "You are an executive Chief of Staff synthesizing structured Meeting Minutes.",
          `Meeting Title: ${finalTitle}`,
          `Duration: ${formatMeetingDurationLabel(meeting.durationSeconds)}`,
          `Known Decisions: ${meeting.decisions.join("; ") || "None noted"}`,
          `Known Open Questions: ${meeting.openQuestions.join("; ") || "None noted"}`,
          "",
          "Return ONLY valid JSON: { \"abstract\": \"2-3 sentence executive summary\", \"minutesMarkdown\": \"Clean GFM with ## 1. Executive Summary, ## 2. Decisions Made, ## 3. Action Items by Owner (GFM table), ## 4. Key Discussion Themes, ## 5. Next Steps\" }",
          "",
          "TRANSCRIPT:",
          initialTranscript.slice(0, 24_000),
        ].join("\n"),
        { userId },
      );
      const parsed = JSON.parse(cleanJsonString(synth.text || "{}"));
      if (typeof parsed.abstract === "string" && parsed.abstract.trim().length >= 20) {
        synthesizedAbstract = parsed.abstract.trim().slice(0, 600);
      }
      if (typeof parsed.minutesMarkdown === "string" && parsed.minutesMarkdown.trim().length >= 80) {
        synthesizedMinutes = parsed.minutesMarkdown.trim();
      }
    } catch {
      // Fall back cleanly to deterministic minutes
    }
  }

  // Commit finalized state inside the per-meeting write lock after re-reading the latest record,
  // so concurrent chunk uploads, action edits, or speaker renames that landed during synthesis are never clobbered.
  const committed = await withMeetingWriteLock(lockKey, async () => {
    const latest = (await store.getMeetingSession(userId, meetingId)) ?? meeting;
    const actionItems = await store.listActionItems(userId, { sessionId: latest.id });

    const effectiveRenames: Record<string, string> = { ...latest.speakerNames };
    for (const [rawId, prevName] of Object.entries(meeting.speakerNames)) {
      const nextName = latest.speakerNames[rawId];
      if (prevName && nextName && prevName !== nextName) {
        effectiveRenames[prevName] = nextName;
      }
    }

    const fullTranscript = latest.segments
      .map(s => `${latest.speakerNames[s.speakerId] || s.speakerLabel}: ${s.text}`)
      .join("\n");

    const executiveSummary = synthesizedAbstract
      ? applySpeakerNamesToText(synthesizedAbstract, effectiveRenames)
      : `${finalTitle} (${formatMeetingDurationLabel(latest.durationSeconds)}) — ${latest.decisions.length} decisions and ${actionItems.length} action items captured.`;
    const minutesMarkdown = synthesizedMinutes
      ? applySpeakerNamesToText(synthesizedMinutes, effectiveRenames)
      : compileDeterministicMinutesMarkdown({ ...latest, title: finalTitle }, actionItems);

    const now = new Date().toISOString();
    const wordCount = Math.max(1, fullTranscript.split(/\s+/).filter(Boolean).length);

    // 1. Save as a first-class SessionRecord so it shows up in Memory & Search immediately
    const session: SessionRecord = await store.upsertSession({
      id: latest.id,
      userId,
      title: finalTitle,
      rawText: fullTranscript || `${finalTitle} (meeting minutes)`,
      liveSummary: executiveSummary,
      ideasSummary: latest.decisions.length > 0
        ? latest.decisions.map(d => `- ${d}`).join("\n")
        : `- ${executiveSummary}`,
      actionItemIds: actionItems.map(a => a.id),
      wordCount,
      createdAt: latest.createdAt,
      updatedAt: now,
    });

    // 2. Save as a completed WhitePaperReport-compatible Meeting Recap so Google Docs & Slides Studio v2 work in one tap!
    const reportId = meetingReportIdForMeeting(latest.id);
    const participantsCount = new Set(latest.segments.map(s => s.speakerId)).size;
    const report: WhitePaperReport = await store.upsertWhitePaperReport({
      id: reportId,
      userId,
      actionItemId: latest.id,
      query: finalTitle,
      title: finalTitle,
      subtitle: `Executive Meeting Minutes · ${formatMeetingDurationLabel(latest.durationSeconds)}`,
      abstract: executiveSummary,
      keyMetrics: [
        { label: "Duration", value: formatMeetingDurationLabel(latest.durationSeconds) },
        { label: "Participants", value: String(Math.max(1, participantsCount)) },
        { label: "Decisions", value: String(latest.decisions.length) },
        { label: "Action Items", value: String(actionItems.length) },
      ],
      markdown: minutesMarkdown,
      sources: [],
      assets: [],
      style: prefs?.reportStyle || "consulting",
      engine: "meeker-meeting-studio",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: Math.max(1, minutesMarkdown.split(/\s+/).filter(Boolean).length),
      estimatedReadMinutes: Math.max(1, Math.ceil(minutesMarkdown.split(/\s+/).length / 220)),
      createdAt: latest.createdAt,
      updatedAt: now,
    });

    const finalized = await store.upsertMeetingSession({
      ...latest,
      title: finalTitle,
      status: "finalized",
      minutesMarkdown,
      sessionId: session.id,
      reportId: report.id,
      updatedAt: now,
    });

    return { meeting: finalized, session, report, actionItems, now };
  });

  // 3. Send the full meeting to Vertex after saving the searchable archive.
  ingestTranscriptToMemoryBank({
    text: committed.session.rawText,
    mirror: false,
    sessionId: committed.meeting.id,
    userId,
    timestamp: committed.now,
  }).catch(() => {});

  return {
    meeting: committed.meeting,
    session: committed.session,
    report: committed.report,
    actionItems: committed.actionItems,
  };
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const segs = parseDiarizedLines(
    "Speaker 1: Let's ship v2.0.0 on Friday.\nSpeaker 2: Agreed, I will handle the TestFlight upload.",
    0,
    0,
    30,
    { "Speaker 1": "Maya" },
  );
  assert.equal(segs.length, 2);
  assert.equal(segs[0].speakerLabel, "Maya");
  assert.equal(segs[1].speakerLabel, "Speaker 2");
  assert.equal(applySpeakerNamesToText("Speaker 1: Hello\nSpeaker 2: Hi", { "Speaker 1": "Maya" }), "Maya: Hello\nSpeaker 2: Hi");
  assert.equal(
    applySpeakerNamesToText(
      "Speaker 1 and Speaker 10 agreed.\n- **Speaker 1:** owns release\n| Speaker 1 | Ship |",
      { "Speaker 1": "Maya", "Speaker 10": "Jordan" },
    ),
    "Maya and Jordan agreed.\n- **Maya:** owns release\n| Maya | Ship |",
  );

  const sampleMeeting: MeetingSessionRecord = {
    id: "mtg_test",
    userId: "u1",
    title: "Q1 Roadmap Review",
    status: "recording",
    speakerNames: { "Speaker 1": "Maya", "Speaker 2": "Alex" },
    segments: segs,
    decisions: ["Ship v2.0.0 on Friday"],
    openQuestions: ["Confirm APNs key rotation schedule"],
    actionItemIds: ["a1"],
    durationSeconds: 185,
    createdAt: "2026-12-13T00:00:00Z",
    updatedAt: "2026-12-13T00:00:00Z",
  };
  const md = compileDeterministicMinutesMarkdown(sampleMeeting, [
    {
      id: "a1",
      userId: "u1",
      sessionId: "mtg_test",
      kind: "task",
      title: "Upload TestFlight build",
      notes: "",
      status: "pending",
      assignee: "Alex",
      dueDate: "2026-12-18",
      uncertain: false,
      explicitCommand: true,
      createdAt: "2026-12-13T00:00:00Z",
      updatedAt: "2026-12-13T00:00:00Z",
    },
  ]);
  assert.ok(md.includes("3m 05s"));
  assert.ok(md.includes("Maya, Alex"));
  assert.ok(md.includes("Ship v2.0.0 on Friday"));
  assert.ok(md.includes("| Alex | Upload TestFlight build |"));

  // Verify finalizeMeetingSession write-lock preservation, concurrent-finalize coalescing, and finalized chunk guard
  (async () => {
    let storedMeeting: MeetingSessionRecord = {
      id: "mtg_race",
      userId: "u1",
      title: "Race Check",
      status: "recording",
      speakerNames: {},
      segments: [
        {
          id: "seg_0",
          chunkIndex: 0,
          speakerId: "Speaker 1",
          speakerLabel: "Speaker 1",
          startSeconds: 0,
          endSeconds: 10,
          text: "Short sync",
          createdAt: "2026-12-13T00:00:00Z",
        },
      ],
      decisions: [],
      openQuestions: [],
      actionItemIds: [],
      durationSeconds: 10,
      createdAt: "2026-12-13T00:00:00Z",
      updatedAt: "2026-12-13T00:00:00Z",
    };
    let upsertReportCount = 0;
    let upsertActionItemCount = 0;
    let firstPrefsDelay = true;
    const storedActions: ActionItemRecord[] = [];
    const mockStore = {
      getMeetingSession: async () => ({
        ...storedMeeting,
        speakerNames: { ...storedMeeting.speakerNames },
        segments: storedMeeting.segments.map(s => ({ ...s })),
      }),
      upsertMeetingSession: async (m: MeetingSessionRecord) => {
        storedMeeting = { ...m };
        return storedMeeting;
      },
      listActionItems: async () => [...storedActions],
      upsertActionItem: async (item: ActionItemRecord) => {
        upsertActionItemCount++;
        storedActions.push(item);
        return item;
      },
      updateActionItem: async () => null,
      getPreferences: async () => {
        if (firstPrefsDelay) {
          firstPrefsDelay = false;
          await new Promise(r => setTimeout(r, 25));
        }
        return null;
      },
      upsertSession: async (s: SessionRecord) => s,
      upsertWhitePaperReport: async (r: WhitePaperReport) => {
        upsertReportCount++;
        return r;
      },
    } as unknown as DataStore;

    // 1. Verify finalizeInFlight cleans up on failure so a retry succeeds cleanly.
    let shouldFailOnce = true;
    const flakyStore = {
      ...mockStore,
      getMeetingSession: async () => {
        if (shouldFailOnce) {
          shouldFailOnce = false;
          throw new Error("Transient store failure");
        }
        return mockStore.getMeetingSession("u1", "mtg_race");
      },
    } as unknown as DataStore;
    await assert.rejects(
      () => finalizeMeetingSession({ store: flakyStore, userId: "u1", meetingId: "mtg_race" }),
      /Transient store failure/,
    );

    // 2. Launch an in-flight chunk whose extraction finishes AFTER finalize commits, alongside
    //    two concurrent finalizations and a concurrent speaker rename.
    let releaseExtraction!: () => void;
    const extractionGate = new Promise<void>(resolve => { releaseExtraction = resolve; });
    const inFlightLateChunk = ingestMeetingChunk({
      store: mockStore,
      userId: "u1",
      meetingId: "mtg_race",
      chunkIndex: 1,
      startSeconds: 10,
      durationSeconds: 10,
      transcriptText: "Speaker 1: Let's ship a follow-up deck",
      extractChunk: async () => {
        await extractionGate;
        return {
          decisions: ["Ship deck"],
          openQuestions: [],
          tasks: [{ title: "Build follow-up deck", assignee: "Speaker 1", notes: "" }],
        };
      },
    });

    const f1 = finalizeMeetingSession({ store: mockStore, userId: "u1", meetingId: "mtg_race", title: "Final Sync" });
    const f2 = finalizeMeetingSession({ store: mockStore, userId: "u1", meetingId: "mtg_race", title: "Final Sync" });
    const rename = renameMeetingSpeakers({
      store: mockStore,
      userId: "u1",
      meetingId: "mtg_race",
      speakerNames: { "Speaker 1": "Elena" },
    });

    const [r1, r2] = await Promise.all([f1, f2, rename]);
    // Now release the in-flight chunk extraction after finalization already committed.
    releaseExtraction();
    const lateInFlightResult = await inFlightLateChunk;

    assert.equal(upsertReportCount, 1, "concurrent finalize calls must coalesce into one persistence run");
    assert.equal(r1.meeting.status, "finalized");
    assert.equal(r2.meeting.status, "finalized");
    assert.equal(r1.meeting.speakerNames["Speaker 1"], "Elena", "finalize must preserve concurrent speaker rename");
    assert.equal(r1.meeting.segments[0].speakerLabel, "Elena");
    assert.ok(r1.session.rawText.includes("Elena: Short sync"));
    assert.equal(upsertActionItemCount, 0, "in-flight chunk resolving after finalize must write zero orphaned action items");
    assert.equal(lateInFlightResult.newActionItems.length, 0);
    assert.equal(lateInFlightResult.newSegments.length, 0);

    // 3. Negative control: late chunk ingestion started after finalization does not mutate segments or action items
    const late = await ingestMeetingChunk({
      store: mockStore,
      userId: "u1",
      meetingId: "mtg_race",
      chunkIndex: 2,
      startSeconds: 20,
      durationSeconds: 10,
      transcriptText: "Speaker 1: Late trailing line",
    });
    assert.equal(late.newSegments.length, 0);
    assert.equal(late.meeting.segments.length, 1);
    assert.equal(upsertActionItemCount, 0);
    console.log("meeting-studio self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
