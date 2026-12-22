import Foundation

enum DeployMode: String, CaseIterable, Identifiable {
    case project = "项目打包安装"
    case ipa = "IPA 直接安装"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .project: return "hammer.fill"
        case .ipa: return "shippingbox.fill"
        }
    }
}

enum BuildConfiguration: String, CaseIterable, Identifiable, Sendable {
    case debug = "Debug"
    case release = "Release"

    var id: String { rawValue }
}

enum DeployPhase: Equatable, Sendable {
    case idle
    case inspecting
    case building
    case installing
    case launching
    case succeeded(String)
    case failed(String)
    case cancelled

    var isRunning: Bool {
        switch self {
        case .inspecting, .building, .installing, .launching:
            return true
        default:
            return false
        }
    }

    var label: String {
        switch self {
        case .idle: return "就绪"
        case .inspecting: return "正在解析..."
        case .building: return "正在编译打包..."
        case .installing: return "正在安装到设备..."
        case .launching: return "正在启动应用..."
        case .succeeded(let msg): return msg
        case .failed(let msg): return "失败：\(msg)"
        case .cancelled: return "已取消"
        }
    }
}

struct ProjectTargetInfo: Equatable, Sendable {
    let url: URL
    let isWorkspace: Bool
    let schemes: [String]

    var displayName: String {
        url.lastPathComponent
    }
}

struct SigningCertificateInfo: Equatable, Sendable {
    let certificateName: String
    let issuer: String
    let teamName: String
    let teamIdentifier: String
    let profileName: String
    let signingType: String
    let certificateNotAfter: Date?
    let profileExpirationDate: Date?
    let sha1Fingerprint: String
    let provisionedDeviceUDIDs: [String]
    let isAllDevicesProvisioned: Bool

    var isCertificateExpired: Bool {
        if let date = certificateNotAfter {
            return date < Date()
        }
        return false
    }

    var isProfileExpired: Bool {
        if let date = profileExpirationDate {
            return date < Date()
        }
        return false
    }

    var isExpired: Bool {
        isCertificateExpired || isProfileExpired
    }

    var teamDisplay: String {
        switch (teamName.isEmpty, teamIdentifier.isEmpty) {
        case (false, false): return "\(teamName) (\(teamIdentifier))"
        case (false, true): return teamName
        case (true, false): return teamIdentifier
        case (true, true): return "未知"
        }
    }

    func supportsDevice(udid: String) -> Bool? {
        if isAllDevicesProvisioned { return true }
        guard !provisionedDeviceUDIDs.isEmpty else { return nil }
        return provisionedDeviceUDIDs.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
    }

    static func formatDate(_ date: Date?) -> String {
        guard let date else { return "未知" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

struct IPAMetadata: Equatable, Sendable {
    let url: URL
    let appName: String
    let bundleIdentifier: String
    let shortVersion: String
    let buildVersion: String
    let fileSizeBytes: Int64
    let signingInfo: SigningCertificateInfo?

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var versionDisplay: String {
        if shortVersion.isEmpty && buildVersion.isEmpty {
            return "未知版本"
        }
        if buildVersion.isEmpty || buildVersion == shortVersion {
            return shortVersion
        }
        return "\(shortVersion) (\(buildVersion))"
    }
}

struct LogEntry: Identifiable, Sendable {
    enum Level: Sendable {
        case info
        case command
        case output
        case error
        case success
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String
}
