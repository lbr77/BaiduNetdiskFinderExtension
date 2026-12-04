import SwiftUI
import AVKit
import AVFoundation
import BaiduPan

struct AVPlayerContainerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var currentPath: String = "/"
    @Published var items: [BDPFileItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    @Published var playingItem: BDPFileItem?
    @Published var player: AVPlayer?
    @Published var selectedQuality: String = "M3U8_AUTO_720"
    @Published var streamStatus: String = ""

    private let videoExts: Set<String> = [
        "mp4", "mkv", "mov", "avi", "flv", "wmv", "webm", "ts", "m4v", "rmvb", "mpg", "mpeg", "m3u8"
    ]

    func isVideo(_ item: BDPFileItem) -> Bool {
        guard !item.isDir else { return false }
        let ext = (item.serverFilename as NSString).pathExtension.lowercased()
        return videoExts.contains(ext)
    }

    func loadDirectory(_ path: String) {
        currentPath = path
        isLoading = true
        errorMessage = nil
        BDPXPCClient.shared.listDirectory(path: path, startIndex: 0, pageCount: 200) { [weak self] list, _, err in
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                if let err {
                    self.errorMessage = err.localizedDescription
                    return
                }
                let sorted = (list ?? []).sorted { a, b in
                    if a.isDir != b.isDir { return a.isDir }
                    return a.serverFilename.localizedStandardCompare(b.serverFilename) == .orderedAscending
                }
                self.items = sorted
            }
        }
    }

    func goUp() {
        guard currentPath != "/" else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        loadDirectory(parent.isEmpty ? "/" : parent)
    }

    func playVideo(_ item: BDPFileItem, quality: String? = nil) {
        let q = quality ?? selectedQuality
        selectedQuality = q
        playingItem = item
        streamStatus = "正在请求 M3U8 流..."
        BDPXPCClient.shared.fetchStreamingURL(path: item.serverPath, quality: q) { [weak self] urlStr, err in
            Task { @MainActor in
                guard let self else { return }
                if let err {
                    self.streamStatus = "加载失败: \(err.localizedDescription)"
                    return
                }
                guard let urlStr, let url = URL(string: urlStr) else {
                    self.streamStatus = "无效的流媒体地址"
                    return
                }
                self.player?.pause()
                let p = AVPlayer(url: url)
                self.player = p
                p.play()
                self.streamStatus = "HLS 播放中 (\(q))"
            }
        }
    }

    func stopPlayback() {
        player?.pause()
        player = nil
        playingItem = nil
        streamStatus = ""
    }
}

struct VideoBrowserView: View {
    @StateObject private var vm = BrowserViewModel()
    @ObservedObject var appModel: AppModel

    private let qualities: [(String, String)] = [
        ("1080P", "M3U8_AUTO_1080"),
        ("720P", "M3U8_AUTO_720"),
        ("480P", "M3U8_AUTO_480"),
        ("360P", "M3U8_AUTO_360"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Path bar
            HStack(spacing: 8) {
                Button {
                    vm.goUp()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(vm.currentPath == "/")

                Text(vm.currentPath)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer()

                Button {
                    vm.loadDirectory(vm.currentPath)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if !appModel.loggedIn {
                Spacer()
                Text("请先在「账号与挂载」页面登录百度网盘账号")
                    .foregroundColor(.secondary)
                Spacer()
            } else {
                HSplitView {
                    // File list
                    List(vm.items, id: \.fsId) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.isDir ? "folder.fill" : (vm.isVideo(item) ? "film.fill" : "doc"))
                                .foregroundColor(item.isDir ? .accentColor : (vm.isVideo(item) ? .purple : .secondary))
                            Text(item.serverFilename)
                                .lineLimit(1)
                            Spacer()
                            if !item.isDir {
                                Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if item.isDir {
                                vm.loadDirectory(item.serverPath)
                            } else if vm.isVideo(item) {
                                vm.playVideo(item)
                            }
                        }
                    }
                    .frame(minWidth: 260)

                    // Stream player pane
                    VStack(spacing: 8) {
                        if let current = vm.playingItem {
                            HStack {
                                Text(current.serverFilename)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Picker("清晰度", selection: $vm.selectedQuality) {
                                    ForEach(qualities, id: \.1) { q in
                                        Text(q.0).tag(q.1)
                                    }
                                }
                                .frame(width: 130)
                                .onChange(of: vm.selectedQuality) { newQ in
                                    vm.playVideo(current, quality: newQ)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 8)

                            AVPlayerContainerView(player: vm.player)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.black)
                                .cornerRadius(6)
                                .padding(.horizontal, 10)

                            HStack {
                                Text(vm.streamStatus)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button("停止") { vm.stopPlayback() }
                                    .controlSize(.small)
                            }
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                        } else {
                            Spacer()
                            Image(systemName: "play.rectangle.on.rectangle")
                                .font(.system(size: 40))
                                .foregroundColor(.secondary)
                            Text("点击左侧任意视频即可 M3U8 流式播放（无需下载原文件）")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    }
                    .frame(minWidth: 320)
                }
            }
        }
        .onAppear {
            if appModel.loggedIn && vm.items.isEmpty {
                vm.loadDirectory("/")
            }
        }
        .onChange(of: appModel.loggedIn) { loggedIn in
            if loggedIn { vm.loadDirectory("/") }
        }
    }
}
