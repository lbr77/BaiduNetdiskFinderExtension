import Foundation
import BaiduPan

struct BDPMetadataRecord: Codable {
    var fsId: String
    var parentFsId: String
    var serverPath: String
    var filename: String
    var isDir: Bool
    var size: Int64
    var mtime: Int64
    var ctime: Int64
    var md5: String?
    var category: Int
}

final class BDPMetadataStore {
    static let shared = BDPMetadataStore()
    static let rootFsId = "__ROOT__"

    private let lock = NSLock()
    private var byFsId: [String: BDPMetadataRecord] = [:]
    private var fsIdByPath: [String: String] = ["/": rootFsId]
    private var anchorCounter: Int64 = 1

    private init() {
        loadFromDisk()
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: BDPSharedConfig.metadataIndexURL),
              let decoded = try? JSONDecoder().decode([BDPMetadataRecord].self, from: data) else {
            return
        }
        for r in decoded {
            byFsId[r.fsId] = r
            fsIdByPath[r.serverPath] = r.fsId
        }
    }

    private func saveLocked() {
        let records = Array(byFsId.values)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: BDPSharedConfig.metadataIndexURL, options: .atomic)
        }
    }

    func serverPath(forIdentifier idRaw: String) -> String? {
        if idRaw == Self.rootFsId { return "/" }
        lock.lock()
        defer { lock.unlock() }
        return byFsId[idRaw]?.serverPath
    }

    func record(forFsId fsId: String) -> BDPMetadataRecord? {
        lock.lock()
        defer { lock.unlock() }
        return byFsId[fsId]
    }

    func fsId(forServerPath path: String) -> String? {
        if path == "/" { return Self.rootFsId }
        lock.lock()
        defer { lock.unlock() }
        return fsIdByPath[path]
    }

    @discardableResult
    func upsert(_ item: BDPFileItem, parentFsId: String) -> BDPMetadataRecord {
        lock.lock()
        defer { lock.unlock() }
        let rec = BDPMetadataRecord(
            fsId: item.fsId,
            parentFsId: parentFsId,
            serverPath: item.serverPath,
            filename: item.serverFilename,
            isDir: item.isDir,
            size: item.size,
            mtime: item.serverMtime,
            ctime: item.serverCtime,
            md5: item.md5,
            category: item.category
        )
        if let old = byFsId[item.fsId], old.serverPath != rec.serverPath {
            fsIdByPath.removeValue(forKey: old.serverPath)
        }
        byFsId[rec.fsId] = rec
        fsIdByPath[rec.serverPath] = rec.fsId
        anchorCounter += 1
        saveLocked()
        return rec
    }

    func upsertBatch(_ items: [BDPFileItem], parentFsId: String, replaceExistingChildren: Bool = false) -> [BDPMetadataRecord] {
        lock.lock()
        defer { lock.unlock() }
        var out: [BDPMetadataRecord] = []
        out.reserveCapacity(items.count)
        var keptIds = Set<String>()
        for item in items {
            let rec = BDPMetadataRecord(
                fsId: item.fsId,
                parentFsId: parentFsId,
                serverPath: item.serverPath,
                filename: item.serverFilename,
                isDir: item.isDir,
                size: item.size,
                mtime: item.serverMtime,
                ctime: item.serverCtime,
                md5: item.md5,
                category: item.category
            )
            if let old = byFsId[item.fsId], old.serverPath != rec.serverPath {
                fsIdByPath.removeValue(forKey: old.serverPath)
            }
            byFsId[rec.fsId] = rec
            fsIdByPath[rec.serverPath] = rec.fsId
            keptIds.insert(rec.fsId)
            out.append(rec)
        }
        if replaceExistingChildren {
            let staleIds = byFsId.values
                .filter { $0.parentFsId == parentFsId && !keptIds.contains($0.fsId) }
                .map(\.fsId)
            for sid in staleIds {
                if let s = byFsId.removeValue(forKey: sid) {
                    fsIdByPath.removeValue(forKey: s.serverPath)
                }
            }
        }
        anchorCounter += 1
        saveLocked()
        return out
    }

    func updatePath(fsId: String, newServerPath: String, newFilename: String, newParentFsId: String) -> BDPMetadataRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard var rec = byFsId[fsId] else { return nil }
        let oldPath = rec.serverPath
        fsIdByPath.removeValue(forKey: oldPath)
        rec.serverPath = newServerPath
        rec.filename = newFilename
        rec.parentFsId = newParentFsId
        rec.mtime = Int64(Date().timeIntervalSince1970)
        byFsId[fsId] = rec
        fsIdByPath[newServerPath] = fsId

        // Cascade path updates for cached descendants if directory
        if rec.isDir {
            let oldPrefix = oldPath == "/" ? "/" : oldPath + "/"
            let newPrefix = newServerPath == "/" ? "/" : newServerPath + "/"
            for (k, var child) in byFsId where child.serverPath.hasPrefix(oldPrefix) {
                fsIdByPath.removeValue(forKey: child.serverPath)
                let suffix = String(child.serverPath.dropFirst(oldPrefix.count))
                child.serverPath = newPrefix + suffix
                byFsId[k] = child
                fsIdByPath[child.serverPath] = k
            }
        }
        anchorCounter += 1
        saveLocked()
        return rec
    }

    func remove(fsId: String) {
        lock.lock()
        defer { lock.unlock() }
        if let rec = byFsId.removeValue(forKey: fsId) {
            fsIdByPath.removeValue(forKey: rec.serverPath)
            if rec.isDir {
                let prefix = rec.serverPath + "/"
                let childIds = byFsId.values.filter { $0.serverPath.hasPrefix(prefix) }.map(\.fsId)
                for cid in childIds {
                    if let c = byFsId.removeValue(forKey: cid) {
                        fsIdByPath.removeValue(forKey: c.serverPath)
                    }
                }
            }
        }
        anchorCounter += 1
        saveLocked()
    }

    func currentAnchorData() -> Data {
        lock.lock()
        let val = anchorCounter
        lock.unlock()
        return withUnsafeBytes(of: val) { Data($0) }
    }
}
