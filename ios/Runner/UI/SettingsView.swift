import SwiftUI
import WebKit

private let kTranslationStyles = [
    "Tự nhiên (Truyện tranh)",
    "Sát nghĩa",
    "Hài hước / Trẻ trung",
    "Cổ trang / Kiếm hiệp",
]

private struct OfflinePackItem: Identifiable {
    let code: String
    let title: String
    let badge: String
    var id: String { code }
}

private let kOfflineLanguagePacks: [OfflinePackItem] = [
    OfflinePackItem(code: "ja", title: "Tiếng Nhật → Tiếng Việt", badge: "JP"),
    OfflinePackItem(code: "ko", title: "Tiếng Hàn → Tiếng Việt", badge: "KR"),
    OfflinePackItem(code: "zh-Hans", title: "Tiếng Trung → Tiếng Việt", badge: "ZH"),
    OfflinePackItem(code: "en", title: "Tiếng Anh → Tiếng Việt", badge: "EN"),
]

struct SettingsView: View {
    @Bindable var settings: AppSettingsStore
    @Bindable var ocrManager: MangaOcrModelManager
    let onConfigSynced: () -> Void

    @State private var isThemeSectionExpanded: Bool = true
    @State private var isTranslationConfigExpanded: Bool = false
    @State private var obscureKey: Bool = true
    @State private var verifyingKey: Bool = false
    @State private var verifyResult: (ok: Bool, message: String)?
    @State private var offlinePackStatuses: [String: String] = [:]
    @State private var downloadingLangCode: String? = nil
    @State private var offlinePackFeedback: (ok: Bool, message: String)?
    @State private var showClearDataDialog: Bool = false
    @State private var isClearingWebData: Bool = false
    @State private var clearDataFeedback: String? = nil

    private var onlineModels: [TranslationModelOption] {
        TranslationModelOption.allCases.filter { $0.requiresApiKey && $0.isImplemented }
    }

    private var onlineModelBinding: Binding<TranslationModelOption> {
        Binding(
            get: {
                let m = settings.lastOnlineModel
                return (m.requiresApiKey && m.isImplemented) ? m : .gemini35FlashLite
            },
            set: { newModel in
                settings.lastOnlineModel = newModel
                if !settings.isOfflineTranslation {
                    settings.selectedModel = newModel
                }
                onConfigSynced()
            }
        )
    }

    private var offlineModeBinding: Binding<Bool> {
        Binding(
            get: { settings.isOfflineTranslation },
            set: { isOffline in
                withAnimation(.snappy(duration: 0.22)) {
                    settings.isOfflineTranslation = isOffline
                    verifyResult = nil
                    offlinePackFeedback = nil
                }
                onConfigSynced()
                if isOffline {
                    refreshOfflineLanguageStatuses()
                }
            }
        )
    }

    private var activeFontPreset: FontPresetOption {
        FontPresetOption(rawValue: settings.translatedFontName) ?? .system
    }

    private var fontSizeTierBinding: Binding<FontSizeTier> {
        Binding(
            get: { FontSizeTier.nearest(to: settings.translatedFontSize) },
            set: { newTier in
                settings.translatedFontSize = newTier.rawValue
                onConfigSynced()
            }
        )
    }

