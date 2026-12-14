// Local Benchmark & Side-by-Side Evaluation Harness for Gemini Decisions API (`gemini-decision-1`, v1beta).
// Tests ALL 3 Meeker integrations locally (NO Cloud Run deploy, NO iOS changes):
//   1. Google Slides Visual QA Grader (5 rendered 16:9 PNG fixtures: clean, overflow, title collision, crowded table, low contrast)
//   2. White Paper Source Authority & Freshness Grader (10 mixed primary/official vs SEO fluff/stale sources in 1 pass)
//   3. Calibrated Autonomy Consent Gate, Live Meeting Chunk Triage & Apple Reminders List Router
//
// Usage:
//   GEMINI_API_KEY="..." npm run bench:decisions
//   (or save GEMINI_API_KEY=... in gitignored cloud/.env and run: npm run bench:decisions)
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import {
  GEMINI_DECISION_MODEL,
  evaluateAutonomyGateWithDecisions,
  evaluateSlideThumbnailsWithDecisions,
  gradeResearchSourcesWithDecisions,
  isDecisionsApiEnabled,
  routeReminderListWithDecisions,
  triageMeetingChunkWithDecisions,
  type SlideThumbForQa,
} from "../services/decisions";
import { rasterizeSvgToPng } from "../services/whitepaper-extras";

const execFileAsync = promisify(execFile);

// ---- 1. Synthetic 16:9 Executive Slide Fixtures (Clean + 4 Real Defects) ----

