import Foundation
import FSKit

/// FSKit `FSItem` 的 NTFS 具体实现，记录 MFT 记录号与并发安全的虚拟路径
final class NTFSItem: FSItem, @unchecked Sendable {
    let recordNumber: UInt64
    let itemType: FSItem.ItemType
    private let pathLock = NSLock()
    private var _virtualPath: String

    init(recordNumber: UInt64, itemType: FSItem.ItemType, virtualPath: String) {
        self.recordNumber = recordNumber
        self.itemType = itemType
        self._virtualPath = virtualPath
        super.init()
    }

    var virtualPath: String {
        pathLock.lock()
        defer { pathLock.unlock() }
        return _virtualPath
    }

    func updateVirtualPath(_ newPath: String) {
        pathLock.lock()
        _virtualPath = newPath
        pathLock.unlock()
    }

    func childPath(named name: String) -> String {
        let parent = virtualPath
        if parent == "/" {
            return "/\(name)"
        }
        return "\(parent)/\(name)"
    }
}
