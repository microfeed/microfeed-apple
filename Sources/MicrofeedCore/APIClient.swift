import Foundation
import CryptoKit

public struct APIError: LocalizedError, Sendable {
    public let status: Int
    public let code: String?
    public let requiresReconnect: Bool

    init(status: Int, code: String?, requiresReconnect: Bool = false) {
        self.status = status
        self.code = code
        self.requiresReconnect = requiresReconnect || status == 401
    }

    public var errorDescription: String? {
        if requiresReconnect { return "Your connection needs a new sign-in. Your offline content is still available." }
        switch status {
        case 400 where code == "invalid_sync_cursor": return "The instance rejected the sync request. Your offline content is still available."
        case 403: return "The instance did not allow this action. Check API access and the permissions you approved."
        case 404: return "This endpoint or item was not found. Check that the instance has API access and built-in login enabled."
        case 409: return code == "sync_reset_required" ? "The content mirror needs to be rebuilt." : "The server reports a conflict. Sync and review the item before saving again."
        case 426: return "This instance needs a newer version of the app. Your offline content is preserved."
        default: return "The instance returned HTTP \(status). No offline change has been queued."
        }
    }
}

public struct HTTPResult: Sendable {
    public var data: Data
    public var status: Int
    public var headers: [String: String]
    public init(data: Data, status: Int, headers: [String: String] = [:]) { self.data = data; self.status = status; self.headers = headers }
    public func header(_ name: String) -> String? { headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value }
}
public protocol HTTPTransport: Sendable { func send(_ request: URLRequest) async throws -> HTTPResult }
public final class NetworkTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCache = nil
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    public func send(_ request: URLRequest) async throws -> HTTPResult {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ClientError.message("The instance did not return an HTTP response.") }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { values, pair in
            if let name = pair.key as? String, let value = pair.value as? String { values[name] = value }
        }
        return HTTPResult(data: data, status: response.statusCode, headers: headers)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward credentials to another origin. Canonical paths already
        // include trailing slashes, so authenticated requests need no redirects.
        completionHandler(nil)
    }
}