    var body: some View {
        let theme = settings.appTheme
        NavigationStack {
            ZStack {
                theme.backgroundGradient
                    .ignoresSafeArea()

                Form {
                    // 0. Giao diện & Màu sắc
                    Section {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) {
                                isThemeSectionExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(
                                    systemName: "paintpalette.fill",
                                    color: theme.accentColor
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Giao diện & Màu sắc")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)

                                    Text("\(theme.title) • \(theme.subtitle)")
                                        .font(.caption)
                                        .foregroundStyle(theme.accentColor)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(isThemeSectionExpanded ? 180 : 0))
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isThemeSectionExpanded {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text("NỀN GIAO DIỆN")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)

                                    Spacer()

                                    Button {
                                        withAnimation(.snappy(duration: 0.22)) {
                                            settings.appTheme = .fresh
                                        }
                                        onConfigSynced()
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "arrow.counterclockwise")
                                            Text("Mặc định")
                                        }
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                HStack(spacing: 10) {
                                    ForEach(AppThemeOption.allCases) { option in
                                        let isSelected = settings.appTheme == option
                                        Button {
                                            withAnimation(.snappy(duration: 0.22)) {
                                                settings.appTheme = option
                                            }
                                            onConfigSynced()
                                        } label: {
                                            VStack(alignment: .leading, spacing: 10) {
                                                HStack {
                                                    Circle()
                                                        .fill(option.swatchRingColor)
                                                        .frame(width: 28, height: 28)
                                                        .overlay {
                                                            Circle()
                                                                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                                                        }
                                                        .overlay {
                                                            Circle()
                                                                .fill(option.swatchDotColor)
                                                                .frame(width: 10, height: 10)
                                                        }

                                                    Spacer(minLength: 4)

                                                    if isSelected {
                                                        Image(systemName: "checkmark.circle.fill")
                                                            .font(.system(size: 16))
                                                            .foregroundStyle(option.accentColor)
                                                    }
                                                }

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(option.title)
                                                        .font(.subheadline.weight(.bold))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                        .minimumScaleFactor(0.85)

                                                    Text(option.subtitle)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .minimumScaleFactor(0.8)
                                                }
                                            }
                                            .padding(11)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                option.swatchCardFill(in: theme),
                                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            )
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                    .stroke(
                                                        isSelected ? option.accentColor : theme.cardBorder,
                                                        lineWidth: isSelected ? 1.8 : 1.0
                                                    )
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listRowBackground(theme.cardBackground)

                    // 1. Chuyển nhanh Online / Offline + Cấu hình sổ xuống ngay bên ngoài
                    Section {
                        Picker("Chế độ dịch", selection: offlineModeBinding) {
                            Text("Online").tag(false)
                            Text("Offline").tag(true)
                        }
                        .pickerStyle(.segmented)

                        Button {
                            withAnimation(.snappy(duration: 0.25)) {
                                isTranslationConfigExpanded.toggle()
                            }
                            if isTranslationConfigExpanded && settings.isOfflineTranslation {
                                refreshOfflineLanguageStatuses()
                            }
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(
                                    systemName: settings.isOfflineTranslation ? "iphone.gen3" : "key.fill",
                                    color: settings.isOfflineTranslation ? .green : theme.accentColor
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(settings.isOfflineTranslation ? "Tải gói ngôn ngữ Offline" : "Cấu hình Key & Model")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)

                                    Text(modelConfigSummary)
                                        .font(.caption)
                                        .foregroundStyle(modelConfigSummaryColor)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(isTranslationConfigExpanded ? 180 : 0))
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isTranslationConfigExpanded {
                            if !settings.isOfflineTranslation {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        Group {
                                            if obscureKey {
                                                SecureField("Nhập Gemini API Key (AIzaSy...)", text: $settings.geminiApiKey)
                                            } else {
                                                TextField("Nhập Gemini API Key (AIzaSy...)", text: $settings.geminiApiKey)
                                            }
                                        }
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.subheadline)

                                        Button {
                                            obscureKey.toggle()
                                        } label: {
                                            Image(systemName: obscureKey ? "eye" : "eye.slash")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            verifyGeminiKey()
                                        } label: {
                                            if verifyingKey {
                                                ProgressView().scaleEffect(0.8)
                                            } else {
                                                Text("Kiểm tra").font(.caption.bold())
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .tint(theme.accentColor)
                                        .disabled(verifyingKey)
                                    }

                                    if let verifyResult {
                                        Text(verifyResult.message)
                                            .font(.caption)
                                            .foregroundStyle(verifyResult.ok ? .green : .red)
                                    }
                                }

                                Picker("Model", selection: onlineModelBinding) {
                                    ForEach(onlineModels) { model in
                                        Text(model.title).tag(model)
                                    }
                                }
                                .pickerStyle(.menu)

                                Picker("Phong cách dịch", selection: $settings.translationStyle) {
                                    ForEach(kTranslationStyles, id: \.self) { style in
                                        Text(style).tag(style)
                                    }
                                }
                                .pickerStyle(.menu)
                                .onChange(of: settings.translationStyle) { _, _ in onConfigSynced() }
                            } else {
                                ForEach(kOfflineLanguagePacks) { pack in
                                    HStack(spacing: 10) {
                                        Text(pack.badge)
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                            .foregroundStyle(.green)

                                        Text(pack.title)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)

                                        Spacer()

                                        if downloadingLangCode == pack.code {
                                            ProgressView().scaleEffect(0.8)
                                        } else if offlinePackStatuses[pack.code] == "installed" {
                                            Label("Đã tải", systemImage: "checkmark.circle.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.green)
                                        } else if offlinePackStatuses[pack.code] == "unsupported" {
                                            Text("Chưa hỗ trợ")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Button("Tải về") {
                                                downloadOfflineLanguagePack(code: pack.code)
                                            }
                                            .buttonStyle(.borderedProminent)
                                            .controlSize(.small)
                                            .tint(.green)
                                            .disabled(downloadingLangCode != nil)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }

                                if let offlinePackFeedback {
                                    Text(offlinePackFeedback.message)
                                        .font(.caption)
                                        .foregroundStyle(offlinePackFeedback.ok ? .green : .red)
                                }
                            }
                        }
                    } header: {
                        Text("Dịch thuật")
                    } footer: {
                        Text(
                            settings.isOfflineTranslation
                                ? "Chạy Apple Translation trực tiếp trên iPhone, không cần mạng hay API Key."
                                : "Dịch qua \(settings.lastOnlineModel.title). Bấm mục trên để mở hoặc thu gọn cấu hình."
                        )
                    }
                    .listRowBackground(theme.cardBackground)

                    // 2. 2 chế độ hiển thị bản dịch (dùng chung 1 pipeline nhận diện chuẩn)
                    Section {
                        Picker("Hiển thị bản dịch", selection: $settings.qualityMode) {
                            ForEach(TranslationQualityMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: settings.qualityMode) { _, _ in onConfigSynced() }

                        HStack(spacing: 10) {
                            SettingsIconBadge(
                                systemName: settings.qualityMode.iconName,
                                color: settings.qualityMode == .advanced ? theme.accentColor : settings.qualityMode.accentColor
                            )
                            Text(settings.qualityMode.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text("Hiển thị bản dịch")
                    }
                    .listRowBackground(theme.cardBackground)

                    // 3. Chữ dịch trên truyện (Xem trước trực tiếp + Chọn kiểu & cỡ gọn)
                    Section("Chữ dịch trên truyện") {
                        comicDialoguePreviewCard
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(FontPresetOption.allCases) { preset in
                                    let isSelected = settings.translatedFontName == preset.rawValue
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            settings.translatedFontName = preset.rawValue
                                            onConfigSynced()
                                        }
                                    } label: {
                                        Text(preset.label)
                                            .font(preset.previewFont(size: 13))
                                            .foregroundStyle(isSelected ? .white : .primary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 7)
                                            .background(
                                                isSelected ? theme.accentColor : theme.recessedFill,
                                                in: Capsule()
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        HStack(spacing: 12) {
                            SettingsIconBadge(systemName: "textformat.size", color: theme.accentColor)
                            Text("Cỡ chữ")
                                .font(.subheadline)
                            Spacer()
                            Picker("Cỡ chữ", selection: fontSizeTierBinding) {
                                ForEach(FontSizeTier.allCases) { tier in
                                    Text(tier.label).tag(tier)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 185)
                        }
                    }
                    .listRowBackground(theme.cardBackground)

                    // 4. Trình duyệt
                    Section("Trình duyệt") {
                        NavigationLink {
                            AdBlockSheetView(
                                settings: settings,
                                currentDomain: "trình duyệt",
                                blockedCount: 0,
                                embedded: true,
                                onConfigChanged: onConfigSynced
                            )
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemName: "shield.lefthalf.filled", color: .green)
                                Text("Chặn quảng cáo & Pop-up")
                                Spacer()
                                let shieldStatus: (String, Color) = {
                                    switch (settings.adBlockEnabled, settings.mangaPopupEnabled) {
                                    case (true, true): return ("Bật", .green)
                                    case (false, true): return ("Chỉ cửa sổ nổi", theme.accentColor)
                                    case (true, false): return ("Chỉ quảng cáo", .green)
                                    case (false, false): return ("Tắt", .secondary)
                                    }
                                }()
                                Text(shieldStatus.0)
                                    .font(.subheadline)
                                    .foregroundStyle(shieldStatus.1)
                            }
                        }

                        Button {
                            showClearDataDialog = true
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemName: "trash.fill", color: .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Xóa lịch sử & cache web")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)

                                    if let clearDataFeedback {
                                        Text(clearDataFeedback)
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("\(settings.recentHistory.count) trang gần đây • Giải phóng ảnh tạm")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if isClearingWebData {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isClearingWebData)
                    }
                    .listRowBackground(theme.cardBackground)

                    // 5. Nút nổi kính lỏng trên truyện
                    Section {
                        floatingGlassPreviewCard
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                        HStack(spacing: 12) {
                            SettingsIconBadge(systemName: "sparkles.rectangle.stack.fill", color: .cyan)
                            Text("Kiểu kính")
                                .font(.subheadline)
                            Spacer()
                            Picker("Kiểu kính", selection: $settings.floatingGlassClear) {
                                Text("Kính mờ").tag(false)
                                Text("Kính trong").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 185)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemName: "drop.halffull", color: theme.accentColor)
                                Text("Độ rõ nút nổi")
                                    .font(.subheadline)
                                Spacer()
                                Text("\(Int((settings.floatingGlassOpacity * 100).rounded()))%")
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(theme.accentColor)
                            }

                            Slider(value: $settings.floatingGlassOpacity, in: 0.25...1.0, step: 0.05)
                                .tint(theme.accentColor)

                            HStack {
                                Text("Mờ nhẹ (25%)")
                                Spacer()
                                Text("Rõ nét (100%)")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text("Nút nổi trên truyện")
                    } footer: {
                        Text("Kính lỏng tự hòa nền trang truyện. Kéo thông số mờ để nút bớt che khung tranh khi đọc.")
                    }
                    .listRowBackground(theme.cardBackground)

                    // 6. Giới thiệu & 10 Model AI
                    Section {
                        NavigationLink {
                            AboutAndModelsView(ocrManager: ocrManager)
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemName: "cpu.fill", color: Color(red: 0.42, green: 0.46, blue: 0.62))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Giới thiệu & Bộ AI")
                                        .font(.subheadline.weight(.medium))
                                    Text("Mã nguồn mở • \(ocrManager.bundledModels.count) model tích hợp sẵn")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .listRowBackground(theme.cardBackground)
                }
                .scrollContentBackground(.hidden)
                .confirmationDialog(
                    "Xóa dữ liệu trình duyệt",
                    isPresented: $showClearDataDialog,
                    titleVisibility: .visible
                ) {
                    Button("Xóa lịch sử & cache (giữ đăng nhập)") {
                        clearBrowserData(includeCookies: false)
                    }
                    Button("Xóa toàn bộ (kể cả đăng nhập)", role: .destructive) {
                        clearBrowserData(includeCookies: true)
                    }
                    Button("Hủy", role: .cancel) {}
                }
            }
            .navigationTitle("Cài đặt")
            .onAppear {
                if settings.isOfflineTranslation {
                    refreshOfflineLanguageStatuses()
                }
            }
        }
    }

    private var comicDialoguePreviewCard: some View {
        let theme = settings.appTheme
        let previewTier = FontSizeTier.nearest(to: settings.translatedFontSize)
        let previewPt = CGFloat(previewTier.rawValue) * 0.96
        return ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    theme.isDark
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.11, green: 0.14, blue: 0.24),
                                    Color(red: 0.07, green: 0.09, blue: 0.15),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        : AnyShapeStyle(theme.recessedFill)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(theme.cardBorder, lineWidth: 1)
                }

            HStack(spacing: 14) {
                Text("TRÊN BÓNG\nTHOẠI MẪU")
                    .font(.caption2.bold())
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(theme.isDark ? Color.white.opacity(0.45) : Color.secondary)

                Spacer(minLength: 4)

                Text("KHÔNG THỂ NÀO!\nTHẬT SỰ SAO?!")
                    .font(activeFontPreset.previewFont(size: previewPt))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.11))
                    .lineSpacing(2)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(
                        Capsule()
                            .fill(Color.white)
                            .shadow(color: .black.opacity(theme.isDark ? 0.28 : 0.12), radius: 6, y: 2)
                    )
                    .overlay {
                        Capsule()
                            .stroke(Color.black, lineWidth: 2)
                    }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
    }

    private var floatingGlassPreviewCard: some View {
        let theme = settings.appTheme
        let pillTint = theme.floatingGlassTint(clear: settings.floatingGlassClear)
        let shadowAlpha = (theme.isDark && settings.floatingGlassClear) ? 0.45 : 0.0
        return ZStack {
            LinearGradient(
                colors: theme.isDark
                    ? [
                        Color(red: 0.14, green: 0.17, blue: 0.28),
                        Color(red: 0.24, green: 0.20, blue: 0.34),
                        Color(red: 0.88, green: 0.89, blue: 0.92),
                    ]
                    : [
                        theme.backgroundColors.first ?? theme.recessedFill,
                        theme.backgroundColors.last ?? theme.recessedFill,
                        Color.white,
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                HStack(spacing: 18) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(theme.floatingChipFill)
                        .frame(width: 58, height: 34)
                    Spacer()
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.08))
                        .frame(width: 72, height: 34)
                }
                .padding(.horizontal, 18)
            }

            HStack(spacing: 8) {
                // Thanh dài: Back, Forward, Eye, Ngôn ngữ/Chế độ
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.floatingForeground)
                        .frame(width: 24, height: 28)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.floatingDisabledForeground)
                        .frame(width: 24, height: 28)
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(theme.floatingForeground)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(theme.floatingChipFill))
                    HStack(spacing: 3) {
                        Image(systemName: settings.qualityMode.iconName)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(settings.qualityMode == .advanced ? theme.accentColor : settings.qualityMode.accentColor)
                        Text(settings.sourceLanguageOption.codeTag)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(theme.floatingForeground)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(theme.floatingChipFill, in: Capsule())
                }
                .shadow(color: .black.opacity(shadowAlpha), radius: 1.5, y: 0.5)
                .padding(4)
                .adaptiveGlassCapsule(tint: pillTint, interactive: false, clear: settings.floatingGlassClear)

                Spacer()

                // Nút Dịch ngắn tách riêng
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(theme.floatingActiveAccent)
                    Text("Dịch")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.floatingForeground)
                }
                .shadow(color: .black.opacity(shadowAlpha), radius: 1.5, y: 0.5)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .adaptiveGlassCapsule(tint: pillTint, interactive: false, clear: settings.floatingGlassClear)
            }
            .opacity(settings.floatingGlassOpacity)
            .padding(.horizontal, 14)
        }
        .frame(height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(theme.cardBorder, lineWidth: 1)
        }
    }

    private var modelConfigSummary: String {
        if settings.isOfflineTranslation {
            if !offlinePackStatuses.isEmpty {
                let installed = kOfflineLanguagePacks.filter { offlinePackStatuses[$0.code] == "installed" }.count
                return "Apple Translation • Đã tải \(installed)/\(kOfflineLanguagePacks.count) ngôn ngữ"
            }
            return "Apple Translation • Bấm để tải ngôn ngữ dịch"
        }
        return "\(settings.lastOnlineModel.title) • \(apiStatusLabel)"
    }

    private var modelConfigSummaryColor: Color {
        if settings.isOfflineTranslation {
            if !offlinePackStatuses.isEmpty {
                let installed = kOfflineLanguagePacks.filter { offlinePackStatuses[$0.code] == "installed" }.count
                return installed > 0 ? .green : .secondary
            }
            return .secondary
        }
        return hasOnlineKeyConfigured ? .green : .orange
    }

    private var hasOnlineKeyConfigured: Bool {
        switch settings.lastOnlineModel.provider {
        case .googleGemini:
            return !settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .appleOffline:
            return true
        case .xaiGrok:
            return false
        }
    }

    private var apiStatusLabel: String {
        hasOnlineKeyConfigured ? "Đã lưu API Key" : "Chưa nhập API Key"
    }

    private func verifyGeminiKey() {
        verifyingKey = true
        verifyResult = nil
        let modelId = settings.lastOnlineModel.provider == .googleGemini
            ? settings.lastOnlineModel.rawValue
            : TranslationModelOption.gemini35FlashLite.rawValue
        let key = settings.geminiApiKey
        GeminiTranslateService.shared.verifyApiKey(modelId: modelId, apiKey: key) { res in
            DispatchQueue.main.async {
                verifyingKey = false
                switch res {
                case .success(let msg):
                    verifyResult = (true, msg)
                case .failure(let err):
                    verifyResult = (false, err.localizedDescription)
                }
            }
        }
    }

    private func refreshOfflineLanguageStatuses() {
        for pack in kOfflineLanguagePacks {
            AppleTranslationService.shared.checkLanguageStatus(sourceCode: pack.code) { status, _ in
                DispatchQueue.main.async {
                    offlinePackStatuses[pack.code] = status
                }
            }
        }
    }

    private func downloadOfflineLanguagePack(code: String) {
        downloadingLangCode = code
        offlinePackFeedback = nil
        AppleTranslationService.shared.prepareLanguageDownload(sourceCode: code) { prep in
            DispatchQueue.main.async {
                switch prep {
                case .success(let msg):
                    offlinePackFeedback = (true, msg)
                case .failure(let err):
                    offlinePackFeedback = (false, err.localizedDescription)
                }
                downloadingLangCode = nil
                AppleTranslationService.shared.checkLanguageStatus(sourceCode: code) { status, _ in
                    DispatchQueue.main.async {
                        offlinePackStatuses[code] = status
                    }
                }
            }
        }
    }

    private func clearBrowserData(includeCookies: Bool) {
        isClearingWebData = true
        clearDataFeedback = nil
        settings.clearRecentHistory()
        URLCache.shared.removeAllCachedResponses()

        let dataTypes: Set<String> = includeCookies
            ? WKWebsiteDataStore.allWebsiteDataTypes()
            : [
                WKWebsiteDataTypeDiskCache,
                WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeFetchCache,
                WKWebsiteDataTypeOfflineWebApplicationCache,
            ]

        WKWebsiteDataStore.default().removeData(ofTypes: dataTypes, modifiedSince: .distantPast) {
            DispatchQueue.main.async {
                isClearingWebData = false
                let message = includeCookies
                    ? "Đã xóa toàn bộ dữ liệu web"
                    : "Đã xóa lịch sử & ảnh tạm"
                clearDataFeedback = message
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    if clearDataFeedback == message {
                        clearDataFeedback = nil
                    }
                }
            }
        }
    }
}

