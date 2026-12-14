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

P8_B64="$(base64 < "$P8_FILE" | tr -d '\n')"
TMP_ENV="$(mktemp)"
chmod 600 "$TMP_ENV"
trap 'rm -f "$TMP_ENV"' EXIT

cat > "$TMP_ENV" <<EOF
APNS_KEY_ID: "${KEY_ID}"
APNS_TEAM_ID: "${TEAM_ID}"
APNS_BUNDLE_ID: "${BUNDLE_ID}"
APNS_PRIVATE_KEY: "${P8_B64}"
EOF

echo "Updating APNs env vars on Cloud Run service '${SERVICE}' (${PROJECT} / ${REGION})..."
gcloud run services update "$SERVICE" \
  --project="$PROJECT" \
  --region="$REGION" \
  --update-env-vars="APNS_KEY_ID=${KEY_ID},APNS_TEAM_ID=${TEAM_ID},APNS_BUNDLE_ID=${BUNDLE_ID},APNS_PRIVATE_KEY=${P8_B64}" \
  --quiet

echo "Done! Verify with GET /api/health -> apnsConfigured: true"
