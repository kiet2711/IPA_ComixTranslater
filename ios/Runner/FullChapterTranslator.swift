import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

enum CaptureStartMode: Sendable {
    case fromTop
    case fromCurrentPosition
}

enum ChapterReadingLayout: String, CaseIterable, Identifiable, Sendable {
    case scroll = "scroll"
    case pagedLTR = "pagedLTR"
    case pagedRTL = "pagedRTL"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scroll: return "Cuộn dọc"
        case .pagedLTR: return "Lật trang · Trái → Phải"
        case .pagedRTL: return "Lật trang · Phải → Trái"
        }
    }

    var shortLabel: String {
        switch self {
        case .scroll: return "Cuộn"
        case .pagedLTR: return "Trái→Phải"
        case .pagedRTL: return "Phải→Trái"
        }
    }

    var iconName: String {
        switch self {
        case .scroll: return "arrow.up.and.down.text.horizontal"
        case .pagedLTR: return "book.pages"
        case .pagedRTL: return "book.pages.fill"
        }
    }
}

enum ChapterTranslationMode: Sendable {
    case live
    case classic
}

struct TilePatch: Identifiable, Equatable, Sendable {
    let id: String
    let fileURL: URL
    let normalizedRect: CGRect
}

enum ChapterTileState: Equatable, Sendable {
    case pending
    case detecting
    case translating
    case rendering
    case done(bubbleCount: Int)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .detecting, .translating, .rendering:
            return true
        case .pending, .done, .failed:
            return false
        }
    }

    var isDone: Bool {
        if case .done = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var bubbleCount: Int {
        if case .done(let count) = self { return count }
        return 0
    }
}

struct ChapterTile: Identifiable, Equatable, Sendable {
    let id: UUID
    let index: Int
    let sourceImageIndex: Int
    let width: Int
    let height: Int
    let originalFileURL: URL
    var state: ChapterTileState
    var patches: [TilePatch]
    var pairs: [TranslatedBubblePair]

    static func == (lhs: ChapterTile, rhs: ChapterTile) -> Bool {
        lhs.id == rhs.id
            && lhs.index == rhs.index
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.originalFileURL == rhs.originalFileURL
            && lhs.state == rhs.state
            && lhs.patches == rhs.patches
    }
}

enum FullChapterPhase: Equatable {
    case idle
    case discovering
    case downloading(done: Int, total: Int)
    case scrolling(captured: Int, estimatedTotal: Int)
    case stitching(done: Int, total: Int)
    case detecting(done: Int, total: Int)
    case translating(batchDone: Int, batchTotal: Int)
    case rendering(done: Int, total: Int)
    case liveActive(downloaded: Int, totalMedia: Int, translatedTiles: Int, totalTiles: Int)
    case completed
    case liveUnsupported(String)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .discovering, .downloading, .scrolling, .stitching, .detecting, .translating, .rendering, .liveActive:
            return true
        case .idle, .completed, .liveUnsupported, .failed:
            return false
        }
    }

    var canStopEarly: Bool {
        switch self {
        case .downloading, .scrolling:
            return true
        default:
            return false
        }
    }

    var isScrolling: Bool {
        if case .scrolling = self { return true }
        return false
    }

    var statusTitle: String {
        switch self {
        case .idle:
            return ""
        case .discovering:
            return "Đang quét danh sách trang truyện..."
        case .downloading(let done, let total):
            return "Đang tải ảnh gốc (\(done)/\(max(1, total)))..."
        case .scrolling(let cap, let est):
            return "Đang cuộn & chụp khung (\(cap)/~\(max(cap, est)))..."
        case .stitching(let done, let total):
            return "Đang ghép nối Rust (\(done)/\(max(1, total)))..."
        case .detecting(let done, let total):
            return "Đang nhận diện & OCR (\(done)/\(max(1, total)))..."
        case .translating(let done, let total):
            return "Đang dịch thoại (\(done)/\(max(1, total)) lô)..."
        case .rendering(let done, let total):
            return "Đang xóa chữ & dựng miếng vá (\(done)/\(max(1, total)))..."
        case .liveActive(_, _, let tr, let tot):
            return "Đang dịch trực tiếp (\(tr)/\(max(1, tot)) mảnh)..."
        case .completed:
            return "Đã dịch xong toàn bộ chương"
        case .liveUnsupported(let msg), .failed(let msg):
            return msg
        }
    }

    var fraction: Double {
        switch self {
        case .idle:
            return 0
        case .discovering:
            return 0.04
        case .downloading(let d, let t):
            return 0.05 + 0.25 * min(1.0, Double(d) / Double(max(1, t)))
        case .scrolling(let c, let e):
            return 0.05 + 0.25 * min(1.0, Double(c) / Double(max(1, e)))
        case .stitching(let d, let t):
            return 0.30 + 0.15 * min(1.0, Double(d) / Double(max(1, t)))
        case .detecting(let d, let t):
            return 0.45 + 0.20 * min(1.0, Double(d) / Double(max(1, t)))
        case .translating(let d, let t):
            return 0.65 + 0.20 * min(1.0, Double(d) / Double(max(1, t)))
        case .rendering(let d, let t):
            return 0.85 + 0.14 * min(1.0, Double(d) / Double(max(1, t)))
        case .liveActive(_, _, let tr, let tot):
            return min(0.99, Double(tr) / Double(max(1, tot)))
        case .completed:
            return 1.0
        case .liveUnsupported, .failed:
            return 0
        }
    }
}

@MainActor
@Observable
final class FullChapterTranslator {

    var phase: FullChapterPhase = .idle
    var tiles: [ChapterTile] = []
    var readingLayout: ChapterReadingLayout = .scroll
    var translationMode: ChapterTranslationMode = .classic
    var presentReader: Bool = false
    var downloadCompleted: Bool = false
    var downloadedMediaCount: Int = 0
    var totalMediaCount: Int = 0
    var pausedErrorMessage: String? = nil
    var lastStartMode: CaptureStartMode = .fromTop

    var translatedTileCount: Int {
        tiles.reduce(0) { $0 + ($1.state.isDone ? 1 : 0) }
    }

    var failedTileCount: Int {
        tiles.reduce(0) { $0 + ($1.state.isFailed ? 1 : 0) }
    }

    var totalBubbles: Int {
        tiles.reduce(0) { $0 + $1.state.bubbleCount }
    }

    var allPairs: [TranslatedBubblePair] {
        tiles.flatMap(\.pairs)
    }

    @ObservationIgnored
    private var sessionId = UUID()
    @ObservationIgnored
    private var sessionDir: URL?
    @ObservationIgnored
    private var tilesDir: URL?
    @ObservationIgnored
    private var patchesDir: URL?
    @ObservationIgnored
    private var producerTask: Task<Void, Never>?
    @ObservationIgnored
    private var workerTask: Task<Void, Never>?
    @ObservationIgnored
    private var classicTask: Task<Void, Never>?
    @ObservationIgnored
    private var stopEarlyRequested: Bool = false
    @ObservationIgnored
    private var currentSettingsSnapshot: CaptureSettingsSnapshot?
    @ObservationIgnored
    private weak var activeWebController: MangaWebViewController?
    @ObservationIgnored
    private var readingIndex: Int = 0
    @ObservationIgnored
    private var rollingContext: [TranslatedBubblePair] = []
    @ObservationIgnored
    private var nextTileGlobalIndex: Int = 0
    @ObservationIgnored
    private var processedSeamKeys: Set<String> = []

