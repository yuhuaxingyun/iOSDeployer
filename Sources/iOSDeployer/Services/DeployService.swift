import Foundation

enum DeployError: LocalizedError {
    case noProjectFound(String)
    case noSchemesFound
    case buildFailed(Int32)
    case builtAppNotFound
    case noInstallToolAvailable
    case installFailed(Int32)
    case launchFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .noProjectFound(let path):
            return "在所选路径中未找到 .xcworkspace 或 .xcodeproj：\(path)"
        case .noSchemesFound:
            return "未能解析到可用的 Scheme，请确认已安装完整 Xcode 且项目配置正常。"
        case .buildFailed(let code):
            return "xcodebuild 编译失败（退出码 \(code)），请查看下方日志。"
        case .builtAppNotFound:
            return "编译完成，但未在输出目录找到生成的 .app 包。"
        case .noInstallToolAvailable:
            return "未检测到安装工具（devicectl / ideviceinstaller / ios-deploy）。"
        case .installFailed(let code):
            return "安装到设备失败（退出码 \(code)），请检查设备信任状态、签名证书和描述文件。"
        case .launchFailed(let code):
            return "应用已安装，但自动启动失败（退出码 \(code)），可在设备上手动打开。"
        }
    }
}

enum DeployService {
    /// Resolves a user-selected file or folder to an `.xcworkspace` or `.xcodeproj` and loads its schemes.
    static func inspectProject(at selectedURL: URL) async throws -> ProjectTargetInfo {
        let resolvedURL: URL
        let ext = selectedURL.pathExtension.lowercased()

        if ext == "xcworkspace" || ext == "xcodeproj" {
            resolvedURL = selectedURL
        } else {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: selectedURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []

            if let workspace = contents.first(where: { $0.pathExtension.lowercased() == "xcworkspace" }) {
                resolvedURL = workspace
            } else if let project = contents.first(where: { $0.pathExtension.lowercased() == "xcodeproj" }) {
                resolvedURL = project
            } else {
                throw DeployError.noProjectFound(selectedURL.path)
            }
        }

        let isWorkspace = resolvedURL.pathExtension.lowercased() == "xcworkspace"
        let flag = isWorkspace ? "-workspace" : "-project"

        let result = try await ShellRunner.run(
            executable: "/usr/bin/xcodebuild",
            arguments: ["-list", "-json", flag, resolvedURL.path]
        )

        var schemes: [String] = []
        if result.succeeded,
           let data = result.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let workspaceDict = json["workspace"] as? [String: Any],
               let list = workspaceDict["schemes"] as? [String] {
                schemes = list
            } else if let projectDict = json["project"] as? [String: Any],
                      let list = projectDict["schemes"] as? [String] {
                schemes = list
            }
        }

