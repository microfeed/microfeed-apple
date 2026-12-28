import Foundation

public struct RandomSettings {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(_ instance: String) -> String { "random.tags.v1." + instance }
    public func tags(instance: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key(instance)) ?? [])
    }
    public func setTags(_ tags: Set<String>, instance: String) {
        defaults.set(tags.sorted(), forKey: key(instance))
    }
    public func remove(instance: String) { defaults.removeObject(forKey: key(instance)) }
}
