import FileProvider
import UniformTypeIdentifiers
import BaiduPan

final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
    }

    func invalidate() {}

    func item(for identifier: NSFileProviderItemIdentifier,
              request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        if identifier == .rootContainer {
            completionHandler(FileProviderItem.rootItem, nil)
            return Progress()
        }
        if let rec = BDPMetadataStore.shared.record(forFsId: identifier.rawValue) {
            completionHandler(FileProviderItem(record: rec), nil)
        } else {
            BDPSharedConfig.log("item(for:) MISS id=\(identifier.rawValue)", file: "fileprovider.log")
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier,
                       version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        guard let rec = BDPMetadataStore.shared.record(forFsId: itemIdentifier.rawValue) else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
            return progress
        }
        if rec.isDir {
            completionHandler(nil, nil, NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError))
            return progress
        }

        progress.totalUnitCount = max(rec.size, 1)
        BDPSharedConfig.log("fetchContents start path=\(rec.serverPath) size=\(rec.size)", file: "fileprovider.log")
        BDPXPCClient.shared.downloadFile(serverPath: rec.serverPath,
                                         size: rec.size,
                                         md5: rec.md5,
                                         toDirectory: BDPSharedConfig.downloadsDirectoryURL.path) { localPath, error in
            if let error {
                BDPSharedConfig.log("fetchContents error path=\(rec.serverPath) err=\(error.localizedDescription)", file: "fileprovider.log")
                completionHandler(nil, nil, error)
                return
            }
            guard let localPath else {
                completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
                return
            }

            let srcURL = URL(fileURLWithPath: localPath)
            let parentDir = srcURL.deletingLastPathComponent()
            let stageURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "_" + rec.filename)
            do {
                if FileManager.default.fileExists(atPath: stageURL.path) {
                    try FileManager.default.removeItem(at: stageURL)
                }
                try FileManager.default.moveItem(at: srcURL, to: stageURL)
                try? FileManager.default.removeItem(at: parentDir)
                progress.completedUnitCount = progress.totalUnitCount
                completionHandler(stageURL, FileProviderItem(record: rec), nil)
            } catch {
                completionHandler(nil, nil, error)
            }
        }
        return progress
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem,
                    fields: NSFileProviderItemFields,
                    contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        let parentId = itemTemplate.parentItemIdentifier
        let parentFsId = parentId == .rootContainer ? BDPMetadataStore.rootFsId : parentId.rawValue
        guard let parentPath = BDPMetadataStore.shared.serverPath(forIdentifier: parentFsId) else {
            completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
            return progress
        }

        let isDir = itemTemplate.contentType == .folder || itemTemplate.contentType == .directory
        let targetPath = parentPath == "/" ? "/\(itemTemplate.filename)" : "\(parentPath)/\(itemTemplate.filename)"

        if isDir {
            BDPXPCClient.shared.createDirectory(path: targetPath) { item, error in
                if let error {
                    completionHandler(nil, [], false, error)
                    return
                }
                guard let item else {
                    completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                    return
                }
                let rec = BDPMetadataStore.shared.upsert(item, parentFsId: parentFsId)
                progress.completedUnitCount = 100
                completionHandler(FileProviderItem(record: rec), [], false, nil)
            }
            return progress
        }

        let stagedURL = BDPSharedConfig.uploadsDirectoryURL
            .appendingPathComponent(UUID().uuidString + "_" + itemTemplate.filename)
        do {
            if let url {
                try FileManager.default.copyItem(at: url, to: stagedURL)
            } else {
                FileManager.default.createFile(atPath: stagedURL.path, contents: Data())
            }
        } catch {
            completionHandler(nil, [], false, error)
            return progress
        }

        BDPXPCClient.shared.uploadFile(localPath: stagedURL.path,
                                       toDirectory: parentPath,
                                       filename: itemTemplate.filename) { item, error in
            try? FileManager.default.removeItem(at: stagedURL)
            if let error {
                completionHandler(nil, [], false, error)
                return
            }
            guard let item else {
                completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                return
            }
            let rec = BDPMetadataStore.shared.upsert(item, parentFsId: parentFsId)
            progress.completedUnitCount = 100
            completionHandler(FileProviderItem(record: rec), [], false, nil)
        }
        return progress
    }

    func modifyItem(_ item: NSFileProviderItem,
                    baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields,
                    contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        let fsId = item.itemIdentifier.rawValue
        guard var current = BDPMetadataStore.shared.record(forFsId: fsId) else {
            completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
            return progress
        }

        // 1. Handle content overwrite
        if changedFields.contains(.contents), let newContents {
            let parentDir = (current.serverPath as NSString).deletingLastPathComponent
            let targetDir = parentDir.isEmpty ? "/" : parentDir
            let stagedURL = BDPSharedConfig.uploadsDirectoryURL
                .appendingPathComponent(UUID().uuidString + "_" + item.filename)
            do {
                try FileManager.default.copyItem(at: newContents, to: stagedURL)
            } catch {
                completionHandler(nil, [], false, error)
                return progress
            }
            BDPXPCClient.shared.uploadFile(localPath: stagedURL.path,
                                           toDirectory: targetDir,
                                           filename: item.filename) { uploaded, error in
                try? FileManager.default.removeItem(at: stagedURL)
                if let error {
                    completionHandler(nil, [], false, error)
                    return
                }
                if let uploaded {
                    let rec = BDPMetadataStore.shared.upsert(uploaded, parentFsId: current.parentFsId)
                    progress.completedUnitCount = 100
                    completionHandler(FileProviderItem(record: rec), [], false, nil)
                } else {
                    completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                }
            }
            return progress
        }

        // 2. Handle move (reparent) and/or rename
        let newParentId = item.parentItemIdentifier
        if newParentId == .trashContainer {
            BDPXPCClient.shared.deleteFiles(paths: [current.serverPath]) { delErr in
                if delErr == nil {
                    BDPMetadataStore.shared.remove(fsId: current.fsId)
                }
                progress.completedUnitCount = 100
                completionHandler(nil, [], false, delErr)
            }
            return progress
        }
        let newParentFsId = newParentId == .rootContainer ? BDPMetadataStore.rootFsId : newParentId.rawValue
        let parentChanged = changedFields.contains(.parentItemIdentifier) && newParentFsId != current.parentFsId
        let nameChanged = changedFields.contains(.filename) && item.filename != current.filename

        let performRenameIfNeeded: (BDPMetadataRecord, @escaping (BDPMetadataRecord?, Error?) -> Void) -> Void = { rec, done in
            guard nameChanged else { done(rec, nil); return }
            BDPXPCClient.shared.renameFile(path: rec.serverPath, newName: item.filename) { err in
                if let err { done(nil, err); return }
                let parent = (rec.serverPath as NSString).deletingLastPathComponent
                let newPath = (parent == "/" || parent.isEmpty) ? "/\(item.filename)" : "\(parent)/\(item.filename)"
                let updated = BDPMetadataStore.shared.updatePath(
                    fsId: rec.fsId, newServerPath: newPath, newFilename: item.filename, newParentFsId: rec.parentFsId
                ) ?? rec
                done(updated, nil)
            }
        }

        if parentChanged {
            guard let destDir = BDPMetadataStore.shared.serverPath(forIdentifier: newParentFsId) else {
                completionHandler(nil, [], false, NSFileProviderError(.noSuchItem))
                return progress
            }
            BDPXPCClient.shared.moveFiles(paths: [current.serverPath], toDirectory: destDir) { mvErr in
                if let mvErr {
                    completionHandler(nil, [], false, mvErr)
                    return
                }
                let movedPath = destDir == "/" ? "/\(current.filename)" : "\(destDir)/\(current.filename)"
                current = BDPMetadataStore.shared.updatePath(
                    fsId: current.fsId, newServerPath: movedPath, newFilename: current.filename, newParentFsId: newParentFsId
                ) ?? current
                performRenameIfNeeded(current) { finalRec, renErr in
                    if let renErr {
                        completionHandler(nil, [], false, renErr)
                        return
                    }
                    progress.completedUnitCount = 100
                    completionHandler(FileProviderItem(record: finalRec ?? current), [], false, nil)
                }
            }
            return progress
        }

        if nameChanged {
            performRenameIfNeeded(current) { finalRec, renErr in
                if let renErr {
                    completionHandler(nil, [], false, renErr)
                    return
                }
                progress.completedUnitCount = 100
                completionHandler(FileProviderItem(record: finalRec ?? current), [], false, nil)
            }
            return progress
        }

        // Metadata-only touch
        progress.completedUnitCount = 100
        completionHandler(FileProviderItem(record: current), [], false, nil)
        return progress
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier,
                    baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        guard let rec = BDPMetadataStore.shared.record(forFsId: identifier.rawValue) else {
            completionHandler(nil)
            return progress
        }
        BDPXPCClient.shared.deleteFiles(paths: [rec.serverPath]) { error in
            if error == nil {
                BDPMetadataStore.shared.remove(fsId: rec.fsId)
            }
            progress.completedUnitCount = 100
            completionHandler(error)
        }
        return progress
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier,
                    request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        return FileProviderEnumerator(enumeratedItemIdentifier: containerItemIdentifier)
    }
}
