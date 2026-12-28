import Foundation

/// Splits the core's stdout into lines. Used from the pipe's reader queue only.
private final class Lines: @unchecked Sendable {
    private var buffer = Data()

    func push(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let end = buffer.firstIndex(of: 0x0A) {
            lines.append(Data(buffer[buffer.startIndex..<end]))
            buffer.removeSubrange(buffer.startIndex...end)
        }
        return lines
    }
}

@MainActor
public final class CoreClient {
    private let executable: URL
    private var process: Process?
    private var input: FileHandle?
    private var restarts: [Date] = []
    public var onEvent: ((CoreEvent) -> Void)?
    public var onExit: ((_ restarted: Bool) -> Void)?

    public init(executable: URL) {
        self.executable = executable
        // Writing to a dead core must return an error, not kill the app.
        signal(SIGPIPE, SIG_IGN)
    }

    @discardableResult
    public func launch() -> Bool {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = executable
        process.standardInput = stdin
        process.standardOutput = stdout
        let lines = Lines()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(process) } }
                return
            }
            for line in lines.push(data) {
                guard let event = try? CoreEvent.decode(line) else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onEvent?(event) } }
            }
        }
        do { try process.run() } catch { return false }
        self.process = process
        input = stdin.fileHandleForWriting
        return true
    }

    public func send(_ command: CoreCommand) {
        var line = command.json()
        line.append(0x0A)
        try? input?.write(contentsOf: line)
    }

    private func exited(_ dead: Process) {
        guard dead === process else { return }
        process = nil
        input = nil
        restarts = restarts.filter { $0.timeIntervalSinceNow > -60 }
        var restarted = false
        if restarts.count < 3 {
            restarts.append(Date())
            restarted = launch()
        }
        onExit?(restarted)
    }
}
