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
    @Published var preflightRunning = false
    @Published var logs: [LogLine] = []
    @Published var engineMessage: String?

    private let defaults = UserDefaults.standard
    private let folderKey = "imagesFolderBookmark"
    private let folderPathKey = "imagesFolderPath"

    init() {
        let d = UserDefaults.standard
        ramMB = d.object(forKey: "ramMB") as? Int ?? 1024
        cores = d.object(forKey: "cores") as? Int ?? 2
        width = d.object(forKey: "width") as? Int ?? 1280
        height = d.object(forKey: "height") as? Int ?? 720
        lowRAM = d.object(forKey: "lowRAM") as? Bool ?? true
        restoreFolder()
        prepareDocumentsFolder()
        appendLog("QemuDroid 控制台已启动")
        // 上次引擎运行留下的诊断日志（例如闪退时 QEMU 打印的错误 / exit / 信号）
        let diag = QemuEngine.previousDiagTail(maxLines: 24)
        if !diag.isEmpty {
            appendLog("—— 上次引擎诊断日志（末尾）——")
            for line in diag { appendLog(line) }
        }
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
        defaults.set(url.path, forKey: folderPathKey)
        if ok { url.stopAccessingSecurityScopedResource() }
        appendLog("已选择镜像目录：\(url.lastPathComponent)")
    }

    private func restoreFolder() {
        // 1) 安全作用域书签
        if let data = defaults.data(forKey: folderKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) {
                // 不在这里判断文件是否可见（安全作用域可能稍后才生效），交给预检去检查
                imagesFolder = url
                return
            }
            defaults.removeObject(forKey: folderKey)
        }
        // 2) 记录的路径（例如镜像放在 App 文稿目录里，普通路径就能访问）
        if let p = defaults.string(forKey: folderPathKey), !p.isEmpty {
            let u = URL(fileURLWithPath: p)
            if FileManager.default.fileExists(atPath: u.appendingPathComponent("kernel-ranchu").path) {
                imagesFolder = u
                return
            }
        }
        // 3) 最后在 App 文稿目录里自动找
        if let found = findImagesFolderInDocuments() {
            imagesFolder = found
        }
    }

    /// 在 App 的「文稿」目录里放一个说明文件：一来给出操作指引，二来让「文件」App 的 我的 iPhone 里
    /// 稳定显示出本 App 的文件夹（名字就是 QemuDroid）。
    private func prepareDocumentsFolder() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let fm = FileManager.default
        let marker = docs.appendingPathComponent("QemuDroid-把镜像文件夹放这里.txt")
        if !fm.fileExists(atPath: marker.path) {
            let text = """
            把解压出来的 QemuDroid8-Go-arm64 文件夹（里面应有 kernel-ranchu、system.img 等 11 个文件）
            整个「移动」或「拷贝」到本文件夹里，然后回到 QemuDroid App，点「在 App 文稿目录里自动查找」。

            也可以直接点「选择镜像文件夹」去选它。
            """
            try? text.write(to: marker, atomically: true, encoding: .utf8)
        }
        appendLog("App 文稿目录：\(docs.path)")
    }

    // MARK: - App 文稿目录自动查找（不用文件选择器）
    // UIFileSharingEnabled 打开后，「文件」App → 我的 iPhone → QemuDroid 就是本 App 的 Documents。
    // 把 QemuDroid8-Go-arm64 整个文件夹拷进去，这里递归找含 kernel-ranchu + system.img 的目录。
    func findImagesFolderInDocuments() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let fm = FileManager.default
        func isImagesDir(_ u: URL) -> Bool {
            fm.fileExists(atPath: u.appendingPathComponent("kernel-ranchu").path) &&
            fm.fileExists(atPath: u.appendingPathComponent("system.img").path)
        }
        if isImagesDir(docs) { return docs }
        guard let en = fm.enumerator(at: docs, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        for case let u as URL in en {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, isImagesDir(u) { return u }
        }
        return nil
    }

    @discardableResult
    func discoverInDocuments() -> Bool {
        if let found = findImagesFolderInDocuments() {
            setImagesFolder(found)
            runPreflight()
            return true
        }
        appendLog("App 文稿目录里没有找到镜像文件夹")
        return false
    }

    // MARK: - 日志
    func appendLog(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.append(LogLine(time: f.string(from: Date()), text: text))
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }

    // MARK: - 预检（后台线程执行，绝不阻塞主线程/界面）
    func runPreflight() {
        guard let folder = imagesFolder else {
            appendLog("预检失败：尚未选择镜像目录")
            return
        }
        preflightRunning = true
        appendLog("开始镜像预检…")
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = folder.startAccessingSecurityScopedResource()
            let items = ImagePreflight.check(folder: folder)
            if scoped { folder.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                self.preflight = items
                self.preflightRan = true
                self.preflightRunning = false
                let bad = items.filter { $0.status == .fail }.count
                self.appendLog(bad == 0 ? "镜像预检通过 ✓" : "镜像预检发现 \(bad) 个问题")
            }
        }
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