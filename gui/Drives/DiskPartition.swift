import Foundation

/// 所属物理磁盘上的真实分区切片，供物理布局拓扑视图渲染真实比例
public struct PartitionSlice: Identifiable, Hashable, Sendable {
    public let id: String
    public let bsdName: String
    public let label: String
    public let typeName: String
    public let sizeBytes: Int64
    public let isCurrent: Bool
    public let isSystemReserved: Bool

    public init(
        id: String? = nil,
        bsdName: String,
        label: String,
        typeName: String,
        sizeBytes: Int64,
        isCurrent: Bool,
        isSystemReserved: Bool = false
    ) {
        self.id = id ?? bsdName
        self.bsdName = bsdName
        self.label = label
        self.typeName = typeName
        self.sizeBytes = sizeBytes
        self.isCurrent = isCurrent
        self.isSystemReserved = isSystemReserved
    }
}

/// 统一的磁盘分区/卷模型，全部字段均源自真实物理设备探测
public struct DiskPartition: Identifiable, Hashable, Sendable {
    public let id: String
    public var bsdName: String
    public var label: String
    public var fileSystem: FileSystemType
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var mountPoint: String?
    public var isMounted: Bool
    public var isReadOnly: Bool
    public var isDirty: Bool
    public var busProtocol: BusProtocol
    public var uuid: String
    public var isInternal: Bool
    public var spotlightDisabled: Bool
    public var partitionScheme: String
    public var physicalDiskTotalBytes: Int64
    public var siblingPartitions: [PartitionSlice]
    public var deviceModel: String
    public var mountedByAppleReadOnlyNTFS: Bool

    public enum FileSystemType: String, Sendable, CaseIterable {
        case ntfs = "NTFS"
        case apfs = "APFS"
        case exfat = "exFAT"
        case fat32 = "FAT32"
        case hfsPlus = "Mac OS Extended (HFS+)"
        case unknown = "Unknown"

        public var isNTFS: Bool {
            self == .ntfs
        }
    }

    public enum BusProtocol: String, Sendable {
        case usb = "USB"
        case thunderbolt = "Thunderbolt"
        case pcie = "PCI-Express"
        case nvme = "NVMe"
        case appleFabric = "Apple Fabric"
        case virtual = "Virtual"
        case unknown = "External"
    }

    public var usedBytes: Int64 {
        max(0, totalBytes - freeBytes)
    }

    public var usagePercentage: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes)
    }

    public var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    public var formattedUsed: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }

    public var formattedFree: String {
        ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
    }

    /// 校验 NTFS 卷标是否满足长度（<= 32 字符）及禁止字符规则；合法返回 `nil`，否则返回本地化错误提示
    public static func validateNTFSVolumeLabel(_ rawLabel: String, isChinese: Bool? = nil) -> String? {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return L10n.text("卷标名称不能为空", en: "Volume label cannot be empty.", isChinese: isChinese)
        }
        if trimmed.count > 32 {
            return L10n.text(
                "NTFS 卷标长度不能超过 32 个字符（当前 \(trimmed.count) 个）",
                en: "NTFS volume label must be 32 characters or fewer (currently \(trimmed.count)).",
                isChinese: isChinese
            )
        }
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        if trimmed.rangeOfCharacter(from: forbidden) != nil {
            return L10n.text(
                "卷标不能包含 \\ / : * ? \" < > | 或控制字符",
                en: "Label cannot contain \\ / : * ? \" < > | or control characters.",
                isChinese: isChinese
            )
        }
        return nil
    }

    public init(
        id: String = UUID().uuidString,
        bsdName: String,
        label: String,
        fileSystem: FileSystemType = .ntfs,
        totalBytes: Int64 = 0,
        freeBytes: Int64 = 0,
        mountPoint: String? = nil,
        isMounted: Bool = false,
        isReadOnly: Bool = false,
        isDirty: Bool = false,
        busProtocol: BusProtocol = .usb,
        uuid: String = "",
        isInternal: Bool = false,
        spotlightDisabled: Bool = false,
        partitionScheme: String = "",
        physicalDiskTotalBytes: Int64 = 0,
        siblingPartitions: [PartitionSlice] = [],
        deviceModel: String = "",
        mountedByAppleReadOnlyNTFS: Bool = false
    ) {
        self.id = id
        self.bsdName = bsdName
        self.label = label.isEmpty ? bsdName : label
        self.fileSystem = fileSystem
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.mountPoint = mountPoint
        self.isMounted = isMounted
        self.isReadOnly = isReadOnly
        self.isDirty = isDirty
        self.busProtocol = busProtocol
        self.uuid = uuid
        self.isInternal = isInternal
        self.spotlightDisabled = spotlightDisabled
        self.partitionScheme = partitionScheme
        self.physicalDiskTotalBytes = physicalDiskTotalBytes > 0 ? physicalDiskTotalBytes : totalBytes
        self.siblingPartitions = siblingPartitions
        self.deviceModel = deviceModel
        self.mountedByAppleReadOnlyNTFS = mountedByAppleReadOnlyNTFS
    }
}
