import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettingsStore
    @Bindable var ocrManager: MangaOcrModelManager
    let onConfigSynced: () -> Void

    @State private var obscureKey: Bool = true
    @State private var verifyingKey: Bool = false
    @State private var verifyResult: (ok: Bool, message: String)?

    @State private var checkingOfflinePack: Bool = false
    @State private var offlinePackResult: (ok: Bool, message: String)?
    @State private var showLicensesSheet: Bool = false

    private let translationStyles = [
        "Tự nhiên (Truyện tranh)",
        "Sát nghĩa",
        "Hài hước / Trẻ trung",
        "Cổ trang / Kiếm hiệp",
    ]

    var body: some View {
        NavigationStack {
            Form {
                // 1. Gemini API Key & Model dịch
                Section("Gemini API & Model dịch") {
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
                        .tint(Color.indigo)
                        .disabled(verifyingKey)
                    }

                    if let verifyResult {
                        Text(verifyResult.message)
                            .font(.caption)
                            .foregroundStyle(verifyResult.ok ? .green : .red)
                    }

                    ForEach(TranslationModelOption.allCases) { model in
                        Button {
                            guard model.isImplemented else { return }
                            settings.selectedModel = model
                            onConfigSynced()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(model.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(model.isImplemented ? .primary : .secondary)
                                        Text(model.badge)
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.indigo.opacity(0.18), in: Capsule())
                                            .foregroundStyle(Color(red: 0.65, green: 0.71, blue: 0.99))
                                    }
                                    Text(model.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if settings.selectedModel == model {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.indigo)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.isImplemented)
                    }

                    if settings.selectedModel == .appleTranslationOffline {
                        Picker("Ngôn ngữ nguồn", selection: $settings.offlineSourceLanguage) {
                            ForEach(OfflineLanguageOption.allCases) { lang in
                                Text(lang.label).tag(lang.rawValue)
                            }
                        }
                        .onChange(of: settings.offlineSourceLanguage) { _, _ in onConfigSynced() }

                        Button {
                            prepareOfflineLanguagePack()
                        } label: {
                            HStack {
                                if checkingOfflinePack {
                                    ProgressView().scaleEffect(0.85)
                                } else {
                                    Image(systemName: "icloud.and.arrow.down")
                                }
                                Text(checkingOfflinePack ? "Đang kiểm tra gói..." : "Kiểm tra / Tải gói dịch offline Apple")
                            }
                        }
                        .disabled(checkingOfflinePack)

                        if let offlinePackResult {
                            Text(offlinePackResult.message)
                                .font(.caption)
                                .foregroundStyle(offlinePackResult.ok ? .green : .red)
                        }
                    }

                    Picker("Phong cách dịch", selection: $settings.translationStyle) {
                        ForEach(translationStyles, id: \.self) { style in
                            Text(style).tag(style)
                        }
                    }
                    .onChange(of: settings.translationStyle) { _, _ in onConfigSynced() }
                }

                // 2. OCR & Manga Nhật (On-Demand 117 MB)
                Section {
                    Picker("Chế độ OCR", selection: $settings.ocrEngine) {
                        ForEach(OcrEngineOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .onChange(of: settings.ocrEngine) { _, _ in onConfigSynced() }

                    Text(settings.ocrEngine.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    mangaOcrModelRow

                    Toggle("Đọc chữ dọc Nhật (phải → trái)", isOn: $settings.verticalMangaText)
                        .onChange(of: settings.verticalMangaText) { _, _ in onConfigSynced() }
                    Toggle("Gom câu trong cùng bóng thoại", isOn: $settings.groupSpeechBubbles)
                        .onChange(of: settings.groupSpeechBubbles) { _, _ in onConfigSynced() }
                } header: {
                    Text("OCR & Bộ AI CoreML ANE")
                }

                // 3. Tách khung & Xóa nền
                Section("Tách khung & Xóa chữ") {
                    Picker("Phát hiện khung chữ", selection: $settings.detectorStrategy) {
                        ForEach(DetectorOption.allCases) { det in
                            Text("\(det.title) (\(det.badge))").tag(det)
                        }
                    }
                    .onChange(of: settings.detectorStrategy) { _, _ in onConfigSynced() }

                    Picker("Model xóa nền", selection: $settings.inpaintStrategy) {
                        ForEach(InpaintOption.allCases.filter(\.isImplemented)) { inp in
                            Text("\(inp.title) (\(inp.badge))").tag(inp)
                        }
                    }
                    .onChange(of: settings.inpaintStrategy) { _, _ in onConfigSynced() }
                }

                // 4. Font chữ & Cỡ chữ
                Section("Font chữ & Kiểu chữ dịch") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(FontPresetOption.allCases) { preset in
                                Button {
                                    settings.translatedFontName = preset.rawValue
                                    onConfigSynced()
                                } label: {
                                    Text(preset.label)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .adaptiveGlassCapsule(
                                            tint: settings.translatedFontName == preset.rawValue ? Color.indigo : nil,
                                            interactive: true
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(settings.autoFontSizeBySource ? "Tỷ lệ cỡ theo chữ gốc" : "Cỡ chữ cố định")
                                .font(.subheadline)
                            Spacer()
                            Text("\(Int((settings.translatedFontSize / 14.0 * 100).rounded()))% · \(Int(settings.translatedFontSize)) pt")
                                .font(.subheadline.bold())
                                .foregroundStyle(Color(red: 0.65, green: 0.71, blue: 0.99))
                        }
                        Slider(value: $settings.translatedFontSize, in: 11...20, step: 1) { _ in
                            onConfigSynced()
                        }
                        .tint(Color.indigo)
                    }

                    Toggle("Tự cân cỡ theo chữ gốc", isOn: $settings.autoFontSizeBySource)
                        .onChange(of: settings.autoFontSizeBySource) { _, _ in onConfigSynced() }
                    Toggle("Viết HOA thoại truyện tranh", isOn: $settings.comicUppercaseDialogue)
                        .onChange(of: settings.comicUppercaseDialogue) { _, _ in onConfigSynced() }
                }

                // 5. Trình duyệt & Đọc truyện
                Section("Trình duyệt & Toàn màn hình") {
                    Toggle("Luôn ẩn 2 thanh header & thanh dưới", isOn: $settings.lockReaderBarsHidden)
                    Toggle("Ẩn header / footer web khi chụp", isOn: $settings.ignoreHeaderFooterNav)
                        .onChange(of: settings.ignoreHeaderFooterNav) { _, _ in onConfigSynced() }
                    Toggle("Chỉ lấy cột ảnh truyện ở giữa", isOn: $settings.centerColumnOnly)
                        .onChange(of: settings.centerColumnOnly) { _, _ in onConfigSynced() }
                    Toggle("Lọc icon & banner nhỏ", isOn: $settings.filterSmallIconsAndBanners)
                        .onChange(of: settings.filterSmallIconsAndBanners) { _, _ in onConfigSynced() }
                }

                // 6. Giấy phép
                Section {
                    Button {
                        showLicensesSheet = true
                    } label: {
                        HStack {
                            Label("Giấy phép mã nguồn mở", systemImage: "doc.text")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Cài đặt")
            .sheet(isPresented: $showLicensesSheet) {
                licensesSheetView
            }
        }
    }

    @ViewBuilder
    private var mangaOcrModelRow: some View {
        let bundled = ocrManager.bundledModels
        let readyCount = bundled.filter(\.isReady).count
        DisclosureGroup {
            ForEach(bundled) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(item.isReady ? .green : .orange)
                        .font(.caption)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                        Text(item.role)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Bộ AI tích hợp sẵn (CoreML ANE)")
                        .font(.subheadline.weight(.semibold))
                    Text("\(readyCount)/\(bundled.count)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                        .foregroundStyle(.green)
                }
                switch ocrManager.state {
                case .ready(let sizeMB):
                    Text(String(format: "100%% ngoại tuyến trên Neural Engine (%.0f MB • không cần tải thêm).", sizeMB))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .notDownloaded, .failed:
                    Text("Kiểm tra gói model CoreML trong ứng dụng.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var licensesSheetView: some View {
        let items: [(String, String)] = [
            ("manga-ocr (kha-white/manga-ocr-base)", "Apache-2.0"),
            ("RT-DETR Bubble Detector (ogkalu)", "Apache-2.0"),
            ("PP-OCRv5 Mobile Det & Rec (PaddlePaddle)", "Apache-2.0"),
            ("BrainOCR Korean (kakaobrain/pororo)", "Apache-2.0"),
            ("Comic Text Detector (zyddnys)", "GPL-3.0"),
            ("AOT Inpainting", "MIT"),
            ("MI-GAN", "MIT"),
            ("Rust manga_core (FFI Stitch/DB/Diffusion)", "MIT"),
            ("EasyList", "CC BY-SA 3.0"),
        ]
        return NavigationStack {
            List {
                ForEach(items, id: \.0) { name, lic in
                    HStack {
                        Text(name).font(.subheadline.weight(.medium))
                        Spacer()
                        Text(lic).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Giấy phép mã nguồn mở")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { showLicensesSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func verifyGeminiKey() {
        verifyingKey = true
        verifyResult = nil
        let modelId = settings.selectedModel.rawValue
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
