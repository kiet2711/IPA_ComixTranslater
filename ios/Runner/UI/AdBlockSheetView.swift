import SwiftUI

struct AdBlockSheetView: View {
    @Bindable var settings: AppSettingsStore
    let currentDomain: String
    let blockedCount: Int
    var embedded: Bool = false
    let onConfigChanged: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if embedded {
            contentList
                .navigationTitle("Chặn quảng cáo")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            NavigationStack {
                contentList
                    .navigationTitle("Chặn quảng cáo")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") { dismiss() }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var contentList: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: settings.adBlockEnabled ? "shield.lefthalf.filled" : "shield.slash")
                        .font(.system(size: 24))
                        .foregroundStyle(settings.adBlockEnabled ? .green : .secondary)
                        .frame(width: 44, height: 44)
                        .background((settings.adBlockEnabled ? Color.green.opacity(0.18) : Color.white.opacity(0.08)), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Chặn quảng cáo WebKit")
                            .font(.headline)
                        Text(statusSubtitle)
                            .font(.caption)
                            .foregroundStyle(settings.adBlockEnabled ? .green : .secondary)
                    }

                    Spacer()

                    Toggle("", isOn: $settings.adBlockEnabled)
                        .labelsHidden()
                        .onChange(of: settings.adBlockEnabled) { _, _ in
                            onConfigChanged()
                        }
                }
                .padding(.vertical, 4)

                Label(
                    "Biên dịch trực tiếp bằng WKContentRuleListStore của Apple + CSS/Popunder Shield trong WKWebView.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Bộ lọc đang hoạt động") {
                ForEach(settings.adBlockLists) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(item.ruleCount)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                            }
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { settings.adBlockEnabled && item.enabled },
                                set: { val in
                                    settings.setAdBlockListEnabled(item.id, val)
                                    onConfigChanged()
                                }
                            )
                        )
                        .labelsHidden()
                        .disabled(!settings.adBlockEnabled)
                    }
                }
            }
        }
    }

    private var statusSubtitle: String {
        guard settings.adBlockEnabled else {
            return "Đang tắt trên trình duyệt"
        }
        if blockedCount > 0 {
            return "Đang bảo vệ \(currentDomain) • Đã chặn \(blockedCount) pop-up/QC"
        }
        return "Đang bật trên toàn bộ trình duyệt"
    }
}

#Preview("Chặn quảng cáo") {
    AdBlockSheetView(
        settings: .shared,
        currentDomain: "mangadex.org",
        blockedCount: 14,
        onConfigChanged: {}
    )
    .preferredColorScheme(.dark)
}
