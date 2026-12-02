import Foundation
import Observation
import UIKit

enum CaptureStartMode {
    case fromTop
    case fromCurrentPosition
}

enum FullChapterPhase: Equatable {
    case idle
    case scrolling(captured: Int, estimatedTotal: Int)
    case stitching(done: Int, total: Int)
    case detecting(done: Int, total: Int)
    case translating(batchDone: Int, batchTotal: Int)
    case rendering(done: Int, total: Int)
    case completed
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .scrolling, .stitching, .detecting, .translating, .rendering:
            return true
        case .idle, .completed, .failed:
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
        case .scrolling(let cap, let est):
            return "Đang cuộn & chụp khung (\(cap)/~\(max(cap, est)))..."
        case .stitching(let done, let total):
            return "Đang ghép nối Rust (\(done)/\(max(1, total)))..."
        case .detecting(let done, let total):
            return "Đang nhận diện & OCR (\(done)/\(max(1, total)))..."
        case .translating(let done, let total):
            return "Đang dịch thoại (\(done)/\(max(1, total)) lô)..."
        case .rendering(let done, let total):
            return "Đang xóa chữ & chèn thoại (\(done)/\(max(1, total)))..."
        case .completed:
            return "Đã dịch xong toàn bộ chương"
        case .failed(let msg):
            return msg
        }
    }

    var fraction: Double {
        switch self {
        case .idle: return 0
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
        case .completed: return 1.0
        case .failed: return 0
        }
    }
}

struct TranslatedChapterStrip: Identifiable {
    let id = UUID()
    let index: Int
    let originalImage: UIImage
    let translatedImage: UIImage
    let bubbleCount: Int
    let pairs: [TranslatedBubblePair]
}

@MainActor
@Observable
final class FullChapterTranslator {

    var phase: FullChapterPhase = .idle
    var translatedStrips: [TranslatedChapterStrip] = []
    var presentReader: Bool = false

    @ObservationIgnored
    private var activeTask: Task<Void, Never>?
    @ObservationIgnored
    private var stopScrollRequested: Bool = false

    func startFullChapter(
        webController: MangaWebViewController,
        settings: AppSettingsStore,
        startMode: CaptureStartMode
    ) {
        if phase.isBusy { return }

        guard settings.useAppleVisionOcr else {
            phase = .failed("OCR đang tắt trong Cài đặt.")
            return
        }
        if settings.selectedModel != .appleTranslationOffline &&
            settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .failed("Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt.")
            return
        }

        stopScrollRequested = false
        translatedStrips = []
        presentReader = false

        let snapshotParams = CaptureSettingsSnapshot(
            selectedModelId: settings.selectedModel.rawValue,
            inpaintModelId: settings.inpaintStrategy.rawValue,
            detectorModelId: settings.detectorStrategy.rawValue,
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

        activeTask = Task { [weak self] in
            guard let self = self else { return }
            await self.runPipeline(
                webController: webController,
                cfg: snapshotParams,
                startMode: startMode
            )
        }
    }

    func stopAndTranslateNow() {
        stopScrollRequested = true
    }

    func cancel() {
        stopScrollRequested = false
        activeTask?.cancel()
        activeTask = nil
        phase = .idle
    }

    func clearError() {
        if case .failed = phase {
            phase = .idle
        }
    }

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

    private struct DetectedBand: @unchecked Sendable {
        let bandIndex: Int
        let image: UIImage
        let cgImage: CGImage
        let clusters: [TextCluster]
        let strokeMask: [UInt8]?
    }

    private func runPipeline(
        webController: MangaWebViewController,
        cfg: CaptureSettingsSnapshot,
        startMode: CaptureStartMode
    ) async {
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

        do {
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
            let targetWidth = min(max(Double(cropRect.width) * 2.0, 720.0), 960.0)

            var frames: [CapturedFrame] = []
            var curY = startY
            var stagnantCount = 0
            var lastActualY = -1.0
            let maxFrames = 100

            while frames.count < maxFrames {
                if Task.isCancelled { return }
                if stopScrollRequested && !frames.isEmpty { break }

                var scrollInfo = await webController.scrollToY(curY)
                try await Task.sleep(for: .milliseconds(270))
                if Task.isCancelled { return }

                if !scrollInfo.allVisibleImagesLoaded {
                    try? await Task.sleep(for: .milliseconds(250))
                    scrollInfo = await webController.scrollToY(curY)
                }

                // Keep fixed headers suppressed as lazy content loads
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

                if stopScrollRequested && !frames.isEmpty { break }
                if scrollInfo.scrollY >= scrollInfo.maxScrollY - 2.0 { break }
                if stagnantCount >= 2 { break }

                let nextY = min(scrollInfo.maxScrollY, curY + stepY)
                if nextY <= curY + 1.0 { break }
                curY = nextY
            }

            await webController.restoreAfterSnapshot()
            await webController.scrollToY(initialScrollY)
            chromeHidden = false

            guard !frames.isEmpty else {
                phase = .failed("Không chụp được khung truyện nào từ trang web.")
                return
            }
            if Task.isCancelled { return }

            // Phase 2: Stitch frames using Rust SAD overlap matcher into memory-safe vertical bands
            let frameCount = frames.count
            phase = .stitching(done: 0, total: frameCount)
            let updateProgress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
                Task { @MainActor in
                    self?.phase = .stitching(done: done, total: total)
                }
            }
            let stitchedBands = try await Task.detached(priority: .userInitiated) { () -> [UIImage] in
                try Self.stitchFramesToBands(
                    frames: frames,
                    cropCssHeight: cropCssH,
                    onProgress: updateProgress
                )
            }.value

            if Task.isCancelled { return }
            guard !stitchedBands.isEmpty else {
                phase = .failed("Không ghép được dải ảnh từ các khung đã chụp.")
                return
            }

            // Phase 3: Detect + OCR all bands in reading order
            phase = .detecting(done: 0, total: stitchedBands.count)
            let detectedBands = try await Task.detached(priority: .userInitiated) { [weak self] () -> [DetectedBand] in
                var results: [DetectedBand] = []
                results.reserveCapacity(stitchedBands.count)
                for (bIdx, bandImg) in stitchedBands.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    guard let cg = bandImg.cgImage else { continue }
                    let det = try MangaVisionInpainter.shared.detectTextClusters(
                        cgImage: cg,
                        detectorModelId: cfg.detectorModelId,
                        ocrEngine: cfg.ocrEngine,
                        offlineSourceLanguage: cfg.offlineSourceLanguage,
                        verticalMangaText: cfg.verticalMangaText,
                        groupSpeechBubbles: cfg.groupSpeechBubbles
                    )
                    let baseId = bIdx * 10_000
                    let reindexed = det.clusters.enumerated().map { idx, c in
                        TextCluster(
                            id: baseId + idx,
                            box: c.box,
                            text: c.text,
                            isVertical: c.isVertical,
                            bubbleBox: c.bubbleBox,
                            lineBoxes: c.lineBoxes
                        )
                    }
                    results.append(DetectedBand(
                        bandIndex: bIdx,
                        image: bandImg,
                        cgImage: cg,
                        clusters: reindexed,
                        strokeMask: det.strokeMask
                    ))
                    let doneCount = bIdx + 1
                    Task { @MainActor [weak self] in
                        self?.phase = .detecting(done: doneCount, total: stitchedBands.count)
                    }
                }
                return results
            }.value

