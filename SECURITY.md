# Security Policy

## Security Architecture Highlights

Meeker is engineered from the ground up with defense-in-depth and zero secrets in source control:

- **Zero Hardcoded Secrets or Personal Config:** All local/personal settings live in gitignored files (`cloud/.env`, `firebase/.firebaserc`, `ios/Config/Local.xcconfig`, `ios/Meeker/Resources/GoogleService-Info.plist`). The Cloud Run backend authenticates to Vertex AI, Firestore, and Cloud Speech via Google Cloud **Application Default Credentials (ADC)** attached to a least-privilege service account (`meeker-cloud-sa`).
- **iOS Shared Keychain Storage:** All Firebase ID tokens, refresh tokens, and Google Workspace OAuth access/refresh tokens are stored exclusively in the iOS Keychain using a shared Keychain Access Group (`$(AppIdentifierPrefix)com.meeker.shared.tokens`) with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Plaintext App Group JSON snapshots and JSON data backups strictly strip all credentials.
- **PKCE OAuth 2.0 + CSRF State Validation:** Native zero-SDK Google OAuth 2.0 (`ASWebAuthenticationSession`) uses S256 PKCE, cryptographic CSRF `state` verification, RFC 3986 form encoding, and narrow non-sensitive Google Drive scoping (`https://www.googleapis.com/auth/drive.file` — Meeker can only access Drive/Docs/Slides files it creates).
- **Custom Workspace Token Header:** Google Workspace access tokens travel in `X-Meeker-Workspace-Token` alongside the verified Firebase ID token in `Authorization: Bearer <token>`, so Google Front End proxies never confuse or strip user credentials.
- **Strict Tenant Isolation in Firestore:** Every user document lives under `users/{uid}/...` protected by [firebase/firestore.rules](firebase/firestore.rules) with strict owner-only auth checks and default deny on internal backend collections (such as `ephemeral_slide_media`).
- **Short-Lived Ephemeral Slide Media Tokens:** When Google Slides API v1 ingests Nano Banana images via `createImage`, Meeker issues 256-bit cryptographically random tokens (`GET /api/slides/media/:token`) bound to a single asset with a 15-minute TTL, and immediately deletes every token in a `finally` block once `batchUpdate` finishes.
- **Abuse & Resource Protection:** Per-user sliding-window rate limiting, strict request payload caps, MIME/size checks on audio uploads, `ALLOWED_ORIGINS` CORS enforcement, and security response headers (`X-Content-Type-Options`, `Referrer-Policy`, `Cache-Control: no-store` on authenticated APIs).

## Checklist Before Opening a Pull Request

Never commit any of the following files (all are listed in `.gitignore`):

- `cloud/.env` or `cloud/.env.*`
- `firebase/.firebaserc`
- `terraform/terraform.tfvars` or `*.tfstate*`
- `ios/Config/Local.xcconfig`
- `ios/Meeker/Resources/GoogleService-Info.plist`
- Any `*.p12`, `*.mobileprovision`, `*.pem`, or `*service-account*.json`

## Reporting a Vulnerability

If you discover a security vulnerability in Meeker, please **do not** open a public GitHub issue with exploit details. Instead, use GitHub's **Security → Report a vulnerability** (Private Vulnerability Reporting) feature on this repository so we can investigate and patch it promptly.
