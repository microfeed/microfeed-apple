import Foundation
import Observation
import Network
import MicrofeedCore

@MainActor @Observable
final class AppModel {
    var instances: [Instance] = []
    var active: Instance? { instances.first { $0.id == activeID } }
    var activeID = ""
    var channelImages: [String: Data] = [:]
    private(set) var channelDetails: [String: ChannelDetails] = [:]
    var items: [FeedItem] = []
    var tags: [FeedTag] = []
    var selectedTags: Set<String> = []
    private(set) var randomTags: Set<String> = []
    var hasMoreItems = false
    var randomItem: FeedItem?
    var reviewIDs: [String] = []
    var reviewIndex = -1
    var stats: CacheStats?
    var isBusy = false
    var isOnline = true
    var phase = "Ready"
    var lastError: String?
    var notice: String?
    var needsReconnect = false
    var startupError: String?
    var cacheRevision = 0
    private let vault = KeychainCredentials()
    private let shareStorage = ShareStorage()
    private let signIn = WebSignIn()
    private let monitor = NWPathMonitor()
    private let store: MirrorStore?
    private let engine: SyncEngine?
    private let channelImageCache: ChannelImageCache?
    private let randomSettings: RandomSettings
    private var clients: [String: APIClient] = [:]
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var automaticReconnectAttempts: Set<String> = []
    private var booted = false
    private var loadGeneration = 0
    private var randomFilterGeneration = 0
    private var randomNavigation: UUID?
    init() {
        #if DEBUG
        randomSettings = DebugFixtures.enabled ? DebugFixtures.settings() : RandomSettings()
        #else
        randomSettings = RandomSettings()
        #endif
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("microfeed", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var resource = URLResourceValues(); resource.isExcludedFromBackup = true
            var protectedDirectory = directory; try protectedDirectory.setResourceValues(resource)
            var path = directory.appendingPathComponent("content.sqlite").path
            #if DEBUG
            if DebugFixtures.enabled { path = ":memory:" }
            #endif
            let mirror = try MirrorStore(path: path)
            store = mirror; engine = SyncEngine(store: mirror)
            channelImageCache = ChannelImageCache(directory: directory.appendingPathComponent("channel-images", isDirectory: true))
        } catch { store = nil; engine = nil; channelImageCache = nil; startupError = error.localizedDescription }
        if let data = UserDefaults.standard.data(forKey: "instances.v1"), let saved = try? JSONDecoder().decode([Instance].self, from: data) { instances = saved }
        activeID = UserDefaults.standard.string(forKey: "active.instance") ?? instances.first?.id ?? ""
        if active == nil { activeID = instances.first?.id ?? "" }
        restoreRandomSettings()
        monitor.pathUpdateHandler = { [weak self] path in Task { @MainActor in self?.isOnline = path.status == .satisfied } }
        #if DEBUG
        if !DebugFixtures.enabled { monitor.start(queue: DispatchQueue(label: "org.microfeed.network")) }
        #else
        monitor.start(queue: DispatchQueue(label: "org.microfeed.network"))
        #endif
    }
    deinit { monitor.cancel() }
    private func client(for instance: Instance) -> APIClient {
        if let client = clients[instance.id] { return client }
        let client = APIClient(instance: instance, credentials: vault); clients[instance.id] = client; return client
    }
    func channelName(for instance: Instance) -> String {
        channelDetails[instance.id]?.title ?? instance.name
    }
    private func loadCachedChannel(for instance: Instance) async {
        guard let channelImageCache else { return }
        let channel = await channelImageCache.channel(for: instance)
        channelImages[instance.id] = channel.image
        channelDetails[instance.id] = channel.details
    }
    private func persistInstances() {
        UserDefaults.standard.set(try? JSONEncoder().encode(instances), forKey: "instances.v1")
        UserDefaults.standard.set(activeID, forKey: "active.instance")
        shareStorage.writeDestinations(.init(instances: instances, activeID: activeID))
    }
    private func restoreRandomSettings() {
        randomTags = randomSettings.tags(instance: activeID)
        randomFilterGeneration += 1; loadGeneration += 1; randomNavigation = nil
        randomItem = nil; reviewIDs = []; reviewIndex = -1
    }
    func updateFeedTags(_ selection: Set<String>) {
        guard selection != selectedTags else { return }
        selectedTags = selection
        Task { await reload() }
    }
    func updateRandomTags(_ selection: Set<String>) {
        guard let active, selection != randomTags else { return }
        randomTags = selection
        randomSettings.setTags(selection, instance: active.id)
        randomFilterGeneration += 1; loadGeneration += 1; randomNavigation = nil
        let generation = randomFilterGeneration
        randomItem = nil; reviewIDs = []; reviewIndex = -1
        Task {
            guard activeID == active.id, randomFilterGeneration == generation else { return }
            await reload()
            guard activeID == active.id, randomFilterGeneration == generation else { return }
            await advanceRandom()
        }
    }
    func boot() async {
        guard !booted else { return }; booted = true
        #if DEBUG
        if DebugFixtures.enabled {
            do {
                let instance = try Instance(url: "https://ui-tests.invalid")
                instances = [instance]; activeID = instance.id; isOnline = !DebugFixtures.offline
                channelDetails[instance.id] = DebugFixtures.channel
                needsReconnect = ProcessInfo.processInfo.arguments.contains("--ui-needs-reconnect")
                restoreRandomSettings()
                try await store?.apply(DebugFixtures.page(), instance: instance.id)
                await reload()
            } catch { startupError = error.localizedDescription }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--verify-keychain") {
            do {
                try await vault.verifyStorage()
                verification = "Keychain check passed"
            } catch {
                verification = "Keychain check failed"
                record(error)
                return
            }
        }
        #endif
        shareStorage.writeDestinations(.init(instances: instances, activeID: activeID))
        #if DEBUG
        writeDiagnostics()
        #endif
        for instance in instances {
            await updateShareTags(for: instance)
            await loadCachedChannel(for: instance)
        }
        await reload()
        if active != nil { await sync() }
    }
    func connect(url: String) async throws {
        guard !isBusy else { throw ClientError.message("Wait for the current operation to finish.") }
        let instance = try Instance(address: url)
        guard AppFlavor.isDevelopment || instance.origin.scheme == "https" else { throw ClientError.message("This is a production build. Use an HTTPS instance, or open microfeed Dev for localhost testing.") }
        isBusy = true; lastError = nil; phase = "Discovering instance…"
        defer { isBusy = false; phase = "Ready" }
        let api = APIClient(instance: instance, credentials: vault)
        let attempt = try await api.beginAuthorization()
        phase = "Waiting for browser sign-in…"
        let callback = try await signIn.authenticate(attempt.url)
        phase = "Finishing sign-in…"
        try await api.finishAuthorization(attempt, callback: callback)
        clients[instance.id] = api
        if !instances.contains(where: { $0.id == instance.id }) { instances.append(instance) }
        if activeID != instance.id {
            activeID = instance.id; selectedTags = []; stats = nil
            restoreRandomSettings()
        }
        needsReconnect = false; persistInstances()
        await loadCachedChannel(for: instance)
        await reload()
        do { try await performSync(instance) }
        catch {
            record(error)
            if !needsReconnect { notice = "Connected. Your content will be available after a successful sync." }
        }
    }
    func reconnect() async {
        guard let active, needsReconnect, !isBusy, isOnline else { return }
        do { try await connect(url: active.origin.absoluteString) }
        catch WebSignInError.canceled { lastError = nil }
        catch { record(error) }
    }
    func select(_ instance: Instance) async {
        guard !isBusy else { return }
        if activeID != instance.id { stats = nil }
        activeID = instance.id; selectedTags = []; needsReconnect = false; lastError = nil; persistInstances()
        await loadCachedChannel(for: instance)
        restoreRandomSettings()
        items = []; tags = []; randomItem = nil; reviewIDs = []; reviewIndex = -1
        await reload(); await sync()
    }
    func reload() async {
        guard let instance = active, let store else { return }
        loadGeneration += 1; let generation = loadGeneration
        let filter = selectedTags, randomFilter = randomTags
        let currentID = randomItem?.id, currentIndex = reviewIndex
        do {
            let cached = try await store.items(instance: instance.id, tags: filter)
            let cachedTags = try await store.tags(instance: instance.id)
            let cachedStats = try await store.stats(instance: instance.id)
            let history = try await store.history(instance: instance.id, tags: randomFilter)
            let reviewedID = currentID.flatMap { history.contains($0) ? $0 : nil } ?? history.last
            let reviewedItem: FeedItem?
            if let reviewedID { reviewedItem = try await store.item(instance: instance.id, id: reviewedID) }
            else { reviewedItem = nil }
            guard activeID == instance.id, filter == selectedTags, randomFilter == randomTags, generation == loadGeneration else { return }
            items = cached; hasMoreItems = cached.count == 50; tags = cachedTags; stats = cachedStats; cacheRevision += 1
            // A cache refresh must not move a card after the user has swiped.
            if currentID == randomItem?.id, currentIndex == reviewIndex {
                reviewIDs = history
                if let current = reviewedItem, let index = history.lastIndex(of: current.id), randomFilter.isEmpty || !randomFilter.isDisjoint(with: current.tagIDs) {
                    randomItem = current
                    reviewIndex = history.indices.contains(reviewIndex) && history[reviewIndex] == current.id ? reviewIndex : index
                } else { randomItem = nil; reviewIndex = -1 }
            }
            #if DEBUG
            writeDiagnostics()
            #endif
        } catch { record(error) }
    }
    func loadMore() async {
        guard let active, let store, hasMoreItems else { return }
        let offset = items.count, filter = selectedTags
        do {
            let next = try await store.items(instance: active.id, tags: filter, offset: offset)
            guard activeID == active.id, selectedTags == filter, items.count == offset else { return }
            items += next; hasMoreItems = next.count == 50
        } catch { record(error) }
    }
    func lookup(_ id: String) async -> FeedItem? {
        guard let active, let store else { return nil }
        let item = try? await store.item(instance: active.id, id: id)
        return activeID == active.id ? item : nil
    }
    func search(instanceID: String, keyword: String, tags: Set<String>, offset: Int, limit: Int) async throws -> [FeedItem] {
        guard let store else { throw ClientError.message("Local storage is unavailable.") }
        return try await store.search(instance: instanceID, keyword: keyword, tags: tags, offset: offset, limit: limit)
    }
    func searchTags(instanceID: String) async throws -> [FeedTag] {
        guard let store else { throw ClientError.message("Local storage is unavailable.") }
        return try await store.tags(instance: instanceID)
    }
    func refresh() async {
        guard let instance = active else { return }
        await sync()
        guard !Task.isCancelled else { return }

        // A user-initiated refresh can open sign-in once until this instance syncs again.
        await Task {
            guard activeID == instance.id, needsReconnect, !isBusy, isOnline,
                  automaticReconnectAttempts.insert(instance.id).inserted else { return }
            await reconnect()
        }.value
    }
    private func sync() async {
        if let syncTask { await syncTask.value; return }
        guard let active, !isBusy else { return }
        isBusy = true; lastError = nil
        // The view awaiting sync may disappear while the instance is still syncing.
        let task = Task {
            defer { syncTask = nil; isBusy = false; phase = "Ready" }
            do { try await performSync(active) } catch { record(error) }
        }
        syncTask = task
        await task.value
    }
    func syncAfterSharing() async {
        guard booted, let active, let marker = shareStorage.latestSave(for: active.id),
              marker != UserDefaults.standard.string(forKey: "synced-share-" + active.id) else { return }
        await sync()
    }
    private func performSync(_ instance: Instance) async throws {
        guard let engine else { throw ClientError.message("Local storage is unavailable.") }
        let shareMarker = shareStorage.latestSave(for: instance.id)
        phase = "Syncing…"
        try await engine.run(client: client(for: instance), instance: instance.id) { [weak self] progress in
            await self?.report(progress)
        }
        await updateShareTags(for: instance)
        if let shareMarker { UserDefaults.standard.set(shareMarker, forKey: "synced-share-" + instance.id) }
        automaticReconnectAttempts.remove(instance.id)
        needsReconnect = false
        await reload()
        // A channel fetch failure leaves the synced items and cached channel available.
        if let channelImageCache {
            _ = try? await channelImageCache.refresh(client: client(for: instance))
            await loadCachedChannel(for: instance)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--verify-local"), !startedLocalVerification {
            try await verifyLocal(instance)
        }
        #endif
    }
    private func report(_ progress: SyncProgress) {
        phase = "\(progress.rebuilding ? "Rebuilding" : "Syncing") · \(progress.items) items · \(progress.tags) tags"
    }
    private func updateShareTags(for instance: Instance) async {
        if let tags = try? await store?.tags(instance: instance.id) {
            shareStorage.writeTags(tags, for: instance.id)
        }
    }
    func advanceRandom(backwards: Bool = false) async {
        guard let active, let store, randomNavigation == nil else { return }
        let request = UUID(); randomNavigation = request
        defer { if randomNavigation == request { randomNavigation = nil } }
        let filter = randomTags, generation = randomFilterGeneration
        do {
            var history = try await store.history(instance: active.id, tags: filter)
            guard activeID == active.id, generation == randomFilterGeneration else { return }
            let position = history.indices.contains(reviewIndex) && history[reviewIndex] == randomItem?.id
                ? reviewIndex : (randomItem.flatMap { history.lastIndex(of: $0.id) } ?? history.count - 1)
            let nextIndex: Int
            let nextItem: FeedItem?
            if backwards {
                guard position > 0 else { return }; nextIndex = position - 1
                nextItem = try await store.item(instance: active.id, id: history[nextIndex])
            } else if position + 1 < history.count {
                nextIndex = position + 1; nextItem = try await store.item(instance: active.id, id: history[nextIndex])
            } else {
                guard let item = try await store.random(instance: active.id, tags: filter) else { return }
                history = try await store.history(instance: active.id, tags: filter)
                nextIndex = history.count - 1; nextItem = item
            }
            guard activeID == active.id, generation == randomFilterGeneration,
                  let nextItem, filter.isEmpty || !filter.isDisjoint(with: nextItem.tagIDs) else { return }
            reviewIDs = history; reviewIndex = nextIndex; randomItem = nextItem
        } catch { record(error) }
    }
    func save(id: String?, draft: ItemDraft, key: String) async throws {
        guard let active, !isBusy else { throw ClientError.message("Wait for the current sync to finish.") }
        guard isOnline else { throw ClientError.message("You’re offline. Connect to save this item; no edit has been queued.") }
        let payload = try draft.payload()
        isBusy = true; phase = "Saving online…"; lastError = nil
        defer { isBusy = false; phase = "Ready" }
        try await client(for: active).saveItem(id: id, payload: payload, idempotencyKey: key)
        do { try await performSync(active) }
        catch { record(error); notice = "Saved online. Sync again to update the local copy; don’t submit it a second time." }
    }
    func delete(_ item: FeedItem) async {
        guard let active, !isBusy else { return }
        guard isOnline else { lastError = "You’re offline. Connect to delete this item."; return }
        isBusy = true; phase = "Deleting online…"; lastError = nil
        defer { isBusy = false; phase = "Ready" }
        do {
            try await client(for: active).deleteItem(id: item.id)
            do { try await performSync(active) }
            catch { record(error); notice = "Deleted online. Sync again to update the local copy." }
        } catch { record(error) }
    }
    func removeInstance() async {
        guard let active, !isBusy, let store else { return }
        isBusy = true; defer { isBusy = false }
        do {
            do { try await client(for: active).disconnect() }
            catch {
                let unlock = try await vault.lock(for: active.id)
                defer { unlock?() }
                try await vault.remove(for: active.id)
                notice = "Removed locally. If revocation failed, revoke this connection in the instance’s Account → App access."
            }
            try await store.remove(instance: active.id)
            try? await channelImageCache?.remove(active)
            channelImages.removeValue(forKey: active.id)
            channelDetails.removeValue(forKey: active.id)
            randomSettings.remove(instance: active.id)
            automaticReconnectAttempts.remove(active.id)
            clients.removeValue(forKey: active.id); instances.removeAll { $0.id == active.id }; activeID = instances.first?.id ?? ""
            restoreRandomSettings()
            items = []; tags = []; stats = nil; randomItem = nil; reviewIDs = []; selectedTags = []
            needsReconnect = false; lastError = nil
            persistInstances()
            shareStorage.removeTags(for: active.id)
            await reload()
        } catch { record(error) }
    }
    private func record(_ error: Error) {
        if let api = error as? APIError, api.requiresReconnect { needsReconnect = true }
        let urlCode = (error as? URLError)?.code
        if error is CancellationError || urlCode == .cancelled {
            guard !Task.isCancelled else { return }
            lastError = "The request was interrupted. Try again. Your offline content is still available."
        } else if let urlCode, [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut].contains(urlCode) {
            lastError = "Couldn’t reach the instance. Your cached content is available offline. Try Sync when you’re connected."
        } else { lastError = error.localizedDescription }
        #if DEBUG
        writeDiagnostics()
        #endif
    }
    #if DEBUG
    private var startedLocalVerification = false
    private var verification = "Not run"
    private func writeDiagnostics() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--verify-local") || arguments.contains("--verify-keychain") else { return }
        // Only include flags and fixed verification messages. Errors can contain private URLs or content.
        let report: [String: Any] = [
            "connected": active != nil,
            "hasCursor": stats?.cursor != nil,
            "hasError": lastError != nil,
            "verification": verification
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]),
              let directory = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return }
        try? data.write(to: directory.appendingPathComponent("microfeed-verification.json"), options: .atomic)
    }
    private func verifyLocal(_ instance: Instance) async throws {
        guard instance.origin.absoluteString == "http://localhost:4323", let store else { return }
        // Run once per launch, even if a write succeeds but its response is lost.
        startedLocalVerification = true
        verification = "Running local read/write verification"
        writeDiagnostics()
        defer { writeDiagnostics() }
        let api = client(for: instance)
        let marker = "microfeed iOS verification " + UUID().uuidString
        let selection = tags.prefix(1).map(\.id)
        var step = "create"
        do {
            let draft = ItemDraft(title: marker, html: "<p>Local <strong>Swift client</strong> verification.</p>",
                                  attachmentURL: "https://example.com/microfeed-test", tagIDs: selection, status: .unpublished)
            guard let id = try await api.saveItem(id: nil, payload: draft.payload(), idempotencyKey: UUID().uuidString),
                  try await store.item(instance: instance.id, id: id) == nil else {
                throw ClientError.message("Local verification could not confirm a new item ID.")
            }
            try await performSync(instance)
            guard let created = try await store.item(instance: instance.id, id: id),
                  created.title == marker, created.status == ItemStatus.unpublished.rawValue,
                  created.tagIDs == selection, created.attachmentURL == draft.attachmentURL else {
                throw ClientError.message("Local verification could not confirm its new draft.")
            }
            step = "edit"
            let updated = ItemDraft(title: marker + " edited", html: "<p>Updated description.</p>",
                                    attachmentURL: "", tagIDs: [], originalAttachment: created.attachment,
                                    isUpdate: true, status: .unpublished)
            try await api.saveItem(id: id, payload: updated.payload(), idempotencyKey: UUID().uuidString)
            try await performSync(instance)
            guard let edited = try await store.item(instance: instance.id, id: id),
                  edited.title == updated.title, edited.status == ItemStatus.unpublished.rawValue,
                  edited.tagIDs.isEmpty, edited.attachmentURL.isEmpty else {
                throw ClientError.message("Local edit, attachment or tag verification failed.")
            }
            step = "delete"
            try await api.deleteItem(id: id)
            try await performSync(instance)
            guard try await store.item(instance: instance.id, id: id) == nil else {
                throw ClientError.message("Local deletion did not sync.")
            }
            step = "token refresh"
            try await api.refreshCredentials()
            try await performSync(instance)
            _ = try await store.items(instance: instance.id, tags: Set(selection))
            _ = try await store.history(instance: instance.id)
            verification = "Local draft, sync and token refresh checks passed"
        } catch {
            // Leave an unconfirmed draft for manual inspection instead of guessing which item to delete.
            verification = "Failed during \(step)"
            throw error
        }
    }
    #endif
}
