// PaperViz Engine — TypeScript port of Google Research's PaperVizAgent (PaperBanana, Apache-2.0)
// tailored natively for Meeker's Nano Banana 3 + Gemini Thinking stack across Infographics,
// White Paper Figures, and Tutorial Studio conceptual diagrams.
//
// 5-Role Closed-Loop Architecture:
//   1. Retriever  — matches communicative intent to a curated structural visual archetype
//   2. Planner    — translates raw source text into a faithful spatial blueprint
//   3. Stylist    — decoupled aesthetic governor (decluttering, whitespace, typography, palette)
//   4. Visualizer — renders via Nano Banana 3 (supports image-to-image refinement on rounds 2+)
//   5. Critic     — multi-round Vision QA rubric (faithfulness, readability, layout, aesthetics)
//                   that keeps the highest-scoring render and early-exits once publication-ready.
//
// Self-check: tsx src/services/paperviz-engine.ts
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import { cleanJsonString } from "../utils/server-utils";
import { withRetry } from "../utils/resilience";

const execFileAsync = promisify(execFile);
const RSVG_CONVERT_BIN = process.env.RSVG_CONVERT_PATH || "rsvg-convert";

// ---- 1. Reference Visual Archetype Library (Retriever) ---------------------

export type PaperVizArchetypeId =
  | "pipeline_flow"
  | "layered_architecture"
  | "comparison_matrix"
  | "cycle_feedback"
  | "biological_pathway"
  | "chemical_mechanism"
  | "physics_apparatus"
  | "timeline_causality"
  | "decision_tree"
  | "anatomical_cutaway"
  | "network_topology"
  | "infographic_dashboard";

export interface PaperVizArchetype {
  id: PaperVizArchetypeId;
  name: string;
  bestFor: string;
  layoutGrammar: string;
  stylistRules: string[];
  keywords: RegExp;
}

