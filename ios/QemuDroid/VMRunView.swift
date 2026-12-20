import SwiftUI
import UIKit

/// 虚拟机运行画面：全屏显示 QEMU 引擎通过 QMP 抓回的 simple-framebuffer 画面。
struct VMRunView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var engine = QemuEngine.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showLog = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                screen
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                console
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            // TCI 首次冷启动要等好几分钟：运行页停留期间不让系统自动锁屏（锁屏会把 App 挂起，QEMU 跟着冻住）
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if engine.phase == .running || engine.phase == .booting || engine.phase == .loading {
                engine.stop()
            }
        }
        .sheet(isPresented: $showLog) {
            logSheet
        }
    }

    // MARK: - 画面

    private var screen: some View {
        GeometryReader { geo in
            ZStack {
                if let img = engine.frame {
                    Image(decorative: img, scale: 1.0, orientation: .up)
                        .resizable()
                        .interpolation(.low)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    VStack(spacing: 14) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                        Text(engine.phase.label)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                        Text("Android 8.1 Go 首次冷启动：电脑模拟器实测约 2 分钟出画面、\n2 分半进桌面；手机 TCI 解释执行会慢数倍（8~15 分钟）。\n这期间全黑是正常的，请保持亮屏、停在本页耐心等待。")
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 32)
                    }
                }
            }
        }
    }

    // MARK: - 底部控制台

    private var console: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(engine.phase.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(engine.uptime) · \(String(format: "%.1f", engine.fps)) fps")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                Button("日志") { showLog = true }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button(role: .destructive) {
                    engine.stop()
                } label: {
                    Text("停止")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(engine.phase != .running && engine.phase != .booting && engine.phase != .loading)
            }

            if !engine.serialTail.isEmpty {
                Text(engine.serialTail.joined(separator: "\n"))
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.9))
    }

    private var statusColor: Color {
        switch engine.phase {
        case .running: return .green
        case .failed: return .red
        case .stopped, .idle: return .gray
        default: return .orange
        }
    }

    // MARK: - 日志面板

    private var logSheet: some View {
        NavigationStack {
            List {
                Section("引擎日志") {
                    ForEach(Array(engine.messages.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Section("串口日志（尾部）") {
                    if engine.serialTail.isEmpty {
                        Text("暂无").foregroundStyle(.secondary)
                    } else {
                        Text(engine.serialTail.joined(separator: "\n"))
                            .font(.system(size: 10, design: .monospaced))
                    }
                }
            }
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showLog = false }
                }
            }
        }
    }
}