import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: DeployerViewModel

    private var primaryActionTitle: String {
        switch viewModel.mode {
        case .project:
            return "打包并安装到设备"
        case .ipa:
            return viewModel.selectedLocalCertificate != nil ? "重签名并安装到设备" : "安装 IPA 到设备"
        }
    }

    var body: some View {
        NavigationSplitView {
            DeviceSidebarView(viewModel: viewModel)
        } detail: {
            VSplitView {
                // Top configuration & action panel
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Top bar: Mode selector + quick manual device switcher
                        HStack(alignment: .center, spacing: 12) {
                            Picker("模式", selection: $viewModel.mode) {
                                ForEach(DeployMode.allCases) { mode in
                                    Label(mode.rawValue, systemImage: mode.symbolName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 320)
                            .disabled(viewModel.phase.isRunning)

                            Spacer()

                            quickDeviceSwitcher
                        }

                        // Mode-specific panel
                        switch viewModel.mode {
                        case .project:
                            ProjectConfigView(viewModel: viewModel)
                        case .ipa:
                            IPAConfigView(viewModel: viewModel)
                        }

                        // Action bar
                        actionBar
                    }
                    .padding(18)
                }
                .frame(minHeight: 330)

                // Bottom real-time log console
                LogConsoleView(viewModel: viewModel)
                    .frame(minHeight: 180)
            }
        }
    }

    @ViewBuilder
    private var quickDeviceSwitcher: some View {
        if !viewModel.devices.isEmpty {
            Menu {
                ForEach(viewModel.devices) { device in
                    Button {
                        viewModel.selectedDeviceID = device.id
                    } label: {
                        HStack {
                            Text("\(device.name)（\(device.connectionType.rawValue)）")
                            if device.id == viewModel.selectedDeviceID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
                Button("刷新设备列表") {
                    Task { await viewModel.refreshAll() }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.selectedDevice?.iconName ?? "iphone")
                        .foregroundStyle(Color.accentColor)
                    Text("目标设备：\(viewModel.selectedDevice?.name ?? "未选择")")
                        .font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(viewModel.phase.isRunning)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("未检测到 iPhone 设备")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.12))
            .clipShape(Capsule())
        }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            if viewModel.phase.isRunning {
                ProgressView()
                    .controlSize(.small)
                Text(viewModel.phase.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                statusLabel
            }

            Spacer()

            if viewModel.phase.isRunning {
                Button("取消", role: .destructive) {
                    viewModel.cancelDeploy()
                }
                .keyboardShortcut(.cancelAction)
            } else {
                Button {
                    viewModel.startDeploy()
                } label: {
                    Label(primaryActionTitle, systemImage: "play.fill")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!viewModel.canStartDeploy)
                .keyboardShortcut(.return, modifiers: [.command])
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch viewModel.phase {
        case .succeeded(let msg):
            Label(msg, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.green)
        case .failed(let msg):
            Label(msg, systemImage: "xmark.octagon.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.red)
                .lineLimit(2)
        case .cancelled:
            Label("已取消", systemImage: "slash.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        default:
            Text("准备就绪（快捷键 ⌘+Return 开始）")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
