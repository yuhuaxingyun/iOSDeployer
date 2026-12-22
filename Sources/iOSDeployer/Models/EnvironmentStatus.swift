import Foundation

struct EnvironmentStatus: Sendable, Equatable {
    let hasXcodeBuild: Bool
    let hasDeviceCtl: Bool
    let hasIdevicesInstaller: Bool
    let hasIosDeploy: Bool
    let xcodeVersionText: String?

    var canBuildProject: Bool {
        hasXcodeBuild
    }

    var canInstallIPA: Bool {
        hasDeviceCtl || hasIdevicesInstaller || hasIosDeploy
    }

    var summaryWarning: String? {
        if !hasXcodeBuild && !canInstallIPA {
            return "未检测到完整 Xcode 或安装工具。请安装 Xcode 并执行 sudo xcode-select -s /Applications/Xcode.app，或通过 Homebrew 安装 libimobiledevice / ideviceinstaller。"
        }
        if !hasXcodeBuild {
            return "未检测到 xcodebuild（当前仅命令行工具），仅支持安装 IPA，无法编译项目。"
        }
        return nil
    }
}
