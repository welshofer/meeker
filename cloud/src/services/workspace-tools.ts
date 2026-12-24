// Google Workspace executors (Calendar, Tasks, Drive, Docs, Sheets) + Read tools for Conflict Detection.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { z } from "zod";

export interface EventInput {
  title: string;
  description?: string;
  start: string;
  end?: string;
  allDay?: boolean;
  timeZone?: string;
}

export interface TaskInput {
  title: string;
  notes?: string;
  dueDate?: string;
}

export interface RemoteCalendarEvent {
  id: string;
  title: string;
  start: string;
  end: string;
  allDay: boolean;
}

const GOOGLE_API_TIMEOUT_MS = Number(process.env.GOOGLE_API_TIMEOUT_MS) || 15_000;

export function safeIsoDueDate(raw?: string): string | undefined {
  const trimmed = raw?.trim();
  if (!trimmed) return undefined;
  if (/^\d{4}-\d{2}-\d{2}$/.test(trimmed)) {
    const parsed = Date.parse(`${trimmed}T00:00:00.000Z`);
    return Number.isNaN(parsed) ? undefined : new Date(parsed).toISOString();
  }
  const parsed = Date.parse(trimmed);
  return Number.isNaN(parsed) ? undefined : new Date(parsed).toISOString();
}

async function googleFetch(
  method: "GET" | "POST" | "PATCH" | "DELETE",
  url: string,
  token: string,
  body?: unknown,
  timeoutMs = GOOGLE_API_TIMEOUT_MS,
): Promise<any> {
  const res = await fetch(url, {
    method,
    headers: { Authorization: `Bearer ${token}`, ...(body !== undefined ? { "Content-Type": "application/json" } : {}) },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
    signal: AbortSignal.timeout(timeoutMs),
  });
  const data: any = await res.json().catch(() => ({}));
  if (!res.ok) {
    const e = data.error || {}, u = new URL(url), reason = e.errors?.[0]?.reason || e.status;
    throw new Error(`${e.message || "Google API error"} (HTTP ${res.status}${reason ? `, ${reason}` : ""}) @ ${method} ${u.host}${u.pathname}`);
  }
  return data;
}

const googlePost = (url: string, token: string, body: unknown, timeoutMs?: number) =>
  googleFetch("POST", url, token, body, timeoutMs);
const googleGet = (url: string, token: string, timeoutMs?: number) =>
  googleFetch("GET", url, token, undefined, timeoutMs);
const googlePatch = (url: string, token: string, body: unknown, timeoutMs?: number) =>
  googleFetch("PATCH", url, token, body, timeoutMs);
const googleDelete = (url: string, token: string): Promise<void> =>
  googleFetch("DELETE", url, token).catch(e => { if (!/HTTP 4(04|10)\b/.test(e.message)) throw e; });

export function toGcalDates(event: EventInput): { start: any; end: any } {
  if (event.allDay) {
    const dateOnly = (iso: string) => {
      const m = iso.match(/^(\d{4}-\d{2}-\d{2})/);
      if (m) return m[1];
      const ms = Date.parse(iso);
      return Number.isNaN(ms) ? new Date().toISOString().slice(0, 10) : new Date(ms).toISOString().slice(0, 10);
    };
    const sd = dateOnly(event.start);
    let ed = event.end ? dateOnly(event.end) : sd;
    if (ed <= sd) {
      const next = new Date(`${sd}T00:00:00.000Z`);
      next.setUTCDate(next.getUTCDate() + 1);
      ed = next.toISOString().slice(0, 10);
    }
    return { start: { date: sd }, end: { date: ed } };
  }
  const timeZone = event.timeZone || Intl.DateTimeFormat().resolvedOptions().timeZone || "UTC";
  return { start: { dateTime: event.start, timeZone }, end: { dateTime: event.end, timeZone } };
}

const gcalEventUrl = (eventId = "") =>
  `https://www.googleapis.com/calendar/v3/calendars/primary/events${eventId ? `/${encodeURIComponent(eventId)}` : ""}`;
const gcalBody = (event: EventInput) => ({ summary: event.title, description: event.description, ...toGcalDates(event) });

