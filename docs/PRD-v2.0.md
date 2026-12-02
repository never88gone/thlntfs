# THLNTFS for Mac v2.0 产品需求文档（PRD）

> **文档状态**：正式执行版（v2.0 架构设计基线）  
> **目标平台**：macOS 15.4 (Sequoia) 及以上（Apple Silicon / Universal）  
> **发布渠道**：Mac App Store（全面启用 App Sandbox）  
> **开发分支**：`main`（由 v1.0 全面升级重构）

---

## 1. 产品背景与 2.0 升级目标

THLNTFS v1.0 采用了“微虚拟机（MicroVM / libkrun）+ `anylinuxfs` + `SMJobBless` Root 特权服务 + 本地 Shell 脚本”架构，在独立 DMG 分发渠道成功解决了 Apple Silicon Mac 下免关闭 SIP 读写 NTFS 磁盘的问题。

然而，v1.0 架构无法上架 **Mac App Store**：
1. 禁止使用 `SMJobBless` / `SMAppService.daemon` 等 Root 权限持久化守护进程；
2. App Sandbox 禁止写入 `/usr/local`、禁止运行外部动态拉取的容器镜像与未沙箱化的跨进程脚本；
3. 禁止内建绕过 App Store 的外部更新下载器（GitHub DMG 下载引导）；
4. 底层依赖 GPL-2.0 / GPL-3.0 组件与 App Store 标准 EULA 存在开源许可协议冲突。

**THLNTFS v2.0 的核心目标是**：全面重构为苹果原生 **FSKit 用户态文件系统扩展架构**，搭配 **MIT/Apache-2.0 许可的纯 Rust 用户态 NTFS 读写引擎（`rust-fs-ntfs`）**，打造一款 **100% 原生、全沙箱隔离、零 Root 特权依赖、法律协议完全合规** 的 Mac App Store 级 NTFS 磁盘管理应用。

---

## 2. 架构设计（2.0 全新纯用户态栈）

### 2.1 系统分层架构

```mermaid
graph TD
    subgraph HostApp[THLNTFS.app - 沙箱主应用与菜单栏助手]
        UI[SwiftUI 主管理窗口 & 菜单栏卡片]
        DiskScanner[SystemDiskScanner - DiskArbitration/diskutil 只读枚举]
        FSKitClient[FSClient - FSKit 扩展状态与挂载协同]
        UI --> DiskScanner
        UI --> FSKitClient
    end

    subgraph Extension[THLNTFSFileSystem.appex - FSKit 用户态扩展]
        UnaryFS[NTFSFileSystem - FSUnaryFileSystem]
        NTFSVolume[NTFSVolume - FSVolume.Operations / ReadWriteOperations]
        Bridge[RustNTFSBridge - Swift/C ABI 安全封装]
        BlockAdapter[BlockDeviceIO - 桥接 FSBlockDeviceResource 块读写]

        UnaryFS --> NTFSVolume
        NTFSVolume --> Bridge
        Bridge --> BlockAdapter
    end

    subgraph CoreEngine[libthlntfs_ntfs.a - 纯 Rust 用户态 NTFS 引擎]
        RustNTFS[rust-fs-ntfs - Apache-2.0 / MIT]
    end

    Kernel[macOS 内核 / 访达 Finder] <-->|FSKit XPC / fskitd| UnaryFS
    BlockAdapter <-->|只读/读写块 I/O| Disk[(外置 NTFS 物理磁盘)]
    Bridge <-->|C ABI FFI| RustNTFS
```

### 2.2 与 v1.0 的关键变更对比

| 模块 | v1.0 架构（已废弃） | v2.0 App Store 架构（全新实现） |
| :--- | :--- | :--- |
| **文件系统挂载方式** | `anylinuxfs` + Linux MicroVM + NFS 本地回环挂载 | Apple 官方 **FSKit (`FSModule`)** 纯用户态扩展直挂 `/Volumes` |
| **底层 NTFS 引擎** | Linux 内核 / `ntfs-3g`（GPL-2.0） | **`rust-fs-ntfs`** 纯 Rust 静态库（Apache-2.0 / MIT，无 GPL 风险） |
| **特权提权模型** | `SMJobBless` 安装 Root Daemon (`helper/`) | **彻底移除 Root 守护进程**，全部运行在 App Sandbox 与 `fskitd` 沙箱中 |
| **网络与防火墙** | `vmnet-helper` + `gvproxy` + `pfctl` 规则 | **彻底移除**（无需虚拟网卡与内核防火墙干预） |
| **命令行落地脚本** | `install.sh` + `cli/*.sh` 写入 `/usr/local/thlntfs` | **彻底移除**（全量内聚在 App Bundle 与 `.appex` 内） |
| **版本更新机制** | 内置 GitHub Releases 检查与外部 DMG 下载引导 | **彻底移除外部更新器**，完全交由 Mac App Store 自动托管更新 |
| **工程构建系统** | Swift Package Manager (`Package.swift`) | **XcodeGen (`project.yml`) + Xcode 多 Target 工程**（支持 App + `.appex` 扩展 + 单元测试） |
| **最低系统版本** | macOS 13.0+ | **macOS 15.4+**（FSKit 官方公开稳定 API 最低要求） |

