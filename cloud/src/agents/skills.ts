// Skill registry — one entry per kind of structured action item the intent classifier extracts.
// Prompt criteria and Zod outputSchema are generated from this single source of truth.
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";
import { z } from "zod";

export interface Skill {
  name: string;
  arrayDescription: string;
  description: string;
  itemSchema: z.ZodObject<z.ZodRawShape>;
}

const calendarSkill: Skill = {
  name: "calendarEvents",
  arrayDescription: "List of calendar events that should be scheduled.",
  description: `(array of objects) Things that HAPPEN on a timeline — you attend them or they occur over a span of time (appointments, meetings, trips, birthdays). Use a calendar event when the TIME ITSELF matters: either a specific clock time you must be present for ("groomer tomorrow at 9", "dinner with Sam at 7"), OR a whole day/days something occupies even without a clock time ("driving to Yosemite tomorrow", "my sister's birthday Friday"). DO NOT use a calendar event for an action you merely need to finish by some point — that is a task with a dueDate (see #3). DO NOT include vague aspirations. Set "uncertain": true when the commitment, date, or time is vague, else false. Each object must have:
   - "title": (string) Event summary/title
   - "description": (string) Event description/context
   - "allDay": (boolean) true if it spans whole day(s) with no specific clock time; false for timed events.
   - "start": (string) Start as ISO-8601 (use current local time to resolve relative dates). For all-day events use 00:00.
   - "end": (string) End as ISO-8601. Default to 30 minutes after start when no duration is implied.
   - "uncertain": (boolean)
   - "explicitCommand": (boolean) true ONLY when the speaker directly instructs that this be put on their calendar ("add that to my calendar", "schedule it for 5pm"). Merely mentioning a plan is false.
   - "sourceText": (string) The exact verbatim words from the transcript that triggered this event.
   - "speaker": (string) Optional speaker label who mentioned or is participating in this event. Empty string "" if unspecified.`,
  itemSchema: z.object({
    title: z.string().describe("Event summary/title"),
    description: z.string().describe("Event description/context"),
    start: z.string().describe("Start time as ISO-8601 string"),
    end: z.string().describe("End time as ISO-8601 string"),
    uncertain: z.boolean().describe("Whether there is uncertainty about the event commitment or details"),
    allDay: z.boolean().describe("True if it spans whole day(s) with no specific clock time"),
    explicitCommand: z.boolean().describe("True only when the speaker directly instructed adding this to their calendar"),
    sourceText: z.string().describe("Verbatim transcript phrase that triggered this event"),
    speaker: z.string().optional().describe("Speaker or participant associated with this event"),
  }),
};

const tasksSkill: Skill = {
  name: "tasks",
  arrayDescription: "Actionable todo checklist items found in the text.",
  description: `(array of objects) Things the USER personally needs to DO and check off — human errands/commitments rather than AI deliverables ("water the plants", "renew my passport", "email John", "buy groceries"). Actively capture conversational commitments, obligations, follow-ups, and action items ("I need to...", "I will handle...", "We should follow up with...", "Don't forget to..."). NEVER put requests asking Meeker/the assistant to answer a question, list its own capabilities/features, research a topic, write a white paper, build a Google Slides presentation/slide deck, create an infographic/visual poster, create a video overview/explainer video, or create a Google Sheet/spreadsheet into "tasks" — those belong in "searchQueries"! If the action has a deadline, capture it in "dueDate"; if it must happen AT a specific clock time you attend, it is a calendar event. DO NOT include vague moods. Set "uncertain": true when the task or details are vague, else false. Each object must have:
   - "title": (string) Compact, widget-friendly title of the task
   - "notes": (string) Any descriptions, sub-items, or context
   - "dueDate": (string) Deadline as ISO date "YYYY-MM-DD" if bounded; empty string "" if open-ended.
   - "uncertain": (boolean)
   - "explicitCommand": (boolean) true ONLY when the speaker directly instructs logging it ("add that to my to-do list", "remind me to..."). Plain statements of intent are false. Also false if they say NOT to add it yet.
   - "sourceText": (string) The exact verbatim words from the transcript that triggered this task.
   - "assignee": (string) Optional speaker who committed to or was assigned this task. Empty string "" if unspecified.
   - "requestedBy": (string) Optional speaker who requested this task. Empty string "" if unspecified.
GUIDANCE (tasks vs events): prefer a TASK WITH A dueDate over inventing a fake event time.`,
  itemSchema: z.object({
    title: z.string().describe("Compact title of the task"),
    notes: z.string().describe("Any descriptions, sub-items, or context"),
    uncertain: z.boolean().describe("Whether the task itself or its details are vague or uncertain"),
    dueDate: z.string().describe("Deadline as ISO date YYYY-MM-DD if bounded, else empty string"),
    explicitCommand: z.boolean().describe("True only when the speaker directly instructed logging this to their to-do list"),
    sourceText: z.string().describe("Verbatim transcript phrase that triggered this task"),
    assignee: z.string().optional().describe("Speaker assigned to or volunteering for this task"),
    requestedBy: z.string().optional().describe("Speaker who requested or assigned this task"),
  }),
};

