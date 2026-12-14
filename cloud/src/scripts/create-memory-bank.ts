// CLI helper to create or list Vertex AI Memory Banks for Meeker.
// Usage: npm run create:memory-bank [list|create] [display-name]
import { createCloudMemoryBank, listCloudMemoryBanks } from "../services/memory";

try { (process as any).loadEnvFile?.(); } catch {}

const [cmd = "create", name = "meeker-memory-bank"] = process.argv.slice(2);

(async () => {
  if (cmd === "list") {
    const banks = await listCloudMemoryBanks();
    console.log(JSON.stringify(banks, null, 2));
    return;
  }
  const created = await createCloudMemoryBank({ displayName: name });
  console.log("Created Vertex AI Memory Bank:");
  console.log(JSON.stringify(created, null, 2));
  console.log(`\nAdd to cloud/.env or Cloud Run env vars:\nVERTEX_AI_AGENT_ENGINE_ID=${created.agentEngineId}`);
})().catch(err => {
  console.error("Failed:", err?.message || err);
  process.exit(1);
});
