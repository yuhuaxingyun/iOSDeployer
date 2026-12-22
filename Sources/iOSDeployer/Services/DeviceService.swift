import Foundation

enum DeviceService {
    static func checkEnvironment() async -> EnvironmentStatus {
        let xcodeResult = try? await ShellRunner.run(executable: "/usr/bin/xcodebuild", arguments: ["-version"])
        let hasXcodeBuild = xcodeResult?.succeeded ?? false
        let xcodeVersionText = hasXcodeBuild
            ? xcodeResult?.stdout.split(separator: "\n").first.map(String.init)
            : nil

        let devicectlResult = try? await ShellRunner.run(executable: "/usr/bin/xcrun", arguments: ["devicectl", "--version"])
        let hasDeviceCtl = devicectlResult?.succeeded ?? false

        let hasIdevicesInstaller = await ShellRunner.which("ideviceinstaller") != nil
        let hasIosDeploy = await ShellRunner.which("ios-deploy") != nil

        return EnvironmentStatus(
            hasXcodeBuild: hasXcodeBuild,
            hasDeviceCtl: hasDeviceCtl,
            hasIdevicesInstaller: hasIdevicesInstaller,
            hasIosDeploy: hasIosDeploy,
            xcodeVersionText: xcodeVersionText
        )
    }

    static func fetchConnectedDevices() async -> [ConnectedDevice] {
        // 1. Primary: xcrun devicectl (Xcode 15+ / iOS 17+)
        let devicectlDevices = await fetchViaDeviceCtl()
        if !devicectlDevices.isEmpty {
            return devicectlDevices
        }

        // 2. Fallback: xcrun xctrace list devices
        let xctraceDevices = await fetchViaXCTrace()
        if !xctraceDevices.isEmpty {
            return xctraceDevices
        }

        // 3. Fallback: libimobiledevice (idevice_id + ideviceinfo)
        let libimobileDevices = await fetchViaLibimobiledevice()
        if !libimobileDevices.isEmpty {
            return libimobileDevices
        }

        // 4. Fallback: ios-deploy
        let iosDeployDevices = await fetchViaIosDeploy()
        if !iosDeployDevices.isEmpty {
            return iosDeployDevices
        }

        // 5. Fallback: USB hardware detection via system_profiler
        return await fetchViaUSBProfiler()
    }

    // MARK: - 1. devicectl

