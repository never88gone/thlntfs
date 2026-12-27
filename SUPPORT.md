# THLNTFS 技术支持与使用说明 / Support & User Guide

- **TestFlight 公测下载 / TestFlight Beta:** <https://testflight.apple.com/join/M4m7u1uJ>
- **官网 / Website:** <https://www.thltv.com/>
- **邮箱 / Support Email:** [support@thltv.com](mailto:support@thltv.com)
- **Telegram 频道 / Telegram Channel:** <https://t.me/tanghulutvos>
- **问题反馈 / Issue Tracker:** [github.com/never88gone/thlntfs/issues](https://github.com/never88gone/thlntfs/issues)
- **系统要求 / System Requirements:** macOS 15.4 (Sequoia) or later (Universal: Apple Silicon & Intel)

---

## 简体中文使用指南与常见问题

### 1. 首次使用如何启用 FSKit 文件系统扩展？
1. 从 Mac App Store 或 [TestFlight 公测链接](https://testflight.apple.com/join/M4m7u1uJ) 安装并打开 **THLNTFS**（需要位于 `/Applications` 目录下以供系统发现扩展）。
2. 前往 macOS **系统设置 -> 通用 -> 登录项与扩展**，在底部的 **文件系统扩展（File System Extensions）** 分类中开启 **THLNTFS**。
3. 接入您的 Windows NTFS 外置硬盘或 U 盘（若此前已在只读模式下挂载，请先推出并重新插拔一次），系统将自动通过 FSKit 驱动为原生 **可读写** 状态。

### 2. 支持哪些沙盒合规的磁盘管理功能？
- **真实硬件监测**：通过 Apple IOKit 与 DiskArbitration 实时展现物理分区布局（MBR/GPT 分片）、真实容量分布、设备接口与硬件读写吞吐（MB/s）。
- **卷标重命名**：选中已挂载的 NTFS 卷，点击卷名称旁的编辑按钮，经系统标准授权弹窗允许访问卷根目录后即可直接写入 NTFS `$Volume` 卷标。
- **Spotlight 索引控制**：可在磁盘偏好内按需切换写入/移除 `.metadata_never_index`，避免外置盘被系统聚光灯索引占用写入资源。
- **访达打开与安全推出**：通过工具栏或菜单栏助手在访达中定位展示卷或一键安全推出设备。
- **系统磁盘工具联动**：需要执行擦除格式化或底层急救检查时，点击按钮直接呼出 macOS 原生「磁盘工具」完成操作。

### 3. 为什么「磁盘工具」有时会将我的 NTFS 移动硬盘显示为 ExFAT？
在传统的 MBR 分区表中，NTFS 与 exFAT 共用同一个分区类型标识（`Windows_NTFS` / `0x07`）。由于沙盒下的第三方 FSKit 扩展以独立 `.appex` 运行而不在系统只读目录 `/System/Library/Filesystems/` 下安装传统 `.fs` 包，macOS 的 `StorageKit`（「磁盘工具」后端）有时会将可读写挂载的 `Windows_NTFS` 分区回退显示为 `ExFAT`。**您的磁盘实际底层格式与数据依然是标准 NTFS**（可通过 `mount` 看到挂载类型为 `thlntfs`，在 Windows 下亦正常识别为 NTFS）。

### 4. 为什么部分卷提示只读或脏日志（Dirty Flag）保护？
如果在 Windows 中启用了“快速启动（Fast Startup）”关机，或未执行“安全删除硬件”直接拔出磁盘，NTFS 卷上会带有未清理的脏标记或休眠元数据。此时系统或引擎会触发保护性只读处理以防止数据损坏。您可将其插回 Windows 执行一次正常重启或 `chkdsk /f` 后即可恢复可读写。

---

## English Support & FAQ

### 1. How to Enable the FSKit Extension
1. Install and launch **THLNTFS** from `/Applications`.
2. Open **System Settings > General > Login Items & Extensions**, scroll to **File System Extensions**, and enable **THLNTFS**.
3. Connect your external NTFS USB flash drive or SSD (if it was already mounted read-only beforehand, eject and reconnect it once so macOS probes and mounts it via `THLNTFSFileSystem` in read-write mode).

### 2. Supported Sandboxed Disk Management Features
- **Live Hardware Telemetry**: Inspect real MBR/GPT partition slices, disk capacity, hardware bus/model info, and live IOKit `IOBlockStorageDriver` read/write throughput.
- **Volume Renaming**: Edit the label of any mounted NTFS drive. macOS will ask you to confirm directory access via `NSOpenPanel` (Security-Scoped Bookmark) before writing the new label to the NTFS volume.
- **Spotlight Control**: Toggle `.metadata_never_index` on your NTFS drive root after directory authorization.
- **Finder & Safe Eject**: Reveal drives safely in Finder or eject external volumes cleanly from the main console or menu bar popover.
- **Disk Utility Handoff**: Launch Apple's built-in Disk Utility directly when partitioning, erasing, or running First Aid.

### 3. Why Does Apple Disk Utility Sometimes Label a Mounted NTFS Drive as "ExFAT"?
On MBR disks, both NTFS and exFAT share partition type `0x07` (`Windows_NTFS`). Because third-party sandboxed FSKit `.appex` modules do not reside in SIP-protected `/System/Library/Filesystems/`, macOS's `StorageKit` (`diskutil` / Disk Utility) can fall back to displaying writable `Windows_NTFS` partitions as `ExFAT`. Your drive remains genuine NTFS underneath (`thlntfs` in `mount` output, and recognized as NTFS on Windows).

### 4. Contact & Bug Reports
- Website: <https://www.thltv.com/>
- Email: [support@thltv.com](mailto:support@thltv.com)
- Telegram Channel: <https://t.me/tanghulutvos>
- GitHub Issues: [github.com/never88gone/thlntfs/issues](https://github.com/never88gone/thlntfs/issues)
