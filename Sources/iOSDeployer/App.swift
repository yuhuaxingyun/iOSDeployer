import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure the app becomes a regular foreground GUI app even when launched via `swift run`
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct iOSDeployerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var viewModel = DeployerViewModel()

    var body: some Scene {
        WindowGroup("iOSDeployer - 设备打包安装工具") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 920, minHeight: 620)
                .onAppear {
                    viewModel.bootstrap()
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1040, height: 700)
    }
}
