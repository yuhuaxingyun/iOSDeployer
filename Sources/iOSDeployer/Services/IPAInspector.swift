import Foundation

enum IPAInspector {
    static func inspect(url: URL) async throws -> IPAMetadata {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        if url.pathExtension.lowercased() == "app" {
            return await inspectAppBundleAsync(url: url, fileSize: size)
        }

        // List entries inside IPA to locate Payload/*.app/Info.plist and embedded.mobileprovision
        let listResult = try await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-Z1", url.path]
        )
        guard listResult.succeeded else {
            throw NSError(
                domain: "IPAInspector",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "无法读取 IPA 内容，请确认文件未损坏。"]
            )
        }

        let entries = listResult.stdout.components(separatedBy: .newlines)
        let infoPlistEntry = entries.first(where: { entry in
            let parts = entry.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        })
        let provisionEntry = entries.first(where: { entry in
            let parts = entry.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "embedded.mobileprovision"
        })

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iosdeployer_inspect_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var appName = url.deletingPathExtension().lastPathComponent
        var bundleID = "未知"
        var shortVersion = ""
        var buildVersion = ""

        if let infoPlistEntry {
            let extractRes = try await ShellRunner.run(
                executable: "/usr/bin/unzip",
                arguments: ["-o", "-j", url.path, infoPlistEntry, "-d", tempDir.path]
            )
            let plistURL = tempDir.appendingPathComponent("Info.plist")
            if extractRes.succeeded,
               let plistData = try? Data(contentsOf: plistURL),
               let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] {
                appName = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? appName
                bundleID = plist["CFBundleIdentifier"] as? String ?? "未知"
                shortVersion = plist["CFBundleShortVersionString"] as? String ?? ""
                buildVersion = plist["CFBundleVersion"] as? String ?? ""
            }
        }

        var signingInfo: SigningCertificateInfo?
        if let provisionEntry {
            let extractProv = try await ShellRunner.run(
                executable: "/usr/bin/unzip",
                arguments: ["-o", "-j", url.path, provisionEntry, "-d", tempDir.path]
            )
            let provURL = tempDir.appendingPathComponent("embedded.mobileprovision")
            if extractProv.succeeded, FileManager.default.fileExists(atPath: provURL.path) {
                signingInfo = await inspectSigning(appBundleURL: nil, mobileprovisionURL: provURL)
            }
        }

        return IPAMetadata(
            url: url,
            appName: appName,
            bundleIdentifier: bundleID,
            shortVersion: shortVersion,
            buildVersion: buildVersion,
            fileSizeBytes: size,
            signingInfo: signingInfo
        )
    }

    static func inspectAppBundle(url: URL, fileSize: Int64? = nil) -> IPAMetadata {
        let size = fileSize ?? directorySize(url: url)
        let plistURL = url.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            let appName = (plist["CFBundleDisplayName"] as? String)
                ?? (plist["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let bundleID = plist["CFBundleIdentifier"] as? String ?? "未知"
            let shortVersion = plist["CFBundleShortVersionString"] as? String ?? ""
            let buildVersion = plist["CFBundleVersion"] as? String ?? ""
            return IPAMetadata(
                url: url,
                appName: appName,
                bundleIdentifier: bundleID,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                fileSizeBytes: size,
                signingInfo: nil
            )
        }
        return IPAMetadata(
            url: url,
            appName: url.deletingPathExtension().lastPathComponent,
            bundleIdentifier: "未知",
            shortVersion: "",
            buildVersion: "",
            fileSizeBytes: size,
            signingInfo: nil
        )
    }

    static func inspectAppBundleAsync(url: URL, fileSize: Int64? = nil) async -> IPAMetadata {
        let base = inspectAppBundle(url: url, fileSize: fileSize)
        let provURL = url.appendingPathComponent("embedded.mobileprovision")
        let existingProv = FileManager.default.fileExists(atPath: provURL.path) ? provURL : nil
        let signingInfo = await inspectSigning(appBundleURL: url, mobileprovisionURL: existingProv)

        return IPAMetadata(
            url: base.url,
            appName: base.appName,
            bundleIdentifier: base.bundleIdentifier,
            shortVersion: base.shortVersion,
            buildVersion: base.buildVersion,
            fileSizeBytes: base.fileSizeBytes,
            signingInfo: signingInfo
        )
    }

    // MARK: - Certificate & Provisioning Profile Parsing

    private struct ParsedX509 {
        var commonName: String = ""
        var issuer: String = ""
        var notAfter: Date?
        var sha1Fingerprint: String = ""
    }

    static func inspectSigning(
        appBundleURL: URL?,
        mobileprovisionURL: URL?
    ) async -> SigningCertificateInfo? {
        var certName = ""
        var issuer = ""
        var teamName = ""
        var teamIdentifier = ""
        var profileName = ""
        var signingType = "未知"
        var certNotAfter: Date?
        var profileExpDate: Date?
        var sha1 = ""
        var provisionedDevices: [String] = []
        var isAllDevices = false
        var embeddedCertData: Data?

        // 1. Parse embedded.mobileprovision if available
        if let provURL = mobileprovisionURL,
           let plist = await decodeMobileProvision(at: provURL) {
            profileName = plist["Name"] as? String ?? ""
            teamName = plist["TeamName"] as? String ?? ""
            if let teamIDs = plist["TeamIdentifier"] as? [String], let first = teamIDs.first {
                teamIdentifier = first
            }
            profileExpDate = plist["ExpirationDate"] as? Date
            provisionedDevices = plist["ProvisionedDevices"] as? [String] ?? []
            isAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false

            let entitlements = plist["Entitlements"] as? [String: Any]
            let getTaskAllow = (entitlements?["get-task-allow"] as? Bool) ?? false

            if isAllDevices {
                signingType = "Enterprise (企业签名)"
            } else if !provisionedDevices.isEmpty {
                signingType = getTaskAllow ? "Development (开发调试)" : "Ad Hoc (测试分发)"
            } else {
                signingType = "App Store (正式发布)"
            }

            if let certs = plist["DeveloperCertificates"] as? [Data], let firstCert = certs.first {
                embeddedCertData = firstCert
            }
        }

        // 2. If inspecting a .app bundle directly, extract actual codesign certificate first
        if let appURL = appBundleURL {
            if let codesignRes = try? await ShellRunner.run(
                executable: "/usr/bin/codesign",
                arguments: ["-dvv", appURL.path]
            ) {
                let combined = codesignRes.stderr + "\n" + codesignRes.stdout
                for line in combined.components(separatedBy: .newlines) {
                    if certName.isEmpty, line.hasPrefix("Authority=") {
                        certName = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                    } else if teamIdentifier.isEmpty, line.hasPrefix("TeamIdentifier=") {
                        let val = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                        if val != "not set" { teamIdentifier = val }
                    }
                }
            }

            // Extract DER certificate via codesign --extract-certificates
            let certTempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("iosdeployer_cert_\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: certTempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: certTempDir) }

            let prefix = certTempDir.appendingPathComponent("cert").path
            let extractRes = try? await ShellRunner.run(
                executable: "/usr/bin/codesign",
                arguments: ["--display", "--extract-certificates=\(prefix)", appURL.path]
            )
            let leafCertURL = URL(fileURLWithPath: "\(prefix)0")
            if extractRes?.succeeded == true,
               let leafData = try? Data(contentsOf: leafCertURL),
               let parsed = await parseX509Certificate(derData: leafData) {
                if !parsed.commonName.isEmpty { certName = parsed.commonName }
                issuer = parsed.issuer
                certNotAfter = parsed.notAfter
                sha1 = parsed.sha1Fingerprint
            }
        }

        // 3. Fallback / supplement from embedded.mobileprovision DeveloperCertificates[0]
        if let derData = embeddedCertData, (certName.isEmpty || certNotAfter == nil || sha1.isEmpty) {
            if let parsed = await parseX509Certificate(derData: derData) {
                if certName.isEmpty { certName = parsed.commonName }
                if issuer.isEmpty { issuer = parsed.issuer }
                if certNotAfter == nil { certNotAfter = parsed.notAfter }
                if sha1.isEmpty { sha1 = parsed.sha1Fingerprint }
            }
        }

        if certName.isEmpty && profileName.isEmpty && teamIdentifier.isEmpty {
            return nil
        }

        return SigningCertificateInfo(
            certificateName: certName.isEmpty ? "未签名 / 未知证书" : certName,
            issuer: issuer,
            teamName: teamName,
            teamIdentifier: teamIdentifier,
            profileName: profileName.isEmpty ? "无描述文件" : profileName,
            signingType: signingType,
            certificateNotAfter: certNotAfter,
            profileExpirationDate: profileExpDate,
            sha1Fingerprint: sha1,
            provisionedDeviceUDIDs: provisionedDevices,
            isAllDevicesProvisioned: isAllDevices
        )
    }

    static func decodeMobileProvision(at url: URL) async -> [String: Any]? {
        // Primary: security cms -D -i
        if let result = try? await ShellRunner.run(
            executable: "/usr/bin/security",
            arguments: ["cms", "-D", "-i", url.path]
        ), result.succeeded,
           let data = result.stdout.data(using: .utf8),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return plist
        }

        // Fallback: slice XML plist directly from CMS envelope bytes
        guard let rawData = try? Data(contentsOf: url),
              let startTag = "<?xml".data(using: .utf8),
              let endTag = "</plist>".data(using: .utf8),
              let startRange = rawData.range(of: startTag),
              let endRange = rawData.range(of: endTag) else {
            return nil
        }

        let plistData = rawData.subdata(in: startRange.lowerBound..<endRange.upperBound)
        return try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    }

    private static func parseX509Certificate(derData: Data) async -> ParsedX509? {
        let certFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("iosdeployer_x509_\(UUID().uuidString).der")
        do {
            try derData.write(to: certFile)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: certFile) }

        guard let result = try? await ShellRunner.run(
            executable: "/usr/bin/openssl",
            arguments: ["x509", "-inform", "DER", "-in", certFile.path, "-noout", "-subject", "-issuer", "-enddate", "-fingerprint", "-sha1"]
        ), result.succeeded else {
            return nil
        }

        var parsed = ParsedX509()
        for line in result.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("subject=") {
                parsed.commonName = extractCN(from: String(trimmed.dropFirst("subject=".count)))
            } else if trimmed.hasPrefix("issuer=") {
                parsed.issuer = extractCN(from: String(trimmed.dropFirst("issuer=".count)))
            } else if trimmed.hasPrefix("notAfter=") {
                let dateStr = String(trimmed.dropFirst("notAfter=".count)).trimmingCharacters(in: .whitespaces)
                parsed.notAfter = parseOpenSSLDate(dateStr)
            } else if trimmed.uppercased().hasPrefix("SHA1 FINGERPRINT=") {
                if let eq = trimmed.firstIndex(of: "=") {
                    parsed.sha1Fingerprint = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return parsed
    }

    private static func extractCN(from dn: String) -> String {
        // Handles both "/UID=.../CN=Apple Development: Name (TEAM)/OU=..." and "CN = Apple Development: Name, O = ..."
        if let range = dn.range(of: "CN=") ?? dn.range(of: "CN = ") {
            let rest = dn[range.upperBound...]
            if dn.contains("/CN=") {
                let value = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? String(rest)
                return decodeOpenSSLEscapes(value).trimmingCharacters(in: .whitespaces)
            } else {
                let value = rest.split(separator: ",", maxSplits: 1).first.map(String.init) ?? String(rest)
                return decodeOpenSSLEscapes(value).trimmingCharacters(in: .whitespaces)
            }
        }
        return dn.trimmingCharacters(in: .whitespaces)
    }

    /// Decodes OpenSSL `\xHH` UTF-8 hex escapes (common when certificate CN contains Chinese characters).
    private static func decodeOpenSSLEscapes(_ input: String) -> String {
        var bytes: [UInt8] = []
        var idx = input.startIndex
        while idx < input.endIndex {
            if input[idx] == "\\",
               let next = input.index(idx, offsetBy: 1, limitedBy: input.endIndex),
               next < input.endIndex,
               input[next] == "x",
               let hexStart = input.index(idx, offsetBy: 2, limitedBy: input.endIndex),
               let hexEnd = input.index(idx, offsetBy: 4, limitedBy: input.endIndex),
               hexEnd <= input.endIndex,
               let byte = UInt8(input[hexStart..<hexEnd], radix: 16) {
                bytes.append(byte)
                idx = hexEnd
                continue
            }
            let ch = String(input[idx])
            bytes.append(contentsOf: ch.utf8)
            idx = input.index(after: idx)
        }
        return String(bytes: bytes, encoding: .utf8) ?? input
    }

    private static func parseOpenSSLDate(_ raw: String) -> Date? {
        // Format: "Dec 21 10:30:00 2027 GMT" or "Dec  5 10:30:00 2027 GMT"
        let normalized = raw.replacingOccurrences(of: "  ", with: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(abbreviation: "GMT")
        formatter.dateFormat = "MMM d HH:mm:ss yyyy zzz"
        return formatter.date(from: normalized)
    }

    private static func directorySize(url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize {
                total += Int64(fileSize)
            }
        }
        return total
    }
}