    @ObservationIgnored
    private let originalCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        return c
    }()
    @ObservationIgnored
    private let patchCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 96
        return c
    }()
    @ObservationIgnored
    private nonisolated let prefetchLock = NSLock()
    @ObservationIgnored
    private nonisolated(unsafe) var activePrefetchPaths: Set<String> = []

    @ObservationIgnored
    private nonisolated static let downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 30
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    // MARK: - Public Entry Points

    func startLiveChapter(
        webController: MangaWebViewController,
        settings: AppSettingsStore,
        layout: ChapterReadingLayout,
        startMode: CaptureStartMode = .fromTop
    ) {
        guard let snapshot = validateAndMakeSnapshot(settings: settings) else { return }
        resetActiveSessionState(keepError: false)

        let activeSession = UUID()
        sessionId = activeSession
        readingLayout = layout
        translationMode = .live
        lastStartMode = startMode
        currentSettingsSnapshot = snapshot
        activeWebController = webController

        guard prepareSessionDirectories() else {
            phase = .failed("Không thể tạo bộ nhớ tạm cho phiên đọc.")
            return
        }

        phase = .discovering

        producerTask = Task { [weak self] in
            guard let self else { return }
            await self.runLivePipeline(
                sessionId: activeSession,
                webController: webController,
                cfg: snapshot,
                layout: layout,
                startMode: startMode
            )
        }
    }

    func startFullChapter(
        webController: MangaWebViewController,
        settings: AppSettingsStore,
        startMode: CaptureStartMode
    ) {
        guard let snapshot = validateAndMakeSnapshot(settings: settings) else { return }
        resetActiveSessionState(keepError: false)

        let activeSession = UUID()
        sessionId = activeSession
        readingLayout = .scroll
        translationMode = .classic
        lastStartMode = startMode
        currentSettingsSnapshot = snapshot
        activeWebController = webController

        guard prepareSessionDirectories() else {
            phase = .failed("Không thể tạo thư mục tạm để xử lý chương.")
            return
        }

        phase = .discovering

        classicTask = Task { [weak self] in
            guard let self else { return }
            await self.runClassicPipeline(
                sessionId: activeSession,
                webController: webController,
                cfg: snapshot,
                startMode: startMode
            )
        }
    }

    func stopAndTranslateNow() {
        stopEarlyRequested = true
    }

    func cancel() {
        resetActiveSessionState(keepError: false)
        phase = .idle
    }

    func closeReader() {
        resetActiveSessionState(keepError: false)
        phase = .idle
    }

    func clearError() {
        if case .failed = phase {
            phase = .idle
        } else if case .liveUnsupported = phase {
            phase = .idle
        }
        pausedErrorMessage = nil
    }

    func updateReadingIndex(_ index: Int) {
        let clamped = max(0, min(max(0, tiles.count - 1), index))
        if readingIndex != clamped {
            readingIndex = clamped
        }
        prefetchAround(clamped)
    }

    func retryTile(id: UUID) {
        guard let idx = tiles.firstIndex(where: { $0.id == id }) else { return }
        if tiles[idx].state.isFailed {
            tiles[idx].state = .pending
        }
        pausedErrorMessage = nil
        if translationMode == .live {
            startLiveWorkerIfNeeded()
        }
    }

    func retryFailedTiles() {
        var changed = false
        for idx in tiles.indices where tiles[idx].state.isFailed {
            tiles[idx].state = .pending
            changed = true
        }
        pausedErrorMessage = nil
        if changed && translationMode == .live {
            startLiveWorkerIfNeeded()
        }
    }

    func skipFailedTiles() {
        for idx in tiles.indices where tiles[idx].state.isFailed {
            tiles[idx].state = .done(bubbleCount: 0)
        }
        pausedErrorMessage = nil
        refreshLivePhaseIfNeeded()
    }

    // MARK: - Image Loading & Prefetch

    func loadOriginalImage(for tile: ChapterTile) -> UIImage? {
        let key = tile.originalFileURL.path as NSString
        if let cached = originalCache.object(forKey: key) {
            return cached
        }
        guard let img = UIImage(contentsOfFile: tile.originalFileURL.path) else {
            return nil
        }
        originalCache.setObject(img, forKey: key)
        return img
    }

    func loadPatchImage(for patch: TilePatch) -> UIImage? {
        let key = patch.fileURL.path as NSString
        if let cached = patchCache.object(forKey: key) {
            return cached
        }
        guard let img = UIImage(contentsOfFile: patch.fileURL.path) else {
            return nil
        }
        patchCache.setObject(img, forKey: key)
        return img
    }

    func prefetchAround(_ centerIndex: Int) {
        guard !tiles.isEmpty else { return }
        let lo = max(0, centerIndex - 1)
        let hi = min(tiles.count - 1, centerIndex + 3)
        let targets = Array(tiles[lo...hi])

        for tile in targets {
            let origPath = tile.originalFileURL.path
            let origKey = origPath as NSString
            if originalCache.object(forKey: origKey) == nil && markPrefetchStart(origPath) {
                let cache = originalCache
                Task.detached(priority: .utility) { [weak self] in
                    defer { self?.markPrefetchEnd(origPath) }
                    if let raw = UIImage(contentsOfFile: origPath) {
                        let decoded = await raw.byPreparingForDisplay() ?? raw
                        cache.setObject(decoded, forKey: origKey)
                    }
                }
            }

            for patch in tile.patches {
                let pPath = patch.fileURL.path
                let pKey = pPath as NSString
                if patchCache.object(forKey: pKey) == nil && markPrefetchStart(pPath) {
                    let pCache = patchCache
                    Task.detached(priority: .utility) { [weak self] in
                        defer { self?.markPrefetchEnd(pPath) }
                        if let raw = UIImage(contentsOfFile: pPath) {
                            let decoded = await raw.byPreparingForDisplay() ?? raw
                            pCache.setObject(decoded, forKey: pKey)
                        }
                    }
                }
            }
        }
    }

    nonisolated static func compositeTranslatedTileImage(_ tile: ChapterTile) -> UIImage? {
        guard let orig = UIImage(contentsOfFile: tile.originalFileURL.path) else {
            return nil
        }
        guard !tile.patches.isEmpty else { return orig }
        let size = CGSize(width: tile.width, height: tile.height)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            orig.draw(in: CGRect(origin: .zero, size: size))
            for patch in tile.patches {
                guard let patchImg = UIImage(contentsOfFile: patch.fileURL.path) else { continue }
                let dest = CGRect(
                    x: patch.normalizedRect.minX * size.width,
                    y: patch.normalizedRect.minY * size.height,
                    width: patch.normalizedRect.width * size.width,
                    height: patch.normalizedRect.height * size.height
                )
                patchImg.draw(in: dest)
            }
        }
    }

    private nonisolated func markPrefetchStart(_ path: String) -> Bool {
        prefetchLock.withLock {
            if activePrefetchPaths.contains(path) { return false }
            activePrefetchPaths.insert(path)
            return true
        }
    }

    private nonisolated func markPrefetchEnd(_ path: String) {
        prefetchLock.withLock {
            activePrefetchPaths.remove(path)
        }
    }

    // MARK: - Internal Session & Settings Setup

    private struct CaptureSettingsSnapshot: Sendable {
        let selectedModelId: String
        let inpaintModelId: String
        let detectorModelId: String
        let ocrEngine: String
        let apiKey: String
        let translationStyle: String
        let offlineSourceLanguage: String
        let translatedFontSize: Double
        let translatedFontName: String
        let autoFontSizeBySource: Bool
        let comicUppercaseDialogue: Bool
        let verticalMangaText: Bool
        let groupSpeechBubbles: Bool
    }

    private struct CapturedFrame: @unchecked Sendable {
        let cgImage: CGImage
        let scrollY: Double
    }

    private struct PreparedTileInfo: @unchecked Sendable {
        let tile: ChapterTile
        let cgImage: CGImage
    }

    private struct DetectedTileWork: @unchecked Sendable {
        var tile: ChapterTile
        var cgImage: CGImage
        var clusters: [TextCluster]
        var strokeMask: [UInt8]?
    }

    private struct SeamWorkItem: @unchecked Sendable {
        let seamKey: String
        let topTileIndex: Int
        let botTileIndex: Int
        let topTileId: UUID
        let botTileId: UUID
        let topTileWidth: Int
        let topTileHeight: Int
        let botTileHeight: Int
        let topH: Int
        let botH: Int
        let seamCG: CGImage
        let clusters: [TextCluster]
        let strokeMask: [UInt8]?
    }

    private func validateAndMakeSnapshot(settings: AppSettingsStore) -> CaptureSettingsSnapshot? {
        if phase.isBusy { return nil }
        guard settings.useAppleVisionOcr else {
            phase = .failed("OCR đang tắt trong Cài đặt.")
            return nil
        }
        if settings.selectedModel != .appleTranslationOffline &&
            settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .failed("Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt.")
            return nil
        }
        return CaptureSettingsSnapshot(
            selectedModelId: settings.selectedModel.rawValue,
            inpaintModelId: settings.effectiveInpaintModelId,
            detectorModelId: settings.effectiveDetectorModelId,
            ocrEngine: settings.ocrEngine.rawValue,
            apiKey: settings.geminiApiKey,
            translationStyle: settings.translationStyle,
            offlineSourceLanguage: settings.offlineSourceLanguage,
            translatedFontSize: settings.translatedFontSize,
            translatedFontName: settings.translatedFontName,
            autoFontSizeBySource: settings.autoFontSizeBySource,
            comicUppercaseDialogue: settings.comicUppercaseDialogue,
            verticalMangaText: settings.verticalMangaText,
            groupSpeechBubbles: settings.groupSpeechBubbles
        )
    }

    private func resetActiveSessionState(keepError: Bool) {
        producerTask?.cancel()
        producerTask = nil
        workerTask?.cancel()
        workerTask = nil
        classicTask?.cancel()
        classicTask = nil

        sessionId = UUID()
        stopEarlyRequested = false
        presentReader = false
        tiles = []
        downloadCompleted = false
        downloadedMediaCount = 0
        totalMediaCount = 0
        readingIndex = 0
        rollingContext = []
        nextTileGlobalIndex = 0
        processedSeamKeys.removeAll()
        if !keepError {
            pausedErrorMessage = nil
        }

        originalCache.removeAllObjects()
        patchCache.removeAllObjects()

        if let dir = sessionDir {
            try? FileManager.default.removeItem(at: dir)
        }
        sessionDir = nil
        tilesDir = nil
        patchesDir = nil
    }

    private func prepareSessionDirectories() -> Bool {
        let fm = FileManager.default
        let baseRoot = fm.temporaryDirectory.appendingPathComponent("tt_chapter_sessions", isDirectory: true)
        try? fm.createDirectory(at: baseRoot, withIntermediateDirectories: true)

        if let stale = try? fm.contentsOfDirectory(at: baseRoot, includingPropertiesForKeys: nil) {
            for item in stale {
                try? fm.removeItem(at: item)
            }
        }

        let dir = baseRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let tDir = dir.appendingPathComponent("tiles", isDirectory: true)
        let pDir = dir.appendingPathComponent("patches", isDirectory: true)
        do {
            try fm.createDirectory(at: tDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: pDir, withIntermediateDirectories: true)
            sessionDir = dir
            tilesDir = tDir
            patchesDir = pDir
            return true
        } catch {
            return false
        }
    }

    // MARK: - Live Pipeline (Direct Download -> Native Reader -> Ahead-of-Eye Batching)

    private func runLivePipeline(
        sessionId activeSession: UUID,
        webController: MangaWebViewController,
        cfg: CaptureSettingsSnapshot,
        layout: ChapterReadingLayout,
        startMode: CaptureStartMode
    ) async {
        guard let tDir = tilesDir else { return }

        let minDocY: Double
        if startMode == .fromCurrentPosition {
            let m = await webController.getScrollMetrics()
            minDocY = max(0.0, m.scrollY - 60.0)
        } else {
            minDocY = 0
        }

        let mediaItems = await webController.collectChapterMedia(minDocY: minDocY)
        guard !Task.isCancelled, self.sessionId == activeSession else { return }

        guard !mediaItems.isEmpty else {
            phase = .liveUnsupported("Trang web này không cho đọc trực tiếp danh sách ảnh (hoặc đang dùng trình vẽ đặc biệt). Chuyển sang Dịch Full để quét toàn trang.")
            return
        }

        totalMediaCount = mediaItems.count
        downloadedMediaCount = 0
        downloadCompleted = false

        let startedAt = Date()
        let pageUrl = webController.currentUrl
        let userAgent = webController.currentUserAgent()
        var cookieHeader: String? = nil
        if let firstHttp = mediaItems.first(where: { $0.url.hasPrefix("http") }),
           let parsedFirst = URL(string: firstHttp.url) {
            cookieHeader = await webController.currentCookieHeader(for: parsedFirst)
        }

        startLiveWorkerIfNeeded()

        var consecutiveLeadingFailures = 0
        var producedAnyTile = false

        await streamDownloadedMedia(
            items: mediaItems,
            tilesDir: tDir,
            pageUrl: pageUrl,
            userAgent: userAgent,
            cookieHeader: cookieHeader,
            webController: webController,
            sessionCheck: { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled && self.sessionId == activeSession
            },
            allowEarlyStop: { false },
            onItemOrderedResult: { [weak self] sourceIdx, newTileInfos in
                guard let self, self.sessionId == activeSession else { return true }
                self.downloadedMediaCount = max(self.downloadedMediaCount, sourceIdx + 1)

                if newTileInfos.isEmpty {
                    if !producedAnyTile {
                        consecutiveLeadingFailures += 1
                        if consecutiveLeadingFailures >= 3 {
                            return false
                        }
                    }
                    return true
                }

                consecutiveLeadingFailures = 0
                producedAnyTile = true

                for info in newTileInfos {
                    self.tiles.append(info.tile)
                    if self.originalCache.object(forKey: info.tile.originalFileURL.path as NSString) == nil {
                        self.originalCache.setObject(
                            UIImage(cgImage: info.cgImage),
                            forKey: info.tile.originalFileURL.path as NSString
                        )
                    }
                }

                if !self.presentReader {
                    if self.tiles.count >= 2 || (self.tiles.count >= 1 && Date().timeIntervalSince(startedAt) >= 1.2) {
                        self.presentReader = true
                        self.prefetchAround(self.readingIndex)
                    }
                }

                self.refreshLivePhaseIfNeeded()
                return true
            }
        )

        guard !Task.isCancelled, self.sessionId == activeSession else { return }
        downloadCompleted = true

        if !producedAnyTile {
            workerTask?.cancel()
            workerTask = nil
            presentReader = false
            phase = .liveUnsupported("Không thể tải trực tiếp ảnh truyện từ trang này (có thể do chống hotlink hoặc canvas bảo vệ). Hãy dùng Dịch Full để tự động cuộn chụp.")
            return
        }

        if !presentReader && !tiles.isEmpty {
            presentReader = true
            prefetchAround(readingIndex)
        }

        refreshLivePhaseIfNeeded()
        startLiveWorkerIfNeeded()
    }

    private func startLiveWorkerIfNeeded() {
        guard workerTask == nil,
              let cfg = currentSettingsSnapshot,
              let pDir = patchesDir else { return }

        let activeSession = sessionId
        workerTask = Task { [weak self] in
            guard let self else { return }
            await self.runLiveTranslationLoop(sessionId: activeSession, cfg: cfg, patchesDir: pDir)
        }
    }

    private func refreshLivePhaseIfNeeded() {
        guard translationMode == .live else { return }
        if case .liveUnsupported = phase { return }
        if case .failed = phase { return }

        let tr = translatedTileCount
        let tot = tiles.count
        if downloadCompleted && !tiles.contains(where: { $0.state == .pending || $0.state.isBusy }) {
            if presentReader || tr > 0 {
                phase = .completed
            }
        } else {
            phase = .liveActive(
                downloaded: downloadedMediaCount,
                totalMedia: max(downloadedMediaCount, totalMediaCount),
                translatedTiles: tr,
                totalTiles: max(1, tot)
            )
        }
    }

    private func pickNextLiveBatchIndices(batchSize: Int, lookahead: Int) -> [Int] {
        let count = tiles.count
        guard count > 0 else { return [] }
        let eye = max(0, min(count - 1, readingIndex))
        let aheadEnd = min(count - 1, eye + lookahead)

        var chosen: [Int] = []
        // 1. Priority: tiles immediately around / ahead of the user's current eye position
        for i in eye...aheadEnd {
            if tiles[i].state == .pending {
                chosen.append(i)
                if chosen.count >= batchSize { return chosen }
            }
        }
        // 2. Further down the chapter
        if aheadEnd + 1 < count {
            for i in (aheadEnd + 1)..<count {
                if tiles[i].state == .pending {
                    chosen.append(i)
                    if chosen.count >= batchSize { return chosen }
                }
            }
        }
        // 3. Earlier unread tiles above the eye position
        if eye > 0 {
            for i in 0..<eye {
                if tiles[i].state == .pending {
                    chosen.append(i)
                    if chosen.count >= batchSize { return chosen }
                }
            }
        }
        return chosen
    }

    private func runLiveTranslationLoop(
        sessionId activeSession: UUID,
        cfg: CaptureSettingsSnapshot,
        patchesDir pDir: URL
    ) async {
        defer {
            if self.sessionId == activeSession {
                self.workerTask = nil
            }
        }

        let batchSize = (readingLayout == .scroll) ? 3 : 2
        let lookahead = (readingLayout == .scroll) ? 3 : 2

        while !Task.isCancelled && self.sessionId == activeSession {
            let batchIndices = pickNextLiveBatchIndices(batchSize: batchSize, lookahead: lookahead)
            if batchIndices.isEmpty {
                if downloadCompleted {
                    refreshLivePhaseIfNeeded()
                    return
                }
                try? await Task.sleep(for: .milliseconds(120))
                continue
            }

            // Snapshot tile metadata & mark detecting
            var batchTiles: [ChapterTile] = []
            for idx in batchIndices {
                tiles[idx].state = .detecting
                batchTiles.append(tiles[idx])
            }
            let precedingTile: ChapterTile? = {
                guard let firstIdx = batchIndices.first, firstIdx > 0 else { return nil }
                return tiles[firstIdx - 1]
            }()
            let capturedProcessedSeams = processedSeamKeys

            do {
                // Phase A: Load CGImages, Detect + OCR tiles, Detect Cross-Seam Bubbles
                let detectOut = try await Task.detached(priority: .userInitiated) { () -> (works: [DetectedTileWork], seams: [SeamWorkItem]) in
                    var works: [DetectedTileWork] = []
                    for t in batchTiles {
                        if Task.isCancelled { throw CancellationError() }
                        guard let ui = UIImage(contentsOfFile: t.originalFileURL.path),
                              let cg = ui.cgImage else {
                            continue
                        }
                        let det = try MangaVisionInpainter.shared.detectTextClusters(
                            cgImage: cg,
                            detectorModelId: cfg.detectorModelId,
                            ocrEngine: cfg.ocrEngine,
                            offlineSourceLanguage: cfg.offlineSourceLanguage,
                            verticalMangaText: cfg.verticalMangaText,
                            groupSpeechBubbles: cfg.groupSpeechBubbles
                        )
                        let baseId = t.index * 10_000
                        let reindexed = det.clusters.enumerated().map { cIdx, c in
                            TextCluster(
                                id: baseId + cIdx,
                                box: c.box,
                                text: c.text,
                                isVertical: c.isVertical,
                                bubbleBox: c.bubbleBox,
                                lineBoxes: c.lineBoxes
                            )
                        }
                        works.append(DetectedTileWork(tile: t, cgImage: cg, clusters: reindexed, strokeMask: det.strokeMask))
                    }

                    var seams: [SeamWorkItem] = []

                    // Check boundary between precedingTile and works[0] if adjacent and not yet stitched at seam
                    if let prev = precedingTile,
                       !works.isEmpty,
                       works[0].tile.index == prev.index + 1,
                       prev.width == works[0].tile.width {
                        let sKey = "\(prev.id.uuidString)->\(works[0].tile.id.uuidString)"
                        if !capturedProcessedSeams.contains(sKey),
                           let prevUI = UIImage(contentsOfFile: prev.originalFileURL.path),
                           let prevCG = prevUI.cgImage {
                            var dummyTop: [TextCluster] = []
                            if let item = try Self.detectSeamSpanningClusters(
                                topCG: prevCG,
                                topTileWidth: prev.width,
                                topTileHeight: prev.height,
                                topClusters: &dummyTop,
                                botCG: works[0].cgImage,
                                botTileHeight: works[0].tile.height,
                                botClusters: &works[0].clusters,
                                seamKey: sKey,
                                topTileIndex: prev.index,
                                botTileIndex: works[0].tile.index,
                                topTileId: prev.id,
                                botTileId: works[0].tile.id,
                                seamBaseId: 500_000_000 + works[0].tile.index * 1_000,
                                cfg: cfg
                            ) {
                                seams.append(item)
                            }
                        }
                    }

                    // Check consecutive tiles inside the batch
                    if works.count >= 2 {
                        for k in 0..<(works.count - 1) {
                            let topIdx = works[k].tile.index
                            let botIdx = works[k + 1].tile.index
                            guard botIdx == topIdx + 1, works[k].tile.width == works[k + 1].tile.width else { continue }
                            let sKey = "\(works[k].tile.id.uuidString)->\(works[k + 1].tile.id.uuidString)"
                            guard !capturedProcessedSeams.contains(sKey) else { continue }

                            var topClusters = works[k].clusters
                            var botClusters = works[k + 1].clusters
                            if let item = try Self.detectSeamSpanningClusters(
                                topCG: works[k].cgImage,
                                topTileWidth: works[k].tile.width,
                                topTileHeight: works[k].tile.height,
                                topClusters: &topClusters,
                                botCG: works[k + 1].cgImage,
                                botTileHeight: works[k + 1].tile.height,
                                botClusters: &botClusters,
                                seamKey: sKey,
                                topTileIndex: topIdx,
                                botTileIndex: botIdx,
                                topTileId: works[k].tile.id,
                                botTileId: works[k + 1].tile.id,
                                seamBaseId: 500_000_000 + botIdx * 1_000,
                                cfg: cfg
                            ) {
                                works[k].clusters = topClusters
                                works[k + 1].clusters = botClusters
                                seams.append(item)
                            }
                        }
                    }

                    return (works, seams)
                }.value

                guard !Task.isCancelled, self.sessionId == activeSession else { return }

                for idx in batchIndices where idx < tiles.count {
                    tiles[idx].state = .translating
                }

                // Phase B: Collect OCR inputs (batch tiles + seams) & translate with rolling context + retry/backoff
                var allInputs = detectOut.works.flatMap { w in
                    w.clusters.map { OcrClusterInput(id: $0.id, text: $0.text) }
                }
                allInputs.append(contentsOf: detectOut.seams.flatMap { s in
                    s.clusters.map { OcrClusterInput(id: $0.id, text: $0.text) }
                })

                var translatedMap: [Int: String] = [:]
                if !allInputs.isEmpty {
                    let contextSnapshot = rollingContext
                    let chunkSize = 45
                    var offset = 0
                    while offset < allInputs.count {
                        if Task.isCancelled || self.sessionId != activeSession { return }
                        let end = min(allInputs.count, offset + chunkSize)
                        let sub = Array(allInputs[offset..<end])
                        let partial = try await Self.translateChunkWithRetry(sub, cfg: cfg, previousContext: contextSnapshot)
                        for (k, v) in partial {
                            translatedMap[k] = v
                        }
                        offset = end
                    }
                }

                guard !Task.isCancelled, self.sessionId == activeSession else { return }

                for idx in batchIndices where idx < tiles.count {
                    tiles[idx].state = .rendering
                }

                // Phase C: Render tight PNG patches onto patchesDir
                let finalTrans = translatedMap
                let rendered = try await Task.detached(priority: .userInitiated) {
                    try Self.renderTilesAndSeamsToPatches(
                        works: detectOut.works,
                        seams: detectOut.seams,
                        translations: finalTrans,
                        cfg: cfg,
                        patchesDir: pDir
                    )
                }.value

                guard !Task.isCancelled, self.sessionId == activeSession else { return }

                // Apply patches and pairs cleanly onto MainActor tiles
                var newContextPairs: [TranslatedBubblePair] = []
                for tileRes in rendered.tileResults {
                    if let idx = tiles.firstIndex(where: { $0.id == tileRes.tileId }) {
                        tiles[idx].patches.append(contentsOf: tileRes.patches)
                        tiles[idx].pairs.append(contentsOf: tileRes.pairs)
                        tiles[idx].state = .done(bubbleCount: tiles[idx].pairs.count)
                        newContextPairs.append(contentsOf: tileRes.pairs)
                    }
                }
                for seamOut in rendered.seamOutputs {
                    processedSeamKeys.insert(seamOut.seamKey)
                    if let topIdx = tiles.firstIndex(where: { $0.id == seamOut.topTileId }) {
                        tiles[topIdx].patches.append(contentsOf: seamOut.topPatches)
                        tiles[topIdx].pairs.append(contentsOf: seamOut.pairs)
                        let newCount = tiles[topIdx].pairs.count
                        if tiles[topIdx].state.isDone {
                            tiles[topIdx].state = .done(bubbleCount: newCount)
                        }
                    }
                    if let botIdx = tiles.firstIndex(where: { $0.id == seamOut.botTileId }) {
                        tiles[botIdx].patches.append(contentsOf: seamOut.botPatches)
                    }
                    newContextPairs.append(contentsOf: seamOut.pairs)
                }

                if !newContextPairs.isEmpty {
                    rollingContext.append(contentsOf: newContextPairs)
                    if rollingContext.count > 12 {
                        rollingContext.removeFirst(rollingContext.count - 12)
                    }
                }

                prefetchAround(readingIndex)
                refreshLivePhaseIfNeeded()
            } catch is CancellationError {
                return
            } catch {
                guard self.sessionId == activeSession else { return }
                let msg = error.localizedDescription
                for idx in batchIndices where idx < tiles.count {
                    tiles[idx].state = .failed(msg)
                }
                pausedErrorMessage = msg
                refreshLivePhaseIfNeeded()
            }
        }
    }

    // MARK: - Classic Full-Chapter Pipeline (Direct Download First, Adaptive Scroll Fallback)

    private func runClassicPipeline(
        sessionId activeSession: UUID,
        webController: MangaWebViewController,
        cfg: CaptureSettingsSnapshot,
        startMode: CaptureStartMode
    ) async {
        guard let tDir = tilesDir, let pDir = patchesDir else { return }

        do {
            // 1. Try fast direct parallel image collection & download
            let minDocY: Double
            if startMode == .fromCurrentPosition {
                let m = await webController.getScrollMetrics()
                minDocY = max(0.0, m.scrollY - 60.0)
            } else {
                minDocY = 0
            }

            let mediaItems = await webController.collectChapterMedia(minDocY: minDocY)
            guard !Task.isCancelled, self.sessionId == activeSession else { return }

            if !mediaItems.isEmpty {
                totalMediaCount = mediaItems.count
                downloadedMediaCount = 0
                phase = .downloading(done: 0, total: mediaItems.count)

                let pageUrl = webController.currentUrl
                let userAgent = webController.currentUserAgent()
                var cookieHeader: String? = nil
                if let firstHttp = mediaItems.first(where: { $0.url.hasPrefix("http") }),
                   let parsedFirst = URL(string: firstHttp.url) {
                    cookieHeader = await webController.currentCookieHeader(for: parsedFirst)
                }

                var consecutiveLeadingFailures = 0
                var producedAnyTile = false

                await streamDownloadedMedia(
                    items: mediaItems,
                    tilesDir: tDir,
                    pageUrl: pageUrl,
                    userAgent: userAgent,
                    cookieHeader: cookieHeader,
                    webController: webController,
                    sessionCheck: { [weak self] in
                        guard let self else { return false }
                        return !Task.isCancelled && self.sessionId == activeSession
                    },
                    allowEarlyStop: { [weak self] in
                        self?.stopEarlyRequested ?? false
                    },
                    onItemOrderedResult: { [weak self] sourceIdx, newTileInfos in
                        guard let self, self.sessionId == activeSession else { return true }
                        self.downloadedMediaCount = max(self.downloadedMediaCount, sourceIdx + 1)
                        self.phase = .downloading(done: self.downloadedMediaCount, total: mediaItems.count)

                        if newTileInfos.isEmpty {
                            if !producedAnyTile {
                                consecutiveLeadingFailures += 1
                                if consecutiveLeadingFailures >= 3 {
                                    return false
                                }
                            }
                            return true
                        }
                        consecutiveLeadingFailures = 0
                        producedAnyTile = true
                        for info in newTileInfos {
                            self.tiles.append(info.tile)
                            if self.originalCache.object(forKey: info.tile.originalFileURL.path as NSString) == nil {
                                self.originalCache.setObject(
                                    UIImage(cgImage: info.cgImage),
                                    forKey: info.tile.originalFileURL.path as NSString
                                )
                            }
                        }
                        return true
                    }
                )
            }

            guard !Task.isCancelled, self.sessionId == activeSession else { return }
            downloadCompleted = true

            // 2. Fallback to Adaptive Scroll & Rust Stitch if direct download yielded 0 tiles
            if tiles.isEmpty {
                stopEarlyRequested = false
                try await runAdaptiveScrollCaptureIntoTiles(
                    sessionId: activeSession,
                    webController: webController,
                    startMode: startMode,
                    tilesDir: tDir
                )
            }

            guard !Task.isCancelled, self.sessionId == activeSession else { return }
            guard !tiles.isEmpty else {
                phase = .failed("Không chụp hoặc tải được ảnh truyện nào từ trang web.")
                return
            }

            // 3. Detect + OCR all tiles + cross-seam speech bubbles
            let totalCount = tiles.count
            phase = .detecting(done: 0, total: totalCount)
            let snapshotTiles = tiles

            let detectOut = try await Task.detached(priority: .userInitiated) { [weak self] () -> (works: [DetectedTileWork], seams: [SeamWorkItem]) in
                var works: [DetectedTileWork] = []
                works.reserveCapacity(snapshotTiles.count)

                for (tIdx, tile) in snapshotTiles.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    guard let ui = UIImage(contentsOfFile: tile.originalFileURL.path),
                          let cg = ui.cgImage else { continue }
                    let det = try MangaVisionInpainter.shared.detectTextClusters(
                        cgImage: cg,
                        detectorModelId: cfg.detectorModelId,
                        ocrEngine: cfg.ocrEngine,
                        offlineSourceLanguage: cfg.offlineSourceLanguage,
                        verticalMangaText: cfg.verticalMangaText,
                        groupSpeechBubbles: cfg.groupSpeechBubbles
                    )
                    let baseId = tile.index * 10_000
                    let reindexed = det.clusters.enumerated().map { cIdx, c in
                        TextCluster(
                            id: baseId + cIdx,
                            box: c.box,
                            text: c.text,
                            isVertical: c.isVertical,
                            bubbleBox: c.bubbleBox,
                            lineBoxes: c.lineBoxes
                        )
                    }
                    works.append(DetectedTileWork(tile: tile, cgImage: cg, clusters: reindexed, strokeMask: det.strokeMask))

                    let doneCount = tIdx + 1
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionId == activeSession else { return }
                        self.phase = .detecting(done: doneCount, total: totalCount)
                    }
                }

                var seams: [SeamWorkItem] = []
                if works.count >= 2 {
                    for k in 0..<(works.count - 1) {
                        guard works[k + 1].tile.index == works[k].tile.index + 1,
                              works[k].tile.width == works[k + 1].tile.width else { continue }
                        let sKey = "\(works[k].tile.id.uuidString)->\(works[k + 1].tile.id.uuidString)"
                        var topClusters = works[k].clusters
                        var botClusters = works[k + 1].clusters
                        if let item = try Self.detectSeamSpanningClusters(
                            topCG: works[k].cgImage,
                            topTileWidth: works[k].tile.width,
                            topTileHeight: works[k].tile.height,
                            topClusters: &topClusters,
                            botCG: works[k + 1].cgImage,
                            botTileHeight: works[k + 1].tile.height,
                            botClusters: &botClusters,
                            seamKey: sKey,
                            topTileIndex: works[k].tile.index,
                            botTileIndex: works[k + 1].tile.index,
                            topTileId: works[k].tile.id,
                            botTileId: works[k + 1].tile.id,
                            seamBaseId: 500_000_000 + works[k + 1].tile.index * 1_000,
                            cfg: cfg
                        ) {
                            works[k].clusters = topClusters
                            works[k + 1].clusters = botClusters
                            seams.append(item)
                        }
                    }
                }

                return (works, seams)
            }.value

            guard !Task.isCancelled, self.sessionId == activeSession else { return }

            var orderedWorkInputs: [(id: Int, text: String, ownerTileId: UUID)] = []
            for w in detectOut.works {
                for c in w.clusters {
                    orderedWorkInputs.append((c.id, c.text, w.tile.id))
                }
            }
            for s in detectOut.seams {
                for c in s.clusters {
                    orderedWorkInputs.append((c.id, c.text, s.topTileId))
                }
            }

            guard !orderedWorkInputs.isEmpty else {
                phase = .failed("Không phát hiện khung thoại nào trong toàn bộ chương vừa quét.")
                return
            }

            // 4. Sequential chunk translation (chunks of 45) with rolling 12-pair context + retry/backoff
            let chunkSize = 45
            var chunks: [[(id: Int, text: String)]] = []
            var offset = 0
            while offset < orderedWorkInputs.count {
                let end = min(orderedWorkInputs.count, offset + chunkSize)
                chunks.append(orderedWorkInputs[offset..<end].map { ($0.id, $0.text) })
                offset = end
            }

            var translatedMap: [Int: String] = [:]
            var contextPairs: [TranslatedBubblePair] = []
            phase = .translating(batchDone: 0, batchTotal: chunks.count)

            for (cIdx, chunk) in chunks.enumerated() {
                if Task.isCancelled || self.sessionId != activeSession { return }
                let inputs = chunk.map { OcrClusterInput(id: $0.id, text: $0.text) }
                let partial = try await Self.translateChunkWithRetry(inputs, cfg: cfg, previousContext: contextPairs)
                for (k, v) in partial {
                    translatedMap[k] = v
                }
                let batchContextPairs = chunk.compactMap { item -> TranslatedBubblePair? in
                    let vi = (partial[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !vi.isEmpty else { return nil }
                    return TranslatedBubblePair(original: item.text, translated: vi)
                }
                if !batchContextPairs.isEmpty {
                    contextPairs.append(contentsOf: batchContextPairs)
                    if contextPairs.count > 12 {
                        contextPairs.removeFirst(contextPairs.count - 12)
                    }
                }
                phase = .translating(batchDone: cIdx + 1, batchTotal: chunks.count)
            }

            guard !Task.isCancelled, self.sessionId == activeSession else { return }

            // 5. Render tight patches on all tiles + seams
            phase = .rendering(done: 0, total: detectOut.works.count)
            let finalTrans = translatedMap
            let rendered = try await Task.detached(priority: .userInitiated) { [weak self] in
                try Self.renderTilesAndSeamsToPatches(
                    works: detectOut.works,
                    seams: detectOut.seams,
                    translations: finalTrans,
                    cfg: cfg,
                    patchesDir: pDir,
                    onTileRendered: { done, tot in
                        Task { @MainActor [weak self] in
                            guard let self, self.sessionId == activeSession else { return }
                            self.phase = .rendering(done: done, total: tot)
                        }
                    }
                )
            }.value

            guard !Task.isCancelled, self.sessionId == activeSession else { return }

            for tileRes in rendered.tileResults {
                if let idx = tiles.firstIndex(where: { $0.id == tileRes.tileId }) {
                    tiles[idx].patches.append(contentsOf: tileRes.patches)
                    tiles[idx].pairs.append(contentsOf: tileRes.pairs)
                    tiles[idx].state = .done(bubbleCount: tiles[idx].pairs.count)
                }
            }
            for seamOut in rendered.seamOutputs {
                processedSeamKeys.insert(seamOut.seamKey)
                if let topIdx = tiles.firstIndex(where: { $0.id == seamOut.topTileId }) {
                    tiles[topIdx].patches.append(contentsOf: seamOut.topPatches)
                    tiles[topIdx].pairs.append(contentsOf: seamOut.pairs)
                    tiles[topIdx].state = .done(bubbleCount: tiles[topIdx].pairs.count)
                }
                if let botIdx = tiles.firstIndex(where: { $0.id == seamOut.botTileId }) {
                    tiles[botIdx].patches.append(contentsOf: seamOut.botPatches)
                }
            }
            for idx in tiles.indices where !tiles[idx].state.isDone {
                tiles[idx].state = .done(bubbleCount: tiles[idx].pairs.count)
            }

            phase = .completed
            presentReader = true
            prefetchAround(0)
        } catch is CancellationError {
            if self.sessionId == activeSession {
                phase = .idle
            }
        } catch {
            if self.sessionId == activeSession {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Adaptive Scroll Capture Fallback + Rust Stitch

    private func runAdaptiveScrollCaptureIntoTiles(
        sessionId activeSession: UUID,
        webController: MangaWebViewController,
        startMode: CaptureStartMode,
        tilesDir tDir: URL
    ) async throws {
        var initialScrollY = 0.0
        var chromeHidden = false

        defer {
            if chromeHidden {
                Task { @MainActor in
                    await webController.restoreAfterSnapshot()
                    await webController.scrollToY(initialScrollY)
                }
            }
        }

        let initialMetrics = await webController.getScrollMetrics()
        initialScrollY = initialMetrics.scrollY
        let startY = (startMode == .fromTop) ? 0.0 : initialMetrics.scrollY
        let vpH = max(320.0, initialMetrics.viewportH)
        let stepY = max(200.0, floor(vpH * 0.72))
        let remainingScroll = max(0.0, initialMetrics.maxScrollY - startY)
        let estimatedFrames = max(1, Int(ceil(remainingScroll / stepY)) + 1)

        phase = .scrolling(captured: 0, estimatedTotal: estimatedFrames)

        let prep = await webController.prepareCleanSnapshot(keepHidden: false)
        chromeHidden = true
        let cropRect = prep.cropRect
        let cropCssH = max(120.0, Double(cropRect.height))
        let targetWidth = min(max(Double(cropRect.width) * 2.2, 840.0), 1120.0)

        var frames: [CapturedFrame] = []
        var curY = startY
        var stagnantCount = 0
        var lastActualY = -1.0
        let maxFrames = 100
        var adaptiveDelayMs = 220

        while frames.count < maxFrames {
            if Task.isCancelled || self.sessionId != activeSession { throw CancellationError() }
            if stopEarlyRequested && !frames.isEmpty { break }

            var scrollInfo = await webController.scrollToY(curY)
            try await Task.sleep(for: .milliseconds(adaptiveDelayMs))
            if Task.isCancelled || self.sessionId != activeSession { throw CancellationError() }

            if !scrollInfo.allVisibleImagesLoaded {
                let waitDeadline = Date().addingTimeInterval(2.2)
                var waitedExtra = false
                while !scrollInfo.allVisibleImagesLoaded && Date() < waitDeadline {
                    waitedExtra = true
                    try await Task.sleep(for: .milliseconds(160))
                    if Task.isCancelled || self.sessionId != activeSession { throw CancellationError() }
                    scrollInfo = await webController.scrollToY(curY)
                }
                if waitedExtra {
                    adaptiveDelayMs = min(850, adaptiveDelayMs + 140)
                }
            } else {
                adaptiveDelayMs = max(200, adaptiveDelayMs - 30)
            }

            _ = await webController.prepareCleanSnapshot(keepHidden: true)

            if let snapImg = await webController.takeCleanSnapshot(cropRect: cropRect, targetWidth: targetWidth),
               let cg = snapImg.cgImage {
                if abs(scrollInfo.scrollY - lastActualY) < 2.0 && !frames.isEmpty {
                    stagnantCount += 1
                } else {
                    stagnantCount = 0
                    frames.append(CapturedFrame(cgImage: cg, scrollY: scrollInfo.scrollY))
                }
                lastActualY = scrollInfo.scrollY
            }

            let dynamicTotal = max(frames.count, Int(ceil(max(0.0, scrollInfo.maxScrollY - startY) / stepY)) + 1)
            phase = .scrolling(captured: frames.count, estimatedTotal: min(maxFrames, dynamicTotal))

            if stopEarlyRequested && !frames.isEmpty { break }
            if scrollInfo.scrollY >= scrollInfo.maxScrollY - 2.0 { break }
            if stagnantCount >= 2 { break }

            let nextY = min(scrollInfo.maxScrollY, curY + stepY)
            if nextY <= curY + 1.0 { break }
            curY = nextY
        }

        await webController.restoreAfterSnapshot()
        await webController.scrollToY(initialScrollY)
        chromeHidden = false

        guard !frames.isEmpty else { return }

        phase = .stitching(done: 0, total: frames.count)
        let stitchedBands = try await Task.detached(priority: .userInitiated) { [weak self] () -> [UIImage] in
            try Self.stitchFramesToBands(
                frames: frames,
                cropCssHeight: cropCssH,
                onProgress: { done, tot in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionId == activeSession else { return }
                        self.phase = .stitching(done: done, total: tot)
                    }
                }
            )
        }.value

        guard !Task.isCancelled, self.sessionId == activeSession else { return }

        var written: [PreparedTileInfo] = []
        for (idx, bandImg) in stitchedBands.enumerated() {
            guard let cg = bandImg.cgImage else { continue }
            let fileURL = tDir.appendingPathComponent(String(format: "tile_%04d.png", idx))
            guard Self.writeCGImageAsPNG(cg, to: fileURL) else { continue }
            let tile = ChapterTile(
                id: UUID(),
                index: idx,
                sourceImageIndex: idx,
                width: cg.width,
                height: cg.height,
                originalFileURL: fileURL,
                state: .pending,
                patches: [],
                pairs: []
            )
            written.append(PreparedTileInfo(tile: tile, cgImage: cg))
        }
        nextTileGlobalIndex = written.count
        tiles = written.map(\.tile)
        for info in written {
            originalCache.setObject(UIImage(cgImage: info.cgImage), forKey: info.tile.originalFileURL.path as NSString)
        }
    }

    // MARK: - Concurrent Ordered Downloader + Slicer

    private func streamDownloadedMedia(
        items: [ChapterMediaItem],
        tilesDir: URL,
        pageUrl: String,
        userAgent: String,
        cookieHeader: String?,
        webController: MangaWebViewController,
        sessionCheck: @escaping @MainActor () -> Bool,
        allowEarlyStop: @escaping @MainActor () -> Bool,
        onItemOrderedResult: @escaping @MainActor (Int, [PreparedTileInfo]) -> Bool
    ) async {
        let concurrency = 4
        var nextSubmit = 0
        var nextEmit = 0
        var buffered: [Int: Data?] = [:]
        var abortEarly = false

        await withTaskGroup(of: (Int, Data?).self) { group in
            func enqueueNext() {
                guard !abortEarly, nextSubmit < items.count else { return }
                let item = items[nextSubmit]
                let itemIdx = nextSubmit
                nextSubmit += 1
                group.addTask {
                    let data = await Self.downloadImageData(
                        item: item,
                        pageUrl: pageUrl,
                        userAgent: userAgent,
                        cookieHeader: cookieHeader,
                        webController: webController
                    )
                    return (itemIdx, data)
                }
            }

            let initial = min(concurrency, items.count)
            for _ in 0..<initial {
                if await allowEarlyStop() { break }
                enqueueNext()
            }

            while let (idx, data) = await group.next() {
                if !(await sessionCheck()) {
                    group.cancelAll()
                    return
                }
                buffered[idx] = data
                let shouldStopEarly = await allowEarlyStop()
                if !abortEarly && !shouldStopEarly {
                    enqueueNext()
                }

                while let readyOpt = buffered.removeValue(forKey: nextEmit) {
                    let currentIdx = nextEmit
                    nextEmit += 1

                    let slicedCGs: [CGImage]
                    if let imgData = readyOpt {
                        slicedCGs = await Task.detached(priority: .userInitiated) {
                            guard let norm = Self.normalizedCGImage(from: imgData) else { return [CGImage]() }
                            return Self.sliceImageIntoTiles(norm)
                        }.value
                    } else {
                        slicedCGs = []
                    }

                    if !(await sessionCheck()) {
                        group.cancelAll()
                        return
                    }

                    var infos: [PreparedTileInfo] = []
                    if !slicedCGs.isEmpty {
                        let startTileIdx = await MainActor.run {
                            let val = self.nextTileGlobalIndex
                            self.nextTileGlobalIndex += slicedCGs.count
                            return val
                        }
                        let diskInfos = await Task.detached(priority: .userInitiated) { () -> [PreparedTileInfo] in
                            var out: [PreparedTileInfo] = []
                            for (offset, cg) in slicedCGs.enumerated() {
                                let tileIdx = startTileIdx + offset
                                let url = tilesDir.appendingPathComponent(String(format: "tile_%04d.png", tileIdx))
                                guard Self.writeCGImageAsPNG(cg, to: url) else { continue }
                                let t = ChapterTile(
                                    id: UUID(),
                                    index: tileIdx,
                                    sourceImageIndex: currentIdx,
                                    width: cg.width,
                                    height: cg.height,
                                    originalFileURL: url,
                                    state: .pending,
                                    patches: [],
                                    pairs: []
                                )
                                out.append(PreparedTileInfo(tile: t, cgImage: cg))
                            }
                            return out
                        }.value
                        infos = diskInfos
                    }

                    let shouldContinue = await onItemOrderedResult(currentIdx, infos)
                    if !shouldContinue {
                        abortEarly = true
                        group.cancelAll()
                        return
                    }
                }
            }
        }
    }

    private nonisolated static func downloadImageData(
        item: ChapterMediaItem,
        pageUrl: String,
        userAgent: String,
        cookieHeader: String?,
        webController: MangaWebViewController
    ) async -> Data? {
        if item.kind == "http" || item.kind == "img",
           let url = URL(string: item.url),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 20
            if !pageUrl.isEmpty {
                req.setValue(pageUrl, forHTTPHeaderField: "Referer")
            }
            if !userAgent.isEmpty {
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            }
            if let cookieHeader, !cookieHeader.isEmpty {
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            req.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

            if let (data, resp) = try? await downloadSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               data.count > 256,
               UIImage(data: data) != nil {
                return data
            }
        }

        let fallbackData = await MainActor.run {
            webController
        }.fetchImageDataViaWebView(url: item.url, kind: item.kind, canvasId: item.canvasId)
        if let fallbackData, fallbackData.count > 256, UIImage(data: fallbackData) != nil {
            return fallbackData
        }
        return nil
    }

    // MARK: - Translation Chunking with Context & Retry

    private nonisolated static func translateChunkWithRetry(
        _ chunk: [OcrClusterInput],
        cfg: CaptureSettingsSnapshot,
        previousContext: [TranslatedBubblePair],
        maxRetries: Int = 2
    ) async throws -> [Int: String] {
        var attempt = 0
        var delaySec = 1.2
        while true {
            if Task.isCancelled { throw CancellationError() }
            do {
                return try await translateChunk(chunk, cfg: cfg, previousContext: previousContext)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let gemErr = error as? GeminiError, case .missingApiKey = gemErr {
                    throw gemErr
                }
                if let gemErr = error as? GeminiError, case .invalidUrl = gemErr {
                    throw gemErr
                }
                guard attempt < maxRetries else { throw error }
                attempt += 1
                try await Task.sleep(for: .seconds(delaySec))
                delaySec *= 2.1
            }
        }
    }

    private nonisolated static func translateChunk(
        _ chunk: [OcrClusterInput],
        cfg: CaptureSettingsSnapshot,
        previousContext: [TranslatedBubblePair]
    ) async throws -> [Int: String] {
        try await withCheckedThrowingContinuation { cont in
            if cfg.selectedModelId == "apple-translation" {
                AppleTranslationService.shared.translateClusters(
                    clusters: chunk,
                    sourceLanguageCode: cfg.offlineSourceLanguage
                ) { res in
                    cont.resume(with: res)
                }
            } else {
                GeminiTranslateService.shared.translateClusters(
                    clusters: chunk,
                    modelId: cfg.selectedModelId,
                    apiKey: cfg.apiKey,
                    translationStyle: cfg.translationStyle,
                    previousContext: previousContext
                ) { res in
                    cont.resume(with: res)
                }
            }
        }
    }

    // MARK: - Quiet-Row Tiling, Cross-Seam Processing & Patch Extraction (Pure Static Helpers)

    nonisolated static func findQuietCutY(
        in cgImage: CGImage,
        targetY: Int,
        searchRadius: Int = 220
    ) -> Int {
        let w = cgImage.width
        let h = cgImage.height
        let lo = max(20, min(h - 21, targetY - searchRadius))
        let hi = min(h - 20, max(20, targetY + searchRadius))
        guard lo < hi, w > 12 else {
            return max(1, min(h - 1, targetY))
        }

        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return max(1, min(h - 1, targetY))
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let xStep = max(2, min(8, w / 48))
        var bestY = max(lo, min(hi, targetY))
        var bestScore = Double.greatestFiniteMagnitude

        var y = lo
        while y <= hi {
            let rowOff = y * bytesPerRow
            let prevRowOff = max(0, y - 1) * bytesPerRow
            var energy = 0.0
            var samples = 0
            var prevLum = -1.0

            var x = 0
            while x < w {
                let off = rowOff + x * 4
                let r = Double(rgba[off])
                let g = Double(rgba[off + 1])
                let b = Double(rgba[off + 2])
                let lum = 0.299 * r + 0.587 * g + 0.114 * b

                let pOff = prevRowOff + x * 4
                let pLum = 0.299 * Double(rgba[pOff]) + 0.587 * Double(rgba[pOff + 1]) + 0.114 * Double(rgba[pOff + 2])

                if prevLum >= 0 {
                    energy += abs(lum - prevLum)
                }
                energy += abs(lum - pLum) * 0.65
                prevLum = lum
                samples += 1
                x += xStep
            }

            let avgEnergy = samples > 0 ? (energy / Double(samples)) : 0
            let distPenalty = Double(abs(y - targetY)) * 0.002
            let totalScore = avgEnergy + distPenalty
            if totalScore < bestScore {
                bestScore = totalScore
                bestY = y
            }
            y += 3
        }

        return bestY
    }

    nonisolated static func sliceImageIntoTiles(
        _ cgImage: CGImage,
        maxWidth: Int = 1120,
        maxTileHeight: Int = 2200,
        targetTileHeight: Int = 1800
    ) -> [CGImage] {
        let origW = cgImage.width
        let origH = cgImage.height
        guard origW >= 240, origH >= 70 else { return [] }
        let aspect = Double(origW) / Double(max(1, origH))
        if aspect > 4.6 && origH < 180 { return [] }

        let baseCG: CGImage
        if origW > maxWidth {
            let scale = Double(maxWidth) / Double(origW)
            let newH = max(1, Int((Double(origH) * scale).rounded()))
            if let resized = resizeCGImage(cgImage, width: maxWidth, height: newH) {
                baseCG = resized
            } else {
                baseCG = cgImage
            }
        } else {
            baseCG = cgImage
        }

        let w = baseCG.width
        let h = baseCG.height
        guard h > maxTileHeight else {
            return [baseCG]
        }

        var cutPoints: [Int] = [0]
        var curY = 0
        while h - curY > maxTileHeight {
            let idealCut = curY + targetTileHeight
            let cutY = findQuietCutY(in: baseCG, targetY: idealCut, searchRadius: 220)
            let safeCut = max(curY + 400, min(h - 240, cutY))
            if h - safeCut < 360 && (safeCut - curY + (h - safeCut)) <= maxTileHeight + 360 {
                break
            }
            cutPoints.append(safeCut)
            curY = safeCut
        }
        cutPoints.append(h)

        var out: [CGImage] = []
        for i in 0..<(cutPoints.count - 1) {
            let y1 = cutPoints[i]
            let y2 = cutPoints[i + 1]
            let segH = y2 - y1
            guard segH >= 40 else { continue }
            if let cropped = baseCG.cropping(to: CGRect(x: 0, y: y1, width: w, height: segH)) {
                out.append(cropped)
            }
        }
        return out
    }

    nonisolated static func mergeAndPadPatchRects(
        clusters: [TextCluster],
        translatedIds: Set<Int>,
        imageWidth: Int,
        imageHeight: Int,
        padding: CGFloat = 28.0,
        mergeGap: CGFloat = 8.0
    ) -> [CGRect] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        let bounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)

        var rects: [CGRect] = []
        for c in clusters where translatedIds.contains(c.id) {
            let baseRect = c.bubbleBox != nil ? c.box.union(c.bubbleBox!) : c.box
            let padded = baseRect.insetBy(dx: -padding, dy: -padding).intersection(bounds).integral
            if padded.width >= 4 && padded.height >= 4 {
                rects.append(padded)
            }
        }
        guard rects.count > 1 else { return rects }

        var merged = true
        while merged {
            merged = false
            var next: [CGRect] = []
            for r in rects {
                if let hitIdx = next.firstIndex(where: { $0.insetBy(dx: -mergeGap, dy: -mergeGap).intersects(r) }) {
                    next[hitIdx] = next[hitIdx].union(r).intersection(bounds).integral
                    merged = true
                } else {
                    next.append(r)
                }
            }
            rects = next
        }
        return rects
    }

    nonisolated static func extractPatches(
        from renderedCG: CGImage,
        rects: [CGRect],
        patchesDir: URL,
        prefix: String
    ) -> [TilePatch] {
        let w = CGFloat(renderedCG.width)
        let h = CGFloat(renderedCG.height)
        guard w > 1, h > 1 else { return [] }

        var patches: [TilePatch] = []
        for (idx, r) in rects.enumerated() {
            let clamped = r.intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
            guard clamped.width >= 4, clamped.height >= 4,
                  let cropped = renderedCG.cropping(to: clamped) else {
                continue
            }
            let fileURL = patchesDir.appendingPathComponent("\(prefix)_p\(idx).png")
            guard writeCGImageAsPNG(cropped, to: fileURL) else { continue }
            let normRect = CGRect(
                x: clamped.minX / w,
                y: clamped.minY / h,
                width: clamped.width / w,
                height: clamped.height / h
            )
            patches.append(TilePatch(id: "\(prefix)_p\(idx)", fileURL: fileURL, normalizedRect: normRect))
        }
        return patches
    }

    private nonisolated static func detectSeamSpanningClusters(
        topCG: CGImage,
        topTileWidth: Int,
        topTileHeight: Int,
        topClusters: inout [TextCluster],
        botCG: CGImage,
        botTileHeight: Int,
        botClusters: inout [TextCluster],
        seamKey: String,
        topTileIndex: Int,
        botTileIndex: Int,
        topTileId: UUID,
        botTileId: UUID,
        seamMarginPx: Int = 280,
        seamBaseId: Int,
        cfg: CaptureSettingsSnapshot
    ) throws -> SeamWorkItem? {
        guard topCG.width == botCG.width, topCG.height >= 120, botCG.height >= 120 else { return nil }
        let w = topCG.width

        let nearEdge = topClusters.contains { $0.box.maxY >= CGFloat(topCG.height - 28) }
            || botClusters.contains { $0.box.minY <= 28 }
        guard nearEdge else { return nil }

        let topH = min(seamMarginPx, topCG.height)
        let botH = min(seamMarginPx, botCG.height)
        guard let topCrop = topCG.cropping(to: CGRect(x: 0, y: topCG.height - topH, width: w, height: topH)),
              let botCrop = botCG.cropping(to: CGRect(x: 0, y: 0, width: w, height: botH)) else {
            return nil
        }

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let seamImg = UIGraphicsImageRenderer(size: CGSize(width: w, height: topH + botH), format: fmt).image { _ in
            UIImage(cgImage: topCrop).draw(in: CGRect(x: 0, y: 0, width: w, height: topH))
            UIImage(cgImage: botCrop).draw(in: CGRect(x: 0, y: topH, width: w, height: botH))
        }
        guard let seamCG = seamImg.cgImage else { return nil }

        let det = try MangaVisionInpainter.shared.detectTextClusters(
            cgImage: seamCG,
            detectorModelId: cfg.detectorModelId,
            ocrEngine: cfg.ocrEngine,
            offlineSourceLanguage: cfg.offlineSourceLanguage,
            verticalMangaText: cfg.verticalMangaText,
            groupSpeechBubbles: cfg.groupSpeechBubbles
        )

        let seamLineY = CGFloat(topH)
        let spanning = det.clusters.enumerated().compactMap { idx, c -> TextCluster? in
            guard c.box.minY < seamLineY - 6 && c.box.maxY > seamLineY + 6 else { return nil }
            return TextCluster(
                id: seamBaseId + idx,
                box: c.box,
                text: c.text,
                isVertical: c.isVertical,
                bubbleBox: c.bubbleBox,
                lineBoxes: c.lineBoxes
            )
        }
        guard !spanning.isEmpty else { return nil }

        let topOffset = CGFloat(topCG.height - topH)
        topClusters.removeAll { tc in
            let boxInSeam = tc.box.offsetBy(dx: 0, dy: -topOffset)
            return spanning.contains { sc in
                let inter = sc.box.intersection(boxInSeam)
                return !inter.isNull && (inter.width * inter.height) > 0.30 * (boxInSeam.width * boxInSeam.height)
            }
        }
        botClusters.removeAll { bc in
            let boxInSeam = bc.box.offsetBy(dx: 0, dy: seamLineY)
            return spanning.contains { sc in
                let inter = sc.box.intersection(boxInSeam)
                return !inter.isNull && (inter.width * inter.height) > 0.30 * (boxInSeam.width * boxInSeam.height)
            }
        }

        return SeamWorkItem(
            seamKey: seamKey,
            topTileIndex: topTileIndex,
            botTileIndex: botTileIndex,
            topTileId: topTileId,
            botTileId: botTileId,
            topTileWidth: topTileWidth,
            topTileHeight: topTileHeight,
            botTileHeight: botTileHeight,
            topH: topH,
            botH: botH,
            seamCG: seamCG,
            clusters: spanning,
            strokeMask: det.strokeMask
        )
    }

    private struct TileRenderOutput: Sendable {
        let tileId: UUID
        let patches: [TilePatch]
        let pairs: [TranslatedBubblePair]
    }

    private struct SeamRenderOutput: Sendable {
        let seamKey: String
        let topTileId: UUID
        let botTileId: UUID
        let topPatches: [TilePatch]
        let botPatches: [TilePatch]
        let pairs: [TranslatedBubblePair]
    }

    private nonisolated static func renderTilesAndSeamsToPatches(
        works: [DetectedTileWork],
        seams: [SeamWorkItem],
        translations: [Int: String],
        cfg: CaptureSettingsSnapshot,
        patchesDir: URL,
        onTileRendered: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> (tileResults: [TileRenderOutput], seamOutputs: [SeamRenderOutput]) {
        var tileResults: [TileRenderOutput] = []
        tileResults.reserveCapacity(works.count)

        for (idx, work) in works.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let translatedPairs: [TranslatedBubblePair] = work.clusters.compactMap { c in
                let vi = (translations[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !vi.isEmpty else { return nil }
                return TranslatedBubblePair(original: c.text, translated: vi)
            }
            let translatedIds = Set(work.clusters.compactMap { c -> Int? in
                let vi = (translations[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return vi.isEmpty ? nil : c.id
            })

            var patches: [TilePatch] = []
            if !translatedIds.isEmpty,
               let renderedImg = MangaVisionInpainter.shared.eraseAndOverlayText(
                   cgImage: work.cgImage,
                   clusters: work.clusters,
                   translations: translations,
                   inpaintModelId: cfg.inpaintModelId,
                   strokeMask: work.strokeMask,
                   preferredPtSize: cfg.translatedFontSize,
                   fontName: cfg.translatedFontName,
                   autoFontSizeBySource: cfg.autoFontSizeBySource,
                   comicUppercaseDialogue: cfg.comicUppercaseDialogue
               ),
               let renderedCG = renderedImg.cgImage {
                let rects = mergeAndPadPatchRects(
                    clusters: work.clusters,
                    translatedIds: translatedIds,
                    imageWidth: renderedCG.width,
                    imageHeight: renderedCG.height
                )
                patches = extractPatches(
                    from: renderedCG,
                    rects: rects,
                    patchesDir: patchesDir,
                    prefix: "tile_\(work.tile.index)"
                )
            }

            tileResults.append(TileRenderOutput(tileId: work.tile.id, patches: patches, pairs: translatedPairs))
            onTileRendered?(idx + 1, works.count)
        }

        var seamOutputs: [SeamRenderOutput] = []
        for s in seams {
            if Task.isCancelled { throw CancellationError() }
            let translatedIds = Set(s.clusters.compactMap { c -> Int? in
                let vi = (translations[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return vi.isEmpty ? nil : c.id
            })
            guard !translatedIds.isEmpty,
                  let renderedImg = MangaVisionInpainter.shared.eraseAndOverlayText(
                      cgImage: s.seamCG,
                      clusters: s.clusters,
                      translations: translations,
                      inpaintModelId: cfg.inpaintModelId,
                      strokeMask: s.strokeMask,
                      preferredPtSize: cfg.translatedFontSize,
                      fontName: cfg.translatedFontName,
                      autoFontSizeBySource: cfg.autoFontSizeBySource,
                      comicUppercaseDialogue: cfg.comicUppercaseDialogue
                  ),
                  let renderedCG = renderedImg.cgImage else {
                continue
            }

            let seamPairs = s.clusters.compactMap { c -> TranslatedBubblePair? in
                let vi = (translations[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !vi.isEmpty else { return nil }
                return TranslatedBubblePair(original: c.text, translated: vi)
            }

            let rects = mergeAndPadPatchRects(
                clusters: s.clusters,
                translatedIds: translatedIds,
                imageWidth: renderedCG.width,
                imageHeight: renderedCG.height
            )

            let w = CGFloat(renderedCG.width)
            let topZone = CGRect(x: 0, y: 0, width: w, height: CGFloat(s.topH))
            let botZone = CGRect(x: 0, y: CGFloat(s.topH), width: w, height: CGFloat(s.botH))
            let topBaseY = CGFloat(s.topTileHeight - s.topH)

            var topPatches: [TilePatch] = []
            var botPatches: [TilePatch] = []

            for (rIdx, r) in rects.enumerated() {
                let topInter = r.intersection(topZone).integral
                if topInter.width >= 4, topInter.height >= 2,
                   let topCrop = renderedCG.cropping(to: topInter) {
                    let prefix = "seam_\(s.topTileIndex)_\(s.botTileIndex)_t\(rIdx)"
                    let url = patchesDir.appendingPathComponent("\(prefix).png")
                    if writeCGImageAsPNG(topCrop, to: url) {
                        let norm = CGRect(
                            x: topInter.minX / CGFloat(s.topTileWidth),
                            y: (topBaseY + topInter.minY) / CGFloat(s.topTileHeight),
                            width: topInter.width / CGFloat(s.topTileWidth),
                            height: topInter.height / CGFloat(s.topTileHeight)
                        )
                        topPatches.append(TilePatch(id: prefix, fileURL: url, normalizedRect: norm))
                    }
                }

                let botInter = r.intersection(botZone).integral
                if botInter.width >= 4, botInter.height >= 2,
                   let botCrop = renderedCG.cropping(to: botInter) {
                    let prefix = "seam_\(s.topTileIndex)_\(s.botTileIndex)_b\(rIdx)"
                    let url = patchesDir.appendingPathComponent("\(prefix).png")
                    if writeCGImageAsPNG(botCrop, to: url) {
                        let norm = CGRect(
                            x: botInter.minX / CGFloat(s.topTileWidth),
                            y: (botInter.minY - CGFloat(s.topH)) / CGFloat(s.botTileHeight),
                            width: botInter.width / CGFloat(s.topTileWidth),
                            height: botInter.height / CGFloat(s.botTileHeight)
                        )
                        botPatches.append(TilePatch(id: prefix, fileURL: url, normalizedRect: norm))
                    }
                }
            }

            seamOutputs.append(SeamRenderOutput(
                seamKey: s.seamKey,
                topTileId: s.topTileId,
                botTileId: s.botTileId,
                topPatches: topPatches,
                botPatches: botPatches,
                pairs: seamPairs
            ))
        }

        return (tileResults, seamOutputs)
    }

    // MARK: - Low-level Image Helpers & Rust Stitcher

    private nonisolated static func normalizedCGImage(from data: Data) -> CGImage? {
        guard let ui = UIImage(data: data) else { return nil }
        if ui.imageOrientation == .up, let cg = ui.cgImage, cg.bitsPerComponent == 8 {
            return cg
        }
        let targetW = Int(ui.size.width * ui.scale)
        let targetH = Int(ui.size.height * ui.scale)
        guard targetW > 0, targetH > 0 else { return ui.cgImage }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: fmt).image { _ in
            ui.draw(in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        }.cgImage
    }

    private nonisolated static func resizeCGImage(_ cg: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private nonisolated static func writeCGImageAsPNG(_ cgImage: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        return CGImageDestinationFinalize(dest)
    }

    private struct StitchedSlice {
        let cgImage: CGImage
        let trimTopPx: Int
        let keepHeight: Int
    }

    private nonisolated static func extractCropRgba(cgImage: CGImage, srcRect: CGRect) -> (rgba: [UInt8], w: Int, h: Int)? {
        let cropped = cgImage.cropping(to: srcRect) ?? cgImage
        let w = cropped.width
        let h = cropped.height
        guard w > 0, h > 0 else { return nil }
        let bytesPerRow = w * 4
        var rgba = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (rgba, w, h)
    }

    private nonisolated static func stitchFramesToBands(
        frames: [CapturedFrame],
        cropCssHeight: Double,
        onProgress: @Sendable (Int, Int) -> Void
    ) throws -> [UIImage] {
        guard let first = frames.first else { return [] }
        let baseW = first.cgImage.width
        let pixelPerCssY = Double(first.cgImage.height) / max(1.0, cropCssHeight)

        var slices: [StitchedSlice] = [
            StitchedSlice(cgImage: first.cgImage, trimTopPx: 0, keepHeight: first.cgImage.height)
        ]
        var prevFrame = first
        onProgress(1, frames.count)

        for i in 1..<frames.count {
            if Task.isCancelled { throw CancellationError() }
            let currFrame = frames[i]
            let prevH = prevFrame.cgImage.height
            let currH = currFrame.cgImage.height

            let geomOverlapCss = prevFrame.scrollY + cropCssHeight - currFrame.scrollY
            let expectedPx = Int((geomOverlapCss * pixelPerCssY).rounded())

            if expectedPx >= currH - 8 {
                onProgress(i + 1, frames.count)
                continue
            }

            var chosenOverlap = 0
            if expectedPx > 12 {
                let minOv = max(12, Int(Double(expectedPx) * 0.45))
                let maxOv = min(min(prevH, currH) - 4, Int(Double(expectedPx) * 1.55))

                if minOv <= maxOv,
                   let prevBand = extractCropRgba(
                       cgImage: prevFrame.cgImage,
                       srcRect: CGRect(x: 0, y: prevH - maxOv, width: prevFrame.cgImage.width, height: maxOv)
                   ),
                   let currBand = extractCropRgba(
                       cgImage: currFrame.cgImage,
                       srcRect: CGRect(x: 0, y: 0, width: currFrame.cgImage.width, height: maxOv)
                   ) {
                    var confidence: Int32 = 0
                    let detected = prevBand.rgba.withUnsafeBufferPointer { pPtr in
                        currBand.rgba.withUnsafeBufferPointer { cPtr in
                            manga_find_vertical_overlap(
                                pPtr.baseAddress,
                                Int32(prevBand.w),
                                Int32(prevBand.h),
                                cPtr.baseAddress,
                                Int32(currBand.w),
                                Int32(currBand.h),
                                Int32(minOv),
                                Int32(maxOv),
                                &confidence
                            )
                        }
                    }
                    if confidence >= 450 {
                        chosenOverlap = Int(detected)
                    } else {
                        chosenOverlap = max(0, min(currH - 1, expectedPx))
                    }
                } else {
                    chosenOverlap = max(0, min(currH - 1, expectedPx))
                }
            }

            let keepH = currH - chosenOverlap
            if keepH > 8 {
                slices.append(StitchedSlice(cgImage: currFrame.cgImage, trimTopPx: chosenOverlap, keepHeight: keepH))
                prevFrame = currFrame
            }
            onProgress(i + 1, frames.count)
        }

        var bands: [UIImage] = []
        var bucket: [StitchedSlice] = []
        var bucketH = 0
        let maxBandH = 2200

        func flushBucket() {
            guard !bucket.isEmpty, bucketH > 0 else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let size = CGSize(width: baseW, height: bucketH)
            let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                var destY = 0
                for sl in bucket {
                    let clipRect = CGRect(x: 0, y: destY, width: baseW, height: sl.keepHeight)
                    let drawRect = CGRect(x: 0, y: destY - sl.trimTopPx, width: baseW, height: sl.cgImage.height)
                    ctx.cgContext.saveGState()
                    ctx.cgContext.clip(to: clipRect)
                    UIImage(cgImage: sl.cgImage).draw(in: drawRect)
                    ctx.cgContext.restoreGState()
                    destY += sl.keepHeight
                }
            }
            bands.append(img)
            bucket.removeAll()
            bucketH = 0
        }

        for sl in slices {
            if bucketH > 0 && bucketH + sl.keepHeight > maxBandH {
                flushBucket()
            }
            bucket.append(sl)
            bucketH += sl.keepHeight
        }
        flushBucket()

        return bands
    }

    // MARK: - Preview / Simulator Debug Fixtures

    static func makeSampleTranslatorForPreview() -> FullChapterTranslator {
        let translator = FullChapterTranslator()
        translator.populateSyntheticTiles(runningInLiveMode: true)
        return translator
    }

    #if DEBUG
    func loadPreviewSessionForDebug() {
        populateSyntheticTiles(runningInLiveMode: true)
        presentReader = true
    }
    #endif

    private func populateSyntheticTiles(runningInLiveMode: Bool) {
        resetActiveSessionState(keepError: false)
        guard prepareSessionDirectories(),
              let tDir = tilesDir,
              let pDir = patchesDir else {
            return
        }

        let size = CGSize(width: 780, height: 1080)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true

        func renderTile(bg: UIColor, headerLabel: String, caption: String) -> CGImage? {
            UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                bg.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIColor(white: 1.0, alpha: 0.08).setStroke()
                let panel = UIBezierPath(roundedRect: CGRect(x: 36, y: 36, width: 708, height: 1008), cornerRadius: 16)
                panel.lineWidth = 4
                panel.stroke()

                let bubbleRect = CGRect(x: 110, y: 260, width: 560, height: 240)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: bubbleRect).fill()
                UIColor.black.setStroke()
                let bStroke = UIBezierPath(ovalIn: bubbleRect)
                bStroke.lineWidth = 5
                bStroke.stroke()

                let p = NSMutableParagraphStyle()
                p.alignment = .center
                NSAttributedString(
                    string: caption,
                    attributes: [
                        .font: UIFont.boldSystemFont(ofSize: 38),
                        .foregroundColor: UIColor.black,
                        .paragraphStyle: p,
                    ]
                ).draw(in: bubbleRect.insetBy(dx: 48, dy: 70))

                NSAttributedString(
                    string: headerLabel,
                    attributes: [
                        .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
                        .foregroundColor: UIColor(white: 1.0, alpha: 0.45),
                    ]
                ).draw(at: CGPoint(x: 56, y: 56))
            }.cgImage
        }

        var sampleTiles: [ChapterTile] = []

        if let cg0 = renderTile(bg: UIColor(red: 0.14, green: 0.20, blue: 0.32, alpha: 1), headerLabel: "TRANG 1", caption: "これは夢なのか！？"),
           let patch0 = renderTile(bg: UIColor(red: 0.14, green: 0.20, blue: 0.32, alpha: 1), headerLabel: "TRANG 1", caption: "ĐÂY LÀ MƠ SAO?!") {
            let t0Url = tDir.appendingPathComponent("tile_0000.png")
            let p0Url = pDir.appendingPathComponent("tile_0_p0.png")
            let patchBox = CGRect(x: 95, y: 245, width: 590, height: 270)
            if Self.writeCGImageAsPNG(cg0, to: t0Url),
               let cropped = patch0.cropping(to: patchBox),
               Self.writeCGImageAsPNG(cropped, to: p0Url) {
                let norm = CGRect(
                    x: patchBox.minX / size.width,
                    y: patchBox.minY / size.height,
                    width: patchBox.width / size.width,
                    height: patchBox.height / size.height
                )
                sampleTiles.append(ChapterTile(
                    id: UUID(),
                    index: 0,
                    sourceImageIndex: 0,
                    width: Int(size.width),
                    height: Int(size.height),
                    originalFileURL: t0Url,
                    state: .done(bubbleCount: 1),
                    patches: [TilePatch(id: "tile_0_p0", fileURL: p0Url, normalizedRect: norm)],
                    pairs: [TranslatedBubblePair(original: "これは夢なのか！？", translated: "ĐÂY LÀ MƠ SAO?!")]
                ))
            }
        }

        if let cg1 = renderTile(bg: UIColor(red: 0.20, green: 0.16, blue: 0.28, alpha: 1), headerLabel: "TRANG 2", caption: "絶対に許さない！") {
            let t1Url = tDir.appendingPathComponent("tile_0001.png")
            if Self.writeCGImageAsPNG(cg1, to: t1Url) {
                sampleTiles.append(ChapterTile(
                    id: UUID(),
                    index: 1,
                    sourceImageIndex: 1,
                    width: Int(size.width),
                    height: Int(size.height),
                    originalFileURL: t1Url,
                    state: .translating,
                    patches: [],
                    pairs: []
                ))
            }
        }

        if let cg2 = renderTile(bg: UIColor(red: 0.16, green: 0.24, blue: 0.22, alpha: 1), headerLabel: "TRANG 3", caption: "次で決める…") {
            let t2Url = tDir.appendingPathComponent("tile_0002.png")
            if Self.writeCGImageAsPNG(cg2, to: t2Url) {
                sampleTiles.append(ChapterTile(
                    id: UUID(),
                    index: 2,
                    sourceImageIndex: 2,
                    width: Int(size.width),
                    height: Int(size.height),
                    originalFileURL: t2Url,
                    state: .failed("Quá thời gian chờ mạng"),
                    patches: [],
                    pairs: []
                ))
            }
        }

        tiles = sampleTiles
        totalMediaCount = 3
        downloadedMediaCount = 3
        downloadCompleted = !runningInLiveMode
        translationMode = runningInLiveMode ? .live : .classic
        phase = runningInLiveMode ? .liveActive(downloaded: 2, totalMedia: 3, translatedTiles: 1, totalTiles: 3) : .completed
    }
}
