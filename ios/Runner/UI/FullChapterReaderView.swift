import QuartzCore
import SwiftUI
import UIKit

private enum AutoScrollSpeed: Double, CaseIterable, Identifiable {
    case slow = 36
    case normal = 64
    case fast = 104

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .slow: return "1×"
        case .normal: return "1.5×"
        case .fast: return "2×"
        }
    }

    var next: AutoScrollSpeed {
        switch self {
        case .slow: return .normal
        case .normal: return .fast
        case .fast: return .slow
        }
    }
}

private struct ScrollGeoSnapshot: Equatable {
    var offsetY: CGFloat = 0
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
}

struct FullChapterReaderView: View {
    @Bindable var translator: FullChapterTranslator
    let chapterTitle: String
    let onClose: () -> Void

    @State private var showChrome: Bool = true
    @State private var showOriginal: Bool = false
    @State private var showTranscriptSheet: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var saveToast: String?
    @State private var isSavingToPhotos: Bool = false

    @State private var scrollPos = ScrollPosition(edge: .top)
    @State private var scrollGeo = ScrollGeoSnapshot()
    @State private var isAutoScrolling: Bool = false
    @State private var autoScrollSpeed: AutoScrollSpeed = .normal
    @State private var selectedPagedTileId: UUID? = nil

    private let darkGlassTint = Color(red: 0.10, green: 0.11, blue: 0.16).opacity(0.84)

    private var theme: AppThemeOption {
        AppSettingsStore.shared.appTheme
    }

    private var totalBubbles: Int {
        translator.totalBubbles
    }

