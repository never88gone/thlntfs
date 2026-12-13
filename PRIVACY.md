# THLNTFS 隐私政策 / Privacy Policy

**最后更新 / Last Updated:** 2026-12-13  
**应用版本 / Version:** 1.0.0  
**开发与运营主体 / Developer:** 糖葫芦工作室 (Tanghulu Studio / zhao xiangfeng)  
**联系邮箱 / Contact:** [support@thltv.com](mailto:support@thltv.com)  

---

## 简体中文

**THLNTFS** 是一款运行于 macOS 15.4 及以上系统的本地 NTFS 磁盘挂载与管理工具，严格遵循 Apple App Sandbox 沙盒规范与最低权限原则。我们高度重视您的隐私与数据安全：

1. **零数据收集与零网络追踪**
   - 本应用不要求注册账号或登录，**不会**收集、存储、上传或分享您的任何个人身份信息、磁盘目录列表、文件内容、设备标识符或使用行为统计数据。
   - 本应用**不包含**任何第三方广告 SDK、统计 SDK、崩溃收集或跨应用跟踪代码。

2. **纯本地处理与系统框架使用说明**
   - **Apple FSKit (`THLNTFSFileSystem.appex`)**：以独立用户态文件服务模块方式在本地挂载和读写您接入的外置 NTFS 磁盘，所有文件系统 I/O 与校验操作均在您的 Mac 本地完成。
   - **IOKit 与 DiskArbitration**：仅用于读取本地存储设备的基本物理属性（设备标识符、容量、分区表布局及实时硬件读写字节计数），不会联网上报。
   - **用户选定目录权限（Security-Scoped Bookmark）**：当您在应用内执行**修改 NTFS 卷标**或**开启/关闭 `.metadata_never_index`（Spotlight 索引控制）**时，macOS 会通过系统标准 `NSOpenPanel` 弹出授权面板，由您显式选择并确认授权对应卷目录。授权书签（Security-Scoped Bookmark）与界面偏好设置（如语言选择、提醒开关）仅通过标准 `UserDefaults` 保存在本机沙盒容器中，您随时可清除或重新授权。
   - **系统原生功能调用**：当需要执行磁盘急救修复或擦除格式化时，应用会直接打开系统自带的「磁盘工具」（Disk Utility），不请求 Root 权限或安装内核扩展（KEXT）。

3. **Apple 隐私清单（Privacy Manifest）**
   - 主应用及 `THLNTFSFileSystem` 扩展均内嵌合规的 `PrivacyInfo.xcprivacy`，准确声明 `UserDefaults`（`CA92.1`）与磁盘可用空间查询（`85F4.1`、`E174.1`）等本地 API 用途，且 `NSPrivacyTracking` 为 `false`。

4. **联系我们**
   - 如对本隐私政策或数据安全有任何疑问，请发送邮件至：[support@thltv.com](mailto:support@thltv.com)，或在 GitHub 仓库提交 Issue：[github.com/never88gone/thlntfs/issues](https://github.com/never88gone/thlntfs/issues)。

---

## English

**THLNTFS** is a local NTFS disk mounting and management utility for macOS 15.4 and later, built strictly inside the macOS App Sandbox. Your privacy and data integrity are fundamental to its design:

1. **Zero Data Collection & No Tracking**
   - THLNTFS requires no account or login. It **does not** collect, store, transmit, or share any personal information, file names, file contents, disk contents, device identifiers, or analytics.
   - THLNTFS contains **no** third-party advertising, analytics, telemetry, or cross-app tracking SDKs.

2. **100% On-Device Processing & Permissions**
   - **Apple FSKit Extension (`THLNTFSFileSystem.appex`)**: Mounts and performs NTFS read/write operations locally as a sandboxed user-space module. All disk I/O stays entirely on your Mac.
   - **IOKit & DiskArbitration**: Used strictly on-device to inspect physical storage topology, volume capacity, partition layout, and real-time hardware byte throughput.
   - **User-Selected Directory Access (Security-Scoped Bookmarks)**: When you rename an NTFS volume label or toggle `.metadata_never_index` (Spotlight indexing control), macOS presents a standard `NSOpenPanel` for you to explicitly grant write access to that volume root. Security-scoped bookmarks and app preferences (language, notification toggle, Finder preference) are stored locally in your App Sandbox via `UserDefaults`.
   - **System Disk Utility Handoff**: Disk formatting/erasing and First Aid repair are handed off to Apple's built-in Disk Utility rather than requesting root elevation or installing kernel extensions (KEXTs).

3. **Privacy Manifest (`PrivacyInfo.xcprivacy`)**
   - Both the main app and the embedded `THLNTFSFileSystem` extension include `PrivacyInfo.xcprivacy` accurately declaring local Required Reason APIs (`CA92.1` for `UserDefaults`; `85F4.1` and `E174.1` for local disk space inspection), with `NSPrivacyTracking` set to `false`.

4. **Contact**
   - If you have questions regarding this Privacy Policy, please contact [support@thltv.com](mailto:support@thltv.com) or open an issue at [github.com/never88gone/thlntfs/issues](https://github.com/never88gone/thlntfs/issues).
