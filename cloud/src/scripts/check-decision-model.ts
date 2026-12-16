import assert from "node:assert/strict";
import type { DecisionsClientLike } from "../services/decisions";

async function checkDecisionModel(override: string | undefined, expected: string) {
  if (override === undefined) delete process.env.GEMINI_DECISION_MODEL;
  else process.env.GEMINI_DECISION_MODEL = override;

  // The service reads its model once at startup. Use a fresh module for each configuration.
  const service: typeof import("../services/decisions") =
    await import(`../services/decisions.ts?config=${encodeURIComponent(override ?? "unset")}`);
  assert.equal(service.GEMINI_DECISION_MODEL, expected);

  const models: string[] = [];
  const client: DecisionsClientLike = {
    decisions: {
      create: async ({ model }) => {
        models.push(model);
        return { answers: {} };
      },
    },
  };

  await service.evaluateSlideThumbnailsWithDecisions(
    [{ slideId: "slide_1", layout: "cover", pngBase64: "AAAA" }], { client },
  );
  await service.gradeResearchSourcesWithDecisions(
    "Planning", [{ title: "Plan", uri: "https://example.org/plan" }], { client },
  );
  await service.evaluateAutonomyGateWithDecisions({
    transcript: "Remind me to buy milk.", item: { kind: "task", title: "Buy milk" },
    autonomyMode: "consent", client,
  });
  await service.triageMeetingChunkWithDecisions("Let's ship on Friday.", { client });
  await service.routeReminderListWithDecisions({
    itemTitle: "Buy milk", availableLists: ["Groceries", "Work"], client,
  });
  assert.deepEqual(models, Array(5).fill(expected));
}

await checkDecisionModel(undefined, "gemini-decision-2");
await checkDecisionModel("  ", "gemini-decision-2");
await checkDecisionModel(" test-model ", "test-model");
console.log("decision model self-check ✓");
