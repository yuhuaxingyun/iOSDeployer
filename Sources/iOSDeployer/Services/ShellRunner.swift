import Foundation

struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool { exitCode == 0 }
}

final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    func attach(_ process: Process) {
        lock.lock()
        let shouldTerminate = isCancelled
        self.process = process
        lock.unlock()
        if shouldTerminate && process.isRunning {
            process.terminate()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

enum ShellRunner {
    private static let augmentedPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func which(_ executable: String) async -> String? {
        let result = try? await run(
            executable: "/usr/bin/env",
            arguments: ["which", executable]
        )
        guard let result, result.succeeded else { return nil }
        let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    static func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        handle: ProcessHandle? = nil,
        onOutput: (@Sendable (String, Bool) -> Void)? = nil
    ) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let currentDirectory {
                    process.currentDirectoryURL = currentDirectory
                }

                var env = ProcessInfo.processInfo.environment
                let existingPath = env["PATH"] ?? ""
                env["PATH"] = existingPath.isEmpty ? augmentedPath : "\(augmentedPath):\(existingPath)"
                env["NSUnbufferedIO"] = "YES"
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let lock = NSLock()
                var stdoutChunks = Data()
                var stderrChunks = Data()

                stdoutPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                    let data = fileHandle.availableData
                    guard !data.isEmpty else { return }
                    lock.lock()
                    stdoutChunks.append(data)
                    lock.unlock()
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        onOutput?(text, false)
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                    let data = fileHandle.availableData
                    guard !data.isEmpty else { return }
                    lock.lock()
                    stderrChunks.append(data)
                    lock.unlock()
                    if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                        onOutput?(text, true)
                    }
                }

                handle?.attach(process)

                do {
                    try process.run()
                    process.waitUntilExit()

                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                    lock.lock()
                    if !remainingOut.isEmpty {
                        stdoutChunks.append(remainingOut)
                        if let text = String(data: remainingOut, encoding: .utf8), !text.isEmpty {
                            onOutput?(text, false)
                        }
                    }
                    if !remainingErr.isEmpty {
                        stderrChunks.append(remainingErr)
                        if let text = String(data: remainingErr, encoding: .utf8), !text.isEmpty {
                            onOutput?(text, true)
                        }
                    }
                    let finalStdout = String(data: stdoutChunks, encoding: .utf8) ?? ""
                    let finalStderr = String(data: stderrChunks, encoding: .utf8) ?? ""
                    lock.unlock()

                    continuation.resume(returning: ShellResult(
                        exitCode: process.terminationStatus,
                        stdout: finalStdout,
                        stderr: finalStderr
                    ))
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
