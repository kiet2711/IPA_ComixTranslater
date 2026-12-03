import SwiftUI

struct AdBlockSheetView: View {
    @Bindable var settings: AppSettingsStore
    let currentDomain: String
    let blockedCount: Int
    var embedded: Bool = false
    let onConfigChanged: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isUpdatingLists = false
    @State private var updateStatusMessage: String?

    private var hasValidCurrentDomain: Bool {
        let lower = currentDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !lower.isEmpty
            && lower.contains(".")
            && lower != "trình duyệt"
            && lower != "trang web"
    }

    private var isCurrentDomainWhitelisted: Bool {
        hasValidCurrentDomain && settings.isDomainWhitelisted(currentDomain)
    }

    private var engineStatusSubtitle: String {
        let mgr = AdBlockEngineManager.shared
        let rulesCount = mgr.totalRawRuleLines
        let listCount = mgr.activeListCount
        let formattedRules = rulesCount > 0 ? "\(rulesCount) luật" : "ABPVN + AdGuard + uBlock"
        let dateText: String
        if let updated = settings.adBlockLastUpdatedAt {
            let f = RelativeDateTimeFormatter()
            f.locale = Locale(identifier: "vi_VN")
            dateText = "Cập nhật \(f.localizedString(for: updated, relativeTo: Date()))"
        } else {
            dateText = "Dữ liệu tích hợp sẵn"
        }
        if listCount > 0 {
            return "\(listCount) gói • \(formattedRules) • \(dateText)"
        }
        return "\(formattedRules) • \(dateText)"
    }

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
                        Text("Brave adblock-rust + ABPVN/AdGuard")
                            .font(.headline)
                        Text(statusSubtitle)
                            .font(.caption)
                            .foregroundStyle(settings.adBlockEnabled && !isCurrentDomainWhitelisted ? .green : .secondary)
                        Text(engineStatusSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle("", isOn: $settings.adBlockEnabled)
                        .labelsHidden()
                        .onChange(of: settings.adBlockEnabled) { _, _ in
                            onConfigChanged()
                        }
                }
                .padding(.vertical, 4)

                if hasValidCurrentDomain && settings.adBlockEnabled {
                    Toggle(isOn: Binding(
                        get: { isCurrentDomainWhitelisted },
                        set: { _ in
                            settings.toggleDomainWhitelist(currentDomain)
                            onConfigChanged()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tạm tắt trên \(currentDomain)")
                                .font(.subheadline.weight(.medium))
                            Text("Cho phép toàn bộ quảng cáo và script trên trang này nếu trang bị lỗi hiển thị")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button {
                    Task {
                        isUpdatingLists = true
                        updateStatusMessage = nil
                        let result = await AdBlockEngineManager.shared.updateFilterListsOnline()
                        isUpdatingLists = false
                        if result.updatedCount > 0 {
                            updateStatusMessage = "Đã cập nhật \(result.updatedCount) bộ lọc (\(result.totalRules) luật)."
                            onConfigChanged()
                        } else if let err = result.errorMessage {
                            updateStatusMessage = "Không cập nhật được: \(err)"
                        } else {
                            updateStatusMessage = "Bộ lọc đang ở bản mới nhất."
                        }
                    }
                } label: {
                    HStack {
                        Label("Cập nhật bộ lọc ngay", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isUpdatingLists {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isUpdatingLists)

                if let updateStatusMessage {
                    Text(updateStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Label(
                    "Kết hợp WKContentRuleList (WebKit), Brave adblock-rust (scriptlet + ẩn theo domain) và khiên chống pop-up/Shopee/App Store.",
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
        if isCurrentDomainWhitelisted {
            return "Đang tạm tắt riêng cho \(currentDomain)"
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
