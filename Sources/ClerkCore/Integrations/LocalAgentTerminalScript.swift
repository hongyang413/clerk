import Foundation

public enum LocalAgentCLIAction: String, Sendable, Equatable {
    case install
    case update

    public var displayTitle: String {
        switch self {
        case .install: return "安装"
        case .update: return "更新"
        }
    }

    public var terminalButtonTitle: String {
        switch self {
        case .install: return "在终端安装"
        case .update: return "在终端更新"
        }
    }
}

public enum LocalAgentTerminalScript {
    public static func command(
        for provider: LocalAgentProvider,
        action: LocalAgentCLIAction
    ) -> String {
        switch action {
        case .install:
            return provider.installCommand
        case .update:
            return provider.updateCommand
        }
    }

    public static func scriptContent(
        for provider: LocalAgentProvider,
        action: LocalAgentCLIAction
    ) -> String {
        let cmd = command(for: provider, action: action)
        return """
        #!/bin/zsh
        [ -f "$HOME/.zprofile" ] && source "$HOME/.zprofile"
        [ -f "$HOME/.zshrc" ] && source "$HOME/.zshrc"
        clear
        echo "=== Clerk 本地 Agent CLI 辅助（\(provider.displayName) · \(action.displayTitle)）==="
        echo "即将执行官方命令：\(cmd)"
        echo ""
        \(cmd)
        status=$?
        echo ""
        if [ $status -eq 0 ]; then
          echo "✅ \(provider.displayName) CLI \(action.displayTitle)完成。"
          echo "若尚未登录，可直接在下方运行：\(provider.loginCommand)"
          echo "全部完成后请返回 Clerk 点击「重新检测」。"
        else
          echo "⚠️ 命令执行结束（退出码 $status），请根据上方输出排查网络或权限问题。"
        fi
        rm -f -- "$0"
        exec "${SHELL:-/bin/zsh}" -l
        """
    }

    public static func writeTemporaryScript(
        for provider: LocalAgentProvider,
        action: LocalAgentCLIAction,
        directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let filename = "clerk-cli-\(provider.rawValue)-\(action.rawValue)-\(UUID().uuidString.prefix(8)).command"
        let scriptURL = directory.appendingPathComponent(filename)
        let content = scriptContent(for: provider, action: action)
        try content.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: scriptURL.path
        )
        return scriptURL
    }
}