---

## 3. 核心功能需求

### 3.1 FSKit 文件系统扩展（`THLNTFSFileSystem.appex`）
1. **资源探测（Probe）**：
   - 实现 `FSUnaryFileSystemOperations.probeResource(resource:replyHandler:)`；
   - 读取前导引导扇区（Sector 0，512 字节），校验 NTFS OEM ID（`"NTFS    "`）及 BPB（BIOS Parameter Block）合法性；
   - 解析卷标与卷序列号 / UUID（生成 `FSContainerIdentifier`），返回 `.usable(name:containerID:)`。
2. **卷加载与卸载（Load / Unload & Mount / Unmount）**：
   - 将 `FSBlockDeviceResource`（随机偏移块读 `read(into:startingAt:length:)` 与块写 `write(from:startingAt:length:)`，包含扇区/物理块对齐缓冲处理）适配为 Rust `rust-fs-ntfs` 的块设备回调接口；
   - 支持 `--rdonly`（只读）与完整读写模式挂载；
   - 正常卸载时强制执行卷同步刷盘（`synchronize(flags:)` -> Flush Rust 脏缓存并写回磁盘）。
3. **完整的 POSIX 文件与目录操作**：
   - **目录枚举**：`enumerateDirectory(_:startingAt:verifier:attributes:packer:)`，支持增量 Cookie 遍历与中文/Unicode 文件名；
   - **路径查找**：`lookupItem(named:inDirectory:)`（处理 NTFS 大小写不敏感匹配）；
   - **属性读写**：`getAttributes(_:of:)` / `setAttributes(_:on:)`（文件大小、分配大小、POSIX 权限掩码、创建/修改/访问时间 `timespec`、只读与隐藏标记）；
   - **文件内容读写**：`read(from:at:length:into:)` 直接写入 FSKit `FSMutableFileDataBuffer` 零拷贝缓冲区；`write(contents:to:at:)` 支持覆盖写与文件扩展；
   - **文件/目录管理**：创建（`createItem`）、删除（`removeItem`）、重命名与跨目录移动（`renameItem`）、硬链接/符号链接能力按 `FSVolume.SupportedCapabilities` 声明；
   - **卷空间统计**：`volumeStatistics` 实时返回总块数、可用块数、空闲块数、块大小与卷标。
4. **并发与线程安全**：
   - 使用严格的锁机制或独立并发队列保护每个已挂载卷的 Rust FFI 上下文，确保 FSKit 多并发请求不会引发数据竞争或崩溃。

### 3.2 沙箱主应用与交互体验（`THLNTFS.app`）
1. **Extension 激活与健康引导（替代原 `SMJobBless` FirstRun）**：
   - 通过 `FSClient.shared.installedExtensions` 实时检测 `com.never88gone.thlntfs.filesystem` 扩展是否已在系统启用；
   - 若未启用，展示清晰的引导视图，提供一键跳转至 **“系统设置 -> 通用 -> 登录项与扩展 -> 文件系统扩展”** 的按钮（调用 `FSClient.shared.openFileSystemExtensionsSettings()`）。
2. **外置磁盘实时监测与状态看板**：
   - 保留 2.0 精简打磨后的 SwiftUI 现代化界面（菜单栏常驻弹出卡片 + 独立磁盘管理主窗口）；
   - 通过只读方式（`DiskArbitration` / `FileManager.mountedVolumeURLs` / 物理卷探测）识别 NTFS 外置卷，展示容量占比、文件系统属性、读写状态与挂载点；
   - 一键唤起挂载（条件许可时调用 `FSClient` 或指引访达自动挂载）、安全弹出卸载（`NSWorkspace.shared.unmountAndEjectDevice(at:)`）、在访达中打开。
