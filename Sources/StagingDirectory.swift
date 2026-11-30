import Foundation

final class StagingDirectory {
    private enum State {
        case pending, committed, discarded
    }

    let url: URL

    private let lock = NSLock()
    private var state = State.pending

    private var signalSources: [DispatchSourceSignal] = []

    private static let signals = [SIGINT, SIGTERM]

    init(_ path: URL) throws {
        self.url = try FileManager.default.url(for: .itemReplacementDirectory,
                                               in: .userDomainMask, appropriateFor: path,
                                               create: true)

        for sig in Self.signals {
            // The main thread is blocked during processing, so we'll want to handle signals
            // asynchronously via Dispatch instead.
            signal(sig, SIG_IGN)

            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [weak self] in self?.handleSignal(sig) }
            source.resume()

            self.signalSources.append(source)
        }
    }

    deinit {
        for source in self.signalSources {
            source.cancel()
        }
        for sig in Self.signals {
            signal(sig, SIG_DFL)
        }
    }

    func commit(_ fileNames: [String], to output: URL, replace: Bool) throws {
        self.lock.lock()
        defer { self.lock.unlock() }

        assert(self.state == .pending, "commit after \(self.state)")

        do {
            for name in fileNames {
                let source = self.url.appendingPathComponent(name)
                let destination = output.appendingPathComponent(name)

                if replace, FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: source)
                } else {
                    try FileManager.default.moveItem(at: source, to: destination)
                }
            }
        } catch {
            self.state = .discarded

            try? FileManager.default.removeItem(at: self.url)
            throw error
        }

        self.state = .committed
        try? FileManager.default.removeItem(at: self.url)
    }

    func discard() {
        self.lock.lock()
        defer { self.lock.unlock() }

        guard self.state == .pending else { return }

        self.state = .discarded
        try? FileManager.default.removeItem(at: self.url)
    }

    private func handleSignal(_ sig: Int32) -> Never {
        self.lock.lock()

        let message: String
        switch self.state {
        case .pending:
            try? FileManager.default.removeItem(at: self.url)
            message = "Interrupted; no output written"
        case .committed:
            message = "Interrupted after output was written"
        case .discarded:
            message = "Interrupted after an error"
        }

        // _exit, not exit: the main thread is still in CoreML, so do not run atexit handlers.
        // _exit does not flush stdio, so flush the progress output first.
        fflush(stdout)
        printError(message)
        _exit(128 + sig)
    }
}
