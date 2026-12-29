// GlintCore platform · ProcessRunner: one child process through Foundation.Process. Absolute executable path and an
// argument array, never a shell string. stdout and stderr are drained concurrently (a large `simctl list -j` would
// otherwise fill the 64 KB pipe and deadlock), the run has a hard timeout (SIGTERM, then SIGKILL), and a cancelled
// caller terminates the child.
import Darwin
import Foundation
import Synchronization

struct ProcessOutput: Sendable {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var timedOut: Bool
    /// Set when the process never started (missing executable, spawn failure); `status` is then a ToolRunner status.
    var launchFailure: String?
    var duration: Duration

    var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    var succeeded: Bool { launchFailure == nil && !timedOut && status == 0 }
}

enum ProcessRunner {
    /// stdout beyond this is dropped (the largest listing we parse is a few hundred KB).
    static let maxStdoutBytes = 32 << 20
    /// Only the end of stderr is ever reported.
    static let maxStderrBytes = 64 << 10
    /// After the child exits, how long to wait for EOF on its pipes (a grandchild may still hold them open).
    static let pipeGrace: DispatchTimeInterval = .seconds(2)
    /// After SIGTERM on timeout, how long before SIGKILL.
    static let killGrace: Duration = .seconds(3)

    static func run(_ executable: String, _ arguments: [String], environment overrides: [String: String] = [:],
                    timeout: Duration) async -> ProcessOutput {
        let clock = ContinuousClock()
        let start = clock.now
        guard executable.hasPrefix("/"), access(executable, X_OK) == 0 else {
            return ProcessOutput(status: ToolRunner.Status.notInstalled, stdout: Data(), stderr: Data(), timedOut: false,
                                 launchFailure: "\(executable) not found", duration: start.duration(to: clock.now))
        }
        // A caller that is already cancelled never starts a child (a destructive command must not begin late).
        guard !Task.isCancelled else {
            return ProcessOutput(status: ToolRunner.Status.launchFailed, stdout: Data(), stderr: Data(), timedOut: false,
                                 launchFailure: "cancelled before \(executable) started", duration: start.duration(to: clock.now))
        }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env.merge(overrides) { _, new in new }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = Collector()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                collector.close(.stdout)
            } else {
                collector.append(data, to: .stdout)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                collector.close(.stderr)
            } else {
                collector.append(data, to: .stderr)
            }
        }
        process.terminationHandler = { p in
            collector.exited(status: p.terminationStatus)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + pipeGrace) { collector.graceExpired() }
        }

        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            return ProcessOutput(status: ToolRunner.Status.launchFailed, stdout: Data(), stderr: Data(), timedOut: false,
                                 launchFailure: "\(executable): \(error.localizedDescription)",
                                 duration: start.duration(to: clock.now))
        }
        collector.started(pid: process.processIdentifier)

        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            collector.timeOut()
            try? await Task.sleep(for: killGrace)
            guard !Task.isCancelled else { return }
            collector.signal(SIGKILL)
        }
        await withTaskCancellationHandler {
            await collector.wait()
        } onCancel: {
            collector.signal(SIGTERM)
        }
        timer.cancel()
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        let result = collector.result()
        return ProcessOutput(status: result.status, stdout: result.stdout, stderr: result.stderr,
                             timedOut: result.timedOut, launchFailure: nil, duration: start.duration(to: clock.now))
    }

    /// Lock-protected state shared by the pipe handlers, the termination handler, the timer and the waiter.
    final class Collector: Sendable {
        enum Stream { case stdout, stderr }

        struct State {
            var stdout = Data()
            var stderr = Data()
            var stdoutOpen = true
            var stderrOpen = true
            var pid: pid_t?
            var exited = false
            var status: Int32 = 0
            var timedOut = false
            var graceExpired = false
            var finished = false
            var continuation: CheckedContinuation<Void, Never>?

            var isComplete: Bool { exited && ((!stdoutOpen && !stderrOpen) || graceExpired) }
        }

        private let state = Mutex(State())

        func started(pid: pid_t) { state.withLock { $0.pid = pid } }

        func append(_ data: Data, to stream: Stream) {
            state.withLock { s in
                switch stream {
                case .stdout:
                    let room = ProcessRunner.maxStdoutBytes - s.stdout.count
                    if room > 0 { s.stdout.append(data.prefix(room)) }
                case .stderr:
                    s.stderr.append(data)
                    if s.stderr.count > ProcessRunner.maxStderrBytes {
                        s.stderr.removeFirst(s.stderr.count - ProcessRunner.maxStderrBytes)
                    }
                }
            }
        }

        func close(_ stream: Stream) {
            update { s in
                switch stream {
                case .stdout: s.stdoutOpen = false
                case .stderr: s.stderrOpen = false
                }
            }
        }

        func exited(status: Int32) {
            update { s in
                s.exited = true
                s.status = status
            }
        }

        func graceExpired() { update { $0.graceExpired = true } }

        /// The timeout fired: mark it and ask the child to stop.
        func timeOut() {
            state.withLock { s in
                guard !s.exited, let pid = s.pid else { return }
                s.timedOut = true
                _ = kill(pid, SIGTERM)
            }
        }

        /// Signals the child only while it has not been reaped (the pid cannot have been reused yet).
        func signal(_ sig: Int32) {
            state.withLock { s in
                guard !s.exited, let pid = s.pid else { return }
                _ = kill(pid, sig)
            }
        }

        func wait() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { s -> Bool in
                    if s.finished { return true }
                    s.continuation = c
                    return false
                }
                if resumeNow { c.resume() }
            }
        }

        func result() -> (status: Int32, stdout: Data, stderr: Data, timedOut: Bool) {
            state.withLock { ($0.status, $0.stdout, $0.stderr, $0.timedOut) }
        }

        /// Applies a change and resumes the waiter (outside the lock) once the run is complete.
        private func update(_ change: (inout State) -> Void) {
            let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
                change(&s)
                guard !s.finished, s.isComplete else { return nil }
                s.finished = true
                defer { s.continuation = nil }
                return s.continuation
            }
            waiter?.resume()
        }
    }
}

extension Duration {
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
