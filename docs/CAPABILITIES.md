# Meeker — Complete Capabilities Reference (v3.0.0)

This guide documents **every single capability** built into Meeker through **v3.0.0 (Build 71)** across **iPhone, iPad, Mac Catalyst, Widgets, Control Center, Live Activities, Siri**, and the standalone **Meeker Archive for Mac** reader:
- **Unified Project Workspace (`Brief` · `Sources` · `Artifacts` · `Studio`)** with **14 equal peer artifact formats** across **21 curated visual themes** (plus synced custom Brand Kit), **Grid/List view toggles**, **Newest/Oldest date sorting**, **color-coded artifact type icon badges**, **Courses / Collections with Exam & Milestone Countdowns**, and **Cross-Project Course Final Exam Cram Sheets**.
- **4 Brand-New Interactive Studios (v3.0.0):** **Interactive Explainer & Live Simulation** (`/r/:token/explainer`), **Interactive Knowledge Map & Prerequisite Graph** (`/r/:token/map`), **Timed Practice Exam & Auto-Graded Diagnostics** (`/r/:token/exam`), and **Weighted Decision Matrix & Trade-Off Workbench** (`/r/:token/decision` + 1-tap Commit Actions to Today).
- **6 Zero-OAuth / Next-Gen Studio Upgrades (v3.0.0):** **Interactive Audio Studio v2** (multi-variant history, synced transcripts, "Ask the Host"), **Standalone Slide Deck v4** (native 16:9 HTML5 player + `.pptx` + 2-up handouts), **Hybrid Vector-Native Infographic v2** (4 formats + 6-card carousels), **Study Deck v2** (image occlusion, exam-date SM-2 compression, Voice Quiz, `.apkg`/`.csv`), **Native Data Workbook & What-If Model** (`.xlsx`/`.csv`, live What-If sliders, `/r/:token/sheet`), and **Purpose-Built Document Studio** (6 templates, `.docx`/PDF/Markdown, `/r/:token/doc`).
- **Tutorial Studio & Tutoring Suite:** Step-by-step worked tutorials compiled via **XeLaTeX** with **SymPy** math verification, exact plots, **Printable Blank Student Worksheet PDFs**, **PencilKit Worksheet Markup + 1-Tap "Check My Ink"** grading, **AI Step Coach**, **Practice Twins**, **Spaced-Repetition Weak-Spot Drills**, **2-Column Exam Cram Sheet PDFs**, **Commute Audio Review**, **Course Mastery Hub**, and **Two-Way Student Study Portal Sync** (`/r/:token/tutorial?mode=student` + `/r/:token/tutorial/checkin`).
- **Live Voice & Camera Companion (`35` non-blocking tools):** Auto-reconnecting Gemini Live voice + proactive camera sessions with inline typeset math/graph cards, **Live Camera + Voice Socratic Tutor**, hands-free **"Snap & Tutor This"**, voice creation for every Artifact Studio (`create_interactive_explainer`, `create_knowledge_map`, `create_practice_exam`, `create_decision_matrix`, zero-OAuth `create_google_sheet`), and on-device EventKit Apple Reminders RPC.
- **PaperViz Stylist & Multi-Round Vision Critic:** End-to-end visual quality refinement and surfaced **Studio Quality Telemetry** across Infographics, White Paper figures, Tutorial diagrams/SVG plots, Google Slides visuals, Video Overviews, and 2.5D Parallax Stories, with single-asset re-roll.
- **Proactive Study Nudges, System-Wide File Import & Mac Drag-and-Drop:** Forgetting-curve and exam-countdown **Study Sprint** cards on Today & Widgets, proactive exam countdown alerts in Morning Briefings, system-wide **Open In Meeker** for PDFs/images, and native **Mac Catalyst / iPad drag-and-drop** into Projects.

---

## 1. Voice Capture Studio (`Capture` Tab)

<p align="center">
  <img src="screenshots/capture.png" alt="Capture Studio" width="260" />
</p>

- **One-Tap Streaming Dictation:** Tap the central orb (or launch via Widget, Control Center, Action Button, or Siri) to speak naturally without structure.
- **Hybrid On-Device + Gemini Cloud STT:** Uses Apple's `SFSpeechRecognizer` for instant zero-latency live words on screen, paired with automatic **Gemini Cloud STT / Google Cloud Speech** fallback and optional multi-speaker diarization (`enableDiarization`, `maxSpeakers`).
- **Live Audio Monitor:** Real-time 16 kHz mono reactive level meter and standby/recording waveform visualization.
- **4-Stage Streaming ADK Pipeline (NDJSON):** Inspired directly by [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent), Meeker streams results stage-by-stage as you talk or type:
  1. **Proofread (`proof`):** Fixes speech-to-text homophones and punctuation while protecting intentional wording via a deterministic disfluency guard.
  2. **Rolling Summary (`summary`):** Compacts messy speech into a crisp hierarchical Markdown outline with compaction ratio tracking.
  3. **Intent Classification (`plan`):** Extracts structured **Calendar Events**, **Tasks**, and **Research Questions** (including requested deliverable kind: White Paper, 2.5D Parallax Story, Google Slides, Google Sheet, Infographic, or Video Overview) using a 40-word rolling window enriched with Vertex AI Memory Bank context.
  4. **Deterministic Date/Time Resolution (`plan_resolver`):** Resolves natural phrases (*"next Thursday at 3pm"*, *"in two weeks"*) against your exact local IANA timezone via `chrono-node`.
- **Interactive Transcript Editing & Live Reconciliation:** Edit any mistyped word directly in the transcript — Meeker reconciles stale extracted items upstream so bogus transcriptions never linger in your agenda or cloud database.
- **Capture Templates:** One-tap prompt starters (*Brain Dump*, *Meeting Notes*, *Daily Standup*, *Research Brief*) + quick-try examples for first-time setup.
- **Autonomy Modes (`Manual` / `Consent` / `Auto`):**
  - `Manual`: Extracts items into a review queue; nothing executes until you tap Approve.
  - `Consent`: Auto-executes explicit commands (*"Schedule..."*, *"Remind me..."*) while holding uncertain/implicit items for confirmation — optionally backed by calibrated **Gemini Decisions API (`gemini-decision-2`)** probability scoring (`is_explicit_command`, `is_transcription_artifact`, `needs_human_confirmation`).
  - `Auto`: Executes high-confidence items automatically in real time with 1-tap Undo.
- **Session Exports:** Export any captured voice session as a vector **PDF**, share clean **Markdown**, or **Save directly to Google Drive** (`Meeker Notes` folder).

---

## 2. Live Voice & Camera Companion (`Talk Live with Meeker`)

Talk live streams voice and camera input over `/ws/live`. It uses **Gemini 3.8 Live** on Vertex AI by default. The optional Developer API uses **Gemini 4 Live** and can fall back to Vertex AI before the first audio response.

New calls start in American English. Ask Meeker to switch languages at any time. Asking for a translation leaves the conversation language unchanged.

- **Zero-Self-Interruption Half-Duplex Echo Guard:** Hardware Voice Processing (`AVAudioSession.Mode.voiceChat` + voice-processing I/O) combined with intelligent playback echo gating ensures Meeker never hears her own speaker output, interrupts herself, or loops in conversation (while keeping full-duplex wide open on AirPods/headphones).
- **Mid-Session Auto-Reconnect, Ping Watchdog & Hardware Audio Recovery:**
  - **Exponential-Backoff WebSocket Reconnect:** Automatically recovers transient cellular or Wi-Fi drops mid-conversation (`600 ms → 1.4 s → 3.0 s → 5.5 s`), seamlessly restoring your live session and preserving active camera state without dropping your flow.
  - **Keepalive Ping Watchdog:** Continuously probes connection liveness and closes half-open cellular blackholes after 2 consecutive unanswered pings so reconnect triggers immediately instead of stalling silently.
  - **`AVAudioEngineConfigurationChange` & Interruption Recovery:** Automatically rebuilds and resumes the audio pipeline when Bluetooth headsets/AirPods connect or disconnect mid-call, or after phone call / Siri audio interruptions.
- **8 Selectable Curated Gemini Voices:** `Aoede` (default), `Puck`, `Charon`, `Kore`, `Fenrir`, `Leda`, `Orus`, `Zephyr` — selectable live inside the call or in Settings.
- **Configurable Thinking Depth** on Gemini 4 Live lets you adjust reasoning latency and depth (`MINIMAL`, `LOW`, `MEDIUM`, `HIGH` — Fast / Balanced / Deep).
- **Live Camera "Point & Organize" Mode with Proactive Video:**
  - Toggle the camera live during any voice call (supports rear & front camera switching and graceful portrait/landscape rotation) with **Proactive Video** enabled (`proactivity: { proactiveVideo: true }`).
  - Streams throttled JPEG frames straight to Gemini Live so you can point at whiteboards, event flyers, conference schedules, receipts, or handwritten lists and say *"Put all of those dates on my calendar"* or *"Add those ingredients to my grocery list"*.
  - Automatic session reconnection and clean teardown when entering/exiting camera mode repeatedly.
