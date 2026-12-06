import Accelerate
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

struct TranslatedBubblePair: Sendable {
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

    fileprivate struct BuiltCluster {
        var box: CGRect
        let bubbleBox: CGRect?
        let lineBoxes: [CGRect]
        let text: String
        let isVertical: Bool
    }

    fileprivate struct TextCharStats {
        let alnum: Int
        let latinLetters: Int
        let cjkOrKanaOrHangul: Int
        let symbolOrPunct: Int
        let maxSameCharRun: Int
        let maxConsecutiveLatinLetters: Int
    }

    private static func analyzeTextStats(_ str: String) -> TextCharStats {
        var alnum = 0
        var latinLetters = 0
        var cjk = 0
        var sym = 0
        var maxRun = 0
        var curRun = 0
        var prevLower: Character?
        var maxLatinWord = 0
        var curLatinWord = 0

        for ch in str {
            if ch.isWhitespace || ch.isNewline {
                curLatinWord = 0
                prevLower = nil
                curRun = 0
                continue
            }
            let lower = Character(String(ch).lowercased())
            if lower == prevLower {
                curRun += 1
            } else {
                prevLower = lower
                curRun = 1
            }
            if curRun > maxRun { maxRun = curRun }

            let scalars = ch.unicodeScalars
            let isAsciiDigit = scalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
            let isCjkOrKanaOrHangul = scalars.contains { s in
                let v = s.value
                return (0x3040...0x30FF).contains(v)
                    || (0x31F0...0x31FF).contains(v)
                    || (0x3400...0x4DBF).contains(v)
                    || (0x4E00...0x9FFF).contains(v)
                    || (0xAC00...0xD7AF).contains(v)
                    || (0x1100...0x11FF).contains(v)
            }

            if ch.isLetter && !isCjkOrKanaOrHangul {
                latinLetters += 1
                alnum += 1
                curLatinWord += 1
                if curLatinWord > maxLatinWord { maxLatinWord = curLatinWord }
            } else if isAsciiDigit {
                alnum += 1
                curLatinWord = 0
            } else if isCjkOrKanaOrHangul {
                cjk += 1
                alnum += 1
                curLatinWord = 0
            } else if ch.isNumber {
                alnum += 1
                curLatinWord = 0
            } else {
                sym += 1
                curLatinWord = 0
            }
        }

        return TextCharStats(
            alnum: alnum,
            latinLetters: latinLetters,
            cjkOrKanaOrHangul: cjk,
            symbolOrPunct: sym,
            maxSameCharRun: maxRun,
            maxConsecutiveLatinLetters: maxLatinWord
        )
    }

    /// Rejects non-text artifacts (hair, eyes, jacket embroidery, scenery) and stray tiny SFX outside bubbles.
    private static func isPlausibleComicText(
        _ text: String,
        hasBubble: Bool,
        isUniformBg: Bool,
        visionConf: Float,
        hasVision: Bool
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let stats = analyzeTextStats(trimmed)
        // Always reject punctuation-only strings like "...", "…", "--", "??", "!"
        guard stats.alnum >= 1 else { return false }

        // Single Latin/digit glitch ("I", "l", "1", "o") only kept inside true bubbles
        if stats.alnum == 1 && stats.cjkOrKanaOrHangul == 0 {
            return hasBubble && (!hasVision || visionConf >= 0.75)
        }
        // Single CJK/Kana/Hangul character without bubble only kept on uniform background
        if stats.cjkOrKanaOrHangul == 1 && stats.alnum == 1 && !hasBubble {
            return isUniformBg
        }
        // Reject gibberish dominated by punctuation/symbols or long identical character loops ("iiii", "0000")
        if stats.symbolOrPunct > stats.alnum && stats.alnum <= 2 { return false }
        if stats.alnum >= 4 && stats.maxSameCharRun >= stats.alnum { return false }

        if !hasBubble && stats.cjkOrKanaOrHangul == 0 {
            if stats.maxConsecutiveLatinLetters < 2 { return false }
            if stats.latinLetters <= 2 && !(isUniformBg && (!hasVision || visionConf >= 0.55)) { return false }
        }
        return true
    }

