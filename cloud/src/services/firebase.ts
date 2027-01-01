// Firebase Admin + Firestore data layer with seamless InMemory fallback for local sandbox/tests.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import crypto from "node:crypto";
import type { Request, Response, NextFunction } from "express";
import admin from "firebase-admin";
import type {
  ActionItemRecord,
  ActionPriority,
  DevicePushRegistration,
  EphemeralSlideMediaToken,
  MeetingSessionRecord,
  PlanPayload,
  ReportShareLink,
  SessionRecord,
  UserPreferences,
  WhitePaperAssetBlob,
  WhitePaperReport,
  WidgetSnapshot,
} from "../types";
import { emitUserSyncEvent } from "./sync-events";
import { indexedMemory, memoryTerms, rankMemory, sessionMemory } from "./memory-search";
import { createKeyedSingleflight, deriveSessionTitle, isSameItem, safeSeg } from "../utils/server-utils";

export const MAX_DEVICES_PER_USER = 10;

function mergeDevicePushRegistration(
  existing: Partial<DevicePushRegistration> | undefined,
  incoming: DevicePushRegistration,
  devId: string,
  nowIso: string,
): DevicePushRegistration {
  const clean: DevicePushRegistration = {
    ...incoming,
    deviceId: devId,
    updatedAt: nowIso,
  };
  const apns = incoming.apnsToken?.trim() || existing?.apnsToken?.trim() || undefined;
  const fcm = incoming.fcmToken?.trim() || existing?.fcmToken?.trim() || undefined;
  const lastYmd = incoming.lastBriefingDateYmd?.trim() || existing?.lastBriefingDateYmd?.trim() || undefined;
  if (apns) clean.apnsToken = apns;
  else delete clean.apnsToken;
  if (fcm) clean.fcmToken = fcm;
  else delete clean.fcmToken;
  if (lastYmd) clean.lastBriefingDateYmd = lastYmd;
  else delete clean.lastBriefingDateYmd;
  return clean;
}

export function briefingScheduleDocId(userId: string, deviceId: string): string {
  const devId = safeSeg(deviceId, "dev");
  const digest = crypto
    .createHash("sha256")
    .update(`${userId}\0${devId}`)
    .digest("hex")
    .slice(0, 48);
  return `sched_${digest}`;
}

export interface MemoryMirrorEntry {
  origin?: "session" | "standalone";
  editedAt?: string;
  id: string;
  userId: string;
  sessionId: string;
  text: string;
  author: string;
  timestamp: string;
}

export interface SyncPlanOptions {
  conversation?: boolean;
  reconcileEdits?: boolean;
  transcriptText?: string;
}

export interface SyncPlanResult {
  items: ActionItemRecord[];
  prunedExternal: ActionItemRecord[];
  refinedExternal: ActionItemRecord[];
  /** Existing records returned unchanged, including any manual edits. */
  preservedIds?: ReadonlySet<string>;
}

export interface AccountMergeResult {
  sessionsMerged: number;
  actionsMerged: number;
  reportsMerged: number;
  assetsMerged: number;
  memoriesMerged: number;
  meetingsMerged?: number;
  shareLinksMigrated?: number;
}

export interface WhitePaperAssetStreamDescriptor {
  assetId: string;
  fileName: string;
  mimeType: string;
  byteSize: number;
  storageBackend: "gcs" | "buffer";
  /** Opens a readable stream for GCS objects (supports optional inclusive start/end byte range). */
  createReadStream?: (range?: { start?: number; end?: number }) => NodeJS.ReadableStream;
  /** Issues a short-lived V4 GCS Signed URL so large (>24 MiB) MP4 downloads bypass Cloud Run's 32 MiB HTTP/1.1 response cap. */
  getSignedUrl?: (opts?: { expiresSeconds?: number; responseDisposition?: string }) => Promise<string>;
  /** Present for non-GCS legacy Firestore or InMemory blobs. */
  data?: Buffer;
}

type SessionPatch = Partial<Pick<SessionRecord,
  "title" | "ideasSummary" | "liveSummary" | "rawText" | "correctedText" | "wordCount" | "actionItemIds" | "mathExpressions" | "visuals" | "memoryEditedAt"
>>;

function revisedSession(cur: SessionRecord, patch: SessionPatch): SessionRecord {
  const updatedAt = new Date(Math.max(Date.now(), (Date.parse(cur.updatedAt) || 0) + 1)).toISOString();
  return { ...cur, ...patch, id: cur.id, userId: cur.userId, updatedAt };
}

export interface DataStore {
  readonly backend: "firestore" | "memory";
  readonly firestoreDb?: FirebaseFirestore.Firestore;
  upsertSession(session: SessionRecord): Promise<SessionRecord>;
  updateSession(
    userId: string,
    sessionId: string,
    patch: SessionPatch,
    expectedUpdatedAt?: string,
  ): Promise<SessionRecord | null>;
  listSessions(userId: string, limit?: number): Promise<SessionRecord[]>;
  getSession(userId: string, sessionId: string): Promise<SessionRecord | null>;
  deleteSession(userId: string, sessionId: string): Promise<void>;

  syncPlanActionItems(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<ActionItemRecord[]>;
  syncPlanActionItemsDetailed(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<SyncPlanResult>;
  listActionItems(userId: string, filter?: { status?: string; kind?: string; sessionId?: string }): Promise<ActionItemRecord[]>;
  getActionItem(userId: string, itemId: string): Promise<ActionItemRecord | null>;
  upsertActionItem(item: ActionItemRecord): Promise<ActionItemRecord>;
  updateActionItem(userId: string, itemId: string, patch: Partial<ActionItemRecord>): Promise<ActionItemRecord | null>;
  deleteActionItem(userId: string, itemId: string): Promise<void>;

  getPreferences(userId: string): Promise<UserPreferences>;
  updatePreferences(userId: string, patch: Partial<UserPreferences>): Promise<UserPreferences>;

  saveMemoryMirror(entry: MemoryMirrorEntry): Promise<void>;
  deleteMemoryMirror(userId: string, sessionId: string): Promise<void>;
  searchMemoryMirror(userId: string, query: string, limit?: number, hints?: string[]): Promise<MemoryMirrorEntry[]>;

  upsertWhitePaperReport(report: WhitePaperReport): Promise<WhitePaperReport>;
  updateWhitePaperReport(
    userId: string,
    reportId: string,
    mutator: (current: WhitePaperReport) => WhitePaperReport | null,
  ): Promise<WhitePaperReport | null>;
  getWhitePaperReport(userId: string, reportId: string): Promise<WhitePaperReport | null>;
  listWhitePaperReports(userId: string, limit?: number): Promise<WhitePaperReport[]>;
  listWhitePaperReportArtifactSummaries(userId: string, limit?: number): Promise<WhitePaperReport[]>;
  deleteWhitePaperReport(userId: string, reportId: string): Promise<void>;
  saveWhitePaperAssetBlob(userId: string, reportId: string, blob: WhitePaperAssetBlob): Promise<void>;
  getWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<WhitePaperAssetBlob | null>;
  openWhitePaperAssetStream(userId: string, reportId: string, assetId: string): Promise<WhitePaperAssetStreamDescriptor | null>;
  deleteWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<void>;

  saveEphemeralSlideMediaToken(entry: EphemeralSlideMediaToken): Promise<void>;
  getEphemeralSlideMediaToken(token: string): Promise<EphemeralSlideMediaToken | null>;
  deleteEphemeralSlideMediaToken(token: string): Promise<void>;

  saveReportShareLink(link: ReportShareLink): Promise<ReportShareLink>;
  getReportShareLink(token: string): Promise<ReportShareLink | null>;
  getActiveShareLinkForReport(userId: string, reportId: string): Promise<ReportShareLink | null>;
  revokeReportShareLinks(userId: string, reportId: string): Promise<number>;
  incrementShareLinkViewCount(token: string): Promise<void>;

  upsertDevicePushRegistration(reg: DevicePushRegistration): Promise<DevicePushRegistration>;
  listDevicePushRegistrations(userId: string): Promise<DevicePushRegistration[]>;
  listEnabledBriefingDevices(limit?: number): Promise<DevicePushRegistration[]>;
  markDeviceBriefingSent(userId: string, deviceId: string, ymd: string): Promise<void>;
  deleteDevicePushRegistration(userId: string, deviceId: string): Promise<void>;

  upsertMeetingSession(meeting: MeetingSessionRecord): Promise<MeetingSessionRecord>;
  getMeetingSession(userId: string, meetingId: string): Promise<MeetingSessionRecord | null>;
  listMeetingSessions(userId: string, limit?: number): Promise<MeetingSessionRecord[]>;

  mergeAccountData(fromUserId: string, toUserId: string): Promise<AccountMergeResult>;

  buildWidgetSnapshot(userId: string): Promise<WidgetSnapshot>;
}

export const defaultPreferences = (): UserPreferences => ({
  autonomyMode: "manual",
  allowUncertain: false,
  enableDiarization: false,
  maxSpeakers: 2,
  syncAppleCalendar: true,
  syncAppleReminders: true,
  enableHaptics: true,
  reportStyle: "editorial",
  editorialVoice: "briefer",
  defaultInfographicOrientation: "portrait",
  timeZone: Intl.DateTimeFormat().resolvedOptions().timeZone || "America/Los_Angeles",
  updatedAt: new Date().toISOString(),
});

const PRIORITY_RANK: Record<ActionPriority, number> = {
  low: 0,
  normal: 1,
  high: 2,
  urgent: 3,
};

export function inferPriorityFromText(text: string): ActionPriority {
  const lower = (text || "").toLowerCase();
  if (/\b(urgent|asap|emergency|immediately|critical|right now)\b/.test(lower)) return "urgent";
  if (/\b(important|priority|deadline|must|crucial|high priority)\b/.test(lower)) return "high";
  if (/\b(someday|whenever|eventually|low priority|maybe later)\b/.test(lower)) return "low";
  return "normal";
}

const EDIT_STOPWORDS = new Set([
  "a", "an", "the", "my", "our", "your", "this", "that", "some", "it", "to", "of", "for", "and",
  "on", "at", "in", "with", "about", "me", "i", "we", "need", "should", "remind", "schedule",
  "add", "put", "calendar", "task", "todo", "please", "today", "tomorrow", "up", "out", "get",
]);

function significantTokens(text?: string): string[] {
  const cleaned = (text || "").toLowerCase().replace(/[^a-z0-9\s]/g, " ").split(/\s+/).filter(Boolean);
  const kept = cleaned.filter(w => w.length >= 2 && !EDIT_STOPWORDS.has(w));
  return kept.length > 0 ? kept : cleaned;
}

/**
 * Returns true when an existing item's distinctive title words are still substantially represented
 * in the edited transcript. Used during `reconcileEdits` so editing away a misheard phrase
 * (e.g. "call frog" -> "call Frank") prunes the obsolete auto-created item instead of leaving
 * ghost tasks/events behind, while preserving legitimate items if the LLM omits them by mistake.
 */
export function itemStillSupportedByTranscript(item: Pick<ActionItemRecord, "title" | "sourceText">, transcriptText: string): boolean {
  const editedNorm = (transcriptText || "").toLowerCase().replace(/[^a-z0-9\s]/g, " ").replace(/\s+/g, " ").trim();
  if (!editedNorm) return false;
  const editedWords = new Set(editedNorm.split(" ").filter(Boolean));
  const titleTokens = significantTokens(item.title);
  if (titleTokens.length === 0) return false;
  const matchedCount = titleTokens.filter(t => editedWords.has(t) || (t.length >= 4 && editedNorm.includes(t))).length;
  const threshold = titleTokens.length <= 2 ? 1.0 : 0.75;
  return matchedCount / titleTokens.length >= threshold;
}

function didRefinableFieldsChange(before: ActionItemRecord, after: ActionItemRecord): boolean {
  return (
    before.title !== after.title ||
    before.notes !== after.notes ||
    (before.start || "") !== (after.start || "") ||
    (before.end || "") !== (after.end || "") ||
    Boolean(before.allDay) !== Boolean(after.allDay) ||
    (before.dueDate || "") !== (after.dueDate || "")
  );
}

const JUNK_AUDIENCE_RX = /^(?:hey|hi|hello|um|uh|so|well|like|ok|okay|please|and|the|a|an|to|for|of|that|this|it|going|forward|me|us|you)$/i;

function sanitizeDeliverableAudience(raw: unknown): string | undefined {
  if (typeof raw !== "string") return undefined;
  const cleaned = raw.replace(/^[\s,.:;!?-]+|[\s,.:;!?-]+$/g, "").trim().slice(0, 80);
  if (cleaned.length < 3) return undefined;
  if (JUNK_AUDIENCE_RX.test(cleaned) || /^(?:hey|hi|hello)\b/i.test(cleaned)) return undefined;
  return cleaned;
}

export function isActionBackgroundJobActive(item: ActionItemRecord): boolean {
  return [
    item.whitePaperStatus, item.googleSlidesStatus, item.googleSheetStatus, item.infographicStatus,
    item.videoStatus, item.parallaxStoryStatus, item.tutorialStatus, item.studyDeckStatus, item.explainerStatus, item.knowledgeMapStatus, item.practiceExamStatus, item.decisionMatrixStatus, item.fullAudioStatus,
  ].some(status => status && status !== "completed" && status !== "failed");
}

export function isOpenProposal(item: ActionItemRecord): boolean {
  return item.status === "pending" && !item.externalId && !isActionBackgroundJobActive(item);
}

// Prefer an exact original phrase or title over a fuzzy hit on another proposal.
// An edited title can differ completely from the words in the transcript.
function conversationKey(text?: string): string {
  return (text ?? "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();
}

// Merge newly extracted plan items into existing durable ActionItemRecords without duplicating settled items.
function mergePlanIntoActionItems(
  userId: string,
  sessionId: string,
  plan: PlanPayload,
  existingForSession: ActionItemRecord[],
  options?: SyncPlanOptions,
): SyncPlanResult {
  const now = new Date().toISOString();
  const out: ActionItemRecord[] = [];
  const claimed = new Set<string>();
  const prunedExternal: ActionItemRecord[] = [];
  const refinedExternal: ActionItemRecord[] = [];
  const conversation = options?.conversation === true;
  const shouldReconcileEdits = Boolean(options?.reconcileEdits && typeof options.transcriptText === "string");
  const preservedIds = new Set<string>();
  if (conversation) {
    for (const item of existingForSession) {
      if (!shouldReconcileEdits || !isOpenProposal(item)) preservedIds.add(item.id);
    }
  } else {
    for (const item of existingForSession) {
      if (item.status === "pending" && !isOpenProposal(item)) preservedIds.add(item.id);
    }
  }

  const upsertFrom = (
    kind: ActionItemRecord["kind"],
    listKey: "calendarEvents" | "tasks" | "searchQueries",
    candidate: Record<string, any>,
    title: string,
    notes: string,
  ) => {
    const available = existingForSession.filter(ex => ex.kind === kind && !claimed.has(ex.id));
    const sourceKey = conversation ? conversationKey(candidate.sourceText) : "";
    const titleKey = conversation ? conversationKey(title) : "";
    const match = (sourceKey ? available.find(ex => conversationKey(ex.sourceText) === sourceKey) : undefined)
      ?? (titleKey ? available.find(ex => conversationKey(ex.title) === titleKey) : undefined)
      ?? available.find(ex => isSameItem(listKey, ex, candidate));
    if (match) claimed.add(match.id);
    if (match && preservedIds.has(match.id)) {
      out.push(match);
      return;
    }
    const settled = match && match.status !== "pending";
    const refinable = match && (match.status === "scheduled" || match.status === "created");

    const record: ActionItemRecord = match
      ? {
          ...match,
          ...(settled && !refinable
            ? {}
            : {
                title: title || match.title,
                notes: notes || match.notes,
                start: candidate.start ?? match.start,
                end: candidate.end ?? match.end,
                allDay: candidate.allDay ?? match.allDay,
                timeZone: candidate.timeZone ?? match.timeZone,
                dueDate: candidate.dueDate || match.dueDate,
                uncertain: Boolean(candidate.uncertain),
                explicitCommand: Boolean(candidate.explicitCommand),
                sourceText: candidate.sourceText ?? match.sourceText,
                speaker: candidate.speaker ?? match.speaker,
                assignee: candidate.assignee ?? match.assignee,
                requestedBy: candidate.requestedBy ?? match.requestedBy,
                ...(kind === "searchQuery"
                  ? {
                      requestedArtifact: candidate.requestedArtifact ?? (candidate.whitePaper ? "whitepaper" : undefined) ?? match.requestedArtifact,
                      requestedSlideCount: candidate.requestedSlideCount ?? match.requestedSlideCount,
                      requestedInfographicOrientation: candidate.requestedInfographicOrientation ?? match.requestedInfographicOrientation,
                      deliverableAudience: sanitizeDeliverableAudience(candidate.audience ?? candidate.deliverableAudience) ?? sanitizeDeliverableAudience(match.deliverableAudience),
                      deliverableInstructions: candidate.instructions ?? candidate.deliverableInstructions ?? match.deliverableInstructions,
                    }
                  : {}),
              }),
          updatedAt: now,
        }
      : {
          // Always mint a server-generated ID so model-supplied IDs can never overwrite existing items.
          id: `act_${crypto.randomUUID().slice(0, 12)}`,
          userId,
          sessionId,
          kind,
          title,
          notes,
          status: "pending",
          start: candidate.start,
          end: candidate.end,
          allDay: candidate.allDay,
          timeZone: candidate.timeZone,
          dueDate: candidate.dueDate || undefined,
          uncertain: Boolean(candidate.uncertain),
          explicitCommand: Boolean(candidate.explicitCommand),
          sourceText: candidate.sourceText,
          speaker: candidate.speaker,
          assignee: candidate.assignee,
          requestedBy: candidate.requestedBy,
          ...(kind === "searchQuery"
            ? {
                requestedArtifact: candidate.requestedArtifact ?? (candidate.whitePaper ? "whitepaper" : undefined),
                requestedSlideCount: typeof candidate.requestedSlideCount === "number" ? candidate.requestedSlideCount : undefined,
                requestedInfographicOrientation: candidate.requestedInfographicOrientation || undefined,
                deliverableAudience: sanitizeDeliverableAudience(candidate.audience || candidate.deliverableAudience),
                deliverableInstructions: candidate.instructions || candidate.deliverableInstructions || undefined,
              }
            : {}),
          priority: kind === "task" ? (candidate.priority ?? inferPriorityFromText(`${title} ${candidate.sourceText || ""}`)) : undefined,
          createdAt: now,
          updatedAt: now,
        };
    if (match && refinable && didRefinableFieldsChange(match, record)) {
      refinedExternal.push(record);
    }
    const alreadyPresent = kind === "searchQuery"
      ? out.some(o => o.id === record.id)
      : out.some(o => o.kind === kind && isSameItem(listKey, o, record));
    if (!alreadyPresent) out.push(record);
  };

  for (const evt of plan.calendarEvents || []) {
    if (evt?.title?.trim()) upsertFrom("calendarEvent", "calendarEvents", evt, evt.title.trim(), evt.description || "");
  }
  for (const task of plan.tasks || []) {
    if (task?.title?.trim()) upsertFrom("task", "tasks", task, task.title.trim(), task.notes || "");
  }
  for (const q of plan.searchQueries || []) {
    if (q?.query?.trim()) {
      const briefParts: string[] = [];
      if (q.requestedArtifact === "slides") {
        briefParts.push(q.requestedSlideCount ? `${q.requestedSlideCount}-slide Google Slides deck` : "Google Slides presentation");
      } else if (q.requestedArtifact === "sheet") {
        briefParts.push("Google Sheet workbook");
      } else if (q.requestedArtifact === "infographic") {
        const orient = q.requestedInfographicOrientation === "landscape" ? "Landscape 16:9" : "Portrait 3:4";
        briefParts.push(`${orient} Infographic`);
      } else if (q.requestedArtifact === "parallax_story") {
        briefParts.push("Interactive 2.5D Parallax Story");
      } else if (q.requestedArtifact === "tutorial") {
        briefParts.push("Step-by-Step Tutorial Guide");
      } else if (q.requestedArtifact === "study_deck") {
        briefParts.push("Spaced-Repetition Flashcard & Quiz Deck");
      } else if (q.requestedArtifact === "interactive_explainer") {
        briefParts.push("Interactive HTML Explainer & Live Model");
      } else if (q.requestedArtifact === "knowledge_map") {
        briefParts.push("Interactive Knowledge Map & Prerequisite Graph");
      } else if (q.requestedArtifact === "practice_exam") {
        briefParts.push("Timed Practice Exam & Auto-Graded Diagnostics");
      } else if (q.requestedArtifact === "decision_matrix") {
        briefParts.push("Weighted Decision Matrix & Trade-Off Workbench");
      } else if (q.requestedArtifact === "whitepaper" || q.whitePaper) {
        briefParts.push("Full illustrated White Paper");
      }
      const cleanAud = sanitizeDeliverableAudience(q.audience);
      if (cleanAud) briefParts.push(`Audience: ${cleanAud}`);
      if (q.notes?.trim()) briefParts.push(q.notes.trim());
      else if (q.instructions?.trim() && briefParts.length > 0) briefParts.push(q.instructions.trim().slice(0, 260));
      upsertFrom(
        "searchQuery",
        "searchQueries",
        { ...q, title: q.query.trim() },
        q.query.trim(),
        briefParts.join(" · "),
      );
    }
  }

  // Conversations retain prior decisions even if the classifier omitted them.
  // Legacy clients also reconcile previously scheduled or created items.
  for (const ex of existingForSession) {
    if (claimed.has(ex.id)) continue;
    if (conversation) {
      if (preservedIds.has(ex.id)) out.push(ex);
      continue;
    }
    if (isOpenProposal(ex)) continue;
    if (
      shouldReconcileEdits &&
      (ex.status === "created" || ex.status === "scheduled") &&
      !itemStillSupportedByTranscript(ex, options!.transcriptText!)
    ) {
      if (ex.externalId) prunedExternal.push(ex);
      out.push({
        ...ex,
        status: "dismissed",
        externalId: undefined,
        updatedAt: now,
      });
      continue;
    }
    out.push(ex);
  }
  return { items: out, prunedExternal, refinedExternal, ...(conversation || preservedIds.size > 0 ? { preservedIds } : {}) };
}

export function localIsoMinuteForTimeZone(date: Date, timeZone?: string): string {
  if (timeZone) {
    try {
      const parts = new Intl.DateTimeFormat("en-CA", {
        timeZone,
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
        hour: "2-digit",
        minute: "2-digit",
        hourCycle: "h23",
      }).formatToParts(date);
      const get = (t: string) => parts.find(p => p.type === t)?.value;
      const y = get("year"), m = get("month"), d = get("day"), h = get("hour"), min = get("minute");
      if (y && m && d && h && min) return `${y}-${m}-${d}T${h}:${min}`;
    } catch {
      // Fall back to UTC if user stored an unrecognized IANA timezone.
    }
  }
  return date.toISOString().slice(0, 16);
}

function localYmdForTimeZone(date: Date, timeZone?: string): string {
  return localIsoMinuteForTimeZone(date, timeZone).slice(0, 10);
}

export function isTimestampOnLocalDate(iso: string | undefined, targetYmd: string, timeZone?: string): boolean {
  if (!iso) return false;
  const parsed = new Date(iso);
  if (Number.isNaN(parsed.getTime())) return false;
  return localYmdForTimeZone(parsed, timeZone) === targetYmd;
}

export function assembleWidgetSnapshot(
  prefs: UserPreferences,
  items: ActionItemRecord[],
  sessions: SessionRecord[],
  now = new Date(),
): WidgetSnapshot {
  const todayYmd = localYmdForTimeZone(now, prefs.timeZone);

  const active = items.filter(i => i.status !== "dismissed" && i.status !== "undone");
  const pendingApprovals = active
    .filter(i => i.status === "pending" && !isActionBackgroundJobActive(i))
    .sort((a, b) => Number(b.explicitCommand) - Number(a.explicitCommand) || b.updatedAt.localeCompare(a.updatedAt));

  const openTasks = active
    .filter(i => i.kind === "task" && i.status !== "completed")
    .sort((a, b) => {
      if (Boolean(a.pinned) !== Boolean(b.pinned)) return a.pinned ? -1 : 1;
      const pA = PRIORITY_RANK[a.priority ?? "normal"];
      const pB = PRIORITY_RANK[b.priority ?? "normal"];
      if (pA !== pB) return pB - pA;
      if (a.dueDate && b.dueDate) return a.dueDate.localeCompare(b.dueDate);
      if (a.dueDate) return -1;
      if (b.dueDate) return 1;
      return b.updatedAt.localeCompare(a.updatedAt);
    });

  const overdueTasksCount = openTasks.filter(
    i => Boolean(i.dueDate && i.dueDate.slice(0, 10) < todayYmd),
  ).length;

  const completedTodayCount = items.filter(
    i => i.kind === "task" && i.status === "completed" && isTimestampOnLocalDate(i.updatedAt, todayYmd, prefs.timeZone),
  ).length;

  const nowLocalMinute = localIsoMinuteForTimeZone(now, prefs.timeZone);
  const upcomingEvents = active
    .filter(i => i.kind === "calendarEvent" && i.start && i.start.slice(0, 16) >= nowLocalMinute)
    .sort((a, b) => (a.start || "").localeCompare(b.start || ""));

  const nextEvent = upcomingEvents[0] ?? active.find(i => i.kind === "calendarEvent") ?? null;
  const recentSession = sessions[0];

  const headline = overdueTasksCount > 0
    ? `${overdueTasksCount} overdue task${overdueTasksCount === 1 ? "" : "s"} need attention`
    : pendingApprovals.length > 0
      ? `${pendingApprovals.length} item${pendingApprovals.length === 1 ? "" : "s"} waiting for review`
      : nextEvent
        ? `Next up: ${nextEvent.title}`
        : openTasks.length > 0
          ? `${openTasks.length} open task${openTasks.length === 1 ? "" : "s"} today`
          : "All clear — tap to capture a thought";

  return {
    generatedAt: now.toISOString(),
    autonomyMode: prefs.autonomyMode,
    allowUncertain: prefs.allowUncertain,
    pendingApprovalsCount: pendingApprovals.length,
    openTasksCount: openTasks.length,
    completedTodayCount,
    overdueTasksCount,
    nextEvent,
    topTasks: openTasks.slice(0, 6),
    pendingApprovals: pendingApprovals.slice(0, 5),
    dailyHeadline: headline,
    recentSessionTitle: recentSession?.title,
  };
}

// Lightweight field projection for Firestore `.select(...)` artifact summary queries.
// Explicitly omits heavy payload fields (markdown, abstract, sources, assets, slidesCritique,
// infographicPrompt, researchBrief, qualityReview) to keep `/actions` hydration fast & low-memory.
const ARTIFACT_SUMMARY_FIELDS = [
  "id",
  "userId",
  "actionItemId",
  "title",
  "query",
  "style",
  "engine",
  "status",
  "stageLabel",
  "progressPercent",
  "updatedAt",
  "createdAt",
  "wordCount",
  "estimatedReadMinutes",
  "originKind",
  "whitePaperVariants",
  "whitePaperActiveVariantId",
  "whitePaperVariantStatus",
  "whitePaperVariantProgress",
  "whitePaperVariantStage",
  "whitePaperVariantError",
  "enrichStatus",
  "enrichStage",
  "enrichError",
  "googleDocUrl",
  "googleDocThemeId",
  "googleDocVariants",
  "googleSlidesUrl",
  "googleSlidesStatus",
  "googleSlidesProgress",
  "googleSlidesStage",
  "googleSlidesCount",
  "googleSlidesThemeId",
  "slidesVariants",
  "googleSlidesVariants",
  "googleSheetUrl",
  "googleSheetStatus",
  "googleSheetProgress",
  "googleSheetStage",
  "googleSheetTabCount",
  "googleSheetThemeId",
  "googleSheetSpecAssetId",
  "googleSheetXlsxAssetId",
  "googleSheetHtmlAssetId",
  "sheetVariants",
  "infographicStatus",
  "infographicProgress",
  "infographicStage",
  "infographicOrientation",
  "infographicAssetId",
  "infographicDriveUrl",
  "infographicThemeId",
  "infographicVariants",
  "videoStatus",
  "videoProgress",
  "videoStage",
  "videoMode",
  "videoAspectRatio",
  "videoNarrationFormat",
  "videoDurationSeconds",
  "videoAssetId",
  "videoThumbnailAssetId",
  "videoVttAssetId",
  "videoChapters",
  "videoDriveUrl",
  "videoThemeId",
  "videoVariants",
  "parallaxStoryStatus",
  "parallaxStoryProgress",
  "parallaxStoryStage",
  "parallaxStoryStyle",
  "parallaxStoryThemeId",
  "parallaxStoryTitle",
  "parallaxStorySceneCount",
  "parallaxStoryLayerCount",
  "parallaxStoryThumbnailAssetId",
  "parallaxStoryActiveVariantId",
  "parallaxStoryError",
  "parallaxStoryVariants",
  "exportedParallaxStoryAt",
  "tutorialStatus",
  "tutorialProgress",
  "tutorialStage",
  "tutorialStyle",
  "tutorialThemeId",
  "tutorialTitle",
  "tutorialLearnerName",
  "tutorialSubject",
  "tutorialCoachingMode",
  "tutorialProblemCount",
  "tutorialPageCount",
  "tutorialPdfAssetId",
  "tutorialHtmlAssetId",
  "tutorialTexAssetId",
  "tutorialThumbnailAssetId",
  "tutorialDriveUrl",
  "tutorialActiveVariantId",
  "tutorialError",
  "tutorialVariants",
  "exportedTutorialAt",
  "studyDeckStatus",
  "studyDeckProgress",
  "studyDeckStage",
  "studyDeckTitle",
  "studyDeckCardCount",
  "studyDeckDueCount",
  "studyDeckActiveVariantId",
  "studyDeckError",
  "studyDeckVariants",
  "explainerStatus",
  "explainerProgress",
  "explainerStage",
  "explainerTitle",
  "explainerDomain",
  "explainerThemeId",
  "explainerControlCount",
  "explainerVisualCount",
  "explainerThumbnailAssetId",
  "explainerActiveVariantId",
  "explainerError",
  "explainerVariants",
  "exportedExplainerAt",
  "knowledgeMapStatus",
  "knowledgeMapProgress",
  "knowledgeMapStage",
  "knowledgeMapTitle",
  "knowledgeMapMode",
  "knowledgeMapThemeId",
  "knowledgeMapNodeCount",
  "knowledgeMapEdgeCount",
  "knowledgeMapThumbnailAssetId",
  "knowledgeMapActiveVariantId",
  "knowledgeMapError",
  "knowledgeMapVariants",
  "practiceExamStatus",
  "practiceExamProgress",
  "practiceExamStage",
  "practiceExamTitle",
  "practiceExamMode",
  "practiceExamThemeId",
  "practiceExamQuestionCount",
  "practiceExamLastScorePercent",
  "practiceExamThumbnailAssetId",
  "practiceExamActiveVariantId",
  "practiceExamError",
  "practiceExamVariants",
  "decisionMatrixStatus",
  "decisionMatrixProgress",
  "decisionMatrixStage",
  "decisionMatrixTitle",
  "decisionMatrixThemeId",
  "decisionMatrixOptionCount",
  "decisionMatrixWinnerName",
  "decisionMatrixThumbnailAssetId",
  "decisionMatrixActiveVariantId",
  "decisionMatrixError",
  "decisionMatrixVariants",
  "userSourceCount",
  "fullAudioStatus",
  "fullAudioProgress",
  "fullAudioStage",
  "fullAudioDurationSeconds",
  "fullAudioFormat",
  "fullAudioAssetId",
  "audioVariants",
  "audioActiveVariantId",
] as const;

export const PROJECTED_REPORT_SUMMARY_MARKER = Symbol.for("meeker.projectedReportSummary");

export function mergePreferencesPatch(
  cur: UserPreferences,
  patch: Partial<UserPreferences>,
): UserPreferences {
  const next: Record<string, any> = { ...cur };
  for (const [k, v] of Object.entries(patch)) {
    if (v === undefined || v === null) {
      delete next[k];
    } else {
      next[k] = v;
    }
  }
  next.updatedAt = new Date().toISOString();
  return next as UserPreferences;
}

export function buildMergedAssetGcsPath(
  toUserId: string,
  reportId: string,
  assetId: string,
): string {
  return `users/${safeSeg(toUserId, "u")}/reports/${safeSeg(reportId, "wp")}/${safeSeg(assetId, "asset")}`;
}

function projectReportArtifactSummary(
  raw: Record<string, any>,
  fallbackId = "",
  fallbackUserId = "",
): WhitePaperReport {
  const projected: Record<string, any> = {};
  for (const field of ARTIFACT_SUMMARY_FIELDS) {
    if (raw[field] !== undefined) {
      projected[field] = raw[field];
    }
  }
  const projectedUserSourceCount =
    typeof projected.userSourceCount === "number"
      ? projected.userSourceCount
      : Array.isArray(raw.userSources)
        ? raw.userSources.length
        : undefined;
  const summary = {
    ...projected,
    ...(projectedUserSourceCount !== undefined ? { userSourceCount: projectedUserSourceCount } : {}),
    id: String(projected.id || fallbackId),
    userId: String(projected.userId || fallbackUserId),
    actionItemId: String(projected.actionItemId || ""),
    query: String(projected.query || ""),
    title: String(projected.title || ""),
    abstract: "",
    markdown: "",
    sources: [],
    assets: [],
    style: (projected.style as WhitePaperReport["style"]) || "editorial",
    engine: String(projected.engine || ""),
    status: (projected.status as WhitePaperReport["status"]) || "completed",
    stageLabel: String(projected.stageLabel || ""),
    progressPercent: typeof projected.progressPercent === "number" ? projected.progressPercent : 0,
    wordCount: typeof projected.wordCount === "number" ? projected.wordCount : 0,
    estimatedReadMinutes: typeof projected.estimatedReadMinutes === "number" ? projected.estimatedReadMinutes : 0,
    createdAt: String(projected.createdAt || ""),
    updatedAt: String(projected.updatedAt || ""),
  } as WhitePaperReport;
  Object.defineProperty(summary, PROJECTED_REPORT_SUMMARY_MARKER, {
    value: true,
    enumerable: false,
    configurable: false,
    writable: false,
  });
  return summary;
}

async function deleteSourceMemories(store: DataStore, userId: string, reportId: string) {
  const report = await store.getWhitePaperReport(userId, reportId);
  for (const source of report?.userSources ?? []) {
    if (!source.id.startsWith("src_")) continue;
    await store.deleteSession(userId, source.id);
    emitUserSyncEvent(userId, { type: "session_delete", sessionId: source.id });
  }
}

// ---- InMemory Store (Local Dev & Self-Checks) ------------------------------

export const MAX_FIRESTORE_REPORT_JSON_BYTES = 880_000;

/**
 * Guards `WhitePaperReport` documents against Firestore's hard 1 MiB document ceiling
 * (accounting for protobuf field-name overhead) when a single project accumulates up to 25
 * user sources plus variants across all 14 peer studios. Never removes variant records,
 * asset IDs, URLs, or job status fields — only trims redundant inline excerpts/text copies.
 */
export function enforceWhitePaperReportSizeBudget(
  report: WhitePaperReport,
  maxBytes = MAX_FIRESTORE_REPORT_JSON_BYTES,
): { report: WhitePaperReport; compacted: boolean; originalBytes: number; finalBytes: number } {
  const measure = (obj: WhitePaperReport): number => Buffer.byteLength(JSON.stringify(obj), "utf8");
  const originalBytes = measure(report);
  if (originalBytes <= maxBytes) {
    return { report, compacted: false, originalBytes, finalBytes: originalBytes };
  }

  let candidate: WhitePaperReport = { ...report };
  const trimSources = (maxExcerptChars: number) => {
    if (!Array.isArray(candidate.userSources) || candidate.userSources.length === 0) return;
    candidate = {
      ...candidate,
      userSources: candidate.userSources.map(src => {
        if (!src || typeof src.extractedExcerpt !== "string" || src.extractedExcerpt.length <= maxExcerptChars) {
          return src;
        }
        return {
          ...src,
          extractedExcerpt: `${src.extractedExcerpt.slice(0, Math.max(0, maxExcerptChars - 1)).trimEnd()}…`,
        };
      }),
    };
  };

  for (const excerptCap of [4_000, 1_500, 400]) {
    trimSources(excerptCap);
    const bytes = measure(candidate);
    if (bytes <= maxBytes) {
      return { report: candidate, compacted: true, originalBytes, finalBytes: bytes };
    }
  }

  for (const mdCap of [180_000, 80_000, 32_000]) {
    if (typeof candidate.markdown === "string" && candidate.markdown.length > mdCap) {
      candidate = {
        ...candidate,
        markdown: `${candidate.markdown.slice(0, mdCap).trimEnd()}\n\n… [report body compacted for storage]`,
      };
      const bytes = measure(candidate);
      if (bytes <= maxBytes) {
        return { report: candidate, compacted: true, originalBytes, finalBytes: bytes };
      }
    }
  }

  const finalBytes = measure(candidate);
  return { report: candidate, compacted: true, originalBytes, finalBytes };
}

function prepareReportForPersistence(report: WhitePaperReport): WhitePaperReport {
  if ((report as unknown as Record<symbol, unknown>)[PROJECTED_REPORT_SUMMARY_MARKER] === true) {
    throw new Error(`Refusing to persist field-projected summary stub as full WhitePaperReport (${report.id}).`);
  }
  const userSourceCount = Array.isArray(report.userSources)
    ? report.userSources.length
    : typeof report.userSourceCount === "number"
      ? report.userSourceCount
      : 0;
  const normalized: WhitePaperReport = { ...report, userSourceCount, updatedAt: new Date().toISOString() };
  const budget = enforceWhitePaperReportSizeBudget(normalized);
  if (budget.compacted) {
    console.warn(
      `[firebase] Compacted oversized WhitePaperReport ${report.id} from ${budget.originalBytes}B to ${budget.finalBytes}B (limit ${MAX_FIRESTORE_REPORT_JSON_BYTES}B)`,
    );
  }
  return budget.report;
}

const reportWriteLocks = new Map<string, Promise<void>>();

async function withReportWriteLock<T>(userId: string, reportId: string, fn: () => Promise<T>): Promise<T> {
  const key = `${userId}\0${reportId}`;
  const prev = reportWriteLocks.get(key) ?? Promise.resolve();
  let release!: () => void;
  const next = new Promise<void>(resolve => {
    release = resolve;
  });
  const chained = prev.then(() => next);
  reportWriteLocks.set(key, chained);
  await prev;
  try {
    return await fn();
  } finally {
    release();
    if (reportWriteLocks.get(key) === chained) {
      reportWriteLocks.delete(key);
    }
  }
}

export class InMemoryStore implements DataStore {
  readonly backend = "memory" as const;
  readonly firestoreDb = undefined;
  private sessions = new Map<string, SessionRecord>();
  private actions = new Map<string, ActionItemRecord>();
  private prefs = new Map<string, UserPreferences>();
  private memories: MemoryMirrorEntry[] = [];
  private reports = new Map<string, WhitePaperReport>();
  private reportAssets = new Map<string, WhitePaperAssetBlob>();
  private slideMediaTokens = new Map<string, EphemeralSlideMediaToken>();
  private shareLinks = new Map<string, ReportShareLink>();
  private devices = new Map<string, DevicePushRegistration>();
  private meetings = new Map<string, MeetingSessionRecord>();

  private sk = (u: string, id: string) => `${u}::${id}`;
  private ak = (u: string, reportId: string, assetId: string) => `${u}::${reportId}::${assetId}`;

  async upsertSession(session: SessionRecord): Promise<SessionRecord> {
    const clean: SessionRecord = {
      ...session,
      title: session.title || deriveSessionTitle(session.rawText, session.ideasSummary),
      updatedAt: new Date().toISOString(),
    };
    this.sessions.set(this.sk(session.userId, session.id), clean);
    await this.saveMemoryMirror(sessionMemory(clean));
    return clean;
  }

  async updateSession(
    userId: string,
    sessionId: string,
    patch: SessionPatch,
    expectedUpdatedAt?: string,
  ): Promise<SessionRecord | null> {
    const cur = this.sessions.get(this.sk(userId, sessionId));
    if (!cur || (expectedUpdatedAt !== undefined && expectedUpdatedAt !== cur.updatedAt)) return null;
    const next = revisedSession(cur, patch);
    this.sessions.set(this.sk(userId, sessionId), next);
    await this.saveMemoryMirror(sessionMemory(next));
    return next;
  }

  async listSessions(userId: string, limit = 50): Promise<SessionRecord[]> {
    return [...this.sessions.values()]
      .filter(s => s.userId === userId)
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit);
  }

  async getSession(userId: string, sessionId: string): Promise<SessionRecord | null> {
    return this.sessions.get(this.sk(userId, sessionId)) ?? null;
  }

  async deleteSession(userId: string, sessionId: string): Promise<void> {
    const existing = this.sessions.get(this.sk(userId, sessionId));
    this.sessions.delete(this.sk(userId, sessionId));
    await this.deleteMemoryMirror(userId, sessionId);
    for (const v of existing?.visuals ?? []) {
      await this.deleteWhitePaperAssetBlob(userId, sessionId, v.assetId).catch(() => {});
    }
  }

  async syncPlanActionItems(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<ActionItemRecord[]> {
    const res = await this.syncPlanActionItemsDetailed(userId, sessionId, plan, options);
    return res.items;
  }

  async syncPlanActionItemsDetailed(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<SyncPlanResult> {
    const existing = [...this.actions.values()].filter(a => a.userId === userId && a.sessionId === sessionId);
    const result = mergePlanIntoActionItems(userId, sessionId, plan, existing, options);
    const keepIds = new Set(result.items.map(m => m.id));
    for (const ex of existing) {
      if (!keepIds.has(ex.id) && isOpenProposal(ex)) this.actions.delete(this.sk(userId, ex.id));
    }
    for (const item of result.items) {
      if (!result.preservedIds?.has(item.id)) this.actions.set(this.sk(userId, item.id), item);
    }
    return result;
  }

  async listActionItems(
    userId: string,
    filter?: { status?: string; kind?: string; sessionId?: string },
  ): Promise<ActionItemRecord[]> {
    return [...this.actions.values()]
      .filter(a =>
        a.userId === userId &&
        (!filter?.status || a.status === filter.status) &&
        (!filter?.kind || a.kind === filter.kind) &&
        (!filter?.sessionId || a.sessionId === filter.sessionId),
      )
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt));
  }

  async getActionItem(userId: string, itemId: string): Promise<ActionItemRecord | null> {
    return this.actions.get(this.sk(userId, itemId)) ?? null;
  }

  async upsertActionItem(item: ActionItemRecord): Promise<ActionItemRecord> {
    this.actions.set(this.sk(item.userId, item.id), item);
    return item;
  }

  async updateActionItem(userId: string, itemId: string, patch: Partial<ActionItemRecord>): Promise<ActionItemRecord | null> {
    const cur = this.actions.get(this.sk(userId, itemId));
    if (!cur) return null;
    const next: ActionItemRecord = { ...cur, ...patch, id: cur.id, userId: cur.userId, updatedAt: new Date().toISOString() };
    this.actions.set(this.sk(userId, itemId), next);
    return next;
  }

  async deleteActionItem(userId: string, itemId: string): Promise<void> {
    this.actions.delete(this.sk(userId, itemId));
  }

  async getPreferences(userId: string): Promise<UserPreferences> {
    let p = this.prefs.get(userId);
    if (!p) {
      p = defaultPreferences();
      this.prefs.set(userId, p);
    }
    return p;
  }

  async updatePreferences(userId: string, patch: Partial<UserPreferences>): Promise<UserPreferences> {
    const cur = await this.getPreferences(userId);
    const next = mergePreferencesPatch(cur, patch);
    this.prefs.set(userId, next);
    return next;
  }

  async saveMemoryMirror(entry: MemoryMirrorEntry): Promise<void> {
    const idx = this.memories.findIndex(
      m => m.userId === entry.userId && (m.id === entry.id || m.sessionId === entry.sessionId),
    );
    if (idx >= 0) this.memories[idx] = entry;
    else this.memories.unshift(entry);
  }

  async deleteMemoryMirror(userId: string, sessionId: string): Promise<void> {
    this.memories = this.memories.filter(
      m => !(m.userId === userId && (m.sessionId === sessionId || m.id === sessionId)),
    );
  }

  async searchMemoryMirror(userId: string, query: string, limit = 8, hints: string[] = []): Promise<MemoryMirrorEntry[]> {
    const entries = this.memories.filter(m => m.userId === userId && m.origin !== "session");
    const sessions = [...this.sessions.values()].filter(s => s.userId === userId);
    const ids = new Set(sessions.map(s => s.id));
    return rankMemory([...sessions.map(sessionMemory), ...entries.filter(m => !ids.has(m.sessionId))], query, limit, hints);
  }

  async upsertWhitePaperReport(report: WhitePaperReport): Promise<WhitePaperReport> {
    return withReportWriteLock(report.userId, report.id, async () => {
      const clean = prepareReportForPersistence(report);
      this.reports.set(this.sk(report.userId, report.id), clean);
      return clean;
    });
  }

  async updateWhitePaperReport(
    userId: string,
    reportId: string,
    mutator: (current: WhitePaperReport) => WhitePaperReport | null,
  ): Promise<WhitePaperReport | null> {
    return withReportWriteLock(userId, reportId, async () => {
      const key = this.sk(userId, reportId);
      const existing = this.reports.get(key);
      if (!existing) return null;
      const mutated = mutator(existing);
      if (!mutated) return null;
      const clean = prepareReportForPersistence({ ...mutated, id: existing.id, userId: existing.userId });
      this.reports.set(key, clean);
      return clean;
    });
  }

  async getWhitePaperReport(userId: string, reportId: string): Promise<WhitePaperReport | null> {
    return this.reports.get(this.sk(userId, reportId)) ?? null;
  }

  async listWhitePaperReports(userId: string, limit = 30): Promise<WhitePaperReport[]> {
    return [...this.reports.values()]
      .filter(r => r.userId === userId)
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit);
  }

  async listWhitePaperReportArtifactSummaries(userId: string, limit = 100): Promise<WhitePaperReport[]> {
    return [...this.reports.values()]
      .filter(r => r.userId === userId)
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit)
      .map(r => projectReportArtifactSummary(r as unknown as Record<string, any>, r.id, userId));
  }

