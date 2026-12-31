// Authoritative self-knowledge for Meeker so capability/feature queries answer accurately
// in ~2s instead of invoking Google Search (which otherwise confuses "Meeker" with Mary Meeker or Meeker, CO).
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import type { ResearchDepth } from "./server-utils";

export const MEEKER_CAPABILITIES_SUMMARY = `
Meeker is an open-source (Apache 2.0) native iOS 18+ voice-to-action assistant and AI Research & Artifact Studio powered by Google Cloud Run, Google ADK, Gemini 4 Hydrogen / Gemini 4 Neon / Gemini 4 Carbon, Gemini Live, Nano Banana 3 (image generation with native 4K & RGBA transparency), Gemini Omni 1.2 Flash / Veo 3.1, Vertex AI Memory Bank, and Firebase/Firestore.

NAVIGATION:
Open Capture to speak or type. Approve, edit or dismiss each proposed action directly in that conversation. Unfinished suggestions remain in their original conversations in Memory. The account avatar at the top right of Capture opens Settings. Today holds reminders, calendar items and the morning brief. Projects holds research, sources and Studio outputs. Memory lets you search, ask questions, open the source of an answer and continue a conversation. Open a saved conversation and tap Edit to correct the transcript, title, takeaway or notes. Find and replace fixes repeated whole words in that conversation. Tap Save to apply corrections. Linked actions and original imported documents are unchanged.

CORE CAPABILITIES:
1. Voice Capture & Real-Time Action Extraction (Capture Tab)
   - Live speech-to-text capture with AI proofreading, disfluency cleanup, low-confidence word flagging, and rolling Markdown outlines.
   - Multi-speaker diarization and speaker-attributed action extraction (assignee, requestedBy).
   - Automatic intent classification separating Calendar Events (with deterministic natural-language date/time resolution), Tasks/Reminders, and Research / Studio Deliverable requests.
   - Three Autonomy Modes: Manual (review every item), Consent (auto-execute explicit spoken commands), and Auto (execute confident actions immediately), backed by calibrated Gemini Decisions API routing.

2. Live Companion — Full-Duplex Hands-Free Voice & Vision (/ws/live)
   - Low-latency bidirectional Gemini Live audio (16 kHz in / 24 kHz out) with curated and customizable preset voices.
   - Optional 1 FPS live camera streaming to read whiteboards, flyers, flight confirmations, receipts, and notes aloud and turn them into scheduled events or tasks.
   - 35 non-blocking background tools across calendars, Apple Reminders, Google Tasks, memory recall, grounded research, and every Artifact Studio (including Interactive Explainers, Knowledge Maps, Timed Practice Exams, and Weighted Decision Matrices)—safe to end the voice session or leave the app while cloud jobs complete and send push notifications.

3. Unified Calendar, Tasks & Reminders Sync
   - Two-way sync with Apple Calendar & Apple Reminders on iOS (multi-list support, batch reminder creation, completion sync) and Google Calendar & Google Tasks.
   - Automatic calendar conflict detection with free-slot suggestions and one-tap undo.
   - Today shows confirmed reminders and calendar events with priority ranking (urgent/high/normal/low + pinning), #tags, and AI-synthesized Daily Focus Briefings (readable or spoken via Gemini TTS) plus timezone-aware Proactive Morning Briefing push notifications.
   - Interactive iOS Home Screen & Lock Screen Widgets (WidgetKit) and Siri / App Intents quick capture.

4. Grounded Research & Bring-Your-Own-Sources (BYOS) Projects
   - Live Google Search grounded briefs in three depths: Brief, Deep Dive, and Side-by-Side Compare, with verified resolved source links.
   - Bring Your Own Sources (BYOS): import web URLs, PDFs, plain text, or notes into a project and optionally enrich them with live web research.
   - Single research project or source bundle can generate multiple styled artifacts (and multiple variants per artifact type in different visual themes, voices, or orientations).

5. Publication White Papers & Export Studio
   - Multi-track Deep Research White Paper generation combining narrative synthesis, exact data-driven vector SVG charts, and Nano Banana figures—supporting multiple editorial styles (Editorial, Consulting, Academic, Technical, Minimalist) and editorial voices.
   - Export styled White Papers directly to Google Docs (with embedded charts and visuals in Google Drive), standalone print-ready HTML, PDF, or portable ZIP bundles.
   - Opt-in Shareable Web Reader (/r/:token) with zero-JS strict CSP security, dark mode, table of contents, inline SVG charts, audio player, and instant link revocation.

6. Standalone Slide Deck v4 & Google Slides Studio
   - Builds interactive standalone 16:9 HTML5 slide decks, editable OOXML PowerPoint (.pptx), and 2-up printable speaker handouts with zero Google OAuth required—plus 1-tap sync to Google Slides ("Meeker Presentations") with custom slide counts (5–30 slides), Narrative Engine v3, 21 visual themes, transparent RGBA cutout visuals, speaker notes, and iterative refinement.

7. Native Data Workbook & What-If Model (Google Sheets Studio v2)
   - Builds structured multi-tab workbooks with live Excel/Sheets formulas, native OOXML Excel (.xlsx) and RFC 4180 CSV export, interactive What-If sensitivity sliders, and shareable web explorer (/r/:token/sheet) with zero Google OAuth required—plus 1-tap sync to Google Sheets ("Meeker Sheets") with conditional formatting and embedded charts.

8. Purpose-Built Document Studio (Google Docs v2)
   - Generates template-driven documents across 6 purpose-built formats (Executive Memo, PRD / Technical RFC, Meeting Brief, Lab Report, Literature Review, and Publication Document) with native Word (.docx), Vector PDF, Markdown, zero-JS web reader (/r/:token/doc), and 1-tap sync to Google Docs.

9. Hybrid Vector-Native Infographic Studio v2
   - Generates publication-grade infographics across 4 formats (3:4 Portrait, 16:9 Widescreen, 6-Card 4:5 Social Carousel, and Print 1-Pager) in either Hybrid Vector SVG (crisp editable text + vector charts + transparent Nano Banana illustrations) or 4K Poster mode across 21 visual themes and Custom Brand Kits.

10. Video Overview Studio
   - Turns research or source briefs into narrated MP4 videos in three production modes: Explainer (slide-style illustrated narration), 2.5D Multi-Plane Parallax Depth, and Cinematic Omni 1.2 / Veo 3.1 Hybrid.
   - Supports 16:9 Landscape or 9:16 Portrait, 2-Host podcast dialogue or single narrator, toggleable closed captions or burned-in subtitles, custom visual themes, and iterative chapter refinement.

11. Interactive 2.5D Parallax Stories
    - Generates multi-scene, multi-plane depth-layered visual stories with native transparent foreground/midground RGBA cutouts, 60 Hz iPhone gyroscope tilt parallax, and shareable web story links.

12. Interactive Explainer & Live Simulation Studio
    - Builds self-contained interactive HTML5 simulations with live sliders, switches, scenario presets, and reactive SVG/Canvas visualizations (climate models, compensation plans, physics, math equations, pricing scenarios, population dynamics) running safely offline with zero eval() and strict CSP nonces (/r/:token/explainer).

13. Interactive Knowledge Map & Prerequisite Graph Studio
    - Generates zoomable, pannable DAG concept prerequisite graphs and causal argument maps with live mastery overlays, clickable source inspection, SVG/Vector PDF export, 1-tap "Drill Branch" into Tutorial or Study Deck, and shareable web maps (/r/:token/map).

14. Timed Practice Exam & Auto-Graded Diagnostics Studio
    - Runs realistic timed exams (MCQ, numeric with tolerance & sig-fig checks, short answer, free-response PencilKit ink, and clinical vignettes), grades deterministically + multimodally, pinpoints error taxonomy by topic, exports printable exam packets & answer keys, and launches 1-tap remediation into Study Deck or Tutorial (/r/:token/exam).

15. Weighted Decision Matrix & Trade-Off Workbench Studio
    - Builds multi-criteria decision matrices with real-time criterion weight sliders, dealbreaker filters, automatic Sensitivity Flip Calculator showing what weight change flips the top pick, 1-page Tufte Decision Memo PDF export, interactive web workbench (/r/:token/decision), and 1-tap "Commit Actions to Today".

16. Tutorial Studio & Study Deck v2
    - Tutorial Studio turns up to 25 homework screenshots, PDFs, or study topics into verified step-by-step XeLaTeX US Letter PDFs with SymPy math checks, Student Worksheets, Weak-Spot Drills, 2-Column Exam Cram Sheets, and Commute Audio Review.
    - Study Deck v2 delivers spaced-repetition SM-2 flashcards with exam-date interval compression, image occlusion masks, hands-free Voice Quiz mode, course-wide due queues, and Anki (.apkg) + CSV export.

17. Interactive Audio Studio v2 (Audiobooks, 2-Host Podcasts & Immersive Podcasts)
    - Generates multi-variant M4A audio editions (up to 6 rolling editions per project) with synchronized word/turn interactive transcripts, clickable chapter pills, "Ask the Host" voice/text Q&A grounded in playback timestamps, 30-second immersive previews, and Lock Screen / background audio controls.

18. Live Diarized Meeting Mode
    - Records long-form meetings in bounded audio chunks, tracks speaker identities (with custom speaker renaming), extracts live decisions and action items, and synthesizes structured executive Meeting Minutes ready for Docs/Slides export and Memory Bank indexing.

19. Persistent Second-Brain Memory & Multi-Device Sync
    - Ask Memory searches saved captures and Siri thoughts, both sides of Live Companion calls including spoken camera observations, finalized meetings, new source excerpts, project messages and manual entries. Unsent drafts and raw camera frames are excluded. Personal facts require supporting evidence.
    - Vertex AI Memory Bank + Firestore mirror enabling semantic cross-session recall ("What did we decide last week?"), automatic compaction stats, and real-time multi-device Server-Sent Events (SSE) sync tied to Firebase / Google identity.
`.trim();