private struct SettingsIconBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(colorScheme == .dark ? .white : color)
            .frame(width: 30, height: 30)
            .background {
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(color.gradient)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(color.opacity(0.15))
                }
            }
    }
}

struct AboutAndModelsView: View {
    @Bindable var ocrManager: MangaOcrModelManager
    private var settings: AppSettingsStore { AppSettingsStore.shared }

    private var appVersion: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Phiên bản \(ver) (\(build))"
    }

    private let licenses: [(String, String)] = [
        ("manga-ocr (kha-white/manga-ocr-base)", "Apache-2.0"),
        ("RT-DETR Bubble Detector (ogkalu)", "Apache-2.0"),
        ("PP-OCRv5 Mobile Det & Rec (PaddlePaddle)", "Apache-2.0"),
        ("BrainOCR Korean (kakaobrain/pororo)", "Apache-2.0"),
        ("Comic Text Detector (zyddnys)", "GPL-3.0"),
        ("AOT Inpainting", "MIT"),
        ("MI-GAN", "MIT"),
        ("Rust manga_core (FFI Stitch/DB/Diffusion)", "MIT"),
        ("Brave adblock-rust", "MPL-2.0"),
        ("ABPVN Filter List", "Open Source"),
        ("AdGuard Filters", "GPL-3.0"),
        ("uBlock Origin Filters", "GPL-3.0"),
        ("EasyList", "CC BY-SA 3.0"),
    ]

    var body: some View {
        let bundled = ocrManager.bundledModels
        let readyCount = bundled.filter(\.isReady).count
        let theme = settings.appTheme

        ZStack {
            theme.backgroundGradient
                .ignoresSafeArea()

            List {
                Section {
                    HStack(spacing: 14) {
                        SettingsIconBadge(systemName: "book.pages.fill", color: theme.accentColor)
                            .scaleEffect(1.35)
                            .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Truyện Translator")
                                .font(.headline)
                            Text(appVersion)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("100% mã nguồn mở & phi lợi nhuận • Xử lý ảnh bằng Apple Neural Engine + Rust.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(theme.cardBackground)

                Section {
                    ForEach(bundled) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.isReady ? .green : .orange)
                                .font(.subheadline)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                Text(item.role)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("Bộ AI CoreML ANE (\(readyCount)/\(bundled.count))")
                        Spacer()
                        if case .ready(let sizeMB) = ocrManager.state {
                            Text(String(format: "%.0f MB Offline", sizeMB))
                                .font(.caption2.bold())
                                .foregroundStyle(.green)
                        }
                    }
                } footer: {
                    Text("Toàn bộ 10 mô hình được tích hợp sẵn trong ứng dụng và chạy ngoại tuyến hoàn toàn.")
                }
                .listRowBackground(theme.cardBackground)

                Section("Giấy phép mã nguồn mở") {
                    ForEach(licenses, id: \.0) { name, lic in
                        HStack {
                            Text(name)
                                .font(.subheadline)
                            Spacer()
                            Text(lic)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listRowBackground(theme.cardBackground)
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle("Giới thiệu & Bộ AI")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Cài đặt") {
    SettingsView(
        settings: .shared,
        ocrManager: .shared,
        onConfigSynced: {}
    )
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
}

#Preview("Giới thiệu & 10 Model AI") {
    NavigationStack {
        AboutAndModelsView(ocrManager: .shared)
    }
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
}