    private var currentLogicalTilePosition: Int {
        if translator.readingLayout == .scroll {
            return 0
        }
        if let selId = selectedPagedTileId,
           let idx = translator.tiles.firstIndex(where: { $0.id == selId }) {
            return idx
        }
        return 0
    }

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.07)
                .ignoresSafeArea()

            readerCanvas
                .gesture(
                    MagnifyGesture()
                        .onChanged { val in
                            zoomScale = max(1.0, min(3.2, lastZoomScale * val.magnification))
                        }
                        .onEnded { _ in
                            lastZoomScale = zoomScale
                        }
                )
                .onTapGesture {
                    if isAutoScrolling {
                        isAutoScrolling = false
                    }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showChrome.toggle()
                    }
                }

            if showChrome {
                VStack {
                    topBar
                    Spacer()

                    if translator.readingLayout != .scroll && !translator.tiles.isEmpty {
                        Text("\(currentLogicalTilePosition + 1) / \(translator.tiles.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .adaptiveGlassCapsule(tint: darkGlassTint, interactive: false)
                            .padding(.bottom, 6)
                    }

                    if translator.failedTileCount > 0 {
                        failedRetryBanner
                            .padding(.bottom, 6)
                    }

                    bottomBar
                }
                .transition(.opacity)
            }

            if let saveToast {
                VStack {
                    Spacer()
                    Text(saveToast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .adaptiveGlassCapsule(tint: darkGlassTint, interactive: false)
                        .padding(.bottom, 90)
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if selectedPagedTileId == nil {
                selectedPagedTileId = translator.tiles.first?.id
            }
            translator.prefetchAround(0)
        }
        .onDisappear {
            isAutoScrolling = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: translator.tiles.count) { _, newCount in
            if newCount > 0 && selectedPagedTileId == nil {
                selectedPagedTileId = translator.tiles.first?.id
            }
        }
        .onChange(of: translator.readingLayout) { _, newLayout in
            if newLayout != .scroll {
                isAutoScrolling = false
                if selectedPagedTileId == nil {
                    selectedPagedTileId = translator.tiles.first?.id
                }
            }
        }
        .task(id: isAutoScrolling) {
            guard isAutoScrolling else { return }
            var lastTick = CACurrentMediaTime()
            while !Task.isCancelled && isAutoScrolling {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled || !isAutoScrolling { break }
                let now = CACurrentMediaTime()
                let dt = min(0.05, max(0.004, now - lastTick))
                lastTick = now

                let maxY = max(0, scrollGeo.contentHeight - scrollGeo.viewportHeight)
                guard maxY > 4 else { continue }
                if scrollGeo.offsetY >= maxY - 2 {
                    isAutoScrolling = false
                    break
                }
                let nextY = min(maxY, scrollGeo.offsetY + CGFloat(autoScrollSpeed.rawValue) * CGFloat(dt))
                scrollPos.scrollTo(y: nextY)
            }
        }
        .sheet(isPresented: $showTranscriptSheet) {
            TranscriptSheetView(translator: translator, accentColor: theme.accentColor)
        }
    }

    // MARK: - Reader Canvas (Scroll / Paged)

    @ViewBuilder
    private var readerCanvas: some View {
        if translator.readingLayout == .scroll {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(translator.tiles) { tile in
                        ChapterTileCell(
                            tile: tile,
                            translator: translator,
                            showOriginal: showOriginal,
                            accentColor: theme.accentColor
                        )
                        .onAppear {
                            translator.updateReadingIndex(tile.index)
                        }
                    }

                    if !translator.downloadCompleted && translator.translationMode == .live {
                        HStack(spacing: 8) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.85)
                            Text("Đang tải thêm trang (\(translator.downloadedMediaCount)/\(max(1, translator.totalMediaCount)))...")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }
                .scaleEffect(zoomScale)
            }
            .scrollPosition($scrollPos)
            .onScrollGeometryChange(for: ScrollGeoSnapshot.self) { geo in
                ScrollGeoSnapshot(
                    offsetY: geo.contentOffset.y + geo.contentInsets.top,
                    contentHeight: geo.contentSize.height,
                    viewportHeight: geo.containerSize.height
                )
            } action: { _, newVal in
                scrollGeo = newVal
            }
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting && isAutoScrolling {
                    isAutoScrolling = false
                }
            }
        } else {
            let orderedTiles = (translator.readingLayout == .pagedRTL)
                ? Array(translator.tiles.reversed())
                : translator.tiles

            TabView(selection: $selectedPagedTileId) {
                ForEach(orderedTiles) { tile in
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        ChapterTileCell(
                            tile: tile,
                            translator: translator,
                            showOriginal: showOriginal,
                            accentColor: theme.accentColor
                        )
                        .containerRelativeFrame(.horizontal)
                        .scaleEffect(zoomScale)
                    }
                    .tag(Optional(tile.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: selectedPagedTileId) { _, newId in
                if let newId, let idx = translator.tiles.firstIndex(where: { $0.id == newId }) {
                    translator.updateReadingIndex(idx)
                }
            }
        }
    }

    // MARK: - Top Floating Chrome

    private var topBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .adaptiveGlassCapsule(tint: darkGlassTint, interactive: true)
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    if translator.translationMode == .live &&
                        (!translator.downloadCompleted || translator.translatedTileCount < translator.tiles.count) {
                        ProgressView()
                            .tint(theme.accentColor)
                            .scaleEffect(0.72)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(chapterTitle)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(statusSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .adaptiveGlassCapsule(tint: darkGlassTint, interactive: false)

                Spacer(minLength: 4)

                // Layout mode switcher (Cuộn dọc / Lật Trái->Phải / Lật Phải->Trái)
                Menu {
                    Section("Kiểu đọc") {
                        ForEach(ChapterReadingLayout.allCases) { mode in
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    translator.readingLayout = mode
                                }
                            } label: {
                                if translator.readingLayout == mode {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Label(mode.title, systemImage: mode.iconName)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: translator.readingLayout.iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .adaptiveGlassCapsule(tint: darkGlassTint, interactive: true)
                }

                // Save translated tiles to Photos
                Button {
                    saveAllTilesToPhotos()
                } label: {
                    Group {
                        if isSavingToPhotos {
                            ProgressView().tint(.white).scaleEffect(0.78)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 14.5, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .adaptiveGlassCapsule(tint: darkGlassTint, interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(isSavingToPhotos)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
    }

    private var statusSubtitle: String {
        if translator.translationMode == .live {
            let done = translator.translatedTileCount
            let total = translator.tiles.count
            if !translator.downloadCompleted || done < total {
                let dlSuffix = translator.downloadCompleted ? "" : " • Đang tải ảnh"
                return "Live · Đã dịch \(done)/\(total)\(dlSuffix)"
            }
        }
        return "\(translator.tiles.count) trang · \(totalBubbles) khung thoại"
    }

    // MARK: - Bottom Floating Chrome

    private var bottomBar: some View {
        AdaptiveGlassContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: showOriginal ? "eye.fill" : "eye")
                        .font(.system(size: 13))
                    Text(showOriginal ? "Ảnh gốc" : "Giữ xem gốc")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 42)
                .adaptiveGlassCapsule(tint: showOriginal ? Color.orange : darkGlassTint, interactive: true)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in showOriginal = true }
                        .onEnded { _ in showOriginal = false }
                )

                if translator.readingLayout == .scroll {
                    HStack(spacing: 0) {
                        Button {
                            isAutoScrolling.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isAutoScrolling ? "pause.fill" : "play.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text("Tự cuộn")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.leading, 12)
                            .padding(.trailing, 8)
                            .frame(height: 42)
                        }
                        .buttonStyle(.plain)

                        Button {
                            autoScrollSpeed = autoScrollSpeed.next
                        } label: {
                            Text(autoScrollSpeed.label)
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 8)
                                .frame(height: 30)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 6)
                    }
                    .adaptiveGlassCapsule(tint: isAutoScrolling ? theme.accentColor.opacity(0.65) : darkGlassTint, interactive: true)
                }

                Button {
                    showTranscriptSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 13))
                        Text("Thoại")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .frame(height: 42)
                    .adaptiveGlassCapsule(tint: theme.accentColor, interactive: true)
                }
                .buttonStyle(.plain)

                if zoomScale > 1.05 {
                    Button {
                        withAnimation(.spring()) {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                        }
                    } label: {
                        Text("1x")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 42)
                            .adaptiveGlassCapsule(tint: darkGlassTint, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 16)
        }
    }

    private var failedRetryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("\(translator.failedTileCount) đoạn lỗi dịch")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
            Button("Thử lại") {
                translator.retryFailedTiles()
            }
            .font(.caption.bold())
            .foregroundStyle(theme.accentColor)
            Button("Bỏ qua") {
                translator.skipFailedTiles()
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .adaptiveGlassCapsule(tint: darkGlassTint, interactive: true)
    }

    private func saveAllTilesToPhotos() {
        let snapshotTiles = translator.tiles
        guard !snapshotTiles.isEmpty, !isSavingToPhotos else { return }
        isSavingToPhotos = true
        Task.detached(priority: .userInitiated) {
            var saved = 0
            for tile in snapshotTiles {
                if let img = FullChapterTranslator.compositeTranslatedTileImage(tile) {
                    await MainActor.run {
                        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                    }
                    saved += 1
                }
            }
            let totalSaved = saved
            await MainActor.run {
                isSavingToPhotos = false
                withAnimation {
                    saveToast = "Đã lưu \(totalSaved) ảnh đã dịch vào Ảnh"
                }
            }
            try? await Task.sleep(for: .seconds(3))
            await MainActor.run {
                withAnimation {
                    saveToast = nil
                }
            }
        }
    }
}

