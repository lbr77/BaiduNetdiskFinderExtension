import Foundation

enum BDPSharedConfig {
    static let teamID = "TEAMID0000"
    static let appGroupID = "TEAMID0000.dev.nvme0n1p.baidudrive"
    static let machServiceName = "TEAMID0000.dev.nvme0n1p.baidudrive.xpc"
    static let agentPlistName = "dev.nvme0n1p.baidudrive.agent.plist"
    static let domainPrefix = "baidu-pan-"

    static var appGroupURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return url
        }
        // Fallback for non-sandboxed CLI / dev runs if containerURL returns nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fallback = home
            .appendingPathComponent("Library/Group Containers", isDirectory: true)
            .appendingPathComponent(appGroupID, isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static var downloadsDirectoryURL: URL {
        let dir = appGroupURL.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var uploadsDirectoryURL: URL {
        let dir = appGroupURL.appendingPathComponent("Uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var engineDataDirectoryURL: URL {
        let dir = appGroupURL.appendingPathComponent("EngineData", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var credentialsFileURL: URL {
        appGroupURL.appendingPathComponent("login_state.dat")
    }

    static var metadataIndexURL: URL {
        appGroupURL.appendingPathComponent("metadata_index.json")
    }

    static func log(_ message: String, file: String) {
        let logDir = appGroupURL.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logFile = logDir.appendingPathComponent(file)
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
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
