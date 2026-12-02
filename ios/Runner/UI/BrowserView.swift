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
    @State private var viewMode: BrowserViewMode = .webPage
    @State private var showStartPage: Bool = true

    @State private var isTranslatingViewport: Bool = false
    @State private var scanPreview: ScanPreviewPayload?
    @State private var activeOverlay: ViewportTranslateResult?
    @State private var isPeekingOriginal: Bool = false
    @State private var errorToast: String?
    @State private var showDialogueSheet: Bool = false
    @State private var showAdBlockSheet: Bool = false
    @State private var showExtractedSheet: Bool = false
    @State private var isFloatingPillCollapsed: Bool = false
    @State private var fetchedReaderImages: [String: UIImage] = [:]
    @State private var cleanReaderAutoImmersive: Bool = false
    @State private var cleanScrollAccum: CGFloat = 0

    private var hasLoadedPage: Bool {
        !webController.currentUrl.isEmpty && !showStartPage
    }

    private var barsHidden: Bool {
        guard hasLoadedPage else { return false }
        return settings.lockReaderBarsHidden || webController.isAutoImmersive || cleanReaderAutoImmersive
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea()

            // Main content surface (fills 100% height when bars are hidden)
            VStack(spacing: 0) {
                if !barsHidden {
                    topHeaderBars
                }

                contentSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Fullscreen floating pill when bars are locked/hidden
            if barsHidden && activeOverlay == nil && !fullChapter.phase.isBusy {
                fullscreenFloatingControls
            }

            // Standard floating translate FAB when headers are visible
            if hasLoadedPage && !barsHidden && activeOverlay == nil && !fullChapter.phase.isBusy {
                standardFloatingActionButtons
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
            isBrowserImmersive = barsHidden
        }
        .onChange(of: webController.currentUrl) { _, newUrl in
            if !newUrl.isEmpty {
                showStartPage = false
                if !isUrlFocused {
                    urlInput = newUrl
                }
            }
        }
        .onChange(of: barsHidden) { _, hidden in
            isBrowserImmersive = hidden
        }
        .onChange(of: hasLoadedPage) { _, _ in
            isBrowserImmersive = barsHidden
        }
        .sheet(isPresented: $showAdBlockSheet) {
            AdBlockSheetView(
                settings: settings,
                currentDomain: URL(string: webController.currentUrl)?.host ?? "trang web",
                blockedCount: webController.blockedCount,
                onConfigChanged: { webController.syncConfigFromStore() }
            )
        }
        .sheet(isPresented: $showExtractedSheet) {
            ExtractedImagesSheetView(
                images: webController.extractedImages,
                onOpenCleanReader: {
                    viewMode = .extractedCenterOnly
                    activeOverlay = nil
                    prefetchExtractedImages()
                },
                onRescan: {
                    webController.rescanImages()
                }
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
                .opacity(hasLoadedPage && viewMode == .webPage ? 1 : 0)
                .allowsHitTesting(hasLoadedPage && viewMode == .webPage)

            if !hasLoadedPage {
                startPageView
            } else if viewMode == .extractedCenterOnly {
                cleanExtractedReaderView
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

                    if hasLoadedPage {
                        Button {
                            withAnimation(.easeOut(duration: 0.22)) {
                                settings.lockReaderBarsHidden.toggle()
                                activeOverlay = nil
                            }
                        } label: {
                            Image(systemName: settings.lockReaderBarsHidden ? "eye" : "eye.slash")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(settings.lockReaderBarsHidden ? Color.indigo : Color.primary)
                                .frame(width: 36, height: 36)
                                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 12), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Luôn ẩn 2 thanh header và thanh dưới để đọc truyện")
                    }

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

            if hasLoadedPage {
                // Header 2: Nav back/forward + View Mode + Dịch Full + Extracted badge
                AdaptiveGlassContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            activeOverlay = nil
                            webController.goBack()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(webController.canGoBack ? .primary : .quaternary)
                                .frame(width: 30, height: 28)
                                .adaptiveGlassCapsule(interactive: webController.canGoBack)
                        }
                        .buttonStyle(.plain)
                        .disabled(!webController.canGoBack)

                        Button {
                            activeOverlay = nil
                            webController.goForward()
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(webController.canGoForward ? .primary : .quaternary)
                                .frame(width: 30, height: 28)
                                .adaptiveGlassCapsule(interactive: webController.canGoForward)
                        }
                        .buttonStyle(.plain)
                        .disabled(!webController.canGoForward)

                        modePill(
                            title: "Trang web",
                            icon: "globe",
                            selected: viewMode == .webPage
                        ) {
                            viewMode = .webPage
                            activeOverlay = nil
                        }

                        modePill(
                            title: "Ảnh giữa",
                            icon: "crop",
                            selected: viewMode == .extractedCenterOnly
                        ) {
                            viewMode = .extractedCenterOnly
                            activeOverlay = nil
                            webController.rescanImages()
                            prefetchExtractedImages()
                        }

                        Spacer(minLength: 4)

                        // Full-chapter scroll & stitch translate menu
                        Menu {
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
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text("Dịch Full")
                                    .font(.system(size: 11.5, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                        }

                        Button {
                            showExtractedSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.system(size: 11))
                                Text("\(webController.extractedImages.count)")
                                    .font(.system(size: 11.5, weight: .bold))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .adaptiveGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)

                if webController.estimatedProgress > 0.01 && webController.estimatedProgress < 0.99 {
                    ProgressView(value: webController.estimatedProgress)
                        .tint(Color.indigo)
                        .scaleEffect(y: 0.5)
                        .padding(.horizontal, 12)
                }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial.opacity(0.65))
    }

    private func modePill(title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .bold : .medium))
            }
            .foregroundStyle(selected ? .white : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .adaptiveGlassCapsule(tint: selected ? Color.indigo : nil, interactive: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Start Page

    private var startPageView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Đọc & Dịch Truyện Tranh")
                        .font(.title2.bold())
                    Text("Nhận diện manga Nhật bằng Manga-OCR / Apple Vision, xoá thoại AI & dịch tự nhiên.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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

    // MARK: - Extracted Center Images Vertical Reader

    private var cleanExtractedReaderView: some View {
        Group {
            if webController.extractedImages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Chưa lọc được ảnh truyện ở giữa")
                        .font(.headline)
                    Text("Hãy mở đúng trang đọc chương truyện hoặc cuộn xuống trong tab \"Trang web\" rồi bấm Quét lại.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        webController.rescanImages()
                        viewMode = .webPage
                    } label: {
                        Label("Quay lại Trang web", systemImage: "globe")
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(webController.extractedImages) { item in
                            if let img = fetchedReaderImages[item.id] {
                                Image(uiImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                            } else {
                                Color.white.opacity(0.04)
                                    .frame(height: 240)
                                    .overlay { ProgressView() }
                                    .task(id: item.id) {
                                        if let data = try? await webController.fetchImageData(url: item.url),
                                           let uiImg = UIImage(data: data) {
                                            fetchedReaderImages[item.id] = uiImg
                                        }
                                    }
                            }
                        }
                    }
                    .padding(.bottom, 96)
                }
            }
        }
    }

    // MARK: - Floating Controls (Standard vs Fullscreen Lock Pill)

    private var standardFloatingActionButtons: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                AdaptiveGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Menu {
                            Button {
                                startFullChapter(.fromTop)
                            } label: {
                                Label("Dịch Full (Từ đầu chương)", systemImage: "arrow.up.to.line")
                            }
                            Button {
                                startFullChapter(.fromCurrentPosition)
                            } label: {
                                Label("Dịch Full (Từ vị trí này)", systemImage: "arrow.down.circle")
                            }
                        } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .adaptiveGlassCapsule(interactive: true)
                        }

                        Button {
                            translateViewportNow()
                        } label: {
                            HStack(spacing: 6) {
                                if isTranslatingViewport {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.85)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 15, weight: .bold))
                                }
                                Text(isTranslatingViewport ? "Đang chụp & dịch..." : "Dịch đoạn này")
                                    .font(.system(size: 14, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(isTranslatingViewport)
                    }
                }
                .padding(.trailing, 14)
                .padding(.bottom, 16)
            }
        }
    }

    private var fullscreenFloatingControls: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                AdaptiveGlassContainer(spacing: 8) {
                    if isFloatingPillCollapsed {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                isFloatingPillCollapsed = false
                            }
                        } label: {
                            Image(systemName: "sparkles")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        HStack(spacing: 6) {
                            Button {
                                translateViewportNow()
                            } label: {
                                HStack(spacing: 5) {
                                    if isTranslatingViewport {
                                        ProgressView().tint(.white).scaleEffect(0.8)
                                    } else {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 13.5, weight: .bold))
                                    }
                                    Text(isTranslatingViewport ? "Đang dịch" : "Dịch")
                                        .font(.system(size: 13, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .adaptiveGlassCapsule(tint: Color.indigo, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(isTranslatingViewport)

                            Menu {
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
                            } label: {
                                Text("Full")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .frame(height: 36)
                                    .adaptiveGlassCapsule(interactive: true)
                            }

                            Button {
                                withAnimation(.easeOut(duration: 0.22)) {
                                    settings.lockReaderBarsHidden = false
                                    webController.isAutoImmersive = false
                                    cleanReaderAutoImmersive = false
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "eye.fill")
                                        .font(.system(size: 12))
                                    Text("Hiện thanh")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                                .adaptiveGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)

                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    isFloatingPillCollapsed = true
                                }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 36)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(5)
                        .adaptiveGlassCapsule(interactive: false)
                    }
                }
                .padding(.trailing, 14)
                .padding(.bottom, 18)
            }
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

    private func prefetchExtractedImages() {
        for item in webController.extractedImages where fetchedReaderImages[item.id] == nil {
            Task {
                if let data = try? await webController.fetchImageData(url: item.url),
                   let uiImg = UIImage(data: data) {
                    fetchedReaderImages[item.id] = uiImg
                }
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
