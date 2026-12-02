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

### mac metadata

```sh
[bundle exec] fastlane mac metadata
```

仅同步 App Store 元数据与截图（不重新上传安装包）

### mac submit_existing

```sh
[bundle exec] fastlane mac submit_existing
```

同步元数据、截图并提交 Mac App Store 审核（绑定已上传的 1.0.0 Build）

### mac release

```sh
[bundle exec] fastlane mac release
```

全自动归档构建、导出 pkg 并上传提交 Mac App Store

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
