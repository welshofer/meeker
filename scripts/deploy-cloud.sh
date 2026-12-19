#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID="${GOOGLE_CLOUD_PROJECT:-${1:-}}"
REGION="${REGION:-us-central1}"
SERVICE_NAME="${SERVICE_NAME:-meeker-cloud}"
GEMINI_MODEL="${GEMINI_MODEL:-gemini-4-hydrogen}"
AGENT_ENGINE_ID="${VERTEX_AI_AGENT_ENGINE_ID:-}"

if [[ -z "$PROJECT_ID" ]]; then
  echo "Usage: GOOGLE_CLOUD_PROJECT=<project-id> ./scripts/deploy-cloud.sh"
  echo "   or: ./scripts/deploy-cloud.sh <project-id>"
  exit 1
fi

echo "==> Deploying Meeker Cloud Run service to project: $PROJECT_ID ($REGION)"
gcloud config set project "$PROJECT_ID"

echo "==> Enabling required GCP APIs..."
gcloud services enable \
  aiplatform.googleapis.com \
  run.googleapis.com \
  cloudbuild.googleapis.com \
  artifactregistry.googleapis.com \
  firestore.googleapis.com \
  firebase.googleapis.com \
  identitytoolkit.googleapis.com \
  speech.googleapis.com \
  calendar-json.googleapis.com \
  tasks.googleapis.com \
  drive.googleapis.com \
  slides.googleapis.com

echo "==> Deploying Cloud Run service from source (cloud/)..."
ENV_VARS="GOOGLE_GENAI_USE_VERTEXAI=true,GOOGLE_CLOUD_PROJECT=${PROJECT_ID},FIREBASE_PROJECT_ID=${PROJECT_ID},GOOGLE_CLOUD_LOCATION=global,VERTEX_AI_LOCATION=${REGION},GEMINI_MODEL=${GEMINI_MODEL},ALLOW_SANDBOX_AUTH=false"
if [[ -n "$AGENT_ENGINE_ID" ]]; then
  ENV_VARS="${ENV_VARS},VERTEX_AI_AGENT_ENGINE_ID=${AGENT_ENGINE_ID}"
fi

gcloud run deploy "$SERVICE_NAME" \
  --source ./cloud \
  --region "$REGION" \
  --platform managed \
  --allow-unauthenticated \
  --memory 4Gi \
  --cpu 2 \
  --no-cpu-throttling \
  --timeout 3600 \
  --concurrency 20 \
  --session-affinity \
  --update-env-vars "$ENV_VARS"

URL=$(gcloud run services describe "$SERVICE_NAME" --project "$PROJECT_ID" --region "$REGION" --format 'value(status.url)')
echo ""
echo "==> Meeker Cloud Run is LIVE!"
echo "    URL:     $URL"
echo "    Health:  ${URL}/api/health"
echo "    OpenAPI: ${URL}/api/openapi.json"
echo ""
echo "Paste this URL into Meeker iOS -> Settings -> Cloud Run URL."

if command -v firebase >/dev/null 2>&1; then
  echo "==> Deploying Firestore security rules & indexes..."
  (cd firebase && firebase deploy --only firestore --project "$PROJECT_ID")
else
  echo "Note: Install firebase-tools (npm i -g firebase-tools) to deploy firebase/firestore.rules."
fi
