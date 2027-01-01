import SwiftUI
import AppKit

/// 主窗口左侧边栏，支持磁盘分组展示、搜索过滤与刷新
public struct SidebarView: View {
    @Binding public var selectedPartitionId: String?
    public var partitions: [DiskPartition]
    public var isExtensionEnabled: Bool
    public var onRefresh: () -> Void
    public var onOpenContact: () -> Void
    public var onOpenSettings: () -> Void

    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool

    public init(
        selectedPartitionId: Binding<String?>,
        partitions: [DiskPartition],
        isExtensionEnabled: Bool = true,
        onRefresh: @escaping () -> Void = {},
        onOpenContact: @escaping () -> Void = {
            NotificationCenter.default.post(name: .thlntfsOpenAbout, object: nil)
        },
        onOpenSettings: @escaping () -> Void = {
            NotificationCenter.default.post(name: .thlntfsOpenSettings, object: nil)
        }
    ) {
        self._selectedPartitionId = selectedPartitionId
        self.partitions = partitions
        self.isExtensionEnabled = isExtensionEnabled
        self.onRefresh = onRefresh
        self.onOpenContact = onOpenContact
        self.onOpenSettings = onOpenSettings
    }

    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    private var filteredPartitions: [DiskPartition] {
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return partitions
        }
        return partitions.filter {
            $0.label.localizedCaseInsensitiveContains(searchText) ||
            $0.bsdName.localizedCaseInsensitiveContains(searchText) ||
            $0.fileSystem.rawValue.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var groups: [DiskGroup] {
        DiskGroup.group(partitions: filteredPartitions, isChinese: isChinese)
    }

    private var orderedPartitionIDs: [String] {
        groups.flatMap(\.partitions).map(\.id)
    }

    private func moveSelection(step: Int) {
        let ids = orderedPartitionIDs
        guard !ids.isEmpty else { return }
        guard let current = selectedPartitionId, let idx = ids.firstIndex(of: current) else {
            selectedPartitionId = step >= 0 ? ids.first : ids.last
            return
        }
        let nextIndex = max(0, min(ids.count - 1, idx + step))
        selectedPartitionId = ids[nextIndex]
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 搜索框 (精致圆角与清除按钮)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                    .font(.system(size: 13))
                TextField(L10n.tr("search_disks_placeholder", isChinese: isChinese), text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                    .accessibilityIdentifier("sidebar_search_field")
                if !searchText.isEmpty {
                    Button(action: { searchText = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sidebar_search_clear")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.ntfsSecondaryBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.ntfsBorderColor, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()
                .background(Color.ntfsBorderColor)

            // 分组列表（支持原生方向键导航与 VoiceOver 选择，使用自定义 SidebarDiskRow 选中样式）
            List(selection: $selectedPartitionId) {
                ForEach(groups) { group in
                    Section(header: sectionHeader(for: group)) {
                        ForEach(group.partitions) { partition in
                            SidebarDiskRow(
                                partition: partition,
                                isSelected: selectedPartitionId == partition.id
                            )
                            .tag(partition.id)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                            .listRowSeparator(.hidden)
                            .simultaneousGesture(
                                TapGesture().onEnded {
                                    isSearchFocused = false
                                    if let win = NSApp.keyWindow, win.firstResponder is NSText {
                                        win.makeFirstResponder(nil)
                                    }
                                }
                            )
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(
                SidebarArrowKeyMonitor(
                    isSearchFocused: isSearchFocused,
                    onMove: { step in
                        moveSelection(step: step)
                    }
                )
            )

            Divider()
                .background(Color.ntfsBorderColor)

            // 底部工具与状态栏
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isExtensionEnabled ? Color.ntfsGreen : Color.ntfsOrange)
                        .frame(width: 8, height: 8)
                        .shadow(color: (isExtensionEnabled ? Color.ntfsGreen : Color.ntfsOrange).opacity(0.4), radius: 2, x: 0, y: 1)
                    Text(isExtensionEnabled ? (isChinese ? "FSKit 扩展已启用" : "FSKit Extension Ready") : (isChinese ? "待在系统设置启用扩展" : "Extension Setup Needed"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Button(action: onOpenContact) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(6)
                            .background(Color.ntfsBadgeBackground)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(isChinese ? "关于与联系方式" : "About & Contact")
                    .accessibilityIdentifier("sidebar_contact_button")

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(6)
                            .background(Color.ntfsBadgeBackground)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("settings", isChinese: isChinese))
                    .accessibilityIdentifier("sidebar_settings_button")

                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(6)
                            .background(Color.ntfsBadgeBackground)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("rescan_disks_hint", isChinese: isChinese))
                    .accessibilityIdentifier("sidebar_refresh_button")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.ntfsSecondaryBackground)
        }
    }

    private func sectionHeader(for group: DiskGroup) -> some View {
        HStack {
            Label(group.title, systemImage: group.systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Spacer()
            Text("\(group.partitions.count)")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.ntfsBadgeBackground)
                .clipShape(Capsule())
        }
        .padding(.vertical, 2)
    }
}

/// 监听主窗口侧边栏内的上下方向键，在非文本输入且无模态弹窗时平滑跨分组切换磁盘
private struct SidebarArrowKeyMonitor: NSViewRepresentable {
    let isSearchFocused: Bool
    let onMove: (Int) -> Void

    final class HostWindowObserverView: NSView {
        var onWindowChanged: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChanged?(window)
        }
    }

    func makeNSView(context: Context) -> HostWindowObserverView {
        let view = HostWindowObserverView()
        let coordinator = context.coordinator
        view.onWindowChanged = { [weak coordinator] win in
            coordinator?.hostWindow = win
        }
        return view
    }

    func updateNSView(_ nsView: HostWindowObserverView, context: Context) {
        context.coordinator.isSearchFocused = isSearchFocused
        context.coordinator.onMove = onMove
        context.coordinator.hostWindow = nsView.window
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isSearchFocused: isSearchFocused, onMove: onMove)
    }

    @MainActor
    final class Coordinator {
        weak var hostWindow: NSWindow?
        var isSearchFocused: Bool
        var onMove: (Int) -> Void
        nonisolated(unsafe) private var monitor: Any?

        init(isSearchFocused: Bool, onMove: @escaping (Int) -> Void) {
            self.isSearchFocused = isSearchFocused
            self.onMove = onMove
            self.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            let isDown = event.keyCode == 125 || event.specialKey == .downArrow
            let isUp = event.keyCode == 126 || event.specialKey == .upArrow
            guard isDown || isUp else {
                return event
            }
            guard !isSearchFocused,
                  let window = hostWindow ?? NSApp.keyWindow,
                  window.isVisible,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  (event.window == nil || event.window === window),
                  !(window.firstResponder is NSText),
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            onMove(isDown ? 1 : -1)
            return nil
        }
    }
}
