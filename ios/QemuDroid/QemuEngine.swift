import Foundation
import CoreGraphics
import UIKit
import Darwin

/// 引擎阶段
enum EnginePhase: Equatable {
    case idle
    case loading        // dlopen QEMU framework
    case booting        // qemu_init / 等待 QMP 就绪
    case running        // QMP 已连接，正在抓帧
    case stopping
    case stopped
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "未启动"
        case .loading: return "加载 QEMU 内核…"
        case .booting: return "初始化虚拟机…"
        case .running: return "运行中（TCG 解释执行）"
        case .stopping: return "正在停止…"
        case .stopped: return "已停止"
        case .failed(let m): return "失败：\(m)"
        }
    }
}

enum QMPError: Error, LocalizedError {
    case io
    case eof
    case server(String)

    var errorDescription: String? {
        switch self {
        case .io: return "QMP 读写失败"
        case .eof: return "QMP 连接已关闭"
        case .server(let m): return "QMP 错误：\(m)"
        }
    }
}

/// QMP 协议的极简客户端：unix socket + 行分隔 JSON。
final class QMPClient {
    private var fd: Int32 = -1
    private var buf = Data()
    /// 最近一次 init 失败的原因（诊断用）
    static var lastError = ""

    init?(path: String, timeoutSec: TimeInterval = 4) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            QMPClient.lastError = "socket() errno=\(errno)"
            return nil
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= cap else {
            QMPClient.lastError = "path too long (\(bytes.count)B)"
            Darwin.close(fd); fd = -1; return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            bytes.withUnsafeBytes { src in dst.copyBytes(from: src) }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            QMPClient.lastError = "connect errno=\(errno) (\(String(cString: strerror(errno)))) path=\(path)"
            Darwin.close(fd); fd = -1; return nil
        }
        QMPClient.lastError = "connected"
        var tv = timeval(tv_sec: Int(timeoutSec), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close() }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    private func sendLine(_ obj: [String: Any]) throws {
        var payload = try JSONSerialization.data(withJSONObject: obj)
        payload.append(0x0A)
        try payload.withUnsafeBytes { raw -> Void in
            guard let base = raw.baseAddress else { throw QMPError.io }
            var off = 0
            while off < raw.count {
                let n = write(fd, base.advanced(by: off), raw.count - off)
                if n <= 0 { throw QMPError.io }
                off += n
            }
        }
    }

    /// 读取下一条非事件消息（跳过 QMP event）
    func readMessage() throws -> [String: Any] {
        while true {
            if let nl = buf.firstIndex(of: 0x0A) {
                let line = buf.subdata(in: buf.startIndex..<nl)
                buf.removeSubrange(buf.startIndex...nl)
                if line.isEmpty { continue }
                if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    if obj["event"] != nil { continue }
                    return obj
                }
                continue
            }
            var tmp = [UInt8](repeating: 0, count: 65536)
            let n = recv(fd, &tmp, tmp.count, 0)
            if n <= 0 { throw QMPError.eof }
            buf.append(contentsOf: tmp[0..<n])
        }
    }

    func call(_ name: String, _ args: [String: Any] = [:]) throws -> Any {
        try sendLine(["execute": name, "arguments": args])
        let resp = try readMessage()
        if let err = resp["error"] {
            throw QMPError.server("\(name): \(err)")
        }
        return resp["return"] ?? NSNull()
    }

    /// 执行一条 HMP（人类可读监视器）命令
    func hmp(_ line: String) throws -> String {
        let r = try call("human-monitor-command", ["command-line": line])
        return (r as? String) ?? ""
    }
}

@_silgen_name("qd_diag_init")
private func qd_diag_init(_ path: UnsafePointer<CChar>)

@_silgen_name("qd_diag_note")
private func qd_diag_note(_ s: UnsafePointer<CChar>)

private func qemuThreadEntry(_ arg: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    QemuEngine.shared.runQemuThread()
    return nil
}

/// QEMU（UTM 的 iOS-TCI 构建）在 App 进程内的封装。
/// 画面：Guest 侧 simple-framebuffer 写在物理地址 0x50000000 的 1280x720 BGRA 显存，
///       宿主侧通过 QMP `pmemsave` 抓取这块内存生成 CGImage（无需 QEMU 自带显示设备）。
final class QemuEngine: ObservableObject {

