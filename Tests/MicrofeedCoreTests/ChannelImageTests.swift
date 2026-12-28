import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import MicrofeedCore

private actor ImageTransport: HTTPTransport {
    var results: [HTTPResult] = []
    var requests: [URLRequest] = []
    func append(_ result: HTTPResult) { results.append(result) }
    func send(_ request: URLRequest) throws -> HTTPResult {
        requests.append(request)
        guard !results.isEmpty else { throw URLError(.notConnectedToInternet) }
        return results.removeFirst()
    }
}

final class ChannelImageTests: XCTestCase {
    private func image() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 512, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 256))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
    func testChannelMetadataUsesSmallAuthenticatedFeedAndValidatesImageURL() async throws {
        let transport = TestTransport(), client = try await authenticated(transport)
        await transport.setChannelIcon("/assets/channel.png")
        let relative = try await client.channelImageURL()
        XCTAssertEqual(relative?.absoluteString, "https://example.com/assets/channel.png")
        await transport.setChannelIcon("https://cdn.example/channel.png")
        let external = try await client.channelImageURL()
        XCTAssertEqual(external?.host, "cdn.example")
        for value in ["http://cdn.example/channel.png", "file:///tmp/image.png", "https://user:password@cdn.example/image.png", "data:image/png;base64,AAAA"] {
            await transport.setChannelIcon(value)
            do { _ = try await client.channelImageURL(); XCTFail("Unsafe image URL accepted") } catch {}
        }
        await transport.setChannelIcon(nil)
        let missing = try await client.channelImageURL()
        XCTAssertNil(missing)
        let requests = await transport.feedRequests
        XCTAssertTrue(requests.allSatisfy { $0.url?.absoluteString == "https://example.com/api/v1/feed/?limit=1" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-only" })
    }
    func testCachePersistsThumbnailRevalidatesAndPreservesItWhenOfflineOrInvalid() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = TestTransport(), client = try await authenticated(metadata), images = ImageTransport()
        let instance = try Instance(url: "https://example.com"), other = try Instance(url: "https://other.example")
        let cache = ChannelImageCache(directory: directory, transport: images)
        await metadata.setChannelIcon("https://cdn.example/channel.png")
        await images.append(HTTPResult(data: try image(), status: 200, headers: ["etag": "\"image-v1\"", "Last-Modified": "Mon, 30 Nov 2026 12:00:00 GMT"]))
        let downloaded = try await cache.refresh(client: client)
        let first = try XCTUnwrap(downloaded)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(first as CFData, nil))
        let thumbnail = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(thumbnail.width, 128); XCTAssertEqual(thumbnail.height, 64)
        let reopened = ChannelImageCache(directory: directory, transport: images)
        let persisted = await reopened.image(for: instance), isolated = await reopened.image(for: other)
        XCTAssertEqual(persisted, first); XCTAssertNil(isolated)
        await images.append(HTTPResult(data: Data(), status: 304))
        let unchanged = try await reopened.refresh(client: client)
        XCTAssertEqual(unchanged, first)
        let requests = await images.requests
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"image-v1\"")
        XCTAssertNotNil(requests.last?.value(forHTTPHeaderField: "If-Modified-Since"))
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })
        do { _ = try await reopened.refresh(client: client); XCTFail("Expected offline failure") } catch {}
        await images.append(HTTPResult(data: Data("not an image".utf8), status: 200))
        do { _ = try await reopened.refresh(client: client); XCTFail("Invalid image accepted") } catch {}
        let preserved = await reopened.image(for: instance)
        XCTAssertEqual(preserved, first)
        await metadata.setChannelIcon("https://cdn.example/new-channel.png")
        await images.append(HTTPResult(data: try image(), status: 200))
        _ = try await reopened.refresh(client: client)
        let changedRequest = await images.requests.last
        XCTAssertNil(changedRequest?.value(forHTTPHeaderField: "If-None-Match"))
        await metadata.setChannelIcon(nil)
        let removed = try await reopened.refresh(client: client)
        XCTAssertNil(removed)
        let noImage = await cache.image(for: instance)
        XCTAssertNil(noImage)
    }
    func testChannelDetailsPersistEvenWhenTheImageIsUnavailable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = TestTransport(), client = try await authenticated(metadata), images = ImageTransport()
        let instance = await client.instance
        let cache = ChannelImageCache(directory: directory, transport: images)
        await metadata.setChannel([
            "title": .string("  Channel name  "),
            "description": .string("<p>Full channel description.</p>"),
            "_microfeed": .object(["description_text": .string("Full channel description.")]),
            "icon": .string("https://cdn.example/unavailable.png"),
        ])
        do {
            _ = try await cache.refresh(client: client)
            XCTFail("Expected an image download failure")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }

        let reopened = ChannelImageCache(directory: directory, transport: images)
        let cached = await reopened.channel(for: instance)
        XCTAssertEqual(cached.details, ChannelDetails(title: "Channel name", description: "Full channel description."))
        XCTAssertNil(cached.image)
        let other = try Instance(url: "https://other.example")
        let isolated = await reopened.channel(for: other)
        XCTAssertNil(isolated.details)

        await metadata.setChannel(["title": .string("Renamed"), "description": .string("Plain JSON Feed description.")])
        let noIcon = try await reopened.refresh(client: client)
        XCTAssertNil(noIcon)
        let updated = await reopened.channel(for: instance)
        XCTAssertEqual(updated.details, ChannelDetails(title: "Renamed", description: "Plain JSON Feed description."))
        try await reopened.remove(instance)
        let removed = await reopened.channel(for: instance)
        XCTAssertNil(removed.details)
    }
}
