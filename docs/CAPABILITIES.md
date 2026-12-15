# Meeker — Complete Capabilities Reference

This guide documents **every single capability** built into Meeker across iOS 18+, Widgets, Siri, Live Voice & Vision Companion (**20 non-blocking tools**), the Publication White Paper Studio (**5 Editorial Voices** & quality gates), the Infographic Studio (**Portrait `3:4` & Landscape `16:9`**), the Executive Google Slides Studio (**Presentation Narrative Engine v3**), Audiobook & **2-Host Podcast Studio**, Two-Way Apple Reminders & Calendar Sync, and the Google Cloud Run + Firebase backend.

---

## 1. Voice Capture Studio (`Capture` Tab)

<p align="center">
  <img src="screenshots/capture-studio.png" alt="Capture Studio" width="280" />
</p>

- **One-Tap Streaming Dictation:** Tap the central orb (or launch via Widget, Control Center, Action Button, or Siri) to speak naturally without structure.
- **Hybrid On-Device + Gemini Cloud STT:** Uses Apple's `SFSpeechRecognizer` for instant zero-latency live words on screen, paired with automatic **Gemini Cloud STT / Google Cloud Speech** fallback and optional multi-speaker diarization (`enableDiarization`, `maxSpeakers`).
- **Live Audio Monitor:** Real-time 16 kHz mono reactive level meter and standby/recording waveform visualization.
- **4-Stage Streaming ADK Pipeline (NDJSON):** Inspired directly by [`milesLV/Scribant-Agent`](https://github.com/milesLV/Scribant-Agent), Meeker streams results stage-by-stage as you talk or type:
  1. **Proofread (`proof`):** Fixes speech-to-text homophones and punctuation while protecting intentional wording via a deterministic disfluency guard.
  2. **Rolling Summary (`summary`):** Compacts messy speech into a crisp hierarchical Markdown outline with compaction ratio tracking.
  3. **Intent Classification (`plan`):** Extracts structured **Calendar Events**, **Tasks**, and **Research Questions** using a 40-word rolling window enriched with Vertex AI Memory Bank context.
  4. **Deterministic Date/Time Resolution (`plan_resolver`):** Resolves natural phrases (*"next Thursday at 3pm"*, *"in two weeks"*) against your exact local IANA timezone via `chrono-node`.
- **Interactive Transcript Editing & Live Reconciliation:** Edit any mistyped word directly in the transcript — Meeker reconciles stale extracted items upstream so bogus transcriptions never linger in your agenda or cloud database.
- **Capture Templates:** One-tap prompt starters (*Brain Dump*, *Meeting Notes*, *Daily Standup*, *Research Brief*) + quick-try examples for first-time setup.
- **Autonomy Modes (`Manual` / `Consent` / `Auto`):**
  - `Manual`: Extracts items into a review queue; nothing executes until you tap Approve.
  - `Consent`: Auto-executes explicit commands (*"Schedule..."*, *"Remind me..."*) while holding uncertain/implicit items for confirmation — optionally backed by calibrated **Gemini Decisions API (`gemini-decision-1`)** probability scoring (`is_explicit_command`, `is_transcription_artifact`, `needs_human_confirmation`).
  - `Auto`: Executes high-confidence items automatically in real time with 1-tap Undo.
- **Session Exports:** Export any captured voice session as a vector **PDF**, share clean **Markdown**, or **Save directly to Google Drive** (`Meeker Notes` folder).

---

## 2. Live Voice & Camera Companion (`Talk Live with Meeker`)

Real-time duplex conversational AI over `/ws/live` backed by **Gemini 4 Live** (`gemini-4-live` via `v1beta` with `thinkingLevel` background reasoning & `interactionStatus` lifecycle) with automatic fallback to **Vertex AI `gemini-3.8-live`**:

- **Zero-Self-Interruption Half-Duplex Echo Guard:** Hardware Voice Processing (`AVAudioSession.Mode.voiceChat` + voice-processing I/O) combined with intelligent playback echo gating ensures Meeker never hears her own speaker output, interrupts herself, or loops in conversation.
- **8 Selectable Curated Gemini Voices:** `Aoede` (default), `Puck`, `Charon`, `Kore`, `Fenrir`, `Leda`, `Orus`, `Zephyr` — selectable live inside the call or in Settings.
- **Configurable Thinking Depth:** Tune Gemini Live reasoning latency vs depth (`MINIMAL`, `LOW`, `MEDIUM`, `HIGH` — Fast / Balanced / Deep).
- **Live Camera "Point & Organize" Mode with Proactive Video:**
  - Toggle the camera live during any voice call (supports rear & front camera switching and graceful portrait/landscape rotation) with **Proactive Video** enabled (`proactivity: { proactiveVideo: true }`).
  - Streams throttled JPEG frames straight to Gemini Live so you can point at whiteboards, event flyers, conference schedules, receipts, or handwritten lists and say *"Put all of those dates on my calendar"* or *"Add those ingredients to my grocery list"*.
  - Automatic session reconnection and clean teardown when entering/exiting camera mode repeatedly.
- **Live Text Interjection:** Type silently mid-call when you can't speak aloud.
- **20 Non-Blocking Live Tools (Cloud + On-Device EventKit RPC):**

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
| `create_google_slides_deck` | Cloud (Google Slides Studio v3 + Narrative Engine v3) | Builds a custom **5–30 slide** native editable widescreen Google Slides deck from an existing White Paper/Brief OR from scratch on any topic (auto-running 4-track live Google Search grounding), using **Presentation Narrative Engine v3** (13 canonical arcs, 7 Audience Personas × 3 Goals, numeric grounding, 6-dimension editorial review), bespoke Nano Banana visuals, 2400px negative-bar/waterfall/donut SVG charts, Decisions API Vision QA, and speaker notes saved directly into `Meeker Presentations`. |
| `create_google_sheet` | Cloud (Google Sheets Studio) | Either turns an existing White Paper/Research Brief into a multi-tab Google Sheet, OR runs fresh grounded Google Search (`"find me this data and make a Google Sheet of it"`) + Decisions API source grading + styled workbook with live `=SUM`/`=AVERAGE`/`=COUNTA`/`=HYPERLINK` formulas saved in `Meeker Sheets`. |
| `create_infographic` | Cloud (Infographic Studio) | Creates a publication-grade visual **Infographic** in **Portrait (`3:4`)** or **Landscape (`16:9`)** from an existing White Paper/Brief OR from scratch via grounded Google Search research, rendered with Nano Banana Pro and optionally backed up to **`Meeker Infographics`** in Google Drive. |
| `refine_google_slides` | Cloud (Google Slides Studio v3) | Surgically refines an **existing Google Slides deck in place** from spoken feedback (*"Make slide 12 more visual and add a slide on nuclear fusion"*), preserving the exact same Google Slides link in Drive. |
| `refine_google_sheet` | Cloud (Google Sheets Studio) | Surgically updates an **existing Google Sheet in place** (*"Add a 2027 forecast column with growth formulas"*), preserving the exact same Google Sheets link in Drive. |
| `refine_white_paper` | Cloud (White Paper Studio) | Surgically revises or expands an **existing completed White Paper** with targeted live Google Search and optional new vector SVG charts. |
| `refine_infographic` | Cloud (Infographic Studio) | Refines an **existing Infographic in place** or switches its orientation between **Portrait (`3:4`)** and **Landscape (`16:9`)** from spoken instructions (*"Switch it to landscape 16:9 and highlight the cost savings"*). |
| `list_apple_reminders` | **On-Device EventKit RPC** | Reads real Apple Reminders across **any** list (`Today`, `Reminders`, `Trader Joe's`, `Work`, etc.), filterable by list, due window, or keyword. |
| `create_apple_reminders` | **On-Device EventKit RPC** | Atomically commits **1 to 40 reminders in a single `EKEventStore.commit()`** into any list (e.g., adding every ingredient from a recipe to your grocery list in one voice follow-up) with fuzzy apostrophe-safe list matching. |
| `complete_apple_reminder` | **On-Device EventKit RPC** | Checks off or reopens any native Apple Reminder by fuzzy title & optional list name. |
| `update_apple_reminder` | **On-Device EventKit RPC** | Renames, updates notes/due date/time/priority, or moves an Apple Reminder between lists. |
| `delete_apple_reminder` | **On-Device EventKit RPC** | Deletes a native Apple Reminder on demand. |

---

## 3. Publication White Paper Studio (`ResearchReportSheet`)

<p align="center">
  <img src="screenshots/whitepaper-studio.png" alt="White Paper Studio" width="260" />
  &nbsp;&nbsp;
  <img src="screenshots/whitepaper-slides-docs.png" alt="White Paper Google Slides and Docs Studio" width="420" />
</p>

Start with fast grounded search (`Brief`, `Deep Dive`, or `Compare` modes), then upgrade any topic into an executive-ready illustrated White Paper on demand:

- **Multi-Stage Cloud Research Pipeline:**
  1. **Editorial Architect & Sub-Question Research Brief:** Plans central thesis, a **Sub-question Research Brief** (**3–7 concrete sub-questions** plus **expected source disagreements** to investigate from both sides), a **thesis-per-section outline**, quantitative data targets, and search strategy anchored to the current date.
  2. **6 Parallel Grounded Research Tracks + Single-Pass Source Authority Grading:** Runs concurrent Google-Search-grounded passes targeting the sub-questions and counter-evidence, resolves Vertex redirect URLs to canonical authoritative sources, and (when `GEMINI_API_KEY` is configured) scores up to 32 citations in a single `gemini-decision-1` call for **authority (0–3)**, **relevance (0–3)**, and **stale/clickbait fluff (`noul`)**, automatically filtering low-signal SEO pages before synthesis.
  3. **Lead Author (`gemini-3.1-pro-preview`) + 5 Named Editorial Voices:** Writes a structured, thoroughly cited multi-thousand-word white paper in your chosen **Editorial Voice** (configurable in Settings and per White Paper):
     - **`Executive Briefer`** — Answer-first boardroom synthesis with crisp trade-offs and quantitative rigor.
     - **`Plain-Spoken Operator`** — Direct, pragmatic prose with short sentences, concrete mechanics, and numbers before adjectives.
     - **`Skeptical Analyst`** — Evidence-first scrutiny carrying caveats inline, surfacing methodology limits, vendor bias, and counter-evidence.
     - **`Academic Survey`** — Methodical literature synthesis in formal register with explicit uncertainty bounds and balanced attribution.
     - **`Explanatory Narrator`** — Vivid, structured teaching prose building intuition before formalism for smart non-specialists.
  4. **Deterministic Mechanical Acceptance & 3-Persona Coherence Review:**
     - **Mechanical Contract & Citation Coverage Gate (`checkWhitePaperContract`):** Deterministically audits every body paragraph for inline `[N]` citation coverage, flags out-of-range `[N]` references, catches placeholders (`TODO`/`TBD`/`TKTK`/`FIXME`), verifies non-empty sections, and ensures all figure placement anchors (`{{FIGURE:fig-1}}`..`{{FIGURE:fig-4}}`) are intact.
     - **Full-Context Coherence & 3-Persona Review Pass:** Evaluates the complete paper through three editorial lenses — **Domain Expert** (technical accuracy & temporal consistency), **Skeptical Reader** (claim qualification & inline citation repair), and **Senior Editor** (voice fidelity, deduplication & narrative flow) — surfacing live **citation coverage %** and **0–100 quality score** badges directly in `ResearchReportSheet`.
  5. **Visual Art Director + Hybrid Visual Studio (5 Cohesive Assets):**
     - **Cover Artwork:** Bespoke 16:9 widescreen hero art generated by **Nano Banana 3** (`gemini-nano-banana-3`, pure text-free editorial composition).
     - **Quantitative Charts:** 100% mathematically accurate deterministic **Vector SVG Charts** (`bar`, `horizontalBar`, `line`, `donut`) rendered from verified paper data with clean typography and source attribution (`chart-svg.ts`).
     - **Architecture & Process Diagrams:** Reasoning-driven diagrams generated by **Nano Banana Pro** (`gemini-3-pro-image`).
     - **Infographics & Editorial Photography:** Generated by **Nano Banana 3** with automatic fallback to `gemini-3.1-flash-image`.
  6. **Background Audio Summary Pre-Warming:** Automatically synthesizes an instant executive summary briefing so tapping **Listen** starts immediately with zero lag and zero prompt leak.
- **5 Selectable Publication Design Styles** (with visual style thumbnails in Settings & inline style chooser):
  - **Editorial Executive:** Warm charcoal headers, burnished amber (`#B45309`), editorial serif headlines, magazine hero aesthetic.
  - **Strategy Consulting:** Deep navy (`#0F2942`), electric cobalt accents, structured KPI grids, partner-deck sharpness.
  - **Academic Paper:** Classic serif typography, centered scholarly layout, archival rules, Oxford blue (`#1E3A5F`).
  - **Technical Spec:** Systems blueprint dark headers, monospace metadata, cobalt (`#1D4ED8`) & cyan engineering clarity.
  - **Swiss Minimalist:** High-contrast gallery monochrome (`#111111`), generous negative space, crisp typographic grid.
- **Interactive Visual Lightbox & On-Demand Regeneration:** Tap any figure or cover art to inspect full-screen, zoom, or **regenerate that individual figure** with custom art direction without re-running the whole paper.
- **Multi-Format Exports:**
  - **Vector PDF + Quick Look Preview:** Exact print-color styled multi-page PDF via WebKit print renderer, shareable/printable from native iOS Quick Look.
  - **Portable Markdown + Assets `.zip` Bundle:** Self-contained archive containing `report.md`, standalone `report.html`, and full-res `assets/` folder.
  - **Research Library Compendium:** Compile multiple research reports into a single deduplicated Markdown compendium.

---

## 4. Executive Google Slides Studio v3 (Presentation Narrative Engine v3 + Vision QA)

Turn any completed **White Paper** — or even a standard **Research Brief** or raw voice prompt — into a boardroom-grade, **100% native editable Google Slides** presentation saved straight to your Google Drive in one tap (or via Live Companion), retaining native Google Slides API layouts + 2400px SVG vector charts + selective Nano Banana artwork (never full-slide rasterization):

- **Works Immediately with Narrow `drive.file` Scope:** Uses Google Slides API v1 (`slides.googleapis.com`) authorized under your existing `drive.file` OAuth scope — zero extra re-login or broad Drive permissions required.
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
  9. `split_visual_right` — Hanging-indent projection bullets (`12–13pt`) paired with a borderless canvas-matched chart or Nano Banana visual.
  10. `split_visual_left` — Mirrored visual rhythm with borderless chart/art on the left and structured insights on the right.
  11. `full_visual_showcase` — Center-stage 16:9 Nano Banana Pro architecture diagram or flagship waterfall/trend chart + dark takeaway footer strip.
  12. `three_pillars` — Three borderless elevated cards with subtle faux-elevation shadows, inset rounded accent pills, `01/02/03` badges, and impact tags.
  13. `comparison_table` — Economist/FT-grade borderless native table (transparent outer & vertical borders, crisp horizontal row hairlines, auto right-aligned numeric columns, and highlighted recommended column).
  14. `recommendations_roadmap` — Horizontal timeline rail + 3–4 phased milestone cards with horizons, hanging-indent action items, and impact pills.
  15. `closing_takeaways` — Dark high-contrast finale pairing 3 numbered takeaways with a **Verified Sources** panel featuring **real clickable URL hyperlinks**.
- **Cohesive Visual Art Bible + On-Demand 2400px SVG Charts:** Every Nano Banana 3 / Pro visual shares the deck's unified Visual Art Bible and matches the exact slide theme canvas hex; any slide (even from a quick Research Brief) can render crisp on-demand **2400px PNG vector charts** (`bar`, `horizontalBar`, `line`, `donut`, and **cost/value `waterfall` bridges**) via 256-bit short-lived ephemeral tokens auto-purged upon completion.
- **Automated Multimodal Vision QA Loop (Upgraded with `gemini-decision-1`):** After rendering slides & visuals, Meeker fetches live PNG thumbnails via `presentations.pages.getThumbnail` and inspects every slide in parallel with calibrated **Gemini Decisions API (`gemini-decision-1`)** probability gates (`has_text_overflow`, `has_element_collision`, `has_visual_crop_issue`, `has_contrast_issue`, `recommended_fix`, `polish_score` — falling back to Vertex Vision when unset), applying surgical `batchUpdate` typography polish automatically.
- **5 Native Google Font Themes + Drive Auto-Filing:** Switch theme & mode inline (`Editorial`, `Consulting`, `Academic`, `Technical`, `Minimalist`), auto-file into **`Meeker Presentations`**, poll cleanly in the background, notify when ready, and open with one tap.

---

## 5. Full-Paper Studio Audiobook & 2-Host Podcast (M4A), Infographic Studio, Google Sheets & Docs

### Full-Paper M4A Audiobook & 2-Host Podcast Studio
- **Audiobook or 2-Host Podcast Format Switch:** Switch seamlessly between single-voice **Audiobook** narration and a **2-Host Podcast** (`Host` + a contrasting Gemini TTS `Cohost`) across **6 podcast styles** — **`Conversational`**, **`Educational`**, **`Interview`**, **`Storytelling`**, **`Debate`**, and **`Newscast`**.
- **Strict TTS Scrubbing:** Splits Title, Subtitle, Executive Abstract, Key Figures, and every `##` section (or generates multi-turn Host/Cohost dialogue), strictly scrubbing Markdown syntax, raw URLs, `[N]` citations, LaTeX math, figure paths, and stage directions so every second sounds like natural spoken audio with zero prompt leak.
- **Parallel Gemini TTS + Seamless Stitching:** Synthesizes chunks or dialogue turns in parallel via `gemini-3.8-flash-tts`, parses RIFF/WAV subchunks cleanly, inserts natural turn/chapter pauses, and encodes fast-start **64 kbps mono AAC M4A** via `ffmpeg`.
- **Resilient Large-Blob Storage:** Writes audio blobs using independent 350 KB Firestore chunk documents (zero `WriteBatch` transaction size limits) or optional Google Cloud Storage (`RESEARCH_STORAGE_BUCKET`), with paginated chunk streaming on download.
- **In-App Player & Offline Device Download:** Play/pause, skip ±15s, cycle playback speed (`1×`, `1.25×`, `1.5×`, `2×`), and export the `.m4a` file directly to Apple Files, AirDrop, or podcasts/audio players.

### Infographic Studio — Portrait `3:4` & Landscape `16:9`
- **First-Class Visual Artifact:** Generate publication-grade infographics right alongside White Papers, Google Slides, Google Sheets, Google Docs, and Audio/Podcasts.
- **Portrait (`3:4`) & Landscape (`16:9`) Orientations:** Create mobile/poster-ready **Portrait (`3:4`)** or widescreen executive **Landscape (`16:9`)** infographics from any **White Paper**, **Research Brief**, **Today `+` Quick Add**, **Voice Capture** (*"create a landscape infographic on..."*), or **Live Companion** (`create_infographic` & `refine_infographic`).
- **Grounded Planning + Nano Banana Pro Rendering:** Plans structured sections, verified metrics, and source attribution grounded in live research before rendering in high resolution with **Nano Banana Pro** (`gemini-3-pro-image`).
- **Lightbox, Sharing, Drive Backup & In-Place Refinement:** Inspect in a fullscreen zoomable lightbox, **Save to Photos** or **Share**, enable optional automatic backup into **`Meeker Infographics`** in Google Drive, and refine copy, visual emphasis, style, or switch orientations in place.

### Executive Google Sheets Studio (Data Research → Multi-Tab Formulas)
- **Standalone Data Research or One-Tap Report Export:** Ask Live Voice (*"Find me the top 2026 electric SUVs with range and pricing and make a Google Sheet of it"*), toggle **Build Google Sheet from Data** inside Today's Quick Add → Research sheet, or tap **Create Google Sheet** inside any White Paper / Research Brief.
- **Multi-Tab Workbook Architect + Live Formulas:** Uses `gemini-3.1-pro-preview` + Google Search grounding + `gemini-decision-1` source authority grading to design `Summary & KPIs`, structured data tabs (with currency, percentage, date, and numeric formatting, frozen header rows, zebra banding, and formula-injection sanitization), live `=SUM`/`=AVERAGE`/`=COUNTA` summary rows, and clickable `=HYPERLINK(...)` citations in `Verified Sources` — filed cleanly inside `Meeker Sheets` in Google Drive (using Google Sheets API v4 with automatic Google Drive v3 HTML→Sheet native import fallback when `sheets.googleapis.com` is not yet enabled).

### Native Google Docs + Drive Assets Export
- Converts any White Paper + rasterized 1600px PNG charts + optimized Nano Banana images into a native editable **Google Doc** inside `Meeker White Papers`, plus uploads all full-resolution source images and SVGs into a sibling **`<Title> — Visual Assets`** folder in Google Drive.

---

## 6. Two-Way Apple Reminders & Calendar Engine

- **Today-First Day-to-Day Focus:** `Today → Tasks` shows only **Today's** Apple Reminders by default (reminders due today, overdue, or in a list named `"Today"`), keeping your daily workspace uncluttered.
- **On-Demand Multi-List Browsing:** Tap the Reminders filter pill in `Today → Tasks` to inspect `All Lists`, any specific Apple Reminders list with live open counts, or `Hide Apple Reminders`.
- **Full Native CRUD:** Create, complete, snooze (`+1d`, `+3d`, next week), reschedule, change priority, move between lists, or delete native Apple Reminders right inside Meeker — plus choose any Apple Reminders list directly inside **Quick Add**.
- **Configurable Settings:** Choose your **Default Reminders List**, toggle **Show Apple Reminders in Today**, grant permissions inline, or create a dedicated `"Meeker"` list in Apple Reminders with one tap.
- **Smart Fuzzy List Matching:** Normalizes curly vs straight apostrophes (`Trader Joe’s` vs `Trader Joe's`) and strips spoken suffixes (`"grocery list"`, `"reminders"`) so voice requests always land in your real list without creating duplicates.
- **Live Two-Way Sync Without Cache Fights:** Apple EventKit stays the authoritative source of truth for Apple Reminders while Firestore stays the authoritative source of truth for Meeker tasks. `EKEventStoreChanged` refreshes changes made on Mac, Watch, or iOS Reminders in real time and automatically checks off linked Meeker tasks.
- **Local Conflict Detection & Focus Gaps:** Reads all iOS calendars (iCloud, Work, Google, Exchange) to flag overlapping events and compute open focus blocks across your Agenda timeline.

---

## 7. Daily Command Center (`Today` Tab), Focus Timer & Memory (`Memory` Tab)

<p align="center">
  <img src="screenshots/today-tasks.png" alt="Today Hub" width="220" />
  &nbsp;
  <img src="screenshots/schedule-timeline.png" alt="Smart Daily Agenda" width="220" />
  &nbsp;
  <img src="screenshots/memory-hub.png" alt="Memory Bank Hub" width="220" />
</p>
<p align="center">
  <img src="screenshots/split-today-research.png" alt="Adaptive Split-Screen Today and Research Library" width="680" />
</p>

- **Executive Daily Briefing Hero Card:** Timezone-aware morning/afternoon/evening synthesis of upcoming events, overdue rescues, and top priorities with inline refresh.
- **Natural-Language Quick Add:** Type or speak shortcuts like `Prep Q3 slides tomorrow 2pm 45m #work !high every weekday` — parsed offline in milliseconds.
- **Interactive Agenda Timeline:** Day-grouped schedule with free focus-gap detection, `.ics` RFC 5545 calendar invite export, and 1-tap Task ↔ Calendar Event conversion.
- **Overdue Rescue & Smart Sorting:** Filter by `#tags`, sort by `Smart` (urgency + due date), `Due Date`, or `Newest`, pin priority cards, and bulk-archive completed tasks.
- **Built-In Focus Sprint Timer:** Pomodoro countdown timer with pause/resume, `+5m` extend, and automatic task completion prompt.
- **Second Brain Memory Hub:**
  - Ask natural-language questions against your entire history (`Vertex AI Memory Bank` + Firestore fallback).
  - Automatic topic extraction and 7-day capture cadence analytics.
  - Inline session rename (`PATCH /api/sessions/:id`), guarded deletion confirmation, **Weekly Executive Digest PDF**, and **Full Second Brain Markdown Archive**.
- **Adaptive Landscape & Foldable ("Duo") Split-Screen UI:** Automatically adapts Capture, Today, Research Reader, Memory, and Live Voice/Camera sheets into balanced dual-pane workspaces on wide/landscape iPhone Duo and iPad screens (`DuoAdaptiveLayout.swift`).

---

## 8. Interactive Widgets, Dynamic Island & Siri Shortcuts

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

## 9. Cross-Device Identity, Sync Guarantees, Notifications & Backups

- **Unified Cross-Device Identity & iCloud Keychain Continuity:** Sign in with Google once to establish a canonical Firebase Auth identity shared across all your devices (syncing up to 100 conversations, all tasks/events, white papers, memory bank entries, and preferences via Firestore). On Apple devices signed into the same Apple ID, verified Google/Firebase refresh tokens automatically mirror via **iCloud Keychain (`kSecAttrSynchronizable`)** so newly installed iPhones/iPads auto-sign in on first launch — while Guest devices show a 1-tap Sign-In banner and seamlessly merge any guest captures into your account via `POST /api/account/merge-anonymous`.
- **Single-Source-of-Truth Cloud Sync:** Authoritative Firestore reconciliation with monotonic `.dismissed` tombstones guarantees deleted items never resurrect across devices, widgets, or offline reconnects.
- **Cross-Process `flock()` App Group Locking:** Eliminates race conditions between `Meeker.app` and `MeekerWidgets.appex` using POSIX file locks + monotonic `stateVersion` checks + persistent `OfflineMutationQueue`.
- **Proactive Morning Briefings & Smart Push Notifications:** Schedule a timezone-aware daily Morning Briefing time in **Settings** (`UNCalendarNotificationTrigger` + iOS `BGAppRefreshTask` + Cloud Scheduler `/api/cron/proactive-briefings` + native HTTP/2 Apple APNs ES256 provider & FCM fallback), plus deep-linked remote & local completion alerts (`meeker://research?id=...`) when long-running **White Papers**, **Research Briefs**, **Google Slides Decks**, or **Full-Paper Audiobooks** finish in the cloud.
- **ADK Event Stream Telemetry:** Live in-app inspector showing real-time `@google/adk` agent steps, tool invocations, latencies, and model metadata.
- **Zero-Secret JSON Backup Export:** Export your complete sessions, actions, preferences, and metadata as portable JSON while strictly stripping all Firebase & Google OAuth tokens.

---

## 10. Custom Brand Kit, Shareable Web Reader & Live Meeting Mode (v2.0)

### Custom Brand Kit & Deck Templates (`Settings → Brand Kit`)
- **Cross-Device Synced Identity:** Configure your **Brand Name**, **Primary**, **Accent**, and **Canvas Background** hex colors (with curated presets like *Executive Navy*, *Warm Editorial*, *Midnight Tech*, *Forest Sage*, and native iOS `ColorPicker`), **Typography Pairing** (`Editorial Serif`, `Consulting Sans`, `Technical Mono`, `Minimal Swiss`), **Default Deck Mode**, and an optional **Brand Logo** (`PhotosPicker`, auto-downscaled ≤ 256px PNG with strict server-side PNG/JPEG magic-byte validation).
- **Live Mini Slide Preview:** Instant live preview card in Settings showing how your colors, typography, colophon, and logo compose onto a 16:9 slide.
- **Unified Rendering Everywhere:** Automatically styles **Google Slides Studio v3** (theme palette, font pairing, colophon, and cover logo), **Infographic Studio** (`3:4` & `16:9`), **White Paper HTML / PDF** exports, and **SVG Vector Charts**.

### Shareable Interactive Web Reader (`/r/:token` & `/r/:token/audio`)
- **Opt-In Private-by-Default Sharing:** Reports remain 100% owner-private until you tap **Create Shareable Link** inside `ResearchReportSheet`. Generates a 256-bit cryptographically random revocable token (`1–90` day expiry; instant 1-tap **Revoke** invalidates the link immediately).
- **Zero-JavaScript Security (`script-src 'none'`):** Serves a responsive dark/light editorial article locked behind a strict CSP, HSTS, `X-Frame-Options: DENY`, and `Referrer-Policy: no-referrer`, with zero user UIDs or internal IDs exposed in HTML or URLs.
- **Rich Reading & Listening:** Collapsible CSS-only Table of Contents, inline vector SVG charts and Nano Banana visuals, HTTP `206 Partial Content` streaming audio player for the full-paper M4A audiobook, `ETag` / `If-None-Match` caching, and one-tap **Open in Google Slides** CTA.

### Real-Time Live Meeting Mode (Diarized Meeting Studio)
- **Constant-Memory Long-Meeting Recording (`MeetingCaptureEngine`):** Launches right from the **Capture** tab and streams bounded **25-second 16 kHz PCM16 WAV chunks** to `/api/meetings/:id/chunk`, deleting each temporary file immediately so even 90+ minute meetings stay at ~1 MB RAM.
- **Live Diarization, Fast Chunk Triage & Tap-to-Rename Speakers:** Automatically separates speakers (`Speaker 1`, `Speaker 2`, …), fast-triages 25s chunks with `gemini-decision-1` to skip heavy extraction on small talk/filler, extracts live **Decisions**, **Open Questions**, and **Action Items** mid-meeting, and lets you tap any speaker chip to map `Speaker 1 → Maya` retroactively across the entire transcript.
- **One-Tap Post-Meeting Minutes, Docs & Slides:** Ending a meeting compiles structured Executive Minutes into your **Sessions** + **Second Brain Memory Bank**, saves extracted action items to **Today**, and generates a `WhitePaperReport`-compatible recap ready for one-tap **Google Docs Minutes** or **Google Slides Recap Deck** export.

### Security & Cellular Performance Hardening
- **Native `zlib` Gzip Middleware:** Compresses JSON/HTML/SVG responses ≥ 1 KB on the fly (`Content-Encoding: gzip`, `Vary: Accept-Encoding`), cutting mobile bandwidth by 70–85% with zero extra runtime dependencies.
- **Defense-in-Depth Headers & Auth:** `Strict-Transport-Security`, constant-time SHA-256 + `crypto.timingSafeEqual` cron secret validation, strict Firestore security rules (`shareLinks` & `briefing_schedules` Admin-SDK-only, strict `brandKit` schema/hex/size enforcement), and strict `brandKit` magic-byte logo checks.
