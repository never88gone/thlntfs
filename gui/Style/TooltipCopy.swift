/// Centralized, concise native-help copy aligned with THLNTFS 2.0 (FSKit + pure Rust sandbox architecture).
/// Keeping pointer help separate from accessibility labels prevents tooltips from becoming the only
/// explanation available to VoiceOver users.
public enum TooltipCopy {
    public enum Control: CaseIterable, Sendable {
        case back
        case settings
        case refresh
        case diagnose
        case mount
        case unmount
        case mountReadWriteAnyway
        case hideSecurity
        case showSecurity
        case quit
    }

    public static func text(for control: Control, isChinese: Bool? = nil) -> String {
        switch control {
        case .back:
            return L10n.text("返回主菜单", en: "Return to the main popover", isChinese: isChinese)
        case .settings:
            return L10n.text("打开偏好设置", en: "Open Settings", isChinese: isChinese)
        case .refresh:
            return L10n.text("重新扫描已连接的外置存储卷", en: "Scan again for connected volumes", isChinese: isChinese)
        case .diagnose:
            return L10n.text("检查 FSKit 系统扩展与沙盒运行状态", en: "Check FSKit extension and sandbox health", isChinese: isChinese)
        case .mount:
            return L10n.text("通过 THLNTFS FSKit 或磁盘工具装载此 NTFS 卷", en: "Mount this NTFS volume via THLNTFS FSKit or Disk Utility", isChinese: isChinese)
        case .unmount:
            return L10n.text("安全同步缓冲区并卸载退出此驱动器", en: "Flush caches, unmount, and safely eject this drive", isChinese: isChinese)
        case .mountReadWriteAnyway:
            return L10n.text("回放安全日志并尝试继续以读/写模式挂载", en: "Replay journal and retry read/write mount", isChinese: isChinese)
        case .hideSecurity:
            return L10n.text("收起状态说明（不改变当前挂载状态）", en: "Hide status details without changing the mount", isChinese: isChinese)
        case .showSecurity:
            return L10n.text("显示扩展与沙盒状态详情", en: "Show extension and sandbox status", isChinese: isChinese)
        case .quit:
            return L10n.text("退出 THLNTFS 菜单栏应用（已挂载卷将保持当前状态）", en: "Quit THLNTFS menu bar app (mounted volumes remain attached)", isChinese: isChinese)
        }
    }

    public static func status(for state: MountState, isChinese: Bool? = nil) -> String {
        switch state {
        case .idle:
            return L10n.text("空闲 — 当前未连接已挂载的 NTFS 卷", en: "Idle — no mounted NTFS drive active", isChinese: isChinese)
        case .mounting:
            return L10n.text("正在挂载 NTFS 卷…", en: "Mount in progress", isChinese: isChinese)
        case .mountedReadWrite:
            return L10n.text("已挂载的 NTFS 卷均处于读/写模式", en: "All mounted NTFS drives are read/write", isChinese: isChinese)
        case .mountedReadOnly:
            return L10n.text("至少有一个已挂载 NTFS 卷处于只读模式", en: "At least one mounted NTFS drive is read-only", isChinese: isChinese)
        case .mountedReadOnlyDirty:
            return L10n.text("检测到未安全弹出的 NTFS 日志，已只读保护", en: "Unclean NTFS journal detected; mounted read-only", isChinese: isChinese)
        case .mountedUnknown:
            return L10n.text("挂载状态正在等待系统确认", en: "Mount state awaiting system verification", isChinese: isChinese)
        case .error:
            return L10n.text("THLNTFS FSKit 扩展尚未就绪，请检查设置", en: "THLNTFS FSKit extension needs attention", isChinese: isChinese)
        }
    }

    public static func diagnosticExplanation(for rowID: String, isChinese: Bool? = nil) -> String {
        switch rowID {
        case "sandbox":
            return L10n.text("macOS App Sandbox 安全隔离环境", en: "macOS App Sandbox isolation container", isChinese: isChinese)
        case "fskit":
            return L10n.text("THLNTFSFileSystem 原生用户态 FSKit 扩展状态", en: "Native user-space FSKit filesystem extension status", isChinese: isChinese)
        case "engine":
            return L10n.text("纯 Rust NTFS 元数据与数据读写引擎 (rust-fs-ntfs)", en: "Pure Rust NTFS engine (rust-fs-ntfs)", isChinese: isChinese)
        case "cache":
            return L10n.text("32 MiB 用户态 LRU 块缓存与变更同步机制", en: "32 MiB user-space LRU block cache and write-back sync", isChinese: isChinese)
        default:
            return L10n.text("运行诊断状态", en: "Diagnostic status", isChinese: isChinese)
        }
    }
}
