import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Persistent channel details and one small image per instance.
public actor ChannelImageCache {
    private struct Entry: Codable {
        var details: ChannelDetails?
        var url: URL?
        var etag: String?
        var lastModified: String?
        var image: Data?
    }
    private let directory: URL
    private let transport: any HTTPTransport

    public init(directory: URL, transport: any HTTPTransport = NetworkTransport()) {
        self.directory = directory; self.transport = transport
    }
    private func file(_ instance: Instance) -> URL { directory.appendingPathComponent(instance.id + ".json") }
    private func entry(_ instance: Instance) -> Entry? {
        guard let data = try? Data(contentsOf: file(instance)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }
    public func channel(for instance: Instance) -> (details: ChannelDetails?, image: Data?) {
        let cached = entry(instance)
        return (cached?.details, cached?.image)
    }
    public func image(for instance: Instance) -> Data? { channel(for: instance).image }
    public func remove(_ instance: Instance) throws {
        let url = file(instance)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    public func refresh(client: APIClient) async throws -> Data? {
        let instance = client.instance
        let channel = try await client.channelMetadata()
        var updated = entry(instance) ?? Entry()
        updated.details = channel.details
        do {
            if let url = try client.channelImageURL(from: channel.icon) {
                updated = try await refreshImage(at: url, previous: updated)
            } else {
                updated = Entry(details: channel.details)
            }
        } catch {
            // Channel text is usable even when the image request fails.
            try write(updated, for: instance)
            throw error
        }
        try write(updated, for: instance)
        return updated.image
    }
    private func refreshImage(at url: URL, previous: Entry) async throws -> Entry {
        let matching = previous.url == url ? previous : nil
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(matching?.etag, forHTTPHeaderField: "If-None-Match")
        request.setValue(matching?.lastModified, forHTTPHeaderField: "If-Modified-Since")
        // Images may live on another host. Never send OAuth credentials or cookies.
        let result = try await transport.send(request)
        if result.status == 304, let matching, matching.image != nil { return matching }
        guard (200..<300).contains(result.status), result.data.count <= 8 * 1024 * 1024,
              let image = Self.thumbnail(result.data) else {
            throw ClientError.message("Could not refresh the channel image.")
        }
        return Entry(details: previous.details, url: url, etag: result.header("ETag"), lastModified: result.header("Last-Modified"), image: image)
    }
    private func write(_ entry: Entry, for instance: Instance) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: file(instance), options: .atomic)
    }
    private static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
