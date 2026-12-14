#!/usr/bin/env bash
# Configure Apple APNs (.p8 Auth Key) on your Cloud Run Meeker backend to enable true
# Lock Screen / background server push notifications (Morning Briefings, Research Ready,
# White Papers, Google Slides, and Google Sheets).
#
# Usage:
#   ./scripts/configure-apns.sh \
#     --project your-gcp-project-id \
#     --region us-central1 \
#     --key-id YOUR_10_CHAR_KEY_ID \
#     --team-id YOUR_10_CHAR_TEAM_ID \
#     --p8-file /path/to/AuthKey_XXXXXXXXXX.p8
set -euo pipefail

PROJECT=""
REGION="us-central1"
SERVICE="meeker-cloud"
BUNDLE_ID="com.meeker.app"
KEY_ID=""
TEAM_ID=""
P8_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$2"; shift 2 ;;
    --region) REGION="$2"; shift 2 ;;
    --service) SERVICE="$2"; shift 2 ;;
    --bundle-id) BUNDLE_ID="$2"; shift 2 ;;
    --key-id) KEY_ID="$2"; shift 2 ;;
    --team-id) TEAM_ID="$2"; shift 2 ;;
    --p8-file) P8_FILE="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$PROJECT" || -z "$KEY_ID" || -z "$TEAM_ID" || -z "$P8_FILE" ]]; then
  echo "Error: --project, --key-id, --team-id, and --p8-file are required." >&2
  exit 1
fi
if [[ ! -f "$P8_FILE" ]]; then
  echo "Error: .p8 file not found: $P8_FILE" >&2
  exit 1
fi
if command -v openssl >/dev/null 2>&1; then
  if ! openssl ec -in "$P8_FILE" -noout >/dev/null 2>&1 && ! openssl pkey -in "$P8_FILE" -noout >/dev/null 2>&1; then
    echo "Error: '$P8_FILE' is not a valid PEM EC private key (.p8)." >&2
    exit 1
  fi
fi

P8_B64="$(base64 < "$P8_FILE" | tr -d '\n')"

echo "Updating APNs env vars on Cloud Run service '${SERVICE}' (${PROJECT} / ${REGION})..."
gcloud run services update "$SERVICE" \
  --project="$PROJECT" \
  --region="$REGION" \
  --update-env-vars="APNS_KEY_ID=${KEY_ID},APNS_TEAM_ID=${TEAM_ID},APNS_BUNDLE_ID=${BUNDLE_ID},APNS_PRIVATE_KEY=${P8_B64}" \
  --quiet

SERVICE_URL="$(gcloud run services describe "$SERVICE" --project="$PROJECT" --region="$REGION" --format="value(status.url)" --quiet 2>/dev/null || true)"
if [[ -n "$SERVICE_URL" ]]; then
  echo "Verifying ${SERVICE_URL}/api/health ..."
  curl -sS "${SERVICE_URL}/api/health" | grep -E '"apnsConfigured":true' && echo "" && echo "APNs live & verified ✓" || echo "Warning: check /api/health output above."
else
  echo "Done! Verify with GET /api/health -> apnsConfigured: true"
fi
