import Foundation

/// The code speaks French; `Resources/*.lproj` hold the other languages. Same thing as `Text("…")`, for what is not a view.
public func tr(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: Language.bundle, locale: Language.locale)
}

/// One or several. French has no plural for zero, English does.
public func tr(_ count: Int, one: String.LocalizationValue, many: String.LocalizationValue) -> String {
    tr(count == 1 || count == 0 && Language.code == "fr" ? one : many)
}

public enum Language {
    /// Those of `Resources`, each named in itself: a user lost in another language finds theirs.
    public static let all = [("en", "English"), ("es", "Español"), ("fr", "Français"), ("zh-Hans", "简体中文")]

    /// The one the app takes among these preferences.
    public static func resolved(_ preferences: [String]) -> String {
        Bundle.preferredLocalizations(from: all.map(\.0), forPreferences: preferences).first ?? "en"
    }

    /// Chosen here rather than by `Bundle.main`, which misses the app when `moorings` is run through its link.
    /// Outside of the app (tests), nothing is translated.
    public static let (code, bundle): (String, Bundle) = {
        let app = Bundle.main.executableURL.flatMap {
            Bundle(url: $0.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        }
        // The system settings may give the app a language of its own, which its command follows.
        let own = Bundle.main.bundleIdentifier == nil ? app?.bundleIdentifier : nil
        let languages = own.flatMap { CFPreferencesCopyAppValue("AppleLanguages" as CFString, $0 as CFString) as? [String] }
        let code = resolved(languages ?? Locale.preferredLanguages)
        guard let folder = app?.url(forResource: code, withExtension: "lproj"),
              let bundle = Bundle(url: folder) else { return ("fr", .main) }
        return (code, bundle)
    }()

    /// The user's own when it is in that language: it knows how they write numbers and the time.
    public static let locale = Locale.current.language.languageCode == Locale(identifier: code).language.languageCode
        ? Locale.current : Locale(identifier: code)
}
