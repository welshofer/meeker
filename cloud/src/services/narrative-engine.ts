// Presentation Narrative Engine for Meeker v2.3.0
// Powers Meeker's native editable Google Slides API renderer with:
//   1. 13 Canonical Narrative Arcs with intensity & emotional valence curves
//   2. 7 Audience Personas × 3 Presentation Goals (Inform / Persuade / Inspire)
//   3. Fast Gemini Arc Selector + Deterministic Heuristic Fallback
//   4. Deterministic Beat Allocator with mild end-bias
//   5. Waterfill Markdown Section Budgeter (never chops off Conclusions / Mitigations / Roadmaps)
//   6. Editorial Standards (Audience Copy, Narrative Visual Support, Definition Fidelity, 6 Dimensions)
//      + Deterministic Audience-Copy Leak Detector
//   7. Deterministic Numeric Grounding Gate, Layout Variety Shaper, & Timing/Health Diagnostics
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { ThinkingLevel, type GoogleGenAI } from "@google/genai";
import type { SlideDeckMode } from "../types";
import { cleanJsonString } from "../utils/server-utils";
import { WHITEPAPER_FAST_MODEL } from "./whitepaper";
import type {
  SlideBullet,
  SlideLayoutKind,
  SlideMetric,
  SlidePillar,
  SlideProcessStep,
  SlideSpec,
} from "./slides-studio";

// ---- 1. Core Narrative Types -----------------------------------------------

export type PresentationGoal = "inform" | "persuade" | "inspire";

export type AudiencePersonaId =
  | "executives"
  | "investors"
  | "government"
  | "customers"
  | "colleagues"
  | "students_educators"
  | "technical_experts";

export type NarrativeArcId =
  | "learning_journey"
  | "data_storytelling"
  | "problem_solution"
  | "what_is_what_could_be"
  | "the_reveal"
  | "case_study"
  | "parl"
  | "roadmap_future_state"
  | "conflict_struggle_resolution"
  | "converging_ideas"
  | "three_act"
  | "heros_journey"
  | "heros_journey_change";

export type NarrativeValence = "negative" | "neutral" | "positive";

export interface NarrativeBeat {
  name: string;
  purpose: string;
  targetIntensity: number; // 0.0 – 1.0
  targetValence: NarrativeValence;
}

export interface CanonicalNarrativeArc {
  id: NarrativeArcId;
  name: string;
  premise: string;
  bestForGoals: PresentationGoal[];
  bestForAudiences: AudiencePersonaId[];
  beats: NarrativeBeat[];
  llmHint: string;
}

// ---- 2. 13 Canonical Narrative Arcs ----------------------------------------

