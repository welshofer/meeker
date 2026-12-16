# Meeker — Zero-to-Production Setup & Deployment Guide

> **Bring Your Own Firebase & Google Cloud Project:** Meeker ships with **no shared backend, no shared Firebase project, and no bundled credentials**. Everything in this repository points to neutral placeholders (`your-gcp-project-id`, `http://127.0.0.1:8080`). Follow the steps below to spin up your own isolated Firebase + Google Cloud Run stack in ~10 minutes.

This guide walks you from a fresh clone to a fully deployed **Firebase + Google Cloud Run + Vertex AI + Google Workspace** backend and signed **iOS 18+ App & Widgets** on your iPhone.

---

## Option A: Try Locally First (2 Minutes, Zero Cloud Accounts Required)

Meeker ships with a deterministic offline parser, in-memory sandbox store, and unit tests so you can build and explore immediately:

```bash
git clone https://github.com/welshofer/meeker.git
cd meeker

# Copy local gitignored config templates & run environment diagnostics
make setup

# Backend checks + local dev server (http://127.0.0.1:8080)
make cloud-install
make cloud-check
make cloud-dev

# In another terminal: Swift unit tests (64 tests) + iOS compile check
make ios-test
make ios-build
```

Open `ios/Meeker.xcodeproj` in **Xcode 16+** and run on an iOS 18+ Simulator.

---

## Option B: Full Production Cloud Deployment

### Prerequisites

