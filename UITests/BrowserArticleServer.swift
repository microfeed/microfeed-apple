import Foundation
import Network
import XCTest

/// A local article for browser UI tests, with no Internet or real instance data.
final class BrowserArticleServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "org.microfeed.tests.article")

    init() throws { listener = try NWListener(using: .tcp, on: .any) }
    func start() throws -> URL {
        let ready = XCTestExpectation(description: "Local article server ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        let paragraphs = (1...15).map { index in
            "<p>Reading note \(index). A quiet moment with an article lets us return to an idea and see something new. Keep a collection of useful observations, revisit them at your own pace, and follow the connections between them. Each small note can lead to another discovery when we give it a little attention.</p>"
        }.joined()
        let body = Data("""
        <!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>A little closer to your reading</title><style>body{font:20px system-ui;line-height:1.7;max-width:680px;margin:32px auto;padding:0 20px}</style></head><body><main><article><h1>A little closer to your reading</h1><p>By microfeed</p>\(paragraphs)</article></main></body></html>
        """.utf8)
        let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { _, _, _, _ in
                connection.send(content: header + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed, let port = listener.port else {
            listener.cancel()
            throw NSError(domain: "BrowserArticleServer", code: 1)
        }
        return URL(string: "http://localhost:\(port.rawValue)/article/")!
    }
    func stop() { listener.cancel() }
}
