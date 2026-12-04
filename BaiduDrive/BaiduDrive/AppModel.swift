import Foundation
import AppKit
import FileProvider
import ServiceManagement
import BaiduPan

@MainActor
final class AppModel: ObservableObject {
    @Published var engineInitialized = false
    @Published var engineVersion: String = "—"
    @Published var loggedIn = false
    @Published var loginState: BDPLoginState?
    @Published var quotaTotal: Int64 = 0
    @Published var quotaUsed: Int64 = 0
    @Published var domainMounted = false
    @Published var domainPath: String = ""
    @Published var agentStatusText: String = "检查中..."
    @Published var tasks: [BDPTaskItem] = []
    @Published var isBusy = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var showWebLogin = false

    private var activeDomain: NSFileProviderDomain?

    init() {
        registerAgentIfNeeded()
        refreshAll()
    }

    func registerAgentIfNeeded() {
        let service = SMAppService.agent(plistName: BDPSharedConfig.agentPlistName)
        let currentBundlePath = Bundle.main.bundlePath
        let defaultsKey = "BDPRegisteredBundlePath"
        let previousBundlePath = UserDefaults.standard.string(forKey: defaultsKey)
        do {
            if previousBundlePath != currentBundlePath && service.status == .enabled {
                try? service.unregister()
            }
            if service.status != .enabled {
                try service.register()
            }
            UserDefaults.standard.set(currentBundlePath, forKey: defaultsKey)
        } catch {
            // May require approval in Login Items or already registered
            errorMessage = "后台引擎服务注册提示: \(error.localizedDescription)"
        }
        updateAgentStatusText(service.status)
    }

