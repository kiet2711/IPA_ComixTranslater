import SwiftUI
import UIKit

struct BrowserView: View {
    @Bindable var settings: AppSettingsStore
    @Bindable var webController: MangaWebViewController
    @Bindable var fullChapter: FullChapterTranslator
    @Binding var isBrowserImmersive: Bool

    let onOpenBookmarks: () -> Void
    let onOpenSettings: () -> Void

    @State private var urlInput: String = ""
    @FocusState private var isUrlFocused: Bool
    @State private var showStartPage: Bool = true

    @State private var isTranslatingViewport: Bool = false
    @State private var scanPreview: ScanPreviewPayload?
    @State private var activeOverlay: ViewportTranslateResult?
    @State private var isPeekingOriginal: Bool = false
    @State private var errorToast: String?
    @State private var showDialogueSheet: Bool = false
    @State private var showAdBlockSheet: Bool = false

    private var hasLoadedPage: Bool {
        !webController.currentUrl.isEmpty && !showStartPage
    }

    private var barsHidden: Bool {
        hasLoadedPage && settings.lockReaderBarsHidden
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea()

            // Main content surface (fills 100% height when header is hidden)
            VStack(spacing: 0) {
                if !barsHidden {
                    topHeaderBars
                }

                contentSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Fixed bottom Liquid Glass toolbar (long nav/controls capsule + detached Dịch pill)
            if hasLoadedPage && activeOverlay == nil && !fullChapter.phase.isBusy {
                readerFloatingToolbar
            }

            // Live error toast
            if let errorToast {
                errorToastBanner(errorToast)
            }

            // Full-chapter scroll & stitch HUD
            if case .idle = fullChapter.phase {} else if fullChapter.phase != .completed {
                fullChapterProgressOverlay
            }
        }
        .onAppear {
            if !webController.currentUrl.isEmpty {
                showStartPage = false
                urlInput = webController.currentUrl
            }
            isBrowserImmersive = hasLoadedPage
        }
        .onChange(of: webController.currentUrl) { _, newUrl in
            if !newUrl.isEmpty {
                showStartPage = false
                if !isUrlFocused {
                    urlInput = newUrl
                }
            }
        }
        .onChange(of: hasLoadedPage) { _, loaded in
            isBrowserImmersive = loaded
        }
        .onChange(of: webController.lastLoadError) { _, err in
            if let err, !err.isEmpty {
                showToast("Không tải được trang: \(err)")
            }
        }
        .sheet(isPresented: $showAdBlockSheet) {
            AdBlockSheetView(
                settings: settings,
                currentDomain: URL(string: webController.currentUrl)?.host ?? "trang web",
                blockedCount: webController.blockedCount,
                onConfigChanged: { webController.syncConfigFromStore() }
            )
        }
        .sheet(isPresented: $showDialogueSheet) {
            if let overlay = activeOverlay {
                DialoguePairsSheetView(pairs: overlay.pairs)
            }
        }
        .fullScreenCover(isPresented: $fullChapter.presentReader) {
            FullChapterReaderView(
                strips: fullChapter.translatedStrips,
                chapterTitle: webController.pageTitle.isEmpty ? "Chương đã dịch" : webController.pageTitle,
                onClose: {
                    fullChapter.presentReader = false
                }
            )
        }
    }

    // MARK: - Content Surface

