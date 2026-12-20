import Foundation

enum EngineError: LocalizedError {
    case notEmbedded
    case imagesMissing

    var errorDescription: String? {
        switch self {
        case .notEmbedded:
            return "当前构建（M1）未内嵌 QEMU 内核，无法真正启动虚拟机。详见「引擎」页的里程碑计划。"
        case .imagesMissing:
            return "还没有选择镜像目录，或镜像预检尚未通过。"
        }
    }
}

struct EngineConfig {
    let ramMB: Int
    let cores: Int
    let width: Int
    let height: Int
    let lowRAM: Bool
}

/// 虚拟机引擎抽象：M2 会把 UTM/QEMU 内核接到这层后面
protocol VMMEngine {
    var name: String { get }
    func start(config: EngineConfig, imagesFolder: URL) async throws
    func stop() async
}

/// M1 占位引擎：如实抛出「未内嵌」，不做假启动
struct PlaceholderEngine: VMMEngine {
    let name = "QEMU（M2 待接入）"

    func start(config: EngineConfig, imagesFolder: URL) async throws {
        throw EngineError.notEmbedded
    }

    func stop() async {}
}