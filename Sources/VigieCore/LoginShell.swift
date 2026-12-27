import Darwin
import Foundation

/// The user's shell, the only place `PATH` and version managers are set up.
struct LoginShell {
    let path: String

    init(path: String = String(cString: getpwuid(getuid()).pointee.pw_shell)) {
        // The commands written here are for these ones. zsh is on every Mac.
        let isKnown = ["zsh", "bash", "sh", "ksh", "dash", "fish"].contains((path as NSString).lastPathComponent)
        self.path = isKnown ? path : "/bin/zsh"
    }

    private var isFish: Bool { path.hasSuffix("/fish") }

    /// What to run it with so that it runs `command`, written for `sh` whatever the shell.
    /// - Parameter usesNvmrc: switches to the Node version the folder asks for first.
    func arguments(_ command: String, usesNvmrc: Bool = false) -> [String] {
        guard isFish else {
            let nvm = "if [ -f .nvmrc ] && type nvm >/dev/null 2>&1; then nvm use >/dev/null; fi\n"
            return ["-ilc", (usesNvmrc ? nvm : "") + command]
        }
        // fish has a syntax of its own: it sets the environment up, then hands over.
        let nvm = "test -f .nvmrc; and type -q nvm; and nvm use >/dev/null\n"
        return ["-ilc", (usesNvmrc ? nvm : "") + "exec /bin/sh -c $argv[1]", command]
    }

    /// Clean: nothing leaks from whatever launched Vigie.
    var environment: [String: String] {
        let user = getpwuid(getuid()).pointee
        let name = String(cString: user.pw_name)
        return ["HOME": String(cString: user.pw_dir), "USER": name, "LOGNAME": name, "SHELL": path, "TERM": "dumb"]
    }

    /// `LANG` as Terminal sets it. A language and a region that macOS lets one mix (`en_FR`) may not exist for programs,
    /// which would then lose UTF-8.
    static func language(_ locale: Locale = .current) -> String {
        let name = [locale.language.languageCode?.identifier, locale.region?.identifier].compactMap { $0 }.joined(separator: "_") + ".UTF-8"
        return FileManager.default.fileExists(atPath: "/usr/share/locale/" + name) ? name : "en_US.UTF-8"
    }
}
