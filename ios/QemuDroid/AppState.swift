import Foundation
import SwiftUI

/// 全局状态：虚拟机参数、镜像目录、日志
final class AppState: ObservableObject {

    // MARK: - 可调参数（自动持久化到 UserDefaults）
    @Published var ramMB: Int { didSet { save() } }
    @Published var cores: Int { didSet { save() } }
    @Published var width: Int { didSet { save() } }
    @Published var height: Int { didSet { save() } }
    @Published var lowRAM: Bool { didSet { save() } }

    // MARK: - 运行时状态
    @Published var imagesFolder: URL?
    @Published var preflight: [PreflightItem] = []
    @Published var preflightRan = false
    @Published var logs: [LogLine] = []
    @Published var engineMessage: String?

    private let defaults = UserDefaults.standard
    private let folderKey = "imagesFolderBookmark"

    init() {
        let d = UserDefaults.standard
        ramMB = d.object(forKey: "ramMB") as? Int ?? 1024
        cores = d.object(forKey: "cores") as? Int ?? 2
        width = d.object(forKey: "width") as? Int ?? 1280
        height = d.object(forKey: "height") as? Int ?? 720
        lowRAM = d.object(forKey: "lowRAM") as? Bool ?? true
        restoreFolder()
        appendLog("QemuDroid 控制台已启动")
    }

    private func save() {
        defaults.set(ramMB, forKey: "ramMB")
        defaults.set(cores, forKey: "cores")
        defaults.set(width, forKey: "width")
        defaults.set(height, forKey: "height")
        defaults.set(lowRAM, forKey: "lowRAM")
    }

    // MARK: - 镜像目录（安全作用域书签）
    func setImagesFolder(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        if let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: folderKey)
        }
        imagesFolder = url
        if ok { url.stopAccessingSecurityScopedResource() }
        appendLog("已选择镜像目录：\(url.lastPathComponent)")
    }

    private func restoreFolder() {
        guard let data = defaults.data(forKey: folderKey) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) {
            imagesFolder = url
        }
    }

    // MARK: - 日志
    func appendLog(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append(LogLine(time: f.string(from: Date()), text: text))
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    // MARK: - 预检
    func runPreflight() {
        guard let folder = imagesFolder else {
            appendLog("预检失败：尚未选择镜像目录")
            return
        }
        appendLog("开始镜像预检…")
        let items = ImagePreflight.check(folder: folder)
        preflight = items
        preflightRan = true
        let bad = items.filter { $0.status == .fail }.count
        appendLog(bad == 0 ? "镜像预检通过 ✓" : "镜像预检发现 \(bad) 个问题")
    }

    /// 生成给引擎用的配置摘要（M2 引擎接入后直接消费）
    var launchSummary: String {
        """
        VM: Android 8.1 Go (API 27) · arm64
        RAM: \(ramMB) MB · CPU: \(cores) 核
        显示: \(width)x\(height)
        low_ram: \(lowRAM ? "开启" : "关闭")
        加速: TCG 解释执行（iOS 16 · A11 无 JIT）
        镜像目录: \(imagesFolder?.lastPathComponent ?? "未选择")
        """
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let time: String
    let text: String
}