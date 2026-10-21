import Foundation
import OSLog

@MainActor
final class BackendProcess {
    private var process: Process?
    private var outputPipe: Pipe?
    private let logger = Logger(subsystem: "cz.mulenmara.ArtScraper", category: "BackendProcess")

    func start() throws {
        guard process?.isRunning != true else { return }

        // Pokud už na portu 5050 běží backend (typicky LaunchAgent — viz
        // script/install_backend_agent.sh), NEpouštíme vlastní child proces.
        // Důvod: child proces podepsané .app trpí hardened-runtime omezeními
        // a Pinterest TLS handshaky v něm zamrzají. LaunchAgent tento problém nemá.
        if backendAlreadyRunning() {
            logger.info("Backend už běží na 5050 (LaunchAgent?) — nepouštím vlastní")
            return
        }

        let root = Self.projectRoot()
        let python = Self.pythonExecutable(root: root)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [root.appending(path: "gui_app.py").path]
        process.currentDirectoryURL = root
        var runtimeEnvironment = [
            "PORT": "5050",
            "PYTHONUNBUFFERED": "1"
        ]
        // Site-packages patří do bundle, interpreter je stabilní Homebrew Python
        // instalovaný na tomto Macu. Nevnášíme do signed .app absolutní symlinky
        // virtualenvu, které by rozbíjely codesign.
        if let resources = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: resources.appending(path: "Python/lib/python3.13/site-packages").path) {
            runtimeEnvironment["PYTHONPATH"] = resources.appending(path: "Python/lib/python3.13/site-packages").path
        }
        process.environment = ProcessInfo.processInfo.environment.merging(runtimeEnvironment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [logger] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
            logger.debug("\(text, privacy: .public)")
        }
        process.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self?.process = nil
                self?.outputPipe = nil
            }
        }
        try process.run()
        self.process = process
        self.outputPipe = pipe
        logger.info("Backend started")
    }

    func stop() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        process = nil
        outputPipe = nil
    }

    /// Rychlá syn-chronní kontrola: odpovídá něco na 127.0.0.1:5050?
    /// Používá se k detekci LaunchAgent backendu, abychom nespouštěli vlastní child.
    private func backendAlreadyRunning() -> Bool {
        // Zkusíme TCP connect na 5050. Pokud uspěje do 300 ms, něco tam běží.
        // NWConnection by byl čistší, ale pro jednorázový probe stačí socket.
        let port: UInt16 = 5050
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("127.0.0.1", "\(port)", &hints, &info) == 0, let first = info else {
            return false
        }
        defer { freeaddrinfo(info) }
        let fd = socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // Non-blocking connect s timeoutem.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let connectResult = Darwin.connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen)
        if connectResult == 0 { return true }
        if errno != EINPROGRESS { return false }
        var fds = fd_set()
        withUnsafeMutablePointer(to: &fds) { ptr in
            // fd_set je bitmaska; nastavíme bit pro náš fd.
            let intPtr = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: Int32.self)
            let wordIndex = Int(fd) / 32
            let bitIndex = Int(fd) % 32
            intPtr[wordIndex] |= (1 << bitIndex)
        }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)  // 300 ms
        let sel = select(fd + 1, nil, &fds, nil, &tv)
        guard sel > 0 else { return false }
        var error: Int32 = 0
        var len = socklen_t(MemoryLayout.size(ofValue: error))
        let status = getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len)
        return status == 0 && error == 0
    }

    private static func projectRoot() -> URL {
        if let configured = ProcessInfo.processInfo.environment["ARTSCRAPER_ROOT"] { return URL(fileURLWithPath: configured) }
        // Distribuovaná aplikace: backend je součástí bundle. Tím se aplikace
        // v /Applications nespouští závisle na pracovní složce vývojáře.
        if let resources = Bundle.main.resourceURL {
            let bundledBackend = resources.appending(path: "Backend")
            if FileManager.default.fileExists(atPath: bundledBackend.appending(path: "gui_app.py").path) {
                return bundledBackend
            }
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardized
        var candidate = executable.deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: candidate.appending(path: "gui_app.py").path) { return candidate }
            candidate.deleteLastPathComponent()
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    }

    private static func pythonExecutable(root: URL) -> String {
        let candidates = ["/opt/homebrew/opt/python@3.13/bin/python3.13", root.appending(path: ".venv/bin/python3").path, "/opt/homebrew/bin/python3", "/usr/bin/python3"]
        return candidates.first(where: FileManager.default.isExecutableFile(atPath:)) ?? "/usr/bin/python3"
    }
}
