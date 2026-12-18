<div align="center">

<img src="docs/assets/meeker-icon.png" alt="Meeker App Icon" width="160" style="border-radius: 36px;" />

# Meeker

### Native iOS 18+ Voice-to-Action Companion, Live Multimodal Voice & Vision, 2.5D Parallax Story, Research White Paper, Video, Infographic, Google Slides, Google Sheets & Immersive Podcast Studio — Powered by Google ADK, Gemini, Veo 3.1, Nano Banana 3, Vertex AI & Firebase

[![CI](https://github.com/welshofer/meeker/actions/workflows/ci.yml/badge.svg)](https://github.com/welshofer/meeker/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/License-Apache_2.0-D97706?style=for-the-badge)](LICENSE)
[![Platform](https://img.shields.io/badge/iOS-18%2B_%7C_Swift_6-0F2942?style=for-the-badge&logo=apple&logoColor=white)](ios/)
[![Backend](https://img.shields.io/badge/Google_Cloud_Run-ADK_%2B_Vertex_AI-1D4ED8?style=for-the-badge&logo=googlecloud&logoColor=white)](cloud/)
[![Inspired By](https://img.shields.io/badge/Built_On-milesLV%2FScribant--Agent-0F766E?style=for-the-badge&logo=github)](https://github.com/milesLV/Scribant-Agent)

[Full Capabilities Guide](docs/CAPABILITIES.md) · [Architecture & API Reference](docs/ARCHITECTURE.md) · [Zero-to-Production Setup](docs/SETUP.md) · [Security Policy](SECURITY.md)

</div>

---

## Standing on the Shoulders of Giants — Gratitude to the Google Team Behind Scribant-Agent

**Meeker would not exist without [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent) and the extraordinary folks at Google who built and open-sourced it.**

When we first opened [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent) — crafted by **Miles ([@milesLV](https://github.com/milesLV))**, **Luis Sala ([@LuisSala](https://github.com/LuisSala))**, and **Laxmi ([@laxmi-genai](https://github.com/laxmi-genai))** — it immediately stood out as one of the cleanest, smartest, most thoughtfully architected real-world examples of agentic AI engineering anywhere on GitHub:

- **Masterclass in Google ADK Composition:** Composing a single `@google/adk` `SequentialAgent` + `ParallelAgent` orchestrator (`proofreader → correction_applier → [live_summarizer ∥ intent_classifier] → plan_resolver`) that streams each stage back over newline-delimited JSON the instant it finishes — so fast stages never wait on slower ones, and every route shares one canonical pipeline that can never drift.
- **Pragmatic Hybrid Determinism:** Pairing Gemini's semantic reasoning with rock-solid deterministic guardrails — disfluency-safe proofreading verification, 40-word rolling intent windows, `chrono-node` temporal resolution, and Zod-schema-backed Google Workspace action registries.
- **Effortless Memory & Zero-Secret Design:** Injecting Vertex AI Memory Bank context cleanly via `beforeModelCallback` and authenticating seamlessly through Google Cloud Application Default Credentials (ADC) with zero hardcoded API keys.
- **Human-Centered Autonomy:** Treating voice capture as a calm, natural stream of consciousness where AI quietly organizes your life without hijacking it.

**Huge, heartfelt thanks to Miles, Luis, Laxmi, and the broader Google Cloud, Google ADK, Gemini, Vertex AI, and Nano Banana teams** for building tools and reference architectures that are genuinely joyful to learn from and build upon. Meeker takes that brilliant Scribant-Agent foundation and expands it into a full native iOS 18+ ecosystem — interactive widgets, Live Activities, Siri Shortcuts, bidirectional Gemini Live Voice + Camera chat, two-way Apple Reminders & Calendar integration, a publication-grade Nano Banana White Paper Studio, Full-Paper M4A Audiobooks, and an Executive Google Slides Studio — and gives all of it right back to the open-source community under the Apache 2.0 license.

---

## Meet Meeker

Speak a messy brain dump, hold a real-time voice + camera conversation, ask a deep research question, or check off tasks right from your Lock Screen. Meeker turns unfiltered human thought into organized reality across **Apple Calendar, Apple Reminders, Google Calendar, Google Tasks, Google Docs, Google Slides, Google Sheets, Google Drive, PDF white papers, interactive 2.5D parallax stories, portrait & landscape infographics, 1080p multi-plane & Veo video overviews, and offline audiobooks, two-host podcasts & immersive podcasts** — with an adaptive split-screen UI engineered for iPhone, iPad, and wide/foldable landscape displays.

<div align="center">
<table>
  <tr>
    <td align="center"><img src="docs/assets/meeker-icon.png" width="96" alt="Light Icon" /><br/><sub><b>Light Mode</b></sub></td>
    <td align="center"><img src="docs/assets/meeker-icon-dark.png" width="96" alt="Dark Icon" /><br/><sub><b>Dark Mode</b></sub></td>
    <td align="center"><img src="docs/assets/meeker-icon-tinted.png" width="96" alt="Tinted Icon" /><br/><sub><b>iOS 18 Tinted</b></sub></td>
  </tr>
</table>
</div>

---

## Using Meeker

- **Capture** opens a conversation. Tap the orb to speak or type a message. Use the waveform to talk live and the plus button for templates, meetings, sources and approval options. Tap the account picture for Settings.
- **Today** shows your schedule, reminders and a brief. Choose a free time in Capture before approving an overlapping event.
- **Projects** holds research and imported material. Open a project to read its Brief, review Sources or create an artifact in Studio. Project chat searches saved passages on this device. Sent messages go to Memory. The thread and its local search results last until sign-out or app exit.
- **Memory** searches submitted captures, Siri thoughts, Live Companion conversations, finalized meetings, manual entries, project messages and extracted text from new imports. Drafts stay on the device and are excluded from answers. Choose **Continue in Capture** to resume a conversation.
- **Correct a memory** by opening the conversation or tapping a source under an answer. Tap **Edit** to fix its transcript, title, takeaway or notes. **Find and replace** updates repeated whole words across those four fields. Review the changes and tap **Save**. This affects one memory and leaves linked actions and original documents unchanged.

Live Companion saves both sides of the conversation. Memory can find what Meeker described aloud while the camera was active. It does not keep raw audio or video frames or infer facts from unseen footage. When cloud search is unavailable, Meeker looks for a matching passage on this device. Cloud recall checks search results against the saved archive so earlier versions of an edited conversation cannot override corrections.

New accounts start in Manual mode. Review each proposal in its conversation or select several from one reply. Consent and Auto remain available. Existing accounts retain their saved preference.

The orb uses a SwiftUI Metal shader. It rotates at rest and responds to microphone input while recording. Reduce Motion displays the original still texture.

## Screenshots from the previous interface

### iPhone Experience

<div align="center">
<table>
  <tr>
    <td align="center" width="25%">
      <img src="docs/screenshots/capture-studio.png" alt="Meeker Capture Studio & Talk Live" width="100%" /><br/>
      <sub><b>Capture Studio & Live Companion</b><br/>Voice brain dumps, templates & Gemini Live</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/today-tasks.png" alt="Meeker Today Command Center" width="100%" /><br/>
      <sub><b>Today Command Center</b><br/>Daily Briefing, Focus Sprint & Smart Tasks</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/schedule-timeline.png" alt="Meeker Smart Daily Agenda" width="100%" /><br/>
      <sub><b>Smart Daily Agenda</b><br/>Free focus-window gaps & <code>.ics</code> export</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/whitepaper-studio.png" alt="Meeker White Paper Studio with Nano Banana Cover Art" width="100%" /><br/>
      <sub><b>White Paper Studio</b><br/>Nano Banana cover art, KPIs, PDF & Slides</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="25%">
      <img src="docs/screenshots/memory-hub.png" alt="Meeker Second Brain Memory Hub" width="100%" /><br/>
      <sub><b>Second Brain Memory</b><br/>7-day cadence & Vertex AI Memory Bank</sub>
    </td>
    <td align="center" width="25%">
      <img src="docs/screenshots/settings-studio.png" alt="Meeker Settings & Cloud Run" width="100%" /><br/>
      <sub><b>Settings & Autonomy</b><br/>Cloud Run, Google OAuth & Apple Reminders</sub>
    </td>
    <td align="center" colspan="2" width="50%">
      <img src="docs/screenshots/whitepaper-slides-docs.png" alt="Meeker White Paper, Google Slides Studio & Google Docs Export" width="100%" /><br/>
      <sub><b>White Paper · Google Slides Studio · Google Docs</b><br/>One-tap Nano Banana slide decks (12 slides, speaker notes) & Drive export</sub>
    </td>
  </tr>
</table>
</div>

### Adaptive Split-Screen (iPhone Duo / iPad)

<div align="center">
  <img src="docs/screenshots/split-today-research.png" alt="Meeker Adaptive Split-Screen Today & Research Library" width="88%" /><br/>
  <sub><b>Adaptive Dual-Pane Command Center</b> — Daily Briefing & workspace sidebar paired with Research Library cards showing live <b>Google Slides</b>, <b>Google Docs</b>, and <b>M4A Audiobook</b> quick-open pills.</sub>
</div>

---

## At-a-Glance Capabilities

> See **[docs/CAPABILITIES.md](docs/CAPABILITIES.md)** for the exhaustive, screen-by-screen and tool-by-tool breakdown of every single feature.

| Pillar | What Meeker Does | Powered By |
| :--- | :--- | :--- |
| **Unified Project Knowledge & Peer-Artifact Studio Hub** | Every research project opens into a clean **3-tab workspace (`[Brief]` · `[Sources]` · `[Studio]`)** separating grounded project knowledge (with **`WEB RESEARCH`**, **`USER SOURCES ONLY`**, or **`RESEARCH + SOURCES`** origin badges, KPIs, scannable findings, and one-tap **BYOS → Write White Paper** or **`+ Enrich with Web Research`**) from deliverables. Inside **`Studio`**, all **8 artifact types** (**White Paper**, **Video**, **2.5D Story**, **Audio**, **4K Poster**, **Google Slides**, **Google Docs**, **Google Sheets**) sit as **100% equal peers** in a filterable 2-column gallery with live job banners, missing-format quick-create tiles, and a persistent **`+ Create Artifact`** sheet. From `Today`, a collapsible **"Jump Back Into Artifacts"** shelf and whole-card tappable Research cards with a per-card **1-Tap Deliverable Quick-Launch Strip** + `+ Create` button get you back into any deliverable in one tap. | SwiftUI Modular Workspace (`ProjectWorkspaceViews`, `ArtifactCreatorSheet`, `WhitePaperReaderSheet`), `RecentArtifactsShelfView`, Cloud Run Multi-Variant Studios |
| **Voice Capture Studio & Live Meeting Mode** | Real-time streaming dictation with live audio waveform monitor, on-device + Gemini Cloud STT, instant disfluency-safe proofreading, rolling outline summary, automatic Calendar / Task / Research extraction, calibrated **Gemini Decisions API (`gemini-decision-2`) Autonomy Consent Gate**, **Live Diarized Meeting Mode** (bounded 25s rolling PCM chunks for 90+ min meetings, fast **Decisions API filler-skipping chunk triage**, tap-to-rename speakers, live decisions/questions/actions, and one-tap **Google Docs Minutes & Recap Slides**), undo snapshots, and quick templates. | Google ADK (`SequentialAgent` + `ParallelAgent`), Gemini 4 Hydrogen, `gemini-decision-2`, Cloud STT Diarization, `chrono-node` |
| **Live Voice & Vision Companion** | Low-latency duplex voice conversation with echo-safe half-duplex gating, selectable Gemini voices (`Aoede`, `Puck`, `Charon`, `Kore`, `Fenrir`, `Leda`, `Orus`, `Zephyr`), live rear/front **Camera "Point & Organize"** with **Proactive Video** (scan whiteboards, flyers, receipts), **Gemini Live** with automatic Vertex AI fallback when using the Developer API, mid-session WebSocket auto-reconnect + `AVAudioEngineConfigurationChange` recovery, and **23 non-blocking live tools** (Calendar, Tasks, Memory, Leave-Safe Research, Apple Reminders RPC, voice-triggered **2.5D Parallax Stories, Google Slides, Google Sheets, 4K Portrait/Landscape Infographics & 1080p Video Overviews**, plus **in-place Refine with Voice** for Slides, Sheets, White Papers, Infographics & Videos). | Gemini 3.8 Live on Vertex AI or Gemini 4 Live on the Developer API over `/ws/live`, Proactive Video, Live Camera JPEG streaming |
| **Executive Google Sheets Studio & Iterative Refine** | Say *"find me this data and make a Google Sheet of it"* (via Capture, Live Voice, or Quick Add), export any White Paper / Research Brief, or **refine existing sheets in place** (*"add a 2027 forecast column"*) — styled **multi-tab Google Sheets** with Brand Kit headers, frozen header rows, zebra banding, live **`=SUM` / `=AVERAGE` / `=COUNTA` / `=HYPERLINK`** formulas, Decisions API source grading, and automatic `Meeker Sheets` filing (same Drive URL on refine!). | Gemini 4 Neon, Google Search Grounding, `gemini-decision-2`, Google Sheets API v4 / Drive API v3 |
| **Multi-Variant White Paper Studio, 5 Editorial Voices & Quality Gates** | Upgrades any research project into one or more styled, cited white papers — create up to **6 rolling styled editions (`WhitePaperVariant`)** across **5 publication styles** (`Editorial`, `Consulting`, `Academic`, `Technical`, `Minimalist`), **`Brief` vs `Comprehensive`** length presets, **5 named Editorial Voices** (`Executive Briefer`, `Plain-Spoken Operator`, `Skeptical Analyst`, `Academic Survey`, `Explanatory Narrator`), and all **20 Visual Themes**, authored from Web Research OR **strictly from private BYOS user sources (zero web search)** and stored as individual GCS markdown blobs (`wp-md-<variantId>`). Powered by a **Sub-question Research Brief**, **6 parallel Google-Search-grounded tracks**, **single-pass `gemini-decision-2` Source Authority Grading**, deterministic mechanical acceptance & citation coverage gating (`checkWhitePaperContract`) + **Gemini 4 Carbon 3-Persona Review**, **exact vector SVG charts**, **Nano Banana 3** art, distraction-free **`WhitePaperReaderSheet`** with inline **Style Variant Switcher**, `+ New Style`, **PDF export**, `/r/:token` sharing, and portable **Markdown + Assets `.zip`** bundles. | Gemini 4 Neon (Author), Gemini 4 Carbon (3-Persona Review), Gemini 4 Hydrogen (6-Track Search), `gemini-decision-2`, Nano Banana 3 (`gemini-nano-banana-3`), GCS Blob Storage |
| **Immersive Podcast** | Choose **Studio → Create → Audio → Immersive** for source-based suggestions, two or three speakers with individual voice, accent and personality controls, language, pace, an instrumental score and optional sound effects. Listen to a 30-second preview before replacing the project’s audio. | Gemini scripts and voices, server-generated music and effects, `ffmpeg` |
| **Full-Paper M4A Audiobook & 2-Host Podcast Studio** | Switch between single-voice **Audiobook** and **2-Host Podcast** (`Host` + contrasting Gemini TTS `Cohost`) across **6 podcast styles** (`Conversational`, `Educational`, `Interview`, `Storytelling`, `Debate`, `Newscast`), with strict TTS scrubbing (zero markdown, URLs, citations, LaTeX, or stage directions), parallel synthesis, PCM chapter stitching, and fast-start **M4A (AAC-LC)** encoding for offline playback and download. | Gemini 3.8 Flash TTS (`gemini-3.8-flash-tts`), `ffmpeg`, chunked Firestore / GCS binary storage |
| **Bring Your Own Sources (BYOS — PDF, URL, YouTube, Photos & Notes)** | Import Web article URLs (SSRF-guarded with DNS & redirect checks), YouTube videos, PDFs, document photos/images (magic-byte verified), or pasted text/Markdown from **Today `+`** or the **`Sources`** tab inside any project workspace (up to 10 sources per project). Keep projects strictly private (**`USER SOURCES ONLY`** — including one-tap **BYOS → Write White Paper** with zero web search) or tap **`+ Enrich with Web Research`** anytime to merge verified web citations into a **`RESEARCH + SOURCES`** hybrid project, with one-tap **"After Import"** auto-launch across all 8 peer artifact formats. | Gemini 4 Hydrogen / Gemini 4 Neon Multimodal, SSRF-Guarded Fetch, iOS `.fileImporter` & `PhotosPicker` |
| **Interactive 2.5D Parallax Story Studio** | Turns any Research Report (or BYOS imported source) into a multi-chapter, scroll- and tilt-driven **2.5D visual story** with a monumental **Z-Sandwiched Cover Title** tucked behind midground (`z-mid`) and near-lens (`z-near`) silhouettes, powered by Vertex AI **`gemini-nano-banana-3`** native 4-channel RGBA transparency (`Background.TRANSPARENT` + reference-conditioned `z-scene` / `z-mid` / `z-near` layers + pure-FFmpeg alpha-haze cleaning). Features a multi-theme variant gallery (all **20 Visual Themes**, up to **6 variants**), offline local bundle caching via `MeekerCore.ParallaxStoryCache`, native iOS full-screen `WKWebView` playback with **60 Hz CoreMotion (`CMMotionManager`) gyroscope tilt**, **Recenter Tilt**, **`Depth: 3-Plane` vs `Flat 2D`** toggle, **`Auto-Play Tour`**, `prefers-reduced-motion` support, public revocable web sharing at **`/r/:token/story`** (per-request 128-bit CSP nonces, strict layer allowlisting, zero external CDNs), BYOS one-tap `2.5D Story` auto-launch, and Live Companion tool **`create_parallax_story`**. | Vertex AI Nano Banana 3 (`gemini-nano-banana-3` Native RGBA), Gemini 4 Hydrogen, `ffmpeg`, iOS `WKWebView` + 60 Hz `CMMotionManager` |
| **Infographic Studio (4K `3:4` Portrait & `16:9` Landscape) & Multi-Style Gallery** | First-class **native 4K** visual artifact offering with **20 curated Visual Themes** across 5 categories (`Executive`, `Editorial`, `Data & Tech`, `Illustrated`, `Dark & Bold` — including *Swiss Modernism*, *Isometric 3D*, *Vintage Blueprint*, *Risograph Print*, *Cypress Gouache*, *Cut-Paper Collage*, *Terracotta Linocut*, *Eclipse Dark*, *Cyber-Galactic*, *Noir Editorial*, *Vesper Plum & Gold*, and more). Render and keep **multiple differently styled variants** of the same research side-by-side in a horizontal variant filmstrip + swipeable zoomable fullscreen lightbox (Save to Photos, Share, Delete variant, automatic Drive backup to **`Meeker Infographics`**), or trigger by voice (`create_infographic` / `refine_infographic` with `visual_theme`). | Gemini 4 Neon / Gemini 4 Hydrogen + Google Search Grounding, Nano Banana 3 4K (`gemini-nano-banana-3`), Google Drive API v3 |
| **Video Studio (Explainer, 2.5D Parallax & Cinematic Omni / Veo)** | Turn any White Paper, Imported Source, or brand-new topic into a broadcast-grade **1080p 30fps MP4 Video Overview** in **`16:9` Landscape** or **`9:16` Portrait** across all **20 curated Visual Themes**, with **3 production modes**: fast NotebookLM-style **`Explainer`** (locked-margin editorial plates, artwork-only Ken Burns motion, SVG data charts), **`2.5D Parallax`** (`mode: "parallax"`, rendering a full-bleed **Z-sandwiched cinema title cover** and upgrading visual narrative slides to **3 independent Vertex Nano Banana 3 depth planes at `1.0x / 2.2x / 3.8x` drift** composited via FFmpeg strictly inside locked editorial margins), and **`Cinematic`** (**Gemini Omni 1.2 Flash** / Vertex AI **Veo 3.1** living motion clips interleaved with themed data plates and graceful Ken Burns fallback). Retains 2-Host dialogue or single narrator TTS, native toggleable **`mov_text` + WebVTT** captions (plus optional Burn-in Captions), broadcast **`-15 LUFS`** mastering, clickable **Chapter Scrubbing** in native iOS `AVPlayer`, **In-Place Video Refine**, multi-variant filmstrip gallery, offline caching, Save to Photos, Share, **`Meeker Videos`** Drive backup, and Live Voice control (`create_video_overview` / `refine_video_overview`). | Gemini 4 Neon, Nano Banana 3 (`gemini-nano-banana-3` Native RGBA), Gemini Omni 1.2 Flash (`gemini-omni-1.2-flash`) / Vertex AI Veo 3.1, Gemini 3.8 Flash TTS, `rsvg-convert`, `ffmpeg` |
| **Google Slides Studio v3, 20 Visual Themes, Native Alpha Cutouts & Narrative Engine v3** | Builds **5–30 slide native editable 16:9 Google Slides presentations** across **20 curated light & dark Visual Themes** (complete with WCAG AA contrast adaptation, dark-mode SVG chart styling, and **Native Transparent-Cutout Visuals** — split-feature and focal illustration slides automatically generate isolated objects/visual metaphors with Vertex Nano Banana 3 `Background.TRANSPARENT`, clean alpha fringes `alpha < 24` via FFmpeg, and preserve genuine RGBA PNG alpha all the way into the Google Slides API so artwork floats borderlessly over any light or dark canvas — **never** full-slide rasterization). Powered by **Presentation Narrative Engine v3**: **13 canonical narrative arcs**, **7 Audience Personas × 3 Goals**, waterfill section budgeting, numeric grounding gate, deterministic layout normalizer, 6-dimension editorial review → surgical `slideIndex`-patch revision, **5 one-tap Gemini 4 Carbon Narrative Critique presets**, **15 curated native layouts**, **2400px SVG charts**, **2-Pass Decisions API Vision QA**, **Speaker Notes**, in-place Refine, and **Multi-Variant Re-Render** to keep multiple themed decks side-by-side! | Narrative Engine v3, Gemini 4 Neon & Carbon + `gemini-decision-2` QA, Vertex AI Nano Banana 3 Native RGBA, Google Slides API v1, Google Drive API v3 |
| **Shareable Interactive Web Reader (`/r/:token`) & Public 2.5D Story (`/r/:token/story`)** | Opt-in 256-bit cryptographically random, revocable, expiring public reader links for any White Paper — zero-JavaScript CSP-locked (`script-src 'none'`) responsive dark/light article with collapsible TOC, inline vector SVG charts & Nano Banana visuals, embedded **HTML5 `<video>` Overview player + WebVTT captions & chapter pills** (`/r/:token/video`), HTTP `206 Range` M4A audiobook player, GCS Signed URL direct streaming, ETag caching, quick-open Google Slides CTA, and a one-click linked **Interactive 2.5D Parallax Story** web experience at **`/r/:token/story`** secured by per-request 128-bit cryptographic CSP nonces (`script-src 'nonce-...'`), strict layer asset allowlisting, zero external CDNs, and `prefers-reduced-motion` support. | Cloud Run Zero-JS HTML Renderer, Per-Request 128-Bit CSP Nonce 2.5D Story Renderer, GCS Byte-Range & Signed URL Streaming |
| **Proactive Morning Briefings & Smart Push Alerts** | Timezone-aware daily Morning Briefing push notifications (configurable hour/minute in Settings) + remote completion pushes when White Papers, Slides, or Audiobooks finish — backed by a zero-dependency native HTTP/2 Apple APNs ES256 provider, Cloud Scheduler cron, iOS `BGAppRefreshTask`, and local `UNCalendarNotificationTrigger` fallback. | Native Node `http2` APNs ES256, Cloud Scheduler, iOS `BGAppRefreshTask` & `UserNotifications` |
| **Themed Google Docs & Drive Export** | Exports any White Paper with all inline visuals (1600px rasterized SVG charts + optimized Nano Banana images) directly into a native editable **Google Doc** styled in any of the **20 Visual Themes** (custom masthead banner, typography, KPI strip, callouts & table headers) + full-resolution **`Visual Assets`** Drive subfolder, with **Multi-Variant Export** so you can re-export styled copies side-by-side! | Google Drive API v3 (`drive.file` narrow scope), `rsvg-convert`, `ffmpeg` |
| **Apple Reminders & Calendar** | Schedule combines confirmed Meeker events with Apple Calendar for the selected day. Type or dictate a question like “What’s my day like tomorrow?” in Capture. The default **Today** smart list includes open reminders due today or overdue across lists. You can choose a specific Apple list, browse all open items, or save a batch of reminders through Live Voice. | Apple EventKit, WebSocket Device Tool RPC |
| **Interactive Widgets, Live Activities & Siri** | Home Screen Action Hub (`S/M/L`), Quick Brain Dump (`S/M`), Lock Screen (`Circular/Rectangular/Inline`), Control Center / Action Button widget, **Dynamic Island Live Activity** with reactive waveform & timer, and **4 Siri Shortcuts** (`CaptureThought`, `AskMemory`, `TodayBriefing`, `QuickAddTask`). | WidgetKit, App Intents, ActivityKit, POSIX `flock()` cross-process App Group store |
| **Second Brain Memory & ADK Telemetry** | Persistent semantic memory across every session, instant natural-language Q&A over past thoughts, automatic topic clustering, Weekly Executive Digest PDF, Full Archive Markdown export, zero-secret JSON backups, and live **ADK Event Stream** observability. | Vertex AI Memory Bank + Cloud Firestore mirror, `@google/adk` Events |
| **Single-Source-of-Truth Real-Time Multi-Device Sync, Security & Performance** | Cloud Firestore authoritative sync + **Multi-Instance Real-Time SSE Sync (`/api/events/stream` bridged via Firestore `onSnapshot`)** delivering `< 200 ms` updates across iPhone and iPad, **zero-heap GCS byte-range streaming (`206 Partial Content`)** for videos/audiobooks/infographics/2.5D story layers/white-paper variant markdown blobs (`wp-md-*`), **Firestore `.select(...)` field-projected hydration + HTTP `ETag` (`304 Not Modified`)**, **Studio Job Registry with stale-job auto-reaping (including `whitepaper_variant`), `SIGTERM` interruption, concurrency semaphore (`STUDIO_RENDER_SEMAPHORE`), and unified jittered retry/timeouts**, SSE-first adaptive iOS polling, bounded `NSCache` + LRU disk eviction (including `MeekerCore.ParallaxStoryCache` offline story bundles), Live Companion mid-session WebSocket auto-reconnect & `AVAudioEngineConfigurationChange` recovery, monotonic deletion tombstones, cross-process `flock()` locking + `stateVersion` optimistic concurrency between App & Widgets, **Decisions API Apple Reminders auto-routing** & live **ADK Event Stream** telemetry, native `zlib` gzip compression, HSTS + strict zero-JS CSP on `/r/:token` + per-request 128-bit nonce CSP on `/r/:token/story`, constant-time `timingSafeEqual` cron auth, magic-byte logo validation, offline mutation replay queue, and deterministic on-device fallback parser. | Cloud Firestore, Cloud Storage (GCS) Byte-Range Streaming, Multi-Instance SSE `/api/events/stream`, Firebase Auth, iOS Shared Keychain, `gemini-decision-2`, Native Node `zlib` & `crypto` |

---

## System Architecture

```mermaid
flowchart TB
    subgraph IOS["iPhone / iPad / Duo Landscape — Native SwiftUI (Swift 6, iOS 18+)"]
        APP["Meeker App<br/>Capture · Today · Projects · Memory"]
        LIVEUI["Live Voice & Camera Companion<br/>Half-Duplex Echo Gate · 16kHz PCM · Vision"]
        WPUI["Unified Project Workspace ([Brief] · [Sources] · [Studio])<br/>8 Equal Peer Artifacts · ArtifactCreatorSheet · WhitePaperReaderSheet · 2.5D Story · Video · Slides · Audio"]
        WIDGETS["Widgets & Siri<br/>Action Hub · Lock Screen · Control Center · Dynamic Island"]
        EK["Apple EventKit Bridge<br/>Calendar + Full Multi-List Reminders (Today-First)"]
        STORE["Shared App Group Store (flock)<br/>+ Shared Keychain Access Group"]

        APP <--> STORE
        WIDGETS <--> STORE
        APP <--> EK
        LIVEUI <--> EK
        APP --> WPUI
        APP --> LIVEUI
    end

    subgraph CLOUD["Google Cloud Run (cloud/) — Express + TypeScript + @google/adk"]
        ORCH["ADK Orchestrator (SequentialAgent)<br/>Proofreader → Summarizer ∥ Intent Classifier → Chrono Resolver"]
        LIVESRV["Live Companion Proxy (/ws/live)<br/>Gemini Live · Proactive Video · 23 Tools + EventKit RPC"]
        WPENG["White Paper Studio, Multi-Variant Editions (≤ 6) & Web Enrichment<br/>Sub-Questions · 6-Track Search or Private BYOS · 5 Voices · wp-md-* Blobs · Carbon 3-Persona QA"]
        PARALLAX["2.5D Parallax Story Studio<br/>Nano Banana 3 Native RGBA (z-scene/mid/near) · Z-Cover · /r/:token/story"]
        SLIDES["Google Slides Studio v3 · Narrative Engine v3<br/>13 Arcs · 7×3 Personas · Native RGBA Cutouts · 6-Dim Review · Vision QA"]
        INFO["Infographic Studio (3:4 Portrait & 16:9 Landscape)<br/>Grounded Plan → Nano Banana 3 4K → Meeker Infographics"]
        VIDEO["Video Studio (Explainer · 2.5D Parallax · Cinematic Omni / Veo)<br/>Storyboard → 3-Plane 1.0x/2.2x/3.8x / Omni 1.2 / Veo / SVG → TTS + mov_text CC → 1080p MP4"]
        SHEETS["Google Sheets Studio & In-Place Refine<br/>Grounded Search → Gemini 4 Neon Workbook → Live Formulas & Drive Fallback"]
        SSE["Multi-Device SSE Sync Hub (/api/events/stream)<br/>Sub-200ms Per-User Live Action, Report & Session Push"]
        AUDIO["Audio Studio<br/>Audiobook · 2-Host Podcast · Immersive Podcast → ffmpeg M4A"]
        WS["Google Workspace Tools<br/>Calendar · Tasks · Drive · Docs · Slides · Sheets"]
    end

    subgraph GCP["Google Cloud & Firebase Platform"]
        VERTEX["Vertex AI + Gemini Decisions API<br/>Gemini 4 Hydrogen · Neon · Carbon · 3.8 Live · TTS · gemini-decision-2<br/>Omni 1.2 / Veo 3.1 · Nano Banana 3 & 2.1 · Memory Bank"]
        FS["Cloud Firestore + Firebase Auth<br/>users/{uid}/sessions, actionItems, researchReports, memories"]
        GWS["Google Workspace<br/>Calendar · Tasks · Drive · Docs · Slides"]
    end

    APP -- "HTTPS + NDJSON Stream<br/>Firebase Bearer + X-Meeker-Workspace-Token" --> ORCH
    LIVEUI <-- "Bidirectional WebSocket (/ws/live)<br/>Audio · Camera JPEG · Device Tool RPC" --> LIVESRV
    WPUI -- "Async Cloud Jobs + Polling" --> WPENG
    WPUI -- "Offline Bundle + 60 Hz Gyro" --> PARALLAX
    WPUI -- "Google Slides API + Ephemeral RGBA Media" --> SLIDES
    WPUI -- "Portrait 3:4 & Landscape 16:9" --> INFO
    WPUI -- "1080p MP4 + mov_text CC" --> VIDEO
    WPUI -- "M4A Stream & Offline Download" --> AUDIO

    ORCH --> VERTEX
    LIVESRV --> VERTEX
    WPENG --> VERTEX
    PARALLAX --> VERTEX
    SLIDES --> VERTEX
    INFO --> VERTEX
    VIDEO --> VERTEX
    AUDIO --> VERTEX

    ORCH --> FS
    LIVESRV --> FS
    WPENG --> FS
    PARALLAX --> FS
    SLIDES --> FS
    INFO --> FS
    VIDEO --> FS
    AUDIO --> FS

    WS --> GWS
    SLIDES --> GWS
    INFO --> GWS
    WPENG --> GWS
    LIVESRV --> WS
```

---

## Quick Start (5 Minutes)

> **Bring Your Own Firebase & Google Cloud Project:** Meeker ships with **no shared backend, no shared Firebase project, and no bundled keys**. Every user deploys their own private Firebase + Cloud Run instance (or runs completely offline in Local Sandbox mode). See **[docs/SETUP.md](docs/SETUP.md)** for the full step-by-step Firebase, Google Cloud, OAuth, and Xcode guide.

### 1. Run Backend & Unit Tests Locally (Zero Credentials Required)

```bash
# Clone the repository
git clone https://github.com/welshofer/meeker.git
cd meeker

# Install and verify the Cloud Run backend, module checks and production bundle
make cloud-install
make cloud-check
cd cloud && npm run build && cd ..

# Run the MeekerCore Swift unit tests
make ios-test

# Verify iOS App + Widgets compile cleanly (no signing needed)
make ios-build
```

If Xcode reports a missing Metal toolchain, install it with `xcodebuild -downloadComponent MetalToolchain`. Regenerate the project with `make ios-gen` after changing `ios/project.yml`. Run the Meeker scheme’s UI tests on an iPhone simulator to exercise the four tabs with an isolated local store.

Start the local dev backend at `http://127.0.0.1:8080`:

```bash
cp cloud/.env.example cloud/.env
make cloud-dev
```

Talk live defaults to `gemini-3.8-live` on Vertex AI. To use `gemini-4-live` with Developer API quota, set `GEMINI_API_KEY` and `GEMINI_LIVE_PREFER_API_KEY=true`. Leave `GEMINI_LIVE_MODEL` unset to use the default for each provider. The [Live connection guide](docs/ARCHITECTURE.md#3-bidirectional-gemini-live-voicevision--on-device-eventkit-rpc) explains the fallback.

> **Optional — Enable Gemini Decisions API (`gemini-decision-2`):** Set `GEMINI_API_KEY` (from [Google AI Studio](https://aistudio.google.com/apikey)) in `cloud/.env` (or your Cloud Run env vars) to enable zero-output-token calibrated probability gating for **Slides Visual QA**, **White Paper & Sheets Source Authority Grading**, **Autonomy Consent Gating**, **Live Meeting Chunk Triage**, and **Apple Reminders List Auto-Routing** (with live telemetry in **Settings → ADK Event Stream**, automatically falling back to Vertex AI when unset). Verify end-to-end live accuracy anytime with `cd cloud && npm run bench:decisions`.

### 2. Configure Your Personal iOS Overrides (Gitignored)

Meeker keeps all personal signing, server URLs, and OAuth config strictly outside git:

```bash
# 1. Create your gitignored local Xcode config
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
# Edit ios/Config/Local.xcconfig with your Apple Team ID, Cloud Run URL, and reversed OAuth Client ID

# 2. (Optional) Drop your Firebase config into place — copied automatically at build time if present
# ios/Meeker/Resources/GoogleService-Info.plist
```

Open `ios/Meeker.xcodeproj` in **Xcode 16+** and press **Run** on Simulator or your iPhone. Even before connecting Google Cloud, Meeker works immediately in **Local Offline / Sandbox Mode** with on-device speech recognition, deterministic parsing, Apple Calendar/Reminders sync, and interactive widgets.

### 3. Create & Deploy Your Own Firebase + Google Cloud Project

1. **Create your own Firebase project** at [console.firebase.google.com](https://console.firebase.google.com) (Blaze plan for Cloud Run + Vertex AI), enable **Firestore (Native mode)** and **Authentication** (**Anonymous** + **Google**), register an iOS app (`com.meeker.app`), and download your personal `GoogleService-Info.plist` into `ios/Meeker/Resources/GoogleService-Info.plist` (gitignored).
2. **Deploy the backend & Firestore rules to your project:**

```bash
# Authenticate with Google Cloud & Firebase
gcloud auth login
gcloud auth application-default login
firebase login

# Point Firebase CLI at YOUR project (gitignored)
cp firebase/.firebaserc.example firebase/.firebaserc
# Edit firebase/.firebaserc -> replace "your-gcp-project-id" with your Firebase project ID

# Optional: Provision APIs, Firestore, Artifact Registry & least-privilege SA via Terraform
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
terraform -chdir=terraform init && terraform -chdir=terraform apply

# Optional: Create a Vertex AI Agent Engine Memory Bank
make memory-bank

# Deploy Cloud Run + Firestore Security Rules & Indexes
GOOGLE_CLOUD_PROJECT=your-firebase-project-id \
VERTEX_AI_AGENT_ENGINE_ID=your-agent-engine-id \
make deploy
```

Paste your new `https://meeker-cloud-....run.app` URL into **Meeker → Settings → Cloud Run URL** (or `ios/Config/Local.xcconfig`) and tap **Connect Google Account**. See **[docs/SETUP.md](docs/SETUP.md)** for full details.

---

## Documentation Map

| Guide | What's Inside |
| :--- | :--- |
| **[docs/CAPABILITIES.md](docs/CAPABILITIES.md)** | Exhaustive breakdown of every screen, affordance, widget, Siri shortcut, the **Unified Project Knowledge & Peer-Artifact Studio Hub (`[Brief]` · `[Studio]` · `[Sources]`)**, **Multi-Variant Styled White Papers** (`WhitePaperReaderSheet`), **1-Tap Return from Today** (`Jump Back Into Artifacts` shelf & Quick-Launch cards), Live Voice/Camera tools (23 tools), Interactive 2.5D Parallax Story Studio, 3-mode Video Studio (`Explainer`, `2.5D Parallax`, `Cinematic Veo`), Infographic Studio (`3:4` & `16:9`), Narrative Engine v3 & Native RGBA Google Slides, 2-Host Podcast Studio, and Apple Reminders/Calendar capability. |
| **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** | Deep engineering diagrams, ADK agent graph, WebSocket Device RPC protocol, Unified Project Knowledge & Multi-Variant White Paper (`wp-md-*` blobs + Web Research Enrichment) architecture, 2.5D Parallax Story & Native RGBA Alpha pipelines, 3-mode Video Studio, Narrative Engine v3 & Infographic Studio pipelines, Google Slides transparent-cutout & ephemeral media architecture, single-source-of-truth Firestore sync model, and complete REST/WS API reference. |
| **[docs/SETUP.md](docs/SETUP.md)** | Step-by-step setup & deployment playbook for Google Cloud, Vertex AI, Firebase Auth, Google Workspace OAuth (iOS PKCE), Xcode signing, App Groups, Keychain Access Groups, and troubleshooting. |
| **[SECURITY.md](SECURITY.md)** | Defense-in-depth security model, zero-secret conventions, Keychain & Firestore tenant isolation, and vulnerability reporting. |
| **[CONTRIBUTING.md](CONTRIBUTING.md)** | Local checks (`npm run check`, `swift test`), XcodeGen regeneration workflow, and PR checklist. |
| **[NOTICE](NOTICE)** & **[LICENSE](LICENSE)** | Apache License 2.0 and formal attribution to `milesLV/Scribant-Agent` and Google's open-source ecosystem. |

---

## Repository Structure

```text
meeker/
├── cloud/                  # Node.js 22 / TypeScript / Express / @google/adk Cloud Run backend
│   ├── src/agents/         # Scribant-inspired ADK SequentialAgent + ParallelAgent orchestrator & skills
│   ├── src/services/       # Live Companion, 2.5D Parallax Story Studio, Video Studio, White Paper Studio,
│   │                       #   Google Slides (Native RGBA Cutouts) & Sheets Studios, Decisions API, SSE Sync Hub, TTS Audio, SVG Charts, Workspace, Firestore
│   └── Dockerfile          # Multi-stage container with ffmpeg + librsvg2-bin (rsvg-convert)
├── ios/                    # Native Swift 6 / SwiftUI iOS 18+ app + WidgetKit + App Intents
│   ├── Config/             # Base.xcconfig + Local.xcconfig.example (Local.xcconfig is gitignored)
│   ├── Meeker/             # App views (ProjectWorkspaceViews, ArtifactCreatorSheet, WhitePaperReaderSheet, 2.5D Story WKWebView + 60 Hz Gyro), Live Voice/Camera engine, EventKit bridge, PDF/Audio/Auth services
│   ├── MeekerWidgets/      # Home Screen, Lock Screen, Control Center & Dynamic Island Live Activities
│   ├── SharedIntents/      # Shared AppIntents powering Widgets & Siri Shortcuts
│   ├── Packages/MeekerCore/# Platform-independent Swift 6 domain models, API client, ParallaxStoryCache, sync merger & 99 tests
│   └── project.yml         # Canonical XcodeGen spec
├── firebase/               # Firestore security rules, composite indexes & Firebase config
├── terraform/              # Infrastructure-as-Code for GCP APIs, Firestore, IAM & Artifact Registry
├── scripts/                # One-command Cloud Run & Firestore deploy script
└── docs/                   # Comprehensive guides + high-res Meeker Meerkat icon assets
```

---

<div align="center">
  <sub>Built with deep admiration for the Google engineers behind <a href="https://github.com/milesLV/Scribant-Agent"><b>Scribant-Agent</b></a>, Google ADK, Gemini, Nano Banana, Vertex AI, and Firebase.</sub><br/>
  <sub>Licensed under the <a href="LICENSE">Apache License 2.0</a>.</sub>
</div>