public struct OAuthAttempt: Sendable {
    public static let clientID = "microfeed-apple"
    public static let callback = "org.microfeed.apple:/oauth/callback"
    public let state: String
    public let verifier: String
    public let url: URL
    public init(instance: Instance, discovery: Discovery, metadata: OAuthMetadata) throws {
        let random = { (0..<32).map { _ in UInt8.random(in: .min ... .max) } }
        state = Data(random()).base64URL
        verifier = Data(random()).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var parts = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false)!
        parts.queryItems = ["client_id": Self.clientID, "redirect_uri": Self.callback, "response_type": "code", "scope": "content:read content:write offline_access", "resource": discovery.oauthResource, "code_challenge": challenge, "code_challenge_method": "S256", "state": state].map(URLQueryItem.init)
        guard let result = parts.url else { throw ClientError.message("Could not create an authorization request.") }
        url = result
    }
    public func code(from url: URL, issuer: String) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "org.microfeed.apple", parts.host == nil, parts.path == "/oauth/callback",
              parts.fragment == nil else { throw ClientError.message("The sign-in callback did not match this app.") }
        let pairs = parts.queryItems ?? []
        guard Set(pairs.map(\.name)).count == pairs.count else { throw ClientError.message("The sign-in callback contained duplicate fields.") }
        let values = Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
        guard values["state"] == state, values["iss"] == issuer else { throw ClientError.message("Could not verify this sign-in response. Please try again.") }
        guard values["error"] == nil, let code = values["code"], !code.isEmpty else { throw ClientError.message("Sign-in was not approved.") }
        return code
    }
}
extension Data { var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") } }

public actor APIClient {
    public let instance: Instance
    private let credentials: any CredentialStore
    private let transport: any HTTPTransport
    private var connection: (Discovery, OAuthMetadata)?
    private var refreshing: Task<Tokens, Error>?
    public init(instance: Instance, credentials: any CredentialStore, transport: any HTTPTransport = NetworkTransport()) {
        self.instance = instance; self.credentials = credentials; self.transport = transport
    }
    public func discover() async throws -> (Discovery, OAuthMetadata) {
        if let connection { return connection }
        let discovery: Discovery = try await json(URLRequest(url: instance.origin.appendingPathComponent(".well-known/microfeed")))
        guard discovery.oauthResource == instance.origin.absoluteString,
              [discovery.apiBaseURL, discovery.authorizationServerMetadata, discovery.sync.url].allSatisfy(instance.accepts),
              discovery.sync.versions.contains(1) else { throw ClientError.message("This instance has incompatible or unsafe client discovery details.") }
        let metadata: OAuthMetadata = try await json(URLRequest(url: discovery.authorizationServerMetadata))
        guard metadata.issuer == instance.origin.absoluteString + "/api/auth",
              [metadata.authorizationEndpoint, metadata.tokenEndpoint, metadata.revocationEndpoint].allSatisfy(instance.accepts),
              metadata.codeChallengeMethodsSupported.contains("S256"), metadata.tokenEndpointAuthMethodsSupported.contains("none") else {
            throw ClientError.message("This instance does not support the required native-app sign-in flow.")
        }
        connection = (discovery, metadata); return (discovery, metadata)
    }
    public func beginAuthorization() async throws -> OAuthAttempt {
        let (discovery, metadata) = try await discover()
        return try OAuthAttempt(instance: instance, discovery: discovery, metadata: metadata)
    }
    public func finishAuthorization(_ attempt: OAuthAttempt, callback: URL) async throws {
        let (discovery, metadata) = try await discover()
        let code = try attempt.code(from: callback, issuer: metadata.issuer)
        let unlock = try await credentials.lock(for: instance.id)
        defer { unlock?() }
        let tokens = try await tokenRequest(metadata.tokenEndpoint, parameters: ["grant_type": "authorization_code", "client_id": OAuthAttempt.clientID, "redirect_uri": OAuthAttempt.callback, "code": code, "code_verifier": attempt.verifier, "resource": discovery.oauthResource])
        try await credentials.write(tokens, for: instance.id)
    }
    private func json<T: Decodable>(_ request: URLRequest, refreshingCredentials: Bool = false) async throws -> T {
        let result = try await transport.send(request)
        try check(result, refreshingCredentials: refreshingCredentials)
        do { return try JSONDecoder().decode(T.self, from: result.data) }
        catch { throw ClientError.message("The instance returned an unsupported response format.") }
    }
    private func check(_ result: HTTPResult, refreshingCredentials: Bool = false) throws {
        guard (200..<300).contains(result.status) else {
            let body = try? JSONDecoder().decode([String: JSONValue].self, from: result.data)
            let oauthError = body?["error"]?.string
            let code = body?["code"]?.string ?? oauthError
            let rejectedRefresh = refreshingCredentials && result.status == 400
                && ["invalid_grant", "invalid_token"].contains(oauthError ?? code ?? "")
            throw APIError(status: result.status, code: code, requiresReconnect: rejectedRefresh)
        }
    }
    private func form(_ values: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(values.sorted { $0.key < $1.key }.map { "\($0.key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&").utf8)
    }
    private func tokenRequest(_ endpoint: URL, parameters: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: endpoint); request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(parameters)
        struct Response: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double; let token_type: String }
        let result: Response = try await json(request, refreshingCredentials: parameters["grant_type"] == "refresh_token")
        guard result.token_type.lowercased() == "bearer", !result.access_token.isEmpty else { throw ClientError.message("Unsupported sign-in credential format.") }
        return Tokens(accessToken: result.access_token, refreshToken: result.refresh_token, expiresAt: Date().addingTimeInterval(result.expires_in))
    }
    private func tokens(forceRefresh: Bool = false, rejectedAccessToken: String? = nil) async throws -> Tokens {
        if let refreshing { return try await refreshing.value }
        guard let observed = try await credentials.read(for: instance.id) else { throw APIError(status: 401, code: nil) }
        if let refreshing { return try await refreshing.value }
        if !forceRefresh && observed.expiresAt.timeIntervalSinceNow > 60 { return observed }
        let task = Task<Tokens, Error> {
            let (discovery, metadata) = try await discover()
            let unlock = try await credentials.lock(for: instance.id)
            defer { unlock?() }
            guard let current = try await credentials.read(for: instance.id) else { throw APIError(status: 401, code: nil) }
            // Another process may have refreshed while this request was waiting.
            let replaced = current.accessToken != (rejectedAccessToken ?? observed.accessToken)
            if current.expiresAt.timeIntervalSinceNow > 60 && (!forceRefresh || replaced) { return current }
            guard let refresh = current.refreshToken else { throw APIError(status: 401, code: nil) }
            var next = try await tokenRequest(metadata.tokenEndpoint, parameters: ["grant_type": "refresh_token", "client_id": OAuthAttempt.clientID, "refresh_token": refresh, "resource": discovery.oauthResource])
            if next.refreshToken == nil { next.refreshToken = current.refreshToken }
            try await credentials.write(next, for: instance.id)
            return next
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }
    private func authorized(_ request: URLRequest) async throws -> HTTPResult {
        guard let url = request.url, instance.accepts(url) else { throw ClientError.message("Refusing a request outside this instance.") }
        var outgoing = request
        let accessToken = try await tokens().accessToken
        outgoing.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        var result = try await transport.send(outgoing)
        if result.status == 401 {
            let refreshed = try await tokens(forceRefresh: true, rejectedAccessToken: accessToken)
            outgoing.setValue("Bearer \(refreshed.accessToken)", forHTTPHeaderField: "Authorization")
            result = try await transport.send(outgoing)
        }
        try check(result); return result
    }
    public func sync(cursor: String?) async throws -> SyncPage {
        let (discovery, _) = try await discover()
        var parts = URLComponents(url: discovery.sync.url, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "sync_version", value: "1")] + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
        let result = try await authorized(URLRequest(url: parts.url!))
        let page = try JSONDecoder().decode(SyncPage.self, from: result.data)
        guard page.syncVersion == 1, !page.cursor.isEmpty else { throw ClientError.message("Unsupported sync format. Your local content has been preserved.") }
        return page
    }
    public func channelImageURL() async throws -> URL? {
        let channel = try await channelMetadata()
        return try channelImageURL(from: channel.icon)
    }
    func channelMetadata() async throws -> (details: ChannelDetails, icon: String?) {
        let (discovery, _) = try await discover()
        var parts = URLComponents(url: discovery.apiBaseURL.appendingPathComponent("feed", isDirectory: true), resolvingAgainstBaseURL: false)!
        // Only channel metadata is needed; avoid downloading the whole feed.
        parts.queryItems = [URLQueryItem(name: "limit", value: "1")]
        let result = try await authorized(URLRequest(url: parts.url!))
        struct Channel: Decodable {
            struct Microfeed: Decodable { let description_text: String? }
            let title: String?
            let description: String?
            let icon: String?
            let _microfeed: Microfeed?
        }
        let channel = try JSONDecoder().decode(Channel.self, from: result.data)
        let details = ChannelDetails(title: channel.title, description: channel._microfeed?.description_text ?? channel.description)
        return (details, channel.icon)
    }
    nonisolated func channelImageURL(from icon: String?) throws -> URL? {
        guard let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty else { return nil }
        guard let url = URL(string: icon, relativeTo: instance.origin)?.absoluteURL,
              url.user == nil, url.password == nil, url.host != nil,
              url.scheme?.lowercased() == "https" || (url.scheme?.lowercased() == "http" && instance.origin.scheme == "http" && instance.accepts(url)) else {
            throw ClientError.message("The channel image address is unsupported.")
        }
        return url
    }
    /// Returns an ID only when the server confirms a fresh creation.
    /// A replay or a successful write without a receipt still counts as a save.
    @discardableResult
    public func saveItem(id: String?, payload: Data, idempotencyKey: String) async throws -> String? {
        let (discovery, _) = try await discover()
        var url = discovery.apiBaseURL.appendingPathComponent("items", isDirectory: true)
        if let id { url = url.appendingPathComponent(id, isDirectory: true) }
        var request = URLRequest(url: url); request.httpMethod = id == nil ? "POST" : "PUT"; request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if id == nil { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        let result = try await authorized(request)
        struct Receipt: Decodable { let id: String }
        guard id == nil, result.status == 201, result.header("Idempotency-Replayed") == nil,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: result.data),
              !receipt.id.isEmpty, receipt.id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else { return nil }
        return receipt.id
    }
    public func deleteItem(id: String) async throws {
        let (discovery, _) = try await discover()
        var request = URLRequest(url: discovery.apiBaseURL.appendingPathComponent("items", isDirectory: true).appendingPathComponent(id, isDirectory: true))
        request.httpMethod = "DELETE"
        // A missing content type is treated as a form submission by the
        // server's CSRF guard, including a DELETE with an empty body.
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await authorized(request)
    }
    public func refreshCredentials() async throws { _ = try await tokens(forceRefresh: true) }
    public func disconnect() async throws {
        let unlock = try await credentials.lock(for: instance.id)
        defer { unlock?() }
        let current = try await credentials.read(for: instance.id)
        if let current {
            let (_, metadata) = try await discover()
            for value in [current.refreshToken, current.accessToken].compactMap({ $0 }) {
                var request = URLRequest(url: metadata.revocationEndpoint); request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = form(["token": value, "client_id": OAuthAttempt.clientID])
                let result = try await transport.send(request); try check(result)
            }
        }
        try await credentials.remove(for: instance.id)
    }
}
