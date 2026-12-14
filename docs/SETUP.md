# Meeker — Zero-to-Production Setup & Deployment Guide

This guide walks you from a fresh clone to a fully deployed **Google Cloud Run + Firebase + Vertex AI + Google Workspace** backend and signed **iOS 18+ App & Widgets** on your iPhone.

---

## Option A: Try Locally First (2 Minutes, Zero Cloud Accounts Required)

Meeker ships with a deterministic offline parser, in-memory sandbox store, and unit tests so you can build and explore immediately:

```bash
git clone https://github.com/welshofer/meeker.git
cd meeker

# Backend checks + local dev server (http://127.0.0.1:8080)
make cloud-install
make cloud-check
cp cloud/.env.example cloud/.env
make cloud-dev

# In another terminal: Swift unit tests (58 tests) + iOS compile check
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

### Step 1: Authenticate & Provision Google Cloud Resources

```bash
export PROJECT_ID="your-gcp-project-id"

gcloud auth login
gcloud auth application-default login
gcloud config set project "$PROJECT_ID"
```

#### Option 1A — Provision via Terraform (Recommended)

Provisions all required GCP APIs (Vertex AI, Cloud Run, Firestore, Firebase, Speech, Calendar, Tasks, Drive, Docs, **Slides**, Sheets, Secret Manager), a least-privilege Cloud Run runtime service account (`meeker-cloud-sa`), Artifact Registry, and Native Firestore:

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# Edit terraform/terraform.tfvars and set project_id = "your-gcp-project-id"

terraform -chdir=terraform init
terraform -chdir=terraform apply
```

#### Option 1B — Enable APIs Directly via `gcloud`

`scripts/deploy-cloud.sh` automatically enables every required API if you skip Terraform.

---

### Step 2: Create a Vertex AI Memory Bank (Optional)

Meeker works automatically with its Firestore memory mirror, and upgrades seamlessly when you attach a Vertex AI Agent Engine Memory Bank:

```bash
cp cloud/.env.example cloud/.env
# Set GOOGLE_CLOUD_PROJECT=your-gcp-project-id in cloud/.env

make memory-bank
# Copy the printed VERTEX_AI_AGENT_ENGINE_ID value
```

---

### Step 3: Configure Firebase Authentication & Firestore Rules

1. Open the [Firebase Console](https://console.firebase.google.com) and add Firebase to your Google Cloud project (`$PROJECT_ID`).
2. Under **Build → Authentication → Sign-in method**, enable:
   - **Anonymous** (allows instant verified Firebase tokens on first launch before connecting Google)
   - **Google** (for seamless cross-device sign-in and account merge)
3. Copy `firebase/.firebaserc.example` → `firebase/.firebaserc` (gitignored) and replace `your-gcp-project-id` with your `$PROJECT_ID`.
4. Update `firebase/firebase.json` locally if you use Firebase Auth emulator/CLI deployment, or deploy rules & indexes directly:

```bash
cd firebase
firebase deploy --only firestore --project "$PROJECT_ID"
cd ..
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

---

### Step 5: Create Google Workspace OAuth iOS Client (Calendar, Tasks, Drive, Docs & Slides)

Meeker uses **zero-SDK native PKCE OAuth 2.0** (`ASWebAuthenticationSession`) with narrow non-sensitive scopes (`calendar.events`, `tasks`, `drive.file` — note that `drive.file` authorizes Drive, native Google Docs import, **and** Google Slides API v1 presentations created by Meeker!).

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

2. **Add your gitignored `GoogleService-Info.plist`:**
   - In Firebase Console → **Project Settings → Your Apps → Add iOS App** (`com.meeker.app`), download `GoogleService-Info.plist`.
   - Save it at `ios/Meeker/Resources/GoogleService-Info.plist` (gitignored).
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
