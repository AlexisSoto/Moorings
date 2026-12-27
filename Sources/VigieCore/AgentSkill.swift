import Foundation

/// Teaches agents to go through `vigie` rather than launch a second server on a port already taken.
public enum AgentSkill {
    /// Where the agents look for the user's skills: Claude Code in its own folder, the others in the one they share.
    private static func files(_ home: URL, _ agents: [CodingAgent]) -> [URL] {
        Set(agents.map { $0.id == "claude" ? ".claude/skills" : ".agents/skills" }).sorted()
            .map { home.appendingPathComponent($0 + "/vigie/SKILL.md") }
    }

    /// Those found on this Mac.
    public static func installedAgents(
        home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL = URL(fileURLWithPath: "/")
    ) -> [CodingAgent] {
        CodingAgent.all.filter { $0.isInstalled(home: home, root: root) }
    }

    /// Up to date for every agent.
    public static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser, agents: [CodingAgent]) -> Bool {
        let files = files(home, agents)
        return !files.isEmpty && files.allSatisfy { (try? String(contentsOf: $0, encoding: .utf8)) == text }
    }

    public static func install(home: URL = FileManager.default.homeDirectoryForCurrentUser, agents: [CodingAgent]) throws {
        let files = files(home, agents)
        guard !files.isEmpty else { throw LaunchError(message: tr("Aucun agent activé sur ce Mac.")) }
        for file in files {
            // One the user wrote, or keeps elsewhere behind a link, is theirs.
            guard let type = try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType else { continue }
            guard type == .typeRegular, (try? String(contentsOf: file, encoding: .utf8))?.contains(mark) == true else {
                throw LaunchError(message: tr("\(file.path) existe déjà et ne vient pas de Vigie : skill non installée."))
            }
        }
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private static let mark = "<!-- Written by Vigie, which replaces it when it updates. -->"

    static let text = """
    ---
    name: vigie
    description: Start, restart, stop or read the logs of a project's dev server with the `vigie` command. Use before running a dev server (npm run dev, vite, next dev, rails server…), when a port is already in use, when a server has to be checked or debugged, or to create a git worktree.
    ---

    \(mark)

    # Dev servers with Vigie

    Vigie is a menu bar app that runs the dev servers of this Mac, one or more per git worktree. The user sees and stops \
    them there, and other agents may be using them. Run `vigie` from the folder you work in: it finds the project and the \
    worktree by itself.

    ```sh
    vigie list                 # what runs, from which worktree, on which port
    vigie start                # returns once the server is up, and prints its address
    vigie start :web           # one app or command of the project
    vigie logs -n 100          # last lines; never use -f, it does not return
    vigie restart              # after a change of configuration or dependencies (--install reinstalls them)
    vigie stop                 # the server of this worktree
    vigie new feat/cart        # creates a worktree and prints its folder
    ```

    ## Rules

    - Do not run the project's dev command yourself, in the background or not. `vigie start` does nothing but print the \
    address when the server already runs.
    - Use the address that `vigie` prints. Do not assume a port.
    - A project with a fixed port may serve one worktree at a time: `vigie start` then stops the server of the other \
    worktree. Run `vigie list` first. When another worktree is being served, ask the user before switching.
    - When a server fails to start, `vigie start` prints the reason. Read `vigie logs` before trying again.
    - Never use `--force` or `vigie unfollow` unless the user asks: they stop the server of another agent and change the \
    user's settings.
    - `vigie follow --command` and `--shared` decide which commands may run. Only the user can, in a terminal: give them \
    the line to type.
    - Stop what you started once you no longer need it, unless the user wants to look at it.
    - If `vigie` is not found or does not follow this project, say so and use the project's usual command.

    """
}