    /// EasyComix 3x3 discrete Laplacian edge-variance check on grayscale luma [0, 1].
    /// Text strokes produce sharp edge variance (>= 0.005), whereas sparkles, clouds, and smooth art fall below.
    private static func laplacianEdgeVariance(cgImage: CGImage, box: CGRect) -> Double {
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let cropRect = box.intersection(bounds).integral
        guard cropRect.width >= 4, cropRect.height >= 4, let sub = cgImage.cropping(to: cropRect) else {
            return 0
        }
        let maxDim = 320.0
        let scale = min(1.0, maxDim / max(Double(sub.width), Double(sub.height)))
        let rw = max(4, Int((Double(sub.width) * scale).rounded()))
        let rh = max(4, Int((Double(sub.height) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: rw * rh * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: rw,
            height: rh,
            bitsPerComponent: 8,
            bytesPerRow: rw * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return 0
        }
        ctx.interpolationQuality = scale < 1.0 ? .high : .none
        ctx.draw(sub, in: CGRect(x: 0, y: 0, width: rw, height: rh))

        let total = rw * rh
        var gray = [Float](repeating: 0, count: total)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<total {
            let b = i * 4
            gray[i] = (0.299 * Float(rgba[b]) + 0.587 * Float(rgba[b + 1]) + 0.114 * Float(rgba[b + 2])) * inv255
        }

        var laps = [Float]()
        laps.reserveCapacity((rw - 2) * (rh - 2))
        for y in 1..<(rh - 1) {
            let row = y * rw
            for x in 1..<(rw - 1) {
                let idx = row + x
                laps.append(gray[idx - rw] + gray[idx + rw] + gray[idx - 1] + gray[idx + 1] - 4.0 * gray[idx])
            }
        }
        guard !laps.isEmpty else { return 0 }
        var mean: Float = 0
        var meanSq: Float = 0
        vDSP_meanv(laps, 1, &mean, vDSP_Length(laps.count))
        vDSP_measqv(laps, 1, &meanSq, vDSP_Length(laps.count))
        return Double(max(0, meanSq - mean * mean))
    }

    /// Fast luminance bimodal stroke check before invoking ViT/CTC OCR on noisy artwork crops.
    private static func hasPlausibleGlyphContrast(cgImage: CGImage, box: CGRect, isInsideBubble: Bool) -> Bool {
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let cropRect = box.intersection(bounds).integral
        guard cropRect.width >= 8, cropRect.height >= 8, let sub = cgImage.cropping(to: cropRect) else {
            return false
        }

        let sampleW = max(8, min(40, sub.width))
        let sampleH = max(8, min(40, sub.height))
        let total = sampleW * sampleH
        var rgba = [UInt8](repeating: 0, count: total * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.draw(sub, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var lums = [Int](repeating: 0, count: total)
        for i in 0..<total {
            let b = i * 4
            lums[i] = (299 * Int(rgba[b]) + 587 * Int(rgba[b + 1]) + 114 * Int(rgba[b + 2])) / 1000
        }
        let sorted = lums.sorted()
        let p10 = sorted[max(0, total / 10)]
        let median = sorted[total / 2]
        let p90 = sorted[min(total - 1, (total * 9) / 10)]
        let minContrast = isInsideBubble ? 38 : 60
        guard (p90 - p10) >= minContrast else { return false }

        let strokeThresh = isInsideBubble ? 32 : 42
        let fgCount = lums.reduce(0) { $0 + (abs($1 - median) >= strokeThresh ? 1 : 0) }
        let fgRatio = Double(fgCount) / Double(total)
        return fgRatio >= 0.012 && fgRatio <= 0.72
    }

    private static func isCropPerimeterUniform(cgImage: CGImage, box: CGRect, threshold: Double = 0.78) -> Bool {
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let padRect = box.insetBy(dx: -5, dy: -5).intersection(bounds).integral
        guard padRect.width >= 10, padRect.height >= 10, let sub = cgImage.cropping(to: padRect) else {
            return false
        }
        let w = max(8, min(32, sub.width))
        let h = max(8, min(32, sub.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(sub, in: CGRect(x: 0, y: 0, width: w, height: h))

        var samples: [RgbPixel] = []
        samples.reserveCapacity((w + h) * 2)
        func add(_ x: Int, _ y: Int) {
            let idx = (y * w + x) * 4
            samples.append(RgbPixel(r: Int(rgba[idx]), g: Int(rgba[idx + 1]), b: Int(rgba[idx + 2])))
        }
        for x in 0..<w { add(x, 0); add(x, h - 1) }
        for y in 0..<h { add(0, y); add(w - 1, y) }
        guard !samples.isEmpty else { return false }
        let median = samples.sorted { $0.lum < $1.lum }[samples.count / 2]
        let closeCount = samples.reduce(0) {
            $0 + (abs($1.r - median.r) + abs($1.g - median.g) + abs($1.b - median.b) <= 48 ? 1 : 0)
        }
        return Double(closeCount) / Double(samples.count) >= threshold
    }

    private static func hasStrokeMaskCoverage(mask: [UInt8]?, imgW: Int, imgH: Int, box: CGRect, minRatio: Double = 0.025) -> Bool {
        guard let mask, mask.count == imgW * imgH else { return false }
        let minX = max(0, Int(box.minX.rounded(.down)))
        let maxX = min(imgW - 1, Int(box.maxX.rounded(.up)))
        let minY = max(0, Int(box.minY.rounded(.down)))
        let maxY = min(imgH - 1, Int(box.maxY.rounded(.up)))
        guard maxX > minX, maxY > minY else { return false }
        let stepX = max(1, (maxX - minX) / 24)
        let stepY = max(1, (maxY - minY) / 24)
        var total = 0
        var active = 0
        var y = minY
        while y <= maxY {
            let row = y * imgW
            var x = minX
            while x <= maxX {
                total += 1
                if mask[row + x] > 0 { active += 1 }
                x += stepX
            }
            y += stepY
        }
        return total > 0 && (Double(active) / Double(total)) >= minRatio
    }

    private static func finalizeClusters(_ raw: [BuiltCluster], verticalMangaText: Bool) -> [TextCluster] {
        func normalizeForCompare(_ str: String) -> String {
            str.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }

        let prioritized = raw.sorted { a, b in
            let aLen = analyzeTextStats(a.text).alnum
            let bLen = analyzeTextStats(b.text).alnum
            // Complete sentence must always win over a partial clipped fragment even if clipped fragment had a noisy bubbleBox
            if abs(aLen - bLen) >= 6 { return aLen > bLen }
            let aHasB = a.bubbleBox != nil ? 1 : 0
            let bHasB = b.bubbleBox != nil ? 1 : 0
            if aHasB != bHasB { return aHasB > bHasB }
            if aLen != bLen { return aLen > bLen }
            return (a.box.width * a.box.height) > (b.box.width * b.box.height)
        }

        var kept: [BuiltCluster] = []
        for cand in prioritized {
            let normCand = normalizeForCompare(cand.text)
            let dup = kept.contains { k in
                let inter = cand.box.intersection(k.box)
                let nearOrTouching = cand.box.insetBy(dx: -24, dy: -28).intersects(k.box)
                if !inter.isNull && !inter.isEmpty {
                    let ia = inter.width * inter.height
                    let minA = max(1.0, min(cand.box.width * cand.box.height, k.box.width * k.box.height))
                    let ua = max(1.0, (cand.box.width * cand.box.height) + (k.box.width * k.box.height) - ia)
                    if (ia / minA) >= 0.40 || (ia / ua) >= 0.28 {
                        return true
                    }
                }
                let normK = normalizeForCompare(k.text)
                if nearOrTouching && !normCand.isEmpty && !normK.isEmpty {
                    if normK == normCand { return true }
                    if normCand.count >= 6 && (normK.contains(normCand) || normCand.contains(normK)) {
                        return true
                    }
                }
                return false
            }
            if !dup { kept.append(cand) }
        }

        let readingOrder = kept.sorted { g1, g2 in
            if abs(g1.box.minY - g2.box.minY) > 40 {
                return g1.box.minY < g2.box.minY
            }
            return verticalMangaText ? (g1.box.maxX > g2.box.maxX) : (g1.box.minX < g2.box.minX)
        }

        return readingOrder.enumerated().map { idx, c in
            TextCluster(
                id: idx,
                box: c.box,
                text: c.text,
                isVertical: c.isVertical,
                bubbleBox: c.bubbleBox,
                lineBoxes: c.lineBoxes
            )
        }
    }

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
                    let previewBoxes = clusters.map(\.box)
                    let normalized = previewBoxes.map { r in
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
                            let nonEmptyClusters = clusters.filter {
                                !(translatedMap[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            }
                            guard !nonEmptyClusters.isEmpty else {
                                completion(.failure(MangaPipelineError.noTextDetected))
                                return
                            }
                            let pairs = nonEmptyClusters.map { c in
                                TranslatedBubblePair(
                                    original: c.text,
                                    translated: translatedMap[c.id] ?? c.text
                                )
                            }
                            guard let rendered = self.eraseAndOverlayText(
                                cgImage: cgImage,
                                clusters: nonEmptyClusters,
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
                            completion(.success((outData, nonEmptyClusters.count, pairs)))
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

        // 1. Run CoreML detectors concurrently (EasyComix SinglePagePipeline: RT-DETR + PPOCRDet in parallel)
        var rtdetrRes: MangaDetectionResult?
        var dbLineBoxes: [CGRect] = []
        var segRes: MangaDetectionResult?

        switch detectorModelId {
        case "vision-only":
            break
        case "comic-text-detector":
            let detGroup = DispatchGroup()
            detGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                segRes = ComicTextDetectorOnnx.shared.detect(cgImage: cgImage)
                detGroup.leave()
            }
            if PPOCRDetCoreML.shared.isAvailable {
                detGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
                    detGroup.leave()
                }
            }
            detGroup.wait()
        default: // "hybrid-ai", "bubble-detector", "hybrid-quality"
            let detGroup = DispatchGroup()
            detGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                rtdetrRes = RTDETRBubbleDetectorCoreML.shared.detect(cgImage: cgImage)
                detGroup.leave()
            }
            if PPOCRDetCoreML.shared.isAvailable {
                detGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    dbLineBoxes = PPOCRDetCoreML.shared.detectLines(cgImage: cgImage)
                    detGroup.leave()
                }
            }
            detGroup.wait()
        }

        // 2. Vision helper (whole-page scan runs ONLY in explicit "vision-only" mode or if AI detectors return 0 hits)
        struct RawObs {
            let rect: CGRect
            let text: String
            let confidence: Float
        }

        func recognizeVisionTile(_ tileCg: CGImage, offsetX: CGFloat, offsetY: CGFloat, tileW: CGFloat, tileH: CGFloat) -> [RawObs] {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.automaticallyDetectsLanguage = (offlineSourceLanguage == "auto")
            switch offlineSourceLanguage {
            case "ja": req.recognitionLanguages = ["ja-JP", "en-US"]
            case "ko": req.recognitionLanguages = ["ko-KR", "en-US"]
            case "zh-Hans": req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            case "en": req.recognitionLanguages = ["en-US"]
            default: req.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
            }
            req.usesLanguageCorrection = false
            req.minimumTextHeight = 0.005

            let tileHandler = VNImageRequestHandler(cgImage: tileCg, orientation: .up, options: [:])
            try? tileHandler.perform([req])

            var list: [RawObs] = []
            for obs in (req.results ?? []) {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, candidate.confidence >= 0.28 else { continue }
                let stats = Self.analyzeTextStats(trimmed)
                if stats.alnum == 0 && candidate.confidence < 0.85 { continue }
                if stats.alnum == 1 && stats.cjkOrKanaOrHangul == 0 && candidate.confidence < 0.65 { continue }
                let bb = obs.boundingBox
                let rect = CGRect(
                    x: offsetX + bb.minX * tileW,
                    y: offsetY + (1.0 - bb.maxY) * tileH,
                    width: bb.width * tileW,
                    height: bb.height * tileH
                ).intersection(imgBounds)
                if rect.isNull || rect.width < 8 || rect.height < 8 { continue }
                list.append(RawObs(rect: rect, text: trimmed, confidence: candidate.confidence))
            }
            return list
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

        let strokeMask = segRes?.strokeMask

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

        func overlapFraction(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let inter = a.intersection(b)
            guard !inter.isNull, !inter.isEmpty else { return 0 }
            let minArea = max(1.0, min(a.width * a.height, b.width * b.height))
            return (inter.width * inter.height) / minArea
        }

        func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let inter = a.intersection(b)
            guard !inter.isNull, !inter.isEmpty else { return 0 }
            let ia = inter.width * inter.height
            let ua = max(1.0, (a.width * a.height) + (b.width * b.height) - ia)
            return ia / ua
        }

        func isDuplicateBox(_ a: CGRect, _ b: CGRect) -> Bool {
            overlapFraction(a, b) >= 0.45 || iou(a, b) >= 0.35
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
            var visionRawList = recognizeVisionTile(cgImage, offsetX: 0, offsetY: 0, tileW: imgW, tileH: imgH)
            if Double(imgH) > Double(imgW) * 1.35 {
                let vTiles = CoreMLVisionOps.verticalTiles(
                    imgW: Int(imgW),
                    imgH: Int(imgH),
                    triggerRatio: 1.35,
                    tileHeightRatio: 0.95,
                    strideFraction: 0.72
                )
                for tileRect in vTiles where tileRect.height < imgH - 2 {
                    guard let tileCg = cgImage.cropping(to: tileRect) else { continue }
                    for cand in recognizeVisionTile(tileCg, offsetX: tileRect.minX, offsetY: tileRect.minY, tileW: tileRect.width, tileH: tileRect.height) {
                        let isDup = visionRawList.contains { existing in
                            let inter = existing.rect.intersection(cand.rect)
                            guard !inter.isNull, !inter.isEmpty else { return false }
                            let minArea = max(1.0, min(existing.rect.width * existing.rect.height, cand.rect.width * cand.rect.height))
                            return (inter.width * inter.height) / minArea >= 0.52
                        }
                        if !isDup {
                            visionRawList.append(cand)
                        }
                    }
                }
            }
            guard !visionRawList.isEmpty else { return ([], strokeMask) }
            if !groupSpeechBubbles {
                let rawClusters = visionRawList.enumerated().compactMap { idx, item -> BuiltCluster? in
                    let isUni = Self.isCropPerimeterUniform(cgImage: cgImage, box: item.rect, threshold: 0.78)
                    guard Self.isPlausibleComicText(
                        item.text,
                        hasBubble: isUni,
                        isUniformBg: isUni,
                        visionConf: item.confidence,
                        hasVision: true
                    ) else {
                        return nil
                    }
                    return BuiltCluster(
                        box: item.rect,
                        bubbleBox: nil,
                        lineBoxes: [item.rect],
                        text: item.text,
                        isVertical: item.rect.height > item.rect.width * 1.25
                    )
                }
                let final = Self.finalizeClusters(rawClusters, verticalMangaText: verticalMangaText)
                return (final, strokeMask)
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

            let builtVision = sorted.compactMap { idxs -> BuiltCluster? in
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
                    if cropRect.width >= 10, cropRect.height >= 10,
                       Self.hasPlausibleGlyphContrast(cgImage: cgImage, box: cropRect, isInsideBubble: false),
                       let subCg = cgImage.cropping(to: cropRect),
                       let mangaText = MangaOcrService.shared.recognize(cropCgImage: subCg), !mangaText.isEmpty {
                        resolvedText = mangaText
                    }
                } else if preferKoreanOcr && !isPureAsciiPrintable(visionText) && BrainOcrCoreML.shared.isAvailable && avgConf < 0.78 {
                    var pieces: [String] = []
                    for m in ordered {
                        let r = m.rect.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                        if r.width >= 10, r.height >= 8, let lc = cgImage.cropping(to: r),
                           let ko = BrainOcrCoreML.shared.recognize(cropCgImage: lc), ko.confidence >= 0.48 {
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
                        if r.width >= 10, r.height >= 8, let lc = cgImage.cropping(to: r),
                           let zh = PPOCRRecCoreML.shared.recognize(cropCgImage: lc), zh.confidence >= 0.42 {
                            pieces.append(zh.text)
                        } else {
                            pieces.append(m.text)
                        }
                    }
                    let joined = pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { resolvedText = joined }
                }

                let isUni = Self.isCropPerimeterUniform(cgImage: cgImage, box: uBox, threshold: 0.78)
                guard Self.isPlausibleComicText(
                    resolvedText,
                    hasBubble: false,
                    isUniformBg: isUni,
                    visionConf: avgConf,
                    hasVision: true
                ) else {
                    return nil
                }

                return BuiltCluster(
                    box: uBox,
                    bubbleBox: nil,
                    lineBoxes: ordered.map(\.rect),
                    text: resolvedText,
                    isVertical: avgV
                )
            }
            return (Self.finalizeClusters(builtVision, verticalMangaText: verticalMangaText), strokeMask)
        }

        // 3. EasyComix SinglePagePipeline 5-step combination & clustering
        struct OcrTarget {
            let ocrCropRect: CGRect
            let layoutBubbleBox: CGRect?
            let lineBoxes: [CGRect]
            let isFreeText: Bool
        }

        var rawCandidates: [OcrTarget] = []
        var usedDbIndices = Set<Int>()
        // Step 1: Order & deduplicate RT-DETR speech bubbles (class 1 >= 0.70) and free-texts (class 2 >= 0.70).
        let rawBubbles: [CGRect] = rtdetrRes?.bubbleBoxes ?? []
        let sortedRawBubbles = rawBubbles.sorted { a, b in
            if abs(a.midY - b.midY) > 40 { return a.midY < b.midY }
            return verticalMangaText ? (a.maxX > b.maxX) : (a.minX < b.minX)
        }
        let bubbleBoxes = deduplicateBoxes(sortedRawBubbles, iouThresh: 0.55)
        let segOrFree = (detectorModelId == "comic-text-detector")
            ? (rtdetrRes?.freeTextBoxes ?? []) + (segRes?.textBoxes ?? [])
            : (rtdetrRes?.freeTextBoxes ?? [])
        let freeTextBoxes = deduplicateBoxes(segOrFree, iouThresh: 0.52)

        func mergeCloseInnerRects(_ rects: [CGRect], inside bubble: CGRect) -> [CGRect] {
            guard rects.count > 1 else { return rects }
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
            let minDim = min(bubble.width, bubble.height)
            let gapLimit = max(28.0, minDim * 0.25)
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let a = rects[i], b = rects[j]
                    if a.intersects(b) {
                        unite(i, j)
                        continue
                    }
                    let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
                    let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
                    let hOverlap = max(a.minX, b.minX) <= min(a.maxX, b.maxX)
                    let vOverlap = max(a.minY, b.minY) <= min(a.maxY, b.maxY)
                    if (dx <= gapLimit && dy <= gapLimit)
                        || (hOverlap && dy <= max(32.0, bubble.height * 0.26))
                        || (vOverlap && dx <= max(28.0, bubble.width * 0.24)) {
                        unite(i, j)
                    }
                }
            }
            var grouped: [Int: [CGRect]] = [:]
            for i in 0..<n { grouped[find(i), default: []].append(rects[i]) }
            return grouped.values.map { grp in grp.reduce(CGRect.null) { $0.union($1) } }
        }

        func partitionDoubleBubbleSlice(for index: Int, in innerRects: [CGRect], within bubble: CGRect) -> CGRect {
            guard innerRects.count > 1 else { return bubble }
            let me = innerRects[index]
            var slice = bubble
            for (j, other) in innerRects.enumerated() where j != index {
                let dx = abs(me.midX - other.midX)
                let dy = abs(me.midY - other.midY)
                if dx >= dy {
                    let splitX: CGFloat = (me.maxX <= other.minX)
                        ? (me.maxX + other.minX) * 0.5
                        : (me.minX >= other.maxX ? (other.maxX + me.minX) * 0.5 : (me.midX + other.midX) * 0.5)
                    if me.midX < other.midX {
                        let clippedMaxX = min(slice.maxX, max(me.midX + 8.0, splitX - 2.0))
                        slice = CGRect(x: slice.minX, y: slice.minY, width: max(12.0, clippedMaxX - slice.minX), height: slice.height)
                    } else {
                        let clippedMinX = max(slice.minX, min(me.midX - 8.0, splitX + 2.0))
                        slice = CGRect(x: clippedMinX, y: slice.minY, width: max(12.0, slice.maxX - clippedMinX), height: slice.height)
                    }
                } else {
                    let splitY: CGFloat = (me.maxY <= other.minY)
                        ? (me.maxY + other.minY) * 0.5
                        : (me.minY >= other.maxY ? (other.maxY + me.minY) * 0.5 : (me.midY + other.midY) * 0.5)
                    if me.midY < other.midY {
                        let clippedMaxY = min(slice.maxY, max(me.midY + 6.0, splitY - 2.0))
                        slice = CGRect(x: slice.minX, y: slice.minY, width: slice.width, height: max(12.0, clippedMaxY - slice.minY))
                    } else {
                        let clippedMinY = max(slice.minY, min(me.midY - 6.0, splitY + 2.0))
                        slice = CGRect(x: slice.minX, y: clippedMinY, width: slice.width, height: max(12.0, slice.maxY - clippedMinY))
                    }
                }
            }
            let clamped = slice.intersection(bubble)
            return clamped.isNull ? me.insetBy(dx: -8, dy: -8).intersection(bubble) : clamped
        }

        // Step 2: Associate PPOCRDet lines to matching RT-DETR bubbles (EasyComix Step 2).
        for bubble in bubbleBoxes {
            let expandedBubble = bubble.insetBy(dx: -4, dy: -4)
            var matchedDbIndices: [Int] = []
            for (dIdx, db) in dbLineBoxes.enumerated() where !usedDbIndices.contains(dIdx) {
                if expandedBubble.contains(CGPoint(x: db.midX, y: db.midY)) || ioa(db, inside: expandedBubble) >= 0.40 {
                    matchedDbIndices.append(dIdx)
                }
            }

            if !matchedDbIndices.isEmpty {
                matchedDbIndices.forEach { usedDbIndices.insert($0) }
                let matchedDb = matchedDbIndices.map { dbLineBoxes[$0] }
                if !groupSpeechBubbles {
                    for line in matchedDb {
                        let crop = line.insetBy(dx: -4, dy: -4).intersection(bubble).intersection(imgBounds)
                        if crop.width >= 6, crop.height >= 6 {
                            rawCandidates.append(OcrTarget(
                                ocrCropRect: crop,
                                layoutBubbleBox: line.insetBy(dx: -6, dy: -6).intersection(bubble),
                                lineBoxes: [line],
                                isFreeText: false
                            ))
                        }
                    }
                } else {
                    let innerGroups = mergeCloseInnerRects(matchedDb, inside: bubble)
                    if innerGroups.count <= 1 {
                        let uBox = matchedDb.reduce(CGRect.null) { $0.union($1) }
                        let crop = uBox.insetBy(dx: -4, dy: -4).intersection(bubble.insetBy(dx: -2, dy: -2)).intersection(imgBounds)
                        if crop.width >= 8, crop.height >= 8 {
                            rawCandidates.append(OcrTarget(
                                ocrCropRect: crop,
                                layoutBubbleBox: bubble,
                                lineBoxes: matchedDb,
                                isFreeText: false
                            ))
                        }
                    } else {
                        for (gIdx, grpRect) in innerGroups.enumerated() {
                            let grpLines = matchedDb.filter { db in
                                grpRect.insetBy(dx: -4, dy: -4).intersects(db)
                            }
                            let linesToUse = grpLines.isEmpty ? [grpRect] : grpLines
                            let layoutBox = partitionDoubleBubbleSlice(for: gIdx, in: innerGroups, within: bubble)
                            let crop = grpRect.insetBy(dx: -4, dy: -4).intersection(layoutBox.isNull ? bubble : layoutBox).intersection(imgBounds)
                            if crop.width >= 8, crop.height >= 8 {
                                rawCandidates.append(OcrTarget(
                                    ocrCropRect: crop,
                                    layoutBubbleBox: layoutBox.isNull ? bubble : layoutBox,
                                    lineBoxes: linesToUse,
                                    isFreeText: false
                                ))
                            }
                        }
                    }
                }
            } else {
                // Blank-bubble guard: never emit an empty/overlapping/oversized bubble unless perimeter is uniform AND inner strokes pass Laplacian variance.
                let innerUniformRect = bubble.insetBy(dx: bubble.width * 0.06, dy: bubble.height * 0.06)
                let innerStrokeRect = bubble.insetBy(dx: bubble.width * 0.12, dy: bubble.height * 0.12)
                let overlapsExistingCandidate = rawCandidates.contains { t in
                    let region = t.layoutBubbleBox ?? t.ocrCropRect
                    return isDuplicateBox(bubble, region) || overlapFraction(bubble, region) >= 0.25
                }
                let isReasonableBlankBubble = bubble.width <= imgW * 0.85 && bubble.height <= imgH * 0.42
                if !overlapsExistingCandidate && isReasonableBlankBubble,
                   innerStrokeRect.width >= 10, innerStrokeRect.height >= 10,
                   Self.isCropPerimeterUniform(cgImage: cgImage, box: innerUniformRect, threshold: 0.85),
                   Self.laplacianEdgeVariance(cgImage: cgImage, box: innerStrokeRect) >= 0.005 {
                    let crop = bubble.insetBy(dx: -2, dy: -2).intersection(imgBounds)
                    rawCandidates.append(OcrTarget(
                        ocrCropRect: crop,
                        layoutBubbleBox: bubble,
                        lineBoxes: [],
                        isFreeText: false
                    ))
                }
            }
        }

        // Step 2b: Associate unmatched PPOCRDet lines to strong RT-DETR free-text boxes
        for fb in freeTextBoxes {
            let covered = rawCandidates.contains { t in
                let region = t.layoutBubbleBox ?? t.ocrCropRect
                return isDuplicateBox(fb, region) || (region.contains(CGPoint(x: fb.midX, y: fb.midY)) && overlapFraction(fb, region) >= 0.35)
            }
            if covered { continue }
            var matchedDb: [CGRect] = []
            for (dIdx, db) in dbLineBoxes.enumerated() where !usedDbIndices.contains(dIdx) {
                let exp = fb.insetBy(dx: -6, dy: -6)
                if exp.contains(CGPoint(x: db.midX, y: db.midY)) || ioa(db, inside: exp) >= 0.40 {
                    matchedDb.append(db)
                    usedDbIndices.insert(dIdx)
                }
            }
            let crop = (matchedDb.isEmpty ? fb : matchedDb.reduce(CGRect.null) { $0.union($1) })
                .insetBy(dx: -4, dy: -4)
                .intersection(imgBounds)
            if crop.width >= 8, crop.height >= 8 {
                rawCandidates.append(OcrTarget(
                    ocrCropRect: crop,
                    layoutBubbleBox: nil,
                    lineBoxes: matchedDb,
                    isFreeText: true
                ))
            }
        }

        // Step 3: Filter & cluster orphan PPOCRDet lines (EasyComix 0x10020a938: height > 0.015 or aspect > 2.0 or Japanese).
        let pageMaybeJa = (offlineSourceLanguage == "ja" || verticalMangaText)
        let orphanDbRects = dbLineBoxes.enumerated().compactMap { idx, db -> CGRect? in
            if usedDbIndices.contains(idx) { return nil }
            let covered = rawCandidates.contains { t in
                let region = t.layoutBubbleBox ?? t.ocrCropRect
                return isDuplicateBox(db, region) || ioa(db, inside: region) >= 0.50
            }
            if covered { return nil }
            if db.width > imgW * 0.88 && db.height < 14 { return nil }
            let normH = db.height / max(1.0, imgH)
            let aspectWH = db.width / max(1.0, db.height)
            let isVertLine = db.height > db.width * 1.15
            if normH <= 0.015 && aspectWH <= 2.0 && !(pageMaybeJa && (offlineSourceLanguage == "ja" || isVertLine)) {
                return nil
            }
            return db
        }
        let orphanGroups = groupSpeechBubbles ? groupNearbyRects(orphanDbRects) : orphanDbRects.map { [$0] }
        for grp in orphanGroups {
            let uBox = grp.reduce(CGRect.null) { $0.union($1) }
            guard uBox.width >= 8, uBox.height >= 8 else { continue }
            if rawCandidates.contains(where: {
                let region = $0.layoutBubbleBox ?? $0.ocrCropRect
                return isDuplicateBox(uBox, region) || ioa(uBox, inside: region) >= 0.55
            }) {
                continue
            }
            let crop = uBox.insetBy(dx: -4, dy: -4).intersection(imgBounds)
            rawCandidates.append(OcrTarget(
                ocrCropRect: crop,
                layoutBubbleBox: nil,
                lineBoxes: grp,
                isFreeText: true
            ))
        }

        // Step 4: EasyComix 3x3 Laplacian Edge Variance filter (var >= 0.005 || aspect >= 1.5).
        let targets: [OcrTarget] = rawCandidates.filter { cand in
            let evalRect = (cand.lineBoxes.isEmpty
                ? cand.ocrCropRect
                : cand.lineBoxes.reduce(CGRect.null) { $0.union($1) }).intersection(imgBounds)
            guard !evalRect.isNull, evalRect.width >= 6, evalRect.height >= 6 else { return false }
            let aspect = max(evalRect.width, evalRect.height) / max(1.0, min(evalRect.width, evalRect.height))
            let edgeVar = Self.laplacianEdgeVariance(cgImage: cgImage, box: evalRect)
            if edgeVar >= 0.005 { return true }
            if aspect >= 1.5 {
                // Keep thin lines that still exhibit plausible glyph contrast; drops smooth horizontal ribbons/borders.
                return cand.layoutBubbleBox != nil
                    || edgeVar >= 0.0022
                    || Self.hasPlausibleGlyphContrast(cgImage: cgImage, box: evalRect, isInsideBubble: false)
            }
            return false
        }

        // Step 5: Lightweight script detection strictly on validated crops + RoutingOCR
        enum PageScript { case japanese, korean, chinese, latin }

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
                guard !s.isEmpty, top.confidence >= 0.25 else { return nil }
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

        var autoProbeSamples: [String] = []
        if offlineSourceLanguage == "auto" && (ocrEngine == "auto") && !targets.isEmpty {
            let sampleTargets = targets.prefix(6)
            for t in sampleTargets {
                let cRect = t.ocrCropRect.intersection(imgBounds).integral
                guard cRect.width >= 10, cRect.height >= 10, let sub = cgImage.cropping(to: cRect) else { continue }
                if let probe = runAppleVisionSub(crop: sub, langs: ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"], autoDetect: true, correction: false),
                   probe.confidence >= 0.32 {
                    autoProbeSamples.append(probe.text)
                }
            }
        }

        let probeHasKana = autoProbeSamples.contains { hasKana($0) }
        let probeHasHangul = autoProbeSamples.contains { hasHangul($0) }
        let probeHasHan = autoProbeSamples.contains { hasHan($0) }
        let probeHasReadableLatin = autoProbeSamples.contains {
            isPureAsciiPrintable($0) && Self.analyzeTextStats($0).maxConsecutiveLatinLetters >= 2
        }
        let verticalTargetsCount = targets.filter { $0.ocrCropRect.height > $0.ocrCropRect.width * 1.15 }.count
        let pageLooksVerticalManga = !targets.isEmpty && (verticalTargetsCount * 2 >= targets.count)

        let pageScript: PageScript = {
            if offlineSourceLanguage == "ja" { return .japanese }
            if offlineSourceLanguage == "ko" { return .korean }
            if offlineSourceLanguage == "zh-Hans" { return .chinese }
            if offlineSourceLanguage == "en" { return .latin }
            if probeHasHangul { return .korean }
            if probeHasKana { return .japanese }
            if probeHasHan {
                return (verticalMangaText && pageLooksVerticalManga) ? .japanese : .chinese
            }
            if probeHasReadableLatin {
                return .latin
            }
            if verticalMangaText && verticalTargetsCount > 0 {
                return .japanese
            }
            return .latin
        }()

        func recognizeLinesWithPPOCR(lines: [CGRect], fallbackRect: CGRect, fallbackLangs: [String]) -> String? {
            let rects = orderedLines(lines.isEmpty ? [fallbackRect] : lines, isVertical: false)
            var pieces: [String] = []
            for r in rects {
                let cRect = r.insetBy(dx: -2, dy: -2).intersection(imgBounds).integral
                guard cRect.width >= 10, cRect.height >= 8, let lineCg = cgImage.cropping(to: cRect) else { continue }
                if let res = PPOCRRecCoreML.shared.recognize(cropCgImage: lineCg), res.confidence >= 0.45 {
                    pieces.append(res.text)
                } else if let vis = runAppleVisionSub(crop: lineCg, langs: fallbackLangs, autoDetect: false, correction: false),
                          vis.confidence >= 0.35 {
                    pieces.append(vis.text)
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
                guard cRect.width >= 10, cRect.height >= 8, let lineCg = cgImage.cropping(to: cRect) else { continue }
                if let ko = BrainOcrCoreML.shared.recognize(cropCgImage: lineCg), ko.confidence >= 0.50 {
                    pieces.append(ko.text)
                } else if let vis = runAppleVisionSub(crop: lineCg, langs: ["ko-KR", "en-US"], autoDetect: false, correction: true),
                          vis.confidence >= 0.35 {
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

        // Step 6: Run RoutingOCR across all Step 1..4 validated targets
        var built: [BuiltCluster] = []
        for target in targets {
            let cropRect = target.ocrCropRect.intersection(imgBounds).integral
            guard cropRect.width >= 6, cropRect.height >= 6,
                  let subCg = cgImage.cropping(to: cropRect) else {
                continue
            }

            let isVerticalCrop = cropRect.height > cropRect.width * 1.08
            let hasBubble = target.layoutBubbleBox != nil
            let isUniformBg = hasBubble || Self.isCropPerimeterUniform(cgImage: cgImage, box: cropRect, threshold: 0.78)

            var recognized: String?
            var cropVisionConf: Float = 0
            var cropHasVision = false

            func recognizeLatinWithPPOCR() -> String? {
                // Prioritize PPOCRRec line-by-line (matching EasyComix's multilingualRecognizer = PPOCRTextRecognizer),
                // falling back to clean Apple Vision only when PPOCRRec is unavailable or returns empty.
                if PPOCRRecCoreML.shared.isAvailable,
                   let ppText = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["en-US"]),
                   !ppText.isEmpty {
                    return ppText
                }
                if let vis = runAppleVisionSub(crop: subCg, langs: ["en-US"], autoDetect: false, correction: true) {
                    cropVisionConf = vis.confidence
                    cropHasVision = true
                    return vis.text
                }
                return nil
            }

            switch ocrEngine {
            case "manga-ocr":
                if MangaOcrService.shared.isModelReady {
                    recognized = MangaOcrService.shared.recognize(cropCgImage: subCg)
                }
                if (recognized ?? "").isEmpty {
                    if let vis = runAppleVisionSub(crop: subCg, langs: ["ja-JP", "en-US"], autoDetect: false, correction: true) {
                        recognized = vis.text
                        cropVisionConf = vis.confidence
                        cropHasVision = true
                    }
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
                if let vis = runAppleVisionSub(crop: subCg, langs: ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"], autoDetect: true, correction: false) {
                    recognized = vis.text
                    cropVisionConf = vis.confidence
                    cropHasVision = true
                }
            default: // "auto" RoutingOCR (EasyComix: ja -> MangaOCR, ko -> BrainOCR, zh/en -> PPOCRRec primary)
                switch pageScript {
                case .japanese:
                    if MangaOcrService.shared.isModelReady {
                        recognized = MangaOcrService.shared.recognize(cropCgImage: subCg)
                    }
                    if (recognized ?? "").isEmpty {
                        if !isVerticalCrop && PPOCRRecCoreML.shared.isAvailable {
                            recognized = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["ja-JP", "en-US"])
                        } else if let vis = runAppleVisionSub(crop: subCg, langs: ["ja-JP", "en-US"], autoDetect: false, correction: true) {
                            recognized = vis.text
                            cropVisionConf = vis.confidence
                            cropHasVision = true
                        }
                    }
                case .korean:
                    if BrainOcrCoreML.shared.isAvailable && (!target.lineBoxes.isEmpty || !isVerticalCrop || cropRect.width >= cropRect.height * 0.85) {
                        recognized = recognizeLinesWithBrainOcr(lines: target.lineBoxes, fallbackRect: cropRect)
                    }
                    if (recognized ?? "").isEmpty {
                        if let vis = runAppleVisionSub(crop: subCg, langs: ["ko-KR", "en-US"], autoDetect: false, correction: true) {
                            recognized = vis.text
                            cropVisionConf = vis.confidence
                            cropHasVision = true
                        }
                    }
                case .chinese:
                    if PPOCRRecCoreML.shared.isAvailable && (!target.lineBoxes.isEmpty || !isVerticalCrop) {
                        recognized = recognizeLinesWithPPOCR(lines: target.lineBoxes, fallbackRect: cropRect, fallbackLangs: ["zh-Hans", "zh-Hant", "en-US"])
                    }
                    if (recognized ?? "").isEmpty {
                        if let vis = runAppleVisionSub(crop: subCg, langs: ["zh-Hans", "zh-Hant", "en-US"], autoDetect: false, correction: true) {
                            recognized = vis.text
                            cropVisionConf = vis.confidence
                            cropHasVision = true
                        }
                    }
                case .latin:
                    recognized = recognizeLatinWithPPOCR()
                }
            }

            let finalText = (recognized ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isPlausibleComicText(
                finalText,
                hasBubble: hasBubble,
                isUniformBg: isUniformBg,
                visionConf: cropVisionConf,
                hasVision: cropHasVision
            ) else {
                continue
            }

            let finalLineBoxes = orderedLines(
                target.lineBoxes.isEmpty ? [cropRect] : target.lineBoxes,
                isVertical: isVerticalCrop
            )
            let detectedTextUnion: CGRect = target.lineBoxes.isEmpty
                ? cropRect
                : target.lineBoxes.reduce(CGRect.null) { $0.union($1) }
            let renderBox: CGRect = {
                if let bubble = target.layoutBubbleBox, !detectedTextUnion.isNull, !detectedTextUnion.isEmpty {
                    let safeBubbleInner = bubble.insetBy(dx: bubble.width * 0.04, dy: bubble.height * 0.04)
                    let clampedCrop = cropRect.intersection(safeBubbleInner)
                    let detArea = max(1.0, detectedTextUnion.width * detectedTextUnion.height)
                    let cropArea = max(1.0, clampedCrop.width * clampedCrop.height)
                    if !clampedCrop.isNull && cropArea <= detArea * 1.75 {
                        return detectedTextUnion.union(clampedCrop)
                    }
                }
                return detectedTextUnion
            }()

            built.append(BuiltCluster(
                box: renderBox,
                bubbleBox: target.layoutBubbleBox,
                lineBoxes: finalLineBoxes,
                text: finalText,
                isVertical: isVerticalCrop
            ))
        }

        let clusters = Self.finalizeClusters(built, verticalMangaText: verticalMangaText)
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
            let analysis = Self.analyzePerimeter(
                buffer: pixelBuffer,
                imgW: width,
                imgH: height,
                box: cluster.box,
                hasBubble: cluster.bubbleBox != nil
            )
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
                    if !handledByAiModel {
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
                    }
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
            let imgBounds = CGRect(origin: .zero, size: imgSize)
            var pendingDraws: [PendingTextDraw] = []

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
                pendingDraws.append(PendingTextDraw(
                    cluster: cluster,
                    text: viText,
                    analysis: analysis,
                    drawRect: drawRect
                ))
            }

            Self.resolveOverlappingDrawRects(&pendingDraws, imgBounds: imgBounds)

            for item in pendingDraws {
                let targetFontSize = Self.estimateTargetFontSize(
                    cluster: item.cluster,
                    drawRect: item.drawRect,
                    preferredPtSize: preferredPtSize,
                    resolutionFactor: resolutionFactor,
                    autoFontSizeBySource: autoFontSizeBySource
                )

                Self.drawFittedVietnameseText(
                    in: rendererCtx.cgContext,
                    text: item.text,
                    in: item.drawRect,
                    preferredFontSize: targetFontSize,
                    resolutionFactor: resolutionFactor,
                    fontName: fontName,
                    isUniformBubble: item.analysis.isUniformBubble,
                    hasSpeechBubble: item.cluster.bubbleBox != nil,
                    luminance: item.analysis.luminance,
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
        box: CGRect,
        hasBubble: Bool = true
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

        // Count how many perimeter pixels closely match the median color (stricter for non-bubble free text near panel frames)
        var closeCount = 0
        for p in samples {
            let diff = abs(p.r - median.r) + abs(p.g - median.g) + abs(p.b - median.b)
            if diff <= 48 {
                closeCount += 1
            }
        }
        let closeRatio = Double(closeCount) / Double(samples.count)
        let requiredRatio = hasBubble ? 0.84 : 0.92

        return BgAnalysis(
            medianRgb: median,
            luminance: CGFloat(median.lum) / 255.0,
            isUniformBubble: closeRatio >= requiredRatio,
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

    private struct PendingTextDraw {
        let cluster: TextCluster
        let text: String
        let analysis: BgAnalysis
        var drawRect: CGRect
    }

    /// Resolves any intersecting draw rectangles (e.g. tight compound bubbles or adjacent vertical columns)
    /// along their dominant separation axis so Vietnamese text blocks never render overlapping each other.
    private static func resolveOverlappingDrawRects(_ items: inout [PendingTextDraw], imgBounds: CGRect) {
        guard items.count > 1 else { return }
        let gutter: CGFloat = 4.0
        for _ in 0..<4 {
            var changed = false
            for i in 0..<items.count {
                for j in (i + 1)..<items.count {
                    let r1 = items[i].drawRect
                    let r2 = items[j].drawRect
                    let inter = r1.intersection(r2)
                    guard !inter.isNull, inter.width > 1.0, inter.height > 1.0 else { continue }

                    let normDx = abs(r1.midX - r2.midX) / max(12.0, (r1.width + r2.width) * 0.5)
                    let normDy = abs(r1.midY - r2.midY) / max(12.0, (r1.height + r2.height) * 0.5)

                    let useHorizontalSplit: Bool
                    if normDx < 0.10 && normDy < 0.10 {
                        let u = r1.union(r2)
                        useHorizontalSplit = u.width > u.height * 1.15
                    } else {
                        useHorizontalSplit = normDx > normDy
                    }

                    if useHorizontalSplit {
                        let leftIdx = (r1.midX <= r2.midX) ? i : j
                        let rightIdx = (leftIdx == i) ? j : i
                        var left = items[leftIdx].drawRect
                        var right = items[rightIdx].drawRect
                        let minLeft = left.minX + 18.0
                        let maxRight = right.maxX - 18.0
                        guard minLeft + gutter < maxRight else { continue }
                        var splitX = (left.midX + right.midX) * 0.5
                        splitX = max(minLeft + gutter * 0.5, min(maxRight - gutter * 0.5, splitX))
                        left = CGRect(x: left.minX, y: left.minY, width: max(18.0, (splitX - gutter * 0.5) - left.minX), height: left.height).intersection(imgBounds)
                        right = CGRect(x: splitX + gutter * 0.5, y: right.minY, width: max(18.0, right.maxX - (splitX + gutter * 0.5)), height: right.height).intersection(imgBounds)
                        items[leftIdx].drawRect = left
                        items[rightIdx].drawRect = right
                        changed = true
                    } else {
                        let topIdx = (r1.midY <= r2.midY) ? i : j
                        let bottomIdx = (topIdx == i) ? j : i
                        var top = items[topIdx].drawRect
                        var bottom = items[bottomIdx].drawRect
                        let minTop = top.minY + 14.0
                        let maxBottom = bottom.maxY - 14.0
                        guard minTop + gutter < maxBottom else { continue }
                        var splitY = (top.midY + bottom.midY) * 0.5
                        splitY = max(minTop + gutter * 0.5, min(maxBottom - gutter * 0.5, splitY))
                        top = CGRect(x: top.minX, y: top.minY, width: top.width, height: max(14.0, (splitY - gutter * 0.5) - top.minY)).intersection(imgBounds)
                        bottom = CGRect(x: bottom.minX, y: splitY + gutter * 0.5, width: bottom.width, height: max(14.0, bottom.maxY - (splitY + gutter * 0.5))).intersection(imgBounds)
                        items[topIdx].drawRect = top
                        items[bottomIdx].drawRect = bottom
                        changed = true
                    }
                }
            }
            if !changed { break }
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
            let detClamped = detBubble.insetBy(dx: min(4, detBubble.width * 0.1), dy: min(4, detBubble.height * 0.1)).intersection(imgBounds)
            // Keep inside both detected oval contour and uniform pixel scan when valid
            let combined = scanned.union(cluster.box).intersection(detClamped)
            rawInterior = (combined.width >= 16 && combined.height >= 16) ? combined : detClamped
        } else {
            let escapedMargin = scanned.width > max(cluster.box.width * 2.2, 220)
                || scanned.height > max(cluster.box.height * 2.2, 160)
            if escapedMargin {
                let tightW = min(scanned.width, max(cluster.box.width + 24, cluster.box.width * 1.25))
                let tightH = min(scanned.height, max(cluster.box.height + 16, cluster.box.height * 1.25))
                rawInterior = CGRect(
                    x: cluster.box.midX - tightW * 0.5,
                    y: cluster.box.midY - tightH * 0.5,
                    width: tightW,
                    height: tightH
                ).intersection(imgBounds)
            } else {
                rawInterior = scanned
            }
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

        let minAllowed = max(6.0, 2.8 * resolutionFactor)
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
        let minFontSize = max(6.0, 2.8 * resolutionFactor)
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
        } else {
            // Packed small bubbles: shrink further so text stays strictly inside without colliding with neighbors.
            let emergencyMin = max(5.0, 1.9 * resolutionFactor)
            var fallbackSize = minFontSize * 0.82
            while !best.fits && fallbackSize >= emergencyMin {
                let probe = measure(at: fallbackSize)
                best = probe
                if probe.fits { break }
                fallbackSize *= 0.82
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
        cgContext.clip(to: hasSpeechBubble ? rect.insetBy(dx: -4, dy: -3) : rect.insetBy(dx: -10, dy: -8))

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
