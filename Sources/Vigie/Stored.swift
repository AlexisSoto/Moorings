import Darwin
import Foundation
import VigieCore

/// What the app remembers by itself, apart from the config the user edits.
enum Stored {
    /// Project path → last launch.
    static var lastLaunches: [String: AppModel.Launch] {
        get { read("lastLaunches") ?? [:] }
        set { write(newValue, "lastLaunches") }
    }

    /// Servers launched by Vigie that run now, or ran when the Mac stopped.
    static var running: [AppModel.Launch] {
        get { read("running") ?? [] }
        set { if newValue != running { write(newValue, "running") } }
    }

    /// Start of the Mac during which `running` was written.
    static var bootSession: String {
        get { UserDefaults.standard.string(forKey: "bootSession") ?? currentBootSession }
        set { if newValue != UserDefaults.standard.string(forKey: "bootSession") { UserDefaults.standard.set(newValue, forKey: "bootSession") } }
    }

    static let currentBootSession: String = {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        var value = [CChar](repeating: 0, count: size + 1)
        sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0)
        return String(cString: value)
    }()

    /// Takes over what the app remembered under its former name.
    static func importLegacy() {
        guard UserDefaults.standard.object(forKey: "bootSession") == nil,
              let old = UserDefaults.standard.persistentDomain(forName: Legacy.bundleIdentifier) else { return }
        for (key, value) in old { UserDefaults.standard.set(value, forKey: key) }
    }

    static let notifiesKey = "notifies"
    static var notifies: Bool { UserDefaults.standard.object(forKey: notifiesKey) as? Bool ?? true }

    static let notifiesAgentsKey = "notifiesAgents"
    static var notifiesAgents: Bool { UserDefaults.standard.object(forKey: notifiesAgentsKey) as? Bool ?? true }

    static let showsClaudeKey = "showsClaudeQuota"
    static let showsChatGPTKey = "showsChatGPTQuota"
    static let showsQuotaInBarKey = "showsQuotaInBar"
    static var showsQuotaInBar: Bool { UserDefaults.standard.object(forKey: showsQuotaInBarKey) as? Bool ?? true }

    /// Subscriptions whose use is shown: until the user decides, the ones found on this Mac.
    static var quotaServices: [Quota.Service] {
        Quota.Service.allCases.filter { service in
            UserDefaults.standard.object(forKey: service == .claude ? showsClaudeKey : showsChatGPTKey) as? Bool ?? Quota.isAvailable(service)
        }
    }

    /// Nil when the user removed it.
    static var shortcut: Shortcut? {
        get { UserDefaults.standard.object(forKey: "shortcut") == nil ? .standard : read("shortcut") }
        set {
            if let newValue { write(newValue, "shortcut") } else { UserDefaults.standard.set(Data(), forKey: "shortcut") }
        }
    }

    private static func read<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func write<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
