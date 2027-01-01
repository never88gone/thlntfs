import XCTest
@testable import THLNTFS

final class AppConstantsTests: XCTestCase {
    func testBundleIdentifiers() {
        XCTAssertEqual(AppConstants.mainAppBundleId, "com.never88gone.thlntfs")
        XCTAssertEqual(AppConstants.extensionBundleId, "com.never88gone.thlntfs.filesystem")
    }

    func testOfficialContactInfo() {
        XCTAssertEqual(AppConstants.officialWebsiteURL, "https://www.thltv.com/")
        XCTAssertEqual(AppConstants.supportEmail, "support@thltv.com")
        XCTAssertEqual(AppConstants.supportMailtoURL, "mailto:support@thltv.com")
        XCTAssertEqual(AppConstants.telegramChannelURL, "https://t.me/tanghulutvos")
        XCTAssertNotNil(URL(string: AppConstants.officialWebsiteURL))
        XCTAssertNotNil(URL(string: AppConstants.supportMailtoURL))
        XCTAssertNotNil(URL(string: AppConstants.telegramChannelURL))
    }

    func testMinimumSystemVersionMatchesBundleAndExtension() throws {
        XCTAssertEqual(AppConstants.minimumMacOSVersion, "15.4")
        let appMin = Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String
        XCTAssertEqual(appMin, AppConstants.minimumMacOSVersion)

        let extInfoURL = try XCTUnwrap(
            Bundle.main.builtInPlugInsURL?
                .deletingLastPathComponent()
                .appendingPathComponent("Extensions/THLNTFSFileSystem.appex/Contents/Info.plist")
        )
        let data = try Data(contentsOf: extInfoURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["LSMinimumSystemVersion"] as? String, AppConstants.minimumMacOSVersion)
    }

    func testValidateDeviceAcceptsValidBSDNames() {
        XCTAssertTrue(AppConstants.validateDevice("disk4s1"))
        XCTAssertTrue(AppConstants.validateDevice("disk12s2"))
        XCTAssertFalse(AppConstants.validateDevice("disk0"))
        XCTAssertFalse(AppConstants.validateDevice("disk12"))
        XCTAssertFalse(AppConstants.validateDevice("disk4;rm -rf /"))
        XCTAssertFalse(AppConstants.validateDevice("../disk4"))
        XCTAssertFalse(AppConstants.validateDevice("sda1"))
    }
}

final class SettingsAndL10nTests: XCTestCase {
    @MainActor
    func testSettingsPersistenceIsolatedDefaults() throws {
        let suiteName = "com.never88gone.thlntfs.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.autoMountNewDrives, true)
        XCTAssertEqual(settings.notificationsEnabled, true)
        XCTAssertEqual(settings.openFinderOnMount, true)

        settings.openFinderOnMount = false
        let reloaded = Settings(defaults: defaults)
        XCTAssertEqual(reloaded.openFinderOnMount, false)
    }

    func testLocalizationKeysPresent() {
        XCTAssertFalse(L10n.tr("fskit_setup_title", isChinese: true).isEmpty)
        XCTAssertFalse(L10n.tr("fskit_setup_title", isChinese: false).isEmpty)
        XCTAssertNotEqual(L10n.tr("notify_update_title", isChinese: true), "notify_update_title")
        XCTAssertNotEqual(L10n.tr("notify_update_title", isChinese: false), "notify_update_title")
        XCTAssertNotEqual(L10n.tr("notify_update_body", isChinese: true), "notify_update_body")
        XCTAssertNotEqual(L10n.tr("notify_update_body", isChinese: false), "notify_update_body")
    }

    func testNTFSVolumeLabelValidation() {
        XCTAssertNil(DiskPartition.validateNTFSVolumeLabel("Win10_备份", isChinese: true))
        XCTAssertNil(DiskPartition.validateNTFSVolumeLabel(String(repeating: "A", count: 32), isChinese: false))
        XCTAssertNotNil(DiskPartition.validateNTFSVolumeLabel("   ", isChinese: true))
        XCTAssertNotNil(DiskPartition.validateNTFSVolumeLabel(String(repeating: "A", count: 33), isChinese: true))
        for bad in ["a/b", "a\\b", "a:b", "a*b", "a?b", "a\"b", "a<b", "a>b", "a|b"] {
            XCTAssertNotNil(DiskPartition.validateNTFSVolumeLabel(bad, isChinese: false), "Expected failure for \(bad)")
        }
    }

