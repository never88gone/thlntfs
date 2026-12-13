import Foundation
import IOKit

/// 物理块设备累计 I/O 字节快照
public struct DiskIOStatsSnapshot: Equatable, Sendable {
    public let bsdName: String
    public let bytesRead: UInt64
    public let bytesWritten: UInt64
    public let timestamp: TimeInterval

    public init(bsdName: String, bytesRead: UInt64, bytesWritten: UInt64, timestamp: TimeInterval) {
        self.bsdName = bsdName
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
        self.timestamp = timestamp
    }
}

/// 真实硬件吞吐率读数（MB/s）
public struct DiskThroughputRate: Equatable, Sendable {
    public let readMBPerSec: Double
    public let writeMBPerSec: Double

    public var totalMBPerSec: Double {
        readMBPerSec + writeMBPerSec
    }

    public var isActive: Bool {
        totalMBPerSec >= 0.05
    }
}

/// 通过 Apple IOKit (`IOBlockStorageDriver` Statistics) 在 App Sandbox 下安全读取真实物理块设备读写吞吐率
public enum DiskIOStatsReader {
    /// 读取指定 BSD 分区或整盘（例如 `disk76s1` 或 `disk3s3s1`）所属 `IOBlockStorageDriver` 的累计读写字节数
    public static func sample(bsdName: String, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> DiskIOStatsSnapshot? {
        let candidates = candidateBSDNames(for: bsdName)
        for name in candidates {
            if let pair = queryDriverBytes(bsdName: name) {
                return DiskIOStatsSnapshot(
                    bsdName: name,
                    bytesRead: pair.read,
                    bytesWritten: pair.write,
                    timestamp: now
                )
            }
        }
        return nil
    }

    /// 计算两次硬件采样之间的真实读/写吞吐速率（MB/s，按 1024*1024 换算）
    public static func calculateRate(previous: DiskIOStatsSnapshot, current: DiskIOStatsSnapshot) -> DiskThroughputRate {
        let elapsed = current.timestamp - previous.timestamp
        guard elapsed > 0.05 else {
            return DiskThroughputRate(readMBPerSec: 0, writeMBPerSec: 0)
        }
        let deltaRead = current.bytesRead >= previous.bytesRead ? (current.bytesRead - previous.bytesRead) : 0
        let deltaWrite = current.bytesWritten >= previous.bytesWritten ? (current.bytesWritten - previous.bytesWritten) : 0
        let bytesPerMB = 1_048_576.0
        return DiskThroughputRate(
            readMBPerSec: Double(deltaRead) / bytesPerMB / elapsed,
            writeMBPerSec: Double(deltaWrite) / bytesPerMB / elapsed
        )
    }

    /// 提取从分区号回溯至整盘号的候选 BSD 名称（例如 `disk3s3s1` -> `["disk3s3s1", "disk3s3", "disk3"]`）
    public static func candidateBSDNames(for rawBSD: String) -> [String] {
        let trimmed = rawBSD.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var list = [trimmed]
        if let range = trimmed.range(of: #"^(disk[0-9]+)"#, options: .regularExpression) {
            let whole = String(trimmed[range])
            if whole != trimmed {
                list.append(whole)
            }
        }
        return list
    }

    private static func queryDriverBytes(bsdName: String) -> (read: UInt64, write: UInt64)? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else {
            return nil
        }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }

        var current = media
        IOObjectRetain(current)
        for _ in 0..<10 {
            if IOObjectConformsTo(current, "IOBlockStorageDriver") != 0,
               let cfProps = IORegistryEntryCreateCFProperty(current, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let props = cfProps as? [String: Any] {
                let readBytes = (props["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                let writeBytes = (props["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
                IOObjectRelease(current)
                return (readBytes, writeBytes)
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard kr == KERN_SUCCESS, parent != 0 else {
                break
            }
            current = parent
        }
        return nil
    }
}