  async deleteWhitePaperReport(userId: string, reportId: string): Promise<void> {
    await this.revokeReportShareLinks(userId, reportId).catch(() => {});
    await deleteSourceMemories(this, userId, reportId);
    this.reports.delete(this.sk(userId, reportId));
    const prefix = `${userId}::${reportId}::`;
    for (const k of [...this.reportAssets.keys()]) {
      if (k.startsWith(prefix)) this.reportAssets.delete(k);
    }
  }

  async saveWhitePaperAssetBlob(userId: string, reportId: string, blob: WhitePaperAssetBlob): Promise<void> {
    this.reportAssets.set(this.ak(userId, reportId, blob.assetId), {
      ...blob,
      data: Buffer.from(blob.data),
    });
  }

  async getWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<WhitePaperAssetBlob | null> {
    return this.reportAssets.get(this.ak(userId, reportId, assetId)) ?? null;
  }

  async openWhitePaperAssetStream(
    userId: string,
    reportId: string,
    assetId: string,
  ): Promise<WhitePaperAssetStreamDescriptor | null> {
    const blob = await this.getWhitePaperAssetBlob(userId, reportId, assetId);
    if (!blob) return null;
    return {
      assetId: blob.assetId,
      fileName: blob.fileName,
      mimeType: blob.mimeType,
      byteSize: blob.data.length,
      storageBackend: "buffer",
      data: blob.data,
    };
  }

  async deleteWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<void> {
    this.reportAssets.delete(this.ak(userId, reportId, assetId));
  }

  async saveEphemeralSlideMediaToken(entry: EphemeralSlideMediaToken): Promise<void> {
    this.slideMediaTokens.set(entry.token, { ...entry });
  }

  async getEphemeralSlideMediaToken(token: string): Promise<EphemeralSlideMediaToken | null> {
    const entry = this.slideMediaTokens.get(token);
    if (!entry) return null;
    if (entry.expiresAt <= Date.now()) {
      this.slideMediaTokens.delete(token);
      return null;
    }
    return entry;
  }

  async deleteEphemeralSlideMediaToken(token: string): Promise<void> {
    this.slideMediaTokens.delete(token);
  }

  async saveReportShareLink(link: ReportShareLink): Promise<ReportShareLink> {
    const clean: ReportShareLink = { ...link };
    this.shareLinks.set(clean.token, clean);
    return clean;
  }

  async getReportShareLink(token: string): Promise<ReportShareLink | null> {
    const entry = this.shareLinks.get(token);
    if (!entry) return null;
    if (entry.revoked || Date.parse(entry.expiresAt) <= Date.now()) return null;
    return entry;
  }

  async getActiveShareLinkForReport(userId: string, reportId: string): Promise<ReportShareLink | null> {
    const nowMs = Date.now();
    const matches = [...this.shareLinks.values()]
      .filter(l => l.userId === userId && l.reportId === reportId && !l.revoked && Date.parse(l.expiresAt) > nowMs)
      .sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    return matches[0] ?? null;
  }

  async revokeReportShareLinks(userId: string, reportId: string): Promise<number> {
    let count = 0;
    for (const [tok, l] of this.shareLinks.entries()) {
      if (l.userId === userId && l.reportId === reportId && !l.revoked) {
        this.shareLinks.set(tok, { ...l, revoked: true });
        count++;
      }
    }
    return count;
  }

  async incrementShareLinkViewCount(token: string): Promise<void> {
    const cur = this.shareLinks.get(token);
    if (cur) this.shareLinks.set(token, { ...cur, viewCount: (cur.viewCount || 0) + 1 });
  }

  async upsertDevicePushRegistration(reg: DevicePushRegistration): Promise<DevicePushRegistration> {
    const devId = safeSeg(reg.deviceId, "dev");
    const key = this.sk(reg.userId, devId);
    const clean = mergeDevicePushRegistration(this.devices.get(key), reg, devId, new Date().toISOString());
    this.devices.set(key, clean);
    const userDevices = [...this.devices.values()].filter(d => d.userId === reg.userId);
    if (userDevices.length > MAX_DEVICES_PER_USER) {
      const evictCandidates = userDevices
        .filter(d => d.deviceId !== devId)
        .sort((a, b) => (a.updatedAt || "").localeCompare(b.updatedAt || "") || a.deviceId.localeCompare(b.deviceId));
      const excess = userDevices.length - MAX_DEVICES_PER_USER;
      for (const old of evictCandidates.slice(0, excess)) {
        this.devices.delete(this.sk(reg.userId, old.deviceId));
      }
    }
    return clean;
  }

  async listDevicePushRegistrations(userId: string): Promise<DevicePushRegistration[]> {
    return [...this.devices.values()].filter(d => d.userId === userId);
  }

  async listEnabledBriefingDevices(limit = 10_000): Promise<DevicePushRegistration[]> {
    const cap = Math.max(1, Math.min(limit, 50_000));
    return [...this.devices.values()].filter(d => d.morningBriefingEnabled).slice(0, cap);
  }

  async markDeviceBriefingSent(userId: string, deviceId: string, ymd: string): Promise<void> {
    const devId = safeSeg(deviceId, "dev");
    const key = this.sk(userId, devId);
    const cur = this.devices.get(key);
    if (cur) this.devices.set(key, { ...cur, lastBriefingDateYmd: ymd, updatedAt: new Date().toISOString() });
  }

  async deleteDevicePushRegistration(userId: string, deviceId: string): Promise<void> {
    const devId = safeSeg(deviceId, "dev");
    this.devices.delete(this.sk(userId, devId));
  }

  async upsertMeetingSession(meeting: MeetingSessionRecord): Promise<MeetingSessionRecord> {
    const clean: MeetingSessionRecord = { ...meeting, updatedAt: new Date().toISOString() };
    this.meetings.set(this.sk(meeting.userId, meeting.id), clean);
    return clean;
  }

  async getMeetingSession(userId: string, meetingId: string): Promise<MeetingSessionRecord | null> {
    return this.meetings.get(this.sk(userId, meetingId)) ?? null;
  }

  async listMeetingSessions(userId: string, limit = 30): Promise<MeetingSessionRecord[]> {
    return [...this.meetings.values()]
      .filter(m => m.userId === userId)
      .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
      .slice(0, limit);
  }

  async mergeAccountData(fromUserId: string, toUserId: string): Promise<AccountMergeResult> {
    const out: AccountMergeResult = {
      sessionsMerged: 0,
      actionsMerged: 0,
      reportsMerged: 0,
      assetsMerged: 0,
      memoriesMerged: 0,
      meetingsMerged: 0,
      shareLinksMigrated: 0,
    };
    if (!fromUserId || !toUserId || fromUserId === toUserId) return out;

    const sessionVisualRefs: Array<{ sessionId: string; assetId: string }> = [];
    const seenSessionVisualKeys = new Set<string>();
    for (const s of [...this.sessions.values()].filter(x => x.userId === fromUserId)) {
      const targetKey = this.sk(toUserId, s.id);
      const ex = this.sessions.get(targetKey);
      let winning: SessionRecord = ex ?? { ...s, userId: toUserId };
      if (!ex || (s.updatedAt || "") > (ex.updatedAt || "")) {
        winning = { ...s, userId: toUserId };
        this.sessions.set(targetKey, winning);
        out.sessionsMerged++;
      }
      const winningAssetIds = new Set((winning.visuals ?? []).map(v => v.assetId));
      for (const v of s.visuals ?? []) {
        if (!v.assetId || !winningAssetIds.has(v.assetId)) continue;
        const dedupKey = `${s.id}::${v.assetId}`;
        if (seenSessionVisualKeys.has(dedupKey)) continue;
        seenSessionVisualKeys.add(dedupKey);
        sessionVisualRefs.push({ sessionId: s.id, assetId: v.assetId });
      }
    }
    for (const a of [...this.actions.values()].filter(x => x.userId === fromUserId)) {
      const targetKey = this.sk(toUserId, a.id);
      const ex = this.actions.get(targetKey);
      // Monotonic dismissal: never let a stale non-dismissed copy overwrite an already-dismissed action.
      if (ex?.status === "dismissed") continue;
      if (!ex || a.status === "dismissed" || (a.updatedAt || "") > (ex.updatedAt || "")) {
        this.actions.set(targetKey, { ...a, userId: toUserId });
        out.actionsMerged++;
      }
    }
    for (const m of this.memories.filter(x => x.userId === fromUserId)) {
      const exists = this.memories.some(x => x.userId === toUserId && x.id === m.id);
      if (!exists) {
        this.memories.push({ ...m, userId: toUserId });
        out.memoriesMerged++;
      }
    }
    for (const mtg of [...this.meetings.values()].filter(x => x.userId === fromUserId)) {
      const targetKey = this.sk(toUserId, mtg.id);
      const ex = this.meetings.get(targetKey);
      if (!ex || (mtg.updatedAt || "") > (ex.updatedAt || "")) {
        this.meetings.set(targetKey, { ...mtg, userId: toUserId });
        out.meetingsMerged = (out.meetingsMerged ?? 0) + 1;
      }
    }

    const copiedReportIds = new Set<string>();
    const targetReportShareTokens = new Map<string, string>();
    for (const r of [...this.reports.values()].filter(x => x.userId === fromUserId)) {
      const targetKey = this.sk(toUserId, r.id);
      const ex = this.reports.get(targetKey);
      if (!ex || (r.updatedAt || "") > (ex.updatedAt || "")) {
        this.reports.set(targetKey, { ...r, userId: toUserId });
        copiedReportIds.add(r.id);
        if (r.shareToken) targetReportShareTokens.set(r.id, r.shareToken);
        out.reportsMerged++;
      } else if (ex.shareToken) {
        targetReportShareTokens.set(r.id, ex.shareToken);
      }
      const prefix = `${fromUserId}::${r.id}::`;
      for (const [k, blob] of [...this.reportAssets.entries()]) {
        if (!k.startsWith(prefix)) continue;
        const dstKey = this.ak(toUserId, r.id, blob.assetId);
        if (!this.reportAssets.has(dstKey)) {
          this.reportAssets.set(dstKey, { ...blob, data: Buffer.from(blob.data) });
          out.assetsMerged++;
        }
      }
    }

    // Copy parentless Capture/Live session visual blobs stored under researchReports/{sessionId}/assets/{assetId}.
    for (const ref of sessionVisualRefs) {
      const srcBlob = this.reportAssets.get(this.ak(fromUserId, ref.sessionId, ref.assetId));
      if (!srcBlob) continue;
      const dstKey = this.ak(toUserId, ref.sessionId, ref.assetId);
      if (!this.reportAssets.has(dstKey)) {
        this.reportAssets.set(dstKey, { ...srcBlob, data: Buffer.from(srcBlob.data) });
        out.assetsMerged++;
      }
    }

    // Migrate active shareLinks ownership to toUserId, or revoke superseded/orphaned links
    // so stale anonymous tokens can neither leak nor outlive revocation/deletion.
    const nowMs = Date.now();
    for (const [tok, link] of [...this.shareLinks.entries()]) {
      if (link.userId !== fromUserId || link.revoked) continue;
      const expired = Date.parse(link.expiresAt) <= nowMs;
      const ownedByTarget =
        !expired &&
        (copiedReportIds.has(link.reportId) || targetReportShareTokens.get(link.reportId) === link.token);
      if (ownedByTarget) {
        this.shareLinks.set(tok, { ...link, userId: toUserId });
        out.shareLinksMigrated = (out.shareLinksMigrated ?? 0) + 1;
      } else {
        this.shareLinks.set(tok, { ...link, revoked: true });
      }
    }

    const fromPrefs = this.prefs.get(fromUserId);
    if (fromPrefs && !this.prefs.has(toUserId)) {
      this.prefs.set(toUserId, { ...fromPrefs });
    }

    return out;
  }

