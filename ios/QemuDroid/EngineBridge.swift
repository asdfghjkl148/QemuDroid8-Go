import Foundation

enum EngineError: LocalizedError {
    case notEmbedded
    case imagesMissing
    case frameworkMissing(String)

    var errorDescription: String? {
        switch self {
        case .notEmbedded:
            return "当前构建未内嵌 QEMU 内核，无法启动虚拟机。"
        case .imagesMissing:
            return "还没有选择镜像目录，或镜像预检尚未通过。"
        case .frameworkMissing(let msg):
            return "QEMU 内核加载失败：\(msg)"
        }
    }
}

struct EngineConfig {
    let ramMB: Int
    let cores: Int
    let width: Int
    let height: Int
    let lowRAM: Bool

    init(ramMB: Int, cores: Int, width: Int = 1280, height: Int = 720, lowRAM: Bool = true) {
        self.ramMB = ramMB
        self.cores = cores
        self.width = width
        self.height = height
        self.lowRAM = lowRAM
    }
}