export const gcalCreateEvent = async (token: string, event: EventInput): Promise<string> =>
  (await googlePost(gcalEventUrl(), token, gcalBody(event))).id;

export const gcalUpdateEvent = async (token: string, eventId: string, event: EventInput): Promise<string> =>
  (await googlePatch(gcalEventUrl(eventId), token, gcalBody(event))).id;

export const gcalDeleteEvent = (token: string, eventId: string) => googleDelete(gcalEventUrl(eventId), token);

// Read tool: list upcoming events for Daily Briefing & real-time conflict detection.
export async function gcalListEvents(token: string, timeMinISO: string, timeMaxISO: string): Promise<RemoteCalendarEvent[]> {
  const qs = new URLSearchParams({
    timeMin: timeMinISO,
    timeMax: timeMaxISO,
    singleEvents: "true",
    orderBy: "startTime",
    maxResults: "100",
  });
  const data = await googleGet(`${gcalEventUrl()}?${qs}`, token);
  return (data.items || []).map((item: any) => ({
    id: String(item.id || ""),
    title: String(item.summary || "Busy"),
    start: String(item.start?.dateTime || item.start?.date || ""),
    end: String(item.end?.dateTime || item.end?.date || ""),
    allDay: Boolean(item.start?.date && !item.start?.dateTime),
  }));
}

// Pure deterministic schedule conflict detector.
export function detectCalendarConflicts(
  proposed: { start: string; end?: string; allDay?: boolean },
  existing: RemoteCalendarEvent[],
): RemoteCalendarEvent[] {
  if (proposed.allDay) return [];
  const pStart = Date.parse(proposed.start);
  if (isNaN(pStart)) return [];
  const pEnd = proposed.end && !isNaN(Date.parse(proposed.end)) ? Date.parse(proposed.end) : pStart + 30 * 60_000;

  return existing.filter(ev => {
    if (ev.allDay) return false;
    const eStart = Date.parse(ev.start);
    const eEnd = Date.parse(ev.end);
    if (isNaN(eStart) || isNaN(eEnd)) return false;
    return pStart < eEnd && pEnd > eStart;
  });
}

async function resolveTaskListId(token: string): Promise<string> {
  const lists = await googleGet("https://www.googleapis.com/tasks/v1/users/@me/lists?maxResults=100", token);
  return lists.items?.[0]?.id
    ?? (await googlePost("https://www.googleapis.com/tasks/v1/users/@me/lists", token, { title: "My Tasks" })).id;
}

const tasksUrl = (listId: string, taskId?: string) =>
  `https://www.googleapis.com/tasks/v1/lists/${encodeURIComponent(listId)}/tasks${taskId ? `/${encodeURIComponent(taskId)}` : ""}`;

const taskBody = (task: TaskInput, operation: "create" | "update") => {
  const due = safeIsoDueDate(task.dueDate);
  const clearDue = operation === "update" && task.dueDate === "";
  return {
    title: task.title,
    notes: task.notes,
    due: clearDue ? null : due,
  };
};

export const gtasksCreateTask = async (token: string, task: TaskInput): Promise<string> =>
  (await googlePost(tasksUrl(await resolveTaskListId(token)), token, taskBody(task, "create"))).id;

export const gtasksUpdateTask = async (token: string, taskId: string, task: TaskInput): Promise<string> =>
  (await googlePatch(tasksUrl(await resolveTaskListId(token), taskId), token, taskBody(task, "update"))).id;

export const gtasksSetCompleted = async (token: string, taskId: string, completed: boolean): Promise<string> =>
  (await googlePatch(tasksUrl(await resolveTaskListId(token), taskId), token, {
    status: completed ? "completed" : "needsAction",
    completed: completed ? new Date().toISOString() : null,
  })).id;

export const gtasksDeleteTask = async (token: string, taskId: string) =>
  googleDelete(tasksUrl(await resolveTaskListId(token), taskId), token);

