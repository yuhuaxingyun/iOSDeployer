import SwiftUI

struct LogConsoleView: View {
    @ObservedObject var viewModel: DeployerViewModel

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack {
                Label("运行日志", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    viewModel.copyLogsToPasteboard()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.logs.isEmpty)

                Button {
                    viewModel.clearLogs()
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.logs.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Log output area
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if viewModel.logs.isEmpty {
                            Text("暂无日志输出。选择项目或 IPA 以及目标设备后点击开始即可查看实时编译与安装进度。")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(12)
                        } else {
                            ForEach(viewModel.logs) { entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(Self.timeFormatter.string(from: entry.timestamp))
                                        .foregroundStyle(.secondary)
                                    Text(entry.message)
                                        .foregroundStyle(color(for: entry.level))
                                        .textSelection(.enabled)
                                }
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(entry.id)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: viewModel.logs.count) { _ in
                    if let lastID = viewModel.logs.last?.id {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .blue
        case .command: return .purple
        case .output: return .primary
        case .error: return .red
        case .success: return .green
        }
    }
}
