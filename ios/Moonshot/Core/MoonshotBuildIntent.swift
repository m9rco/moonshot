import AppIntents
import Foundation

struct MoonshotBuildIntent: AppIntent {
    static let title: LocalizedStringResource = "检查 Moonshot 构建和灵动岛扩展"
    static let description = IntentDescription("核对已安装的 Moonshot 和实时活动扩展，返回构建号。")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        .result(value: try Self.checkedBuild(in: .main))
    }

    static func checkedBuild(in app: Bundle) throws -> Int {
        guard let info = app.infoDictionary,
              let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty,
              let build = info["CFBundleVersion"] as? String,
              let number = Int(build), number > 0 else {
            throw CheckError.invalidBuild
        }
        // SideStore can rewrite bundle identifiers when signing the extension.
        guard info["NSSupportsLiveActivities"] as? Bool == true,
              let url = app.builtInPlugInsURL?.appendingPathComponent("MoonshotStatusWidget.appex"),
              let widget = Bundle(url: url),
              let executable = widget.executableURL, FileManager.default.fileExists(atPath: executable.path),
              let metadata = widget.infoDictionary,
              let attributes = metadata["NSExtension"] as? [String: Any],
              attributes["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension" else {
            throw CheckError.missingWidget
        }
        guard metadata["CFBundleVersion"] as? String == build,
              metadata["CFBundleShortVersionString"] as? String == version else {
            throw CheckError.versionMismatch
        }
        return number
    }

    private enum CheckError: LocalizedError, CustomLocalizedStringResourceConvertible {
        case invalidBuild, missingWidget, versionMismatch

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .invalidBuild: "无法读取 Moonshot 的版本或构建号。"
            case .missingWidget: "未找到有效的灵动岛扩展。请重新安装 Moonshot 并保留应用扩展。"
            case .versionMismatch: "灵动岛扩展与 Moonshot 版本不一致。请重新安装同一版本的主程序和扩展。"
            }
        }

        var errorDescription: String? { String(localized: localizedStringResource) }
    }
}
