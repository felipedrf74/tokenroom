import Foundation

extension BlockingIO {
    struct ProcessOutput: Sendable {
        var status: Int32
        var stdout: Data
        var timedOut: Bool

        var succeeded: Bool {
            !timedOut && status == 0
        }
    }

    static func runProcess(
        _ executable: URL,
        arguments: [String],
        timeout: TimeInterval = 5,
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil,
        input: Data? = nil,
        maxOutput: Int = 16 * 1024 * 1024,
        terminateGrace: TimeInterval = 1,
        drainGrace: TimeInterval = 1
    ) -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        if let environment {
            process.environment = environment
        }
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return ProcessOutput(status: -1, stdout: Data(), timedOut: false)
        }

        let output = PipeOutput(stdout.fileHandleForReading, limit: maxOutput) { process.terminate() }
        if let input, let stdin {
            let writer = stdin.fileHandleForWriting
            writer.write(input)
            try? writer.close()
        }

        let timedOut = exited.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + terminateGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + terminateGrace)
            }
        }
        return ProcessOutput(
            status: timedOut ? -1 : process.terminationStatus,
            stdout: output.finish(within: drainGrace),
            timedOut: timedOut
        )
    }

    private final class PipeOutput: @unchecked Sendable {
        private let queue = DispatchQueue(label: "app.tokenroom.process-output", qos: .utility)
        private let descriptor: Int32
        private let source: any DispatchSourceRead
        private let limit: Int
        private let onOverflow: @Sendable () -> Void
        private let ended = DispatchSemaphore(value: 0)
        private var isOpen = true
        private var data = Data()

        init(_ handle: FileHandle, limit: Int, onOverflow: @escaping @Sendable () -> Void) {
            descriptor = handle.fileDescriptor
            self.limit = limit
            self.onOverflow = onOverflow
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
            source = Dispatch.DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [self] in takeWhatIsThere() }
            source.setCancelHandler { try? handle.close() }
            source.resume()
        }

        func finish(within grace: TimeInterval) -> Data {
            queue.sync { takeWhatIsThere() }
            _ = ended.wait(timeout: .now() + grace)
            return queue.sync {
                takeWhatIsThere()
                end()
                return data
            }
        }

        private func takeWhatIsThere() {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while isOpen {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer[..<count])
                    guard data.count > limit else { continue }
                    onOverflow()
                    end()
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    end()
                } else if errno == EAGAIN {
                    return
                }
            }
        }

        private func end() {
            guard isOpen else { return }
            isOpen = false
            source.cancel()
            ended.signal()
        }
    }
}
