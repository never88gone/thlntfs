import Foundation
import FSKit

/// 将 FSKit 的 `FSBlockDeviceResource` 封装为 C ABI 回调块设备适配器，
/// 自动处理任意非物理扇区对齐偏移的 Read-Modify-Write 安全对齐逻辑。
final class BlockDeviceIO {
    let resource: FSBlockDeviceResource
    let blockSize: Int
    let totalBytes: UInt64

    init(resource: FSBlockDeviceResource) {
        self.resource = resource
        let rawBlockSize = Int(resource.blockSize)
        self.blockSize = rawBlockSize >= 512 ? rawBlockSize : 512
        self.totalBytes = resource.blockCount &* UInt64(self.blockSize)
    }

    var isWritable: Bool {
        resource.isWritable
    }

    /// 构造供 Rust NTFS 引擎使用的 C 回调配置；需搭配 `Unmanaged.passUnretained(self)` 保持 `self` 存活
    func makeConfig(allowWrite: Bool) -> thlntfs_blockdev_cfg_t {
        var cfg = thlntfs_blockdev_cfg_t()
        cfg.read = BlockDeviceIO.cReadCallback
        cfg.write = (allowWrite && resource.isWritable) ? BlockDeviceIO.cWriteCallback : nil
        cfg.flush = (allowWrite && resource.isWritable) ? BlockDeviceIO.cFlushCallback : nil
        cfg.ctx = Unmanaged.passUnretained(self).toOpaque()
        cfg.size_bytes = totalBytes
        cfg.block_size = UInt32(max(4096, blockSize))
        return cfg
    }

    func readExact(offset: UInt64, into buffer: UnsafeMutablePointer<UInt8>, length: Int) -> Int32 {
        guard length > 0 else { return 0 }
        guard offset.addingReportingOverflow(UInt64(length)).overflow == false,
              offset + UInt64(length) <= totalBytes else {
            return EINVAL
        }

        let bsz = UInt64(blockSize)
        if offset % bsz == 0 && UInt64(length) % bsz == 0 {
            do {
                let rawBuf = UnsafeMutableRawBufferPointer(start: buffer, count: length)
                let n = try resource.read(into: rawBuf, startingAt: off_t(offset), length: length)
                return n == length ? 0 : EIO
            } catch let err as NSError {
                return Int32(err.code != 0 ? err.code : Int(EIO))
            }
        }

        let alignedStart = (offset / bsz) * bsz
        let alignedEnd = ((offset + UInt64(length) + bsz - 1) / bsz) * bsz
        let alignedLen = Int(alignedEnd - alignedStart)
        var scratch = [UInt8](repeating: 0, count: alignedLen)
        do {
            let n = try scratch.withUnsafeMutableBytes { rawBuf in
                try resource.read(into: rawBuf, startingAt: off_t(alignedStart), length: alignedLen)
            }
            guard n == alignedLen else { return EIO }
            let innerOffset = Int(offset - alignedStart)
            scratch.withUnsafeBytes { src in
                guard let base = src.baseAddress else { return }
                buffer.update(from: base.advanced(by: innerOffset).assumingMemoryBound(to: UInt8.self), count: length)
            }
            return 0
        } catch let err as NSError {
            return Int32(err.code != 0 ? err.code : Int(EIO))
        }
    }

    func writeAll(offset: UInt64, from buffer: UnsafePointer<UInt8>, length: Int) -> Int32 {
        guard length > 0 else { return 0 }
        guard resource.isWritable else { return EROFS }
        guard offset.addingReportingOverflow(UInt64(length)).overflow == false,
              offset + UInt64(length) <= totalBytes else {
            return EINVAL
        }

        let bsz = UInt64(blockSize)
        if offset % bsz == 0 && UInt64(length) % bsz == 0 {
            do {
                let rawBuf = UnsafeRawBufferPointer(start: buffer, count: length)
                let n = try resource.write(from: rawBuf, startingAt: off_t(offset), length: length)
                return n == length ? 0 : EIO
            } catch let err as NSError {
                return Int32(err.code != 0 ? err.code : Int(EIO))
            }
        }

        // 非块对齐写执行 Read-Modify-Write，保护扇区内邻近数据
        let alignedStart = (offset / bsz) * bsz
        let alignedEnd = ((offset + UInt64(length) + bsz - 1) / bsz) * bsz
        let alignedLen = Int(alignedEnd - alignedStart)
        var scratch = [UInt8](repeating: 0, count: alignedLen)
        do {
            let readCount = try scratch.withUnsafeMutableBytes { rawBuf in
                try resource.read(into: rawBuf, startingAt: off_t(alignedStart), length: alignedLen)
            }
            guard readCount == alignedLen else { return EIO }
            let innerOffset = Int(offset - alignedStart)
            scratch.withUnsafeMutableBytes { dst in
                guard let base = dst.baseAddress else { return }
                base.advanced(by: innerOffset).copyMemory(from: buffer, byteCount: length)
            }
            let written = try scratch.withUnsafeBytes { rawBuf in
                try resource.write(from: rawBuf, startingAt: off_t(alignedStart), length: alignedLen)
            }
            return written == alignedLen ? 0 : EIO
        } catch let err as NSError {
            return Int32(err.code != 0 ? err.code : Int(EIO))
        }
    }

    func flush() -> Int32 {
        do {
            try resource.metadataFlush()
            return 0
        } catch let err as NSError {
            return Int32(err.code != 0 ? err.code : Int(EIO))
        }
    }

    // MARK: - C ABI 静态回调跳板

    private static let cReadCallback: thlntfs_read_fn = { ctx, offset, buf, len in
        guard let ctx, let buf else { return EINVAL }
        let adapter = Unmanaged<BlockDeviceIO>.fromOpaque(ctx).takeUnretainedValue()
        return adapter.readExact(offset: offset, into: buf, length: len)
    }

    private static let cWriteCallback: thlntfs_write_fn = { ctx, offset, buf, len in
        guard let ctx, let buf else { return EINVAL }
        let adapter = Unmanaged<BlockDeviceIO>.fromOpaque(ctx).takeUnretainedValue()
        return adapter.writeAll(offset: offset, from: buf, length: len)
    }

    private static let cFlushCallback: thlntfs_flush_fn = { ctx in
        guard let ctx else { return EINVAL }
        let adapter = Unmanaged<BlockDeviceIO>.fromOpaque(ctx).takeUnretainedValue()
        return adapter.flush()
    }
}
