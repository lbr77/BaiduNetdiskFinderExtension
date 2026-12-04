import FileProvider
import BaiduPan

final class FileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerItemIdentifier: NSFileProviderItemIdentifier
    private let pageSize = 200

    init(enumeratedItemIdentifier: NSFileProviderItemIdentifier) {
        self.containerItemIdentifier = enumeratedItemIdentifier
        super.init()
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        if containerItemIdentifier == .workingSet {
            observer.finishEnumerating(upTo: nil)
            return
        }

        let parentFsId: String
        let dirPath: String
        if containerItemIdentifier == .rootContainer {
            parentFsId = BDPMetadataStore.rootFsId
            dirPath = "/"
        } else {
            parentFsId = containerItemIdentifier.rawValue
            guard let resolved = BDPMetadataStore.shared.serverPath(forIdentifier: parentFsId) else {
                BDPSharedConfig.log("enumerateItems MISSING parentFsId=\(parentFsId)", file: "fileprovider.log")
                observer.finishEnumeratingWithError(NSFileProviderError(.noSuchItem))
                return
            }
            dirPath = resolved
        }
        BDPSharedConfig.log("enumerateItems BEGIN dir=\(dirPath) page=\(String(data: page.rawValue, encoding: .utf8) ?? "0")", file: "fileprovider.log")

        let startIndex: Int
        if let str = String(data: page.rawValue, encoding: .utf8), let parsed = Int(str) {
            startIndex = parsed
        } else {
            startIndex = 0
        }

        BDPXPCClient.shared.listDirectory(path: dirPath, startIndex: startIndex, pageCount: pageSize) { items, hasNext, error in
            if let error {
                BDPSharedConfig.log("enumerateItems dir=\(dirPath) err=\(error.localizedDescription)", file: "fileprovider.log")
                let nsErr = error as NSError
                if nsErr.domain == BDPErrorDomain && nsErr.code == BDPError.notLoggedIn.rawValue {
                    observer.finishEnumeratingWithError(NSFileProviderError(.notAuthenticated))
                } else if nsErr.domain == NSCocoaErrorDomain {
                    observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
                } else {
                    observer.finishEnumeratingWithError(nsErr)
                }
                return
            }

            let fileItems = items ?? []
            BDPSharedConfig.log("enumerateItems dir=\(dirPath) start=\(startIndex) count=\(fileItems.count) hasNext=\(hasNext)", file: "fileprovider.log")
            let records = BDPMetadataStore.shared.upsertBatch(
                fileItems,
                parentFsId: parentFsId,
                replaceExistingChildren: (startIndex == 0 && !hasNext)
            )
            let fpItems = records.map { FileProviderItem(record: $0) }
            if !fpItems.isEmpty {
                observer.didEnumerate(fpItems)
            }

            if hasNext && !fileItems.isEmpty {
                let nextOffset = startIndex + fileItems.count
                let nextData = String(nextOffset).data(using: .utf8)!
                observer.finishEnumerating(upTo: NSFileProviderPage(nextData))
            } else {
                observer.finishEnumerating(upTo: nil)
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        if containerItemIdentifier == .workingSet {
            observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
            return
        }
        // Trigger clean re-enumeration from server on change signal
        observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(BDPMetadataStore.shared.currentAnchorData()))
    }
}
