import Foundation

struct LocalSigningCertificate: Identifiable, Hashable, Sendable {
    let sha1: String
    let commonName: String
    let teamID: String
    let certType: String

    var id: String { sha1 }

    var displayTitle: String {
        if !teamID.isEmpty && !commonName.contains(teamID) {
            return "\(commonName) (\(teamID))"
        }
        return commonName
    }
}

struct LocalProvisioningProfile: Identifiable, Hashable, Sendable {
    let uuid: String
    let name: String
    let teamID: String
    let teamName: String
    let appIDPattern: String
    let expirationDate: Date?
    let url: URL
    let isAllDevicesProvisioned: Bool
    let deviceCount: Int

    var id: String { uuid }

    var isExpired: Bool {
        if let expirationDate {
            return expirationDate < Date()
        }
        return false
    }

    var displayTitle: String {
        let suffix = isExpired ? " [已过期]" : ""
        return "\(name) (\(teamID))\(suffix)"
    }
}

enum ResignError: LocalizedError {
    case unzipFailed(Int32)
    case appBundleNotFound
    case codesignFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .unzipFailed(let code):
            return "解压 IPA 失败（退出码 \(code)）。"
        case .appBundleNotFound:
            return "在 IPA 中未找到 Payload/*.app 目录。"
        case .codesignFailed(let target, let code):
            return "使用所选证书重签名 \(target) 失败（退出码 \(code)），请查看日志确认证书与描述文件是否匹配。"
        }
    }
}