  async buildWidgetSnapshot(userId: string): Promise<WidgetSnapshot> {
    const [prefs, items, sessions] = await Promise.all([
      this.getPreferences(userId),
      this.listActionItems(userId),
      this.listSessions(userId, 5),
    ]);
    return assembleWidgetSnapshot(prefs, items, sessions);
  }
}

export function briefSlidesReportIdForItem(actionItemId: string): string {
  const safe = String(actionItemId || "item").replace(/[^A-Za-z0-9_-]/g, "_");
  return `slides_${safe}`.slice(0, 64);
}

function hasActiveOrCompletedSlides(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.googleSlidesStatus === "queued"
    || report.googleSlidesStatus === "planning"
    || report.googleSlidesStatus === "illustrating"
    || report.googleSlidesStatus === "building"
  ) {
    return true;
  }
  return Boolean(
    (report.googleSlidesUrl?.trim() || (Array.isArray(report.slidesVariants) && report.slidesVariants.length > 0))
    && (!report.googleSlidesStatus || report.googleSlidesStatus === "completed"),
  );
}

function hasActiveOrCompletedAudio(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.fullAudioStatus === "queued"
    || report.fullAudioStatus === "synthesizing"
    || report.fullAudioStatus === "encoding"
  ) {
    return true;
  }
  return (report.fullAudioStatus === "completed" && Boolean(report.fullAudioAssetId))
    || (Array.isArray(report.audioVariants) && report.audioVariants.length > 0);
}

export function briefSheetReportIdForItem(actionItemId: string): string {
  return `sheet_${safeSeg(actionItemId, "item")}`;
}

function hasActiveOrCompletedSheet(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.googleSheetStatus === "queued"
    || report.googleSheetStatus === "researching"
    || report.googleSheetStatus === "structuring"
    || report.googleSheetStatus === "building"
  ) {
    return true;
  }
  const hasNativeWorkbook = Boolean(
    (Array.isArray(report.sheetVariants) && report.sheetVariants.length > 0)
    || report.googleSheetSpecAssetId?.trim(),
  );
  return Boolean(
    (report.googleSheetUrl?.trim() || hasNativeWorkbook)
    && (!report.googleSheetStatus || report.googleSheetStatus === "completed"),
  );
}

export function briefInfographicReportIdForItem(actionItemId: string): string {
  return `wp_info_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

export function briefVideoReportIdForItem(actionItemId: string): string {
  return `wp_vid_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

function hasActiveOrCompletedVideo(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.videoStatus === "queued"
    || report.videoStatus === "researching"
    || report.videoStatus === "scripting"
    || report.videoStatus === "illustrating"
    || report.videoStatus === "narrating"
    || report.videoStatus === "rendering"
  ) {
    return true;
  }
  return report.videoStatus === "completed" && Boolean(report.videoAssetId || (report.videoVariants && report.videoVariants.length > 0));
}

function hasActiveOrCompletedInfographic(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.infographicStatus === "queued"
    || report.infographicStatus === "researching"
    || report.infographicStatus === "planning"
    || report.infographicStatus === "rendering"
  ) {
    return true;
  }
  return report.infographicStatus === "completed" && Boolean(report.infographicAssetId);
}

