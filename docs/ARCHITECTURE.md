# Meeker — System Architecture & API Reference (v3.0.0)

Meeker builds directly upon the clean multi-agent architecture introduced in [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent) and extends it across five coordinated subsystems:
1. **Streaming ADK Voice-to-Action Capture & System-Wide File Ingestion** (`Open In Meeker` + Mac Catalyst / iPad Drag-and-Drop)
2. **Bidirectional Gemini Live Voice/Vision (`35` Non-Blocking Tools) + Live Socratic Tutor + On-Device EventKit RPC**
3. **Unified Project Workspace, Courses/Collections & 21-Theme Multi-Variant Peer-Artifact Studios** (**`Brief` · `Sources` · `Artifacts` · `Studio`** treating all **14 artifact types** as equal peers: **White Paper**, **Tutorial Studio**, **Study Deck v2** (occlusion, exam-date SM-2, Voice Quiz, `.apkg`), **Interactive Explainer** (safe-eval live HTML5 simulations), **Knowledge Map** (prerequisite DAG & causal graphs), **Timed Practice Exam** (auto-graded diagnostics + PencilKit ink + remediation), **Weighted Decision Matrix** (live sliders, sensitivity flip, Commit Actions to Today), **Standalone Slide Deck v4** (native HTML5 + `.pptx` + Google Slides), **Purpose-Built Document Studio** (6 templates, `.docx`/PDF + Google Docs), **Native Data Workbook & What-If Model** (`.xlsx`/`.csv`, live What-If sliders + Google Sheets), **Hybrid Vector-Native Infographic v2** (4 formats + 6-card carousels), **Interactive Audio Studio v2** (transcripts + Ask the Host), **3-Mode Video**, and **2.5D Parallax Story**, audited by the **PaperViz Stylist & Multi-Round Vision Critic**)
4. **Resiliency, Concurrency & Zero-Heap Streaming Infrastructure** (GCS `206` byte-range streaming, Firestore `.select(...)` + `ETag`, `StudioJobRegistry`, stale-job reaper, `SIGTERM` drain, `STUDIO_RENDER_SEMAPHORE`)
5. **Cross-Process & Multi-Instance Single-Source-of-Truth Sync** (Firestore `onSnapshot` SSE bridge, `StudyReviewNudge` widget/briefing pipeline, bounded LRU caches, POSIX `flock()`, monotonic tombstones)

---

## 1. End-to-End Platform Architecture & Service Inventory

```mermaid
flowchart TB
    subgraph IOS["Apple Client (Swift 6 · iPhone / iPad / Mac Catalyst)"]
        APP["Meeker.app<br/>Capture · Today (Study Sprint Nudges) · Projects (Courses & Drop) · Memory · Open In"]
        LIVE["LiveCompanionEngine<br/>16kHz PCM · Proactive Camera · Live Socratic Tutor · Snap & Tutor"]
        STUDIO_UI["Unified Project Workspace<br/>Brief · Sources · Artifacts (Grid/List & Sort) · Studio (9 Equal Peer Artifacts) · PencilKit Check Ink"]
        CACHE["MeekerMediaCache · ParallaxStoryCache (150MB LRU) · WhitePaperAssetCache<br/>Bounded NSCache + Off-Main-Thread LRU Disk Pruner"]
        EK["EventKitBridge<br/>Calendar + Multi-List Apple Reminders"]
        STORE["SharedStore (POSIX flock) + KeychainTokenStore"]
        APP <--> STORE
        APP <--> EK
        LIVE <--> EK
        APP --> STUDIO_UI
        STUDIO_UI <--> CACHE
        APP --> LIVE
    end

    subgraph CLOUD["Google Cloud Run (cloud/src/) — Express + TypeScript + @google/adk"]
        ORCH["agents/orchestrator.ts<br/>SequentialAgent + ParallelAgent (NDJSON)"]
        LIVESRV["services/live-companion.ts (/ws/live)<br/>Gemini Live · 28 Tools · Live Tutor · Snap & Tutor"]
        BYOS["services/source-ingestion.ts<br/>SSRF Guard · Magic Bytes · Gemini Multimodal Extract · originKind"]
        THEMES["services/visual-themes.ts & paperviz-engine.ts<br/>21 Visual Themes · PaperViz Stylist & Multi-Round Vision Critic"]
        TUT["services/tutorial-studio.ts & tutorial-math.ts<br/>XeLaTeX PDF · SymPy · Worksheets · Drills · Cram Sheets · Commute Audio"]
        WP["services/whitepaper.ts & whitepaper-extras.ts<br/>5 Voices · Multi-Variant Editions (≤ 6, wp-md-*) · Web Enrichment · Docs · Podcast"]
        PARALLAX["services/parallax-studio.ts<br/>Nano Banana 3 Native RGBA · z-scene/mid/near · Nonce-CSP HTML"]
        SLIDES["services/slides-studio.ts & narrative-engine.ts<br/>13 Arcs · 15 Native Layouts · Native RGBA Cutouts · Vision QA"]
        INFO["services/infographic-studio.ts<br/>3:4 & 16:9 · Multi-Variant (up to 12)"]
        VIDEO["services/video-studio.ts<br/>Explainer · 2.5D Parallax (1.0x/2.2x/3.8x) · Veo 3.1 · mov_text + VTT"]
        SHEETS["services/sheets-studio.ts<br/>Multi-Tab Workbooks · Live Formulas"]
        RESIL["utils/resilience.ts<br/>StudioJobRegistry · Reaper · SIGTERM · STUDIO_RENDER_SEMAPHORE"]
        SYNC["services/sync-events.ts (/api/events/stream)<br/>Multi-Instance Firestore onSnapshot SSE Bridge"]
        SHARE["services/share-reader.ts (/r/:token, /story & /tutorial)<br/>Zero-JS Reader · Nonce-CSP 2.5D Story · Two-Way Student Study Sync (/checkin)"]
    end

    subgraph GCP["Google Cloud, Vertex AI & Firebase"]
        VERTEX["Vertex AI + Gemini Decisions API<br/>Gemini 4 Hydrogen · Neon · Carbon · 3.8 Live · TTS · gemini-decision-2<br/>Omni 1.2 / Veo 3.1 · Nano Banana 3 & 2.1 · Memory Bank"]
        FS["Cloud Firestore + Firebase Auth<br/>users/{uid}/... · .select() Projection · _meta/sync_signal"]
        GCS["Cloud Storage (RESEARCH_STORAGE_BUCKET)<br/>Zero-Heap 206 Byte-Range Media Streaming"]
        GWS["Google Workspace<br/>Calendar · Tasks · Drive · Docs · Slides · Sheets"]
    end

    APP -- "HTTPS + NDJSON / ETag 304 / SSE" --> ORCH
    APP -- "BYOS Upload / URL" --> BYOS
    LIVE <-- "WebSocket (/ws/live)" --> LIVESRV
    STUDIO_UI -- "Async 202 Jobs + 206 Media Stream" --> VIDEO
    STUDIO_UI -- "Async 202 + Offline Layer Bundle" --> PARALLAX
    STUDIO_UI --> WP
    STUDIO_UI --> SLIDES
    STUDIO_UI --> INFO
    STUDIO_UI --> SHEETS

    THEMES -.-> PARALLAX
    THEMES -.-> SLIDES
    THEMES -.-> INFO
    THEMES -.-> VIDEO
    THEMES -.-> WP
    RESIL -.-> WP
    RESIL -.-> PARALLAX
    RESIL -.-> SLIDES
    RESIL -.-> INFO
    RESIL -.-> VIDEO
    RESIL -.-> SHEETS

    BYOS --> VERTEX
    ORCH --> VERTEX
    LIVESRV --> VERTEX
    WP --> VERTEX
    PARALLAX --> VERTEX
    SLIDES --> VERTEX
    INFO --> VERTEX
    VIDEO --> VERTEX
    SHEETS --> VERTEX

    WP --> FS
    PARALLAX --> FS
    SLIDES --> FS
    INFO --> FS
    VIDEO --> FS
    SHEETS --> FS
    SYNC <--> FS
    VIDEO --> GCS
    PARALLAX --> GCS
    WP --> GCS
    INFO --> GCS
    SHARE --> GCS

    SLIDES --> GWS
    WP --> GWS
    INFO --> GWS
    VIDEO --> GWS
    SHEETS --> GWS
```

### Backend Service Inventory (`cloud/src/`)

