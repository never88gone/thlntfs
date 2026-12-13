import Foundation
import FSKit

/// FSKit ExtensionKit 入口点
@main
struct THLNTFSExtension: UnaryFileSystemExtension {
    let fileSystem = NTFSFileSystem()
}

/// THLNTFS 文件系统主控制器（实现资源探测、加载/卸载及卷检查/格式化）
@objc(THLNTFSFileSystem)
final class NTFSFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations, FSManageableResourceMaintenanceOperations {
    private var currentBlockDevice: FSBlockDeviceResource?

    func probeResource(resource: FSResource, replyHandler: @escaping (FSProbeResult?, (any Error)?) -> Void) {
        guard let blockDevice = resource as? FSBlockDeviceResource else {
            replyHandler(.notRecognized, nil)
            return
        }
        let adapter = BlockDeviceIO(resource: blockDevice)
        do {
            let info = try RustNTFSBridge.probe(device: adapter)
            let name = RustNTFSBridge.extractCString(info.volume_name)
            let displayName = name.isEmpty ? "NTFS" : name
            let uuid = RustNTFSBridge.uuid(fromSerial: info.serial_number)
            let containerID = FSContainerIdentifier(uuid: uuid)
            replyHandler(.usable(name: displayName, containerID: containerID), nil)
        } catch {
            replyHandler(.notRecognized, nil)
        }
    }

    func loadResource(resource: FSResource, options: FSTaskOptions, replyHandler: @escaping (FSVolume?, (any Error)?) -> Void) {
        guard let blockDevice = resource as? FSBlockDeviceResource else {
            replyHandler(nil, NSError(domain: FSKitErrorDomain, code: FSError.Code.resourceUnrecognized.rawValue))
            return
        }
        let adapter = BlockDeviceIO(resource: blockDevice)
        let readOnly = options.taskOptions.contains("--rdonly") || options.taskOptions.contains("-r") || !blockDevice.isWritable

        do {
            let info = try RustNTFSBridge.probe(device: adapter)
            let name = RustNTFSBridge.extractCString(info.volume_name)
            let displayName = name.isEmpty ? "NTFS" : name
            let uuid = RustNTFSBridge.uuid(fromSerial: info.serial_number)
            let volumeID = FSVolume.Identifier(uuid: uuid)

            let volume = NTFSVolume(
                volumeID: volumeID,
                volumeName: FSFileName(string: displayName),
                device: adapter,
                readOnly: readOnly
            )
            currentBlockDevice = blockDevice
            containerStatus = .ready
            replyHandler(volume, nil)
        } catch {
            // 允许在尚未格式化或需要修复的设备进入维护阶段（供 newfs_fskit / fsck_fskit 调用 startFormat/startCheck）
            let placeholder = NTFSVolume(
                volumeID: FSVolume.Identifier(uuid: UUID()),
                volumeName: FSFileName(string: "NTFS"),
                device: adapter,
                readOnly: readOnly,
                requireFormattedOnActivate: true
            )
            currentBlockDevice = blockDevice
            containerStatus = .ready
            replyHandler(placeholder, nil)
        }
    }

    func unloadResource(resource: FSResource, options: FSTaskOptions, replyHandler: @escaping ((any Error)?) -> Void) {
        currentBlockDevice = nil
        containerStatus = .notReady(status: NSError(domain: NSPOSIXErrorDomain, code: 0))
        replyHandler(nil)
    }

    // MARK: - FSManageableResourceMaintenanceOperations

    func startCheck(task: FSTask, options: FSTaskOptions) throws -> Progress {
        guard let blockDevice = currentBlockDevice else {
            throw NSError(domain: FSKitErrorDomain, code: FSError.Code.resourceUnrecognized.rawValue)
        }
        let progress = Progress(totalUnitCount: 100)
        let adapter = BlockDeviceIO(resource: blockDevice)
        let clearDirty = options.taskOptions.contains("-y")

        DispatchQueue.global(qos: .userInitiated).async {
            task.logMessage("Checking NTFS volume integrity...")
            var cfg = adapter.makeConfig(allowWrite: true)
            var dirtyCleared: UInt8 = 0
            let rc = withExtendedLifetime(adapter) {
                thlntfs_fsck(&cfg, clearDirty, &dirtyCleared)
            }
            progress.completedUnitCount = 100
            if rc == 0 {
                task.logMessage(dirtyCleared != 0 ? "Dirty bit cleared." : "Volume is clean.")
                task.didComplete(error: nil)
            } else {
                task.didComplete(error: RustNTFSBridge.lastPOSIXError())
            }
        }
        return progress
    }

    func startFormat(task: FSTask, options: FSTaskOptions) throws -> Progress {
        guard let blockDevice = currentBlockDevice else {
            throw NSError(domain: FSKitErrorDomain, code: FSError.Code.resourceUnrecognized.rawValue)
        }
        let progress = Progress(totalUnitCount: 100)
        let adapter = BlockDeviceIO(resource: blockDevice)
        let volumeName = Self.parseOptionValue(from: options.taskOptions, flags: ["-v", "-n"]) ?? "NTFS"
        let requestedCluster = Self.parseOptionValue(from: options.taskOptions, flags: ["-c"]).flatMap { Int($0) } ?? 4096
        let validClusters: Set<Int> = [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536]
        let clusterSize = validClusters.contains(requestedCluster) ? requestedCluster : 4096

        DispatchQueue.global(qos: .userInitiated).async {
            task.logMessage("Formatting NTFS volume '\(volumeName)' (cluster \(clusterSize)B)...")
            progress.completedUnitCount = 25
            var cfg = adapter.makeConfig(allowWrite: true)
            let rc = withExtendedLifetime(adapter) {
                volumeName.withCString { cLabel in
                    thlntfs_mkfs(&cfg, UInt32(clusterSize), cLabel)
                }
            }
            progress.completedUnitCount = 100
            if rc == 0 {
                task.logMessage("NTFS format complete: '\(volumeName)'.")
                task.didComplete(error: nil)
            } else {
                task.didComplete(error: RustNTFSBridge.lastPOSIXError())
            }
        }
        return progress
    }

    private static func parseOptionValue(from args: [String], flags: [String]) -> String? {
        for i in args.indices {
            let arg = args[i]
            if flags.contains(arg), i + 1 < args.count {
                return args[i + 1]
            }
            for flag in flags where arg.hasPrefix(flag) && arg.count > flag.count {
                return String(arg.dropFirst(flag.count))
            }
        }
        return nil
    }
}
