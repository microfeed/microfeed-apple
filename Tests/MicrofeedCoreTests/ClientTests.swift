import XCTest
import CryptoKit
@testable import MicrofeedCore

actor MemoryCredentials: CredentialStore {
    var values: [String: Tokens] = [:]
    private var locked = false
    func read(for instance: String) -> Tokens? { values[instance] }
    func write(_ tokens: Tokens, for instance: String) { values[instance] = tokens }
    func remove(for instance: String) { values[instance] = nil }
    func lock(for instance: String) async throws -> (@Sendable () -> Void)? {
        while locked {
            try await Task.sleep(for: .milliseconds(5))
        }
        locked = true
        return { Task { await self.unlock() } }
    }
    private func unlock() { locked = false }
}
actor TestTransport: HTTPTransport {
    var syncSteps: [HTTPResult]
    var failSyncAt: Int?
    var syncRequests = 0
    var cursors: [String?] = []
    var refreshes = 0
    let refreshError: HTTPResult?
    var unsafeDiscovery = false
    var mutations: [URLRequest] = []
    private var mutationResponse = HTTPResult(data: Data(), status: 204)
    private var channel: [String: JSONValue] = [:]
    var feedRequests: [URLRequest] = []
    let origin = "https://example.com"
    init(pages: [HTTPResult] = [], refreshError: HTTPResult? = nil) {
        syncSteps = pages
        self.refreshError = refreshError
    }
    func configureFailure(_ at: Int?) { failSyncAt = at }
    func setUnsafeDiscovery() { unsafeDiscovery = true }
    func append(_ result: HTTPResult) { syncSteps.append(result) }
    func setMutationResponse(_ response: HTTPResult) { mutationResponse = response }
    func setChannel(_ fields: [String: JSONValue]) { channel = fields }
    func setChannelIcon(_ value: String?) { channel["icon"] = value.map(JSONValue.string) }
    func send(_ request: URLRequest) async throws -> HTTPResult {
        let path = request.url!.path
        if path == "/.well-known/microfeed" {
            return HTTPResult(data: Data("""
            {"api_base_url":"\(origin)/api/v1/","oauth_resource":"\(origin)","authorization_server_metadata":"\(unsafeDiscovery ? "https://evil.example" : origin)/.well-known/oauth-authorization-server/api/auth","sync":{"url":"\(origin)/api/v1/sync/","versions":[1]}}
            """.utf8), status: 200)
        }
        if path.contains(".well-known/oauth-authorization-server") { return HTTPResult(data: Data("""
        {"issuer":"\(origin)/api/auth","authorization_endpoint":"\(origin)/api/auth/oauth2/authorize","token_endpoint":"\(origin)/api/auth/oauth2/token","revocation_endpoint":"\(origin)/api/auth/oauth2/revoke","code_challenge_methods_supported":["S256"],"token_endpoint_auth_methods_supported":["none"]}
        """.utf8), status: 200) }
        if path == "/api/auth/oauth2/token" {
            refreshes += 1
            if let refreshError { return refreshError }
            try await Task.sleep(for: .milliseconds(30))
            return HTTPResult(data: Data("{\"access_token\":\"test-access\",\"refresh_token\":\"test-rotated\",\"expires_in\":3600,\"token_type\":\"Bearer\"}".utf8), status: 200)
        }
        if path == "/api/v1/sync/" || path == "/api/v1/sync" {
            syncRequests += 1
            cursors.append(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cursor" })?.value)
            if syncRequests == failSyncAt { throw URLError(.networkConnectionLost) }
            guard !syncSteps.isEmpty else { throw ClientError.message("Unexpected test request") }
            return syncSteps.removeFirst()
        }
        if path == "/api/v1/feed/" || path == "/api/v1/feed" {
            feedRequests.append(request)
            return HTTPResult(data: try JSONEncoder().encode(channel), status: 200)
        }
        if path.hasPrefix("/api/v1/items") {
            mutations.append(request)
            guard request.value(forHTTPHeaderField: "Content-Type") == "application/json" else {
                return HTTPResult(data: Data(), status: 403)
            }
            return mutationResponse
        }
        throw ClientError.message("Unexpected network path")
    }
}
func response(_ page: SyncPage) throws -> HTTPResult { HTTPResult(data: try JSONEncoder().encode(page), status: 200) }
func resetResponse() -> HTTPResult { HTTPResult(data: Data("{\"code\":\"sync_reset_required\"}".utf8), status: 409) }
func authenticated(_ transport: TestTransport) async throws -> APIClient {
    let instance = try Instance(url: "https://example.com"), credentials = MemoryCredentials()
    await credentials.write(Tokens(accessToken: "test-only", refreshToken: "test-refresh", expiresAt: Date().addingTimeInterval(3600)), for: instance.id)
    return APIClient(instance: instance, credentials: credentials, transport: transport)
}

final class ClientTests: XCTestCase {
    func testOnlineWritesUseAuthenticatedJSONAndCreationIdempotency() async throws {
        let transport = TestTransport(), client = try await authenticated(transport)
        let payload = try ItemDraft(title: "Test", html: "<p>Text</p>", attachmentURL: "", tagIDs: []).payload()
        try await client.saveItem(id: nil, payload: payload, idempotencyKey: "test-create")
        try await client.saveItem(id: "test-item", payload: payload, idempotencyKey: "test-update")
        try await client.deleteItem(id: "test-item")
        let requests = await transport.mutations
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "PUT", "DELETE"])
        XCTAssertEqual(requests.map { $0.url!.absoluteString }, ["https://example.com/api/v1/items/", "https://example.com/api/v1/items/test-item/", "https://example.com/api/v1/items/test-item/"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-only" })
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Idempotency-Key"), "test-create")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Idempotency-Key"))
    }
    func testOnlyFreshCreationReturnsAnIDForFollowUpWrites() async throws {
        let transport = TestTransport(), client = try await authenticated(transport)
        let draft = ItemDraft(title: "Test", html: "", attachmentURL: "", tagIDs: [], status: .unpublished)
        let payload = try draft.payload()
        let receipt = Data(#"{"id":"new-item_1"}"#.utf8)
        await transport.setMutationResponse(HTTPResult(data: receipt, status: 201))
        let created = try await client.saveItem(id: nil, payload: payload, idempotencyKey: "create")
        XCTAssertEqual(created, "new-item_1")
        let update = try await client.saveItem(id: "existing", payload: payload, idempotencyKey: "unused")
        XCTAssertNil(update)
        for response in [
            HTTPResult(data: receipt, status: 201, headers: ["idempotency-replayed": "true"]),
            HTTPResult(data: receipt, status: 200),
            HTTPResult(data: Data(), status: 204),
            HTTPResult(data: Data("{}".utf8), status: 201),
            HTTPResult(data: Data(#"{"id":""}"#.utf8), status: 201),
            HTTPResult(data: Data(#"{"id":"../other"}"#.utf8), status: 201)
        ] {
            await transport.setMutationResponse(response)
            let id = try await client.saveItem(id: nil, payload: payload, idempotencyKey: "create")
            XCTAssertNil(id)
        }
    }
    func testItemWritesCarryExplicitVisibilityForCreationAndUpdates() async throws {
        let transport = TestTransport(), client = try await authenticated(transport)
        let draft = ItemDraft(title: "Test", html: "", attachmentURL: "", tagIDs: [], status: .unpublished)
        try await client.saveItem(id: nil, payload: draft.payload(), idempotencyKey: "test-create-draft")
        let share = ItemDraft(title: "Link", html: "", attachmentURL: "https://example.com/", tagIDs: [], status: .published)
        try await client.saveItem(id: nil, payload: share.payload(), idempotencyKey: "test-share")
        for status in ItemStatus.allCases {
            let update = ItemDraft(title: "Test", html: "", attachmentURL: "", tagIDs: [], isUpdate: true, status: status)
            try await client.saveItem(id: "test-item", payload: update.payload(), idempotencyKey: "unused-for-update")
        }
        let requests = await transport.mutations
        let payloads = try requests.map { request in
            try JSONDecoder().decode([String: JSONValue].self, from: XCTUnwrap(request.httpBody))
        }
        XCTAssertEqual(payloads.compactMap { $0["status"]?.string }, ["unpublished", "published"] + ItemStatus.allCases.map(\.rawValue))
        let unspecified = try ItemDraft(title: "Other client", html: "", attachmentURL: "", tagIDs: []).payload()
        XCTAssertNil(try JSONDecoder().decode([String: JSONValue].self, from: unspecified)["status"])
    }
    func testDiscoveryRejectsCrossOriginAuthorizationMetadata() async throws {
        let transport = TestTransport(); await transport.setUnsafeDiscovery()
        let client = try await authenticated(transport)
        do { _ = try await client.discover(); XCTFail("Unsafe metadata accepted") } catch {}
    }
    func testPKCEAndCallbackBindingRejectReplayMixupAndDuplicateParameters() async throws {
        let client = try await authenticated(TestTransport())
        let attempt = try await client.beginAuthorization(), second = try await client.beginAuthorization()
        let values = Dictionary(uniqueKeysWithValues: URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(values["code_challenge"], Data(SHA256.hash(data: Data(attempt.verifier.utf8))).base64URL)
        XCTAssertEqual(values["redirect_uri"], OAuthAttempt.callback)
        XCTAssertNotEqual(attempt.state, second.state)
        let callback = "org.microfeed.apple:/oauth/callback?code=test&state=\(attempt.state)&iss=https%3A%2F%2Fexample.com%2Fapi%2Fauth"
        XCTAssertEqual(try attempt.code(from: URL(string: callback)!, issuer: "https://example.com/api/auth"), "test")
        for invalid in [callback + "&code=duplicate", callback.replacingOccurrences(of: attempt.state, with: "wrong"), callback.replacingOccurrences(of: "example.com", with: "evil.example"), callback.replacingOccurrences(of: "/oauth/callback", with: "/other")] {
            XCTAssertThrowsError(try attempt.code(from: URL(string: invalid)!, issuer: "https://example.com/api/auth"))
        }
    }
    func testInterruptedBootstrapResumesFromAtomicallySavedPage() async throws {
        let transport = try TestTransport(pages: [response(page("p1", items: [item("one")], more: true)), response(page("p2", items: [item("two")]))])
        await transport.configureFailure(2)
        let client = try await authenticated(transport), store = try MirrorStore(path: ":memory:"), engine = SyncEngine(store: store)
        do { try await engine.run(client: client, instance: "a"); XCTFail("Expected interruption") } catch {}
        let before = try await store.cursor(instance: "a")
        XCTAssertEqual(before, "p1")
        await transport.configureFailure(nil)
        try await engine.run(client: client, instance: "a")
        let cursors = await transport.cursors, all = try await store.items(instance: "a")
        XCTAssertEqual(cursors, [nil, "p1", "p1"]); XCTAssertEqual(Set(all.map(\.id)), ["one", "two"])
    }
    func testResetRetainsReadableOldMirrorUntilReplacementCompletes() async throws {
        let store = try MirrorStore(path: ":memory:")
        try await store.apply(page("old", items: [item("old")]), instance: "a")
        let transport = try TestTransport(pages: [resetResponse(), response(page("new1", items: [item("new")], more: true))])
        await transport.configureFailure(3)
        let client = try await authenticated(transport), engine = SyncEngine(store: store)
        do { try await engine.run(client: client, instance: "a"); XCTFail("Expected interruption") } catch {}
        let preserved = try await store.items(instance: "a"), cursor = try await store.cursor(instance: "a")
        XCTAssertEqual(preserved.map(\.id), ["old"]); XCTAssertEqual(cursor, "old")
        await transport.configureFailure(nil)
        await transport.append(resetResponse()); await transport.append(try response(page("done", items: [item("new")])) )
        try await engine.run(client: client, instance: "a")
        let replaced = try await store.items(instance: "a")
        XCTAssertEqual(replaced.map(\.id), ["new"])
    }
    func testInvalidSavedCursorRebuildsTheMirrorAndPreservesReviewHistory() async throws {
        let store = try MirrorStore(path: ":memory:")
        try await store.apply(page("invalid", items: [item("reviewed"), item("removed")]), instance: "a")
        _ = try await store.random(instance: "a", tags: [])
        _ = try await store.random(instance: "a", tags: [])
        let rejected = HTTPResult(data: Data(#"{"code":"invalid_sync_cursor","error":"Invalid sync cursor or query."}"#.utf8), status: 400)
        let transport = try TestTransport(pages: [rejected, response(page("rebuilt", items: [item("reviewed")]))])
        let client = try await authenticated(transport), engine = SyncEngine(store: store)

        try await engine.run(client: client, instance: "a")

        let cursors = await transport.cursors
        let items = try await store.items(instance: "a")
        let cursor = try await store.cursor(instance: "a")
        let history = try await store.history(instance: "a")
        XCTAssertEqual(cursors, ["invalid", nil])
        XCTAssertEqual(items.map(\.id), ["reviewed"])
        XCTAssertEqual(cursor, "rebuilt")
        XCTAssertEqual(history, ["reviewed"])
    }
    func testOtherSyncBadRequestDoesNotRebuildOrRequireReconnect() async throws {
        let store = try MirrorStore(path: ":memory:")
        try await store.apply(page("saved"), instance: "a")
        let transport = TestTransport(pages: [HTTPResult(data: Data(), status: 400)])
        let client = try await authenticated(transport), engine = SyncEngine(store: store)

        do {
            try await engine.run(client: client, instance: "a")
            XCTFail("Expected an HTTP 400")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 400)
            XCTAssertFalse(error.requiresReconnect)
        }
        let cursors = await transport.cursors
        let cursor = try await store.cursor(instance: "a")
        XCTAssertEqual(cursors, ["saved"])
        XCTAssertEqual(cursor, "saved")
    }
    func testRefreshBadRequestRequiresReconnectWhenTheCredentialIsRejected() async throws {
        let unauthorized = HTTPResult(data: Data(), status: 401)
        for code in ["invalid_grant", "invalid_token", "invalid_request"] {
            let refreshError = HTTPResult(data: Data(#"{"error":"\#(code)"}"#.utf8), status: 400)
            let transport = TestTransport(pages: [unauthorized], refreshError: refreshError)
            let client = try await authenticated(transport)

            do {
                _ = try await client.sync(cursor: "saved")
                XCTFail("Expected token renewal to fail")
            } catch let error as APIError {
                XCTAssertEqual(error.status, 400)
                XCTAssertEqual(error.code, code)
                XCTAssertEqual(error.requiresReconnect, code != "invalid_request")
            }
            let cursors = await transport.cursors, refreshes = await transport.refreshes
            XCTAssertEqual(cursors, ["saved"])
            XCTAssertEqual(refreshes, 1)
        }
    }
    func testConcurrentExpiredCredentialRequestsUseOneRotatingRefresh() async throws {
        let transport = try TestTransport(pages: (0..<6).map { _ in try response(page("end")) })
        let credentials = MemoryCredentials(), instance = try Instance(url: "https://example.com")
        await credentials.write(Tokens(accessToken: "expired-test", refreshToken: "old-test", expiresAt: .distantPast), for: instance.id)
        let client = APIClient(instance: instance, credentials: credentials, transport: transport)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { _ = try await client.sync(cursor: nil) } }
            try await group.waitForAll()
        }
        let refreshes = await transport.refreshes, saved = await credentials.read(for: instance.id)
        XCTAssertEqual(refreshes, 1); XCTAssertEqual(saved?.refreshToken, "test-rotated")
    }
    func testSeparateClientsSharingCredentialsRotateAnExpiredTokenOnlyOnce() async throws {
        let transport = TestTransport(), credentials = MemoryCredentials()
        let instance = try Instance(url: "https://example.com")
        await credentials.write(Tokens(accessToken: "expired-test", refreshToken: "old-test", expiresAt: .distantPast), for: instance.id)
        let app = APIClient(instance: instance, credentials: credentials, transport: transport)
        let share = APIClient(instance: instance, credentials: credentials, transport: transport)
        let payload = try ItemDraft(title: "Link", html: "", attachmentURL: "https://example.com/page", tagIDs: []).payload()
        async let appSave = app.saveItem(id: nil, payload: payload, idempotencyKey: "app")
        async let shareSave = share.saveItem(id: nil, payload: payload, idempotencyKey: "share")
        _ = try await (appSave, shareSave)
        let refreshes = await transport.refreshes, requests = await transport.mutations
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer test-access", "Bearer test-access"])
    }
    func testLiveLocalDiscoveryAndMissingCredentialProtection() async throws {
        guard ProcessInfo.processInfo.environment["MICROFEED_LOCAL_TEST"] == "1" else { throw XCTSkip("Set MICROFEED_LOCAL_TEST=1 with the local server running") }
        let instance = try Instance(url: "http://localhost:4323"), client = APIClient(instance: instance, credentials: MemoryCredentials())
        let (discovery, metadata) = try await client.discover()
        XCTAssertEqual(discovery.oauthResource, instance.origin.absoluteString); XCTAssertTrue(metadata.tokenEndpointAuthMethodsSupported.contains("none"))
        do { _ = try await client.sync(cursor: nil); XCTFail("Missing credentials accepted") }
        catch let error as APIError { XCTAssertEqual(error.status, 401) }
    }
}