3. **App Store 合规性与隐私安全**：
   - 主应用与 `.appex` 扩展均启用 `com.apple.security.app-sandbox = true`；
   - 移除所有 `UpdateChecker`、GitHub API 请求、外部安装包下载提示；
   - 偏好设置“关于与第三方库”精确展示 v2.0 所用开源组件（`rust-fs-ntfs` — Apache-2.0 / MIT）及本地许可文件，不再包含任何 GPL 组件。

---

## 4. 工程结构、权限与合规清单

### 4.1 目录规划
```text
thlntfs/
├── project.yml                         # XcodeGen 工程定义（App + FSKit Extension + Tests）
├── engine/                             # 纯 Rust 用户态 NTFS 驱动 (Apache-2.0 / MIT)
│   ├── Cargo.toml                      # 依赖 rust-fs-ntfs，输出 staticlib + C 头文件
│   ├── include/thlntfs_ntfs.h          # Swift 可直接导入的 C ABI 头文件
│   └── src/lib.rs                      # 块设备回调适配器 + 卷/句柄安全封装
├── extension/                          # FSKit 文件系统扩展 Target (THLNTFSFileSystem.appex)
│   ├── Info.plist                      # EXAppExtensionAttributes (FSKit / NTFS)
│   ├── THLNTFSFileSystem.entitlements  # app-sandbox + com.apple.developer.fskit.fsmodule
│   ├── NTFSFileSystem.swift            # FSUnaryFileSystem 子类与 Probe/Load/Unload
│   ├── NTFSVolume.swift                # FSVolume 子类与核心 POSIX 操作实现
│   ├── BlockDeviceIO.swift             # FSBlockDeviceResource 对齐块 I/O 封装
│   └── RustNTFSBridge.swift            # 对 C ABI 的 Swift 安全包装与错误映射
├── gui/                                # 主应用 & 菜单栏助手 Target (THLNTFS.app)
│   ├── THLNTFS.entitlements            # app-sandbox + 只读/用户选择文件或外部卷标准权限
│   └── ...                             # 精简改造后的 SwiftUI 视图、FSKit 状态检测等
├── tests/                              # 单元测试（Rust NTFS 镜像读写测试 + Swift 逻辑测试）
├── build/                              # 2.0 Xcode 构建、Rust 编译与签名脚本
├── LICENSE.md                          # v2.0 协议声明
└── THIRD_PARTY_LICENSES.md             # 仅保留 Apache-2.0 / MIT 第三方组件声明
```

### 4.2 Entitlements（签名与沙箱权限）
- **`gui/THLNTFS.entitlements`（主应用）**：
  - `com.apple.security.app-sandbox = true`
  - `com.apple.security.files.user-selected.read-write = true`
- **`extension/THLNTFSFileSystem.entitlements`（FSKit 扩展）**：
  - `com.apple.security.app-sandbox = true`
  - `com.apple.developer.fskit.fsmodule = true`

### 4.3 开源协议（License）整改
- 将 [`THIRD_PARTY_LICENSES.md`](file:///Volumes/MacintoshData/Work/Github/ntfsmac/THIRD_PARTY_LICENSES.md) 更新为仅列出 **`rust-fs-ntfs`（Apache-2.0 OR MIT）** 及其纯 permissive 许可传递依赖；
- 彻底清除所有 GPL-2.0 / GPL-3.0 依赖，消除 Mac App Store 上架法律风险。

---

## 5. 验收与测试标准

1. **Rust NTFS 引擎级验证（真实二进制磁盘镜像测试）**：
   - 在临时 `.img` / 内存 NTFS 镜像上执行完整单元测试：卷挂载、创建目录、写入大文件/小文件、读取校验、重命名、删除、卷统计刷新、重新打开验证持久化一致性。
2. **Swift / FSKit 集成与构建验证**：
   - 使用 `xcodegen generate` 生成 `.xcodeproj`；
   - `xcodebuild build` 无错误编出完整 `THLNTFS.app`（内置 `Contents/Extensions/THLNTFSFileSystem.appex` 与静态链接的 `libthlntfs_ntfs.a`）；
   - `xcodebuild test` 运行并 100% 通过 Swift 单元测试（包括 NTFS Boot Sector 探测、块对齐读写偏移计算、FSKit 状态机、沙箱配置与合规检查测试）。
3. **App Store 合规审计**：
   - 检查打包产物内 **无** `SMJobBless`、`LaunchServices` 特权 Helper、`anylinuxfs`、`gvproxy`、`vmnet-helper`、`cli-src`、`UpdateChecker`（外部下载）残留；
   - 检查所有 Mach-O 产物均开启 App Sandbox 架构要求且无 GPL 依赖。
