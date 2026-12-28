import Foundation
import CSQLite

public struct CacheStats: Sendable {
    public var items: Int
    public var tags: Int
    public var cursor: String?
    public var lastSync: String?
}

public actor MirrorStore {
    private var db: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    public init(path: String) throws {
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            if let db { sqlite3_close(db) }; db = nil
            throw ClientError.message("Could not open the local content database.")
        }
        sqlite3_busy_timeout(db, 5000)
        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS schema_version(version INTEGER NOT NULL);
        INSERT INTO schema_version SELECT 1 WHERE NOT EXISTS (SELECT 1 FROM schema_version);
        CREATE TABLE IF NOT EXISTS items(instance TEXT NOT NULL,id TEXT NOT NULL,version INTEGER NOT NULL,sort_date TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(instance,id));
        CREATE INDEX IF NOT EXISTS latest_items ON items(instance,sort_date DESC,id);
        CREATE TABLE IF NOT EXISTS tags(instance TEXT NOT NULL,id TEXT NOT NULL,version INTEGER NOT NULL,name TEXT NOT NULL,body TEXT NOT NULL,PRIMARY KEY(instance,id));
        CREATE INDEX IF NOT EXISTS tag_names ON tags(instance,name COLLATE NOCASE);
        CREATE TABLE IF NOT EXISTS item_tags(instance TEXT NOT NULL,item_id TEXT NOT NULL,tag_id TEXT NOT NULL,PRIMARY KEY(instance,item_id,tag_id));
        CREATE INDEX IF NOT EXISTS tag_items ON item_tags(instance,tag_id,item_id);
        CREATE TABLE IF NOT EXISTS sync_state(instance TEXT PRIMARY KEY,cursor TEXT NOT NULL,last_sync TEXT);
        CREATE TABLE IF NOT EXISTS review_history(instance TEXT NOT NULL,position INTEGER NOT NULL,item_id TEXT NOT NULL,PRIMARY KEY(instance,position));
        CREATE INDEX IF NOT EXISTS reviewed_items ON review_history(instance,item_id);
        """
        if sqlite3_exec(db, schema, nil, nil, nil) != SQLITE_OK { throw ClientError.message("Could not initialize local storage.") }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT version FROM schema_version", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_int(statement, 0) == 1 else { throw ClientError.message("This content cache requires a newer version of microfeed.") }
        let registered = sqlite3_create_function_v2(db, "fold_search_text", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, values in
            guard let value = values?[0], let bytes = sqlite3_value_text(value) else {
                sqlite3_result_null(context)
                return
            }
            let input = String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_value_bytes(value))), as: UTF8.self)
            let folded = MirrorStore.foldSearchText(input)
            sqlite3_result_text(context, folded, Int32(folded.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }, nil, nil, nil)
        guard registered == SQLITE_OK else { throw ClientError.message("Could not initialize local search.") }
    }
    deinit { sqlite3_close(db) }
    private enum Value { case text(String), int(Int64), null }
    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let text): result = sqlite3_bind_text(statement, position, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .int(let number): result = sqlite3_bind_int64(statement, position, number)
            case .null: result = sqlite3_bind_null(statement, position)
            }
            if result != SQLITE_OK { sqlite3_finalize(statement); throw failure() }
        }
        return statement
    }
    private func failure() -> ClientError { .message("Local SQLite operation failed: \(String(cString: sqlite3_errmsg(db)))") }
    private func run(_ sql: String, _ values: [Value] = []) throws {
        let statement = try prepare(sql, values); defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
    }
    private func rows<T>(_ sql: String, _ values: [Value] = [], read: (OpaquePointer) throws -> T) throws -> [T] {
        let statement = try prepare(sql, values); defer { sqlite3_finalize(statement) }
        var result: [T] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw failure() }
            result.append(try read(statement))
        }
    }
    private func text(_ row: OpaquePointer, _ column: Int32) -> String { sqlite3_column_text(row, column).map { String(cString: $0) } ?? "" }
    private func body<T: Decodable>(_ row: OpaquePointer, as: T.Type) throws -> T { try decoder.decode(T.self, from: Data(text(row, 0).utf8)) }
    private func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
    private func transaction<T>(_ work: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do { let result = try work(); try run("COMMIT"); return result }
        catch { try? run("ROLLBACK"); throw error }
    }
    public func cursor(instance: String) throws -> String? { try rows("SELECT cursor FROM sync_state WHERE instance=?", [.text(instance)]) { text($0, 0) }.first }
    public func apply(_ page: SyncPage, instance: String) throws {
        guard page.syncVersion == 1, !page.cursor.isEmpty else { throw ClientError.message("Invalid sync page; local content was preserved.") }
        try transaction {
            for tag in page.tags {
                try run("INSERT INTO tags VALUES (?,?,?,?,?) ON CONFLICT(instance,id) DO UPDATE SET version=excluded.version,name=excluded.name,body=excluded.body WHERE excluded.version>=tags.version", [.text(instance), .text(tag.id), .int(tag.version), .text(tag.name), .text(try json(tag))])
            }
            for item in page.items {
                let existing = try rows("SELECT version FROM items WHERE instance=? AND id=?", [.text(instance), .text(item.id)]) { sqlite3_column_int64($0, 0) }.first
                if let existing, existing > item.version { continue }
                try run("INSERT INTO items VALUES (?,?,?,?,?) ON CONFLICT(instance,id) DO UPDATE SET version=excluded.version,sort_date=excluded.sort_date,body=excluded.body", [.text(instance), .text(item.id), .int(item.version), .text(item.datePublished ?? item.dateCreated ?? ""), .text(try json(item))])
                try run("DELETE FROM item_tags WHERE instance=? AND item_id=?", [.text(instance), .text(item.id)])
                for tag in Set(item.tagIDs) { try run("INSERT INTO item_tags VALUES (?,?,?)", [.text(instance), .text(item.id), .text(tag)]) }
            }
            for id in page.deletedItems { try removeItem(instance: instance, id: id) }
            for id in page.deletedTags {
                try run("DELETE FROM tags WHERE instance=? AND id=?", [.text(instance), .text(id)])
                try run("DELETE FROM item_tags WHERE instance=? AND tag_id=?", [.text(instance), .text(id)])
            }
            try run("INSERT INTO sync_state VALUES (?,?,?) ON CONFLICT(instance) DO UPDATE SET cursor=excluded.cursor,last_sync=COALESCE(excluded.last_sync,sync_state.last_sync)", [.text(instance), .text(page.cursor), page.hasMore ? .null : .text(ISO8601DateFormatter().string(from: Date()))])
        }
    }
    private func removeItem(instance: String, id: String) throws {
        try run("DELETE FROM items WHERE instance=? AND id=?", [.text(instance), .text(id)])
        try run("DELETE FROM item_tags WHERE instance=? AND item_id=?", [.text(instance), .text(id)])
    }
    public func items(instance: String, tags: Set<String> = [], offset: Int = 0, limit: Int = 50) throws -> [FeedItem] {
        let filter = tagFilter(tags)
        return try rows("SELECT body FROM items i WHERE instance=?\(filter.sql) ORDER BY sort_date DESC,id DESC LIMIT ? OFFSET ?", [.text(instance)] + filter.values + [.int(Int64(max(1, limit))), .int(Int64(max(0, offset)))]) { try body($0, as: FeedItem.self) }
    }
    public func search(instance: String, keyword: String, tags: Set<String> = [], offset: Int = 0, limit: Int = 50) throws -> [FeedItem] {
        try Task.checkCancellation()
        let needle = Self.foldSearchText(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
        if needle.isEmpty {
            return tags.isEmpty ? [] : try items(instance: instance, tags: tags, offset: offset, limit: limit)
        }

        let filter = tagFilter(tags)
        let sql = """
        SELECT body FROM items i WHERE instance=?\(filter.sql)
        AND (instr(fold_search_text(json_extract(body, '$.title')), ?) > 0
          OR instr(fold_search_text(json_extract(body, '$.content_text')), ?) > 0)
        ORDER BY sort_date DESC,id LIMIT ? OFFSET ?
        """
        let values: [Value] = [.text(instance)] + filter.values + [
            .text(needle), .text(needle), .int(Int64(max(1, limit))), .int(Int64(max(0, offset)))
        ]
        // A canceled search should stop scanning so other cache reads and sync can proceed.
        sqlite3_progress_handler(db, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        do {
            return try rows(sql, values) { try body($0, as: FeedItem.self) }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
    private static func foldSearchText(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
    private func tagFilter(_ tags: Set<String>) -> (sql: String, values: [Value]) {
        let ids = tags.sorted()
        let sql = ids.isEmpty ? "" : " AND EXISTS (SELECT 1 FROM item_tags t WHERE t.instance=i.instance AND t.item_id=i.id AND t.tag_id IN (\(ids.map { _ in "?" }.joined(separator: ","))))"
        return (sql, ids.map(Value.text))
    }
    public func item(instance: String, id: String) throws -> FeedItem? {
        try rows("SELECT body FROM items WHERE instance=? AND id=?", [.text(instance), .text(id)]) { try body($0, as: FeedItem.self) }.first
    }
    public func tags(instance: String) throws -> [FeedTag] {
        try rows("SELECT body FROM tags WHERE instance=? ORDER BY name COLLATE NOCASE,id", [.text(instance)]) { try body($0, as: FeedTag.self) }
    }
    public func stats(instance: String) throws -> CacheStats {
        let items = try rows("SELECT count(*) FROM items WHERE instance=?", [.text(instance)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        let tags = try rows("SELECT count(*) FROM tags WHERE instance=?", [.text(instance)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
        let state = try rows("SELECT cursor,last_sync FROM sync_state WHERE instance=?", [.text(instance)]) { (text($0, 0), text($0, 1)) }.first
        return CacheStats(items: items, tags: tags, cursor: state?.0, lastSync: state?.1.isEmpty == false ? state?.1 : nil)
    }
    public func remove(instance: String, includingHistory: Bool = true) throws {
        try transaction { try clear(instance: instance, includingHistory: includingHistory) }
    }
    private func clear(instance: String, includingHistory: Bool) throws {
        for table in ["items", "tags", "item_tags", "sync_state"] + (includingHistory ? ["review_history"] : []) { try run("DELETE FROM \(table) WHERE instance=?", [.text(instance)]) }
    }
    public func promote(staging: String, to instance: String) throws {
        try transaction {
            try clear(instance: instance, includingHistory: false)
            for table in ["items", "tags", "item_tags", "sync_state"] { try run("UPDATE \(table) SET instance=? WHERE instance=?", [.text(instance), .text(staging)]) }
        }
    }
    public func history(instance: String, tags: Set<String> = []) throws -> [String] {
        let filter = tagFilter(tags)
        return try rows("SELECT h.item_id FROM review_history h JOIN items i ON i.instance=h.instance AND i.id=h.item_id WHERE h.instance=?\(filter.sql) ORDER BY position", [.text(instance)] + filter.values) { text($0, 0) }
    }
    public func random(instance: String, tags: Set<String> = []) throws -> FeedItem? {
        let filter = tagFilter(tags)
        let values: [Value] = [.text(instance)] + filter.values
        let select = "SELECT body FROM items i WHERE i.instance=?\(filter.sql)"
        let unseen: [FeedItem] = try rows(select + " AND NOT EXISTS (SELECT 1 FROM review_history h WHERE h.instance=i.instance AND h.item_id=i.id) ORDER BY random() LIMIT 1", values) { try body($0, as: FeedItem.self) }
        let item: FeedItem?
        if let first = unseen.first { item = first }
        else {
            // Start another pass, avoiding an immediate repeat where possible.
            let last = try rows("SELECT h.item_id FROM review_history h JOIN items i ON i.instance=h.instance AND i.id=h.item_id WHERE h.instance=?\(filter.sql) ORDER BY position DESC LIMIT 1", values) { text($0, 0) }.first ?? ""
            let candidates: [FeedItem] = try rows(select + " AND id!=? ORDER BY random() LIMIT 1", values + [.text(last)]) { try body($0, as: FeedItem.self) }
            item = try candidates.first ?? self.items(instance: instance, tags: tags, limit: 1).first
        }
        if let item {
            try run("INSERT INTO review_history SELECT ?,COALESCE(max(position),-1)+1,? FROM review_history WHERE instance=?", [.text(instance), .text(item.id), .text(instance)])
        }
        return item
    }
}
