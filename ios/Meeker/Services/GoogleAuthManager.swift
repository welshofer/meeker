import AuthenticationServices
import CryptoKit
import Foundation
import MeekerCore
import UIKit

/// Native zero-SDK Google OAuth 2.0 (PKCE) + optional Firebase Identity Toolkit authentication.
/// Grants Google Calendar, Tasks, and Drive access tokens plus a Firebase ID token for Cloud Run.
@MainActor
final class GoogleAuthManager: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleAuthManager()
    private var activeSession: ASWebAuthenticationSession?

    struct AuthTokens: Sendable {
        let googleAccessToken: String
        let googleRefreshToken: String?
        let googleExpiresInSeconds: Int
        let firebaseIdToken: String?
        let firebaseRefreshToken: String?
        let userId: String
        let email: String?
        let displayName: String?
        let picture: String?
    }

    struct FirebaseSession: Sendable {
        let idToken: String
        let refreshToken: String
        let userId: String
    }

    /// Signs in anonymously via Firebase Identity Toolkit so Cloud Run requests carry a real verified
    /// Firebase ID token on first launch before the user connects Google Workspace.
    func signInAnonymously(firebaseWebApiKey: String) async throws -> FirebaseSession {
        let key = firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              let url = Self.urlWithQuery(
                  "https://identitytoolkit.googleapis.com/v1/accounts:signUp",
                  items: [URLQueryItem(name: "key", value: key)]
              ) else {
            throw NSError(domain: "MeekerAuth", code: 10, userInfo: [NSLocalizedDescriptionKey: "Missing Firebase API key."])
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"returnSecureToken":true}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data, fallbackMessage: "Anonymous Firebase sign-in failed.", errorCode: 11)
        struct AnonResp: Decodable { let idToken: String?; let refreshToken: String?; let localId: String? }
        let decoded = try JSONDecoder().decode(AnonResp.self, from: data)
        guard let idToken = decoded.idToken, let refresh = decoded.refreshToken, let uid = decoded.localId else {
            throw NSError(domain: "MeekerAuth", code: 11, userInfo: [NSLocalizedDescriptionKey: "Anonymous Firebase sign-in failed."])
        }
        return FirebaseSession(idToken: idToken, refreshToken: refresh, userId: uid)
    }

    /// Refreshes an expired Firebase ID token using the stored refresh token.
    func refreshFirebaseIdToken(refreshToken: String, firebaseWebApiKey: String) async throws -> FirebaseSession {
        let key = firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !trimmedRefresh.isEmpty,
              let url = Self.urlWithQuery(
                  "https://securetoken.googleapis.com/v1/token",
                  items: [URLQueryItem(name: "key", value: key)]
              ) else {
            throw NSError(domain: "MeekerAuth", code: 12, userInfo: [NSLocalizedDescriptionKey: "Missing Firebase API key or refresh token."])
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncodedBody([
            ("grant_type", "refresh_token"),
            ("refresh_token", trimmedRefresh),
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data, fallbackMessage: "Firebase token refresh failed.", errorCode: 13)
        struct RefreshResp: Decodable { let id_token: String?; let refresh_token: String?; let user_id: String? }
        let decoded = try JSONDecoder().decode(RefreshResp.self, from: data)
        guard let idToken = decoded.id_token, let uid = decoded.user_id else {
            throw NSError(domain: "MeekerAuth", code: 13, userInfo: [NSLocalizedDescriptionKey: "Token refresh failed."])
        }
        return FirebaseSession(idToken: idToken, refreshToken: decoded.refresh_token ?? trimmedRefresh, userId: uid)
    }

    /// Refreshes an expired Google Workspace OAuth access token using the PKCE refresh token.
    func refreshGoogleAccessToken(refreshToken: String, clientId: String) async throws -> (accessToken: String, expiresIn: Int) {
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty, !trimmedRefresh.isEmpty else {
            throw NSError(domain: "MeekerAuth", code: 14, userInfo: [NSLocalizedDescriptionKey: "Missing Google OAuth credentials."])
        }
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncodedBody([
            ("client_id", trimmedClientId),
            ("refresh_token", trimmedRefresh),
            ("grant_type", "refresh_token"),
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.validateHTTPResponse(response, data: data, fallbackMessage: "Google OAuth refresh failed.", errorCode: 15)
        struct RefreshGoogleResp: Decodable {
            let access_token: String?
            let expires_in: Int?
            let error_description: String?
        }
        let resp = try JSONDecoder().decode(RefreshGoogleResp.self, from: data)
        guard let access = resp.access_token, !access.isEmpty else {
            throw NSError(domain: "MeekerAuth", code: 15, userInfo: [NSLocalizedDescriptionKey: resp.error_description ?? "Google OAuth refresh failed."])
        }
        return (access, max(300, resp.expires_in ?? 3500))
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    func signIn(clientId: String, firebaseWebApiKey: String) async throws -> AuthTokens {
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            throw NSError(domain: "MeekerAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter your Google iOS OAuth Client ID first."])
        }

        // Google iOS OAuth client redirect scheme is the reversed client ID.
        let reversedScheme = trimmedClientId.split(separator: ".").reversed().joined(separator: ".")
        let redirectURI = "\(reversedScheme):/oauth2redirect/google"

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let oauthState = Self.generateCodeVerifier()
        let scopes = [
            "openid",
            "email",
            "profile",
            "https://www.googleapis.com/auth/calendar.events",
            "https://www.googleapis.com/auth/tasks",
            "https://www.googleapis.com/auth/drive.file",
        ].joined(separator: " ")

        guard let authURL = Self.urlWithQuery(
            "https://accounts.google.com/o/oauth2/v2/auth",
            items: [
                URLQueryItem(name: "client_id", value: trimmedClientId),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: scopes),
                URLQueryItem(name: "state", value: oauthState),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
            ]
        ) else {
            throw NSError(domain: "MeekerAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid Google OAuth configuration."])
        }

        let callbackURL: URL
        do {
            defer { activeSession = nil }
            callbackURL = try await Self.runWebAuthSession(
                url: authURL,
                callbackScheme: reversedScheme,
                presenter: self,
                retain: { [weak self] s in self?.activeSession = s }
            )
        }

        let callbackItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems
        if let oauthError = callbackItems?.first(where: { $0.name == "error" })?.value, !oauthError.isEmpty {
            let description = callbackItems?.first(where: { $0.name == "error_description" })?.value
            let message = oauthError == "access_denied"
                ? "Google sign-in was cancelled."
                : (description ?? "Google sign-in failed (\(oauthError)).")
            throw NSError(domain: "MeekerAuth", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }

        let returnedState = callbackItems?.first(where: { $0.name == "state" })?.value
        guard returnedState == oauthState else {
            throw NSError(domain: "MeekerAuth", code: 5, userInfo: [NSLocalizedDescriptionKey: "OAuth state mismatch — sign-in aborted for security."])
        }

        guard let code = callbackItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw NSError(domain: "MeekerAuth", code: 3, userInfo: [NSLocalizedDescriptionKey: "No authorization code returned from Google."])
        }

        // Exchange authorization code for Google access_token, refresh_token & id_token.
        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.httpBody = Self.formEncodedBody([
            ("client_id", trimmedClientId),
            ("code", code),
            ("code_verifier", verifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", redirectURI),
        ])

        let (tokenData, tokenResponse) = try await URLSession.shared.data(for: tokenReq)
        try Self.validateHTTPResponse(tokenResponse, data: tokenData, fallbackMessage: "Token exchange failed.", errorCode: 4)
        struct GoogleTokenResp: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Int?
            let id_token: String?
            let error_description: String?
        }
        let googleResp = try JSONDecoder().decode(GoogleTokenResp.self, from: tokenData)
        guard let accessToken = googleResp.access_token, !accessToken.isEmpty else {
            throw NSError(domain: "MeekerAuth", code: 4, userInfo: [NSLocalizedDescriptionKey: googleResp.error_description ?? "Token exchange failed."])
        }

        // Fetch Google user profile.
        var profileReq = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!, timeoutInterval: 15)
        profileReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        struct Profile: Decodable { let sub: String?; let email: String?; let name: String?; let picture: String? }
        var profile: Profile? = nil
        if let (profileData, profileResponse) = try? await URLSession.shared.data(for: profileReq),
           let http = profileResponse as? HTTPURLResponse,
           (200...299).contains(http.statusCode) {
            profile = try? JSONDecoder().decode(Profile.self, from: profileData)
        }

        // Exchange Google OIDC id_token for a canonical cross-device Firebase Auth session.
        // Never silently swallow IdP errors when Firebase is configured — otherwise the device would
        // remain stuck on an isolated anonymous UID while appearing signed into Google.
        var firebaseToken: String? = nil
        var firebaseRefresh: String? = nil
        var uid = profile?.sub ?? "google_user"
        let trimmedApiKey = firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedApiKey.isEmpty {
            guard let idToken = googleResp.id_token, !idToken.isEmpty else {
                throw NSError(
                    domain: "MeekerAuth",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Google sign-in did not return an identity token required for Meeker Cloud sync."]
                )
            }
            guard let fbUrl = Self.urlWithQuery(
                "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp",
                items: [URLQueryItem(name: "key", value: trimmedApiKey)]
            ) else {
                throw NSError(
                    domain: "MeekerAuth",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid Firebase Identity Toolkit URL."]
                )
            }
            var fbReq = URLRequest(url: fbUrl, timeoutInterval: 15)
            fbReq.httpMethod = "POST"
            fbReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let fbBody: [String: Any] = [
                "postBody": Self.formEncodedString([
                    ("id_token", idToken),
                    ("providerId", "google.com"),
                ]),
                "requestUri": "http://localhost",
                "returnIdpCredential": true,
                "returnSecureToken": true,
            ]
            fbReq.httpBody = try JSONSerialization.data(withJSONObject: fbBody)
            let (fbData, fbResponse) = try await URLSession.shared.data(for: fbReq)
            try Self.validateHTTPResponse(
                fbResponse,
                data: fbData,
                fallbackMessage: "Firebase Cloud Account sign-in failed. Confirm Google Sign-In is enabled in your Firebase Authentication console.",
                errorCode: 7
            )
            struct FirebaseResp: Decodable { let idToken: String?; let refreshToken: String?; let localId: String? }
            let fb = try JSONDecoder().decode(FirebaseResp.self, from: fbData)
            guard let idTok = fb.idToken, !idTok.isEmpty, let localId = fb.localId, !localId.isEmpty else {
                throw NSError(
                    domain: "MeekerAuth",
                    code: 7,
                    userInfo: [NSLocalizedDescriptionKey: "Firebase returned an incomplete Cloud Account session."]
                )
            }
            firebaseToken = idTok
            firebaseRefresh = fb.refreshToken
            uid = localId
        }

        return AuthTokens(
            googleAccessToken: accessToken,
            googleRefreshToken: googleResp.refresh_token,
            googleExpiresInSeconds: max(300, googleResp.expires_in ?? 3500),
            firebaseIdToken: firebaseToken,
            firebaseRefreshToken: firebaseRefresh,
            userId: uid,
            email: profile?.email,
            displayName: profile?.name,
            picture: profile?.picture
        )
    }

    private static let formUnreservedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    private static func formEncodeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formUnreservedCharacters) ?? value
    }

    private static func formEncodedString(_ params: [(String, String)]) -> String {
        params
            .map { "\(formEncodeComponent($0.0))=\(formEncodeComponent($0.1))" }
            .joined(separator: "&")
    }

    private static func formEncodedBody(_ params: [(String, String)]) -> Data {
        Data(formEncodedString(params).utf8)
    }

    private static func urlWithQuery(_ base: String, items: [URLQueryItem]) -> URL? {
        guard var comps = URLComponents(string: base) else { return nil }
        comps.queryItems = items
        return comps.url
    }

    private static func validateHTTPResponse(
        _ response: URLResponse,
        data: Data,
        fallbackMessage: String,
        errorCode: Int
    ) throws {
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "MeekerAuth", code: errorCode, userInfo: [NSLocalizedDescriptionKey: fallbackMessage])
        }
        guard (200...299).contains(http.statusCode) else {
            struct FirebaseErrorEnvelope: Decodable {
                struct Detail: Decodable { let message: String? }
                let error: Detail?
            }
            struct OAuthErrorEnvelope: Decodable {
                let error_description: String?
                let error: String?
            }
            let message: String
            if let fbMsg = try? JSONDecoder().decode(FirebaseErrorEnvelope.self, from: data).error?.message,
               !fbMsg.isEmpty {
                message = "\(fallbackMessage) (\(fbMsg))"
            } else if let oauth = try? JSONDecoder().decode(OAuthErrorEnvelope.self, from: data),
                      let desc = oauth.error_description ?? oauth.error, !desc.isEmpty {
                message = desc
            } else {
                message = "\(fallbackMessage) (HTTP \(http.statusCode))"
            }
            throw NSError(domain: "MeekerAuth", code: errorCode, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func runWebAuthSession(
        url: URL,
        callbackScheme: String,
        presenter: ASWebAuthenticationPresentationContextProviding,
        retain: @escaping @MainActor (ASWebAuthenticationSession?) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let coordinator = WebAuthSessionCoordinator()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                coordinator.start(
                    url: url,
                    callbackScheme: callbackScheme,
                    presenter: presenter,
                    retain: retain,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { @MainActor in
                coordinator.cancel()
            }
        }
    }

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
private final class WebAuthSessionCoordinator {
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: ASWebAuthenticationSession?
    private var retain: (@MainActor (ASWebAuthenticationSession?) -> Void)?
    private var finished = false
    private var pendingResult: Result<URL, Error>?

    func start(
        url: URL,
        callbackScheme: String,
        presenter: ASWebAuthenticationPresentationContextProviding,
        retain: @escaping @MainActor (ASWebAuthenticationSession?) -> Void,
        continuation: CheckedContinuation<URL, Error>
    ) {
        self.retain = retain
        if finished {
            let result = pendingResult ?? .failure(CancellationError())
            pendingResult = nil
            self.retain = nil
            retain(nil)
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation

        let session = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: callbackScheme
        ) { @Sendable [weak self] callbackURL, error in
            let result: Result<URL, Error>
            if let error {
                result = .failure(error)
            } else if let callbackURL {
                result = .success(callbackURL)
            } else {
                result = .failure(NSError(
                    domain: "MeekerAuth",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Sign-in cancelled."]
                ))
            }
            Task { @MainActor in
                self?.finish(result)
            }
        }
        session.presentationContextProvider = presenter
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        retain(session)

        let started = session.start()
        if !started {
            finish(.failure(NSError(
                domain: "MeekerAuth",
                code: 8,
                userInfo: [NSLocalizedDescriptionKey: "Could not start Google sign-in session."]
            )))
        }
    }

    func cancel() {
        session?.cancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        session = nil
        let retainCallback = retain
        retain = nil
        retainCallback?(nil)
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            pendingResult = result
        }
    }
}