    func testTooltipCopyIsBilingualAndFreeOfLegacyV1Terms() {
        for control in TooltipCopy.Control.allCases {
            let zh = TooltipCopy.text(for: control, isChinese: true)
            let en = TooltipCopy.text(for: control, isChinese: false)
            XCTAssertFalse(zh.isEmpty)
            XCTAssertFalse(en.isEmpty)
            XCTAssertNotEqual(zh, en)
            XCTAssertFalse(en.localizedCaseInsensitiveContains("microVM"))
            XCTAssertFalse(en.localizedCaseInsensitiveContains("private network"))
            XCTAssertFalse(en.localizedCaseInsensitiveContains("NFS"))
        }
    }

    func testBookmarkKeysIsolateByVolumeUUID() {
        let keyA = DiskOperationController.primaryBookmarkKey(mountPoint: "/Volumes/Win10", uuid: "UUID-AAAA")
        let keyB = DiskOperationController.primaryBookmarkKey(mountPoint: "/Volumes/Win10", uuid: "UUID-BBBB")
        XCTAssertNotEqual(keyA, keyB)
        let lookup = DiskOperationController.bookmarkLookupKeys(mountPoint: "/Volumes/Win10", uuid: "UUID-AAAA")
        XCTAssertEqual(lookup, [keyA, "thlntfs.bookmark./Volumes/Win10"])
    }
}

private final class MemoryBlockDevice {
    var buffer: [UInt8]

    init(sizeBytes: Int) {
        self.buffer = [UInt8](repeating: 0, count: sizeBytes)
    }
}

private let memRead: thlntfs_read_fn = { ctx, offset, dst, len in
    guard let ctx, let dst else { return -1 }
    let dev = Unmanaged<MemoryBlockDevice>.fromOpaque(ctx).takeUnretainedValue()
    let start = Int(offset)
    let end = start + len
    guard start >= 0, end <= dev.buffer.count else { return -1 }
    dev.buffer.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        memcpy(dst, base.advanced(by: start), len)
    }
    return 0
}

private let memWrite: thlntfs_write_fn = { ctx, offset, src, len in
    guard let ctx, let src else { return -1 }
    let dev = Unmanaged<MemoryBlockDevice>.fromOpaque(ctx).takeUnretainedValue()
    let start = Int(offset)
    let end = start + len
    guard start >= 0, end <= dev.buffer.count else { return -1 }
    dev.buffer.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return }
        memcpy(base.advanced(by: start), src, len)
    }
    return 0
}

private let memFlush: thlntfs_flush_fn = { _ in 0 }