    private static func fetchViaDeviceCtl() async -> [ConnectedDevice] {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("iosdeployer_devices_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let result = try? await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "list", "devices", "--json-output", tempURL.path]
        ), result.succeeded else {
            return []
        }

        guard let data = try? Data(contentsOf: tempURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resultObj = json["result"] as? [String: Any],
              let devicesArray = resultObj["devices"] as? [[String: Any]] else {
            return []
        }

        var devices: [ConnectedDevice] = []
        for item in devicesArray {
            let hardware = item["hardwareProperties"] as? [String: Any]
            let deviceProps = item["deviceProperties"] as? [String: Any]
            let connectionProps = item["connectionProperties"] as? [String: Any]

            let platform = (hardware?["platform"] as? String ?? "").lowercased()
            let deviceType = (hardware?["deviceType"] as? String ?? "").lowercased()
            // Keep iOS/iPadOS physical devices
            if !platform.isEmpty && !platform.contains("ios") && !platform.contains("ipados") {
                continue
            }
            if deviceType == "mac" {
                continue
            }

            let identifier = item["identifier"] as? String ?? ""
            let udid = hardware?["udid"] as? String ?? identifier
            guard !udid.isEmpty else { continue }

            let name = deviceProps?["name"] as? String ?? "iOS 设备"
            let model = hardware?["marketingName"] as? String
                ?? hardware?["productType"] as? String
                ?? "iPhone"
            let osVersion = deviceProps?["osVersionNumber"] as? String ?? ""

            let transport = (connectionProps?["transportType"] as? String ?? "").lowercased()
            let connectionType: DeviceConnectionType
            if transport.contains("wired") || transport.contains("usb") {
                connectionType = .usb
            } else if transport.contains("network") || transport.contains("wifi") {
                connectionType = .wifi
            } else {
                connectionType = .unknown
            }

            let pairingState = (connectionProps?["pairingState"] as? String ?? "").lowercased()
            let isPaired = pairingState.isEmpty || pairingState == "paired"

            devices.append(ConnectedDevice(
                id: identifier.isEmpty ? udid : identifier,
                udid: udid,
                name: name,
                model: model,
                osVersion: osVersion,
                connectionType: connectionType,
                source: .devicectl,
                isPaired: isPaired
            ))
        }

        return devices
    }

    // MARK: - 2. xctrace

    private static func fetchViaXCTrace() async -> [ConnectedDevice] {
        guard let result = try? await ShellRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["xctrace", "list", "devices"]
        ), result.succeeded else {
            return []
        }

        var devices: [ConnectedDevice] = []
        var inDevicesSection = false
        let lines = result.stdout.components(separatedBy: .newlines)

        // Pattern: "My iPhone (17.5.1) (00008130-001A2B3C4D5E6F7A)"
        let regex = try? NSRegularExpression(pattern: #"^(.+?)\s+\(([^)]+)\)\s+\(([0-9A-Fa-f-]+)\)$"#)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("== Devices ==") {
                inDevicesSection = true
                continue
            }
            if line.hasPrefix("== ") {
                inDevicesSection = false
                continue
            }
            guard inDevicesSection, !line.isEmpty else { continue }
            // Skip host Mac
            if line.localizedCaseInsensitiveContains("Mac") && !line.localizedCaseInsensitiveContains("iPhone") && !line.localizedCaseInsensitiveContains("iPad") {
                continue
            }

            if let regex,
               let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let nameRange = Range(match.range(at: 1), in: line),
               let versionRange = Range(match.range(at: 2), in: line),
               let udidRange = Range(match.range(at: 3), in: line) {
                let name = String(line[nameRange])
                let osVersion = String(line[versionRange])
                let udid = String(line[udidRange])
                devices.append(ConnectedDevice(
                    id: udid,
                    udid: udid,
                    name: name,
                    model: name.localizedCaseInsensitiveContains("iPad") ? "iPad" : "iPhone",
                    osVersion: osVersion,
                    connectionType: .usb,
                    source: .xctrace,
                    isPaired: true
                ))
            }
        }
        return devices
    }

    // MARK: - 3. libimobiledevice

    private static func fetchViaLibimobiledevice() async -> [ConnectedDevice] {
        guard let ideviceIdPath = await ShellRunner.which("idevice_id") else { return [] }
        guard let listResult = try? await ShellRunner.run(executable: ideviceIdPath, arguments: ["-l"]),
              listResult.succeeded else {
            return []
        }

        let udids = listResult.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !udids.isEmpty else { return [] }

        let ideviceInfoPath = await ShellRunner.which("ideviceinfo")
        var devices: [ConnectedDevice] = []

        for udid in Array(Set(udids)).sorted() {
            var name = "iOS 设备"
            var model = "iPhone"
            var osVersion = ""

            if let infoPath = ideviceInfoPath,
               let infoRes = try? await ShellRunner.run(executable: infoPath, arguments: ["-u", udid]),
               infoRes.succeeded {
                for line in infoRes.stdout.components(separatedBy: .newlines) {
                    if let sep = line.firstIndex(of: ":") {
                        let key = line[..<sep].trimmingCharacters(in: .whitespaces)
                        let val = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                        switch key {
                        case "DeviceName": name = val
                        case "ProductType": model = val
                        case "ProductVersion": osVersion = val
                        default: break
                        }
                    }
                }
            }

            devices.append(ConnectedDevice(
                id: udid,
                udid: udid,
                name: name,
                model: model,
                osVersion: osVersion,
                connectionType: .usb,
                source: .libimobiledevice,
                isPaired: true
            ))
        }
        return devices
    }

    // MARK: - 4. ios-deploy

    private static func fetchViaIosDeploy() async -> [ConnectedDevice] {
        guard let iosDeployPath = await ShellRunner.which("ios-deploy") else { return [] }
        guard let result = try? await ShellRunner.run(executable: iosDeployPath, arguments: ["-c", "--no-wifi"]),
              result.succeeded else {
            return []
        }

        // Example: [....] Found 00008130-001A2B3C (D83AP, iPhone 15 Pro, iphoneos, arm64e, 17.5, ...) a.k.a. 'My iPhone' connected through USB.
        let regex = try? NSRegularExpression(pattern: #"Found\s+([0-9A-Fa-f-]+)\s+\(([^)]+)\)\s+a\.k\.a\.\s+'([^']+)'"#)
        var devices: [ConnectedDevice] = []

        for line in result.stdout.components(separatedBy: .newlines) {
            guard let regex,
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let udidRange = Range(match.range(at: 1), in: line),
                  let metaRange = Range(match.range(at: 2), in: line),
                  let nameRange = Range(match.range(at: 3), in: line) else {
                continue
            }
            let udid = String(line[udidRange])
            let metaParts = String(line[metaRange]).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let model = metaParts.count > 1 ? metaParts[1] : "iPhone"
            let osVersion = metaParts.count > 4 ? metaParts[4] : ""
            let name = String(line[nameRange])

            devices.append(ConnectedDevice(
                id: udid,
                udid: udid,
                name: name,
                model: model,
                osVersion: osVersion,
                connectionType: line.contains("WIFI") ? .wifi : .usb,
                source: .iosDeploy,
                isPaired: true
            ))
        }
        return devices
    }

    // MARK: - 5. system_profiler USB fallback

    private static func fetchViaUSBProfiler() async -> [ConnectedDevice] {
        guard let result = try? await ShellRunner.run(
            executable: "/usr/sbin/system_profiler",
            arguments: ["SPUSBDataType", "-json"]
        ), result.succeeded,
              let data = result.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buses = json["SPUSBDataType"] as? [[String: Any]] else {
            return []
        }

        var devices: [ConnectedDevice] = []

        func walk(_ items: [[String: Any]]) {
            for item in items {
                let name = item["_name"] as? String ?? ""
                let vendor = item["manufacturer"] as? String ?? ""
                if (name.localizedCaseInsensitiveContains("iPhone") || name.localizedCaseInsensitiveContains("iPad"))
                    && (vendor.isEmpty || vendor.localizedCaseInsensitiveContains("Apple")) {
                    let serial = item["serial_num"] as? String ?? UUID().uuidString
                    let formattedUDID = serial.count == 24
                        ? "\(serial.prefix(8))-\(serial.dropFirst(8))"
                        : serial
                    devices.append(ConnectedDevice(
                        id: formattedUDID,
                        udid: formattedUDID,
                        name: name,
                        model: name,
                        osVersion: "",
                        connectionType: .usb,
                        source: .usbProfiler,
                        isPaired: true
                    ))
                }
                if let children = item["_items"] as? [[String: Any]] {
                    walk(children)
                }
            }
        }

        walk(buses)
        return devices
    }
}