- **Live Text Interjection:** Type silently mid-call when you can't speak aloud.
- **28 Non-Blocking Live Tools (Cloud + On-Device EventKit RPC)** — including the 23 core calendar, task, memory, research, Studio create/refine, and Apple Reminders RPC tools below, plus:
  - `display_math` — Renders structured step-by-step LaTeX/MathML equation cards live inside the call and persisted session archive.
  - `generate_image` — Generates exact mathematical graphs, diagrams, and camera remixes mid-conversation.
  - `create_tutorial` — Builds a full worked XeLaTeX Tutorial from voice or a live camera snapshot (`use_camera_frame` — **"Snap & Tutor This"**).
  - `update_tutorial_mastery` — Marks a tutorial problem `mastered`, `revisit`, or `stuck` live during a Socratic tutoring call and syncs straight to Course Mastery Hub.
  - `focus_tutorial_problem` — Advances or switches the active tutorial problem banner inside `LiveCompanionSheet` (`tutorial_focus` WS event).

| Tool Name | Where It Runs | What It Does |
| :--- | :--- | :--- |
| `get_calendar_schedule` | Cloud + Device Snapshot | Reads real multi-calendar schedule (Apple Calendar + Google Calendar + Meeker Agenda) with exact local timezone math — never hallucinates UTC shifts. |
| `schedule_event` | Cloud + Device Sync | Schedules timed or all-day events with automatic overlap/conflict detection and suggested free slots. |
| `resolve_conflict` | Cloud + Device Sync | Reschedules an existing calendar event to a conflict-free time once the user confirms aloud. |
| `create_task` | Cloud Firestore + Workspace | Creates prioritized Meeker tasks with due dates, notes, widget pinning, and `#tags`. |
| `complete_task` | Cloud + Google Tasks | Marks existing Meeker tasks completed and syncs completion status back to Google Tasks. |
| `delete_action` | Cloud + Google Workspace | Permanently dismisses/deletes Meeker tasks, calendar events, or research items with monotonic tombstone sync. |
| `query_memory` | Cloud (Vertex AI Memory Bank) | Searches your persistent cross-session Second Brain memory and quotes past context accurately. |
| `run_research` | Cloud (Google Search) | Instant-ack leave-safe grounded Google Search (`brief`, `deepDive`, `compare`, or full `whitepaper`), immediately persists to Firestore + emits a live receipt card (`Open Research →`), runs detached on Cloud Run, and notifies you on completion even if you leave voice or the app. |
| `create_google_slides_deck` | Cloud (Google Slides Studio v3 + Narrative Engine v3) | Builds a custom **5–30 slide** native editable widescreen Google Slides deck in any of the **20 Visual Themes** (from an existing White Paper/Brief OR from scratch via 4-track grounded search), using **Presentation Narrative Engine v3** (13 canonical arcs, 7 Audience Personas × 3 Goals, numeric grounding, 6-dimension editorial review), WCAG AA dark/light adaptation, **native transparent-cutout Nano Banana 3 RGBA visuals** floating borderlessly on split/focal layouts, 2400px SVG charts, Decisions API Vision QA, and speaker notes saved directly into `Meeker Presentations`. |
| `create_google_sheet` | Cloud (Google Sheets Studio) | Either turns an existing White Paper/Research Brief into a multi-tab Google Sheet, OR runs fresh grounded Google Search (*"find me this data and make a Google Sheet of it"*) + Decisions API source grading + styled workbook with live `=SUM`/`=AVERAGE`/`=COUNTA`/`=HYPERLINK` formulas saved in `Meeker Sheets`. |
| `create_infographic` | Cloud (Infographic Studio) | Creates a publication-grade visual **Infographic** in **Portrait (`3:4`)** or **Landscape (`16:9`)** styled in any of the **20 Visual Themes** (`visual_theme`) from an existing White Paper/Brief OR from scratch via grounded Google Search research, rendered with Nano Banana 3 (4K) and optionally backed up to **`Meeker Infographics`** in Google Drive. |
| `create_video_overview` | Cloud (Video Studio) | Produces a broadcast-grade **1080p 30fps MP4 Video Overview** across **3 production modes** — **`Explainer`**, **`2.5D Parallax`** (`mode: "parallax"`, Z-sandwiched cover + 3 independent `1.0x / 2.2x / 3.8x` depth planes), or **`Cinematic (Veo)`** — in **`16:9` Landscape** or **`9:16` Portrait**, **`2-Host` Dialogue** or Single **`Narrator`**, across all **20 Visual Themes**, with native toggleable `mov_text` closed captions (plus optional burn-in captions), chapter scrubbing, and optional **`Meeker Videos`** Drive backup. |
| `create_parallax_story` | Cloud (2.5D Parallax Story Studio) | Turns an existing Research Report/Brief or brand-new topic (with optional `visualTheme` across all 20 themes) into a multi-chapter interactive **2.5D Parallax Story** featuring Vertex AI **Nano Banana 3** native 4-channel RGBA layers (`z-scene` / `z-mid` / `z-near`) and a monumental Z-sandwiched cover title, running leave-safe in the background in `Today → Research`. |
| `refine_google_slides` | Cloud (Google Slides Studio v3) | Surgically refines an **existing Google Slides deck in place** from spoken feedback (*"Make slide 12 more visual and add a slide on nuclear fusion"*), preserving the exact same Google Slides link in Drive. |
| `refine_google_sheet` | Cloud (Google Sheets Studio) | Surgically updates an **existing Google Sheet in place** (*"Add a 2027 forecast column with growth formulas"*), preserving the exact same Google Sheets link in Drive. |
| `refine_white_paper` | Cloud (White Paper Studio) | Surgically revises or expands an **existing completed White Paper** with targeted live Google Search and optional new vector SVG charts. |
| `refine_infographic` | Cloud (Infographic Studio) | Refines an **existing Infographic in place**, applies a new Visual Theme, or switches orientation between **Portrait (`3:4`)** and **Landscape (`16:9`)** from spoken instructions (*"Switch it to landscape 16:9 in Vintage Blueprint and highlight the cost savings"*). |
| `refine_video_overview` | Cloud (Video Studio) | Refines an **existing Video Overview in place** from spoken instructions — adjust pacing, focus, production mode (`explainer` ↔ `parallax` ↔ `cinematic`), aspect ratio (`16:9` ↔ `9:16`), narration format (`2-Host` ↔ `Narrator`), Visual Theme, or caption burn-in settings while saving the updated render cleanly into the report's multi-variant gallery. |
| `list_apple_reminders` | **On-Device EventKit RPC** | Reads real Apple Reminders across **any** list (`Today`, `Reminders`, `Groceries`, `Work`, etc.), filterable by list, due window, or keyword. |
| `create_apple_reminders` | **On-Device EventKit RPC** | Atomically commits **1 to 40 reminders in a single `EKEventStore.commit()`** into any list (e.g., adding every ingredient from a recipe to your grocery list in one voice follow-up) with fuzzy apostrophe-safe list matching. |
| `complete_apple_reminder` | **On-Device EventKit RPC** | Checks off or reopens any native Apple Reminder by fuzzy title & optional list name. |
| `update_apple_reminder` | **On-Device EventKit RPC** | Renames, updates notes/due date/time/priority, or moves an Apple Reminder between lists. |
| `delete_apple_reminder` | **On-Device EventKit RPC** | Deletes a native Apple Reminder on demand. |

---

## 3. Unified Project Knowledge, Courses & Peer-Artifact Studio Hub (v2.9.1)

Every research question, assignment scan, and BYOS import opens into a modular **4-Tab Project Workspace** (`Brief` · `Sources` · `Artifacts` · `Studio`) across iPhone, iPad, and Mac Catalyst, organized by **Courses / Collections** with optional **Exam & Milestone Countdowns**, **Grid/List view toggles**, **Newest/Oldest date sorting**, **color-coded artifact type icon badges**, and **Mac/iPad Drag-and-Drop** source ingestion across all **9 equal peer deliverable formats** and **21 curated visual themes**:

- **`Brief` Tab (Grounded Project Knowledge Layer):**
  - Displays a clear **Project Origin Badge** — **`WEB RESEARCH`**, **`USER SOURCES ONLY · NO WEB RESEARCH`**, or **`RESEARCH + SOURCES`** — so you always know at a glance whether a project is grounded in public web search, strictly private user files, or a hybrid synthesis of both.
  - Surfaces the executive abstract, extracted **KPI metrics strip**, and scannable **key findings** distilled from the project knowledge.
  - Offers one-tap contextual actions right inside the Knowledge Layer: **BYOS → Write White Paper** (generates a full styled White Paper strictly from your attached private files with zero web search) and **`+ Enrich with Web Research`** (`POST /api/research/reports/:reportId/enrich-research`) to augment any BYOS project with verified live web citations on demand.
