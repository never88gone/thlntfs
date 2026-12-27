import SwiftUI

/// 主窗口左侧边栏，支持磁盘分组展示、搜索过滤与刷新
public struct SidebarView: View {
    @Binding public var selectedPartitionId: String?
    public var partitions: [DiskPartition]
    public var isExtensionEnabled: Bool
    public var onRefresh: () -> Void
    public var onOpenContact: () -> Void
    public var onOpenSettings: () -> Void

    @State private var searchText: String = ""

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
                if !searchText.isEmpty {
                    Button(action: { searchText = "" }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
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

            // 分组列表（使用自定义 SidebarDiskRow 选中背景，禁用系统 List 默认高亮黑框）
            List {
                ForEach(groups) { group in
                    Section(header: sectionHeader(for: group)) {
                        ForEach(group.partitions) { partition in
                            SidebarDiskRow(
                                partition: partition,
                                isSelected: selectedPartitionId == partition.id
                            )
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                            .listRowSeparator(.hidden)
                            .onTapGesture {
                                selectedPartitionId = partition.id
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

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
