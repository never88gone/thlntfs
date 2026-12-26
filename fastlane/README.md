fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## Mac

### mac sync_config

```sh
[bundle exec] fastlane mac sync_config
```

同步单一配置源文件 AppConfig.xcconfig 中的应用名称到 Fastlane 元数据

### mac metadata

```sh
[bundle exec] fastlane mac metadata
```

仅同步 App Store 元数据与截图（自动从 AppConfig.xcconfig 读取版本）

### mac submit_existing

```sh
[bundle exec] fastlane mac submit_existing
```

同步元数据、截图并提交 Mac App Store 审核（绑定 AppConfig.xcconfig 中指定的版本和编译号）

### mac deliver_pkg

```sh
[bundle exec] fastlane mac deliver_pkg
```

上传已签名的 MAS PKG 并同步元数据、截图并提交 Mac App Store 审核

### mac release

```sh
[bundle exec] fastlane mac release
```

按 年+年内第几天+时分 自动刷新编译号、归档构建并上传提交 Mac App Store

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
