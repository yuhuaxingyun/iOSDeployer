import SwiftUI

struct DeviceSidebarView: View {
    @ObservedObject var viewModel: DeployerViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("已连接设备", systemImage: "iphone.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await viewModel.refreshAll() }
                } label: {
                    if viewModel.isRefreshingDevices {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderless)
                .help("刷新设备列表与工具环境")
                .disabled(viewModel.isRefreshingDevices)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Device list
            if viewModel.devices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "cable.connector.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("未检测到设备")
                        .font(.subheadline.weight(.medium))
                    Text("请通过数据线或局域网连接 iPhone / iPad，并在设备上点击「信任此电脑」，然后点击右上角刷新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(viewModel.devices, selection: $viewModel.selectedDeviceID) { device in
                    DeviceRowView(
                        device: device,
                        isSelected: viewModel.selectedDeviceID == device.id
                    )
                    .tag(device.id)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        viewModel.selectedDeviceID = device.id
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            // Environment status panel
            EnvironmentStatusCard(status: viewModel.environment)
                .padding(12)
        }
        .frame(minWidth: 250, idealWidth: 270)
    }
}

private struct DeviceRowView: View {
    let device: ConnectedDevice
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.iconName)
                .font(.title2)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(device.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Image(systemName: device.connectionType.symbolName)
                        Text(device.connectionType.rawValue)
                    }
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(Capsule())
                }

                Text(device.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(device.udid)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct EnvironmentStatusCard: View {
    let status: EnvironmentStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本机工具链状态")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                toolBadge("xcodebuild", available: status.hasXcodeBuild)
                toolBadge("devicectl", available: status.hasDeviceCtl)
            }
            HStack(spacing: 8) {
                toolBadge("ideviceinstaller", available: status.hasIdevicesInstaller)
                toolBadge("ios-deploy", available: status.hasIosDeploy)
            }

            if let version = status.xcodeVersionText {
                Text(version)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let warning = status.summaryWarning {
                Text(warning)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func toolBadge(_ name: String, available: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(available ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
            Text(name)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(available ? .primary : .secondary)
        }
    }
}