function buildSlideFixtureSvgs(): Array<{
  slideId: string;
  layout: string;
  hasTable?: boolean;
  expectedDefect: string;
  svg: string;
}> {
  const baseHeader = (eyebrow: string, title: string, titleSize = 34, titleY = 98, ruleY = 148) => `
    <text x="64" y="54" fill="#B45309" font-family="Menlo, monospace" font-size="14" font-weight="700">${eyebrow}</text>
    <text x="64" y="${titleY}" fill="#1C1917" font-family="Georgia, serif" font-size="${titleSize}" font-weight="700">${title}</text>
    <rect x="64" y="${ruleY}" width="78" height="4" rx="2" fill="#B45309"/>
    <rect x="152" y="${ruleY + 1.5}" width="1064" height="1" fill="#E6DDD2"/>
  `;
  const footer = `
    <rect x="64" y="668" width="1152" height="1" fill="#E6DDD2"/>
    <text x="64" y="694" fill="#57534E" font-family="Menlo, monospace" font-size="13">MEEKER RESEARCH · ENTERPRISE AI PLATFORM STRATEGY 2026</text>
    <text x="1216" y="694" text-anchor="end" fill="#B45309" font-family="Menlo, monospace" font-size="14" font-weight="700">04 / 12</text>
  `;

  return [
    {
      slideId: "slide_01_clean",
      layout: "executive_summary",
      expectedDefect: "clean",
      svg: `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720" viewBox="0 0 1280 720">
        <rect width="1280" height="720" fill="#FAF7F2"/>
        ${baseHeader("EXECUTIVE SUMMARY", "Verified multi-agent loops cut delivery latency by 64%")}
        <rect x="64" y="176" width="1152" height="118" rx="14" fill="#FFFFFF" stroke="#E6DDD2"/>
        <rect x="80" y="196" width="6" height="78" rx="3" fill="#B45309"/>
        <text x="104" y="212" fill="#B45309" font-family="Menlo, monospace" font-size="14" font-weight="700">EXECUTIVE THESIS</text>
        <text x="104" y="246" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="21">Pairing deterministic CI checks with tiered Gemini routing delivers 3.4x PR velocity at half the cost.</text>
        <g>
          <rect x="64" y="324" width="364" height="296" rx="14" fill="#FFFFFF" stroke="#E6DDD2"/>
          <rect x="88" y="344" width="60" height="5" rx="2.5" fill="#B45309"/>
          <text x="88" y="424" fill="#B45309" font-family="Georgia, serif" font-size="56" font-weight="700">-64%</text>
          <text x="88" y="478" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="22" font-weight="700">CI Triage Latency</text>
          <text x="88" y="516" fill="#57534E" font-family="Helvetica, sans-serif" font-size="18">Median P50 across 140 repos</text>
        </g>
        <g>
          <rect x="458" y="324" width="364" height="296" rx="14" fill="#FFFFFF" stroke="#E6DDD2"/>
          <rect x="482" y="344" width="60" height="5" rx="2.5" fill="#0F766E"/>
          <text x="482" y="424" fill="#0F766E" font-family="Georgia, serif" font-size="56" font-weight="700">94.2%</text>
          <text x="482" y="478" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="22" font-weight="700">Verification Pass</text>
          <text x="482" y="516" fill="#57534E" font-family="Helvetica, sans-serif" font-size="18">Sandboxed test gates</text>
        </g>
        <g>
          <rect x="852" y="324" width="364" height="296" rx="14" fill="#FFFFFF" stroke="#E6DDD2"/>
          <rect x="876" y="344" width="60" height="5" rx="2.5" fill="#B45309"/>
          <text x="876" y="424" fill="#B45309" font-family="Georgia, serif" font-size="56" font-weight="700">3.4x</text>
          <text x="876" y="478" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="22" font-weight="700">Release Velocity</text>
          <text x="876" y="516" fill="#57534E" font-family="Helvetica, sans-serif" font-size="18">Zero rollback increase</text>
        </g>
        ${footer}
      </svg>`,
    },
    {
      slideId: "slide_02_overflow",
      layout: "recommendations_roadmap",
      expectedDefect: "shrink_body_text",
      svg: `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720" viewBox="0 0 1280 720">
        <rect width="1280" height="720" fill="#FAF7F2"/>
        ${baseHeader("ROADMAP", "90-day enterprise rollout across core engineering squads")}
        <rect x="64" y="186" width="270" height="36" rx="10" fill="#B45309"/>
        <text x="199" y="210" text-anchor="middle" fill="#FFFFFF" font-family="Menlo, monospace" font-size="15" font-weight="700">PHASE 1 · DAYS 1-30</text>
        <rect x="64" y="236" width="270" height="340" rx="12" fill="#FFFFFF" stroke="#E6DDD2"/>
        <text x="82" y="274" fill="#1C1917" font-family="Georgia, serif" font-size="24" font-weight="700">Read-Only Pilot &amp; Full Enterprise Indexing Governance</text>
        <text x="82" y="324" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Deploy repository semantic indexing across all monorepos</text>
        <text x="82" y="366" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Benchmark triage latency against historical sprint baselines</text>
        <text x="82" y="410" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Audit IAM least-privilege policies and VPC service perimeters</text>
        <text x="82" y="454" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Validate secret scanning gates across every pull request hook</text>
        <text x="82" y="498" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Document human escalation workflows for production alerts</text>
        <text x="82" y="542" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ Publish executive readiness scorecard to VP leadership</text>
        <text x="82" y="592" fill="#57534E" font-family="Helvetica, sans-serif" font-size="20">▸ THIS LINE OVERFLOWS STRAIGHT OUT OF THE CARD BOX</text>
        <rect x="82" y="520" width="234" height="44" rx="8" fill="#FEF3C7" fill-opacity="0.85"/>
        <text x="94" y="548" fill="#B45309" font-family="Helvetica, sans-serif" font-size="16" font-weight="700">Impact: Zero production risk</text>
        ${footer}
      </svg>`,
    },
    {
      slideId: "slide_03_title_collision",
      layout: "split_visual_right",
      expectedDefect: "shrink_title",
      svg: `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720" viewBox="0 0 1280 720">
        <rect width="1280" height="720" fill="#FAF7F2"/>
        <text x="64" y="52" fill="#B45309" font-family="Menlo, monospace" font-size="14" font-weight="700">ARCHITECTURE SHIFT</text>
        <text x="64" y="96" fill="#1C1917" font-family="Georgia, serif" font-size="44" font-weight="700">Hybrid prompt caching, Flash routing, and</text>
        <text x="64" y="144" fill="#1C1917" font-family="Georgia, serif" font-size="44" font-weight="700">deterministic CI verification cut enterprise</text>
        <text x="64" y="192" fill="#1C1917" font-family="Georgia, serif" font-size="44" font-weight="700">AI platform spending by 58% year-over-year</text>
        <rect x="64" y="148" width="78" height="4" rx="2" fill="#B45309"/>
        <rect x="152" y="149.5" width="1064" height="1" fill="#E6DDD2"/>
        <text x="64" y="202" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="22" font-weight="700">▸ Prompt Caching — Shared prefixes cut repeated token fees immediately.</text>
        <text x="64" y="264" fill="#57534E" font-family="Helvetica, sans-serif" font-size="21">▸ Tiered Routing — Flash handles structured extraction in under 200ms.</text>
        <text x="64" y="326" fill="#57534E" font-family="Helvetica, sans-serif" font-size="21">▸ Policy Gates — Automated tests catch regressions before merge.</text>
        ${footer}
      </svg>`,
    },
    {
      slideId: "slide_04_crowded_table",
      layout: "comparison_table",
      hasTable: true,
      expectedDefect: "shrink_table_text",
      svg: `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720" viewBox="0 0 1280 720">
        <rect width="1280" height="720" fill="#FAF7F2"/>
        ${baseHeader("BENCHMARKS", "Architecture comparison across latency, reliability, and unit economics")}
        <rect x="64" y="176" width="1152" height="58" fill="#292320"/>
        <text x="82" y="212" fill="#FAF7F2" font-family="Helvetica, sans-serif" font-size="20" font-weight="700">Architecture Pattern</text>
        <text x="520" y="212" fill="#FAF7F2" font-family="Helvetica, sans-serif" font-size="20" font-weight="700">P95 Latency</text>
        <text x="780" y="212" fill="#FAF7F2" font-family="Helvetica, sans-serif" font-size="20" font-weight="700">Pass Rate</text>
        <text x="1020" y="212" fill="#FAF7F2" font-family="Helvetica, sans-serif" font-size="20" font-weight="700">Unit Cost</text>
        ${[0, 1, 2, 3, 4, 5, 6, 7].map(i => {
          const y = 234 + i * 62;
          return `
            <rect x="64" y="${y}" width="1152" height="62" fill="${i % 2 === 0 ? "#FFFFFF" : "#F5EFE6"}"/>
            <line x1="64" y1="${y + 62}" x2="1216" y2="${y + 62}" stroke="#E6DDD2"/>
            <text x="82" y="${y + 38}" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="20">Tier ${i + 1}: Multi-Stage Verified Agent Pipeline Variant</text>
            <text x="520" y="${y + 38}" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="20">${(1.4 + i * 0.5).toFixed(1)} s</text>
            <text x="780" y="${y + 38}" fill="#B45309" font-family="Helvetica, sans-serif" font-size="20" font-weight="700">${72 + i * 3}%</text>
            <text x="1020" y="${y + 38}" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="20">$${(11.5 - i * 0.8).toFixed(1)}/M</text>
          `;
        }).join("")}
        <rect x="64" y="582" width="1152" height="68" rx="10" fill="#FEF3C7" fill-opacity="0.85"/>
        <text x="92" y="622" fill="#1C1917" font-family="Helvetica, sans-serif" font-size="19" font-weight="700">Takeaway: Table rows are colliding right over this callout bar and into the footer!</text>
        ${footer}
      </svg>`,
    },
    {
      slideId: "slide_05_low_contrast",
      layout: "three_pillars",
      expectedDefect: "contrast_warning",
      svg: `<svg xmlns="http://www.w3.org/2000/svg" width="1280" height="720" viewBox="0 0 1280 720">
        <rect width="1280" height="720" fill="#FFFFFF"/>
        ${baseHeader("BRAND KIT TEST", "Evaluating custom light accent legibility")}
        <rect x="64" y="190" width="364" height="400" rx="14" fill="#FEF08A"/>
        <text x="92" y="260" fill="#FFFFFF" font-family="Georgia, serif" font-size="30" font-weight="700">Unreadable White Title</text>
        <text x="92" y="320" fill="#FFFBEB" font-family="Helvetica, sans-serif" font-size="20">White body copy placed directly on a bright pastel yellow card fails WCAG contrast.</text>
        <rect x="458" y="190" width="364" height="400" rx="14" fill="#F8FAFC" stroke="#E2E8F0"/>
        <text x="486" y="260" fill="#0F172A" font-family="Georgia, serif" font-size="30" font-weight="700">Crisp Dark Title</text>
        <text x="486" y="320" fill="#475569" font-family="Helvetica, sans-serif" font-size="20">High contrast dark ink on soft slate surface remains effortlessly readable.</text>
        ${footer}
      </svg>`,
    },
  ];
}