enum SigningService {
    /// Lists all valid code-signing certificates from the user's macOS Keychain (including Xcode-logged-in Apple ID certs).
    static func fetchLocalCertificates() async -> [LocalSigningCertificate] {
        guard let result = try? await ShellRunner.run(
            executable: "/usr/bin/security",
            arguments: ["find-identity", "-v", "-p", "codesigning"]
        ), result.succeeded else {
            return []
        }

        // Line format: `  1) A1B2C3D4... "Apple Development: Name (TEAMID)"`
        let pattern = #"^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"(.+?)"\s*$"#
        let regex = try? NSRegularExpression(pattern: pattern)
        let teamRegex = try? NSRegularExpression(pattern: #"\(([A-Z0-9]{10})\)\s*$"#)

        var certs: [LocalSigningCertificate] = []
        var seenSHA1: Set<String> = []

        for line in result.stdout.components(separatedBy: .newlines) {
            guard let regex,
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let shaRange = Range(match.range(at: 1), in: line),
                  let nameRange = Range(match.range(at: 2), in: line) else {
                continue
            }

            let sha1 = String(line[shaRange]).uppercased()
            let commonName = String(line[nameRange])
            guard !seenSHA1.contains(sha1) else { continue }
            seenSHA1.insert(sha1)

            var teamID = ""
            if let teamRegex,
               let teamMatch = teamRegex.firstMatch(in: commonName, range: NSRange(commonName.startIndex..., in: commonName)),
               let tRange = Range(teamMatch.range(at: 1), in: commonName) {
                teamID = String(commonName[tRange])
            }

            let certType: String
            if commonName.localizedCaseInsensitiveContains("Development") || commonName.localizedCaseInsensitiveContains("Developer") {
                certType = "Development"
            } else if commonName.localizedCaseInsensitiveContains("Distribution") {
                certType = "Distribution"
            } else {
                certType = "Code Signing"
            }

            certs.append(LocalSigningCertificate(
                sha1: sha1,
                commonName: commonName,
                teamID: teamID,
                certType: certType
            ))
        }

        // Put Apple/iPhone certs first, Development before Distribution
        return certs.sorted { lhs, rhs in
            let lIsApple = lhs.commonName.contains("Apple ") || lhs.commonName.contains("iPhone ")
            let rIsApple = rhs.commonName.contains("Apple ") || rhs.commonName.contains("iPhone ")
            if lIsApple != rIsApple { return lIsApple }
            if lhs.certType != rhs.certType { return lhs.certType == "Development" }
            return lhs.commonName < rhs.commonName
        }
    }

    /// Scans Xcode's local Provisioning Profiles folders (supports Xcode 15 and Xcode 16+ paths).
    static func fetchLocalProvisioningProfiles() async -> [LocalProvisioningProfile] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidateDirs = [
            home.appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles"),
            home.appendingPathComponent("Library/MobileDevice/Provisioning Profiles")
        ]

        var profiles: [LocalProvisioningProfile] = []
        var seenUUIDs: Set<String> = []

        for dir in candidateDirs {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for fileURL in files where fileURL.pathExtension.lowercased() == "mobileprovision" {
                if let profile = await parseProvisioningProfile(at: fileURL),
                   !seenUUIDs.contains(profile.uuid) {
                    seenUUIDs.insert(profile.uuid)
                    profiles.append(profile)
                }
            }
        }

        return profiles.sorted { lhs, rhs in
            if lhs.isExpired != rhs.isExpired { return !lhs.isExpired }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func parseProvisioningProfile(at url: URL) async -> LocalProvisioningProfile? {
        guard let plist = await IPAInspector.decodeMobileProvision(at: url) else {
            return nil
        }
        let uuid = plist["UUID"] as? String ?? url.deletingPathExtension().lastPathComponent
        let name = plist["Name"] as? String ?? url.deletingPathExtension().lastPathComponent
        let teamID = (plist["TeamIdentifier"] as? [String])?.first ?? ""
        let teamName = plist["TeamName"] as? String ?? ""
        let expirationDate = plist["ExpirationDate"] as? Date
        let entitlements = plist["Entitlements"] as? [String: Any]
        let appIDPattern = entitlements?["application-identifier"] as? String ?? ""
        let isAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false
        let devices = plist["ProvisionedDevices"] as? [String] ?? []

        return LocalProvisioningProfile(
            uuid: uuid,
            name: name,
            teamID: teamID,
            teamName: teamName,
            appIDPattern: appIDPattern,
            expirationDate: expirationDate,
            url: url,
            isAllDevicesProvisioned: isAllDevices,
            deviceCount: devices.count
        )
    }

    /// Re-signs an `.ipa` or `.app` with a selected local certificate (and optional provisioning profile)
    /// and returns the re-signed `.app` bundle URL ready for device installation.
    static func resignPackage(
        packageURL: URL,
        certificate: LocalSigningCertificate,
        profile: LocalProvisioningProfile?,
        handle: ProcessHandle,
        onLog: @escaping @Sendable (LogEntry.Level, String) -> Void
    ) async throws -> URL {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iOSDeployer_Resign_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let appURL: URL
        if packageURL.pathExtension.lowercased() == "ipa" {
            onLog(.info, "正在解压 \(packageURL.lastPathComponent) 准备重签名...")
            let unzipRes = try await ShellRunner.run(
                executable: "/usr/bin/unzip",
                arguments: ["-q", packageURL.path, "-d", workDir.path],
                handle: handle
            )
            guard unzipRes.succeeded else {
                throw ResignError.unzipFailed(unzipRes.exitCode)
            }
            let payloadDir = workDir.appendingPathComponent("Payload")
            guard let foundApp = (try? FileManager.default.contentsOfDirectory(
                at: payloadDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ))?.first(where: { $0.pathExtension.lowercased() == "app" }) else {
                throw ResignError.appBundleNotFound
            }
            appURL = foundApp
        } else {
            let copiedApp = workDir.appendingPathComponent(packageURL.lastPathComponent)
            try FileManager.default.copyItem(at: packageURL, to: copiedApp)
            appURL = copiedApp
        }

        // 1. Replace embedded.mobileprovision if a local profile was selected
        let embeddedProvURL = appURL.appendingPathComponent("embedded.mobileprovision")
        if let profile {
            onLog(.info, "嵌入描述文件：\(profile.name)（\(profile.teamID)）")
            if FileManager.default.fileExists(atPath: embeddedProvURL.path) {
                try? FileManager.default.removeItem(atPath: embeddedProvURL.path)
            }
            try FileManager.default.copyItem(at: profile.url, to: embeddedProvURL)
        }

        // 2. Extract Entitlements plist from embedded.mobileprovision (if present)
        var entitlementsURL: URL?
        if FileManager.default.fileExists(atPath: embeddedProvURL.path),
           let plist = await IPAInspector.decodeMobileProvision(at: embeddedProvURL),
           let entitlements = plist["Entitlements"] as? [String: Any],
           let entData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0) {
            let entFile = workDir.appendingPathComponent("entitlements.plist")
            try entData.write(to: entFile)
            entitlementsURL = entFile
        }

        // 3. Sign nested frameworks, dylibs, and extensions first (innermost -> outermost)
        let nestedTargets = findNestedSignableItems(in: appURL)
        for item in nestedTargets {
            try Task.checkCancellation()
            onLog(.info, "正在签名嵌套组件：\(item.lastPathComponent)")
            let res = try await ShellRunner.run(
                executable: "/usr/bin/codesign",
                arguments: ["-f", "-s", certificate.sha1, "--timestamp=none", item.path],
                handle: handle
            )
            if !res.succeeded {
                if !res.stderr.isEmpty { onLog(.error, res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
                throw ResignError.codesignFailed(item.lastPathComponent, res.exitCode)
            }
        }

        // 4. Sign main .app bundle
        var mainArgs = ["-f", "-s", certificate.sha1, "--timestamp=none"]
        if let entitlementsURL {
            mainArgs.append(contentsOf: ["--entitlements", entitlementsURL.path])
        }
        mainArgs.append(appURL.path)

        onLog(.command, "codesign \(mainArgs.joined(separator: " "))")
        let mainRes = try await ShellRunner.run(
            executable: "/usr/bin/codesign",
            arguments: mainArgs,
            handle: handle
        ) { chunk, isError in
            for line in chunk.components(separatedBy: .newlines) where !line.isEmpty {
                onLog(isError ? .output : .output, line)
            }
        }

        guard mainRes.succeeded else {
            throw ResignError.codesignFailed(appURL.lastPathComponent, mainRes.exitCode)
        }

        onLog(.success, "重签名完成：已切换为证书「\(certificate.commonName)」")
        return appURL
    }

    private static func findNestedSignableItems(in appURL: URL) -> [URL] {
        let signableExtensions: Set<String> = ["dylib", "framework", "appex", "app"]
        guard let enumerator = FileManager.default.enumerator(
            at: appURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var items: [URL] = []
        for case let fileURL as URL in enumerator {
            if signableExtensions.contains(fileURL.pathExtension.lowercased()) {
                items.append(fileURL)
            }
        }
        // Deepest paths first so nested dylibs inside frameworks get signed before their parent framework
        return items.sorted { $0.pathComponents.count > $1.pathComponents.count }
    }
}