export async function gtasksListTasks(token: string): Promise<Array<{ id: string; title: string; notes?: string; due?: string; status: string }>> {
  const listId = await resolveTaskListId(token);
  const data = await googleGet(`${tasksUrl(listId)}?showCompleted=false&maxResults=50`, token);
  return (data.items || []).map((t: any) => ({
    id: String(t.id),
    title: String(t.title || ""),
    notes: t.notes,
    due: t.due,
    status: String(t.status || "needsAction"),
  }));
}

export async function gdriveCreateFolder(token: string, folderName: string): Promise<string> {
  return (await gdriveEnsureFolder(token, folderName)).id;
}

export function escapeDriveQueryLiteral(value: string): string {
  return value.replace(/\\/g, "\\\\").replace(/'/g, "\\'");
}

export async function gdriveEnsureFolder(
  token: string,
  folderName: string,
  parentId?: string,
): Promise<{ id: string; webViewLink: string }> {
  const escapedName = escapeDriveQueryLiteral(folderName);
  const parentClause = parentId ? ` and '${escapeDriveQueryLiteral(parentId)}' in parents` : "";
  const q = `name='${escapedName}' and mimeType='application/vnd.google-apps.folder' and trashed=false${parentClause}`;
  const found = await googleGet(
    `https://www.googleapis.com/drive/v3/files?q=${encodeURIComponent(q)}&fields=files(id,webViewLink)`,
    token,
  ).catch(() => null);
  if (found?.files?.length) {
    const f = found.files[0];
    return {
      id: String(f.id),
      webViewLink: String(f.webViewLink || `https://drive.google.com/drive/folders/${f.id}`),
    };
  }
  const created = await googlePost(
    "https://www.googleapis.com/drive/v3/files?fields=id,webViewLink",
    token,
    {
      name: folderName,
      mimeType: "application/vnd.google-apps.folder",
      ...(parentId ? { parents: [parentId] } : {}),
    },
  );
  return {
    id: String(created.id),
    webViewLink: String(created.webViewLink || `https://drive.google.com/drive/folders/${created.id}`),
  };
}

function buildDriveMultipartBody(
  metadata: Record<string, unknown>,
  mediaMimeType: string,
  mediaBuffer: Buffer,
): { boundary: string; body: Buffer } {
  const boundary = `meeker_drive_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 10)}`;
  const metaPart = Buffer.from(
    `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(metadata)}\r\n` +
    `--${boundary}\r\nContent-Type: ${mediaMimeType}\r\n\r\n`,
    "utf8",
  );
  const closingPart = Buffer.from(`\r\n--${boundary}--\r\n`, "utf8");
  return { boundary, body: Buffer.concat([metaPart, mediaBuffer, closingPart]) };
}

/**
 * Uploads rich HTML (with inline PNG/JPEG images) directly to Google Drive and converts it
 * into a native Google Doc (`application/vnd.google-apps.document`), returning its live link.
 */
export async function gdriveImportHtmlAsGoogleDoc(
  token: string,
  opts: { title: string; html: string; folderId?: string; timeoutMs?: number },
): Promise<{ id: string; name: string; webViewLink: string }> {
  const metadata: Record<string, unknown> = {
    name: opts.title.slice(0, 180),
    mimeType: "application/vnd.google-apps.document",
    ...(opts.folderId ? { parents: [opts.folderId] } : {}),
  };
  const { boundary, body } = buildDriveMultipartBody(
    metadata,
    "text/html; charset=UTF-8",
    Buffer.from(opts.html, "utf8"),
  );
  const res = await fetch(
    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,webViewLink",
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": `multipart/related; boundary=${boundary}`,
      },
      body: new Uint8Array(body),
      signal: AbortSignal.timeout(opts.timeoutMs || 60_000),
    },
  );
  const data: any = await res.json().catch(() => ({}));
  if (!res.ok || !data.id) {
    const e = data.error || {};
    const reason = e.errors?.[0]?.reason || e.status;
    throw new Error(`${e.message || "Google Drive import failed"} (HTTP ${res.status}${reason ? `, ${reason}` : ""})`);
  }
  return {
    id: String(data.id),
    name: String(data.name || opts.title),
    webViewLink: String(data.webViewLink || `https://docs.google.com/document/d/${data.id}/edit`),
  };
}

