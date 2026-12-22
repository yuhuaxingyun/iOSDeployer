import SwiftUI
import UniformTypeIdentifiers

struct IPAConfigView: View {
    @ObservedObject var viewModel: DeployerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // IPA picker / drop zone
            VStack(spacing: 10) {
                if let ipa = viewModel.ipaMetadata {
                    HStack(spacing: 12) {
                        Image(systemName: "shippingbox.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(Color.accentColor)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(ipa.appName)
                                .font(.headline)
                            Text(ipa.url.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Button("重新选择") {
                            viewModel.pickIPA()
                        }
                        .disabled(viewModel.phase.isRunning)
                    }
                    .padding(12)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("拖入 .ipa 或 .app 文件到此处")
                            .font(.subheadline.weight(.medium))
                        Button("选择 IPA / .app 文件...") {
                            viewModel.pickIPA()
                        }
                        .disabled(viewModel.phase.isRunning)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(viewModel.isIPADropTargeted ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        viewModel.isIPADropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                        style: StrokeStyle(lineWidth: viewModel.isIPADropTargeted ? 2 : 1, dash: viewModel.ipaMetadata == nil ? [6, 4] : [])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $viewModel.isIPADropTargeted) { providers in
                handleFileDrop(providers: providers)
            }

            if let ipa = viewModel.ipaMetadata {
                GroupBox("安装包信息") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Text("应用名称").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            Text(ipa.appName).fontWeight(.medium)
                        }
                        GridRow {
                            Text("Bundle ID").foregroundStyle(.secondary)
                            Text(ipa.bundleIdentifier)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("版本号").foregroundStyle(.secondary)
                            Text(ipa.versionDisplay)
                        }
                        GridRow {
                            Text("文件大小").foregroundStyle(.secondary)
                            Text(ipa.formattedSize)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                SigningCertificateCard(
                    title: "当前包签名与证书信息",
                    signingInfo: ipa.signingInfo,
                    selectedDevice: viewModel.selectedDevice
                )
            }

            CertificateSwitcherCard(
                viewModel: viewModel,
                defaultOptionTitle: "保持原 IPA 证书（不重签）",
                sectionTitle: "切换本机 Xcode 已登录证书（重签名）"
            )

            Toggle("安装完成后自动在设备上启动应用", isOn: $viewModel.launchAfterInstall)
                .disabled(viewModel.phase.isRunning)
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else {
                return
            }
            Task { @MainActor in
                viewModel.handleDrop(url: url)
            }
        }
        return true
    }
}

struct CertificateSwitcherCard: View {
    @ObservedObject var viewModel: DeployerViewModel
    let defaultOptionTitle: String
    let sectionTitle: String

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("签名证书")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)

                        HStack(spacing: 8) {
                            Picker("", selection: $viewModel.selectedCertificateSHA1) {
                                Text(defaultOptionTitle).tag("")
                                ForEach(viewModel.localCertificates) { cert in
                                    Text(cert.displayTitle).tag(cert.sha1)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)

                            Button {
                                Task { await viewModel.refreshSigningAssets() }
                            } label: {
                                if viewModel.isRefreshingSigningAssets {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .buttonStyle(.borderless)
                            .help("刷新本机 Xcode / 钥匙串已登录证书与描述文件")
                            .disabled(viewModel.isRefreshingSigningAssets || viewModel.phase.isRunning)
                        }
                    }

                    if !viewModel.selectedCertificateSHA1.isEmpty {
                        GridRow {
                            Text("描述文件")
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                Picker("", selection: $viewModel.selectedProfileUUID) {
                                    Text("自动匹配 / 不替换描述文件").tag("")
                                    ForEach(viewModel.filteredProfilesForSelectedCert) { profile in
                                        Text(profile.displayTitle).tag(profile.uuid)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity)

                                Button("导入...") {
                                    viewModel.pickCustomProvisioningProfile()
                                }
                                .disabled(viewModel.phase.isRunning)
                            }
                        }
                    }
                }

                if viewModel.localCertificates.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.orange)
                        Text("当前本机钥匙串未检测到 Xcode 代码签名证书。请在 Xcode → Settings → Accounts 登录 Apple ID 并下载证书后点击右侧刷新按钮。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let selectedCert = viewModel.selectedLocalCertificate {
                    HStack(spacing: 8) {
                        Text("已选证书 SHA-1：\(selectedCert.sha1.prefix(12))…")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if !selectedCert.teamID.isEmpty {
                            Text("Team ID: \(selectedCert.teamID)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(viewModel.phase.isRunning)
        } label: {
            Label(sectionTitle, systemImage: "person.badge.key.fill")
        }
    }
}

struct SigningCertificateCard: View {
    let title: String
    let signingInfo: SigningCertificateInfo?
    let selectedDevice: ConnectedDevice?

    var body: some View {
        GroupBox {
            if let cert = signingInfo {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("签名证书").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        HStack(spacing: 8) {
                            Text(cert.certificateName)
                                .fontWeight(.medium)
                                .textSelection(.enabled)
                            statusPill(
                                text: cert.isExpired ? "已过期" : "有效",
                                color: cert.isExpired ? .red : .green
                            )
                        }
                    }

                    GridRow {
                        Text("签名类型").foregroundStyle(.secondary)
                        Text(cert.signingType)
                    }

                    GridRow {
                        Text("开发团队").foregroundStyle(.secondary)
                        Text(cert.teamDisplay)
                            .textSelection(.enabled)
                    }

                    GridRow {
                        Text("描述文件").foregroundStyle(.secondary)
                        Text(cert.profileName)
                            .textSelection(.enabled)
                    }

                    if cert.certificateNotAfter != nil {
                        GridRow {
                            Text("证书有效期").foregroundStyle(.secondary)
                            Text(SigningCertificateInfo.formatDate(cert.certificateNotAfter))
                                .foregroundStyle(cert.isCertificateExpired ? .red : .primary)
                        }
                    }

                    if cert.profileExpirationDate != nil {
                        GridRow {
                            Text("描述文件有效期").foregroundStyle(.secondary)
                            Text(SigningCertificateInfo.formatDate(cert.profileExpirationDate))
                                .foregroundStyle(cert.isProfileExpired ? .red : .primary)
                        }
                    }

                    if !cert.issuer.isEmpty {
                        GridRow {
                            Text("颁发机构").foregroundStyle(.secondary)
                            Text(cert.issuer)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !cert.sha1Fingerprint.isEmpty {
                        GridRow {
                            Text("SHA-1 指纹").foregroundStyle(.secondary)
                            Text(cert.sha1Fingerprint)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    GridRow {
                        Text("设备授权").foregroundStyle(.secondary)
                        deviceMatchView(for: cert)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.shield")
                        .foregroundStyle(.orange)
                    Text("未检测到签名证书或 embedded.mobileprovision 描述文件（可能是未签名包）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            Label(title, systemImage: "checkmark.seal.fill")
        }
    }

    @ViewBuilder
    private func deviceMatchView(for cert: SigningCertificateInfo) -> some View {
        if cert.isAllDevicesProvisioned {
            statusPill(text: "企业证书（支持所有设备）", color: .green)
        } else if cert.provisionedDeviceUDIDs.isEmpty {
            Text("未包含设备列表（通常为 App Store 签名）")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let device = selectedDevice {
            let matched = cert.supportsDevice(udid: device.udid) == true
            HStack(spacing: 8) {
                statusPill(
                    text: matched ? "当前设备已授权" : "当前设备未在白名单内",
                    color: matched ? .green : .orange
                )
                Text("共授权 \(cert.provisionedDeviceUDIDs.count) 台设备")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("共授权 \(cert.provisionedDeviceUDIDs.count) 台设备（选择设备后自动校验 UDID）")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func statusPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .clipShape(Capsule())
    }
}
