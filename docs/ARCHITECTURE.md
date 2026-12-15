# Meeker — System Architecture & API Reference

Meeker builds directly upon the clean multi-agent architecture introduced in [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent) and extends it across four coordinated subsystems: (1) Streaming ADK Capture, (2) Bidirectional Gemini Live Voice/Vision + On-Device EventKit RPC, (3) Multi-Stage White Paper (5 Editorial Voices & Quality Gates) / Infographic Studio (`3:4` & `16:9`) / Presentation Narrative Engine v3 Google Slides / Audiobook & 2-Host Podcast Studios, and (4) Cross-Process Single-Source-of-Truth Sync.

---

## 1. ADK Voice-to-Action Capture Pipeline

Inherited and evolved from `milesLV/Scribant-Agent`'s brilliant `@google/adk` design, every capture route (`/api/live` and `/api/analyze`) runs through one canonical `SequentialAgent` orchestrator (`cloud/src/agents/orchestrator.ts`):

```mermaid
flowchart LR
    INPUT["Spoken / Typed Transcript<br/>(local time + IANA TZ)"] --> PROOF["proofreader<br/>(LlmAgent · Gemini 3.8 Flash)"]
    PROOF --> APPLY["correction_applier<br/>(Deterministic disfluency guard)"]
    APPLY -- "NDJSON stage: proof" --> STREAM["Client UI"]
    APPLY --> PAR{"ParallelAgent"}
    PAR --> SUM["live_summarizer<br/>(Rolling Markdown outline)"]
    PAR --> CLS["intent_classifier<br/>(40-word window +<br/>Vertex Memory Bank callback)"]
    SUM -- "NDJSON stage: summary" --> STREAM
    CLS --> RES["plan_resolver<br/>(chrono-node deterministic dates)"]
    RES -- "NDJSON stage: plan" --> STREAM
    RES --> FS["Cloud Firestore<br/>(syncPlanActionItems)"]
```

- **Why this works so well (credit to Scribant-Agent):**
  - Agents communicate cleanly through ADK session state (`outputKey`), allowing deterministic TypeScript passes (`correction_applier`, `plan_resolver`) to sit seamlessly between LLM calls.
  - Streaming NDJSON lets the iOS app render proofread corrections within ~600ms while summary and intent extraction finish concurrently.
  - Per-stage retry handles transient Gemini rate limits without redoing completed stages.

---

## 2. Bidirectional Gemini Live Voice/Vision + On-Device EventKit RPC

Meeker's Cloud Run server acts as a stateful authenticated proxy between the iPhone and Vertex AI / Gemini Live (`cloud/src/services/live-companion.ts`):

```mermaid
sequenceDiagram
    participant iOS as iPhone (LiveCompanionEngine + EventKitBridge)
    participant CR as Cloud Run (/ws/live)
    participant GL as Gemini Live (gemini-3.8-live)

    iOS->>CR: WebSocket connect + start (Firebase JWT, TZ, Apple Calendar & Reminders snapshot)
    CR->>GL: Open Live session (system instruction: Today reminders + list directory + 20 NON_BLOCKING tools)
    loop Real-Time Duplex Media
        iOS->>CR: 16kHz PCM audio chunks + optional camera JPEG frames
        CR->>GL: Forward audio/video frames
        GL-->>CR: 24kHz PCM audio + input/output transcriptions
        CR-->>iOS: Stream audio (half-duplex echo gated) + transcript bubbles
    end
    Note over iOS,GL: Example: "Add those recipe ingredients to my Trader Joe's grocery list"
    GL->>CR: toolCall: create_apple_reminders(list_name: "Trader Joe's", items: [...])
    CR->>iOS: WS message: device_tool_request(callId, tool, args)
    iOS->>iOS: EventKitBridge fuzzy-matches list & commits all items atomically via EKEventStore.commit()
    iOS-->>CR: WS message: device_tool_response(callId, result)
    CR-->>GL: toolResponse(status: "created", count: 8, listName: "Trader Joe’s")
    GL-->>iOS: Speaks natural confirmation ("Added all 8 ingredients to Trader Joe's!")
```

