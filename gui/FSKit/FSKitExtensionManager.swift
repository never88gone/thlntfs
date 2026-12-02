import Foundation
import AppKit
import FSKit

/// FSKit 文件系统扩展状态
public enum FSKitExtensionState: Equatable, Sendable {
    case checking
    case enabled
    case disabled
    case notInstalled
    case error(String)

    public func localizedSummary(isChinese: Bool) -> String {
        switch self {
        case .checking:
            return isChinese ? "正在检测系统扩展状态…" : "Checking extension status…"
        case .enabled:
            return isChinese ? "THLNTFSFileSystem 已在系统设置中启用" : "THLNTFSFileSystem is enabled in System Settings"
        case .disabled:
            return isChinese ? "扩展已注册，请前往“系统设置 -> 通用 -> 登录项与扩展”开启" : "Extension registered. Enable it in System Settings > Login Items & Extensions"
        case .notInstalled:
            return isChinese ? "等待系统发现 FSKit 扩展，请将应用置于“应用程序”文件夹并重启" : "Waiting for macOS to discover the FSKit extension in /Applications"
        case .error(let msg):
            return msg
        }
    }
}

/// 负责检测与引导用户启用 FSKit 文件系统扩展 (`com.never88gone.thlntfs.filesystem`) 的管理器
@MainActor
public final class FSKitExtensionManager: ObservableObject {
    @Published public private(set) var state: FSKitExtensionState = .checking
    @Published public private(set) var extensionURL: URL?

    public let extensionBundleID: String

    public init(extensionBundleID: String = AppConstants.extensionBundleId) {
        self.extensionBundleID = extensionBundleID
    }

    public var isReady: Bool {
        state == .enabled
    }

    /// 异步查询当前系统已注册的 FSKit 模块状态
    public func refreshStatus() async {
        state = .checking
        do {
            let modules = try await FSClient.shared.installedExtensions
            if let matched = modules.first(where: { $0.bundleIdentifier == extensionBundleID }) {
                extensionURL = matched.url
                state = matched.isEnabled ? .enabled : .disabled
            } else {
                extensionURL = nil
                state = .notInstalled
            }
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    /// 打开系统设置 -> 通用 -> 登录项与扩展（文件系统扩展面板）
    public func openSystemExtensionSettings() {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            if FSClient.shared.openFileSystemExtensionsSettings() {
                return
            }
        }
        #endif
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