    static let shared = QemuEngine()

    // MARK: - 显存布局（必须与 tools/virt-patched.dts 的 simple-framebuffer 节点一致）
    static let fbPhys: UInt64 = 0x5000_0000
    static let fbWidth = 1280
    static let fbHeight = 720
    static let fbStride = fbWidth * 4
    static let fbBytes = fbStride * fbHeight

    // MARK: - 对外状态
    @Published var phase: EnginePhase = .idle
    @Published var frame: CGImage?
    @Published var frameCount = 0
    @Published var fps: Double = 0
    @Published var uptime: String = "00:00"
    @Published var messages: [String] = []
    @Published var serialTail: [String] = []

    // MARK: - 内部
    private let workQueue = DispatchQueue(label: "qemudroid.engine.io", qos: .userInitiated)
    private let launchQueue = DispatchQueue(label: "qemudroid.engine.launch", qos: .userInitiated)
    private var diagOffset: UInt64 = 0
    private var qmp: QMPClient?
    private var handle: UnsafeMutableRawPointer?
    private var thread: pthread_t?
    private var frameTimer: DispatchSourceTimer?
    private var statusTimer: DispatchSourceTimer?
    private var folderURL: URL?
    private var folderAccessGiven = false
    private var tmpDir: String = ""
    private var framePath: String = ""
    private var serialLogPath: String = ""
    private var startDate: Date?
    private var running = false
    private var lastFrameData: Data?
    private var firstPaintSeen = false
    private var fpsWindowStart = Date()
    private var fpsWindowCount = 0
    private var lastSerialReadAt: Date = .distantPast

    private typealias InitFn = @convention(c) (Int32, UnsafePointer<UnsafePointer<CChar>?>?, UnsafePointer<UnsafePointer<CChar>?>?) -> Int32
    private typealias VoidFn = @convention(c) () -> Void
    private var qemuInit: InitFn?
    private var qemuMainLoop: VoidFn?
    private var qemuCleanup: VoidFn?
    private var cArgv: [UnsafeMutablePointer<CChar>] = []
    private var cEnvp: [UnsafeMutablePointer<CChar>] = []

    private init() {}