export const PAPERVIZ_ARCHETYPES: PaperVizArchetype[] = [
  {
    id: "biological_pathway",
    name: "Biological Pathway & Cellular Process",
    bestFor: "Cell division, DNA/RNA transcription, enzyme catalysis, physiological signaling, anatomy pathways.",
    layoutGrammar: "Left-to-right or compartmentalized cellular zones with soft membrane boundaries, clear numbered stages, bold clean directional arrows, and concise 1-3 word biochemical labels.",
    stylistRules: [
      "Use clean flat vector biological shapes (membranes, organelles, molecules) with soft tint fills and crisp darker outlines.",
      "Keep directional arrows unambiguous and non-crossing; separate cytoplasmic vs nuclear/extracellular zones clearly.",
      "Limit text strictly to essential biological terms and short stage labels (never full sentences).",
    ],
    keywords: /\b(cell|cellular|mitochondri\w*|chloroplast|glycolysis|phosphorylation|mitosis|meiosis|dna|rna|protein|enzyme|ribosome|photosynthesis|respiration|neuron|synapse|pathway|organelle|immune|hormone|gene|transcription|translation|biology|metabolism|atp|membrane)\b/i,
  },
  {
    id: "chemical_mechanism",
    name: "Chemical Mechanism & Molecular Structure",
    bestFor: "Reaction pathways, acid-base/redox steps, molecular geometry, phase diagrams, orbital interactions.",
    layoutGrammar: "Clean horizontal reaction progression with clearly drawn bonds, electron-movement curved arrows, reagent conditions above arrows, and crisp intermediate labels.",
    stylistRules: [
      "Render crisp chemical bonds, lone pairs/charges, and curved electron-flow arrows in distinct high-contrast accent ink.",
      "Keep generous blank white space around every structural formula so subscripts and charges remain razor-sharp.",
      "Never crowd reaction conditions onto bonds; align reagents cleanly above/below straight reaction arrows.",
    ],
    keywords: /\b(molecule|molecular|reaction|reagent|catalyst|bond|orbital|alkene|benzene|organic|chemistry|chemical|ion|redox|titration|enthalpy|gibbs|equilibrium|acid|base|polymer|stoichiometry|electron|atom)\b/i,
  },
  {
    id: "physics_apparatus",
    name: "Physics Apparatus, Optics & Circuit Schematic",
    bestFor: "Optics lenses/rays, electrical circuits, mechanical pulleys/inclines, thermodynamic engines, wave interference.",
    layoutGrammar: "Clean technical schematic with crisp geometric apparatus lines, color-coded vector/ray arrows, right-angle and angle indicators, and uncluttered symbolic labels.",
    stylistRules: [
      "Use crisp engineering-manual drafting lines with uniform stroke weight and clean contrast between apparatus and force/ray arrows.",
      "Keep optical rays, circuit wires, or force vectors straight and precisely connected to components with zero stray lines.",
      "Place symbolic labels neatly beside components with generous clearance—never overlapping wires or rays.",
    ],
    keywords: /\b(circuit|resistor|capacitor|inductor|voltage|current|lens|mirror|refraction|diffraction|prism|ray|optics|pulley|incline|pendulum|spring|magnetic|field|thermodynamic|piston|wave|interference|apparatus|schematic)\b/i,
  },
  {
    id: "layered_architecture",
    name: "Layered System Architecture",
    bestFor: "Software/OS stacks, hardware/compute layers, neural network blocks, cloud/security architectures.",
    layoutGrammar: "Clean horizontal stacked tiers or modular swimlanes with subtle rounded containers, crisp orthogonal data-flow connectors, and clear input-to-output progression.",
    stylistRules: [
      "Align module boxes onto a strict invisible grid with uniform padding, corner radii, and spacing.",
      "Use at most 3 distinct functional tint fills to separate layers; keep connectors strictly orthogonal with crisp arrowheads.",
      "Keep every box label to 2-4 words; place brief sub-labels below in muted ink rather than cramming prose inside boxes.",
    ],
    keywords: /\b(architecture|stack|kernel|memory|cache|cpu|gpu|layer|transformer|encoder|decoder|microservice|database|protocol|tcp|http|compiler|virtual machine|operating system|pipeline stage|cloud|server|client)\b/i,
  },
  {
    id: "cycle_feedback",
    name: "Closed-Loop Cycle & Feedback System",
    bestFor: "Economic cycles, biogeochemical loops, control systems, iterative algorithms, homeostasis.",
    layoutGrammar: "Balanced circular or 4-stage closed loop centered cleanly on the canvas with uniform curved directional arcs and concise stage cards around the perimeter.",
    stylistRules: [
      "Maintain exact radial symmetry and equal visual weight across stages so the loop reads effortlessly clockwise.",
      "Leave the center clean (either open whitespace or a single 2-3 word central hub title).",
      "Use distinct accent color to highlight any feedback trigger or regulatory brake.",
    ],
    keywords: /\b(cycle|loop|feedback|homeostasis|carbon cycle|water cycle|nitrogen cycle|krebs|citric acid|calvin|iterative|control loop|equilibrium loop|flywheel|virtuous|vicious)\b/i,
  },
  {
    id: "timeline_causality",
    name: "Chronological Timeline & Historical Causality",
    bestFor: "Historical eras, legislative/treaty sequences, technological evolutions, causal chains in humanities.",
    layoutGrammar: "Clean horizontal spine with evenly spaced date markers, alternating above/below milestone callouts, and subtle causal linking arrows.",
    stylistRules: [
      "Anchor every milestone cleanly to its date node on a crisp central axis; never let callout boxes overlap neighbors.",
      "Keep milestone titles bold and ultra-short (2-5 words) with at most one concise subtitle line.",
      "Use accent color sparingly to mark turning points or major causal inflection dates.",
    ],
    keywords: /\b(timeline|chronolog|century|era|war|treaty|act of|revolution|historical|history|evolution|milestone|decade|epoch|causes of|consequences|period|dynasty)\b/i,
  },
  {
    id: "comparison_matrix",
    name: "Side-by-Side Comparison & Contrast",
    bestFor: "Comparing two theories, algorithms, anatomical structures, economic models, or before/after states.",
    layoutGrammar: "Symmetric 2-column or 3-column structured contrast with matching horizontal comparison rows and clean visual icons/mini-diagrams per column.",
    stylistRules: [
      "Keep left and right panels strictly mirrored in alignment and proportion so differences pop immediately.",
      "Use two complementary accent colors (primary vs secondary) to distinguish the compared options consistently.",
      "Keep cell text ultra-concise (short phrases, never paragraphs).",
    ],
    keywords: /\b(compare|comparison|versus|vs\.?|contrast|difference between|trade-?off|pros and cons|before and after|mitosis vs|dna vs|bfs vs|dfs vs|tcp vs|udp)\b/i,
  },
  {
    id: "decision_tree",
    name: "Tree, Hierarchy & Taxonomy",
    bestFor: "Recursion trees, binary search trees, sorting splits, biological taxonomy, logic/decision branching.",
    layoutGrammar: "Top-down balanced hierarchical tree with crisp parent-child branches, labeled edge conditions (Yes/No, < / >), and clearly differentiated leaf nodes.",
    stylistRules: [
      "Maintain uniform horizontal spacing across sibling nodes at every depth level so branches never cross.",
      "Style root, internal, and leaf nodes with clear subtle visual hierarchy.",
      "Place branch condition labels beside edges with clean white halo clearance.",
    ],
    keywords: /\b(tree|recursion|binary|heap|trie|bst|taxonomy|classification|hierarchy|decision|branch|flowchart|parse tree|syntax tree|divide and conquer|mergesort|quicksort)\b/i,
  },
  {
    id: "anatomical_cutaway",
    name: "Labeled Cutaway & Structural Cross-Section",
    bestFor: "Hardware cutaways, geological strata, plant/organ cross-sections, architectural blueprints.",
    layoutGrammar: "Centered high-craft technical cutaway illustration with generous outer margins and crisp straight horizontal hairline leader lines pointing to aligned left/right callout labels.",
    stylistRules: [
      "Give the central cutaway 55-65% of the frame and reserve clean outer margins exclusively for aligned callouts.",
      "Use crisp straight horizontal/elbow leader lines with small terminal dots—never diagonal crisscrossing arrows.",
      "Keep callout labels strictly 1-3 words each, aligned cleanly on left and right columns.",
    ],
    keywords: /\b(cutaway|cross-?section|anatomy|anatomical|strata|mantle|core|heart|brain|leaf|organ|engine|reactor|telescope|camera|lens assembly|interior|structure of)\b/i,
  },
  {
    id: "network_topology",
    name: "Graph, State Machine & Network Map",
    bestFor: "Finite automata, graph algorithms (Dijkstra/BFS), supply chains, geopolitical alliances, food webs.",
    layoutGrammar: "Spacious node-and-edge layout with generously separated circular/pill nodes, clean curved/straight directed edges, and clear edge weights or state transition symbols.",
    stylistRules: [
      "Avoid edge crossings wherever planar layout is possible; space nodes widely so edge labels sit in open air.",
      "Mark start/accept states or highlighted shortest paths in bold primary accent ink.",
      "Keep node interiors limited to short identifiers (1-3 characters or 1-2 words).",
    ],
    keywords: /\b(graph|node|vertex|edge|dijkstra|automaton|finite state|fsm|state machine|network|topology|mesh|food web|ecosystem|alliance|routing|directed graph|dag)\b/i,
  },
  {
    id: "infographic_dashboard",
    name: "Editorial Multi-Panel Infographic",
    bestFor: "Executive 1-page posters, KPI overviews, research synthesis infographics.",
    layoutGrammar: "Clear editorial grid with bold top masthead, hero KPI callouts, 4-6 structured visual cards/panels with micro-charts/icons, generous margins, and clean bottom source line.",
    stylistRules: [
      "Preserve at least 25% open breathing room across gutters and margins so the poster feels editorial, never cramped.",
      "Establish unmistakable 3-tier typographic scale: bold masthead title -> big accent KPI numerals -> short crisp bullets.",
      "Verify every number, unit, percentage, and spelling verbatim against the source brief—zero invented numbers or garbled glyphs.",
    ],
    keywords: /\b(infographic|poster|dashboard|kpi|executive summary|one-?pager|key metrics|overview poster|at a glance)\b/i,
  },
  {
    id: "pipeline_flow",
    name: "Methodology & Process Pipeline",
    bestFor: "General step-by-step workflows, data/research pipelines, engineering processes, conceptual mechanisms.",
    layoutGrammar: "Clean left-to-right 3-to-5 stage horizontal flow (or 2-row serpentine) with bold stage numerals, iconic visual motifs inside each stage, and crisp directional connectors.",
    stylistRules: [
      "Align all stage cards on a single clean horizontal baseline with uniform heights, corner radii, and spacing.",
      "Use numbered stage badges (01, 02, 03...) in accent ink to anchor reading order immediately.",
      "Keep every stage label to 2-4 words and at most one ultra-short descriptor line.",
    ],
    keywords: /\b(pipeline|workflow|process|stage|method|framework|algorithm|step|mechanism|system|flow|model)\b/i,
  },
];

