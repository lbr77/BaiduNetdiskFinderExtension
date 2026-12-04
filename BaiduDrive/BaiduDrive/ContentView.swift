import SwiftUI
import BaiduPan

struct ContentView: View {
    @ObservedObject var model: AppModel

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        TabView {
            dashboardView
                .tabItem {
                    Label("账号与挂载", systemImage: "externaldrive.badge.icloud")
                }

            VideoBrowserView(appModel: model)
                .tabItem {
                    Label("网盘与 M3U8 播放", systemImage: "play.tv")
                }
        }
        .frame(minWidth: 680, minHeight: 460)
        .sheet(isPresented: $model.showWebLogin) {
            LoginSheetView(model: model)
        }
    }

    private var dashboardView: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.icloud")
                    .font(.system(size: 36))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("BaiduDrive (File Provider)")
                        .font(.title2.bold())
                    Text("引擎版本 \(model.engineVersion) • \(model.agentStatusText)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    model.refreshAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("刷新状态")
            }

            if let err = model.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(err)
                        .font(.caption)
                        .textSelection(.enabled)
                    Spacer()
                    if model.agentStatusText.contains("系统设置") {
                        Button("打开登录项设置") {
                            model.openLoginItemsSettings()
                        }
                        .font(.caption)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            } else if let msg = model.statusMessage {
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(msg).font(.caption)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.1))
                .cornerRadius(8)
            }

            // Account card
            GroupBox("账号与容量") {
                if model.loggedIn, let state = model.loginState {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(state.username?.isEmpty == false ? state.username! : "UK \(state.uk)")
                                    .font(.headline)
                                Text("UK: \(state.uk)  |  VIP 等级: \(state.vipLevel) (flag=\(state.vipFlag))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("退出登录", role: .destructive) {
                                model.logout()
                            }
                            .disabled(model.isBusy)
                        }

                        if model.quotaTotal > 0 {
                            let ratio = Double(model.quotaUsed) / Double(model.quotaTotal)
                            VStack(alignment: .leading, spacing: 4) {
                                ProgressView(value: min(max(ratio, 0), 1))
                                Text("已用 \(formatBytes(model.quotaUsed)) / 总计 \(formatBytes(model.quotaTotal))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(6)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("尚未登录百度网盘账号")
                            .foregroundColor(.secondary)
                        HStack(spacing: 10) {
                            Button("网页扫码 / 账号登录") {
                                model.showWebLogin = true
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isBusy)

                            Button("从官方客户端导入") {
                                model.importFromOfficialClient()
                            }
                            .disabled(model.isBusy)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // Finder File Provider card
            GroupBox("Finder 集成 (NSFileProvider)") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Circle()
                            .fill(model.domainMounted ? Color.green : Color.gray)
                            .frame(width: 8, height: 8)
                        Text(model.domainMounted ? "已挂载到 Finder 边栏" : "未挂载")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if model.domainMounted {
                            Button("在 Finder 中打开") {
                                model.openInFinder()
                            }
                            .buttonStyle(.borderedProminent)
                            Button("刷新目录") {
                                model.refreshFinder()
                            }
                            Button("卸载") {
                                model.removeFinderDomain()
                            }
                        } else if model.loggedIn {
                            Button("立即挂载到 Finder") {
                                model.enableFinderDomain()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    if !model.domainPath.isEmpty {
                        Text("挂载路径: \(model.domainPath)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(6)
            }

            Spacer()
        }
        .padding(20)
    }
}
