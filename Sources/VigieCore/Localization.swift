import Foundation

/// The code speaks French; `Resources/en.lproj` holds the other language. Same thing as `Text("…")`, for what is not a view.
public func tr(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: Language.bundle, locale: Language.locale)
}

/// One or several. French has no plural for zero, English does.
public func tr(_ count: Int, one: String.LocalizationValue, many: String.LocalizationValue) -> String {
    tr(count == 1 || count == 0 && Language.code == "fr" ? one : many)
}

public enum Language {
    /// Chosen here rather than by `Bundle.main`, which misses the app when `vigie` is run through its link.
    /// Outside of the app (tests), nothing is translated.
    public static let (code, bundle): (String, Bundle) = {
        let app = Bundle.main.executableURL.map {
            $0.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        let code = Bundle.preferredLocalizations(from: ["en", "fr"], forPreferences: Locale.preferredLanguages).first ?? "en"
        guard let folder = app.flatMap(Bundle.init(url:))?.url(forResource: code, withExtension: "lproj"),
              let bundle = Bundle(url: folder) else { return ("fr", .main) }
        return (code, bundle)
    }()

    /// The user's own when it is in that language: it knows how they write numbers and the time.
    public static let locale = Locale.current.language.languageCode?.identifier == code ? Locale.current : Locale(identifier: code)
}
