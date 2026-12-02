import UIKit
import Vision
import WebKit

struct TextCluster {
    let id: Int
    var box: CGRect       // Top-left pixel coordinates in image space
    var text: String
    var isVertical: Bool
    var bubbleBox: CGRect? = nil
    var lineBoxes: [CGRect] = []
}

struct TranslatedBubblePair {
    let original: String
    let translated: String
}

enum MangaPipelineError: LocalizedError {
    case imageDownloadFailed(String)
    case invalidImageData
    case noTextDetected
    case noTextDetectedWithHint(String)

    var errorDescription: String? {
        switch self {
        case .imageDownloadFailed(let msg):
            return "Không tải được ảnh: \(msg)"
        case .invalidImageData:
            return "Dữ liệu ảnh không hợp lệ."
        case .noTextDetected:
            return "Apple Vision không phát hiện chữ nào trong đoạn vừa chụp."
        case .noTextDetectedWithHint(let hint):
            return hint
        }
    }
}

final class MangaVisionInpainter {

    static let shared = MangaVisionInpainter()
    private init() {}

    /// Downloads image bytes using the WebView's cookies + Referer, or decodes inline data URL.
    func fetchImageData(
        imageUrl: String,
        refererUrl: String?,
        inlineDataUrl: String?,
        cookieStore: WKHTTPCookieStore?,
        userAgent: String?,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        if let inline = inlineDataUrl, inline.hasPrefix("data:image/"),
           let commaIndex = inline.firstIndex(of: ",") {
            let base64Str = String(inline[inline.index(after: commaIndex)...])
            if let decoded = Data(base64Encoded: base64Str, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                completion(.success(decoded))
                return
            }
        }

        if imageUrl.hasPrefix("data:image/"), let commaIndex = imageUrl.firstIndex(of: ",") {
            let base64Str = String(imageUrl[imageUrl.index(after: commaIndex)...])
            if let decoded = Data(base64Encoded: base64Str, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                completion(.success(decoded))
                return
            }
        }

        guard let url = URL(string: imageUrl) else {
            completion(.failure(MangaPipelineError.imageDownloadFailed("URL ảnh không hợp lệ")))
            return
        }

        let performRequest: ([HTTPCookie]) -> Void = { cookies in
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 25)
            if let referer = refererUrl, !referer.isEmpty {
                req.setValue(referer, forHTTPHeaderField: "Referer")
            }
            if let ua = userAgent, !ua.isEmpty {
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            if !cookies.isEmpty {
                let headers = HTTPCookie.requestHeaderFields(with: cookies)
                for (k, v) in headers {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }

            URLSession.shared.dataTask(with: req) { data, response, error in
                if let error = error {
                    completion(.failure(MangaPipelineError.imageDownloadFailed(error.localizedDescription)))
                    return
                }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let data = data, !data.isEmpty, code >= 200 && code < 400 else {
                    completion(.failure(MangaPipelineError.imageDownloadFailed("HTTP \(code)")))
                    return
                }
                completion(.success(data))
            }.resume()
        }

        if let cookieStore = cookieStore {
            DispatchQueue.main.async {
                cookieStore.getAllCookies { cookies in
                    performRequest(cookies)
                }
            }
        } else {
            performRequest([])
        }
    }

    /// Runs iOS 18+ Apple Vision OCR & optional `manga-ocr` ONNX recognition on an in-memory UIImage,
    /// sends ONLY the recognized text strings to Gemini or on-device Apple Translation,
    /// erases original text, and overlays Vietnamese text.
    func translateSnapshotUIImage(
        _ uiImage: UIImage,
        modelId: String,
        inpaintModelId: String = "coregraphics-smart",
        detectorModelId: String = "vision-only",
        ocrEngine: String = "auto",
        apiKey: String,
        translationStyle: String,
        offlineSourceLanguage: String = "auto",
        fontSizeScale: Double,
        fontName: String,
        autoFontSizeBySource: Bool = true,
        comicUppercaseDialogue: Bool = true,
        verticalMangaText: Bool,
        groupSpeechBubbles: Bool,
        onDetectedPreview: (([CGRect]) -> Void)? = nil,
        completion: @escaping (Result<(Data, Int, [TranslatedBubblePair]), Error>) -> Void
    ) {
        guard let cgImage = uiImage.cgImage else {
            completion(.failure(MangaPipelineError.invalidImageData))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let detected = try self.detectTextClusters(
                    cgImage: cgImage,
                    detectorModelId: detectorModelId,
                    ocrEngine: ocrEngine,
                    offlineSourceLanguage: offlineSourceLanguage,
                    verticalMangaText: verticalMangaText,
                    groupSpeechBubbles: groupSpeechBubbles
                )
                let clusters = detected.clusters

                guard !clusters.isEmpty else {
                    completion(.failure(MangaPipelineError.noTextDetected))
                    return
                }

                if let previewCb = onDetectedPreview {
                    let imgW = CGFloat(max(1, cgImage.width))
                    let imgH = CGFloat(max(1, cgImage.height))
                    let rawLines = clusters.flatMap { $0.lineBoxes.isEmpty ? [$0.box] : $0.lineBoxes }
                    let normalized = rawLines.map { r in
                        CGRect(
                            x: max(0, min(1, r.minX / imgW)),
                            y: max(0, min(1, r.minY / imgH)),
                            width: max(0.01, min(1, r.width / imgW)),
                            height: max(0.01, min(1, r.height / imgH))
                        )
                    }
                    DispatchQueue.main.async {
                        previewCb(normalized)
                    }
                }

                let inputs = clusters.map { OcrClusterInput(id: $0.id, text: $0.text) }

                let handleTranslationResult: (Result<[Int: String], Error>) -> Void = { result in
                    switch result {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let translatedMap):
                        DispatchQueue.global(qos: .userInitiated).async {
                            let pairs = clusters.map { c in
                                TranslatedBubblePair(
                                    original: c.text,
                                    translated: translatedMap[c.id] ?? c.text
                                )
                            }
                            guard let rendered = self.eraseAndOverlayText(
                                cgImage: cgImage,
                                clusters: clusters,
                                translations: translatedMap,
                                inpaintModelId: inpaintModelId,
                                strokeMask: detected.strokeMask,
                                preferredPtSize: fontSizeScale,
                                fontName: fontName,
                                autoFontSizeBySource: autoFontSizeBySource,
                                comicUppercaseDialogue: comicUppercaseDialogue
                            ), let outData = rendered.jpegData(compressionQuality: 0.92) else {
                                completion(.failure(MangaPipelineError.invalidImageData))
                                return
                            }
                            completion(.success((outData, clusters.count, pairs)))
                        }
                    }
                }

                if modelId == "apple-translation" {
                    AppleTranslationService.shared.translateClusters(
                        clusters: inputs,
                        sourceLanguageCode: offlineSourceLanguage,
                        completion: handleTranslationResult
                    )
                } else {
                    // Send ONLY text strings to Gemini (never send the image!)
                    GeminiTranslateService.shared.translateClusters(
                        clusters: inputs,
                        modelId: modelId,
                        apiKey: apiKey,
                        translationStyle: translationStyle,
                        completion: handleTranslationResult
                    )
                }
            } catch {
                completion(.failure(error))
            }
        }
    }

    func detectTextClusters(
        cgImage: CGImage,
        detectorModelId: String,
        ocrEngine: String = "auto",
        offlineSourceLanguage: String = "auto",
        verticalMangaText: Bool,
        groupSpeechBubbles: Bool
    ) throws -> (clusters: [TextCluster], strokeMask: [UInt8]?) {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)

        // 1. Run CoreML detectors according to strategy
        var rtdetrRes: MangaDetectionResult?
        var dbLineBoxes: [CGRect] = []
        var segRes: MangaDetectionResult?

        switch detectorModelId {
        case "vision-only":
            break
        case "comic-text-detector":
            segRes = ComicTextDetectorOnnx.shared.detect(cgImage: cgImage)
            if PPOCRDetCoreML.shared.isAvailable {
                dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
            }
        case "bubble-detector":
            rtdetrRes = RTDETRBubbleDetectorCoreML.shared.detect(cgImage: cgImage)
            if PPOCRDetCoreML.shared.isAvailable {
                dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
            }
        case "hybrid-quality":
            rtdetrRes = RTDETRBubbleDetectorCoreML.shared.detect(cgImage: cgImage)
            dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
            segRes = ComicTextDetectorOnnx.shared.detect(cgImage: cgImage)
        default: // "hybrid-ai"
            rtdetrRes = RTDETRBubbleDetectorCoreML.shared.detect(cgImage: cgImage)
            dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
        }

        let strokeMask = segRes?.strokeMask

        // 2. Run Apple Vision probe / fallback (gives fast language probe + English/SFX cross-check)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = (offlineSourceLanguage == "auto")
        switch offlineSourceLanguage {
        case "ja": request.recognitionLanguages = ["ja-JP", "en-US"]
        case "ko": request.recognitionLanguages = ["ko-KR", "en-US"]
        case "zh-Hans": request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        case "en": request.recognitionLanguages = ["en-US"]
        default: request.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
        }
        // False keeps short SFX and stylized comic fonts from getting dropped.
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([request])

        struct RawObs {
            let rect: CGRect
            let text: String
            let confidence: Float
        }

        var visionRawList: [RawObs] = []
        for obs in (request.results ?? []) {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, candidate.confidence >= 0.10 else { continue }
            let bb = obs.boundingBox
            let rect = CGRect(
                x: bb.minX * imgW,
                y: (1.0 - bb.maxY) * imgH,
                width: bb.width * imgW,
                height: bb.height * imgH
            )
            if rect.width < 6 || rect.height < 6 { continue }
            visionRawList.append(RawObs(rect: rect, text: trimmed, confidence: candidate.confidence))
        }

        func hasKana(_ str: String) -> Bool {
            str.unicodeScalars.contains { s in
                let v = s.value
                return (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v)
            }
        }

        func hasHan(_ str: String) -> Bool {
            str.unicodeScalars.contains { s in
                let v = s.value
                return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            }
        }

        func hasHangul(_ str: String) -> Bool {
            str.unicodeScalars.contains { s in
                let v = s.value
                return (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v)
            }
        }

        func isPureAsciiPrintable(_ str: String) -> Bool {
            let nonSpace = str.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            guard !nonSpace.isEmpty else { return false }
            let hasLetterOrDigit = nonSpace.contains {
                ($0.value >= 65 && $0.value <= 90)
                    || ($0.value >= 97 && $0.value <= 122)
                    || ($0.value >= 48 && $0.value <= 57)
            }
            return hasLetterOrDigit && nonSpace.allSatisfy { $0.value < 128 }
        }

        func ioa(_ inner: CGRect, inside outer: CGRect) -> CGFloat {
            let inter = inner.intersection(outer)
            guard !inter.isNull, !inter.isEmpty else { return 0 }
            let area = max(1.0, inner.width * inner.height)
            return (inter.width * inter.height) / area
        }

        func deduplicateBoxes(_ boxes: [CGRect], iouThresh: CGFloat = 0.62) -> [CGRect] {
            var kept: [CGRect] = []
            for b in boxes.sorted(by: { ($0.width * $0.height) > ($1.width * $1.height) }) {
                let dup = kept.contains { k in
                    let inter = b.intersection(k)
                    guard !inter.isNull, !inter.isEmpty else { return false }
                    let ia = inter.width * inter.height
                    let minA = min(b.width * b.height, k.width * k.height)
                    return minA > 0 && (ia / minA) >= iouThresh
                }
                if !dup { kept.append(b) }
            }
            return kept
        }

        func groupNearbyRects(_ rects: [CGRect]) -> [[CGRect]] {
            guard !rects.isEmpty else { return [] }
            let n = rects.count
            var parent = Array(0..<n)
            func find(_ x: Int) -> Int {
                var v = x
                while parent[v] != v { parent[v] = parent[parent[v]]; v = parent[v] }
                return v
            }
            func unite(_ a: Int, _ b: Int) {
                let ra = find(a), rb = find(b)
                if ra != rb { parent[rb] = ra }
            }
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let r1 = rects[i], r2 = rects[j]
                    let refUnit = max(min(r1.height, r1.width), min(r2.height, r2.width), 16)
                    let gapX = max(refUnit * 1.15, imgW * 0.024)
                    let gapY = max(refUnit * 1.35, imgH * 0.022)
                    let hOverlap = !CGRect(x: r1.minX - gapX, y: 0, width: r1.width + gapX * 2, height: 1)
                        .intersection(CGRect(x: r2.minX, y: 0, width: r2.width, height: 1)).isNull
                        || abs(r1.midX - r2.midX) <= max(r1.width, r2.width) * 0.55
                    if hOverlap && r1.insetBy(dx: -gapX, dy: -gapY).intersects(r2) {
                        let merged = r1.union(r2)
                        if merged.width < imgW * 0.78 && merged.height < imgH * 0.45 {
                            unite(i, j)
                        }
                    }
                }
            }
            var buckets: [Int: [CGRect]] = [:]
            for i in 0..<n { buckets[find(i), default: []].append(rects[i]) }
            return Array(buckets.values)
        }

        func orderedLines(_ lines: [CGRect], isVertical: Bool) -> [CGRect] {
            lines.sorted { a, b in
                if isVertical {
                    if abs(a.midX - b.midX) > 12 { return a.midX > b.midX }
                    return a.minY < b.minY
                } else {
                    if abs(a.minY - b.minY) > 12 { return a.minY < b.minY }
                    return a.minX < b.minX
                }
            }
        }

        // Pure vision-only fallback path (also supports groupSpeechBubbles == false with Vision lines)
        let hasAiRegions = (rtdetrRes.map { !$0.bubbleBoxes.isEmpty || !$0.textBoxes.isEmpty || !$0.freeTextBoxes.isEmpty } ?? false)
            || (segRes.map { !$0.textBoxes.isEmpty } ?? false)
            || !dbLineBoxes.isEmpty

        if detectorModelId == "vision-only" || !hasAiRegions {
            guard !visionRawList.isEmpty else { return ([], strokeMask) }
            if !groupSpeechBubbles {
                let clusters = visionRawList.enumerated().map { idx, item in
                    TextCluster(
                        id: idx,
                        box: item.rect,
                        text: item.text,
                        isVertical: item.rect.height > item.rect.width * 1.25,
                        lineBoxes: [item.rect]
                    )
                }
                return (clusters, strokeMask)
            }
            let rects = visionRawList.map(\.rect)
            let groupedIndices: [[Int]] = {
                let n = rects.count
                var parent = Array(0..<n)
                func find(_ x: Int) -> Int {
                    var v = x
                    while parent[v] != v { parent[v] = parent[parent[v]]; v = parent[v] }
                    return v
                }
                for i in 0..<n {
                    for j in (i + 1)..<n {
                        let r1 = rects[i], r2 = rects[j]
                        let refUnit = max(min(r1.height, r1.width), min(r2.height, r2.width), 18)
                        let gapX = max(refUnit * 1.25, imgW * 0.028)
                        let gapY = max(refUnit * 1.40, imgH * 0.025)
                        let hClose = !CGRect(x: r1.minX - gapX, y: 0, width: r1.width + gapX * 2, height: 1)
                            .intersection(CGRect(x: r2.minX, y: 0, width: r2.width, height: 1)).isNull
                            || abs(r1.midX - r2.midX) <= max(r1.width, r2.width) * 0.55
                        if hClose && r1.insetBy(dx: -gapX, dy: -gapY).intersects(r2) {
                            let m = r1.union(r2)
                            if m.width < imgW * 0.78 && m.height < imgH * 0.46 {
                                let ra = find(i), rb = find(j)
                                if ra != rb { parent[rb] = ra }
                            }
                        }
                    }
                }
                var map: [Int: [Int]] = [:]
                for i in 0..<n { map[find(i), default: []].append(i) }
                return Array(map.values)
            }()

            let sorted = groupedIndices.sorted { g1, g2 in
                let b1 = g1.reduce(CGRect.null) { $0.union(visionRawList[$1].rect) }
                let b2 = g2.reduce(CGRect.null) { $0.union(visionRawList[$1].rect) }
                if abs(b1.minY - b2.minY) > 40 { return b1.minY < b2.minY }
                return verticalMangaText ? (b1.maxX > b2.maxX) : (b1.minX < b2.minX)
            }
            let preferJapaneseOcr = ocrEngine != "apple-vision"
                && (offlineSourceLanguage == "ja" || (offlineSourceLanguage == "auto" && visionRawList.contains { hasKana($0.text) }))
            let preferKoreanOcr = ocrEngine != "apple-vision" && offlineSourceLanguage == "ko"
            let preferChineseOcr = ocrEngine != "apple-vision" && offlineSourceLanguage == "zh-Hans"

            let clusters = sorted.enumerated().map { idx, idxs -> TextCluster in
                let members = idxs.map { visionRawList[$0] }
                let avgV = members.filter { $0.rect.height > $0.rect.width * 1.15 }.count >= (members.count + 1) / 2
                let ordered = members.sorted { a, b in
                    if verticalMangaText && avgV {
                        if abs(a.rect.midX - b.rect.midX) > 12 { return a.rect.midX > b.rect.midX }
                        return a.rect.minY < b.rect.minY
                    }
                    if abs(a.rect.minY - b.rect.minY) > 12 { return a.rect.minY < b.rect.minY }
                    return a.rect.minX < b.rect.minX
                }
                let uBox = members.reduce(CGRect.null) { $0.union($1.rect) }
                let visionText = ordered.map(\.text).joined(separator: " ")
                let avgConf = members.map(\.confidence).reduce(0, +) / Float(max(1, members.count))

                var resolvedText = visionText
                if preferJapaneseOcr && !isPureAsciiPrintable(visionText) && MangaOcrService.shared.isModelReady {
                    let cropRect = uBox.insetBy(dx: -4, dy: -4).intersection(imgBounds).integral
                    if cropRect.width >= 10, cropRect.height >= 10, let subCg = cgImage.cropping(to: cropRect),
                       let mangaText = MangaOcrService.shared.recognize(cropCgImage: subCg), !mangaText.isEmpty {
                        resolvedText = mangaText
                    }
                } else if preferKoreanOcr && !isPureAsciiPrintable(visionText) && BrainOcrCoreML.shared.isAvailable && avgConf < 0.78 {
                    var pieces: [String] = []
                    for m in ordered {
                        let r = m.rect.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                        if r.width >= 8, r.height >= 6, let lc = cgImage.cropping(to: r),
                           let ko = BrainOcrCoreML.shared.recognize(cropCgImage: lc), ko.confidence >= 0.42 {
                            pieces.append(ko.text)
                        } else {
                            pieces.append(m.text)
                        }
                    }
                    let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { resolvedText = joined }
                } else if preferChineseOcr && !isPureAsciiPrintable(visionText) && PPOCRRecCoreML.shared.isAvailable && avgConf < 0.78 {
                    var pieces: [String] = []
                    for m in ordered {
                        let r = m.rect.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                        if r.width >= 8, r.height >= 6, let lc = cgImage.cropping(to: r),
                           let zh = PPOCRRecCoreML.shared.recognize(cropCgImage: lc), zh.confidence >= 0.35 {
                            pieces.append(zh.text)
                        } else {
                            pieces.append(m.text)
                        }
                    }
                    let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { resolvedText = joined }
                }

                return TextCluster(
                    id: idx,
                    box: uBox,
                    text: resolvedText,
                    isVertical: avgV,
                    bubbleBox: nil,
                    lineBoxes: ordered.map(\.rect)
                )
            }
            return (clusters, strokeMask)
        }

        // 3. Construct tight OCR targets without dropping RT-DETR `text_bubble` or `dbLineBoxes`!
        struct OcrTarget {
            let ocrCropRect: CGRect
            let layoutBubbleBox: CGRect?
            let lineBoxes: [CGRect]
            let isFreeText: Bool
        }

        var targets: [OcrTarget] = []
        var usedDbIndices = Set<Int>()
        let bubbleBoxes = deduplicateBoxes(rtdetrRes?.bubbleBoxes ?? [], iouThresh: 0.65)
        let textBubbleBoxes = deduplicateBoxes((rtdetrRes?.textBoxes ?? []) + (segRes?.textBoxes ?? []), iouThresh: 0.60)
        let freeTextBoxes = deduplicateBoxes(rtdetrRes?.freeTextBoxes ?? [], iouThresh: 0.58)
        var usedTextBubbleIndices = Set<Int>()

        // 3a. Bubbles first: extract tight `text_bubble` crops inside each bubble (supports double bubbles!).
        for bubble in bubbleBoxes {
            let expandedBubble = bubble.insetBy(dx: -4, dy: -4)
            var innerTextIndices: [Int] = []
            for (tIdx, tb) in textBubbleBoxes.enumerated() where !usedTextBubbleIndices.contains(tIdx) {
                if expandedBubble.contains(CGPoint(x: tb.midX, y: tb.midY)) || ioa(tb, inside: expandedBubble) >= 0.45 {
                    innerTextIndices.append(tIdx)
                }
            }
            innerTextIndices.forEach { usedTextBubbleIndices.insert($0) }

            var innerDbIndices: [Int] = []
            for (dIdx, db) in dbLineBoxes.enumerated() where !usedDbIndices.contains(dIdx) {
                if expandedBubble.contains(CGPoint(x: db.midX, y: db.midY)) || ioa(db, inside: expandedBubble) >= 0.45 {
                    innerDbIndices.append(dIdx)
                }
            }

            if !innerTextIndices.isEmpty {
                let innerRects = deduplicateBoxes(innerTextIndices.map { textBubbleBoxes[$0] }, iouThresh: 0.62)
                for tb in innerRects {
                    var tbLines: [CGRect] = []
                    for dIdx in innerDbIndices where !usedDbIndices.contains(dIdx) {
                        let db = dbLineBoxes[dIdx]
                        if tb.insetBy(dx: -8, dy: -8).contains(CGPoint(x: db.midX, y: db.midY)) || ioa(db, inside: tb.insetBy(dx: -8, dy: -8)) >= 0.45 {
                            tbLines.append(db)
                            usedDbIndices.insert(dIdx)
                        }
                    }
                    let crop = tb.insetBy(dx: -4, dy: -4).intersection(imgBounds)
                    let layoutBox = (innerRects.count == 1)
                        ? bubble
                        : tb.insetBy(dx: -10, dy: -10).intersection(bubble)
                    if crop.width >= 10, crop.height >= 10 {
                        targets.append(OcrTarget(
                            ocrCropRect: crop,
                            layoutBubbleBox: layoutBox.isNull ? bubble : layoutBox,
                            lineBoxes: tbLines,
                            isFreeText: false
                        ))
                    }
                }
                innerDbIndices.forEach { usedDbIndices.insert($0) }
            } else if !innerDbIndices.isEmpty {
                let matchedDb = innerDbIndices.map { dbLineBoxes[$0] }
                innerDbIndices.forEach { usedDbIndices.insert($0) }
                let dbUnion = matchedDb.reduce(CGRect.null) { $0.union($1) }
                let crop = dbUnion.insetBy(dx: -4, dy: -4).intersection(imgBounds)
                if crop.width >= 10, crop.height >= 10 {
                    targets.append(OcrTarget(
                        ocrCropRect: crop,
                        layoutBubbleBox: bubble,
                        lineBoxes: matchedDb,
                        isFreeText: false
                    ))
                }
            } else {
                // Inner 82% of bubble avoids dark perimeter strokes diluting OCR crop.
                let insetX = bubble.width * 0.09
                let insetY = bubble.height * 0.09
                let crop = bubble.insetBy(dx: insetX, dy: insetY).intersection(imgBounds)
                if crop.width >= 12, crop.height >= 12 {
                    targets.append(OcrTarget(
                        ocrCropRect: crop,
                        layoutBubbleBox: bubble,
                        lineBoxes: [],
                        isFreeText: false
                    ))
                }
            }
        }

        // 3b. Uncovered `text_bubble` / Seg regions + `text_free` boxes
        let leftoverTextBubbles = textBubbleBoxes.enumerated().compactMap { usedTextBubbleIndices.contains($0.offset) ? nil : $0.element }
        let rawFreeCandidates = deduplicateBoxes(leftoverTextBubbles + freeTextBoxes, iouThresh: 0.52)
        for fb in rawFreeCandidates {
            let coveredByExisting = targets.contains { t in
                ioa(fb, inside: t.layoutBubbleBox ?? t.ocrCropRect) >= 0.55
            }
            if coveredByExisting { continue }

            var matchedDb: [CGRect] = []
            for (dIdx, db) in dbLineBoxes.enumerated() where !usedDbIndices.contains(dIdx) {
                let exp = fb.insetBy(dx: -6, dy: -6)
                if exp.contains(CGPoint(x: db.midX, y: db.midY)) || ioa(db, inside: exp) >= 0.45 {
                    matchedDb.append(db)
                    usedDbIndices.insert(dIdx)
                }
            }
            let crop = fb.insetBy(dx: -4, dy: -4).intersection(imgBounds)
            if crop.width >= 10, crop.height >= 10 {
                targets.append(OcrTarget(
                    ocrCropRect: crop,
                    layoutBubbleBox: nil,
                    lineBoxes: matchedDb,
                    isFreeText: true
                ))
            }
        }

        // 3c. Rescue orphan `PPOCRDet` lines missed by RT-DETR (e.g. small free text or extreme aspect crops)
        let orphanDbRects = dbLineBoxes.enumerated().compactMap { idx, db -> CGRect? in
            if usedDbIndices.contains(idx) { return nil }
            let covered = targets.contains { ioa(db, inside: $0.layoutBubbleBox ?? $0.ocrCropRect) >= 0.35 }
            return covered ? nil : db
        }
        for grp in groupNearbyRects(orphanDbRects) {
            let uBox = grp.reduce(CGRect.null) { $0.union($1) }
            guard uBox.width >= 10, uBox.height >= 8 else { continue }
            if uBox.width > imgW * 0.88 && uBox.height < 18 { continue }
            let crop = uBox.insetBy(dx: -4, dy: -4).intersection(imgBounds)
            targets.append(OcrTarget(
                ocrCropRect: crop,
                layoutBubbleBox: nil,
                lineBoxes: grp,
                isFreeText: true
            ))
        }

        // 3d. Also rescue any strong Apple Vision observations not covered by AI targets (e.g. heavily stylized SFX)
        let orphanVision = visionRawList.filter { obs in
            !targets.contains { t in
                let region = (t.layoutBubbleBox ?? t.ocrCropRect).insetBy(dx: -6, dy: -6)
                return region.contains(CGPoint(x: obs.rect.midX, y: obs.rect.midY)) || ioa(obs.rect, inside: region) >= 0.35
            }
        }
        if !orphanVision.isEmpty {
            let grpRects = groupNearbyRects(orphanVision.map(\.rect))
            for grp in grpRects {
                let uBox = grp.reduce(CGRect.null) { $0.union($1) }
                guard uBox.width >= 10, uBox.height >= 10 else { continue }
                let crop = uBox.insetBy(dx: -4, dy: -4).intersection(imgBounds)
                targets.append(OcrTarget(
                    ocrCropRect: crop,
                    layoutBubbleBox: nil,
                    lineBoxes: grp,
                    isFreeText: true
                ))
            }
        }

        // 4. Determine Page Script for RoutingOCR
        enum PageScript { case japanese, korean, chinese, latin }

        let visionHasKana = visionRawList.contains { hasKana($0.text) }
        let visionHasHangul = visionRawList.contains { hasHangul($0.text) }
        let visionHasHan = visionRawList.contains { hasHan($0.text) }
        let verticalTargetCount = targets.filter { $0.ocrCropRect.height > $0.ocrCropRect.width * 1.12 }.count
        let pageLooksVerticalManga = !targets.isEmpty && (verticalTargetCount * 2 >= targets.count)

        let pageScript: PageScript = {
            if offlineSourceLanguage == "ja" { return .japanese }
            if offlineSourceLanguage == "ko" { return .korean }
            if offlineSourceLanguage == "zh-Hans" { return .chinese }
            if offlineSourceLanguage == "en" { return .latin }
            if visionHasHangul { return .korean }
            if visionHasKana { return .japanese }
            if visionHasHan {
                return (verticalMangaText && pageLooksVerticalManga) ? .japanese : .chinese
            }
            if verticalMangaText && pageLooksVerticalManga && visionRawList.allSatisfy({ $0.confidence < 0.65 }) {
                return .japanese
            }
            return .latin
        }()

        // Helper: find matching Apple Vision observations inside a target crop
        func visionMatches(in rect: CGRect) -> [RawObs] {
            let expanded = rect.insetBy(dx: -6, dy: -6)
            return visionRawList.filter { obs in
                expanded.contains(CGPoint(x: obs.rect.midX, y: obs.rect.midY)) || ioa(obs.rect, inside: expanded) >= 0.40
            }
        }

        func runAppleVisionSub(crop: CGImage, langs: [String], autoDetect: Bool, correction: Bool) -> (text: String, confidence: Float)? {
            let upscale = Self.upscaleForTightOcrIfNeeded(crop) ?? crop
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.automaticallyDetectsLanguage = autoDetect
            req.recognitionLanguages = langs
            req.usesLanguageCorrection = correction
            req.minimumTextHeight = 0.02
            try? VNImageRequestHandler(cgImage: upscale, orientation: .up, options: [:]).perform([req])
            let items = (req.results ?? []).compactMap { obs -> (CGRect, String, Float)? in
                guard let top = obs.topCandidates(1).first else { return nil }
                let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !s.isEmpty, top.confidence >= 0.08 else { return nil }
                return (obs.boundingBox, s, top.confidence)
            }
            guard !items.isEmpty else { return nil }
            let ordered = items.sorted { a, b in
                if abs(a.0.maxY - b.0.maxY) > 0.12 { return a.0.maxY > b.0.maxY }
                return a.0.minX < b.0.minX
            }
            let joined = ordered.map(\.1).joined(separator: " ")
            let avgConf = ordered.map(\.2).reduce(0, +) / Float(ordered.count)
            return (joined, avgConf)
        }

        func recognizeLinesWithPPOCR(lines: [CGRect], fallbackRect: CGRect, fallbackLangs: [String]) -> String? {
            let rects = orderedLines(lines.isEmpty ? [fallbackRect] : lines, isVertical: false)
            var pieces: [String] = []
            var confSum: Float = 0
            for r in rects {
                let cRect = r.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                guard cRect.width >= 8, cRect.height >= 6, let lineCg = cgImage.cropping(to: cRect) else { continue }
                if let res = PPOCRRecCoreML.shared.recognize(cropCgImage: lineCg), res.confidence >= 0.35 {
                    pieces.append(res.text)
                    confSum += res.confidence
                } else if let vis = runAppleVisionSub(crop: lineCg, langs: fallbackLangs, autoDetect: false, correction: false) {
                    pieces.append(vis.text)
                    confSum += vis.confidence
                }
            }
            let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { return joined }
            let cRect = fallbackRect.intersection(imgBounds).integral
            if cRect.width >= 10, cRect.height >= 10, let subCg = cgImage.cropping(to: cRect) {
                return runAppleVisionSub(crop: subCg, langs: fallbackLangs, autoDetect: false, correction: false)?.text
            }
            return nil
        }

        func recognizeLinesWithBrainOcr(lines: [CGRect], fallbackRect: CGRect) -> String? {
            let rects = orderedLines(lines.isEmpty ? [fallbackRect] : lines, isVertical: false)
            var pieces: [String] = []
            for r in rects {
                let cRect = r.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                guard cRect.width >= 8, cRect.height >= 6, let lineCg = cgImage.cropping(to: cRect) else { continue }
                if let ko = BrainOcrCoreML.shared.recognize(cropCgImage: lineCg), ko.confidence >= 0.42 {
                    pieces.append(ko.text)
                } else if let vis = runAppleVisionSub(crop: lineCg, langs: ["ko-KR", "en-US"], autoDetect: false, correction: true) {
                    pieces.append(vis.text)
                }
            }
            let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { return joined }
            let cRect = fallbackRect.intersection(imgBounds).integral
            if cRect.width >= 10, cRect.height >= 10, let subCg = cgImage.cropping(to: cRect) {
                return runAppleVisionSub(crop: subCg, langs: ["ko-KR", "en-US"], autoDetect: false, correction: true)?.text
            }
            return nil
        }

        // 5. Run RoutingOCR across all targets
        struct BuiltCluster {
            let box: CGRect
            let bubbleBox: CGRect?
            let lineBoxes: [CGRect]
            let text: String
            let isVertical: Bool
        }

        var built: [BuiltCluster] = []
        for target in targets {
            let cropRect = target.ocrCropRect.intersection(imgBounds).integral
            guard cropRect.width >= 10, cropRect.height >= 10,
                  let subCg = cgImage.cropping(to: cropRect) else {
                continue
            }

            let matchingVision = visionMatches(in: cropRect)
            let visionJoined = matchingVision.sorted {
                if abs($0.rect.minY - $1.rect.minY) > 12 { return $0.rect.minY < $1.rect.minY }
                return $0.rect.minX < $1.rect.minX
            }.map(\.text).joined(separator: " ")
            let visionConf: Float = matchingVision.isEmpty
                ? 0
                : matchingVision.map(\.confidence).reduce(0, +) / Float(matchingVision.count)
            let isVerticalCrop = cropRect.height > cropRect.width * 1.08

            var recognized: String?
            switch ocrEngine {
            case "manga-ocr":
                if MangaOcrService.shared.isModelReady {
                    recognized = MangaOcrService.shared.recognize(cropCgImage: subCg)
                }
                if (recognized ?? "").isEmpty {
                    recognized = !visionJoined.isEmpty ? visionJoined : runAppleVisionSub(crop: subCg, langs: ["ja-JP", "en-US"], autoDetect: false, correction: true)?.text
                }
            case "pp-ocr":
                recognized = recognizeLinesWithPPOCR(
                    lines: target.lineBoxes,
                    fallbackRect: cropRect,
                    fallbackLangs: ["zh-Hans", "zh-Hant", "en-US"]
                )
            case "brain-ocr":
                recognized = recognizeLinesWithBrainOcr(lines: target.lineBoxes, fallbackRect: cropRect)
            case "apple-vision":
                if !visionJoined.isEmpty {
                    recognized = visionJoined
                } else {
                    recognized = runAppleVisionSub(
                        crop: subCg,
                        langs: ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"],
                        autoDetect: true,
                        correction: false
                    )?.text
                }
            default: // "auto" RoutingOCR
                // Preserve high-confidence horizontal ASCII SFX/English even inside non-English comics.
                if pageScript != .latin && !isVerticalCrop && isPureAsciiPrintable(visionJoined) && visionConf >= 0.72 {
                    recognized = visionJoined
                    break
                }
                switch pageScript {
                case .japanese:
                    if !target.isFreeText || isVerticalCrop || visionJoined.isEmpty || visionConf < 0.75 || hasKana(visionJoined) || hasHan(visionJoined) {
                        recognized = MangaOcrService.shared.recognize(cropCgImage: subCg)
                    }
                    if (recognized ?? "").isEmpty {
                        if !isVerticalCrop && PPOCRRecCoreML.shared.isAvailable {
                            recognized = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["ja-JP", "en-US"])
                        } else if !visionJoined.isEmpty {
                            recognized = visionJoined
                        } else {
                            recognized = runAppleVisionSub(crop: subCg, langs: ["ja-JP", "en-US"], autoDetect: false, correction: true)?.text
                        }
                    }
                case .korean:
                    if BrainOcrCoreML.shared.isAvailable && (!target.lineBoxes.isEmpty || !isVerticalCrop || cropRect.width >= cropRect.height * 0.85) {
                        recognized = recognizeLinesWithBrainOcr(lines: target.lineBoxes, fallbackRect: cropRect)
                    }
                    if (recognized ?? "").isEmpty {
                        recognized = !visionJoined.isEmpty ? visionJoined : runAppleVisionSub(crop: subCg, langs: ["ko-KR", "en-US"], autoDetect: false, correction: true)?.text
                    }
                case .chinese:
                    if PPOCRRecCoreML.shared.isAvailable && (!target.lineBoxes.isEmpty || !isVerticalCrop) {
                        recognized = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["zh-Hans", "zh-Hant", "en-US"])
                    }
                    if (recognized ?? "").isEmpty {
                        recognized = !visionJoined.isEmpty ? visionJoined : runAppleVisionSub(crop: subCg, langs: ["zh-Hans", "zh-Hant", "en-US"], autoDetect: false, correction: true)?.text
                    }
                case .latin:
                    let visionIsCleanAscii = !visionJoined.isEmpty && isPureAsciiPrintable(visionJoined) && visionConf >= 0.45
                    if PPOCRRecCoreML.shared.isAvailable && !visionIsCleanAscii && (!target.lineBoxes.isEmpty || cropRect.width >= cropRect.height * 1.1) {
                        recognized = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["en-US"])
                    }
                    if (recognized ?? "").isEmpty || (visionIsCleanAscii && visionConf >= 0.55) {
                        recognized = !visionJoined.isEmpty ? visionJoined : recognized
                    }
                    if (recognized ?? "").isEmpty {
                        recognized = runAppleVisionSub(crop: subCg, langs: ["en-US"], autoDetect: false, correction: false)?.text
                    }
                }
            }

            let finalText = (recognized ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalText.isEmpty else { continue }

            let finalLineBoxes = orderedLines(
                target.lineBoxes.isEmpty ? (matchingVision.isEmpty ? [cropRect] : matchingVision.map(\.rect)) : target.lineBoxes,
                isVertical: isVerticalCrop
            )
            let renderBox: CGRect = {
                if !target.lineBoxes.isEmpty {
                    return target.lineBoxes.reduce(CGRect.null) { $0.union($1) }
                }
                if !matchingVision.isEmpty {
                    return matchingVision.reduce(CGRect.null) { $0.union($1.rect) }
                }
                return cropRect
            }()

            built.append(BuiltCluster(
                box: renderBox,
                bubbleBox: target.layoutBubbleBox,
                lineBoxes: finalLineBoxes,
                text: finalText,
                isVertical: isVerticalCrop
            ))
        }

        let sorted = built.sorted { g1, g2 in
            if abs(g1.box.minY - g2.box.minY) > 40 {
                return g1.box.minY < g2.box.minY
            }
            return verticalMangaText ? (g1.box.maxX > g2.box.maxX) : (g1.box.minX < g2.box.minX)
        }

        let clusters = sorted.enumerated().map { idx, c in
            TextCluster(
                id: idx,
                box: c.box,
                text: c.text,
                isVertical: c.isVertical,
                bubbleBox: c.bubbleBox,
                lineBoxes: c.lineBoxes
            )
        }

        return (clusters, strokeMask)
    }

    func eraseAndOverlayText(
        cgImage: CGImage,
        clusters: [TextCluster],
        translations: [Int: String],
        inpaintModelId: String,
        strokeMask: [UInt8]?,
        preferredPtSize: Double,
        fontName: String,
        autoFontSizeBySource: Bool = true,
        comicUppercaseDialogue: Bool = true
    ) -> UIImage? {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixelBuffer = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixelBuffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Step 1: Route uniform bubbles to fast crisp CG fill; complex art to selected neural/diffusion inpainter
        var bubbleAnalyses: [Int: BgAnalysis] = [:]
        var hasNonUniformCluster = false
        for cluster in clusters {
            let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !viText.isEmpty else { continue }
            let analysis = Self.analyzePerimeter(buffer: pixelBuffer, imgW: width, imgH: height, box: cluster.box)
            bubbleAnalyses[cluster.id] = analysis
            if !analysis.isUniformBubble {
                hasNonUniformCluster = true
            }
        }

        // Automatically compute pixel-accurate ComicTextSeg stroke mask if any art/free-text cluster needs neural inpainting.
        let effectiveStrokeMask: [UInt8]? = {
            if let existing = strokeMask { return existing }
            if hasNonUniformCluster && inpaintModelId != "coregraphics-smart" && ComicTextDetectorOnnx.shared.isAvailable {
                return ComicTextDetectorOnnx.shared.segmentStrokeMask(cgImage: cgImage)
            }
            return nil
        }()

        for cluster in clusters {
            let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !viText.isEmpty, let analysis = bubbleAnalyses[cluster.id] else { continue }

            if analysis.isUniformBubble {
                Self.fillUniformBubble(
                    buffer: &pixelBuffer,
                    imgW: width,
                    imgH: height,
                    box: cluster.box,
                    bg: analysis.medianRgb
                )
            } else {
                var handledByAiModel = false
                let avgLum = analysis.samples.isEmpty
                    ? Int(analysis.luminance * 255)
                    : analysis.samples.map(\.lum).reduce(0, +) / analysis.samples.count
                let simpleSamples = analysis.samples.map { (r: $0.r, g: $0.g, b: $0.b) }

                if inpaintModelId == "aot-onnx" {
                    handledByAiModel = AOTOnnxInpainter.shared.inpaintRegion(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        isUniformBubble: false,
                        perimeterAvgLum: avgLum,
                        perimeterSamples: simpleSamples,
                        externalStrokeMask: effectiveStrokeMask
                    )
                } else if inpaintModelId == "migan-coreml" {
                    handledByAiModel = MIGANCoreMLInpainter.shared.inpaintRegion(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        isUniformBubble: false,
                        perimeterAvgLum: avgLum,
                        perimeterSamples: simpleSamples,
                        externalStrokeMask: effectiveStrokeMask
                    )
                }

                if !handledByAiModel {
                    Self.diffusionInpaintTextStrokes(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        perimeterSamples: analysis.samples,
                        externalStrokeMask: effectiveStrokeMask
                    )
                }
            }
        }

        // Rebuild CGImage from cleaned pixelBuffer
        guard let cleanedProvider = CGDataProvider(data: Data(pixelBuffer) as CFData),
              let cleanedCgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  provider: cleanedProvider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        // Step 2: Render crisp Vietnamese text on top of the cleaned image
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1.0
        rendererFormat.opaque = true

        let imgSize = CGSize(width: width, height: height)
        let renderer = UIGraphicsImageRenderer(size: imgSize, format: rendererFormat)

        return renderer.image { rendererCtx in
            UIImage(cgImage: cleanedCgImage).draw(in: CGRect(origin: .zero, size: imgSize))

            let resolutionFactor = max(1.0, CGFloat(width) / 390.0)

            for cluster in clusters {
                let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !viText.isEmpty, let analysis = bubbleAnalyses[cluster.id] else { continue }

                let drawRect = Self.resolveSafeTextRect(
                    buffer: pixelBuffer,
                    imgW: width,
                    imgH: height,
                    cluster: cluster,
                    analysis: analysis
                )

                let targetFontSize = Self.estimateTargetFontSize(
                    cluster: cluster,
                    drawRect: drawRect,
                    preferredPtSize: preferredPtSize,
                    resolutionFactor: resolutionFactor,
                    autoFontSizeBySource: autoFontSizeBySource
                )

                Self.drawFittedVietnameseText(
                    in: rendererCtx.cgContext,
                    text: viText,
                    in: drawRect,
                    preferredFontSize: targetFontSize,
                    resolutionFactor: resolutionFactor,
                    fontName: fontName,
                    isUniformBubble: analysis.isUniformBubble,
                    hasSpeechBubble: cluster.bubbleBox != nil,
                    luminance: analysis.luminance,
                    comicUppercaseDialogue: comicUppercaseDialogue
                )
            }
        }
    }

    private static func upscaleForTightOcrIfNeeded(_ src: CGImage) -> CGImage? {
        guard src.width < 260 || src.height < 220 else { return nil }
        let targetScale = max(2.0, 260.0 / Double(max(1, min(src.width, src.height))))
        let outW = min(640, Int((Double(src.width) * targetScale).rounded()))
        let outH = min(640, Int((Double(src.height) * targetScale).rounded()))
        guard outW > src.width, outH > src.height,
              let ctx = CGContext(
                  data: nil,
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bytesPerRow: outW * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage()
    }

    // MARK: - Background Analysis & Diffusion Inpainting

    private struct RgbPixel {
        let r: Int
        let g: Int
        let b: Int
        var lum: Int { (299 * r + 587 * g + 114 * b) / 1000 }
    }

    private struct BgAnalysis {
        let medianRgb: RgbPixel
        let luminance: CGFloat
        let isUniformBubble: Bool
        let samples: [RgbPixel]
    }

    private static func analyzePerimeter(
        buffer: [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect
    ) -> BgAnalysis {
        let minX = max(0, Int(box.minX) - 5)
        let maxX = min(imgW - 1, Int(box.maxX) + 5)
        let minY = max(0, Int(box.minY) - 5)
        let maxY = min(imgH - 1, Int(box.maxY) + 5)

        var samples: [RgbPixel] = []
        func addPixel(_ x: Int, _ y: Int) {
            let idx = (y * imgW + x) * 4
            guard idx + 2 < buffer.count else { return }
            samples.append(RgbPixel(r: Int(buffer[idx]), g: Int(buffer[idx + 1]), b: Int(buffer[idx + 2])))
        }

        let stepX = max(1, (maxX - minX) / 28)
        let stepY = max(1, (maxY - minY) / 28)

        var x = minX
        while x <= maxX {
            addPixel(x, minY)
            addPixel(x, maxY)
            x += stepX
        }
        var y = minY
        while y <= maxY {
            addPixel(minX, y)
            addPixel(maxX, y)
            y += stepY
        }

        guard !samples.isEmpty else {
            return BgAnalysis(
                medianRgb: RgbPixel(r: 255, g: 255, b: 255),
                luminance: 1.0,
                isUniformBubble: true,
                samples: []
            )
        }

        let sorted = samples.sorted { $0.lum < $1.lum }
        let median = sorted[sorted.count / 2]

        // Count how many perimeter pixels closely match the median color (true uniform speech bubble check)
        var closeCount = 0
        for p in samples {
            let diff = abs(p.r - median.r) + abs(p.g - median.g) + abs(p.b - median.b)
            if diff <= 48 {
                closeCount += 1
            }
        }
        let closeRatio = Double(closeCount) / Double(samples.count)

        return BgAnalysis(
            medianRgb: median,
            luminance: CGFloat(median.lum) / 255.0,
            isUniformBubble: closeRatio >= 0.84,
            samples: samples
        )
    }

    private static func fillUniformBubble(
        buffer: inout [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        bg: RgbPixel
    ) {
        let minX = max(0, Int(box.minX) - 3)
        let maxX = min(imgW - 1, Int(box.maxX) + 3)
        let minY = max(0, Int(box.minY) - 3)
        let maxY = min(imgH - 1, Int(box.maxY) + 3)

        for y in minY...maxY {
            for x in minX...maxX {
                let idx = (y * imgW + x) * 4
                guard idx + 3 < buffer.count else { continue }
                let r = Int(buffer[idx])
                let g = Int(buffer[idx + 1])
                let b = Int(buffer[idx + 2])
                // Preserve very dark bubble outlines near the border
                let lum = (299 * r + 587 * g + 114 * b) / 1000
                if bg.lum > 180 && lum < 55 && (x <= minX + 2 || x >= maxX - 2 || y <= minY + 2 || y >= maxY - 2) {
                    continue
                }
                buffer[idx] = UInt8(bg.r)
                buffer[idx + 1] = UInt8(bg.g)
                buffer[idx + 2] = UInt8(bg.b)
                buffer[idx + 3] = 255
            }
        }
    }

    /// Detects text stroke pixels by comparing against outer perimeter colors + local contrast
    /// and diffuses clean surrounding colors via the native Rust kernel (`manga_diffusion_inpaint`).
    private static func diffusionInpaintTextStrokes(
        buffer: inout [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        perimeterSamples: [RgbPixel],
        externalStrokeMask: [UInt8]? = nil
    ) {
        let avgLum = perimeterSamples.isEmpty
            ? 128
            : (perimeterSamples.map(\.lum).reduce(0, +) / perimeterSamples.count)

        var packedPerim = [UInt8]()
        packedPerim.reserveCapacity(perimeterSamples.count * 3)
        for p in perimeterSamples {
            packedPerim.append(UInt8(max(0, min(255, p.r))))
            packedPerim.append(UInt8(max(0, min(255, p.g))))
            packedPerim.append(UInt8(max(0, min(255, p.b))))
        }

        let bx = Int32(box.minX.rounded(.down))
        let by = Int32(box.minY.rounded(.down))
        let bw = Int32(max(1, box.width.rounded(.up)))
        let bh = Int32(max(1, box.height.rounded(.up)))
        let extCount = Int32(externalStrokeMask?.count ?? 0)

        buffer.withUnsafeMutableBufferPointer { bufPtr in
            let dstBase = bufPtr.baseAddress
            let perimLen = Int32(perimeterSamples.count)
            func callDiffusion(_ perimPtr: UnsafePointer<UInt8>?, _ pCount: Int32, _ extPtr: UnsafePointer<UInt8>?, _ extLen: Int32) {
                manga_diffusion_inpaint(
                    dstBase,
                    Int32(imgW),
                    Int32(imgH),
                    bx,
                    by,
                    bw,
                    bh,
                    perimPtr,
                    pCount,
                    Int32(avgLum),
                    extPtr,
                    extLen,
                    18
                )
            }

            if packedPerim.isEmpty {
                if let ext = externalStrokeMask {
                    ext.withUnsafeBufferPointer { extPtr in
                        callDiffusion(nil, 0, extPtr.baseAddress, extCount)
                    }
                } else {
                    callDiffusion(nil, 0, nil, 0)
                }
            } else {
                packedPerim.withUnsafeBufferPointer { pPtr in
                    if let ext = externalStrokeMask {
                        ext.withUnsafeBufferPointer { extPtr in
                            callDiffusion(pPtr.baseAddress, perimLen, extPtr.baseAddress, extCount)
                        }
                    } else {
                        callDiffusion(pPtr.baseAddress, perimLen, nil, 0)
                    }
                }
            }
        }
    }

    /// Finds the safe padded rectangle inside a speech bubble (using 4-way uniform interior raycasting + optional RT-DETR contour)
    /// or returns a tight centered box over erased SFX/artwork text so Vietnamese text stays centered and inside its frame across all models.
    private static func resolveSafeTextRect(
        buffer: [UInt8],
        imgW: Int,
        imgH: Int,
        cluster: TextCluster,
        analysis: BgAnalysis
    ) -> CGRect {
        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)

        guard analysis.isUniformBubble else {
            let dx = max(4, min(12, cluster.box.width * 0.06))
            let dy = max(3, min(8, cluster.box.height * 0.05))
            return cluster.box.insetBy(dx: -dx, dy: -dy).intersection(imgBounds)
        }

        let scanned = scanUniformBubbleInterior(
            buffer: buffer,
            imgW: imgW,
            imgH: imgH,
            seedRect: cluster.box,
            bg: analysis.medianRgb
        )

        let rawInterior: CGRect
        if let detBubble = cluster.bubbleBox {
            let detClamped = detBubble.insetBy(dx: 4, dy: 4).intersection(imgBounds)
            // Keep inside both detected oval contour and uniform pixel scan when valid
            let combined = scanned.union(cluster.box).intersection(detClamped)
            rawInterior = (combined.width >= 24 && combined.height >= 20) ? combined : detClamped
        } else {
            rawInterior = scanned
        }

        // Elliptical safe interior padding (15% per side) avoids curved bubble border intersections
        let hPad = max(5, rawInterior.width * 0.15)
        let vPad = max(4, rawInterior.height * 0.15)
        var safeRect = rawInterior.insetBy(dx: hPad, dy: vPad)

        let minW = min(rawInterior.width - 4, max(28, cluster.box.width * 0.90))
        let minH = min(rawInterior.height - 4, max(20, cluster.box.height * 0.85))
        if safeRect.width < minW {
            safeRect = CGRect(
                x: rawInterior.midX - minW * 0.5,
                y: safeRect.minY,
                width: minW,
                height: safeRect.height
            )
        }
        if safeRect.height < minH {
            safeRect = CGRect(
                x: safeRect.minX,
                y: rawInterior.midY - minH * 0.5,
                width: safeRect.width,
                height: minH
            )
        }
        return safeRect.intersection(imgBounds)
    }

    private static func scanUniformBubbleInterior(
        buffer: [UInt8],
        imgW: Int,
        imgH: Int,
        seedRect: CGRect,
        bg: RgbPixel
    ) -> CGRect {
        let maxW = max(Int(seedRect.width), imgW * 55 / 100)
        let maxH = max(Int(seedRect.height), imgH * 32 / 100)

        func matchesBg(_ x: Int, _ y: Int) -> Bool {
            let idx = (y * imgW + x) * 4
            guard idx + 2 < buffer.count else { return false }
            let diff = abs(Int(buffer[idx]) - bg.r) + abs(Int(buffer[idx + 1]) - bg.g) + abs(Int(buffer[idx + 2]) - bg.b)
            return diff <= 58
        }

        let probeYs = [
            max(0, min(imgH - 1, Int(seedRect.minY + seedRect.height * 0.35))),
            max(0, min(imgH - 1, Int(seedRect.midY))),
            max(0, min(imgH - 1, Int(seedRect.minY + seedRect.height * 0.65))),
        ]
        let midX = max(0, min(imgW - 1, Int(seedRect.midX)))

        func castHorizontal(from startX: Int, step: Int, limit: Int) -> Int {
            var bestStop = startX
            for py in probeYs {
                var x = startX
                var s = 0
                while x + step >= 2 && x + step < imgW - 2 && s < limit {
                    if !matchesBg(x + step, py) { break }
                    x += step
                    s += 1
                }
                if step < 0 {
                    bestStop = (py == probeYs.first) ? x : min(bestStop, x)
                } else {
                    bestStop = (py == probeYs.first) ? x : max(bestStop, x)
                }
            }
            return bestStop
        }

        let leftX = min(Int(seedRect.minX), castHorizontal(from: Int(seedRect.minX), step: -1, limit: maxW / 2))
        let rightX = max(Int(seedRect.maxX), castHorizontal(from: Int(seedRect.maxX), step: 1, limit: maxW / 2))

        var topY = Int(seedRect.minY)
        var step = 0
        while topY > 2 && step < maxH / 2 {
            if !matchesBg(midX, topY - 1) { break }
            topY -= 1
            step += 1
        }

        var bottomY = Int(seedRect.maxY)
        step = 0
        while bottomY < imgH - 2 && step < maxH / 2 {
            if !matchesBg(midX, bottomY + 1) { break }
            bottomY += 1
            step += 1
        }

        return CGRect(
            x: CGFloat(leftX),
            y: CGFloat(topY),
            width: CGFloat(max(Int(seedRect.width), rightX - leftX)),
            height: CGFloat(max(Int(seedRect.height), bottomY - topY))
        )
    }

    private static func resolveFont(named rawName: String, size: CGFloat) -> UIFont {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "system" {
            return UIFont.systemFont(ofSize: size, weight: .bold)
        }
        if name == "rounded" {
            let base = UIFont.systemFont(ofSize: size, weight: .bold)
            if let desc = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: desc, size: size)
            }
            return base
        }
        if let direct = UIFont(name: name, size: size) {
            return direct
        }
        let familyFonts = UIFont.fontNames(forFamilyName: name)
        if let boldMatch = familyFonts.first(where: { $0.localizedCaseInsensitiveContains("Bold") }),
           let f = UIFont(name: boldMatch, size: size) {
            return f
        }
        if let first = familyFonts.first, let f = UIFont(name: first, size: size) {
            return f
        }
        return UIFont.systemFont(ofSize: size, weight: .bold)
    }

    /// Estimates per-bubble target font size from detected source text line thickness, source script, and user scale.
    private static func estimateTargetFontSize(
        cluster: TextCluster,
        drawRect: CGRect,
        preferredPtSize: Double,
        resolutionFactor: CGFloat,
        autoFontSizeBySource: Bool
    ) -> CGFloat {
        let userBase = CGFloat(preferredPtSize) * resolutionFactor * 0.80
        guard autoFontSizeBySource else {
            return userBase
        }

        let lines = cluster.lineBoxes.isEmpty ? [cluster.box] : cluster.lineBoxes
        let avgLineMetric: CGFloat
        if lines.count == 1 && cluster.text.count >= 2 {
            let box = lines[0]
            if cluster.isVertical || (box.width > 50 && box.height > 50 && box.height <= box.width * 1.65 && box.width <= box.height * 1.65) {
                // Single block crop (e.g. Manga-OCR without sub-lines): estimate per-glyph dimension by area/char count.
                let charCount = CGFloat(max(2, cluster.text.count))
                let estGlyph = sqrt((box.width * box.height) / charCount) * 1.15
                avgLineMetric = max(8.0, min(min(box.width, box.height) * 0.85, estGlyph))
            } else {
                avgLineMetric = (box.height > box.width * 1.65) ? box.width : box.height
            }
        } else {
            let lineMetrics = lines.compactMap { rect -> CGFloat? in
                let w = rect.width
                let h = rect.height
                guard w >= 4, h >= 4 else { return nil }
                let isVerticalCol = cluster.isVertical || (h > w * 1.65)
                return isVerticalCol ? w : h
            }
            guard !lineMetrics.isEmpty else { return userBase }
            avgLineMetric = lineMetrics.reduce(0, +) / CGFloat(lineMetrics.count)
        }
        let hasCJK = cluster.text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3040...0x30FF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
        }
        let scriptFactor: CGFloat = hasCJK ? 1.15 : 1.0
        let userScale = max(0.75, min(1.45, CGFloat(preferredPtSize) / 14.0))
        let rawTarget = avgLineMetric * 0.80 * scriptFactor * userScale

        let minAllowed = max(7.0, 5.0 * resolutionFactor)
        let boxCeiling = max(minAllowed, min(drawRect.height * 0.85, drawRect.width * 0.78))
        return max(minAllowed, min(boxCeiling, rawTarget))
    }

    private static func drawFittedVietnameseText(
        in cgContext: CGContext,
        text: String,
        in rect: CGRect,
        preferredFontSize: CGFloat,
        resolutionFactor: CGFloat,
        fontName: String,
        isUniformBubble: Bool,
        hasSpeechBubble: Bool,
        luminance: CGFloat,
        comicUppercaseDialogue: Bool
    ) {
        guard rect.width > 12, rect.height > 12 else { return }

        let renderText = comicUppercaseDialogue
            ? text.uppercased(with: Locale(identifier: "vi_VN"))
            : text

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 1.04

        let fillColor: UIColor
        let outlineColor: UIColor?
        let outlineWidth: CGFloat
        if isUniformBubble {
            if luminance > 0.52 {
                fillColor = UIColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1.0)
                outlineColor = UIColor.white.withAlphaComponent(0.88)
                outlineWidth = 2.4
            } else {
                fillColor = UIColor.white
                outlineColor = UIColor.black
                outlineWidth = 5.5
            }
        } else {
            if luminance > 0.62 {
                fillColor = UIColor(red: 0.07, green: 0.08, blue: 0.12, alpha: 1.0)
                outlineColor = UIColor.white.withAlphaComponent(0.95)
                outlineWidth = 6.0
            } else {
                fillColor = UIColor.white
                outlineColor = UIColor(red: 0.04, green: 0.06, blue: 0.11, alpha: 0.96)
                outlineWidth = 6.5
            }
        }

        let words = renderText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let minFontSize = max(7.0, 5.0 * resolutionFactor)
        let maxFontSize = max(minFontSize, min(preferredFontSize, min(rect.height * 0.85, rect.width * 0.78)))
        let maxAllowedW = rect.width * 0.96
        let maxAllowedH = rect.height * 0.92

        func measure(at fs: CGFloat) -> (font: UIFont, bounds: CGRect, fits: Bool) {
            let font = resolveFont(named: fontName, size: fs)
            let longestWordFits = words.allSatisfy { w in
                (w as NSString).size(withAttributes: [.font: font]).width <= maxAllowedW
            }
            let attr = NSAttributedString(
                string: renderText,
                attributes: [
                    .font: font,
                    .paragraphStyle: paragraph,
                ]
            )
            let bounds = attr.boundingRect(
                with: CGSize(width: maxAllowedW, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            let fits = longestWordFits && bounds.width <= maxAllowedW && bounds.height <= maxAllowedH
            return (font, bounds, fits)
        }

        // Binary search exact font size (0.5px precision) so text never overflows horizontally or vertically
        var lo = minFontSize
        var hi = maxFontSize
        var best = measure(at: minFontSize)
        if best.fits {
            for _ in 0..<10 {
                let mid = (lo + hi) * 0.5
                let probe = measure(at: mid)
                if probe.fits {
                    best = probe
                    lo = mid
                } else {
                    hi = mid
                }
                if hi - lo < 0.5 { break }
            }
        }

        let chosenFont = best.font
        let chosenBounds = best.bounds
        let verticalOffset = max(0, (rect.height - chosenBounds.height) * 0.5)
        let targetRect = CGRect(
            x: rect.minX,
            y: rect.minY + verticalOffset,
            width: rect.width,
            height: min(rect.height - verticalOffset + 2, ceil(chosenBounds.height) + 4)
        )

        cgContext.saveGState()
        cgContext.clip(to: rect.insetBy(dx: -16, dy: -16))

        // Draw subtle rounded pill + soft halo behind free-text (matching clean webtoon overlay style)
        if !hasSpeechBubble {
            let padX = max(10, chosenFont.pointSize * 0.55)
            let padY = max(5, chosenFont.pointSize * 0.28)
            let badgeW = min(rect.width + 12, ceil(chosenBounds.width) + padX * 2)
            let badgeH = min(rect.height + 10, ceil(chosenBounds.height) + padY * 2)
            let badgeRect = CGRect(
                x: rect.midX - badgeW * 0.5,
                y: targetRect.minY + (ceil(chosenBounds.height) - badgeH) * 0.5,
                width: badgeW,
                height: badgeH
            )
            let cornerR = min(14, badgeRect.height * 0.30)
            let pillPath = CGPath(roundedRect: badgeRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

            cgContext.saveGState()
            if isUniformBubble && luminance > 0.52 {
                cgContext.setShadow(
                    offset: CGSize(width: 0, height: 1),
                    blur: 10,
                    color: UIColor(white: 0.94, alpha: 0.90).cgColor
                )
                cgContext.setFillColor(UIColor(white: 0.985, alpha: 0.92).cgColor)
                cgContext.addPath(pillPath)
                cgContext.fillPath()
                cgContext.setShadow(offset: .zero, blur: 0, color: nil)
                cgContext.setStrokeColor(UIColor.black.withAlphaComponent(0.06).cgColor)
                cgContext.setLineWidth(1.0)
                cgContext.addPath(pillPath)
                cgContext.strokePath()
            } else if !isUniformBubble {
                let pillFill = (luminance > 0.62)
                    ? UIColor(white: 0.98, alpha: 0.82).cgColor
                    : UIColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 0.56).cgColor
                let glowCol = (luminance > 0.62)
                    ? UIColor(white: 0.96, alpha: 0.70).cgColor
                    : UIColor.black.withAlphaComponent(0.45).cgColor
                cgContext.setShadow(offset: .zero, blur: 9, color: glowCol)
                cgContext.setFillColor(pillFill)
                cgContext.addPath(pillPath)
                cgContext.fillPath()
            }
            cgContext.restoreGState()
        }

        cgContext.clip(to: rect.insetBy(dx: -4, dy: -4))
        cgContext.setLineJoin(.round)
        cgContext.setLineCap(.round)

        if let outlineColor = outlineColor {
            let strokeAttr = NSAttributedString(
                string: renderText,
                attributes: [
                    .font: chosenFont,
                    .paragraphStyle: paragraph,
                    .strokeColor: outlineColor,
                    .strokeWidth: outlineWidth,
                ]
            )
            strokeAttr.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }

        let fillAttr = NSAttributedString(
            string: renderText,
            attributes: [
                .font: chosenFont,
                .paragraphStyle: paragraph,
                .foregroundColor: fillColor,
            ]
        )
        fillAttr.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        cgContext.restoreGState()
    }
}
