import Foundation

enum AppFlavor {
    static let serverEnvironment = Bundle.main.object(forInfoDictionaryKey: "MicrofeedServerEnvironment") as? String ?? "prod"
    static var isDevelopment: Bool { serverEnvironment == "dev" }
    static var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return version }
        return "\(version) (\(build))"
    }
}
