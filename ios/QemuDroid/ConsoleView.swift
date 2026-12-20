import SwiftUI

struct ConsoleView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前配置")
                        .font(.headline)
                    Text(state.launchSummary)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )

                HStack {
                    Text("运行日志")
                        .font(.headline)
                    Spacer()
                    Button("清空") { state.logs.removeAll() }
                        .font(.footnote)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(state.logs) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text(line.time)
                                    .foregroundStyle(.tertiary)
                                Text(line.text)
                                    .foregroundStyle(.primary)
                            }
                            .font(.system(.caption, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.35))
                )
            }
            .padding()
            .navigationTitle("控制台")
        }
    }
}