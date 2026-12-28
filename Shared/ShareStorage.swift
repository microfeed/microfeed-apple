import Foundation
import MicrofeedCore

struct ShareStorage {
    struct Destinations: Codable {
        let instances: [Instance]
        let activeID: String
    }

    static var directory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MicrofeedAppGroup") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    func readDestinations() -> Destinations? {
        read(Destinations.self, from: "share-destinations.json")
    }

    func writeDestinations(_ destinations: Destinations) {
        write(destinations, to: "share-destinations.json")
    }

    func tags(for instanceID: String) -> [FeedTag] {
        read([FeedTag].self, from: "share-tags-" + instanceID) ?? []
    }

    func writeTags(_ tags: [FeedTag], for instanceID: String) {
        write(tags, to: "share-tags-" + instanceID)
    }

    func selectedTags(for instanceID: String) -> Set<String> {
        Set(read([String].self, from: "share-tag-selection-" + instanceID) ?? [])
    }

    func writeSelectedTags(_ ids: Set<String>, for instanceID: String) {
        write(ids.sorted(), to: "share-tag-selection-" + instanceID)
    }

    func removeTags(for instanceID: String) {
        guard let directory = Self.directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("share-tags-" + instanceID))
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("share-tag-selection-" + instanceID))
    }

    func latestSave(for instanceID: String) -> String? {
        guard let file = marker(for: instanceID) else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    func markSaved(for instanceID: String) {
        guard let file = marker(for: instanceID) else { return }
        try? Data(UUID().uuidString.utf8).write(to: file, options: .atomic)
    }

    private func marker(for instanceID: String) -> URL? {
        Self.directory?.appendingPathComponent("share-save-" + instanceID)
    }

    private func read<Value: Decodable>(_ type: Value.Type, from name: String) -> Value? {
        guard let file = Self.directory?.appendingPathComponent(name),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, to name: String) {
        guard let file = Self.directory?.appendingPathComponent(name),
              let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
