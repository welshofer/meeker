.PHONY: mac-build mac-test mac-catalyst-build help setup doctor cloud-install cloud-dev cloud-build cloud-check memory-bank deploy ios-gen ios-test ios-build check

.DEFAULT_GOAL := help

help:
	@echo "======================================================================"
	@echo "                    MEEKER — APPLE + CLOUD WORKFLOWS                  "
	@echo "======================================================================"
	@echo "Bootstrap & Diagnostics:"
	@echo "  make setup          Copy missing local config templates (.env, Local.xcconfig, etc.)"
	@echo "  make doctor         Verify toolchain and local Firebase / GCP / Xcode config"
	@echo ""
	@echo "Cloud Backend (Google ADK + Cloud Run + Firebase):"
	@echo "  make cloud-install  Install cloud backend npm dependencies"
	@echo "  make cloud-dev      Start local Cloud Run server on http://localhost:8080"
	@echo "  make cloud-check    Typecheck & run all backend self-checks"
	@echo "  make cloud-build    Bundle production server (cloud/dist/server.cjs)"
	@echo "  make memory-bank    Create Vertex AI Memory Bank in GCP"
	@echo "  make deploy         Deploy Cloud Run + Firestore rules (set GOOGLE_CLOUD_PROJECT)"
	@echo ""
	@echo "iOS App & Interactive Widgets (SwiftUI + WidgetKit + AppIntents):"
	@echo "  make ios-gen        Generate ios/Meeker.xcodeproj from ios/project.yml"
	@echo "  make ios-test       Run MeekerCore Swift unit test suite"
	@echo "  make ios-build      Compile Meeker app & MeekerWidgets extension (generic/platform=iOS)"
	@echo ""
	@echo "macOS:"
	@echo "  make mac-build        Build the Meeker Archive reader app"
	@echo "  make mac-test         Run the Mac archive tests"
	@echo ""
	@echo "All:"
	@echo "  make check          Run cloud-check + cloud-build + ios-test + ios-build"

setup:
	chmod +x scripts/setup-local.sh && ./scripts/setup-local.sh

doctor:
	chmod +x scripts/setup-local.sh && ./scripts/setup-local.sh --doctor

cloud-install:
	cd cloud && npm install

cloud-dev:
	cd cloud && npm run dev

cloud-build:
	cd cloud && npm run build

cloud-check:
	cd cloud && npm run check

memory-bank:
	cd cloud && npm run create:memory-bank

deploy:
	chmod +x scripts/deploy-cloud.sh && ./scripts/deploy-cloud.sh

ios-gen:
	cd ios && xcodegen generate

ios-test:
	cd ios/Packages/MeekerCore && swift test

ios-build:
	set -o pipefail && xcodebuild -project ios/Meeker.xcodeproj -scheme Meeker -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build

check: cloud-check cloud-build ios-test ios-build

mac-build:
	bash macos/build.sh

mac-catalyst-build:
	set -o pipefail && xcodebuild -project ios/Meeker.xcodeproj -scheme Meeker -destination 'generic/platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build

mac-test:
	swift test --package-path macos --jobs 4