- A Google Cloud project with billing enabled (Vertex AI + Cloud Run + Firestore)
- [Google Cloud CLI (`gcloud`)](https://cloud.google.com/sdk/docs/install)
- [Firebase CLI (`firebase-tools`)](https://firebase.google.com/docs/cli)
- [Terraform](https://developer.hashicorp.com/terraform/install) *(optional — `scripts/deploy-cloud.sh` can also enable APIs directly)*
- Node.js 22+ and Xcode 16+ (macOS)

---

### Step 1: Create Your Own Firebase & Google Cloud Project

Every Firebase project is backed 1-to-1 by a Google Cloud project. Create your own dedicated project first:

1. Open the **[Firebase Console](https://console.firebase.google.com)** and click **Create a project** (or **Add project** to attach Firebase to an existing Google Cloud project).
2. Name your project (e.g., `my-meeker-app`) and note its **Project ID** (`export PROJECT_ID="your-project-id"`).
3. In Firebase Console → **Upgrade**, switch the project to the **Blaze (pay-as-you-go)** billing plan (required by Google Cloud for Cloud Run and Vertex AI APIs).
4. **Create Cloud Firestore:**
   - Go to **Build → Firestore Database → Create database**.
   - Choose **Standard / Native mode**, select your region (e.g., `us-central1` to co-locate with Cloud Run), and start in **Production mode** (you will deploy Meeker's strict owner-only rules in Step 3).
5. **Enable Firebase Authentication:**
   - Go to **Build → Authentication → Get started → Sign-in method**.
   - Enable **Anonymous** (gives the iOS app a real verified Firebase JWT on first launch before connecting Google Workspace).
   - Enable **Google** (select your own support email and click **Save**).
6. **Register Your iOS App & Download `GoogleService-Info.plist`:**
   - Go to **Project Settings (gear icon) → General → Your apps → Add app → iOS**.
   - Enter Bundle ID `com.meeker.app` *(or your own custom bundle ID if you change `PRODUCT_BUNDLE_IDENTIFIER` in `ios/project.yml`)*.
   - Download **`GoogleService-Info.plist`** and save it locally at:
     ```text
     ios/Meeker/Resources/GoogleService-Info.plist
     ```
     *(This file is gitignored and automatically copied into `Meeker.app` by an Xcode build phase when present. Meeker reads `API_KEY` and `CLIENT_ID` from it at runtime—never commit it!)*

---

### Step 2: Authenticate CLIs & Provision Google Cloud APIs

```bash
export PROJECT_ID="your-firebase-project-id"

gcloud auth login
gcloud auth application-default login
gcloud config set project "$PROJECT_ID"
firebase login
```

#### Option 2A — Provision APIs, IAM & Artifact Registry via Terraform (Recommended)

Provisions all required GCP APIs (Vertex AI, Cloud Run, Firestore, Firebase, Speech, Calendar, Tasks, Drive, Docs, **Slides**, Sheets, Secret Manager), a least-privilege Cloud Run runtime service account (`meeker-cloud-sa`), and Artifact Registry:

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# Edit terraform/terraform.tfvars and set project_id = "your-firebase-project-id"

terraform -chdir=terraform init
terraform -chdir=terraform apply
```

*(Note: If you already created the default Firestore database in Firebase Console during Step 1, remove or import `google_firestore_database.default` when applying Terraform.)*

#### Option 2B — Enable APIs Directly via `gcloud`

`scripts/deploy-cloud.sh` automatically enables every required API if you skip Terraform.

---

### Step 3: Deploy Firestore Security Rules, Composite Indexes & Optional Memory Bank

1. Point the Firebase CLI at **your** project (gitignored):
   ```bash
   cp firebase/.firebaserc.example firebase/.firebaserc
   # Replace "your-gcp-project-id" in firebase/.firebaserc with your $PROJECT_ID
   ```
2. Deploy Meeker's owner-isolated Firestore rules (`users/{uid}/...`) and composite indexes:
   ```bash
   cd firebase
   firebase deploy --only firestore --project "$PROJECT_ID"
   cd ..
   ```
   *(If you also deploy Firebase Auth config from CLI, edit the placeholder `supportEmail` and `YOUR-FIREBASE-PROJECT-ID` in `firebase/firebase.json` locally.)*
3. *(Optional)* Create a **Vertex AI Agent Engine Memory Bank** (Meeker works automatically with its Firestore memory mirror and upgrades seamlessly when enabled):
   ```bash
   cp cloud/.env.example cloud/.env
   # Set GOOGLE_CLOUD_PROJECT and FIREBASE_PROJECT_ID to your $PROJECT_ID in cloud/.env

   make memory-bank
   # Copy the printed VERTEX_AI_AGENT_ENGINE_ID value
   ```

---

### Step 4: Deploy Meeker Cloud Run Backend

```bash
GOOGLE_CLOUD_PROJECT="$PROJECT_ID" \
VERTEX_AI_AGENT_ENGINE_ID="your-agent-engine-id-or-empty" \
./scripts/deploy-cloud.sh
```

What this deploys:
- Multi-stage Docker image (`cloud/Dockerfile`) bundling Node.js 22, `ffmpeg` (for M4A audiobooks & image optimization), and `librsvg2-bin` (`rsvg-convert` for crisp 1800px chart rasterization into Google Docs & Google Slides).
- Configured with `--memory 1Gi`, `--no-cpu-throttling`, `--timeout 1800`, and `--session-affinity` for smooth Gemini Live WebSockets and background White Paper / Slides / Audiobook rendering.
- Verify deployment:

```bash
curl -sS "https://<your-cloud-run-url>/api/health"
```

#### Optional: Proactive Morning Briefings (Cloud Scheduler + Apple APNs)

Meeker automatically schedules local iOS morning briefings via `UNCalendarNotificationTrigger` and `BGAppRefreshTask`. To enable cloud-driven remote push notifications when the app is terminated:

1. Generate a random 32-byte cron secret and attach it to Cloud Run:
   ```bash
   CRON_SECRET="$(openssl rand -hex 32)"
   gcloud run services update meeker-cloud \
     --project="$PROJECT_ID" --region=us-central1 \
     --update-env-vars="MEEKER_CRON_SECRET=$CRON_SECRET"
   ```
2. Create a 15-minute Cloud Scheduler HTTP job targeting `/api/cron/proactive-briefings`:
   ```bash
   gcloud services enable cloudscheduler.googleapis.com --project="$PROJECT_ID"
   gcloud scheduler jobs create http meeker-morning-briefings \
     --project="$PROJECT_ID" --location=us-central1 \
     --schedule="*/15 * * * *" \
     --uri="https://<your-cloud-run-url>/api/cron/proactive-briefings" \
     --http-method=POST \
     --headers="X-Meeker-Cron-Secret=$CRON_SECRET,Content-Type=application/json" \
     --message-body="{}"
   ```
3. *(Optional)* To deliver native Apple APNs pushes directly from Cloud Run (using zero-dependency HTTP/2 ES256 signing), create an APNs Auth Key (`.p8`) in Apple Developer Portal and run the one-command helper script (zero secrets committed):
   ```bash
   ./scripts/configure-apns.sh \
     --project "$PROJECT_ID" \
     --key-id "<APPLE_10_CHAR_KEY_ID>" \
     --team-id "<APPLE_TEAM_ID>" \
     --key-file "/path/to/AuthKey_XXXXXXXXXX.p8" \
     --production true
   ```
   Verify `"apnsConfigured": true` on `GET /api/health` (and the green **APNs Push Ready** badge in Meeker Settings).

#### Optional: Gemini Decisions API (`gemini-decision-2`, v1beta)

Meeker can run on Vertex AI with Application Default Credentials alone. To enable Gemini Decision 2 for slide QA, source grading, consent checks, meeting triage, and Apple Reminders routing, configure `GEMINI_API_KEY` through Secret Manager on Cloud Run or in `cloud/.env` locally.

An existing `GEMINI_DECISION_MODEL` setting overrides the server default. If you pinned an earlier model in `cloud/.env`, set it to `gemini-decision-2` before running the benchmark.

```bash
(cd cloud && npm run bench:decisions)
```

To upgrade an existing Cloud Run service with the Decisions API enabled, update just the model setting. This leaves the Gemini Live voice and camera model unchanged.

```bash
gcloud run services update meeker-cloud \
  --project="$PROJECT_ID" --region=us-central1 \
  --update-env-vars="GEMINI_DECISION_MODEL=gemini-decision-2"
```

---

### Step 5: Create Google Workspace OAuth iOS Client (Calendar, Tasks, Drive, Docs, Slides & Sheets)

Meeker uses **zero-SDK native PKCE OAuth 2.0** (`ASWebAuthenticationSession`) with narrow non-sensitive scopes (`calendar.events`, `tasks`, `drive.file` — note that `drive.file` authorizes Drive, native Google Docs import, Google Slides API v1, **and** Google Sheets API v4 files created by Meeker!). To unlock full multi-tab styled Google Sheets v4 formatting (otherwise Meeker automatically uses Drive v3 HTML→Sheet native import), enable `sheets.googleapis.com` in your GCP project (`gcloud services enable sheets.googleapis.com --project="$PROJECT_ID"`).

1. In [Google Cloud Console](https://console.cloud.google.com) → **APIs & Services → OAuth consent screen**:
   - Configure **External** (or Internal for Workspace orgs) and add your Google account under **Test users**.
2. Go to **APIs & Services → Credentials → Create Credentials → OAuth Client ID**:
   - Application type: **iOS**
   - Bundle ID: `com.meeker.app` *(or your custom bundle ID)*
3. Copy:
   - **Client ID:** `<numeric-id>-<hash>.apps.googleusercontent.com`
   - **Reversed Client ID:** `com.googleusercontent.apps.<numeric-id>-<hash>`
4. Attach `GOOGLE_IOS_CLIENT_ID` to Cloud Run so `/api/config` advertises it automatically to the iOS app:

```bash
gcloud run services update meeker-cloud \
  --project="$PROJECT_ID" \
  --region=us-central1 \
  --update-env-vars="GOOGLE_IOS_CLIENT_ID=<your-ios-client-id>"
```

---

### Step 6: Configure & Build the iOS App (With Zero Secrets in Git)

1. **Create your gitignored `ios/Config/Local.xcconfig`:**
   ```bash
   cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
   ```
   Edit `ios/Config/Local.xcconfig`:
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_10_CHAR_APPLE_TEAM_ID
   MEEKER_DEFAULT_SERVER_URL = https:/$()/your-meeker-cloud-url.run.app
   MEEKER_REVERSED_OAUTH_CLIENT_ID = com.googleusercontent.apps.YOUR-IOS-CLIENT-ID
   ```
   *(Remember: in `.xcconfig` files, write `https:/$()/` instead of `https://` because `//` starts a comment!)*

2. **Confirm your gitignored `GoogleService-Info.plist` is in place** (downloaded from your Firebase project in Step 1):
   - Path: `ios/Meeker/Resources/GoogleService-Info.plist` (see `GoogleService-Info.plist.example` for format).
   - An Xcode build phase (`Copy Optional GoogleService-Info.plist`) automatically bundles it into `Meeker.app` when present!

3. **App Groups & Keychain Signing (Physical iPhone):**
   - Open `ios/Meeker.xcodeproj` in Xcode 16+.
   - Verify your Apple Developer Team is active on **both** `Meeker` and `MeekerWidgets` targets.
   - If you change the Bundle ID (`com.meeker.app`), update `group.com.meeker.shared` in `ios/Meeker/Meeker.entitlements`, `ios/MeekerWidgets/MeekerWidgets.entitlements`, and `SharedStore.swift` to match your team's App Group.

4. **Build & Launch on Your iPhone:**
   - Press **⌘R** in Xcode, grant Microphone, Speech, Camera, Calendar, and Reminders permissions as prompted.
   - Open **Settings → Cloud & Google Account**, confirm `Cloud ADK Live` is green, and tap **Connect Google Account**.
   - Under **Settings → Apple Reminders**, pick your preferred Default Reminders List (or tap **Create "Meeker" List**).

---

## Troubleshooting

| Symptom | Fix |
| :--- | :--- |
| **Google OAuth redirect doesn't return to app** | Ensure `MEEKER_REVERSED_OAUTH_CLIENT_ID` in `ios/Config/Local.xcconfig` matches the exact reversed iOS OAuth Client ID (`com.googleusercontent.apps.<id>`). |
| **Google Slides fails with `403` API not enabled** | Run `gcloud services enable slides.googleapis.com --project=$PROJECT_ID`. No OAuth re-login is needed because `drive.file` already covers presentations created by Meeker. |
| **Live Voice disconnects immediately** | Verify Cloud Run is deployed with `--session-affinity` and `--timeout=1800`, and that `aiplatform.googleapis.com` is enabled with `roles/aiplatform.user` on `meeker-cloud-sa`. |
| **Widgets don't reflect edits from the main app** | Confirm both `Meeker` and `MeekerWidgets` targets are signed with the same Apple Developer Team and share the same App Group + Keychain Access Group entitlement. |
| **Optional GCS storage for huge audiobooks** | Create a private Cloud Storage bucket, grant `roles/storage.objectAdmin` to `meeker-cloud-sa`, and set `RESEARCH_STORAGE_BUCKET=<bucket-name>` on Cloud Run. (Without GCS, Meeker automatically uses 350 KB independent Firestore chunk writes.) |
