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
    @State private var urlSelection: TextSelection?
    @FocusState private var isUrlFocused: Bool
    @State private var showStartPage: Bool = true

    @State private var isTranslatingViewport: Bool = false
    @State private var scanPreview: ScanPreviewPayload?
    @State private var activeOverlay: ViewportTranslateResult?
    @State private var isPeekingOriginal: Bool = false
    @State private var errorToast: String?
    @State private var showDialogueSheet: Bool = false
    @State private var showAdBlockSheet: Bool = false
    @State private var showAddSiteSheet: Bool = false
    @State private var newSiteName: String = ""
    @State private var newSiteUrl: String = ""
    #if DEBUG
    @State private var appliedDebugUrl: Bool = false
    #endif

    private var hasLoadedPage: Bool {
        !webController.currentUrl.isEmpty && !showStartPage
    }

    private var barsHidden: Bool {
        hasLoadedPage && settings.lockReaderBarsHidden
    }

    var body: some View {
        ZStack(alignment: .top) {
            settings.appTheme.backgroundGradient.ignoresSafeArea()

            // Main content surface (fills 100% height when header is hidden)
            VStack(spacing: 0) {
                if !barsHidden {
                    topHeaderBars
                }

                contentSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: hasLoadedPage ? .bottom : [])
            }

            // Fixed bottom Liquid Glass toolbar (long nav/controls capsule + detached Dịch pill)
            if hasLoadedPage && activeOverlay == nil && !fullChapter.phase.isBusy {
                readerFloatingToolbar
            }

            // Live error toast
            if let errorToast {
                errorToastBanner(errorToast)
            }

            // Full-chapter / Live preparation HUD
            if !fullChapter.presentReader {
                switch fullChapter.phase {
                case .idle, .completed:
                    EmptyView()
                default:
                    fullChapterProgressOverlay
                }
            }
        }
        .onAppear {
            #if DEBUG
            if !appliedDebugUrl {
                appliedDebugUrl = true
                if let debugUrl = UserDefaults.standard.string(forKey: "tt_debug_initial_url"),
                   !debugUrl.isEmpty {
                    urlSelection = nil
                    urlInput = debugUrl
                    showStartPage = false
                    webController.loadUrl(debugUrl)
                }
                if UserDefaults.standard.bool(forKey: "tt_debug_focus_url") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        isUrlFocused = true
                    }
                }
                if UserDefaults.standard.bool(forKey: "tt_debug_open_adblock") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        showAdBlockSheet = true
                    }
                }
                if UserDefaults.standard.bool(forKey: "tt_debug_open_reader") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        fullChapter.loadPreviewSessionForDebug()
                    }
                }
            }
            #endif
            if !webController.currentUrl.isEmpty {
                showStartPage = false
                urlSelection = nil
                urlInput = webController.currentUrl
            }
            isBrowserImmersive = hasLoadedPage
        }
        .onChange(of: isUrlFocused) { _, focused in
            if focused {
                guard !urlInput.isEmpty else { return }
                DispatchQueue.main.async {
                    guard isUrlFocused, !urlInput.isEmpty else { return }
                    urlSelection = TextSelection(range: urlInput.startIndex..<urlInput.endIndex)
                }
            } else {
                urlSelection = nil
            }
        }
        .onChange(of: webController.currentUrl) { _, newUrl in
            if !newUrl.isEmpty {
                showStartPage = false
                if !isUrlFocused {
                    urlSelection = nil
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
        .sheet(isPresented: $showAddSiteSheet) {
            let theme = settings.appTheme
            NavigationStack {
                ZStack {
                    theme.backgroundGradient.ignoresSafeArea()
                    Form {
                        Section("Thông tin trang truyện") {
                            TextField("Link trang web (vd: nettruyen.com)", text: $newSiteUrl)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Tên hiển thị (để trống sẽ tự lấy)", text: $newSiteName)
                        }
                        .listRowBackground(theme.cardBackground)
                    }
                    .scrollContentBackground(.hidden)
                }
                .navigationTitle("Thêm nguồn truyện")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Hủy") { showAddSiteSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Thêm") {
                            settings.addQuickSite(name: newSiteName, rawUrl: newSiteUrl)
                            showAddSiteSheet = false
                        }
                        .disabled(newSiteUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .fullScreenCover(isPresented: $fullChapter.presentReader) {
            FullChapterReaderView(
                translator: fullChapter,
                chapterTitle: webController.pageTitle.isEmpty ? "Chương đã dịch" : webController.pageTitle,
                onClose: {
                    fullChapter.closeReader()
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

            if isUrlFocused {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissKeyboard()
                    }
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
        let theme = settings.appTheme
        return VStack(spacing: 6) {
            // Header 1: Home, URL Capsule + AdBlock, Lock/Hide Bars Button, Settings
            AdaptiveGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        dismissKeyboard()
                        settings.lockReaderBarsHidden = false
                        activeOverlay = nil
                        showStartPage.toggle()
                    } label: {
                        Image(systemName: "house.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showStartPage ? "Quay lại trang web" : "Trang chủ trình duyệt")

                    // URL Bar + AdBlock Shield
                    HStack(spacing: 6) {
                        let activeHost = hasLoadedPage ? (URL(string: webController.currentUrl)?.host ?? "") : ""
                        let siteAdsOn = settings.isAdBlockEnabled(for: activeHost)
                        let sitePopupOn = settings.isPopupBlockEnabled(for: activeHost)
                        let anyShieldOn = siteAdsOn || sitePopupOn
                        let shieldColor: Color = siteAdsOn ? .green : (sitePopupOn ? theme.accentColor : .secondary)

                        Button {
                            dismissKeyboard()
                            showAdBlockSheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: anyShieldOn ? "shield.lefthalf.filled" : "shield.slash")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(shieldColor)
                                if anyShieldOn && webController.blockedCount > 0 {
                                    Text("\(webController.blockedCount)")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(shieldColor.opacity(0.9))
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                (anyShieldOn ? shieldColor.opacity(0.18) : theme.recessedFill),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)

                        TextField("Nhập link web truyện...", text: $urlInput, selection: $urlSelection)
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
                                urlSelection = nil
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
                                .foregroundStyle((hasLoadedPage && !isUrlFocused) ? Color.primary : theme.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 36)
                    .adaptiveGlassCapsule(interactive: false)

                    Button {
                        dismissKeyboard()
                        onOpenSettings()
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)

            if hasLoadedPage && webController.estimatedProgress > 0.01 && webController.estimatedProgress < 0.99 {
                ProgressView(value: webController.estimatedProgress)
                    .tint(theme.accentColor)
                    .scaleEffect(y: 0.5)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(hasLoadedPage ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.clear))
    }

    // MARK: - Start Page

    private var startPageView: some View {
        let theme = settings.appTheme
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Đọc & Dịch Truyện Tranh")
                    .font(.title2.bold())
                    .padding(.top, 4)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Nguồn truyện")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if settings.quickSites.isEmpty {
                            Button("Khôi phục") {
                                withAnimation {
                                    settings.resetQuickSitesToDefault()
                                }
                            }
                            .font(.caption.bold())
                        } else {
                            Text("Nhấn giữ để xóa")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
                    themedStartCard {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(settings.quickSites) { site in
                                Button {
                                    dismissKeyboard()
                                    urlSelection = nil
                                    urlInput = site.url
                                    showStartPage = false
                                    webController.loadUrl(site.url)
                                } label: {
                                    VStack(spacing: 7) {
                                        ZStack {
                                            Circle()
                                                .fill(theme.recessedFill)
                                                .frame(width: 52, height: 52)

                                            if let favUrl = faviconUrl(for: site.url) {
                                                AsyncImage(url: favUrl) { phase in
                                                    switch phase {
                                                    case .success(let img):
                                                        img
                                                            .resizable()
                                                            .scaledToFit()
                                                            .frame(width: 28, height: 28)
                                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                                    default:
                                                        shortcutMonogram(site)
                                                    }
                                                }
                                            } else {
                                                shortcutMonogram(site)
                                            }
                                        }

                                        Text(site.name)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                            .frame(height: 28, alignment: .top)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        dismissKeyboard()
                                        urlSelection = nil
                                        urlInput = site.url
                                        showStartPage = false
                                        webController.loadUrl(site.url)
                                    } label: {
                                        Label("Mở trang", systemImage: "safari")
                                    }
                                    Button(role: .destructive) {
                                        withAnimation {
                                            settings.removeQuickSite(id: site.id)
                                        }
                                    } label: {
                                        Label("Xóa lối tắt", systemImage: "trash")
                                    }
                                }
                            }

                            Button {
                                dismissKeyboard()
                                newSiteName = ""
                                newSiteUrl = ""
                                showAddSiteSheet = true
                            } label: {
                                VStack(spacing: 7) {
                                    Circle()
                                        .fill(theme.recessedFill)
                                        .frame(width: 52, height: 52)
                                        .overlay {
                                            Circle()
                                                .strokeBorder(theme.dashedBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                        }
                                        .overlay {
                                            Image(systemName: "plus")
                                                .font(.system(size: 20, weight: .semibold))
                                                .foregroundStyle(theme.accentColor)
                                        }

                                    Text("Thêm")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .frame(height: 28, alignment: .top)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 90)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private func themedStartCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let theme = settings.appTheme
        if theme.isDark {
            content()
                .padding(14)
                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22), interactive: false)
        } else {
            content()
                .padding(14)
                .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(theme.cardBorder, lineWidth: 1)
                }
                .shadow(color: theme.cardShadowColor, radius: 14, y: 5)
        }
    }

    private func shortcutMonogram(_ site: SitePreset) -> some View {
        Circle()
            .fill(site.accentColor.opacity(0.22))
            .frame(width: 34, height: 34)
            .overlay {
                Text(String(site.name.prefix(1)).uppercased())
                    .font(.subheadline.bold())
                    .foregroundStyle(site.accentColor)
            }
    }

    private func faviconUrl(for rawUrl: String) -> URL? {
        guard let host = URL(string: rawUrl)?.host, !host.isEmpty else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=128")
    }

    // MARK: - Fixed Bottom Liquid Glass Controls

    private var readerGlassOpacity: Double {
        isTranslatingViewport ? 1.0 : settings.floatingGlassOpacity
    }

    private var useClearReaderGlass: Bool {
        settings.floatingGlassClear
    }

    private var glassTextShadowOpacity: Double {
        (settings.appTheme.isDark && useClearReaderGlass) ? 0.45 : 0.0
    }

    private var readerFloatingToolbar: some View {
        let theme = settings.appTheme
        let pillTint = theme.floatingGlassTint(clear: useClearReaderGlass)
        return VStack {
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
                            .foregroundStyle(webController.canGoBack ? theme.floatingForeground : theme.floatingDisabledForeground)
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
                            .foregroundStyle(webController.canGoForward ? theme.floatingForeground : theme.floatingDisabledForeground)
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
                                    ? theme.floatingActiveAccent
                                    : theme.floatingForeground
                            )
                            .frame(width: 36, height: 36)
                            .background(
                                Circle()
                                    .fill(settings.lockReaderBarsHidden ? theme.accentColor.opacity(0.20) : theme.floatingChipFill)
                            )
                            .overlay {
                                Circle().stroke(theme.floatingChipStroke, lineWidth: 0.6)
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
                .adaptiveGlassCapsule(tint: pillTint, interactive: false, clear: useClearReaderGlass)

                Spacer(minLength: 6)

                // Nút ngắn tách riêng bên phải: Chạm để Dịch, Nhấn giữ để chọn Dịch Live hoặc Dịch Full chương
                Menu {
                    Section("Dịch Live · Đọc ngay") {
                        Button {
                            startLiveChapter(layout: .scroll, startMode: .fromTop)
                        } label: {
                            Label("Cuộn đọc ngay", systemImage: "bolt.fill")
                        }
                        Button {
                            startLiveChapter(layout: .scroll, startMode: .fromCurrentPosition)
                        } label: {
                            Label("Từ vị trí đang xem", systemImage: "play.circle")
                        }
                        Button {
                            startLiveChapter(layout: .pagedRTL, startMode: .fromTop)
                        } label: {
                            Label("Lật trang (Manga)", systemImage: "book.pages")
                        }
                    }

                    Section("Dịch Full · Giữ trọn mạch") {
                        Button {
                            startFullChapter(.fromTop)
                        } label: {
                            Label("Toàn chương (từ đầu)", systemImage: "arrow.up.to.line")
                        }
                        Button {
                            startFullChapter(.fromCurrentPosition)
                        } label: {
                            Label("Từ vị trí hiện tại", systemImage: "arrow.down.circle")
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isTranslatingViewport {
                            ProgressView()
                                .tint(theme.floatingForeground)
                                .scaleEffect(0.82)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(theme.floatingActiveAccent)
                        }
                        Text(isTranslatingViewport ? "Đang dịch" : "Dịch")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(theme.floatingForeground)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .shadow(color: .black.opacity(glassTextShadowOpacity), radius: 1.5, y: 0.5)
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .adaptiveGlassCapsule(tint: pillTint, interactive: true, clear: useClearReaderGlass)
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
        let theme = settings.appTheme
        return Menu {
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
                    .foregroundStyle(settings.qualityMode == .advanced ? theme.accentColor : settings.qualityMode.accentColor)
                Text(settings.sourceLanguageOption.codeTag)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(theme.floatingForeground)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .shadow(color: .black.opacity(glassTextShadowOpacity), radius: 1.5, y: 0.5)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(theme.floatingChipFill, in: Capsule())
            .overlay {
                Capsule().stroke(theme.floatingChipStroke, lineWidth: 0.6)
            }
            .contentShape(Capsule())
        }
    }

    // MARK: - Translated Viewport Overlay

    private func translatedViewportOverlay(_ overlay: ViewportTranslateResult) -> some View {
        let theme = settings.appTheme
        let overlayGlassTint = theme.floatingGlassTint(clear: false)
        return ZStack(alignment: .topLeading) {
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
                                .foregroundStyle(theme.accentColor)
                            Text("Đã dịch \(overlay.bubbleCount) khung · Xem chữ")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.floatingForeground)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .adaptiveGlassCapsule(tint: overlayGlassTint, interactive: true)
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
                        .foregroundStyle(theme.floatingForeground)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .adaptiveGlassCapsule(tint: overlayGlassTint, interactive: true)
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
                            .adaptiveGlassCapsule(tint: theme.accentColor, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            translateViewportNow()
                        } label: {
                            Group {
                                if isTranslatingViewport {
                                    ProgressView().tint(theme.floatingForeground).scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 15, weight: .semibold))
                                }
                            }
                            .foregroundStyle(theme.floatingForeground)
                            .frame(width: 42, height: 42)
                            .adaptiveGlassCapsule(tint: overlayGlassTint, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(isTranslatingViewport)
                    }
                }
                .padding(.bottom, 34)
            }
        }
    }

    // MARK: - Full-Chapter / Live Progress Overlay

    private var fullChapterProgressOverlay: some View {
        let theme = settings.appTheme
        let hudTint = theme.floatingGlassTint(clear: false)
        return ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()

            VStack(spacing: 14) {
                if case .liveUnsupported(let msg) = fullChapter.phase {
                    Image(systemName: "bolt.slash.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text("Không hỗ trợ Dịch Live ở trang này")
                        .font(.headline)
                        .foregroundStyle(theme.floatingForeground)
                        .multilineTextAlignment(.center)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 10) {
                        Button {
                            fullChapter.clearError()
                        } label: {
                            Text("Đóng")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.floatingForeground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .adaptiveGlassCapsule(tint: hudTint, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button {
                            let mode = fullChapter.lastStartMode
                            fullChapter.clearError()
                            startFullChapter(mode)
                        } label: {
                            Text("Chuyển sang Dịch Full")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .adaptiveGlassCapsule(tint: theme.accentColor, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                } else if case .failed(let msg) = fullChapter.phase {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.orange)
                    Text(fullChapter.translationMode == .live ? "Dịch Live tạm dừng" : "Dịch Full Chương tạm dừng")
                        .font(.headline)
                        .foregroundStyle(theme.floatingForeground)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Đóng") {
                        fullChapter.clearError()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .adaptiveGlassCapsule(tint: theme.accentColor, interactive: true)
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(theme.accentColor)
                        Text(fullChapter.translationMode == .live ? "Đang chuẩn bị Dịch Live" : "Dịch Full Chương")
                            .font(.headline.bold())
                            .foregroundStyle(theme.floatingForeground)
                        Spacer()
                    }

                    Text(fullChapter.phase.statusTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ProgressView(value: fullChapter.phase.fraction)
                        .tint(theme.accentColor)

                    HStack(spacing: 10) {
                        Button {
                            fullChapter.cancel()
                        } label: {
                            Text("Hủy")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.floatingForeground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .adaptiveGlassCapsule(tint: hudTint, interactive: true)
                        }
                        .buttonStyle(.plain)

                        if fullChapter.phase.canStopEarly {
                            Button {
                                fullChapter.stopAndTranslateNow()
                            } label: {
                                Text("Dừng & dịch ngay")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .adaptiveGlassCapsule(tint: theme.accentColor, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22), tint: hudTint, interactive: false)
            .padding(24)
        }
    }

    private func errorToastBanner(_ message: String) -> some View {
        let theme = settings.appTheme
        let toastTint = theme.floatingGlassTint(clear: false)
        return VStack {
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.floatingForeground)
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
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 16), tint: toastTint, interactive: false)
            .padding(.horizontal, 16)
            .padding(.bottom, 74)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Actions

    private func dismissKeyboard() {
        isUrlFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func navigateToInput() {
        dismissKeyboard()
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

    private func startLiveChapter(layout: ChapterReadingLayout, startMode: CaptureStartMode) {
        activeOverlay = nil
        scanPreview = nil
        errorToast = nil
        fullChapter.startLiveChapter(
            webController: webController,
            settings: settings,
            layout: layout,
            startMode: startMode
        )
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
        let theme = AppSettingsStore.shared.appTheme
        NavigationStack {
            ZStack {
                theme.backgroundGradient.ignoresSafeArea()
                List {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Khung #\(idx + 1)")
                                .font(.caption.bold())
                                .foregroundStyle(theme.accentColor)
                            Text(pair.original)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(pair.translated)
                                .font(.body.weight(.semibold))
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(theme.cardBackground)
                    }
                }
                .scrollContentBackground(.hidden)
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
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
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
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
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
    .preferredColorScheme(AppSettingsStore.shared.appTheme.colorScheme)
}
