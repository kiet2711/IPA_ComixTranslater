import SwiftUI

private let kTranslationStyles = [
    "Tự nhiên (Truyện tranh)",
    "Sát nghĩa",
    "Hài hước / Trẻ trung",
    "Cổ trang / Kiếm hiệp",
]

struct SettingsView: View {
    @Bindable var settings: AppSettingsStore
    @Bindable var ocrManager: MangaOcrModelManager
    let onConfigSynced: () -> Void

    private var selectedOnlineProvider: TranslationProviderOption {
        settings.lastOnlineModel.provider
    }

    private var offlineModeBinding: Binding<Bool> {
        Binding(
            get: { settings.isOfflineTranslation },
            set: { isOffline in
                settings.isOfflineTranslation = isOffline
                onConfigSynced()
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
        NavigationStack {
            Form {
                // 1. Chuyển nhanh Online / Offline + Cấu hình Key & Model (ấn vào mới mở chi tiết)
                Section {
                    Picker("Chế độ dịch", selection: offlineModeBinding) {
                        Text("Online").tag(false)
                        Text("Offline").tag(true)
                    }
                    .pickerStyle(.segmented)

                    NavigationLink {
                        TranslationProviderPickerView(
                            settings: settings,
                            onConfigSynced: onConfigSynced
                        )
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(
                                systemName: settings.isOfflineTranslation ? "iphone.gen3" : "key.fill",
                                color: settings.isOfflineTranslation ? .green : selectedOnlineProvider.accentColor
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cấu hình Key & Model")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)

                                Text(modelConfigSummary)
                                    .font(.caption)
                                    .foregroundStyle(modelConfigSummaryColor)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Dịch thuật")
                } footer: {
                    Text(
                        settings.isOfflineTranslation
                            ? "Đang dùng Apple Translation ngay trên máy (không cần mạng)."
                            : "Đang dịch bằng \(settings.lastOnlineModel.title). Bấm cấu hình để nhập Key hoặc đổi model."
                    )
                }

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
                            color: settings.qualityMode.accentColor
                        )
                        Text(settings.qualityMode.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Hiển thị bản dịch")
                }

                // 2. Chữ dịch trên truyện (Xem trước trực tiếp + Chọn kiểu & cỡ gọn)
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
                                        .adaptiveGlassCapsule(
                                            tint: isSelected ? Color.indigo : nil,
                                            interactive: true
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "textformat.size", color: .indigo)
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

                // 3. Trình duyệt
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
                            Text(settings.adBlockEnabled ? "Bật" : "Tắt")
                                .font(.subheadline)
                                .foregroundStyle(settings.adBlockEnabled ? .green : .secondary)
                        }
                    }
                }

                // 4. Nút nổi kính lỏng trên truyện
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
                            SettingsIconBadge(systemName: "drop.halffull", color: .indigo)
                            Text("Độ rõ nút nổi")
                                .font(.subheadline)
                            Spacer()
                            Text("\(Int((settings.floatingGlassOpacity * 100).rounded()))%")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.indigo)
                        }

                        Slider(value: $settings.floatingGlassOpacity, in: 0.25...1.0, step: 0.05)
                            .tint(Color.indigo)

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

                // 4. Giới thiệu & 10 Model AI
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
            }
            .navigationTitle("Cài đặt")
        }
    }

    private var comicDialoguePreviewCard: some View {
        let previewTier = FontSizeTier.nearest(to: settings.translatedFontSize)
        let previewPt = CGFloat(previewTier.rawValue) * 0.96
        return ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.11, green: 0.14, blue: 0.24),
                            Color(red: 0.07, green: 0.09, blue: 0.15),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                }

            HStack(spacing: 14) {
                Text("TRÊN BÓNG\nTHOẠI MẪU")
                    .font(.caption2.bold())
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.white.opacity(0.45))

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
                            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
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
        let shadowAlpha = settings.floatingGlassClear ? 0.45 : 0.0
        return ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.14, green: 0.17, blue: 0.28),
                    Color(red: 0.24, green: 0.20, blue: 0.34),
                    Color(red: 0.88, green: 0.89, blue: 0.92),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                HStack(spacing: 18) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 58, height: 34)
                    Spacer()
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.10))
                        .frame(width: 72, height: 34)
                }
                .padding(.horizontal, 18)
            }

            HStack(spacing: 8) {
                // Thanh dài: Back, Forward, Eye, Ngôn ngữ/Chế độ
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 28)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                        .frame(width: 24, height: 28)
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .adaptiveGlassCapsule(interactive: false, clear: settings.floatingGlassClear)
                    HStack(spacing: 3) {
                        Image(systemName: settings.qualityMode.iconName)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(settings.qualityMode.accentColor)
                        Text(settings.sourceLanguageOption.codeTag)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .adaptiveGlassCapsule(interactive: false, clear: settings.floatingGlassClear)
                }
                .shadow(color: .black.opacity(shadowAlpha), radius: 1.5, y: 0.5)
                .padding(4)
                .adaptiveGlassCapsule(interactive: false, clear: settings.floatingGlassClear)

                Spacer()

                // Nút Dịch ngắn tách riêng
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(red: 0.58, green: 0.64, blue: 1.0))
                    Text("Dịch")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .shadow(color: .black.opacity(shadowAlpha), radius: 1.5, y: 0.5)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .adaptiveGlassCapsule(interactive: false, clear: settings.floatingGlassClear)
            }
            .opacity(settings.floatingGlassOpacity)
            .padding(.horizontal, 14)
        }
        .frame(height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private var modelConfigSummary: String {
        if settings.isOfflineTranslation {
            return "Apple Translation (Offline) • Online: \(settings.lastOnlineModel.title)"
        }
        return "\(settings.lastOnlineModel.title) • \(apiStatusLabel)"
    }

    private var modelConfigSummaryColor: Color {
        if settings.isOfflineTranslation {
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
}

private struct SettingsIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct TranslationProviderPickerView: View {
    @Bindable var settings: AppSettingsStore
    let onConfigSynced: () -> Void

    @State private var browsingProvider: TranslationProviderOption
    @State private var obscureKey: Bool = true
    @State private var verifyingKey: Bool = false
    @State private var verifyResult: (ok: Bool, message: String)?
    @State private var checkingOfflinePack: Bool = false
    @State private var offlinePackResult: (ok: Bool, message: String)?

    private var onlineProviders: [TranslationProviderOption] {
        TranslationProviderOption.allCases.filter(\.requiresApiKey)
    }

    init(settings: AppSettingsStore, onConfigSynced: @escaping () -> Void) {
        self.settings = settings
        self.onConfigSynced = onConfigSynced
        _browsingProvider = State(initialValue: settings.lastOnlineModel.provider)
    }

    var body: some View {
        Form {
            // 1. Nguồn API Online
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    AdaptiveGlassContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            ForEach(onlineProviders) { provider in
                                providerChip(provider)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            } header: {
                Text("Nguồn API Online")
            } footer: {
                Text(browsingProvider.subtitle)
            }

            // 2. Nhập & kiểm tra API Key
            Section("Cấu hình \(browsingProvider.title)") {
                switch browsingProvider {
                case .googleGemini:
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
                                Text("Kiểm tra").font(.subheadline.bold())
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(browsingProvider.accentColor)
                        .disabled(verifyingKey)
                    }

                    if let verifyResult {
                        Text(verifyResult.message)
                            .font(.caption)
                            .foregroundStyle(verifyResult.ok ? .green : .red)
                    }

                case .xaiGrok:
                    Label(
                        "Nguồn API này sẽ sớm hỗ trợ nhập API Key và tùy chỉnh Base URL / model.",
                        systemImage: "clock.badge.checkmark"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                case .appleOffline:
                    EmptyView()
                }
            }

            // 3. Danh sách Model Online thuộc nguồn đang chọn
            Section {
                ForEach(browsingProvider.models) { model in
                    Button {
                        guard model.isImplemented else { return }
                        settings.lastOnlineModel = model
                        if !settings.isOfflineTranslation {
                            settings.selectedModel = model
                        }
                        onConfigSynced()
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(model.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(model.isImplemented ? .primary : .secondary)
                                    Text(model.badge)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(browsingProvider.accentColor.opacity(0.18), in: Capsule())
                                        .foregroundStyle(browsingProvider.accentColor)
                                }
                                Text(model.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if settings.lastOnlineModel == model {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(browsingProvider.accentColor)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.isImplemented)
                }
            } header: {
                Text("Model Online")
            } footer: {
                if settings.isOfflineTranslation {
                    Text("Đang bật chế độ Offline — chuyển về Online ở ngoài màn hình Cài đặt để dùng \(settings.lastOnlineModel.title).")
                }
            }

            // 4. Văn phong dịch cho model Online
            if browsingProvider.isImplemented {
                Section("Văn phong dịch (Online)") {
                    Picker("Văn phong dịch", selection: $settings.translationStyle) {
                        ForEach(kTranslationStyles, id: \.self) { style in
                            Text(style).tag(style)
                        }
                    }
                    .onChange(of: settings.translationStyle) { _, _ in onConfigSynced() }
                }
            }

            // 5. Gói dịch Offline trên máy (Apple Translation)
            Section {
                Button {
                    prepareOfflineLanguagePack()
                } label: {
                    HStack {
                        if checkingOfflinePack {
                            ProgressView().scaleEffect(0.85)
                        } else {
                            Image(systemName: "icloud.and.arrow.down")
                        }
                        Text(checkingOfflinePack ? "Đang kiểm tra gói..." : "Kiểm tra / Tải gói dịch Offline Apple")
                    }
                }
                .disabled(checkingOfflinePack)

                if let offlinePackResult {
                    Text(offlinePackResult.message)
                        .font(.caption)
                        .foregroundStyle(offlinePackResult.ok ? .green : .red)
                }
            } header: {
                Text("Dịch Offline (Apple Translation)")
            } footer: {
                Text("Chạy hoàn toàn trên iPhone, không cần API Key. Hỗ trợ chuyển nhanh ở nút Online / Offline bên ngoài.")
            }
        }
        .navigationTitle("Cấu hình Key & Model")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func providerChip(_ provider: TranslationProviderOption) -> some View {
        let isBrowsing = browsingProvider == provider
        let isActiveOnline = settings.lastOnlineModel.provider == provider
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                browsingProvider = provider
                if provider.isImplemented && settings.lastOnlineModel.provider != provider,
                   let firstModel = provider.models.first(where: \.isImplemented) {
                    settings.lastOnlineModel = firstModel
                    if !settings.isOfflineTranslation {
                        settings.selectedModel = firstModel
                    }
                    onConfigSynced()
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: provider.iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isBrowsing ? provider.accentColor : .secondary)

                Text(provider.title)
                    .font(.subheadline.weight(isBrowsing ? .semibold : .medium))
                    .foregroundStyle(provider.isImplemented ? .primary : .secondary)

                if isActiveOnline {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(provider.accentColor)
                } else if !provider.isImplemented {
                    Text("Sắp có")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .adaptiveGlass(
                in: RoundedRectangle(cornerRadius: 12),
                tint: isBrowsing ? provider.accentColor : nil,
                interactive: true
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isBrowsing ? provider.accentColor.opacity(0.65) : Color.clear, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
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

    private func prepareOfflineLanguagePack() {
        let code = settings.offlineSourceLanguage == "auto" ? "ja" : settings.offlineSourceLanguage
        checkingOfflinePack = true
        offlinePackResult = nil
        AppleTranslationService.shared.checkLanguageStatus(sourceCode: code) { status, message in
            DispatchQueue.main.async {
                if status == "installed" {
                    checkingOfflinePack = false
                    offlinePackResult = (true, message)
                } else if status == "unsupported" {
                    checkingOfflinePack = false
                    offlinePackResult = (false, message)
                } else {
                    AppleTranslationService.shared.prepareLanguageDownload(sourceCode: code) { prep in
                        DispatchQueue.main.async {
                            checkingOfflinePack = false
                            switch prep {
                            case .success(let m):
                                offlinePackResult = (true, m)
                            case .failure(let e):
                                offlinePackResult = (false, e.localizedDescription)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct AboutAndModelsView: View {
    @Bindable var ocrManager: MangaOcrModelManager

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

        List {
            Section {
                HStack(spacing: 14) {
                    SettingsIconBadge(systemName: "book.pages.fill", color: .indigo)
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
    .preferredColorScheme(.dark)
}

#Preview("Cấu hình Key & Model") {
    NavigationStack {
        TranslationProviderPickerView(
            settings: .shared,
            onConfigSynced: {}
        )
    }
    .preferredColorScheme(.dark)
}

#Preview("Giới thiệu & 10 Model AI") {
    NavigationStack {
        AboutAndModelsView(ocrManager: .shared)
    }
    .preferredColorScheme(.dark)
}