- **`Studio` Tab (All 8 Artifact Types as 100% Equal Peers):**
  - Elevates **White Paper** to sit at the **exact same hierarchy level** as **Video**, **2.5D Story**, **Audio**, **4K Poster (Infographic)**, **Google Slides**, **Google Docs**, and **Google Sheets**.
  - Renders a **filterable 2-column visual gallery** of every generated artifact and variant across the project, complete with **live cloud job progress banners**, **missing-format quick-create tiles** for formats you haven't created yet, and a persistent **`+ Create Artifact`** button launching **`ArtifactCreatorSheet`**.
  - **`ArtifactCreatorSheet`:** Unified creation sheet exposing format-specific controls for all 8 artifact types in one place — publication style, editorial voice, `Brief` vs `Comprehensive` length, any of the **20 Visual Themes**, Video production mode/aspect/narration/captions, Podcast format/style, Infographic orientation, Slides deck mode, and custom instructions.
- **`Sources` Tab (BYOS Files + Verified Web Citations):**
  - Lists every attached **BYOS user source** (`PDF`, `YouTube`, `Web`, `Photo`, `Note`) alongside verified **Web Research citations**, with one-tap **`+ Import Source`** and **`+ Enrich with Web Research`** actions.
- **Distraction-Free `WhitePaperReaderSheet`:**
  - Opening any White Paper artifact launches a dedicated full-screen editorial reader (`WhitePaperReaderSheet.swift`) with an inline **Style Variant Switcher** strip, **`+ New Style`** quick creation, section jump navigation, vector **PDF export**, and **Share Web Reader (`/r/:token`)** — keeping reading completely focused while the Workspace Hub handles project synthesis and multi-format production.

---

## 4. Bring Your Own Sources (BYOS) & Web Research Enrichment

Ground Meeker's entire creative studio suite in **your own documents, links, and media** — with zero forced web search unless you explicitly ask to enrich:

- **6 Supported Source Types:**
  - **Web Article URLs** (fetched server-side with strict SSRF IP/DNS/redirect guards and automatic article text extraction)
  - **YouTube Videos** (multimodal video/transcript extraction into structured key points and excerpts)
  - **PDF Documents** (binary magic-byte validated and parsed with Gemini multimodal understanding)
  - **Document Photos & Images** (scan whiteboards, slides, charts, printed briefs, or handwritten notes from Photos or Camera)
  - **Pasted Text & Markdown** (meeting notes, internal memos, product specs, or raw research excerpts)
- **Three Effortless Workflows & One-Tap "After Import" Auto-Launch:**
  - **From `Today +` Quick Add:** Import one or more sources (creating a **`USER SOURCES ONLY`** project with `originKind: "user_sources"`) and pick an **"After Import"** one-tap studio auto-launch — including **`White Paper`** (authored strictly from your private sources with zero web search), **`2.5D Story`** (`parallax_story`), **Google Slides**, **Google Sheet**, **4K Poster (Infographic)**, **Video Overview**, or **Audio** — to immediately synthesize your imported material without extra taps.
  - **From Project Workspace `[Sources]` or `[Brief]`:** Attach or remove custom sources at any time on an existing project (up to **10 sources per project**, with live source count badge, extracted summary preview, key points, and word counts). Attaching a user source to a Web Research project automatically transitions its origin badge to **`RESEARCH + SOURCES`** (`hybrid`).
  - **On-Demand `+ Enrich with Web Research`:** Tap **`+ Enrich with Web Research`** from either **`Brief`** or **`Sources`** (`POST /api/research/reports/:reportId/enrich-research`) to run grounded live Google Search against a private BYOS project, merge verified citations into the Knowledge Layer, and upgrade the project cleanly to **`RESEARCH + SOURCES`** (`hybrid`).
- **Instant Multi-Format Synthesis:** Every attached source (`userSources`) flows directly as high-priority grounding context into all **8 peer artifact studios** — **Multi-Variant White Papers**, **Interactive 2.5D Parallax Stories**, **1080p Video Overviews**, **4K Infographics (`3:4` & `16:9`)**, **Audiobooks, 2-Host Podcasts & Immersive Podcasts**, **Google Slides Studio v3**, **Themed Google Docs**, and **Google Sheets Studio**.

---

## 5. 20 Curated Visual Themes & Multi-Variant Galleries

Every visual studio in Meeker shares one cohesive catalog of **20 curated light & dark Visual Themes** (`GET /api/visual-themes`) organized across **5 aesthetic categories**, complete with **Multi-Variant Galleries** so you can re-render the same project in multiple styles and themes side-by-side without overwriting prior outputs:

| Category | Curated Visual Themes |
| :--- | :--- |
| **Executive** | *Executive Summary*, *Architectural White*, *Aurora Indigo*, *Carbon Mono* |
| **Editorial** | *Editorial Magazine*, *Swiss Modernism*, *Illustrated Editorial*, *Mathematical Zen* |
| **Data & Tech** | *Data Dashboard*, *Vintage Blueprint* (Dark), *Isometric 3D*, *Compiler's Canvas* (Dark) |
| **Illustrated** | *Risograph Print*, *Cypress Gouache*, *Cut-Paper Collage*, *Terracotta Linocut* |
| **Dark & Bold** | *Eclipse Dark* (Dark), *Cyber-Galactic* (Dark), *Noir Editorial* (Dark), *Vesper Plum & Gold* (Dark) |

- **Multi-Variant Styled White Papers (New in v2.8.0):** Author and keep up to **6 rolling styled White Paper editions (`WhitePaperVariant`)** per project across all **5 publication styles**, **`Brief` vs `Comprehensive`** lengths, **5 Editorial Voices**, and all **20 Visual Themes** — stored as individual GCS markdown blobs (`wp-md-<variantId>`) and switchable inline inside **`WhitePaperReaderSheet`** or from the **`Studio`** peer gallery.
- **Interactive 2.5D Parallax Story Studio:** Render and keep up to **6 differently themed 2.5D story variants** side-by-side per project across all 20 light & dark Visual Themes, cached locally for offline 120 Hz `WKWebView` playback via `MeekerCore.ParallaxStoryCache`.
- **Infographic Studio (`3:4` Portrait & `16:9` Landscape):** Keep up to **12 differently themed/oriented variants** per project in a horizontal filmstrip + swipeable zoomable fullscreen lightbox (Save to Photos, Share, Delete individual variant, automatic backup to **`Meeker Infographics`** in Google Drive).
- **Google Slides Studio v3:** Build native editable 5–30 slide decks in any of the 20 themes (with automatic **WCAG AA contrast adaptation**, **dark-mode SVG chart rendering**, and **native transparent-cutout Nano Banana 3 RGBA visuals** floating borderlessly over light or dark canvases — never full-slide rasterization), keeping up to **12 themed deck variants** side-by-side per project.
- **Themed Google Docs Export:** Export any White Paper into a native editable Google Doc styled in any of the 20 Visual Themes (themed masthead banner, typography pairing, KPI strip, callouts, and table headers) + sibling **`Visual Assets`** Drive folder, retaining up to **12 themed Doc variants** side-by-side.
- **Video Studio:** Render `Explainer`, `2.5D Parallax`, or `Cinematic (Veo)` 1080p MP4 videos in any of the 20 light or dark Visual Themes, keeping up to **6 video variants** side-by-side in a horizontal variant filmstrip.

---

## 6. Interactive 2.5D Parallax Story Studio (v2.7.0)

Transform any **Research Project**, **White Paper**, or **BYOS imported source bundle** into a tactile, multi-chapter, scroll- and tilt-driven **2.5D visual story** (`cloud/src/services/parallax-studio.ts`, `ios/Meeker/Views/ParallaxStoryViews.swift`):

- **Vertex AI Nano Banana 3 Native 4-Channel RGBA Depth Planes:**
  - Every story chapter (3–5 chapters, default 4) composes three synchronized depth planes using Vertex AI **`gemini-nano-banana-3`**: an opaque atmospheric base plate (`z-scene`, `Background.OPAQUE`), plus reference-conditioned midground (`z-mid`) and near-lens (`z-near`) foreground planes generated with genuine 4-channel **`Background.TRANSPARENT`** RGBA alpha.
  - Each transparent plane passes through Meeker's **pure-FFmpeg alpha-haze cleaner** (`cleanRgbaPngBuffer`), stripping faint alpha fringes (`alpha < 22`), remapping anti-aliased edge silhouettes cleanly, and validating transparency/solidity thresholds with zero external image-library dependencies.
- **Monumental Z-Sandwiched Cover Title:**
  - The opening chapter tucks a monumental editorial display headline **between** depth planes — sitting in front of the atmospheric `z-scene` plate while crisp `z-mid` and `z-near` silhouettes glide in front of the typography as you scroll or tilt your device.