/**
 * Uploads a binary asset (PNG, JPEG, M4A, etc.) into a Google Drive folder.
 */
export async function gdriveUploadBinaryFile(
  token: string,
  opts: { fileName: string; mimeType: string; data: Buffer; folderId?: string; timeoutMs?: number },
): Promise<{ id: string; name: string; webViewLink: string }> {
  const metadata: Record<string, unknown> = {
    name: opts.fileName.slice(0, 180),
    mimeType: opts.mimeType,
    ...(opts.folderId ? { parents: [opts.folderId] } : {}),
  };
  const { boundary, body } = buildDriveMultipartBody(metadata, opts.mimeType, opts.data);
  const res = await fetch(
    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,webViewLink",
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": `multipart/related; boundary=${boundary}`,
      },
      body: new Uint8Array(body),
      signal: AbortSignal.timeout(opts.timeoutMs || 45_000),
    },
  );
  const data: any = await res.json().catch(() => ({}));
  if (!res.ok || !data.id) {
    const e = data.error || {};
    const reason = e.errors?.[0]?.reason || e.status;
    throw new Error(`${e.message || "Google Drive upload failed"} (HTTP ${res.status}${reason ? `, ${reason}` : ""})`);
  }
  return {
    id: String(data.id),
    name: String(data.name || opts.fileName),
    webViewLink: String(data.webViewLink || `https://drive.google.com/file/d/${data.id}/view`),
  };
}

export async function gdriveUploadDoc(token: string, fileName: string, content: string, folderId?: string): Promise<string> {
  const meta = await googlePost("https://www.googleapis.com/drive/v3/files", token, {
    name: fileName,
    mimeType: "text/markdown",
    ...(folderId ? { parents: [folderId] } : {}),
  });
  const res = await fetch(`https://www.googleapis.com/upload/drive/v3/files/${encodeURIComponent(meta.id)}?uploadType=media`, {
    method: "PATCH",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "text/markdown" },
    body: content,
    signal: AbortSignal.timeout(GOOGLE_API_TIMEOUT_MS),
  });
  if (!res.ok) {
    const data: any = await res.json().catch(() => ({}));
    throw new Error(data.error?.message || `Google API error ${res.status}`);
  }
  return meta.id;
}

export async function gdocsCreateDocument(token: string, title: string, content?: string): Promise<string> {
  const doc = await googlePost("https://docs.googleapis.com/v1/documents", token, { title });
  if (content && doc.documentId) {
    await googlePost(`https://docs.googleapis.com/v1/documents/${encodeURIComponent(doc.documentId)}:batchUpdate`, token, {
      requests: [{ insertText: { location: { index: 1 }, text: content } }],
    });
  }
  return doc.documentId;
}

export const gsheetsCreateSpreadsheet = async (token: string, title: string): Promise<string> =>
  (await googlePost("https://sheets.googleapis.com/v4/spreadsheets", token, { properties: { title } })).spreadsheetId;

/**
 * Creates a brand-new multi-tab native Google Spreadsheet via Google Sheets API v4.
 * Authorized by `https://www.googleapis.com/auth/drive.file` (no extra OAuth scope required).
 */
export async function gsheetsCreateRichSpreadsheet(
  token: string,
  opts: { title: string; sheetTitles: string[] },
): Promise<{
  spreadsheetId: string;
  title: string;
  webViewLink: string;
  sheetIdsByTitle: Map<string, number>;
}> {
  const uniqueTitles = opts.sheetTitles.length > 0 ? opts.sheetTitles.slice(0, 8) : ["Summary"];
  const created = await googlePost(
    "https://sheets.googleapis.com/v4/spreadsheets",
    token,
    {
      properties: { title: opts.title.slice(0, 180) },
      sheets: uniqueTitles.map((tabTitle, idx) => ({
        properties: {
          sheetId: idx + 1,
          title: tabTitle.slice(0, 90),
          index: idx,
          gridProperties: { frozenRowCount: 1 },
        },
      })),
    },
    30_000,
  );
  const spreadsheetId = String(created.spreadsheetId || "");
  if (!spreadsheetId) {
    throw new Error("Google Sheets API did not return a spreadsheetId.");
  }
  const sheetIdsByTitle = new Map<string, number>();
  for (const s of created.sheets || []) {
    const t = String(s?.properties?.title || "");
    const sid = Number(s?.properties?.sheetId);
    if (t && Number.isFinite(sid)) sheetIdsByTitle.set(t, sid);
  }
  return {
    spreadsheetId,
    title: String(created.properties?.title || opts.title),
    webViewLink: String(created.spreadsheetUrl || `https://docs.google.com/spreadsheets/d/${spreadsheetId}/edit`),
    sheetIdsByTitle,
  };
}

