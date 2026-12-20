import SwiftUI
import UniformTypeIdentifiers

struct ResolutionPreset: Identifiable {
    let id = UUID()
    let w: Int
    let h: Int
    var label: String { "\(w) × \(h)" }
}

struct VMHomeView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var engine = QemuEngine.shared
    @State private var showPicker = false
    @State private var showRun = false
    @State private var alertMessage: String?

    private let presets = [
        ResolutionPreset(w: 960, h: 540),
        ResolutionPreset(w: 1280, h: 720),
        ResolutionPreset(w: 1600, h: 900),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    imageSection
                    preflightSection
                    configSection
                    startSection
                }
                .padding()
            }
            .navigationTitle("QemuDroid")
            .background(Color.black.opacity(0.02))
            .onAppear {
                if state.imagesFolder != nil && !state.preflightRan && !state.preflightRunning {
                    state.runPreflight()
                }
            }
            .sheet(isPresented: $showPicker) {
                FolderPicker(
                    onPick: { url in
                        showPicker = false
                        state.setImagesFolder(url)
                        state.runPreflight()
                    },
                    onCancel: {
                        showPicker = false
                        state.appendLog("已取消选择文件夹")
                    }
                )
                .ignoresSafeArea()
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .fullScreenCover(isPresented: $showRun) {
                VMRunView().environmentObject(state)
            }
        }
    }

    // MARK: - 镜像目录

    private var imageSection: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Label("镜像仓库", systemImage: "folder.fill")
                    .font(.headline)
                if let folder = state.imagesFolder {
                    Text(folder.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                    Text("Android 8.1 Go · API 27 · arm64")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("还没有选择镜像目录。先把 QemuDroid8-Go 镜像包解压到「文件」App，再点下面按钮选择该文件夹。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button {
                    showPicker = true
                } label: {
                    Label(state.imagesFolder == nil ? "选择镜像文件夹" : "更换镜像文件夹",
                          systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    if !state.discoverInDocuments() {
                        alertMessage = "没在 App 的「文稿」目录里找到镜像。\n把 QemuDroid8-Go-arm64 整个文件夹拷到「文件」App →「我的 iPhone」→「QemuDroid」里，再点这个按钮。"
                    }
                } label: {
                    Label("在 App 文稿目录里自动查找", systemImage: "internaldrive")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("也可以不用选择器：在「文件」App 里长按 QemuDroid8-Go-arm64 → 拷贝 → 粘贴到 我的 iPhone → QemuDroid，然后点上面的自动查找。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 预检

    private var preflightSection: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("镜像预检", systemImage: "checklist")
                        .font(.headline)
                    Spacer()
                    if state.preflightRunning {
                        HStack(spacing: 6) {
                            ProgressView()
                            Text("预检中…").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("重新预检") { state.runPreflight() }
                            .font(.footnote)
                            .disabled(state.imagesFolder == nil)
                    }
                }
                if state.preflightRunning && state.preflight.isEmpty {
                    Text("正在检查镜像文件，请稍候…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if state.preflight.isEmpty {
                    Text("选择镜像目录后会自动检查：内核、ramdisk、system、vendor、userdata、API 级别与 Go 低内存属性。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.preflight) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: iconName(item.status))
                                .foregroundStyle(iconColor(item.status))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.subheadline.weight(.medium))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    private func iconName(_ s: PreflightItem.Status) -> String {
        switch s {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }

    private func iconColor(_ s: PreflightItem.Status) -> Color {
        switch s {
        case .ok: return .green
        case .warn: return .orange
        case .fail: return .red
        }
    }

    // MARK: - 参数

    private var configSection: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                Label("虚拟机参数", systemImage: "slider.horizontal.3")
                    .font(.headline)

                Stepper(value: $state.ramMB, in: 512...1536, step: 128) {
                    HStack {
                        Text("内存")
                        Spacer()
                        Text("\(state.ramMB) MB").foregroundStyle(.secondary)
                    }
                }
                Stepper(value: $state.cores, in: 1...4) {
                    HStack {
                        Text("CPU 核心")
                        Spacer()
                        Text("\(state.cores)").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("分辨率")
                    Spacer()
                    Picker("分辨率", selection: Binding(
                        get: { "\(state.width)x\(state.height)" },
                        set: { key in
                            let parts = key.split(separator: "x").compactMap { Int($0) }
                            if parts.count == 2 {
                                state.width = parts[0]
                                state.height = parts[1]
                            }
                        }
                    )) {
                        ForEach(presets) { p in
                            Text(p.label).tag("\(p.w)x\(p.h)")
                        }
                    }
                    .pickerStyle(.menu)
                }
                Toggle(isOn: $state.lowRAM) {
                    Text("低内存模式（ro.config.low_ram）")
                        .font(.subheadline)
                }
                Text("A11 没有硬件虚拟化，iOS 16 上只能 TCG 解释执行；内存建议 1024 MB 起步。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 启动

    private var startSection: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    startTapped()
                } label: {
                    Label("启动虚拟机", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Text("引擎：QEMU（UTM 的 iOS-TCI 构建，TCG 解释执行，无需 JIT / 开发者账号）· 固定 1280×720 显存直读。首次冷启动约 3~6 分钟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func startTapped() {
        guard let folder = state.imagesFolder else {
            alertMessage = EngineError.imagesMissing.errorDescription
            return
        }
        if state.preflightRunning {
            alertMessage = "镜像预检还在进行中，请等预检通过后再点启动。"
            return
        }
        if !state.preflightRan {
            state.runPreflight()
            alertMessage = "先做一次镜像预检，通过后请再点「启动虚拟机」。"
            return
        }
        if state.preflight.contains(where: { $0.status == .fail }) {
            alertMessage = "镜像预检未通过（有缺失或损坏文件），请先解决红色项。"
            return
        }
        let config = EngineConfig(ramMB: state.ramMB, cores: state.cores, width: 1280, height: 720, lowRAM: state.lowRAM)
        do {
            try engine.start(config: config, imagesFolder: folder)
            state.appendLog("已启动虚拟机：\(state.ramMB) MB / \(state.cores) 核")
            showRun = true
        } catch {
            state.appendLog("启动失败：\(error.localizedDescription)")
            alertMessage = error.localizedDescription
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
    }
}