    private func updateAgentStatusText(_ status: SMAppService.Status) {
        switch status {
        case .enabled: agentStatusText = "运行就绪 (SMAppService 已启用)"
        case .requiresApproval: agentStatusText = "请在 系统设置 -> 登录项 中允许后台运行"
        case .notRegistered: agentStatusText = "未注册"
        case .notFound: agentStatusText = "未找到 Agent 配置"
        @unknown default: agentStatusText = "未知状态"
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func refreshAll() {
        let service = SMAppService.agent(plistName: BDPSharedConfig.agentPlistName)
        updateAgentStatusText(service.status)

        let proxy = BDPXPCClient.shared.proxy { [weak self] err in
            Task { @MainActor in
                self?.errorMessage = "连接后台引擎失败: \(err.localizedDescription)"
            }
        }
        proxy.getStatus { [weak self] initOK, loggedIn, state, version, err in
            Task { @MainActor in
                guard let self else { return }
                self.engineInitialized = initOK
                self.loggedIn = loggedIn
                self.loginState = state
                self.engineVersion = version ?? "—"
                if let err {
                    self.errorMessage = err.localizedDescription
                }
                if loggedIn {
                    self.refreshQuota()
                    self.refreshTasks()
                    self.syncDomainList()
                } else {
                    self.syncDomainList()
                }
            }
        }
    }

    func refreshQuota() {
        let proxy = BDPXPCClient.shared.proxy { _ in }
        proxy.fetchQuota { [weak self] total, used, err in
            Task { @MainActor in
                if err == nil && total > 0 {
                    self?.quotaTotal = total
                    self?.quotaUsed = used
                }
            }
        }
    }

    func refreshTasks() {
        let proxy = BDPXPCClient.shared.proxy { _ in }
        proxy.fetchActiveTasks { [weak self] items, _ in
            Task { @MainActor in
                self?.tasks = items ?? []
            }
        }
    }

    func importFromOfficialClient() {
        isBusy = true
        errorMessage = nil
        statusMessage = "正在从官方客户端读取登录凭据..."
        let proxy = BDPXPCClient.shared.proxy { [weak self] err in
            Task { @MainActor in
                self?.isBusy = false
                self?.errorMessage = err.localizedDescription
            }
        }
        proxy.importOfficialLogin { [weak self] state, err in
            Task { @MainActor in
                guard let self else { return }
                self.isBusy = false
                if let err {
                    self.statusMessage = nil
                    self.errorMessage = "导入失败: \(err.localizedDescription)"
                    return
                }
                self.loginState = state
                self.loggedIn = true
                self.statusMessage = "已成功导入官方客户端账号"
                self.enableFinderDomain()
                self.refreshQuota()
            }
        }
    }

    func completeWebLogin(bduss: String, stoken: String, passStoken: String?) {
        showWebLogin = false
        isBusy = true
        errorMessage = nil
        statusMessage = "正在交换 sign_key 与用户信息..."
        let proxy = BDPXPCClient.shared.proxy { [weak self] err in
            Task { @MainActor in
                self?.isBusy = false
                self?.errorMessage = err.localizedDescription
            }
        }
        proxy.loginFromWebCookies(bduss: bduss, stoken: stoken, passStoken: passStoken) { [weak self] state, err in
            Task { @MainActor in
                guard let self else { return }
                self.isBusy = false
                if let err {
                    self.statusMessage = nil
                    self.errorMessage = "网页登录交换凭据失败: \(err.localizedDescription)"
                    return
                }
                self.loginState = state
                self.loggedIn = true
                self.statusMessage = "登录成功，正在挂载 Finder 网盘..."
                self.enableFinderDomain()
                self.refreshQuota()
            }
        }
    }

    func logout() {
        isBusy = true
        errorMessage = nil
        removeFinderDomain { [weak self] in
            let proxy = BDPXPCClient.shared.proxy { err in
                Task { @MainActor in
                    self?.isBusy = false
                    self?.errorMessage = err.localizedDescription
                }
            }
            proxy.logout { err in
                Task { @MainActor in
                    guard let self else { return }
                    self.isBusy = false
                    self.loggedIn = false
                    self.loginState = nil
                    self.quotaTotal = 0
                    self.quotaUsed = 0
                    self.statusMessage = err == nil ? "已退出登录并卸载 Finder 挂载" : nil
                    self.errorMessage = err?.localizedDescription
                }
            }
        }
    }

    // MARK: - File Provider Domain Management

    func syncDomainList() {
        NSFileProviderManager.getDomainsWithCompletionHandler { [weak self] domains, err in
            Task { @MainActor in
                guard let self else { return }
                if let err {
                    self.domainMounted = false
                    self.domainPath = ""
                    self.errorMessage = "读取 FileProvider 域失败: \(err.localizedDescription)"
                    return
                }
                let match = domains.first { $0.identifier.rawValue.hasPrefix(BDPSharedConfig.domainPrefix) }
                self.activeDomain = match
                self.domainMounted = (match != nil)
                if let match, let mgr = NSFileProviderManager(for: match) {
                    mgr.getUserVisibleURL(for: .rootContainer) { url, _ in
                        Task { @MainActor in
                            self.domainPath = url?.path ?? ""
                        }
                    }
                } else {
                    self.domainPath = ""
                }
            }
        }
    }

    func enableFinderDomain() {
        guard let state = loginState else { return }
        let domId = NSFileProviderDomainIdentifier("\(BDPSharedConfig.domainPrefix)\(state.uk)")
        let display = state.username?.isEmpty == false ? "百度网盘 (\(state.username!))" : "百度网盘"
        let domain = NSFileProviderDomain(identifier: domId, displayName: display)

        NSFileProviderManager.add(domain) { [weak self] err in
            Task { @MainActor in
                guard let self else { return }
                if let err {
                    self.errorMessage = "挂载 FileProvider 域失败: \(err.localizedDescription)"
                    return
                }
                self.activeDomain = domain
                self.domainMounted = true
                self.statusMessage = "已挂载到 Finder 边栏"
                self.syncDomainList()
                self.refreshFinder()
            }
        }
    }

    func removeFinderDomain(completion: (() -> Void)? = nil) {
        NSFileProviderManager.getDomainsWithCompletionHandler { [weak self] domains, _ in
            let matches = domains.filter { $0.identifier.rawValue.hasPrefix(BDPSharedConfig.domainPrefix) }
            guard !matches.isEmpty else {
                Task { @MainActor in
                    self?.activeDomain = nil
                    self?.domainMounted = false
                    self?.domainPath = ""
                    completion?()
                }
                return
            }
            let group = DispatchGroup()
            for d in matches {
                group.enter()
                NSFileProviderManager.remove(d) { _ in group.leave() }
            }
            group.notify(queue: .main) {
                self?.activeDomain = nil
                self?.domainMounted = false
                self?.domainPath = ""
                completion?()
            }
        }
    }

    func refreshFinder() {
        guard let domain = activeDomain, let mgr = NSFileProviderManager(for: domain) else { return }
        mgr.signalEnumerator(for: .rootContainer) { [weak self] err in
            Task { @MainActor in
                if let err {
                    self?.errorMessage = "刷新 Finder 失败: \(err.localizedDescription)"
                } else {
                    self?.statusMessage = "已触发 Finder 目录刷新"
                }
            }
        }
    }

    func openInFinder() {
        guard let domain = activeDomain, let mgr = NSFileProviderManager(for: domain) else { return }
        mgr.getUserVisibleURL(for: .rootContainer) { url, err in
            Task { @MainActor in
                if let url {
                    NSWorkspace.shared.open(url)
                } else if let err {
                    self.errorMessage = "无法打开 Finder 目录: \(err.localizedDescription)"
                }
            }
        }
    }
}
