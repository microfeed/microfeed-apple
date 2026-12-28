import Foundation
import Darwin
import Security
import MicrofeedCore

actor KeychainCredentials: CredentialStore {
    private let service = (
        Bundle.main.object(forInfoDictionaryKey: "MicrofeedAppBundleIdentifier") as? String
        ?? Bundle.main.bundleIdentifier ?? "org.microfeed.apple"
    ) + ".oauth"
    private func query(_ instance: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: instance]
    }
    func read(for instance: String) throws -> Tokens? {
        var request = query(instance)
        request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure("read", status) }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }
    func write(_ tokens: Tokens, for instance: String) throws {
        let data = try JSONEncoder().encode(tokens)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(instance) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let inserted = SecItemAdd(query(instance).merging(attributes) { _, new in new } as CFDictionary, nil)
            guard inserted == errSecSuccess else { throw failure("store", inserted) }; return
        }
        guard status == errSecSuccess else { throw failure("update", status) }
    }
    func remove(for instance: String) throws {
        let status = SecItemDelete(query(instance) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure("remove", status) }
    }
    private func failure(_ action: String, _ status: OSStatus) -> ClientError {
        .message("Could not \(action) this instance’s credentials securely (Keychain \(status)).")
    }

    nonisolated func lock(for instance: String) async throws -> (@Sendable () -> Void)? {
        guard let file = ShareStorage.directory?.appendingPathComponent("oauth-lock-" + instance) else { return nil }
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw ClientError.message("Could not coordinate access to this instance’s credentials.") }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        do {
            // The app and extension can both rotate the same refresh token.
            // Keep the lock file in place so all processes lock the same inode.
            while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR else {
                    throw ClientError.message("Could not coordinate access to this instance’s credentials.")
                }
                guard clock.now < deadline else {
                    throw ClientError.message("This instance’s sign-in is busy. Try again in a moment.")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            close(descriptor)
            throw error
        }
        return { _ = close(descriptor) }
    }
    #if DEBUG
    func verifyStorage() throws {
        let account = "storage-probe-" + UUID().uuidString
        defer { try? remove(for: account) }
        let first = Tokens(accessToken: "synthetic-first", refreshToken: nil, expiresAt: .distantFuture)
        let second = Tokens(accessToken: "synthetic-second", refreshToken: "synthetic-refresh", expiresAt: .distantFuture)
        try write(first, for: account)
        guard try read(for: account)?.accessToken == first.accessToken else { throw ClientError.message("Keychain insertion check failed.") }
        try write(second, for: account)
        guard try read(for: account)?.refreshToken == second.refreshToken else { throw ClientError.message("Keychain update check failed.") }
        try remove(for: account)
        guard try read(for: account) == nil else { throw ClientError.message("Keychain removal check failed.") }
    }
    #endif
}
