import AppKit
import Darwin
import MooringsCore

/// What the app remembers by itself, apart from the config the user edits.
enum Stored {
    /// Project path → last launch.
    static var lastLaunches: [String: AppModel.Launch] {
        get { read("lastLaunches") ?? [:] }
        set { write(newValue, "lastLaunches") }
    }

    /// Servers launched by Moorings that run now, or ran when the Mac stopped.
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

    /// The language picked for the app, empty to follow the Mac. Kept where the system settings keep it too.
    static var language: String {
        get {
            let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
            return (own?["AppleLanguages"] as? [String]).map(Language.resolved) ?? ""
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([newValue], forKey: "AppleLanguages")
            }
        }
    }

    /// The language of the next launch.
    static func nextLanguage(_ picked: String) -> String {
        let system = CFPreferencesCopyValue(
            "AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        return Language.resolved(picked.isEmpty ? system ?? [] : [picked])
    }

    static let editorKey = "editor"
    /// Nil when no editor we know of is installed.
    static var editor: URL? { editor(UserDefaults.standard.string(forKey: editorKey), among: installedEditors)?.url }
    /// The one picked, as long as it is installed.
    static func editor(_ picked: String?, among editors: [(id: String, url: URL)]) -> (id: String, url: URL)? {
        editors.first { $0.id == picked } ?? editors.first
    }
    static var installedEditors: [(id: String, url: URL)] {
        Editor.all.compactMap { editor in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: editor.id).map { (editor.id, $0) }
        }
    }

    /// The agents the user turned off: the ones found on this Mac are on until then.
    static var disabledAgents: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "disabledAgents") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "disabledAgents") }
    }

    static let showsClaudeKey = "showsClaudeQuota"
    static let showsChatGPTKey = "showsChatGPTQuota"
    static let barQuotaKey = "barQuota"

    /// What the menu bar tells of the subscriptions, whatever the menu shows.
    enum BarQuota: String, CaseIterable {
        case none, claude, chatGPT, average

        static var standard: BarQuota { Quota.isAvailable(.claude) ? .claude : Quota.isAvailable(.chatGPT) ? .chatGPT : .none }

        var services: [Quota.Service] {
            switch self {
            case .none: []
            case .claude: [.claude]
            case .chatGPT: [.chatGPT]
            case .average: Quota.Service.allCases
            }
        }

        var name: String {
            switch self {
            case .none: tr("Aucun")
            case .claude: Quota.Service.claude.rawValue
            case .chatGPT: Quota.Service.chatGPT.rawValue
            case .average: tr("Moyenne des deux")
            }
        }
    }
    static var barQuota: BarQuota { UserDefaults.standard.string(forKey: barQuotaKey).flatMap(BarQuota.init) ?? .standard }

    /// Subscriptions whose use is shown in the menu: until the user decides, the ones found on this Mac.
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