- **Multi-Theme Variant Gallery & Offline Caching (`MeekerCore.ParallaxStoryCache`):**
  - Render and compare up to **6 differently themed 2.5D story variants** side-by-side across all **20 Visual Themes** directly in the **`Studio`** tab of the Project Workspace.
  - Downloaded story bundles (`index.html` + `layers/*`) persist locally inside **`MeekerCore.ParallaxStoryCache`** (`150 MB` bounded-LRU disk cache) so re-opening any story launches instantaneously offline inside `WKWebView` with zero network latency or CORS friction.
- **Native iOS Full-Screen `WKWebView` + 60 Hz CoreMotion Gyroscope Tilt:**
  - Streams live **60 Hz CoreMotion (`CMMotionManager`)** pitch and roll directly into the multi-plane parallax stage so tilting your iPhone or iPad shifts the foreground, midground, and background planes smoothly.
  - Includes one-tap **Recenter Tilt** (calibrates your current holding angle as center), a **`Depth: 3-Plane` vs `Flat 2D`** comparison toggle, guided **`Auto-Play Tour`** playback, chapter navigation rail, and automatic **`prefers-reduced-motion`** accessibility support.
- **Public Revocable Web Sharing (`/r/:token/story`):**
  - Linked straight from the zero-JS `/r/:token` Shareable Web Reader (opt-in via `includeParallaxStory`), opening a standalone public 2.5D story experience secured by **per-request 128-bit cryptographic CSP nonces (`script-src 'nonce-...'`)**, strict layer asset allowlisting (`/r/:token/story/layer/:assetId`), **zero external CDNs**, and `prefers-reduced-motion` support.
- **Voice & BYOS Launch:**
  - Trigger hands-free via Live Companion Tool #23 (**`create_parallax_story`**) or pick one-tap **`2.5D Story`** in BYOS **"After Import"** auto-launch right after importing PDFs, URLs, YouTube links, photos, or notes.

---

## 7. Video Studio (`Explainer`, `2.5D Parallax` & `Cinematic Veo 3.1`)

Turn any White Paper, Research Brief, BYOS source bundle, or brand-new topic into a broadcast-grade **1080p 30fps MP4 Video Overview** directly on iOS or via Live Voice:

- **3 Production Modes:**
  - **`Explainer` Mode (Fast NotebookLM-Style Storyboard):** 6-scene editorial storyboard built on **locked-margin editorial plates** (`rsvg-convert`) where typography, headers, KPI tiles, and safe margins remain 100% crisp and rock-steady while **artwork-only Ken Burns motion** glides smoothly inside transparent rounded cutout windows (`Nano Banana 3`), paired with exact vector SVG data charts (`chart-svg.ts`).
  - **`2.5D Parallax` Mode (`mode: "parallax"`):** Renders a full-bleed **Z-sandwiched cinema title cover** (where `z-mid` and `z-near` silhouettes float in front of the locked cover typography) and upgrades visual narrative slides from flat 2D Ken Burns to **3 independent Vertex AI Nano Banana 3 depth planes (`z-scene` `1.0×`, `z-mid` `2.2×`, `z-near` `3.8×` drift)** composited smoothly via FFmpeg strictly inside Meeker's locked editorial margins — retaining 2-Host/Narrator TTS, native `mov_text` + WebVTT captions, chapter scrubbing, `-15 LUFS` mastering, Drive backup, and in-place Refine.
  - **`Cinematic` Mode (Gemini Omni 1.2 / Vertex AI Veo 3.1 Hybrid):** 5-segment documentary/keynote production interleaving **3 living-motion clips** (primary `gemini-omni-1.2-flash` via Interactions API when `GEMINI_API_KEY` is configured, falling back to Vertex AI `veo-3.1-fast-generate-001`, animated from Nano Banana 3 keyframes with seamless boomerang timing — zero freeze frames — and translucent lower-thirds) with **2 razor-sharp themed Scorecard & Frontier SVG data plates**. If video quota or region availability pauses a clip, that segment automatically falls back to smooth full-frame Ken Burns animation so your render never fails.
- **Flexible Formats & Voices:**
  - **Aspect Ratios:** **`16:9` Landscape** (`1920×1080` widescreen) or **`9:16` Portrait** (`1080×1920` mobile/vertical).
  - **Narration Formats:** **`2-Host` Dialogue** (`Host` + contrasting Gemini 3.8 Flash TTS `Cohost`) or Single **`Narrator`**.
  - **20 Visual Themes:** Full light & dark palette, typography, and art-direction fidelity matching the rest of your research artifacts.
- **Clean Video + Toggleable Closed Captions & Optional Burn-In:**
  - Produces a clean, unobstructed video frame by default with an embedded native **toggleable `mov_text` closed-caption track** (clause-aware splitting) plus a WebVTT sidecar for web playback.
  - Optional **Burn-in Captions** toggle (`burnCaptions`) renders frosted-glass caption pills directly into the video frames for social/silent-autoplay viewing.
- **Broadcast Audio Mastering:** Voiceover normalized to **`-15 LUFS`** (`loudnorm=I=-15:TP=-1.5:LRA=11`) mixed with a subtle ambient pad using `amix normalize=0` + peak limiter (`alimiter=limit=0.92`, AAC 192 kbps stereo).
- **Native iOS Playback, Chapter Scrubbing & In-Place Refine:**
  - **Clickable Chapter Scrubbing:** Native iOS `AVPlayer` with interactive per-scene **`VideoChapter`** jump pills (`index`, `title`, `kicker`, `startSeconds`, `endSeconds`) so you can jump straight to any section.
  - **In-Place Video Refine:** Iterate on an existing video (*"Make it tighter for executives, switch to 9:16 Portrait, or switch to 2.5D Parallax / Cinematic Veo 3.1 in Eclipse Dark"*) from the **`Studio`** tab or via Live Companion (`refine_video_overview`).
  - **Save, Share, Backup & Web Embed:** Offline caching, **Save to Photos**, native iOS **Share Sheet**, automatic backup to **`Meeker Videos`** in Google Drive, and embedded HTML5 `<video>` + WebVTT captions inside the `/r/:token` Shareable Web Reader.

---

## 8. Publication White Paper Studio & Multi-Variant Editions (`WhitePaperReaderSheet`)

<p align="center">
  <img src="screenshots/project-artifacts-grid.png" alt="Project Artifacts Studio" width="240" />
  &nbsp;&nbsp;
  <img src="screenshots/project-studio.png" alt="Project Studio Creator" width="240" />
</p>

Start with fast grounded search (`Brief`, `Deep Dive`, or `Compare` modes) — or attach strictly private BYOS sources — then author one or multiple styled executive White Paper editions on demand as first-class peer artifacts in **`Studio`**:

- **Multi-Variant Styled White Papers (New in v2.8.0):**
  - Generate up to **6 rolling White Paper editions (`WhitePaperVariant`)** on the same project via **`POST /api/research/reports/:reportId/whitepaper-variant`** — mixing any combination of **5 Publication Styles** (`Editorial`, `Consulting`, `Academic`, `Technical`, `Minimalist` / *Swiss Minimalist*), **`Brief` (`1,200–1,800` words) vs `Comprehensive` (`3,000–4,500` words)** length presets, **5 Editorial Voices**, all **20 Visual Themes**, and custom authoring instructions.
  - **Web Research OR Strictly Private BYOS (Zero Web Search):** On **`USER SOURCES ONLY`** projects, variant generation runs under a strict privacy & grounding contract that cites only your attached user sources and never invokes external web search — letting you draft confidential memos, executive briefs, and white papers solely from your PDFs, photos, and notes.
  - **GCS Markdown Blob Storage & Smart Reuse:** Each variant's Markdown body persists as an individual blob (`wp-md-<variantId>` in GCS or chunked Firestore) and loads on demand via **`GET /api/research/reports/:reportId/whitepaper-variant/:variantId`**. Requesting a style/theme/voice/length combination that already exists reuses the cached edition instantaneously (`200 OK`) unless `forceRegenerate` or custom instructions are provided.
  - **Dedicated Distraction-Free `WhitePaperReaderSheet`:** Features an inline **Style Variant Switcher** strip across all generated editions, a **`+ New Style`** shortcut opening `ArtifactCreatorSheet`, section jump navigation, live citation coverage & quality score badges, one-tap vector **PDF export**, and **Share Web Reader (`/r/:token`)**.