- **Cloud Run Session Affinity:** Deployed with `--session-affinity` and `--timeout=1800` so long-lived WebSocket connections stay pinned cleanly.
- **Timezone Fidelity:** Apple Calendar events are snapshotted with explicit local RFC 3339 offsets (`TimeZone.current`), and `get_calendar_schedule` filters day boundaries in the user's exact IANA timezone — eliminating UTC midnight off-by-one bugs.

---

## 3. White Paper, Infographic, Google Slides (Narrative Engine v3) & Audiobook/Podcast Pipelines

All long-running creative studios run as **non-blocking background cloud jobs** (`202 Accepted`) with persistent Firestore progress checkpoints, iOS background polling, and local push notifications:

```mermaid
flowchart TB
    REQ["POST /api/research/:itemId/whitepaper"] --> PLAN["Stage 1: Editorial Architect<br/>Sub-Question Brief (3–7) + Disagreements + Thesis Outline"]
    PLAN --> SEARCH["Stage 2: 6 Parallel Grounded Search Tracks<br/>+ Redirect Resolution + Decisions API Authority Grading"]
    SEARCH --> WRITE["Stage 3: Gemini 3.1 Pro Lead Author<br/>5 Editorial Voices + Markdown + KPIs + Figure Contracts"]
    WRITE --> QA["Stage 3.5: Mechanical Contract Gate (checkWhitePaperContract)<br/>+ Full-Context Coherence & 3-Persona Review (0–100 Score)"]
    QA --> ART["Stage 4: Hybrid Visual Studio<br/>• Nano Banana 3: Cover, Infographics, Photos<br/>• Nano Banana Pro: Architecture Diagrams<br/>• chart-svg.ts: Exact Vector SVG Charts"]
    ART --> STORE["Persist Report + Binary Blobs<br/>(350 KB Independent Chunks or GCS)"]
    STORE --> PREWARM["Stage 5: Pre-Warm Summary Audio (TTS)"]

    STORE --> GDOC["POST .../google-doc<br/>rsvg-convert + ffmpeg → Native Google Doc + Drive Visuals"]
    STORE --> GSLIDES["POST .../google-slides<br/>Narrative Engine v3 (13 Arcs · 7×3 Personas · Waterfill · _paper_numbers)<br/>→ 6-Dim Review → Native Slides API v1 + 2400px SVG + Vision QA"]
    STORE --> INFO["POST .../infographic & POST /api/research/infographic<br/>Grounded Plan → Nano Banana Pro (3:4 / 16:9) → Meeker Infographics"]
    STORE --> AUDIO["POST .../audio<br/>Audiobook or 2-Host Podcast (6 Styles) · TTS Scrub → ffmpeg M4A"]
```

### Presentation Narrative Engine v3 (`cloud/src/services/narrative-engine.ts` + `slides-studio.ts`)
- **13 Canonical Narrative Arcs (`CANONICAL_ARCS`):** Automatic LLM arc selection + deterministic beat allocation (`allocateBeatCounts`, `assignBeatsToSlides`) across `Learning Journey`, `Data Storytelling`, `Problem–Solution`, `What Is → What Could Be`, `The Reveal`, `Case Study`, `PARL`, `Roadmap / Future-State`, `Conflict–Struggle–Resolution`, `Converging Ideas`, `Three-Act`, `Hero's Journey`, and `Hero's Journey for Change`.
- **7 Audience Personas × 3 Goals:** `AUDIENCE_PERSONAS` (`executives`, `investors`, `government`, `customers`, `colleagues`, `students_educators`, `technical_experts`) crossed with `GOAL_PROFILES` (`inform`, `persuade`, `inspire`) govern vocabulary, assumed concepts, intensity curves, and copy discipline.
- **Budgeting, Grounding & Normalization:** `waterfillMarkdownSections` budgets long source papers proportionally so late sections are never clipped; `extractPaperNumbers` / `findUngroundedSlideNumbers` (`_paper_numbers`) checks projected figures against source statistics; `detectAudienceCopyLeaks` blocks internal production phrasing; and `enforceLayoutVarietyAndNormalize` enforces layout variety, density caps, and KPI promotion.
- **6-Dimension Editorial Review & Surgical Patching:** Audits the storyboard across `EDITORIAL_DIMENSIONS` (`briefFit`, `story`, `substance`, `economy`, `visualPlan`, `delivery`) and applies targeted `slideIndex` patches while preserving **100% native editable Google Slides API layouts + 2400px SVG vector charts + selective Nano Banana artwork** (never full-slide rasterization).
- **5 One-Tap Narrative Critique Presets (`critiqueWhitePaperSlides`):** `POST /api/research/reports/:reportId/google-slides/critique` runs deterministic timing/grounding/copy-leak checks plus targeted Gemini critique across `counter_narrative` (*Stress-Test Objections*), `throughline` (*Throughline Check*), `belief_shift` (*Belief-Shift Map*), `cold_open` (*Sharper Cold Open*), and `timing` (*Speaking Timing*), returning a ready-to-apply refinement prompt.