export function retrieveVisualArchetype(
  intent: string,
  context = "",
  preferredId?: PaperVizArchetypeId,
): PaperVizArchetype {
  if (preferredId) {
    const exact = PAPERVIZ_ARCHETYPES.find(a => a.id === preferredId);
    if (exact) return exact;
  }
  const combined = `${intent}\n${context.slice(0, 1_500)}`;
  // Score every archetype by keyword match count; intent matches weigh 3x context matches
  let best = PAPERVIZ_ARCHETYPES[PAPERVIZ_ARCHETYPES.length - 1]; // pipeline_flow default
  let bestScore = 0;

  for (const arch of PAPERVIZ_ARCHETYPES) {
    const globalRe = new RegExp(arch.keywords.source, "gi");
    const intentHits = (intent.match(globalRe) || []).length;
    const contextHits = (combined.match(globalRe) || []).length;
    const score = intentHits * 3 + contextHits;
    if (score > bestScore) {
      bestScore = score;
      best = arch;
    }
  }
  return best;
}

// ---- 2. Palette & Blueprint Interfaces -------------------------------------

export interface PaperVizPalette {
  canvasHex: string;
  surfaceHex?: string;
  inkHex: string;
  accentHex: string;
  secondaryHex: string;
  mutedHex?: string;
  isDark?: boolean;
  styleName?: string;
}

export interface PaperVizBlueprint {
  archetypeId: PaperVizArchetypeId;
  spatialLayout: string;
  elements: Array<{ id: string; label: string; visualMotif: string; zone: string }>;
  connections: Array<{ from: string; to: string; label?: string; style?: string }>;
  verifiedLabels: string[];
  negativeConstraints: string[];
}

export interface PaperVizCriticRubric {
  faithfulness: number; // 0-25
  readability: number;  // 0-25
  layout: number;       // 0-25
  aesthetics: number;   // 0-25
}

export interface PaperVizCriticResult {
  pass: boolean;
  score: number; // 0-100
  rubric: PaperVizCriticRubric;
  defects: string[];
  refinementInstructions?: string;
}

export interface PaperVizRenderCandidate {
  data: Buffer;
  mimeType: string;
  model: string;
}

export type PaperVizRenderFn = (params: {
  prompt: string;
  round: number;
  referenceImage?: { data: Buffer; mimeType: string };
}) => Promise<PaperVizRenderCandidate>;

export interface PaperVizPipelineResult {
  data: Buffer;
  mimeType: string;
  model: string;
  archetypeId: PaperVizArchetypeId;
  styledPrompt: string;
  roundsExecuted: number;
  finalScore: number;
  passedCritic: boolean;
  critiqueHistory: PaperVizCriticResult[];
}

// ---- 3. Planner Agent (Source Text -> Structured Visual Blueprint) ---------

