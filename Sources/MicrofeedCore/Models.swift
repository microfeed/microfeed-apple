import Foundation
import CryptoKit

public enum ClientError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

public struct Instance: Codable, Identifiable, Hashable, Sendable {
    public let origin: URL
    public var id: String { SHA256.hash(data: Data(origin.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined() }
    public var name: String { (origin.host ?? origin.absoluteString) + (origin.port.map { ":\($0)" } ?? "") }
    public init(url: String) throws {
        try self.init(url: url, acceptsPageURL: false)
    }
    public init(address: String) throws {
        try self.init(url: address, acceptsPageURL: true)
    }
    private init(url: String, acceptsPageURL: Bool) throws {
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:/"#, options: .regularExpression) != nil
        let httpsPrefix = acceptsPageURL && text.hasPrefix("//") ? "https:" : "https://"
        guard !text.isEmpty, var parts = URLComponents(string: hasScheme ? text : httpsPrefix + text),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host.lowercased())),
              acceptsPageURL || (parts.query == nil && parts.fragment == nil && (parts.path.isEmpty || parts.path == "/")) else {
            throw ClientError.message("Enter an instance address, such as https://www.microfeed.org. Use HTTPS; HTTP is allowed for localhost testing.")
        }
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) { parts.port = nil }
        guard let origin = parts.url else { throw ClientError.message("This instance address is invalid.") }
        self.origin = origin
    }
    public func accepts(_ url: URL) -> Bool {
        guard let other = try? Instance(url: (URLComponents(url: url, resolvingAgainstBaseURL: false).map { parts in
            var root = parts; root.path = ""; root.query = nil; root.fragment = nil; return root.string ?? ""
        }) ?? "") else { return false }
        return other.origin == origin && url.user == nil && url.password == nil
    }
}

public struct ChannelDetails: Codable, Equatable, Sendable {
    public let title: String?
    public let description: String?

    public init(title: String?, description: String?) {
        self.title = Self.nonempty(title)
        self.description = Self.nonempty(description)
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode([String: JSONValue].self) { self = .object(x) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .bool(let x): try c.encode(x)
        case .object(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .null: try c.encodeNil()
        }
    }
    public var string: String? { if case .string(let x) = self { return x }; return nil }
    public var object: [String: JSONValue]? { if case .object(let x) = self { return x }; return nil }
}

public struct FeedItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var version: Int64
    public var status: String
    public var title: String
    public var contentHTML: String
    public var contentText: String
    public var dateCreated: String?
    public var dateModified: String?
    public var datePublished: String?
    public var webURL: String
    public var tagIDs: [String]
    public var metadata: [String: JSONValue]
    public var attachment: [String: JSONValue]? { metadata["mediaFile"]?.object }
    public var attachmentURL: String { attachment?["url"]?.string ?? "" }
    public var displayTitle: String { title.isEmpty ? "Untitled item" : title }
    enum CodingKeys: String, CodingKey {
        case id, version, status, title, metadata
        case contentHTML = "content_html", contentText = "content_text", dateCreated = "date_created"
        case dateModified = "date_modified", datePublished = "date_published", webURL = "web_url", tagIDs = "tag_ids"
    }
}

public struct FeedTag: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var version: Int64
    public var name: String
    public var slug: String
    public var description: String
    public var dateCreated: String?
    public var dateModified: String?
    enum CodingKeys: String, CodingKey {
        case id, version, name, slug, description
        case dateCreated = "date_created", dateModified = "date_modified"
    }
}

public struct SyncPage: Codable, Sendable {
    public var syncVersion: Int
    public var items: [FeedItem]
    public var tags: [FeedTag]
    public var deletedItems: [String]
    public var deletedTags: [String]
    public var cursor: String
    public var hasMore: Bool
    enum CodingKeys: String, CodingKey {
        case items, tags, cursor
        case syncVersion = "sync_version", deletedItems = "deleted_items", deletedTags = "deleted_tags", hasMore = "has_more"
    }
}

public struct Discovery: Codable, Sendable {
    public var apiBaseURL: URL
    public var oauthResource: String
    public var authorizationServerMetadata: URL
    public var sync: SyncEndpoint
    public struct SyncEndpoint: Codable, Sendable { public var url: URL; public var versions: [Int] }
    enum CodingKeys: String, CodingKey {
        case sync
        case apiBaseURL = "api_base_url", oauthResource = "oauth_resource", authorizationServerMetadata = "authorization_server_metadata"
    }
}
public struct OAuthMetadata: Codable, Sendable {
    public var issuer: String
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var revocationEndpoint: URL
    public var codeChallengeMethodsSupported: [String]
    public var tokenEndpointAuthMethodsSupported: [String]
    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint", tokenEndpoint = "token_endpoint", revocationEndpoint = "revocation_endpoint"
        case codeChallengeMethodsSupported = "code_challenge_methods_supported", tokenEndpointAuthMethodsSupported = "token_endpoint_auth_methods_supported"
    }
}

public struct Tokens: Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public init(accessToken: String, refreshToken: String?, expiresAt: Date) { self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt }
}
public protocol CredentialStore: Sendable {
    func read(for instance: String) async throws -> Tokens?
    func write(_ tokens: Tokens, for instance: String) async throws
    func remove(for instance: String) async throws
    /// Serializes credential changes when the store is shared across processes.
    func lock(for instance: String) async throws -> (@Sendable () -> Void)?
}

public extension CredentialStore {
    func lock(for instance: String) async throws -> (@Sendable () -> Void)? { nil }
}

public enum ItemStatus: String, CaseIterable, Sendable {
    case published, unlisted, unpublished
}

public struct ItemDraft: Sendable {
    public var title: String
    public var html: String
    public var attachmentURL: String
    public var tagIDs: [String]
    public var originalAttachment: [String: JSONValue]?
    public var isUpdate: Bool
    public var status: ItemStatus?
    public init(title: String, html: String, attachmentURL: String, tagIDs: [String], originalAttachment: [String: JSONValue]? = nil, isUpdate: Bool = false, status: ItemStatus? = nil) {
        self.title = title; self.html = html; self.attachmentURL = attachmentURL; self.tagIDs = tagIDs; self.originalAttachment = originalAttachment; self.isUpdate = isUpdate
        self.status = status
    }
    public func payload() throws -> Data {
        var attachment = originalAttachment ?? [:]
        let text = attachmentURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = isUpdate && text == (originalAttachment?["url"]?.string ?? "")
        if !unchanged && !text.isEmpty {
            guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil, url.password == nil else { throw ClientError.message("Use an HTTP or HTTPS attachment URL.") }
            // Existing audio/video metadata survives an edit. New URLs are links.
            if text != originalAttachment?["url"]?.string { attachment = ["category": .string("external_url")] }
            attachment["url"] = .string(text)
        }
        var body: [String: JSONValue] = ["title": .string(title), "content_html": .string(html), "tag_ids": .array(tagIDs.map(JSONValue.string))]
        if let status { body["status"] = .string(status.rawValue) }
        if !unchanged { body["attachments"] = .array(text.isEmpty ? [] : [.object(attachment)]) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(body)
    }
}
