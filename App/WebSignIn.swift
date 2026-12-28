import AuthenticationServices
import UIKit
import MicrofeedCore

enum WebSignInError: LocalizedError {
    case canceled
    var errorDescription: String? { "Sign-in was canceled. Try again when you’re ready." }
}

@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    func authenticate(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "org.microfeed.apple") { [weak self] callback, error in
                Task { @MainActor in self?.session = nil }
                if let callback { continuation.resume(returning: callback) }
                else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: WebSignInError.canceled)
                } else { continuation.resume(throwing: error ?? ClientError.message("Could not finish browser sign-in.")) }
            }
            session.presentationContextProvider = self
            // The system browser, not an embedded WebView, handles credentials.
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() { self.session = nil; continuation.resume(throwing: ClientError.message("Could not open browser sign-in.")) }
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
