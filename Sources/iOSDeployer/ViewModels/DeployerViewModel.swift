import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class DeployerViewModel: ObservableObject {
    // MARK: - Devices & Environment
    @Published var devices: [ConnectedDevice] = []
    @Published var selectedDeviceID: String?
    @Published var isRefreshingDevices = false
    @Published var environment = EnvironmentStatus(
        hasXcodeBuild: false,
        hasDeviceCtl: false,
        hasIdevicesInstaller: false,
        hasIosDeploy: false,
        xcodeVersionText: nil
    )

    // MARK: - Local Xcode Certificates & Provisioning Profiles
    @Published var localCertificates: [LocalSigningCertificate] = []
    @Published var localProfiles: [LocalProvisioningProfile] = []
    /// Empty string means keep project default / keep original IPA signature.
    @Published var selectedCertificateSHA1: String = ""
    /// Empty string means automatic / do not override profile.
    @Published var selectedProfileUUID: String = ""
    @Published var isRefreshingSigningAssets = false

    // MARK: - Mode & Project Configuration
    @Published var mode: DeployMode = .project
    @Published var projectTarget: ProjectTargetInfo?
    @Published var selectedScheme: String = ""
    @Published var buildConfiguration: BuildConfiguration = .debug
    @Published var cleanBeforeBuild: Bool = false
    @Published var allowProvisioningUpdates: Bool = true
    @Published var launchAfterInstall: Bool = true

    // MARK: - IPA & Build Artifact Metadata
    @Published var ipaMetadata: IPAMetadata?
    @Published var projectAppMetadata: IPAMetadata?
    @Published var lastBuiltAppMetadata: IPAMetadata?
    @Published var isInspectingProjectMetadata = false

    // MARK: - Execution State & Logs
    @Published var phase: DeployPhase = .idle
    @Published var logs: [LogEntry] = []
    @Published var isProjectDropTargeted: Bool = false
    @Published var isIPADropTargeted: Bool = false

    private var activeTask: Task<Void, Never>?
    private var activeProcessHandle: ProcessHandle?

    var selectedDevice: ConnectedDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    var selectedLocalCertificate: LocalSigningCertificate? {
        guard !selectedCertificateSHA1.isEmpty else { return nil }
        return localCertificates.first { $0.sha1 == selectedCertificateSHA1 }
    }

    var selectedLocalProfile: LocalProvisioningProfile? {
        guard !selectedProfileUUID.isEmpty else { return nil }
        return localProfiles.first { $0.uuid == selectedProfileUUID }
    }

    var filteredProfilesForSelectedCert: [LocalProvisioningProfile] {
        guard let cert = selectedLocalCertificate, !cert.teamID.isEmpty else {
            return localProfiles
        }
        let matching = localProfiles.filter { $0.teamID == cert.teamID }
        return matching.isEmpty ? localProfiles : matching
    }

    var canStartDeploy: Bool {
        guard !phase.isRunning, selectedDevice != nil else { return false }
        switch mode {
        case .project:
            return projectTarget != nil && !selectedScheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .ipa:
            return ipaMetadata != nil
        }
    }

    // MARK: - Lifecycle

    func bootstrap() {
        Task {
            await refreshAll()
        }
    }

    func refreshAll() async {
        isRefreshingDevices = true
        isRefreshingSigningAssets = true
        defer {
            isRefreshingDevices = false
            isRefreshingSigningAssets = false
        }

        async let envTask = DeviceService.checkEnvironment()
        async let devicesTask = DeviceService.fetchConnectedDevices()
        async let certsTask = SigningService.fetchLocalCertificates()
        async let profilesTask = SigningService.fetchLocalProvisioningProfiles()

        let (env, foundDevices, foundCerts, foundProfiles) = await (envTask, devicesTask, certsTask, profilesTask)
        self.environment = env
        self.devices = foundDevices
        self.localCertificates = foundCerts
        self.localProfiles = foundProfiles

        if let current = selectedDeviceID, foundDevices.contains(where: { $0.id == current }) {
            // Keep existing selection
        } else {
            self.selectedDeviceID = foundDevices.first?.id
        }

        if !selectedCertificateSHA1.isEmpty && !foundCerts.contains(where: { $0.sha1 == selectedCertificateSHA1 }) {
            selectedCertificateSHA1 = ""
        }
        if !selectedProfileUUID.isEmpty && !foundProfiles.contains(where: { $0.uuid == selectedProfileUUID }) {
            selectedProfileUUID = ""
        }
    }

    func refreshSigningAssets() async {
        isRefreshingSigningAssets = true
        defer { isRefreshingSigningAssets = false }

        async let certsTask = SigningService.fetchLocalCertificates()
        async let profilesTask = SigningService.fetchLocalProvisioningProfiles()
        let (foundCerts, foundProfiles) = await (certsTask, profilesTask)

        self.localCertificates = foundCerts
        self.localProfiles = foundProfiles

        if !selectedCertificateSHA1.isEmpty && !foundCerts.contains(where: { $0.sha1 == selectedCertificateSHA1 }) {
            selectedCertificateSHA1 = ""
        }
        if !selectedProfileUUID.isEmpty && !foundProfiles.contains(where: { $0.uuid == selectedProfileUUID }) {
            selectedProfileUUID = ""
        }

        appendLog(.info, "已刷新本机签名资源：检测到 \(foundCerts.count) 个 Xcode/钥匙串证书，\(foundProfiles.count) 个描述文件。")
    }

    func pickCustomProvisioningProfile() {
        let panel = NSOpenPanel()
        panel.title = "选择本地 .mobileprovision 描述文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let mpType = UTType(filenameExtension: "mobileprovision") {
            panel.allowedContentTypes = [mpType]
        }

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                if let profile = await SigningService.parseProvisioningProfile(at: url) {
                    if !self.localProfiles.contains(where: { $0.uuid == profile.uuid }) {
                        self.localProfiles.insert(profile, at: 0)
                    }
                    self.selectedProfileUUID = profile.uuid
                    self.appendLog(.success, "已导入描述文件：\(profile.displayTitle)")
                } else {
                    self.appendLog(.error, "无法解析所选描述文件：\(url.lastPathComponent)")
                }
            }
        }
    }

    // MARK: - File Selection

    func pickProject() {
        let panel = NSOpenPanel()
        panel.title = "选择 Xcode 项目、Workspace 或项目目录"
        panel.message = "支持选择 .xcodeproj、.xcworkspace 或包含它们的项目文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            loadProject(from: url)
        }
    }

    func loadProject(from url: URL) {
        mode = .project
        phase = .inspecting
        appendLog(.info, "正在解析项目：\(url.path)")

        Task {
            do {
                let info = try await DeployService.inspectProject(at: url)
                self.projectTarget = info
                self.selectedScheme = info.schemes.first ?? ""
                self.lastBuiltAppMetadata = nil
                self.phase = .idle
                if info.schemes.isEmpty {
                    appendLog(.error, "已选择 \(info.displayName)，但未解析到 Scheme（可手动输入 Scheme 名称，或确认已安装完整 Xcode）。")
                } else {
                    appendLog(.success, "已加载项目 \(info.displayName)，检测到 \(info.schemes.count) 个 Scheme。")
                }
                await self.refreshProjectMetadata()
            } catch {
                self.phase = .failed(error.localizedDescription)
                appendLog(.error, error.localizedDescription)
            }
        }
    }

    func pickIPA() {
        let panel = NSOpenPanel()
        panel.title = "选择 IPA 或 .app 安装包"
        panel.message = "支持 .ipa 文件或已编译的 .app 包"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false

        var types: [UTType] = []
        if let ipaType = UTType(filenameExtension: "ipa") {
            types.append(ipaType)
        }
        types.append(.applicationBundle)
        panel.allowedContentTypes = types

        if panel.runModal() == .OK, let url = panel.url {
            loadIPA(from: url)
        }
    }

    func loadIPA(from url: URL) {
        mode = .ipa
        phase = .inspecting
        appendLog(.info, "正在解析安装包：\(url.lastPathComponent)")

        Task {
            do {
                let meta = try await IPAInspector.inspect(url: url)
                self.ipaMetadata = meta
                self.phase = .idle
                appendLog(.success, "已加载 \(meta.appName)（\(meta.bundleIdentifier) · \(meta.versionDisplay) · \(meta.formattedSize)）")
                if let cert = meta.signingInfo {
                    appendLog(.info, "签名证书：\(cert.certificateName) | 类型：\(cert.signingType) | 团队：\(cert.teamDisplay)")
                } else {
                    appendLog(.info, "未在该安装包中检测到签名证书或描述文件。")
                }
            } catch {
                self.phase = .failed(error.localizedDescription)
                appendLog(.error, error.localizedDescription)
            }
        }
    }

    func refreshProjectMetadata() async {
        guard let target = projectTarget else {
            projectAppMetadata = nil
            return
        }
        isInspectingProjectMetadata = true
        defer { isInspectingProjectMetadata = false }

        let meta = await DeployService.inspectProjectMetadata(
            target: target,
            scheme: selectedScheme,
            configuration: buildConfiguration
        )
        self.projectAppMetadata = meta
        if let cert = meta.signingInfo {
            appendLog(.info, "项目信息：\(meta.appName)（\(meta.bundleIdentifier)）| 证书：\(cert.certificateName)")
        }
    }

    func handleDrop(url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "ipa" || ext == "app" {
            loadIPA(from: url)
        } else {
            loadProject(from: url)
        }
    }

    // MARK: - Deployment Execution

    func startDeploy() {
        guard let device = selectedDevice else {
            appendLog(.error, "请先在左侧选择一台已连接的设备。")
            return
        }

        let currentMode = mode
        let currentEnv = environment
        let shouldLaunch = launchAfterInstall
        let chosenCert = selectedLocalCertificate
        let chosenProfile = selectedLocalProfile
        let handle = ProcessHandle()
        self.activeProcessHandle = handle

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let logCallback: @Sendable (LogEntry.Level, String) -> Void = { [weak self] level, message in
                    Task { @MainActor in
                        self?.appendLog(level, message)
                    }
                }

                switch currentMode {
                case .project:
                    guard let target = projectTarget else { return }
                    let scheme = selectedScheme.trimmingCharacters(in: .whitespacesAndNewlines)
                    let config = buildConfiguration
                    let clean = cleanBeforeBuild
                    let allowProv = allowProvisioningUpdates

                    self.phase = .building
                    if let chosenCert {
                        self.appendLog(.info, "使用已切换的本机证书：\(chosenCert.displayTitle)")
                    }
                    self.appendLog(.info, "开始编译项目 \(target.displayName)（Scheme: \(scheme), \(config.rawValue)）-> 目标设备：\(device.name)")

                    let buildOutput = try await DeployService.buildProject(
                        target: target,
                        scheme: scheme,
                        configuration: config,
                        cleanFirst: clean,
                        allowProvisioningUpdates: allowProv,
                        signingCertificate: chosenCert,
                        provisioningProfile: chosenProfile,
                        device: device,
                        handle: handle,
                        onLog: logCallback
                    )

                    let builtMeta = await IPAInspector.inspectAppBundleAsync(url: buildOutput.appURL)
                    self.lastBuiltAppMetadata = builtMeta
                    if let cert = builtMeta.signingInfo {
                        self.appendLog(.info, "打包签名证书：\(cert.certificateName) | 团队：\(cert.teamDisplay) | 类型：\(cert.signingType)")
                    }

                    try Task.checkCancellation()

                    self.phase = .installing
                    self.appendLog(.info, "正在安装 \(buildOutput.appURL.lastPathComponent) 到 \(device.name)...")
                    try await DeployService.installPackage(
                        at: buildOutput.appURL,
                        to: device,
                        env: currentEnv,
                        handle: handle,
                        onLog: logCallback
                    )

                    if shouldLaunch, let bundleID = buildOutput.bundleID {
                        try Task.checkCancellation()
                        self.phase = .launching
                        self.appendLog(.info, "正在设备上启动 \(bundleID)...")
                        try await DeployService.launchApp(
                            bundleID: bundleID,
                            on: device,
                            env: currentEnv,
                            handle: handle,
                            onLog: logCallback
                        )
                    }

                    self.phase = .succeeded("已成功打包并安装到 \(device.name)")
                    self.appendLog(.success, "全部完成！应用已部署到 \(device.name)。")

                case .ipa:
                    guard let ipa = ipaMetadata else { return }

                    var packageToInstall = ipa.url
                    var bundleIDToLaunch = ipa.bundleIdentifier

                    if let chosenCert {
                        self.phase = .building
                        self.appendLog(.info, "正在切换为本机证书「\(chosenCert.displayTitle)」重签名 \(ipa.url.lastPathComponent)...")
                        let resignedAppURL = try await SigningService.resignPackage(
                            packageURL: ipa.url,
                            certificate: chosenCert,
                            profile: chosenProfile,
                            handle: handle,
                            onLog: logCallback
                        )
                        let updatedMeta = await IPAInspector.inspectAppBundleAsync(url: resignedAppURL)
                        self.ipaMetadata = IPAMetadata(
                            url: ipa.url,
                            appName: updatedMeta.appName,
                            bundleIdentifier: updatedMeta.bundleIdentifier,
                            shortVersion: updatedMeta.shortVersion,
                            buildVersion: updatedMeta.buildVersion,
                            fileSizeBytes: ipa.fileSizeBytes,
                            signingInfo: updatedMeta.signingInfo
                        )
                        packageToInstall = resignedAppURL
                        bundleIDToLaunch = updatedMeta.bundleIdentifier
                    }

                    try Task.checkCancellation()

                    self.phase = .installing
                    self.appendLog(.info, "开始安装 \(packageToInstall.lastPathComponent) 到 \(device.name)...")
                    try await DeployService.installPackage(
                        at: packageToInstall,
                        to: device,
                        env: currentEnv,
                        handle: handle,
                        onLog: logCallback
                    )

                    if shouldLaunch, bundleIDToLaunch != "未知" {
                        try Task.checkCancellation()
                        self.phase = .launching
                        self.appendLog(.info, "正在设备上启动 \(bundleIDToLaunch)...")
                        try await DeployService.launchApp(
                            bundleID: bundleIDToLaunch,
                            on: device,
                            env: currentEnv,
                            handle: handle,
                            onLog: logCallback
                        )
                    }

                    self.phase = .succeeded("已成功安装 \(ipa.appName) 到 \(device.name)")
                    self.appendLog(.success, "安装完成！\(ipa.appName) 已部署到 \(device.name)。")
                }
            } catch is CancellationError {
                self.phase = .cancelled
                self.appendLog(.info, "操作已被用户取消。")
            } catch {
                if Task.isCancelled {
                    self.phase = .cancelled
                    self.appendLog(.info, "操作已被用户取消。")
                } else {
                    self.phase = .failed(error.localizedDescription)
                    self.appendLog(.error, error.localizedDescription)
                }
            }
            self.activeProcessHandle = nil
            self.activeTask = nil
        }
    }

    func cancelDeploy() {
        activeProcessHandle?.cancel()
        activeTask?.cancel()
    }

    // MARK: - Logging

    func appendLog(_ level: LogEntry.Level, _ message: String) {
        logs.append(LogEntry(timestamp: Date(), level: level, message: message))
        if logs.count > 2000 {
            logs.removeFirst(logs.count - 2000)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func copyLogsToPasteboard() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let text = logs.map { "[\(formatter.string(from: $0.timestamp))] \($0.message)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