| Module | Responsibility |
| :--- | :--- |
| `agents/orchestrator.ts`, `agents.ts`, `skills.ts`, `transcriber.ts` | Canonical `@google/adk` `SequentialAgent` + `ParallelAgent` capture pipeline, disfluency guard, rolling summary, intent classifier, and `chrono-node` temporal resolver. |
| `services/live-companion.ts` | Stateful `/ws/live` proxy for Gemini Live on Vertex AI and the Developer API with Proactive Video, **23 non-blocking tools** (including `create_parallax_story`), and bidirectional On-Device EventKit RPC. |
| `services/source-ingestion.ts` | **BYOS Source Ingestion Pipeline** — SSRF-guarded URL fetching, YouTube extraction, magic-byte validation for PDF/image uploads, Gemini multimodal summarization/excerpting (`userSources`), `ProjectOriginKind` tracking (`user_sources` → `hybrid` when combined with web research), and one-tap "After Import" studio auto-launch (including `whitepaper` strictly from private BYOS sources and `parallax_story`). |
| `services/visual-themes.ts` | Canonical catalog of **20 curated light & dark Visual Themes** across 5 categories (`executive`, `editorial`, `technical`, `illustrated`, `dark`) powering Multi-Variant White Papers, 2.5D Parallax Stories, Infographics, Slides, Google Docs, and Video Studio. |
| `services/parallax-studio.ts` | **Interactive 2.5D Parallax Story Studio (v2.7.0)** — 3–5 chapter layered storyboards, Vertex AI `gemini-nano-banana-3` native 4-channel RGBA transparency (`Background.OPAQUE` `z-scene` + reference-conditioned `Background.TRANSPARENT` `z-mid` & `z-near`), pure-FFmpeg alpha-haze cleaner (`cleanRgbaPngBuffer`), monumental Z-sandwiched cover title, per-request 128-bit CSP-nonce interactive HTML renderer (`renderParallaxStoryHTML`), strict layer allowlisting (`getAllowedStoryLayerAssetIds`), `prefers-reduced-motion` support, and up to 6 themed variants per report. |
| `services/video-studio.ts` | **3-Mode Video Studio** — **`Explainer`** 6-scene cutout plates (`rsvg-convert` + artwork-only Ken Burns), **`2.5D Parallax`** (`mode: "parallax"`, full-bleed Z-sandwiched cinema title cover + 3 independent Vertex Nano Banana 3 depth planes at `1.0x / 2.2x / 3.8x` drift composited smoothly via FFmpeg strictly inside locked editorial margins), and **`Cinematic (Veo)`** 5-segment Vertex AI **Veo 3.1** Hybrid with boomerang `xfade`, `-15 LUFS` mastering, `mov_text` + WebVTT captions, `VideoChapter` offsets, in-place refine, and `Meeker Videos` Drive backup. |
| `services/whitepaper.ts` | Multi-stage White Paper Studio (Sub-Question Brief, 6 parallel grounded search tracks, 5 Editorial Voices, `checkWhitePaperContract`, 3-Persona Coherence Review, Hybrid Nano Banana + SVG Visual Studio, in-place refine), **Multi-Variant Styled White Papers (v2.8.0)** (`generateWhitePaperVariantForReport`, `getWhitePaperVariantContent`, `synthesizeLegacyWhitePaperVariants` — up to 6 rolling editions stored as `wp-md-<variantId>` blobs from Web Research OR strictly private BYOS sources with zero web search), and **Web Research Enrichment** (`enrichProjectWithWebResearch`, upgrading `user_sources` → `hybrid`). |
| `services/immersive-podcast.ts`, `services/immersive-mix.ts` | Immersive settings validation, source-grounded dialogue and cue planning, instrumental synthesis, effects, speech ducking and a 30-second preview mix. |
| `services/whitepaper-extras.ts` | Full-Paper M4A Audiobook & **2-Host Podcast Studio** (6 styles, `scrubForSpokenAudio`, `ffmpeg` AAC encoding) + **Themed Google Docs Multi-Variant Export** (up to 12 variants + `Visual Assets` Drive folder). |
| `services/narrative-engine.ts` & `services/slides-studio.ts` | **Presentation Narrative Engine v3** (13 arcs, 7×3 Personas/Goals, waterfill budgeting, `_paper_numbers` grounding, 6-dim editorial review, 5 critiques) + native editable Google Slides API v1 renderer (15 layouts, 20 themes, WCAG AA adaptation, **Native Transparent-Cutout RGBA Visuals** via Vertex Nano Banana 3 `Background.TRANSPARENT` + FFmpeg `alpha < 24` fringe cleaning, dark-mode SVG charts, 2-pass Vision QA, up to 12 variants). |
| `services/infographic-studio.ts` | Portrait `3:4` & Landscape `16:9` Infographic Studio with 20 Visual Themes, dark-canvas prompt guards, Nano Banana 3 4K rendering, in-place refine, multi-variant history (up to 12), and `Meeker Infographics` Drive backup. |
| `services/sheets-studio.ts` | Multi-tab Executive Google Sheets Studio with grounded research, live Excel/Sheets formulas, formula-injection sanitization, `Meeker Sheets` filing, Drive HTML→Sheet fallback, and in-place refine. |
| `services/chart-svg.ts` & `services/report-html.ts` & `services/brand-kit.ts` | Deterministic vector SVG charts (`bar`, `horizontalBar`, `line`, `donut`, `waterfall` with light/dark canvas matching), standalone styled HTML/PDF templates, and WCAG-checked Brand Kit palette/logo handling. |
| `services/decisions.ts` | Opt-in calibrated **Gemini Decisions API (`gemini-decision-2`)** probability gates across 5 hot paths (Slides Vision QA, Source Authority Grading, Autonomy Consent Gate, Meeting Chunk Triage, Apple Reminders List Auto-Routing). |
| `services/share-reader.ts` | Zero-JS (`script-src 'none'`) revocable 256-bit Shareable Web Reader (`/r/:token`) with HTML5 `<audio>`, HTML5 `<video>`, poster thumbnail, WebVTT `<track>` captions, and opt-in CTA card linking straight to the hardened **`/r/:token/story`** 2.5D Parallax Story experience. |
| `services/meeting-studio.ts` | Real-Time Live Meeting Mode (bounded 25s diarized chunks, fast Decisions API chunk triage, live decisions/questions/actions, speaker renaming, Executive Minutes + Docs/Slides recap). |
| `services/firebase.ts` | Authoritative `FirestoreStore` with `.select(...)` artifact field projection (including `originKind`, `whitePaperVariants`, `whitePaperVariant*`, and `enrich*`), dual storage backend (**zero-heap GCS byte-range streaming** via `RESEARCH_STORAGE_BUCKET` + 350 KB chunked Firestore fallback), and ephemeral slide media tokens. |
| `services/sync-events.ts` | Tenant-isolated multi-device SSE hub (`/api/events/stream`) with **multi-instance Firestore `onSnapshot` sync bridge** (`users/{uid}/_meta/sync_signal`). |
| `services/push-notifications.ts` & `services/workspace-tools.ts` & `services/memory.ts` & `services/adk-events.ts` | Native HTTP/2 Apple APNs ES256 + FCM push dispatch, Google Workspace Calendar/Tasks/Drive/Docs/Slides/Sheets adapters, Vertex AI Memory Bank + Firestore mirror, and live ADK event telemetry. |
| `utils/resilience.ts` | Unified `withRetry` (transient HTTP/gRPC/network classification + jitter + timeout), `STUDIO_RENDER_SEMAPHORE`, `StudioJobRegistry` (including `whitepaper_variant`), `reapStaleStudioReport`/`reapStaleStudioJobsForItems`, and `interruptActiveStudioJobsOnShutdown` (`SIGTERM` drain). |

---

## 2. ADK Voice-to-Action Capture Pipeline

Inherited and evolved from `milesLV/Scribant-Agent`'s `@google/adk` design, every capture route (`/api/live` and `/api/analyze`) runs through one canonical `SequentialAgent` orchestrator (`cloud/src/agents/orchestrator.ts`):

```mermaid
flowchart LR
    INPUT["Spoken / Typed Transcript<br/>(local time + IANA TZ)"] --> PROOF["proofreader<br/>(LlmAgent · Gemini 4 Hydrogen)"]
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
  - Streaming NDJSON lets the iOS app render proofread corrections within ~600 ms while summary and intent extraction finish concurrently.
  - Per-stage retry handles transient Gemini rate limits without redoing completed stages.

---

## 3. Bidirectional Gemini Live Voice/Vision + On-Device EventKit RPC

Cloud Run authenticates the iOS WebSocket and selects the Live model in [live-companion.ts](../cloud/src/services/live-companion.ts). Vertex AI defaults to `gemini-3.8-live` in `us-central1` when the project location is `global`. The optional Developer API (`v1beta`) defaults to `gemini-4-live` and accepts the app’s thinking level.

`GEMINI_LIVE_MODEL` overrides the primary model. If the Developer API hits a quota or connection error before returning audio, the server can retry once on Vertex AI. That retry uses `GEMINI_LIVE_VERTEX_FALLBACK_MODEL` or `gemini-3.8-live`, independently of the primary override. The server waits for setup to succeed or both attempts to fail before reporting the initial connection result to iOS.

```mermaid
sequenceDiagram
    participant iOS as iPhone (LiveCompanionEngine + EventKitBridge)
    participant CR as Cloud Run (/ws/live)
    participant GL as Gemini Live

    iOS->>CR: WebSocket connect + start (Firebase JWT, TZ, Calendar & Reminders snapshot)
    CR->>GL: Open Live session (Today reminders + list directory + 23 NON_BLOCKING tools)
    loop Real-Time Duplex Media + Keepalive Ping Watchdog
        iOS->>CR: 16kHz PCM audio chunks + optional Proactive Camera JPEG frames
        CR->>GL: Forward audio/video frames
        GL-->>CR: 24kHz PCM audio + input/output transcriptions
        CR-->>iOS: Stream audio (half-duplex echo gated) + transcript bubbles
    end
    Note over iOS,GL: Example: "Add those recipe ingredients to my Farmer's Market list"
    GL->>CR: toolCall: create_apple_reminders(list_name: "Farmer's Market", items: [...])
    CR->>iOS: WS message: device_tool_request(callId, tool, args)
    iOS->>iOS: EventKitBridge fuzzy-matches list & commits atomically via EKEventStore.commit()
    iOS-->>CR: WS message: device_tool_response(callId, result)
    CR-->>GL: toolResponse(status: "created", count: 8, listName: "Farmer’s Market")
    GL-->>iOS: Speaks natural confirmation ("Added all 8 ingredients to Farmer's Market!")
