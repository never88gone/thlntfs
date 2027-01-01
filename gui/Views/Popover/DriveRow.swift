import SwiftUI

/// 菜单栏列表中的单个 NTFS 磁盘驱动器行。
public struct DriveRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    public let drive: Drive
    public let isMounted: Bool
    public let isDirty: Bool
    public let isChineseOverride: Bool?
    public let onMount: () -> Void
    public let onUnmount: () -> Void
    public let onOpenFinder: (() -> Void)?

    public init(
        drive: Drive,
        isMounted: Bool = false,
        isDirty: Bool = false,
        isChineseOverride: Bool? = nil,
        onMount: @escaping () -> Void = {},
        onUnmount: @escaping () -> Void = {},
        onOpenFinder: (() -> Void)? = nil
    ) {
        self.drive = drive
        self.isMounted = isMounted
        self.isDirty = isDirty
        self.isChineseOverride = isChineseOverride
        self.onMount = onMount
        self.onUnmount = onUnmount
        self.onOpenFinder = onOpenFinder
    }

    private var isChinese: Bool {
        isChineseOverride ?? locale.identifier.hasPrefix("zh")
    }

    private var accentColor: Color { isDirty ? .ntfsYellow : .ntfsBlue }

    private var subtitleText: String {
        let fs = drive.fsType.uppercased()
        if let mountPoint = drive.mountPoint, !mountPoint.isEmpty {
            return "\(fs) · \(mountPoint)"
        }
        return "\(fs) · \(drive.identifier)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                DriveRowGlyph(color: accentColor)
                    .padding(8.5)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accentColor.opacity(isDirty ? 0.1 : 0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(accentColor.opacity(isDirty ? 0.2 : 0.22))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(drive.label.isEmpty ? drive.identifier : drive.label)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(drive.size)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if isMounted {
                VStack(spacing: 6) {
                    if drive.isReadOnly {
                        if SystemDiskScanner.isSandboxed {
                            Text(isChinese ? "当前受系统只读保护，点击卸载安全推出后重插即可自动读写" : "Read-only by system. Unmount to safely eject, then reconnect for Read/Write")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Button(action: onMount) {
                                HStack(spacing: 5) {
                                    Image(systemName: "pencil.and.outline")
                                        .font(.system(size: 11, weight: .medium))
                                    Text(isChinese ? "切换为读/写挂载" : "Remount Read/Write")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassNeutral(colorScheme: colorScheme))
                        }
                    }

                    HStack(spacing: 6) {
                        if let onOpenFinder {
                            Button(action: onOpenFinder) {
                                HStack(spacing: 5) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 11, weight: .medium))
                                    Text(L10n.tr("open_in_finder", isChinese: isChinese))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glassNeutral(colorScheme: colorScheme))
                        }

                        Button(action: onUnmount) {
                            HStack(spacing: 5) {
                                EjectGlyph()
                                Text(L10n.unmount(isChinese: isChinese))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassDestructive(colorScheme: colorScheme))
                        .help(TooltipCopy.text(for: .unmount, isChinese: isChinese))
                    }
                }
            } else {
                Button(action: onMount) {
                    Text(SystemDiskScanner.isSandboxed ? (isChinese ? "在磁盘工具中装载" : "Open Disk Utility") : L10n.quickMount(isChinese: isChinese))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassNeutral(colorScheme: colorScheme))
                .help(TooltipCopy.text(for: .mount, isChinese: isChinese))
            }
        }
        .padding(.vertical, 2)
    }
}

/// 驱动器列表容器视图。
public struct DriveListView: View {
    public let drives: [Drive]
    public let isChineseOverride: Bool?
    public let onMount: (Drive) -> Void
    public let onUnmount: (Drive) -> Void
    public let onOpenFinder: (Drive) -> Void

    public init(
        drives: [Drive],
        isChineseOverride: Bool? = nil,
        onMount: @escaping (Drive) -> Void = { _ in },
        onUnmount: @escaping (Drive) -> Void = { _ in },
        onOpenFinder: @escaping (Drive) -> Void = { _ in }
    ) {
        self.drives = drives
        self.isChineseOverride = isChineseOverride
        self.onMount = onMount
        self.onUnmount = onUnmount
        self.onOpenFinder = onOpenFinder
    }

    public var body: some View {
        ForEach(drives) { drive in
            DriveRow(
                drive: drive,
                isMounted: drive.isMounted,
                isDirty: drive.isReadOnly,
                isChineseOverride: isChineseOverride,
                onMount: { onMount(drive) },
                onUnmount: { onUnmount(drive) },
                onOpenFinder: drive.isMounted ? { onOpenFinder(drive) } : nil
            )
        }
    }
}
