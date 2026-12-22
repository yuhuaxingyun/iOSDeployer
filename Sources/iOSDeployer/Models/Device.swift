import Foundation

enum DeviceConnectionType: String, Sendable, Hashable {
    case usb = "USB"
    case wifi = "Wi-Fi"
    case unknown = "已连接"

    var symbolName: String {
        switch self {
        case .usb: return "cable.connector"
        case .wifi: return "wifi"
        case .unknown: return "iphone"
        }
    }
}

enum DeviceDiscoverySource: String, Sendable, Hashable {
    case devicectl = "devicectl"
    case xctrace = "xctrace"
    case libimobiledevice = "libimobiledevice"
    case iosDeploy = "ios-deploy"
    case usbProfiler = "USB"
}

struct ConnectedDevice: Identifiable, Hashable, Sendable {
    /// CoreDevice identifier (used by `devicectl`) or UDID fallback
    let id: String
    /// Hardware UDID (used by `xcodebuild`, `ideviceinstaller`, `ios-deploy`)
    let udid: String
    let name: String
    let model: String
    let osVersion: String
    let connectionType: DeviceConnectionType
    let source: DeviceDiscoverySource
    let isPaired: Bool

    var isIPad: Bool {
        model.localizedCaseInsensitiveContains("ipad") || name.localizedCaseInsensitiveContains("ipad")
    }

    var iconName: String {
        isIPad ? "ipad" : "iphone"
    }

    var subtitle: String {
        var parts: [String] = []
        if !model.isEmpty { parts.append(model) }
        if !osVersion.isEmpty { parts.append("iOS \(osVersion)") }
        return parts.isEmpty ? udid : parts.joined(separator: " · ")
    }
}