```

- **Cloud Run Session Affinity:** Deployed with `--session-affinity` and `--timeout=1800` so long-lived WebSocket connections stay pinned cleanly.
- **Client-Side Connection & Audio Resiliency (`LiveCompanionEngine.swift`):**
  - **Mid-Session Auto-Reconnect:** On unexpected socket closure, reconnects automatically using bounded exponential backoff (`[600, 1400, 3000, 5500]` ms) while refreshing auth headers and preserving active `cameraEnabled` state.
  - **Ping Watchdog:** Sends periodic WebSocket pings and tears down dead half-open cellular sockets after 2 consecutive missed pings so reconnect fires immediately.
  - **Hardware Route & Interruption Recovery:** Observes `.AVAudioEngineConfigurationChange` (Bluetooth/AirPods HFP sample-rate switches) and `AVAudioSession.interruptionNotification` (phone calls, Siri) to pause and cleanly restart `AVAudioEngine` without losing voice playback.
- **Timezone Fidelity:** Apple Calendar events are snapshotted with explicit local RFC 3339 offsets (`TimeZone.current`), and `get_calendar_schedule` filters day boundaries in the user's exact IANA timezone — eliminating UTC midnight off-by-one bugs.

---

## 4. Unified Project Knowledge Hub & Peer-Artifact Creative Studios (v2.8.0)

All long-running creative studios run as **non-blocking background cloud jobs** (`202 Accepted`) registered in `StudioJobRegistry`, gated by `STUDIO_RENDER_SEMAPHORE` where CPU/memory intensive, with persistent Firestore checkpoints, real-time SSE progress events, and push completion alerts. In **v2.8.0**, every research project separates its **Knowledge Layer** (`Brief` + `Sources`) from its **8 Equal Peer Artifacts** (`Studio`):

```mermaid
flowchart TB
    BYOS["BYOS Sources (up to 10/project)<br/>URL · YouTube · PDF · Image · Text/MD<br/>(originKind: user_sources)"] --> STORE
    ENRICH["POST .../enrich-research<br/>On-Demand Web Search Enrichment<br/>(upgrades user_sources → hybrid)"] --> STORE
    REQ["POST /api/research/:itemId/whitepaper"] --> PLAN["Stage 1: Editorial Architect<br/>Sub-Question Brief (3–7) + Disagreements + Thesis Outline"]
    PLAN --> SEARCH["Stage 2: 6 Parallel Grounded Search Tracks<br/>+ Redirect Resolution + Decisions API Authority Grading"]
    SEARCH --> WRITE["Stage 3: Gemini 4 Neon Lead Author + Carbon 3-Persona QA<br/>5 Editorial Voices + Markdown + KPIs + Figure Contracts"]
    WRITE --> QA["Stage 3.5: checkWhitePaperContract<br/>+ 3-Persona Coherence Review (0–100 Score)"]
    QA --> ART["Stage 4: Hybrid Visual Studio<br/>Nano Banana 3/Pro + Exact Vector SVG Charts"]
    ART --> STORE["Project Knowledge Layer (WhitePaperReport)<br/>Brief · KPIs · Sources · Assets<br/>(GCS Byte-Range Bucket or 350 KB Firestore Chunks)"]
    STORE --> PREWARM["Stage 5: Pre-Warm Summary Audio (TTS)"]

    THEMES["20 Curated Visual Themes<br/>(Light & Dark · WCAG Tokens)"] -.-> WPVAR
    THEMES -.-> PARALLAX
    THEMES -.-> GDOC
    THEMES -.-> GSLIDES
    THEMES -.-> INFO
    THEMES -.-> VIDEO

    STORE --> WPVAR["POST .../whitepaper-variant<br/>Multi-Variant White Paper (≤ 6 · wp-md-* Blobs)<br/>Web Research or Strictly Private BYOS"]
    STORE --> PARALLAX["POST .../story<br/>Nano Banana 3 Native RGBA (z-scene/mid/near) → 2.5D Story (up to 6)"]
    STORE --> GDOC["POST .../google-doc<br/>rsvg-convert + ffmpeg → Multi-Variant Themed Doc (up to 12)"]
    STORE --> GSLIDES["POST .../google-slides & .../refine<br/>Narrative Engine v3 → Native Slides API v1 + RGBA Cutouts + Vision QA"]
    STORE --> INFO["POST .../infographic & .../refine<br/>Grounded Plan → Nano Banana 3 4K (3:4 / 16:9 · up to 12 variants)"]
    STORE --> VIDEO["POST .../video & .../refine<br/>Explainer · 2.5D Parallax (1.0x/2.2x/3.8x) · Veo 3.1 → 1080p MP4"]
    STORE --> AUDIO["POST .../audio<br/>Audiobook, 2-Host or Immersive Podcast · Gemini TTS → mix → ffmpeg M4A"]
```

### 4.1 Unified Project Knowledge Layer, Multi-Variant White Papers & Modular iOS Workspace (v2.8.0)

- **Project Origin Provenance (`ProjectOriginKind`):** Every `WhitePaperReport` tracks `originKind: "web_research" | "user_sources" | "hybrid"` (projected in Firestore `.select(...)` summaries so cards render origin status without loading full markdown). Creating a project via BYOS sets `originKind: "user_sources"`; attaching user sources to web research or invoking **`POST /api/research/reports/:reportId/enrich-research`** (`enrichProjectWithWebResearch`) merges verified Google Search citations and transitions `originKind` cleanly to `"hybrid"`.
- **Multi-Variant Styled White Papers (`WhitePaperVariant` & `wp-md-<variantId>` Blobs):**
  - `POST /api/research/reports/:reportId/whitepaper-variant` (`generateWhitePaperVariantForReport`) authors a styled White Paper variant parameterized by `style` (`editorial`, `consulting`, `academic`, `technical`, `minimalist`), `editorialVoice`, `visualThemeId` (all 20 themes), `lengthPreset` (`brief`: `1,200–1,800` words vs `comprehensive`: `3,000–4,500` words), and optional `instructions`.
  - **Strictly Private BYOS Contract:** When `originKind === "user_sources"` (zero web sources attached), authoring runs under an explicit privacy & grounding prompt contract forbidding external web searches or ungrounded external citations, attributing findings directly to attached `userSources`.
  - **GCS / Firestore Blob Storage & Cache Reuse:** Each variant's Markdown body is stored as an independent asset blob (`wp-md-<variantId>`) and appended to `whitePaperVariants` (capped at `MAX_WHITEPAPER_VARIANTS = 6` rolling editions; pruned variants clean up obsolete blobs). Matching `(style, visualThemeId, editorialVoice, lengthPreset)` requests without custom instructions return `200 OK` immediately (`cached: true`). `GET /api/research/reports/:reportId/whitepaper-variant/:variantId` (`getWhitePaperVariantContent`) resolves the blob and renders print-ready HTML on demand. Existing legacy reports automatically expose a synthesized primary variant via `synthesizeLegacyWhitePaperVariants`.
  - Tracked end-to-end as `kind: "whitepaper_variant"` in `StudioJobRegistry`, guarded by `STUDIO_RENDER_SEMAPHORE`, auto-reaped after `12 min` if orphaned, and cleanly interrupted on `SIGTERM`.
- **Modular iOS Peer-Artifact Hub & 1-Tap Return Architecture:**
  - **`ProjectWorkspaceViews.swift` (`ProjectWorkspaceSheet`):** Clean 3-tab workspace (`[Brief]` · `[Studio]` · `[Sources]`) backed by flat `Sendable` snapshot structs (`WorkspaceProjectSnapshot`) to minimize SwiftUI release stack frames. `Studio` treats all **8 `PeerArtifactKind` formats** (`whitePaper`, `parallaxStory`, `video`, `infographic`, `slides`, `audio`, `googleDoc`, `googleSheet`) as 100% equal peers in a filterable 2-column gallery with live job progress banners and missing-format quick-create tiles.
  - **`ArtifactCreatorSheet.swift`:** Dedicated unified creation sheet routing to format-specific option controls for all 8 peer formats.
  - **`WhitePaperReaderSheet.swift`:** Distraction-free full-screen reader with inline Style Variant Switcher strip, lazy on-demand variant loading (`GET .../whitepaper-variant/:variantId`), `+ New Style`, vector PDF export, and `/r/:token` web sharing.
  - **`ResearchReportSheet.swift`:** Slimmed backward-compatible entry bridge delegating directly into `ProjectWorkspaceSheet` with `ProjectWorkspaceInitialLaunch` deep links (`.defaultTab`, `.tab(.studio)`, `.openArtifact(...)`, `.createArtifact(...)`).
  - **1-Tap Return from `Today`:** `RecentArtifactsShelfView` renders the collapsible **"Jump Back Into Artifacts"** shelf (`@AppStorage("meeker.recentArtifactsCollapsed")`) on `TodayInboxView`, while redesigned whole-card tappable `ActionItemCard` rows surface a per-card `DeliverableQuickLaunchStrip` (up to 6 deliverables + `+ Create`).

### 4.2 3-Mode Video Studio Pipeline (`cloud/src/services/video-studio.ts`)

Transforms any White Paper, Research Brief, BYOS source bundle, or standalone query into a **1080p 30fps MP4** (`1920×1080` Landscape or `1080×1920` Portrait) across **3 production modes** (`explainer`, `parallax`, `cinematic`), all **20 Visual Themes**, and up to **6 saved `VideoVariant` renders** per report:

```mermaid
flowchart LR
    IN["Report / Query + BYOS Sources<br/>Mode (Explainer · 2.5D Parallax · Cinematic) · Aspect · Narration · Theme"] --> SCRIPT["1. Storyboard & Dialogue Architect<br/>(Gemini 4 Neon · 6 Explainer/Parallax Scenes or 5 Cinematic Segments)"]
    SCRIPT --> TTS["2. Parallel Gemini 3.8 Flash TTS<br/>(2-Host Dialogue or Single Narrator · Strict Scrub)"]
    SCRIPT --> VIS["3. Visual Asset Generation<br/>• Explainer: Nano Banana 3 + SVG Charts + rsvg-convert Cutout Plates<br/>• 2.5D Parallax: Nano Banana 3 RGBA Planes (z-scene/mid/near) + Z-Cover<br/>• Cinematic: 3x Gemini Omni 1.2 / Veo 3.1 Living Clips (Ken Burns fallback) + 2x SVG Data Plates"]
    TTS --> COMP["4. STUDIO_RENDER_SEMAPHORE → ffmpeg Composition<br/>• Explainer: Artwork-only Ken Burns inside evenodd cutout windows<br/>• 2.5D Parallax: Z-sandwiched cover + 1.0x / 2.2x / 3.8x plane drift inside margins<br/>• Cinematic: Boomerang xfade for Veo >10.2s + Lower-Thirds<br/>• Uniform 30fps (timescale 30000) ffprobe xfade stitching"]
    VIS --> COMP
    COMP --> MASTER["5. Broadcast Mastering & Captions<br/>• loudnorm=I=-15:TP=-1.5:LRA=11<br/>• amix=inputs=2:duration=first:normalize=0 + alimiter=0.92<br/>• Native mov_text Soft CC + WebVTT Sidecar (+ optional burnCaptions)<br/>• VideoChapter Offsets + JPEG Poster"]
    MASTER --> OUT["GCS / Firestore Blob Storage<br/>+ Optional 'Meeker Videos' Drive Backup"]
