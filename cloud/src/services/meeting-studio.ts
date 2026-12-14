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
  for (const [rawId, displayName] of Object.entries(speakerNames)) {
    const cleanName = displayName.trim();
    if (!cleanName || cleanName === rawId) continue;
    const escaped = rawId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    out = out.replace(new RegExp(`(^|\\n)${escaped}:`, "g"), `$1${cleanName}:`);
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
}): Promise<{
  meeting: MeetingSessionRecord;
  newSegments: MeetingSegmentRecord[];
  newActionItems: ActionItemRecord[];
}> {
  const { store, userId, meetingId, chunkIndex, startSeconds, durationSeconds } = opts;
  const meeting = await store.getMeetingSession(userId, meetingId);
  if (!meeting) throw new Error("Meeting session not found");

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
    } catch {
      // Fall through to Gemini audio transcription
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

  const newActionItems: ActionItemRecord[] = [];
  const extractedDecisions: string[] = [];
  const extractedQuestions: string[] = [];

  if (newSegments.length > 0) {
    const chunkDialogue = newSegments.map(s => `${s.speakerLabel}: ${s.text}`).join("\n");
    let shouldExtract = true;
    if (isDecisionsApiEnabled()) {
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
        const extraction = await askAgent(
          audioTranscriber,
          [
            "Extract concrete commitments, decisions, and open questions from this meeting excerpt.",
            "Return ONLY valid JSON: { \"decisions\": [\"...\"], \"openQuestions\": [\"...\"], \"tasks\": [{\"title\":\"...\",\"assignee\":\"Speaker or name\",\"dueDate\":\"YYYY-MM-DD optional\",\"notes\":\"...\"}] }",
            "Keep lists empty if none exist. Never invent items.",
            "",
            chunkDialogue,
          ].join("\n"),
          { userId },
        );
        const parsed = JSON.parse(cleanJsonString(extraction.text || "{}"));
        if (Array.isArray(parsed.decisions)) {
          for (const d of parsed.decisions.slice(0, 4)) {
            const clean = String(d || "").trim().slice(0, 220);
            if (clean && !meeting.decisions.some(ex => isSameishText(ex, clean))) {
              extractedDecisions.push(clean);
            }
          }
        }
        if (Array.isArray(parsed.openQuestions)) {
          for (const q of parsed.openQuestions.slice(0, 4)) {
            const clean = String(q || "").trim().slice(0, 220);
            if (clean && !meeting.openQuestions.some(ex => isSameishText(ex, clean))) {
              extractedQuestions.push(clean);
            }
          }
        }
        if (Array.isArray(parsed.tasks)) {
          const existingActions = await store.listActionItems(userId, { sessionId: meeting.id });
          const now = new Date().toISOString();
          for (const t of parsed.tasks.slice(0, 5)) {
            const title = String(t?.title || "").trim().slice(0, 180);
            if (!title) continue;
            if (existingActions.some(ex => isSameishText(ex.title, title))) continue;
            const rawAssignee = String(t?.assignee || "").trim().slice(0, 64);
            const resolvedAssignee = rawAssignee ? (meeting.speakerNames[rawAssignee] || rawAssignee) : undefined;
            const record: ActionItemRecord = {
              id: `act_mtg_${crypto.randomUUID().slice(0, 10)}`,
              userId,
              sessionId: meeting.id,
              kind: "task",
              title,
              notes: String(t?.notes || "").trim().slice(0, 400),
              status: "pending",
              dueDate: typeof t?.dueDate === "string" && /^\d{4}-\d{2}-\d{2}/.test(t.dueDate) ? t.dueDate.slice(0, 10) : undefined,
              speaker: resolvedAssignee,
              assignee: resolvedAssignee,
              uncertain: false,
              explicitCommand: true,
              tags: ["meeting"],
              createdAt: now,
              updatedAt: now,
            };
            await store.upsertActionItem(record);
            newActionItems.push(record);
          }
        }
      } catch {
        // Non-fatal: still save the diarized transcript segments cleanly
      }
    }
  }

  const nextDuration = Math.max(meeting.durationSeconds, Math.round(startSeconds + durationSeconds));
  const updated = await store.upsertMeetingSession({
    ...meeting,
    segments: [...meeting.segments, ...newSegments].slice(-600),
    decisions: [...meeting.decisions, ...extractedDecisions].slice(0, 40),
    openQuestions: [...meeting.openQuestions, ...extractedQuestions].slice(0, 30),
    actionItemIds: [...new Set([...meeting.actionItemIds, ...newActionItems.map(a => a.id)])],
    durationSeconds: nextDuration,
  });

  return { meeting: updated, newSegments, newActionItems };
}

