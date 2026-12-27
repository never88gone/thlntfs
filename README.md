<p align="center">
  <img src="docs/screenshots/01_app_icon.png" width="96" height="96" alt="THLNTFS Icon"><br>
  <h1 align="center">THLNTFS for Mac</h1>
</p>

<p align="center">
  <strong>基于 Apple FSKit 与纯 Rust 引擎的现代化 NTFS 外置磁盘工具</strong><br>
  100% App Sandbox · 零内核扩展 · 免关闭 SIP · Universal (Apple Silicon & Intel)
</p>

<p align="center">
  <a href="https://testflight.apple.com/join/M4m7u1uJ"><strong>🚀 加入 TestFlight 公测 / Join TestFlight Beta</strong></a> ·
  <a href="https://www.thltv.com/">官方网站 / Website</a> ·
  <a href="mailto:support@thltv.com">联系邮箱 / Email</a> ·
  <a href="https://t.me/tanghulutvos">Telegram 频道</a> ·
  <a href="PRIVACY.md">隐私政策 / Privacy Policy</a> ·
  <a href="SUPPORT.md">技术支持 / Support</a>
</p>

## 📬 联系方式 / Contact

- **官网 / Website:** <https://www.thltv.com/>
- **邮箱 / Email:** [support@thltv.com](mailto:support@thltv.com)
- **Telegram 频道 / Channel:** <https://t.me/tanghulutvos>

---

## 🚀 安装与分发 / Installation (TestFlight)

THLNTFS 已停止通过 GitHub Releases 分发 DMG 打包文件，全部版本均通过 Apple **TestFlight**（以及后续 Mac App Store）官方签名分发：

- **TestFlight 公测地址**：<https://testflight.apple.com/join/M4m7u1uJ>
- **安装步骤**：
  1. 在 Mac 上点击上方 TestFlight 链接并安装 **THLNTFS**；
  2. 打开一次 **THLNTFS**（位于 `/Applications` 目录下）；
  3. 前往 **系统设置 -> 通用 -> 登录项与扩展 -> 文件系统扩展**，开启 **THLNTFS**；
  4. 插入 NTFS 移动硬盘或 U 盘，即可原生可读写挂载（若此前以只读挂载，请推出并重插一次）。

---

## ✨ 核心特性

- **Apple 原生 FSKit 扩展**：通过用户态 `FSModule` (`THLNTFSFileSystem.appex`) 原生接入 macOS，免 Root 助手、免关闭 SIP、符合 Mac App Store 沙盒审核规范。
- **纯 Rust 内存安全引擎**：底层采用纯 Rust 用户态 NTFS 驱动引擎，支持 MFT 主文件表解析、B-Tree 目录索引、大文件多段 `$DATA` 簇扩展、块缓存持久化及脏位检测。
- **真实硬件探测与可视化管理**：基于 IOKit 与 DiskArbitration 实时读取物理分区拓扑（MBR/GPT 分片）、真实容量、卷参数与 `IOBlockStorageDriver` 物理读写吞吐量。
- **沙盒安全磁盘管理操作**：支持经过 `NSOpenPanel`（Security-Scoped Bookmark）显式授权后的 NTFS 卷标在线重命名、`.metadata_never_index` Spotlight 索引开关、访达安全定位与一键推出；底层检查与擦除直接联动系统原生「磁盘工具」。
- **轻量菜单栏助手与原生双语**：原生 SwiftUI 构建，完整支持简体中文 / English 双语切换与浅/深色外观。

> **系统要求**：macOS 15.4 (Sequoia) 及以上版本，支持 Apple Silicon 与 Intel。

---

## 📦 从源码构建

```bash
# 1. 运行 Rust 引擎测试与通用静态库构建
cargo test --manifest-path engine/Cargo.toml
./build/build-rust.sh

# 2. 生成 Xcode 工程并构建 / 测试
xcodegen generate --spec project.yml
./build/package-app.sh
```

更多文档详见：
- [隐私政策 / Privacy Policy](PRIVACY.md)
- [使用指南与技术支持 / Support](SUPPORT.md)
- [架构设计文档](docs/PRD-v2.0.md)

---

## 🧱 第三方开源库

THLNTFS 仅引入宽松开源许可（Apache-2.0 / MIT）的纯 Rust 组件，无任何 GPL 依赖。在 App 内 **偏好设置 -> 诊断与关于** 中也可查看：

| 组件名称 | 许可协议 | 用途说明 |
| :--- | :--- | :--- |
| **[rust-fs-ntfs](https://crates.io/crates/rust-fs-ntfs)** | Apache-2.0 / MIT | 纯 Rust 用户态 NTFS 读写、MFT 与目录索引引擎 |
| **[rust-fs-core](https://crates.io/crates/rust-fs-core)** | Apache-2.0 / MIT | 块设备抽象、LRU 块缓存与文件系统错误语义 |
| **[libc](https://crates.io/crates/libc)** | MIT / Apache-2.0 | Rust 与 C ABI 基础数据类型及常量绑定 |
| **[log](https://crates.io/crates/log)** | MIT / Apache-2.0 | 轻量级结构化日志门面库 |

完整许可文本详见 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。

---

## 📄 许可证

详见 [LICENSE.md](LICENSE.md)。