final class RustEngineABITests: XCTestCase {
    func testMkfsProbeMountReadWriteSyncAndFsck() throws {
        let size = 16 * 1024 * 1024
        let memDev = MemoryBlockDevice(sizeBytes: size)
        let unmanaged = Unmanaged.passUnretained(memDev)

        var cfg = thlntfs_blockdev_cfg_t(
            read: memRead,
            write: memWrite,
            flush: memFlush,
            ctx: unmanaged.toOpaque(),
            size_bytes: UInt64(size),
            block_size: 4096
        )

        // 1. Format in-memory volume as NTFS
        let mkfsRc = "THLNTFSTEST".withCString { labelPtr in
            thlntfs_mkfs(&cfg, 4096, labelPtr)
        }
        XCTAssertEqual(mkfsRc, 0, "mkfs failed: \(String(cString: thlntfs_last_error()))")

        // 2. Probe formatted NTFS volume
        var probeInfo = thlntfs_probe_info_t()
        XCTAssertEqual(thlntfs_probe(&cfg, &probeInfo), 0)
        XCTAssertEqual(probeInfo.cluster_size, 4096)
        let probeLabel = withUnsafeBytes(of: probeInfo.volume_name) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        XCTAssertEqual(probeLabel, "THLNTFSTEST")

        // 3. Mount read-write
        guard let vol = thlntfs_volume_mount(&cfg, false, true) else {
            XCTFail("mount failed: \(String(cString: thlntfs_last_error()))")
            return
        }
        defer { thlntfs_volume_unmount(vol) }
        XCTAssertFalse(thlntfs_volume_is_readonly(vol))

        // 4. Create file and write payload
        var createdAttr = thlntfs_attr_t()
        let createRc = "/".withCString { parentPtr in
            "hello.txt".withCString { namePtr in
                thlntfs_create_item(vol, parentPtr, namePtr, false, &createdAttr)
            }
        }
        XCTAssertGreaterThanOrEqual(createRc, 0)

        let payload = Array("Hello THLNTFS 2.0 FSKit + Rust!".utf8)
        let written = payload.withUnsafeBytes { raw in
            "/hello.txt".withCString { pathPtr in
                thlntfs_pwrite_path(
                    vol,
                    pathPtr,
                    0,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    UInt64(payload.count)
                )
            }
        }
        XCTAssertEqual(written, Int64(payload.count))
        XCTAssertEqual(thlntfs_volume_sync(vol), 0)

        // 5. Lookup and read back
        var dirent = thlntfs_dirent_t()
        var statAttr = thlntfs_attr_t()
        let lookupRc = "hello.txt".withCString { namePtr in
            thlntfs_lookup_in_dir(vol, THLNTFS_ROOT_RECORD, namePtr, &dirent, &statAttr)
        }
        XCTAssertEqual(lookupRc, 0)
        XCTAssertEqual(statAttr.size, UInt64(payload.count))

        var readBuf = [UInt8](repeating: 0, count: payload.count)
        let readLen = readBuf.withUnsafeMutableBytes { raw in
            thlntfs_read_record(
                vol,
                statAttr.record_number,
                0,
                raw.bindMemory(to: UInt8.self).baseAddress,
                UInt64(payload.count)
            )
        }
        XCTAssertEqual(readLen, Int64(payload.count))
        XCTAssertEqual(readBuf, payload)

        // 6. Rename volume label via C ABI and verify probe reflects it
        let renameVolRc = "NEWLABEL".withCString { newPtr in
            thlntfs_set_volume_label(vol, newPtr)
        }
        XCTAssertEqual(renameVolRc, 0)
        var renamedProbe = thlntfs_probe_info_t()
        XCTAssertEqual(thlntfs_probe(&cfg, &renamedProbe), 0)
        let updatedLabel = withUnsafeBytes(of: renamedProbe.volume_name) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        XCTAssertEqual(updatedLabel, "NEWLABEL")

        // 7. Create directory and file inside directory, then verify writable 0755 mode
        var dirAttr = thlntfs_attr_t()
        let mkdirRc = "/".withCString { parentPtr in
            "Docs".withCString { namePtr in
                thlntfs_create_item(vol, parentPtr, namePtr, true, &dirAttr)
            }
        }
        XCTAssertGreaterThanOrEqual(mkdirRc, 0)
        XCTAssertEqual(dirAttr.mode & 0o700, 0o700)

        // 8. Verify volume via fsck
        var dirtyCleared: UInt8 = 0
        XCTAssertEqual(thlntfs_fsck(&cfg, true, &dirtyCleared), 0)
    }

