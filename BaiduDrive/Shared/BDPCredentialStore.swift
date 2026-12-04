import Foundation
import BaiduPan

enum BDPCredentialStore {
    static func save(_ state: BDPLoginState) throws {
        let data = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
        try data.write(to: BDPSharedConfig.credentialsFileURL, options: [.atomic])
    }

    static func load() -> BDPLoginState? {
        guard let data = try? Data(contentsOf: BDPSharedConfig.credentialsFileURL) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: BDPLoginState.self, from: data)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: BDPSharedConfig.credentialsFileURL)
    }
}
