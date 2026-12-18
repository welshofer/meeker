<p align="center">
  <img src="docs/assets/meeker-icon.png" alt="" width="92">
</p>

# Meeker

Meeker turns a spoken or typed thought into reminders, calendar events and research you can revisit. Use the **iPhone and iPad app** to capture and act on ideas. Open an exported backup in **Meeker Archive for Mac** to search, read or listen to your conversations offline.

[![CI](https://github.com/welshofer/meeker/actions/workflows/ci.yml/badge.svg)](https://github.com/welshofer/meeker/actions/workflows/ci.yml)
[![Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE)

[Run locally](#run-locally) · [Connect cloud services](#connect-cloud-services) · [Mac reader](#meeker-archive-for-mac) · [Contributing](CONTRIBUTING.md)

## Try a reminder

<img align="right" src="docs/screenshots/capture-2.9.1.png" width="205" alt="Meeker Capture on iPhone with the orange voice orb, message field and four tabs">

Open **Capture** and type the following message. You can try it on a fresh local build without signing in.

> Remind me to call Maya tomorrow at 10am #garden !high

The local parser proposes **Call Maya** for tomorrow at 10 AM, with high priority and the `garden` tag. Review the details in the conversation. Approve the reminder to see it in **Today**, edit it first, or choose **Leave for later**.

New accounts start in **Manual** mode. For more automation, open the account icon in Capture and choose **Settings → Automation**. **Consent** acts on explicit commands. **Auto** can act on confident suggestions.

### Other ways to capture

- **Record a thought** by tapping the orange orb or microphone. Speech availability depends on device support and permissions.
- **Talk live** using the waveform button beside an empty message field. The connected voice session can also use the camera.
- **Add context** with the plus button. Choose a template, start a meeting, or attach a source such as a photo or document.

<br clear="all">

## Find your work

| Tab | What you can do |
| --- | --- |
| **Capture** | Review proposed actions alongside the conversation that produced them. Check a schedule conflict and choose another time before approving an event. |
| **Today** | Read the daily brief, browse your schedule, manage reminders and start a focus timer. The brief keeps pending approvals separate from confirmed commitments. |
| **Projects** | Start with a question or import a source. Read the brief, inspect sources, ask about saved passages and create new material in Studio. |
| **Memory** | Search saved conversations, ask a question, open a cited passage or choose **Continue in Capture**. Edit a transcript, title, takeaway or notes without changing the original document or linked actions. |

### From sources to a project

Import a PDF, web article, YouTube link, image or notes. **Ask this project** searches saved passages on the device and shows the matching text. Messages you send also appear in Memory. A project based on your own material can stay limited to those sources, or you can choose **Add web research**.

When starting with a question, choose a **Research brief**, **Google Sheet**, **Infographic** or **Video**. Inside an existing project, choose **Create** in **Studio** to reuse the same material in a different format.

| Format | Output |
| --- | --- |
| White paper | An illustrated report with a reader, PDF export and a downloadable bundle |
| Slides, Document, Spreadsheet | A Google Slides deck, Google Doc or Google Sheet |
| Infographic | A portrait or landscape visual |
| Audio | An audiobook, two-host podcast or immersive podcast |
| Video | An explainer, parallax video or cinematic video |
| Interactive story | A layered, interactive parallax presentation |

You can share a file from Studio or create a public reader link for a report. Anyone with the link can open it until it expires or you revoke it.

## Local and connected features

A fresh checkout has no shared backend or bundled service credentials. You can type a capture, parse basic reminders and events, search saved text and export local data without a server. An offline research suggestion still needs a connection to run.

- **Apple integration** uses Calendar and Reminders with your permission. Widgets, Live Activities and Siri Shortcuts provide access outside the app.
- **Meeker Cloud** adds account sync, AI-assisted capture, live voice and camera sessions, web research and generated project outputs. A configured backend can support anonymous guests. Sign in with Google for cross-device account access and authorize Google Workspace to use Calendar, Tasks, Drive, Docs, Slides and Sheets.
- **Memory** can look up matching text on the device when cloud recall is unavailable. Live conversations save both speakers' transcript text. The conversation archive does not store raw microphone audio or camera frames. A live session sends media to the connected service while you use it.

**Two things to check before sharing or saving**

- When saving directly to an Apple Reminders list, keep important hashtags in the notes. Applying suggested details can remove them from the title, and Meeker tags do not transfer to that list.
- When you need the original capture date of a saved conversation, use **Share Markdown** in Memory. A conversation PDF currently labels the export date as the capture date.

## Meeker Archive for Mac

The [macOS 15+ reader](macos/README.md) opens a read-only snapshot. Export a new file to bring later changes to the Mac.

1. On iPhone or iPad, tap the account icon in Capture and open **Settings → Sync & storage → Export backup · JSON**.
2. Open **Meeker Archive** on the Mac and press **⌘O** or drop in the JSON file.
3. Press **⌘F** to search. Select a conversation to read it aloud, copy a passage or preview a PDF before sharing.

**Keep the JSON private.** It contains conversations, actions and preferences. The exporter excludes unsent drafts, cached recall answers and cloud credentials. For a human-readable copy, Memory can also share a conversation as Markdown or PDF, export all conversations as Markdown, or create a weekly digest PDF.

## Run locally

### iPhone and iPad

Use Xcode with Swift 6 and the iOS 18 SDK or later. Open the checked-in project, select the **Meeker** scheme and choose an iPhone or iPad simulator. Press **Run**.

```sh
git clone https://github.com/welshofer/meeker.git
cd meeker
open ios/Meeker.xcodeproj
```

From the repository root, run the shared Swift tests and build the app and widgets without signing.

```sh
make ios-test
make ios-build
```

If Xcode reports a missing Metal toolchain, run `xcodebuild -downloadComponent MetalToolchain`. The app's UI tests run separately in Xcode. After editing [the project specification](ios/project.yml), regenerate the project with XcodeGen using `make ios-gen`.

### Mac reader

```sh
make mac-test
make mac-build
open "macos/.build/Meeker Archive.app"
```

### TypeScript backend

Use Node.js 22 and npm. The media checks use FFmpeg and ffprobe. Linux CI also installs librsvg tools and fonts. The following commands install locked dependencies, run the type checker and self-checks, and build the server bundle.

```sh
(cd cloud && npm ci)
TZ=UTC make cloud-check
make cloud-build
```

Run `make cloud-dev` to start the development server. In another terminal, run `curl http://127.0.0.1:8080/healthz` to inspect its storage and Firebase status. Keep this server on a trusted network. Development mode supports sandbox authentication and can use temporary in-memory storage. AI requests require provider access.

## Connect cloud services

Follow the [setup guide](docs/SETUP.md) to configure your own Firebase project, Firestore, Cloud Run, model access and Google OAuth. The [capture pipeline](cloud/src/agents/orchestrator.ts) uses Google ADK and Gemini to proofread text, summarize it and identify proposed actions. Live voice and camera sessions use a separate WebSocket connection. Firestore stores synced data. Vertex AI Memory Bank is optional.

1. For device signing and local overrides, copy [Local.xcconfig.example](ios/Config/Local.xcconfig.example) to `ios/Config/Local.xcconfig`. Configure your development team, signing capabilities, server URL and reversed OAuth client ID.
2. For Firebase, place your iOS configuration at `ios/Meeker/Resources/GoogleService-Info.plist`. Keep personal configuration and server credentials out of Git.
3. In **Settings → Sync & storage → Advanced**, check **Cloud address** and tap **Test & sync**. To connect Google, go to **Settings → Account & sync → Sign in with Google**.

## Code and documentation

- [iOS app](ios/Meeker/) · [MeekerCore](ios/Packages/MeekerCore/) · [Widgets](ios/MeekerWidgets/) · [App Intents](ios/SharedIntents/) · [Mac reader](macos/)
- [Cloud backend](cloud/) · [Firestore rules and indexes](firebase/) · [Infrastructure](terraform/) · [Deployment scripts](scripts/)
- [Feature guide](docs/CAPABILITIES.md) · [Architecture and API](docs/ARCHITECTURE.md) · [Security policy](SECURITY.md) · [Contributing](CONTRIBUTING.md)

Meeker's capture pipeline draws on [Scribant-Agent](https://github.com/milesLV/Scribant-Agent) by [Miles](https://github.com/milesLV), [Luis Sala](https://github.com/LuisSala) and [Laxmi](https://github.com/laxmi-genai). See [NOTICE](NOTICE) for attribution and [LICENSE](LICENSE) for the Apache 2.0 license.
