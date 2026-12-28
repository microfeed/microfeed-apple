import XCTest
@testable import MicrofeedCore

func item(_ id: String, version: Int64 = 1, tags: [String] = [], date: String = "2026-11-29T12:00:00Z") -> FeedItem {
    FeedItem(id: id, version: version, status: "published", title: "Item " + id, contentHTML: "<p>Hello <b>world</b></p>", contentText: "Hello world", dateCreated: date, dateModified: date, datePublished: date, webURL: "https://example.com/i/" + id, tagIDs: tags, metadata: [:])
}
func tag(_ id: String, name: String? = nil) -> FeedTag { FeedTag(id: id, version: 1, name: name ?? id, slug: id, description: "", dateCreated: nil, dateModified: nil) }
func page(_ cursor: String, items: [FeedItem] = [], tags: [FeedTag] = [], deletedItems: [String] = [], deletedTags: [String] = [], more: Bool = false) -> SyncPage {
    SyncPage(syncVersion: 1, items: items, tags: tags, deletedItems: deletedItems, deletedTags: deletedTags, cursor: cursor, hasMore: more)
}

final class MirrorTests: XCTestCase {
    func testSearchMatchesLiteralUnicodeSubstringsInTitlesAndPlainDescriptions() async throws {
        let db = try MirrorStore(path: ":memory:")
        var titleMatch = item("title", tags: ["reviews"])
        titleMatch.title = "The PodCast about C# and Café"
        var descriptionMatch = item("description", tags: ["notes"])
        descriptionMatch.contentText = "今天上海下雨。が and 50%_"
        descriptionMatch.contentHTML = "<p class='private-html'>Hello world</p>"
        try await db.apply(page("search", items: [titleMatch, descriptionMatch], tags: [tag("reviews"), tag("notes")]), instance: "one")
        try await db.apply(page("other", items: [titleMatch], tags: [tag("other")]), instance: "two")

        for (keyword, expected) in [
            (" CAST ", ["title"]), ("C#", ["title"]), ("CAFE\u{0301}", ["title"]), ("cafe", []),
            ("上", ["description"]), ("上海", ["description"]), ("か\u{3099}", ["description"]), ("か", []),
            ("%_", ["description"]), ("'", []), ("private-html", []), ("  ", [])
        ] {
            let matches = try await db.search(instance: "one", keyword: keyword)
            XCTAssertEqual(matches.map(\.id), expected, "Query: \(keyword)")
        }
        let keywordAndTag = try await db.search(instance: "one", keyword: "cast", tags: ["reviews"])
        let keywordAndWrongTag = try await db.search(instance: "one", keyword: "cast", tags: ["notes"])
        let tagOnly = try await db.search(instance: "one", keyword: "", tags: ["notes"])
        let firstInstanceTags = try await db.tags(instance: "one")
        let secondInstanceTags = try await db.tags(instance: "two")
        XCTAssertEqual(keywordAndTag.map(\.id), ["title"])
        XCTAssertTrue(keywordAndWrongTag.isEmpty)
        XCTAssertEqual(tagOnly.map(\.id), ["description"])
        XCTAssertEqual(firstInstanceTags.map(\.id), ["notes", "reviews"])
        XCTAssertEqual(secondInstanceTags.map(\.id), ["other"])
    }

    func testSearchPagesAndReflectsEditsDeletionsAndCacheReplacement() async throws {
        let db = try MirrorStore(path: ":memory:")
        try await db.apply(page("initial", items: [item("b"), item("a"), item("z", date: "2025-01-01T00:00:00Z")]), instance: "active")
        try await db.apply(page("elsewhere", items: [item("secret")]), instance: "other")
        let first = try await db.search(instance: "active", keyword: "world", limit: 2)
        let remaining = try await db.search(instance: "active", keyword: "world", offset: 2, limit: 2)
        XCTAssertEqual(first.map(\.id), ["a", "b"])
        XCTAssertEqual(remaining.map(\.id), ["z"])

        var updated = item("a", version: 2)
        updated.contentText = "Corrected text"
        try await db.apply(page("next", items: [updated], deletedItems: ["b"]), instance: "active")
        let oldMatches = try await db.search(instance: "active", keyword: "world")
        let newMatches = try await db.search(instance: "active", keyword: "rected")
        XCTAssertEqual(oldMatches.map(\.id), ["z"])
        XCTAssertEqual(newMatches.map(\.id), ["a"])

        try await db.apply(page("rebuilt", items: [item("rebuilt")]), instance: "staging")
        try await db.promote(staging: "staging", to: "active")
        let afterRebuild = try await db.search(instance: "active", keyword: "world")
        XCTAssertEqual(afterRebuild.map(\.id), ["rebuilt"])
    }