        return ProjectTargetInfo(
            url: resolvedURL,
            isWorkspace: isWorkspace,
            schemes: schemes
        )
    }

    /// Inspects an Xcode project's resolved App Info (Name, Bundle ID, Version) and Signing Certificate
    /// before building, using `xcodebuild -showBuildSettings` (with `project.pbxproj` fallback)
    /// matched against local Xcode provisioning profiles and Keychain certificates.
    static func inspectProjectMetadata(
        target: ProjectTargetInfo,
        scheme: String,
        configuration: BuildConfiguration
    ) async -> IPAMetadata {
        var settings: [String: String] = [:]

        if !scheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let flag = target.isWorkspace ? "-workspace" : "-project"
            if let result = try? await ShellRunner.run(
                executable: "/usr/bin/xcodebuild",
                arguments: [
                    "-showBuildSettings",
                    flag, target.url.path,
                    "-scheme", scheme,
                    "-configuration", configuration.rawValue
                ]
            ), result.succeeded {
                settings = parseBuildSettings(result.stdout)
            }
        }

        // Fallback: parse project.pbxproj directly when xcodebuild is unavailable or empty
        if settings.isEmpty {
            settings = parsePbxprojFallback(for: target.url)
        }

        // Read Info.plist on disk if referenced to fill display name / version if needed
        var infoPlistDict: [String: Any] = [:]
        if let srcRoot = settings["SRCROOT"], let plistRel = settings["INFOPLIST_FILE"] {
            let plistURL = plistRel.hasPrefix("/")
                ? URL(fileURLWithPath: plistRel)
                : URL(fileURLWithPath: srcRoot).appendingPathComponent(plistRel)
            if let data = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                infoPlistDict = plist
            }
        }

        func cleanValue(_ value: String?) -> String {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !v.isEmpty,
                  !v.contains("$("),
                  !v.contains("${") else {
                return ""
            }
            return v
        }

        let appName = [
            cleanValue(settings["INFOPLIST_KEY_CFBundleDisplayName"]),
            cleanValue(infoPlistDict["CFBundleDisplayName"] as? String),
            cleanValue(infoPlistDict["CFBundleName"] as? String),
            cleanValue(settings["PRODUCT_NAME"]),
            cleanValue(settings["TARGET_NAME"]),
            target.url.deletingPathExtension().lastPathComponent
        ].first(where: { !$0.isEmpty }) ?? target.displayName

        let bundleID = [
            cleanValue(settings["PRODUCT_BUNDLE_IDENTIFIER"]),
            cleanValue(infoPlistDict["CFBundleIdentifier"] as? String)
        ].first(where: { !$0.isEmpty }) ?? "未知"

        let shortVersion = [
            cleanValue(settings["MARKETING_VERSION"]),
            cleanValue(infoPlistDict["CFBundleShortVersionString"] as? String)
        ].first(where: { !$0.isEmpty }) ?? ""

        let buildVersion = [
            cleanValue(settings["CURRENT_PROJECT_VERSION"]),
            cleanValue(infoPlistDict["CFBundleVersion"] as? String)
        ].first(where: { !$0.isEmpty }) ?? ""

        let devTeam = cleanValue(settings["DEVELOPMENT_TEAM"])
        let profileSpecifier = cleanValue(settings["PROVISIONING_PROFILE_SPECIFIER"])
        let codeSignIdentity = cleanValue(settings["CODE_SIGN_IDENTITY"])

        // Match local Xcode provisioning profile & certificate
        async let profilesTask = SigningService.fetchLocalProvisioningProfiles()
        async let certsTask = SigningService.fetchLocalCertificates()
        let (localProfiles, localCerts) = await (profilesTask, certsTask)

        var signingInfo: SigningCertificateInfo?
        if let matchedProfile = matchProvisioningProfile(
            profiles: localProfiles,
            specifier: profileSpecifier,
            teamID: devTeam,
            bundleID: bundleID
        ) {
            signingInfo = await IPAInspector.inspectSigning(
                appBundleURL: nil,
                mobileprovisionURL: matchedProfile.url
            )
        } else if !devTeam.isEmpty || !codeSignIdentity.isEmpty {
            let matchedCert = localCerts.first { cert in
                (!devTeam.isEmpty && cert.teamID == devTeam)
                    || (!codeSignIdentity.isEmpty && cert.commonName.localizedCaseInsensitiveContains(codeSignIdentity))
            }
            let certName = matchedCert?.commonName ?? (codeSignIdentity.isEmpty ? "自动签名" : codeSignIdentity)
            signingInfo = SigningCertificateInfo(
                certificateName: certName,
                issuer: "",
                teamName: "",
                teamIdentifier: devTeam.isEmpty ? (matchedCert?.teamID ?? "") : devTeam,
                profileName: profileSpecifier.isEmpty ? "Xcode 自动管理" : profileSpecifier,
                signingType: certName.localizedCaseInsensitiveContains("Distribution") ? "Distribution" : "Development (开发调试)",
                certificateNotAfter: nil,
                profileExpirationDate: nil,
                sha1Fingerprint: matchedCert?.sha1 ?? "",
                provisionedDeviceUDIDs: [],
                isAllDevicesProvisioned: false
            )
        }

        return IPAMetadata(
            url: target.url,
            appName: appName,
            bundleIdentifier: bundleID,
            shortVersion: shortVersion,
            buildVersion: buildVersion,
            fileSizeBytes: 0,
            signingInfo: signingInfo
        )
    }

    private static func matchProvisioningProfile(
        profiles: [LocalProvisioningProfile],
        specifier: String,
        teamID: String,
        bundleID: String
    ) -> LocalProvisioningProfile? {
        // 1. Exact specifier match (name or UUID)
        if !specifier.isEmpty,
           let exact = profiles.first(where: { $0.name == specifier || $0.uuid.caseInsensitiveCompare(specifier) == .orderedSame }) {
            return exact
        }

        // Filter by teamID when known
        let teamScoped = teamID.isEmpty ? profiles : profiles.filter { $0.teamID == teamID }
        let candidates = teamScoped.isEmpty ? profiles : teamScoped

        // 2. Exact bundle ID match (appIDPattern is "<TEAMID>.<bundleID>")
        if bundleID != "未知" && !bundleID.isEmpty {
            if let exactApp = candidates.first(where: { !$0.isExpired && matchesAppID($0.appIDPattern, bundleID: bundleID, wildcardAllowed: false) }) {
                return exactApp
            }
            // 3. Wildcard match (e.g. "LDMAR59V68.*" or "LDMAR59V68.com.company.*")
            if let wildcardApp = candidates.first(where: { !$0.isExpired && matchesAppID($0.appIDPattern, bundleID: bundleID, wildcardAllowed: true) }) {
                return wildcardApp
            }
        }

        // 4. First non-expired profile for the team
        if !teamID.isEmpty {
            return candidates.first(where: { !$0.isExpired }) ?? candidates.first
        }
        return nil
    }

    private static func matchesAppID(_ appIDPattern: String, bundleID: String, wildcardAllowed: Bool) -> Bool {
        guard let dotIndex = appIDPattern.firstIndex(of: ".") else { return false }
        let pattern = String(appIDPattern[appIDPattern.index(after: dotIndex)...])
        if pattern == bundleID {
            return true
        }
        guard wildcardAllowed else { return false }
        if pattern == "*" {
            return true
        }
        if pattern.hasSuffix("*") {
            let prefix = String(pattern.dropLast())
            return bundleID.hasPrefix(prefix)
        }
        return false
    }

    private static func parseBuildSettings(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let eqRange = line.range(of: " = ") else { continue }
            let key = String(line[..<eqRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(line[eqRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    private static func parsePbxprojFallback(for projectURL: URL) -> [String: String] {
        var pbxURL = projectURL.appendingPathComponent("project.pbxproj")
        if projectURL.pathExtension.lowercased() == "xcworkspace" {
            let dir = projectURL.deletingLastPathComponent()
            if let proj = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
                .first(where: { $0.pathExtension.lowercased() == "xcodeproj" }) {
                pbxURL = proj.appendingPathComponent("project.pbxproj")
            }
        }
        guard let text = try? String(contentsOf: pbxURL, encoding: .utf8) else {
            return [:]
        }

        let keys = [
            "PRODUCT_BUNDLE_IDENTIFIER",
            "DEVELOPMENT_TEAM",
            "MARKETING_VERSION",
            "CURRENT_PROJECT_VERSION",
            "INFOPLIST_KEY_CFBundleDisplayName",
            "PRODUCT_NAME",
            "PROVISIONING_PROFILE_SPECIFIER",
            "CODE_SIGN_IDENTITY"
        ]
        var result: [String: String] = [:]
        for key in keys {
            let pattern = #"\b\#(key)\b[^=]*=\s*"?([^";\n]+)"?;"#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let valRange = Range(match.range(at: 1), in: text) {
                let val = String(text[valRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty && !val.contains("$(") {
                    result[key] = val
                }
            }
        }
        return result
    }

    /// Builds an Xcode project/workspace for the target device and returns the built `.app` URL and bundle ID.
    static func buildProject(
        target: ProjectTargetInfo,
        scheme: String,
        configuration: BuildConfiguration,
        cleanFirst: Bool,
        allowProvisioningUpdates: Bool,
        signingCertificate: LocalSigningCertificate?,
        provisioningProfile: LocalProvisioningProfile?,
        device: ConnectedDevice,
        handle: ProcessHandle,
        onLog: @escaping @Sendable (LogEntry.Level, String) -> Void
    ) async throws -> (appURL: URL, bundleID: String?) {
        let derivedDataURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("iOSDeployer_DerivedData_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: derivedDataURL, withIntermediateDirectories: true)

        var args: [String] = [
            target.isWorkspace ? "-workspace" : "-project",
            target.url.path,
            "-scheme", scheme,
            "-configuration", configuration.rawValue,
            "-destination", "id=\(device.udid)",
            "-derivedDataPath", derivedDataURL.path
        ]

        if allowProvisioningUpdates {
            args.append("-allowProvisioningUpdates")
        }

        let effectiveTeam = signingCertificate?.teamID ?? provisioningProfile?.teamID ?? ""
        if !effectiveTeam.isEmpty {
            args.append("DEVELOPMENT_TEAM=\(effectiveTeam)")
        }

        if let signingCertificate {
            args.append("CODE_SIGN_IDENTITY=\(signingCertificate.sha1)")
        }

        if let provisioningProfile {
            args.append("CODE_SIGN_STYLE=Manual")
            args.append("PROVISIONING_PROFILE_SPECIFIER=\(provisioningProfile.uuid)")
        }

        if cleanFirst {
            args.append("clean")
        }
        args.append("build")

        onLog(.command, "xcodebuild \(args.joined(separator: " "))")

        let result = try await ShellRunner.run(
            executable: "/usr/bin/xcodebuild",
            arguments: args,
            currentDirectory: target.url.deletingLastPathComponent(),
            handle: handle
        ) { chunk, isError in
            for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                onLog(isError ? .error : .output, line)
            }
        }

        guard result.succeeded else {
            throw DeployError.buildFailed(result.exitCode)
        }

        let productsDir = derivedDataURL
            .appendingPathComponent("Build")
            .appendingPathComponent("Products")
            .appendingPathComponent("\(configuration.rawValue)-iphoneos")

        guard let items = try? FileManager.default.contentsOfDirectory(
            at: productsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ),
              let appURL = items.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw DeployError.builtAppNotFound
        }

        let meta = IPAInspector.inspectAppBundle(url: appURL)
        let bundleID = meta.bundleIdentifier == "未知" ? nil : meta.bundleIdentifier
        onLog(.info, "编译产物：\(appURL.lastPathComponent)（Bundle ID: \(bundleID ?? "未知")）")
        return (appURL, bundleID)
    }

    /// Installs an `.ipa` or `.app` onto the selected device using the best available tool.
    static func installPackage(
        at packageURL: URL,
        to device: ConnectedDevice,
        env: EnvironmentStatus,
        handle: ProcessHandle,
        onLog: @escaping @Sendable (LogEntry.Level, String) -> Void
    ) async throws {
        // 1. Primary: xcrun devicectl (supports both .ipa and .app on iOS 17+ / Xcode 15+)
        if env.hasDeviceCtl {
            let targetID = device.source == .devicectl ? device.id : device.udid
            let args = ["devicectl", "device", "install", "app", "--device", targetID, packageURL.path]
            onLog(.command, "xcrun \(args.joined(separator: " "))")

            let result = try await ShellRunner.run(
                executable: "/usr/bin/xcrun",
                arguments: args,
                handle: handle
            ) { chunk, isError in
                for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                    onLog(isError ? .error : .output, line)
                }
            }

            if result.succeeded {
                return
            }
            throw DeployError.installFailed(result.exitCode)
        }

        // 2. Fallback: ideviceinstaller (for .ipa)
        if packageURL.pathExtension.lowercased() == "ipa",
           let ideviceinstallerPath = await ShellRunner.which("ideviceinstaller") {
            let args = ["-u", device.udid, "-i", packageURL.path]
            onLog(.command, "ideviceinstaller \(args.joined(separator: " "))")

            let result = try await ShellRunner.run(
                executable: ideviceinstallerPath,
                arguments: args,
                handle: handle
            ) { chunk, isError in
                for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                    onLog(isError ? .error : .output, line)
                }
            }

            if result.succeeded {
                return
            }
            throw DeployError.installFailed(result.exitCode)
        }

        // 3. Fallback: ios-deploy (needs .app bundle; unzip .ipa if necessary)
        if let iosDeployPath = await ShellRunner.which("ios-deploy") {
            var bundleURL = packageURL
            var tempUnzipDir: URL?

            if packageURL.pathExtension.lowercased() == "ipa" {
                let tempDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("iOSDeployer_Unzip_\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                tempUnzipDir = tempDir

                onLog(.info, "正在解压 IPA 供 ios-deploy 安装...")
                let unzipRes = try await ShellRunner.run(
                    executable: "/usr/bin/unzip",
                    arguments: ["-q", packageURL.path, "-d", tempDir.path],
                    handle: handle
                )
                guard unzipRes.succeeded else {
                    throw DeployError.installFailed(unzipRes.exitCode)
                }

                let payloadDir = tempDir.appendingPathComponent("Payload")
                guard let app = (try? FileManager.default.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil))?
                    .first(where: { $0.pathExtension.lowercased() == "app" }) else {
                    throw DeployError.builtAppNotFound
                }
                bundleURL = app
            }

            defer {
                if let tempUnzipDir {
                    try? FileManager.default.removeItem(at: tempUnzipDir)
                }
            }

            let args = ["--id", device.udid, "--bundle", bundleURL.path]
            onLog(.command, "ios-deploy \(args.joined(separator: " "))")

            let result = try await ShellRunner.run(
                executable: iosDeployPath,
                arguments: args,
                handle: handle
            ) { chunk, isError in
                for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                    onLog(isError ? .error : .output, line)
                }
            }

            if result.succeeded {
                return
            }
            throw DeployError.installFailed(result.exitCode)
        }

        throw DeployError.noInstallToolAvailable
    }

    /// Launches an installed app on the target device via `devicectl`.
    static func launchApp(
        bundleID: String,
        on device: ConnectedDevice,
        env: EnvironmentStatus,
        handle: ProcessHandle,
        onLog: @escaping @Sendable (LogEntry.Level, String) -> Void
    ) async throws {
        guard env.hasDeviceCtl else {
            onLog(.info, "当前环境未启用 devicectl，跳过自动启动，请在设备上手动打开应用。")
            return
        }
        let targetID = device.source == .devicectl ? device.id : device.udid
        let args = ["devicectl", "device", "process", "launch", "--device", targetID, bundleID]
        onLog(.command, "xcrun \(args.joined(separator: " "))")

        let result = try await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: args,
            handle: handle
        ) { chunk, isError in
            for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                onLog(isError ? .error : .output, line)
            }
        }

        if !result.succeeded {
            throw DeployError.launchFailed(result.exitCode)
        }
    }
}