export async function planPaperVizBlueprint(opts: {
  ai: GoogleGenAI;
  title: string;
  communicativeIntent: string;
  sourceContext: string;
  archetype: PaperVizArchetype;
  targetAudience?: string;
  model: string;
}): Promise<PaperVizBlueprint> {
  const { ai, title, communicativeIntent, sourceContext, archetype, targetAudience, model } = opts;

  const prompt = [
    "You are the Planner Agent in an academic publication visualization pipeline (PaperVizAgent).",
    `Selected Structural Archetype: ${archetype.name} (${archetype.id})`,
    `Archetype Layout Grammar: ${archetype.layoutGrammar}`,
    targetAudience ? `Target Audience: ${targetAudience}` : "",
    "",
    `FIGURE TITLE: ${title}`,
    `COMMUNICATIVE INTENT: ${communicativeIntent}`,
    "",
    "VERIFIED SOURCE CONTEXT:",
    sourceContext.slice(0, 6_000),
    "",
    "Translate the source context into a crisp, faithful visual diagram blueprint.",
    "STRICT RULES:",
    "1. Include 3 to 8 concrete visual elements—never overcrowd.",
    "2. Keep every element label ultra-short (1-4 words max) and 100% faithful to verified terminology/values in the source.",
    "3. Specify exact spatial zones (e.g. 'left-top', 'center', 'right-bottom', 'tier-1') and clear directional connections.",
    "4. List all exact short text strings that MUST be spelled verbatim in `verifiedLabels`.",
    "",
    "Return ONLY valid JSON:",
    `{
  "spatialLayout": "1-2 sentence precise spatial composition description",
  "elements": [{"id": "e1", "label": "Short Label", "visualMotif": "Concrete clean vector illustration motif", "zone": "left"}],
  "connections": [{"from": "e1", "to": "e2", "label": "optional 1-2 word arrow label", "style": "solid arrow"}],
  "verifiedLabels": ["Exact Label 1", "Exact Label 2"],
  "negativeConstraints": ["No overlapping text", "No invented statistics"]
}`,
  ].filter(Boolean).join("\n");

  try {
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model,
          contents: prompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 2_048,
          },
        }),
      { maxAttempts: 2, baseDelayMs: 500, maxDelayMs: 2_500, timeoutMs: 35_000, label: "paperviz-planner" },
    );
    const raw = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
    const elements = Array.isArray(raw.elements)
      ? raw.elements
          .filter((e: any) => e && typeof e.label === "string" && e.label.trim())
          .slice(0, 10)
          .map((e: any, idx: number) => ({
            id: String(e.id || `e${idx + 1}`).slice(0, 24),
            label: String(e.label).trim().slice(0, 60),
            visualMotif: String(e.visualMotif || "clean vector box").trim().slice(0, 140),
            zone: String(e.zone || `zone-${idx + 1}`).trim().slice(0, 40),
          }))
      : [];
    const connections = Array.isArray(raw.connections)
      ? raw.connections
          .filter((c: any) => c && c.from && c.to)
          .slice(0, 14)
          .map((c: any) => ({
            from: String(c.from).slice(0, 24),
            to: String(c.to).slice(0, 24),
            ...(c.label ? { label: String(c.label).trim().slice(0, 40) } : {}),
            ...(c.style ? { style: String(c.style).trim().slice(0, 32) } : {}),
          }))
      : [];
    const verifiedLabels = Array.isArray(raw.verifiedLabels)
      ? raw.verifiedLabels.map((s: any) => String(s || "").trim()).filter(Boolean).slice(0, 16)
      : elements.map(e => e.label);
    const negativeConstraints = Array.isArray(raw.negativeConstraints)
      ? raw.negativeConstraints.map((s: any) => String(s || "").trim()).filter(Boolean).slice(0, 8)
      : [];

    if (elements.length > 0) {
      return {
        archetypeId: archetype.id,
        spatialLayout: String(raw.spatialLayout || archetype.layoutGrammar).trim().slice(0, 500),
        elements,
        connections,
        verifiedLabels,
        negativeConstraints,
      };
    }
  } catch (err: any) {
    console.warn(`[paperviz] Planner fallback for "${title}":`, String(err?.message || err).slice(0, 140));
  }

  return {
    archetypeId: archetype.id,
    spatialLayout: archetype.layoutGrammar,
    elements: [{ id: "e1", label: title.slice(0, 48), visualMotif: communicativeIntent.slice(0, 140), zone: "center" }],
    connections: [],
    verifiedLabels: [title.slice(0, 48)],
    negativeConstraints: ["No overlapping labels", "No garbled text", "No watermark"],
  };
}

// ---- 4. Stylist Agent (Decoupled Aesthetic & Decluttering Governor) --------

export function buildDeterministicStyledPrompt(opts: {
  title: string;
  communicativeIntent: string;
  archetype: PaperVizArchetype;
  palette: PaperVizPalette;
  surfaceRule: string;
  blueprint?: PaperVizBlueprint;
  draftPrompt?: string;
}): string {
  const { title, communicativeIntent, archetype, palette, surfaceRule, blueprint, draftPrompt } = opts;
  const parts: string[] = [];

  if (draftPrompt && draftPrompt.trim()) {
    parts.push(draftPrompt.trim());
  } else {
    parts.push(`Publication-grade ${archetype.name.toLowerCase()} illustrating "${title}": ${communicativeIntent}`);
  }

  if (blueprint) {
    parts.push(`SPATIAL COMPOSITION (${archetype.name}): ${blueprint.spatialLayout}`);
    if (blueprint.elements.length > 0) {
      parts.push(
        `KEY ELEMENTS:\n${blueprint.elements.map(e => `- [${e.zone}] "${e.label}": ${e.visualMotif}`).join("\n")}`,
      );
    }
    if (blueprint.connections.length > 0) {
      parts.push(
        `CONNECTIONS:\n${blueprint.connections.map(c => `- ${c.from} -> ${c.to}${c.label ? ` ("${c.label}")` : ""}${c.style ? ` [${c.style}]` : ""}`).join("\n")}`,
      );
    }
    if (blueprint.verifiedLabels.length > 0) {
      parts.push(`EXACT VERIFIED LABELS (spell verbatim, crisp sans-serif): ${blueprint.verifiedLabels.join(" | ")}`);
    }
  }

  parts.push(
    [
      "PAPERVIZ STYLIST GUIDELINES:",
      `- Visual archetype discipline: ${archetype.stylistRules.join(" ")}`,
      `- Strict palette harmony: canvas ${palette.canvasHex}, primary ink ${palette.inkHex}, primary accent ${palette.accentHex}, secondary accent ${palette.secondaryHex}${palette.surfaceHex ? `, soft fill ${palette.surfaceHex}` : ""}${palette.styleName ? ` (${palette.styleName})` : ""}.`,
      `- Surface rule: ${surfaceRule}`,
      "- Maintain >= 25% clean breathing whitespace; zero overlapping labels, zero clipped margins, zero garbled glyphs, zero watermarks or AI signatures.",
    ].join("\n"),
  );

  return parts.join("\n\n");
}