/**
 * Prepares an existing Google Spreadsheet for an in-place multi-tab refinement while preserving
 * the exact same `spreadsheetId` and Google Drive URL! Adds the new tabs (with fresh non-colliding
 * sheetIds), removes old tabs, and updates the spreadsheet title atomically.
 */
export async function gsheetsPrepareInPlaceUpdate(
  token: string,
  spreadsheetId: string,
  opts: { title: string; sheetTitles: string[] },
): Promise<{
  spreadsheetId: string;
  title: string;
  webViewLink: string;
  sheetIdsByTitle: Map<string, number>;
}> {
  const existing = await googleGet(
    `https://sheets.googleapis.com/v4/spreadsheets/${encodeURIComponent(spreadsheetId)}?fields=properties/title,spreadsheetUrl,sheets/properties(sheetId,title)`,
    token,
    30_000,
  );
  const oldSheets: Array<{ sheetId: number; title: string }> = (existing?.sheets || [])
    .map((s: any) => ({
      sheetId: Number(s?.properties?.sheetId),
      title: String(s?.properties?.title || ""),
    }))
    .filter((s: { sheetId: number }) => Number.isFinite(s.sheetId));

  const uniqueTitles = opts.sheetTitles.length > 0 ? opts.sheetTitles.slice(0, 8) : ["Summary"];
  const baseId = 1000 + Math.floor(Math.random() * 800_000);
  const requests: Array<Record<string, unknown>> = [];
  const tempSuffix = `_${String(Date.now()).slice(-4)}`;

  // 1. Temporarily rename existing tabs so new tab titles never collide with old names
  oldSheets.forEach((s, idx) => {
    requests.push({
      updateSheetProperties: {
        properties: { sheetId: s.sheetId, title: `_old_${idx}${tempSuffix}` },
        fields: "title",
      },
    });
  });

  // 2. Add new target tabs cleanly at indices 0..N-1
  const sheetIdsByTitle = new Map<string, number>();
  uniqueTitles.forEach((tabTitle, idx) => {
    const newId = baseId + idx;
    const cleanTitle = tabTitle.slice(0, 90);
    sheetIdsByTitle.set(cleanTitle, newId);
    requests.push({
      addSheet: {
        properties: {
          sheetId: newId,
          title: cleanTitle,
          index: idx,
          gridProperties: { frozenRowCount: 1 },
        },
      },
    });
  });

  // 3. Delete old tabs and update workbook title
  for (const s of oldSheets) {
    requests.push({ deleteSheet: { sheetId: s.sheetId } });
  }
  requests.push({
    updateSpreadsheetProperties: {
      properties: { title: opts.title.slice(0, 180) },
      fields: "title",
    },
  });

  await gsheetsBatchUpdate(token, spreadsheetId, requests, 45_000);

  return {
    spreadsheetId,
    title: opts.title.slice(0, 180),
    webViewLink: String(existing?.spreadsheetUrl || `https://docs.google.com/spreadsheets/d/${spreadsheetId}/edit`),
    sheetIdsByTitle,
  };
}

/**
 * Applies a batch of native Google Sheets API v4 requests (values, formulas, formatting, banding, column sizing).
 */
