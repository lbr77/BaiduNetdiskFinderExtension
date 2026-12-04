import Foundation
import BaiduPan

@objc(BDPXPCServiceProtocol)
protocol BDPXPCServiceProtocol {
    func getStatus(reply: @escaping (Bool, Bool, BDPLoginState?, String?, NSError?) -> Void)
    func setLoginState(_ state: BDPLoginState, reply: @escaping (NSError?) -> Void)
    func logout(reply: @escaping (NSError?) -> Void)
    func loginFromWebCookies(bduss: String, stoken: String, passStoken: String?, reply: @escaping (BDPLoginState?, NSError?) -> Void)
    func importOfficialLogin(reply: @escaping (BDPLoginState?, NSError?) -> Void)

    func listDirectory(path: String, startIndex: Int, pageCount: Int, reply: @escaping ([BDPFileItem]?, Bool, NSError?) -> Void)
    func downloadFile(serverPath: String, size: Int64, md5: String?, toDirectory: String, reply: @escaping (String?, NSError?) -> Void)
    func uploadFile(localPath: String, toDirectory: String, filename: String, reply: @escaping (BDPFileItem?, NSError?) -> Void)
    func createDirectory(path: String, reply: @escaping (BDPFileItem?, NSError?) -> Void)
    func deleteFiles(paths: [String], reply: @escaping (NSError?) -> Void)
    func moveFiles(paths: [String], toDirectory: String, reply: @escaping (NSError?) -> Void)
    func renameFile(path: String, newName: String, reply: @escaping (NSError?) -> Void)

    func fetchQuota(reply: @escaping (Int64, Int64, NSError?) -> Void)
    func fetchActiveTasks(reply: @escaping ([BDPTaskItem]?, NSError?) -> Void)
    func fetchStreamingM3U8(path: String, quality: String, reply: @escaping (String?, NSError?) -> Void)
    func fetchStreamingURL(path: String, quality: String, reply: @escaping (String?, NSError?) -> Void)
}

enum BDPXPCInterfaceFactory {
    static func makeInterface() -> NSXPCInterface {
        let iface = NSXPCInterface(with: BDPXPCServiceProtocol.self)

        let loginClasses = NSSet(array: [BDPLoginState.self, NSString.self, NSError.self]) as! Set<AnyHashable>
        let fileListClasses = NSSet(array: [NSArray.self, BDPFileItem.self, NSString.self, NSError.self]) as! Set<AnyHashable>
        let fileItemClasses = NSSet(array: [BDPFileItem.self, NSString.self, NSError.self]) as! Set<AnyHashable>
        let taskListClasses = NSSet(array: [NSArray.self, BDPTaskItem.self, NSString.self, NSError.self]) as! Set<AnyHashable>
        let pathArrayClasses = NSSet(array: [NSArray.self, NSString.self]) as! Set<AnyHashable>

        iface.setClasses(loginClasses, for: #selector(BDPXPCServiceProtocol.getStatus(reply:)), argumentIndex: 2, ofReply: true)
        iface.setClasses(loginClasses, for: #selector(BDPXPCServiceProtocol.setLoginState(_:reply:)), argumentIndex: 0, ofReply: false)
        iface.setClasses(loginClasses, for: #selector(BDPXPCServiceProtocol.loginFromWebCookies(bduss:stoken:passStoken:reply:)), argumentIndex: 0, ofReply: true)
        iface.setClasses(loginClasses, for: #selector(BDPXPCServiceProtocol.importOfficialLogin(reply:)), argumentIndex: 0, ofReply: true)

        iface.setClasses(fileListClasses, for: #selector(BDPXPCServiceProtocol.listDirectory(path:startIndex:pageCount:reply:)), argumentIndex: 0, ofReply: true)
        iface.setClasses(fileItemClasses, for: #selector(BDPXPCServiceProtocol.uploadFile(localPath:toDirectory:filename:reply:)), argumentIndex: 0, ofReply: true)
        iface.setClasses(fileItemClasses, for: #selector(BDPXPCServiceProtocol.createDirectory(path:reply:)), argumentIndex: 0, ofReply: true)

        iface.setClasses(pathArrayClasses, for: #selector(BDPXPCServiceProtocol.deleteFiles(paths:reply:)), argumentIndex: 0, ofReply: false)
        iface.setClasses(pathArrayClasses, for: #selector(BDPXPCServiceProtocol.moveFiles(paths:toDirectory:reply:)), argumentIndex: 0, ofReply: false)

        iface.setClasses(taskListClasses, for: #selector(BDPXPCServiceProtocol.fetchActiveTasks(reply:)), argumentIndex: 0, ofReply: true)

        return iface
    }
}