export async function stylePaperVizPrompt(opts: {
  ai: GoogleGenAI;
  title: string;
  communicativeIntent: string;
  archetype: PaperVizArchetype;
  palette: PaperVizPalette;
  surfaceRule: string;
  aspectRatio: string;
  blueprint?: PaperVizBlueprint;
  draftPrompt?: string;
  model: string;
}): Promise<string> {
  const deterministicBase = buildDeterministicStyledPrompt(opts);
  const { ai, title, archetype, palette, surfaceRule, aspectRatio, blueprint, draftPrompt, model } = opts;

  const stylistPrompt = [
    "You are the Stylist Agent in a publication illustration pipeline (PaperVizAgent).",
    "Your SOLE job is aesthetic elevation, visual hierarchy, clutter reduction, and print-grade clarity — while PRESERVING EVERY verified fact, number, label, and connection verbatim.",
    "",
    `TARGET ASPECT RATIO: ${aspectRatio}`,
    `ARCHETYPE: ${archetype.name}`,
    `ARCHETYPE RULES:\n${archetype.stylistRules.map(r => `- ${r}`).join("\n")}`,
    `COLOR SYSTEM: canvas ${palette.canvasHex} (${palette.isDark ? "dark mode" : "light editorial"}), primary ink ${palette.inkHex}, primary accent ${palette.accentHex}, secondary accent ${palette.secondaryHex}${palette.surfaceHex ? `, surface ${palette.surfaceHex}` : ""}.`,
    `SURFACE REQUIREMENT: ${surfaceRule}`,
    "",
    blueprint ? `STRUCTURED BLUEPRINT:\n${JSON.stringify(blueprint)}` : "",
    draftPrompt ? `DRAFT RENDER BRIEF:\n${draftPrompt.slice(0, 6_000)}` : `TITLE & INTENT: ${title} — ${opts.communicativeIntent}`,
    "",
    "Rewrite this into ONE razor-sharp, decluttered, publication-ready art-direction prompt for Nano Banana 3.",
    "STRICT CONSTRAINTS:",
    "1. Preserve ALL verified numbers, percentages, exact terms, and source citations—NEVER alter or fabricate any number.",
    "2. Prune visual clutter: limit boxes/zones, mandate generous margins and >= 25% whitespace, crisp typography hierarchy, and non-crossing connectors.",
    "3. Explicitly forbid overlapping text, clipped edges, gibberish words, watermarks, or extra decorative junk.",
    "4. Return ONLY valid JSON: { \"styledPrompt\": \"...\" }",
  ].filter(Boolean).join("\n");

  try {
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model,
          contents: stylistPrompt,
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 2_400,
          },
        }),
      { maxAttempts: 1, baseDelayMs: 400, maxDelayMs: 1_500, timeoutMs: 25_000, label: "paperviz-stylist" },
    );
    const parsed = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
    const refined = typeof parsed.styledPrompt === "string" ? parsed.styledPrompt.trim() : "";
    if (refined.length >= 120) {
      return `${refined}\n\nSURFACE & QUALITY LOCK: ${surfaceRule}`;
    }
  } catch (err: any) {
    console.warn(`[paperviz] Stylist pass fallback for "${title}":`, String(err?.message || err).slice(0, 120));
  }

  return deterministicBase;
}

// ---- 5. Critic Agent (Multi-Round Vision QA Rubric) ------------------------

export async function critiquePaperVizImage(opts: {
  ai: GoogleGenAI;
  imageData: Buffer;
  imageMimeType: string;
  title: string;
  communicativeIntent: string;
  verifiedLabels?: string[];
  verifiedFacts?: string[];
  surfaceRule: string;
  mode: "infographic" | "diagram" | "tutorial_diagram" | "cover";
  model: string;
}): Promise<PaperVizCriticResult> {
  const {
    ai,
    imageData,
    imageMimeType,
    title,
    communicativeIntent,
    verifiedLabels,
    verifiedFacts,
    surfaceRule,
    mode,
    model,
  } = opts;

  const modeChecklist =
    mode === "infographic"
      ? [
          "- Check EVERY rendered headline, KPI number, stat unit, bullet word, and footer citation for typos, duplicated letters, or garbled text.",
          "- Verify all numbers match the Verified Facts list—flag any hallucinated or garbled statistic as a critical defect.",
          "- Check section alignment, whitespace balance, text-over-background contrast, and ensure no text clips against the canvas edges.",
        ]
      : mode === "cover"
        ? [
            "- Covers and zero-text editorial/cutout illustrations MUST contain ZERO text, letters, numbers, captions, or watermarks.",
            "- Verify rich editorial art direction with clean focal composition and no accidental card borders or mismatched white/beige background boxes.",
            `- Verify surface & background compliance: ${surfaceRule}`,
          ]
        : [
            "- Check EVERY rendered diagram label, formula symbol, and arrow direction for spelling, legibility, and scientific/logical accuracy.",
            "- Flag any crossing/broken arrows, overlapping labels, clipped boxes, or muddy contrast.",
            `- Verify surface compliance: ${surfaceRule}`,
          ];

  const criticPrompt = [
    "You are the Vision Critic Agent in a PaperVizAgent closed-loop publication QA pipeline.",
    `Inspect the rendered ${mode.replace("_", " ")} image rigorously against the specification below.`,
    "",
    `TITLE: ${title}`,
    `COMMUNICATIVE INTENT: ${communicativeIntent}`,
    verifiedLabels && verifiedLabels.length > 0 ? `EXPECTED VERIFIED LABELS: ${verifiedLabels.slice(0, 20).join(" | ")}` : "",
    verifiedFacts && verifiedFacts.length > 0 ? `VERIFIED FACTS / NUMBERS:\n${verifiedFacts.slice(0, 16).join("\n")}` : "",
    "",
    "INSPECTION CHECKLIST:",
    ...modeChecklist,
    "",
    "Score each dimension strictly from 0 to 25 (total 0-100):",
    "- faithfulness (0-25): factual/scientific accuracy, exact numbers, correct arrow/flow logic",
    "- readability (0-25): zero misspelled/garbled text, sharp typography, strong foreground/background contrast",
    "- layout (0-25): zero overlapping labels, zero clipped edges, clean alignment and whitespace",
    "- aesthetics (0-25): publication-grade finish, palette harmony, zero clutter/artifacts",
    "",
    "Return ONLY valid JSON:",
    `{
  "pass": true,
  "rubric": { "faithfulness": 23, "readability": 24, "layout": 23, "aesthetics": 22 },
  "defects": ["concise concrete defect if any"],
  "refinementInstructions": "If pass is false or score < 88, write ONE surgical image-editing instruction targeting ONLY the exact defects to fix while explicitly preserving everything that already looks sharp and accurate."
}`,
  ].filter(Boolean).join("\n");

  try {
    const res = await withRetry(
      () =>
        ai.models.generateContent({
          model,
          contents: [
            {
              inlineData: {
                mimeType: imageMimeType || "image/png",
                data: imageData.toString("base64"),
              },
            },
            { text: criticPrompt },
          ],
          config: {
            responseMimeType: "application/json",
            thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
            maxOutputTokens: 1_200,
          },
        }),
      { maxAttempts: 1, baseDelayMs: 400, maxDelayMs: 1_200, timeoutMs: 28_000, label: "paperviz-critic" },
    );

    const parsed = JSON.parse(cleanJsonString(res.text || "{}")) as Record<string, any>;
    const r = (parsed.rubric && typeof parsed.rubric === "object") ? parsed.rubric : {};
    const clamp25 = (v: unknown, fallback: number) => {
      const n = Number(v);
      return Number.isFinite(n) ? Math.max(0, Math.min(25, Math.round(n))) : fallback;
    };
    const rubric: PaperVizCriticRubric = {
      faithfulness: clamp25(r.faithfulness, 21),
      readability: clamp25(r.readability, 21),
      layout: clamp25(r.layout, 21),
      aesthetics: clamp25(r.aesthetics, 21),
    };
    const score = rubric.faithfulness + rubric.readability + rubric.layout + rubric.aesthetics;
    const defects = Array.isArray(parsed.defects)
      ? parsed.defects.map((d: any) => String(d || "").trim()).filter(Boolean).slice(0, 8)
      : [];
    const refinementInstructions = typeof parsed.refinementInstructions === "string" && parsed.refinementInstructions.trim()
      ? parsed.refinementInstructions.trim().slice(0, 1_400)
      : undefined;
    const pass = Boolean(parsed.pass !== false && score >= 82 && rubric.readability >= 18 && rubric.faithfulness >= 18);

    return {
      pass,
      score,
      rubric,
      defects,
      ...(refinementInstructions ? { refinementInstructions } : {}),
    };
  } catch (err: any) {
    console.warn(`[paperviz] Vision Critic fail-open for "${title}":`, String(err?.message || err).slice(0, 140));
    return {
      pass: true,
      score: 85,
      rubric: { faithfulness: 22, readability: 21, layout: 21, aesthetics: 21 },
      defects: [],
    };
  }
}

