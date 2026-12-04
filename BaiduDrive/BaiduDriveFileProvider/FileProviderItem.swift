import FileProvider
import UniformTypeIdentifiers

final class FileProviderItem: NSObject, NSFileProviderItem {
    let record: BDPMetadataRecord

    init(record: BDPMetadataRecord) {
        self.record = record
        super.init()
    }

    static var rootItem: FileProviderItem {
        let root = BDPMetadataRecord(
            fsId: BDPMetadataStore.rootFsId,
            parentFsId: BDPMetadataStore.rootFsId,
            serverPath: "/",
            filename: "百度网盘",
            isDir: true,
            size: 0,
            mtime: 0,
            ctime: 0,
            md5: nil,
            category: 6
        )
        return FileProviderItem(record: root)
    }

    var itemIdentifier: NSFileProviderItemIdentifier {
        if record.fsId == BDPMetadataStore.rootFsId {
            return .rootContainer
        }
        return NSFileProviderItemIdentifier(record.fsId)
    }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
        if record.fsId == BDPMetadataStore.rootFsId || record.parentFsId == BDPMetadataStore.rootFsId {
            return .rootContainer
        }
        return NSFileProviderItemIdentifier(record.parentFsId)
    }

    var capabilities: NSFileProviderItemCapabilities {
        if record.isDir {
            return [.allowsReading, .allowsAddingSubItems, .allowsContentEnumerating,
                    .allowsRenaming, .allowsReparenting, .allowsDeleting]
        }
        return [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
    }

    var filename: String {
        record.filename
    }

    var contentType: UTType {
        if record.isDir {
            return .folder
        }
        let ext = (record.filename as NSString).pathExtension
        if !ext.isEmpty, let ut = UTType(filenameExtension: ext) {
            return ut
        }
        return .data
    }

    var documentSize: NSNumber? {
        record.isDir ? nil : NSNumber(value: record.size)
    }

    var creationDate: Date? {
        record.ctime > 0 ? Date(timeIntervalSince1970: TimeInterval(record.ctime)) : nil
    }

    var contentModificationDate: Date? {
        record.mtime > 0 ? Date(timeIntervalSince1970: TimeInterval(record.mtime)) : nil
    }

    var itemVersion: NSFileProviderItemVersion {
        let contentVer = "\(record.mtime)_\(record.size)_\(record.md5 ?? "")".data(using: .utf8)!
        let metaVer = "\(record.mtime)_\(record.serverPath)".data(using: .utf8)!
        return NSFileProviderItemVersion(contentVersion: contentVer, metadataVersion: metaVer)
    }
}
