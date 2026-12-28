#if DEBUG
import Foundation
import MicrofeedCore

enum DebugFixtures {
    static let channel = ChannelDetails(
        title: "Field Notes from the Coast and the Inland Valleys",
        description: "A collection of field observations, reading notes, and small discoveries."
    )
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--ui-fixtures") }
    static var offline: Bool { ProcessInfo.processInfo.arguments.contains("--ui-offline") }
    static func settings() -> RandomSettings {
        let name = (Bundle.main.bundleIdentifier ?? "org.microfeed") + ".ui-fixtures"
        let defaults = UserDefaults(suiteName: name)!
        if !ProcessInfo.processInfo.arguments.contains("--ui-keep-preferences") { defaults.removePersistentDomain(forName: name) }
        return RandomSettings(defaults: defaults)
    }
    static func page() throws -> SyncPage {
        let tags: [[String: Any]] = [
            ["id": "nature", "version": 1, "name": "Nature", "slug": "nature", "description": ""],
            ["id": "ideas", "version": 2, "name": "Ideas", "slug": "ideas", "description": ""]
        ]
        let items: [[String: Any]] = [
            ("one", "Field notes", ["nature"], "2026-11-29T12:00:00Z"),
            ("two", "Small discoveries", ["ideas"], "2026-11-28T12:00:00Z"),
            ("three", "A place to return to", ["nature", "ideas"], "2026-11-27T12:00:00Z")
        ].map { id, title, tagIDs, date in
            var html = "<p>A <strong>formatted</strong> description, available entirely from the local mirror.</p><p>Keep something worth coming back to.</p>"
            var metadata: [String: Any] = [:]
            if ProcessInfo.processInfo.arguments.contains("--ui-links"), let url = ProcessInfo.processInfo.environment["MICROFEED_UI_ARTICLE_URL"] {
                html += "<p><a href=\"\(url.htmlEscaped)\" target=\"_blank\">Read linked article</a></p>"
                metadata = ["mediaFile": ["category": "external_url", "url": url]]
            }
            return ["id": id, "version": 3, "status": "published", "title": title,
             "content_html": html,
             "content_text": "A formatted description, available entirely from the local mirror. Keep something worth coming back to.",
             "date_created": date, "date_modified": date, "date_published": date,
             "web_url": "https://ui-tests.invalid/i/" + id, "tag_ids": tagIDs, "metadata": metadata]
        }
        let data = try JSONSerialization.data(withJSONObject: ["sync_version": 1, "items": items, "tags": tags, "deleted_items": [], "deleted_tags": [], "cursor": "fixture-cursor", "has_more": false])
        return try JSONDecoder().decode(SyncPage.self, from: data)
    }
}
#endif
