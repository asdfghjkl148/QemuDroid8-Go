import SwiftUI

struct EngineView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section(title: "当前引擎状态", lines: [
                        "引擎：QEMU（UTM 的 iOS-TCI 构建，qemu-aarch64-softmmu.framework）",
                        "执行方式：TCG 解释执行（无需 JIT，侧载可用）",
                        "画面：Guest 侧 simple-framebuffer（物理地址 0x50000000，1280×720 BGRA）→ QMP pmemsave 抓帧 → SwiftUI 显示",
                        "控制：QMP（unix socket）—— human-monitor-command / quit",
                        "目标设备：iPhone 8 / 8 Plus / X（A11）· iOS 16 · 侧载",
                    ])

                    section(title: "里程碑", lines: [
                        "M1（完成）：Android 8.1 Go 镜像管线（裁剪 / 缩容 / 校验）+ iOS 控制台壳工程，GitHub Actions 出未签名 IPA。",
                        "M2（当前）：接入 QEMU/UTM 内核（TCG 解释执行），手机端跑通 kernel-ranchu → Android 桌面，QMP 抓帧显示。",
                        "M3：触控 / 键盘输入映射（QMP input-send-event 或 Guest 侧输入注入）。",
                        "M4：网络（virtio-net）与 APK 安装，低码率网页流媒体测试。",
                    ])

                    section(title: "现实边界", lines: [
                        "A11 无硬件虚拟化，iOS 16 无 JIT：全程 TCG 解释执行，速度非常有限。",
                        "Android 8.1 系统自带 CA 证书库较旧（135 个，无 Let's Encrypt ISRG），大量 HTTPS 站点会握手失败，需要更新证书库或用自带证书的 App。",
                        "goldfish 模拟器镜像依赖 ranchu 虚拟硬件，M2 的主要工作就是把它适配到可用的 QEMU 内核上。",
                    ])

                    section(title: "参考", lines: [
                        "UTM（开源，QEMU 前端，iOS 15+）：https://github.com/utmapp/UTM",
                        "UTM SE（App Store 免费，无 JIT 解释执行版，可用来对照体验）：https://apps.apple.com/app/id1564628856",
                    ])
                }
                .padding()
            }
            .navigationTitle("引擎")
        }
    }

    private func section(title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }
}