export async function gsheetsBatchUpdate(
  token: string,
  spreadsheetId: string,
  requests: Array<Record<string, unknown>>,
  timeoutMs = 60_000,
): Promise<void> {
  if (!requests.length) return;
  const maxBatchSize = 250;
  for (let i = 0; i < requests.length; i += maxBatchSize) {
    const chunk = requests.slice(i, i + maxBatchSize);
    await googlePost(
      `https://sheets.googleapis.com/v4/spreadsheets/${encodeURIComponent(spreadsheetId)}:batchUpdate`,
      token,
      { requests: chunk },
      timeoutMs,
    );
  }
}

/**
 * Zero-fail Drive v3 multipart fallback: imports a styled HTML table workbook directly into a
 * native editable Google Sheet using only `drive.googleapis.com` + `drive.file` scope.
 */
export async function gdriveImportHtmlAsGoogleSheet(
  token: string,
  opts: { title: string; html: string; folderId?: string; timeoutMs?: number },
): Promise<{ id: string; name: string; webViewLink: string }> {
  const metadata: Record<string, unknown> = {
    name: opts.title.slice(0, 180),
    mimeType: "application/vnd.google-apps.spreadsheet",
    ...(opts.folderId ? { parents: [opts.folderId] } : {}),
  };
  const { boundary, body } = buildDriveMultipartBody(
    metadata,
    "text/html; charset=UTF-8",
    Buffer.from(opts.html, "utf8"),
  );
  const res = await fetch(
    "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,webViewLink",
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": `multipart/related; boundary=${boundary}`,
      },
      body: new Uint8Array(body),
      signal: AbortSignal.timeout(opts.timeoutMs || 60_000),
    },
  );
  const data: any = await res.json().catch(() => ({}));
  if (!res.ok || !data.id) {
    const e = data.error || {};
    const reason = e.errors?.[0]?.reason || e.status;
    throw new Error(`${e.message || "Google Sheet import failed"} (HTTP ${res.status}${reason ? `, ${reason}` : ""})`);
  }
  return {
    id: String(data.id),
    name: String(data.name || opts.title),
    webViewLink: String(data.webViewLink || `https://docs.google.com/spreadsheets/d/${data.id}/edit`),
  };
}

/**
 * Moves a Google Drive file (including a newly created Google Slides presentation) into a target folder.
 */
export async function gdriveMoveFileToFolder(
  token: string,
  fileId: string,
  folderId: string,
): Promise<{ id: string; webViewLink: string }> {
  const current = await googleGet(
    `https://www.googleapis.com/drive/v3/files/${encodeURIComponent(fileId)}?fields=parents`,
    token,
  ).catch(() => ({ parents: [] }));
  const prevParents = Array.isArray(current?.parents)
    ? current.parents.filter((p: string) => p && p !== folderId).join(",")
    : "";
  const query = new URLSearchParams({
    addParents: folderId,
    fields: "id,webViewLink",
    ...(prevParents ? { removeParents: prevParents } : {}),
  });
  const updated = await googlePatch(
    `https://www.googleapis.com/drive/v3/files/${encodeURIComponent(fileId)}?${query.toString()}`,
    token,
    {},
  );
  return {
    id: String(updated?.id || fileId),
    webViewLink: String(updated?.webViewLink || `https://docs.google.com/presentation/d/${fileId}/edit`),
  };
}

/**
 * Creates a brand-new native 16:9 Google Slides presentation via Google Slides API v1.
 * Authorized by `https://www.googleapis.com/auth/drive.file` (no extra OAuth scope required).
 */
export async function gslidesCreatePresentation(
  token: string,
  title: string,
): Promise<{
  presentationId: string;
  title: string;
  initialSlideId?: string;
  webViewLink: string;
}> {
  const created = await googlePost(
    "https://slides.googleapis.com/v1/presentations",
    token,
    { title: title.slice(0, 180) },
    30_000,
  );
  const presentationId = String(created.presentationId || "");
  if (!presentationId) {
    throw new Error("Google Slides did not return a presentationId.");
  }
  const initialSlideId = created?.slides?.[0]?.objectId ? String(created.slides[0].objectId) : undefined;
  return {
    presentationId,
    title: String(created.title || title),
    initialSlideId,
    webViewLink: `https://docs.google.com/presentation/d/${presentationId}/edit`,
  };
}