### White Paper Quality Gates & 5 Editorial Voices (`cloud/src/services/whitepaper.ts`)
- **Sub-Question Brief & 5 Voices:** `planResearch` generates 3–7 `subQuestions`, 2–3 `expectedDisagreements`, and a thesis-per-section outline (`sectionSpecs`). `authorWhitePaper` writes in the selected `EDITORIAL_VOICES` profile (`briefer`, `operator`, `analyst`, `scholar`, `narrator`).
- **Contract Gate & 3-Persona Review:** `checkWhitePaperContract` computes paragraph-level citation coverage, flags out-of-range `[N]` citations, catches placeholders, and verifies figure anchors. `coherenceAndReviewWhitePaper` runs a full-context review across **Domain Expert**, **Skeptical Reader**, and **Senior Editor** personas and computes `computeWhitePaperQualityScore` (0–100) alongside live citation coverage %.

### 2-Host Podcast Studio (`cloud/src/services/whitepaper-extras.ts`)
- `startFullWhitePaperAudioJob` supports both single-voice `audiobook` and two-voice `podcast` formats (`Host` + contrasting Gemini TTS `Cohost` via `pickContrastingCohostVoice`) across 6 `PodcastStyle` modes (`conversational`, `educational`, `interview`, `storytelling`, `debate`, `newscast`), passing every turn/chunk through `scrubForSpokenAudio` to strip Markdown, URLs, `[N]` citations, LaTeX, and stage directions before parallel TTS synthesis and `ffmpeg` M4A stitching.

### Infographic Studio (`cloud/src/services/infographic-studio.ts`)
- `startWhitePaperInfographic`, `startStandaloneInfographic`, and `refineWhitePaperInfographic` run grounded structured planning (`planInfographic` + `normalizeInfographicPlan`) and high-resolution **Nano Banana Pro** rendering (`renderInfographicImage`) in **Portrait (`3:4`)** or **Landscape (`16:9`)** aspect ratios, with optional non-fatal Drive filing into **`Meeker Infographics`** and full in-place refinement/orientation switching.

### How Google Slides API v1 Ingests Images Securely
Google Slides API `createImage` requires Google's backend to fetch each image over HTTPS during `batchUpdate` without user OAuth headers. To stay **100% multi-instance safe on Cloud Run** without ever making Drive files public:
1. Each slide visual (Nano Banana 3/Pro or 1800px rasterized SVG chart) is saved under `users/{uid}/researchReports/{reportId}/assets/{assetId}`.
2. `slides-studio.ts` mints a 256-bit cryptographically random token in Firestore (`ephemeral_slide_media/{token}`) with a 15-minute TTL.
3. Google Slides' image fetcher calls `GET /api/slides/media/:token` (unauthenticated read-only route validated strictly against `/^[a-f0-9]{48}$/` and `expiresAt > Date.now()`), ingests the image bytes permanently into Google's presentation storage, and `slides-studio.ts` immediately deletes every token in its `finally` block.

