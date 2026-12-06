import Cocoa
import Darwin
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var serverProcess: Process?
    private var logFileHandle: FileHandle?
    private var userRequestedStop = false
    private var isStarting = false
    private var externalServerDetected = false

    private let port: Int = {
        if let envPort = ProcessInfo.processInfo.environment["PORT"],
           let parsed = Int(envPort), parsed > 0, parsed < 65536 {
            return parsed
        }
        return 8080
    }()

    private lazy var dataDir: URL = {
        if let envDir = ProcessInfo.processInfo.environment["ARENA_DJ_DATA_DIR"], !envDir.isEmpty {
            return URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("Arena DJ Soundboard", isDirectory: true)
    }()

    private lazy var logDir: URL = {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return lib.appendingPathComponent("Logs/Arena DJ Soundboard", isDirectory: true)
    }()

    private var logFileURL: URL {
        logDir.appendingPathComponent("server.log")
    }

    private var localURL: URL {
        URL(string: "http://localhost:\(port)")!
    }

    // MARK: - App Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate menu bar instances; re-launching opens the browser directly
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !running.isEmpty {
                NSWorkspace.shared.open(localURL)
                NSApp.terminate(nil)
                return
            }
        }

        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        startServer(openBrowserWhenReady: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isServerRunning() || isPortListening(port: port) {
            NSWorkspace.shared.open(localURL)
        } else {
            startServer(openBrowserWhenReady: true)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopServerSync()
    }

    // MARK: - Status Bar UI

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            if let symbol = NSImage(systemSymbolName: "headphones", accessibilityDescription: "Arena DJ Soundboard") {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "DJ"
            }
            button.toolTip = "Arena DJ Soundboard"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        rebuildMenu(menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let managedRunning = isServerRunning()
        let listening = isPortListening(port: port)
        let active = managedRunning || listening
        let lanIP = getLocalIPAddress()

        let statusText: String
        if isStarting {
            statusText = "⏳ Server startet auf Port \(port)…"
        } else if managedRunning {
            statusText = "● Läuft auf http://localhost:\(port)"
        } else if listening {
            statusText = "● Externer Server aktiv (Port \(port))"
        } else {
            statusText = "○ Server gestoppt"
        }

        let statusHeader = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        if active, let ip = lanIP {
            let wifiItem = NSMenuItem(title: "WLAN: http://\(ip):\(port)", action: nil, keyEquivalent: "")
            wifiItem.isEnabled = false
            menu.addItem(wifiItem)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: "Soundboard im Browser öffnen",
            action: #selector(openInBrowser),
            keyEquivalent: "o"
        )
        openItem.target = self
        menu.addItem(openItem)

        if let ip = lanIP {
            let copyItem = NSMenuItem(
                title: "WLAN-URL kopieren (http://\(ip):\(port))",
                action: #selector(copyWifiURL),
                keyEquivalent: ""
            )
            copyItem.target = self
            menu.addItem(copyItem)
        }

        menu.addItem(.separator())

        if managedRunning {
            let restartItem = NSMenuItem(
                title: "Server neu starten",
                action: #selector(restartServerAction),
                keyEquivalent: "r"
            )
            restartItem.target = self
            menu.addItem(restartItem)

            let stopItem = NSMenuItem(
                title: "Server stoppen",
                action: #selector(stopServerAction),
                keyEquivalent: ""
            )
            stopItem.target = self
            menu.addItem(stopItem)
        } else if !listening && !isStarting {
            let startItem = NSMenuItem(
                title: "Server starten",
                action: #selector(startServerAction),
                keyEquivalent: ""
            )
            startItem.target = self
            menu.addItem(startItem)
        }

        menu.addItem(.separator())

        let dataItem = NSMenuItem(
            title: "Datenordner öffnen (Musik & DB)",
            action: #selector(openDataFolder),
            keyEquivalent: ""
        )
        dataItem.target = self
        menu.addItem(dataItem)

        let logItem = NSMenuItem(
            title: "Server-Log anzeigen",
            action: #selector(openLogFile),
            keyEquivalent: ""
        )
        logItem.target = self
        menu.addItem(logItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Arena DJ Soundboard beenden",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func updateIconState() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, let button = self.statusItem.button else { return }
            let running = self.isServerRunning() || self.isPortListening(port: self.port)
            button.appearsDisabled = !running && !self.isStarting
        }
    }

    // MARK: - Actions

    @objc private func openInBrowser() {
        if isServerRunning() || isPortListening(port: port) {
            NSWorkspace.shared.open(localURL)
        } else {
            startServer(openBrowserWhenReady: true)
        }
    }

    @objc private func copyWifiURL() {
        let ip = getLocalIPAddress() ?? "localhost"
        let urlString = "http://\(ip):\(port)"
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(urlString, forType: .string)
    }

    @objc private func startServerAction() {
        startServer(openBrowserWhenReady: true)
    }

    @objc private func stopServerAction() {
        stopServerSync()
        updateIconState()
    }

    @objc private func restartServerAction() {
        stopServerSync()
        startServer(openBrowserWhenReady: false)
    }

    @objc private func openDataFolder() {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dataDir)
    }

    @objc private func openLogFile() {
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
        }
        NSWorkspace.shared.open(logFileURL)
    }

    @objc private func quitApp() {
        stopServerSync()
        NSApp.terminate(nil)
    }

    // MARK: - Server Process Management

    private func isServerRunning() -> Bool {
        guard let proc = serverProcess else { return false }
        return proc.isRunning
    }

    private func resolveServerScript(resourcesURL: URL) -> URL {
        let overrideScript = dataDir.appendingPathComponent("app_override/server.py")
        if FileManager.default.fileExists(atPath: overrideScript.path) {
            return overrideScript
        }
        return resourcesURL.appendingPathComponent("app/server.py")
    }

    private func prepareLogHandle() -> FileHandle? {
        let fm = FileManager.default
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)

        // Rotate log if larger than 5 MB
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 5 * 1024 * 1024 {
            let backup = logDir.appendingPathComponent("server.log.old")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: logFileURL, to: backup)
        }

        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }

        guard let handle = try? FileHandle(forWritingTo: logFileURL) else {
            return nil
        }
        handle.seekToEndOfFile()
        let formatter = ISO8601DateFormatter()
        let banner = "\n--- Arena DJ Soundboard Start (\(formatter.string(from: Date()))) ---\n"
        if let data = banner.data(using: .utf8) {
            handle.write(data)
        }
        return handle
    }

    private func startServer(openBrowserWhenReady: Bool) {
        if isServerRunning() {
            if openBrowserWhenReady {
                NSWorkspace.shared.open(localURL)
            }
            return
        }

        if isPortListening(port: port) {
            externalServerDetected = true
            updateIconState()
            if openBrowserWhenReady {
                NSWorkspace.shared.open(localURL)
            }
            return
        }

        guard let resourcesURL = Bundle.main.resourceURL else {
            showErrorAlert(
                title: "App-Ressourcen nicht gefunden",
                message: "Das App-Bundle scheint beschädigt zu sein."
            )
            return
        }

        let pythonHome = resourcesURL.appendingPathComponent("python")
        let pythonBin = pythonHome.appendingPathComponent("bin/python3")
        let bundledBinDir = resourcesURL.appendingPathComponent("bin")
        let certFile = resourcesURL.appendingPathComponent("cert.pem")
        let serverScript = resolveServerScript(resourcesURL: resourcesURL)

        guard FileManager.default.isExecutableFile(atPath: pythonBin.path) else {
            showErrorAlert(
                title: "Eingebettetes Python fehlt",
                message: "Konnte \(pythonBin.path) nicht finden."
            )
            return
        }

        guard FileManager.default.fileExists(atPath: serverScript.path) else {
            showErrorAlert(
                title: "Server-Skript fehlt",
                message: "Konnte \(serverScript.path) nicht finden."
            )
            return
        }

        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = pythonBin
        proc.arguments = [serverScript.path]
        proc.currentDirectoryURL = serverScript.deletingLastPathComponent()

        var env = ProcessInfo.processInfo.environment
        env["PORT"] = String(port)
        env["ARENA_DJ_DATA_DIR"] = dataDir.path
        env["PYTHONHOME"] = pythonHome.path
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "VIRTUAL_ENV")

        if FileManager.default.fileExists(atPath: certFile.path) {
            env["SSL_CERT_FILE"] = certFile.path
        } else if FileManager.default.fileExists(atPath: "/etc/ssl/cert.pem") {
            env["SSL_CERT_FILE"] = "/etc/ssl/cert.pem"
        }

        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(bundledBinDir.path):\(existingPath)"
        proc.environment = env

        logFileHandle?.closeFile()
        logFileHandle = prepareLogHandle()
        if let handle = logFileHandle {
            proc.standardOutput = handle
            proc.standardError = handle
        }

        userRequestedStop = false
        externalServerDetected = false
        isStarting = true
        updateIconState()

        proc.terminationHandler = { [weak self] terminatedProc in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let wasExpected = self.userRequestedStop || terminatedProc.terminationStatus == 0
                if self.serverProcess === terminatedProc {
                    self.serverProcess = nil
                }
                self.isStarting = false
                self.updateIconState()

                if !wasExpected {
                    self.showCrashAlert(exitCode: terminatedProc.terminationStatus)
                }
            }
        }

        do {
            try proc.run()
            serverProcess = proc
        } catch {
            isStarting = false
            updateIconState()
            showErrorAlert(
                title: "Server konnte nicht gestartet werden",
                message: error.localizedDescription
            )
            return
        }

        // Wait asynchronously until HTTP server responds, then open browser
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var ready = false
            for _ in 0..<120 {
                if !proc.isRunning {
                    break
                }
                if self.isPortListening(port: self.port) {
                    ready = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            DispatchQueue.main.async {
                self.isStarting = false
                self.updateIconState()
                if ready && openBrowserWhenReady {
                    NSWorkspace.shared.open(self.localURL)
                }
            }
        }
    }

    private func stopServerSync() {
        guard let proc = serverProcess else { return }
        userRequestedStop = true
        if proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(2.5)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        serverProcess = nil
        logFileHandle?.closeFile()
        logFileHandle = nil
    }

    // MARK: - Alerts

    private func showErrorAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showCrashAlert(exitCode: Int32) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Arena DJ Soundboard wurde unerwartet beendet"
        alert.informativeText = "Der Server wurde mit Exit-Code \(exitCode) beendet. Details findest du im Server-Log."
        alert.addButton(withTitle: "Log anzeigen")
        alert.addButton(withTitle: "Neu starten")
        alert.addButton(withTitle: "Schließen")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openLogFile()
        } else if response == .alertSecondButtonReturn {
            startServer(openBrowserWhenReady: true)
        }
    }

    // MARK: - Networking Helpers

    private func isPortListening(port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        if sock < 0 { return false }
        defer { close(sock) }

        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private func getLocalIPAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallbackIP: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    sa,
                    socklen_t(sa.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: current.pointee.ifa_name)
                    if name == "en0" {
                        return ip
                    }
                    if fallbackIP == nil && !ip.hasPrefix("169.254.") {
                        fallbackIP = ip
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return fallbackIP
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
