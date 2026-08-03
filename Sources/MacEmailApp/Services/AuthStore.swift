@preconcurrency import AppAuth
import AppKit
import Foundation

struct OAuthConfiguration {
    let clientID: String
    let clientSecret: String?

    static func load() -> OAuthConfiguration? {
        let environment = ProcessInfo.processInfo.environment
        let local = localConfiguration()
        let clientID = environment["MACEMAILAPP_GOOGLE_CLIENT_ID"]
            ?? Bundle.main.object(forInfoDictionaryKey: "GOOGLE_OAUTH_CLIENT_ID") as? String
            ?? local["GOOGLE_OAUTH_CLIENT_ID"]
        let clientSecret = environment["MACEMAILAPP_GOOGLE_CLIENT_SECRET"]
            ?? Bundle.main.object(forInfoDictionaryKey: "GOOGLE_OAUTH_CLIENT_SECRET") as? String
            ?? local["GOOGLE_OAUTH_CLIENT_SECRET"]
        guard let clientID, !clientID.isEmpty, !clientID.hasPrefix("YOUR_") else { return nil }
        return OAuthConfiguration(clientID: clientID, clientSecret: clientSecret?.nilIfBlank)
    }

    private static func localConfiguration() -> [String: String] {
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Config/Local.xcconfig")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        return text
            .split(whereSeparator: \.isNewline)
            .reduce(into: [:]) { values, line in
                let parts = line.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard parts.count == 2, !parts[0].hasPrefix("//") else { return }
                values[parts[0]] = parts[1]
            }
    }
}

struct AuthorizedAccount {
    let authStateKey: String
    let accessToken: String
}

private struct StoredAuthorization: Sendable {
    let archive: Data
    let accessToken: String
}

enum AuthenticationError: LocalizedError {
    case missingConfiguration
    case loopbackListener(String)
    case authorizationFailed(String)
    case noAccessToken
    case invalidStoredState

    var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            "Google OAuth is not configured. Add your client ID to the local configuration."
        case .loopbackListener(let detail):
            "Could not start the local OAuth listener: \(detail)"
        case .authorizationFailed(let detail):
            "Google sign-in failed: \(detail)"
        case .noAccessToken:
            "Google did not return an access token."
        case .invalidStoredState:
            "The stored Google authorization state is invalid. Sign in again."
        }
    }
}

@MainActor
final class AuthStore: ObservableObject {
    @Published private(set) var isAuthorizing = false
    @Published private(set) var errorMessage: String?

    private let keychain = KeychainStore()
    private var redirectHandlers: [String: OIDRedirectHTTPHandler] = [:]
    /// OAuth states are loaded from Keychain once per app session. Gmail sync
    /// makes many API requests, and repeatedly reading/updating a protected
    /// Keychain item causes needless password prompts.
    private var authorizationStates: [String: OIDAuthState] = [:]

    func authorize(presentingWindow: NSWindow) async throws -> AuthorizedAccount {
        guard let configuration = OAuthConfiguration.load() else {
            throw AuthenticationError.missingConfiguration
        }
        isAuthorizing = true
        errorMessage = nil
        defer { isAuthorizing = false }

        let key = UUID().uuidString
        // Keep the completion response on the loopback listener. Redirecting
        // the browser to an unowned hostname after OAuth creates an avoidable
        // navigation and provides no benefit to the authorization flow.
        let handler = OIDRedirectHTTPHandler(successURL: nil)
        var listenerError: NSError?
        let redirectURL = handler.startHTTPListener(&listenerError)
        if let listenerError {
            throw AuthenticationError.loopbackListener(listenerError.localizedDescription)
        }
        redirectHandlers[key] = handler
        defer { redirectHandlers[key] = nil }

        let authorization = try await discoverAndPresent(
            configuration: configuration,
            redirectURL: redirectURL,
            handler: handler,
            presentingWindow: presentingWindow,
            key: key
        )
        try keychain.save(authorization.archive, account: key)
        guard let state = try NSKeyedUnarchiver.unarchivedObject(
            ofClass: OIDAuthState.self,
            from: authorization.archive
        ) else {
            throw AuthenticationError.invalidStoredState
        }
        authorizationStates[key] = state
        return AuthorizedAccount(authStateKey: key, accessToken: authorization.accessToken)
    }

    func accessToken(for authStateKey: String) async throws -> String {
        let state: OIDAuthState
        if let cached = authorizationStates[authStateKey] {
            state = cached
        } else {
            guard let data = try keychain.load(account: authStateKey),
                  let restored = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: data)
            else {
                throw AuthenticationError.invalidStoredState
            }
            authorizationStates[authStateKey] = restored
            state = restored
        }

        let tokenBeforeRefresh = state.lastTokenResponse?.accessToken
        return try await withCheckedThrowingContinuation { continuation in
            state.performAction { accessToken, _, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let accessToken else {
                    continuation.resume(throwing: AuthenticationError.noAccessToken)
                    return
                }
                // `performAction` returns the existing token when it is still
                // fresh. Updating Keychain in that case prompted repeatedly.
                // Persist only when AppAuth produced a new access token.
                guard accessToken != tokenBeforeRefresh else {
                    continuation.resume(returning: accessToken)
                    return
                }
                do {
                    let refreshed = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
                    try self.keychain.save(refreshed, account: authStateKey)
                    continuation.resume(returning: accessToken)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func disconnect(authStateKey: String) throws {
        try keychain.delete(account: authStateKey)
        authorizationStates[authStateKey] = nil
    }

    private func discoverAndPresent(
        configuration: OAuthConfiguration,
        redirectURL: URL,
        handler: OIDRedirectHTTPHandler,
        presentingWindow: NSWindow,
        key: String
    ) async throws -> StoredAuthorization {
        let issuer = URL(string: "https://accounts.google.com")!
        return try await withCheckedThrowingContinuation { continuation in
            OIDAuthorizationService.discoverConfiguration(forIssuer: issuer) { serviceConfiguration, discoveryError in
                if let discoveryError {
                    continuation.resume(throwing: discoveryError)
                    return
                }
                guard let serviceConfiguration else {
                    continuation.resume(throwing: AuthenticationError.authorizationFailed("Google discovery returned no configuration."))
                    return
                }

                let request = OIDAuthorizationRequest(
                    configuration: serviceConfiguration,
                    clientId: configuration.clientID,
                    clientSecret: configuration.clientSecret,
                    scopes: [
                        "https://www.googleapis.com/auth/gmail.modify",
                        "https://www.googleapis.com/auth/gmail.settings.basic"
                    ],
                    redirectURL: redirectURL,
                    responseType: OIDResponseTypeCode,
                    additionalParameters: [
                        "access_type": "offline",
                        "prompt": "consent select_account"
                    ]
                )
                let flow = OIDAuthState.authState(
                    byPresenting: request,
                    presenting: presentingWindow
                ) { authState, authorizationError in
                    if let authorizationError {
                        continuation.resume(throwing: AuthenticationError.authorizationFailed(authorizationError.localizedDescription))
                    } else if let authState {
                        do {
                            guard let accessToken = authState.lastTokenResponse?.accessToken else {
                                continuation.resume(throwing: AuthenticationError.noAccessToken)
                                return
                            }
                            let archive = try NSKeyedArchiver.archivedData(withRootObject: authState, requiringSecureCoding: true)
                            continuation.resume(returning: StoredAuthorization(archive: archive, accessToken: accessToken))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    } else {
                        continuation.resume(throwing: AuthenticationError.authorizationFailed("No authorization state was returned."))
                    }
                }
                handler.currentAuthorizationFlow = flow
            }
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
