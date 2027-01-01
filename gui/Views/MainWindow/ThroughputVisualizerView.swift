import SwiftUI
import Combine

/// 实时物理块设备 I/O 读写吞吐速率监控卡片（直接读取 Apple IOKit `IOBlockStorageDriver` 硬件字节计数器）
public struct ThroughputVisualizerView: View {
    public let bsdName: String
    public let isMounted: Bool

    @State private var lastSnapshot: DiskIOStatsSnapshot? = nil
    @State private var readSpeed: Double = 0.0
    @State private var writeSpeed: Double = 0.0
    @State private var isTransferring: Bool = false
    @State private var historyBars: [CGFloat] = Array(repeating: 0.0, count: 12)
    @State private var observedPeakMBps: Double = 10.0
    @ObservedObject private var windowRegistry = MainWindowRegistry.shared

    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(bsdName: String = "", isMounted: Bool = true) {
        self.bsdName = bsdName
        self.isMounted = isMounted
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("io_throughput_title", isChinese: isChinese), systemImage: "waveform.path.ecg")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(isMounted && isTransferring ? Color.ntfsGreen : Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text(isMounted && isTransferring ? L10n.tr("io_transferring", isChinese: isChinese) : L10n.tr("io_idle", isChinese: isChinese))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.ntfsBadgeBackground)
                .clipShape(Capsule())
            }

            HStack(spacing: 16) {
                speedCard(
                    title: isChinese ? "实时读取速率" : "Read Speed",
                    speed: String(format: "%.1f MB/s", isMounted ? readSpeed : 0.0),
                    color: Color.ntfsThroughputRead,
                    icon: "arrow.down.circle.fill"
                )

                speedCard(
                    title: isChinese ? "实时写入速率" : "Write Speed",
                    speed: String(format: "%.1f MB/s", isMounted ? writeSpeed : 0.0),
                    color: Color.ntfsThroughputWrite,
                    icon: "arrow.up.circle.fill"
                )

                Spacer()

                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(0..<historyBars.count, id: \.self) { index in
                        let normalized = isMounted ? historyBars[index] : 0.0
                        RoundedRectangle(cornerRadius: 2)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        index % 2 == 0 ? Color.ntfsThroughputRead : Color.ntfsThroughputWrite,
                                        (index % 2 == 0 ? Color.ntfsThroughputRead : Color.ntfsThroughputWrite).opacity(0.6)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 4.5, height: max(4, normalized * 32))
                            .animation(.easeOut(duration: 0.25), value: historyBars)
                    }
                }
                .frame(height: 38)
                .padding(.horizontal, 10)
                .background(Color.ntfsSecondaryBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.ntfsBorderColor, lineWidth: 1)
                )
            }
        }
        .ntfsCardStyle(cornerRadius: 12, padding: 16)
        .onAppear {
            resetBaseline()
        }
        .onChange(of: bsdName) { _ in
            resetBaseline()
        }
        .onChange(of: isMounted) { _ in
            resetBaseline()
        }
        .onChange(of: windowRegistry.isWindowVisible) { visible in
            if visible {
                resetBaseline()
            }
        }
        .onReceive(timer) { _ in
            guard windowRegistry.isWindowVisible else { return }
            sampleRealHardwareThroughput()
        }
    }

    private func resetBaseline() {
        readSpeed = 0.0
        writeSpeed = 0.0
        isTransferring = false
        historyBars = Array(repeating: 0.0, count: 12)
        observedPeakMBps = 10.0
        lastSnapshot = isMounted ? DiskIOStatsReader.sample(bsdName: bsdName) : nil
    }

    private func sampleRealHardwareThroughput() {
        guard isMounted, !bsdName.isEmpty,
              let current = DiskIOStatsReader.sample(bsdName: bsdName) else {
            readSpeed = 0.0
            writeSpeed = 0.0
            isTransferring = false
            return
        }
        guard let prev = lastSnapshot else {
            lastSnapshot = current
            return
        }
        let rate = DiskIOStatsReader.calculateRate(previous: prev, current: current)
        lastSnapshot = current
        readSpeed = rate.readMBPerSec
        writeSpeed = rate.writeMBPerSec
        isTransferring = rate.isActive

        let total = rate.totalMBPerSec
        if total > observedPeakMBps {
            observedPeakMBps = total
        }
        let ratio = observedPeakMBps > 0 ? min(1.0, total / observedPeakMBps) : 0.0
        historyBars.removeFirst()
        historyBars.append(CGFloat(ratio))
    }

    private func speedCard(title: String, speed: String, color: Color, icon: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundColor(color)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                Text(speed)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.ntfsBorderColor, lineWidth: 1)
        )
    }
}