### Calibrated Decision Layer (`cloud/src/services/decisions.ts`)
When `GEMINI_API_KEY` is configured (opt-in; zero client changes required), Meeker uses the **Gemini Decisions API (`gemini-decision-1`)** over `@google/genai` (`vertexai: false, apiVersion: "v1beta"`) for zero-output-token calibrated probability gates across five server-side hot paths (all emitting live `author: "decisions_api"` telemetry into **Settings → ADK Event Stream**):
1. **Multimodal Google Slides Vision QA (`evaluateSlideThumbnailsWithDecisions`):** Runs 6 parallel binary/choice/rubric questions per high-res slide thumbnail (`has_text_overflow`, `has_element_collision`, `has_visual_crop_issue`, `has_contrast_issue`, `recommended_fix`, `polish_score 0..4`) to drive deterministic `batchUpdate` geometry patches.
2. **Single-Pass White Paper & Sheets Source Grading (`gradeResearchSourcesWithDecisions`):** Grades up to 32 candidate citations in one call (`authority 0..3`, `relevance 0..3`, `is_stale_or_fluff`) to drop low-authority/SEO links before Lead Author or Sheets Workbook synthesis.
3. **Autonomy Consent Gate (`evaluateAutonomyGateWithDecisions`):** Distinguishes explicit commands from ambient speech or STT artifacts before auto-executing under `Consent` mode.
4. **Live Meeting Chunk Triage (`triageMeetingChunkWithDecisions`):** Skips heavy generative extraction on small-talk/filler 25-second chunks while flagging decisions, action items, and open questions in ~250 ms.
5. **Apple Reminders List Auto-Routing (`routeReminderListWithDecisions`):** Matches captured tasks against your real on-device Apple Reminders lists (e.g., routing grocery items to your grocery list when confidence ≥ 65%) and stores `suggestedReminderListId` / `suggestedReminderListName` on the task.

When `GEMINI_API_KEY` is omitted, every call falls back cleanly to Vertex AI / deterministic heuristics. Validate end-to-end live accuracy locally with `cd cloud && npm run bench:decisions`.

### How Large Audiobooks Avoid Firestore Limits
`FirestoreStore.saveWhitePaperAssetBlob` (`cloud/src/services/firebase.ts`) supports:
1. **Optional Private GCS Bucket (`RESEARCH_STORAGE_BUCKET`):** Streams directly to Google Cloud Storage with a 250-byte Firestore metadata pointer.
2. **Default Zero-Config Firestore Chunked Storage:** Splits binaries into **350 KB chunks** written via bounded-concurrency **independent single-document `set()` calls** (never multi-document `WriteBatch` transactions, making `3 INVALID_ARGUMENT: datastore transaction or write too big` impossible) and reads them back in paginated 16-chunk pages.

---

## 4. Single-Source-of-Truth iOS + Widget + Cloud Sync

```mermaid
flowchart LR
    APP["Meeker.app"] -- "POSIX flock() + stateVersion" --> AG["App Group JSON<br/>(group.com.meeker.shared)"]
    WID["MeekerWidgets.appex"] -- "POSIX flock() + stateVersion" --> AG
    APP <--> KC["Shared Keychain Access Group<br/>(Firebase + Google OAuth Tokens)"]
    WID <--> KC
    AG -- "OfflineMutationQueue<br/>(coalesced create/update/complete/dismiss)" --> API["Cloud Run API"]
    API <--> FS["Cloud Firestore<br/>(Authoritative Remote State)"]
    FS -- "ActionSyncMerger (authoritativeRemote: true)<br/>Monotonic .dismissed Tombstones" --> APP
```

- **Monotonic Deletion Tombstones:** Once an item is dismissed/deleted locally or remotely, `ActionSyncMerger` treats `.dismissed` as terminal regardless of clock skew, and `computeDivergentMutationsToPush` pushes any local mutations back upstream before reconciling.
- **No Dual-Cache Drift:** EventKit owns Apple Reminders (`model.appleReminders`); Firestore owns Meeker cloud actions (`model.actionItems`); they link cleanly by `appleEventId` and deduplicate in the UI without copying raw Apple Reminders into Firestore.

---

## 5. REST & WebSocket API Reference