/**
 * Applies a batch of native Google Slides API v1 requests, automatically chunking large decks
 * so each atomic batch stays comfortably under API payload limits.
 */
export async function gslidesBatchUpdate(
  token: string,
  presentationId: string,
  requests: Array<Record<string, unknown>>,
  timeoutMs = 90_000,
): Promise<void> {
  if (!requests.length) return;
  const maxBatchSize = 380;
  for (let i = 0; i < requests.length; i += maxBatchSize) {
    const chunk = requests.slice(i, i + maxBatchSize);
    await googlePost(
      `https://slides.googleapis.com/v1/presentations/${encodeURIComponent(presentationId)}:batchUpdate`,
      token,
      { requests: chunk },
      timeoutMs,
    );
  }
}

/**
 * Reads all existing slide page objectIds in a Google Slides presentation so iterative in-place
 * refinement can atomically swap in updated slides while keeping the EXACT same Drive link.
 */
export async function gslidesGetSlideObjectIds(
  token: string,
  presentationId: string,
): Promise<string[]> {
  const data = await googleGet(
    `https://slides.googleapis.com/v1/presentations/${encodeURIComponent(presentationId)}?fields=slides(objectId)`,
    token,
    30_000,
  );
  return (data?.slides || [])
    .map((s: any) => String(s?.objectId || "").trim())
    .filter(Boolean);
}

/**
 * Reads each slide's native `speakerNotesObjectId` so presenter notes can be written cleanly.
 */
export async function gslidesGetSlideNotesIds(
  token: string,
  presentationId: string,
): Promise<Map<string, string>> {
  const data = await googleGet(
    `https://slides.googleapis.com/v1/presentations/${encodeURIComponent(presentationId)}?fields=slides(objectId,slideProperties/notesPage/notesProperties/speakerNotesObjectId)`,
    token,
    30_000,
  );
  const out = new Map<string, string>();
  for (const slide of data?.slides || []) {
    const sid = slide?.objectId;
    const nid = slide?.slideProperties?.notesPage?.notesProperties?.speakerNotesObjectId;
    if (sid && nid) out.set(String(sid), String(nid));
  }
  return out;
}

/**
 * Fetches a rendered PNG thumbnail of a single slide via Google Slides API v1 (`presentations.pages.getThumbnail`)
 * for automated Multimodal Vision QA (overflow, collision, and typography density inspection).
 */
export async function gslidesGetPageThumbnail(
  token: string,
  presentationId: string,
  pageObjectId: string,
  size: "SMALL" | "MEDIUM" | "LARGE" = "MEDIUM",
): Promise<{ contentUrl: string; width: number; height: number }> {
  const url = `https://slides.googleapis.com/v1/presentations/${encodeURIComponent(presentationId)}/pages/${encodeURIComponent(pageObjectId)}/thumbnail?thumbnailProperties.mimeType=PNG&thumbnailProperties.thumbnailSize=${size}`;
  const data = await googleGet(url, token, 20_000);
  const contentUrl = String(data?.contentUrl || "");
  if (!contentUrl) {
    throw new Error(`No thumbnail contentUrl returned for slide ${pageObjectId}`);
  }
  return {
    contentUrl,
    width: Number(data?.width || 800),
    height: Number(data?.height || 450),
  };
}

const eventSchema = z.object({
  title: z.string().min(1),
  description: z.string().optional(),
  start: z.string().min(1),
  end: z.string().optional(),
  allDay: z.boolean().optional(),
  timeZone: z.string().optional(),
});

const taskSchema = z.object({
  title: z.string().min(1),
  notes: z.string().optional(),
  dueDate: z.string().optional(),
});

export interface WorkspaceAction {
  description: string;
  parameters: z.ZodObject<any>;
  run: (token: string, args: any) => Promise<Record<string, unknown>>;
}

