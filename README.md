# iOSDeployer

原生 SwiftUI macOS 桌面工具，支持选择 Xcode 项目或 `.ipa` / `.app` 安装包，将其打包并安装到已连接的 iPhone / iPad 设备，支持多设备手动切换、签名证书解析与本机 Xcode 证书重签名。

## 核心功能

- **多设备检测与手动切换**：自动识别 USB / Wi-Fi 连接的 iPhone 与 iPad（依次兼容 `xcrun devicectl`、`xcrun xctrace`、`libimobiledevice`、`ios-deploy` 及 USB 硬件探测），支持左侧设备栏与顶部下拉菜单随时切换。
- **项目打包并安装**：选择或拖入 `.xcworkspace`、`.xcodeproj` 或项目目录，自动读取可用 Scheme、应用名称、Bundle ID、版本号及当前项目签名证书信息，一键编译并安装到目标设备。
- **IPA 直接安装与证书解析**：选择或拖入 `.ipa` / `.app`，自动展示应用信息、签名证书、签名类型、开发团队、描述文件、有效期、SHA-1 指纹与当前设备 UDID 授权校验。
- **切换本机 Xcode 已登录证书**：支持直接读取本机钥匙串/Xcode 证书与描述文件，在项目构建时覆盖签名或在 IPA 安装前自动重签名。
- **实时控制台**：流式输出编译与安装日志，支持复制、清空和随时取消任务。

## 下载与安装

前往本仓库右侧 **Releases** 页面下载最新版安装包（提供 `.dmg` 与 `.pkg` 两种格式）：

- **`.dmg` 拖拽安装（推荐）**：双击打开镜像，将 `iOSDeployer.app` 拖入右侧 `Applications` 文件夹即可安装，无需管理员密码。
- **`.pkg` 向导安装**：在访达「下载」文件夹中右键点击安装包 → 选择「打开」，按安装器提示安装到 `/Applications/iOSDeployer.app`（不要直接在浏览器下载栏点击）。

> **首次打开说明**：安装包采用本地临时签名（未使用付费 Developer ID 公证）。首次打开若系统提示「无法验证开发者」，只需在**系统设置 → 隐私与安全性**中点击一次「仍要打开」（或右键安装包选择「打开」）即可永久正常使用；如极少数情况提示「已损坏」，在终端执行 `xattr -cr /Applications/iOSDeployer.app` 即可。

## 本地开发与打包

```bash
# 直接运行
swift run

# 打包 .app、.pkg 与 .dmg 安装包
bash scripts/package_installer.sh
```