    func testSymlinkHardlinkAndCrossDirMoveViaCABI() throws {
        let size = 16 * 1024 * 1024
        let memDev = MemoryBlockDevice(sizeBytes: size)
        let unmanaged = Unmanaged.passUnretained(memDev)

        var cfg = thlntfs_blockdev_cfg_t(
            read: memRead,
            write: memWrite,
            flush: memFlush,
            ctx: unmanaged.toOpaque(),
            size_bytes: UInt64(size),
            block_size: 4096
        )

        XCTAssertEqual("CABINEW".withCString { thlntfs_mkfs(&cfg, 4096, $0) }, 0)
        guard let vol = thlntfs_volume_mount(&cfg, false, true) else {
            XCTFail("mount failed: \(String(cString: thlntfs_last_error()))")
            return
        }
        defer { thlntfs_volume_unmount(vol) }

        // 创建 /dirA 与 /dirB
        var dirAttr = thlntfs_attr_t()
        XCTAssertGreaterThan(
            "/".withCString { p in "dirA".withCString { n in thlntfs_create_item(vol, p, n, true, &dirAttr) } },
            5
        )
        XCTAssertGreaterThan(
            "/".withCString { p in "dirB".withCString { n in thlntfs_create_item(vol, p, n, true, &dirAttr) } },
            5
        )

        // 创建符号链接 /sym -> dirA/origin.txt 并验证按 record 读取及斜杠规范化
        var symAttr = thlntfs_attr_t()
        let symRec = "/".withCString { p in
            "sym".withCString { n in
                "dirA/origin.txt".withCString { t in
                    thlntfs_create_symlink(vol, p, n, t, &symAttr)
                }
            }
        }
        XCTAssertGreaterThan(symRec, 5)
        XCTAssertEqual(symAttr.file_type, UInt8(THLNTFS_FT_SYMLINK.rawValue))
        XCTAssertEqual(symAttr.size, UInt64("dirA/origin.txt".utf8.count))

        var linkBuf = [CChar](repeating: 0, count: 512)
        let readlinkLen = thlntfs_readlink_record(vol, UInt64(symRec), nil, &linkBuf, linkBuf.count)
        XCTAssertGreaterThan(readlinkLen, 0)
        XCTAssertEqual(String(cString: linkBuf), "dirA/origin.txt")

        // 创建 /dirA/origin.txt 并通过 thlntfs_pwrite_record 写入数据
        var fileAttr = thlntfs_attr_t()
        let fileRec = "/dirA".withCString { p in
            "origin.txt".withCString { n in
                thlntfs_create_item(vol, p, n, false, &fileAttr)
            }
        }
        XCTAssertGreaterThan(fileRec, 5)

        let bytes = Array("Swift-CABI-Payload".utf8)
        let wrote = bytes.withUnsafeBytes { raw in
            "/dirA/origin.txt".withCString { fp in
                thlntfs_pwrite_record(vol, UInt64(fileRec), fp, 0, raw.bindMemory(to: UInt8.self).baseAddress, UInt64(bytes.count))
            }
        }
        XCTAssertEqual(wrote, Int64(bytes.count))

        // 建立硬链接 /dirB/alias.txt 并校验 link_count == 2
        var linkAttr = thlntfs_attr_t()
        let linkRec = "/dirA/origin.txt".withCString { ep in
            "/dirB".withCString { dp in
                "alias.txt".withCString { dn in
                    thlntfs_create_link(vol, UInt64(fileRec), ep, dp, dn, &linkAttr)
                }
            }
        }
        XCTAssertEqual(linkRec, fileRec)
        XCTAssertEqual(linkAttr.link_count, 2)

        // 跨目录移动 /dirA/origin.txt -> /dirB/moved.txt
        let mvRc = "/dirA/origin.txt".withCString { oldP in
            "/dirB".withCString { dstP in
                "moved.txt".withCString { newN in
                    thlntfs_move_item(vol, oldP, dstP, newN, false)
                }
            }
        }
        XCTAssertEqual(mvRc, 0)
    }
}

