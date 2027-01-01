import Foundation
import AppKit
import DiskArbitration

/// 2.0 面向 FSKit 沙箱架构的已识别存储卷模型
public struct Drive: Identifiable, Equatable, Sendable {
    public let identifier: String
    public let bsdName: String
    public let fsType: String
    public let label: String
    public let size: String
    public let mountPoint: String?
    public let isReadOnly: Bool
    public let isMountedBySystemReadOnly: Bool
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let uuid: String

    public var id: String { identifier }
    public var isMounted: Bool { mountPoint != nil && !(mountPoint?.isEmpty ?? true) }

    public init(
        identifier: String,
        bsdName: String? = nil,
        fsType: String,
        label: String,
        size: String,
        mountPoint: String? = nil,
        isReadOnly: Bool = false,
        isMountedBySystemReadOnly: Bool = false,
        totalBytes: Int64 = 0,
        freeBytes: Int64 = 0,
        uuid: String = ""
    ) {
        self.identifier = identifier
        self.bsdName = bsdName ?? identifier
        self.fsType = fsType
        self.label = label
        self.size = size
        self.mountPoint = mountPoint
        self.isReadOnly = isReadOnly
        self.isMountedBySystemReadOnly = isMountedBySystemReadOnly
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.uuid = uuid
    }
}

/// 基于 macOS DiskArbitration 的零轮询事件监听器（250ms 防抖合批，实时捕捉插拔与挂载属性变更）
private final class DiskArbitrationWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.never88gone.thlntfs.da-watcher")
    private let lock = NSLock()
    private var session: DASession?
    private var pendingWork: DispatchWorkItem?
    private let onEvent: @MainActor () -> Void

    init(onEvent: @escaping @MainActor () -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard session == nil, let newSession = DASessionCreate(kCFAllocatorDefault) else {
            return
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let callback: @convention(c) (DADisk, UnsafeMutableRawPointer?) -> Void = { _, rawCtx in
            guard let rawCtx else { return }
            Unmanaged<DiskArbitrationWatcher>.fromOpaque(rawCtx).takeUnretainedValue().scheduleRefresh()
        }
        let descCallback: @convention(c) (DADisk, CFArray, UnsafeMutableRawPointer?) -> Void = { _, _, rawCtx in
            guard let rawCtx else { return }
            Unmanaged<DiskArbitrationWatcher>.fromOpaque(rawCtx).takeUnretainedValue().scheduleRefresh()
        }
        DARegisterDiskAppearedCallback(newSession, nil, callback, ctx)
        DARegisterDiskDisappearedCallback(newSession, nil, callback, ctx)
        DARegisterDiskDescriptionChangedCallback(newSession, nil, nil, descCallback, ctx)
        DASessionSetDispatchQueue(newSession, queue)
        self.session = newSession
    }

    func stop() {
        lock.lock()
        pendingWork?.cancel()
        pendingWork = nil
        let activeSession = session
        session = nil
        lock.unlock()

        if let activeSession {
            DASessionSetDispatchQueue(activeSession, nil)
        }
    }

    private func scheduleRefresh() {
        lock.lock()
        pendingWork?.cancel()
        let handler = onEvent
        let work = DispatchWorkItem {
            Task { @MainActor in
                handler()
            }
        }
        pendingWork = work
        lock.unlock()
        queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    deinit {
        stop()
    }
}

/// 外置 NTFS 卷扫描与生命周期控制器（DiskArbitration 实时事件监听 + 低频兜底容量对账）
@MainActor
public final class NTFSDriveScanner: ObservableObject {
    @Published public private(set) var drives: [Drive] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var isMounting: Bool = false

    private var pollTask: Task<Void, Never>?
    private var daWatcher: DiskArbitrationWatcher?
    private var pendingRefresh: Bool = false

    public init() {}

    deinit {
        pollTask?.cancel()
        daWatcher?.stop()
    }

    public func startPolling(interval: Duration = .seconds(20)) {
        pollTask?.cancel()
        daWatcher?.stop()

        let watcher = DiskArbitrationWatcher { [weak self] in
            Task { @MainActor in
                await self?.refresh()
            }
        }
        watcher.start()
        self.daWatcher = watcher

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        daWatcher?.stop()
        daWatcher = nil
    }

    public func refresh() async {
        if isScanning {
            pendingRefresh = true
            return
        }
        isScanning = true
        repeat {
            pendingRefresh = false
            let scanned = await Task.detached(priority: .userInitiated) {
                Self.scanExternalNTFSVolumes()
            }.value
            self.drives = scanned
        } while pendingRefresh && !Task.isCancelled
        isScanning = false
    }

    /// 尝试读写挂载 NTFS 卷（非沙盒模式下可执行 mount -F；沙盒环境下如实引导弹窗推出重插）
    public func mountReadWrite(drive: Drive) async -> Bool {
        isMounting = true
        lastError = nil
        defer { isMounting = false }

        let targetBSD = AppConstants.validateDevice(drive.bsdName) ? drive.bsdName : drive.identifier
        let outcome = await SystemDiskScanner.mountNTFSReadWrite(
            bsdName: targetBSD,
            preferredLabel: drive.label
        )
        await refresh()
        if !outcome.success {
            lastError = outcome.errorMessage ?? "无法以读写模式挂载 \(drive.label)"
            return false
        }
        if outcome.isReadOnly {
            lastError = outcome.errorMessage ?? "卷 \(drive.label) 仍处于只读状态"
            return false
        }
        return true
    }

    /// 安全弹出并卸载卷（在沙盒下直接使用原生 NSWorkspace.shared.unmountAndEjectDevice）
    public func unmount(drive: Drive) async -> Bool {
        if let mp = drive.mountPoint, !mp.isEmpty {
            let url = URL(fileURLWithPath: mp)
            do {
                try await NSWorkspace.shared.unmountAndEjectDevice(at: url)
                await refresh()
                lastError = nil
                return true
            } catch {
                if SystemDiskScanner.isSandboxed {
                    lastError = error.localizedDescription
                    return false
                }
            }
        }

        let targetBSD = AppConstants.validateDevice(drive.bsdName) ? drive.bsdName : drive.identifier
        if !SystemDiskScanner.isSandboxed && AppConstants.validateDevice(targetBSD) {
            let res = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["unmount", targetBSD])
            }.value
            if res.status == 0 {
                await refresh()
                lastError = nil
                return true
            }
            lastError = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return false
    }

    public func clearError() {
        lastError = nil
    }

    private nonisolated static func scanExternalNTFSVolumes() -> [Drive] {
        let partitions = SystemDiskScanner.performNativeScan()
        return partitions
            .filter { !$0.isInternal && $0.fileSystem.isNTFS }
            .map { part in
                Drive(
                    identifier: part.bsdName,
                    bsdName: part.bsdName,
                    fsType: "NTFS",
                    label: part.label,
                    size: part.formattedTotal,
                    mountPoint: part.mountPoint,
                    isReadOnly: part.isReadOnly,
                    isMountedBySystemReadOnly: part.mountedByAppleReadOnlyNTFS,
                    totalBytes: part.totalBytes,
                    freeBytes: part.freeBytes,
                    uuid: part.uuid
                )
            }
    }
}
