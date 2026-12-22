import SwiftUI
import UniformTypeIdentifiers

struct ProjectConfigView: View {
    @ObservedObject var viewModel: DeployerViewModel

    private var displayedMetadata: IPAMetadata? {
        viewModel.lastBuiltAppMetadata ?? viewModel.projectAppMetadata
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Project picker / drop zone
            VStack(spacing: 10) {
                if let target = viewModel.projectTarget {
                    HStack(spacing: 12) {
                        Image(systemName: target.isWorkspace ? "square.stack.3d.up.fill" : "hammer.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(Color.accentColor)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(target.displayName)
                                .font(.headline)
                            Text(target.url.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Button("重新选择") {
                            viewModel.pickProject()
                        }
                        .disabled(viewModel.phase.isRunning)
                    }
                    .padding(12)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("拖入 .xcworkspace / .xcodeproj 或项目文件夹")
                            .font(.subheadline.weight(.medium))
                        Button("选择 Xcode 项目...") {
                            viewModel.pickProject()
                        }
                        .disabled(viewModel.phase.isRunning)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(viewModel.isProjectDropTargeted ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        viewModel.isProjectDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                        style: StrokeStyle(lineWidth: viewModel.isProjectDropTargeted ? 2 : 1, dash: viewModel.projectTarget == nil ? [6, 4] : [])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $viewModel.isProjectDropTargeted) { providers in
                handleFileDrop(providers: providers)
            }

            // Build options form
            GroupBox("构建与打包选项") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("Scheme")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)

                        if let schemes = viewModel.projectTarget?.schemes, !schemes.isEmpty {
                            Picker("", selection: $viewModel.selectedScheme) {
                                ForEach(schemes, id: \.self) { scheme in
                                    Text(scheme).tag(scheme)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        } else {
                            TextField("输入 Scheme 名称", text: $viewModel.selectedScheme)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                        }
                    }

                    GridRow {
                        Text("构建配置")
                            .foregroundStyle(.secondary)
                        Picker("", selection: $viewModel.buildConfiguration) {
                            ForEach(BuildConfiguration.allCases) { config in
                                Text(config.rawValue).tag(config)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }

                    GridRow {
                        Text("附加选项")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Toggle("构建前 Clean", isOn: $viewModel.cleanBeforeBuild)
                            Toggle("自动更新描述文件", isOn: $viewModel.allowProvisioningUpdates)
                            Toggle("安装后自动启动", isOn: $viewModel.launchAfterInstall)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(viewModel.phase.isRunning)
            }

            if viewModel.isInspectingProjectMetadata {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取项目应用信息与签名证书...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let meta = displayedMetadata {
                GroupBox("应用信息") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            Text("应用名称").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            Text(meta.appName).fontWeight(.medium)
                        }
                        GridRow {
                            Text("Bundle ID").foregroundStyle(.secondary)
                            Text(meta.bundleIdentifier)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        GridRow {
                            Text("版本号").foregroundStyle(.secondary)
                            Text(meta.versionDisplay)
                        }
                        if meta.fileSizeBytes > 0 {
                            GridRow {
                                Text("文件大小").foregroundStyle(.secondary)
                                Text(meta.formattedSize)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                SigningCertificateCard(
                    title: viewModel.lastBuiltAppMetadata != nil ? "当前打包产物签名与证书信息" : "当前项目签名与证书信息",
                    signingInfo: meta.signingInfo,
                    selectedDevice: viewModel.selectedDevice
                )
            }

            CertificateSwitcherCard(
                viewModel: viewModel,
                defaultOptionTitle: "跟随项目默认签名设置",
                sectionTitle: "切换本机 Xcode 已登录证书（覆盖项目签名）"
            )
        }
        .onChange(of: viewModel.selectedScheme) { _ in
            Task { await viewModel.refreshProjectMetadata() }
        }
        .onChange(of: viewModel.buildConfiguration) { _ in
            Task { await viewModel.refreshProjectMetadata() }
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