    @ViewBuilder
    private var contentSurface: some View {
        ZStack {
            // Keep WKWebView stably mounted at all times to avoid UIKit gesture/reparenting races
            MangaWebViewRepresentable(controller: webController)
                .opacity(hasLoadedPage ? 1 : 0)
                .allowsHitTesting(hasLoadedPage)

            if !hasLoadedPage {
                startPageView
            }

            if let scanPreview, isTranslatingViewport {
                ScanPreviewOverlayView(preview: scanPreview)
            }

            if let overlay = activeOverlay {
                translatedViewportOverlay(overlay)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - Top Header Bars (Header 1 + Header 2 with Liquid Glass)

    private var topHeaderBars: some View {
        VStack(spacing: 6) {
            // Header 1: Home, URL Capsule + AdBlock, Lock/Hide Bars Button, Settings
            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        settings.lockReaderBarsHidden = false
                        activeOverlay = nil
                        showStartPage.toggle()
                    } label: {
                        Image(systemName: showStartPage && !webController.currentUrl.isEmpty ? "globe" : "square.grid.2x2")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showStartPage ? "Quay lại trang web" : "Trang chủ trình duyệt")

                    // URL Bar + AdBlock Shield
                    HStack(spacing: 6) {
                        Button {
                            showAdBlockSheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: settings.adBlockEnabled ? "shield.lefthalf.filled" : "shield.slash")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(settings.adBlockEnabled ? Color.green : Color.secondary)
                                if settings.adBlockEnabled && webController.blockedCount > 0 {
                                    Text("\(webController.blockedCount)")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(Color.green.opacity(0.9))
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                (settings.adBlockEnabled ? Color.green.opacity(0.18) : Color.white.opacity(0.08)),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)

                        TextField("Nhập link web truyện...", text: $urlInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .focused($isUrlFocused)
                            .font(.system(size: 13.5))
                            .onSubmit {
                                navigateToInput()
                            }

                        if !urlInput.isEmpty && isUrlFocused {
                            Button {
                                urlInput = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Xóa URL")
                        }

                        Button {
                            if hasLoadedPage && !isUrlFocused {
                                activeOverlay = nil
                                webController.reload()
                            } else {
                                navigateToInput()
                            }
                        } label: {
                            Image(systemName: (hasLoadedPage && !isUrlFocused) ? "arrow.clockwise" : "arrow.right.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle((hasLoadedPage && !isUrlFocused) ? Color.primary : Color(red: 0.51, green: 0.55, blue: 0.97))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 36)
                    .adaptiveGlassCapsule(interactive: false)

                    Button {
                        onOpenSettings()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14.5, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)

            if hasLoadedPage && webController.estimatedProgress > 0.01 && webController.estimatedProgress < 0.99 {
                ProgressView(value: webController.estimatedProgress)
                    .tint(Color.indigo)
                    .scaleEffect(y: 0.5)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial.opacity(0.65))
    }

    // MARK: - Start Page

    private var startPageView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Đọc & Dịch Truyện Tranh")
                        .font(.title2.bold())
                    Text("Chọn ngôn ngữ truyện và kiểu hiển thị bản dịch ngay bên dưới.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                // Quick Language & Processing Mode Selector before reading
                AdaptiveGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(OfflineLanguageOption.allCases) { lang in
                                Button {
                                    settings.sourceLanguageOption = lang
                                } label: {
                                    if settings.sourceLanguageOption == lang {
                                        Label(lang.label, systemImage: "checkmark")
                                    } else {
                                        Text(lang.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "character.book.closed.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.teal)
                                Text(settings.sourceLanguageOption.label)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .adaptiveGlassCapsule(interactive: true)
                        }

                        Menu {
                            ForEach(TranslationQualityMode.allCases) { mode in
                                Button {
                                    settings.qualityMode = mode
                                } label: {
                                    if settings.qualityMode == mode {
                                        Label(mode.title, systemImage: "checkmark")
                                    } else {
                                        Label(mode.title, systemImage: mode.iconName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: settings.qualityMode.iconName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(settings.qualityMode.accentColor)
                                Text(settings.qualityMode.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .adaptiveGlassCapsule(interactive: true)
                        }

                        Spacer(minLength: 0)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Nguồn truyện nhanh")
                        .font(.headline)
                    ForEach(kSampleSites) { site in
                        Button {
                            urlInput = site.url
                            showStartPage = false
                            webController.loadUrl(site.url)
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(site.accentColor.opacity(0.22))
                                    .frame(width: 42, height: 42)
                                    .overlay {
                                        Text(String(site.name.prefix(1)))
                                            .font(.headline.bold())
                                            .foregroundStyle(site.accentColor)
                                    }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(site.chapterTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(site.url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(site.tag)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(site.accentColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(site.accentColor)
                            }
                            .padding(12)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 16), interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !settings.recentHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Truy cập gần đây")
                                .font(.headline)
                            Spacer()
                            Button("Xem tất cả", action: onOpenBookmarks)
                                .font(.caption.bold())
                        }
                        ForEach(settings.recentHistory.prefix(4)) { site in
                            Button {
                                urlInput = site.url
                                showStartPage = false
                                webController.loadUrl(site.url)
                            } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(site.chapterTitle)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(site.url)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(12)
                                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 14), interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 90)
        }
    }

    // MARK: - Fixed Bottom Liquid Glass Controls

    private var readerGlassOpacity: Double {
        isTranslatingViewport ? 1.0 : settings.floatingGlassOpacity
    }

    private var useClearReaderGlass: Bool {
        settings.floatingGlassClear
    }

    private var glassTextShadowOpacity: Double {
        useClearReaderGlass ? 0.45 : 0.0
    }

    private var readerFloatingToolbar: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                // Thanh dài bên trái: Back, Forward, Mắt ẩn/hiện header, Ngôn ngữ & Chế độ
                HStack(spacing: 2) {
                    Button {
                        activeOverlay = nil
                        webController.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(webController.canGoBack ? .white : .white.opacity(0.32))
                            .frame(width: 34, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!webController.canGoBack)
                    .accessibilityLabel("Quay lại")

                    Button {
                        activeOverlay = nil
                        webController.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(webController.canGoForward ? .white : .white.opacity(0.32))
                            .frame(width: 34, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!webController.canGoForward)
                    .accessibilityLabel("Tiến tới")

                    Button {
                        withAnimation(.easeOut(duration: 0.22)) {
                            settings.lockReaderBarsHidden.toggle()
                            activeOverlay = nil
                        }
                    } label: {
                        Image(systemName: settings.lockReaderBarsHidden ? "eye.fill" : "eye.slash.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(
                                settings.lockReaderBarsHidden
                                    ? Color(red: 0.58, green: 0.64, blue: 1.0)
                                    : .white
                            )
                            .frame(width: 36, height: 36)
                            .background(
                                Circle()
                                    .fill(settings.lockReaderBarsHidden ? Color.indigo.opacity(0.28) : Color.white.opacity(0.11))
                            )
                            .overlay {
                                Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        settings.lockReaderBarsHidden
                            ? "Hiện thanh"
                            : "Luôn ẩn 2 thanh header và thanh dưới để đọc truyện"
                    )

                    quickTranslationControlsMenu
                }
                .shadow(color: .black.opacity(glassTextShadowOpacity), radius: 1.5, y: 0.5)
                .padding(5)
                .background {
                    Color.clear
                        .adaptiveGlassCapsule(interactive: false, clear: useClearReaderGlass)
                        .allowsHitTesting(false)
                }

                Spacer(minLength: 6)

                // Nút ngắn tách riêng bên phải: Chạm để Dịch, Nhấn giữ để Dịch Full chương
                Menu {
                    Section("Dịch Full chương") {
                        Button {
                            startFullChapter(.fromTop)
                        } label: {
                            Label("Cuộn từ đầu chương", systemImage: "arrow.up.to.line")
                        }
                        Button {
                            startFullChapter(.fromCurrentPosition)
                        } label: {
                            Label("Cuộn từ vị trí hiện tại", systemImage: "arrow.down.circle")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isTranslatingViewport {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.82)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color(red: 0.58, green: 0.64, blue: 1.0))
                        }
                        Text(isTranslatingViewport ? "Đang dịch" : "Dịch")
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(glassTextShadowOpacity), radius: 1.5, y: 0.5)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .adaptiveGlassCapsule(interactive: true, clear: useClearReaderGlass)
                    .contentShape(Capsule())
                } primaryAction: {
                    translateViewportNow()
                }
                .disabled(isTranslatingViewport)
            }
            .opacity(readerGlassOpacity)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    private var quickTranslationControlsMenu: some View {
        Menu {
            Section("Ngôn ngữ truyện (OCR & Dịch)") {
                ForEach(OfflineLanguageOption.allCases) { lang in
                    Button {
                        settings.sourceLanguageOption = lang
                    } label: {
                        if settings.sourceLanguageOption == lang {
                            Label(lang.label, systemImage: "checkmark")
                        } else {
                            Text(lang.label)
                        }
                    }
                }
            }

            Section("Hiển thị bản dịch") {
                ForEach(TranslationQualityMode.allCases) { mode in
                    Button {
                        settings.qualityMode = mode
                    } label: {
                        if settings.qualityMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Label(mode.title, systemImage: mode.iconName)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: settings.qualityMode.iconName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(settings.qualityMode.accentColor)
                Text(settings.sourceLanguageOption.codeTag)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .shadow(color: .black.opacity(glassTextShadowOpacity), radius: 1.5, y: 0.5)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color.white.opacity(0.11), in: Capsule())
            .overlay {
                Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6)
            }
            .contentShape(Capsule())
        }
    }

    // MARK: - Translated Viewport Overlay

    private func translatedViewportOverlay(_ overlay: ViewportTranslateResult) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(isPeekingOriginal ? 0.0 : 0.01)
                .allowsHitTesting(false)

            Image(uiImage: overlay.image)
                .resizable()
                .frame(width: overlay.cropRect.width, height: overlay.cropRect.height)
                .position(x: overlay.cropRect.midX, y: overlay.cropRect.midY)
                .opacity(isPeekingOriginal ? 0.0 : 1.0)
                .animation(.easeOut(duration: 0.24), value: isPeekingOriginal)

            // Top summary badge -> tap to open text dialogue comparison
            VStack {
                HStack {
                    Button {
                        showDialogueSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.indigo)
                            Text("Đã dịch \(overlay.bubbleCount) khung · Xem chữ")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .adaptiveGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.leading, 14)
                .padding(.top, 10)

                Spacer()

                // Bottom Liquid Glass action bar
                AdaptiveGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        // Hold to peek original artwork
                        HStack(spacing: 5) {
                            Image(systemName: "eye")
                                .font(.system(size: 13))
                            Text("Giữ xem gốc")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .adaptiveGlassCapsule(interactive: true)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in isPeekingOriginal = true }
                                .onEnded { _ in isPeekingOriginal = false }
                        )

                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                activeOverlay = nil
                                isPeekingOriginal = false
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12.5, weight: .bold))
                                Text("Đóng · Lướt tiếp")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            translateViewportNow()
                        } label: {
                            Group {
                                if isTranslatingViewport {
                                    ProgressView().tint(.white).scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 15, weight: .semibold))
                                }
                            }
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .adaptiveGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(isTranslatingViewport)
                    }
                }
                .padding(.bottom, 18)
            }
        }
    }

    // MARK: - Full-Chapter Progress Overlay

    private var fullChapterProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()

            VStack(spacing: 14) {
                if case .failed(let msg) = fullChapter.phase {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text("Dịch Full Chương tạm dừng")
                        .font(.headline)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Đóng") {
                        fullChapter.clearError()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text("Dịch Full Chương")
                            .font(.headline.bold())
                        Spacer()
                    }

                    Text(fullChapter.phase.statusTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ProgressView(value: fullChapter.phase.fraction)
                        .tint(Color.indigo)

                    HStack(spacing: 10) {
                        Button {
                            fullChapter.cancel()
                        } label: {
                            Text("Hủy")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .adaptiveGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        if fullChapter.phase.isScrolling {
                            Button {
                                fullChapter.stopAndTranslateNow()
                            } label: {
                                Text("Dừng & dịch ngay")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22), interactive: false)
            .padding(24)
        }
    }

    private func errorToastBanner(_ message: String) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                Spacer()
                Button {
                    errorToast = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 16), interactive: false)
            .padding(.horizontal, 16)
            .padding(.bottom, 74)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Actions

    private func navigateToInput() {
        isUrlFocused = false
        activeOverlay = nil
        showStartPage = false
        webController.loadUrl(urlInput)
    }

    private func translateViewportNow() {
        guard !isTranslatingViewport else { return }
        isTranslatingViewport = true
        scanPreview = nil
        activeOverlay = nil
        isPeekingOriginal = false
        errorToast = nil

        Task {
            do {
                let res = try await webController.captureCleanViewportAndTranslate(
                    settings: settings,
                    onScanPreview: { payload in
                        scanPreview = payload
                    }
                )
                activeOverlay = res
                scanPreview = nil
                isTranslatingViewport = false
            } catch {
                scanPreview = nil
                isTranslatingViewport = false
                showToast(error.localizedDescription)
            }
        }
    }

    private func startFullChapter(_ mode: CaptureStartMode) {
        activeOverlay = nil
        scanPreview = nil
        errorToast = nil
        fullChapter.startFullChapter(
            webController: webController,
            settings: settings,
            startMode: mode
        )
    }

    private func showToast(_ text: String) {
        errorToast = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if errorToast == text {
                errorToast = nil
            }
        }
    }
}

// MARK: - Animated Amber Box Scan Preview

private struct ScanPreviewOverlayView: View {
    let preview: ScanPreviewPayload
    @State private var pulse: Bool = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(preview.normalizedBoxes.enumerated()), id: \.offset) { _, norm in
                let left = preview.cropRect.minX + max(0, norm.minX * preview.cropRect.width - 4)
                let top = preview.cropRect.minY + max(0, norm.minY * preview.cropRect.height - 2.5)
                let w = max(10, min(preview.cropRect.width, norm.width * preview.cropRect.width + 8))
                let h = max(10, min(preview.cropRect.height, norm.height * preview.cropRect.height + 5))

                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.orange.opacity(pulse ? 0.14 : 0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.orange.opacity(pulse ? 0.95 : 0.65), lineWidth: 1.5)
                    }
                    .frame(width: w, height: h)
                    .position(x: left + w * 0.5, y: top + h * 0.5)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

private struct DialoguePairsSheetView: View {
    let pairs: [TranslatedBubblePair]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Khung #\(idx + 1)")
                            .font(.caption.bold())
                            .foregroundStyle(Color.indigo)
                        Text(pair.original)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(pair.translated)
                            .font(.body.weight(.semibold))
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Thoại đã nhận diện (\(pairs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview("Trang chủ Trình duyệt") {
    @Previewable @State var isImmersive = false
    BrowserView(
        settings: .shared,
        webController: MangaWebViewController(),
        fullChapter: FullChapterTranslator(),
        isBrowserImmersive: $isImmersive,
        onOpenBookmarks: {},
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}

#Preview("Đang đọc truyện") {
    @Previewable @State var isImmersive = true
    let controller: MangaWebViewController = {
        let c = MangaWebViewController()
        c.currentUrl = "https://rawkuma.net/chapter-12/"
        return c
    }()
    BrowserView(
        settings: .shared,
        webController: controller,
        fullChapter: FullChapterTranslator(),
        isBrowserImmersive: $isImmersive,
        onOpenBookmarks: {},
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}

#Preview("Đang dịch toàn chương") {
    @Previewable @State var isImmersive = false
    let translator: FullChapterTranslator = {
        let t = FullChapterTranslator()
        t.phase = .translating(batchDone: 2, batchTotal: 5)
        return t
    }()
    BrowserView(
        settings: .shared,
        webController: MangaWebViewController(),
        fullChapter: translator,
        isBrowserImmersive: $isImmersive,
        onOpenBookmarks: {},
        onOpenSettings: {}
    )
    .preferredColorScheme(.dark)
}