// ---- 6. Full Closed-Loop PaperViz Orchestrator -----------------------------

export async function runPaperVizPipeline(opts: {
  ai?: GoogleGenAI;
  title: string;
  communicativeIntent: string;
  sourceContext?: string;
  draftPrompt?: string;
  preferredArchetypeId?: PaperVizArchetypeId;
  palette: PaperVizPalette;
  surfaceRule: string;
  aspectRatio: string;
  mode: "infographic" | "diagram" | "tutorial_diagram" | "cover";
  verifiedLabels?: string[];
  verifiedFacts?: string[];
  targetAudience?: string;
  /** Run Planner Agent from sourceContext before Stylist (default true when draftPrompt is absent). */
  runPlanner?: boolean;
  /** Run LLM Stylist decluttering pass (default true for non-cover visuals). */
  runStylist?: boolean;
  /** Maximum closed-loop Critic refinement rounds (default 2, max 3). */
  maxCriticRounds?: number;
  /** Minimum score to early-exit without additional refinement rounds (default 88). */
  earlyStopScore?: number;
  fastModel?: string;
  renderImage: PaperVizRenderFn;
  /** Optional custom critic override (primarily for deterministic unit testing). */
  critiqueOverride?: (candidate: PaperVizRenderCandidate, round: number) => Promise<PaperVizCriticResult>;
  onStage?: (stageLabel: string, round: number, totalRounds: number) => Promise<void> | void;
}): Promise<PaperVizPipelineResult> {
  const {
    ai,
    title,
    communicativeIntent,
    sourceContext = "",
    draftPrompt,
    preferredArchetypeId,
    palette,
    surfaceRule,
    aspectRatio,
    mode,
    verifiedFacts,
    targetAudience,
    renderImage,
    critiqueOverride,
    onStage,
  } = opts;
  const fastModel = opts.fastModel || process.env.GEMINI_MODEL || "gemini-4-hydrogen";
  const maxRounds = Math.max(1, Math.min(3, opts.maxCriticRounds ?? 2));
  const earlyStopScore = opts.earlyStopScore ?? 88;

  // Stage 1: Retriever Agent
  const archetype = retrieveVisualArchetype(communicativeIntent || title, sourceContext, preferredArchetypeId);

  // Stage 2: Optional Planner Agent
  let blueprint: PaperVizBlueprint | undefined;
  const shouldPlan = opts.runPlanner ?? (!draftPrompt && Boolean(ai));
  if (shouldPlan && ai) {
    if (onStage) await onStage(`Planning ${archetype.name.toLowerCase()} layout...`, 0, maxRounds);
    blueprint = await planPaperVizBlueprint({
      ai,
      title,
      communicativeIntent,
      sourceContext: sourceContext || communicativeIntent,
      archetype,
      targetAudience,
      model: fastModel,
    });
  }

  const mergedLabels = Array.from(
    new Set([
      ...(opts.verifiedLabels || []),
      ...(blueprint?.verifiedLabels || []),
    ]),
  ).slice(0, 20);

  // Stage 3: Stylist Agent (decoupled aesthetic decluttering pass)
  const shouldStyle = opts.runStylist ?? (mode !== "cover" && Boolean(ai));
  let styledPrompt: string;
  if (shouldStyle && ai) {
    if (onStage) await onStage("Applying visual Stylist decluttering & typography rules...", 0, maxRounds);
    styledPrompt = await stylePaperVizPrompt({
      ai,
      title,
      communicativeIntent,
      archetype,
      palette,
      surfaceRule,
      aspectRatio,
      blueprint,
      draftPrompt,
      model: fastModel,
    });
  } else {
    styledPrompt = buildDeterministicStyledPrompt({
      title,
      communicativeIntent,
      archetype,
      palette,
      surfaceRule,
      blueprint,
      draftPrompt,
    });
  }

  // Stage 4 <-> Stage 5: Visualizer <-> Multi-Round Critic Closed Loop
  let bestCandidate: PaperVizRenderCandidate | null = null;
  let bestCritique: PaperVizCriticResult | null = null;
  const critiqueHistory: PaperVizCriticResult[] = [];
  let currentPrompt = styledPrompt;
  let previousCandidate: PaperVizRenderCandidate | undefined;

  for (let round = 1; round <= maxRounds; round++) {
    if (onStage) {
      await onStage(
        round === 1
          ? "Rendering high-resolution visual..."
          : `Refining visual with Vision Critic (round ${round}/${maxRounds})...`,
        round,
        maxRounds,
      );
    }

    let candidate: PaperVizRenderCandidate;
    try {
      candidate = await renderImage({
        prompt: currentPrompt,
        round,
        referenceImage: round > 1 && previousCandidate
          ? { data: previousCandidate.data, mimeType: previousCandidate.mimeType }
          : undefined,
      });
    } catch (renderErr: any) {
      // If a refinement round fails after Round 1 already succeeded, cleanly keep our best render!
      if (bestCandidate) {
        console.warn(`[paperviz] Round ${round} render failed; keeping best earlier render:`, String(renderErr?.message || renderErr).slice(0, 140));
        break;
      }
      throw renderErr;
    }

    let critique: PaperVizCriticResult;
    if (critiqueOverride) {
      critique = await critiqueOverride(candidate, round);
    } else if (ai) {
      if (onStage) await onStage(`Vision Critic inspecting quality (round ${round}/${maxRounds})...`, round, maxRounds);
      critique = await critiquePaperVizImage({
        ai,
        imageData: candidate.data,
        imageMimeType: candidate.mimeType,
        title,
        communicativeIntent,
        verifiedLabels: mergedLabels,
        verifiedFacts,
        surfaceRule,
        mode,
        model: fastModel,
      });
    } else {
      critique = {
        pass: true,
        score: 88,
        rubric: { faithfulness: 22, readability: 22, layout: 22, aesthetics: 22 },
        defects: [],
      };
    }

    critiqueHistory.push(critique);

    // Monotonic quality retention: only promote candidate if it beats (or ties & passes) our best so far
    if (
      !bestCandidate
      || !bestCritique
      || critique.score > bestCritique.score
      || (critique.score === bestCritique.score && critique.pass && !bestCritique.pass)
    ) {
      bestCandidate = candidate;
      bestCritique = critique;
    }

    previousCandidate = candidate;

    // Early exit once publication-ready!
    if (critique.pass && critique.score >= earlyStopScore) {
      break;
    }

    // Prepare targeted image-to-image refinement prompt for next round
    if (round < maxRounds) {
      const defectList = critique.defects.length > 0
        ? `SPECIFIC DEFECTS TO FIX:\n${critique.defects.map(d => `- ${d}`).join("\n")}`
        : "";
      const fixDirectives = critique.refinementInstructions
        || "Sharpen all text labels so spelling is 100% crisp, remove any overlapping elements, increase clean whitespace, and enforce exact factual fidelity.";
      currentPrompt = [
        `SURGICAL VISUAL REFINEMENT (Round ${round + 1}) based on the attached image:`,
        fixDirectives,
        defectList,
        `PRESERVE everything that is already accurate, well-aligned, and sharp. Enforce surface rule: ${surfaceRule}`,
        mergedLabels.length > 0 ? `EXACT VERIFIED LABELS: ${mergedLabels.join(" | ")}` : "",
      ].filter(Boolean).join("\n\n");
    }
  }

  if (!bestCandidate || !bestCritique) {
    throw new Error(`PaperViz pipeline produced no visual for "${title}"`);
  }

  return {
    data: bestCandidate.data,
    mimeType: bestCandidate.mimeType,
    model: bestCandidate.model,
    archetypeId: archetype.id,
    styledPrompt,
    roundsExecuted: critiqueHistory.length,
    finalScore: bestCritique.score,
    passedCritic: bestCritique.pass,
    critiqueHistory,
  };
}

