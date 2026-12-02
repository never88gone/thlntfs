<p align="center">
  <img src="docs/screenshots/01_app_icon.png" width="96" height="96" alt="THLNTFS Icon"><br>
  <h1 align="center">THLNTFS for Mac (v2.0)</h1>
</p>

<p align="center">
  <strong>基于 Apple FSKit 与纯 Rust 引擎的现代化 NTFS 外置磁盘工具</strong><br>
  100% App Sandbox · 零内核扩展 · 免关闭 SIP · Universal (Apple Silicon & Intel)
</p>

---

## ✨ v2.0 核心特性

- **Apple 原生 FSKit 扩展**：通过用户态 `FSModule` (`THLNTFSFileSystem.appex`) 原生接入 macOS，免 root 助手、免关闭 SIP、支持 Mac App Store 分发合规。
- **纯 Rust 内存安全引擎**：底层采用纯 Rust 用户态 NTFS 驱动引擎，支持读写、目录索引、空间回收与脏位检测。
- **全沙箱运行与优雅界面**：原生 SwiftUI 菜单栏面板与独立主管理窗口，支持中英双语与浅/深色外观。

> **系统要求**：macOS 15.4 (Sequoia) 及以上版本（推荐 macOS 26 / 27），支持 Apple Silicon 与 Intel。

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

详细架构与上架设计参见 [docs/PRD-v2.0.md](docs/PRD-v2.0.md)。

---

## 🧱 第三方开源库

THLNTFS v2.0 仅引入宽松开源许可（Apache-2.0 / MIT）的纯 Rust 组件，无任何 GPL 依赖。在 App 内 **偏好设置 -> 诊断与关于** 中也可查看：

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