    func testRandomFiltersApplyToPicksHistoryRepeatsAndTagChanges() async throws {
        let db = try MirrorStore(path: ":memory:")
        try await db.apply(page("a1", items: [item("one", tags: ["x"]), item("shared", tags: ["x", "y"]), item("two", tags: ["y"]), item("untagged")]), instance: "a")
        try await db.apply(page("b1", items: [item("other", tags: ["x"])]), instance: "b")
        let first = try await db.random(instance: "a", tags: ["x"])
        let second = try await db.random(instance: "a", tags: ["x"])
        XCTAssertEqual(Set([first?.id, second?.id].compactMap { $0 }), ["one", "shared"])
        let repeatPick = try await db.random(instance: "a", tags: ["x"])
        XCTAssertNotEqual(repeatPick?.id, second?.id)
        XCTAssertTrue(["one", "shared"].contains(repeatPick?.id ?? ""))
        let union = try await db.random(instance: "a", tags: ["x", "y"])
        XCTAssertEqual(union?.id, "two")
        let history = try await db.history(instance: "a", tags: ["x"])
        XCTAssertEqual(history, [first!.id, second!.id, repeatPick!.id])
        let single = try await db.random(instance: "b", tags: ["x"])
        let singleRepeat = try await db.random(instance: "b", tags: ["x"])
        XCTAssertEqual(single?.id, "other"); XCTAssertEqual(singleRepeat?.id, "other")
        let missing = try await db.random(instance: "a", tags: ["missing"])
        XCTAssertNil(missing)
        let allTags = try await db.random(instance: "a")
        XCTAssertEqual(allTags?.id, "untagged")
        try await db.apply(page("a2", items: [item("one", version: 2, tags: ["y"]), item("shared", version: 2, tags: ["y"])]), instance: "a")
        let noMatches = try await db.random(instance: "a", tags: ["x"])
        let changedHistory = try await db.history(instance: "a", tags: ["x"])
        XCTAssertNil(noMatches); XCTAssertTrue(changedHistory.isEmpty)
    }
    func testRandomSettingsPersistIndependentlyForEachInstance() {
        let suite = "org.microfeed.core.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = RandomSettings(defaults: defaults)
        XCTAssertTrue(settings.tags(instance: "a").isEmpty)
        settings.setTags(["x", "y"], instance: "a")
        settings.setTags(["other"], instance: "b")
        let reopened = RandomSettings(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(reopened.tags(instance: "a"), ["x", "y"])
        XCTAssertEqual(reopened.tags(instance: "b"), ["other"])
        reopened.setTags([], instance: "a")
        XCTAssertTrue(settings.tags(instance: "a").isEmpty)
        reopened.remove(instance: "a")
        XCTAssertEqual(settings.tags(instance: "b"), ["other"])
    }
    func testAtomicPagesInstanceIsolationAndLocalQueries() async throws {
        let db = try MirrorStore(path: ":memory:")
        try await db.apply(page("a1", items: [item("old", tags: ["one"], date: "2025-01-01T00:00:00Z"), item("new", tags: ["two"])], tags: [tag("one"), tag("two")]), instance: "a")
        try await db.apply(page("b1", items: [item("secret")]), instance: "b")
        let all = try await db.items(instance: "a")
        let filtered = try await db.items(instance: "a", tags: ["one", "two"])
        let second = try await db.items(instance: "a", offset: 1, limit: 1)
        XCTAssertEqual(all.map(\.id), ["new", "old"])
        XCTAssertEqual(filtered.map(\.id), ["new", "old"])
        XCTAssertEqual(second.map(\.id), ["old"])
        let cursor = try await db.cursor(instance: "a")
        XCTAssertEqual(cursor, "a1")
        try await db.apply(page("a2", items: [item("new", version: 2, tags: ["one"])]), instance: "a")
        let two = try await db.items(instance: "a", tags: ["two"])
        XCTAssertTrue(two.isEmpty)
        try await db.apply(page("a3", deletedItems: ["new"], deletedTags: ["one"]), instance: "a")
        let one = try await db.items(instance: "a", tags: ["one"])
        let tags = try await db.tags(instance: "a")
        let other = try await db.items(instance: "b")
        XCTAssertTrue(one.isEmpty); XCTAssertEqual(tags.map(\.id), ["two"]); XCTAssertEqual(other.map(\.id), ["secret"])
    }
    func testRollbackKeepsOldCursorAndMembershipsWhenEncodingFails() async throws {
        let db = try MirrorStore(path: ":memory:")
        try await db.apply(page("before", items: [item("one", tags: ["kept"])], tags: [tag("kept")]), instance: "a")
        var invalid = item("bad"); invalid.metadata = ["bad": .number(.nan)]
        do { try await db.apply(page("after", items: [invalid], tags: [tag("rollback")]), instance: "a"); XCTFail("Expected atomic rollback") } catch {}
        let cursor = try await db.cursor(instance: "a"), tags = try await db.tags(instance: "a"), items = try await db.items(instance: "a", tags: ["kept"])
        XCTAssertEqual(cursor, "before"); XCTAssertEqual(tags.map(\.id), ["kept"]); XCTAssertEqual(items.map(\.id), ["one"])
    }
    func testStaleItemVersionCannotOverwriteNewerBodyOrTags() async throws {
        let db = try MirrorStore(path: ":memory:")
        try await db.apply(page("new", items: [item("a", version: 20, tags: ["new"])], tags: [tag("new"), tag("old")]), instance: "a")
        try await db.apply(page("later", items: [item("a", version: 1, tags: ["old"])]), instance: "a")
        let result = try await db.items(instance: "a", tags: ["new"])
        XCTAssertEqual(result.first?.version, 20)
    }
    func testReviewHistoryIsPersistentAndDoesNotRepeatBeforeAllItemsAreSeen() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let db = try MirrorStore(path: path)
        try await db.apply(page("one", items: [item("a"), item("b"), item("c")]), instance: "instance")
        var picked: [String] = []
        for _ in 0..<3 { if let item = try await db.random(instance: "instance") { picked.append(item.id) } }
        XCTAssertEqual(Set(picked).count, 3)
        let reopened = try MirrorStore(path: path)
        let history = try await reopened.history(instance: "instance")
        XCTAssertEqual(history, picked)
        let next = try await reopened.random(instance: "instance")
        XCTAssertNotEqual(next?.id, picked.last)
        try await reopened.apply(page("two", deletedItems: [picked[0]]), instance: "instance")
        let remaining = try await reopened.history(instance: "instance")
        XCTAssertFalse(remaining.contains(picked[0]))
    }
    func testEditingPreservesUnchangedRichAttachmentAndValidatesChangedURLs() throws {
        let media: [String: JSONValue] = ["url": .string("production/audio.mp3"), "category": .string("audio"), "durationSecond": .number(60)]
        let draft = ItemDraft(title: "Updated", html: "<p>Edited</p>", attachmentURL: "production/audio.mp3", tagIDs: ["one"], originalAttachment: media, isUpdate: true)
        let body = try JSONDecoder().decode([String: JSONValue].self, from: draft.payload())
        XCTAssertNil(body["attachments"])
        XCTAssertThrowsError(try ItemDraft(title: "bad", html: "", attachmentURL: "javascript:alert(1)", tagIDs: []).payload())
        let clear = try JSONDecoder().decode([String: JSONValue].self, from: ItemDraft(title: "Clear", html: "", attachmentURL: "", tagIDs: [], originalAttachment: media, isUpdate: true).payload())
        XCTAssertEqual(clear["attachments"], .array([]))
    }
}
