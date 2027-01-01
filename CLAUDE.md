# THLNTFS

> Project guide for AI agents and contributors (mirrored via [`AGENTS.md`](AGENTS.md)).
> User-facing documentation lives in [`README.md`](README.md), [`SUPPORT.md`](SUPPORT.md), and [`PRIVACY.md`](PRIVACY.md).

**THLNTFS** (`com.never88gone.thlntfs`) is a native macOS NTFS read/write driver and disk manager built on **Apple FSKit (`FSUnaryFileSystem`)** and a **pure-Rust user-space NTFS engine** (`engine/`, powered by `rust-fs-ntfs` + `rust-fs-core`). Both the host GUI app and the `THLNTFSFileSystem` `.appex` extension run strictly inside **App Sandbox** with zero kernel extensions (KEXT), zero SIP modification, and full **Mac App Store** compatibility.

## Architecture & Module Map

- **`engine/`** — Rust `staticlib`/`rlib` (`thlntfs-ntfs-engine`, Apache-2.0 OR MIT) exposing C ABI defined in [`engine/include/thlntfs_ntfs.h`](engine/include/thlntfs_ntfs.h):
  - `src/lib.rs`: Volume mount/unmount, `$UpCase` caching, 32 MiB LRU block cache (`CachingDevice`), `$LogFile` replay, and volume statistics.
  - `src/ops.rs`: Directory lookup, batched `thlntfs_readdir_with_attrs`, MFT attribute mapping, read/pwrite, and data mapping-run capacity growth.
  - `src/mutations.rs`: Item creation, symlinks, hardlinks, same-dir & cross-dir atomic move/overwrite, `$BITMAP:$I30` capacity expansion, unlink/rmdir, `fsck`, `mkfs`, and volume label updates.
- **`extension/`** — FSKit System Extension (`com.never88gone.thlntfs.filesystem`):
  - `NTFSFileSystem.swift`: `FSUnaryFileSystem` + `FSManageableResourceMaintenanceOperations` (`probeResource`, `loadResource`, `startCheck`, `startFormat`).
  - `NTFSVolume.swift`: `FSVolume.Operations`, `ReadWriteOperations`, `PathConfOperations`, `RenameOperations`.
  - `BlockDeviceIO.swift`: Sector-aligned read/write/RMW adapter bridging `FSBlockDeviceResource` to Rust callbacks.
  - `RustNTFSBridge.swift`: Swift/C ABI attribute mapping and POSIX error translation.
- **`gui/`** — SwiftUI Menu Bar + Disk Management App (`com.never88gone.thlntfs`):
  - `Drives/`: Native IOKit (`IOMedia`) + `DiskArbitration` real-time disk discovery and `IOBlockStorageDriver` hardware throughput sampling (zero fake/mocked disks).
  - `FSKit/`: `FSExtension` status detection via `FSClient.shared.installedExtensions` and System Settings deep links.
  - `Actions/`: Sandbox-safe `NSWorkspace.unmountAndEjectDevice`, Security-Scoped Bookmark directory grants (volume rename / `.metadata_never_index` Spotlight toggle), Finder reveal, and `UNUserNotificationCenter` notifications.
  - `Views/`: Main split window, menu-bar popover, Preferences (`General`, `Driver Performance`, `FSKit Extension`, `Diagnostics & About`), and localization (`zh-Hans` / `en`).
- **`shared/`** — Cross-target constants ([`shared/AppConstants.swift`](shared/AppConstants.swift)) and App Store privacy manifest ([`shared/PrivacyInfo.xcprivacy`](shared/PrivacyInfo.xcprivacy)).
- **`AppConfig.xcconfig`** — Single source of truth for `APP_DISPLAY_NAME`, `APP_VERSION`, and `APP_BUILD_NUMBER`.

## Non-Negotiables

- **Minimum OS:** **macOS 15.4** (strictly required by Apple's `FSKIT_API_AVAILABILITY_V1`). Universal Binary (`arm64` + `x86_64`). Do not lower deployment target below `15.4`.
- **App Sandbox & Permissive Licensing:** Both app and `.appex` must stay `com.apple.security.app-sandbox = true`. Never introduce GPL/LGPL dependencies or privileged helpers / root shell-outs inside sandboxed targets.
- **No Fake Data / No Dummy Controls:** Every displayed disk, partition slice, capacity metric, I/O speed, and toggle must come from real hardware/filesystem state.
- **Device Validation:** Any BSD device identifier must pass `AppConstants.validateDevice(_:)` (`^disk\d+(?:s\d+)+$`); internal root disks are strictly protected from destructive operations or writes.
- **Localization:** User-facing strings must be localized in both `gui/Resources/zh-Hans.lproj/Localizable.strings` and `gui/Resources/en.lproj/Localizable.strings`.

## Build & Verification Commands

- Rust static library (universal): `./build/build-rust.sh`
- Rust unit & integration tests: `cd engine && cargo test`
- Generate Xcode project & build: `xcodegen generate && xcodebuild -project THLNTFS.xcodeproj -scheme THLNTFS -configuration Release build`
- Swift unit tests: `xcodebuild -project THLNTFS.xcodeproj -scheme THLNTFSTests -destination 'platform=macOS' test`
- Preflight & signing audit: `./build/preflight.sh`
- Bump build number (`YYDDDHHMM`): `./build/bump-build.sh`
