import Foundation
import MachO
import Network
import BaiduPan

private func currentExecutableURL() -> URL {
    if let url = Bundle.main.executableURL {
        return url.resolvingSymlinksInPath()
    }
    var size: UInt32 = 4096
    var buf = [CChar](repeating: 0, count: Int(size))
    if _NSGetExecutablePath(&buf, &size) == 0 {
        return URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath()
    }
    return URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
}

private func agentLog(_ msg: String) {
    let logDir = BDPSharedConfig.appGroupURL.appendingPathComponent("Logs", isDirectory: true)
    try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    let logFile = logDir.appendingPathComponent("agent.log")
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logFile.path),
           let fh = try? FileHandle(forWritingTo: logFile) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: logFile)
        }
    }
}

private func resolveRuntimeBundle() -> Bundle? {
    let exeURL = currentExecutableURL()
    // Inside BaiduDrive.app/Contents/MacOS/BaiduDriveAgent -> ../Resources/BaiduPanRuntime.bundle
    let appResourcesBundle = exeURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/BaiduPanRuntime.bundle")
    if let b = Bundle(url: appResourcesBundle) {
        return b
    }
    // Fallback beside executable
    let sibling = exeURL.deletingLastPathComponent().appendingPathComponent("BaiduPanRuntime.bundle")
    return Bundle(url: sibling)
}

// MARK: - One-shot official credential importer subprocess

if CommandLine.arguments.count >= 3 && CommandLine.arguments[1] == "--import-official" {
    let outPath = CommandLine.arguments[2]
    guard let bundle = resolveRuntimeBundle() else {
        fputs("BaiduPanRuntime.bundle not found\n", stderr)
        _exit(2)
    }
    let sema = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 1
    let client = BDPClient.shared()
    client.initializeEngine(withRuntimeBundle: bundle, dataDirectory: nil) { err in
        if let err {
            fputs("init failed: \(err.localizedDescription)\n", stderr)
            sema.signal()
            return
        }
        client.loadLoginStateFromOfficialStore { state, loadErr in
            if let state {
                do {
                    let data = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
                    try data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
                    exitCode = 0
                } catch {
                    fputs("archive failed: \(error.localizedDescription)\n", stderr)
                }
            } else {
                fputs("load official store failed: \(loadErr?.localizedDescription ?? "unknown")\n", stderr)
            }
            sema.signal()
        }
    }
    _ = sema.wait(timeout: .now() + 20)
    client.shutdownEngine()
    _exit(exitCode)
}

// MARK: - Local Loopback HLS M3U8 Server

final class LocalHLSServer {
    static let shared = LocalHLSServer()

    private let lock = NSLock()
    private var playlists: [String: Data] = [:]
    private var listener: NWListener?
    private var port: UInt16 = 0
    private let queue = DispatchQueue(label: "dev.nvme0n1p.baidudrive.hls")

    private init() {
        startListener()
    }