const UNRELATED_MEEKER_RX = /\b(mary\s+meeker|bond\s+capital|kleiner\s+perkins|internet\s+trends|meeker\s*,?\s*(?:co|colorado)|meeker\s+county|nathan\s+meeker|meeker\s+massacre|meeker\s+(?:street|road|ave|avenue|hotel|museum|high\s+school|elementary|ranch|park))\b/i;

const MEEKER_IDENTITY_RX = /\b(meeker(?:'s|s)?|your\s+(?:own\s+)?(?:capabilities|features|abilities|skills|tools|artifacts|functions)|its\s+(?:own\s+)?(?:capabilities|features|abilities|skills|tools|artifacts|functions)|this\s+(?:app|assistant)(?:'s)?|what\s+can\s+you\s+do|what\s+do\s+you\s+do|what\s+are\s+your\s+(?:capabilities|features|abilities|skills|tools))\b/i;

const CAPABILITY_INTENT_RX = /\b(capabilit(?:y|ies)|features?|abilit(?:y|ies)|skills?|tools?|artifacts?|functions?|functionalit(?:y|ies)|what\s+(?:can|does|do)\s+(?:meeker|you|it|this\s+app)\s+(?:do|offer|support|create|generate|make|build)|how\s+does\s+meeker\s+work|what\s+is\s+meeker|about\s+meeker|overview\s+of\s+meeker|meeker\s+overview|explain\s+meeker)\b/i;