final class UnifiedConfigAndVersionTests: XCTestCase {
    func testBundleReadsUnifiedNameVersionAndNineDigitBuildNumber() {
        let pv = ProductVersion.current()
        XCTAssertEqual(pv.release, "1.0.0")
        XCTAssertNotNil(pv.build.range(of: #"^\d{9}$"#, options: .regularExpression), "Unexpected build number: \(pv.build)")
        XCTAssertEqual(L10n.appName(isChinese: true), Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
    }

    func testEmbeddedExtensionHasHigherProbePriorityThanAppleReadOnlyNTFS() throws {
        let extURL = Bundle.main.builtInPlugInsURL?
            .deletingLastPathComponent()
            .appendingPathComponent("Extensions/THLNTFSFileSystem.appex/Contents/Info.plist")
        let plistURL = try XCTUnwrap(extURL)
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let attrs = try XCTUnwrap(plist["EXAppExtensionAttributes"] as? [String: Any])
        let mediaTypes = try XCTUnwrap(attrs["FSMediaTypes"] as? [String: [String: Any]])
        let winOrder = try XCTUnwrap(mediaTypes["Windows_NTFS"]?["FSProbeOrder"] as? Int)
        let gptOrder = try XCTUnwrap(mediaTypes["EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"]?["FSProbeOrder"] as? Int)
        XCTAssertLessThan(winOrder, 1000)
        XCTAssertLessThan(gptOrder, 2000)

        let formatSyntax = try XCTUnwrap(attrs["FSFormatOptionSyntax"] as? [String: String])
        XCTAssertTrue(formatSyntax["shortOptions"]?.contains("v:") == true)
        XCTAssertTrue(formatSyntax["shortOptions"]?.contains("c:") == true)
    }

    func testNTFSDetectionDistinguishesTHLNTFSFromExFAT() {
        let thlntfsDiskutilMistypedAsExFAT: [String: Any] = [
            "FilesystemName": "ExFAT",
            "Content": "Windows_NTFS"
        ]
        XCTAssertTrue(SystemDiskScanner.isNTFS(diskutilInfo: thlntfsDiskutilMistypedAsExFAT, statfsType: "thlntfs"))
        XCTAssertFalse(SystemDiskScanner.isNTFS(diskutilInfo: thlntfsDiskutilMistypedAsExFAT, statfsType: "exfat"))
        XCTAssertFalse(SystemDiskScanner.isNTFS(diskutilInfo: thlntfsDiskutilMistypedAsExFAT, statfsType: nil))
    }

    func testRealIOKitThroughputCalculation() {
        let prev = DiskIOStatsSnapshot(bsdName: "disk76", bytesRead: 10_485_760, bytesWritten: 5_242_880, timestamp: 100.0)
        let idle = DiskIOStatsSnapshot(bsdName: "disk76", bytesRead: 10_485_760, bytesWritten: 5_242_880, timestamp: 101.0)
        let idleRate = DiskIOStatsReader.calculateRate(previous: prev, current: idle)
        XCTAssertEqual(idleRate.readMBPerSec, 0.0, accuracy: 0.0001)
        XCTAssertEqual(idleRate.writeMBPerSec, 0.0, accuracy: 0.0001)
        XCTAssertFalse(idleRate.isActive)

        let active = DiskIOStatsSnapshot(bsdName: "disk76", bytesRead: 31_457_280, bytesWritten: 15_728_640, timestamp: 102.0)
        let activeRate = DiskIOStatsReader.calculateRate(previous: prev, current: active)
        XCTAssertEqual(activeRate.readMBPerSec, 10.0, accuracy: 0.01)
        XCTAssertEqual(activeRate.writeMBPerSec, 5.0, accuracy: 0.01)
        XCTAssertTrue(activeRate.isActive)
        XCTAssertEqual(DiskIOStatsReader.candidateBSDNames(for: "disk76s1"), ["disk76s1", "disk76"])
    }

    func testNativeScanReportsRealInternalDiskWithoutMocks() throws {
        let parts = SystemDiskScanner.performNativeScan()
        let root = try XCTUnwrap(parts.first(where: { $0.isInternal }))
        XCTAssertEqual(root.mountPoint, "/")
        XCTAssertGreaterThan(root.totalBytes, 0)
        XCTAssertNotEqual(root.uuid, "INTERNAL-SYSTEM-ROOT")
        XCTAssertNotEqual(root.uuid, "4A09-91B2-CC41-9981")
        XCTAssertFalse(root.siblingPartitions.isEmpty)
        XCTAssertNotNil(DiskIOStatsReader.sample(bsdName: root.bsdName))
    }

    func testPrivacyManifestEmbeddedInAppAndExtension() throws {
        let appPrivacy = Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
        XCTAssertNotNil(appPrivacy)
        let extPrivacy = Bundle.main.builtInPlugInsURL?
            .deletingLastPathComponent()
            .appendingPathComponent("Extensions/THLNTFSFileSystem.appex/Contents/Resources/PrivacyInfo.xcprivacy")
        let extURL = try XCTUnwrap(extPrivacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extURL.path))
    }

    @MainActor
    func testAutoMountBaselineDoesNotOpenFinderOnFirstScanAndRespectsToggle() {
        final class SpyWorkspace: WorkspaceOpening {
            var openedPaths: [String] = []
            func openPathInFinder(_ path: String) -> Bool {
                openedPaths.append(path)
                return true
            }
        }

        let spy = SpyWorkspace()
        let opener = FinderOpener(workspace: spy)
        let manager = AutoMountManager(isAutoMountEnabled: true)

        let existingDrive = Drive(
            identifier: "disk76s1",
            fsType: "thlntfs",
            label: "Win10",
            size: "62 GB",
            mountPoint: "/Volumes/Win10"
        )

        // 首轮扫描仅建立已挂载基准，不自动弹窗或打开访达
        manager.handleDiscoveredDrives(
            drives: [existingDrive],
            openFinderOnMount: true,
            notificationsEnabled: false,
            finderOpener: opener
        )
        XCTAssertTrue(spy.openedPaths.isEmpty)

        let newlyArrived = Drive(
            identifier: "disk99s1",
            fsType: "thlntfs",
            label: "NewNTFS",
            size: "128 GB",
            mountPoint: "/Volumes/NewNTFS"
        )

        // 关闭自动触发开关时，新盘到达不自动打开访达
        manager.isAutoMountEnabled = false
        manager.handleDiscoveredDrives(
            drives: [existingDrive, newlyArrived],
            openFinderOnMount: true,
            notificationsEnabled: false,
            finderOpener: opener
        )
        XCTAssertTrue(spy.openedPaths.isEmpty)

        // 将 disk99s1 移除后再开启开关并接入，应精确触发一次访达打开
        manager.handleDiscoveredDrives(
            drives: [existingDrive],
            openFinderOnMount: true,
            notificationsEnabled: false,
            finderOpener: opener
        )
        manager.isAutoMountEnabled = true
        manager.handleDiscoveredDrives(
            drives: [existingDrive, newlyArrived],
            openFinderOnMount: true,
            notificationsEnabled: false,
            finderOpener: opener
        )
        XCTAssertEqual(spy.openedPaths, ["/Volumes/NewNTFS"])

        // 连续扫描同一已处理卷不再重复触发
        manager.handleDiscoveredDrives(
            drives: [existingDrive, newlyArrived],
            openFinderOnMount: true,
            notificationsEnabled: false,
            finderOpener: opener
        )
        XCTAssertEqual(spy.openedPaths, ["/Volumes/NewNTFS"])
    }

    func testExternalWin10DiskAndDrivesMatchRealHardwareWhenAttached() throws {
        let partitions = SystemDiskScanner.performNativeScan()
        XCTAssertFalse(partitions.isEmpty)

        if let win10 = partitions.first(where: { $0.mountPoint == "/Volumes/Win10" }) {
            XCTAssertFalse(win10.isInternal)
            XCTAssertEqual(win10.fileSystem, .ntfs)
            XCTAssertTrue(win10.isMounted)
            XCTAssertFalse(win10.isReadOnly)
            XCTAssertFalse(win10.mountedByAppleReadOnlyNTFS)
            XCTAssertEqual(win10.partitionScheme, "MBR (FDisk)")
            XCTAssertGreaterThan(win10.totalBytes, 20_000_000_000)
            XCTAssertFalse(win10.siblingPartitions.isEmpty)

            let sample = DiskIOStatsReader.sample(bsdName: win10.bsdName)
            XCTAssertNotNil(sample)
        }
    }
}
