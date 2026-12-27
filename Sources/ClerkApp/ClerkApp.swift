import SwiftUI

@main
struct ClerkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("关闭窗口") {
                    NSApp.keyWindow?.performClose(nil)
                }
                .keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存设置") {
                    appDelegate.saveCurrentSettings()
                }
                .keyboardShortcut("s", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置...") {
                    appDelegate.openSettingsInMainWindow()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appTermination) {
                Button("退出 Clerk") {
                    appDelegate.quitApp()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}
