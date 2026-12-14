#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="setup"

for arg in "$@"; do
  case "$arg" in
    --doctor) MODE="doctor" ;;
    --help|-h)
      echo "Usage: ./scripts/setup-local.sh [--doctor]"
      echo ""
      echo "  (default)  Copy missing local config templates (.env, .firebaserc, Local.xcconfig,"
      echo "             terraform.tfvars) non-destructively and run environment checks."
      echo "  --doctor   Check required tools and local configuration files without modifying anything."
      exit 0
      ;;
  esac
done

copy_if_missing() {
  local src="$1"
  local dst="$2"
  if [ -f "$dst" ]; then
    echo "  [keep]   ${dst#"$ROOT_DIR/"} (already exists)"
  elif [ -f "$src" ]; then
    cp "$src" "$dst"
    echo "  [create] ${dst#"$ROOT_DIR/"} (copied from ${src#"$ROOT_DIR/"})"
  else
    echo "  [warn]   Template missing: ${src#"$ROOT_DIR/"}"
  fi
}

check_cmd() {
  local cmd="$1"
  local label="$2"
  local required="$3"
  local ver_flag="${4:---version}"
  if command -v "$cmd" >/dev/null 2>&1; then
    local ver
    ver="$("$cmd" "$ver_flag" 2>&1 | head -n 1 || true)"
    echo "  [ok]     $label ($ver)"
  elif [ "$required" = "required" ]; then
    echo "  [MISS]   $label — install before continuing"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  else
    echo "  [opt]    $label — not found (optional)"
  fi
}

check_file() {
  local path="$1"
  local label="$2"
  local placeholder="$3"
  if [ ! -f "$path" ]; then
    echo "  [todo]   $label — missing (run 'make setup' or download from Firebase Console)"
  elif [ -n "$placeholder" ] && grep -q "$placeholder" "$path" 2>/dev/null; then
    echo "  [edit]   $label — exists, still contains placeholder '$placeholder'"
  else
    echo "  [ok]     $label — configured"
  fi
}

echo "======================================================================"
echo "                        MEEKER LOCAL DOCTOR                           "
echo "======================================================================"

if [ "$MODE" = "setup" ]; then
  echo ""
  echo "1) Bootstrapping gitignored local config files (non-destructive):"
  copy_if_missing "$ROOT_DIR/cloud/.env.example" "$ROOT_DIR/cloud/.env"
  copy_if_missing "$ROOT_DIR/firebase/.firebaserc.example" "$ROOT_DIR/firebase/.firebaserc"
  copy_if_missing "$ROOT_DIR/ios/Config/Local.xcconfig.example" "$ROOT_DIR/ios/Config/Local.xcconfig"
  copy_if_missing "$ROOT_DIR/terraform/terraform.tfvars.example" "$ROOT_DIR/terraform/terraform.tfvars"
fi

echo ""
echo "2) Checking toolchain:"
MISSING_REQUIRED=0
check_cmd node "Node.js 22+" required
check_cmd npm "npm" required
check_cmd swift "Swift 6" optional
check_cmd xcodebuild "Xcode 16+ CLI" optional -version
check_cmd xcodegen "XcodeGen" optional --version
check_cmd gcloud "Google Cloud CLI (gcloud)" optional --version
check_cmd firebase "Firebase CLI (firebase)" optional --version
check_cmd terraform "Terraform" optional -version
check_cmd ffmpeg "ffmpeg (local audiobook encoding)" optional -version
check_cmd rsvg-convert "rsvg-convert / librsvg (local SVG chart rasterization)" optional --version

echo ""
echo "3) Checking local configuration files (all gitignored):"
check_file "$ROOT_DIR/cloud/.env" "cloud/.env" "your-gcp-project-id"
check_file "$ROOT_DIR/firebase/.firebaserc" "firebase/.firebaserc" "your-gcp-project-id"
check_file "$ROOT_DIR/ios/Config/Local.xcconfig" "ios/Config/Local.xcconfig" "YOUR_APPLE_TEAM_ID"
check_file "$ROOT_DIR/ios/Meeker/Resources/GoogleService-Info.plist" "ios/Meeker/Resources/GoogleService-Info.plist" "REPLACE_WITH_YOUR_FIREBASE"
check_file "$ROOT_DIR/terraform/terraform.tfvars" "terraform/terraform.tfvars" "your-gcp-project-id"

echo ""
echo "Next steps:"
echo "  • Local sandbox mode:  make cloud-install && make cloud-dev"
echo "  • Run full test suite: make check"
echo "  • Own Firebase + GCP:  See docs/SETUP.md to point all configs at YOUR project."
echo ""

if [ "$MISSING_REQUIRED" -gt 0 ]; then
  exit 1
fi