export async function renameMeetingSpeakers(opts: {
  store: DataStore;
  userId: string;
  meetingId: string;
  speakerNames: Record<string, string>;
}): Promise<MeetingSessionRecord> {
  const { store, userId, meetingId, speakerNames } = opts;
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

  return await store.upsertMeetingSession({
    ...meeting,
    speakerNames: mergedNames,
    segments: relabeledSegments,
  });
}

export async function finalizeMeetingSession(opts: {
  store: DataStore;
  userId: string;
  meetingId: string;
  title?: string;
}): Promise<{
  meeting: MeetingSessionRecord;
  session: SessionRecord;
  report: WhitePaperReport;
  actionItems: ActionItemRecord[];
}> {
  const { store, userId, meetingId } = opts;
  const meeting = await store.getMeetingSession(userId, meetingId);
  if (!meeting) throw new Error("Meeting session not found");

  const finalTitle = String(opts.title || "").trim().slice(0, 120) || meeting.title;
  const actionItems = await store.listActionItems(userId, { sessionId: meeting.id });
  const prefs = await store.getPreferences(userId).catch(() => null);

  const fullTranscript = meeting.segments
    .map(s => `${meeting.speakerNames[s.speakerId] || s.speakerLabel}: ${s.text}`)
    .join("\n");

  let executiveSummary = `${finalTitle} (${formatMeetingDurationLabel(meeting.durationSeconds)}) — ${meeting.decisions.length} decisions and ${actionItems.length} action items captured.`;
  let minutesMarkdown = compileDeterministicMinutesMarkdown({ ...meeting, title: finalTitle }, actionItems);

  if (fullTranscript.length >= 60) {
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
          fullTranscript.slice(0, 24_000),
        ].join("\n"),
        { userId },
      );
      const parsed = JSON.parse(cleanJsonString(synth.text || "{}"));
      if (typeof parsed.abstract === "string" && parsed.abstract.trim().length >= 20) {
        executiveSummary = parsed.abstract.trim().slice(0, 600);
      }
      if (typeof parsed.minutesMarkdown === "string" && parsed.minutesMarkdown.trim().length >= 80) {
        minutesMarkdown = parsed.minutesMarkdown.trim();
      }
    } catch {
      // Fall back cleanly to deterministic minutes
    }
  }

  const now = new Date().toISOString();
  const wordCount = Math.max(1, fullTranscript.split(/\s+/).filter(Boolean).length);

  // 1. Save as a first-class SessionRecord so it shows up in Memory & Search immediately
  const session: SessionRecord = await store.upsertSession({
    id: meeting.id,
    userId,
    title: finalTitle,
    rawText: fullTranscript || `${finalTitle} (meeting minutes)`,
    liveSummary: executiveSummary,
    ideasSummary: meeting.decisions.length > 0
      ? meeting.decisions.map(d => `- ${d}`).join("\n")
      : `- ${executiveSummary}`,
    actionItemIds: actionItems.map(a => a.id),
    wordCount,
    createdAt: meeting.createdAt,
    updatedAt: now,
  });

  // 2. Save as a completed WhitePaperReport-compatible Meeting Recap so Google Docs & Slides Studio v2 work in one tap!
  const reportId = meetingReportIdForMeeting(meeting.id);
  const participantsCount = new Set(meeting.segments.map(s => s.speakerId)).size;
  const report: WhitePaperReport = await store.upsertWhitePaperReport({
    id: reportId,
    userId,
    actionItemId: meeting.id,
    query: finalTitle,
    title: finalTitle,
    subtitle: `Executive Meeting Minutes · ${formatMeetingDurationLabel(meeting.durationSeconds)}`,
    abstract: executiveSummary,
    keyMetrics: [
      { label: "Duration", value: formatMeetingDurationLabel(meeting.durationSeconds) },
      { label: "Participants", value: String(Math.max(1, participantsCount)) },
      { label: "Decisions", value: String(meeting.decisions.length) },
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
    createdAt: meeting.createdAt,
    updatedAt: now,
  });

  // 3. Index into Vertex AI Memory Bank & Firestore memory mirror
  ingestTranscriptToMemoryBank({
    text: `${finalTitle}\n${executiveSummary}\n\n${fullTranscript.slice(0, 12_000)}`,
    sessionId: meeting.id,
    userId,
    timestamp: now,
  }).catch(() => {});

  const finalized = await store.upsertMeetingSession({
    ...meeting,
    title: finalTitle,
    status: "finalized",
    minutesMarkdown,
    sessionId: session.id,
    reportId: report.id,
    updatedAt: now,
  });

  return { meeting: finalized, session, report, actionItems };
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
  console.log("meeting-studio self-check ✓");
}
