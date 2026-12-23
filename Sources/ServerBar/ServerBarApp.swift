import ServerBarCore
import SwiftUI

struct ServerBarApp: App {
    @StateObject private var model: AppModel

    init() {
        let model = AppModel()
        model.startPolling()
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
                .onAppear { model.isMenuOpen = true }
                .onDisappear { model.isMenuOpen = false }
        } label: {
            let running = model.servers.filter { $0.worktree != nil && !$0.ports.isEmpty }.count
            HStack {
                Image(systemName: model.errors.isEmpty ? "server.rack" : "exclamationmark.triangle")
                if running > 0 { Text("\(running)") }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