    // MARK: - 日志
    private func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "[\(f.string(from: Date()))] \(s)"
        DispatchQueue.main.async {
            self.messages.append(line)
            if self.messages.count > 400 { self.messages.removeFirst(self.messages.count - 400) }
        }
    }

    private func setPhase(_ p: EnginePhase) {
        DispatchQueue.main.async { self.phase = p }
    }

    // MARK: - 诊断日志路径（App 文稿目录，重启 App 后还能看到上次运行的诊断）
    static var diagLogPath: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("qd-diag.log").path
    }

    /// 读取上一次运行留下的诊断日志末尾几行（闪退后重新打开 App 时在「控制台」展示）
    static func previousDiagTail(maxLines: Int = 24) -> [String] {
        guard let fh = FileHandle(forReadingAtPath: diagLogPath) else { return [] }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let want: UInt64 = 16384
        let start = size > want ? size - want : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return [] }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        return Array(lines.suffix(maxLines))
    }

    /// 当前进程物理内存占用（MB），用来判断是否被系统内存压力杀掉（jetsam）
    static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576.0
    }

    // MARK: - 启动
    // 注意：dlopen（200 MB 的 framework）与 QEMU 线程创建都放到后台队列，避免阻塞主线程；
    // 出错时不再抛异常，而是把 phase 置为 .failed（运行页会显示原因，控制台会记日志）。
    func start(config: EngineConfig, imagesFolder: URL) throws {
        guard !running else { return }
        running = true
        startDate = Date()
        lastFrameData = nil
        firstPaintSeen = false
        frame = nil
        fpsWindowStart = Date(); fpsWindowCount = 0
        setPhase(.loading)
        launchQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                try self.launchSync(config: config, imagesFolder: imagesFolder)
            } catch {
                self.log("启动失败：\(error.localizedDescription)")
                self.running = false
                self.setPhase(.failed(error.localizedDescription))
            }
        }
    }

    private func launchSync(config: EngineConfig, imagesFolder: URL) throws {
        // 1) 释放上一次运行的线程参数
        freeCStrings()

        // 2) 镜像目录安全作用域
        folderURL = imagesFolder
        folderAccessGiven = imagesFolder.startAccessingSecurityScopedResource()

        // 3) 临时目录与 socket 路径
        let fm = FileManager.default
        tmpDir = NSTemporaryDirectory() + "qemudroid"
        try? fm.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        let qmpSock = tmpDir + "/qmp.sock"
        let serSock = tmpDir + "/serial.sock"
        framePath = tmpDir + "/frame.raw"
        serialLogPath = tmpDir + "/serial.log"
        for p in [qmpSock, serSock, serialLogPath, framePath] { try? fm.removeItem(atPath: p) }

        // 4) dlopen QEMU framework（UTM 的 iOS-TCI 版本，位于 .app/Frameworks/）
        setPhase(.loading)
        let frameworksDir = Bundle.main.bundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        let fwDirPath = frameworksDir.path
        let oldCwd = fm.currentDirectoryPath
        fm.changeCurrentDirectoryPath(fwDirPath)
        guard let h = dlopen("qemu-aarch64-softmmu.framework/qemu-aarch64-softmmu", RTLD_LOCAL) else {
            fm.changeCurrentDirectoryPath(oldCwd)
            let err = String(cString: dlerror())
            releaseFolderAccess()
            throw EngineError.frameworkMissing(err)
        }
        handle = h
        guard let initSym = dlsym(h, "qemu_init"),
              let loopSym = dlsym(h, "qemu_main_loop"),
              let cleanupSym = dlsym(h, "qemu_cleanup") else {
            dlclose(h)
            handle = nil
            fm.changeCurrentDirectoryPath(oldCwd)
            releaseFolderAccess()
            throw EngineError.frameworkMissing("framework 内缺少 qemu_init / qemu_main_loop / qemu_cleanup 符号")
        }
        qemuInit = unsafeBitCast(initSym, to: InitFn.self)
        qemuMainLoop = unsafeBitCast(loopSym, to: VoidFn.self)
        qemuCleanup = unsafeBitCast(cleanupSym, to: VoidFn.self)

        // dlopen 完成后切到短目录 tmpDir：iOS 沙盒的绝对路径太长（>104 字节），
        // 而 QEMU 的 unix socket 路径上限是 104 字节，所以 -qmp / -chardev 的 socket 一律用相对路径。
        let chdirOK = fm.changeCurrentDirectoryPath(tmpDir)
        diagNote("[engine] dlopen+dlsym ok, chdir(tmpDir)=\(chdirOK) cwd=\(fm.currentDirectoryPath)")

        // 5) 组装 QEMU 参数
        guard let dtbPath = Bundle.main.path(forResource: "virt-patched", ofType: "dtb") else {
            releaseFolderAccess()
            throw EngineError.frameworkMissing("App 包里缺少 virt-patched.dtb")
        }
        let folder = imagesFolder.path
        let kernelCmdline = "console=ttyAMA0 earlycon=pl011,0x09000000 androidboot.hardware=ranchu androidboot.selinux=permissive qemu=1 loglevel=4"
        let args: [String] = [
            "qemu-aarch64-softmmu",
            "-M", "virt",
            "-cpu", "cortex-a53",
            "-smp", "\(config.cores)",
            "-m", "\(config.ramMB)",
            "-kernel", "\(folder)/kernel-ranchu",
            "-initrd", "\(folder)/ramdisk.img",
            "-dtb", dtbPath,
            "-append", kernelCmdline,
            // 磁盘钉死在固定总线上（virtio-mmio-bus.0 地址最低，内核按地址升序枚举）：
            // bus.0→vda=system、bus.1→vdb=cache、bus.2→vdc=data、bus.3→vdd=vendor，
            // 与设备树 fstab（vda1/vdd1）和 ramdisk fstab.ranchu（vdb/vdc）严格对应。
            "-drive", "if=none,id=systemd,format=raw,file=\(folder)/system.img",
            "-device", "virtio-blk-device,drive=systemd,bus=virtio-mmio-bus.0",
            "-drive", "if=none,id=cached,format=raw,file=\(folder)/cache.img",
            "-device", "virtio-blk-device,drive=cached,bus=virtio-mmio-bus.1",
            "-drive", "if=none,id=userdatad,format=raw,file=\(folder)/userdata.img",
            "-device", "virtio-blk-device,drive=userdatad,bus=virtio-mmio-bus.2",
            "-drive", "if=none,id=vendord,format=raw,file=\(folder)/vendor.img",
            "-device", "virtio-blk-device,drive=vendord,bus=virtio-mmio-bus.3",
            "-display", "none",
            "-monitor", "none",
            // 关键：不加 -nic none 时 QEMU 会给 virt 机自动加一张默认网卡（virtio-net-pci），
            // 它会去加载选项 ROM efi-virtio.rom，而 UTM framework 没带这个文件 → 直接报错退出。
            "-nic", "none",
            "-qmp", "unix:qmp.sock,server=on,wait=off",                       // 相对 cwd(=tmpDir)，避开 104 字节上限
            "-chardev", "socket,id=ser0,path=serial.sock,server=on,wait=off,logfile=\(serialLogPath),logappend=on",
            "-serial", "chardev:ser0",
            "-no-reboot",
        ]
        log("QEMU 参数: " + args.joined(separator: " "))
        diagNote("[engine] argv: " + args.joined(separator: " "))

        // 6) 环境变量（QEMU/GLib 需要可写 tmp）
        setenv("TMPDIR", tmpDir, 1)
        setenv("XDG_RUNTIME_DIR", tmpDir, 1)
        setenv("HOME", tmpDir, 1)
        cArgv = args.map { strdup($0) }
        let envStrings = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        cEnvp = envStrings.map { strdup($0) }

        // 7) 起 QEMU 线程（qemu_init → qemu_main_loop → qemu_cleanup）
        setPhase(.booting)
        // 诊断日志：截断旧文件 → 把 stdout/stderr 重定向进去 → 捕获 exit()/abort()/信号
        let diagPath = Self.diagLogPath
        try? fm.removeItem(atPath: diagPath)
        diagOffset = 0
        qd_diag_init(diagPath)
        log("诊断日志：\(diagPath)")
        var attr = pthread_attr_t()
        pthread_attr_init(&attr)
        pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0)
        pthread_attr_setstacksize(&attr, 8 * 1024 * 1024)   // 默认 512KB 对 QEMU 太小
        let rc = pthread_create(&thread, &attr, qemuThreadEntry, nil)
        pthread_attr_destroy(&attr)
        diagNote("[engine] pthread_create rc=\(rc)")
        if rc != 0 {
            running = false
            releaseFolderAccess()
            throw EngineError.frameworkMissing("pthread_create 失败 rc=\(rc)")
        }
        log("已启动 QEMU 线程（\(config.cores) 核 / \(config.ramMB) MB）")

        // 8) 等待 QMP 就绪
        // 注意：进程 cwd 已切到 tmpDir，这里必须用短的相对路径 "qmp.sock" 去 connect ——
        // iOS 沙盒的绝对路径有 100+ 字节，超过 sockaddr_un.sun_path 的 104 字节上限（0.5.5 里正是因此连不上）。
        waitForQMP(path: "qmp.sock", attempt: 0)
    }

    private func waitForQMP(path: String, attempt: Int) {
        workQueue.asyncAfter(deadline: .now() + (attempt == 0 ? 0.4 : 0.5)) { [weak self] in
            guard let self = self, self.running else { return }
            self.readDiagNewLines()
            let elapsed = Date().timeIntervalSince(self.startDate ?? Date())
            if attempt < 14 || attempt % 20 == 0 {
                self.diagNote(String(format: "[qmp] probe #%d t=%.1fs connect=%@", attempt, elapsed, QMPClient.lastError))
            }
            if [0, 2, 6, 20, 60, 120, 180, 239].contains(attempt) {
                self.diagNote("[qmp]   tmpDir: \(self.describeTmpDir())")
                self.diagNote("[qmp]   serial: \(self.serialTailShort())")
            }
            if let c = QMPClient(path: path) {
                do {
                    _ = try c.readMessage()                    // QMP greeting
                    _ = try c.call("qmp_capabilities")         // 进入命令模式
                    self.qmp = c
                    self.log("QMP 已连接")
                    self.setPhase(.running)
                    self.startTimers()
                    return
                } catch {
                    if attempt < 14 || attempt % 20 == 0 {
                        self.diagNote("[qmp]   connected but handshake failed: \(error.localizedDescription)")
                    }
                    c.close()
                }
            }
            if attempt < 240 {   // 最多约 2 分钟
                self.waitForQMP(path: path, attempt: attempt + 1)
            } else {
                self.log("等待 QMP 超时")
                self.setPhase(.failed("等待 QMP 超时"))
            }
        }
    }

    // MARK: - QEMU 线程体
    fileprivate func runQemuThread() {
        diagNote("[thread] qemu_init begin")
        var argvPtrs: [UnsafePointer<CChar>?] = cArgv.map { UnsafePointer($0) }
        argvPtrs.append(nil)
        var envpPtrs: [UnsafePointer<CChar>?] = cEnvp.map { UnsafePointer($0) }
        envpPtrs.append(nil)
        var rc: Int32 = -1
        if let f = qemuInit {
            rc = argvPtrs.withUnsafeBufferPointer { av in
                envpPtrs.withUnsafeBufferPointer { ev in
                    f(Int32(cArgv.count), av.baseAddress, ev.baseAddress)
                }
            }
        }
        diagNote("[thread] qemu_init returned \(rc)")
        if rc == 0 {
            diagNote("[thread] qemu_main_loop begin")
            qemuMainLoop?()
            diagNote("[thread] qemu_main_loop returned, qemu_cleanup begin")
            qemuCleanup?()
            diagNote("[thread] qemu_cleanup done")
        }
        diagNote("[thread] QEMU thread exiting (rc=\(rc))")
        DispatchQueue.main.async { [weak self] in
            self?.threadDidExit(code: rc)
        }
    }

    private func threadDidExit(code: Int32) {
        diagNote("[engine] threadDidExit rc=\(code)")
        stopTimers()
        qmp?.close()
        qmp = nil
        running = false
        releaseFolderAccess()
        if code == 0 {
            log("QEMU 已正常退出")
            if phase != .stopped { phase = .stopped }
        } else {
            log("QEMU 初始化失败 / 异常退出（qemu_init 返回 \(code)）")
            phase = .failed("qemu_init 返回 \(code)")
        }
    }

    // MARK: - 停止
    func stop() {
        guard running else { return }
        phase = .stopping
        workQueue.async { [weak self] in
            guard let self = self else { return }
            if let c = self.qmp {
                _ = try? c.call("quit")
            } else {
                // QMP 还没连上：直接取消线程（退出 QEMU 主循环的另一种方式）
                if let t = self.thread { pthread_cancel(t) }
            }
        }
        // 兜底：10 秒后还没退出则标记停止（QEMU 清理可能很慢）
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.running, self.phase == .stopping else { return }
            self.stopTimers()
            self.qmp?.close(); self.qmp = nil
            self.running = false
            self.phase = .stopped
            self.releaseFolderAccess()
        }
    }

    // MARK: - 定时器
    private func startTimers() {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let ft = DispatchSource.makeTimerSource(queue: self.workQueue)
            ft.schedule(deadline: .now() + 0.8, repeating: 1.0, leeway: .milliseconds(80))
            ft.setEventHandler { [weak self] in self?.grabFrame() }
            ft.resume()
            self.frameTimer = ft

            let st = DispatchSource.makeTimerSource(queue: self.workQueue)
            st.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(100))
            st.setEventHandler { [weak self] in self?.tickStatus() }
            st.resume()
            self.statusTimer = st
        }
    }

    private func stopTimers() {
        frameTimer?.cancel(); frameTimer = nil
        statusTimer?.cancel(); statusTimer = nil
    }

    private func grabFrame() {
        guard running, let c = qmp else { return }
        do {
            _ = try c.hmp("pmemsave 0x\(String(Self.fbPhys, radix: 16)) \(Self.fbBytes) \"\(framePath)\"")
            guard let data = FileManager.default.contents(atPath: framePath), data.count == Self.fbBytes else { return }
            if let last = lastFrameData, last == data { return }   // 画面没变
            // 全黑帧：Guest 还没往显存里画过东西（内核/init 阶段）。不算首帧，
            // 否则运行页会被一张纯黑图占住，“等待画面”的提示永远看不到。
            if !firstPaintSeen && !data.contains(where: { $0 != 0 }) {
                lastFrameData = data
                return
            }
            if !firstPaintSeen {
                firstPaintSeen = true
                let secs = Int(Date().timeIntervalSince(startDate ?? Date()))
                let note = "[paint] 首次出现非黑画面 t=\(secs)s"
                diagNote(note); log(note)
                // 首帧出现后切回 0.32s 轮询，运行更跟手
                frameTimer?.schedule(deadline: .now() + 0.32, repeating: 0.32, leeway: .milliseconds(40))
            }
            lastFrameData = data
            guard let img = Self.makeImage(from: data) else { return }
            fpsWindowCount += 1
            DispatchQueue.main.async {
                self.frame = img
                self.frameCount += 1
            }
        } catch {
            log("抓帧失败：\(error.localizedDescription)")
        }
    }

    private func tickStatus() {
        guard running else { return }
        let elapsed = Int(Date().timeIntervalSince(startDate ?? Date()))
        let up = String(format: "%02d:%02d", elapsed / 60, elapsed % 60)
        let dt = Date().timeIntervalSince(fpsWindowStart)
        let f = dt > 0 ? Double(fpsWindowCount) / dt : 0
        fpsWindowCount = 0; fpsWindowStart = Date()
        var tail: [String] = []
        if Date().timeIntervalSince(lastSerialReadAt) > 1.5 {
            lastSerialReadAt = Date()
            tail = readSerialTail()
        }
        DispatchQueue.main.async {
            self.uptime = up
            self.fps = f
            if !tail.isEmpty { self.serialTail = tail }
        }
        readDiagNewLines()
        let hb = String(format: "[hb] t=%ds mem=%.0fMB fps=%.1f", elapsed, Self.memoryFootprintMB(), f)
        hb.withCString { qd_diag_note($0) }
    }

    private func diagNote(_ s: String) {
        s.withCString { qd_diag_note($0) }
    }

    /// tmpDir 里各文件/套接字的名字与类型（确认 QEMU 是否真的建出了 qmp.sock）
    private func describeTmpDir() -> String {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: tmpDir)) ?? []
        var out: [String] = []
        for n in names.sorted() where !n.hasPrefix("frame") {
            var st = stat()
            if stat(tmpDir + "/" + n, &st) == 0 {
                let fmt = UInt32(st.st_mode) & UInt32(S_IFMT)
                let kind: String
                if fmt == UInt32(S_IFSOCK) { kind = "sock" }
                else if fmt == UInt32(S_IFREG) { kind = "file(\(st.st_size)B)" }
                else { kind = "other" }
                out.append("\(n)=\(kind)")
            }
        }
        return out.isEmpty ? "(empty)" : out.joined(separator: ", ")
    }

    /// 串口日志（内核 earlycon / init 输出）末尾一小段，单行化
    private func serialTailShort(_ maxBytes: Int = 900) -> String {
        guard let fh = FileHandle(forReadingAtPath: serialLogPath) else { return "(no serial.log)" }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: start)
        guard let d = try? fh.readToEnd() else { return "" }
        let t = String(decoding: d, as: UTF8.self)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: " | ")
        return t.isEmpty ? "(empty)" : t
    }

    /// 把 qd-diag.log 里新写入的内容（QEMU 的 stderr、exit/信号报告）搬进运行日志面板
    private func readDiagNewLines() {
        guard let fh = FileHandle(forReadingAtPath: Self.diagLogPath) else { return }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        if size < diagOffset { diagOffset = 0 }
        if size == diagOffset { return }
        try? fh.seek(toOffset: diagOffset)
        guard let data = try? fh.readToEnd(), !data.isEmpty else { return }
        diagOffset += UInt64(data.count)
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        for line in lines.suffix(30) { log("QEMU: \(line)") }
    }

    private func readSerialTail() -> [String] {
        guard let fh = FileHandle(forReadingAtPath: serialLogPath) else { return [] }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        let want: UInt64 = 3000
        let start = size > want ? size - want : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return [] }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        let lines = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty && !$0.contains("\0") }
        return Array(lines.suffix(6))
    }

    private static func makeImage(from data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: fbWidth, height: fbHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: fbStride, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func releaseFolderAccess() {
        if folderAccessGiven, let u = folderURL {
            u.stopAccessingSecurityScopedResource()
        }
        folderAccessGiven = false
    }

    private func freeCStrings() {
        for p in cArgv { free(p) }; cArgv = []
        for p in cEnvp { free(p) }; cEnvp = []
    }
}