All `/api/*` endpoints (except `/healthz`, `/api/health`, `/api/config`, `/api/openapi.json`, `/api/slides/media/:token`, `/api/cron/proactive-briefings`, and public share reader routes `/r/:token` + `/r/:token/audio`) require `Authorization: Bearer <firebase-id-token>` (unless `ALLOW_SANDBOX_AUTH=true` in local dev) and accept an optional `X-Meeker-Workspace-Token: <google-oauth-access-token>` header. Responses ≥ 1 KB are transparently gzip-compressed (`Content-Encoding: gzip`) via Node's built-in `zlib`, and every response carries HSTS and security hardening headers.

| Method & Path | Purpose |
| :--- | :--- |
| `GET /healthz`, `GET /api/health` | Liveness, version (`2.3.0`), model config, `decisionsApiEnabled`, `apnsConfigured`, Firestore readiness, memory RSS & uptime. |
| `GET /api/config` | Public runtime config (active models, voice list, `decisionsApiEnabled`, `apnsConfigured`, Memory Bank ID, OAuth client ID). |
| `GET /api/events/stream` | Authenticated per-user **Real-Time Multi-Device SSE Sync** stream pushing `< 200 ms` `action_upsert`, `action_delete`, `report_update`, `session_upsert`, `session_delete`, and `preferences_update` events across all foregrounded iOS/iPadOS devices. |
| `GET /api/openapi.json` | Machine-readable OpenAPI 3.1 specification. |
| `POST /api/live` | Streaming NDJSON capture (`proof` → `summary` → `plan` + optional edit reconciliation). |
| `POST /api/analyze` | Finalize session transcript, extract actions, archive to Firestore & Memory Bank. |
| `POST /api/stt/transcribe` | Cloud Speech / Gemini audio transcription fallback (WAV/M4A with MIME & size bounds). |
| `POST /api/tts/speak` | Synthesize clean zero-prompt-leak WAV speech via Gemini 3.8 Flash TTS. |
| `GET /api/sessions`, `PATCH /api/sessions/:id`, `DELETE /api/sessions/:id` | List, rename/edit transcript, or cascade-delete captured sessions. |
| `GET /api/actions`, `POST /api/actions`, `PATCH /api/actions/:id`, `DELETE /api/actions/:id` | Full CRUD on Calendar Events, Tasks, and Research items. |
| `POST /api/actions/:id/approve`, `POST /api/actions/:id/complete`, `POST /api/actions/:id/undo` | Execute, complete, or roll back Google Workspace actions (Calendar/Tasks/Drive). |
| `POST /api/actions/:id/research` | Run grounded Google Search (`brief` / `deep` / `compare`). |
| `POST /api/research/:itemId/whitepaper` | Start async Publication White Paper Studio job (`202 Accepted`, optional `editorialVoice`, Sub-Question Brief, contract gate & 3-Persona Coherence Review). |
| `GET /api/research/reports/:reportId` | Fetch white paper status, progress, markdown, sources, assets, Docs/Slides/Audio metadata. |
| `GET /api/research/reports/:reportId/assets/:assetId` | Download visual asset (SVG/PNG/JPEG) or full-paper M4A audiobook (`audio-full`). |
| `POST /api/research/reports/:reportId/assets/:assetId/regenerate` | Regenerate a single visual figure with custom art direction. |
| `GET /api/research/reports/:reportId/html`, `.../bundle.zip` | Download standalone styled HTML or full portable Markdown + Assets `.zip`. |
| `POST /api/research/reports/:reportId/google-doc` | Export illustrated White Paper as native Google Doc + Drive visuals subfolder. |
| `POST /api/research/reports/:reportId/google-slides` | Start async Google Slides Studio v3 job (`202 Accepted`, 5–30 custom slides, Presentation Narrative Engine v3 with 13 arcs, 7×3 Personas/Goals, waterfill budgeting, `_paper_numbers` grounding gate, 6-dimension review, 15 native layouts, Brand Kit, Vision QA). |
| `POST /api/research/reports/:reportId/google-slides/refine` | Surgically refine an existing Google Slides deck in place (`202 Accepted`, preserving the exact Drive URL). |
| `POST /api/research/reports/:reportId/google-slides/critique` | Run one of 5 Narrative Critique presets (`counter_narrative`, `throughline`, `belief_shift`, `cold_open`, `timing`) returning structured findings and a one-tap apply-to-slides refinement prompt. |
| `POST /api/research/reports/:reportId/infographic` | Start async Infographic Studio job from a White Paper or Brief (`202 Accepted`, Portrait `3:4` or Landscape `16:9`, optional `"Meeker Infographics"` Drive backup). |
| `POST /api/research/infographic` | Start standalone grounded research + Infographic Studio job (`202 Accepted`, Portrait `3:4` or Landscape `16:9`). |
| `POST /api/research/reports/:reportId/infographic/refine` | Refine an existing Infographic in place or switch orientation (`3:4` ↔ `16:9`, `202 Accepted`). |
| `GET /api/research/reports/:reportId/infographic/image` | Stream the rendered high-resolution Infographic image asset. |
| `POST /api/research/reports/:reportId/google-sheet` | Start async Executive Google Sheets Studio job (`202 Accepted`) converting a White Paper or Research Brief into a multi-tab Google Sheet with live formulas. |
| `POST /api/research/reports/:reportId/google-sheet/refine` | Surgically refine an existing Google Sheet in place (`202 Accepted`, adding columns, forecasts, formulas, or new tabs on the same Drive URL). |
| `POST /api/research/reports/:reportId/refine` | Surgically refine an existing completed White Paper (`202 Accepted`) with targeted live Google Search and optional new SVG data chart. |
| `POST /api/research/google-sheet` | Start standalone grounded data-research + multi-tab Google Sheet job (`202 Accepted`) saved directly into `Meeker Sheets`. |
| `POST /api/research/reports/:reportId/share`, `DELETE .../share` | Create/refresh or immediately revoke an opt-in 256-bit Shareable Web Reader link. |
| `GET /r/:token`, `GET /r/:token/audio` | Public zero-JS CSP-locked interactive HTML reader (with `ETag`) and HTTP `206 Range` M4A audiobook stream. |
| `GET /api/slides/media/:token` | Short-lived 256-bit ephemeral image endpoint for Google Slides API ingestion (auto-purged). |
| `POST /api/research/reports/:reportId/audio` | Start async Full-Paper M4A Audiobook or 2-Host Podcast job (`202 Accepted`, `format: "audiobook" \| "podcast"`, 6 `podcastStyle` modes). |
| `GET /api/briefing`, `POST /api/briefing/test-push` | Timezone-aware Daily Briefing + conflict check, and on-demand test push dispatch. |
| `POST /api/devices/register`, `DELETE /api/devices/:deviceId` | Register or unregister iOS APNs / FCM push tokens and Morning Briefing schedule preferences. |
| `POST /api/cron/proactive-briefings` | Cloud Scheduler cron hook (constant-time `X-Meeker-Cron-Secret` auth) dispatching timezone-due Morning Briefings. |
| `POST /api/meetings/start`, `POST .../chunk`, `PATCH .../speakers`, `POST .../finalize`, `GET /api/meetings` | Real-Time Live Meeting Mode (chunked diarization, live decisions/actions, speaker renaming, final Minutes + Docs/Slides recap). |
| `POST /api/memory/ask`, `POST /api/memory/save` | Query or persist memories across Vertex AI Memory Bank & Firestore mirror. |
| `GET /api/preferences`, `PATCH /api/preferences` | Sync user preferences (autonomy, voice, thinking level, report style, Brand Kit, Morning Briefing schedule, Reminders prefs, notifications). |
| `GET /api/widget-snapshot` | Compact payload optimized for iOS Home/Lock Screen widgets. |
| `GET /api/adk/events`, `DELETE /api/adk/events` | Inspect or clear live `@google/adk` telemetry stream. |
| `POST /api/account/merge-anonymous` | Seamlessly migrate anonymous Firebase session data when signing in with Google. |
| `WS /ws/live` | Bidirectional Gemini 4 Live (`v1beta`, background reasoning `interactionStatus`, Proactive Video) / Vertex Gemini 3.8 Live Voice + Camera Companion with 20 non-blocking tools & On-Device EventKit RPC. |