- **Multi-Stage Cloud Research Pipeline:**
  1. **Editorial Architect & Sub-Question Research Brief:** Plans central thesis, a **Sub-question Research Brief** (**3–7 concrete sub-questions** plus **expected source disagreements** to investigate from both sides), a **thesis-per-section outline**, quantitative data targets, and search strategy anchored to the current date (and incorporating any attached BYOS `userSources`).
  2. **6 Parallel Grounded Research Tracks + Single-Pass Source Authority Grading:** Runs concurrent Google-Search-grounded passes targeting the sub-questions and counter-evidence, resolves Vertex redirect URLs to canonical authoritative sources, and (when `GEMINI_API_KEY` is configured) scores up to 32 citations in a single `gemini-decision-2` call for **authority (0–3)**, **relevance (0–3)**, and **stale/clickbait fluff**, automatically filtering low-signal SEO pages before synthesis.
  3. **Lead Author (`gemini-4-neon`) + Carbon 3-Persona QA (`gemini-4-carbon`) + 5 Named Editorial Voices:** Writes a structured, thoroughly cited multi-thousand-word white paper in your chosen **Editorial Voice** (configurable in Settings and per White Paper variant):
     - **`Executive Briefer`** — Answer-first boardroom synthesis with crisp trade-offs and quantitative rigor.
     - **`Plain-Spoken Operator`** — Direct, pragmatic prose with short sentences, concrete mechanics, and numbers before adjectives.
     - **`Skeptical Analyst`** — Evidence-first scrutiny carrying caveats inline, surfacing methodology limits, vendor bias, and counter-evidence.
     - **`Academic Survey`** — Methodical literature synthesis in formal register with explicit uncertainty bounds and balanced attribution.
     - **`Explanatory Narrator`** — Vivid, structured teaching prose building intuition before formalism for smart non-specialists.
  4. **Deterministic Mechanical Acceptance & 3-Persona Coherence Review:**
     - **Mechanical Contract & Citation Coverage Gate (`checkWhitePaperContract`):** Deterministically audits every body paragraph for inline `[N]` citation coverage, flags out-of-range `[N]` references, catches placeholders (`TODO`/`TBD`/`TKTK`/`FIXME`), verifies non-empty sections, and ensures all figure placement anchors (`{{FIGURE:fig-1}}`..`{{FIGURE:fig-4}}`) are intact.
     - **Full-Context Coherence & 3-Persona Review Pass:** Evaluates the complete paper through three editorial lenses — **Domain Expert** (technical accuracy & temporal consistency), **Skeptical Reader** (claim qualification & inline citation repair), and **Senior Editor** (voice fidelity, deduplication & narrative flow) — surfacing live **citation coverage %** and **0–100 quality score** badges directly in `WhitePaperReaderSheet`.
  5. **Visual Art Director + Hybrid Visual Studio (5 Cohesive Assets):**
     - **Cover Artwork:** Bespoke 16:9 widescreen hero art generated by **Nano Banana 3** (`gemini-nano-banana-3`, pure text-free editorial composition).
     - **Quantitative Charts:** 100% mathematically accurate deterministic **Vector SVG Charts** (`bar`, `horizontalBar`, `line`, `donut`) rendered from verified paper data with clean typography and source attribution (`chart-svg.ts`).
     - **Architecture & Process Diagrams:** Reasoning-driven diagrams generated by **Nano Banana 3** (`gemini-nano-banana-3`).
     - **Infographics & Editorial Photography:** Generated by **Nano Banana 3** (`gemini-nano-banana-3`) with automatic fallback to **Nano Banana 2.1** (`gemini-nano-banana-2.1`).
  6. **Background Audio Summary Pre-Warming:** Automatically synthesizes an instant executive summary briefing so tapping **Listen** starts immediately with zero lag and zero prompt leak.
- **5 Publication Design Styles** (with visual style thumbnails in Settings & `ArtifactCreatorSheet`):
  - **Editorial Executive (`editorial`):** Warm charcoal headers, burnished amber (`#B45309`), editorial serif headlines, magazine hero aesthetic.
  - **Strategy Consulting (`consulting`):** Deep navy (`#0F2942`), electric cobalt accents, structured KPI grids, partner-deck sharpness.
  - **Academic Paper (`academic`):** Classic serif typography, centered scholarly layout, archival rules, Oxford blue (`#1E3A5F`).
  - **Technical Spec (`technical`):** Systems blueprint dark headers, monospace metadata, cobalt (`#1D4ED8`) & cyan engineering clarity.
  - **Swiss Minimalist (`minimalist`):** High-contrast gallery monochrome (`#111111`), generous negative space, crisp typographic grid.
- **Interactive Visual Lightbox & On-Demand Regeneration:** Tap any figure or cover art to inspect full-screen, zoom, or **regenerate that individual figure** with custom art direction without re-running the whole paper.
- **Multi-Format Exports:**
  - **Vector PDF + Quick Look Preview:** Exact print-color styled multi-page PDF via WebKit print renderer, shareable/printable from native iOS Quick Look right inside `WhitePaperReaderSheet`.
  - **Portable Markdown + Assets `.zip` Bundle:** Self-contained archive containing `report.md`, standalone `report.html`, and full-res `assets/` folder.
  - **Research Library Compendium:** Compile multiple research reports into a single deduplicated Markdown compendium.

---

## 9. Executive Google Slides Studio v3 (20 Themes + Native Alpha Cutouts + Narrative Engine v3 + Vision QA)

Turn any completed **White Paper**, **Research Brief**, **BYOS source bundle**, or raw voice prompt into a boardroom-grade, **100% native editable Google Slides** presentation saved straight to your Google Drive in one tap (or via Live Companion), retaining native Google Slides API layouts + 2400px SVG vector charts + selective Nano Banana 3 native RGBA transparent cutouts & Pro diagrams (**never** full-slide rasterization):

- **Works Immediately with Narrow `drive.file` Scope:** Uses Google Slides API v1 (`slides.googleapis.com`) authorized under your existing `drive.file` OAuth scope — zero extra re-login or broad Drive permissions required.
- **Native Transparent-Cutout Visuals (Vertex Nano Banana 3 RGBA — v2.7.0):**
  - Split-feature and focal illustration slides automatically generate isolated objects and sculptural visual metaphors with Vertex AI **`gemini-nano-banana-3`** using **`Background.TRANSPARENT`**.
  - Pure-FFmpeg alpha-haze cleaning strips faint border fringes (`alpha < 24`), validates crisp silhouette transparency, and preserves genuine **4-channel RGBA PNG alpha** all the way through ephemeral media ingestion into the Google Slides API — floating seamlessly over any of the **20 light or dark slide themes** with zero boxy rectangular frames, while keeping 100% native editable Google Slides text, tables, and vector SVG charts.
- **20 Light & Dark Visual Themes + WCAG AA Contrast + Multi-Variant Decks:**
  - Automatically adapts text ink, card borders, badges, and pills via **WCAG AA contrast checks** (`contrastRatio` / `contrastingInkForRgb`) across both light and dark themes.
  - Renders native **dark-mode SVG vector charts** matched directly to each dark theme's canvas hex, and keeps up to **12 themed deck variants** side-by-side per report.
- **Presentation Narrative Engine v3 (`narrative-engine.ts` + `slides-studio.ts`):**
  - **13 Canonical Narrative Arcs:** Automatic LLM arc selection + deterministic beat allocation across **`Learning Journey`**, **`Data Storytelling`**, **`Problem–Solution`**, **`What Is → What Could Be`**, **`The Reveal`**, **`Case Study`**, **`PARL`**, **`Roadmap / Future-State`**, **`Conflict–Struggle–Resolution`**, **`Converging Ideas`**, **`Three-Act`**, **`Hero's Journey`**, and **`Hero's Journey for Change`**.
  - **7 Structured Audience Personas × 3 Goals (`Inform`, `Persuade`, `Inspire`):** Tailors vocabulary, assumed concepts, intensity curves, and copy discipline across **`Executives`**, **`Investors`**, **`Government & Policy`**, **`Customers & General Public`**, **`Colleagues & Cross-Functional Teams`**, **`Students & Educators`**, and **`Technical Experts & Architects`**.
  - **Waterfill Markdown Section Budgeting & Numeric Grounding Gate:** Proportionally budgets every source section (`waterfillMarkdownSections`) so late sections are never clipped, and validates projected slide metrics/charts against extracted source statistics (`_paper_numbers` / `findUngroundedSlideNumbers`) to prevent ungrounded numbers.
  - **Deterministic Layout-Variety & KPI Promotion Normalizer:** Prevents consecutive layout repeats, enforces bullet/density caps, promotes key metrics cleanly, and keeps internal production notes out of audience-visible slide text (`detectAudienceCopyLeaks`).
  - **6-Dimension Editorial Review → Surgical `slideIndex`-Patch Revision:** Audits the draft storyboard across **`briefFit`**, **`story`**, **`substance`**, **`economy`**, **`visualPlan`**, and **`delivery`**, applying targeted `slideIndex`-scoped patches rather than rewriting the whole deck.
  - **5 One-Tap Narrative Critique Presets (`POST /api/research/reports/:id/google-slides/critique`):** Run instant structured critiques on any deck — **`Stress-Test Objections`**, **`Throughline Check`**, **`Belief-Shift Map`**, **`Sharper Cold Open`**, and **`Speaking Timing`** — complete with one-tap **Apply to Slides** refinement.
