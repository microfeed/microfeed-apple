import Network
import SwiftUI

struct LinkFavicon: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "globe").font(.system(size: 15)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 19, height: 19)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: url.host) {
            image = nil
            guard let host = url.host?.lowercased(), host.contains("."),
                  !host.hasSuffix(".local"), IPv4Address(host) == nil, IPv6Address(host) == nil else { return }
            let favicon = await LinkFaviconCache.shared.image(for: host)
            if !Task.isCancelled { image = favicon }
        }
    }
}

private actor LinkFaviconCache {
    static let shared = LinkFaviconCache()

    private let cache = NSCache<NSString, UIImage>()
    private var requests: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    init() { cache.countLimit = 256 }

    func image(for host: String) async -> UIImage? {
        if let image = cache.object(forKey: host as NSString) { return image }
        if let pending = requests[host] { return await pending.value }

        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "www.google.com"
        endpoint.path = "/s2/favicons"
        endpoint.queryItems = [URLQueryItem(name: "domain", value: host), URLQueryItem(name: "sz", value: "128")]
        guard let url = endpoint.url else { return nil }

        let request = Task { [session] () -> UIImage? in
            guard let (data, response) = try? await session.data(from: url),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  data.count <= 256 * 1024 else { return nil }
            return UIImage(data: data)
        }
        requests[host] = request
        let image = await request.value
        if let image { cache.setObject(image, forKey: host as NSString) }
        requests[host] = nil
        return image
    }
}
