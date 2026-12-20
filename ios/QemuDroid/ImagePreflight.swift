import Foundation
import CryptoKit

struct PreflightItem: Identifiable {
    enum Status {
        case ok, warn, fail
    }
    let id = UUID()
    let name: String
    let status: Status
    let detail: String
}

/// 镜像目录体检：只读检查，不修改任何镜像
enum ImagePreflight {

    static let requiredFiles = [
        "kernel-ranchu", "ramdisk.img", "system.img",
        "vendor.img", "userdata.img", "encryptionkey.img",
    ]

    static func check(folder: URL) -> [PreflightItem] {
        var items: [PreflightItem] = []
        let fm = FileManager.default

        for name in requiredFiles {
            let url = folder.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else {
                items.append(PreflightItem(name: name, status: .fail, detail: "文件缺失"))
                continue
            }
            let size = fileSize(url)
            if size <= 0 {
                items.append(PreflightItem(name: name, status: .fail, detail: "空文件"))
                continue
            }
            var detail = formatBytes(size)
            if name.hasSuffix(".img") {
                let magic = hasExt4OrGPT(url)
                if !magic {
                    items.append(PreflightItem(name: name, status: .warn, detail: detail + " · 未识别到 ext4/GPT 魔数"))
                    continue
                }
                detail += " · ext4/GPT ✓"
            } else if name == "kernel-ranchu" {
                detail += " · ARM64 内核镜像"
            }
            items.append(PreflightItem(name: name, status: .ok, detail: detail))
        }

        // source.properties：确认 API 级别与 ABI
        let spURL = folder.appendingPathComponent("source.properties")
        if let text = try? String(contentsOf: spURL, encoding: .utf8) {
            let api = value(of: "AndroidVersion.ApiLevel", in: text)
            let abi = value(of: "SystemImage.Abi", in: text)
            var ok = true
            var notes: [String] = []
            if let api {
                notes.append("API \(api)")
                if api != "27" { ok = false }
            }
            if let abi {
                notes.append(abi)
                if abi != "arm64-v8a" { ok = false }
            }
            let detail = notes.isEmpty ? "未包含关键字段" : notes.joined(separator: " · ")
            items.append(PreflightItem(name: "source.properties",
                                       status: api == nil && abi == nil ? .warn : (ok ? .ok : .warn),
                                       detail: detail))
        } else {
            items.append(PreflightItem(name: "source.properties", status: .warn, detail: "未找到（可选）"))
        }

        // 镜像内 build.prop 是否带 Go 低内存属性
        let bpURL = folder.appendingPathComponent("build.prop")
        if let text = try? String(contentsOf: bpURL, encoding: .utf8) {
            if text.contains("ro.config.low_ram=true") {
                items.append(PreflightItem(name: "build.prop", status: .ok, detail: "已启用 ro.config.low_ram=true（Go 低内存属性）"))
            } else {
                items.append(PreflightItem(name: "build.prop", status: .warn, detail: "未发现 Go 低内存属性，可能是未裁剪镜像"))
            }
        } else {
            items.append(PreflightItem(name: "build.prop", status: .warn, detail: "未找到（可选，位于镜像包外层）"))
        }

        // system.img 摘要
        let sysURL = folder.appendingPathComponent("system.img")
        if fm.fileExists(atPath: sysURL.path), let sum = sha1Prefix(sysURL, bytes: 8) {
            items.append(PreflightItem(name: "system.img 校验", status: .ok, detail: "SHA1 前缀 \(sum)…"))
        }
        return items
    }

    // MARK: - 工具函数

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    static func formatBytes(_ n: Int) -> String {
        if n >= 1_048_576 { return String(format: "%.1f MB", Double(n) / 1_048_576) }
        if n >= 1024 { return String(format: "%.0f KB", Double(n) / 1024) }
        return "\(n) B"
    }

    /// 在 ext4 裸镜像（偏移 1080）或 GPT 磁盘（偏移 1MiB+1080）里找 ext4 魔数 0xEF53
    static func hasExt4OrGPT(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let magic = Data([0x53, 0xEF])
        for off in [UInt64(1080), UInt64(1_048_576 + 1080)] {
            do {
                try fh.seek(toOffset: off)
                let d = try fh.read(upToCount: 2)
                if d == magic { return true }
            } catch { continue }
        }
        // 也接受 GPT 签名
        do {
            try fh.seek(toOffset: 512)
            if let d = try fh.read(upToCount: 8), d == Data("EFI PART".utf8) { return true }
        } catch { return false }
        return false
    }

    /// 摘要只采样文件开头 1 MiB（“前缀”），避免把 600+ MB 的 system.img 整个读一遍卡住界面
    static let sha1SampleBytes = 1024 * 1024

    static func sha1Prefix(_ url: URL, bytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        var hasher = Insecure.SHA1()
        var remaining = sha1SampleBytes
        while remaining > 0 {
            do {
                guard let d = try fh.read(upToCount: min(256 * 1024, remaining)), !d.isEmpty else { break }
                hasher.update(data: d)
                remaining -= d.count
            } catch { return nil }
        }
        let digest = hasher.finalize()
        return digest.prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func value(of key: String, in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 && parts[0] == key { return parts[1] }
        }
        return nil
    }
}