    private func startListener() {
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { [weak self] st in
                if case .ready = st, let p = l.port {
                    self?.lock.lock()
                    self?.port = p.rawValue
                    self?.lock.unlock()
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            l.start(queue: queue)
            self.listener = l
        } catch {
            agentLog("HLS NWListener error: \(error.localizedDescription)")
        }
    }

    func registerPlaylist(_ m3u8: String) -> String? {
        guard let data = m3u8.data(using: .utf8) else { return nil }
        let token = UUID().uuidString
        lock.lock()
        // Keep last 32 playlists bounded
        if playlists.count > 32, let firstKey = playlists.keys.first {
            playlists.removeValue(forKey: firstKey)
        }
        playlists[token] = data
        let currentPort = port
        lock.unlock()
        guard currentPort > 0 else { return nil }
        return "http://127.0.0.1:\(currentPort)/hls/\(token).m3u8"
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self else { conn.cancel(); return }
            let reqStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = reqStr.split(separator: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let reqPath = parts.count >= 2 ? String(parts[1]) : ""

            var payload: Data?
            if reqPath.hasPrefix("/hls/") && reqPath.hasSuffix(".m3u8") {
                let token = String(reqPath.dropFirst(5).dropLast(5))
                self.lock.lock()
                payload = self.playlists[token]
                self.lock.unlock()
            }

            if let payload {
                let hdr = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                var resp = hdr.data(using: .utf8)!
                resp.append(payload)
                conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            } else {
                let hdr = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: hdr.data(using: .utf8)!, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }
}

// MARK: - Long-lived Engine Agent Service

final class BDPEngineHost: NSObject, BDPXPCServiceProtocol, BDPDownloadDelegate {
    private let client = BDPClient.shared()
    private let initQueue = DispatchQueue(label: "dev.nvme0n1p.baidudrive.agent.init")
    private var initError: Error?
    private var initialized = false
    private let initGroup = DispatchGroup()

    private let dlLock = NSLock()
    private var finishedPaths: Set<String> = []
    private var failedTasks: [String: Int] = [:]

    override init() {
        super.init()
        _ = LocalHLSServer.shared
        client.downloadDelegate = self
        initGroup.enter()
        startEngine()
    }

    private func startEngine() {
        agentLog("startEngine exe=\(currentExecutableURL().path) group=\(BDPSharedConfig.appGroupURL.path)")
        guard let bundle = resolveRuntimeBundle() else {
            agentLog("BaiduPanRuntime.bundle missing")
            initError = NSError(domain: BDPErrorDomain, code: BDPError.engineLoadFailed.rawValue,
                                userInfo: [NSLocalizedDescriptionKey: "BaiduPanRuntime.bundle missing"])
            initGroup.leave()
            return
        }

        let dataDir = BDPSharedConfig.engineDataDirectoryURL.path
        agentLog("initializing engine bundle=\(bundle.bundlePath) dataDir=\(dataDir)")
        client.initializeEngine(withRuntimeBundle: bundle, dataDirectory: dataDir) { [weak self] err in
            guard let self else { return }
            if let err {
                agentLog("engine init error: \(err.localizedDescription)")
                self.initError = err
                self.initGroup.leave()
                return
            }
            agentLog("engine init OK version=\(self.client.engineVersion ?? "?")")
            self.initialized = true
            if let saved = BDPCredentialStore.load() {
                self.client.setLoginState(saved) { loginErr in
                    agentLog("restored saved login uk=\(saved.uk) err=\(loginErr?.localizedDescription ?? "none")")
                    self.initGroup.leave()
                }
            } else {
                agentLog("no saved credentials yet")
                self.initGroup.leave()
            }
        }
    }

    private func whenReady(_ block: @escaping (Error?) -> Void) {
        initGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
            block(self.initError)
        }
    }

    // MARK: BDPDownloadDelegate

    func downloadTaskDidEnd(_ task: BDPTaskItem) {
        dlLock.lock()
        if task.state == .finished {
            finishedPaths.insert(task.serverPath)
        } else if task.state == .failed {
            failedTasks[task.serverPath] = task.errorCode
        }
        dlLock.unlock()
    }

    // MARK: BDPXPCServiceProtocol

    func getStatus(reply: @escaping (Bool, Bool, BDPLoginState?, String?, NSError?) -> Void) {
        whenReady { err in
            reply(self.client.engineInitialized,
                  self.client.loggedIn,
                  self.client.loginState,
                  self.client.engineVersion,
                  err as NSError?)
        }
    }

    func setLoginState(_ state: BDPLoginState, reply: @escaping (NSError?) -> Void) {
        whenReady { err in
            if let err { reply(err as NSError); return }
            self.client.setLoginState(state) { loginErr in
                if loginErr == nil {
                    try? BDPCredentialStore.save(state)
                }
                reply(loginErr as NSError?)
            }
        }
    }

    func logout(reply: @escaping (NSError?) -> Void) {
        whenReady { _ in
            BDPCredentialStore.clear()
            self.client.clearLoginState { err in
                reply(err as NSError?)
            }
        }
    }

    func loginFromWebCookies(bduss: String, stoken: String, passStoken: String?, reply: @escaping (BDPLoginState?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.loginStateFromWebCookies(withBDUSS: bduss, stoken: stoken, passStoken: passStoken) { state, convErr in
                guard let state else {
                    reply(nil, convErr as NSError?)
                    return
                }
                self.client.setLoginState(state) { loginErr in
                    if let loginErr {
                        reply(nil, loginErr as NSError)
                        return
                    }
                    try? BDPCredentialStore.save(state)
                    reply(state, nil)
                }
            }
        }
    }

    func importOfficialLogin(reply: @escaping (BDPLoginState?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            let tmpPath = NSTemporaryDirectory() + "bdp_import_\(UUID().uuidString).dat"
            let proc = Process()
            proc.executableURL = currentExecutableURL()
            proc.arguments = ["--import-official", tmpPath]
            let errPipe = Pipe()
            proc.standardError = errPipe
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                reply(nil, error as NSError)
                return
            }
            defer { try? FileManager.default.removeItem(atPath: tmpPath) }
            guard proc.terminationStatus == 0,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: tmpPath)),
                  let state = try? NSKeyedUnarchiver.unarchivedObject(ofClass: BDPLoginState.self, from: data) else {
                let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Official BaiduNetdisk login store not found"
                reply(nil, NSError(domain: BDPErrorDomain, code: BDPError.server.rawValue,
                                   userInfo: [NSLocalizedDescriptionKey: errMsg]))
                return
            }
            self.client.setLoginState(state) { loginErr in
                if let loginErr {
                    reply(nil, loginErr as NSError)
                    return
                }
                try? BDPCredentialStore.save(state)
                reply(state, nil)
            }
        }
    }

    func listDirectory(path: String, startIndex: Int, pageCount: Int, reply: @escaping ([BDPFileItem]?, Bool, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, false, err as NSError); return }
            self.client.listDirectory(path, cid: "0", start: startIndex, pageCount: pageCount, sortType: 0, isSortDesc: false) { items, hasNext, listErr in
                reply(items, hasNext, listErr as NSError?)
            }
        }
    }

    func downloadFile(serverPath: String, size: Int64, md5: String?, toDirectory: String, reply: @escaping (String?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }

            let dstDirURL = URL(fileURLWithPath: toDirectory, isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dstDirURL, withIntermediateDirectories: true)
            } catch {
                reply(nil, error as NSError)
                return
            }

            let filename = (serverPath as NSString).lastPathComponent
            let expectedURL = dstDirURL.appendingPathComponent(filename)

            if size == 0 {
                FileManager.default.createFile(atPath: expectedURL.path, contents: Data())
                reply(expectedURL.path, nil)
                return
            }

            self.dlLock.lock()
            self.finishedPaths.remove(serverPath)
            self.failedTasks.removeValue(forKey: serverPath)
            self.dlLock.unlock()

            let req = BDPDownloadRequest(serverPath: serverPath, localDirectory: dstDirURL.path)
            req.size = size
            req.md5 = md5

            self.client.enqueueDownloads([req], cid: "0") { enqErr in
                if let enqErr {
                    reply(nil, enqErr as NSError)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let deadline = Date().addingTimeInterval(1800)
                    while Date() < deadline {
                        if let attrs = try? FileManager.default.attributesOfItem(atPath: expectedURL.path),
                           let fileSize = attrs[.size] as? Int64,
                           fileSize == size {
                            // Ensure temp aria2/p2sp file is gone
                            let tempDownloading = expectedURL.path + ".baiduyun.p.downloading"
                            if !FileManager.default.fileExists(atPath: tempDownloading) {
                                reply(expectedURL.path, nil)
                                return
                            }
                        }
                        self.dlLock.lock()
                        let failedCode = self.failedTasks[serverPath]
                        self.dlLock.unlock()
                        if let code = failedCode {
                            reply(nil, NSError(domain: BDPErrorDomain, code: BDPError.engineCallFailed.rawValue,
                                               userInfo: [NSLocalizedDescriptionKey: "Download failed with code \(code)"]))
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                    reply(nil, NSError(domain: BDPErrorDomain, code: BDPError.timeout.rawValue,
                                       userInfo: [NSLocalizedDescriptionKey: "Download timed out for \(serverPath)"]))
                }
            }
        }
    }

    func uploadFile(localPath: String, toDirectory: String, filename: String, reply: @escaping (BDPFileItem?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.uploadFile(at: URL(fileURLWithPath: localPath), toDirectory: toDirectory, filename: filename, progress: nil) { item, upErr in
                reply(item, upErr as NSError?)
            }
        }
    }

    func createDirectory(path: String, reply: @escaping (BDPFileItem?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.createDirectory(atPath: path) { item, crErr in
                reply(item, crErr as NSError?)
            }
        }
    }

    func deleteFiles(paths: [String], reply: @escaping (NSError?) -> Void) {
        whenReady { err in
            if let err { reply(err as NSError); return }
            self.client.deleteFiles(atPaths: paths) { delErr in
                reply(delErr as NSError?)
            }
        }
    }

    func moveFiles(paths: [String], toDirectory: String, reply: @escaping (NSError?) -> Void) {
        whenReady { err in
            if let err { reply(err as NSError); return }
            self.client.moveFiles(atPaths: paths, toDirectory: toDirectory) { mvErr in
                reply(mvErr as NSError?)
            }
        }
    }

    func renameFile(path: String, newName: String, reply: @escaping (NSError?) -> Void) {
        whenReady { err in
            if let err { reply(err as NSError); return }
            self.client.renameFile(atPath: path, newName: newName) { renErr in
                reply(renErr as NSError?)
            }
        }
    }

    func fetchQuota(reply: @escaping (Int64, Int64, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(-1, -1, err as NSError); return }
            self.client.fetchQuota { total, used, qErr in
                reply(total, used, qErr as NSError?)
            }
        }
    }

    func fetchActiveTasks(reply: @escaping ([BDPTaskItem]?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.fetchTaskItems(forCID: "0", isUpload: false, type: 0, start: 0, pageCount: 50) { tasks, tErr in
                reply(tasks, tErr as NSError?)
            }
        }
    }

    func fetchStreamingM3U8(path: String, quality: String, reply: @escaping (String?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.fetchStreamingM3U8(forPath: path, quality: quality) { m3u8, sErr in
                reply(m3u8, sErr as NSError?)
            }
        }
    }

    func fetchStreamingURL(path: String, quality: String, reply: @escaping (String?, NSError?) -> Void) {
        whenReady { err in
            if let err { reply(nil, err as NSError); return }
            self.client.fetchStreamingM3U8(forPath: path, quality: quality) { m3u8, sErr in
                guard let m3u8, let urlStr = LocalHLSServer.shared.registerPlaylist(m3u8) else {
                    reply(nil, (sErr as NSError?) ?? NSError(domain: BDPErrorDomain, code: -1,
                                                           userInfo: [NSLocalizedDescriptionKey: "Failed to register HLS playlist"]))
                    return
                }
                reply(urlStr, nil)
            }
        }
    }
}

final class XPCDelegate: NSObject, NSXPCListenerDelegate {
    private let host = BDPEngineHost()
    private let iface = BDPXPCInterfaceFactory.makeInterface()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = iface
        newConnection.exportedObject = host
        newConnection.resume()
        return true
    }
}

signal(SIGTERM) { _ in
    BDPClient.shared().shutdownEngine()
    _exit(0)
}
signal(SIGINT) { _ in
    BDPClient.shared().shutdownEngine()
    _exit(0)
}

let delegate = XPCDelegate()
let listener = NSXPCListener(machServiceName: BDPSharedConfig.machServiceName)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
