import Foundation

public struct SyncProgress: Sendable {
    public let pages: Int
    public let items: Int
    public let tags: Int
    public let rebuilding: Bool
}

public actor SyncEngine {
    private let store: MirrorStore
    private var running = false
    public init(store: MirrorStore) { self.store = store }
    public func run(client: APIClient, instance: String, progress: @Sendable (SyncProgress) async -> Void = { _ in }) async throws {
        guard !running else { throw ClientError.message("A content operation is already running.") }
        running = true; defer { running = false }
        let cursor = try await store.cursor(instance: instance)
        do { try await download(client: client, target: instance, cursor: cursor, rebuilding: false, progress: progress) }
        catch let error as APIError where error.code == "sync_reset_required"
            || (cursor != nil && error.status == 400 && error.code == "invalid_sync_cursor") {
            let staging = instance + ":rebuild:" + UUID().uuidString
            do {
                try await download(client: client, target: staging, cursor: nil, rebuilding: true, progress: progress)
                try await store.promote(staging: staging, to: instance)
            } catch {
                try? await store.remove(instance: staging)
                throw error
            }
        }
    }
    private func download(client: APIClient, target: String, cursor initial: String?, rebuilding: Bool, progress: @Sendable (SyncProgress) async -> Void) async throws {
        var cursor = initial
        var pages = 0, items = 0, tags = 0
        while true {
            try Task.checkCancellation()
            let page = try await client.sync(cursor: cursor)
            if page.hasMore && page.cursor == cursor { throw ClientError.message("Sync did not advance. Retry when the instance is ready.") }
            try await store.apply(page, instance: target)
            pages += 1; items += page.items.count; tags += page.tags.count
            await progress(SyncProgress(pages: pages, items: items, tags: tags, rebuilding: rebuilding))
            if !page.hasMore { return }
            cursor = page.cursor
        }
    }
}
