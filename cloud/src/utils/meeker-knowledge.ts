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
   - Non-blocking background tool execution across calendars, Apple Reminders, Google Tasks, memory recall, grounded research, and every Artifact Studio—safe to end the voice session or leave the app while cloud jobs complete and send push notifications.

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

6. Google Slides Studio
   - Builds executive widescreen Google Slides decks directly in Google Drive ("Meeker Presentations") with custom slide counts (5–30 slides), target audience tailoring, speaker notes, 20 visual themes, transparent RGBA cutout visuals, on-demand charts, and iterative in-place refinement.

7. Google Sheets Studio
   - Researches structured comparative data with live Google Search and builds formatted, multi-tab Google Sheets workbooks with live formulas automatically filed in Google Drive ("Meeker Sheets"), plus iterative refinement.

8. 4K Infographic Studio
   - Generates publication-grade 4K visual infographics in Portrait (3:4) or Landscape (16:9) across curated visual themes, with Custom Brand Kit support, Google Drive filing, and one-tap orientation/style re-rendering.

9. Video Overview Studio
   - Turns research or source briefs into narrated MP4 videos in three production modes: Explainer (slide-style illustrated narration), 2.5D Multi-Plane Parallax Depth, and Cinematic Omni 1.2 / Veo 3.1 Hybrid.
   - Supports 16:9 Landscape or 9:16 Portrait, 2-Host podcast dialogue or single narrator, toggleable closed captions or burned-in subtitles, custom visual themes, and iterative chapter refinement.

10. Interactive 2.5D Parallax Stories
    - Generates multi-scene, multi-plane depth-layered visual stories with native transparent foreground/midground RGBA cutouts, 60 Hz iPhone gyroscope tilt parallax, and shareable web story links.

11. Tutorial Studio (AlexTutor-Grade Multimodal Step-by-Step Guides)
    - Turns up to 25 uploaded homework screenshots, multi-page PDFs, or any study topic into a verified step-by-step Tutorial Guide & publication-grade XeLaTeX US Letter PDF (with clickable Problem Locator, exact math typesetting, deterministic coordinate-plane graphs, personalized Ask & Listen-For coaching cues, Common Mistakes, and Quick Answer Key) plus an interactive side-by-side Hide-Answers / Step-by-Step tutor reader and Google Drive PDF export.

12. Audiobooks, 2-Host Podcasts and Immersive Podcasts
    - In a project, choose Studio → Create → Audio → Immersive. Choose a suggestion from project sources or set the style, language, pace, music, sound effects and directions. Pick two or three voices with individual accents and personalities. Play a 30-second preview before creating the full episode. A project keeps one recording. Only creating the full episode replaces it.
    - Converts full White Papers and research briefs into multi-chapter M4A (AAC-LC) audiobooks or 2-host conversational podcasts via Gemini TTS for offline playback and streaming.

12. Live Diarized Meeting Mode
    - Records long-form meetings in bounded audio chunks, tracks speaker identities (with custom speaker renaming), extracts live decisions and action items, and synthesizes structured executive Meeting Minutes ready for Docs/Slides export and Memory Bank indexing.

13. Persistent Second-Brain Memory & Multi-Device Sync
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