function briefParallaxStoryReportId(actionItemId: string): string {
  return `wp_pstory_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

function briefTutorialReportId(actionItemId: string): string {
  return `wp_tut_${safeSeg(actionItemId, "item")}`.slice(0, 64);
}

function hasActiveOrCompletedTutorial(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.tutorialStatus === "queued"
    || report.tutorialStatus === "analyzing"
    || report.tutorialStatus === "verifying"
    || report.tutorialStatus === "authoring"
    || report.tutorialStatus === "rendering"
  ) {
    return true;
  }
  return (
    report.tutorialStatus === "completed"
    && Boolean(report.tutorialActiveVariantId || (report.tutorialVariants && report.tutorialVariants.length > 0))
  );
}

function hasActiveOrCompletedParallaxStory(report?: WhitePaperReport): boolean {
  if (!report) return false;
  if (
    report.parallaxStoryStatus === "queued"
    || report.parallaxStoryStatus === "planning"
    || report.parallaxStoryStatus === "rendering"
  ) {
    return true;
  }
  return (
    report.parallaxStoryStatus === "completed"
    && Boolean(report.parallaxStoryActiveVariantId || (report.parallaxStoryVariants && report.parallaxStoryVariants.length > 0))
  );
}

/**
 * Enriches active `searchQuery` action items with rendered artifact metadata (Google Slides,
 * Google Sheets, Infographics, Google Docs, Full Paper Audio/Podcast) from their associated `WhitePaperReport` records so clients
 * immediately render artifact pills even for reports created before artifact mirroring existed.
 */
export function hydrateResearchArtifacts(
  items: ActionItemRecord[],
  reports: WhitePaperReport[],
): ActionItemRecord[] {
  if (!items.length || !reports.length) return items;

  const byId = new Map<string, WhitePaperReport>();
  const primaryByActionId = new Map<string, WhitePaperReport>();
  const briefSlidesByActionId = new Map<string, WhitePaperReport>();
  const briefSheetByActionId = new Map<string, WhitePaperReport>();
  const briefInfoByActionId = new Map<string, WhitePaperReport>();
  const briefVideoByActionId = new Map<string, WhitePaperReport>();
  const briefParallaxByActionId = new Map<string, WhitePaperReport>();
  const briefTutorialByActionId = new Map<string, WhitePaperReport>();

  for (const r of reports) {
    byId.set(r.id, r);
    if (!r.actionItemId) continue;
    if (r.id.startsWith("slides_")) {
      const prev = briefSlidesByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefSlidesByActionId.set(r.actionItemId, r);
      }
    } else if (r.id.startsWith("sheet_")) {
      const prev = briefSheetByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefSheetByActionId.set(r.actionItemId, r);
      }
    } else if (r.id.startsWith("wp_info_") || r.id.startsWith("info_")) {
      const prev = briefInfoByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefInfoByActionId.set(r.actionItemId, r);
      }
    } else if (r.id.startsWith("wp_vid_") || r.id.startsWith("vid_")) {
      const prev = briefVideoByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefVideoByActionId.set(r.actionItemId, r);
      }
    } else if (r.id.startsWith("wp_pstory_")) {
      const prev = briefParallaxByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefParallaxByActionId.set(r.actionItemId, r);
      }
    } else if (r.id.startsWith("wp_tut_")) {
      const prev = briefTutorialByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        briefTutorialByActionId.set(r.actionItemId, r);
      }
    } else {
      const prev = primaryByActionId.get(r.actionItemId);
      if (!prev || (r.updatedAt || "") > (prev.updatedAt || "")) {
        primaryByActionId.set(r.actionItemId, r);
      }
    }
  }

  return items.map(item => {
    if (item.kind !== "searchQuery" || item.status === "dismissed" || item.status === "undone") {
      return item;
    }
    const primary = (item.whitePaperId ? byId.get(item.whitePaperId) : undefined)
      ?? primaryByActionId.get(item.id);
    const briefSlides = byId.get(briefSlidesReportIdForItem(item.id))
      ?? briefSlidesByActionId.get(item.id);
    const briefSheet = byId.get(briefSheetReportIdForItem(item.id))
      ?? briefSheetByActionId.get(item.id);
    const briefInfo = byId.get(briefInfographicReportIdForItem(item.id))
      ?? briefInfoByActionId.get(item.id);
    const briefVideo = byId.get(briefVideoReportIdForItem(item.id))
      ?? briefVideoByActionId.get(item.id);
    const briefParallax = byId.get(briefParallaxStoryReportId(item.id))
      ?? briefParallaxByActionId.get(item.id);
    const briefTutorial = byId.get(briefTutorialReportId(item.id))
      ?? briefTutorialByActionId.get(item.id);

    if (!primary && !briefSlides && !briefSheet && !briefInfo && !briefVideo && !briefParallax && !briefTutorial) return item;

    const patch: Partial<ActionItemRecord> = {};

    const docUrl = primary?.googleDocUrl?.trim() || briefSlides?.googleDocUrl?.trim() || item.googleDocUrl;
    if (docUrl) patch.googleDocUrl = docUrl;
    const docVarCount = Math.max(
      primary?.googleDocVariants?.length ?? 0,
      briefSlides?.googleDocVariants?.length ?? 0,
    );
    if (docVarCount > 0) patch.googleDocVariantCount = docVarCount;

    const slidesSrc = hasActiveOrCompletedSlides(primary)
      ? primary
      : hasActiveOrCompletedSlides(briefSlides)
        ? briefSlides
        : undefined;
    if (slidesSrc) {
      if (slidesSrc.googleSlidesUrl) patch.googleSlidesUrl = slidesSrc.googleSlidesUrl;
      patch.googleSlidesStatus = slidesSrc.googleSlidesStatus ?? (slidesSrc.googleSlidesUrl ? "completed" : undefined);
      if (slidesSrc.googleSlidesProgress !== undefined) patch.googleSlidesProgress = slidesSrc.googleSlidesProgress;
      if (slidesSrc.googleSlidesCount !== undefined) patch.googleSlidesCount = slidesSrc.googleSlidesCount;
    }

    const sheetSrc = hasActiveOrCompletedSheet(primary)
      ? primary
      : hasActiveOrCompletedSheet(briefSheet)
        ? briefSheet
        : undefined;
    if (sheetSrc) {
      if (sheetSrc.googleSheetUrl) patch.googleSheetUrl = sheetSrc.googleSheetUrl;
      const hasSheetContent = Boolean(
        sheetSrc.googleSheetUrl
        || sheetSrc.googleSheetSpecAssetId
        || (sheetSrc.sheetVariants && sheetSrc.sheetVariants.length > 0),
      );
      patch.googleSheetStatus = sheetSrc.googleSheetStatus ?? (hasSheetContent ? "completed" : undefined);
      if (sheetSrc.googleSheetProgress !== undefined) patch.googleSheetProgress = sheetSrc.googleSheetProgress;
      if (sheetSrc.googleSheetTabCount !== undefined) patch.googleSheetTabCount = sheetSrc.googleSheetTabCount;
      if (Array.isArray(sheetSrc.sheetVariants) && sheetSrc.sheetVariants.length > 0) {
        patch.googleSheetVariantCount = sheetSrc.sheetVariants.length;
      }
    }

    const infoSrc = hasActiveOrCompletedInfographic(primary)
      ? primary
      : hasActiveOrCompletedInfographic(briefInfo)
        ? briefInfo
        : hasActiveOrCompletedInfographic(briefSlides)
          ? briefSlides
          : undefined;
    if (infoSrc) {
      patch.infographicStatus = infoSrc.infographicStatus;
      if (infoSrc.infographicProgress !== undefined) patch.infographicProgress = infoSrc.infographicProgress;
      if (infoSrc.infographicOrientation) patch.infographicOrientation = infoSrc.infographicOrientation;
      if (infoSrc.infographicDriveUrl) patch.infographicDriveUrl = infoSrc.infographicDriveUrl;
    }

    const videoSrc = hasActiveOrCompletedVideo(primary)
      ? primary
      : hasActiveOrCompletedVideo(briefVideo)
        ? briefVideo
        : undefined;
    if (videoSrc) {
      patch.videoStatus = videoSrc.videoStatus;
      if (videoSrc.videoProgress !== undefined) patch.videoProgress = videoSrc.videoProgress;
      if (videoSrc.videoMode) patch.videoMode = videoSrc.videoMode;
      if (videoSrc.videoDurationSeconds !== undefined) patch.videoDurationSeconds = videoSrc.videoDurationSeconds;
      if (videoSrc.videoDriveUrl) patch.videoDriveUrl = videoSrc.videoDriveUrl;
      const vidCount = videoSrc.videoVariants?.length || (videoSrc.videoAssetId ? 1 : 0);
      if (vidCount > 0) patch.videoVariantCount = vidCount;
    }

    const parallaxSrc = hasActiveOrCompletedParallaxStory(primary)
      ? primary
      : hasActiveOrCompletedParallaxStory(briefParallax)
        ? briefParallax
        : undefined;
    if (parallaxSrc) {
      patch.parallaxStoryStatus = parallaxSrc.parallaxStoryStatus;
      const psCount = parallaxSrc.parallaxStoryVariants?.length || (parallaxSrc.parallaxStoryActiveVariantId ? 1 : 0);
      if (psCount > 0) patch.parallaxStoryCount = psCount;
    }

    const tutorialSrc = hasActiveOrCompletedTutorial(primary)
      ? primary
      : hasActiveOrCompletedTutorial(briefTutorial)
        ? briefTutorial
        : undefined;
    if (tutorialSrc) {
      patch.tutorialStatus = tutorialSrc.tutorialStatus;
      if (tutorialSrc.tutorialProgress !== undefined) patch.tutorialProgress = tutorialSrc.tutorialProgress;
      const tutCount = tutorialSrc.tutorialVariants?.length || (tutorialSrc.tutorialActiveVariantId ? 1 : 0);
      if (tutCount > 0) patch.tutorialCount = tutCount;
      if (tutorialSrc.tutorialProblemCount !== undefined) patch.tutorialProblemCount = tutorialSrc.tutorialProblemCount;
      if (tutorialSrc.tutorialDriveUrl) patch.tutorialDriveUrl = tutorialSrc.tutorialDriveUrl;
    }

    if (hasActiveOrCompletedAudio(primary) && primary) {
      patch.fullAudioStatus = primary.fullAudioStatus || (primary.audioVariants?.length ? "completed" : undefined);
      if (primary.fullAudioProgress !== undefined) patch.fullAudioProgress = primary.fullAudioProgress;
      if (primary.fullAudioDurationSeconds !== undefined) {
        patch.fullAudioDurationSeconds = primary.fullAudioDurationSeconds;
      }
      if (primary.fullAudioFormat) patch.fullAudioFormat = primary.fullAudioFormat;
      const audioCount = primary.audioVariants?.length || (primary.fullAudioStatus === "completed" && primary.fullAudioAssetId ? 1 : 0);
      if (audioCount > 0) patch.audioVariantCount = audioCount;
    }

    if (primary && (primary.knowledgeMapStatus || (primary.knowledgeMapVariants && primary.knowledgeMapVariants.length > 0))) {
      patch.knowledgeMapStatus = primary.knowledgeMapStatus || "completed";
      if (primary.knowledgeMapProgress !== undefined) patch.knowledgeMapProgress = primary.knowledgeMapProgress;
      const kmCount = primary.knowledgeMapVariants?.length || (primary.knowledgeMapActiveVariantId ? 1 : 0);
      if (kmCount > 0) patch.knowledgeMapCount = kmCount;
      if (primary.knowledgeMapNodeCount !== undefined) patch.knowledgeMapNodeCount = primary.knowledgeMapNodeCount;
    }

    if (primary && (primary.practiceExamStatus || (primary.practiceExamVariants && primary.practiceExamVariants.length > 0))) {
      patch.practiceExamStatus = primary.practiceExamStatus || "completed";
      if (primary.practiceExamProgress !== undefined) patch.practiceExamProgress = primary.practiceExamProgress;
      const exCount = primary.practiceExamVariants?.length || (primary.practiceExamActiveVariantId ? 1 : 0);
      if (exCount > 0) patch.practiceExamCount = exCount;
      if (primary.practiceExamQuestionCount !== undefined) patch.practiceExamQuestionCount = primary.practiceExamQuestionCount;
    }

    if (primary && (primary.decisionMatrixStatus || (primary.decisionMatrixVariants && primary.decisionMatrixVariants.length > 0))) {
      patch.decisionMatrixStatus = primary.decisionMatrixStatus || "completed";
      if (primary.decisionMatrixProgress !== undefined) patch.decisionMatrixProgress = primary.decisionMatrixProgress;
      const dmCount = primary.decisionMatrixVariants?.length || (primary.decisionMatrixActiveVariantId ? 1 : 0);
      if (dmCount > 0) patch.decisionMatrixCount = dmCount;
      if (primary.decisionMatrixOptionCount !== undefined) patch.decisionMatrixOptionCount = primary.decisionMatrixOptionCount;
    }

    const primaryUserSourceCount = primary?.userSources?.length ?? primary?.userSourceCount ?? 0;
    if (primaryUserSourceCount > 0) {
      patch.userSourceCount = primaryUserSourceCount;
    }

    if (Object.keys(patch).length === 0) return item;
    return { ...item, ...patch };
  });
}

export function planChunkBatchRanges(
  chunkCount: number,
  maxChunksPerBatch = 4,
): Array<{ start: number; end: number }> {
  const safeTotal = Math.max(0, Math.floor(chunkCount));
  const step = Math.max(1, Math.floor(maxChunksPerBatch));
  const out: Array<{ start: number; end: number }> = [];
  for (let start = 0; start < safeTotal; start += step) {
    out.push({ start, end: Math.min(safeTotal, start + step) });
  }
  return out;
}

// ---- Cloud Firestore Store (Production Cloud Run + Firebase) ---------------

export class FirestoreStore implements DataStore {
  readonly backend = "firestore" as const;
  readonly firestoreDb: FirebaseFirestore.Firestore;
  private readonly copyGcsObject: (bucketName: string, srcPath: string, dstPath: string) => Promise<void>;
  private readonly saveGcsObject: (
    bucketName: string,
    gcsPath: string,
    data: Buffer,
    meta: { contentType: string; cacheControl: string },
  ) => Promise<void>;
  private readonly buildGcsStreamDescriptor: (
    bucketName: string,
    gcsPath: string,
    assetId: string,
    fileName: string,
    mimeType: string,
    byteSize: number,
  ) => Promise<WhitePaperAssetStreamDescriptor>;
  private readonly autoPromoteThresholdBytes: number;
  private readonly autoPromoteSingleflight = createKeyedSingleflight<WhitePaperAssetStreamDescriptor | null>();

  constructor(
    private readonly db: FirebaseFirestore.Firestore,
    opts?: {
      copyGcsObject?: (bucketName: string, srcPath: string, dstPath: string) => Promise<void>;
      saveGcsObject?: (
        bucketName: string,
        gcsPath: string,
        data: Buffer,
        meta: { contentType: string; cacheControl: string },
      ) => Promise<void>;
      buildGcsStreamDescriptor?: (
        bucketName: string,
        gcsPath: string,
        assetId: string,
        fileName: string,
        mimeType: string,
        byteSize: number,
      ) => Promise<WhitePaperAssetStreamDescriptor>;
      autoPromoteThresholdBytes?: number;
    },
  ) {
    this.firestoreDb = db;
    this.copyGcsObject = opts?.copyGcsObject ?? (async (bucketName, srcPath, dstPath) => {
      const bucket = admin.storage().bucket(bucketName);
      await bucket.file(srcPath).copy(bucket.file(dstPath));
    });
    this.saveGcsObject = opts?.saveGcsObject ?? (async (bucketName, gcsPath, data, meta) => {
      const file = admin.storage().bucket(bucketName).file(gcsPath);
      await file.save(data, {
        resumable: data.length > 5 * 1024 * 1024,
        metadata: {
          contentType: meta.contentType,
          cacheControl: meta.cacheControl,
        },
      });
    });
    this.buildGcsStreamDescriptor = opts?.buildGcsStreamDescriptor ?? (async (bucketName, gcsPath, assetId, fileName, mimeType, initialByteSize) => {
      const file = admin.storage().bucket(bucketName).file(gcsPath);
      let byteSize = initialByteSize;
      if (!Number.isFinite(byteSize) || byteSize <= 0) {
        const [fmeta] = await file.getMetadata();
        byteSize = Number(fmeta?.size || 0);
      }
      return {
        assetId,
        fileName,
        mimeType,
        byteSize,
        storageBackend: "gcs",
        createReadStream: (range?: { start?: number; end?: number }) => {
          if (!range) return file.createReadStream();
          const rangeOpts: { start?: number; end?: number } = {};
          if (range.start !== undefined) rangeOpts.start = range.start;
          if (range.end !== undefined) rangeOpts.end = range.end;
          return file.createReadStream(rangeOpts);
        },
        getSignedUrl: async (urlOpts?: { expiresSeconds?: number; responseDisposition?: string }) => {
          const ttlSec = Math.max(60, Math.min(3600, urlOpts?.expiresSeconds ?? 900));
          const [url] = await file.getSignedUrl({
            version: "v4",
            action: "read",
            expires: Date.now() + ttlSec * 1000,
            responseType: mimeType,
            ...(urlOpts?.responseDisposition ? { responseDisposition: urlOpts.responseDisposition } : {}),
          });
          return url;
        },
      };
    });
    this.autoPromoteThresholdBytes = opts?.autoPromoteThresholdBytes ?? 20 * 1024 * 1024;
  }

  private async deleteAssetChunks(assetDocRef: FirebaseFirestore.DocumentReference): Promise<void> {
    const chunksSnap = await assetDocRef.collection("chunks").get().catch(() => null);
    if (chunksSnap && !chunksSnap.empty) {
      await this.deleteDocRefsInBatches(chunksSnap.docs.map(d => d.ref));
    }
  }

  private userRef(userId: string) {
    return this.db.collection("users").doc(safeSeg(userId, "default_user"));
  }

  async upsertSession(session: SessionRecord): Promise<SessionRecord> {
    const clean: SessionRecord = {
      ...session,
      title: session.title || deriveSessionTitle(session.rawText, session.ideasSummary),
      updatedAt: new Date().toISOString(),
    };
    // Full overwrite (not merge) ensures cleared optional fields like stale correctedText do not persist.
    const user = this.userRef(session.userId);
    const id = safeSeg(session.id, "session");
    const batch = this.db.batch();
    batch.set(user.collection("sessions").doc(id), clean);
    batch.set(user.collection("memories").doc(id), indexedMemory(sessionMemory(clean)));
    await batch.commit();
    return clean;
  }

  async updateSession(
    userId: string,
    sessionId: string,
    patch: SessionPatch,
    expectedUpdatedAt?: string,
  ): Promise<SessionRecord | null> {
    const ref = this.userRef(userId).collection("sessions").doc(safeSeg(sessionId, "session"));
    const mirror = this.userRef(userId).collection("memories").doc(ref.id);
    return this.db.runTransaction(async tx => {
      const doc = await tx.get(ref);
      if (!doc.exists) return null;
      const cur = doc.data() as SessionRecord;
      if (expectedUpdatedAt !== undefined && expectedUpdatedAt !== cur.updatedAt) return null;
      const next = revisedSession(cur, patch);
      tx.set(ref, next);
      tx.set(mirror, indexedMemory(sessionMemory(next)));
      return next;
    });
  }

  async listSessions(userId: string, limit = 50): Promise<SessionRecord[]> {
    const snap = await this.userRef(userId).collection("sessions").orderBy("updatedAt", "desc").limit(limit).get();
    return snap.docs.map(d => d.data() as SessionRecord);
  }

  async getSession(userId: string, sessionId: string): Promise<SessionRecord | null> {
    const doc = await this.userRef(userId).collection("sessions").doc(safeSeg(sessionId, "session")).get();
    return doc.exists ? (doc.data() as SessionRecord) : null;
  }

  async deleteSession(userId: string, sessionId: string): Promise<void> {
    const user = this.userRef(userId);
    const id = safeSeg(sessionId, "session");
    const existingSnap = await user.collection("sessions").doc(id).get().catch(() => null);
    const existing = existingSnap?.exists ? (existingSnap.data() as SessionRecord) : null;
    const batch = this.db.batch();
    batch.delete(user.collection("sessions").doc(id));
    batch.delete(user.collection("memories").doc(id));
    await batch.commit();
    for (const v of existing?.visuals ?? []) {
      await this.deleteWhitePaperAssetBlob(userId, id, v.assetId).catch(() => {});
    }
  }

  async syncPlanActionItems(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<ActionItemRecord[]> {
    const res = await this.syncPlanActionItemsDetailed(userId, sessionId, plan, options);
    return res.items;
  }

  async syncPlanActionItemsDetailed(userId: string, sessionId: string, plan: PlanPayload, options?: SyncPlanOptions): Promise<SyncPlanResult> {
    const col = this.userRef(userId).collection("actionItems");
    if (options?.conversation === true) {
      // A proposal may have been approved or started a job while the model was
      // working. Recheck it atomically before applying an edited transcript.
      return this.db.runTransaction(async transaction => {
        const snap = await transaction.get(col.where("sessionId", "==", sessionId));
        const existing = snap.docs.map(d => d.data() as ActionItemRecord);
        const result = mergePlanIntoActionItems(userId, sessionId, plan, existing, options);
        const keepIds = new Set(result.items.map(item => item.id));
        for (const item of existing) {
          if (!keepIds.has(item.id) && isOpenProposal(item)) transaction.delete(col.doc(safeSeg(item.id, "item")));
        }
        for (const item of result.items) {
          if (!result.preservedIds?.has(item.id)) transaction.set(col.doc(safeSeg(item.id, "item")), item);
        }
        return result;
      });
    }
    const snap = await col.where("sessionId", "==", sessionId).get();
    const existing = snap.docs.map(d => d.data() as ActionItemRecord);
    const result = mergePlanIntoActionItems(userId, sessionId, plan, existing, options);

    const keepIds = new Set(result.items.map(m => m.id));
    const ops: Array<(batch: FirebaseFirestore.WriteBatch) => void> = [];
    for (const ex of existing) {
      if (!keepIds.has(ex.id) && isOpenProposal(ex)) {
        ops.push(b => b.delete(col.doc(safeSeg(ex.id, "item"))));
      }
    }
    for (const item of result.items) {
      if (result.preservedIds?.has(item.id)) continue;
      // Full document write guarantees cleared optional fields like externalId are removed.
      ops.push(b => b.set(col.doc(safeSeg(item.id, "item")), item));
    }
    // Chunk commits under Firestore's 500-op WriteBatch hard limit.
    const CHUNK_SIZE = 400;
    for (let i = 0; i < ops.length; i += CHUNK_SIZE) {
      const batch = this.db.batch();
      for (const op of ops.slice(i, i + CHUNK_SIZE)) op(batch);
      await batch.commit();
    }
    return result;
  }

  async listActionItems(
    userId: string,
    filter?: { status?: string; kind?: string; sessionId?: string },
  ): Promise<ActionItemRecord[]> {
    let q: FirebaseFirestore.Query = this.userRef(userId).collection("actionItems");
    const activeFilters = [filter?.sessionId, filter?.kind, filter?.status].filter(Boolean).length;
    if (filter?.sessionId) q = q.where("sessionId", "==", filter.sessionId);
    if (filter?.kind) q = q.where("kind", "==", filter.kind);
    if (filter?.status) q = q.where("status", "==", filter.status);
    if (activeFilters === 0) {
      // Single-field orderBy uses Firestore's automatic index.
      const snap = await q.orderBy("updatedAt", "desc").limit(200).get();
      return snap.docs.map(d => d.data() as ActionItemRecord);
    }
    if (activeFilters === 1) {
      // Single equality filter + updatedAt desc matches composite indexes in firebase/firestore.indexes.json.
      try {
        const snap = await q.orderBy("updatedAt", "desc").limit(250).get();
        return snap.docs.map(d => d.data() as ActionItemRecord);
      } catch (err: any) {
        const msg = String(err?.message || "");
        if (err?.code !== 9 && !/index|FAILED_PRECONDITION/i.test(msg)) throw err;
      }
    }
    // Multi-filter combination (or fresh project lacking composite indexes): fallback without orderBy.
    const snap = await q.limit(250).get();
    return snap.docs
      .map(d => d.data() as ActionItemRecord)
      .sort((a, b) => (b.updatedAt || "").localeCompare(a.updatedAt || ""));
  }

  async getActionItem(userId: string, itemId: string): Promise<ActionItemRecord | null> {
    const doc = await this.userRef(userId).collection("actionItems").doc(safeSeg(itemId, "item")).get();
    return doc.exists ? (doc.data() as ActionItemRecord) : null;
  }

  async upsertActionItem(item: ActionItemRecord): Promise<ActionItemRecord> {
    await this.userRef(item.userId).collection("actionItems").doc(safeSeg(item.id, "item")).set(item, { merge: true });
    return item;
  }

  async updateActionItem(userId: string, itemId: string, patch: Partial<ActionItemRecord>): Promise<ActionItemRecord | null> {
    const ref = this.userRef(userId).collection("actionItems").doc(safeSeg(itemId, "item"));
    if (typeof this.db.runTransaction === "function") {
      return this.db.runTransaction(async tx => {
        const doc = await tx.get(ref);
        if (!doc.exists) return null;
        const cur = doc.data() as ActionItemRecord;
        const next: ActionItemRecord = { ...cur, ...patch, id: cur.id, userId: cur.userId, updatedAt: new Date().toISOString() };
        tx.set(ref, next);
        return next;
      });
    }
    const doc = await ref.get();
    if (!doc.exists) return null;
    const cur = doc.data() as ActionItemRecord;
    const next: ActionItemRecord = { ...cur, ...patch, id: cur.id, userId: cur.userId, updatedAt: new Date().toISOString() };
    await ref.set(next);
    return next;
  }

  async deleteActionItem(userId: string, itemId: string): Promise<void> {
    await this.userRef(userId).collection("actionItems").doc(safeSeg(itemId, "item")).delete();
  }

  async getPreferences(userId: string): Promise<UserPreferences> {
    const doc = await this.userRef(userId).collection("settings").doc("preferences").get();
    return doc.exists ? { ...defaultPreferences(), ...(doc.data() as Partial<UserPreferences>) } : defaultPreferences();
  }

  async updatePreferences(userId: string, patch: Partial<UserPreferences>): Promise<UserPreferences> {
    const cur = await this.getPreferences(userId);
    const next = mergePreferencesPatch(cur, patch);
    // Full document write (without merge: true) guarantees cleared optional fields (e.g. brandKit,
    // default*ThemeId) are removed in Firestore rather than silently kept by ignoreUndefinedProperties.
    await this.userRef(userId).collection("settings").doc("preferences").set(next);
    return next;
  }

  async saveMemoryMirror(entry: MemoryMirrorEntry): Promise<void> {
    await this.userRef(entry.userId).collection("memories").doc(safeSeg(entry.id, "mem")).set(indexedMemory(entry));
  }

  async deleteMemoryMirror(userId: string, sessionId: string): Promise<void> {
    await this.userRef(userId).collection("memories").doc(safeSeg(sessionId, "mem")).delete();
  }

  async searchMemoryMirror(userId: string, query: string, limit = 8, hints: string[] = []): Promise<MemoryMirrorEntry[]> {
    const user = this.userRef(userId);
    const terms = memoryTerms([query, ...hints].join(" ")).slice(0, 30);
    // The session window also covers conversations predating the index, including
    // old calls with missing or partial mirrors. Ignore orphaned ADK callback rows.
    const [recent, indexed] = await Promise.all([
      this.listSessions(userId, 100),
      terms.length ? user.collection("memories").where("terms", "array-contains-any", terms).limit(100).get() : null,
    ]);
    const entries = new Map<string, MemoryMirrorEntry>();
    for (const doc of indexed?.docs ?? []) {
      const m = doc.data() as MemoryMirrorEntry;
      if (m.origin && m.userId === userId) entries.set(m.sessionId, m);
    }
    for (const session of recent) entries.set(session.id, sessionMemory(session));
    return rankMemory([...entries.values()], query, limit, hints);
  }

  private reportRef(userId: string, reportId: string) {
    return this.userRef(userId).collection("researchReports").doc(safeSeg(reportId, "wp"));
  }

  private async deleteDocRefsInBatches(
    refs: FirebaseFirestore.DocumentReference[],
    batchSize = 400,
  ): Promise<void> {
    for (let i = 0; i < refs.length; i += batchSize) {
      const slice = refs.slice(i, i + batchSize);
      const batch = this.db.batch();
      for (const r of slice) batch.delete(r);
      await batch.commit().catch(async () => {
        // Fallback to individual deletes if a batch fails partially.
        await Promise.all(slice.map(r => r.delete().catch(() => {})));
      });
    }
  }

  async upsertWhitePaperReport(report: WhitePaperReport): Promise<WhitePaperReport> {
    return withReportWriteLock(report.userId, report.id, async () => {
      const clean = prepareReportForPersistence(report);
      await this.reportRef(report.userId, report.id).set(clean);
      return clean;
    });
  }

  async updateWhitePaperReport(
    userId: string,
    reportId: string,
    mutator: (current: WhitePaperReport) => WhitePaperReport | null,
  ): Promise<WhitePaperReport | null> {
    return withReportWriteLock(userId, reportId, async () => {
      const ref = this.reportRef(userId, reportId);
      return this.db.runTransaction(async tx => {
        const snap = await tx.get(ref);
        if (!snap.exists) return null;
        const existing = snap.data() as WhitePaperReport;
        const mutated = mutator(existing);
        if (!mutated) return null;
        const clean = prepareReportForPersistence({ ...mutated, id: existing.id, userId: existing.userId });
        tx.set(ref, clean);
        return clean;
      });
    });
  }

  async getWhitePaperReport(userId: string, reportId: string): Promise<WhitePaperReport | null> {
    const doc = await this.reportRef(userId, reportId).get();
    return doc.exists ? (doc.data() as WhitePaperReport) : null;
  }

  async listWhitePaperReports(userId: string, limit = 30): Promise<WhitePaperReport[]> {
    const snap = await this.userRef(userId)
      .collection("researchReports")
      .orderBy("updatedAt", "desc")
      .limit(limit)
      .get();
    return snap.docs.map(d => d.data() as WhitePaperReport);
  }

  async listWhitePaperReportArtifactSummaries(userId: string, limit = 100): Promise<WhitePaperReport[]> {
    const snap = await this.userRef(userId)
      .collection("researchReports")
      .orderBy("updatedAt", "desc")
      .limit(limit)
      .select(...ARTIFACT_SUMMARY_FIELDS)
      .get();
    return snap.docs.map(d => projectReportArtifactSummary(d.data() as Record<string, any>, d.id, userId));
  }

  async deleteWhitePaperReport(userId: string, reportId: string): Promise<void> {
    await this.revokeReportShareLinks(userId, reportId).catch(() => {});
    await deleteSourceMemories(this, userId, reportId);
    const ref = this.reportRef(userId, reportId);
    const assetsSnap = await ref.collection("assets").get().catch(() => null);
    const refsToDelete: FirebaseFirestore.DocumentReference[] = [];
    const gcsDeletes: Array<Promise<unknown>> = [];
    if (assetsSnap) {
      const chunkSnaps = await Promise.all(
        assetsSnap.docs.map(async assetDoc => {
          const meta = assetDoc.data() as Record<string, any> | undefined;
          if (meta?.storageBackend === "gcs" && meta.gcsBucket && meta.gcsPath) {
            gcsDeletes.push(
              admin.storage().bucket(String(meta.gcsBucket)).file(String(meta.gcsPath)).delete({ ignoreNotFound: true }).catch(() => {}),
            );
          }
          const chunksSnap = await assetDoc.ref.collection("chunks").get().catch(() => null);
          return { assetRef: assetDoc.ref, chunksSnap };
        }),
      );
      for (const { assetRef, chunksSnap } of chunkSnaps) {
        if (chunksSnap) {
          for (const c of chunksSnap.docs) refsToDelete.push(c.ref);
        }
        refsToDelete.push(assetRef);
      }
    }
    refsToDelete.push(ref);
    await Promise.all([
      gcsDeletes.length ? Promise.all(gcsDeletes) : Promise.resolve(),
      this.deleteDocRefsInBatches(refsToDelete),
    ]);
  }

  async saveWhitePaperAssetBlob(userId: string, reportId: string, blob: WhitePaperAssetBlob): Promise<void> {
    const assetId = safeSeg(blob.assetId, "asset");
    const bucketName = (process.env.RESEARCH_STORAGE_BUCKET || "").trim();
    const assetDocRef = this.reportRef(userId, reportId).collection("assets").doc(assetId);

    if (bucketName) {
      try {
        // The project has one replaceable recording. Its download filename
        // carries a revision for offline clients, but its storage key stays put.
        const objectName = assetId === "audio-full" ? assetId
          : `${assetId}-${blob.fileName.replace(/[^A-Za-z0-9._-]/g, "_")}`;
        const gcsPath = `users/${safeSeg(userId, "u")}/reports/${safeSeg(reportId, "wp")}/${objectName}`;
        await this.saveGcsObject(bucketName, gcsPath, blob.data, {
          contentType: blob.mimeType,
          cacheControl: assetId === "audio-full" ? "private, no-store" : "private, max-age=86400",
        });
        await assetDocRef.set({
          assetId,
          fileName: blob.fileName,
          mimeType: blob.mimeType,
          storageBackend: "gcs",
          gcsBucket: bucketName,
          gcsPath,
          byteSize: blob.data.length,
          updatedAt: new Date().toISOString(),
        });
        // Remove any previously orphaned chunks/ subcollection left by an earlier chunked Firestore write.
        await this.deleteAssetChunks(assetDocRef).catch(() => {});
        return;
      } catch (err: any) {
        console.warn("[firebase] GCS upload fallback to chunked Firestore:", err?.message || err);
      }
    }

    // Store raw Buffer in Firestore without multi-doc WriteBatch transactions so large full-paper
    // audiobooks (10-50+ MiB) can NEVER trigger `3 INVALID_ARGUMENT: datastore transaction or write too big`.
    // 350 KB per document stays far under Firestore's 1 MiB single-document limit even with framing overhead.
    const CHUNK_BYTES = 350_000;
    if (blob.data.length <= CHUNK_BYTES) {
      await assetDocRef.set({
        assetId,
        fileName: blob.fileName,
        mimeType: blob.mimeType,
        storageBackend: "firestore",
        chunkCount: 0,
        byteSize: blob.data.length,
        data: blob.data,
        updatedAt: new Date().toISOString(),
      });
      await this.deleteAssetChunks(assetDocRef).catch(() => {});
      return;
    }

    const chunkCount = Math.ceil(blob.data.length / CHUNK_BYTES);
    const chunksCol = assetDocRef.collection("chunks");
    // Write each chunk as an independent single-document set() in small parallel windows (concurrency = 4)
    // instead of a shared WriteBatch transaction, completely eliminating the 10 MiB transaction size cap.
    const batchRanges = planChunkBatchRanges(chunkCount, 4);
    for (const { start, end } of batchRanges) {
      const writes: Array<Promise<unknown>> = [];
      for (let i = start; i < end; i++) {
        const slice = Buffer.from(
          blob.data.subarray(i * CHUNK_BYTES, Math.min(blob.data.length, (i + 1) * CHUNK_BYTES)),
        );
        writes.push(
          chunksCol.doc(String(i).padStart(4, "0")).set({
            index: i,
            data: slice,
          }),
        );
      }
      await Promise.all(writes);
    }

    // Remove any trailing stale chunks if overwriting a previously larger asset (in safe bounded slices).
    const existingChunks = await chunksCol.where("index", ">=", chunkCount).get().catch(() => null);
    if (existingChunks && !existingChunks.empty) {
      const staleDocs = existingChunks.docs;
      for (let offset = 0; offset < staleDocs.length; offset += 25) {
        await Promise.all(staleDocs.slice(offset, offset + 25).map(stale => stale.ref.delete().catch(() => {})));
      }
    }

    // Write parent metadata LAST so readers only observe a complete, consistent set of chunks.
    await assetDocRef.set({
      assetId,
      fileName: blob.fileName,
      mimeType: blob.mimeType,
      storageBackend: "firestore_chunked",
      chunkCount,
      byteSize: blob.data.length,
      updatedAt: new Date().toISOString(),
    });
  }

  async getWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<WhitePaperAssetBlob | null> {
    const cleanAssetId = safeSeg(assetId, "asset");
    const assetDocRef = this.reportRef(userId, reportId).collection("assets").doc(cleanAssetId);
    const doc = await assetDocRef.get();
    if (!doc.exists) return null;
    const meta = doc.data() as Record<string, any>;

    if (meta.storageBackend === "gcs" && meta.gcsBucket && meta.gcsPath) {
      const [buf] = await admin.storage().bucket(String(meta.gcsBucket)).file(String(meta.gcsPath)).download();
      return {
        assetId: cleanAssetId,
        fileName: String(meta.fileName || `${cleanAssetId}.bin`),
        mimeType: String(meta.mimeType || "application/octet-stream"),
        data: buf,
      };
    }

    if (meta.storageBackend === "firestore_chunked" && Number(meta.chunkCount) > 0) {
      const chunksCol = assetDocRef.collection("chunks");
      const parts: Buffer[] = [];
      let lastIndex = -1;
      const PAGE_SIZE = 16;
      while (true) {
        const snap = await chunksCol
          .orderBy("index", "asc")
          .startAfter(lastIndex)
          .limit(PAGE_SIZE)
          .get();
        if (snap.empty) break;
        for (const d of snap.docs) {
          const row = d.data();
          const raw = row.data;
          parts.push(Buffer.isBuffer(raw) ? raw : Buffer.from(raw));
          if (typeof row.index === "number") lastIndex = row.index;
        }
        if (snap.docs.length < PAGE_SIZE) break;
      }
      return {
        assetId: cleanAssetId,
        fileName: String(meta.fileName || `${cleanAssetId}.bin`),
        mimeType: String(meta.mimeType || "application/octet-stream"),
        data: Buffer.concat(parts),
      };
    }

    const raw = meta.data;
    if (!raw) return null;
    return {
      assetId: cleanAssetId,
      fileName: String(meta.fileName || `${cleanAssetId}.bin`),
      mimeType: String(meta.mimeType || "application/octet-stream"),
      data: Buffer.isBuffer(raw) ? raw : Buffer.from(raw),
    };
  }

  async openWhitePaperAssetStream(
    userId: string,
    reportId: string,
    assetId: string,
  ): Promise<WhitePaperAssetStreamDescriptor | null> {
    const cleanAssetId = safeSeg(assetId, "asset");
    const assetDocRef = this.reportRef(userId, reportId).collection("assets").doc(cleanAssetId);
    const doc = await assetDocRef.get();
    if (!doc.exists) return null;
    const meta = doc.data() as Record<string, any>;

    if (meta.storageBackend === "gcs" && meta.gcsBucket && meta.gcsPath) {
      const fileName = String(meta.fileName || `${cleanAssetId}.bin`);
      const mimeType = String(meta.mimeType || "application/octet-stream");
      return this.buildGcsStreamDescriptor(
        String(meta.gcsBucket),
        String(meta.gcsPath),
        cleanAssetId,
        fileName,
        mimeType,
        Number(meta.byteSize || 0),
      );
    }

    // Fast path: inline Firestore asset already includes raw data — return directly with zero extra reads.
    if (meta.storageBackend !== "firestore_chunked" && meta.data) {
      const dataBuf = Buffer.isBuffer(meta.data) ? meta.data : Buffer.from(meta.data);
      return {
        assetId: cleanAssetId,
        fileName: String(meta.fileName || `${cleanAssetId}.bin`),
        mimeType: String(meta.mimeType || "application/octet-stream"),
        byteSize: dataBuf.length,
        storageBackend: "buffer",
        data: dataBuf,
      };
    }

    const bucketName = (process.env.RESEARCH_STORAGE_BUCKET || "").trim();
    const declaredBytes = Number(meta.byteSize || 0);
    const maybeAutoPromote = Boolean(
      bucketName &&
      (declaredBytes > this.autoPromoteThresholdBytes || meta.storageBackend === "firestore_chunked"),
    );

    if (!maybeAutoPromote) {
      const blob = await this.getWhitePaperAssetBlob(userId, reportId, cleanAssetId);
      if (!blob) return null;
      return {
        assetId: blob.assetId,
        fileName: blob.fileName,
        mimeType: blob.mimeType,
        byteSize: blob.data.length,
        storageBackend: "buffer",
        data: blob.data,
      };
    }

    return this.autoPromoteSingleflight(assetDocRef.path, async () => {
      // Re-check metadata inside singleflight so waiting callers use GCS immediately once promotion finishes.
      const freshDoc = await assetDocRef.get();
      if (!freshDoc.exists) return null;
      const freshMeta = freshDoc.data() as Record<string, any>;
      if (freshMeta.storageBackend === "gcs" && freshMeta.gcsBucket && freshMeta.gcsPath) {
        return this.buildGcsStreamDescriptor(
          String(freshMeta.gcsBucket),
          String(freshMeta.gcsPath),
          cleanAssetId,
          String(freshMeta.fileName || `${cleanAssetId}.bin`),
          String(freshMeta.mimeType || "application/octet-stream"),
          Number(freshMeta.byteSize || 0),
        );
      }

      const blob = await this.getWhitePaperAssetBlob(userId, reportId, cleanAssetId);
      if (!blob) return null;

      // Auto-promote legacy large chunked Firestore blobs into GCS on first access when
      // RESEARCH_STORAGE_BUCKET is configured so they immediately benefit from direct GCS Signed URLs
      // and never trip Cloud Run's 32 MiB HTTP/1.1 non-chunked response limit.
      if (bucketName && blob.data.length > this.autoPromoteThresholdBytes) {
        try {
          await this.saveWhitePaperAssetBlob(userId, reportId, blob);
          const promotedDoc = await assetDocRef.get();
          const promotedMeta = promotedDoc.data() as Record<string, any> | undefined;
          if (promotedMeta?.storageBackend === "gcs" && promotedMeta.gcsBucket && promotedMeta.gcsPath) {
            return this.buildGcsStreamDescriptor(
              String(promotedMeta.gcsBucket),
              String(promotedMeta.gcsPath),
              cleanAssetId,
              blob.fileName,
              blob.mimeType,
              blob.data.length,
            );
          }
        } catch (err: any) {
          console.warn("[firebase] Auto-promote large blob to GCS failed; falling back to buffer:", err?.message || err);
        }
      }

      return {
        assetId: blob.assetId,
        fileName: blob.fileName,
        mimeType: blob.mimeType,
        byteSize: blob.data.length,
        storageBackend: "buffer",
        data: blob.data,
      };
    });
  }

  async deleteWhitePaperAssetBlob(userId: string, reportId: string, assetId: string): Promise<void> {
    const cleanAssetId = safeSeg(assetId, "asset");
    const assetDocRef = this.reportRef(userId, reportId).collection("assets").doc(cleanAssetId);
    const doc = await assetDocRef.get().catch(() => null);
    if (doc?.exists) {
      const meta = doc.data() as Record<string, any>;
      const gcsDelete =
        meta.storageBackend === "gcs" && meta.gcsBucket && meta.gcsPath
          ? admin.storage().bucket(String(meta.gcsBucket)).file(String(meta.gcsPath)).delete({ ignoreNotFound: true }).catch(() => {})
          : Promise.resolve();
      const chunksSnap = await assetDocRef.collection("chunks").get().catch(() => null);
      const refsToDelete: FirebaseFirestore.DocumentReference[] = [];
      if (chunksSnap) {
        for (const c of chunksSnap.docs) refsToDelete.push(c.ref);
      }
      refsToDelete.push(assetDocRef);
      await Promise.all([gcsDelete, this.deleteDocRefsInBatches(refsToDelete)]);
    }
  }

  async saveEphemeralSlideMediaToken(entry: EphemeralSlideMediaToken): Promise<void> {
    const cleanToken = safeSeg(entry.token, "");
    if (!cleanToken) return;
    await this.db.collection("ephemeral_slide_media").doc(cleanToken).set({
      token: cleanToken,
      userId: entry.userId,
      reportId: entry.reportId,
      assetId: entry.assetId,
      expiresAt: entry.expiresAt,
      createdAt: Date.now(),
    });
  }

  async getEphemeralSlideMediaToken(token: string): Promise<EphemeralSlideMediaToken | null> {
    const cleanToken = safeSeg(token, "");
    if (!cleanToken) return null;
    const ref = this.db.collection("ephemeral_slide_media").doc(cleanToken);
    const snap = await ref.get();
    if (!snap.exists) return null;
    const d = snap.data() as Record<string, any>;
    const expiresAt = Number(d.expiresAt || 0);
    if (expiresAt <= Date.now()) {
      await ref.delete().catch(() => {});
      return null;
    }
    return {
      token: cleanToken,
      userId: String(d.userId || ""),
      reportId: String(d.reportId || ""),
      assetId: String(d.assetId || ""),
      expiresAt,
    };
  }

  async deleteEphemeralSlideMediaToken(token: string): Promise<void> {
    const cleanToken = safeSeg(token, "");
    if (!cleanToken) return;
    await this.db.collection("ephemeral_slide_media").doc(cleanToken).delete().catch(() => {});
  }

  async saveReportShareLink(link: ReportShareLink): Promise<ReportShareLink> {
    const cleanToken = safeSeg(link.token, "");
    if (!cleanToken) throw new Error("Invalid share link token");
    const clean: ReportShareLink = { ...link, token: cleanToken };
    await this.db.collection("shareLinks").doc(cleanToken).set(clean);
    return clean;
  }

  async getReportShareLink(token: string): Promise<ReportShareLink | null> {
    const cleanToken = safeSeg(token, "");
    if (!cleanToken) return null;
    const snap = await this.db.collection("shareLinks").doc(cleanToken).get();
    if (!snap.exists) return null;
    const data = snap.data() as ReportShareLink;
    if (data.revoked || Date.parse(data.expiresAt) <= Date.now()) return null;
    return data;
  }

  async getActiveShareLinkForReport(userId: string, reportId: string): Promise<ReportShareLink | null> {
    const snap = await this.db
      .collection("shareLinks")
      .where("userId", "==", userId)
      .where("reportId", "==", reportId)
      .where("revoked", "==", false)
      .limit(50)
      .get();
    const nowMs = Date.now();
    const active = snap.docs
      .map(d => d.data() as ReportShareLink)
      .filter(l => !l.revoked && Date.parse(l.expiresAt) > nowMs)
      .sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    return active[0] ?? null;
  }

  async revokeReportShareLinks(userId: string, reportId: string): Promise<number> {
    let revokedCount = 0;
    const BATCH_LIMIT = 50;
    // Paginate unrevoked links until none remain so >50 regenerations never leave orphaned active links.
    while (true) {
      const snap = await this.db
        .collection("shareLinks")
        .where("userId", "==", userId)
        .where("reportId", "==", reportId)
        .where("revoked", "==", false)
        .limit(BATCH_LIMIT)
        .get();
      if (snap.empty) break;
      const batch = this.db.batch();
      let batchUpdates = 0;
      for (const d of snap.docs) {
        const cur = d.data() as ReportShareLink;
        if (!cur.revoked) {
          batch.set(d.ref, { revoked: true }, { merge: true });
          batchUpdates++;
        }
      }
      if (batchUpdates === 0) break;
      await batch.commit();
      revokedCount += batchUpdates;
      if (snap.docs.length < BATCH_LIMIT) break;
    }
    return revokedCount;
  }

  async incrementShareLinkViewCount(token: string): Promise<void> {
    const cleanToken = safeSeg(token, "");
    if (!cleanToken) return;
    await this.db
      .collection("shareLinks")
      .doc(cleanToken)
      .update({ viewCount: admin.firestore.FieldValue.increment(1) })
      .catch(() => {});
  }

  private scheduleDocId(userId: string, deviceId: string): string {
    return briefingScheduleDocId(userId, deviceId);
  }

  private legacyScheduleDocId(userId: string, deviceId: string): string {
    return `${safeSeg(userId, "u")}__${safeSeg(deviceId, "dev")}`.slice(0, 128);
  }

  private async deleteOwnedScheduleDoc(
    ref: FirebaseFirestore.DocumentReference,
    userId: string,
  ): Promise<void> {
    const snap = await ref.get().catch(() => null);
    if (!snap?.exists) return;
    const data = snap.data() as Partial<DevicePushRegistration> | undefined;
    if (data?.userId === userId) {
      await ref.delete().catch(() => {});
    }
  }

  private async patchOwnedScheduleDoc(
    ref: FirebaseFirestore.DocumentReference,
    userId: string,
    patch: Record<string, unknown>,
  ): Promise<boolean> {
    const snap = await ref.get().catch(() => null);
    if (!snap?.exists) return false;
    const data = snap.data() as Partial<DevicePushRegistration> | undefined;
    if (data?.userId !== userId) return false;
    await ref.set(patch, { merge: true }).catch(() => {});
    return true;
  }

  async upsertDevicePushRegistration(reg: DevicePushRegistration): Promise<DevicePushRegistration> {
    const devId = safeSeg(reg.deviceId, "dev");
    const deviceRef = this.userRef(reg.userId).collection("devices").doc(devId);
    const existingDeviceSnap = await deviceRef.get().catch(() => null);
    const existing = existingDeviceSnap?.exists
      ? (existingDeviceSnap.data() as Partial<DevicePushRegistration>)
      : undefined;
    const clean = mergeDevicePushRegistration(existing, reg, devId, new Date().toISOString());
    await deviceRef.set(clean, { merge: true });
    const schedRef = this.db.collection("briefing_schedules").doc(this.scheduleDocId(reg.userId, devId));
    const legacyRef = this.db.collection("briefing_schedules").doc(this.legacyScheduleDocId(reg.userId, devId));
    if (clean.morningBriefingEnabled) {
      await schedRef.set(clean, { merge: true });
      await this.deleteOwnedScheduleDoc(legacyRef, reg.userId);
    } else {
      await Promise.all([
        this.deleteOwnedScheduleDoc(schedRef, reg.userId),
        this.deleteOwnedScheduleDoc(legacyRef, reg.userId),
      ]);
    }
    // Enforce per-user device registration cap so a single account cannot flood briefing_schedules.
    const existingSnap = await this.userRef(reg.userId).collection("devices").limit(50).get().catch(() => null);
    if (existingSnap && existingSnap.docs.length > MAX_DEVICES_PER_USER) {
      const evictCandidates = existingSnap.docs
        .map(d => ({ id: d.id, data: d.data() as Partial<DevicePushRegistration> }))
        .filter(d => d.id !== devId)
        .sort((a, b) => (a.data.updatedAt || "").localeCompare(b.data.updatedAt || "") || a.id.localeCompare(b.id));
      const excess = existingSnap.docs.length - MAX_DEVICES_PER_USER;
      await Promise.all(
        evictCandidates.slice(0, excess).map(old => this.deleteDevicePushRegistration(reg.userId, old.id)),
      );
    }
    return clean;
  }

  async listDevicePushRegistrations(userId: string): Promise<DevicePushRegistration[]> {
    const snap = await this.userRef(userId).collection("devices").limit(20).get();
    return snap.docs.map(d => d.data() as DevicePushRegistration);
  }

  async listEnabledBriefingDevices(limit = 10_000): Promise<DevicePushRegistration[]> {
    const cap = Math.max(1, Math.min(limit, 50_000));
    const pageSize = Math.min(250, cap);
    const byDevice = new Map<string, DevicePushRegistration>();
    let lastDoc: FirebaseFirestore.QueryDocumentSnapshot | undefined;
    while (byDevice.size < cap) {
      let query: FirebaseFirestore.Query = this.db
        .collection("briefing_schedules")
        .orderBy(admin.firestore.FieldPath.documentId())
        .limit(pageSize);
      if (lastDoc) query = query.startAfter(lastDoc);
      const snap = await query.get();
      if (snap.empty) break;
      for (const doc of snap.docs) {
        const data = doc.data() as DevicePushRegistration;
        if (!data || !data.morningBriefingEnabled) continue;
        const key = `${data.userId}\0${safeSeg(data.deviceId, "dev")}`;
        const prev = byDevice.get(key);
        if (!prev || (data.updatedAt || "") >= (prev.updatedAt || "")) {
          byDevice.set(key, data);
        }
        if (byDevice.size >= cap) break;
      }
      if (snap.docs.length < pageSize) break;
      lastDoc = snap.docs[snap.docs.length - 1];
    }
    return [...byDevice.values()];
  }

  async markDeviceBriefingSent(userId: string, deviceId: string, ymd: string): Promise<void> {
    const devId = safeSeg(deviceId, "dev");
    const patch = { lastBriefingDateYmd: ymd, updatedAt: new Date().toISOString() };
    const schedRef = this.db.collection("briefing_schedules").doc(this.scheduleDocId(userId, devId));
    const legacyRef = this.db.collection("briefing_schedules").doc(this.legacyScheduleDocId(userId, devId));
    await Promise.all([
      this.userRef(userId).collection("devices").doc(devId).set(patch, { merge: true }).catch(() => {}),
      (async () => {
        const updated = await this.patchOwnedScheduleDoc(schedRef, userId, patch);
        if (!updated) {
          await this.patchOwnedScheduleDoc(legacyRef, userId, patch);
        }
      })(),
    ]);
  }

  async deleteDevicePushRegistration(userId: string, deviceId: string): Promise<void> {
    const devId = safeSeg(deviceId, "dev");
    const schedRef = this.db.collection("briefing_schedules").doc(this.scheduleDocId(userId, devId));
    const legacyRef = this.db.collection("briefing_schedules").doc(this.legacyScheduleDocId(userId, devId));
    await Promise.all([
      this.userRef(userId).collection("devices").doc(devId).delete().catch(() => {}),
      this.deleteOwnedScheduleDoc(schedRef, userId),
      this.deleteOwnedScheduleDoc(legacyRef, userId),
    ]);
  }

  async upsertMeetingSession(meeting: MeetingSessionRecord): Promise<MeetingSessionRecord> {
    const id = safeSeg(meeting.id, "mtg");
    const clean: MeetingSessionRecord = { ...meeting, id, updatedAt: new Date().toISOString() };
    await this.userRef(meeting.userId).collection("meetings").doc(id).set(clean);
    return clean;
  }

  async getMeetingSession(userId: string, meetingId: string): Promise<MeetingSessionRecord | null> {
    const doc = await this.userRef(userId).collection("meetings").doc(safeSeg(meetingId, "mtg")).get();
    return doc.exists ? (doc.data() as MeetingSessionRecord) : null;
  }

  async listMeetingSessions(userId: string, limit = 30): Promise<MeetingSessionRecord[]> {
    const snap = await this.userRef(userId)
      .collection("meetings")
      .orderBy("updatedAt", "desc")
      .limit(limit)
      .get();
    return snap.docs.map(d => d.data() as MeetingSessionRecord);
  }

  async mergeAccountData(fromUserId: string, toUserId: string): Promise<AccountMergeResult> {
    const out: AccountMergeResult = {
      sessionsMerged: 0,
      actionsMerged: 0,
      reportsMerged: 0,
      assetsMerged: 0,
      memoriesMerged: 0,
      meetingsMerged: 0,
      shareLinksMigrated: 0,
    };
    const fromSafe = safeSeg(fromUserId, "");
    const toSafe = safeSeg(toUserId, "");
    if (!fromSafe || !toSafe || fromSafe === toSafe) return out;

    const fromRef = this.userRef(fromSafe);
    const toRef = this.userRef(toSafe);
    const sessionVisualRefs: Array<{ sessionReportId: string; assetId: string }> = [];
    const seenSessionVisualKeys = new Set<string>();

    const copyAssetDoc = async (
      reportId: string,
      aDoc: { id: string; ref: FirebaseFirestore.DocumentReference; data: () => Record<string, any> | undefined; exists?: boolean },
      targetReportRef: FirebaseFirestore.DocumentReference,
    ): Promise<boolean> => {
      if (aDoc.exists === false) return false;
      const rawAsset = aDoc.data();
      if (!rawAsset) return false;
      const targetAssetRef = targetReportRef.collection("assets").doc(aDoc.id);
      const existingAsset = await targetAssetRef.get();
      if (existingAsset.exists) return false;
      const assetData = { ...rawAsset };
      if (assetData.storageBackend === "gcs" && assetData.gcsBucket && assetData.gcsPath) {
        const srcBucket = String(assetData.gcsBucket);
        const srcPath = String(assetData.gcsPath);
        const dstPath = buildMergedAssetGcsPath(toSafe, reportId, aDoc.id);
        if (srcPath !== dstPath) {
          try {
            await this.copyGcsObject(srcBucket, srcPath, dstPath);
            assetData.gcsPath = dstPath;
          } catch (err: any) {
            console.warn(
              `[firebase] GCS copy failed during merge (${srcPath} -> ${dstPath}); skipping asset to prevent cross-user deletion:`,
              err?.message || err,
            );
            return false;
          }
        }
      }
      const chunksSnap = await aDoc.ref.collection("chunks").get();
      const expectedChunkCount = Number(assetData.chunkCount);
      if (assetData.storageBackend === "firestore_chunked" && expectedChunkCount > 0) {
        const presentChunkIndices = new Set<number>();
        for (const cDoc of chunksSnap.docs) {
          const cData = cDoc.data();
          const idx =
            typeof cData?.index === "number" && Number.isInteger(cData.index)
              ? cData.index
              : /^\d+$/.test(cDoc.id)
                ? Number.parseInt(cDoc.id, 10)
                : -1;
          if (idx >= 0 && cData?.data !== undefined && cData?.data !== null) {
            presentChunkIndices.add(idx);
          }
        }
        let hasAllExpectedChunks =
          Number.isInteger(expectedChunkCount) && chunksSnap.docs.length >= expectedChunkCount;
        if (hasAllExpectedChunks) {
          for (let i = 0; i < expectedChunkCount; i++) {
            if (!presentChunkIndices.has(i)) {
              hasAllExpectedChunks = false;
              break;
            }
          }
        }
        if (!hasAllExpectedChunks) {
          console.warn(
            `[firebase] Incomplete chunked asset during merge (${reportId}/${aDoc.id}: expected ${expectedChunkCount} chunks, found ${chunksSnap.docs.length}); skipping asset to avoid truncated copy.`,
          );
          return false;
        }
      }
      const chunkRanges = planChunkBatchRanges(chunksSnap.docs.length, 4);
      for (const { start, end } of chunkRanges) {
        await Promise.all(
          chunksSnap.docs.slice(start, end).map(cDoc =>
            targetAssetRef.collection("chunks").doc(cDoc.id).set(cDoc.data()),
          ),
        );
      }
      // Write target asset metadata LAST (matching saveWhitePaperAssetBlob) so transient chunk read/write
      // failures never publish a partial asset or block subsequent merge retries via existingAsset.exists.
      await targetAssetRef.set(assetData);
      return true;
    };

    const copyFlat = async (colName: "sessions" | "actionItems" | "memories" | "meetings"): Promise<number> => {
      const snap = await fromRef.collection(colName).get();
      if (snap.empty) return 0;
      const toWrite: Array<{ ref: FirebaseFirestore.DocumentReference; data: Record<string, any> }> = [];
      // Prefetch existing target docs in parallel windows of 20 instead of serial N+1 round trips.
      const readWindow = 20;
      for (let i = 0; i < snap.docs.length; i += readWindow) {
        const slice = snap.docs.slice(i, i + readWindow);
        const existingSnaps = await Promise.all(slice.map(doc => toRef.collection(colName).doc(doc.id).get()));
        for (let j = 0; j < slice.length; j++) {
          const doc = slice[j];
          const existing = existingSnaps[j];
          const targetRef = toRef.collection(colName).doc(doc.id);
          const srcData = { ...doc.data(), userId: toSafe } as Record<string, any>;
          let willWrite = true;
          if (existing.exists) {
            const exData = existing.data() as Record<string, any>;
            // Monotonic dismissal: never let an anonymous non-dismissed copy resurrect a dismissed action.
            if (colName === "actionItems" && exData?.status === "dismissed") {
              willWrite = false;
            } else {
              const exTs = String(exData?.updatedAt || exData?.timestamp || "");
              const srcTs = String(srcData?.updatedAt || srcData?.timestamp || "");
              if (!(colName === "actionItems" && srcData?.status === "dismissed") && exTs >= srcTs) {
                willWrite = false;
              }
            }
          }
          if (colName === "sessions") {
            const srcVisuals = Array.isArray(srcData.visuals) ? srcData.visuals : [];
            const winningVisuals = willWrite
              ? srcVisuals
              : Array.isArray((existing.data() as Record<string, any> | undefined)?.visuals)
                ? ((existing.data() as Record<string, any>).visuals as Array<Record<string, any>>)
                : [];
            const winningAssetIds = new Set(
              winningVisuals.map(v => (typeof v?.assetId === "string" ? safeSeg(v.assetId, "asset") : "")).filter(Boolean),
            );
            const sessionReportId = safeSeg(doc.id, "wp");
            for (const v of srcVisuals) {
              if (typeof v?.assetId !== "string" || !v.assetId) continue;
              const assetId = safeSeg(v.assetId, "asset");
              if (!winningAssetIds.has(assetId)) continue;
              const dedupKey = `${sessionReportId}::${assetId}`;
              if (seenSessionVisualKeys.has(dedupKey)) continue;
              seenSessionVisualKeys.add(dedupKey);
              sessionVisualRefs.push({ sessionReportId, assetId });
            }
          }
          if (willWrite) {
            toWrite.push({ ref: targetRef, data: srcData });
          }
        }
      }
      // Commit writes in WriteBatches of 150 (well below Firestore's 500-op and 10 MiB batch limits).
      const writeBatchSize = 150;
      for (let i = 0; i < toWrite.length; i += writeBatchSize) {
        const slice = toWrite.slice(i, i + writeBatchSize);
        const batch = this.db.batch();
        for (const item of slice) batch.set(item.ref, item.data);
        await batch.commit();
      }
      return toWrite.length;
    };

    out.sessionsMerged = await copyFlat("sessions");
    out.actionsMerged = await copyFlat("actionItems");
    out.memoriesMerged = await copyFlat("memories");
    out.meetingsMerged = await copyFlat("meetings");

    const copiedReportIds = new Set<string>();
    const targetReportShareTokens = new Map<string, string>();
    const fromReports = await fromRef.collection("researchReports").get();
    for (const rDoc of fromReports.docs) {
      const targetReportRef = toRef.collection("researchReports").doc(rDoc.id);
      const existing = await targetReportRef.get();
      const srcData = { ...rDoc.data(), userId: toSafe } as Record<string, any>;
      const reportKey = String(srcData.id || rDoc.id);
      if (!existing.exists || String(srcData.updatedAt || "") > String((existing.data() as any)?.updatedAt || "")) {
        await targetReportRef.set(srcData);
        copiedReportIds.add(rDoc.id);
        copiedReportIds.add(reportKey);
        if (typeof srcData.shareToken === "string" && srcData.shareToken) {
          targetReportShareTokens.set(rDoc.id, srcData.shareToken);
          targetReportShareTokens.set(reportKey, srcData.shareToken);
        }
        out.reportsMerged++;
      } else {
        const existingShareToken = (existing.data() as any)?.shareToken;
        if (typeof existingShareToken === "string" && existingShareToken) {
          targetReportShareTokens.set(rDoc.id, existingShareToken);
          targetReportShareTokens.set(reportKey, existingShareToken);
        }
      }
      const assetsSnap = await rDoc.ref.collection("assets").get();
      for (const aDoc of assetsSnap.docs) {
        if (await copyAssetDoc(rDoc.id, aDoc, targetReportRef)) {
          out.assetsMerged++;
        }
      }
    }

    // Copy parentless Capture/Live session visual blobs under users/{from}/researchReports/{sessionId}/assets/{assetId}.
    for (const ref of sessionVisualRefs) {
      const fromAssetSnap = await fromRef
        .collection("researchReports")
        .doc(ref.sessionReportId)
        .collection("assets")
        .doc(ref.assetId)
        .get();
      if (!fromAssetSnap.exists) continue;
      const targetReportRef = toRef.collection("researchReports").doc(ref.sessionReportId);
      if (await copyAssetDoc(ref.sessionReportId, fromAssetSnap, targetReportRef)) {
        out.assetsMerged++;
      }
    }

    // Migrate active shareLinks from fromSafe to toSafe, or revoke superseded/orphaned/expired links.
    const SHARE_BATCH_LIMIT = 50;
    const nowMs = Date.now();
    const shareQueryUserIds = fromUserId === fromSafe ? [fromSafe] : [fromUserId, fromSafe];
    for (const sourceUid of shareQueryUserIds) {
      while (true) {
        const snap = await this.db
          .collection("shareLinks")
          .where("userId", "==", sourceUid)
          .where("revoked", "==", false)
          .limit(SHARE_BATCH_LIMIT)
          .get();
        if (snap.empty) break;
        const batch = this.db.batch();
        let batchUpdates = 0;
        let migratedInBatch = 0;
        for (const d of snap.docs) {
          const cur = d.data() as ReportShareLink;
          if (cur.revoked) continue;
          const reportSafeId = safeSeg(cur.reportId, "");
          const expired = Date.parse(cur.expiresAt) <= nowMs;
          const ownedByTarget =
            !expired &&
            (copiedReportIds.has(cur.reportId) ||
              (reportSafeId !== "" && copiedReportIds.has(reportSafeId)) ||
              targetReportShareTokens.get(cur.reportId) === cur.token ||
              (reportSafeId !== "" && targetReportShareTokens.get(reportSafeId) === cur.token));
          if (ownedByTarget) {
            batch.set(d.ref, { userId: toSafe }, { merge: true });
            migratedInBatch++;
          } else {
            batch.set(d.ref, { revoked: true }, { merge: true });
          }
          batchUpdates++;
        }
        if (batchUpdates === 0) break;
        await batch.commit();
        out.shareLinksMigrated = (out.shareLinksMigrated ?? 0) + migratedInBatch;
        if (snap.docs.length < SHARE_BATCH_LIMIT) break;
      }
    }

    // Carry over anonymous user preferences ONLY if the target account has no saved preferences yet.
    const fromPrefsDoc = await fromRef.collection("settings").doc("preferences").get();
    if (fromPrefsDoc.exists) {
      const toPrefsRef = toRef.collection("settings").doc("preferences");
      const toPrefsDoc = await toPrefsRef.get();
      if (!toPrefsDoc.exists) {
        await toPrefsRef.set(fromPrefsDoc.data()!);
      }
    }

    return out;
  }

  async buildWidgetSnapshot(userId: string): Promise<WidgetSnapshot> {
    const [prefs, items, sessions] = await Promise.all([
      this.getPreferences(userId),
      this.listActionItems(userId),
      this.listSessions(userId, 5),
    ]);
    return assembleWidgetSnapshot(prefs, items, sessions);
  }
}

// ---- Firebase Admin Initialization & Auth Middleware -----------------------

let firebaseInitialized = false;
let storeInstance: DataStore | null = null;

export function initFirebaseAndStore(): { store: DataStore; firebaseReady: boolean } {
  if (storeInstance) return { store: storeInstance, firebaseReady: firebaseInitialized };

  const projectId = process.env.FIREBASE_PROJECT_ID || process.env.GOOGLE_CLOUD_PROJECT;
  const forceMemory = process.env.MEEKER_STORE === "memory";

  if (!forceMemory && projectId && (process.env.K_SERVICE || process.env.GOOGLE_APPLICATION_CREDENTIALS || process.env.FIRESTORE_EMULATOR_HOST)) {
    try {
      if (!admin.apps.length) {
        admin.initializeApp({ projectId });
      }
      const db = admin.firestore();
      db.settings({ ignoreUndefinedProperties: true });
      firebaseInitialized = true;
      storeInstance = new FirestoreStore(db);
      console.log(`[firebase] Connected to Cloud Firestore (project: ${projectId})`);
      return { store: storeInstance, firebaseReady: true };
    } catch (err: any) {
      console.warn(`[firebase] Falling back to InMemoryStore: ${err?.message || err}`);
    }
  }

  storeInstance = new InMemoryStore();
  return { store: storeInstance, firebaseReady: false };
}

export function getStore(): DataStore {
  return initFirebaseAndStore().store;
}

export interface AuthedRequest extends Request {
  userId?: string;
  googleAccessToken?: string;
}

export function getAuthContext(req: Request): { userId: string; googleAccessToken?: string } {
  const authed = req as unknown as { userId?: string; googleAccessToken?: string };
  return { userId: authed.userId || "sandbox_user", googleAccessToken: authed.googleAccessToken };
}

export interface AuthResolution {
  ok: true;
  userId: string;
  googleAccessToken?: string;
}

export interface AuthFailure {
  ok: false;
  status: number;
  error: string;
}

function readHeader(
  headers: Record<string, string | string[] | undefined>,
  name: string,
): string {
  const raw = headers[name.toLowerCase()];
  if (Array.isArray(raw)) return (raw[0] || "").trim();
  return typeof raw === "string" ? raw.trim() : "";
}

/**
 * Resolves whether sandbox header authentication is permitted.
 * Explicitly setting `ALLOW_SANDBOX_AUTH=false` ALWAYS disables sandbox auth, even when
 * `NODE_ENV` is unset or non-production (e.g., staging).
 */
export function isSandboxAuthAllowed(env: NodeJS.ProcessEnv = process.env): boolean {
  const raw = (env.ALLOW_SANDBOX_AUTH || "").trim().toLowerCase();
  if (raw === "true") return true;
  if (raw === "false") return false;
  return (env.NODE_ENV || "").trim().toLowerCase() !== "production";
}

/**
 * Shared Firebase / Sandbox authentication verifier used by both Express routes
 * and WebSocket upgrades (/ws/live). Never trusts arbitrary user IDs in production
 * or when ALLOW_SANDBOX_AUTH === "false".
 */
export async function verifyAuthHeaders(
  headers: Record<string, string | string[] | undefined>,
  options?: {
    verifyIdToken?: (token: string) => Promise<{ uid: string }>;
    firebaseReady?: boolean;
  },
): Promise<AuthResolution | AuthFailure> {
  // Note: Google Frontend (Cloud Run edge) strips all `X-Google-*` headers before forwarding,
  // so clients send `X-Meeker-Workspace-Token` (falling back to `X-Google-Access-Token` for local dev).
  const googleAccessToken =
    readHeader(headers, "x-meeker-workspace-token")
    || readHeader(headers, "x-google-access-token")
    || undefined;
  const authHeader = readHeader(headers, "authorization");
  const hasBearerScheme = /^Bearer(?:\s|$)/i.test(authHeader);
  const bearer = hasBearerScheme ? authHeader.replace(/^Bearer\s*/i, "").trim() : "";
  const isFirebaseReady = options?.firebaseReady ?? firebaseInitialized;

  if (hasBearerScheme && isFirebaseReady) {
    if (!bearer) {
      return {
        ok: false,
        status: 401,
        error: "Invalid Firebase auth token: empty Bearer token",
      };
    }
    try {
      const verifyFn = options?.verifyIdToken ?? ((token: string) => admin.auth().verifyIdToken(token));
      const decoded = await verifyFn(bearer);
      return {
        ok: true,
        userId: safeSeg(decoded.uid, "user"),
        googleAccessToken,
      };
    } catch (err: any) {
      return {
        ok: false,
        status: 401,
        error: `Invalid Firebase auth token: ${err?.message || "unauthorized"}`,
      };
    }
  }

  const allowSandbox = isSandboxAuthAllowed();
  if (allowSandbox) {
    const fallbackUser = readHeader(headers, "x-meeker-user-id") || readHeader(headers, "x-meeker-sandbox-user");
    return {
      ok: true,
      userId: safeSeg(fallbackUser, "sandbox_user"),
      googleAccessToken,
    };
  }

  return {
    ok: false,
    status: 401,
    error: "Authorization Bearer <firebase-id-token> required.",
  };
}

/**
 * Verifies a previous anonymous Firebase ID token before merging its data into a newly
 * authenticated Google/permanent account. Strictly rejects non-anonymous source accounts.
 */
export async function verifyAnonymousFirebaseToken(
  idToken: string,
): Promise<{ ok: true; userId: string } | AuthFailure> {
  const token = (idToken || "").trim();
  if (!token) {
    return { ok: false, status: 400, error: "previousFirebaseIdToken is required." };
  }
  if (firebaseInitialized) {
    try {
      const decoded = await admin.auth().verifyIdToken(token);
      const provider = decoded.firebase?.sign_in_provider;
      if (provider && provider !== "anonymous") {
        return {
          ok: false,
          status: 403,
          error: "Only anonymous Firebase accounts can be merged automatically.",
        };
      }
      return { ok: true, userId: safeSeg(decoded.uid, "user") };
    } catch (err: any) {
      return {
        ok: false,
        status: 401,
        error: `Invalid previous Firebase token: ${err?.message || "unauthorized"}`,
      };
    }
  }
  const allowSandbox = isSandboxAuthAllowed();
  if (allowSandbox && token.startsWith("sandbox:")) {
    return { ok: true, userId: safeSeg(token.slice(8), "sandbox_user") };
  }
  return { ok: false, status: 401, error: "Firebase Auth is not configured for account merge." };
}

// Verifies Firebase ID token from Authorization header. When ALLOW_SANDBOX_AUTH !== "false" in
// non-production (or explicitly enabled), permits X-Meeker-Sandbox-User for instant local/sandbox use.
export async function verifyFirebaseAuth(req: Request, res: Response, next: NextFunction): Promise<void> {
  let resolved: AuthResolution | AuthFailure;
  try {
    resolved = await verifyAuthHeaders(req.headers);
  } catch (err) {
    next(err);
    return;
  }
  if (!resolved.ok) {
    console.warn(`[auth] ${resolved.status} ${req.method} ${(req.originalUrl || req.url).split("?")[0]}: ${resolved.error}`);
    res.status(resolved.status).json({ error: resolved.error });
    return;
  }
  const authed = req as AuthedRequest;
  authed.userId = resolved.userId;
  if (resolved.googleAccessToken) authed.googleAccessToken = resolved.googleAccessToken;
  next();
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    const store = new InMemoryStore();
    await store.upsertSession({
      id: "sess-1",
      userId: "u1",
      title: "",
      rawText: "Remind me to buy oat milk tomorrow and schedule dentist Friday at 3pm",
      liveSummary: "- Buy oat milk\n- Dentist **Friday** 3pm",
      ideasSummary: "- Errands and dental visit **Friday**",
      actionItemIds: [],
      wordCount: 12,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    const items = await store.syncPlanActionItems("u1", "sess-1", {
      ideasSummary: "- Errands",
      calendarEvents: [{ title: "Dentist", description: "", start: "2099-07-03T15:00:00", end: "2099-07-03T15:30:00", status: "pending", explicitCommand: true }],
      tasks: [{ title: "Buy oat milk", notes: "", dueDate: "2099-07-02", status: "pending", explicitCommand: true }],
      searchQueries: [],
    });
    assert.equal(items.length, 2);

    // Approve the task, then re-sync an updated plan — status must be preserved, details refined.
    const task = items.find(i => i.kind === "task")!;
    await store.updateActionItem("u1", task.id, { status: "created", externalId: "gtask-1" });
    const resynced = await store.syncPlanActionItems("u1", "sess-1", {
      ideasSummary: "- Errands",
      calendarEvents: [{ title: "Dentist", description: "Cleaning", start: "2099-07-03T15:00:00", end: "2099-07-03T15:30:00", status: "pending", explicitCommand: true }],
      tasks: [{ title: "Buy organic oat milk", notes: "2 cartons", dueDate: "2099-07-02", status: "pending", explicitCommand: true }],
      searchQueries: [],
    });
    const updatedTask = resynced.find(i => i.kind === "task")!;
    assert.equal(updatedTask.status, "created");
    assert.equal(updatedTask.externalId, "gtask-1");
    assert.equal(updatedTask.notes, "2 cartons");

    const snap = await store.buildWidgetSnapshot("u1");
    assert.equal(snap.pendingApprovalsCount, 1);
    assert.equal(snap.openTasksCount, 1);
    assert.equal(snap.overdueTasksCount, 0);
    assert.equal(snap.nextEvent?.title, "Dentist");

    // Overdue task detection & headline parity
    await store.upsertActionItem({
      id: "overdue-1",
      userId: "u1",
      sessionId: "sess-1",
      kind: "task",
      title: "Renew registration",
      notes: "",
      status: "created",
      dueDate: "2020-01-01",
      uncertain: false,
      explicitCommand: true,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    const overdueSnap = await store.buildWidgetSnapshot("u1");
    assert.equal(overdueSnap.overdueTasksCount, 1);
    assert.ok(overdueSnap.dailyHeadline.includes("overdue"));

    // Priority-aware task ordering & urgency inference parity
    assert.equal(inferPriorityFromText("Urgent: fix prod ASAP"), "urgent");
    assert.equal(inferPriorityFromText("Important client deadline"), "high");
    assert.equal(inferPriorityFromText("Clean desk someday"), "low");
    await store.upsertActionItem({
      id: "urgent-later",
      userId: "u1",
      sessionId: "sess-1",
      kind: "task",
      title: "Critical security patch",
      notes: "",
      status: "created",
      dueDate: "2099-12-31",
      priority: "urgent",
      tags: ["sec"],
      uncertain: false,
      explicitCommand: true,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    const prioSnap = await store.buildWidgetSnapshot("u1");
    assert.equal(prioSnap.topTasks[0].id, "urgent-later");

    // Timezone-aware local minute formatting avoids UTC skew for evening events
    assert.equal(localIsoMinuteForTimeZone(new Date("2026-12-14T01:00:00Z"), "America/Los_Angeles"), "2026-12-13T17:00");
    assert.equal(localIsoMinuteForTimeZone(new Date("2026-12-14T01:00:00Z"), "Invalid/Zone"), "2026-12-14T01:00");

    // Session PATCH & strict cross-tenant isolation negative controls
    const renamed = await store.updateSession("u1", "sess-1", { title: "Morning Errands & Dentist" });
    assert.equal(renamed?.title, "Morning Errands & Dentist");
    assert.equal(renamed?.userId, "u1");
    assert.equal(await store.updateSession("u2", "sess-1", { title: "Cross-tenant hijack" }), null);
    assert.equal(await store.getSession("u2", "sess-1"), null);
    assert.equal(await store.updateActionItem("u2", task.id, { title: "Cross-tenant hijack" }), null);
    assert.equal((await store.getSession("u1", "sess-1"))?.title, "Morning Errands & Dentist");

    // Preferences enableHaptics isolation
    const u1Prefs = await store.updatePreferences("u1", { enableHaptics: false });
    const u2Prefs = await store.getPreferences("u2");
    assert.equal(u1Prefs.enableHaptics, false);
    assert.equal(u2Prefs.enableHaptics, true);

    // Reconciling edited transcripts: misheard created task disappears & dismissed items never resurrect
    const badItems = await store.syncPlanActionItems("u1", "sess-edit", {
      ideasSummary: "- Call frog",
      calendarEvents: [{ title: "Dentist", description: "", start: "2099-07-03T15:00:00", end: "2099-07-03T15:30:00", status: "pending", explicitCommand: true }],
      tasks: [{ title: "Call frog", notes: "", status: "pending", explicitCommand: true }],
      searchQueries: [],
    });
    const frogTask = badItems.find(i => i.kind === "task")!;
    const dentistEvt = badItems.find(i => i.kind === "calendarEvent")!;
    await store.updateActionItem("u1", frogTask.id, { status: "created", externalId: "gtask-frog" });
    await store.updateActionItem("u1", dentistEvt.id, { status: "scheduled", externalId: "gcal-dentist" });

    // User fixes transcript: "Remind me to call Frank and schedule dentist at 4pm"
    const reconciled = await store.syncPlanActionItemsDetailed(
      "u1",
      "sess-edit",
      {
        ideasSummary: "- Call Frank",
        calendarEvents: [{ title: "Dentist", description: "", start: "2099-07-03T16:00:00", end: "2099-07-03T16:30:00", status: "pending", explicitCommand: true }],
        tasks: [{ title: "Call Frank", notes: "", status: "pending", explicitCommand: true }],
        searchQueries: [],
      },
      { reconcileEdits: true, transcriptText: "Remind me to call Frank and schedule dentist at 4pm" },
    );
    assert.equal(reconciled.prunedExternal.length, 1);
    assert.equal(reconciled.prunedExternal[0].externalId, "gtask-frog");
    assert.equal(reconciled.refinedExternal.length, 1);
    assert.equal(reconciled.refinedExternal[0].start, "2099-07-03T16:00:00");
    assert.equal(reconciled.items.find(i => i.id === frogTask.id)?.status, "dismissed");
    assert.equal(reconciled.items.find(i => i.id === frogTask.id)?.externalId, undefined);
    assert.ok(reconciled.items.some(i => i.title === "Call Frank" && i.status === "pending"));

    // Dismissed item stays dismissed even if re-extracted in the same session (tasks AND searchQueries without sourceText!)
    const afterReextract = await store.syncPlanActionItems("u1", "sess-edit", {
      ideasSummary: "- Call frog",
      calendarEvents: [],
      tasks: [{ title: "Call frog", notes: "", status: "pending", explicitCommand: true }],
      searchQueries: [],
    });
    assert.equal(afterReextract.find(i => i.id === frogTask.id)?.status, "dismissed");

    const researchInit = await store.syncPlanActionItems("u1", "sess-res", {
      ideasSummary: "- Research",
      calendarEvents: [],
      tasks: [],
      searchQueries: [{ query: "Wrong misheard research query", status: "pending", explicitCommand: true }],
    });
    assert.equal(researchInit.length, 1);
    const resItem = researchInit[0];
    await store.updateActionItem("u1", resItem.id, { status: "dismissed" });
    // Re-syncing the same research query (without sourceText) must match the dismissed record by title/query and NOT spawn a duplicate!
    const researchAfter = await store.syncPlanActionItems("u1", "sess-res", {
      ideasSummary: "- Research",
      calendarEvents: [],
      tasks: [],
      searchQueries: [{ query: "Wrong misheard research query", status: "pending", explicitCommand: true }],
    });
    assert.equal(researchAfter.length, 1);
    assert.equal(researchAfter[0].id, resItem.id);
    assert.equal(researchAfter[0].status, "dismissed");

    // Explicit repeated search queries in one plan must each receive their own unique project ID (never keyed/collapsed by prompt text)
    const repeatedResearch = await store.syncPlanActionItems("u1", "sess-res-repeat", {
      ideasSummary: "- Repeated research",
      calendarEvents: [],
      tasks: [],
      searchQueries: [
        { query: "Solid-state battery manufacturing yields", status: "pending", explicitCommand: true },
        { query: "Solid-state battery manufacturing yields", status: "pending", explicitCommand: true },
      ],
    });
    assert.equal(repeatedResearch.length, 2, "Identical research prompts must keep distinct project records");
    assert.notEqual(repeatedResearch[0].id, repeatedResearch[1].id, "Identical research prompts must receive unique IDs");

    // Conversational turns keep decisions, jobs and unreviewed proposals, including
    // edits made after extraction. Only a transcript correction may revise open work.
    {
      const thread = new InMemoryStore();
      const sync = (plan: Partial<PlanPayload>, edits = false) =>
        thread.syncPlanActionItemsDetailed("u1", "conversation", {
          ideasSummary: "", calendarEvents: [], tasks: [], searchQueries: [], ...plan,
        }, { conversation: true, reconcileEdits: edits, transcriptText: "Call Maya on Monday" });
      const initial = await sync({
        calendarEvents: [{
          title: "Dive", description: "", status: "pending",
          start: "2099-07-03T14:00:00", end: "2099-07-03T15:00:00",
        }],
        tasks: [
          { title: "Call Maya", notes: "", sourceText: "Call Maya tomorrow", status: "pending" },
          { title: "Buy milk", notes: "", status: "pending" },
          { title: "Return keys", notes: "", status: "pending" },
        ],
        searchQueries: [
          { query: "Kelp recovery", status: "pending" },
          { query: "Tide charts", status: "pending" },
        ],
      });
      const [dive, call, milk, keys, kelp, tide] = initial.items;
      const scheduled = await thread.updateActionItem("u1", dive.id, { status: "scheduled", externalId: "calendar-dive" });
      const created = await thread.updateActionItem("u1", keys.id, { status: "created", externalId: "task-keys" });
      const edited = await thread.updateActionItem("u1", call.id, {
        title: "Phone the field lead", dueDate: "2099-07-04", notes: "Bring notes", tags: ["Team"],
      });
      const running = await thread.updateActionItem("u1", kelp.id, { googleSlidesStatus: "building" });
      const finished = await thread.updateActionItem("u1", tide.id, { status: "completed", condensedAnswer: "High at noon" });
      const followUp = await sync({
        tasks: [
          { title: "Call Maya", notes: "", sourceText: "Call Maya tomorrow!", status: "pending" },
          { id: keys.id, title: "Pack lunch", notes: "", status: "created" },
        ],
        searchQueries: [{ query: "Kelp recovery", requestedArtifact: "sheet", status: "pending" }],
      });
      assert.equal(followUp.items.length, 7);
      for (const saved of [scheduled, created, edited, running, finished, milk]) {
        assert.deepEqual(followUp.items.find(item => item.id === saved!.id), saved);
      }
      const lunch = followUp.items.find(item => item.title === "Pack lunch")!;
      assert.notEqual(lunch.id, keys.id);
      assert.equal(lunch.status, "pending");
      assert.ok(!followUp.preservedIds?.has(lunch.id));
      assert.deepEqual((await sync({})).items.map(item => item.id).sort(), followUp.items.map(item => item.id).sort());

      const correction = await sync({
        calendarEvents: [{
          title: "Dive", description: "Move it", status: "pending",
          start: "2099-07-03T17:00:00", end: "2099-07-03T18:00:00",
        }],
        tasks: [{ title: "Phone the field lead", notes: "Monday", dueDate: "2099-07-06", status: "pending" }],
      }, true);
      assert.equal(correction.items.length, 5);
      assert.deepEqual(correction.prunedExternal, []);
      assert.deepEqual(correction.refinedExternal, []);
      for (const saved of [scheduled, created, running, finished]) {
        assert.deepEqual(correction.items.find(item => item.id === saved!.id), saved);
        assert.deepEqual(await thread.getActionItem("u1", saved!.id), saved);
      }
      assert.equal((await thread.getActionItem("u1", call.id))?.dueDate, "2099-07-06");
      assert.equal(await thread.getActionItem("u1", milk.id), null);
      assert.equal(await thread.getActionItem("u1", lunch.id), null);
    }

    // Memory mirror overwrites on edit and deletes cleanly
    await store.saveMemoryMirror({ id: "sess-edit", userId: "u1", sessionId: "sess-edit", text: "Call frog", author: "user", timestamp: new Date().toISOString() });
    await store.saveMemoryMirror({ id: "sess-edit", userId: "u1", sessionId: "sess-edit", text: "Call Frank", author: "user", timestamp: new Date().toISOString() });
    const frankHits = await store.searchMemoryMirror("u1", "Frank");
    const frogHits = await store.searchMemoryMirror("u1", "frog");
    assert.equal(frankHits.length, 1);
    assert.equal(frogHits.length, 0);
    await store.deleteMemoryMirror("u1", "sess-edit");
    assert.equal((await store.searchMemoryMirror("u1", "Frank")).length, 0);

    // White paper report & binary asset persistence + cross-tenant isolation
    const wpReport: WhitePaperReport = {
      id: "wp_act_1",
      userId: "u1",
      actionItemId: "act_1",
      query: "Solid-state battery roadmap",
      title: "Solid-State Batteries: 2026–2032 Industrial Roadmap",
      subtitle: "Manufacturing milestones, energy density benchmarks, and supply chain economics",
      abstract: "Solid-state cells are crossing key pilot-line yield milestones.",
      keyMetrics: [{ label: "Energy Density", value: "450 Wh/kg" }],
      markdown: "## 1. Executive Context\n\n![Figure 1](assets/fig-1.svg)\n",
      sources: [{ uri: "https://example.com/battery", title: "Battery Report" }],
      assets: [{
        id: "fig-1",
        kind: "chart",
        figureNumber: 1,
        title: "Energy Density",
        caption: "Comparison of cell chemistries.",
        fileName: "fig-1.svg",
        mimeType: "image/svg+xml",
        createdAt: new Date().toISOString(),
      }],
      style: "consulting",
      engine: "vertex-adk-multi-agent",
      status: "completed",
      stageLabel: "Complete",
      progressPercent: 100,
      wordCount: 3200,
      estimatedReadMinutes: 15,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    };
    await store.upsertWhitePaperReport(wpReport);
    await store.saveWhitePaperAssetBlob("u1", wpReport.id, {
      assetId: "fig-1",
      fileName: "fig-1.svg",
      mimeType: "image/svg+xml",
      data: Buffer.from("<svg>ok</svg>", "utf8"),
    });
    assert.equal((await store.getWhitePaperReport("u1", wpReport.id))?.title, wpReport.title);
    assert.equal(await store.getWhitePaperReport("u2", wpReport.id), null);
    assert.equal((await store.getWhitePaperAssetBlob("u1", wpReport.id, "fig-1"))?.data.toString("utf8"), "<svg>ok</svg>");
    assert.equal(await store.getWhitePaperAssetBlob("u2", wpReport.id, "fig-1"), null);

    // Zero-heap asset stream descriptor (buffer fallback path + byteSize + cross-tenant isolation)
    assert.equal(store.firestoreDb, undefined);
    const assetStream = await store.openWhitePaperAssetStream("u1", wpReport.id, "fig-1");
    assert.ok(assetStream);
    assert.equal(assetStream.assetId, "fig-1");
    assert.equal(assetStream.fileName, "fig-1.svg");
    assert.equal(assetStream.mimeType, "image/svg+xml");
    assert.equal(assetStream.storageBackend, "buffer");
    assert.equal(assetStream.byteSize, Buffer.byteLength("<svg>ok</svg>", "utf8"));
    assert.equal(assetStream.data?.toString("utf8"), "<svg>ok</svg>");
    assert.equal(assetStream.createReadStream, undefined);
    assert.equal(await store.openWhitePaperAssetStream("u2", wpReport.id, "fig-1"), null);
    assert.equal(await store.openWhitePaperAssetStream("u1", wpReport.id, "missing-asset"), null);

    // Field-projected artifact summary query strips heavy markdown/abstract/sources/assets while preserving all artifact metadata
    const richReport: WhitePaperReport & Record<string, any> = {
      ...wpReport,
      id: "wp_proj_1",
      userId: "u_proj",
      actionItemId: "act_proj_1",
      markdown: "## Heavy White Paper Body\n" + "lorem ipsum ".repeat(500),
      abstract: "Heavy abstract that must be excluded from summary projection.",
      slidesCritique: "Heavy critique text",
      infographicPrompt: "Heavy prompt text",
      researchBrief: "Heavy research brief",
      qualityReview: { score: 98 },
      googleDocUrl: "https://docs.google.com/document/d/proj-doc/edit",
      googleDocThemeId: "editorial_ink",
      googleSlidesUrl: "https://docs.google.com/presentation/d/proj-slides/edit",
      googleSlidesStatus: "completed",
      googleSlidesProgress: 100,
      googleSlidesStage: "Complete",
      googleSlidesCount: 14,
      googleSlidesThemeId: "editorial_ink",
      slidesVariants: [{
        id: "sv_1",
        slidesId: "proj-slides",
        slidesUrl: "https://docs.google.com/presentation/d/proj-slides/edit",
        title: "Battery Roadmap Deck",
        style: "consulting",
        visualThemeId: "editorial_ink",
        visualThemeName: "Editorial Ink",
        deckMode: "executive",
        slideCount: 14,
        createdAt: "2026-12-14T12:00:00.000Z",
      }],
      googleSheetUrl: "https://docs.google.com/spreadsheets/d/proj-sheet/edit",
      googleSheetStatus: "completed",
      googleSheetProgress: 100,
      googleSheetStage: "Complete",
      googleSheetTabCount: 4,
      infographicStatus: "completed",
      infographicProgress: 100,
      infographicStage: "Complete",
      infographicOrientation: "portrait",
      infographicAssetId: "infographic-main",
      infographicDriveUrl: "https://drive.google.com/file/d/proj-info/view",
      infographicThemeId: "editorial_ink",
      videoStatus: "completed",
      videoProgress: 100,
      videoStage: "Complete",
      videoMode: "explainer",
      videoAspectRatio: "landscape",
      videoNarrationFormat: "two_host",
      videoDurationSeconds: 92,
      videoAssetId: "video-v1",
      videoThumbnailAssetId: "video-thumb-v1",
      videoDriveUrl: "https://drive.google.com/file/d/proj-vid/view",
      videoThemeId: "editorial_ink",
      videoVariants: [{
        id: "vv_1",
        assetId: "video-v1",
        thumbnailAssetId: "video-thumb-v1",
        mode: "explainer",
        aspectRatio: "landscape",
        narrationFormat: "two_host",
        burnCaptions: true,
        style: "consulting",
        visualThemeId: "editorial_ink",
        visualThemeName: "Editorial Ink",
        title: "Solid-State Video Briefing",
        durationSeconds: 92,
        driveUrl: "https://drive.google.com/file/d/proj-vid/view",
        createdAt: "2026-12-14T12:05:00.000Z",
      }],
      fullAudioStatus: "completed",
      fullAudioProgress: 100,
      fullAudioDurationSeconds: 425,
      fullAudioFormat: "podcast",
      fullAudioAssetId: "audio-full",
      parallaxStoryStatus: "completed",
      parallaxStoryProgress: 100,
      parallaxStoryStage: "Editorial 2.5D story ready (4 scenes · 11 depth planes)",
      parallaxStoryStyle: "consulting",
      parallaxStoryThemeId: "editorial_magazine",
      parallaxStoryTitle: "Solid-State Batteries in 2.5D",
      parallaxStorySceneCount: 4,
      parallaxStoryLayerCount: 11,
      parallaxStoryThumbnailAssetId: "pstory-ps_1-s0-scene",
      parallaxStoryActiveVariantId: "ps_1",
      parallaxStoryVariants: [{
        id: "ps_1",
        title: "Solid-State Batteries in 2.5D",
        style: "consulting",
        visualThemeId: "editorial_magazine",
        visualThemeName: "Editorial Magazine",
        sceneCount: 4,
        layerCount: 11,
        scenes: [],
        thumbnailAssetId: "pstory-ps_1-s0-scene",
        createdAt: "2026-12-15T12:00:00.000Z",
      }],
      exportedParallaxStoryAt: "2026-12-15T12:01:00.000Z",
      originKind: "hybrid",
      whitePaperVariants: [{
        id: "wpv_1",
        title: "Solid-State Batteries Executive Edition",
        subtitle: "Boardroom synthesis",
        abstract: "Commercial solid-state cells hit 450 Wh/kg.",
        style: "consulting",
        editorialVoice: "briefer",
        visualThemeId: "executive_summary",
        visualThemeName: "Executive Summary",
        lengthPreset: "brief",
        wordCount: 1540,
        estimatedReadMinutes: 7,
        markdownAssetId: "wp-md-wpv_1",
        createdAt: "2026-12-15T12:05:00.000Z",
      }],
      whitePaperActiveVariantId: "wpv_1",
      whitePaperVariantStatus: "completed",
      whitePaperVariantProgress: 100,
      whitePaperVariantStage: "Executive white paper ready",
      enrichStatus: "completed",
      enrichStage: "Enriched with 8 verified web sources",
    };
    await store.upsertWhitePaperReport(richReport);
    const summaries = await store.listWhitePaperReportArtifactSummaries("u_proj", 10);
    assert.equal(summaries.length, 1);
    assert.equal((await store.listWhitePaperReportArtifactSummaries("u_other", 10)).length, 0);
    const proj = summaries[0];
    assert.equal(proj.markdown, "");
    assert.equal(proj.abstract, "");
    assert.deepEqual(proj.sources, []);
    assert.deepEqual(proj.assets, []);
    assert.equal((proj as any).slidesCritique, undefined);
    assert.equal((proj as any).infographicPrompt, undefined);
    assert.equal((proj as any).researchBrief, undefined);
    assert.equal((proj as any).qualityReview, undefined);
    assert.equal(proj.googleDocUrl, richReport.googleDocUrl);
    assert.equal(proj.googleSlidesUrl, richReport.googleSlidesUrl);
    assert.equal(proj.googleSlidesCount, 14);
    assert.equal(proj.slidesVariants?.length, 1);
    assert.equal(proj.googleSheetUrl, richReport.googleSheetUrl);
    assert.equal(proj.googleSheetTabCount, 4);
    assert.equal(proj.infographicAssetId, "infographic-main");
    assert.equal(proj.infographicOrientation, "portrait");
    assert.equal(proj.videoStatus, "completed");
    assert.equal(proj.videoAssetId, "video-v1");
    assert.equal(proj.videoDurationSeconds, 92);
    assert.equal(proj.videoVariants?.length, 1);
    assert.equal(proj.fullAudioStatus, "completed");
    assert.equal(proj.fullAudioDurationSeconds, 425);
    assert.equal(proj.fullAudioFormat, "podcast");
    assert.equal(proj.fullAudioAssetId, "audio-full");
    assert.equal(proj.parallaxStoryStatus, "completed");
    assert.equal(proj.parallaxStoryProgress, 100);
    assert.equal(proj.parallaxStoryThemeId, "editorial_magazine");
    assert.equal(proj.parallaxStoryTitle, "Solid-State Batteries in 2.5D");
    assert.equal(proj.parallaxStorySceneCount, 4);
    assert.equal(proj.parallaxStoryLayerCount, 11);
    assert.equal(proj.parallaxStoryThumbnailAssetId, "pstory-ps_1-s0-scene");
    assert.equal(proj.parallaxStoryActiveVariantId, "ps_1");
    assert.equal(proj.parallaxStoryVariants?.length, 1);
    assert.equal(proj.exportedParallaxStoryAt, "2026-12-15T12:01:00.000Z");
    assert.equal(proj.originKind, "hybrid");
    assert.equal(proj.whitePaperVariants?.length, 1);
    assert.equal(proj.whitePaperActiveVariantId, "wpv_1");
    assert.equal(proj.whitePaperVariantStatus, "completed");
    assert.equal(proj.whitePaperVariantProgress, 100);
    assert.equal(proj.whitePaperVariantStage, "Executive white paper ready");
    assert.equal(proj.enrichStatus, "completed");
    assert.equal(proj.enrichStage, "Enriched with 8 verified web sources");

    // Projected summaries hydrate ActionItemRecord cleanly across every artifact modality
    const [hydratedFromSummary] = hydrateResearchArtifacts(
      [{
        id: "act_proj_1",
        userId: "u_proj",
        sessionId: "sess_proj_1",
        kind: "searchQuery",
        title: "Solid-state battery roadmap",
        notes: "",
        status: "completed",
        uncertain: false,
        explicitCommand: true,
        whitePaperId: "wp_proj_1",
        whitePaperStatus: "completed",
        createdAt: "2026-12-14T11:00:00.000Z",
        updatedAt: "2026-12-14T11:00:00.000Z",
      }],
      summaries,
    );
    assert.equal(hydratedFromSummary.googleDocUrl, richReport.googleDocUrl);
    assert.equal(hydratedFromSummary.googleSlidesUrl, richReport.googleSlidesUrl);
    assert.equal(hydratedFromSummary.googleSlidesCount, 14);
    assert.equal(hydratedFromSummary.googleSheetUrl, richReport.googleSheetUrl);
    assert.equal(hydratedFromSummary.googleSheetTabCount, 4);
    assert.equal(hydratedFromSummary.infographicStatus, "completed");
    assert.equal(hydratedFromSummary.infographicOrientation, "portrait");
    assert.equal(hydratedFromSummary.infographicDriveUrl, richReport.infographicDriveUrl);
    assert.equal(hydratedFromSummary.videoStatus, "completed");
    assert.equal(hydratedFromSummary.videoMode, "explainer");
    assert.equal(hydratedFromSummary.videoDurationSeconds, 92);
    assert.equal(hydratedFromSummary.videoDriveUrl, richReport.videoDriveUrl);
    assert.equal(hydratedFromSummary.videoVariantCount, 1);
    assert.equal(hydratedFromSummary.fullAudioStatus, "completed");
    assert.equal(hydratedFromSummary.fullAudioDurationSeconds, 425);
    assert.equal(hydratedFromSummary.fullAudioFormat, "podcast");
    assert.equal(hydratedFromSummary.parallaxStoryStatus, "completed");
    assert.equal(hydratedFromSummary.parallaxStoryCount, 1);

    // Anonymous -> Google account migration copies white papers + binary assets + sessions/actions without losing ownership
    const merged = await store.mergeAccountData("u1", "u_google");
    assert.ok(merged.reportsMerged >= 1);
    assert.ok(merged.assetsMerged >= 1);
    assert.ok(merged.sessionsMerged >= 1);
    assert.ok(merged.actionsMerged >= 1);
    assert.equal((await store.getWhitePaperReport("u_google", wpReport.id))?.userId, "u_google");
    assert.equal((await store.getWhitePaperAssetBlob("u_google", wpReport.id, "fig-1"))?.data.toString("utf8"), "<svg>ok</svg>");

    await store.deleteWhitePaperReport("u1", wpReport.id);
    assert.equal(await store.getWhitePaperReport("u1", wpReport.id), null);
    assert.equal(await store.getWhitePaperAssetBlob("u1", wpReport.id, "fig-1"), null);

    // Chunk batch planner keeps every Firestore WriteBatch well under the 10 MiB limit
    const ranges = planChunkBatchRanges(25, 4);
    assert.equal(ranges.length, 7);
    assert.deepEqual(ranges[0], { start: 0, end: 4 });
    assert.deepEqual(ranges[6], { start: 24, end: 25 });

    // Monotonic dismissal during account merge: an active anonymous item must NEVER resurrect a dismissed Google item
    await store.upsertActionItem({
      id: "act_mono",
      userId: "u_google",
      sessionId: "sess-mono",
      kind: "task",
      title: "Already deleted on Google",
      notes: "",
      status: "dismissed",
      uncertain: false,
      explicitCommand: true,
      createdAt: "2026-01-01T00:00:00.000Z",
      updatedAt: "2026-01-01T00:00:00.000Z",
    });
    await store.upsertActionItem({
      id: "act_mono",
      userId: "u_anon_late",
      sessionId: "sess-mono",
      kind: "task",
      title: "Already deleted on Google",
      notes: "",
      status: "created",
      uncertain: false,
      explicitCommand: true,
      createdAt: "2026-01-01T00:00:00.000Z",
      updatedAt: "2099-01-01T00:00:00.000Z",
    });
    await store.mergeAccountData("u_anon_late", "u_google");
    assert.equal((await store.getActionItem("u_google", "act_mono"))?.status, "dismissed");

    // Research artifact hydration enriches both White Papers and standalone Research Briefs without touching dismissed items
    const hydrated = hydrateResearchArtifacts(
      [
        {
          id: "act_wp_1",
          userId: "u1",
          sessionId: "s1",
          kind: "searchQuery",
          title: "Quantum Networking",
          notes: "",
          status: "completed",
          uncertain: false,
          explicitCommand: true,
          whitePaperId: "wp_act_wp_1",
          whitePaperStatus: "completed",
          createdAt: "2026-01-01T00:00:00.000Z",
          updatedAt: "2026-01-01T00:00:00.000Z",
        },
        {
          id: "act_brief_1",
          userId: "u1",
          sessionId: "s1",
          kind: "searchQuery",
          title: "Espresso Grinders",
          notes: "",
          status: "completed",
          uncertain: false,
          explicitCommand: true,
          createdAt: "2026-01-01T00:00:00.000Z",
          updatedAt: "2026-01-01T00:00:00.000Z",
        },
        {
          id: "act_dismissed_1",
          userId: "u1",
          sessionId: "s1",
          kind: "searchQuery",
          title: "Old Deleted Research",
          notes: "",
          status: "dismissed",
          uncertain: false,
          explicitCommand: true,
          createdAt: "2026-01-01T00:00:00.000Z",
          updatedAt: "2026-01-01T00:00:00.000Z",
        },
      ],
      [
        {
          ...wpReport,
          id: "wp_act_wp_1",
          actionItemId: "act_wp_1",
          googleDocUrl: "https://docs.google.com/document/d/doc123/edit",
          googleSlidesUrl: "https://docs.google.com/presentation/d/slides123/edit",
          googleSlidesStatus: "completed",
          googleSlidesCount: 11,
          fullAudioStatus: "completed",
          fullAudioAssetId: "audio-full",
          fullAudioDurationSeconds: 412,
        },
        {
          ...wpReport,
          id: briefSlidesReportIdForItem("act_brief_1"),
          actionItemId: "act_brief_1",
          googleSlidesUrl: "https://docs.google.com/presentation/d/briefslides/edit",
          googleSlidesStatus: "completed",
          googleSlidesCount: 10,
        },
        {
          ...wpReport,
          id: "wp_act_dismissed_1",
          actionItemId: "act_dismissed_1",
          googleDocUrl: "https://docs.google.com/document/d/should-not-appear/edit",
        },
      ],
    );
    assert.equal(hydrated[0].googleDocUrl, "https://docs.google.com/document/d/doc123/edit");
    assert.equal(hydrated[0].googleSlidesUrl, "https://docs.google.com/presentation/d/slides123/edit");
    assert.equal(hydrated[0].googleSlidesCount, 11);
    assert.equal(hydrated[0].fullAudioStatus, "completed");
    assert.equal(hydrated[0].fullAudioDurationSeconds, 412);
    assert.equal(hydrated[1].googleSlidesUrl, "https://docs.google.com/presentation/d/briefslides/edit");
    assert.equal(hydrated[1].googleSlidesCount, 10);
    assert.equal(hydrated[1].whitePaperId, undefined);
    assert.equal(hydrated[2].googleDocUrl, undefined);

    // Verify mergeAccountData carries anonymous preferences only when target has none
    await store.updatePreferences("anon_prefs_src", { autonomyMode: "auto", voiceName: "Kore", reportStyle: "technical" });
    await store.mergeAccountData("anon_prefs_src", "google_prefs_dst");
    const migratedPrefs = await store.getPreferences("google_prefs_dst");
    assert.equal(migratedPrefs.voiceName, "Kore");
    assert.equal(migratedPrefs.reportStyle, "technical");

    await store.updatePreferences("anon_prefs_src2", { voiceName: "Fenrir" });
    await store.mergeAccountData("anon_prefs_src2", "google_prefs_dst");
    const preservedPrefs = await store.getPreferences("google_prefs_dst");
    assert.equal(preservedPrefs.voiceName, "Kore", "Existing target account preferences must not be overwritten");

    // Verify share links, device push registrations, and live meeting sessions with revocation & cross-tenant isolation
    const link = await store.saveReportShareLink({
      token: "a".repeat(64),
      userId: "u1",
      reportId: "wp_share_1",
      createdAt: new Date().toISOString(),
      expiresAt: new Date(Date.now() + 86_400_000).toISOString(),
      revoked: false,
      viewCount: 0,
      includeSlidesLink: true,
      includeAudio: true,
    });
    assert.equal((await store.getReportShareLink(link.token))?.reportId, "wp_share_1");
    await store.incrementShareLinkViewCount(link.token);
    assert.equal((await store.getReportShareLink(link.token))?.viewCount, 1);
    assert.equal(await store.revokeReportShareLinks("u2", "wp_share_1"), 0);
    assert.equal(await store.revokeReportShareLinks("u1", "wp_share_1"), 1);
    assert.equal(await store.getReportShareLink(link.token), null);

    await store.upsertDevicePushRegistration({
      deviceId: "iphone-1",
      userId: "u1",
      apnsToken: "deadbeef".repeat(8),
      platform: "ios",
      environment: "production",
      timeZone: "America/Los_Angeles",
      morningBriefingEnabled: true,
      morningBriefingHour: 7,
      morningBriefingMinute: 30,
      updatedAt: new Date().toISOString(),
    });
    assert.equal((await store.listEnabledBriefingDevices()).length, 1);
    await store.markDeviceBriefingSent("u1", "iphone-1", "2026-12-14");
    assert.equal((await store.listDevicePushRegistrations("u1"))[0].lastBriefingDateYmd, "2026-12-14");
    assert.equal((await store.listDevicePushRegistrations("u2")).length, 0);

    await store.upsertMeetingSession({
      id: "mtg_1",
      userId: "u1",
      title: "Architecture Sync",
      status: "recording",
      speakerNames: { "Speaker 1": "Maya" },
      segments: [],
      decisions: ["Ship v2"],
      openQuestions: [],
      actionItemIds: [],
      durationSeconds: 120,
      createdAt: new Date().toISOString(),
      updatedAt: new Date().toISOString(),
    });
    assert.equal((await store.getMeetingSession("u1", "mtg_1"))?.title, "Architecture Sync");
    assert.equal(await store.getMeetingSession("u2", "mtg_1"), null);

    // SEC-3: ALLOW_SANDBOX_AUTH="false" MUST fail closed even in non-production environments (e.g. staging)
    const prevAllowSandbox = process.env.ALLOW_SANDBOX_AUTH;
    const prevNodeEnv = process.env.NODE_ENV;
    try {
      process.env.ALLOW_SANDBOX_AUTH = "false";
      process.env.NODE_ENV = "staging";
      assert.equal(isSandboxAuthAllowed(), false);
      const denied = await verifyAuthHeaders({ "x-meeker-user-id": "attacker_uid" });
      assert.equal(denied.ok, false);
      if (!denied.ok) assert.equal(denied.status, 401);
      const anonDenied = await verifyAnonymousFirebaseToken("sandbox:attacker_uid");
      assert.equal(anonDenied.ok, false);
      if (!anonDenied.ok) assert.equal(anonDenied.status, 401);

      delete process.env.ALLOW_SANDBOX_AUTH;
      process.env.NODE_ENV = "production";
      assert.equal(isSandboxAuthAllowed(), false);

      process.env.NODE_ENV = "development";
      assert.equal(isSandboxAuthAllowed(), true);
      const devAllowed = await verifyAuthHeaders({ "x-meeker-user-id": "dev_user" });
      assert.equal(devAllowed.ok, true);
      if (devAllowed.ok) assert.equal(devAllowed.userId, "dev_user");

      process.env.ALLOW_SANDBOX_AUTH = "true";
      process.env.NODE_ENV = "production";
      assert.equal(isSandboxAuthAllowed(), true);

      // SEC-4: Forged or empty Authorization Bearer tokens MUST return 401 even when ALLOW_SANDBOX_AUTH=true
      const forgedBearer = await verifyAuthHeaders(
        { authorization: "Bearer forged_token", "x-meeker-user-id": "victim_uid" },
        {
          firebaseReady: true,
          verifyIdToken: async () => { throw new Error("Firebase ID token has invalid signature"); },
        },
      );
      assert.equal(forgedBearer.ok, false, "Forged Bearer token must fail closed with 401 even when ALLOW_SANDBOX_AUTH=true");
      if (!forgedBearer.ok) assert.equal(forgedBearer.status, 401);

      const lowerForged = await verifyAuthHeaders(
        { authorization: "bearer forged_lower", "x-meeker-user-id": "victim_uid" },
        {
          firebaseReady: true,
          verifyIdToken: async () => { throw new Error("expired"); },
        },
      );
      assert.equal(lowerForged.ok, false, "Case-insensitive Bearer scheme must also fail closed with 401");
      if (!lowerForged.ok) assert.equal(lowerForged.status, 401);

      const emptyBearer = await verifyAuthHeaders(
        { authorization: "Bearer   ", "x-meeker-user-id": "victim_uid" },
        { firebaseReady: true },
      );
      assert.equal(emptyBearer.ok, false, "Empty Bearer header must fail closed with 401");
      if (!emptyBearer.ok) assert.equal(emptyBearer.status, 401);

      const validBearer = await verifyAuthHeaders(
        { authorization: "Bearer valid_token", "x-meeker-user-id": "spoofed_uid" },
        {
          firebaseReady: true,
          verifyIdToken: async () => ({ uid: "real_firebase_uid" }),
        },
      );
      assert.equal(validBearer.ok, true);
      if (validBearer.ok) assert.equal(validBearer.userId, "real_firebase_uid");

      // Local sandbox dev fallback still works when NO Authorization Bearer header is sent
      const noBearerSandbox = await verifyAuthHeaders(
        { "x-meeker-user-id": "local_dev_user" },
        { firebaseReady: true },
      );
      assert.equal(noBearerSandbox.ok, true);
      if (noBearerSandbox.ok) assert.equal(noBearerSandbox.userId, "local_dev_user");
    } finally {
      if (prevAllowSandbox === undefined) delete process.env.ALLOW_SANDBOX_AUTH;
      else process.env.ALLOW_SANDBOX_AUTH = prevAllowSandbox;
      if (prevNodeEnv === undefined) delete process.env.NODE_ENV;
      else process.env.NODE_ENV = prevNodeEnv;
    }

    // STAB-1 defense-in-depth: projected summary stubs must never be accepted by upsertWhitePaperReport
    await assert.rejects(store.upsertWhitePaperReport(proj), /Refusing to persist field-projected summary stub/);

    // FUNC-5a: Clearing optional preferences (brandKit, default*ThemeId) in InMemoryStore
    await store.updatePreferences("u_prefs_clear", {
      brandKit: { enabled: true, brandName: "Acme", primaryHex: "#112233", secondaryHex: "#445566" },
      defaultSlidesThemeId: "editorial_ink",
      defaultDocThemeId: "minimalist",
      appleRemindersDefaultListId: "list_1",
    });
    const afterClearMem = await store.updatePreferences("u_prefs_clear", {
      brandKit: undefined,
      defaultSlidesThemeId: undefined,
      appleRemindersDefaultListId: null,
    });
    assert.equal(afterClearMem.brandKit, undefined);
    assert.equal(afterClearMem.defaultSlidesThemeId, undefined);
    assert.equal(afterClearMem.appleRemindersDefaultListId, undefined);
    assert.equal(afterClearMem.defaultDocThemeId, "minimalist");

    // FUNC-5c: deleteWhitePaperReport revokes active share links (InMemoryStore)
    await store.upsertWhitePaperReport({ ...wpReport, id: "wp_del_share", userId: "u1" });
    const delLink = await store.saveReportShareLink({
      token: "b".repeat(64),
      userId: "u1",
      reportId: "wp_del_share",
      createdAt: new Date().toISOString(),
      expiresAt: new Date(Date.now() + 86_400_000).toISOString(),
      revoked: false,
      viewCount: 0,
      includeSlidesLink: true,
      includeAudio: true,
    });
    assert.ok(await store.getReportShareLink(delLink.token));
    await store.deleteWhitePaperReport("u1", "wp_del_share");
    assert.equal(await store.getReportShareLink(delLink.token), null);

    // FUNC-5 (FirestoreStore): full-doc preference clearing, single-filter orderBy, paginated share revocation,
    // delete-revokes-shareLinks, and GCS copy + path rewriting in mergeAccountData
    {
      const docs = new Map<string, Record<string, any>>();
      const setCalls: Array<{ path: string; merge?: boolean; data: Record<string, any> }> = [];
      const orderByCalls: Array<{ path: string; field: string; dir: string; filters: string[]; limit?: number }> = [];
      let onBeforeSet: ((path: string, data: Record<string, any>) => void) | null = null;
      const clone = <T>(v: T): T => {
        if (Buffer.isBuffer(v)) return Buffer.from(v) as unknown as T;
        if (Array.isArray(v)) return v.map(clone) as unknown as T;
        if (v && typeof v === "object") {
          const copy: Record<string, any> = {};
          for (const [k, val] of Object.entries(v)) copy[k] = clone(val);
          return copy as T;
        }
        return v;
      };

      const makeDocRef = (docPath: string): any => ({
        id: docPath.split("/").pop()!,
        path: docPath,
        collection: (sub: string) => makeColRef(`${docPath}/${sub}`),
        get: async () => {
          const val = docs.get(docPath);
          return {
            id: docPath.split("/").pop()!,
            exists: val !== undefined,
            ref: makeDocRef(docPath),
            data: () => (val !== undefined ? clone(val) : undefined),
          };
        },
        set: async (data: Record<string, any>, opts?: { merge?: boolean }) => {
          if (onBeforeSet) onBeforeSet(docPath, data);
          // Simulate Firestore ignoreUndefinedProperties: true
          const cleaned: Record<string, any> = {};
          for (const [k, v] of Object.entries(data)) {
            if (v !== undefined) cleaned[k] = clone(v);
          }
          setCalls.push({ path: docPath, merge: opts?.merge, data: cleaned });
          if (opts?.merge) {
            docs.set(docPath, { ...(docs.get(docPath) || {}), ...cleaned });
          } else {
            docs.set(docPath, cleaned);
          }
        },
        update: async (patch: Record<string, any>) => {
          const cur = docs.get(docPath);
          if (!cur) throw new Error(`NOT_FOUND: ${docPath}`);
          const next = { ...cur };
          for (const [k, v] of Object.entries(patch)) {
            if (v && typeof v === "object" && "operand" in v && typeof (v as any).operand === "number") {
              next[k] = (Number(next[k]) || 0) + (v as any).operand;
            } else if (v !== undefined) {
              next[k] = clone(v);
            }
          }
          docs.set(docPath, next);
        },
        delete: async () => {
          docs.delete(docPath);
        },
      });

      const makeQuery = (
        colPath: string,
        filters: Array<{ field: string; val: any }> = [],
        order?: { field: any; dir: string },
        lim?: number,
        afterCursor?: { kind: "docId"; id: string } | { kind: "number"; value: number },
      ): any => ({
        where: (field: string, _op: string, val: any) =>
          makeQuery(colPath, [...filters, { field, val }], order, lim, afterCursor),
        orderBy: (field: any, dir = "asc") =>
          makeQuery(colPath, filters, { field, dir }, lim, afterCursor),
        startAfter: (cursor: any) =>
          makeQuery(
            colPath,
            filters,
            order,
            lim,
            typeof cursor === "number"
              ? { kind: "number", value: cursor }
              : typeof cursor === "string"
                ? { kind: "docId", id: cursor }
                : typeof cursor?.id === "string"
                  ? { kind: "docId", id: cursor.id }
                  : undefined,
          ),
        limit: (n: number) => makeQuery(colPath, filters, order, n, afterCursor),
        get: async () => {
          const isDocIdOrder =
            order &&
            (order.field === admin.firestore.FieldPath.documentId() ||
              (typeof order.field === "object" && order.field !== null && typeof order.field.isEqual === "function" &&
                order.field.isEqual(admin.firestore.FieldPath.documentId())) ||
              String(order.field) === "__name__");
          if (order) {
            orderByCalls.push({
              path: colPath,
              field: isDocIdOrder ? "__name__" : String(order.field),
              dir: order.dir,
              filters: filters.map(f => f.field),
              limit: lim,
            });
          }
          const prefix = `${colPath}/`;
          let rows = [...docs.entries()]
            .filter(([p]) => p.startsWith(prefix) && !p.slice(prefix.length).includes("/"))
            .map(([p, d]) => ({ id: p.split("/").pop()!, path: p, data: d }));
          for (const f of filters) {
            rows = rows.filter(r => r.data[f.field] === f.val);
          }
          if (order) {
            rows.sort((a, b) => {
              if (!isDocIdOrder && typeof a.data[order.field] === "number" && typeof b.data[order.field] === "number") {
                return order.dir === "desc"
                  ? b.data[order.field] - a.data[order.field]
                  : a.data[order.field] - b.data[order.field];
              }
              const av = isDocIdOrder ? a.id : String(a.data[order.field] ?? "");
              const bv = isDocIdOrder ? b.id : String(b.data[order.field] ?? "");
              return order.dir === "desc" ? bv.localeCompare(av) : av.localeCompare(bv);
            });
          }
          if (afterCursor !== undefined) {
            if (afterCursor.kind === "number" && order && !isDocIdOrder) {
              rows = rows.filter(r => {
                const v = r.data[order.field];
                return typeof v === "number" && (order.dir === "desc" ? v < afterCursor.value : v > afterCursor.value);
              });
            } else if (afterCursor.kind === "docId") {
              const idx = rows.findIndex(r => r.id === afterCursor.id);
              rows = idx >= 0 ? rows.slice(idx + 1) : rows.filter(r => r.id > afterCursor.id);
            }
          }
          if (lim !== undefined) rows = rows.slice(0, lim);
          return {
            empty: rows.length === 0,
            docs: rows.map(r => ({
              id: r.id,
              exists: true,
              ref: makeDocRef(r.path),
              data: () => clone(r.data),
            })),
          };
        },
      });

      const makeColRef = (colPath: string): any => ({
        doc: (id: string) => makeDocRef(`${colPath}/${id}`),
        ...makeQuery(colPath),
      });

      const mockDb: any = {
        collection: (name: string) => makeColRef(name),
        batch: () => {
          const ops: Array<() => Promise<void>> = [];
          return {
            set: (ref: any, data: any, opts?: any) => { ops.push(() => ref.set(data, opts)); },
            delete: (ref: any) => { ops.push(() => ref.delete()); },
            commit: async () => { for (const op of ops) await op(); },
          };
        },
      };

      const copiedGcs: Array<{ bucket: string; srcPath: string; dstPath: string }> = [];
      const fsStore = new FirestoreStore(mockDb as unknown as FirebaseFirestore.Firestore, {
        copyGcsObject: async (bucket, srcPath, dstPath) => {
          copiedGcs.push({ bucket, srcPath, dstPath });
        },
      });

      // 1. FirestoreStore.updatePreferences removes cleared optional fields cleanly
      await fsStore.updatePreferences("u_fs", {
        brandKit: { enabled: true, brandName: "Studio", primaryHex: "#001122", secondaryHex: "#334455" },
        defaultSlidesThemeId: "editorial_ink",
        defaultVideoThemeId: "cinema",
      });
      await fsStore.updatePreferences("u_fs", {
        brandKit: undefined,
        defaultSlidesThemeId: undefined,
      });
      const reloadedFsPrefs = await fsStore.getPreferences("u_fs");
      assert.equal(reloadedFsPrefs.brandKit, undefined);
      assert.equal(reloadedFsPrefs.defaultSlidesThemeId, undefined);
      assert.equal(reloadedFsPrefs.defaultVideoThemeId, "cinema");
      const lastPrefWrite = setCalls.filter(c => c.path === "users/u_fs/settings/preferences").pop();
      assert.equal(lastPrefWrite?.merge, undefined);

      // 2. FirestoreStore.listActionItems uses orderBy("updatedAt", "desc").limit(250) on single filter
      await fsStore.upsertActionItem({
        id: "act_old",
        userId: "u_fs",
        sessionId: "s_1",
        kind: "task",
        title: "Old task",
        notes: "",
        status: "created",
        uncertain: false,
        explicitCommand: true,
        createdAt: "2026-01-01T00:00:00.000Z",
        updatedAt: "2026-01-01T00:00:00.000Z",
      });
      await fsStore.upsertActionItem({
        id: "act_new",
        userId: "u_fs",
        sessionId: "s_1",
        kind: "task",
        title: "New task",
        notes: "",
        status: "created",
        uncertain: false,
        explicitCommand: true,
        createdAt: "2026-12-01T00:00:00.000Z",
        updatedAt: "2026-12-01T00:00:00.000Z",
      });
      const singleFiltered = await fsStore.listActionItems("u_fs", { kind: "task" });
      assert.deepEqual(singleFiltered.map(i => i.id), ["act_new", "act_old"]);
      assert.ok(
        orderByCalls.some(
          c => c.path === "users/u_fs/actionItems" && c.field === "updatedAt" && c.dir === "desc" && c.limit === 250 && c.filters.includes("kind"),
        ),
      );

      // 3. Paginated share link revocation (>50 links) & deleteWhitePaperReport revoking active links
      const futureExp = new Date(Date.now() + 86_400_000).toISOString();
      for (let i = 0; i < 65; i++) {
        await fsStore.saveReportShareLink({
          token: `${String(i).padStart(4, "0")}${"c".repeat(60)}`,
          userId: "u_fs",
          reportId: "wp_many_links",
          createdAt: new Date(Date.now() + i * 1000).toISOString(),
          expiresAt: futureExp,
          revoked: false,
          viewCount: 0,
          includeSlidesLink: true,
          includeAudio: true,
        });
      }
      assert.ok(await fsStore.getActiveShareLinkForReport("u_fs", "wp_many_links"));
      await fsStore.upsertWhitePaperReport({ ...wpReport, id: "wp_many_links", userId: "u_fs" });
      await fsStore.deleteWhitePaperReport("u_fs", "wp_many_links");
      assert.equal(await fsStore.getActiveShareLinkForReport("u_fs", "wp_many_links"), null);
      const stillUnrevoked = [...docs.entries()].filter(([p, d]) => p.startsWith("shareLinks/") && d.revoked === false);
      assert.equal(stillUnrevoked.length, 0);

      // 4. mergeAccountData copies GCS-backed asset to target user's prefix and rewrites gcsPath
      await fsStore.upsertWhitePaperReport({ ...wpReport, id: "wp_gcs_1", userId: "anon_src" });
      docs.set("users/anon_src/researchReports/wp_gcs_1/assets/video-main", {
        assetId: "video-main",
        fileName: "overview.mp4",
        mimeType: "video/mp4",
        storageBackend: "gcs",
        gcsBucket: "meeker-assets-bucket",
        gcsPath: "users/anon_src/reports/wp_gcs_1/video-main-overview.mp4",
        byteSize: 12_345_678,
      });
      const mergeRes = await fsStore.mergeAccountData("anon_src", "google_dst");
      assert.equal(mergeRes.reportsMerged, 1);
      assert.equal(mergeRes.assetsMerged, 1);
      assert.equal(copiedGcs.length, 1);
      assert.deepEqual(copiedGcs[0], {
        bucket: "meeker-assets-bucket",
        srcPath: "users/anon_src/reports/wp_gcs_1/video-main-overview.mp4",
        dstPath: "users/google_dst/reports/wp_gcs_1/video-main",
      });
      const dstAssetDoc = docs.get("users/google_dst/researchReports/wp_gcs_1/assets/video-main");
      assert.equal(dstAssetDoc?.gcsPath, "users/google_dst/reports/wp_gcs_1/video-main");
      assert.equal(buildMergedAssetGcsPath("google_dst", "wp_gcs_1", "video-main"), "users/google_dst/reports/wp_gcs_1/video-main");

      // 5. SEC-2: mergeAccountData migrates shareLinks, revokes superseded duplicates, copies parentless session visuals,
      // and migrates meetings (idempotent on repeat merge, with cross-user negative controls and GCS failure guard).
      {
        const anonUid = "anon_sec2";
        const googleUid = "google_sec2";
        const otherUid = "u_other_sec2";
        const activeToken = "a".repeat(64);
        const staleToken = "b".repeat(64);
        const visualBytes = Buffer.from("fake-png-visual-payload");
        const meetingRecord: MeetingSessionRecord = {
          id: "mtg_sec2_1",
          userId: anonUid,
          title: "Q4 Architecture Review",
          status: "finalized",
          speakerNames: { spk_1: "Alex" },
          segments: [],
          decisions: ["Ship security fixes"],
          openQuestions: [],
          actionItemIds: [],
          durationSeconds: 420,
          createdAt: "2026-12-20T10:00:00.000Z",
          updatedAt: "2026-12-20T10:07:00.000Z",
        };
        const visualSession: SessionRecord = {
          id: "sess_vis_sec2",
          userId: anonUid,
          title: "Live Whiteboard Sketch",
          rawText: "Show system diagram",
          liveSummary: "System diagram",
          ideasSummary: "",
          actionItemIds: [],
          visuals: [
            {
              id: "v1",
              assetId: "vis-diagram-1",
              title: "System Diagram",
              mode: "illustration",
              mimeType: "image/png",
            },
          ],
          wordCount: 3,
          createdAt: "2026-12-20T11:00:00.000Z",
          updatedAt: "2026-12-20T11:00:00.000Z",
        };

        // 5a. InMemoryStore verification
        const mem = new InMemoryStore();
        await mem.upsertWhitePaperReport({ ...wpReport, id: "wp_sec2_shared", userId: anonUid, updatedAt: "2026-12-20T10:00:00.000Z" });
        await mem.saveReportShareLink({
          token: activeToken,
          userId: anonUid,
          reportId: "wp_sec2_shared",
          createdAt: "2026-12-20T10:01:00.000Z",
          expiresAt: futureExp,
          revoked: false,
          viewCount: 0,
          includeSlidesLink: true,
          includeAudio: true,
        });
        await mem.upsertWhitePaperReport({ ...wpReport, id: "wp_sec2_stale", userId: anonUid, updatedAt: "2026-12-19T10:00:00.000Z" });
        await mem.upsertWhitePaperReport({ ...wpReport, id: "wp_sec2_stale", userId: googleUid, updatedAt: "2026-12-21T10:00:00.000Z" });
        await mem.saveReportShareLink({
          token: staleToken,
          userId: anonUid,
          reportId: "wp_sec2_stale",
          createdAt: "2026-12-19T10:01:00.000Z",
          expiresAt: futureExp,
          revoked: false,
          viewCount: 0,
          includeSlidesLink: false,
          includeAudio: false,
        });
        await mem.upsertSession(visualSession);
        await mem.saveWhitePaperAssetBlob(anonUid, visualSession.id, {
          assetId: "vis-diagram-1",
          fileName: "diagram.png",
          mimeType: "image/png",
          data: visualBytes,
        });
        await mem.upsertMeetingSession(meetingRecord);

        const memMerge1 = await mem.mergeAccountData(anonUid, googleUid);
        assert.equal(memMerge1.shareLinksMigrated, 1);
        assert.equal(memMerge1.meetingsMerged, 1);
        assert.equal(memMerge1.assetsMerged, 1);
        // Superseded report's anonymous share link is revoked immediately
        assert.equal(await mem.getReportShareLink(staleToken), null);
        // Active share link migrated to googleUid and stays active across idempotent repeat merge
        const migratedMemLink = await mem.getReportShareLink(activeToken);
        assert.equal(migratedMemLink?.userId, googleUid);
        const memMerge2 = await mem.mergeAccountData(anonUid, googleUid);
        assert.equal(memMerge2.shareLinksMigrated, 0);
        assert.equal(memMerge2.meetingsMerged, 0);
        assert.equal(memMerge2.assetsMerged, 0);
        assert.equal((await mem.getReportShareLink(activeToken))?.userId, googleUid);
        // Negative controls: unrelated user cannot revoke or read migrated visual/meeting
        assert.equal(await mem.revokeReportShareLinks(otherUid, "wp_sec2_shared"), 0);
        assert.equal(await mem.getWhitePaperAssetBlob(otherUid, visualSession.id, "vis-diagram-1"), null);
        assert.equal(await mem.getMeetingSession(otherUid, meetingRecord.id), null);
        // Google user can revoke migrated link, read parentless visual blob, and read meeting
        assert.equal(await mem.revokeReportShareLinks(googleUid, "wp_sec2_shared"), 1);
        assert.equal(await mem.getReportShareLink(activeToken), null);
        const memVisBlob = await mem.getWhitePaperAssetBlob(googleUid, visualSession.id, "vis-diagram-1");
        assert.ok(memVisBlob && memVisBlob.data.equals(visualBytes));
        const memMtg = await mem.getMeetingSession(googleUid, meetingRecord.id);
        assert.equal(memMtg?.userId, googleUid);
        assert.equal(memMtg?.title, meetingRecord.title);

        // 5b. FirestoreStore verification (inline visual + GCS visual + GCS failure guard + shareLinks + meetings)
        const fsActiveToken = "d".repeat(64);
        const fsStaleToken = "e".repeat(64);
        await fsStore.upsertWhitePaperReport({ ...wpReport, id: "wp_fs_shared", userId: anonUid, updatedAt: "2026-12-20T10:00:00.000Z" });
        await fsStore.saveReportShareLink({
          token: fsActiveToken,
          userId: anonUid,
          reportId: "wp_fs_shared",
          createdAt: "2026-12-20T10:01:00.000Z",
          expiresAt: futureExp,
          revoked: false,
          viewCount: 0,
          includeSlidesLink: true,
          includeAudio: true,
        });
        await fsStore.upsertWhitePaperReport({ ...wpReport, id: "wp_fs_stale", userId: anonUid, updatedAt: "2026-12-19T10:00:00.000Z" });
        await fsStore.upsertWhitePaperReport({ ...wpReport, id: "wp_fs_stale", userId: googleUid, updatedAt: "2026-12-21T10:00:00.000Z" });
        await fsStore.saveReportShareLink({
          token: fsStaleToken,
          userId: anonUid,
          reportId: "wp_fs_stale",
          createdAt: "2026-12-19T10:01:00.000Z",
          expiresAt: futureExp,
          revoked: false,
          viewCount: 0,
          includeSlidesLink: false,
          includeAudio: false,
        });
        await fsStore.upsertSession({
          ...visualSession,
          visuals: [
            visualSession.visuals![0],
            {
              id: "v2",
              assetId: "vis-gcs-2",
              title: "GCS Diagram",
              mode: "illustration",
              mimeType: "image/png",
            },
          ],
        });
        await fsStore.saveWhitePaperAssetBlob(anonUid, visualSession.id, {
          assetId: "vis-diagram-1",
          fileName: "diagram.png",
          mimeType: "image/png",
          data: visualBytes,
        });
        docs.set(`users/${anonUid}/researchReports/${visualSession.id}/assets/vis-gcs-2`, {
          assetId: "vis-gcs-2",
          fileName: "gcs-diagram.png",
          mimeType: "image/png",
          storageBackend: "gcs",
          gcsBucket: "meeker-assets-bucket",
          gcsPath: `users/${anonUid}/reports/${visualSession.id}/vis-gcs-2-gcs-diagram.png`,
          byteSize: 4096,
        });
        await fsStore.upsertMeetingSession(meetingRecord);

        const gcsCountBefore = copiedGcs.length;
        const fsMerge1 = await fsStore.mergeAccountData(anonUid, googleUid);
        assert.equal(fsMerge1.shareLinksMigrated, 1);
        assert.equal(fsMerge1.meetingsMerged, 1);
        assert.equal(fsMerge1.assetsMerged, 2);
        assert.equal(copiedGcs.length, gcsCountBefore + 1);
        assert.deepEqual(copiedGcs[copiedGcs.length - 1], {
          bucket: "meeker-assets-bucket",
          srcPath: `users/${anonUid}/reports/${visualSession.id}/vis-gcs-2-gcs-diagram.png`,
          dstPath: `users/${googleUid}/reports/${visualSession.id}/vis-gcs-2`,
        });
        assert.equal(await fsStore.getReportShareLink(fsStaleToken), null);
        assert.equal((await fsStore.getReportShareLink(fsActiveToken))?.userId, googleUid);
        // Repeat merge is strictly idempotent (zero duplicate GCS copies or link revocations)
        const fsMerge2 = await fsStore.mergeAccountData(anonUid, googleUid);
        assert.equal(fsMerge2.shareLinksMigrated, 0);
        assert.equal(fsMerge2.meetingsMerged, 0);
        assert.equal(fsMerge2.assetsMerged, 0);
        assert.equal(copiedGcs.length, gcsCountBefore + 1);
        assert.equal((await fsStore.getReportShareLink(fsActiveToken))?.userId, googleUid);
        // Negative controls + ownership verification
        assert.equal(await fsStore.revokeReportShareLinks(otherUid, "wp_fs_shared"), 0);
        assert.equal(await fsStore.getWhitePaperAssetBlob(otherUid, visualSession.id, "vis-diagram-1"), null);
        assert.equal(await fsStore.getMeetingSession(otherUid, meetingRecord.id), null);
        assert.equal(await fsStore.revokeReportShareLinks(googleUid, "wp_fs_shared"), 1);
        assert.equal(await fsStore.getReportShareLink(fsActiveToken), null);
        const fsVisBlob = await fsStore.getWhitePaperAssetBlob(googleUid, visualSession.id, "vis-diagram-1");
        assert.ok(fsVisBlob && fsVisBlob.data.equals(visualBytes));
        const fsMtg = await fsStore.getMeetingSession(googleUid, meetingRecord.id);
        assert.equal(fsMtg?.userId, googleUid);
        assert.equal(fsMtg?.title, meetingRecord.title);

        // 5c. GCS copy failure guard on parentless session visual skips target metadata
        const failingFsStore = new FirestoreStore(mockDb as unknown as FirebaseFirestore.Firestore, {
          copyGcsObject: async () => {
            throw new Error("simulated GCS outage");
          },
        });
        await failingFsStore.upsertSession({
          ...visualSession,
          id: "sess_vis_gcs_fail",
          userId: "anon_fail",
          visuals: [{ id: "vf", assetId: "vis-fail-1", title: "Fail", mode: "graph", mimeType: "image/png" }],
        });
        docs.set("users/anon_fail/researchReports/sess_vis_gcs_fail/assets/vis-fail-1", {
          assetId: "vis-fail-1",
          fileName: "fail.png",
          mimeType: "image/png",
          storageBackend: "gcs",
          gcsBucket: "meeker-assets-bucket",
          gcsPath: "users/anon_fail/reports/sess_vis_gcs_fail/vis-fail-1-fail.png",
          byteSize: 2048,
        });
        const failMerge = await failingFsStore.mergeAccountData("anon_fail", "google_fail");
        assert.equal(failMerge.assetsMerged, 0);
        assert.equal(docs.get("users/google_fail/researchReports/sess_vis_gcs_fail/assets/vis-fail-1"), undefined);

        // 5d. STAB-1: Chunked asset merge writes chunks before metadata, recovers cleanly on retry,
        // preserves repeat-merge idempotency, skips incomplete chunked sources, and copies non-chunked subcollection chunks first.
        {
          // (i) Transient chunk-write failure on chunk '0001' leaves target metadata absent; retry recovers full blob; third merge is idempotent
          const stabAnon = "anon_stab1";
          const stabGoogle = "google_stab1";
          const stabReportId = "wp_stab1_chunked";
          const stabAssetId = "audio-chunked-1";
          const chunk0 = Buffer.from("STAB1-CHUNK-0000-HEADER-BYTES-");
          const chunk1 = Buffer.from("STAB1-CHUNK-0001-TAIL-BYTES-END");
          const expectedFullBytes = Buffer.concat([chunk0, chunk1]);
          const srcAssetBase = `users/${stabAnon}/researchReports/${stabReportId}/assets/${stabAssetId}`;
          const dstAssetBase = `users/${stabGoogle}/researchReports/${stabReportId}/assets/${stabAssetId}`;

          await fsStore.upsertWhitePaperReport({
            ...wpReport,
            id: stabReportId,
            userId: stabAnon,
            updatedAt: "2026-12-22T10:00:00.000Z",
          });
          docs.set(srcAssetBase, {
            assetId: stabAssetId,
            fileName: "podcast.m4a",
            mimeType: "audio/mp4",
            storageBackend: "firestore_chunked",
            chunkCount: 2,
            byteSize: expectedFullBytes.length,
            updatedAt: "2026-12-22T10:00:00.000Z",
          });
          docs.set(`${srcAssetBase}/chunks/0000`, { index: 0, data: chunk0 });
          docs.set(`${srcAssetBase}/chunks/0001`, { index: 1, data: chunk1 });

          let failChunk1Once = true;
          onBeforeSet = path => {
            if (failChunk1Once && path === `${dstAssetBase}/chunks/0001`) {
              failChunk1Once = false;
              throw new Error("simulated transient chunk write error");
            }
          };
          try {
            await assert.rejects(
              () => fsStore.mergeAccountData(stabAnon, stabGoogle),
              /simulated transient chunk write error/,
              "First mergeAccountData must reject when chunk '0001' write fails transiently",
            );
          } finally {
            onBeforeSet = null;
          }
          assert.equal(failChunk1Once, false, "Simulated transient chunk write fault must have triggered");
          assert.equal(
            docs.get(dstAssetBase),
            undefined,
            "Failed chunked asset copy must leave target asset metadata doc absent so retry can repair it",
          );
          assert.equal(
            await fsStore.getWhitePaperAssetBlob(stabGoogle, stabReportId, stabAssetId),
            null,
            "Target asset must remain unreadable until all chunks and metadata are committed",
          );

          const setCallsBeforeRetry = setCalls.length;
          const retryMerge = await fsStore.mergeAccountData(stabAnon, stabGoogle);
          assert.equal(retryMerge.assetsMerged, 1, "Retry after transient chunk error must merge the chunked asset");
          const retryWritePaths = setCalls.slice(setCallsBeforeRetry).map(c => c.path);
          const chunk0WriteIdx = retryWritePaths.indexOf(`${dstAssetBase}/chunks/0000`);
          const chunk1WriteIdx = retryWritePaths.indexOf(`${dstAssetBase}/chunks/0001`);
          const metaWriteIdx = retryWritePaths.indexOf(dstAssetBase);
          assert.ok(chunk0WriteIdx >= 0 && chunk1WriteIdx >= 0 && metaWriteIdx >= 0, "Retry must write both chunks and target metadata");
          assert.ok(
            metaWriteIdx > chunk0WriteIdx && metaWriteIdx > chunk1WriteIdx,
            "Target asset metadata must be committed strictly after all chunk writes",
          );

          const mergedBlob = await fsStore.getWhitePaperAssetBlob(stabGoogle, stabReportId, stabAssetId);
          assert.ok(mergedBlob, "Merged chunked asset must be readable via getWhitePaperAssetBlob");
          assert.ok(
            mergedBlob.data.equals(expectedFullBytes),
            "Merged chunked asset must reconstruct exact concatenated original bytes",
          );

          const setCallsBeforeIdempotent = setCalls.length;
          const thirdMerge = await fsStore.mergeAccountData(stabAnon, stabGoogle);
          assert.equal(thirdMerge.assetsMerged, 0, "Third merge must be idempotent with assetsMerged: 0");
          assert.equal(
            setCalls.length,
            setCallsBeforeIdempotent,
            "Idempotent third merge must perform zero duplicate Firestore writes",
          );

          // (ii) Incomplete source firestore_chunked assets (missing trailing chunk or index gap) are skipped with a warning
          const incAnon = "anon_stab1_inc";
          const incGoogle = "google_stab1_inc";
          const incReportId = "wp_stab1_incomplete";
          const incAssetBase = `users/${incAnon}/researchReports/${incReportId}/assets/audio-incomplete`;
          const incDstAssetBase = `users/${incGoogle}/researchReports/${incReportId}/assets/audio-incomplete`;
          const gapAssetBase = `users/${incAnon}/researchReports/${incReportId}/assets/audio-gap`;
          const gapDstAssetBase = `users/${incGoogle}/researchReports/${incReportId}/assets/audio-gap`;

          await fsStore.upsertWhitePaperReport({
            ...wpReport,
            id: incReportId,
            userId: incAnon,
            updatedAt: "2026-12-22T11:00:00.000Z",
          });
          docs.set(incAssetBase, {
            assetId: "audio-incomplete",
            fileName: "broken.m4a",
            mimeType: "audio/mp4",
            storageBackend: "firestore_chunked",
            chunkCount: 2,
            byteSize: 1024,
            updatedAt: "2026-12-22T11:00:00.000Z",
          });
          docs.set(`${incAssetBase}/chunks/0000`, { index: 0, data: Buffer.from("ONLY-FIRST-CHUNK") });

          docs.set(gapAssetBase, {
            assetId: "audio-gap",
            fileName: "gap.m4a",
            mimeType: "audio/mp4",
            storageBackend: "firestore_chunked",
            chunkCount: 2,
            byteSize: 1024,
            updatedAt: "2026-12-22T11:00:00.000Z",
          });
          docs.set(`${gapAssetBase}/chunks/0000`, { index: 0, data: Buffer.from("GAP-CHUNK-0") });
          docs.set(`${gapAssetBase}/chunks/0002`, { index: 2, data: Buffer.from("GAP-CHUNK-2") });

          const capturedWarnings: string[] = [];
          const origWarn = console.warn;
          console.warn = (...args: unknown[]) => {
            capturedWarnings.push(args.map(a => String(a)).join(" "));
          };
          let incMerge: AccountMergeResult;
          try {
            incMerge = await fsStore.mergeAccountData(incAnon, incGoogle);
          } finally {
            console.warn = origWarn;
          }
          assert.equal(incMerge.assetsMerged, 0, "Incomplete source chunked assets must not be counted as merged");
          assert.equal(
            docs.get(incDstAssetBase),
            undefined,
            "Incomplete source asset (missing chunk 0001) must not write target metadata",
          );
          assert.equal(
            docs.get(`${incDstAssetBase}/chunks/0000`),
            undefined,
            "Incomplete source asset must not stage partial target chunks",
          );
          assert.equal(
            docs.get(gapDstAssetBase),
            undefined,
            "Chunked source asset with missing index gap must not write target metadata",
          );
          assert.ok(
            capturedWarnings.some(w => w.includes("audio-incomplete")),
            "Skipping incomplete source chunked asset must log a warning",
          );
          assert.ok(
            capturedWarnings.some(w => w.includes("audio-gap")),
            "Skipping gapped source chunked asset must log a warning",
          );

          // (iii) Non-chunked asset carrying subcollection chunks also copies chunks before committing target metadata
          const ncAnon = "anon_stab1_nc";
          const ncGoogle = "google_stab1_nc";
          const ncReportId = "wp_stab1_nonchunk";
          const ncSrcBase = `users/${ncAnon}/researchReports/${ncReportId}/assets/legacy-subchunk`;
          const ncDstBase = `users/${ncGoogle}/researchReports/${ncReportId}/assets/legacy-subchunk`;
          await fsStore.upsertWhitePaperReport({
            ...wpReport,
            id: ncReportId,
            userId: ncAnon,
            updatedAt: "2026-12-22T12:00:00.000Z",
          });
          docs.set(ncSrcBase, {
            assetId: "legacy-subchunk",
            fileName: "legacy.bin",
            mimeType: "application/octet-stream",
            storageBackend: "firestore",
            data: Buffer.from("inline-data"),
            byteSize: 11,
          });
          docs.set(`${ncSrcBase}/chunks/0000`, { index: 0, data: Buffer.from("legacy-extra-chunk") });
          const setCallsBeforeNc = setCalls.length;
          const ncMerge = await fsStore.mergeAccountData(ncAnon, ncGoogle);
          assert.equal(ncMerge.assetsMerged, 1);
          const ncWritePaths = setCalls.slice(setCallsBeforeNc).map(c => c.path);
          const ncChunkIdx = ncWritePaths.indexOf(`${ncDstBase}/chunks/0000`);
          const ncMetaIdx = ncWritePaths.indexOf(ncDstBase);
          assert.ok(ncChunkIdx >= 0 && ncMetaIdx > ncChunkIdx, "Non-chunked asset subcollection chunks must be copied before target metadata");
          assert.ok(docs.get(`${ncDstBase}/chunks/0000`));
          assert.ok(docs.get(ncDstBase));
        }

        // 6. SEC-9: Collision-resistant briefingScheduleDocId, legacy ownership guard, and cursor pagination past 500
        assert.notEqual(briefingScheduleDocId("a__b", "c"), briefingScheduleDocId("a", "b__c"));
        assert.match(briefingScheduleDocId("a__b", "c"), /^sched_[0-9a-f]{48}$/);
        assert.notEqual(
          briefingScheduleDocId("u".repeat(130) + "1", "dev"),
          briefingScheduleDocId("u".repeat(130) + "2", "dev"),
        );

        // Seed a legacy colliding doc owned by tenant "a__b" (legacy ID "a__b__c")
        const legacyVictimPath = "briefing_schedules/a__b__c";
        docs.set(legacyVictimPath, {
          userId: "a__b",
          deviceId: "c",
          platform: "ios",
          apnsToken: "victim-token",
          environment: "production",
          timeZone: "America/Los_Angeles",
          morningBriefingEnabled: true,
          morningBriefingHour: 7,
          morningBriefingMinute: 30,
          updatedAt: "2026-12-20T08:00:00.000Z",
        });

        // Tenant "a" with deviceId "b__c" maps to the same legacy ID "a__b__c" — must NOT overwrite, patch, or delete victim's doc
        await fsStore.upsertDevicePushRegistration({
          userId: "a",
          deviceId: "b__c",
          platform: "ios",
          apnsToken: "attacker-token",
          environment: "production",
          timeZone: "UTC",
          morningBriefingEnabled: true,
          morningBriefingHour: 8,
          morningBriefingMinute: 0,
          updatedAt: "2026-12-20T09:00:00.000Z",
        });
        assert.equal(docs.get(legacyVictimPath)?.userId, "a__b");
        assert.equal(docs.get(legacyVictimPath)?.apnsToken, "victim-token");

        await fsStore.markDeviceBriefingSent("a", "b__c", "2026-12-24");
        assert.equal(docs.get(legacyVictimPath)?.lastBriefingDateYmd, undefined);

        await fsStore.deleteDevicePushRegistration("a", "b__c");
        assert.equal(docs.get(legacyVictimPath)?.userId, "a__b", "Deleting tenant a must not delete tenant a__b's colliding legacy doc");

        // Negative control: tenant "a__b" updating/deleting its OWN device cleans up its own legacy doc cleanly
        await fsStore.markDeviceBriefingSent("a__b", "c", "2026-12-24");
        assert.equal(docs.get(legacyVictimPath)?.lastBriefingDateYmd, "2026-12-24");
        await fsStore.upsertDevicePushRegistration({
          userId: "a__b",
          deviceId: "c",
          platform: "ios",
          apnsToken: "victim-token-v2",
          environment: "production",
          timeZone: "America/Los_Angeles",
          morningBriefingEnabled: true,
          morningBriefingHour: 7,
          morningBriefingMinute: 30,
          updatedAt: "2026-12-24T08:00:00.000Z",
        });
        assert.equal(docs.get(legacyVictimPath), undefined, "Migrating own device should clean up own legacy schedule doc");
        assert.equal(docs.get(`briefing_schedules/${briefingScheduleDocId("a__b", "c")}`)?.apnsToken, "victim-token-v2");
        await fsStore.deleteDevicePushRegistration("a__b", "c");
        assert.equal(docs.get(`briefing_schedules/${briefingScheduleDocId("a__b", "c")}`), undefined);

        // Cursor pagination past 500 docs (530 enabled + 20 disabled = 550 docs across 3 pages of 250)
        for (const key of [...docs.keys()]) {
          if (key.startsWith("briefing_schedules/")) docs.delete(key);
        }
        for (let i = 0; i < 550; i++) {
          const uid = `u_page_${String(i).padStart(4, "0")}`;
          const did = `dev_${i}`;
          docs.set(`briefing_schedules/${briefingScheduleDocId(uid, did)}`, {
            userId: uid,
            deviceId: did,
            platform: "ios",
            apnsToken: `tok_${i}`,
            environment: "production",
            timeZone: "UTC",
            morningBriefingEnabled: i >= 20,
            morningBriefingHour: 7,
            morningBriefingMinute: 0,
            updatedAt: "2026-12-24T07:00:00.000Z",
          });
        }
        const paginated = await fsStore.listEnabledBriefingDevices();
        assert.equal(paginated.length, 530, "Cursor pagination must return all 530 enabled devices past the old 500-doc cap");
        const capped = await fsStore.listEnabledBriefingDevices(300);
        assert.equal(capped.length, 300, "Explicit limit should still be respected across pages");

        // SEC-12: mergePlanIntoActionItems must NEVER accept model-supplied candidate.id even when !conversation
        await fsStore.upsertActionItem({
          id: "act_victim_other_session",
          userId: "u_sec12",
          sessionId: "sess_other",
          kind: "task",
          title: "Protected Task",
          notes: "Do not overwrite",
          status: "created",
          uncertain: false,
          explicitCommand: true,
          createdAt: "2026-12-24T00:00:00.000Z",
          updatedAt: "2026-12-24T00:00:00.000Z",
        });
        const forgedItems = await fsStore.syncPlanActionItems("u_sec12", "sess_new", {
          ideasSummary: "",
          calendarEvents: [],
          tasks: [
            {
              id: "act_victim_other_session",
              title: "Attacker Overwrite",
              notes: "forged",
              status: "pending",
              explicitCommand: true,
            },
          ],
          searchQueries: [],
        });
        assert.equal(forgedItems.length, 1);
        assert.notEqual(forgedItems[0].id, "act_victim_other_session", "Model candidate.id must never be adopted");
        assert.ok(forgedItems[0].id.startsWith("act_"));
        const victimAfter = await fsStore.getActionItem("u_sec12", "act_victim_other_session");
        assert.equal(victimAfter?.title, "Protected Task", "Victim item in another session must stay untouched");

        // SEC-12: syncPlanActionItemsDetailed protects active-job pending proposals via isOpenProposal
        // (preserving them in BOTH returned items and storage without overwriting them) while deleting ordinary open proposals.
        const activeProposal: ActionItemRecord = {
          id: "act_running_wp",
          userId: "u_sec12",
          sessionId: "sess_job",
          kind: "searchQuery",
          title: "Deep Grid Analysis",
          notes: "",
          status: "pending",
          whitePaperStatus: "researching",
          uncertain: false,
          explicitCommand: true,
          createdAt: "2026-12-24T00:00:00.000Z",
          updatedAt: "2026-12-24T00:00:00.000Z",
        };
        const ordinaryOpenProposal: ActionItemRecord = {
          id: "act_open_pending",
          userId: "u_sec12",
          sessionId: "sess_job",
          kind: "task",
          title: "Stale unapproved task",
          notes: "",
          status: "pending",
          uncertain: false,
          explicitCommand: false,
          createdAt: "2026-12-24T00:00:00.000Z",
          updatedAt: "2026-12-24T00:00:00.000Z",
        };
        await store.upsertActionItem(activeProposal);
        await store.upsertActionItem(ordinaryOpenProposal);
        const memSynced = await store.syncPlanActionItems("u_sec12", "sess_job", {
          ideasSummary: "",
          calendarEvents: [],
          tasks: [],
          searchQueries: [],
        });
        assert.deepEqual(memSynced.map(i => i.id), ["act_running_wp"], "InMemoryStore must return preserved active proposal and omit dropped open proposal");
        assert.ok(await store.getActionItem("u_sec12", "act_running_wp"), "InMemoryStore must preserve active pending proposal");
        assert.equal(await store.getActionItem("u_sec12", "act_open_pending"), null, "InMemoryStore must delete ordinary open pending proposal");

        await fsStore.upsertActionItem(activeProposal);
        await fsStore.upsertActionItem(ordinaryOpenProposal);
        const setCallsBeforeSync = setCalls.length;
        const fsSynced = await fsStore.syncPlanActionItems("u_sec12", "sess_job", {
          ideasSummary: "",
          calendarEvents: [],
          tasks: [],
          searchQueries: [],
        });
        assert.deepEqual(fsSynced.map(i => i.id), ["act_running_wp"], "FirestoreStore must return preserved active proposal and omit dropped open proposal");
        assert.ok(await fsStore.getActionItem("u_sec12", "act_running_wp"), "FirestoreStore must preserve active pending proposal");
        assert.equal(await fsStore.getActionItem("u_sec12", "act_open_pending"), null, "FirestoreStore must delete ordinary open pending proposal");
        assert.equal(
          setCalls.slice(setCallsBeforeSync).some(c => c.path.endsWith("/act_running_wp")),
          false,
          "FirestoreStore must not overwrite preserved active-job proposal via batch set",
        );

        // SEC-12: incrementShareLinkViewCount updates existing docs and NEVER creates zombies for missing tokens
        const liveShareToken = "tok_live_share_1234567890abcdef";
        await fsStore.saveReportShareLink({
          token: liveShareToken,
          userId: "u_sec12",
          reportId: "wp_1",
          createdAt: "2026-12-24T00:00:00.000Z",
          expiresAt: "2027-12-24T00:00:00.000Z",
          revoked: false,
          viewCount: 0,
          includeSlidesLink: false,
          includeAudio: false,
        });
        await fsStore.incrementShareLinkViewCount(liveShareToken);
        assert.equal((docs.get(`shareLinks/${liveShareToken}`) as any)?.viewCount, 1);
        const missingShareToken = "tok_deleted_zombie_000000000000";
        await fsStore.incrementShareLinkViewCount(missingShareToken);
        assert.equal(docs.has(`shareLinks/${missingShareToken}`), false, "Missing share link token must never create a zombie doc");

        // SEC-12: completedTodayCount uses prefs.timeZone local date rather than UTC prefix
        const tzNow = new Date("2026-12-15T01:45:00.000Z"); // 2026-12-14 17:45 PST
        const tzSnapshot = assembleWidgetSnapshot(
          { ...defaultPreferences(), timeZone: "America/Los_Angeles" },
          [
            {
              id: "t_local_today_evening",
              userId: "u_sec12",
              sessionId: "s1",
              kind: "task",
              title: "Evening PST completion",
              notes: "",
              status: "completed",
              uncertain: false,
              explicitCommand: true,
              createdAt: "2026-12-14T16:00:00.000Z",
              updatedAt: "2026-12-15T01:30:00.000Z", // 2026-12-14 17:30 PST (UTC next day!)
            },
            {
              id: "t_local_yesterday_night",
              userId: "u_sec12",
              sessionId: "s1",
              kind: "task",
              title: "Previous night PST completion",
              notes: "",
              status: "completed",
              uncertain: false,
              explicitCommand: true,
              createdAt: "2026-12-14T05:00:00.000Z",
              updatedAt: "2026-12-14T06:00:00.000Z", // 2026-12-13 22:00 PST (UTC today, local yesterday!)
            },
          ],
          [],
          tzNow,
        );
        assert.equal(tzSnapshot.completedTodayCount, 1, "completedTodayCount must evaluate updatedAt in prefs.timeZone");

        // SEC-13: Per-user device cap (MAX_DEVICES_PER_USER = 10) evicts oldest devices & their briefing_schedules in BOTH stores
        for (let i = 0; i < MAX_DEVICES_PER_USER + 2; i++) {
          const id = `dev_cap_${String(i).padStart(2, "0")}`;
          const reg: DevicePushRegistration = {
            deviceId: id,
            userId: "u_devcap",
            platform: "ios",
            apnsToken: `tok_${i}`,
            environment: "production",
            timeZone: "UTC",
            morningBriefingEnabled: true,
            morningBriefingHour: 7,
            morningBriefingMinute: 30,
            updatedAt: new Date(Date.UTC(2026, 11, 1, 0, i, 0)).toISOString(),
          };
          await store.upsertDevicePushRegistration(reg);
          await fsStore.upsertDevicePushRegistration(reg);
          // Backdate the oldest two docs so deterministic eviction picks dev_cap_00 and dev_cap_01 cleanly.
          if (i < 2) {
            const oldTs = `2026-01-0${i + 1}T00:00:00.000Z`;
            const fsKey = `users/u_devcap/devices/${id}`;
            if (docs.has(fsKey)) docs.set(fsKey, { ...docs.get(fsKey), updatedAt: oldTs });
          }
        }
        const memCappedDevices = await store.listDevicePushRegistrations("u_devcap");
        assert.equal(memCappedDevices.length, MAX_DEVICES_PER_USER, "InMemoryStore must enforce MAX_DEVICES_PER_USER");
        const fsCappedDevices = await fsStore.listDevicePushRegistrations("u_devcap");
        assert.equal(fsCappedDevices.length, MAX_DEVICES_PER_USER, "FirestoreStore must enforce MAX_DEVICES_PER_USER");
        assert.equal(docs.has(`briefing_schedules/${briefingScheduleDocId("u_devcap", "dev_cap_00")}`), false, "Evicted oldest device must be removed from briefing_schedules");
        assert.equal(docs.has(`briefing_schedules/${briefingScheduleDocId("u_devcap", "dev_cap_01")}`), false, "Evicted second-oldest device must be removed from briefing_schedules");
        assert.equal(docs.has(`briefing_schedules/${briefingScheduleDocId("u_devcap", "dev_cap_11")}`), true, "Newest device must remain in briefing_schedules");

        // REL-5: upsertDevicePushRegistration preserves omitted apnsToken, fcmToken & lastBriefingDateYmd
        // across preference updates and morningBriefingEnabled false -> true toggles in BOTH stores.
        const initialReg: DevicePushRegistration = {
          deviceId: "dev_keep_tokens",
          userId: "u_push_rel5",
          apnsToken: "apns_initial_token_0123456789abcdef",
          fcmToken: "fcm_initial_token_0123456789abcdef",
          platform: "ios",
          environment: "production",
          timeZone: "America/Los_Angeles",
          morningBriefingEnabled: true,
          morningBriefingHour: 7,
          morningBriefingMinute: 30,
          updatedAt: new Date().toISOString(),
        };
        await store.upsertDevicePushRegistration(initialReg);
        await fsStore.upsertDevicePushRegistration(initialReg);
        await store.markDeviceBriefingSent("u_push_rel5", "dev_keep_tokens", "2026-12-25");
        await fsStore.markDeviceBriefingSent("u_push_rel5", "dev_keep_tokens", "2026-12-25");

        // Disable morning briefing with omitted tokens -> schedule deleted, device doc preserves tokens & lastBriefingDateYmd.
        const disableReg: DevicePushRegistration = {
          deviceId: "dev_keep_tokens",
          userId: "u_push_rel5",
          platform: "ios",
          environment: "production",
          timeZone: "America/New_York",
          morningBriefingEnabled: false,
          morningBriefingHour: 8,
          morningBriefingMinute: 0,
          updatedAt: new Date().toISOString(),
        };
        const memDisabled = await store.upsertDevicePushRegistration(disableReg);
        const fsDisabled = await fsStore.upsertDevicePushRegistration(disableReg);
        assert.equal(memDisabled.apnsToken, initialReg.apnsToken);
        assert.equal(memDisabled.fcmToken, initialReg.fcmToken);
        assert.equal(memDisabled.lastBriefingDateYmd, "2026-12-25");
        assert.equal(fsDisabled.apnsToken, initialReg.apnsToken);
        assert.equal(fsDisabled.fcmToken, initialReg.fcmToken);
        assert.equal(fsDisabled.lastBriefingDateYmd, "2026-12-25");
        const rel5SchedKey = `briefing_schedules/${briefingScheduleDocId("u_push_rel5", "dev_keep_tokens")}`;
        assert.equal(docs.has(rel5SchedKey), false, "Disabling briefing must remove schedule doc");

        // Re-enable morning briefing with omitted tokens -> recreated schedule doc MUST include preserved tokens & lastBriefingDateYmd!
        const reenableReg: DevicePushRegistration = {
          ...disableReg,
          morningBriefingEnabled: true,
          morningBriefingHour: 8,
          morningBriefingMinute: 15,
        };
        const memReenabled = await store.upsertDevicePushRegistration(reenableReg);
        const fsReenabled = await fsStore.upsertDevicePushRegistration(reenableReg);
        assert.equal(memReenabled.apnsToken, initialReg.apnsToken);
        assert.equal(memReenabled.fcmToken, initialReg.fcmToken);
        assert.equal(memReenabled.lastBriefingDateYmd, "2026-12-25");
        assert.equal(fsReenabled.apnsToken, initialReg.apnsToken);
        const recreatedSched = docs.get(rel5SchedKey) as Partial<DevicePushRegistration> | undefined;
        assert.equal(recreatedSched?.apnsToken, initialReg.apnsToken, "Recreated briefing_schedules doc must retain preserved apnsToken");
        assert.equal(recreatedSched?.fcmToken, initialReg.fcmToken, "Recreated briefing_schedules doc must retain preserved fcmToken");
        assert.equal(recreatedSched?.lastBriefingDateYmd, "2026-12-25", "Recreated briefing_schedules doc must retain lastBriefingDateYmd");

        // Explicit token rotation replaces only the rotated token while keeping the other preserved.
        const rotatedReg: DevicePushRegistration = {
          ...reenableReg,
          apnsToken: "apns_rotated_token_fedcba9876543210",
        };
        const memRotated = await store.upsertDevicePushRegistration(rotatedReg);
        const fsRotated = await fsStore.upsertDevicePushRegistration(rotatedReg);
        assert.equal(memRotated.apnsToken, "apns_rotated_token_fedcba9876543210");
        assert.equal(memRotated.fcmToken, initialReg.fcmToken);
        assert.equal(fsRotated.apnsToken, "apns_rotated_token_fedcba9876543210");
        assert.equal((docs.get(rel5SchedKey) as Partial<DevicePushRegistration> | undefined)?.apnsToken, "apns_rotated_token_fedcba9876543210");
        assert.equal((docs.get(rel5SchedKey) as Partial<DevicePushRegistration> | undefined)?.fcmToken, initialReg.fcmToken);

        // REL-4: Orphaned chunks/ cleanup on inline & GCS overwrite + singleflight auto-promote preventing thundering-herd OOM
        const prevBucket = process.env.RESEARCH_STORAGE_BUCKET;
        try {
          let gcsSaves = 0;
          const rel4Store = new FirestoreStore(mockDb as unknown as FirebaseFirestore.Firestore, {
            saveGcsObject: async () => {
              gcsSaves++;
              await new Promise(r => setTimeout(r, 20));
            },
            buildGcsStreamDescriptor: async (_bucket, _path, assetId, fileName, mimeType, byteSize) => ({
              assetId,
              fileName,
              mimeType,
              byteSize,
              storageBackend: "gcs",
              createReadStream: () => { throw new Error("not used in self-check"); },
              getSignedUrl: async () => `https://storage.googleapis.com/signed/${assetId}`,
            }),
            autoPromoteThresholdBytes: 400_000,
          });

          // 1. Write chunked asset (>350KB) without GCS bucket, then overwrite with small inline blob -> chunks/ must be deleted
          delete process.env.RESEARCH_STORAGE_BUCKET;
          await rel4Store.saveWhitePaperAssetBlob("u_rel4", "wp_rel4", {
            assetId: "audio-inline-test",
            fileName: "audio.m4a",
            mimeType: "audio/mp4",
            data: Buffer.alloc(450_000, 0x41),
          });
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-inline-test/chunks/0000"), true);
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-inline-test/chunks/0001"), true);
          await rel4Store.saveWhitePaperAssetBlob("u_rel4", "wp_rel4", {
            assetId: "audio-inline-test",
            fileName: "audio.m4a",
            mimeType: "audio/mp4",
            data: Buffer.from("tiny-inline"),
          });
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-inline-test/chunks/0000"), false, "Overwriting chunked asset with inline blob must delete orphaned chunks/");
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-inline-test/chunks/0001"), false);

          // 2. Write chunked asset (>400KB threshold), enable GCS bucket, fire 5 concurrent openWhitePaperAssetStream -> single GCS promote + chunks/ cleaned up
          await rel4Store.saveWhitePaperAssetBlob("u_rel4", "wp_rel4", {
            assetId: "audio-promote-test",
            fileName: "audio.m4a",
            mimeType: "audio/mp4",
            data: Buffer.alloc(460_000, 0x42),
          });
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-promote-test/chunks/0000"), true);
          process.env.RESEARCH_STORAGE_BUCKET = "meeker-test-bucket";
          const promotedStreams = await Promise.all(
            Array.from({ length: 5 }, () => rel4Store.openWhitePaperAssetStream("u_rel4", "wp_rel4", "audio-promote-test")),
          );
          assert.equal(gcsSaves, 1, "5 concurrent stream opens must coalesce into exactly 1 GCS auto-promote");
          for (const desc of promotedStreams) {
            assert.equal(desc?.storageBackend, "gcs");
          }
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-promote-test/chunks/0000"), false, "GCS promotion must delete orphaned chunks/");
          assert.equal(docs.has("users/u_rel4/researchReports/wp_rel4/assets/audio-promote-test/chunks/0001"), false);
        } finally {
          if (prevBucket === undefined) delete process.env.RESEARCH_STORAGE_BUCKET;
          else process.env.RESEARCH_STORAGE_BUCKET = prevBucket;
        }
      }
    }

    // Verify Wave 1 Firestore 1 MiB budget compaction & concurrent updateWhitePaperReport serialization
    {
      const budgetStore = new InMemoryStore();
      const baseReport: WhitePaperReport = {
        id: "wp_budget_conc",
        userId: "u_budget",
        actionItemId: "act_budget",
        query: "Multi-studio report",
        title: "Multi-studio report",
        abstract: "Summary",
        markdown: "M".repeat(450_000),
        sources: [],
        userSources: Array.from({ length: 25 }, (_, i) => ({
          id: `src_${i}`,
          kind: "pdf" as const,
          title: `Source ${i}`,
          summary: "Short summary",
          extractedExcerpt: "X".repeat(22_000),
          wordCount: 3000,
          addedAt: "2026-12-31T00:00:00Z",
        })),
        assets: [],
        style: "editorial",
        engine: "source-ingestion",
        status: "completed",
        stageLabel: "Complete",
        progressPercent: 100,
        wordCount: 5000,
        estimatedReadMinutes: 20,
        createdAt: "2026-12-31T00:00:00Z",
        updatedAt: "2026-12-31T00:00:00Z",
      };
      const budgeted = enforceWhitePaperReportSizeBudget(baseReport);
      assert.equal(budgeted.compacted, true, "Oversized report (>900KB) must compact for Firestore 1 MiB ceiling");
      assert.ok(budgeted.finalBytes <= MAX_FIRESTORE_REPORT_JSON_BYTES, `Compacted bytes ${budgeted.finalBytes} must stay under ${MAX_FIRESTORE_REPORT_JSON_BYTES}`);
      assert.equal(budgeted.report.userSources?.length, 25, "Compaction must preserve all source records");

      await budgetStore.upsertWhitePaperReport({
        ...baseReport,
        markdown: "Clean body",
        userSources: baseReport.userSources!.slice(0, 2),
      });
      await Promise.all([
        budgetStore.updateWhitePaperReport("u_budget", "wp_budget_conc", cur => ({
          ...cur,
          knowledgeMapStatus: "completed",
          knowledgeMapProgress: 100,
        })),
        budgetStore.updateWhitePaperReport("u_budget", "wp_budget_conc", cur => ({
          ...cur,
          practiceExamStatus: "completed",
          practiceExamProgress: 100,
        })),
        budgetStore.updateWhitePaperReport("u_budget", "wp_budget_conc", cur => ({
          ...cur,
          decisionMatrixStatus: "completed",
          decisionMatrixProgress: 100,
        })),
      ]);
      const finalMerged = await budgetStore.getWhitePaperReport("u_budget", "wp_budget_conc");
      assert.equal(finalMerged?.knowledgeMapStatus, "completed");
      assert.equal(finalMerged?.practiceExamStatus, "completed");
      assert.equal(finalMerged?.decisionMatrixStatus, "completed");
    }

    console.log("firebase store self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