            if Task.isCancelled { return }

            let allInputs = detectedBands.flatMap { band in
                band.clusters.map { OcrClusterInput(id: $0.id, text: $0.text) }
            }

            guard !allInputs.isEmpty else {
                phase = .failed("Không phát hiện khung thoại nào trong toàn bộ chương vừa quét.")
                return
            }

            // Phase 4: Translate dialogue batches sequentially to preserve consistency without exceeding limits
            let chunkSize = 45
            var chunks: [[OcrClusterInput]] = []
            var offset = 0
            while offset < allInputs.count {
                let end = min(allInputs.count, offset + chunkSize)
                chunks.append(Array(allInputs[offset..<end]))
                offset = end
            }

            var translatedMap: [Int: String] = [:]
            phase = .translating(batchDone: 0, batchTotal: chunks.count)
            for (bIdx, chunk) in chunks.enumerated() {
                if Task.isCancelled { return }
                let partial = try await Self.translateChunk(chunk, cfg: cfg)
                for (k, v) in partial {
                    translatedMap[k] = v
                }
                phase = .translating(batchDone: bIdx + 1, batchTotal: chunks.count)
            }

            if Task.isCancelled { return }

            // Phase 5: Erase original text & render Vietnamese typography on each stitched band
            phase = .rendering(done: 0, total: detectedBands.count)
            let finalTranslations = translatedMap
            let strips = try await Task.detached(priority: .userInitiated) { [weak self] () -> [TranslatedChapterStrip] in
                var outStrips: [TranslatedChapterStrip] = []
                outStrips.reserveCapacity(detectedBands.count)
                for (idx, band) in detectedBands.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    let renderedImg: UIImage
                    let pairs: [TranslatedBubblePair]
                    if band.clusters.isEmpty {
                        renderedImg = band.image
                        pairs = []
                    } else {
                        pairs = band.clusters.map { c in
                            TranslatedBubblePair(
                                original: c.text,
                                translated: finalTranslations[c.id] ?? c.text
                            )
                        }
                        renderedImg = MangaVisionInpainter.shared.eraseAndOverlayText(
                            cgImage: band.cgImage,
                            clusters: band.clusters,
                            translations: finalTranslations,
                            inpaintModelId: cfg.inpaintModelId,
                            strokeMask: band.strokeMask,
                            preferredPtSize: cfg.translatedFontSize,
                            fontName: cfg.translatedFontName,
                            autoFontSizeBySource: cfg.autoFontSizeBySource,
                            comicUppercaseDialogue: cfg.comicUppercaseDialogue
                        ) ?? band.image
                    }
                    outStrips.append(TranslatedChapterStrip(
                        index: idx,
                        originalImage: band.image,
                        translatedImage: renderedImg,
                        bubbleCount: band.clusters.count,
                        pairs: pairs
                    ))
                    let doneCount = idx + 1
                    Task { @MainActor [weak self] in
                        self?.phase = .rendering(done: doneCount, total: detectedBands.count)
                    }
                }
                return outStrips
            }.value

            if Task.isCancelled { return }
            translatedStrips = strips
            phase = .completed
            presentReader = true
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private nonisolated static func translateChunk(
        _ chunk: [OcrClusterInput],
        cfg: CaptureSettingsSnapshot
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
                    translationStyle: cfg.translationStyle
                ) { res in
                    cont.resume(with: res)
                }
            }
        }
    }

    // MARK: - Rust Overlap Stitching into Memory-Safe Vertical Bands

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

        // Composite slices into seamless bands of max ~2400px height so UI/OCR RAM stays safe
        var bands: [UIImage] = []
        var bucket: [StitchedSlice] = []
        var bucketH = 0
        let maxBandH = 2400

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
}