- **4 Deck Modes:** Pick the pacing preset inline on the Slides card (or ask Live Companion): **`Strategy Deck`**, **`Executive Brief`**, **`Keynote Visual`**, or **`Technical Deep-Dive`**.
- **15 Distinct Pixel-Exact Widescreen 16:9 Layouts (`720 × 405 pt`):**
  1. `cover` — Edge-to-edge full-bleed `3:4` Nano Banana 3 right hero panel, sleek vertical accent seam, bold display headline, and metadata bar.
  2. `executive_summary` — Elevated thesis card with inset accent ribbon + 3–4 elevated KPI cards with oversized colored figures.
  3. `big_stat_spotlight` — Monumental `68pt` single hero metric card paired with sharp "Why It Matters" insights and bottom takeaway bar.
  4. `two_column_contrast` — Side-by-side "Before vs. After" / "Legacy vs. Target" elevated cards separated by a crisp circular `VS` badge.
  5. `quote_insight` — Dramatic dark breathing-room pull-quote slide with oversized editorial quotation mark and attribution.
  6. `two_by_two_matrix` — Strategic 2×2 framework with labeled X/Y axes and highlighted "Winning Zone" quadrant.
  7. `process_chevron_flow` — 4–5 stage horizontal architecture/value-chain flow using native Google Slides `CHEVRON` headers and metric pills.
  8. `section_divider` — High-contrast dark chapter break with `56pt` monospaced numeral and full-bleed right ambient artwork.
  9. `split_visual_right` — Hanging-indent projection bullets (`12–13pt`) paired with a native transparent-cutout Nano Banana 3 RGBA visual or canvas-matched chart.
  10. `split_visual_left` — Mirrored visual rhythm with a floating RGBA cutout visual or chart on the left and structured insights on the right.
  11. `full_visual_showcase` — Center-stage 16:9 Nano Banana 3 architecture diagram or flagship waterfall/trend chart + dark takeaway footer strip.
  12. `three_pillars` — Three borderless elevated cards with subtle faux-elevation shadows, inset rounded accent pills, `01/02/03` badges, and impact tags.
  13. `comparison_table` — Economist/FT-grade borderless native table (transparent outer & vertical borders, crisp horizontal row hairlines, auto right-aligned numeric columns, and highlighted recommended column).
  14. `recommendations_roadmap` — Horizontal timeline rail + 3–4 phased milestone cards with horizons, hanging-indent action items, and impact pills.
  15. `closing_takeaways` — Dark high-contrast finale pairing 3 numbered takeaways with a **Verified Sources** panel featuring **real clickable URL hyperlinks**.
- **Cohesive Visual Art Bible, Native RGBA Cutouts & On-Demand 2400px SVG Charts:** Every Nano Banana 3 / Pro visual shares the deck's unified Visual Art Bible — split/focal illustrations float natively with genuine RGBA PNG transparency (`Background.TRANSPARENT`, `alpha < 24` fringe-cleaned) while full-bleed covers/dividers match the exact slide theme canvas hex (light or dark); any slide (even from a quick Research Brief) can render crisp on-demand **2400px PNG vector charts** (`bar`, `horizontalBar`, `line`, `donut`, and **cost/value `waterfall` bridges**) via 256-bit short-lived ephemeral tokens auto-purged upon completion.
- **2-Pass Automated Multimodal Vision QA Loop (`gemini-decision-2`):** After rendering slides & visuals, Meeker fetches live PNG thumbnails via `presentations.pages.getThumbnail` and inspects every slide in parallel with calibrated **Gemini Decisions API (`gemini-decision-2`)** probability gates (`has_text_overflow`, `has_element_collision`, `has_visual_crop_issue`, `has_contrast_issue`, `recommended_fix`, `polish_score` — falling back to Vertex Vision when unset), applying surgical `batchUpdate` typography polish automatically.
- **Auto-Filing & In-Place Refine:** Auto-files into **`Meeker Presentations`**, supports in-place refinement preserving the exact Google Slides URL, and supports multi-variant re-rendering across all 20 Visual Themes.

---

## 10. Audio Studio, Infographic Studio, Google Sheets & Themed Google Docs

### Immersive Podcast

Open a project and choose **Studio → Create → Audio → Immersive**. Meeker suggests two combinations of style, music and pace from the project’s titles, excerpts, attachments and key figures. Suggestions run on the device using English keywords and source metadata. You can change any setting after choosing one.

- Choose a style, speaking pace and language. **Match source** follows the main language of the material. You can also choose English, Spanish, French, German, Italian, Portuguese, Japanese, Hindi or Mandarin.
- Assign distinct voices to the host and co-host. Add a guest for a three-person discussion. Set a personality and accent for each speaker. These guide the model’s delivery, so the result can vary.
- Choose Ambient, Cinematic, Pulse or Off for music. The score gets quieter while people speak. Sound effects add atmosphere, opening and closing cues, and transitions between topics. You can turn them off independently.
- Add optional directions, then tap **Play 30-second preview**. Pause, restart or replay the sample without another request. Editing the settings clears the sample. Previews require a connection and leave the project’s current recording intact.
- Tap **Create full podcast** to save the episode. A project keeps one recording. If you already have one, save a copy before confirming replacement. The finished episode supports offline playback, export and the project’s optional shared audio player.

### Full-Paper M4A Audiobook & 2-Host Podcast Studio
- **Audiobook or 2-Host Podcast Format Switch:** Switch seamlessly between single-voice **Audiobook** narration and a **2-Host Podcast** (`Host` + a contrasting Gemini TTS `Cohost`) across **6 podcast styles** — **`Conversational`**, **`Educational`**, **`Interview`**, **`Storytelling`**, **`Debate`**, and **`Newscast`**.
- **Strict TTS Scrubbing:** Splits Title, Subtitle, Executive Abstract, Key Figures, and every `##` section (or generates multi-turn Host/Cohost dialogue), strictly scrubbing Markdown syntax, raw URLs, `[N]` citations, LaTeX math, figure paths, and stage directions so every second sounds like natural spoken audio with zero prompt leak.
- **Parallel Gemini TTS + Seamless Stitching:** Synthesizes chunks or dialogue turns in parallel via `gemini-3.8-flash-tts`, parses RIFF/WAV subchunks cleanly, inserts natural turn/chapter pauses, and encodes fast-start **64 kbps mono AAC M4A** via `ffmpeg`.
- **Zero-Heap GCS Streaming or Chunked Firestore Storage:** Streams directly from Google Cloud Storage (`RESEARCH_STORAGE_BUCKET`) with HTTP `206 Partial Content` byte ranges (zero Node.js heap buffering), or falls back seamlessly to independent 350 KB Firestore chunk documents.
- **In-App Player & Offline Device Download:** Play/pause, skip ±15s, cycle playback speed (`1×`, `1.25×`, `1.5×`, `2×`), and export the `.m4a` file directly to Apple Files, AirDrop, or podcasts/audio players.

### Infographic Studio — Portrait `3:4`, Landscape `16:9` & 20-Theme Gallery
- **First-Class Visual Artifact:** Generate publication-grade infographics right alongside White Papers, Video Overviews, Google Slides, Google Sheets, Google Docs, and Audio/Podcasts.
- **Portrait (`3:4`) & Landscape (`16:9`) Across 20 Visual Themes:** Create mobile/poster-ready **Portrait (`3:4`)** or widescreen executive **Landscape (`16:9`)** infographics from any **White Paper**, **Research Brief**, **BYOS sources**, **Today `+` Quick Add**, **Voice Capture**, or **Live Companion** (`create_infographic` & `refine_infographic` with `visual_theme`).
- **Grounded Planning + Nano Banana 3 4K Rendering:** Plans structured sections, verified metrics, and source attribution grounded in live research on **Gemini 4 Neon** (with dark-canvas contrast guards for dark themes) before rendering in native 4K resolution with **Nano Banana 3** (`gemini-nano-banana-3`, fallback `gemini-nano-banana-2.1`).
- **Multi-Variant Filmstrip & Swipeable Fullscreen Lightbox:** Keep up to **12 differently styled variants** per report, swipe between them in a zoomable fullscreen lightbox, **Save to Photos**, **Share**, delete individual variants, enable optional automatic backup into **`Meeker Infographics`** in Google Drive, and refine copy, theme, or orientation in place.

