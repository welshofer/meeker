# Contributing to Meeker

Contributions, bug reports, layout refinements, new research themes, and architectural improvements are warmly welcome!

## Prerequisites

- **Node.js 22+** (for `cloud/`)
- **Xcode 16+** & **Swift 6** (for `ios/` and `ios/Packages/MeekerCore`)
- **XcodeGen** (`brew install xcodegen`) — only needed if you modify `ios/project.yml`
- **Google Cloud CLI (`gcloud`)** & **Firebase CLI** — only needed for live cloud deployment (local sandbox & unit tests need zero cloud credentials!)

## Development Workflow

```bash
# 1. Verify the Cloud Run backend (TypeScript + all 18 module self-checks + esbuild)
make cloud-install
make cloud-check
cd cloud && npm run build

# 2. Run all MeekerCore Swift unit tests (58+ tests)
make ios-test

# 3. Compile iOS App + Widgets (no signing required for CI verification)
make ios-build
```

## Local Personal Config (Never Committed)

To build on a physical iPhone or point Xcode to your own Cloud Run service:

1. Copy `ios/Config/Local.xcconfig.example` → `ios/Config/Local.xcconfig` (gitignored) and add your `DEVELOPMENT_TEAM`, `MEEKER_DEFAULT_SERVER_URL`, and `MEEKER_REVERSED_OAUTH_CLIENT_ID`.
2. Drop your Firebase `GoogleService-Info.plist` into `ios/Meeker/Resources/GoogleService-Info.plist` (gitignored). An Xcode build phase copies it into the app bundle automatically when present, while keeping fresh clones 100% buildable without it.
3. If you edit `ios/project.yml`, regenerate the Xcode project with `cd ios && xcodegen generate` and verify `git diff ios/Meeker.xcodeproj/project.pbxproj` contains zero personal Team IDs or client IDs.

## Pull Request Guidelines

- Run `TZ=UTC npm run check && npm run build` in `cloud/` and `swift test` in `ios/Packages/MeekerCore` before submitting.
- Add unit tests for new parsing, sync, slide layout, or formatting logic.
- Keep `MeekerCore` platform-clean and strictly Swift 6 concurrency-safe (zero `@MainActor` closure traps on Objective-C background callbacks!).
- Never commit `.env`, `Local.xcconfig`, `GoogleService-Info.plist`, or personal GCP URLs/project IDs.
- Contributions are licensed under the [Apache License 2.0](LICENSE).