```

- **`Explainer` Mode (6-Scene Editorial Storyboard):**
  - Renders themed editorial plates via **`rsvg-convert`** inside strict safe margins (`SAFE_MARGIN_X = 88`, `SAFE_MARGIN_TOP = 56`, `SAFE_MARGIN_BOTTOM = 150`).
  - On artwork scenes, punches a 100% transparent rounded-rectangle cutout (`fill-rule="evenodd"`) in the SVG plate (`800×600` right-hand `4:3` window in `1920×1080` Landscape; `904×508` top `16:9` window in `1080×1920` Portrait). `ffmpeg` animates **only** the Nano Banana 3 image underneath via `zoompan` (`z='1+0.07*(on/totalFrames)'`) while the surrounding editorial chrome, typography, and KPI callouts remain 100% locked and jitter-free.
  - Quantitative scenes embed exact theme-matched SVG data charts (`chart-svg.ts`) directly into the high-DPI plate.
- **`2.5D Parallax` Mode (`mode: "parallax"` — v2.7.0):**
  - Generates up to 3 synchronized depth planes (`z-scene` opaque base + reference-conditioned `z-mid` & `z-near` native RGBA `Background.TRANSPARENT` layers via Vertex AI `gemini-nano-banana-3`, cleaned with `cleanRgbaPngBuffer(..., { alphaFloor: 20 })`) for the opening cover and visual narrative scenes.
  - **Full-Bleed Z-Sandwiched Cinema Title Cover:** Composites `[0:v] base canvas → [1:v] z-scene (1.0×) → [2:v] locked transparent title overlay → z-mid (2.2×, format=rgba) → z-near (3.8×, format=rgba)` so midground and foreground silhouettes glide in front of the cover display typography.
  - **Locked-Margin Multi-Plane Narrative Slides:** Replaces flat 2D Ken Burns inside the artwork cutout window with **3 independent depth planes drifting at `1.0× / 2.2× / 3.8×`** strictly behind Meeker's locked editorial overlay — preserving exact typography margins, SVG data charts, 2-Host/Narrator TTS, native `mov_text` + WebVTT captions, chapter scrubbing, `-15 LUFS` mastering, Drive backup, and in-place Refine (with seamless fallback to standard Ken Burns if a scene has no foreground depth plane).
- **`Cinematic (Veo)` Mode (5-Segment Veo 3.1 Documentary/Keynote):**
  - Interleaves **3 living-motion scenes** (primary **Gemini Omni 1.2 Flash** `gemini-omni-1.2-flash` via Interactions API when `GEMINI_API_KEY` is configured, falling back seamlessly to **Vertex AI Veo 3.1 Fast** `veo-3.1-fast-generate-001` → `veo-3.0-fast-generate-001`) animated from Nano Banana 3 keyframes with **2 crisp themed Scorecard & Frontier SVG data plates**.
  - When a spoken narration segment exceeds the raw Veo clip length (`> 10.2s`), applies seamless reverse-mirror boomerang `xfade` timing (`fwd → rev` or `fwd → rev → fwd`) so there are **zero freeze frames**, overlaid with translucent upper-left lower-thirds.
  - If any Veo call fails due to quota, safety filter, or regional availability, that individual segment falls back cleanly to smooth full-frame Ken Burns animation on its Nano Banana keyframe without failing the job.
- **Exact Audio-Video Sync & Broadcast Mastering:**
  - Measures every rendered clip via `ffprobe`, extends non-final clips by the exact `xfade` overlap (`XFADE_DURATION_SEC = 0.45s`), and stitches on a uniform `30 fps` / `30_000` timescale so audio and video never drift.
  - Normalizes voiceover with `loudnorm=I=-15:TP=-1.5:LRA=11` (48 kHz stereo), mixes a subtle ambient audio bed using **`amix=inputs=2:duration=first:normalize=0`** (explicitly avoiding `ffmpeg`'s default `normalize=1` half-volume attenuation), and peaks through `alimiter=limit=0.92` before encoding `H.264` + `AAC 192k stereo` with `+faststart`.
- **Toggleable Captions, WebVTT & Chapter Scrubbing:**
  - Every video generates clause-aware caption cues embedded natively as a toggleable **`mov_text`** subtitle stream (`-c:s mov_text`) AND persisted as a **WebVTT sidecar** (`vttAssetId`) served at `/r/:token/video/captions.vtt`. Enabling `burnCaptions: true` additionally composites frosted-glass caption pills into the video frame.
  - Computes cumulative scene boundary timestamps into `VideoChapter[]` (`index`, `title`, `kicker`, `startSeconds`, `endSeconds`) stored on the report and each `VideoVariant`, powering clickable chapter scrubbing in native iOS `AVPlayer`.
- **In-Place Video Refine (`POST /api/research/reports/:reportId/video/refine`):** Revises an existing video's script, focus, production mode (`explainer` | `parallax` | `cinematic`), aspect ratio, narration format, theme, or caption burn-in settings from text or Live Companion (`refine_video_overview`) and appends the refined render into `videoVariants` (capped at `MAX_VIDEO_VARIANTS = 6`).

### 4.3 Interactive 2.5D Parallax Story Studio (`cloud/src/services/parallax-studio.ts` & `ios/Meeker/Views/ParallaxStoryViews.swift`)

Turns any completed `WhitePaperReport` (or BYOS source bundle) into a multi-chapter, scroll- and gyroscope-driven **2.5D Parallax Story** with up to **6 saved `ParallaxStoryVariant` renders** across all **20 Visual Themes**:

```mermaid
flowchart LR
    SRC["WhitePaperReport + BYOS Sources<br/>Visual Theme (20 Themes) · 3–5 Chapters"] --> PLAN["1. Storyboard & Depth Architect<br/>• Opening Z-Sandwiched Cover + Chapters<br/>• Stat Callouts & Contrast-Safe Scrims"]
    PLAN --> NB3["2. Vertex AI gemini-nano-banana-3 Native RGBA<br/>• z-scene: Background.OPAQUE (JPEG base)<br/>• z-mid & z-near: Reference-Conditioned<br/>  Background.TRANSPARENT (4-ch RGBA PNG)"]
    NB3 --> CLEAN["3. Pure-FFmpeg Alpha-Haze Cleaner<br/>(STUDIO_RENDER_SEMAPHORE)<br/>• cleanRgbaPngBuffer (alphaFloor=22)<br/>• Remap [22..245] → [0..245] · Min 25% alpha / 2% solid"]
    CLEAN --> PERSIST["4. Persist Variant + Layer Assets<br/>GCS / Firestore (≤ 6 Variants)<br/>+ Sync parallaxStoryCount"]
    PERSIST --> IOS["5a. Native iOS Player (ParallaxStoryViews.swift)<br/>• MeekerCore.ParallaxStoryCache (150 MB LRU)<br/>• Offline WKWebView + 60 Hz CMMotionManager Gyro<br/>• Recenter Tilt · Depth 3-Plane/Flat 2D · Auto-Play Tour"]
    PERSIST --> WEB["5b. Public Web Story (/r/:token/story)<br/>• Linked from zero-JS /r/:token Reader<br/>• Per-Request 128-Bit CSP Nonce (script-src 'nonce-...')<br/>• Strict Layer Allowlist · Zero External CDNs · Reduced Motion"]