const searchSkill: Skill = {
  name: "searchQueries",
  arrayDescription: "Research questions, white paper briefs, Google Slides presentation requests, Google Sheets data requests, Infographic requests, or Video Overview requests.",
  description: `(array of objects) Include multi-source web research questions, comparisons, requests asking Meeker to list or explain its own capabilities/features ("what can Meeker do?"), AND any direct requests for Meeker to generate a Studio deliverable: a Google Slides deck / presentation ("create a 25-slide Google slide deck on global warming..."), a Google Sheet / spreadsheet ("find me EV SUV pricing and make a Google Sheet"), an Infographic / visual poster ("create a portrait/landscape infographic on..."), a Video Overview / explainer video ("make a video overview of...", "create a cinematic video on..."), or a White Paper / research report ("write a white paper on..."). NEVER put math solving/calculations ("solve y=x^2-8x+15", "factor ...", "integral of sin(x)"), graphing/charting/plotting requests ("now graph it", "chart it", "plot y = sin(x)"), or casual follow-up chat into "searchQueries" — those are handled directly in chat without creating a research project! Do NOT place AI questions, capability lists, presentation, spreadsheet, infographic, video, or white-paper requests in "tasks". Each object must have:
   - "query": (string) Clean topic or research title (e.g., "Global Warming: Causes, Outcomes, Impacts & Mitigations", "best coffee shops in Kyoto")
   - "explicitCommand": (boolean) true ONLY when the speaker directly asks for the search or deliverable to be created ("look that up", "create a Google slide deck...", "make a Google Sheet...", "make a landscape infographic on...", "make a video overview of...", "write a white paper on..."). Passing curiosity is false.
   - "requestedArtifact": ("research" | "whitepaper" | "slides" | "sheet" | "infographic" | "video" | "tutorial") Set "slides" when the user asks to create a Google Slides deck / slide deck / presentation; "sheet" when asking for a Google Sheet / spreadsheet / data table; "infographic" when asking for an infographic or visual one-page poster; "video" when asking for a video overview, explainer video, or cinematic video; "tutorial" when asking to tutor an assignment, create a step-by-step tutorial, or build a worked study guide (e.g. "Alex, tutor these for me", "create a tutorial on..."); "whitepaper" when asking for "deep research", a full white paper, or a thorough/comprehensive research report; otherwise "research".
   - "requestedSlideCount": (number, optional) Exact requested slide count (5–30) if the user specified one (e.g., 25 for "25 slides").
   - "requestedInfographicOrientation": ("portrait" | "landscape", optional) Orientation for an infographic ("portrait" for vertical 3:4 poster/mobile; "landscape" for widescreen 16:9).
   - "audience": (string, optional) Target audience if specified (e.g., "college freshmen", "executive board").
   - "instructions": (string, optional) Full content & style instructions (required topics/angles, tone like "factual and engaging", speaker notes requirement, etc.).
   - "whitePaper": (boolean) true when requestedArtifact is "whitepaper", else false.
   - "sourceText": (string) The exact verbatim words from the transcript that triggered this query.`,
  itemSchema: z.object({
    query: z.string(),
    explicitCommand: z.boolean().describe("True only when the speaker directly asked for this search or studio deliverable to be created"),
    requestedArtifact: z.enum(["research", "whitepaper", "slides", "sheet", "infographic", "video", "tutorial"]).optional().describe("AI deliverable type requested by the user"),
    requestedSlideCount: z.number().int().min(5).max(30).optional().describe("Exact slide count requested (5-30) when requestedArtifact is slides"),
    requestedInfographicOrientation: z.enum(["portrait", "landscape"]).optional().describe("Orientation when requestedArtifact is infographic"),
    audience: z.string().optional().describe("Target audience if specified, e.g. college freshmen"),
    instructions: z.string().optional().describe("Specific content coverage, tone, or speaker notes instructions"),
    whitePaper: z.boolean().optional().describe("True only when the speaker explicitly requested a full white paper or formal visual report"),
    sourceText: z.string().describe("Verbatim transcript phrase that triggered this query"),
  }),
};

// Keep calendar -> tasks -> search order so calendar's "(see #3)" reference holds.
export const SKILLS: Skill[] = [calendarSkill, tasksSkill, searchSkill];

export function skillSchemaProperties(): Record<string, z.ZodTypeAny> {
  return Object.fromEntries(
    SKILLS.map(s => [s.name, z.array(s.itemSchema).describe(s.arrayDescription)]),
  );
}

if (import.meta.url && process.argv[1] === fileURLToPath(import.meta.url)) {
  const props = skillSchemaProperties();
  assert.deepEqual(Object.keys(props), ["calendarEvents", "tasks", "searchQueries"]);
  assert.equal(SKILLS.findIndex(s => s.name === "tasks"), 1);
  console.log("skills self-check ✓");
}
