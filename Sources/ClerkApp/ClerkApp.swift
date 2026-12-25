import SwiftUI

@main
struct ClerkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("设置...") {
                    appDelegate.openSettingsInMainWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出书记员") {
                    appDelegate.quitApp()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}