// MARK: - Single Tile Cell with Patch Overlay

private struct ChapterTileCell: View {
    let tile: ChapterTile
    @Bindable var translator: FullChapterTranslator
    let showOriginal: Bool
    let accentColor: Color

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let origImg = translator.loadOriginalImage(for: tile) {
                Image(uiImage: origImg)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .overlay {
                        GeometryReader { geo in
                            ZStack(alignment: .topLeading) {
                                ForEach(tile.patches) { patch in
                                    if let patchImg = translator.loadPatchImage(for: patch) {
                                        Image(uiImage: patchImg)
                                            .resizable()
                                            .frame(
                                                width: patch.normalizedRect.width * geo.size.width,
                                                height: patch.normalizedRect.height * geo.size.height
                                            )
                                            .position(
                                                x: patch.normalizedRect.midX * geo.size.width,
                                                y: patch.normalizedRect.midY * geo.size.height
                                            )
                                    }
                                }
                            }
                            .opacity(showOriginal ? 0.0 : 1.0)
                            .animation(.easeOut(duration: 0.20), value: showOriginal)
                        }
                    }
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.05))
                    .aspectRatio(CGFloat(tile.width) / CGFloat(max(1, tile.height)), contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        ProgressView().tint(.white.opacity(0.6))
                    }
            }

            if tile.state.isBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.68)
                    Text("Đang dịch")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(red: 0.08, green: 0.09, blue: 0.14).opacity(0.84), in: Capsule())
                .padding(10)
            } else if case .failed = tile.state {
                HStack(spacing: 8) {
                    Text("Chưa dịch được đoạn này")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white)
                    Button("Thử lại") {
                        translator.retryTile(id: tile.id)
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(red: 0.12, green: 0.10, blue: 0.14).opacity(0.88), in: Capsule())
                .padding(10)
            }
        }
        .aspectRatio(CGFloat(tile.width) / CGFloat(max(1, tile.height)), contentMode: .fit)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Live Transcript Sheet

private struct TranscriptSheetView: View {
    @Bindable var translator: FullChapterTranslator
    let accentColor: Color
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = AppSettingsStore.shared.appTheme
        NavigationStack {
            ZStack {
                theme.backgroundGradient.ignoresSafeArea()
                List {
                    ForEach(translator.tiles) { tile in
                        if !tile.pairs.isEmpty {
                            Section("Đoạn #\(tile.index + 1) (\(tile.pairs.count) thoại)") {
                                ForEach(Array(tile.pairs.enumerated()), id: \.offset) { _, p in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(p.original)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(p.translated)
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .listRowBackground(theme.cardBackground)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Toàn bộ lời thoại (\(translator.totalBubbles))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Đóng") { dismiss() }
                        .tint(accentColor)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview("Đọc Live & Full chương") {
    FullChapterReaderView(
        translator: FullChapterTranslator.makeSampleTranslatorForPreview(),
        chapterTitle: "Chapter 12 — Preview",
        onClose: {}
    )
}
