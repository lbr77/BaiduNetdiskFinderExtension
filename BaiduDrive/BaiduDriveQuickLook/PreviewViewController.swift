import Cocoa
import QuickLookUI
import AVKit
import AVFoundation
import FileProvider
import BaiduPan

final class PreviewViewController: NSViewController, QLPreviewingController {
    private var playerView: AVPlayerView!
    private var statusLabel: NSTextField!
    private var qualityPopup: NSPopUpButton!
    private var headerBar: NSVisualEffectView!
    private var player: AVPlayer?
    private var statusObserver: NSKeyValueObservation?
    private var currentServerPath: String?

    private let qualities: [(title: String, code: String)] = [
        ("1080P", "M3U8_AUTO_1080"),
        ("720P", "M3U8_AUTO_720"),
        ("480P", "M3U8_AUTO_480"),
        ("360P", "M3U8_AUTO_360"),
    ]

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))

        playerView = AVPlayerView()
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        root.addSubview(playerView)

        headerBar = NSVisualEffectView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.material = .hudWindow
        headerBar.blendingMode = .withinWindow
        headerBar.state = .active
        headerBar.wantsLayer = true
        headerBar.layer?.cornerRadius = 8
        root.addSubview(headerBar)

        statusLabel = NSTextField(labelWithString: "正在加载流媒体...")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        headerBar.addSubview(statusLabel)

        qualityPopup = NSPopUpButton()
        qualityPopup.translatesAutoresizingMaskIntoConstraints = false
        qualityPopup.controlSize = .small
        for q in qualities {
            qualityPopup.addItem(withTitle: q.title)
        }
        qualityPopup.selectItem(at: 1) // 720P default
        qualityPopup.target = self
        qualityPopup.action = #selector(qualityChanged(_:))
        headerBar.addSubview(qualityPopup)

        NSLayoutConstraint.activate([
            playerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: root.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            headerBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            headerBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            headerBar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            headerBar.heightAnchor.constraint(equalToConstant: 32),

            statusLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            qualityPopup.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 10),
            qualityPopup.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            qualityPopup.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
        ])

        self.view = root
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        player?.pause()
    }

    deinit {
        statusObserver?.invalidate()
        player?.pause()
    }

    @objc private func qualityChanged(_ sender: NSPopUpButton) {
        guard let serverPath = currentServerPath else { return }
        let idx = max(0, min(sender.indexOfSelectedItem, qualities.count - 1))
        loadStream(serverPath: serverPath, quality: qualities[idx].code)
    }

    private func extractBaiduServerPath(from url: URL) -> String? {
        // Path inside CloudStorage looks like:
        // .../Library/CloudStorage/BaiduDrive-百度网盘(xxx)/folder/video.mp4
        let comps = url.pathComponents
        if let csIdx = comps.firstIndex(of: "CloudStorage"), csIdx + 1 < comps.count {
            let domainFolder = comps[csIdx + 1]
            if domainFolder.hasPrefix("BaiduDrive-") {
                let relComps = comps.dropFirst(csIdx + 2)
                let relPath = "/" + relComps.joined(separator: "/")
                return relPath
            }
        }
        return nil
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        BDPSharedConfig.log("QuickLook preparePreview url=\(url.path)", file: "quicklook.log")

        if let serverPath = extractBaiduServerPath(from: url) {
            currentServerPath = serverPath
            DispatchQueue.main.async {
                self.statusLabel.stringValue = "HLS 流式加载: \((serverPath as NSString).lastPathComponent)"
                self.qualityPopup.isHidden = false
                self.loadStream(serverPath: serverPath, quality: "M3U8_AUTO_720") { err in
                    handler(err)
                }
            }
            return
        }

        // Not a BaiduDrive FileProvider URL — fall back to local AVPlayer playback
        DispatchQueue.main.async {
            self.headerBar.isHidden = true
            let p = AVPlayer(url: url)
            self.player = p
            self.playerView.player = p
            p.play()
            handler(nil)
        }
    }

    private func loadStream(serverPath: String, quality: String, completion: ((Error?) -> Void)? = nil) {
        BDPXPCClient.shared.fetchStreamingURL(path: serverPath, quality: quality) { [weak self] urlStr, error in
            DispatchQueue.main.async {
                guard let self else { completion?(error); return }
                if let error {
                    BDPSharedConfig.log("QuickLook stream error path=\(serverPath) err=\(error.localizedDescription)", file: "quicklook.log")
                    self.statusLabel.stringValue = "流媒体加载失败: \(error.localizedDescription)"
                    completion?(error)
                    return
                }
                guard let urlStr, let streamURL = URL(string: urlStr) else {
                    let err = NSError(domain: "BaiduDriveQuickLook", code: -1,
                                      userInfo: [NSLocalizedDescriptionKey: "Invalid stream URL"])
                    self.statusLabel.stringValue = "无效的流媒体地址"
                    completion?(err)
                    return
                }
                BDPSharedConfig.log("QuickLook playing url=\(urlStr)", file: "quicklook.log")
                self.statusLabel.stringValue = "HLS 流式播放 • \((serverPath as NSString).lastPathComponent)"

                self.statusObserver?.invalidate()
                self.player?.pause()

                let item = AVPlayerItem(url: streamURL)
                let p = AVPlayer(playerItem: item)
                self.player = p
                self.playerView.player = p
                self.statusObserver = item.observe(\.status, options: [.new]) { [weak self] it, _ in
                    DispatchQueue.main.async {
                        if it.status == .failed {
                            let msg = it.error?.localizedDescription ?? "未知播放错误"
                            self?.statusLabel.stringValue = "播放失败: \(msg)"
                            BDPSharedConfig.log("AVPlayerItem failed: \(msg)", file: "quicklook.log")
                        }
                    }
                }
                p.play()
                completion?(nil)
            }
        }
    }
}
