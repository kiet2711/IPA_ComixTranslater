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

    private var displayDomain: String {
        let lower = currentDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("www.") {
            return String(lower.dropFirst(4))
        }
        return lower
    }

    private var adsOn: Bool {
        hasValidCurrentDomain ? settings.isAdBlockEnabled(for: currentDomain) : settings.adBlockEnabled
    }

    private var popupOn: Bool {
        hasValidCurrentDomain ? settings.isPopupBlockEnabled(for: currentDomain) : settings.mangaPopupEnabled
    }

    private var adBlockBinding: Binding<Bool> {
        Binding(
            get: { adsOn },
            set: { val in
                if hasValidCurrentDomain {
                    settings.setAdBlockEnabled(val, for: currentDomain)
                } else {
                    settings.adBlockEnabled = val
                }
                onConfigChanged()
            }
        )
    }

    private var popupBlockBinding: Binding<Bool> {
        Binding(
            get: { popupOn },
            set: { val in
                if hasValidCurrentDomain {
                    settings.setPopupBlockEnabled(val, for: currentDomain)
                } else {
                    settings.mangaPopupEnabled = val
                }
                onConfigChanged()
            }
        )
    }

    private var shieldAccentColor: Color {
        if adsOn { return .green }
        if popupOn { return settings.appTheme.accentColor }
        return .secondary
    }

    private var heroTitle: String {
        switch (adsOn, popupOn) {
        case (true, true): return "Chặn quảng cáo đang bật"
        case (false, true): return "Chỉ bật chặn cửa sổ bật lên"
        case (true, false): return "Chỉ bật chặn quảng cáo"
        case (false, false): return "Lá chắn đang tắt"
        }
    }

    private var heroSubtitle: String {
        let countSuffix = (blockedCount > 0 && (adsOn || popupOn)) ? " • Đã chặn \(blockedCount)" : ""
        switch (adsOn, popupOn) {
        case (true, true):
            return (hasValidCurrentDomain ? "Đang chặn quảng cáo và pop-up trên trang này" : "Đang bật chặn quảng cáo & pop-up mặc định") + countSuffix
        case (false, true):
            return (hasValidCurrentDomain ? "Tắt chặn quảng cáo để tránh web báo lỗi, vẫn chặn chuyển tab" : "Mặc định chỉ chặn cửa sổ bật lên & chuyển trang ngoài ý muốn") + countSuffix
        case (true, false):
            return (hasValidCurrentDomain ? "Đang chặn banner quảng cáo, cho phép mở cửa sổ mới" : "Đang chặn quảng cáo, tắt chặn cửa sổ bật lên") + countSuffix
        case (false, false):
            return hasValidCurrentDomain ? "Đã tạm dừng mọi bảo vệ cho trang này" : "Đang tắt bảo vệ trên toàn bộ trình duyệt"
        }
    }

    private var updateDateLabel: String {
        if let updated = settings.adBlockLastUpdatedAt {
            let f = RelativeDateTimeFormatter()
            f.locale = Locale(identifier: "vi_VN")
            return f.localizedString(for: updated, relativeTo: Date())
        }
        return "Tích hợp sẵn"
    }

    var body: some View {
        if embedded {
            contentBody
                .navigationTitle("Chặn quảng cáo")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            NavigationStack {
                contentBody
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

    private var contentBody: some View {
        let theme = settings.appTheme
        return ZStack {
            theme.backgroundGradient.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 12) {
                    // Hero Header
                    VStack(spacing: 6) {
                        Image(systemName: (adsOn || popupOn) ? "shield.lefthalf.filled" : "shield.slash")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(shieldAccentColor)
                            .frame(width: 48, height: 48)
                            .background(
                                (adsOn || popupOn) ? shieldAccentColor.opacity(0.16) : theme.recessedFill,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )

                        Text(heroTitle)
                            .font(.headline.bold())
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)

                        Text(heroSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)

                    // Main 2-toggle Card
                    VStack(spacing: 0) {
                        if hasValidCurrentDomain {
                            HStack {
                                Text("Trang web")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(displayDomain)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)

                            Divider()
                                .padding(.leading, 16)
                        }

                        // Toggle 1: Chặn quảng cáo
                        HStack(spacing: 12) {
                            Image(systemName: "nosign")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(hasValidCurrentDomain ? "Chặn quảng cáo trên trang này" : "Chặn quảng cáo")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if !hasValidCurrentDomain {
                                    Text("Chặn banner, theo dõi & quảng cáo ẩn")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer(minLength: 8)

                            Toggle("", isOn: adBlockBinding)
                                .labelsHidden()
                                .tint(.green)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        Divider()
                            .padding(.leading, 52)

                        // Toggle 2: Chặn cửa sổ bật lên
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.on.rectangle.slash")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(hasValidCurrentDomain ? "Chặn cửa sổ bật lên từ trang này" : "Chặn cửa sổ bật lên")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if !hasValidCurrentDomain {
                                    Text("Chặn pop-up, tự nhảy tab & mở app ngoài")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer(minLength: 8)

                            Toggle("", isOn: popupBlockBinding)
                                .labelsHidden()
                                .tint(.green)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(theme.cardBorder, lineWidth: 1)
                    }
                    .shadow(color: theme.cardShadowColor, radius: 12, y: 4)

                    Text("Nếu web chặn adblocker, hãy tắt Chặn quảng cáo và chỉ bật Chặn cửa sổ bật lên để tránh nhấn nhầm nhảy trang.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)

                    // Compact Update Card
                    VStack(alignment: .leading, spacing: 8) {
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
                            HStack(spacing: 10) {
                                Label("Cập nhật bộ lọc", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(theme.accentColor)
                                Spacer()
                                if isUpdatingLists {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text(updateDateLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdatingLists)

                        if let updateStatusMessage {
                            Text(updateStatusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(theme.cardBorder, lineWidth: 1)
                    }
                    .shadow(color: theme.cardShadowColor, radius: 10, y: 3)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }
}

#Preview("Chặn quảng cáo") {
    AdBlockSheetView(
        settings: .shared,
        currentDomain: "rawkuma.net",
        blockedCount: 14,
        onConfigChanged: {}
    )
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
}