export const CANONICAL_ARCS: readonly CanonicalNarrativeArc[] = [
  {
    id: "learning_journey",
    name: "Learning Journey",
    premise: "Reduce cognitive load by layering foundational concepts, concrete applications, nuance, and real-world transfer.",
    bestForGoals: ["inform", "inspire"],
    bestForAudiences: ["students_educators", "colleagues", "technical_experts", "customers"],
    beats: [
      {
        name: "Orientation",
        purpose: "Establish what the audience will understand and why it matters right now.",
        targetIntensity: 0.35,
        targetValence: "neutral",
      },
      {
        name: "Foundations",
        purpose: "Explain core mechanisms, baseline definitions, and driving causes clearly.",
        targetIntensity: 0.45,
        targetValence: "neutral",
      },
      {
        name: "Evidence & Application",
        purpose: "Ground concepts with measured outcomes, worked examples, and real-world data.",
        targetIntensity: 0.62,
        targetValence: "neutral",
      },
      {
        name: "Nuance & Pitfalls",
        purpose: "Highlight edge cases, compounding impacts, misconceptions, and tradeoffs.",
        targetIntensity: 0.72,
        targetValence: "negative",
      },
      {
        name: "Synthesis & Checkpoints",
        purpose: "Connect mechanisms back to human, systemic, or practical consequences.",
        targetIntensity: 0.66,
        targetValence: "neutral",
      },
      {
        name: "Transfer & Solutions",
        purpose: "Show actionable mitigations, pathways, and how to apply this understanding.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Scaffold concepts progressively from intuitive foundations to empirical evidence, edge cases, and real-world solutions. Explain every technical term on first use and keep voice vivid and non-corporate.",
  },
  {
    id: "data_storytelling",
    name: "Data Storytelling",
    premise: "Make verified numbers meaningful by anchoring them in context, surfacing the key insight, and translating findings into action.",
    bestForGoals: ["inform", "persuade"],
    bestForAudiences: ["executives", "technical_experts", "government", "investors", "colleagues"],
    beats: [
      {
        name: "Context & Question",
        purpose: "Frame the core analytical question, baseline, and why the data matters.",
        targetIntensity: 0.34,
        targetValence: "neutral",
      },
      {
        name: "Empirical Data",
        purpose: "Present verified measurements, trends, and comparisons with explicit baselines and dates.",
        targetIntensity: 0.52,
        targetValence: "neutral",
      },
      {
        name: "Key Insight",
        purpose: "Deliver the analytical 'aha' connecting disparate numbers into one clear pattern.",
        targetIntensity: 0.78,
        targetValence: "neutral",
      },
      {
        name: "Implications",
        purpose: "Answer 'so what?' by quantifying stakes, variance, risks, and operational consequences.",
        targetIntensity: 0.72,
        targetValence: "negative",
      },
      {
        name: "Action & Decision",
        purpose: "Translate evidence into concrete, accountable priorities and next steps.",
        targetIntensity: 0.68,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Lead with the guiding analytical question, cite exact baselines and time windows, use the cleanest chart or table for each comparison, explain variance honestly, and tie every insight to an implication.",
  },
  {
    id: "problem_solution",
    name: "Problem–Solution",
    premise: "Establish quantified stakes and why current approaches fall short, making your recommended solution the logical resolution.",
    bestForGoals: ["persuade", "inform"],
    bestForAudiences: ["executives", "investors", "customers", "government", "colleagues"],
    beats: [
      {
        name: "Core Problem",
        purpose: "Define the urgent problem, affected stakeholders, and high-level stakes.",
        targetIntensity: 0.58,
        targetValence: "negative",
      },
      {
        name: "Cost of Inaction",
        purpose: "Quantify operational, financial, or societal damage if nothing changes.",
        targetIntensity: 0.76,
        targetValence: "negative",
      },
      {
        name: "Why Current Options Fail",
        purpose: "Expose structural limits of existing approaches without using strawmen.",
        targetIntensity: 0.68,
        targetValence: "negative",
      },
      {
        name: "Proposed Solution",
        purpose: "Introduce the recommended approach and its concrete distinguishing mechanism.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
      {
        name: "Proof & Tradeoffs",
        purpose: "Validate with benchmarks, economics, case evidence, and honest risk mitigations.",
        targetIntensity: 0.66,
        targetValence: "positive",
      },
      {
        name: "Commitment & Next Steps",
        purpose: "Specify immediate owners, phases, and decision criteria.",
        targetIntensity: 0.72,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Quantify the cost of inaction before introducing the answer. Compare alternatives fairly, substantiate claims with verified benchmarks, and close with a crisp, concrete action plan.",
  },
  {
    id: "what_is_what_could_be",
    name: "What Is → What Could Be",
    premise: "Create persuasive momentum by contrasting present reality against a vivid, achievable future state and a credible bridge.",
    bestForGoals: ["inspire", "persuade"],
    bestForAudiences: ["executives", "investors", "customers", "students_educators", "colleagues"],
    beats: [
      {
        name: "What Is",
        purpose: "Ground the room in honest, measurable facts about the current state.",
        targetIntensity: 0.48,
        targetValence: "negative",
      },
      {
        name: "What Could Be",
        purpose: "Paint a vivid, specific vision of the transformed future state.",
        targetIntensity: 0.78,
        targetValence: "positive",
      },
      {
        name: "Structural Friction",
        purpose: "Re-anchor in the real constraints and gaps blocking the leap.",
        targetIntensity: 0.66,
        targetValence: "negative",
      },
      {
        name: "The Bridge",
        purpose: "Show the concrete levers, architecture, or investments that close the gap.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
      {
        name: "Commit to the Shift",
        purpose: "Translate aspiration into measurable near-term milestones and ownership.",
        targetIntensity: 0.82,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Use crisp parallel contrasts between present reality and future possibility. Quantify the gap concretely and earn every aspirational claim with a grounded operational bridge.",
  },
  {
    id: "the_reveal",
    name: "The Reveal",
    premise: "Build curiosity around an overlooked question and deliver a rigorously validated insight that reframes the problem.",
    bestForGoals: ["inform", "inspire", "persuade"],
    bestForAudiences: ["executives", "customers", "students_educators", "investors", "technical_experts"],
    beats: [
      {
        name: "Setup & Question",
        purpose: "Pose the intriguing puzzle or conventional assumption everyone accepts.",
        targetIntensity: 0.42,
        targetValence: "neutral",
      },
      {
        name: "Context & Clues",
        purpose: "Lay out observable anomalies and tensions that contradict conventional wisdom.",
        targetIntensity: 0.58,
        targetValence: "negative",
      },
      {
        name: "Escalating Evidence",
        purpose: "Layer converging clues that heighten anticipation without gimmicks.",
        targetIntensity: 0.72,
        targetValence: "neutral",
      },
      {
        name: "The Reveal",
        purpose: "Deliver the unexpected, reframing insight cleanly and memorably.",
        targetIntensity: 0.88,
        targetValence: "positive",
      },
      {
        name: "Rigorous Proof",
        purpose: "Immediately validate the reveal with verifiable empirical evidence.",
        targetIntensity: 0.70,
        targetValence: "positive",
      },
      {
        name: "New Implications",
        purpose: "Explain what decisions, designs, or beliefs must change now.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Make the reveal feel both surprising and inevitable. Follow the turning-point slide immediately with airtight quantitative or empirical proof.",
  },
  {
    id: "case_study",
    name: "Case Study",
    premise: "Examine a concrete real-world deployment in depth to prove what worked, why it worked, and how to replicate it.",
    bestForGoals: ["inform", "persuade"],
    bestForAudiences: ["customers", "executives", "technical_experts", "government", "colleagues"],
    beats: [
      {
        name: "Context & Subject",
        purpose: "Introduce the real organization, system, or setting and baseline conditions.",
        targetIntensity: 0.36,
        targetValence: "neutral",
      },
      {
        name: "Challenge & Constraints",
        purpose: "Define the specific failure modes, resource limits, and stakes faced.",
        targetIntensity: 0.62,
        targetValence: "negative",
      },
      {
        name: "Approach & Choices",
        purpose: "Detail what was implemented and which alternatives were rejected.",
        targetIntensity: 0.58,
        targetValence: "neutral",
      },
      {
        name: "Measured Results",
        purpose: "Show before-and-after outcomes anchored to verified baselines.",
        targetIntensity: 0.80,
        targetValence: "positive",
      },
      {
        name: "Lessons Learned",
        purpose: "Surface candid tradeoffs, surprises, and boundary conditions.",
        targetIntensity: 0.64,
        targetValence: "neutral",
      },
      {
        name: "Replication & Transfer",
        purpose: "Outline how the audience can adapt these practices safely.",
        targetIntensity: 0.70,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Stay ruthlessly specific about baselines, constraints, and counterfactuals. Include candid caveats so results feel trustworthy rather than cherry-picked.",
  },
  {
    id: "parl",
    name: "PARL (Problem, Action, Result, Learning)",
    premise: "Expose an operational decision path transparently and codify durable lessons so teams improve execution.",
    bestForGoals: ["inform", "persuade"],
    bestForAudiences: ["colleagues", "executives", "technical_experts", "government"],
    beats: [
      {
        name: "Problem & Scope",
        purpose: "State the concrete operational problem, scope, and triggering signal.",
        targetIntensity: 0.55,
        targetValence: "negative",
      },
      {
        name: "Action Taken",
        purpose: "Walk through interventions executed, sequencing, and key engineering or policy choices.",
        targetIntensity: 0.62,
        targetValence: "neutral",
      },
      {
        name: "Results & Side Effects",
        purpose: "Report measured outcomes honestly, including unintended side effects.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
      {
        name: "Institutional Learning",
        purpose: "Codify durable playbook changes, guardrails, and next owners.",
        targetIntensity: 0.68,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Keep tone candid, analytical, and blameless. Separate observed outcomes from hypotheses and close with concrete process or architecture changes.",
  },
  {
    id: "roadmap_future_state",
    name: "Roadmap / Future-State",
    premise: "Provide strategic direction, phased pacing, dependency clarity, and measurable checkpoints toward a target state.",
    bestForGoals: ["inform", "persuade", "inspire"],
    bestForAudiences: ["executives", "colleagues", "technical_experts", "government", "investors"],
    beats: [
      {
        name: "Current State & Constraints",
        purpose: "Anchor honestly in today's architecture, capabilities, and bottlenecks.",
        targetIntensity: 0.42,
        targetValence: "neutral",
      },
      {
        name: "North Star Vision",
        purpose: "Define the target end-state and why it creates lasting leverage.",
        targetIntensity: 0.72,
        targetValence: "positive",
      },
      {
        name: "Phased Execution Plan",
        purpose: "Break execution into sequential horizons with clear deliverables.",
        targetIntensity: 0.64,
        targetValence: "neutral",
      },
      {
        name: "Risks & Dependencies",
        purpose: "Surface critical path blockers, owners, and concrete mitigations.",
        targetIntensity: 0.68,
        targetValence: "negative",
      },
      {
        name: "Leading Indicators & Governance",
        purpose: "Specify KPIs, review gates, and feedback loops that verify progress.",
        targetIntensity: 0.70,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Prefer horizons and milestone gates over fabricated exact dates. Tie every phase to measurable exit criteria and name concrete dependency mitigations.",
  },
  {
    id: "conflict_struggle_resolution",
    name: "Conflict → Struggle → Resolution",
    premise: "Center the presentation on real competing forces, escalating tradeoffs, and a credible, durable resolution.",
    bestForGoals: ["persuade", "inspire"],
    bestForAudiences: ["executives", "government", "colleagues", "customers"],
    beats: [
      {
        name: "Competing Forces",
        purpose: "Name the opposing pressures, stakeholders, or constraints transparently.",
        targetIntensity: 0.56,
        targetValence: "negative",
      },
      {
        name: "Escalation & Stakes",
        purpose: "Show why tension is compounding and why status quo is unsustainable.",
        targetIntensity: 0.78,
        targetValence: "negative",
      },
      {
        name: "Turning Point",
        purpose: "Identify the decisive strategic, policy, or technical pivot.",
        targetIntensity: 0.84,
        targetValence: "neutral",
      },
      {
        name: "Resolution",
        purpose: "Demonstrate how the chosen path reconciles tradeoffs cleanly.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
      {
        name: "Aftermath & Durability",
        purpose: "Outline safeguards, lessons, and next moves that keep resolution durable.",
        targetIntensity: 0.66,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Avoid strawman villains. Present both sides of the real constraint honestly so the turning point and resolution feel earned and resilient.",
  },
  {
    id: "converging_ideas",
    name: "Converging Ideas",
    premise: "Introduce distinct independent forces or trends and show how their convergence unlocks a new synthesis.",
    bestForGoals: ["inform", "inspire", "persuade"],
    bestForAudiences: ["executives", "investors", "technical_experts", "students_educators"],
    beats: [
      {
        name: "Force A",
        purpose: "Establish the first independent trend, technology, or evidence stream.",
        targetIntensity: 0.42,
        targetValence: "neutral",
      },
      {
        name: "Force B",
        purpose: "Establish the second independent trend with its own verifiable drivers.",
        targetIntensity: 0.50,
        targetValence: "neutral",
      },
      {
        name: "Force C",
        purpose: "Establish the third complementary force or market constraint.",
        targetIntensity: 0.58,
        targetValence: "neutral",
      },
      {
        name: "Emerging Intersections",
        purpose: "Reveal where these streams intersect and reinforce each other.",
        targetIntensity: 0.74,
        targetValence: "positive",
      },
      {
        name: "Unified Synthesis",
        purpose: "Articulate the new system, thesis, or category created by convergence.",
        targetIntensity: 0.84,
        targetValence: "positive",
      },
      {
        name: "Operational Implications",
        purpose: "Show concrete strategic or practical moves unlocked by this synthesis.",
        targetIntensity: 0.72,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Give each independent strand clear empirical footing before linking them. Show specifically WHY their intersection produces compounding effects.",
  },
  {
    id: "three_act",
    name: "Three-Act Structure",
    premise: "Balance setup, escalating confrontation, and clear resolution to turn complex history or strategy into a gripping account.",
    bestForGoals: ["inspire", "inform", "persuade"],
    bestForAudiences: ["customers", "students_educators", "executives", "investors", "colleagues"],
    beats: [
      {
        name: "Act I: Setup & Stakes",
        purpose: "Orient the audience in the people, context, and baseline stakes.",
        targetIntensity: 0.38,
        targetValence: "neutral",
      },
      {
        name: "Inciting Inflection",
        purpose: "Introduce the catalyst or disruption that breaks equilibrium.",
        targetIntensity: 0.62,
        targetValence: "negative",
      },
      {
        name: "Act II: Escalation",
        purpose: "Walk through mounting obstacles, evidence, and failed half-measures.",
        targetIntensity: 0.76,
        targetValence: "negative",
      },
      {
        name: "Midpoint Shift",
        purpose: "Surface the pivotal discovery or realization that reframes the challenge.",
        targetIntensity: 0.80,
        targetValence: "neutral",
      },
      {
        name: "Climax & Decision",
        purpose: "Deliver the decisive choice, breakthrough, or proof point.",
        targetIntensity: 0.88,
        targetValence: "positive",
      },
      {
        name: "Act III: New Equilibrium",
        purpose: "Pay off every setup thread with consequences and durable takeaways.",
        targetIntensity: 0.72,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Keep Act I crisp, escalate through concrete obstacles rather than abstract assertions, and ensure Act III explicitly resolves the opening tension.",
  },
  {
    id: "heros_journey",
    name: "Hero's Journey",
    premise: "Follow a protagonist—customer, team, or society—through disruption, trial, transformation, and return with hard-won insight.",
    bestForGoals: ["inspire", "persuade"],
    bestForAudiences: ["customers", "investors", "students_educators"],
    beats: [
      {
        name: "Ordinary World",
        purpose: "Establish the familiar baseline and human stakes the audience recognizes.",
        targetIntensity: 0.36,
        targetValence: "neutral",
      },
      {
        name: "Call to Adventure",
        purpose: "Introduce the disruption or opportunity that demands a response.",
        targetIntensity: 0.58,
        targetValence: "neutral",
      },
      {
        name: "Crossing the Threshold",
        purpose: "Mark the moment of commitment into unfamiliar territory.",
        targetIntensity: 0.68,
        targetValence: "neutral",
      },
      {
        name: "Trials & Friction",
        purpose: "Detail real obstacles, setbacks, and hard tradeoffs encountered.",
        targetIntensity: 0.82,
        targetValence: "negative",
      },
      {
        name: "Transformation",
        purpose: "Show the breakthrough capability, insight, or new operating model.",
        targetIntensity: 0.88,
        targetValence: "positive",
      },
      {
        name: "Return & New Normal",
        purpose: "Demonstrate lasting impact and invite the audience into the new reality.",
        targetIntensity: 0.76,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Make the audience (or the real people affected) the protagonist—never boast about the presenter. Ground transformation in concrete evidence.",
  },
  {
    id: "heros_journey_change",
    name: "Hero's Journey for Change",
    premise: "Reframe organizational or societal transformation as a collective quest with clear milestones and durable institutionalization.",
    bestForGoals: ["inspire", "persuade"],
    bestForAudiences: ["executives", "colleagues", "government", "customers"],
    beats: [
      {
        name: "Status Quo & Reality",
        purpose: "Acknowledge current strengths honestly while naming why change is necessary.",
        targetIntensity: 0.42,
        targetValence: "neutral",
      },
      {
        name: "Call to Lead",
        purpose: "Explain why waiting is costlier than acting now.",
        targetIntensity: 0.64,
        targetValence: "negative",
      },
      {
        name: "Commit & Mobilize",
        purpose: "Show the collective alignment, resources, and first bold step.",
        targetIntensity: 0.70,
        targetValence: "positive",
      },
      {
        name: "Adoption Friction",
        purpose: "Address resistance, execution risks, and realistic transition hurdles.",
        targetIntensity: 0.78,
        targetValence: "negative",
      },
      {
        name: "Breakthrough Proof",
        purpose: "Highlight early wins and new capabilities proving the change works.",
        targetIntensity: 0.84,
        targetValence: "positive",
      },
      {
        name: "Institutionalize & Scale",
        purpose: "Show how habits, governance, and metrics lock in the new normal.",
        targetIntensity: 0.76,
        targetValence: "positive",
      },
    ],
    llmHint:
      "Respect the audience's current reality rather than mocking the past. Pair inspiring vision with explicit governance and transition safety nets.",
  },
] as const;

export function getCanonicalArcById(id?: string | null): CanonicalNarrativeArc | undefined {
  if (!id) return undefined;
  const clean = id.trim().toLowerCase();
  return CANONICAL_ARCS.find(
    a => a.id === clean || a.name.toLowerCase() === clean,
  );
}

// ---- 3. 7 Audience Personas × 3 Goal Profiles ------------------------------

export interface GoalProfile {
  goal: PresentationGoal;
  name: string;
  directive: string;
  evidenceStyle: string;
  intensityCurve: "steady" | "gradual-build" | "dramatic-arc";
  closingRule: string;
}

export const GOAL_PROFILES: Record<PresentationGoal, GoalProfile> = {
  inform: {
    goal: "inform",
    name: "Inform",
    directive:
      "Build durable understanding and clarity. Lead with verified facts, clear mechanisms, explicit baselines, and honest uncertainty — never force an artificial sales pitch or fabricated decision ask.",
    evidenceStyle: "verified measurements, mechanisms, concrete examples, clear definitions",
    intensityCurve: "steady",
    closingRule: "Close with a crisp synthesis of what matters most and reliable pathways for deeper exploration.",
  },
  persuade: {
    goal: "persuade",
    name: "Persuade",
    directive:
      "Build an airtight, evidence-led case that shifts belief and earns a specific decision. Quantify stakes, address counterarguments fairly, and connect evidence directly to recommended actions.",
    evidenceStyle: "quantified benchmarks, economic tradeoffs, counterfactuals, risk mitigations",
    intensityCurve: "gradual-build",
    closingRule: "Close with concrete commitments, phasing, and explicit decision criteria.",
  },
  inspire: {
    goal: "inspire",
    name: "Inspire",
    directive:
      "Elevate perspective by connecting verified reality to human or societal possibility. Use vivid contrast, breathing room, and memorable framing while keeping every fact strictly grounded.",
    evidenceStyle: "high-contrast headlines, human-scale consequences, breakthrough proof points",
    intensityCurve: "dramatic-arc",
    closingRule: "Close with a memorable synthesis that leaves the audience energized with a concrete mental model.",
  },
};

export interface AudiencePersonaProfile {
  id: AudiencePersonaId;
  name: string;
  description: string;
  preferredTerms: string[];
  avoidTerms: string[];
  assumedConcepts: string[];
  needsExplanation: string[];
  peakIntensity: number;
  preferredArcs: NarrativeArcId[];
  voiceDirective: string;
}

export const AUDIENCE_PERSONAS: Record<AudiencePersonaId, AudiencePersonaProfile> = {
  executives: {
    id: "executives",
    name: "Executives",
    description:
      "Senior leaders and board members focused on strategic impact, capital allocation, governance, risk, and clear decisions.",
    preferredTerms: ["impact", "tradeoff", "capital", "governance", "risk", "margin", "execution", "priority"],
    avoidTerms: ["implementation trivia", "low-level boilerplate", "synergy", "boiling the ocean"],
    assumedConcepts: ["P&L", "market dynamics", "organizational governance", "opportunity cost", "risk frameworks"],
    needsExplanation: ["low-level technical internals", "narrow academic acronyms", "custom tooling specifics"],
    peakIntensity: 0.65,
    preferredArcs: ["problem_solution", "data_storytelling", "what_is_what_could_be", "roadmap_future_state", "parl"],
    voiceDirective: "Answer-first, concise, boardroom-ready prose. Lead every slide with the strategic implication.",
  },
  investors: {
    id: "investors",
    name: "Investors",
    description:
      "VCs, angels, and institutional allocators evaluating market scale, traction, unit economics, moat, and risk-adjusted return.",
    preferredTerms: ["market size", "unit economics", "traction", "moat", "retention", "trajectory", "milestones"],
    avoidTerms: ["guaranteed", "risk-free", "no competition", "can't fail", "implementation trivia"],
    assumedConcepts: ["ARR", "gross margin", "CAC/LTV", "market sizing", "competitive dynamics", "capital efficiency"],
    needsExplanation: ["deep engineering internals", "niche domain acronyms"],
    peakIntensity: 0.78,
    preferredArcs: ["problem_solution", "data_storytelling", "what_is_what_could_be", "the_reveal", "three_act"],
    voiceDirective: "Crisp thesis, verifiable traction, explicit unit economics, and candid risk mitigation.",
  },
  government: {
    id: "government",
    name: "Government & Policy",
    description:
      "Public officials, regulators, and policymakers focused on public interest, statutory compliance, equity, and transparent evidence.",
    preferredTerms: ["public interest", "accountability", "compliance", "evidence base", "precedent", "impact", "safeguards"],
    avoidTerms: ["disrupt", "move fast and break things", "hack", "proprietary black box", "growth hacking"],
    assumedConcepts: ["regulatory frameworks", "public administration", "stakeholder consultation", "cost-benefit review"],
    needsExplanation: ["proprietary technical internals", "startup vernacular"],
    peakIntensity: 0.55,
    preferredArcs: ["data_storytelling", "problem_solution", "case_study", "parl", "roadmap_future_state"],
    voiceDirective: "Measured, transparent, evidence-backed tone emphasizing public impact, precedent, and clear safeguards.",
  },
  customers: {
    id: "customers",
    name: "Customers & General Public",
    description:
      "End users, buyers, or broad public audiences who care about tangible outcomes, clarity, relatable analogies, and practical value.",
    preferredTerms: ["outcome", "everyday", "clear", "practical", "example", "saves time", "real-world"],
    avoidTerms: ["internal architecture", "technical debt", "EBITDA", "capital allocation", "stakeholder alignment"],
    assumedConcepts: ["everyday experiences", "visible pain points", "plain-language comparisons"],
    needsExplanation: ["technical architecture", "industry acronyms", "statistical jargon"],
    peakIntensity: 0.80,
    preferredArcs: ["what_is_what_could_be", "problem_solution", "case_study", "the_reveal", "heros_journey"],
    voiceDirective: "Plain, vivid, jargon-free language anchored in concrete human outcomes and relatable comparisons.",
  },
  colleagues: {
    id: "colleagues",
    name: "Colleagues & Cross-Functional Teams",
    description:
      "Internal teammates and partner functions who want shared context, candid tradeoffs, clear owners, and actionable next steps.",
    preferredTerms: ["milestone", "dependency", "owner", "tradeoff", "workflow", "lessons", "next steps"],
    avoidTerms: ["as you obviously know", "executive fluff", "sales hype", "synergy"],
    assumedConcepts: ["team workflows", "shared product context", "cross-functional dependencies"],
    needsExplanation: ["specialist sub-domain internals", "external regulatory nuances"],
    peakIntensity: 0.62,
    preferredArcs: ["parl", "roadmap_future_state", "problem_solution", "data_storytelling", "heros_journey_change"],
    voiceDirective: "Direct, collaborative, candid, and operational—focus on decisions, dependencies, and clear ownership.",
  },
  students_educators: {
    id: "students_educators",
    name: "Students & Educators",
    description:
      "Learners, undergraduates, and instructors who value intellectual clarity, vivid mental models, verifiable science, and curiosity.",
    preferredTerms: ["mechanism", "evidence", "example", "concept", "driver", "impact", "pathway", "explore"],
    avoidTerms: [
      "capital allocation",
      "capture value",
      "strategic leadership",
      "boardroom",
      "synergy",
      "90-day rollout",
      "stakeholder alignment",
      "shareholder value",
    ],
    assumedConcepts: ["curiosity", "basic quantitative literacy", "everyday physical intuition"],
    needsExplanation: ["specialized domain terminology", "statistical baselines", "institutional acronyms"],
    peakIntensity: 0.68,
    preferredArcs: ["learning_journey", "data_storytelling", "the_reveal", "converging_ideas", "three_act"],
    voiceDirective:
      "Write like an acclaimed university lecturer or National Geographic / TED-Ed educator—clear, rigorous, vivid, factual, and zero corporate jargon.",
  },
  technical_experts: {
    id: "technical_experts",
    name: "Technical Experts & Architects",
    description:
      "Principal engineers, scientists, and domain researchers expecting precision, explicit assumptions, latency/scale metrics, and architecture depth.",
    preferredTerms: ["latency", "throughput", "architecture", "benchmark", "constraint", "failure mode", "verification", "tradeoff"],
    avoidTerms: ["magic", "revolutionary", "seamless", "turnkey", "silver bullet", "buzzword hype"],
    assumedConcepts: ["systems engineering", "experimental baselines", "distributed tradeoffs", "statistical significance"],
    needsExplanation: ["non-standard domain conventions", "business-only constraints"],
    peakIntensity: 0.58,
    preferredArcs: ["data_storytelling", "parl", "roadmap_future_state", "case_study", "converging_ideas"],
    voiceDirective: "High-signal technical precision. State units, percentiles, baselines, and failure modes explicitly; cut all marketing adjectives.",
  },
};

export function inferAudiencePersona(
  audience?: string,
  instructions?: string,
  topic?: string,
  deckMode?: SlideDeckMode,
): AudiencePersonaProfile {
  const brief = `${audience || ""} ${instructions || ""}`.trim();
  const combined = `${brief} ${topic || ""}`.trim();

  if (
    /\b(student|students|freshm[ae]n|sophomore|junior|senior\s+seminar|undergrad|undergraduate|college|university|high\s+school|middle\s+school|classroom|lecture|educat\w*|teacher|professor|syllabus|101|course|learner|beginner)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.students_educators;
  }
  if (
    /\b(investor|investors|vc|venture\s+capital|angel|fundrais\w*|seed\s+round|series\s+[a-d]|limited\s+partner|shareholder|pitch\s+deck)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.investors;
  }
  if (
    /\b(government|regulator\w*|policy\s*maker|policymaker|senate|congress|parliament|federal|municipal|public\s+sector|agency|ministry|civic|compliance\s+board)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.government;
  }
  if (
    /\b(engineer\w*|architect\w*|developer\w*|technical\s+expert|principal\s+eng|staff\s+eng|scientist\w*|researcher\w*|phd|sre|devops|mlops|systems\s+team)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.technical_experts;
  }
  if (
    /\b(customer\w*|buyer\w*|prospect\w*|consumer\w*|end[\s-]user|general\s+public|public\s+talk|layperson|citizens|community\s+members)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.customers;
  }
  if (
    /\b(colleague\w*|internal\s+team|cross[\s-]functional|teammate\w*|all[\s-]hands|department|working\s+group|retrospective|postmortem)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.colleagues;
  }
  if (
    /\b(executive\w*|board|boardroom|c[\s-]suite|ceo|cfo|cto|coo|vp|leadership|director\w*|stakeholder\w*|mckinsey|consulting)\b/i.test(
      brief,
    )
  ) {
    return AUDIENCE_PERSONAS.executives;
  }

  // Fallback by deckMode or topic domain
  if (deckMode === "technical") return AUDIENCE_PERSONAS.technical_experts;
  if (deckMode === "executive") return AUDIENCE_PERSONAS.executives;

  if (
    /\b(warming|climate|biology|physics|chemistry|astronomy|ecology|geology|psychology|philosophy|history|evolution|ocean|space|planet|civilization|neuroscience)\b/i.test(
      combined,
    )
    && !/\b(enterprise|b2b|saas|revenue|roi|ebitda|market\s+share|go-to-market|gtm|pricing|startup|fundrais|board|m&a)\b/i.test(
      combined,
    )
  ) {
    return AUDIENCE_PERSONAS.students_educators;
  }

  if (/\b(kubernetes|microservices|compiler|gpu|inference|kernel|protocol|distributed\s+systems|database\s+engine|api\s+architecture)\b/i.test(combined)) {
    return AUDIENCE_PERSONAS.technical_experts;
  }

  return AUDIENCE_PERSONAS.executives;
}

export function inferPresentationGoal(
  audience?: string,
  instructions?: string,
  topic?: string,
  deckMode?: SlideDeckMode,
): PresentationGoal {
  const brief = `${audience || ""} ${instructions || ""}`.trim();
  const combined = `${brief} ${topic || ""}`.trim();

  if (
    /\b(persuade|pitch|proposal|propose|approve|approval|invest|fundrais\w*|business\s+case|recommend\w*|convince|buy[\s-]in|win\s+deal|sell|decision\s+memo|board\s+ask|adopt)\b/i.test(
      brief,
    )
  ) {
    return "persuade";
  }
  if (
    /\b(inspire|inspirational|vision\s+deck|keynote|ted\s+talk|rally|manifesto|reimagine|future\s+of|transformative\s+vision)\b/i.test(
      brief,
    )
  ) {
    return "inspire";
  }
  if (
    /\b(inform|explain|teach|educat\w*|lecture|seminar|101|freshm[ae]n|student\w*|overview|briefing|readout|report|analysis|research|causes|impacts|mitigations|benchmark|comparison|postmortem|retrospective|deep[\s-]dive)\b/i.test(
      combined,
    )
  ) {
    return "inform";
  }

  const persona = inferAudiencePersona(audience, instructions, topic, deckMode);
  if (persona.id === "investors") return "persuade";
  if (deckMode === "keynote") return "inspire";
  if (deckMode === "executive") return "persuade";
  return "inform";
}

// ---- 4. LLM Arc Selector + Deterministic Heuristic Fallback ----------------

export interface NarrativeArcScoreBreakdown {
  promptFit: number;
  goalFit: number;
  audienceFit: number;
  beatFit: number;
  total: number;
}

export interface NarrativeArcSelectionInput {
  ai?: GoogleGenAI;
  topic: string;
  abstract?: string;
  audience?: string;
  instructions?: string;
  deckMode?: SlideDeckMode;
  slideCount?: number;
  sectionHeadings?: string[];
  model?: string;
}

export interface NarrativeArcSelectionResult {
  arc: CanonicalNarrativeArc;
  goal: PresentationGoal;
  persona: AudiencePersonaProfile;
  reasoning: string;
  source: "llm" | "heuristic";
  scores: NarrativeArcScoreBreakdown;
}

const ARC_TOPIC_SIGNALS: Record<NarrativeArcId, RegExp> = {
  learning_journey:
    /\b(101|freshm[ae]n|student|college|university|classroom|lecture|course|teach|learn|educat\w*|causes.*impacts|fundamentals|introduction\s+to|primer|how\s+.*\s+works)\b/i,
  data_storytelling:
    /\b(benchmark|benchmarks|quantitative|metrics|kpi|analytics|readout|forecast|survey|empirical|market\s+data|statistics|comparison|compare|economics|cost\s+curve|quarterly\s+review)\b/i,
  problem_solution:
    /\b(pitch|proposal|business\s+case|solve|solution|pain\s+point|bottleneck|investment\s+case|board\s+pitch|approve|recommendation|why\s+now|fix\s+|reduce\s+cost)\b/i,
  what_is_what_could_be:
    /\b(vision|future\s+of|reimagine|transform\w*|next\s+generation|paradigm\s+shift|before\s+and\s+after|from\s+.*\s+to\s+|aspirational|keynote)\b/i,
  the_reveal:
    /\b(myth|surprising|counterintuitive|hidden|truth\s+about|why\s+everything|unveil|discovery|breakthrough\s+finding|reframe)\b/i,
  case_study:
    /\b(case\s+study|customer\s+story|deployment\s+at|how\s+[A-Z][a-z]+\s+(?:built|scaled|cut|achieved)|field\s+study|pilot\s+results)\b/i,
  parl:
    /\b(postmortem|retrospective|lessons\s+learned|incident\s+review|what\s+went\s+wrong|after[\s-]action|root\s+cause)\b/i,
  roadmap_future_state:
    /\b(roadmap|rollout|90[\s-]day|migration\s+plan|execution\s+plan|phased\s+plan|timeline|milestones|multi[\s-]year\s+plan|implementation\s+plan|q[1-4]\s+plan)\b/i,
  conflict_struggle_resolution:
    /\b(crisis|turnaround|rivalry|geopolitical|trade\s+war|regulatory\s+clash|competing\s+forces|dilemma|tension\s+between)\b/i,
  converging_ideas:
    /\b(converg\w*|macro\s+trends|megatrends|intersection\s+of|three\s+forces|multiple\s+trends|synthesis\s+of|interdisciplinary)\b/i,
  three_act:
    /\b(history\s+of|evolution\s+of|rise\s+and\s+fall|story\s+of|chronicle|biography|decade\s+of)\b/i,
  heros_journey:
    /\b(founder\s+story|customer\s+journey|personal\s+story|quest|journey\s+from)\b/i,
  heros_journey_change:
    /\b(culture\s+change|org\s+transformation|change\s+management|digital\s+transformation|collective\s+shift|enterprise\s+adoption)\b/i,
};

function scoreArcDeterministic(
  arc: CanonicalNarrativeArc,
  input: NarrativeArcSelectionInput,
  persona: AudiencePersonaProfile,
  goal: PresentationGoal,
): NarrativeArcScoreBreakdown {
  const haystack = [
    input.topic,
    input.audience || "",
    input.instructions || "",
    (input.sectionHeadings || []).join(" "),
    (input.abstract || "").slice(0, 500),
  ].join(" ");

  // 1. Prompt / Topic Fit (0–10)
  let promptFit = 5.0;
  const sig = ARC_TOPIC_SIGNALS[arc.id];
  if (sig && sig.test(haystack)) {
    promptFit += 3.8;
  }
  // Extra precision boosts for unmistakable intents
  if (
    arc.id === "learning_journey"
    && persona.id === "students_educators"
    && goal === "inform"
  ) {
    promptFit += 1.2;
  }
  if (
    arc.id === "roadmap_future_state"
    && /\b(roadmap|rollout|migration|90[\s-]day|phased)\b/i.test(`${input.topic} ${input.instructions || ""}`)
  ) {
    promptFit += 1.2;
  }
  if (
    arc.id === "data_storytelling"
    && /\b(quantitative|benchmark|comparison|metrics|kpi|analytics)\b/i.test(`${input.topic} ${input.instructions || ""}`)
  ) {
    promptFit += 1.0;
  }
  if (
    arc.id === "problem_solution"
    && /\b(board\s+pitch|pitch|proposal|business\s+case|solve|investment\s+case)\b/i.test(`${input.topic} ${input.instructions || ""}`)
  ) {
    promptFit += 1.0;
  }
  if (
    arc.id === "what_is_what_could_be"
    && (input.deckMode === "keynote" || /\b(vision|reimagine|future\s+of)\b/i.test(`${input.topic} ${input.instructions || ""}`))
  ) {
    promptFit += 0.9;
  }
  promptFit = Math.min(10, Number(promptFit.toFixed(2)));

  // 2. Goal Fit (0–10)
  const goalIdx = arc.bestForGoals.indexOf(goal);
  const goalFit = goalIdx === 0 ? 9.5 : goalIdx === 1 ? 8.0 : goalIdx >= 2 ? 6.8 : 4.5;

  // 3. Audience Fit (0–10)
  const prefIdx = persona.preferredArcs.indexOf(arc.id);
  let audienceFit = prefIdx === 0 ? 9.6 : prefIdx === 1 ? 8.8 : prefIdx === 2 ? 8.0 : prefIdx >= 3 ? 7.2 : 5.2;
  if (arc.bestForAudiences.includes(persona.id)) {
    audienceFit = Math.min(10, Number((audienceFit + 0.4).toFixed(2)));
  }

  // 4. Beat Fit relative to interior slide count (0–10)
  const interiorSlides = Math.max(3, (input.slideCount ?? 12) - 2);
  const ratio = interiorSlides / arc.beats.length;
  let beatFit = 7.5;
  if (ratio >= 1.0 && ratio <= 3.5) beatFit = 9.2;
  else if (ratio >= 0.75 && ratio <= 5.0) beatFit = 8.2;
  else beatFit = 6.5;

  const total = Number((promptFit * 0.44 + goalFit * 0.22 + audienceFit * 0.24 + beatFit * 0.10).toFixed(2));
  return { promptFit, goalFit, audienceFit, beatFit, total };
}

export function selectNarrativeArcHeuristic(
  input: Omit<NarrativeArcSelectionInput, "ai" | "model">,
): NarrativeArcSelectionResult {
  const persona = inferAudiencePersona(input.audience, input.instructions, input.topic, input.deckMode);
  const goal = inferPresentationGoal(input.audience, input.instructions, input.topic, input.deckMode);

  const ranked = CANONICAL_ARCS.map(arc => ({
    arc,
    scores: scoreArcDeterministic(arc, input, persona, goal),
  })).sort((a, b) => b.scores.total - a.scores.total);

  const winner = ranked[0];
  const runnerUp = ranked[1];
  const reasoning = `Selected "${winner.arc.name}" for ${persona.name} (${goal} goal; score ${winner.scores.total}/10 vs ${runnerUp.arc.name} ${runnerUp.scores.total}/10) — ${winner.arc.premise}`;

  return {
    arc: winner.arc,
    goal,
    persona,
    reasoning,
    source: "heuristic",
    scores: winner.scores,
  };
}

export async function selectNarrativeArc(
  input: NarrativeArcSelectionInput,
): Promise<NarrativeArcSelectionResult> {
  const fallback = selectNarrativeArcHeuristic(input);
  if (!input.ai) return fallback;

  const catalogLines = CANONICAL_ARCS.map(
    a =>
      `- id="${a.id}" | ${a.name} | goals=${a.bestForGoals.join("/")} | beats=${a.beats.map(b => b.name).join(" → ")} | ${a.premise}`,
  ).join("\n");

  const prompt = `Select the single best canonical narrative arc for this presentation.
Evaluate fit across four dimensions (0–10 each): promptFit, goalFit, audienceFit, beatFit.

PRESENTATION BRIEF:
- Topic: ${input.topic}
- Audience: ${input.audience || fallback.persona.name} (inferred persona: ${fallback.persona.id})
- Goal: ${fallback.goal}
- Deck mode: ${input.deckMode || "strategy"}
- Target slides: ${input.slideCount ?? 12}
${input.instructions ? `- Instructions: ${input.instructions.slice(0, 600)}` : ""}
${input.sectionHeadings?.length ? `- Source headings: ${input.sectionHeadings.slice(0, 10).join(" | ")}` : ""}
${input.abstract ? `- Abstract excerpt: ${input.abstract.slice(0, 420)}` : ""}

CANONICAL ARC CATALOG (pick ONE exact id):
${catalogLines}

Return ONLY valid JSON:
{
  "arcId": "exact_id_from_catalog",
  "goal": "inform | persuade | inspire",
  "scores": { "promptFit": 9, "goalFit": 9, "audienceFit": 9, "beatFit": 8 },
  "reasoning": "One concise sentence explaining why this arc best serves the topic, audience, and goal."
}`;

  try {
    const res = await input.ai.models.generateContent({
      model: input.model || WHITEPAPER_FAST_MODEL,
      contents: prompt,
      config: {
        responseMimeType: "application/json",
        thinkingConfig: { thinkingLevel: ThinkingLevel.LOW },
        maxOutputTokens: 32_768,
      },
    });
    const parsed = JSON.parse(cleanJsonString(res.text || "{}"));
    const chosenArc = getCanonicalArcById(parsed?.arcId);
    if (!chosenArc) return fallback;

    const chosenGoal: PresentationGoal =
      parsed?.goal === "inform" || parsed?.goal === "persuade" || parsed?.goal === "inspire"
        ? parsed.goal
        : fallback.goal;

    const clampScore = (v: unknown, def: number) => {
      const n = Number(v);
      return Number.isFinite(n) ? Math.max(0, Math.min(10, Number(n.toFixed(2)))) : def;
    };
    const promptFit = clampScore(parsed?.scores?.promptFit, fallback.scores.promptFit);
    const goalFit = clampScore(parsed?.scores?.goalFit, fallback.scores.goalFit);
    const audienceFit = clampScore(parsed?.scores?.audienceFit, fallback.scores.audienceFit);
    const beatFit = clampScore(parsed?.scores?.beatFit, fallback.scores.beatFit);
    const total = Number((promptFit * 0.44 + goalFit * 0.22 + audienceFit * 0.24 + beatFit * 0.10).toFixed(2));
    const reasoning =
      typeof parsed?.reasoning === "string" && parsed.reasoning.trim().length >= 12
        ? parsed.reasoning.trim().slice(0, 260)
        : `Selected "${chosenArc.name}" for ${fallback.persona.name} (${chosenGoal}) — ${chosenArc.premise}`;

    return {
      arc: chosenArc,
      goal: chosenGoal,
      persona: fallback.persona,
      reasoning,
      source: "llm",
      scores: { promptFit, goalFit, audienceFit, beatFit, total },
    };
  } catch {
    return fallback;
  }
}

// ---- 5. Deterministic Beat Allocator (Mild End-Bias) -----------------------

export interface SlideBeatAssignment {
  slideIndex: number; // 0-based
  slideNumber: number; // 1-based
  role: "cover" | "beat" | "closing";
  beatIndex: number; // -1 for cover, 0..beatCount-1 for interior beats, beatCount for closing
  beatName: string;
  purpose: string;
  targetIntensity: number;
  targetValence: NarrativeValence;
  beatSlidePosition: number; // 1-based position within this beat
  beatSlideTotal: number;
}

/**
 * Distributes `slideCount` interior slides across `beatCount` arc beats with mild end-bias:
 * base = floor(N / B), then remainder handed out +1 per beat from the LAST beat backward.
 * When N < B, the first N beats receive 1 slide each and trailing beats receive 0.
 */
export function allocateBeatCounts(slideCount: number, beatCount: number): number[] {
  if (beatCount <= 0) return [];
  if (slideCount <= 0) return new Array(beatCount).fill(0);
  const base = Math.floor(slideCount / beatCount);
  if (base === 0) {
    const counts = new Array(beatCount).fill(0);
    for (let i = 0; i < slideCount; i++) counts[i] = 1;
    return counts;
  }
  let remainder = slideCount - base * beatCount;
  const counts = new Array(beatCount).fill(base);
  for (let i = beatCount - 1; i >= 0 && remainder > 0; i--) {
    counts[i] += 1;
    remainder -= 1;
  }
  return counts;
}

/**
 * Maps all slides in a deck (Slide 1 cover, interior slides across arc beats, final slide closing)
 * into deterministic per-slide beat assignment descriptors.
 */
export function assignBeatsToSlides(
  totalSlideCount: number,
  arc: CanonicalNarrativeArc,
): SlideBeatAssignment[] {
  const safeTotal = Math.max(2, Math.round(totalSlideCount));
  const assignments: SlideBeatAssignment[] = [
    {
      slideIndex: 0,
      slideNumber: 1,
      role: "cover",
      beatIndex: -1,
      beatName: "Opening Cover",
      purpose: "Establish the core presentation promise and orient the audience.",
      targetIntensity: 0.35,
      targetValence: "neutral",
      beatSlidePosition: 1,
      beatSlideTotal: 1,
    },
  ];

  const interiorCount = Math.max(0, safeTotal - 2);
  const counts = allocateBeatCounts(interiorCount, arc.beats.length);
  let slideIdx = 1;
  for (let b = 0; b < arc.beats.length; b++) {
    const beat = arc.beats[b];
    const count = counts[b] ?? 0;
    for (let k = 0; k < count; k++) {
      assignments.push({
        slideIndex: slideIdx,
        slideNumber: slideIdx + 1,
        role: "beat",
        beatIndex: b,
        beatName: beat.name,
        purpose: beat.purpose,
        targetIntensity: beat.targetIntensity,
        targetValence: beat.targetValence,
        beatSlidePosition: k + 1,
        beatSlideTotal: count,
      });
      slideIdx += 1;
    }
  }

  assignments.push({
    slideIndex: safeTotal - 1,
    slideNumber: safeTotal,
    role: "closing",
    beatIndex: arc.beats.length,
    beatName: "Closing Synthesis",
    purpose: "Crystallize decisive takeaways and verified next steps.",
    targetIntensity: 0.72,
    targetValence: "positive",
    beatSlidePosition: 1,
    beatSlideTotal: 1,
  });

  return assignments;
}

export function formatBeatPlanForPrompt(
  totalSlideCount: number,
  arc: CanonicalNarrativeArc,
): string {
  const assignments = assignBeatsToSlides(totalSlideCount, arc);
  const lines: string[] = [
    `- Slide 1 (cover): Opening Cover — Establish core thesis promise and orient audience.`,
  ];

  for (let b = 0; b < arc.beats.length; b++) {
    const beat = arc.beats[b];
    const group = assignments.filter(a => a.role === "beat" && a.beatIndex === b);
    if (!group.length) {
      lines.push(`- Beat ${b + 1} "${beat.name}": (compressed at this deck length)`);
      continue;
    }
    const firstNum = group[0].slideNumber;
    const lastNum = group[group.length - 1].slideNumber;
    const range = firstNum === lastNum ? `Slide ${firstNum}` : `Slides ${firstNum}–${lastNum}`;
    lines.push(
      `- ${range} → Beat ${b + 1} "${beat.name}" (intensity ${beat.targetIntensity.toFixed(2)}, ${beat.targetValence}): ${beat.purpose}`,
    );
  }

  lines.push(
    `- Slide ${totalSlideCount} (closing_takeaways): Closing Synthesis — Crystallize takeaways & verified sources.`,
  );
  return lines.join("\n");
}

// ---- 6. Waterfill Markdown Section Budgeter --------------------------------

function waterfillAllocations(lengths: number[], budget: number): number[] {
  const allocation = new Array<number>(lengths.length).fill(0);
  const active: number[] = [];
  for (let i = 0; i < lengths.length; i++) {
    if (lengths[i] > 0) active.push(i);
  }
  let remaining = Math.max(0, Math.floor(budget));

  while (remaining > 0 && active.length > 0) {
    const share = Math.floor(remaining / active.length);
    if (share === 0) {
      for (let i = 0; i < active.length && remaining > 0; i++) {
        const idx = active[i];
        if (allocation[idx] < lengths[idx]) {
          allocation[idx] += 1;
          remaining -= 1;
        }
      }
      break;
    }
    for (let i = active.length - 1; i >= 0; i--) {
      const idx = active[i];
      const need = lengths[idx] - allocation[idx];
      const take = Math.min(share, need);
      allocation[idx] += take;
      remaining -= take;
      if (allocation[idx] >= lengths[idx]) {
        active.splice(i, 1);
      }
    }
  }
  return allocation;
}

function trimBodyCleanly(body: string, allowed: number): string {
  if (body.length <= allowed) return body;
  const marker = "\n[…condensed for budget…]";
  if (allowed <= marker.length + 12) {
    return body.slice(0, Math.max(0, allowed)).trimEnd();
  }
  const target = allowed - marker.length;
  const slice = body.slice(0, target);
  // Prefer snapping cleanly to a paragraph or sentence boundary within the final 25% of the slice
  const minSnap = Math.floor(target * 0.72);
  const lastPara = slice.lastIndexOf("\n\n");
  if (lastPara >= minSnap) {
    return `${slice.slice(0, lastPara).trimEnd()}${marker}`;
  }
  const lastPeriod = Math.max(slice.lastIndexOf(". "), slice.lastIndexOf(".\n"));
  if (lastPeriod >= minSnap) {
    return `${slice.slice(0, lastPeriod + 1).trimEnd()}${marker}`;
  }
  const lastSpace = slice.lastIndexOf(" ");
  if (lastSpace >= minSnap) {
    return `${slice.slice(0, lastSpace).trimEnd()}${marker}`;
  }
  return `${slice.trimEnd()}${marker}`;
}

/**
 * Splits markdown by `## ` headings and distributes `maxChars` across sections via waterfill
 * allocation so short sections remain intact and late sections (Conclusions, Mitigations,
 * Roadmaps) are NEVER chopped off!
 */
export function waterfillMarkdownSections(markdown: string, maxChars: number): string {
  const clean = String(markdown || "").trim();
  if (!clean || clean.length <= maxChars) return clean;
  if (maxChars <= 64) return clean.slice(0, Math.max(0, maxChars));

  // Split preserving `## ` section boundaries
  const lines = clean.split("\n");
  interface MdSection {
    heading: string;
    body: string;
  }
  const sections: MdSection[] = [];
  let curHeading = "";
  let curLines: string[] = [];

  for (const line of lines) {
    if (/^##\s+\S/.test(line)) {
      if (curHeading || curLines.join("\n").trim()) {
        sections.push({ heading: curHeading, body: curLines.join("\n").trim() });
      }
      curHeading = line.trim();
      curLines = [];
    } else {
      curLines.push(line);
    }
  }
  if (curHeading || curLines.join("\n").trim()) {
    sections.push({ heading: curHeading, body: curLines.join("\n").trim() });
  }

  // Fallback if document had zero `## ` headings: split on `### ` or paragraphs so tail survives
  if (sections.length <= 1) {
    const paragraphs = clean.split(/\n\n+/).map(p => p.trim()).filter(Boolean);
    if (paragraphs.length <= 1) {
      const headLen = Math.floor(maxChars * 0.65);
      const tailLen = Math.max(0, maxChars - headLen - 32);
      return `${clean.slice(0, headLen).trimEnd()}\n\n[…middle condensed…]\n\n${clean.slice(clean.length - tailLen).trimStart()}`.slice(
        0,
        maxChars,
      );
    }
    const sepOverhead = (paragraphs.length - 1) * 2;
    const bodyBudget = Math.max(0, maxChars - sepOverhead);
    const allocs = waterfillAllocations(paragraphs.map(p => p.length), bodyBudget);
    return paragraphs
      .map((p, idx) => trimBodyCleanly(p, allocs[idx]))
      .filter(Boolean)
      .join("\n\n")
      .slice(0, maxChars);
  }

  // Always reserve full headings + separators so every section title (including Conclusions/Roadmaps) survives
  const sep = "\n\n";
  const headingChars = sections.reduce(
    (sum, s) => sum + (s.heading ? s.heading.length + (s.body ? 2 : 0) : 0),
    0,
  );
  const sepChars = Math.max(0, sections.length - 1) * sep.length;
  const bodyBudget = Math.max(0, maxChars - headingChars - sepChars);

  const bodyLengths = sections.map(s => s.body.length);
  const bodyAllocs = waterfillAllocations(bodyLengths, bodyBudget);

  const rebuilt = sections
    .map((s, idx) => {
      const trimmedBody = s.body ? trimBodyCleanly(s.body, bodyAllocs[idx]) : "";
      if (s.heading && trimmedBody) return `${s.heading}\n\n${trimmedBody}`;
      return s.heading || trimmedBody;
    })
    .filter(Boolean)
    .join(sep);

  return rebuilt.length <= maxChars ? rebuilt : rebuilt.slice(0, maxChars);
}

// ---- 7. Editorial Standards & Audience-Copy Leak Detector ------------------

export const EDITORIAL_DIMENSIONS = [
  "briefFit",
  "story",
  "substance",
  "economy",
  "visualPlan",
  "delivery",
] as const;

export type EditorialDimension = (typeof EDITORIAL_DIMENSIONS)[number];

export const AUDIENCE_COPY_STANDARD = `AUDIENCE-COPY DISCIPLINE:
Keep audience-visible slide text strictly separate from internal production notes.
- Slide titles, subtitles, bullets, callouts, metrics, pillars, table cells, and captions are projected directly to the live audience.
- NEVER put meta-commentary ("this slide shows", "in this deck", "key takeaway here", "as requested by the user"), placeholders ("TBD", "TODO", "insert chart"), internal tool names ("Nano Banana"), or source-verification workflow notes ("citation needed", "the draft claims", "no supporting source provided") in projected slide fields.
- Put source nuances, citations, and methodological caveats in speakerNotes after the spoken talking points.
- Give bullets distinct jobs (evidence, mechanism, contrast, or consequence) — never restate the title verbatim in the subtitle and again in the first bullet.
- When comparing values against a threshold or historical benchmark, state the baseline, unit, and year explicitly on the slide.`;

export const NARRATIVE_VISUAL_SUPPORT_STANDARD = `NARRATIVE & VISUAL SUPPORT:
Treat the deck as a live spoken presentation supported by editable native Google Slides, crisp vector data charts, and selective bespoke editorial artwork.
- Slides support the spoken argument; speakerNotes carry explanation, transitions, and nuance while projected text stays crisp and scannable.
- Every explanatory slide must visibly help the audience grasp its point through a concrete comparison, quantitative chart, process flow, matrix, or subject-specific artwork — never generic decorative placeholders or vague topic-name cards.
- When a slide promises a mechanism, tradeoff, or compounding interaction, at least one source-grounded relationship must be visible on the slide (not hidden solely in speakerNotes).
- Never invent quantitative charts when source numbers do not support them; use a supported qualitative layout (two_column_contrast, three_pillars, process_chevron_flow, or two_by_two_matrix) instead.`;

export const DEFINITION_FIDELITY_STANDARD = `DEFINITION FIDELITY:
Concision must preserve the defining boundary, condition, permission, exception, or causal mechanism that distinguishes each concept, policy, or option.
- Put the distinguishing criterion in concise visible slide copy whenever a slide compares categories or options; place deeper rationale and caveats in speakerNotes.
- Never distort a qualified scientific or policy finding into an unqualified blanket assertion just to shorten a headline.`;

export const REVIEW_COPY_PATTERN =
  /(?:\b(?:this slide (?:shows|covers|presents|explains|highlights|illustrates|summarizes)|in this (?:slide|deck|presentation)|key takeaway here|as requested by (?:the )?user|per (?:the )?(?:user(?:'s)?|your) (?:prompt|request)|no (?:supporting|verifying) (?:passage|source|evidence) (?:was |is )?(?:provided|supplied|available)|the draft (?:credits|claims|states|attributes|asserts)|unverified claims?\s*:|(?:source|claim|fact) verification (?:pending|required)|citation needed|research limitation(?:s)?\s*:|insert (?:chart|image|visual|data) here|lorem ipsum|placeholder|nano\s*banana)\b|\b(?:TBD|TBC|TODO)\b|\[needs? (?:source|verification|citation|data)\])/i;

export interface AudienceCopyLeak {
  slideIndex: number;
  slideNumber: number;
  field: string;
  matchedText: string;
  excerpt: string;
}

export function detectAudienceCopyLeaks(slides: readonly SlideSpec[]): AudienceCopyLeak[] {
  const leaks: AudienceCopyLeak[] = [];

  const checkField = (slideIndex: number, field: string, text?: string) => {
    if (!text) return;
    const match = text.match(REVIEW_COPY_PATTERN);
    if (match) {
      leaks.push({
        slideIndex,
        slideNumber: slideIndex + 1,
        field,
        matchedText: match[0],
        excerpt: text.trim().slice(0, 140),
      });
    }
  };

  slides.forEach((slide, slideIndex) => {
    checkField(slideIndex, "eyebrow", slide.eyebrow);
    checkField(slideIndex, "title", slide.title);
    checkField(slideIndex, "subtitle", slide.subtitle);
    checkField(slideIndex, "callout", slide.callout);
    slide.bullets?.forEach((b, idx) => {
      checkField(slideIndex, `bullets[${idx}]`, `${b.lead ? `${b.lead}: ` : ""}${b.body}`);
    });
    slide.metrics?.forEach((m, idx) => {
      checkField(slideIndex, `metrics[${idx}]`, `${m.value} ${m.label} ${m.note || ""}`);
    });
    slide.pillars?.forEach((p, idx) => {
      checkField(slideIndex, `pillars[${idx}]`, `${p.title} ${p.body} ${p.tag || ""}`);
    });
    if (slide.contrast) {
      checkField(slideIndex, "contrast.leftTitle", `${slide.contrast.leftTitle} ${slide.contrast.leftTag || ""}`);
      checkField(slideIndex, "contrast.rightTitle", `${slide.contrast.rightTitle} ${slide.contrast.rightTag || ""}`);
      slide.contrast.leftPoints.forEach((b, idx) =>
        checkField(slideIndex, `contrast.leftPoints[${idx}]`, `${b.lead} ${b.body}`),
      );
      slide.contrast.rightPoints.forEach((b, idx) =>
        checkField(slideIndex, `contrast.rightPoints[${idx}]`, `${b.lead} ${b.body}`),
      );
    }
    if (slide.quote) {
      checkField(slideIndex, "quote", `${slide.quote.quote} ${slide.quote.attribution} ${slide.quote.context || ""}`);
    }
    if (slide.matrix) {
      slide.matrix.quadrants.forEach((q, idx) =>
        checkField(slideIndex, `matrix.quadrants[${idx}]`, `${q.title} ${q.body} ${q.tag || ""}`),
      );
    }
    slide.processSteps?.forEach((st, idx) => {
      checkField(slideIndex, `processSteps[${idx}]`, `${st.title} ${st.body} ${st.metric || ""}`);
    });
    slide.roadmap?.forEach((r, idx) => {
      checkField(slideIndex, `roadmap[${idx}]`, `${r.title} ${r.actions.join(" ")} ${r.impact || ""}`);
    });
    if (slide.table) {
      checkField(slideIndex, "table.headers", slide.table.headers.join(" | "));
      slide.table.rows.forEach((row, rIdx) =>
        checkField(slideIndex, `table.rows[${rIdx}]`, row.join(" | ")),
      );
    }
    if (slide.visual) {
      checkField(slideIndex, "visual.caption", slide.visual.caption);
      checkField(slideIndex, "visual.sourceNote", slide.visual.sourceNote);
    }
  });

  return leaks;
}

// ---- 8. Deterministic Numeric Grounding Gate -------------------------------

const URL_PATTERN = /https?:\/\/\S+/gi;
const YEAR_PATTERN = /\b(?:19|20)\d{2}\b/g;
const DESIGNATOR_PATTERN =
  /\b(?:[A-Za-z]{1,6}-\d+(?:\.\d+)*[A-Za-z]?|v\d+(?:\.\d+)+|P(?:50|90|95|99)|Q[1-4]|AR\d+|CO2|CH4|N2O|H2O|PM2\.5|SO2|NOx|H100|B200|A100|L[1-4]|[345]G)\b/gi;
const ASPECT_OR_GRID_PATTERN = /\b\d+\s*[:x×]\s*\d+\b/gi;
const STRUCTURAL_ORDINAL_PATTERN =
  /\b(?:slide|phase|step|stage|part|act|chapter|figure|fig\.?|pillar|tier|level|option|section|horizon|layer|quarter)\s*#?0?\d+\b/gi;
const HYPHEN_STRUCTURAL_PATTERN =
  /\b\d+[\s-](?:stage|step|layer|phase|pillar|part|slide|column|point|act|track|way|fold|tier)\b/gi;

// Captures numeric token with optional surrounding unit/currency/multiplier context
const NUMERIC_TOKEN_WITH_CONTEXT =
  /(?:[$€£¥+-]\s*)?\d[\d,.]*(?:\s*(?:%|ppm|ppb|°[CF]|Gt|Mt|kt|GW|MW|kW|TW|kWh|MWh|GWh|TWh|ms|sec|s\b|min|hr|hrs|days?|months?|years?|x\b|×|K\b|M\b|B\b|T\b|bn\b|mn\b|trillion|billion|million|thousand))?/gi;
const PURE_NUMBER_RUN = /\d[\d,.]*/g;

function stripNonMeasurementDigits(text: string): string {
  return String(text || "")
    .replace(URL_PATTERN, " ")
    .replace(DESIGNATOR_PATTERN, " ")
    .replace(ASPECT_OR_GRID_PATTERN, " ")
    .replace(STRUCTURAL_ORDINAL_PATTERN, " ")
    .replace(HYPHEN_STRUCTURAL_PATTERN, " ")
    .replace(YEAR_PATTERN, " ");
}

function normalizeNumberToken(raw: string): string {
  const cleaned = raw.replace(/,/g, "").replace(/\.+$/, "");
  if (!cleaned) return "0";
  const num = Number(cleaned);
  if (Number.isFinite(num)) {
    return String(num);
  }
  return cleaned.replace(/^0+(?=\d)/, "") || "0";
}

function addNumberVariants(target: Set<string>, rawNum: string): void {
  const norm = normalizeNumberToken(rawNum);
  target.add(norm);
  const parsed = Number(norm);
  if (Number.isFinite(parsed)) {
    // Allow clean integer rounding equivalence (e.g. 94.2% in paper -> 94% in summary table)
    target.add(String(Math.round(parsed)));
    target.add(String(Math.floor(parsed)));
    target.add(String(Math.ceil(parsed)));
    target.add(parsed.toFixed(1).replace(/\.0$/, ""));
  }
}

/**
 * Extracts normalized numeric values stated in the source research text while ignoring years
 * (1900–2099), slide/phase ordinals, URLs, and code/model designators (F-22, GPT-5, v2.3, 16:9, 2x2).
 */
export function extractPaperNumbers(text: string): Set<string> {
  const found = new Set<string>();
  const stripped = stripNonMeasurementDigits(text);
  const matches = stripped.match(PURE_NUMBER_RUN);
  if (matches) {
    for (const token of matches) {
      addNumberVariants(found, token);
    }
  }
  return found;
}

export interface UngroundedNumberFinding {
  slideIndex: number;
  slideNumber: number;
  token: string;
  normalized: string;
  field: string;
  excerpt: string;
}

function isSubstantiveStatistic(fullMatch: string, digitsOnly: string): boolean {
  const norm = normalizeNumberToken(digitsOnly);
  const val = Number(norm);
  // Any decimal, currency, percentage, multiplier, or named unit is ALWAYS a substantive statistic
  if (/[$€£¥%×°]|(?:ppm|ppb|Gt|Mt|GW|MW|TW|ms|billion|million|trillion|thousand|\dx\b|\d[KMBT]\b)/i.test(fullMatch)) {
    return true;
  }
  if (digitsOnly.includes(".")) return true;
  // Bare small integers (0–5) without units are commonly structural ("3 takeaways", "2 tracks");
  // flag >= 6 so invented stats like "42" or "18" are caught without false positives on "3 pillars"
  return Number.isFinite(val) && val >= 6;
}

/**
 * Flags numeric tokens appearing in audience-visible slide copy or chart specs that do not appear
 * in the grounded source text (`paperNumbers`).
 */
export function findUngroundedSlideNumbers(
  slides: readonly SlideSpec[],
  paperNumbers: ReadonlySet<string>,
): UngroundedNumberFinding[] {
  // If source text had zero numeric tokens at all (e.g., purely qualitative brief), still flag invented stats
  const findings: UngroundedNumberFinding[] = [];

  const inspectText = (slideIndex: number, field: string, text?: string) => {
    if (!text) return;
    const stripped = stripNonMeasurementDigits(text);
    const seenOnField = new Set<string>();
    const matches = stripped.match(NUMERIC_TOKEN_WITH_CONTEXT);
    if (!matches) return;

    for (const fullMatch of matches) {
      const digitRuns = fullMatch.match(PURE_NUMBER_RUN);
      if (!digitRuns) continue;
      for (const digits of digitRuns) {
        if (!isSubstantiveStatistic(fullMatch, digits)) continue;
        const norm = normalizeNumberToken(digits);
        if (paperNumbers.has(norm) || seenOnField.has(norm)) continue;
        seenOnField.add(norm);
        findings.push({
          slideIndex,
          slideNumber: slideIndex + 1,
          token: fullMatch.trim(),
          normalized: norm,
          field,
          excerpt: text.trim().slice(0, 140),
        });
      }
    }
  };

  slides.forEach((slide, slideIndex) => {
    inspectText(slideIndex, "title", slide.title);
    inspectText(slideIndex, "subtitle", slide.subtitle);
    inspectText(slideIndex, "callout", slide.callout);
    slide.bullets?.forEach((b, idx) =>
      inspectText(slideIndex, `bullets[${idx}]`, `${b.lead ? `${b.lead}: ` : ""}${b.body}`),
    );
    slide.metrics?.forEach((m, idx) =>
      inspectText(slideIndex, `metrics[${idx}]`, `${m.value} ${m.label} ${m.note || ""}`),
    );
    slide.pillars?.forEach((p, idx) =>
      inspectText(slideIndex, `pillars[${idx}]`, `${p.title} ${p.body} ${p.tag || ""}`),
    );
    if (slide.contrast) {
      slide.contrast.leftPoints.forEach((b, idx) =>
        inspectText(slideIndex, `contrast.leftPoints[${idx}]`, `${b.lead} ${b.body}`),
      );
      slide.contrast.rightPoints.forEach((b, idx) =>
        inspectText(slideIndex, `contrast.rightPoints[${idx}]`, `${b.lead} ${b.body}`),
      );
    }
    if (slide.quote) {
      inspectText(slideIndex, "quote", slide.quote.quote);
    }
    if (slide.matrix) {
      slide.matrix.quadrants.forEach((q, idx) =>
        inspectText(slideIndex, `matrix.quadrants[${idx}]`, `${q.title} ${q.body}`),
      );
    }
    slide.processSteps?.forEach((st, idx) =>
      inspectText(slideIndex, `processSteps[${idx}]`, `${st.title} ${st.body} ${st.metric || ""}`),
    );
    slide.roadmap?.forEach((r, idx) =>
      inspectText(slideIndex, `roadmap[${idx}]`, `${r.title} ${r.actions.join(" ")} ${r.impact || ""}`),
    );
    if (slide.table) {
      slide.table.rows.forEach((row, rIdx) =>
        inspectText(slideIndex, `table.rows[${rIdx}]`, row.join(" | ")),
      );
    }
    if (slide.visual?.source === "render_chart" && slide.visual.chartSpec) {
      const cs = slide.visual.chartSpec;
      if (cs.points) {
        cs.points.forEach((pt, pIdx) => {
          const valStr = String(Math.abs(pt.value));
          const norm = normalizeNumberToken(valStr);
          if (Math.abs(pt.value) > 0 && !paperNumbers.has(norm)) {
            findings.push({
              slideIndex,
              slideNumber: slideIndex + 1,
              token: `${pt.value}${cs.unit || ""}`,
              normalized: norm,
              field: `visual.chartSpec.points[${pIdx}]`,
              excerpt: `${cs.title}: ${pt.label} = ${pt.value}${cs.unit || ""}`,
            });
          }
        });
      }
      if (cs.series) {
        cs.series.forEach((ser, sIdx) => {
          ser.values.forEach((v, vIdx) => {
            const norm = normalizeNumberToken(String(Math.abs(v)));
            if (Math.abs(v) > 0 && !paperNumbers.has(norm)) {
              findings.push({
                slideIndex,
                slideNumber: slideIndex + 1,
                token: `${v}${cs.unit || ""}`,
                normalized: norm,
                field: `visual.chartSpec.series[${sIdx}].values[${vIdx}]`,
                excerpt: `${cs.title} (${ser.name}): ${v}${cs.unit || ""}`,
              });
            }
          });
        });
      }
    }
  });

  return findings;
}

// ---- 9. Deterministic Layout Variety & Content Shaper ----------------------

export interface LayoutVarietyChange {
  slideIndex: number;
  from: SlideLayoutKind;
  to: SlideLayoutKind;
  reason:
    | "malformed-matrix-salvage"
    | "numeric-bullets-promoted"
    | "overlong-bullets-trimmed"
    | "section-cap"
    | "consecutive-duplicate-break"
    | "dominance-cap";
  detail?: string;
}

export interface LayoutNormalizationOptions {
  maxBullets?: number;
  maxSectionDividers?: number;
}

export interface LayoutNormalizationResult {
  slides: SlideSpec[];
  changes: LayoutVarietyChange[];
}

const LEADING_FIGURE_TOKEN =
  /^([+-−]?[$€£¥]?\d[\d,.]*(?:%|×|x|X|K|M|B|T|bn|mn|ppm|°C|°F|Gt|GW|ms|s)?)(?=\s|$|[—–\-:])(.*)$/i;

function parseNumericLeadingBullet(bullet: SlideBullet): SlideMetric | null {
  const combined = `${bullet.lead ? `${bullet.lead} ` : ""}${bullet.body || ""}`.trim();
  if (!combined) return null;

  // Case A: bullet.lead itself IS a crisp figure token (e.g., lead="$2.3B", body="Annual grid investment")
  const leadTrim = (bullet.lead || "").trim();
  const bodyTrim = (bullet.body || "").trim();
  if (leadTrim && bodyTrim) {
    const leadMatch = leadTrim.match(/^([+-−]?[$€£¥]?\d[\d,.]*(?:\s*(?:%|×|x|X|K|M|B|T|bn|mn|ppm|°C|°F|Gt|GW|ms|s))?)$/i);
    if (leadMatch && /\d/.test(leadMatch[1]) && !/^(?:19|20)\d{2}$/.test(leadMatch[1])) {
      const cleanedLabel = bodyTrim.replace(/^(?:of|in)\s+/i, "").trim();
      if (cleanedLabel.length >= 3) {
        return {
          value: leadMatch[1].replace(/\s+/g, " ").trim().slice(0, 20),
          label: cleanedLabel.slice(0, 44),
          note: cleanedLabel.length > 44 ? cleanedLabel.slice(0, 72) : undefined,
        };
      }
    }
  }

  // Case B: combined text starts with a figure token followed by descriptive prose
  const m = combined.match(LEADING_FIGURE_TOKEN);
  if (!m) return null;
  const rawToken = m[1].trim();
  if (!/\d/.test(rawToken)) return null;
  // Exclude bare years (2025, 2030) and bare list indices (1., 2.)
  if (/^(?:19|20)\d{2}$/.test(rawToken)) return null;
  if (/^\d+\.$/.test(rawToken)) return null;
  // Require figure shape (symbol/unit/multiplier OR value >= 10)
  const hasFigureMarker = /[$€£¥%×xX°KMBT]|ppm|Gt|GW|ms|bn|mn/i.test(rawToken) || rawToken.includes(".") || Number(rawToken.replace(/[^\d]/g, "")) >= 10;
  if (!hasFigureMarker) return null;

  const rest = m[2]
    .replace(/^[\s—–\-:]+/, "")
    .replace(/^(?:of|in)\s+/i, "")
    .trim();
  if (rest.length < 4) return null;
  return {
    value: rawToken.slice(0, 20),
    label: rest.slice(0, 44),
    note: rest.length > 44 ? rest.slice(0, 72) : undefined,
  };
}

function appendToSpeakerNotes(existing: string, addition: string): string {
  const cleanAdd = addition.trim();
  if (!cleanAdd) return existing;
  const base = (existing || "").trim();
  if (!base) return cleanAdd.slice(0, 1_500);
  if (base.includes(cleanAdd.slice(0, 40))) return base;
  return `${base} ${cleanAdd}`.slice(0, 1_500);
}

function convertSlideLayoutCompatible(slide: SlideSpec, target: SlideLayoutKind): SlideSpec | null {
  if (slide.layout === target) return null;

  // Never destroy a render_chart or existing_asset chart when converting away from split_visual_*
  const hasDataChart =
    slide.visual?.source === "render_chart" || slide.visual?.source === "existing_asset";

  if (target === "split_visual_left" && slide.layout === "split_visual_right") {
    return { ...slide, layout: "split_visual_left" };
  }
  if (target === "split_visual_right" && slide.layout === "split_visual_left") {
    return { ...slide, layout: "split_visual_right" };
  }

  // Convert section_divider -> three_pillars or split_visual_right
  if (slide.layout === "section_divider") {
    if (target === "three_pillars" && slide.pillars && slide.pillars.length >= 3) {
      const next: SlideSpec = { ...slide, layout: "three_pillars", pillars: slide.pillars.slice(0, 3) };
      delete next.sectionNumber;
      return next;
    }
    if (target === "split_visual_right" || target === "split_visual_left") {
      const bullets: SlideBullet[] =
        slide.bullets && slide.bullets.length > 0
          ? slide.bullets
          : [
              {
                lead: "Section Focus",
                body: slide.subtitle || slide.callout || slide.title,
              },
            ];
      const next: SlideSpec = { ...slide, layout: target, bullets };
      delete next.sectionNumber;
      return next;
    }
  }

  // Convert split_visual_* (without chart data) -> three_pillars / process_chevron_flow / two_column_contrast
  if ((slide.layout === "split_visual_right" || slide.layout === "split_visual_left") && !hasDataChart) {
    const bullets = slide.bullets || [];
    if (target === "three_pillars") {
      if (slide.pillars && slide.pillars.length >= 3) {
        return { ...slide, layout: "three_pillars", pillars: slide.pillars.slice(0, 3), visual: undefined };
      }
      if (bullets.length === 3) {
        const pillars: SlidePillar[] = bullets.map((b, idx) => ({
          number: `0${idx + 1}`,
          title: (b.lead || `Pillar ${idx + 1}`).slice(0, 44),
          body: (b.body || b.lead).slice(0, 195),
        }));
        return { ...slide, layout: "three_pillars", pillars, bullets: undefined, visual: undefined };
      }
    }
    if (target === "process_chevron_flow" && bullets.length >= 3 && bullets.length <= 5) {
      const processSteps: SlideProcessStep[] = bullets.map((b, idx) => ({
        step: `0${idx + 1}`,
        title: (b.lead || `Step ${idx + 1}`).slice(0, 34),
        body: (b.body || b.lead).slice(0, 145),
      }));
      return { ...slide, layout: "process_chevron_flow", processSteps, bullets: undefined, visual: undefined };
    }
    if (target === "two_column_contrast" && bullets.length === 4) {
      return {
        ...slide,
        layout: "two_column_contrast",
        contrast: {
          leftTitle: "Key Drivers",
          leftTag: "PART A",
          leftPoints: bullets.slice(0, 2),
          rightTitle: "Resulting Implications",
          rightTag: "PART B",
          rightPoints: bullets.slice(2, 4),
        },
        bullets: undefined,
        visual: undefined,
      };
    }
  }

  // Convert three_pillars -> process_chevron_flow or split_visual_left / split_visual_right
  if (slide.layout === "three_pillars" && slide.pillars && slide.pillars.length >= 2) {
    if (target === "process_chevron_flow") {
      const processSteps: SlideProcessStep[] = slide.pillars.slice(0, 4).map((p, idx) => ({
        step: p.number || `0${idx + 1}`,
        title: p.title.slice(0, 34),
        body: p.body.slice(0, 145),
        metric: p.tag?.slice(0, 28),
      }));
      return { ...slide, layout: "process_chevron_flow", processSteps, pillars: undefined };
    }
    if (target === "split_visual_left" || target === "split_visual_right") {
      const bullets: SlideBullet[] = slide.pillars.map(p => ({
        lead: p.title.slice(0, 44),
        body: p.body.slice(0, 155),
      }));
      return { ...slide, layout: target, bullets, pillars: undefined };
    }
  }

  // Convert process_chevron_flow -> three_pillars (if 3 steps) or split_visual_*
  if (slide.layout === "process_chevron_flow" && slide.processSteps && slide.processSteps.length >= 2) {
    if (target === "three_pillars" && slide.processSteps.length === 3) {
      const pillars: SlidePillar[] = slide.processSteps.map((st, idx) => ({
        number: st.step || `0${idx + 1}`,
        title: st.title.slice(0, 44),
        body: st.body.slice(0, 195),
        tag: st.metric?.slice(0, 32),
      }));
      return { ...slide, layout: "three_pillars", pillars, processSteps: undefined };
    }
    if (target === "split_visual_right" || target === "split_visual_left") {
      const bullets: SlideBullet[] = slide.processSteps.slice(0, 4).map(st => ({
        lead: st.title.slice(0, 44),
        body: st.body.slice(0, 155),
      }));
      return { ...slide, layout: target, bullets, processSteps: undefined };
    }
  }

  // Convert executive_summary -> big_stat_spotlight
  if (slide.layout === "executive_summary" && target === "big_stat_spotlight" && slide.metrics && slide.metrics.length >= 1) {
    const [hero, ...rest] = slide.metrics;
    const bullets: SlideBullet[] =
      slide.bullets && slide.bullets.length > 0
        ? slide.bullets
        : rest.slice(0, 3).map(m => ({
            lead: m.value,
            body: `${m.label}${m.note ? ` (${m.note})` : ""}`.slice(0, 155),
          }));
    return {
      ...slide,
      layout: "big_stat_spotlight",
      metrics: [hero],
      bullets: bullets.length > 0 ? bullets : undefined,
    };
  }

  // Convert two_column_contrast -> split_visual_left / split_visual_right
  if (slide.layout === "two_column_contrast" && slide.contrast && (target === "split_visual_left" || target === "split_visual_right")) {
    const merged: SlideBullet[] = [
      ...slide.contrast.leftPoints.slice(0, 2).map(p => ({
        lead: p.lead || slide.contrast!.leftTitle,
        body: p.body,
      })),
      ...slide.contrast.rightPoints.slice(0, 2).map(p => ({
        lead: p.lead || slide.contrast!.rightTitle,
        body: p.body,
      })),
    ];
    if (merged.length > 0) {
      return { ...slide, layout: target, bullets: merged, contrast: undefined };
    }
  }

  return null;
}

const INTERIOR_PROTECTED_LAYOUTS = new Set<SlideLayoutKind>([
  "cover",
  "closing_takeaways",
  "section_divider",
  "full_visual_showcase",
  "comparison_table",
  "two_by_two_matrix",
  "recommendations_roadmap",
  "quote_insight",
]);

/**
 * Deterministic post-model layout & content shaper:
 *  1. Salvages malformed `two_by_two_matrix` (`quadrants.length !== 4`) into `three_pillars` or `split_visual_right`
 *  2. Auto-promotes 2–4 numeric-leading bullets on plain bullet slides into metrics (`executive_summary` or `big_stat_spotlight`)
 *  3. Trims overlong bullet arrays (> `maxBullets`, default 5) cleanly into `speakerNotes`
 *  4. Caps `section_divider` at <= 3 (converting extras to `three_pillars` or `split_visual_right`)
 *  5. Eliminates consecutive duplicate layouts (and 3+ runs) via content-compatible swaps
 *  6. Enforces dominance cap `max(2, ceil(n / 4))` on interior layouts
 */
export function enforceLayoutVarietyAndNormalize(
  slidesInput: readonly SlideSpec[],
  opts: LayoutNormalizationOptions = {},
): LayoutNormalizationResult {
  const maxBullets = Math.max(3, opts.maxBullets ?? 5);
  const maxSectionDividers = Math.max(1, opts.maxSectionDividers ?? 3);
  const changes: LayoutVarietyChange[] = [];
  const slides: SlideSpec[] = slidesInput.map(s => ({ ...s }));

  // Pass 1: Salvage malformed two_by_two_matrix slides (`quadrants.length !== 4`)
  for (let i = 0; i < slides.length; i++) {
    const s = slides[i];
    if (s.layout !== "two_by_two_matrix") continue;
    const rawQuads = Array.isArray(s.matrix?.quadrants) ? s.matrix!.quadrants : [];
    if (rawQuads.length === 4) continue;

    if (rawQuads.length === 3) {
      const pillars: SlidePillar[] = rawQuads.map((q, idx) => ({
        number: `0${idx + 1}`,
        title: (q?.title || `Dimension ${idx + 1}`).slice(0, 44),
        body: (q?.body || "").slice(0, 195),
        tag: q?.tag?.slice(0, 32),
      }));
      slides[i] = { ...s, layout: "three_pillars", pillars, matrix: undefined };
      changes.push({
        slideIndex: i,
        from: "two_by_two_matrix",
        to: "three_pillars",
        reason: "malformed-matrix-salvage",
        detail: "3-quadrant matrix salvaged into three_pillars",
      });
    } else {
      const salvagedBullets: SlideBullet[] =
        rawQuads.length > 0
          ? rawQuads.slice(0, 4).map((q, idx) => ({
              lead: (q?.title || `Point ${idx + 1}`).slice(0, 44),
              body: (q?.body || "").slice(0, 155),
            }))
          : s.bullets || [{ lead: "Key Insight", body: s.callout || s.subtitle || s.title }];
      slides[i] = { ...s, layout: "split_visual_right", bullets: salvagedBullets, matrix: undefined };
      changes.push({
        slideIndex: i,
        from: "two_by_two_matrix",
        to: "split_visual_right",
        reason: "malformed-matrix-salvage",
        detail: `${rawQuads.length}-quadrant matrix salvaged into split_visual_right`,
      });
    }
  }

  // Pass 2: Auto-promote 2–4 numeric-leading bullets on plain bullet slides into metrics
  let hasExecSummary = slides.some(s => s.layout === "executive_summary");
  for (let i = 1; i < slides.length - 1; i++) {
    const s = slides[i];
    if (s.layout !== "split_visual_right" && s.layout !== "split_visual_left") continue;
    // Never overwrite slides carrying a data chart or pre-existing report visual
    if (s.visual?.source === "render_chart" || s.visual?.source === "existing_asset") continue;
    if (!s.bullets || s.bullets.length < 2 || s.bullets.length > 4) continue;

    const parsedMetrics = s.bullets.map(parseNumericLeadingBullet);
    if (!parsedMetrics.every((m): m is SlideMetric => m !== null)) continue;

    if (!hasExecSummary) {
      slides[i] = {
        ...s,
        layout: "executive_summary",
        callout: s.callout || s.subtitle || s.title,
        metrics: parsedMetrics,
        bullets: undefined,
        visual: undefined,
      };
      hasExecSummary = true;
      changes.push({
        slideIndex: i,
        from: s.layout,
        to: "executive_summary",
        reason: "numeric-bullets-promoted",
        detail: `Promoted ${parsedMetrics.length} numeric-leading bullets into metrics`,
      });
    } else {
      const [hero, ...rest] = parsedMetrics;
      const supportingBullets: SlideBullet[] = rest.map(m => ({
        lead: m.value,
        body: m.note || m.label,
      }));
      slides[i] = {
        ...s,
        layout: "big_stat_spotlight",
        metrics: [hero],
        bullets: supportingBullets,
        visual: undefined,
      };
      changes.push({
        slideIndex: i,
        from: s.layout,
        to: "big_stat_spotlight",
        reason: "numeric-bullets-promoted",
        detail: `Promoted ${parsedMetrics.length} numeric-leading bullets into big_stat_spotlight`,
      });
    }
  }

  // Pass 3: Trim overlong bullet arrays (> maxBullets) cleanly into speakerNotes
  for (let i = 0; i < slides.length; i++) {
    const s = slides[i];
    if (!s.bullets || s.bullets.length <= maxBullets) continue;
    const kept = s.bullets.slice(0, maxBullets);
    const overflow = s.bullets.slice(maxBullets);
    const overflowNote =
      "Additional points: " +
      overflow.map(b => (b.lead ? `${b.lead} — ${b.body}` : b.body)).join("; ") +
      ".";
    slides[i] = {
      ...s,
      bullets: kept,
      speakerNotes: appendToSpeakerNotes(s.speakerNotes, overflowNote),
    };
    changes.push({
      slideIndex: i,
      from: s.layout,
      to: s.layout,
      reason: "overlong-bullets-trimmed",
      detail: `Moved ${overflow.length} overflow bullet(s) into speakerNotes`,
    });
  }

  // Pass 4: Cap section_divider slides at <= maxSectionDividers (default 3)
  let sectionSeen = 0;
  for (let i = 0; i < slides.length; i++) {
    if (slides[i].layout !== "section_divider") continue;
    sectionSeen += 1;
    if (sectionSeen <= maxSectionDividers) continue;
    const prevLayout = slides[i - 1]?.layout;
    const nextLayout = slides[i + 1]?.layout;
    const preferredOrder: SlideLayoutKind[] =
      slides[i].pillars && slides[i].pillars!.length >= 3
        ? ["three_pillars", "split_visual_right", "split_visual_left"]
        : ["split_visual_right", "split_visual_left", "three_pillars"];
    const target =
      preferredOrder.find(t => t !== prevLayout && t !== nextLayout) || "split_visual_right";
    const converted = convertSlideLayoutCompatible(slides[i], target);
    if (converted) {
      slides[i] = converted;
      changes.push({
        slideIndex: i,
        from: "section_divider",
        to: target,
        reason: "section-cap",
      });
    }
  }

  const dominanceCap = Math.max(2, Math.ceil(slides.length / 4));

  const interiorHistogram = (): Map<SlideLayoutKind, number> => {
    const counts = new Map<SlideLayoutKind, number>();
    for (let i = 1; i < slides.length - 1; i++) {
      const l = slides[i].layout;
      if (l === "cover" || l === "closing_takeaways" || l === "section_divider") continue;
      counts.set(l, (counts.get(l) ?? 0) + 1);
    }
    return counts;
  };

  const candidatePoolFor = (s: SlideSpec): SlideLayoutKind[] => {
    switch (s.layout) {
      case "split_visual_right":
        return ["split_visual_left", "three_pillars", "process_chevron_flow", "two_column_contrast"];
      case "split_visual_left":
        return ["split_visual_right", "three_pillars", "process_chevron_flow", "two_column_contrast"];
      case "three_pillars":
        return ["process_chevron_flow", "split_visual_left", "split_visual_right"];
      case "process_chevron_flow":
        return ["three_pillars", "split_visual_right", "split_visual_left"];
      case "executive_summary":
        return ["big_stat_spotlight"];
      case "two_column_contrast":
        return ["split_visual_left", "split_visual_right"];
      default:
        return [];
    }
  };

  const pickCompatibleSwap = (index: number, requireUnderCap: boolean): SlideSpec | null => {
    const s = slides[index];
    const prevLayout = slides[index - 1]?.layout;
    const nextLayout = slides[index + 1]?.layout;
    const hist = interiorHistogram();
    const candidates = candidatePoolFor(s);
    if (!candidates.length) return null;

    // Rotate candidates deterministically by slide index for clean spread
    for (let k = 0; k < candidates.length; k++) {
      const cand = candidates[(index + k) % candidates.length];
      if (cand === s.layout || cand === prevLayout || cand === nextLayout) continue;
      if (requireUnderCap && (hist.get(cand) ?? 0) >= dominanceCap) continue;
      const converted = convertSlideLayoutCompatible(s, cand);
      if (converted) return converted;
    }
    // Second chance ignoring dominance cap when breaking a consecutive duplicate
    if (!requireUnderCap) return null;
    for (let k = 0; k < candidates.length; k++) {
      const cand = candidates[(index + k) % candidates.length];
      if (cand === s.layout || cand === prevLayout || cand === nextLayout) continue;
      const converted = convertSlideLayoutCompatible(s, cand);
      if (converted) return converted;
    }
    return null;
  };

  // Pass 5: Eliminate consecutive duplicate layouts (and 3+ runs) across interior slides
  for (let i = 1; i < slides.length - 1; i++) {
    if (slides[i].layout !== slides[i - 1].layout) continue;
    if (INTERIOR_PROTECTED_LAYOUTS.has(slides[i].layout)) continue;
    const swapped = pickCompatibleSwap(i, true);
    if (swapped) {
      const prev = slides[i].layout;
      slides[i] = swapped;
      changes.push({
        slideIndex: i,
        from: prev,
        to: swapped.layout,
        reason: "consecutive-duplicate-break",
      });
    }
  }

  // Pass 6: Enforce dominance cap `max(2, ceil(n / 4))` walking backward from the end of interior slides
  const hist = interiorHistogram();
  for (const [layout, count] of hist) {
    if (INTERIOR_PROTECTED_LAYOUTS.has(layout)) continue;
    let excess = count - dominanceCap;
    if (excess <= 0) continue;
    for (let i = slides.length - 2; i >= 1 && excess > 0; i--) {
      if (slides[i].layout !== layout) continue;
      const swapped = pickCompatibleSwap(i, true);
      if (!swapped) continue;
      slides[i] = swapped;
      excess -= 1;
      changes.push({
        slideIndex: i,
        from: layout,
        to: swapped.layout,
        reason: "dominance-cap",
      });
    }
  }

  return { slides, changes };
}

// ---- 10. Deck Timing Estimator & Editorial Health Summary ------------------

export interface DeckTimingEstimate {
  totalMinutes: number;
  totalSeconds: number;
  averageSecondsPerSlide: number;
  perSlideSeconds: number[];
  denseSlideIndices: number[];
}

function countWords(text?: string): number {
  const clean = String(text || "").trim();
  if (!clean) return 0;
  return clean.split(/\s+/).filter(Boolean).length;
}

export function visibleWordCountForSlide(slide: SlideSpec): number {
  let words = 0;
  words += countWords(slide.title);
  words += countWords(slide.subtitle);
  words += countWords(slide.callout);
  if (slide.bullets) {
    for (const b of slide.bullets) {
      words += countWords(b.lead) + countWords(b.body);
    }
  }
  if (slide.metrics) {
    for (const m of slide.metrics) {
      words += countWords(m.value) + countWords(m.label) + countWords(m.note);
    }
  }
  if (slide.pillars) {
    for (const p of slide.pillars) {
      words += countWords(p.title) + countWords(p.body) + countWords(p.tag);
    }
  }
  if (slide.contrast) {
    words += countWords(slide.contrast.leftTitle) + countWords(slide.contrast.rightTitle);
    for (const b of slide.contrast.leftPoints) words += countWords(b.lead) + countWords(b.body);
    for (const b of slide.contrast.rightPoints) words += countWords(b.lead) + countWords(b.body);
  }
  if (slide.quote) {
    words += countWords(slide.quote.quote) + countWords(slide.quote.attribution);
  }
  if (slide.matrix) {
    for (const q of slide.matrix.quadrants) words += countWords(q.title) + countWords(q.body);
  }
  if (slide.processSteps) {
    for (const st of slide.processSteps) words += countWords(st.title) + countWords(st.body);
  }
  if (slide.roadmap) {
    for (const r of slide.roadmap) words += countWords(r.title) + countWords(r.actions.join(" "));
  }
  if (slide.table) {
    words += countWords(slide.table.headers.join(" "));
    for (const row of slide.table.rows) words += countWords(row.join(" "));
  }
  return words;
}

export function estimateDeckTiming(slides: readonly SlideSpec[], wpm = 140): DeckTimingEstimate {
  const safeWpm = Math.max(80, Math.min(240, wpm));
  const perSlideSeconds: number[] = [];
  const denseSlideIndices: number[] = [];

  slides.forEach((slide, idx) => {
    const notesWords = countWords(slide.speakerNotes);
    const visWords = visibleWordCountForSlide(slide);
    // Use spoken speakerNotes when rich; otherwise estimate spoken delivery from visible slide copy
    const spokenWords = notesWords >= 18 ? notesWords : Math.max(notesWords, Math.round(visWords * 1.35));
    const spokenSec = (spokenWords / safeWpm) * 60;

    let floorSec = 25;
    let visualBonusSec = 0;
    if (slide.layout === "cover") floorSec = 18;
    else if (slide.layout === "section_divider") floorSec = 12;
    else if (slide.layout === "quote_insight") floorSec = 20;
    else if (slide.layout === "comparison_table" || slide.layout === "two_by_two_matrix") {
      floorSec = 35;
      visualBonusSec = 10;
    } else if (slide.visual?.source === "render_chart" || slide.layout === "full_visual_showcase") {
      floorSec = 32;
      visualBonusSec = 8;
    }

    const totalSlideSec = Math.round(Math.max(floorSec, spokenSec + visualBonusSec));
    perSlideSeconds.push(totalSlideSec);

    const isDense =
      (slide.layout !== "comparison_table" && slide.layout !== "recommendations_roadmap" && visWords > 82)
      || (slide.bullets?.length ?? 0) > 4
      || totalSlideSec > 110;
    if (isDense) denseSlideIndices.push(idx);
  });

  const totalSeconds = perSlideSeconds.reduce((a, b) => a + b, 0);
  const totalMinutes = Number((totalSeconds / 60).toFixed(1));
  const averageSecondsPerSlide = slides.length > 0 ? Math.round(totalSeconds / slides.length) : 0;

  return {
    totalMinutes,
    totalSeconds,
    averageSecondsPerSlide,
    perSlideSeconds,
    denseSlideIndices,
  };
}

export interface EditorialHealthSummary {
  score: number; // 0 – 100
  summary: string;
  slideCount: number;
  uniqueLayouts: number;
  consecutiveDuplicates: number;
  copyLeaks: number;
  ungroundedNumbers: number;
  denseSlides: number;
  estimatedMinutes: number;
}

export function computeEditorialHealthSummary(
  slides: readonly SlideSpec[],
  paperNumbers?: ReadonlySet<string>,
): EditorialHealthSummary {
  const leaks = detectAudienceCopyLeaks(slides);
  const ungrounded = paperNumbers ? findUngroundedSlideNumbers(slides, paperNumbers) : [];
  const timing = estimateDeckTiming(slides);

  const uniqueLayouts = new Set(slides.map(s => s.layout)).size;
  let consecutiveDuplicates = 0;
  for (let i = 1; i < slides.length; i++) {
    if (slides[i].layout === slides[i - 1].layout) consecutiveDuplicates += 1;
  }

  let score = 100;
  score -= Math.min(30, leaks.length * 10);
  score -= Math.min(25, ungrounded.length * 5);
  score -= Math.min(18, consecutiveDuplicates * 6);
  score -= Math.min(12, timing.denseSlideIndices.length * 3);
  if (slides.length >= 6 && uniqueLayouts < 4) score -= 8;
  const thinNotesCount = slides.filter(s => countWords(s.speakerNotes) < 12).length;
  score -= Math.min(10, Math.floor(thinNotesCount / 2) * 2);
  score = Math.max(0, Math.min(100, Math.round(score)));

  const summary =
    `Editorial ${score}/100 · ${slides.length} slides (~${timing.totalMinutes} min) · ` +
    `${uniqueLayouts} layouts · ${leaks.length} copy leak${leaks.length === 1 ? "" : "s"} · ` +
    `${ungrounded.length} ungrounded stat${ungrounded.length === 1 ? "" : "s"}`;

  return {
    score,
    summary,
    slideCount: slides.length,
    uniqueLayouts,
    consecutiveDuplicates,
    copyLeaks: leaks.length,
    ungroundedNumbers: ungrounded.length,
    denseSlides: timing.denseSlideIndices.length,
    estimatedMinutes: timing.totalMinutes,
  };
}

// ---- 11. Built-In Deterministic Self-Check ---------------------------------

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  // 1. Verify all 13 canonical arcs & 7 audience personas × 3 goals
  assert.equal(CANONICAL_ARCS.length, 13, "Expected exactly 13 canonical narrative arcs");
  const arcIds = new Set(CANONICAL_ARCS.map(a => a.id));
  assert.equal(arcIds.size, 13, "Expected 13 unique arc IDs");
  for (const arc of CANONICAL_ARCS) {
    assert.ok(arc.beats.length >= 4, `Arc ${arc.id} should have >= 4 beats`);
    for (const beat of arc.beats) {
      assert.ok(beat.targetIntensity >= 0 && beat.targetIntensity <= 1);
      assert.ok(["negative", "neutral", "positive"].includes(beat.targetValence));
    }
  }
  assert.equal(Object.keys(AUDIENCE_PERSONAS).length, 7, "Expected 7 audience personas");
  assert.equal(Object.keys(GOAL_PROFILES).length, 3, "Expected 3 presentation goals");

  // 2. Verify persona + goal inference + heuristic arc selection
  const eduPick = selectNarrativeArcHeuristic({
    topic: "Global Warming: Causes, Outcomes, Impacts, and Mitigations",
    audience: "college freshmen",
    instructions: "Create a 25-slide factual and engaging lecture deck with detailed speaker notes",
    slideCount: 25,
  });
  assert.equal(eduPick.persona.id, "students_educators");
  assert.equal(eduPick.goal, "inform");
  assert.equal(eduPick.arc.id, "learning_journey");

  const roadmapPick = selectNarrativeArcHeuristic({
    topic: "90-Day Enterprise Cloud Migration Roadmap",
    audience: "engineering leadership",
    instructions: "Phased rollout timeline with milestones and risk mitigations",
    deckMode: "technical",
    slideCount: 12,
  });
  assert.equal(roadmapPick.arc.id, "roadmap_future_state");

  const dataPick = selectNarrativeArcHeuristic({
    topic: "Q4 Cloud Inference Cost Benchmarks and Quantitative Comparison",
    audience: "CTO and principal architects",
    instructions: "Compare latency, throughput, and $/M tokens across architectures",
    deckMode: "technical",
    slideCount: 12,
  });
  assert.equal(dataPick.persona.id, "technical_experts");
  assert.equal(dataPick.arc.id, "data_storytelling");

  const boardPitch = selectNarrativeArcHeuristic({
    topic: "Autonomous CI Verification Investment Proposal",
    audience: "Board of Directors",
    instructions: "Build a persuasive business case to approve platform investment",
    deckMode: "executive",
    slideCount: 10,
  });
  assert.equal(boardPitch.persona.id, "executives");
  assert.equal(boardPitch.goal, "persuade");
  assert.ok(
    boardPitch.arc.id === "problem_solution" || boardPitch.arc.id === "what_is_what_could_be",
    `Expected problem_solution or what_is_what_could_be for board pitch, got ${boardPitch.arc.id}`,
  );

  // 3. Verify beat allocator mild end-bias & slide mapping
  assert.deepEqual(allocateBeatCounts(10, 4), [2, 2, 3, 3]);
  assert.deepEqual(allocateBeatCounts(7, 5), [1, 1, 1, 2, 2]);
  assert.deepEqual(allocateBeatCounts(3, 5), [1, 1, 1, 0, 0]);
  assert.deepEqual(allocateBeatCounts(0, 4), [0, 0, 0, 0]);
  assert.deepEqual(allocateBeatCounts(10, 0), []);

  const assignments25 = assignBeatsToSlides(25, eduPick.arc);
  assert.equal(assignments25.length, 25);
  assert.equal(assignments25[0].role, "cover");
  assert.equal(assignments25[24].role, "closing");
  assert.equal(assignments25.filter(a => a.role === "beat").length, 23);

  // 4. Verify waterfill markdown section budgeter NEVER chops off final Conclusions / Mitigations / Roadmap
  const longMd = [
    "## Executive Context\n\n" + "Background context sentence with verified data. ".repeat(140),
    "## Deep Empirical Analysis\n\n" + "Detailed regional empirical telemetry and model output. ".repeat(180),
    "## Mitigations & Solutions\n\nSolar and wind LCOE dropped 82% since 2010; grid storage scales rapidly.",
    "## Conclusions & Roadmap\n\nPhase 1 decarbonizes power grids; Phase 2 electrifies heavy transport by 2035.",
  ].join("\n\n");
  const budgeted = waterfillMarkdownSections(longMd, 2400);
  assert.ok(budgeted.length <= 2400, `Expected <= 2400 chars, got ${budgeted.length}`);
  assert.ok(budgeted.includes("## Executive Context"));
  assert.ok(budgeted.includes("## Deep Empirical Analysis"));
  assert.ok(budgeted.includes("## Mitigations & Solutions"), "Waterfill must preserve Mitigations section");
  assert.ok(budgeted.includes("82%"), "Short late section content must survive 100% intact");
  assert.ok(budgeted.includes("## Conclusions & Roadmap"), "Waterfill must preserve Conclusions & Roadmap");
  assert.ok(budgeted.includes("Phase 2 electrifies heavy transport"), "Final section body must survive intact");

  // 5. Verify audience-copy leak detector
  const leakySlides: SlideSpec[] = [
    {
      id: "slide_01",
      layout: "cover",
      title: "Clean Cover Title",
      speakerNotes: "Good presenter notes.",
    },
    {
      id: "slide_02",
      layout: "split_visual_right",
      title: "This slide shows how solar costs fell",
      bullets: [
        { lead: "Key takeaway here", body: "Costs fell rapidly as requested by the user." },
        { lead: "Evidence", body: "Citation needed for 2026 module pricing TBD." },
      ],
      speakerNotes: "Speaker notes explaining solar learning curves.",
    },
  ];
  const detectedLeaks = detectAudienceCopyLeaks(leakySlides);
  assert.ok(detectedLeaks.length >= 3, `Expected >= 3 copy leaks, got ${detectedLeaks.length}`);
  assert.ok(detectedLeaks.every(l => l.slideIndex === 1));

  // 6. Verify deterministic numeric grounding gate (ignoring years, designators, aspect ratios)
  const sourcePaper =
    "In 2026, atmospheric CO2 reached 427 ppm while global average warming hit 1.48°C above pre-industrial levels. " +
    "Utility-scale solar fell 82% since 2010, and F-22 telemetry on v2.3 systems ran at 18 ms P95 latency.";
  const paperNums = extractPaperNumbers(sourcePaper);
  assert.ok(paperNums.has("427"));
  assert.ok(paperNums.has("1.48"));
  assert.ok(paperNums.has("82"));
  assert.ok(!paperNums.has("2026"), "Years 1900-2099 must be excluded from paper numbers");
  assert.ok(!paperNums.has("22"), "Designator F-22 must be excluded from paper numbers");

  const groundingTestSlides: SlideSpec[] = [
    {
      id: "slide_01",
      layout: "executive_summary",
      title: "Global CO2 hit 427 ppm in 2026 as solar fell 82%",
      callout: "GPT-5 and F-22 style v2.3 sensors on 16:9 2x2 grids verified 1.48°C warming.",
      metrics: [
        { value: "427 ppm", label: "Atmospheric CO2", note: "2026 measurement" },
        { value: "63%", label: "Invented Stat", note: "Hallucinated share" },
      ],
      bullets: [{ lead: "Spend", body: "Requires $9.4B in unverified subsidies." }],
      speakerNotes: "Grounded note.",
    },
  ];
  const ungrounded = findUngroundedSlideNumbers(groundingTestSlides, paperNums);
  const flaggedTokens = ungrounded.map(u => u.normalized);
  assert.ok(flaggedTokens.includes("63"), "Must flag invented 63%");
  assert.ok(flaggedTokens.includes("9.4"), "Must flag invented $9.4B");
  assert.ok(!flaggedTokens.includes("427"), "Must NOT flag grounded 427 ppm");
  assert.ok(!flaggedTokens.includes("82"), "Must NOT flag grounded 82%");
  assert.ok(!flaggedTokens.includes("2026"), "Must NOT flag year 2026");
  assert.ok(!flaggedTokens.includes("5"), "Must NOT flag GPT-5");
  assert.ok(!flaggedTokens.includes("22"), "Must NOT flag F-22");
  assert.ok(!flaggedTokens.includes("16"), "Must NOT flag 16:9");

  // 7. Verify layout variety shaper (section cap, consecutive dupes, dominance cap, numeric promo, matrix salvage, bullet trim)
  const messySlides: SlideSpec[] = [
    { id: "s1", layout: "cover", title: "Deck Cover", speakerNotes: "Welcome to our talk." },
    { id: "s2", layout: "section_divider", sectionNumber: "01", title: "Part One", speakerNotes: "Intro part 1." },
    {
      id: "s3",
      layout: "split_visual_right",
      title: "Headline Numbers Prove Rapid Adoption",
      bullets: [
        { lead: "", body: "40% of coastal homes are underinsured" },
        { lead: "", body: "$2.3B in annual storm recovery spending" },
        { lead: "", body: "3x faster recovery with pre-positioned reserves" },
      ],
      speakerNotes: "Three major figures anchor the case.",
    },
    {
      id: "s4",
      layout: "two_by_two_matrix",
      title: "Malformed 3-Quadrant Matrix",
      matrix: {
        xAxisLabel: "EFFORT",
        xLowLabel: "Low",
        xHighLabel: "High",
        yAxisLabel: "IMPACT",
        yLowLabel: "Low",
        yHighLabel: "High",
        quadrants: [
          { title: "Q1", body: "First option" },
          { title: "Q2", body: "Second option" },
          { title: "Q3", body: "Third option" },
        ],
      },
      speakerNotes: "Matrix note.",
    },
    {
      id: "s5",
      layout: "split_visual_right",
      title: "Overlong Bullets Slide",
      bullets: [
        { lead: "A", body: "First point explaining system context." },
        { lead: "B", body: "Second point explaining architecture." },
        { lead: "C", body: "Third point explaining latency." },
        { lead: "D", body: "Fourth point explaining security." },
        { lead: "E", body: "Fifth point explaining reliability." },
        { lead: "F", body: "Sixth overflow point moved to notes." },
        { lead: "G", body: "Seventh overflow point moved to notes." },
      ],
      speakerNotes: "Original notes.",
    },
    {
      id: "s6",
      layout: "split_visual_right",
      title: "Consecutive Duplicate 1",
      bullets: [
        { lead: "Alpha", body: "Point alpha." },
        { lead: "Beta", body: "Point beta." },
        { lead: "Gamma", body: "Point gamma." },
      ],
      speakerNotes: "Duplicate 1.",
    },
    {
      id: "s7",
      layout: "split_visual_right",
      title: "Consecutive Duplicate 2",
      bullets: [
        { lead: "One", body: "Point one." },
        { lead: "Two", body: "Point two." },
        { lead: "Three", body: "Point three." },
      ],
      speakerNotes: "Duplicate 2.",
    },
    { id: "s8", layout: "section_divider", sectionNumber: "02", title: "Part Two", speakerNotes: "Part 2." },
    { id: "s9", layout: "section_divider", sectionNumber: "03", title: "Part Three", speakerNotes: "Part 3." },
    { id: "s10", layout: "section_divider", sectionNumber: "04", title: "Excess Section Four", subtitle: "Should convert cleanly.", speakerNotes: "Part 4." },
    { id: "s11", layout: "closing_takeaways", title: "Closing", bullets: [{ lead: "Done", body: "Key closing takeaway." }], speakerNotes: "Thank you." },
  ];

  const shaped = enforceLayoutVarietyAndNormalize(messySlides);
  assert.equal(shaped.slides.length, messySlides.length);
  assert.equal(shaped.slides[0].layout, "cover");
  assert.equal(shaped.slides[10].layout, "closing_takeaways");
  assert.equal(shaped.slides[2].layout, "executive_summary", "Numeric-leading bullets should auto-promote to metrics");
  assert.equal(shaped.slides[2].metrics?.length, 3);
  assert.equal(shaped.slides[3].layout, "three_pillars", "3-quadrant matrix should salvage to three_pillars");
  assert.equal(shaped.slides[4].bullets?.length, 5, "Overlong bullets (>5) must trim to 5");
  assert.ok(shaped.slides[4].speakerNotes.includes("Sixth overflow point"), "Trimmed bullets must move to speakerNotes");
  assert.ok(
    shaped.slides.filter(s => s.layout === "section_divider").length <= 3,
    "Section dividers must be capped at <= 3",
  );
  assert.notEqual(shaped.slides[5].layout, shaped.slides[4].layout, "Consecutive duplicate layout must be broken");
  assert.notEqual(shaped.slides[6].layout, shaped.slides[5].layout, "3+ run must be broken");

  // 7b. Verify dominance cap max(2, ceil(n/4)) on monotonous interior layouts
  const monotonousSlides: SlideSpec[] = [
    { id: "m0", layout: "cover", title: "Cover", speakerNotes: "Intro." },
    ...Array.from({ length: 8 }, (_, idx) => ({
      id: `m${idx + 1}`,
      layout: "split_visual_right" as SlideLayoutKind,
      title: `Topic ${idx + 1}`,
      bullets: [
        { lead: "Driver", body: `Key driver ${idx + 1} explained concisely.` },
        { lead: "Mechanism", body: `Core mechanism ${idx + 1} explained concisely.` },
        { lead: "Outcome", body: `Observed outcome ${idx + 1} explained concisely.` },
      ],
      speakerNotes: `Detailed presenter explanation for slide ${idx + 2}.`,
    })),
    { id: "m9", layout: "closing_takeaways", title: "Closing", bullets: [{ lead: "Done", body: "Wrap up." }], speakerNotes: "End." },
  ];
  const balanced = enforceLayoutVarietyAndNormalize(monotonousSlides);
  const domCap = Math.max(2, Math.ceil(monotonousSlides.length / 4)); // 3
  const domCounts = new Map<SlideLayoutKind, number>();
  for (let i = 1; i < balanced.slides.length - 1; i++) {
    const l = balanced.slides[i].layout;
    domCounts.set(l, (domCounts.get(l) ?? 0) + 1);
    assert.notEqual(l, balanced.slides[i - 1].layout, "Balanced deck must have zero consecutive duplicate layouts");
  }
  for (const [l, c] of domCounts) {
    assert.ok(c <= domCap, `Interior layout ${l} exceeded dominance cap ${domCap} (got ${c})`);
  }

  // 8. Verify timing & editorial health summary
  const timing = estimateDeckTiming(shaped.slides);
  assert.ok(timing.totalMinutes > 2 && timing.perSlideSeconds.length === shaped.slides.length);
  const health = computeEditorialHealthSummary(shaped.slides, paperNums);
  assert.ok(health.score >= 0 && health.score <= 100);
  assert.ok(health.summary.includes("Editorial "));

  console.log(
    `narrative-engine self-check ✓ (13 arcs, 7 personas × 3 goals, beat allocator, waterfill budgeter, grounding gate, layout shaper [${shaped.changes.length} fixes], ${health.summary})`,
  );
}