### Executive Google Sheets Studio (Data Research → Multi-Tab Formulas)
- **Standalone Data Research or One-Tap Report Export:** Ask Live Voice (*"Find me the top 2026 electric SUVs with range and pricing and make a Google Sheet of it"*), toggle **Build Google Sheet from Data** inside Today's Quick Add → Research sheet, or tap **Create Google Sheet** inside any White Paper / Research Brief / BYOS report.
- **Multi-Tab Workbook Architect + Live Formulas:** Uses `gemini-4-neon` + Google Search grounding + `gemini-decision-2` source authority grading to design `Summary & KPIs`, structured data tabs (with currency, percentage, date, and numeric formatting, frozen header rows, zebra banding, and formula-injection sanitization), live `=SUM`/`=AVERAGE`/`=COUNTA` summary rows, and clickable `=HYPERLINK(...)` citations in `Verified Sources` — filed cleanly inside `Meeker Sheets` in Google Drive (using Google Sheets API v4 with automatic Google Drive v3 HTML→Sheet native import fallback when `sheets.googleapis.com` is not yet enabled). Supports in-place refinement on the exact same Drive URL.

### Themed Google Docs Export + Multi-Variant History
- Converts any White Paper + rasterized 1600px PNG charts + optimized Nano Banana images into a native editable **Google Doc** styled in any of the **20 Visual Themes** (custom masthead banner, font family pairing, KPI strip, callouts, and table headers) inside `Meeker White Papers`, plus uploads all full-resolution source images and SVGs into a sibling **`<Title> — Visual Assets`** folder in Google Drive — retaining up to **12 themed Doc variants** side-by-side per report.

---

## 11. Two-Way Apple Reminders & Calendar Engine

- **Schedule** combines confirmed Meeker events with Apple Calendar entries for the selected local date. Use the week strip, previous and next buttons, or the date picker to change days. The timeline shows overlapping events. The iPad layout places reminders and open times beside the agenda. Apple-only events have read-only details. Calendar export includes Meeker events only.
- **All events** searches all scheduled Meeker items and Apple events from 30 days before through 60 days after the selected day. Pick another date to shift the window.
- **Capture** answers single-day questions such as “Tell me about my day tomorrow” and “What about Friday?” from typed or dictated English. The lookup runs on the device after transcription. A morning brief containing device calendar or reminder details uses on-device speech.
- **Today → Reminders** opens the Today smart list by default. It includes open reminders due today or overdue across lists. Future and undated reminders remain available in All open. Use the sidebar on iPad or the list menu on iPhone to switch lists.
- **Settings → Apple apps → Default list** lets you choose Today again after selecting a physical list. Today uses your default Apple list for storage. Setting a reminder’s date determines which day it appears on.
- **Full Native CRUD:** Create, complete, snooze (`+1d`, `+3d`, next week), reschedule, change priority, move between lists, or delete native Apple Reminders right inside Meeker — plus choose any Apple Reminders list directly inside **Quick Add**.
- **Configurable Settings:** Choose your **Default Reminders List**, toggle **Show Apple Reminders in Today**, grant permissions inline, or create a dedicated `"Meeker"` list in Apple Reminders with one tap.
- **Smart Fuzzy List Matching & Decisions API Auto-Routing:** Normalizes curly vs straight apostrophes (`Farmer’s Market` vs `Farmer's Market`) and strips spoken suffixes (`"grocery list"`, `"reminders"`) so voice requests always land in your real list without creating duplicates — plus optional `gemini-decision-2` auto-routing suggests the best on-device list when capturing tasks.
- **Live Two-Way Sync Without Cache Fights:** Apple EventKit stays the authoritative source of truth for Apple Reminders while Firestore stays the authoritative source of truth for Meeker tasks. `EKEventStoreChanged` refreshes changes made on Mac, Watch, or iOS Reminders in real time and automatically checks off linked Meeker tasks.
- **Local Conflict Detection & Focus Gaps:** Reads all iOS calendars (iCloud, Work, Google, Exchange) to flag overlapping events and compute open focus blocks across your Agenda timeline.

---

## 12. Daily Command Center (`Today` Tab), 1-Tap Artifact Return, Focus Timer & Memory (`Memory` Tab)

<p align="center">
  <img src="screenshots/today.png" alt="Today Hub" width="215" />
  &nbsp;
  <img src="screenshots/projects.png" alt="Projects Library" width="215" />
  &nbsp;
  <img src="screenshots/memory.png" alt="Memory Hub" width="215" />
</p>
<p align="center">
  <img src="screenshots/project-tutoring-mastery.png" alt="Course Mastery Hub and Tutoring Artifacts" width="230" />
</p>

- **Collapsible "Jump Back Into Artifacts" Shelf (`RecentArtifactsShelfView` — New in v2.8.0):** A visual, horizontally scrollable shelf right on `Today` (remembering your collapse state via `@AppStorage`) for **1-tap return** straight into any recent White Paper, Video, 2.5D Story, Audiobook/Podcast, 4K Poster, Google Slides deck, Google Doc, or Google Sheet across all projects.
- **Redesigned Whole-Card Tappable Research Cards (`ActionItemCard` — New in v2.8.0):** Research cards are now **whole-card tappable** directly into the 3-tab Project Workspace (eliminating the tiny hidden `"Full Report"` pill) and include a crisp per-card **1-Tap Deliverable Quick-Launch Strip** (up to 6 deliverables with instant launch + overflow to `Studio`) paired with a **`+ Create`** button opening `ArtifactCreatorSheet`.
- **Executive Daily Briefing Hero Card:** Timezone-aware morning/afternoon/evening synthesis of upcoming events, overdue rescues, and top priorities with inline refresh.
- **Natural-Language Quick Add + BYOS Import:** Type or speak shortcuts like `Prep Q3 slides tomorrow 2pm 45m #work !high every weekday` — parsed offline in milliseconds — or launch Research, **2.5D Parallax Stories**, Sheets, Infographics, Video Overviews, and **Bring Your Own Sources (BYOS)** directly from `+`.
- **Interactive Agenda Timeline:** Day-grouped schedule with free focus-gap detection, `.ics` RFC 5545 calendar invite export, and 1-tap Task ↔ Calendar Event conversion.
- **Overdue Rescue & Smart Sorting:** Filter by `#tags`, sort by `Smart` (urgency + due date), `Due Date`, or `Newest`, pin priority cards, and bulk-archive completed tasks.
- **Built-In Focus Sprint Timer:** Pomodoro countdown timer with pause/resume, `+5m` extend, and automatic task completion prompt.
- **Second Brain Memory Hub:**
  - Ask natural-language questions against your entire history (`Vertex AI Memory Bank` + Firestore fallback).
  - Automatic topic extraction and 7-day capture cadence analytics.
  - Inline session rename (`PATCH /api/sessions/:id`), guarded deletion confirmation, **Weekly Executive Digest PDF**, and **Full Second Brain Markdown Archive**.
- **Adaptive Landscape & Foldable ("Duo") Split-Screen UI:** Automatically adapts Capture, Today, Project Workspace & White Paper Reader, Memory, and Live Voice/Camera sheets into balanced dual-pane workspaces on wide/landscape iPhone Duo and iPad screens (`DuoAdaptiveLayout.swift`).

---

## 13. Interactive Widgets, Dynamic Island & Siri Shortcuts

- **Meeker Action Hub (`systemSmall`, `systemMedium`, `systemLarge`):** Check off tasks, snooze `+1d`, pin priorities, approve pending AI actions, cycle `Review / Today / All` filters, and switch `Manual / Consent / Auto` autonomy right on your Home Screen.
- **Quick Brain Dump (`systemSmall`, `systemMedium`):** Instant launch into Voice Capture, Ask Memory, Pending Review counter, and Autonomy toggle.
- **Lock Screen Widgets (`accessoryCircular`, `accessoryRectangular`, `accessoryInline`):** Daily completion progress ring, next event / overdue alert, and quick capture launch.
- **Control Center & Action Button (`ControlWidget`):** Bind instant Meeker Voice Capture to iOS 18 Control Center, Lock Screen bottom corners, or the iPhone Action Button.
- **Dynamic Island & Lock Screen Live Activity (`ActivityKit`):** Live recording clock, 5-bar reactive audio visualizer, rolling transcript preview, extracted action badge, and 1-tap Stop.
- **4 Built-In Siri & Shortcuts Intents (`AppShortcutsProvider`):**
  - *"Hey Siri, capture a thought in Meeker"*
  - *"Hey Siri, ask Meeker memory"*
  - *"Hey Siri, what's my Meeker briefing"*
  - *"Hey Siri, add a task in Meeker"*

---

## 14. Custom Brand Kit, Shareable Web Reader & Live Meeting Mode

### Custom Brand Kit & Deck Templates (`Settings → Brand Kit`)
- **Cross-Device Synced Identity:** Configure your **Brand Name**, **Primary**, **Accent**, and **Canvas Background** hex colors (with curated presets like *Executive Navy*, *Warm Editorial*, *Midnight Tech*, *Forest Sage*, and native iOS `ColorPicker`), **Typography Pairing** (`Editorial Serif`, `Consulting Sans`, `Technical Mono`, `Minimal Swiss`), **Default Deck Mode**, and an optional **Brand Logo** (`PhotosPicker`, auto-downscaled ≤ 256px PNG with strict server-side PNG/JPEG magic-byte validation).
- **Live Mini Slide Preview:** Instant live preview card in Settings showing how your colors, typography, colophon, and logo compose onto a 16:9 slide.
- **Unified Rendering Everywhere:** Automatically styles **Google Slides Studio v3** (theme palette, font pairing, colophon, and cover logo), **Infographic Studio** (`3:4` & `16:9`), **Video Studio**, **White Paper HTML / PDF** exports, and **SVG Vector Charts**.

