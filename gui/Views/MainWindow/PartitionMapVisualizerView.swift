import SwiftUI

/// 物理全盘分区结构分布真实拓扑图（全量依据实际 MBR / GPT / APFS 分区尺寸按比例呈现，无虚构分区）
public struct PartitionMapVisualizerView: View {
    public let partition: DiskPartition
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(partition: DiskPartition) {
        self.partition = partition
    }

    private var effectiveSlices: [PartitionSlice] {
        if !partition.siblingPartitions.isEmpty {
            return partition.siblingPartitions
        }
        return [
            PartitionSlice(
                bsdName: partition.bsdName,
                label: partition.label,
                typeName: partition.fileSystem.rawValue,
                sizeBytes: partition.totalBytes,
                isCurrent: true,
                isSystemReserved: false
            )
        ]
    }

    private var slicesTotalBytes: Int64 {
        effectiveSlices.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    private var diskCapacityBytes: Int64 {
        max(partition.physicalDiskTotalBytes, slicesTotalBytes, 1)
    }

    private var unallocatedBytes: Int64 {
        let diff = diskCapacityBytes - slicesTotalBytes
        return diff > 16 * 1024 * 1024 ? diff : 0
    }

    private var schemeDisplayName: String {
        if !partition.partitionScheme.isEmpty {
            return partition.partitionScheme
        }
        return isChinese ? "标准分区表" : "Partitioned Disk"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("part_map_title", isChinese: isChinese), systemImage: "square.split.2x1.fill")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(schemeDisplayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.ntfsBadgeBackground)
                    .clipShape(Capsule())
            }

            GeometryReader { geo in
                let totalWidth = max(120, geo.size.width)
                let sliceCount = effectiveSlices.count + (unallocatedBytes > 0 ? 1 : 0)
                let spacingWidth = CGFloat(max(0, sliceCount - 1)) * 3.0
                let usableWidth = max(60, totalWidth - spacingWidth)

                HStack(spacing: 3) {
                    ForEach(effectiveSlices) { slice in
                        let fraction = CGFloat(max(0, slice.sizeBytes)) / CGFloat(diskCapacityBytes)
                        let width = max(28, usableWidth * fraction)
                        let sliceColor = color(for: slice)

                        ZStack {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [sliceColor, sliceColor.opacity(0.88)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            if width >= 90 {
                                HStack(spacing: 4) {
                                    if slice.isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 9))
                                            .foregroundColor(.white)
                                    }
                                    Text(slice.label)
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("(\(formatBytes(slice.sizeBytes)))")
                                        .font(.system(size: 9.5))
                                        .foregroundColor(.white.opacity(0.85))
                                }
                                .padding(.horizontal, 6)
                            } else if width >= 40 {
                                Text(slice.isSystemReserved ? "EFI" : slice.typeName)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: width)
                        .overlay(
                            Rectangle()
                                .stroke(slice.isCurrent ? Color.white.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                    }

                    if unallocatedBytes > 0 {
                        Rectangle()
                            .fill(Color.ntfsCapacityFree)
                            .frame(maxWidth: .infinity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.ntfsBorderColor, lineWidth: 1)
                )
            }
            .frame(height: 28)

            // 真实切片图例说明
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(effectiveSlices) { slice in
                        legendItem(
                            title: "\(slice.label) (\(slice.typeName) · \(formatBytes(slice.sizeBytes)))",
                            color: color(for: slice)
                        )
                    }
                    if unallocatedBytes > 0 {
                        legendItem(
                            title: "\(L10n.tr("part_type_unallocated", isChinese: isChinese)) (\(formatBytes(unallocatedBytes)))",
                            color: Color.ntfsCapacityFree
                        )
                    }
                }
            }
            .padding(.top, 2)
        }
        .ntfsCardStyle(cornerRadius: 12, padding: 16)
    }

    private func color(for slice: PartitionSlice) -> Color {
        if slice.isSystemReserved {
            return Color.ntfsPartitionEFI
        }
        if slice.isCurrent {
            return partition.fileSystem.isNTFS ? Color.ntfsPartitionNTFS : Color.ntfsPurple
        }
        return Color.secondary.opacity(0.55)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func legendItem(title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }
}