export const WORKSPACE_ACTIONS: Record<string, WorkspaceAction> = {
  create_calendar_event: {
    description: "Schedule an event on Google Calendar.",
    parameters: eventSchema,
    run: async (token, event) => ({ eventId: await gcalCreateEvent(token, event) }),
  },
  update_calendar_event: {
    description: "Update an existing Google Calendar event in place.",
    parameters: eventSchema.extend({ id: z.string().min(1) }),
    run: async (token, { id, ...event }) => ({ eventId: await gcalUpdateEvent(token, id, event) }),
  },
  create_task: {
    description: "Create a task in Google Tasks.",
    parameters: taskSchema,
    run: async (token, task) => ({ taskId: await gtasksCreateTask(token, task) }),
  },
  update_task: {
    description: "Update a task in Google Tasks in place.",
    parameters: taskSchema.extend({ id: z.string().min(1) }),
    run: async (token, { id, ...task }) => ({ taskId: await gtasksUpdateTask(token, id, task) }),
  },
  complete_task: {
    description: "Mark a Google Task completed or open (for interactive iOS widgets).",
    parameters: z.object({ id: z.string().min(1), completed: z.boolean() }),
    run: async (token, { id, completed }) => ({ taskId: await gtasksSetCompleted(token, id, completed) }),
  },
  create_drive_folder: {
    description: "Create or reuse a folder in Google Drive.",
    parameters: z.object({ folderName: z.string().min(1) }),
    run: async (token, { folderName }) => ({ folderId: await gdriveCreateFolder(token, folderName) }),
  },
  create_drive_doc: {
    description: "Upload a Markdown summary to Google Drive.",
    parameters: z.object({ fileName: z.string().min(1), content: z.string(), folderId: z.string().optional() }),
    run: async (token, { fileName, content, folderId }) => ({ fileId: await gdriveUploadDoc(token, fileName, content, folderId) }),
  },
  create_google_doc: {
    description: "Create a native Google Document.",
    parameters: z.object({ title: z.string().min(1), content: z.string().optional() }),
    run: async (token, { title, content }) => ({ fileId: await gdocsCreateDocument(token, title, content) }),
  },
  create_google_sheet: {
    description: "Create a native Google Spreadsheet.",
    parameters: z.object({ title: z.string().min(1) }),
    run: async (token, { title }) => ({ fileId: await gsheetsCreateSpreadsheet(token, title) }),
  },
};

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  assert.deepEqual(
    toGcalDates({ title: "Trip", start: "2026-07-10T00:00:00Z", allDay: true }),
    { start: { date: "2026-07-10" }, end: { date: "2026-07-11" } },
  );
  const conflicts = detectCalendarConflicts(
    { start: "2026-07-10T15:15:00Z", end: "2026-07-10T15:45:00Z" },
    [
      { id: "1", title: "Design Sync", start: "2026-07-10T15:00:00Z", end: "2026-07-10T15:30:00Z", allDay: false },
      { id: "2", title: "Dinner", start: "2026-07-10T18:00:00Z", end: "2026-07-10T19:00:00Z", allDay: false },
    ],
  );
  assert.equal(conflicts.length, 1);
  assert.equal(conflicts[0].title, "Design Sync");
  assert.equal(safeIsoDueDate("2026-12-15"), "2026-12-15T00:00:00.000Z");
  assert.equal(safeIsoDueDate("not-a-valid-date"), undefined);
  assert.equal(safeIsoDueDate(""), undefined);
  assert.equal(taskBody({ title: "Maya", dueDate: "" }, "update").due, null);
  assert.equal(taskBody({ title: "Maya", dueDate: "" }, "create").due, undefined);
  assert.equal(taskBody({ title: "Maya" }, "update").due, undefined);
  assert.equal(taskBody({ title: "Maya", dueDate: "invalid" }, "update").due, undefined);
  assert.equal(toGcalDates({ title: "Fallback", start: "garbage", allDay: true }).start.date.length, 10);
  assert.equal(escapeDriveQueryLiteral("folder\\'s\\path"), "folder\\\\\\'s\\\\path");
  assert.equal(escapeDriveQueryLiteral("id' or '1'='1"), "id\\' or \\'1\\'=\\'1");
  console.log("workspace-tools self-check ✓");
}
