# Third-Party Notices & Licenses (v2.0)

THLNTFS v2.0 utilizes permissive open-source components that run natively in user space within App Sandbox, fully compliant with Mac App Store distribution terms.

| Component | License | Source | Usage |
|---|---|---|---|
| [rust-fs-ntfs](https://github.com/antimatter-studios/rust-fs-ntfs) | Apache-2.0 OR MIT | `crates.io/crates/rust-fs-ntfs` | Pure-Rust user-space NTFS read/write engine statically compiled into `libthlntfs_ntfs.a`. |
| [rust-fs-core](https://github.com/antimatter-studios/rust-fs-core) | Apache-2.0 OR MIT | `crates.io/crates/rust-fs-core` | Block-device & LRU caching substrate for callback-backed I/O. |
| [libc](https://github.com/rust-lang/libc) | MIT OR Apache-2.0 | `crates.io/crates/libc` | Rust raw FFI bindings to platform C types. |
| [log](https://github.com/rust-lang/log) | MIT OR Apache-2.0 | `crates.io/crates/log` | Lightweight Rust logging facade. |

All third-party libraries above are dual-licensed under Apache-2.0 or MIT, with zero GPL dependencies.