### Shareable Interactive Web Reader (`/r/:token`) & Public 2.5D Story (`/r/:token/story`)
- **Opt-In Private-by-Default Sharing:** Reports remain 100% owner-private until you tap **Create Shareable Link** inside the Project Workspace or `WhitePaperReaderSheet`. Generates a 256-bit cryptographically random revocable token (`1–90` day expiry; instant 1-tap **Revoke** invalidates both `/r/:token` and `/r/:token/story` immediately).
- **Zero-JavaScript Web Reader (`script-src 'none'`):** `/r/:token` serves a responsive dark/light editorial article locked behind a strict zero-JS CSP, HSTS, `X-Frame-Options: DENY`, and `Referrer-Policy: no-referrer`, with zero user UIDs or internal IDs exposed in HTML or URLs.
- **Rich Reading, Listening, Watching & Interactive 2.5D Exploration:** Collapsible CSS-only Table of Contents, inline vector SVG charts and Nano Banana visuals, HTTP `206 Partial Content` streaming **M4A audiobook / 2-Host podcast player** (`/r/:token/audio`), embedded **HTML5 `<video>` player** (`/r/:token/video`) with poster thumbnail (`/r/:token/video/thumb`) and native **WebVTT closed captions** (`/r/:token/video/captions.vtt`), `ETag` / `If-None-Match` caching, one-tap **Open in Google Slides** CTA, and an opt-in **Open 2.5D Story →** card linking straight to **`/r/:token/story`**.
- **Hardened Public 2.5D Parallax Story (`/r/:token/story`):** Secured by **per-request 128-bit cryptographic CSP nonces (`script-src 'nonce-...'`)**, strict `frame-ancestors 'none'`, explicit layer asset allowlisting on `/r/:token/story/layer/:assetId`, **zero external CDNs**, and automatic `prefers-reduced-motion` support.

### Real-Time Live Meeting Mode (Diarized Meeting Studio)
- **Constant-Memory Long-Meeting Recording (`MeetingCaptureEngine`):** Launches right from the **Capture** tab and streams bounded **25-second 16 kHz PCM16 WAV chunks** to `/api/meetings/:id/chunk`, deleting each temporary file immediately so even 90+ minute meetings stay at ~1 MB RAM.
- **Live Diarization, Fast Chunk Triage & Tap-to-Rename Speakers:** Automatically separates speakers (`Speaker 1`, `Speaker 2`, …), fast-triages 25s chunks with `gemini-decision-2` to skip heavy extraction on small talk/filler, extracts live **Decisions**, **Open Questions**, and **Action Items** mid-meeting, and lets you tap any speaker chip to map `Speaker 1 → Maya` retroactively across the entire transcript.
- **One-Tap Post-Meeting Minutes, Docs & Slides:** Ending a meeting compiles structured Executive Minutes into your **Sessions** + **Second Brain Memory Bank**, saves extracted action items to **Today**, and generates a `WhitePaperReport`-compatible recap ready for one-tap **Google Docs Minutes** or **Google Slides Recap Deck** export.

---

## 15. Performance, Resiliency & Cross-Device Sync

- **Unified Cross-Device Identity & iCloud Keychain Continuity:** Sign in with Google once to establish a canonical Firebase Auth identity shared across all your devices (syncing up to 100 conversations, all tasks/events, white papers, memory bank entries, and preferences via Firestore). On Apple devices signed into the same Apple ID, verified Google/Firebase refresh tokens automatically mirror via **iCloud Keychain (`kSecAttrSynchronizable`)** so newly installed iPhones/iPads auto-sign in on first launch — while Guest devices show a 1-tap Sign-In banner and seamlessly merge any guest captures into your account via `POST /api/account/merge-anonymous`.
- **Multi-Instance Real-Time SSE Sync:** `/api/events/stream` pushes `< 200 ms` action, research, session, and preference updates across all foregrounded iPhones and iPads, bridged across horizontally scaled Cloud Run instances via Firestore `onSnapshot` (`users/{uid}/_meta/sync_signal`).
- **SSE-First Adaptive Polling on iOS:** While `/api/events/stream` is live, background job pollers relax to a lightweight `15s` safety heartbeat, dropping automatically to `2.5–3s` fallback polling whenever SSE disconnects.
- **Zero-Heap GCS Byte-Range Streaming (`206 Partial Content`):** When `RESEARCH_STORAGE_BUCKET` is configured, 1080p MP4 videos, M4A audiobooks, 2.5D story depth-plane assets, high-res infographics, and multi-variant White Paper Markdown blobs (`wp-md-<variantId>`) store cleanly in Cloud Storage and stream directly to clients with full HTTP `Range` / `206` seeking and zero Node.js heap buffering.
- **Firestore `.select(...)` Field Projection & HTTP `ETag` (`304 Not Modified`):** Action list hydration queries only lightweight artifact summary fields (including `originKind`, `whitePaperVariants`, `whitePaperActiveVariantId`, `whitePaperVariant*`, and `enrich*`, while skipping multi-KB markdown, sources, and assets for ~90% smaller payloads) and serves SHA-256 weak `ETag` headers so unchanged refreshes return instant `304 Not Modified`.
- **Studio Resiliency — Concurrency Semaphore, Stale-Job Reaper & Graceful `SIGTERM`:**
  - **`STUDIO_RENDER_SEMAPHORE`:** Bounds concurrent `ffmpeg` / `rsvg-convert` / authoring / image renders (default `2`, configurable `1–6`) so parallel Video, 2.5D Story, Multi-Variant White Paper (`whitepaper_variant`), Audio, and Infographic jobs never exhaust container memory or CPU.
  - **Stale-Job Auto-Reaping:** Detects jobs orphaned by server crashes or restarts (`12 min` standard — including `whitepaper_variant` and `parallax_story` — / `20 min` cinematic threshold) and heals them into clean retryable states automatically.
  - **`SIGTERM` Graceful Interruption:** On Cloud Run revision rollouts or scale-down, `interruptActiveStudioJobsOnShutdown` marks in-flight jobs (including `whitepaper_variant`) cleanly as retryable (`"Interrupted by server update — tap Retry to resume"`), detaches Firestore listeners, and drains SSE/WebSockets cleanly before exit.
  - **Unified Transient Retry & Timeout (`withRetry`):** Classifies retryable HTTP (`408/429/5xx`), gRPC, and socket errors with exponential backoff + jitter, `Retry-After` honoring, and per-attempt timeouts.
- **Bounded iOS LRU Media Caches (`MeekerMediaCache`, `ParallaxStoryCache` & `WhitePaperAssetCache`):** Thread-safe `NSCache` memory layers flush automatically on iOS memory warnings, paired with off-main-thread serial `.utility` LRU disk pruning (80% target headroom, 30s coalesced throttling) across Videos (`250 MB`), **2.5D Parallax Stories (`150 MB` via `MeekerCore.ParallaxStoryCache` offline local bundles)**, Audio (`120 MB`), White Papers (`80 MB`), Infographics (`60 MB`), and Video Thumbnails (`40 MB`).
- **Single-Source-of-Truth Cloud Sync & Cross-Process `flock()`:** Authoritative Firestore reconciliation with monotonic `.dismissed` tombstones guarantees deleted items never resurrect across devices, widgets, or offline reconnects; POSIX `flock()` locking + monotonic `stateVersion` + `OfflineMutationQueue` eliminate races between `Meeker.app` and `MeekerWidgets.appex`.
- **Proactive Morning Briefings, Push Alerts, Telemetry & Security:**
  - Timezone-aware Morning Briefings (`UNCalendarNotificationTrigger`, `BGAppRefreshTask`, Cloud Scheduler `/api/cron/proactive-briefings`, native HTTP/2 Apple APNs ES256 provider + FCM fallback) and deep-linked completion alerts (`meeker://research?id=...`).
  - Live **ADK Event Stream** observability in Settings and zero-secret JSON backups.
  - Native `zlib` gzip compression (70–85% cellular bandwidth reduction on responses ≥ 1 KB), HSTS, strict zero-JS CSP on `/r/:token`, per-request 128-bit cryptographic nonce CSP + strict layer allowlisting on `/r/:token/story`, constant-time `crypto.timingSafeEqual` cron authentication, SSRF IP/DNS/redirect guards on BYOS URL ingestion, and strict magic-byte validation for uploaded PDFs, images, and Brand Kit logos.