```

- **Reference-Conditioned Native RGBA Pipeline:** For each chapter, `parallax-studio.ts` renders the base atmospheric plate (`z-scene`, `Background.OPAQUE` encoded as crisp JPEG), then passes that base plate as visual reference into Vertex AI **`gemini-nano-banana-3`** with `{ background: "TRANSPARENT", outputMimeType: "image/png" }` to generate lighting-matched midground (`z-mid`) and near-lens (`z-near`) planes.
- **Zero-Dependency FFmpeg Alpha-Haze Cleaning (`cleanRgbaPngBuffer`):** Decodes PNG pixels via `ffmpeg`, zeroes faint alpha haze (`alpha < 22`), smoothly remaps `[22..245] → [0..245]` to retain anti-aliased edges, enforces transparency/solidity quality floors (`MIN_LAYER_TRANSPARENT_PCT = 25`, `MIN_LAYER_SOLID_PCT = 2`), and re-encodes lossless RGBA PNG (`-pred mixed`) with zero native Sharp/Canvas binary dependencies.
- **Z-Sandwiched Cover & Responsive Scrims:** The opening chapter stacks `z-scene` → display headline + subtitle (`copy-cover-sandwiched`) → `z-mid` → `z-near`, creating unmistakable foreground occlusion over the cover title while contrast-checked light/dark scrims keep editorial copy legible on both iPhone portrait and desktop viewports.
- **Offline Native iOS Playback (`ParallaxStoryViews.swift` & `MeekerCore.ParallaxStoryCache`):** Requests `/api/research/reports/:reportId/story/html?localAssets=1` plus each layer asset once, writes an atomic offline bundle (`stories/<safeReportId>_<safeVariantId>/index.html` + `layers/*`) under a `150 MB` LRU budget, and opens it via `WKWebView.loadFileURL` with zero auth/CORS friction. A thread-safe `CMMotionManager` driver streams **60 Hz** pitch/roll into the stage alongside **Recenter Tilt**, **`Depth: 3-Plane` vs `Flat 2D`** comparison toggle, **`Auto-Play Tour`**, and `prefers-reduced-motion` detection.
- **Hardened Public Web Experience (`/r/:token/story`):** Linked from the zero-JS `/r/:token` reader (opt-in via `includeParallaxStory`). Every response mints a fresh **128-bit cryptographic CSP nonce** (`crypto.randomBytes(16).toString("base64")`, enforcing `default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-…'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`), validates layer IDs against an explicit per-variant allowlist (`getAllowedStoryLayerAssetIds`) on `/r/:token/story/layer/:assetId`, loads **zero external CDNs**, and honors `prefers-reduced-motion`.

### 4.4 BYOS Source Ingestion Pipeline (`cloud/src/services/source-ingestion.ts`)

Allows users to attach up to **10 custom sources per project** (`UserSourceKind`: `url` | `youtube` | `pdf` | `image` | `text` | `markdown`) from `Today +` (with one-tap **"After Import"** studio auto-launch, including `autoLaunchArtifact: "whitepaper"` for strictly private BYOS White Papers and `"parallax_story"` for **`2.5D Story`**) or inside the Project Workspace `[Sources]` tab:

```mermaid
flowchart LR
    RAW["User Input<br/>URL · YouTube · PDF · Image · Text/MD"] --> GATE{"Security & Validation Gate"}
    GATE -- "URL / YouTube" --> SSRF["SSRF Guard<br/>Scheme check · DNS A/AAAA resolution<br/>Reject RFC1918 / loopback / link-local / metadata<br/>Re-validate every redirect hop · Byte cap"]
    GATE -- "PDF / Image" --> MAGIC["Magic-Byte Verification<br/>Inspect binary header (%PDF-, PNG, JPEG, WebP, HEIC)<br/>Enforce decoded size ceiling"]
    GATE -- "Text / Markdown" --> SAN["UTF-8 Normalization & Length Bounds"]
    SSRF --> EXTRACT["Gemini Multimodal & Text Extraction<br/>Title · Summary · Key Points · Clean Excerpt · Word Count"]
    MAGIC --> EXTRACT
    SAN --> EXTRACT
    EXTRACT --> ATTACH["Persist UserSourceAttachment<br/>users/{uid}/researchReports/{reportId}.userSources (max 10)<br/>+ Sync userSourceCount on ActionItem"]
    ATTACH --> SYNTH["High-Priority Grounding Context for<br/>2.5D Story · White Paper · Slides · Sheets · Infographic · Audio · Video"]
```

- **SSRF Defense-in-Depth:** Validates URL protocol (`http:`/`https:` only, no embedded credentials), resolves hostnames via DNS prior to socket fetch, rejects all private/reserved IPv4 & IPv6 ranges (`127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16` metadata, `::1`, `fc00::/7`, `fe80::/10`, IPv4-mapped IPv6), and manually follows redirects with strict hop & response-size caps so redirect-based SSRF bypasses are impossible.
- **Magic-Byte File Verification:** Never trusts client-declared MIME types alone — verifies binary file headers (`%PDF-`, PNG `\x89PNG`, JPEG `\xFF\xD8\xFF`, WebP `RIFF...WEBP`, HEIC `ftyp`) before passing bytes to Gemini multimodal extraction.
- **Structured Normalization:** Returns a normalized `UserSourceAttachment` (`id`, `kind`, `title`, `url`/`fileName`/`mimeType`, `summary`, `keyPoints`, `extractedExcerpt`, `wordCount`, `byteSize`, `addedAt`) that can be previewed on iOS, attached to any report (`POST /api/research/reports/:reportId/sources`), or removed cleanly (`DELETE /api/research/reports/:reportId/sources/:sourceId`).

### 4.5 20 Curated Visual Themes & Multi-Variant Rendering (`cloud/src/services/visual-themes.ts`)

- Defines `VISUAL_THEMES` (20 light & dark design systems across `executive`, `editorial`, `technical`, `illustrated`, `dark`), each exporting exact surface/canvas/accent/secondary/ink hex tokens, font pairings (`displayFont`, `bodyFont`, `monoFont`, `docsFontFamily`), `isDark` flag, `infographicDirection`, `slidesArtDirection`, and `docsStyleLabel`.
- **WCAG AA Contrast Adaptation & Dark-Mode Charts:** `slides-studio.ts` evaluates `contrastRatio` and `contrastingInkForRgb` for badges, pills, table headers, and dark-theme canvases, and passes `canvasBgHex` + dark palette tokens into `chart-svg.ts` so vector charts blend seamlessly onto dark slides (e.g., *Vintage Blueprint*, *Compiler's Canvas*, *Eclipse Dark*, *Cyber-Galactic*, *Noir Editorial*, *Vesper Plum & Gold*).
- **Multi-Variant Galleries:** Each creative studio preserves rolling variant histories on `WhitePaperReport` (`whitePaperVariants` ≤ 6 with `wp-md-<variantId>` blobs, `infographicVariants` ≤ 12, `slidesVariants` ≤ 12, `googleDocVariants` ≤ 12, `videoVariants` ≤ 6, `parallaxStoryVariants` ≤ 6) with corresponding summary projections on `ActionItemRecord`.

### 4.6 Presentation Narrative Engine v3 & Native-Alpha Google Slides Studio (`cloud/src/services/narrative-engine.ts` + `slides-studio.ts`)
- **13 Canonical Narrative Arcs (`CANONICAL_ARCS`):** Automatic LLM arc selection + deterministic beat allocation (`allocateBeatCounts`, `assignBeatsToSlides`) across `Learning Journey`, `Data Storytelling`, `Problem–Solution`, `What Is → What Could Be`, `The Reveal`, `Case Study`, `PARL`, `Roadmap / Future-State`, `Conflict–Struggle–Resolution`, `Converging Ideas`, `Three-Act`, `Hero's Journey`, and `Hero's Journey for Change`.
- **7 Audience Personas × 3 Goals:** `AUDIENCE_PERSONAS` (`executives`, `investors`, `government`, `customers`, `colleagues`, `students_educators`, `technical_experts`) crossed with `GOAL_PROFILES` (`inform`, `persuade`, `inspire`) govern vocabulary, assumed concepts, intensity curves, and copy discipline.
- **Budgeting, Grounding & Normalization:** `waterfillMarkdownSections` budgets long source papers proportionally so late sections are never clipped; `extractPaperNumbers` / `findUngroundedSlideNumbers` (`_paper_numbers`) checks projected figures against source statistics; `detectAudienceCopyLeaks` blocks internal production phrasing; and `enforceLayoutVarietyAndNormalize` enforces layout variety, density caps, and KPI promotion.
- **6-Dimension Editorial Review & Surgical Patching:** Audits the storyboard across `EDITORIAL_DIMENSIONS` (`briefFit`, `story`, `substance`, `economy`, `visualPlan`, `delivery`) and applies targeted `slideIndex` patches while preserving **100% native editable Google Slides API layouts + 2400px SVG vector charts + selective Nano Banana artwork** (never full-slide rasterization).
- **Native Transparent-Cutout Visuals (`shouldUseTransparentSlideCutout` — v2.7.0):** Split-feature and focal illustration layouts (excluding full-bleed covers, section dividers, dense schematics, and vector charts) automatically invoke Vertex AI **`gemini-nano-banana-3`** with `{ background: "TRANSPARENT", outputMimeType: "image/png" }`. Each PNG passes through pure-FFmpeg `cleanRgbaPngBuffer(..., { alphaFloor: 24 })` to strip faint border haze (`alpha < 24`), verifies alpha quality (`transparentPct >= 20%` and `solidPct >= 4%`, falling back cleanly to opaque if below threshold), and preserves genuine **4-channel RGBA PNG transparency** all the way through ephemeral media ingestion into Google Slides `createImage` — floating borderlessly over all **20 light or dark slide themes** while keeping 100% native editable Slides text, tables, and SVG charts.
- **5 One-Tap Narrative Critique Presets (`critiqueWhitePaperSlides`):** `POST /api/research/reports/:reportId/google-slides/critique` runs deterministic timing/grounding/copy-leak checks plus targeted Gemini critique across `counter_narrative` (*Stress-Test Objections*), `throughline` (*Throughline Check*), `belief_shift` (*Belief-Shift Map*), `cold_open` (*Sharper Cold Open*), and `timing` (*Speaking Timing*), returning a ready-to-apply refinement prompt.

### 4.7 White Paper Quality Gates, 2-Host Podcast & Infographic Studios
- **White Paper Quality Gates (`whitepaper.ts`):** `planResearch` generates 3–7 `subQuestions`, 2–3 `expectedDisagreements`, and a thesis-per-section outline (`sectionSpecs`). `authorWhitePaper` writes in the selected `EDITORIAL_VOICES` profile (`briefer`, `operator`, `analyst`, `scholar`, `narrator`). `checkWhitePaperContract` enforces paragraph-level citation coverage, catches out-of-range `[N]` references and placeholders, and verifies figure anchors; `coherenceAndReviewWhitePaper` evaluates the full paper across **Domain Expert**, **Skeptical Reader**, and **Senior Editor** personas (`computeWhitePaperQualityScore` 0–100).
- **Immersive Podcast** uses the project knowledge builder for the manuscript and attached source material. Gemini scripts dialogue, selects a mood and marks chapter breaks. Each spoken turn carries a preset voice and separate delivery metadata. The server synthesizes an instrumental score and optional effects, matches speaker levels and lowers the score during speech. No music API key or sound files are required.
- **Preview isolation** keeps the report, asset store and sync state unchanged. The client plays the private response from memory. For up to 15 minutes, the same server instance can reuse a matching preview script from a bounded in-memory cache. A different instance or an expired script can produce different dialogue. The full job stores the cast, style and mix settings with the report. Only completed audio is eligible for the shared reader.
- **2-Host Podcast Studio (`whitepaper-extras.ts`):** `startFullWhitePaperAudioJob` supports both single-voice `audiobook` and two-voice `podcast` formats (`Host` + `pickContrastingCohostVoice`) across 6 `PodcastStyle` modes (`conversational`, `educational`, `interview`, `storytelling`, `debate`, `newscast`), passing every turn/chunk through `scrubForSpokenAudio` before parallel Gemini 3.8 Flash TTS synthesis and `ffmpeg` M4A stitching under `STUDIO_RENDER_SEMAPHORE`.
- **Infographic Studio (`infographic-studio.ts`):** `startWhitePaperInfographic`, `startStandaloneInfographic`, and `refineWhitePaperInfographic` run grounded structured planning (`planInfographic` + `normalizeInfographicPlan` on Gemini 4 Neon), dark-canvas palette enforcement (`enforceDarkCanvasText`), and high-resolution **Nano Banana 3 4K** rendering in **Portrait (`3:4`)** or **Landscape (`16:9`)** across all 20 Visual Themes, storing up to 12 `InfographicVariant` items with optional non-fatal Drive filing into **`Meeker Infographics`**.
- **Google Slides Ephemeral Image Ingestion:** To stay **100% multi-instance safe on Cloud Run** without ever making Drive files public, `slides-studio.ts` saves each visual (preserving genuine 4-channel RGBA PNG alpha for transparent cutouts) under `users/{uid}/researchReports/{reportId}/assets/{assetId}`, mints a 256-bit random token in Firestore (`ephemeral_slide_media/{token}`, 15-min TTL), passes `https://<your-cloud-run-url>/api/slides/media/:token` to Google Slides `createImage`, and immediately deletes every token in its `finally` block.

### 4.8 Calibrated Decision Layer (`cloud/src/services/decisions.ts`)
When `GEMINI_API_KEY` is configured (opt-in; zero client changes required), Meeker uses the **Gemini Decisions API (`gemini-decision-2`)** over `@google/genai` (`vertexai: false, apiVersion: "v1beta"`) for zero-output-token calibrated probability gates across five server-side hot paths (all emitting live `author: "decisions_api"` telemetry into **Settings → ADK Event Stream**):
1. **Multimodal Google Slides Vision QA (`evaluateSlideThumbnailsWithDecisions`):** Runs 6 parallel binary/choice/rubric questions per high-res slide thumbnail (`has_text_overflow`, `has_element_collision`, `has_visual_crop_issue`, `has_contrast_issue`, `recommended_fix`, `polish_score 0..4`) to drive deterministic `batchUpdate` geometry patches.
2. **Single-Pass White Paper & Sheets Source Grading (`gradeResearchSourcesWithDecisions`):** Grades up to 32 candidate citations in one call (`authority 0..3`, `relevance 0..3`, `is_stale_or_fluff`) to drop low-authority/SEO links before Lead Author, Sheets, or Video synthesis.
3. **Autonomy Consent Gate (`evaluateAutonomyGateWithDecisions`):** Distinguishes explicit commands from ambient speech or STT artifacts before auto-executing under `Consent` mode.
4. **Live Meeting Chunk Triage (`triageMeetingChunkWithDecisions`):** Skips heavy generative extraction on small-talk/filler 25-second chunks while flagging decisions, action items, and open questions in ~250 ms.
5. **Apple Reminders List Auto-Routing (`routeReminderListWithDecisions`):** Matches captured tasks against your real on-device Apple Reminders lists (e.g., routing grocery items to your grocery list when confidence ≥ 65%) and stores `suggestedReminderListId` / `suggestedReminderListName` on the task.

When `GEMINI_API_KEY` is omitted, every call falls back cleanly to Vertex AI / deterministic heuristics. Validate end-to-end live accuracy locally with `cd cloud && npm run bench:decisions`.

---

## 5. Resiliency, Zero-Heap Streaming & Multi-Instance Sync Architecture

### 5.1 Zero-Heap GCS Byte-Range Streaming (`206 Partial Content`)
`FirestoreStore` (`cloud/src/services/firebase.ts`) supports two binary storage backends seamlessly:
1. **Private Google Cloud Storage Bucket (`RESEARCH_STORAGE_BUCKET`):** Stores MP4 videos, M4A audiobooks/podcasts, 2.5D story layer PNG/JPEG planes, multi-variant White Paper Markdown blobs (`wp-md-<variantId>`), and high-res visual assets in GCS with a tiny Firestore metadata pointer, returning a `WhitePaperAssetStreamDescriptor` with a lazy `createReadStream(range?: { start?: number; end?: number })`. In `cloud/src/server.ts`, the range helper sets `Accept-Ranges: bytes`, validates `Range` headers (`416 Range Not Satisfiable` on invalid bounds), responds with `206 Partial Content` + `Content-Range`, and pipes `file.createReadStream({ start, end })` directly to Express `res` — delivering seekable 1080p video, audio, and parallax story layers with **zero Node.js heap buffering**.
2. **Default Zero-Config Firestore Chunked Storage:** When `RESEARCH_STORAGE_BUCKET` is unset, splits binaries into **350 KB chunks** written via bounded-concurrency **independent single-document `set()` calls** (never multi-document `WriteBatch` transactions, making `3 INVALID_ARGUMENT: datastore transaction or write too big` impossible) and reads them back in paginated batches (`planChunkBatchRanges`).

### 5.2 Firestore `.select(...)` Field Projection & HTTP `ETag` (`304 Not Modified`)
- **`GET /api/actions` Hydration:** Hydrates associated research project statuses, `originKind`, `whitePaperVariants` / `whitePaperActiveVariantId` / `whitePaperVariant*`, `enrich*`, and peer artifact variant counts using Firestore `.select(...ARTIFACT_SUMMARY_FIELDS)`, explicitly excluding multi-kilobyte `markdown`, `abstract`, `sources`, and `assets` payloads (~90% smaller Firestore reads and memory footprint).
- **Weak `ETag` Caching:** Computes a SHA-256 weak ETag (`W/"<20-char-base64url>"`) on `/api/actions` and `/r/:token` responses, returning `304 Not Modified` with zero body bytes whenever `If-None-Match` matches.

### 5.3 Studio Resiliency (`cloud/src/utils/resilience.ts`)
- **`STUDIO_RENDER_SEMAPHORE`:** `AsyncSemaphore` (configured via `STUDIO_RENDER_CONCURRENCY`, default `2`, clamped `1..6`) queues heavy `ffmpeg`, `rsvg-convert`, variant authoring, and Nano Banana rendering tasks across Video, 2.5D Story, Multi-Variant White Paper (`whitepaper_variant`), Audio, and Infographic studios so concurrent renders never trigger Cloud Run OOM kills. Live semaphore depth (`active`, `queued`, `maxConcurrent`) is reported in `GET /healthz`.
- **`StudioJobRegistry` & Stale-Job Reaper:** Every background studio job (`whitepaper`, `whitepaper_variant`, `slides`, `sheet`, `infographic`, `video`, `audio`, `parallax_story`) registers via `registerStudioJob(...)` and bumps `touch()` on stage checkpoints. On reads, `reapStaleStudioReport` and `reapStaleStudioJobsForItems` inspect active jobs older than `DEFAULT_STALE_JOB_MS` (`12 min`) or `DEFAULT_CINEMATIC_STALE_JOB_MS` (`20 min` for Veo 3.1 Cinematic renders) that are NOT running locally (`!isStudioJobActiveLocally`), transitioning orphaned jobs cleanly to `failed` with `"Interrupted by server restart — tap Retry"`.
- **Graceful `SIGTERM` / `SIGINT` Shutdown Drain:** On Cloud Run container shutdown (`server.ts`), `gracefulShutdown` invokes `interruptActiveStudioJobsOnShutdown(store, 4_500)` to mark all locally active jobs interrupted for 1-tap retry, detaches the Firestore SSE bridge, sends WebSocket close `1001` to active `/ws/live` clients, and closes the HTTP listener cleanly inside Cloud Run's termination grace window.
- **Unified `withRetry`:** Classifies retryable HTTP (`408`, `429`, `500`, `502`, `503`, `504`), gRPC (`DEADLINE_EXCEEDED`, `RESOURCE_EXHAUSTED`, `ABORTED`, `INTERNAL`, `UNAVAILABLE`), and socket errors while failing fast on `4xx` / non-retryable gRPC codes, applying exponential backoff with jitter, `Retry-After` parsing, and optional per-attempt timeouts.

### 5.4 Multi-Instance Firestore `onSnapshot` SSE Sync Bridge (`cloud/src/services/sync-events.ts`)

```mermaid
flowchart LR
    DEV1["iPhone (SSE Connected)<br/>Cloud Run Instance A"] <--> HUBA["UserSyncEventHub A<br/>SYNC_INSTANCE_ID = meeker-rev-a"]
    HUBA -- "Mutation emits local SSE<br/>+ writes tiny pointer" --> SIG["Firestore Doc<br/>users/{uid}/_meta/sync_signal"]
    SIG -- "onSnapshot (< 200 ms)<br/>(ignores self instanceId)" --> HUBB["UserSyncEventHub B<br/>SYNC_INSTANCE_ID = meeker-rev-b"]
    HUBB -- "Serialized per-user hydration<br/>+ SSE fan-out" --> DEV2["iPad (SSE Connected)<br/>Cloud Run Instance B"]
```

- Every Cloud Run instance stamps a unique `SYNC_INSTANCE_ID`. Local mutations deliver instantaneously to local `/api/events/stream` listeners AND write a tiny signal document (`{ instanceId, type, targetId, ts, seq }`) to `users/{uid}/_meta/sync_signal`.
- Remote instances holding open SSE connections for that `uid` observe the signal via `onSnapshot`, discard self-originated signals, deduplicate by signal key, serialize per-user hydrations (`remoteQueues`) so delete signals never overtake in-flight upserts, and fan out the hydrated payload to connected clients in `< 200 ms`.
- **iOS SSE-First Adaptive Polling (`MeekerAppModel.swift`):** While `isLiveSyncStreamConnected` is true, job polling tasks back off to `15s` safety intervals (`adaptivePollInterval`), snapping immediately to `2.5–3s` fallback polling if SSE drops.

### 5.5 Single-Source-of-Truth iOS + Widget Sync & Bounded LRU Media Caches

```mermaid
flowchart LR
    APP["Meeker.app"] -- "POSIX flock() + stateVersion" --> AG["App Group JSON<br/>(group.com.meeker.shared)"]
    WID["MeekerWidgets.appex"] -- "POSIX flock() + stateVersion" --> AG
    APP <--> KC["Shared Keychain Access Group<br/>(Firebase + Google OAuth Tokens)"]
    WID <--> KC
    APP <--> CACHE["MeekerMediaCache · ParallaxStoryCache · WhitePaperAssetCache<br/>Bounded NSCache + LRU Disk Budgets"]
    AG -- "OfflineMutationQueue<br/>(coalesced create/update/complete/dismiss)" --> API["Cloud Run API"]
    API <--> FS["Cloud Firestore<br/>(Authoritative Remote State)"]
    FS -- "ActionSyncMerger (authoritativeRemote: true)<br/>Monotonic .dismissed Tombstones" --> APP
```

- **Monotonic Deletion Tombstones:** Once an item is dismissed/deleted locally or remotely, `ActionSyncMerger` treats `.dismissed` as terminal regardless of clock skew, and `computeDivergentMutationsToPush` pushes any local mutations back upstream before reconciling.
- **No Dual-Cache Drift:** EventKit owns Apple Reminders (`model.appleReminders`); Firestore owns Meeker cloud actions (`model.actionItems`); they link cleanly by `appleEventId` and deduplicate in the UI without copying raw Apple Reminders into Firestore.
- **Bounded iOS Media Caches (`MeekerMediaCache.swift`, `ParallaxStoryCache` & `WhitePaperAssetCache.swift`):**
  - `BoundedDataCache` wraps `NSCache` with explicit cost/count caps and auto-evicts on `UIApplication.didReceiveMemoryWarningNotification`. `WhitePaperAssetCache` caps in-memory reports at `40` and asset payloads at `48 MB` / `80` items while keeping SwiftUI `View.body` lookups 0 ms off disk.
  - `MeekerMediaCache` runs off-main-thread LRU disk eviction on a serial `.utility` queue (throttled per directory to at most once every 30 s with trailing coalescing and 80% target headroom) across `MeekerVideos` (`250 MB`), `MeekerAudio` (`120 MB`), `meeker-whitepapers` (`80 MB`), `MeekerInfographics` (`60 MB`), and `MeekerVideoThumbs` (`40 MB`).
  - `MeekerCore.ParallaxStoryCache` persists self-contained offline 2.5D Parallax Story bundles (`stories/<safeReportId>_<safeVariantId>/index.html` + `layers/*`) under a `150 MB` bounded-LRU disk budget (80% target headroom, atomic writes, and layer filename validation) for zero-CORS 120 Hz `WKWebView.loadFileURL` playback.

---

## 6. REST & WebSocket API Reference

All `/api/*` endpoints — **except** `/healthz`, `/api/health`, `/api/config`, `/api/openapi.json`, `/api/visual-themes`, `/api/slides/media/:token`, `/api/cron/proactive-briefings`, and public share reader routes (`/r/:token`, `/r/:token/audio`, `/r/:token/video`, `/r/:token/video/thumb`, `/r/:token/video/captions.vtt`, `/r/:token/story`, `/r/:token/story/layer/:assetId`) — require `Authorization: Bearer <firebase-id-token>` (unless `ALLOW_SANDBOX_AUTH=true` in local dev) and accept an optional `X-Meeker-Workspace-Token: <google-oauth-access-token>` header. Responses ≥ 1 KB are transparently gzip-compressed (`Content-Encoding: gzip`) via Node's built-in `zlib`, and every response carries HSTS and security hardening headers.

| Method & Path | Purpose |
| :--- | :--- |
| `GET /healthz`, `GET /api/health` | Liveness, version (`2.8.0`), `instanceId`, storage backend (`gcs` / `firestore_chunked`), `activeJobs` + `renderSemaphore` depth, `decisionsApiEnabled`, `apnsConfigured`, Firestore readiness, memory RSS & uptime. |
| `GET /api/config` | Public runtime config (active models including Veo 3.1, voice list, `decisionsApiEnabled`, `apnsConfigured`, Memory Bank ID, OAuth client ID). |
| `GET /api/visual-themes` | Public catalog of all **20 curated light & dark Visual Themes** across 5 categories (`executive`, `editorial`, `technical`, `illustrated`, `dark`) with palette, typography, and art-direction summaries. |
| `GET /api/events/stream` | Authenticated per-user **Real-Time Multi-Device SSE Sync** stream (bridged across Cloud Run instances via Firestore `onSnapshot`) pushing `< 200 ms` `action_upsert`, `action_delete`, `report_update`, `session_upsert`, `session_delete`, and `preferences_update` events. |
| `GET /api/openapi.json` | Machine-readable OpenAPI 3.1 specification. |
| `POST /api/live` | Streaming NDJSON capture (`proof` → `summary` → `plan` + optional edit reconciliation). |
| `POST /api/analyze` | Finalize session transcript, extract actions, archive to Firestore & Memory Bank. |
| `POST /api/transcribe-audio`, `POST /api/transcribe-correct` | Cloud Speech / Gemini audio transcription fallback (WAV/M4A with MIME & size bounds) and standalone disfluency-safe proofreading. |
| `POST /api/tts/speak` | Synthesize clean zero-prompt-leak WAV speech via Gemini 3.8 Flash TTS. |
| `GET /api/sessions`, `GET /api/sessions/:id`, `PATCH /api/sessions/:id`, `DELETE /api/sessions/:id` | List, fetch, rename/edit transcript, or cascade-delete captured sessions. |
| `GET /api/actions`, `GET /api/actions/:id`, `POST /api/actions`, `PATCH /api/actions/:id`, `DELETE /api/actions/:id` | Full CRUD on Calendar Events, Tasks, and Research items (`GET /api/actions` uses Firestore `.select(...)` artifact projection + weak `ETag` `304 Not Modified` + automatic stale-job reaping). |
| `POST /api/actions/:id/approve`, `POST /api/actions/:id/complete`, `POST /api/actions/:id/undo`, `POST /api/execute` | Execute, complete, or roll back Google Workspace actions (Calendar/Tasks/Drive). |
| `POST /api/search` | Run standalone grounded Google Search (`brief` / `deep` / `compare`). |
| `POST /api/sources/ingest` | **BYOS Source Ingestion:** Ingest & extract a Web Article URL (SSRF-guarded), YouTube video, PDF, Document Photo/Image (magic-byte verified), or Pasted Text/Markdown via Gemini multimodal extraction (`originKind: "user_sources"`), returning a normalized `UserSourceAttachment` with optional one-tap `autoLaunchArtifact` (including `"whitepaper"` for strictly private BYOS White Papers and `"parallax_story"` for `2.5D Story`) and `visualThemeId`. |
| `POST /api/research/reports/:reportId/sources` | **BYOS Attach:** Ingest or attach a custom `UserSourceAttachment` onto an existing research project (up to 10 sources per project, automatically transitioning Web Research projects to `originKind: "hybrid"`). |
| `DELETE /api/research/reports/:reportId/sources/:sourceId` | **BYOS Remove:** Remove a specific attached user source from a research project and update `userSourceCount`. |
| `POST /api/research/:itemId/whitepaper` | Start async Publication White Paper Studio job (`202 Accepted`, optional `editorialVoice`, attached BYOS `userSources`, Sub-Question Brief, contract gate & 3-Persona Coherence Review). |
| `GET /api/research/reports`, `GET /api/research/reports/:reportId` | List or fetch project knowledge, `originKind`, status, progress, markdown, sources, `userSources`, assets, `whitePaperVariants` (auto-synthesized for legacy reports), `enrichStatus`, and Docs/Slides/Sheets/Infographic/Video/2.5D Story/Audio variant metadata (with stale-job auto-reaping). |
| `POST /api/research/reports/:reportId/refine` | Surgically refine an existing completed White Paper (`202 Accepted`) with targeted live Google Search and optional new SVG data chart. |
| `POST /api/research/reports/:reportId/whitepaper-variant` | **Multi-Variant Styled White Paper (v2.8.0):** Start async job (`202 Accepted`, or `200 OK` if matching cached edition exists) to author a styled `WhitePaperVariant` (up to 6 rolling editions; `style: "editorial" \| "consulting" \| "academic" \| "technical" \| "minimalist"`, `editorialVoice`, `visualThemeId`, `lengthPreset: "brief" \| "comprehensive"`, `instructions`, `forceRegenerate`) from Web Research OR strictly private BYOS user sources (zero web search!), persisted as a GCS/Firestore markdown blob (`wp-md-<variantId>`) under `whitepaper_variant` job tracking. |
| `GET /api/research/reports/:reportId/whitepaper-variant/:variantId` | **Fetch White Paper Variant Content (v2.8.0):** Load a specific `WhitePaperVariant`'s metadata, Markdown body (from `wp-md-<variantId>` blob), and rendered styled HTML powering `WhitePaperReaderSheet` and PDF/print export. |
| `POST /api/research/reports/:reportId/enrich-research` | **Web Research Enrichment (v2.8.0):** Start non-blocking (`202 Accepted`) live Google-Search web research enrichment on a BYOS or existing project (`optional instructions`), merging verified web citations and updated synthesis into the Project Knowledge Layer and upgrading `originKind` to `"hybrid"`. |
| `GET /api/research/reports/:reportId/assets/:assetId` | Stream visual asset (SVG/PNG/JPEG) or media asset with HTTP `206 Partial Content` range support (zero-heap GCS streaming when configured). |
| `POST /api/research/reports/:reportId/assets/:assetId/regenerate` | Regenerate a single visual figure with custom art direction. |
| `GET /api/research/reports/:reportId/html`, `.../bundle.zip` | Download standalone styled HTML or full portable Markdown + Assets `.zip`. |
| `POST /api/research/reports/:reportId/google-doc` | Export illustrated White Paper as a native **Themed Google Doc** (any of the 20 Visual Themes, multi-variant history up to 12) + Drive `Visual Assets` subfolder. |
| `POST /api/research/reports/:reportId/google-slides` | Start async Google Slides Studio v3 job (`202 Accepted`, 5–30 custom slides, 20 light/dark Visual Themes with WCAG AA & dark-mode SVG charts, **native transparent-cutout Nano Banana 3 RGBA visuals**, Narrative Engine v3, 15 native layouts, Brand Kit, 2-Pass Vision QA, multi-variant up to 12). |
| `POST /api/research/reports/:reportId/google-slides/refine` | Surgically refine an existing Google Slides deck in place (`202 Accepted`, preserving the exact Drive URL). |
| `POST /api/research/reports/:reportId/google-slides/critique` | Run one of 5 Narrative Critique presets (`counter_narrative`, `throughline`, `belief_shift`, `cold_open`, `timing`) returning structured findings and a one-tap apply-to-slides refinement prompt. |
| `POST /api/research/reports/:reportId/infographic` | Start async Infographic Studio job from a White Paper, Brief, or BYOS report (`202 Accepted`, Portrait `3:4` or Landscape `16:9`, any of 20 Visual Themes, optional `Meeker Infographics` Drive backup). |
| `POST /api/research/infographic` | Start standalone grounded research + Infographic Studio job (`202 Accepted`, Portrait `3:4` or Landscape `16:9`, 20 Visual Themes). |
| `POST /api/research/reports/:reportId/infographic/refine` | Refine an existing Infographic in place, switch Visual Theme, or switch orientation (`3:4` ↔ `16:9`, `202 Accepted`). |
| `GET /api/research/reports/:reportId/infographic/image` | Stream a rendered high-resolution Infographic image asset (supports `?variantId=...`, zero-heap GCS `206` streaming). |
| `DELETE /api/research/reports/:reportId/infographic/variants/:variantId` | Delete a specific Infographic variant and its binary blob from a report's multi-variant gallery. |
| `POST /api/research/reports/:reportId/story` | **2.5D Parallax Story Studio (v2.7.0):** Start async multi-chapter 2.5D Parallax Story job (`202 Accepted` or `200` if cached) grounded in a report or BYOS sources (`visualTheme`, `sceneCount: 3..5`, Vertex AI `gemini-nano-banana-3` native RGBA depth planes, Z-sandwiched cover title, up to 6 themed variants). |
| `GET /api/research/reports/:reportId/story/html` | Render authenticated interactive 2.5D Parallax Story HTML (`?variantId=...`, `?localAssets=1` for offline `MeekerCore.ParallaxStoryCache` bundling) with per-request 128-bit cryptographic CSP nonce (`script-src 'nonce-...'`), zero external CDNs, and `prefers-reduced-motion` support. |
| `GET /api/research/reports/:reportId/story/layer/:assetId` | Stream an allowlisted `z-scene` JPEG or `z-mid` / `z-near` 4-channel RGBA PNG depth-plane asset for an authenticated user's report (immutable caching + zero-heap GCS streaming). |
| `POST /api/research/reports/:reportId/video` | **3-Mode Video Studio:** Start async 1080p MP4 Video Overview job from a White Paper, Brief, or BYOS report (`202 Accepted`, `mode: "explainer" \| "parallax" \| "cinematic"`, `aspectRatio: "landscape" \| "portrait"`, `narrationFormat: "two_host" \| "narrator"`, `visualTheme`, `burnCaptions`, optional `Meeker Videos` Drive backup). |
| `POST /api/research/video` | **3-Mode Video Studio (Standalone):** Start grounded research + 1080p MP4 Video Overview job from scratch (`202 Accepted`, supports `Explainer`, `2.5D Parallax`, & `Cinematic Veo 3.1`). |
| `POST /api/research/reports/:reportId/video/refine` | **3-Mode Video Studio (In-Place Refine):** Refine an existing Video Overview's script, mode (`explainer` \| `parallax` \| `cinematic`), aspect ratio, narration format, theme, or caption burn-in settings (`202 Accepted`), appending into `videoVariants`. |
| `GET /api/research/reports/:reportId/video/media` | Stream the 1080p MP4 video (supports `?variantId=...`, full HTTP `206 Partial Content` zero-heap GCS byte-range streaming for native `AVPlayer` scrubbing). |
| `GET /api/research/reports/:reportId/video/thumbnail` | Fetch the JPEG poster thumbnail for a Video Overview (supports `?variantId=...`). |
| `DELETE /api/research/reports/:reportId/video/variants/:variantId` | Delete a specific Video variant (MP4, JPEG poster, and WebVTT sidecar) from a report's multi-variant gallery. |
| `POST /api/research/reports/:reportId/google-sheet` | Start async Executive Google Sheets Studio job (`202 Accepted`) converting a White Paper, Brief, or BYOS report into a multi-tab Google Sheet with live formulas. |
| `POST /api/research/google-sheet` | Start standalone grounded data-research + multi-tab Google Sheet job (`202 Accepted`) saved directly into `Meeker Sheets`. |
| `POST /api/research/reports/:reportId/google-sheet/refine` | Surgically refine an existing Google Sheet in place (`202 Accepted`, adding columns, forecasts, formulas, or new tabs on the same Drive URL). |
| `POST /api/research/reports/:reportId/audio` | Queue an audiobook, podcast or immersive podcast. Returns `202` with the report or `200` for an existing matching recording. |
| `POST /api/research/reports/:reportId/audio/preview` | Accepts the immersive request below. Returns a private, uncached 30-second `audio/mp4` sample or `audio/wav` if AAC encoding fails. |
| `GET /api/research/reports/:reportId/audio/download` | Download the current audiobook or podcast with HTTP `206 Partial Content` byte-range support. |
| `POST /api/research/reports/:reportId/share`, `DELETE .../share` | Create/refresh or immediately revoke an opt-in 256-bit Shareable Web Reader link (with optional Slides CTA, Audio, Video, and `includeParallaxStory` toggles). |
| `GET /r/:token` | Public zero-JS CSP-locked interactive HTML reader (with `ETag` `304`, inline SVG charts & visuals, collapsible TOC, embedded Audio/Video players, and opt-in CTA card linking to `/r/:token/story`). |
| `GET /r/:token/audio` | Stream a shared audiobook or podcast when the owner enabled audio on the share link. |
| `GET /r/:token/video`, `GET /r/:token/video/thumb`, `GET /r/:token/video/captions.vtt` | Public HTTP `206 Range` 1080p MP4 video stream, JPEG poster thumbnail, and WebVTT closed-caption sidecar powering the embedded HTML5 `<video>` player inside `/r/:token`. |
| `GET /r/:token/story` | Public revocable **Interactive 2.5D Parallax Story** web experience (linked from `/r/:token`), hardened with per-request 128-bit cryptographic CSP nonces (`script-src 'nonce-...'`), `frame-ancestors 'none'`, zero external CDNs, and `prefers-reduced-motion` support. |
| `GET /r/:token/story/layer/:assetId` | Public revocable stream for strictly allowlisted (`getAllowedStoryLayerAssetIds`) `z-scene` JPEG and `z-mid` / `z-near` RGBA PNG story layer assets with zero-heap GCS streaming and `X-Content-Type-Options: nosniff`. |
| `GET /api/slides/media/:token` | Short-lived 256-bit ephemeral image endpoint for Google Slides API ingestion (auto-purged upon completion). |
| `GET /api/daily-briefing`, `POST /api/briefing/test-push` | Timezone-aware Daily Briefing + conflict check, and on-demand test push dispatch. |
| `POST /api/devices/register`, `DELETE /api/devices/:deviceId` | Register or unregister iOS APNs / FCM push tokens and Morning Briefing schedule preferences. |
| `POST /api/cron/proactive-briefings` | Cloud Scheduler cron hook (constant-time `X-Meeker-Cron-Secret` auth) dispatching timezone-due Morning Briefings. |
| `POST /api/meetings`, `GET /api/meetings`, `GET .../meetings/:meetingId`, `POST .../chunk`, `PATCH .../speakers`, `POST .../finalize` | Real-Time Live Meeting Mode (chunked diarization, fast Decisions API chunk triage, live decisions/actions, speaker renaming, final Minutes + Docs/Slides recap). |
| `POST /api/memory/ingest`, `GET`/`POST /api/memory/retrieve`, `GET /api/memory/stats` | Persist, query, or inspect memories across Vertex AI Memory Bank & Firestore mirror. |
| `GET /api/preferences`, `PUT /api/preferences` | Sync user preferences (autonomy, voice, thinking level, report style, editorial voice, default Visual Themes & Video Studio settings, Brand Kit, Morning Briefing schedule, Reminders prefs, notifications). |
| `GET /api/widget/snapshot`, `POST /api/widget/quick-capture` | Compact payload and quick-capture endpoint optimized for iOS Home/Lock Screen widgets. |
| `GET /api/adk/events`, `POST /api/adk/events/clear`, `GET /api/adk/events/stream` | Inspect, clear, or stream live `@google/adk` & Decisions API telemetry. |
| `POST /api/account/merge-anonymous` | Seamlessly migrate anonymous Firebase session data when signing in with Google. |
| `WS /ws/live` | Bidirectional Gemini Live (`gemini-3.8-live` on Vertex AI or `gemini-4-live` on the Developer API, Proactive Video) Voice + Camera Companion with **23 non-blocking tools** (including `create_parallax_story`, `create_video_overview`, and `refine_video_overview`), mid-session WebSocket auto-reconnect, ping watchdog, and On-Device EventKit RPC. |

### Immersive Podcast request

Send the same JSON to the preview and full audio endpoints. Use `format` values `audiobook` or `podcast` without `immersive` for the existing formats.

```json
{
  "format": "immersive",
  "podcastStyle": "storytelling",
  "immersive": {
    "cast": [
      { "voiceName": "Aoede", "personality": "warm", "accent": "natural" },
      { "voiceName": "Puck", "personality": "curious", "accent": "british" }
    ],
    "music": "cinematic",
    "effects": true,
    "language": "automatic",
    "pace": "natural",
    "instructions": "Open with the most surprising finding."
  }
}
```

Cast order is host, co-host and optional guest. Choose two or three distinct curated voices. `instructions` is optional and accepts up to 600 UTF-16 code units. The full schema lives in `cloud/src/services/immersive-podcast.ts`. The API rejects invalid settings with `400`. Poll the project report for `fullAudioStatus` and read `fullAudioImmersive` to restore the settings.
