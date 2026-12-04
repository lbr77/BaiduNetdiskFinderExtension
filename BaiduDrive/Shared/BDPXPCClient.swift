import Foundation
import BaiduPan

final class BDPXPCClient {
    static let shared = BDPXPCClient()

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private let iface = BDPXPCInterfaceFactory.makeInterface()

    private func getConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let conn = connection {
            return conn
        }
        let conn = NSXPCConnection(machServiceName: BDPSharedConfig.machServiceName, options: [])
        conn.remoteObjectInterface = iface
        conn.invalidationHandler = { [weak self] in
            self?.lock.lock()
            self?.connection = nil
            self?.lock.unlock()
        }
        conn.interruptionHandler = { [weak self] in
            self?.lock.lock()
            self?.connection = nil
            self?.lock.unlock()
        }
        conn.resume()
        connection = conn
        return conn
    }

    func proxy(onError: @escaping (NSError) -> Void) -> BDPXPCServiceProtocol {
        let conn = getConnection()
        return conn.remoteObjectProxyWithErrorHandler { err in
            onError(err as NSError)
        } as! BDPXPCServiceProtocol
    }

    func listDirectory(path: String, startIndex: Int, pageCount: Int,
                       completion: @escaping ([BDPFileItem]?, Bool, NSError?) -> Void) {
        let p = proxy { err in completion(nil, false, err) }
        p.listDirectory(path: path, startIndex: startIndex, pageCount: pageCount, reply: completion)
    }

    func downloadFile(serverPath: String, size: Int64, md5: String?, toDirectory: String,
                      completion: @escaping (String?, NSError?) -> Void) {
        let p = proxy { err in completion(nil, err) }
        p.downloadFile(serverPath: serverPath, size: size, md5: md5, toDirectory: toDirectory, reply: completion)
    }

    func uploadFile(localPath: String, toDirectory: String, filename: String,
                    completion: @escaping (BDPFileItem?, NSError?) -> Void) {
        let p = proxy { err in completion(nil, err) }
        p.uploadFile(localPath: localPath, toDirectory: toDirectory, filename: filename, reply: completion)
    }

    func createDirectory(path: String, completion: @escaping (BDPFileItem?, NSError?) -> Void) {
        let p = proxy { err in completion(nil, err) }
        p.createDirectory(path: path, reply: completion)
    }

    func deleteFiles(paths: [String], completion: @escaping (NSError?) -> Void) {
        let p = proxy { err in completion(err) }
        p.deleteFiles(paths: paths, reply: completion)
    }

    func moveFiles(paths: [String], toDirectory: String, completion: @escaping (NSError?) -> Void) {
        let p = proxy { err in completion(err) }
        p.moveFiles(paths: paths, toDirectory: toDirectory, reply: completion)
    }

    func renameFile(path: String, newName: String, completion: @escaping (NSError?) -> Void) {
        let p = proxy { err in completion(err) }
        p.renameFile(path: path, newName: newName, reply: completion)
    }

    func fetchStreamingM3U8(path: String, quality: String, completion: @escaping (String?, NSError?) -> Void) {
        let p = proxy { err in completion(nil, err) }
        p.fetchStreamingM3U8(path: path, quality: quality, reply: completion)
    }

    func fetchStreamingURL(path: String, quality: String, completion: @escaping (String?, NSError?) -> Void) {
        let p = proxy { err in completion(nil, err) }
        p.fetchStreamingURL(path: path, quality: quality, reply: completion)
    }
}
