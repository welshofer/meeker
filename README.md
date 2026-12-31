<p align="center">
  <img src="docs/assets/meeker-icon.png" alt="Meeker app icon" width="92">
</p>

# Meeker

Meeker turns spoken or typed thoughts, photos, PDFs, and links into reminders, calendar events, research projects, and step-by-step tutoring guides. Use the native **iPhone, iPad, and Mac (Mac Catalyst)** app to capture, organize, study, and publish across formats. Open an exported backup in **Meeker Archive for Mac** to search, read, or listen to your conversations offline.

[![CI](https://github.com/welshofer/meeker/actions/workflows/ci.yml/badge.svg)](https://github.com/welshofer/meeker/actions/workflows/ci.yml)
[![Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)

[Try a reminder](#try-a-reminder) · [Projects & Studio](#projects-and-studio) · [Tutoring & Course Mastery](#tutoring-and-course-mastery) · [Run locally](#run-locally) · [Connect cloud services](#connect-cloud-services) · [Mac reader](#meeker-archive-for-mac) · [Contributing](CONTRIBUTING.md)

## Try a reminder

<img align="right" src="docs/screenshots/capture.png" width="215" alt="Meeker Capture on iPhone with the orange voice orb, Talk live button, Chat/Research/Task chips, message field, and four tabs">

Open **Capture** and type the following message. You can try it on a fresh local build without signing in.

> Remind me to call Maya tomorrow at 10am #garden !high

The local parser proposes **Call Maya** for tomorrow at 10 AM, with high priority and the `garden` tag. Review the details in the conversation. Approve the reminder to see it in **Today**, edit it first, or choose **Leave for later**.

New accounts start in **Manual** mode. For more automation, open the account icon in Capture and choose **Settings → Automation**. **Consent** acts on explicit commands. **Auto** can act on confident suggestions.

### Other ways to capture

- **Record a thought** by tapping the orange orb or microphone. Speech availability depends on device support and permissions.
- **Pick a capture mode** (`Chat`, `Research`, or `Task`) right above the message field, or switch mid-thread.
- **Talk live** using the **Talk live** button, the top **Live** pill, or the waveform button beside an empty message field. The connected Gemini Live voice and camera session exposes **35 non-blocking tools** — including live calendar/reminders actions, inline math and graph cards, every Artifact Studio (including **Interactive Explainers**, **Knowledge Maps**, **Timed Practice Exams**, and **Weighted Decision Matrices**), **Live Socratic Tutoring**, and hands-free **"Snap & Tutor This"** camera capture.
- **Add context** with the **+** button to choose a template, start a diarized **Meeting Mode** recording, or attach a source such as a photo, PDF, or link.

<br clear="all">

## Find your work

<p align="center">
  <img src="docs/screenshots/today.png" width="215" alt="Meeker Today tab with Morning brief, schedule timeline countdown, and reminders">
  &nbsp;&nbsp;
  <img src="docs/screenshots/projects.png" width="215" alt="Meeker Projects library with Grid/List toggle, search, and color-coded artifact type icon badges">
  &nbsp;&nbsp;
  <img src="docs/screenshots/memory.png" width="215" alt="Meeker Memory tab with Ask Memory bar, conversation search, daily grouping, and Weekly digest">
</p>

| Tab | What you can do |
| --- | --- |
| **Capture** | Review proposed actions, inline typeset math cards, and generated graphs alongside the conversation that produced them. Check schedule conflicts and pick another slot before approving an event. |
| **Today** | Read or listen to the morning brief, scan your schedule timeline with live upcoming countdowns, manage reminders (with two-way Apple Calendar and Reminders sync), keep pending approvals separate from confirmed commitments, start a focus timer, and jump back into recent artifacts. |
| **Projects** | Browse research and study projects in **Grid** or **List** view, sort by **Newest** or **Oldest**, spot outputs at a glance via **color-coded artifact type badges**, and open any project's **Brief**, **Sources**, **Artifacts**, and **Studio** tabs. |
| **Memory** | Ask questions across saved conversations, search transcripts, inspect saved inline math solutions, choose **Continue in Capture**, edit a transcript, title, takeaway, or notes without altering original documents or linked actions, and export Markdown, PDF, or a weekly digest. |

## Projects and Studio

<p align="center">
  <img src="docs/screenshots/project-artifacts-grid.png" width="230" alt="Project Artifacts Grid view showing color-coded Audio, Sheet, 2.5D Story, Video, 4K, and Paper badges with Newest sort and Grid/List toggle">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/project-studio.png" width="230" alt="Project Studio tab showing peer artifact creators including White paper, Tutorial, Slides, Document, Spreadsheet, and Infographic">
</p>

Import a PDF, web article, YouTube link, photo/scanned page, or notes — or start directly from a question. **Ask this project** searches saved passages on the device and cites matching text. Projects built from your own material stay strictly grounded in those files (`Your sources only`) unless you explicitly choose **Add web research**.

Inside every project, **Artifacts** lets you filter by format, sort **Newest** or **Oldest**, and switch between **Grid** and **List** views, while **Studio** turns the same project sources into **14 equal peer artifact formats** styled across **21 curated visual themes** (or your synced custom **Brand Kit**):

| Format | Output |
| --- | --- |
| **White paper** | Illustrated multi-variant report with reader, PDF export, and downloadable Markdown + assets bundle |
| **Tutorial** | Step-by-step worked study guide (XeLaTeX PDF + interactive reader), SymPy math checks, blank **Student Worksheet PDF**, **Weak-Spot Drills**, **2-Column Exam Cram Sheet PDF**, and **Commute Audio Review** |
| **Study Deck v2** | Spaced-repetition SM-2 flashcards with exam-date interval compression, image occlusion masks, hands-free Voice Quiz mode, course-wide due queues, and Anki `.apkg` / CSV export |
| **Interactive Explainer** | Self-contained offline HTML5 simulation with live levers, switches, scenario presets, and reactive SVG/Canvas charts (climate, finance, physics, math, pricing) (`/r/:token/explainer`) |
| **Knowledge Map** | Zoomable prerequisite DAG & causal argument map with live mastery overlays, SVG/PDF export, and 1-tap "Drill Branch" into Tutorial or Study Deck (`/r/:token/map`) |
| **Practice Exam** | Timed diagnostic exam (MCQ, numeric/tolerance/sig-fig, short answer, PencilKit ink, clinical vignettes) with auto-grading, error taxonomy, printable packet + answer key, and 1-tap remediation (`/r/:token/exam`) |
| **Decision Matrix** | Interactive weighted trade-off workbench with live criterion sliders, dealbreaker filters, Sensitivity Flip Calculator, 1-page Tufte Decision Memo PDF, and 1-tap "Commit Actions to Today" (`/r/:token/decision`) |
| **Slides v4** | Standalone native 16:9 HTML5 slide player, editable `.pptx` export, 2-up printable handouts, and optional 1-tap Google Slides sync (zero OAuth required) |
| **Document Studio** | 6 purpose-built templates (Executive Memo, PRD/RFC, Meeting Brief, Lab Report, Literature Review, Publication Document) with native `.docx`, Vector PDF, Markdown, `/r/:token/doc`, and 1-tap Google Docs sync |
| **Data Workbook** | Multi-tab native Excel (`.xlsx`) & `.csv` workbook with live formulas, interactive What-If sensitivity sliders, `/r/:token/sheet`, and optional 1-tap Google Sheets sync with conditional formatting & charts |
| **Infographic v2** | Hybrid Vector-Native SVG (editable text + charts + transparent cutouts) or 4K Poster across Portrait (`3:4`), Widescreen (`16:9`), 6-Card Carousel (`4:5`), and Print 1-Pager |
| **Audio v2** | Multi-variant audiobook, two-host podcast, or multi-speaker immersive podcast with synchronized interactive transcript, chapter pills, and timestamp-grounded "Ask the Host" Q&A |
| **Video** | 1080p narrated explainer, 3-plane 2.5D parallax video, or cinematic video with closed captions and chapters |
| **Interactive story** | Layered 2.5D parallax presentation viewable offline on device or via a shareable web link (`/r/:token/story`) |

Generated infographics, white paper figures, tutorial diagrams and SVG plots, Google Slides visuals, videos, and 2.5D stories run through a **PaperViz Stylist & multi-round Vision Critic** pipeline with surfaced **Studio Quality Telemetry** badges, score breakdowns, and single-asset re-roll.

You can export files directly from Studio or create a revocable, expiring public web link (`/r/:token`) for a report, interactive explainer (`/r/:token/explainer`), knowledge map (`/r/:token/map`), practice exam (`/r/:token/exam`), decision matrix (`/r/:token/decision`), data workbook (`/r/:token/sheet`), document (`/r/:token/doc`), interactive 2.5D story (`/r/:token/story`), or spoiler-free student study guide (`/r/:token/tutorial?mode=student`).

## Tutoring and Course Mastery

<img align="right" src="docs/screenshots/project-tutoring-mastery.png" width="225" alt="Calculus II Project Artifacts List view with Alex's Course Mastery Hub showing 67% readiness, segmented Got It/Revisit/Stuck bar, Drill, Update Cram, and Live Tutor buttons">

Upload an assignment PDF, snap photos of textbook pages or handwritten notes, or use **"Snap & Tutor This"** in Live Camera mode to turn source problems into a structured study workspace:

- **Worked Tutorials & SymPy Verification:** Every tutorial compiles to a clean US Letter **XeLaTeX PDF** alongside an interactive hide/reveal reader with exact plots, coaching callouts, an **AI Step Coach**, a PencilKit scratchpad, and independent SymPy verification on math solutions.
- **Course Mastery Hub:** Tracks mastery across every tutorial in a project (`Got It`, `Revisit`, `Stuck`) with an aggregate readiness bar and one-tap buttons to launch a **Weak-Spot Drill**, build or refresh an **Exam Cram Sheet**, or open **Live Tutor**.
- **Student Study Mode & Printable Worksheets:** Share a spoiler-free web link (`/r/:token/tutorial?mode=student`) with progressive step reveals, local self-check pills, and a linked blank **Student Worksheet PDF** for pen-and-paper practice.
- **2-Column Exam Cram Sheet PDF:** Distills formulas, rules, key vocabulary, and flagged weak-spot traps across all tutorials in a project into a printable quick-reference sheet.
- **Commute Audio Review:** Synthesizes a spoken walkthrough prioritizing flagged weak spots (with math expressions scrubbed for natural speech) played natively with background audio and lock-screen controls.
- **Live Camera + Voice Socratic Tutor:** Opens a live voice and camera session seeded with the tutorial's verified steps so the tutor can inspect handwritten work through the camera, advance problems, and update mastery pills live without spoiling answers.

<br clear="all">

## Local and connected features

A fresh checkout has no shared backend or bundled service credentials. You can type a capture, parse basic reminders and events, search saved text, and export local data without a server. An offline research or Studio request still needs a connection to run.

- **Apple integration** uses Calendar and Reminders with your permission. Home/Lock Screen Widgets, Control Center controls, Live Activities, and Siri Shortcuts provide access outside the app.
- **Meeker Cloud** adds account sync, AI-assisted capture, live voice and camera sessions, web research, PaperViz visual QA, and generated Studio outputs. A configured backend can support anonymous guests. Sign in with Google for cross-device account access and authorize Google Workspace to use Calendar, Tasks, Drive, Docs, Slides, and Sheets.
- **Memory** can look up matching text on the device when cloud recall is unavailable. Live conversations save both speakers' transcript text. The conversation archive does not store raw microphone audio or camera frames. A live session sends media to the connected service while you use it.

When you save directly to an Apple Reminders list, hashtags stay in the title as text. When sharing a saved conversation from Memory, Markdown and PDF use the original capture date when available.

## Meeker Archive for Mac

Alongside the full Mac Catalyst app, the standalone [macOS 15+ Meeker Archive reader](macos/README.md) opens a read-only local snapshot completely offline. Export a new file to bring later changes to the Mac.

1. On iPhone or iPad, tap the account icon in Capture and open **Settings → Sync & storage → Export backup · JSON**.
2. Open **Meeker Archive** on the Mac and press **⌘O** or drop in the JSON file.
3. Press **⌘F** to search. Select a conversation to read it aloud, copy a passage, or preview a PDF before sharing.

**Keep the JSON private.** It contains conversations, actions, and preferences. The exporter excludes unsent drafts, cached recall answers, and cloud credentials. For a human-readable copy, Memory can also share a conversation as Markdown or PDF, export all conversations as Markdown, or create a weekly digest PDF.

## Run locally

### iPhone, iPad, and Mac (Mac Catalyst)

Use Xcode with Swift 6 and the iOS 18 SDK or later. Open the checked-in project, select the **Meeker** scheme, and choose an iPhone, iPad, or **My Mac (Mac Catalyst)** destination. Press **Run**.

```sh
git clone https://github.com/welshofer/meeker.git
cd meeker
open ios/Meeker.xcodeproj
```

From the repository root, run the shared `MeekerCore` Swift tests and build the app and widgets without signing:

```sh
make ios-test
make ios-build
make mac-catalyst-build
```

If Xcode reports a missing Metal toolchain, run `xcodebuild -downloadComponent MetalToolchain`. The app's UI tests run separately in Xcode. After editing [the project specification](ios/project.yml), regenerate the project with XcodeGen using `make ios-gen`.

### Mac Archive reader

```sh
make mac-test
make mac-build
open "macos/.build/Meeker Archive.app"
```

### TypeScript backend

Use Node.js 22 and npm. The media checks use FFmpeg and `ffprobe`; container builds (`cloud/Dockerfile`) also install `librsvg2-bin`, system fonts, and TeX Live (`texlive-xetex`) for Tutorial, Student Worksheet, and Exam Cram Sheet PDF compilation. Install locked dependencies, run the type checker and self-checks, and build the server bundle:

```sh
(cd cloud && npm ci)
TZ=UTC make cloud-check
make cloud-build
```

Run `make cloud-dev` to start the development server. In another terminal, run `curl http://127.0.0.1:8080/healthz` to inspect its storage and Firebase status. Keep this server on a trusted network. Development mode supports sandbox authentication and can use temporary in-memory storage. AI requests require provider access.

## Connect cloud services

Follow the [setup guide](docs/SETUP.md) to configure your own Firebase project, Firestore, Cloud Run, model access, and Google OAuth. The [capture pipeline](cloud/src/agents/orchestrator.ts) uses Google ADK and Gemini to proofread text, summarize it, and identify proposed actions. Live voice and camera sessions use a separate WebSocket connection (`/ws/live`). Firestore and optional Cloud Storage persist synced data and media assets; Vertex AI Memory Bank is optional.

1. For device signing and local overrides, copy [Local.xcconfig.example](ios/Config/Local.xcconfig.example) to `ios/Config/Local.xcconfig`. Configure your development team, signing capabilities, server URL, and reversed OAuth client ID.
2. For Firebase, place your iOS configuration at `ios/Meeker/Resources/GoogleService-Info.plist`. Keep personal configuration and server credentials out of Git.
3. In **Settings → Sync & storage → Advanced**, check **Cloud address** and tap **Test & sync**. To connect Google, go to **Settings → Account & sync → Sign in with Google**.

## Code and documentation

- [iOS & Mac Catalyst app](ios/Meeker/) · [MeekerCore](ios/Packages/MeekerCore/) · [Widgets](ios/MeekerWidgets/) · [App Intents](ios/SharedIntents/) · [Mac Archive reader](macos/)
- [Cloud backend](cloud/) · [Firestore rules and indexes](firebase/) · [Infrastructure](terraform/) · [Deployment scripts](scripts/)
- [Feature guide](docs/CAPABILITIES.md) · [Architecture and API](docs/ARCHITECTURE.md) · [Security policy](SECURITY.md) · [Contributing](CONTRIBUTING.md)

Meeker's capture pipeline draws on [Scribant-Agent](https://github.com/milesLV/Scribant-Agent) by [Miles](https://github.com/milesLV), [Luis Sala](https://github.com/LuisSala), and [Laxmi](https://github.com/laxmi-genai). See [NOTICE](NOTICE) for attribution and [LICENSE](LICENSE) for the Apache 2.0 license.