// ---- 7. Optional Deterministic SVG Plot Raster Vision QA -------------------

export async function rasterizeSvgForVisionQA(svg: string, widthPx = 960): Promise<Buffer | null> {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), "meeker-pvqa-"));
  const inPath = path.join(tmpDir, "plot.svg");
  const outPath = path.join(tmpDir, "plot.png");
  try {
    await fs.writeFile(inPath, svg, "utf8");
    await execFileAsync(RSVG_CONVERT_BIN, ["-w", String(widthPx), "-o", outPath, inPath], { timeout: 10_000 });
    const png = await fs.readFile(outPath);
    return png.byteLength > 64 ? png : null;
  } catch {
    return null;
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

export async function auditDeterministicPlotSvg(opts: {
  ai: GoogleGenAI;
  svg: string;
  title: string;
  communicativeIntent: string;
  model?: string;
}): Promise<PaperVizCriticResult | null> {
  const png = await rasterizeSvgForVisionQA(opts.svg);
  if (!png) return null;
  return critiquePaperVizImage({
    ai: opts.ai,
    imageData: png,
    imageMimeType: "image/png",
    title: opts.title,
    communicativeIntent: opts.communicativeIntent,
    surfaceRule: "Crisp white coordinate grid with zero overlapping point labels, axis labels, or clipped legends.",
    mode: "tutorial_diagram",
    model: opts.model || process.env.GEMINI_MODEL || "gemini-4-hydrogen",
  });
}

// ---- 8. Offline Self-Check -------------------------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  (async () => {
    // 1. Retriever structural archetype matching across disciplines
    assert.equal(retrieveVisualArchetype("Mitosis and DNA replication phases in eukaryotic cells").id, "biological_pathway");
    assert.equal(retrieveVisualArchetype("SN2 nucleophilic substitution reaction mechanism with curved electron arrows").id, "chemical_mechanism");
    assert.equal(retrieveVisualArchetype("Ray diagram for a converging convex lens and focal length").id, "physics_apparatus");
    assert.equal(retrieveVisualArchetype("Virtual memory page table and TLB cache architecture").id, "layered_architecture");
    assert.equal(retrieveVisualArchetype("Timeline of the Factory Act of 1833 and parliamentary labor reforms").id, "timeline_causality");
    assert.equal(retrieveVisualArchetype("Compare BFS vs DFS traversal trade-offs").id, "comparison_matrix");
    assert.equal(retrieveVisualArchetype("Executive KPI one-pager dashboard poster").id, "infographic_dashboard");

    // 2. Closed-loop Critic early-stop when Round 1 already achieves publication quality (>= 88)
    let renderCallsEarly = 0;
    const earlyRes = await runPaperVizPipeline({
      title: "Cell Respiration Overview",
      communicativeIntent: "Show glycolysis, Krebs cycle, and oxidative phosphorylation in mitochondria",
      palette: { canvasHex: "#FFFFFF", inkHex: "#213743", accentHex: "#176D73", secondaryHex: "#B45309" },
      surfaceRule: "Pure #FFFFFF paper background.",
      aspectRatio: "3:2",
      mode: "tutorial_diagram",
      maxCriticRounds: 3,
      runPlanner: false,
      runStylist: false,
      renderImage: async ({ round }) => {
        renderCallsEarly++;
        return { data: Buffer.from(`img-r${round}`), mimeType: "image/png", model: "nano-banana-3-mock" };
      },
      critiqueOverride: async () => ({
        pass: true,
        score: 94,
        rubric: { faithfulness: 24, readability: 24, layout: 23, aesthetics: 23 },
        defects: [],
      }),
    });
    assert.equal(renderCallsEarly, 1, "Pipeline must early-exit after Round 1 when score >= 88");
    assert.equal(earlyRes.archetypeId, "biological_pathway");
    assert.equal(earlyRes.finalScore, 94);

    // 3. Monotonic quality retention: if Round 1 fails (72), Round 2 improves (91) -> picks Round 2 and sends referenceImage!
    const receivedRefs: boolean[] = [];
    const improvedRes = await runPaperVizPipeline({
      title: "4K Market Infographic",
      communicativeIntent: "Executive KPI dashboard comparing AI adoption metrics",
      draftPrompt: "Render a 4K infographic comparing AI adoption.",
      palette: { canvasHex: "#FFFFFF", inkHex: "#111827", accentHex: "#1D4ED8", secondaryHex: "#0891B2" },
      surfaceRule: "Crisp 4K editorial poster.",
      aspectRatio: "3:4",
      mode: "infographic",
      maxCriticRounds: 2,
      runPlanner: false,
      runStylist: false,
      renderImage: async ({ round, referenceImage }) => {
        receivedRefs.push(Boolean(referenceImage));
        return { data: Buffer.from(`poster-r${round}`), mimeType: "image/png", model: "nano-banana-3-mock" };
      },
      critiqueOverride: async (_cand, round) =>
        round === 1
          ? {
              pass: false,
              score: 72,
              rubric: { faithfulness: 20, readability: 15, layout: 18, aesthetics: 19 },
              defects: ["Typo in KPI stat header"],
              refinementInstructions: "Fix spelling of 'Adoption' in Section 2 header.",
            }
          : {
              pass: true,
              score: 91,
              rubric: { faithfulness: 23, readability: 23, layout: 23, aesthetics: 22 },
              defects: [],
            },
    });
    assert.deepEqual(receivedRefs, [false, true], "Round 2 must pass Round 1 image as referenceImage for surgical editing");
    assert.equal(improvedRes.data.toString("utf8"), "poster-r2", "Higher-scoring Round 2 render must be selected");
    assert.equal(improvedRes.roundsExecuted, 2);

    // 4. Regression protection: if Round 2 scores LOWER than Round 1 (83 -> 76), keep Round 1!
    const regressionRes = await runPaperVizPipeline({
      title: "TCP Handshake Diagram",
      communicativeIntent: "Layered network protocol handshake between client and server",
      palette: { canvasHex: "#FFFFFF", inkHex: "#0F172A", accentHex: "#176D73", secondaryHex: "#D97706" },
      surfaceRule: "Pure #FFFFFF paper background.",
      aspectRatio: "3:2",
      mode: "diagram",
      maxCriticRounds: 2,
      runPlanner: false,
      runStylist: false,
      renderImage: async ({ round }) => ({
        data: Buffer.from(`tcp-r${round}`),
        mimeType: "image/png",
        model: "nano-banana-3-mock",
      }),
      critiqueOverride: async (_cand, round) =>
        round === 1
          ? { pass: true, score: 84, rubric: { faithfulness: 22, readability: 21, layout: 21, aesthetics: 20 }, defects: ["Minor margin tightness"] }
          : { pass: false, score: 76, rubric: { faithfulness: 20, readability: 17, layout: 20, aesthetics: 19 }, defects: ["Blurred ACK label"] },
    });
    assert.equal(regressionRes.data.toString("utf8"), "tcp-r1", "Pipeline must never regress to a lower-scoring round");
    assert.equal(regressionRes.finalScore, 84);

    console.log("paperviz-engine self-check ✓");
  })().catch(err => {
    console.error(err);
    process.exit(1);
  });
}
