# Meeker conversation design check

Reviewed December 15, 2026 on the Meeker Conversation QA iPhone 14 simulator, iOS 27.2. This review covers the screens and interactions listed here. It does not certify every state of the 108-screen design.

## Comparison setup

The visual review directory is `~/.codex/visualizations/2026/12/15/01a27b0a-bb0d-7a43-94fc-e594b923ee1b`.

- Approved references are in `Meeker-Conversation/Screens/`. The design uses a 390 × 844 point viewport rendered at 780 × 1688 pixels.
- Simulator captures are in `Build/Screens/` at 1170 × 2532 pixels. Each PNG contains one full iPhone screen. For comparison I viewed both sets at 390 × 844, dividing by their respective 2× and 3× scales. The implementation uses SwiftUI points, with no browser or CSS viewport.
- `Build/Meeker-Orb.mp4` shows 14 seconds of actual Capture rendering on the simulator. The guest profile and local sample project use isolated test data. `Build/Meeker-installed.png` shows a normal launch with a dismissible sign-in prompt.

## Visual comparison

| Approved screen | Simulator capture | Full-screen and detail observations |
| --- | --- | --- |
| 01 | Capture.png | New conversation and account controls flank the centered title. The orange orb spans about 170 pt. The composer and tab bar respect the bottom safe area. The current OS draws a floating tab bar and places the prompt slightly lower. |
| 04 | Inlinedecisions.png | A single user bubble leads to three aligned proposals. Each row has a primary pill, Edit and an overflow action. The time warning appears only with an actual conflict. |
| 19 | Capturetools.png and Importsource.png | The plus sheet offers templates, meeting capture, source import, camera, photos, approval and conversation options. The simulator has no rear camera. The import sheet states the source scope before submission. |
| 10 | Today.png | Date, playback, schedule and reminders follow the reference order. The test leaves the event unapproved and the schedule empty. Only the accepted reminder appears below. |
| 11, 12, 50 | Projects.png, Projectbrief.png, Projectconversation.png and Studioformats.png | Project search, Brief, Sources, Studio and the composer keep their hierarchy. The local project has no cover image. The native creation sheet uses more height for descriptions of all eight outputs. |
| 17 | Conversationarchive.png | Ask Memory and search are distinct. An orange waiting count appears under the original conversation. The title and export button share one row. |
| 78 | Settings.png | The guest account replaces the sample identity. The nine settings categories are in order and Done returns to Capture. |

## Focused checks and fixes

- **Typography and spacing.** Native San Francisco text styles preserve system tracking, line height and optical sizing. Headings use bold title styles and the smaller controls retain semibold labels. The long message wraps within its right-aligned bubble. The root views use roughly 16–20 pt side margins. A long optional tags hint in the editor was shortened to fit, as seen in `Editreminder.png`.
- **Color and artwork.** Warm near-white surfaces, orange actions, gray secondary text, red conflict warnings and green confirmations distinguish states. The orb uses a transparent texture. In the idle recording, the internal folds rotate continuously and the circular rim stays intact. Small reply marks stay still. The shader pauses under Reduce Motion and in inactive scenes.
- **P1, input blocked.** The first conflict run found that a saved-session banner intercepted the next tap. Removing redundant notices and moving remaining banners clear of the composer let the test enter a second message and schedule the proposed free slot. Compare `Conflict.png` and `Rescheduled.png`.
- **P2, Memory hierarchy.** A separate toolbar row pushed the title down. Compare `Build/run1/Memory.png` with `Build/Screens/Conversationarchive.png`. The updated header aligns with Today and Projects.
- **Action labels.** The approved design uses specific verbs. The tested buttons read Add reminder, Schedule and Start research. Each returns an independent state.
- **P1, incorrect time displayed.** The model saved the new start but SwiftUI reused the earlier row when the proposal moved between messages. Grouping now gives the original excerpt priority over title matching and the view tracks the revised row. In `Timecorrection.png`, compare the first user bubble with the single 3 PM proposal below the second. The simulator test also checks that the final receipt shows 3 PM.
- **P3, native presentation.** System tab-bar material, button shapes, header chrome and sheet heights differ from the flat mockups. The design uses local account and project data in place of illustrative names, photos and durations.

## Verification boundaries

The initial design check used an unsigned device build. The iPhone simulator exercised the local store with a guest profile, typed requests and a seeded project. The simulator does not demonstrate physical microphone energy, camera capture, sign-in, live EventKit writes, notifications, cloud generation or signed-in playback and sharing. The project chat uses local passage search. Chat history is scoped to the signed-in session and is cleared at app exit or sign-out.

The design check passed all seven UI tests and all 109 original MeekerCore tests. The visual result applies to the reviewed screens and viewport.

## TestFlight 2.9.0 (19)

Apple processed the signed archive on December 15, 2026. App Store Connect showed Testing for the existing Internal group. Both bundles passed signature, version, entitlement, privacy manifest and debug symbol checks. The app bundle contained the compiled Metal library and the expected Firebase and Google sign-in configuration.

All 111 MeekerCore tests passed, including new coverage for Live story decoding and server capability detection. Six simulator cases passed on the final full run. The conflict case timed out with the second request still in the composer. It passed on the same build in a focused rerun that exercised Find time, rescheduling and Undo availability.

The cloud checks and bundle build passed. Cloud Run revision `meeker-cloud-00048-nop` passed checks before and after switching traffic. The live service returned version 2.9.0, conversation support and Firestore readiness. Unauthenticated access to the action list returned HTTP 401. Server push notifications remain unconfigured.