/**
 * Returns true when the query is asking about Meeker the app/assistant's own capabilities,
 * features, or supported workflows (explicitly excluding Mary Meeker, Meeker CO, etc.).
 */
export function isMeekerSelfKnowledgeQuery(query: string): boolean {
  const q = (query || "").trim();
  if (!q) return false;
  if (UNRELATED_MEEKER_RX.test(q)) return false;
  return MEEKER_IDENTITY_RX.test(q) && CAPABILITY_INTENT_RX.test(q);
}

/**
 * Builds a fast, zero-search prompt grounded in Meeker's authoritative capability summary
 * using the same CONDENSED / DETAILED contract expected by `splitTiers`.
 */
export function buildMeekerSelfKnowledgePrompt(query: string, depth: ResearchDepth = "brief"): string {
  const detailHint = depth === "deep"
    ? "Provide a thorough, comprehensive Markdown breakdown (450-800 words) grouped by clear headings with crisp bulleted lists covering all relevant Meeker capabilities."
    : depth === "compare"
      ? "Provide a structured Markdown breakdown (300-600 words) including a clean comparison table and bulleted highlights of Meeker's capabilities."
      : "Provide a crisp, well-organized Markdown response (220-500 words) strictly honoring any formatting requested by the user (e.g., bulleted list, numbered list, grouped sections).";

  return [
    "You are Meeker answering a user's question about your own capabilities as the Meeker iOS + Google Cloud AI assistant and Artifact Studio.",
    "Answer accurately and exclusively from the authoritative Meeker Capability Reference below. Do NOT invent unsupported features and do NOT confuse Meeker with Mary Meeker or Meeker, Colorado.",
    "",
    "AUTHORITATIVE MEEKER CAPABILITY REFERENCE:",
    MEEKER_CAPABILITIES_SUMMARY,
    "",
    `USER REQUEST: "${query}"`,
    "",
    "Respond in EXACTLY this two-part format:",
    "CONDENSED: <1-2 crisp sentences directly summarizing Meeker's core capabilities in response to the request>",
    "DETAILED:",
    `<${detailHint}`,
    "Do NOT wrap the Markdown response in triple backtick code fences.>",
  ].join("\n");
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  assert.equal(isMeekerSelfKnowledgeQuery("Create a list of Meeker's capabilities as a bulleted list"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("Create a list of its capabilities as a bulleted list"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("Create a list of your capabilities as a bulleted list"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("List Meeker capabilities"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("What can Meeker do?"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("What artifacts can Meeker create?"), true);
  assert.equal(isMeekerSelfKnowledgeQuery("What are your features and tools?"), true);

  // Must NOT hijack unrelated queries or Mary Meeker / Meeker, Colorado queries
  assert.equal(isMeekerSelfKnowledgeQuery("Mary Meeker 2026 Internet Trends report"), false);
  assert.equal(isMeekerSelfKnowledgeQuery("What are Mary Meeker's capabilities at BOND Capital?"), false);
  assert.equal(isMeekerSelfKnowledgeQuery("Meeker, Colorado population and features"), false);
  assert.equal(isMeekerSelfKnowledgeQuery("Top coffee shops in Seattle"), false);
  assert.equal(isMeekerSelfKnowledgeQuery("Compare iPhone 18 Pro and Pixel 11 Pro features"), false);

  const prompt = buildMeekerSelfKnowledgePrompt("Create a list of Meeker's capabilities as a bulleted list", "brief");
  assert.ok(prompt.includes("CONDENSED:"));
  assert.ok(prompt.includes("DETAILED:"));
  assert.ok(prompt.includes("2.5D Parallax Stories"));
  assert.ok(prompt.includes("Google Slides Studio"));
  console.log("meeker-knowledge self-check ✓");
}
