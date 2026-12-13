import SwiftUI

/// 独立主管理窗口界面（2.0 纯沙箱 + FSKit 架构）。
public struct MainWindowView: View {
    @ObservedObject public var appState: AppState
    @ObservedObject public var driveScanner: NTFSDriveScanner
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var diskOpController: DiskOperationController
    @ObservedObject public var startupManager: StartupDiskManager
    @ObservedObject public var settings: Settings
    public var finderOpener: FinderOpener

    @State private var partitions: [DiskPartition] = []
    @State private var selectedPartitionId: String? = nil
    @StateObject private var systemScanner = SystemDiskScanner()

    @MainActor
    public init(
        appState: AppState,
        driveScanner: NTFSDriveScanner,
        extensionManager: FSKitExtensionManager,
        diskOpController: DiskOperationController? = nil,
        startupManager: StartupDiskManager? = nil,
        settings: Settings,
        finderOpener: FinderOpener? = nil
    ) {
        self.appState = appState
        self.driveScanner = driveScanner
        self.extensionManager = extensionManager
        self.diskOpController = diskOpController ?? DiskOperationController()
        self.startupManager = startupManager ?? StartupDiskManager()
        self.settings = settings
        self.finderOpener = finderOpener ?? FinderOpener()
    }

    public var body: some View {
        NavigationSplitView {
            SidebarView(
                selectedPartitionId: $selectedPartitionId,
                partitions: partitions,
                isExtensionEnabled: extensionManager.isReady,
                onRefresh: {
                    Task {
                        await extensionManager.refreshStatus()
                        _ = await systemScanner.scan()
                        await driveScanner.refresh()
                        syncPartitions()
                    }
                }
            )
            .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if !extensionManager.isReady {
                    extensionReminderBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        .background(Color.ntfsMainBackground)
                }

                if let mountError = systemScanner.lastScanError ?? driveScanner.lastError {
                    mountErrorBanner(mountError)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 4)
                        .background(Color.ntfsMainBackground)
                }

                if let selectedIndex = partitions.firstIndex(where: { $0.id == selectedPartitionId }) {
                    VolumeDetailView(
                        partition: $partitions[selectedIndex],
                        diskOpController: diskOpController,
                        startupManager: startupManager,
                        onMount: {
                            handleMount(partition: partitions[selectedIndex])
                        },
                        onUnmount: {
                            handleUnmount(partition: partitions[selectedIndex])
                        },
                        onOpenFinder: {
                            handleOpenFinder(partition: partitions[selectedIndex])
                        }
                    )
                } else {
                    emptySelectionView
                }
            }
        }
        .frame(minWidth: 880, minHeight: 580)
        .onAppear {
            Task {
                await extensionManager.refreshStatus()
                _ = await systemScanner.scan()
                await driveScanner.refresh()
                syncPartitions()
                if selectedPartitionId == nil {
                    selectedPartitionId = partitions.first?.id
                }
            }
        }
        .onChange(of: systemScanner.physicalPartitions) { _ in
            syncPartitions()
        }
        .onChange(of: driveScanner.drives) { _ in
            syncPartitions()
        }
        .background(WindowCloseInterceptor())
    }

    private var extensionReminderBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension.fill")
                .foregroundColor(Color.ntfsOrange)
            Text(extensionManager.state.localizedSummary(isChinese: settings.isChinese))
                .font(.system(size: 12))
                .foregroundColor(.primary)
            Spacer()
            Button(settings.isChinese ? "打开系统设置" : "Open Settings") {
                extensionManager.openSystemExtensionSettings()
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.ntfsBlue)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.ntfsOrange.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func mountErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundColor(Color.ntfsRed)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundColor(.primary)
                .textSelection(.enabled)
            Spacer()
            Button(settings.isChinese ? "清除" : "Dismiss") {
                driveScanner.clearError()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.ntfsRed.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var emptySelectionView: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.ntfsBlue.opacity(0.12))
                    .frame(width: 90, height: 90)
                    .overlay(
                        Circle()
                            .stroke(Color.ntfsBlue.opacity(0.25), lineWidth: 1)
                    )

                Image(systemName: "externaldrive.badge.questionmark")
                    .font(.system(size: 42))
                    .foregroundColor(Color.ntfsBlue)
            }

            VStack(spacing: 8) {
                Text(L10n.tr("no_volume_selected_title", isChinese: settings.isChinese))
                    .font(.system(size: 17, weight: .bold))
                Text(L10n.tr("no_volume_selected_subtitle", isChinese: settings.isChinese))
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .lineSpacing(3)
            }

            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Color.ntfsYellow)
                Text(L10n.tr("refresh_hint", isChinese: settings.isChinese))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.ntfsBadgeBackground)
            .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.ntfsMainBackground)
    }

    private func handleMount(partition: DiskPartition) {
        guard !partition.isInternal else { return }
        Task {
            if partition.fileSystem.isNTFS {
                await extensionManager.refreshStatus()
                if !extensionManager.isReady {
                    extensionManager.openSystemExtensionSettings()
                    return
                }
            }
            _ = await systemScanner.mount(partition: partition)
            _ = await systemScanner.scan()
            await driveScanner.refresh()
            syncPartitions()
        }
    }

    private func handleUnmount(partition: DiskPartition) {
        guard !partition.isInternal else { return }
        if let matchedDrive = driveScanner.drives.first(where: {
            $0.bsdName == partition.bsdName || $0.identifier == partition.bsdName || $0.mountPoint == partition.mountPoint
        }) {
            Task {
                _ = await driveScanner.unmount(drive: matchedDrive)
                _ = await systemScanner.scan()
                syncPartitions()
            }
        } else {
            Task {
                let success = await systemScanner.unmount(partition: partition)
                if success {
                    _ = await systemScanner.scan()
                    syncPartitions()
                }
            }
        }
    }

    private func handleOpenFinder(partition: DiskPartition) {
        let state: MountState = partition.isReadOnly ? .mountedReadOnly : .mountedReadWrite
        let drive = driveScanner.drives.first(where: { $0.bsdName == partition.bsdName || $0.identifier == partition.bsdName })
            ?? Drive(
                identifier: partition.bsdName,
                bsdName: partition.bsdName,
                fsType: partition.fileSystem == .ntfs ? "ntfs" : "exfat",
                label: partition.label,
                size: partition.formattedTotal,
                mountPoint: partition.mountPoint,
                isReadOnly: partition.isReadOnly
            )
        finderOpener.open(drive, state: state, mountPoint: partition.mountPoint)
    }

    private func syncPartitions() {
        var result: [DiskPartition] = []
        var seenIds = Set<String>()

        for drive in driveScanner.drives {
            let partKey = drive.bsdName
            guard !seenIds.contains(partKey) else { continue }
            seenIds.insert(partKey)

            let part = DiskPartition(
                id: partKey,
                bsdName: drive.bsdName,
                label: drive.label.isEmpty ? drive.bsdName : drive.label,
                fileSystem: .ntfs,
                totalBytes: drive.totalBytes > 0 ? drive.totalBytes : 1_000_000_000,
                freeBytes: drive.freeBytes,
                mountPoint: drive.mountPoint,
                isMounted: drive.isMounted,
                isReadOnly: drive.isReadOnly,
                isDirty: drive.isMounted && drive.isReadOnly && !drive.isMountedBySystemReadOnly,
                busProtocol: .usb,
                isInternal: false
            )
            result.append(part)
        }

        for part in systemScanner.physicalPartitions {
            let duplicateMount = part.mountPoint != nil && result.contains(where: { $0.mountPoint == part.mountPoint })
            if !duplicateMount && seenIds.insert(part.id).inserted {
                result.append(part)
            }
        }

        if !result.contains(where: { $0.isInternal }) {
            result.append(.mockInternalAPFS)
        }

        self.partitions = result
        if selectedPartitionId == nil || !result.contains(where: { $0.id == selectedPartitionId }) {
            selectedPartitionId = result.first?.id
        }
    }
}

@MainActor
public final class MainWindowRegistry {
    public static let shared = MainWindowRegistry()
    public weak var window: NSWindow?

    public func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            window.setIsVisible(true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }
}

private struct WindowCloseInterceptor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                MainWindowRegistry.shared.window = window
                window.isReleasedWhenClosed = false
                window.delegate = context.coordinator
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator: NSObject, NSWindowDelegate {
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            sender.orderOut(nil)
            return false
        }
    }
}
