import Foundation
import UniformTypeIdentifiers
import libxml2

struct SharedPage {
    let url: URL?
    let title: String
    let description: String

    init(url: URL?, title: String?, description: String?) {
        self.url = url
        let title = Self.normalized(title)
        self.title = (title == url?.absoluteString ? nil : title) ?? url.map(Self.fallbackTitle) ?? ""
        self.description = Self.normalized(description) ?? ""
    }

    static func load(from context: NSExtensionContext) async -> SharedPage {
        let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        let title = items.lazy.compactMap { normalized($0.attributedTitle?.string) }.first
            ?? providers.lazy.compactMap { normalized($0.suggestedName) }.first

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            if let page = await safariPage(from: provider) { return page }
        }

        if let url = await sharedURL(items: items, providers: providers) {
            return await fetchMetadata(from: url, suggestedTitle: title)
                ?? SharedPage(url: url, title: title, description: nil)
        }
        return SharedPage(url: nil, title: title, description: nil)
    }

    static func fallbackTitle(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, !["html", "htm", "xhtml"].contains(ext) {
            return normalized(url.lastPathComponent) ?? url.absoluteString
        }
        return url.host ?? url.absoluteString
    }

    private static func safariPage(from provider: NSItemProvider) async -> SharedPage? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier, options: nil) { item, _ in
                let values = (item as? [String: Any])?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: String]
                guard let address = values?["url"], let url = webURL(URL(string: address)) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: SharedPage(url: url, title: values?["title"], description: values?["description"]))
            }
        }
    }

    private static func sharedURL(items: [NSExtensionItem], providers: [NSItemProvider]) async -> URL? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await providerURL(from: provider, type: .url) { return url }
        }
        for item in items {
            if let text = item.attributedContentText?.string, let url = link(in: text) { return url }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
            if let url = await providerURL(from: provider, type: .text) { return url }
        }
        return nil
    }

    private static func providerURL(from provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = webURL(item as? URL) {
                    continuation.resume(returning: url)
                    return
                }
                let text = (item as? String) ?? (item as? NSAttributedString)?.string
                    ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                if type == .url, let address = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let url = webURL(URL(string: address)) {
                    continuation.resume(returning: url)
                    return
                }
                continuation.resume(returning: text.flatMap { link(in: $0) })
            }
        }
    }

    private static func link(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let source = text as NSString
        return detector.matches(in: text, range: NSRange(location: 0, length: source.length)).lazy.compactMap { match in
            let address = source.substring(with: match.range).lowercased()
            guard address.hasPrefix("https://") || address.hasPrefix("http://") else { return nil }
            return webURL(match.url)
        }.first
    }

    static func webURL(_ url: URL?) -> URL? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func fetchMetadata(from url: URL, suggestedTitle: String?) async -> SharedPage? {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 7
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            var request = URLRequest(url: url)
            request.setValue("text/html, application/xhtml+xml, */*;q=0.8", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            guard ["text/html", "application/xhtml+xml"].contains(http.mimeType ?? "") else {
                let filename = http.suggestedFilename.flatMap { $0 == "Unknown" ? nil : $0 }
                return SharedPage(url: url, title: filename ?? suggestedTitle, description: nil)
            }
            let limit = 256 * 1024
            var html = Data()
            for try await byte in bytes {
                html.append(byte)
                if html.count == limit { break }
            }
            return parseMetadata(html, encoding: response.textEncodingName, url: url, suggestedTitle: suggestedTitle)
        } catch {
            return nil
        }
    }

    private static func parseMetadata(_ html: Data, encoding: String?, url: URL, suggestedTitle: String?) -> SharedPage? {
        let flags = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        let encoding = encoding ?? (String(data: html, encoding: .utf8) == nil ? nil : "UTF-8")
        let document = html.withUnsafeBytes { buffer in
            htmlReadMemory(buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), nil, encoding, Int32(flags))
        }
        guard let document else { return nil }
        defer { xmlFreeDoc(document) }
        var head = xmlFirstElementChild(xmlDocGetRootElement(document))
        while let node = head, String(cString: node.pointee.name) != "head" {
            head = xmlNextElementSibling(node)
        }
        guard let head else { return nil }
        var title: String?
        var description: String?
        var element = xmlFirstElementChild(head)
        while let node = element {
            switch String(cString: node.pointee.name) {
            case "title" where title == nil:
                title = normalized(consume(xmlNodeGetContent(node)))
            case "meta" where description == nil:
                if normalized(consume(xmlGetProp(node, "name")))?.lowercased() == "description" {
                    description = normalized(consume(xmlGetProp(node, "content")))
                }
            default:
                break
            }
            if title != nil && description != nil { break }
            element = xmlNextElementSibling(node)
        }
        return SharedPage(url: url, title: title ?? suggestedTitle, description: description)
    }

    private static func consume(_ text: UnsafeMutablePointer<xmlChar>?) -> String? {
        guard let text else { return nil }
        defer { xmlFree(text) }
        return String(cString: text)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}