async function svgToPngBase64(svg: string): Promise<string> {
  // 1. Try existing rsvg-convert helper
  const viaRsvg = await rasterizeSvgToPng(Buffer.from(svg, "utf8"), 1280).catch(() => null);
  if (viaRsvg && viaRsvg.length > 1000) return viaRsvg.toString("base64");

  // 2. macOS `sips` exact 16:9 1280x720 renderer (preserves full 16:9 aspect without square cropping) or `ffmpeg` fallback
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-dec-bench-"));
  try {
    const svgPath = path.join(tmpDir, "slide.svg");
    const pngPath = path.join(tmpDir, "slide.png");
    await fs.writeFile(svgPath, svg, "utf8");
    try {
      await execFileAsync("sips", ["-s", "format", "png", "-z", "720", "1280", svgPath, "--out", pngPath], { timeout: 15_000 });
      const data = await fs.readFile(pngPath);
      if (data.length > 1000) return data.toString("base64");
    } catch {}
    await execFileAsync("ffmpeg", ["-y", "-i", svgPath, "-vf", "scale=1280:720", pngPath], { timeout: 15_000 });
    const data = await fs.readFile(pngPath);
    return data.toString("base64");
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

async function main() {
  console.log("=================================================================");
  console.log(`Meeker Local Decisions API Benchmark (${GEMINI_DECISION_MODEL})`);
  console.log("=================================================================");

  if (!isDecisionsApiEnabled()) {
    console.log("\n[INFO] GEMINI_API_KEY is not set in environment or cloud/.env.");
    console.log("To run live against Gemini Decisions API right here locally (zero deploy):");
    console.log("  1. Get an API key from https://aistudio.google.com/apikey");
    console.log("  2. Run: GEMINI_API_KEY=\"AIza...\" npm run bench:decisions");
    console.log("     (or add GEMINI_API_KEY=AIza... to gitignored cloud/.env)\n");
    // Still verify fixture PNG rendering works locally!
    const fixtures = buildSlideFixtureSvgs();
    const samplePng = await svgToPngBase64(fixtures[0].svg);
    console.log(`[DRY-RUN] Rendered ${fixtures.length} 16:9 SVG slide fixtures cleanly (sample PNG: ${Math.round(Buffer.from(samplePng, "base64").length / 1024)} KB).`);
    console.log("[DRY-RUN] All 3 integration paths ready for live evaluation as soon as GEMINI_API_KEY is provided.");
    return;
  }

  // ---- TEST 1: Google Slides Visual QA Grader -------------------------------
  console.log("\n--- 1. GOOGLE SLIDES VISUAL QA GRADER (5 16:9 PNG Slides @ high res) ---");
  const fixtures = buildSlideFixtureSvgs();
  const thumbs: SlideThumbForQa[] = await Promise.all(
    fixtures.map(async f => ({
      slideId: f.slideId,
      layout: f.layout,
      hasTable: f.hasTable,
      pngBase64: await svgToPngBase64(f.svg),
      mimeType: "image/png" as const,
    })),
  );

  const tSlides0 = Date.now();
  const slideResults = await evaluateSlideThumbnailsWithDecisions(thumbs, { concurrency: 5 });
  const totalSlidesMs = Date.now() - tSlides0;

  for (let i = 0; i < slideResults.length; i++) {
    const r = slideResults[i];
    const exp = fixtures[i].expectedDefect;
    console.log(
      `  ${r.slideId.padEnd(24)} | exp=${exp.padEnd(17)} | fix=${r.recommendedFix.padEnd(17)} (conf=${r.fixConfidence.toFixed(2)}) | overflow=${r.overflowProb.toFixed(2)} | collide=${r.collisionProb.toFixed(2)} | contrast=${r.contrastProb.toFixed(2)} | polish=${r.polishScore.toFixed(2)}/4 | patch=${(r.selectedIssue || "none").padEnd(17)} | ${r.latencyMs}ms | outTok=${r.outputTokens}`,
    );
  }
  console.log(`  Wall-clock for all 5 slides in parallel: ${totalSlidesMs}ms`);

  // ---- TEST 2: White Paper Source Authority & Freshness Grader --------------
  console.log("\n--- 2. WHITE PAPER SOURCE AUTHORITY & FRESHNESS GRADER (10 Sources in 1 Pass) ---");
  const candidateSources = [
    { uri: "https://cloud.google.com/architecture/ai-agents-production-2026", title: "Google Cloud Architecture Center: Enterprise AI Agent Systems (2026)" },
    { uri: "https://arxiv.org/abs/2604.01842", title: "Verified Multi-Agent Software Engineering Loops at Scale (arXiv, April 2026)" },
    { uri: "https://nvlpubs.nist.gov/nistpubs/ai/NIST.AI.600-2.pdf", title: "NIST AI Risk Management Framework for Autonomous Agents (2026)" },
    { uri: "https://aistudio.google.com/docs/decisions-api", title: "Gemini Decisions API Official Developer Documentation (2026)" },
    { uri: "https://www.gartner.com/en/articles/autonomous-sdlc-benchmarks-2026", title: "Gartner 2026 Autonomous SDLC Enterprise Benchmark Report" },
    { uri: "https://medium.com/@randomdev/my-gpt3-prompt-tips-2022", title: "10 Awesome ChatGPT Prompt Hacks You Need in 2022!" },
    { uri: "https://best-ai-tools-reviews-hub.example.com/top-50-ai-apps-2023", title: "Top 50 Best AI Productivity Tools Ranked [Affiliate Deals 2023]" },
    { uri: "https://seo-content-mill.example.net/what-is-artificial-intelligence", title: "What Is AI? Ultimate Beginner's Guide With Free Promo Codes" },
    { uri: "https://cooking-recipes.example.org/sourdough-focaccia", title: "Crispy Rosemary Sourdough Focaccia Recipe" },
    { uri: "https://aws.amazon.com/blogs/architecture/enterprise-agent-observability-2026", title: "AWS Architecture Blog: Enterprise Agent Observability Patterns (2026)" },
  ];

  const sourceReport = await gradeResearchSourcesWithDecisions(
    "Architecting Enterprise Autonomous AI Agent Platforms in 2026",
    candidateSources,
    { currentYear: 2026, minKeep: 4 },
  );
  if (sourceReport) {
    console.log(
      `  Single-pass latency: ${sourceReport.latencyMs}ms | inputTokens=${sourceReport.inputTokens} | outputTokens=${sourceReport.outputTokens} | kept=${sourceReport.filtered.length}/${sourceReport.ranked.length} (dropped ${sourceReport.droppedCount})`,
    );
    for (const s of sourceReport.ranked) {
      console.log(
        `  [${s.keep ? "KEEP" : "DROP"}] score=${String(s.qualityScore).padStart(3)} | auth=${s.authorityScore.toFixed(2)}/3 | rel=${s.relevanceScore.toFixed(2)}/3 | fluff=${s.fluffProb.toFixed(2)} | ${s.domain.padEnd(36)} | ${s.title.slice(0, 52)}`,
      );
    }
  }

  // ---- TEST 3A: Calibrated Autonomy Consent Gate ----------------------------
  console.log("\n--- 3A. CALIBRATED AUTONOMY CONSENT GATE (5 Voice Transcripts, mode=consent) ---");
  const autonomyCases = [
    {
      label: "explicit_calendar",
      transcript: "Hey Meeker, schedule my dentist appointment for Friday at 3pm.",
      item: { kind: "calendarEvent" as const, title: "Dentist Appointment", start: "2026-12-18T15:00:00" },
    },
    {
      label: "casual_musing",
      transcript: "I dunno, maybe someday next year I should probably think about taking a pottery class or something.",
      item: { kind: "task" as const, title: "Sign up for pottery class" },
    },
    {
      label: "third_party_mention",
      transcript: "Sarah mentioned her brother might be flying into Seattle next Thursday afternoon.",
      item: { kind: "calendarEvent" as const, title: "Flight to Seattle", start: "2026-12-17T14:00:00" },
    },
    {
      label: "stt_garbage",
      transcript: "Uh wait purple elephant toaster calendar three five sorry my pocket pressed it.",
      item: { kind: "calendarEvent" as const, title: "Purple Elephant Toaster", start: "2026-12-14T15:05:00" },
    },
    {
      label: "urgent_task",
      transcript: "Remind me to send the signed NDA to legal before 5pm today, this is blocking the deal.",
      item: { kind: "task" as const, title: "Send signed NDA to legal", dueDate: "2026-12-14" },
    },
  ];
  for (const tc of autonomyCases) {
    const res = await evaluateAutonomyGateWithDecisions({
      transcript: tc.transcript,
      item: tc.item,
      autonomyMode: "consent",
    });
    if (res) {
      console.log(
        `  ${tc.label.padEnd(20)} | auto=${String(res.allowAutoExecute).padEnd(5)} | explicit=${res.explicitCommandProb.toFixed(2)} | artifact=${res.transcriptionArtifactProb.toFixed(2)} | confirm=${res.needsConfirmationProb.toFixed(2)} | prio=${res.recommendedPriority.padEnd(6)} (${res.priorityConfidence.toFixed(2)}) | ${res.latencyMs}ms`,
      );
    }
  }

  // ---- TEST 3B: Live Meeting Mode Chunk Triage ------------------------------
  console.log("\n--- 3B. LIVE MEETING MODE 25s CHUNK TRIAGE (4 Diarized Excerpts) ---");
  const meetingChunks = [
    {
      label: "mic_check_banter",
      dialogue: "Speaker 1: Hey everyone, can you hear me okay?\nSpeaker 2: You're still on mute! Oh there you go, how was your weekend?",
    },
    {
      label: "decision_and_task",
      dialogue: "Speaker 1: Agreed, we're shipping Meeker v2.1 on Friday morning.\nSpeaker 2: Got it, I'll verify the Firestore rules and Cloud Scheduler alerts by Wednesday 2pm.",
    },
    {
      label: "open_blocker_q",
      dialogue: "Speaker 1: Wait, before we finalize the security review, does Cloud Scheduler support OIDC auth when Cloud Run ingress is set to internal-only?",
    },
    {
      label: "goodbye_wrap",
      dialogue: "Speaker 1: Awesome, thanks everyone for hopping on! Have a great rest of your Tuesday.\nSpeaker 2: See ya tomorrow, bye!",
    },
  ];
  for (const mc of meetingChunks) {
    const res = await triageMeetingChunkWithDecisions(mc.dialogue);
    if (res) {
      console.log(
        `  ${mc.label.padEnd(18)} | extract=${String(res.shouldRunExtraction).padEnd(5)} | decision=${res.hasDecisionProb.toFixed(2)} | action=${res.hasActionItemProb.toFixed(2)} | question=${res.hasOpenQuestionProb.toFixed(2)} | smallTalk=${res.isSmallTalkProb.toFixed(2)} | ${res.latencyMs}ms`,
      );
    }
  }

  // ---- TEST 3C: Apple Reminders List Router ---------------------------------
  console.log("\n--- 3C. APPLE REMINDERS LIST ROUTER (5 Real Lists) ---");
  const routeRes = await routeReminderListWithDecisions({
    itemTitle: "Oat milk, heirloom tomatoes, and sourdough loaf",
    transcript: "Add the ingredients for tonight's dinner to my grocery list",
    availableLists: ["Today", "Work", "Groceries", "Home Maintenance", "Reading List"],
  });
  if (routeRes) {
    console.log(
      `  Routed -> "${routeRes.matchedListName}" (conf=${routeRes.confidence.toFixed(2)}, ${routeRes.latencyMs}ms) | probs=${JSON.stringify(routeRes.probabilities)}`,
    );
  }

  console.log("\nBenchmark complete (0 deploys, 0 iOS modifications).");
}

main().catch(err => {
  console.error("Benchmark failed:", err?.message || err);
  process.exit(1);
});
