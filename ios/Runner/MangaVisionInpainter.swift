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

    var errorDescription: String? {
        switch self {
        case .imageDownloadFailed(let msg):
            return "Không tải được ảnh: \(msg)"
        case .invalidImageData:
            return "Dữ liệu ảnh không hợp lệ."
        case .noTextDetected:
            return "Apple Vision không phát hiện chữ nào trong đoạn vừa chụp."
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

    /// Runs iOS 18+ Apple Vision OCR on an in-memory UIImage (e.g. WKWebView viewport snapshot),
    /// sends ONLY the recognized text strings to Gemini or on-device Apple Translation,
    /// erases original text, and overlays Vietnamese text.
    func translateSnapshotUIImage(
        _ uiImage: UIImage,
        modelId: String,
        inpaintModelId: String = "coregraphics-smart",
        detectorModelId: String = "vision-only",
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
        verticalMangaText: Bool,
        groupSpeechBubbles: Bool
    ) throws -> (clusters: [TextCluster], strokeMask: [UInt8]?) {
        var detResult: MangaDetectionResult?
        if detectorModelId == "bubble-detector" {
            detResult = ComicTextBubbleDetectorOnnx.shared.detect(cgImage: cgImage)
        } else if detectorModelId == "comic-text-detector" {
            detResult = ComicTextDetectorOnnx.shared.detect(cgImage: cgImage)
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
        // False keeps short SFX and stylized comic fonts from getting dropped
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let hasDetectorRegions = (detResult.map { !$0.bubbleBoxes.isEmpty || !$0.textBoxes.isEmpty } ?? false)
        guard !observations.isEmpty || hasDetectorRegions else {
            return ([], detResult?.strokeMask)
        }

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)

        struct RawObs {
            let rect: CGRect
            let text: String
        }

        var rawList: [RawObs] = []
        for obs in observations {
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
            rawList.append(RawObs(rect: rect, text: trimmed))
        }

        guard !rawList.isEmpty || hasDetectorRegions else { return ([], detResult?.strokeMask) }

        func orderedText(from members: [RawObs]) -> (joined: String, avgVertical: Bool) {
            let avgVertical = members.filter { $0.rect.height > $0.rect.width * 1.15 }.count >= (members.count + 1) / 2
            let ordered = members.sorted { a, b in
                if verticalMangaText && avgVertical {
                    if abs(a.rect.midX - b.rect.midX) > 12 {
                        return a.rect.midX > b.rect.midX
                    }
                    return a.rect.minY < b.rect.minY
                } else {
                    if abs(a.rect.minY - b.rect.minY) > 12 {
                        return a.rect.minY < b.rect.minY
                    }
                    return a.rect.minX < b.rect.minX
                }
            }
            return (ordered.map(\.text).joined(separator: " "), avgVertical)
        }

        if !groupSpeechBubbles {
            let clusters = rawList.enumerated().map { idx, item in
                TextCluster(
                    id: idx,
                    box: item.rect,
                    text: item.text,
                    isVertical: item.rect.height > item.rect.width * 1.25,
                    lineBoxes: [item.rect]
                )
            }
            return (clusters, detResult?.strokeMask)
        }

        struct CandidateGroup {
            var box: CGRect
            var bubbleBox: CGRect?
            var members: [RawObs]
        }

        var builtGroups: [CandidateGroup] = []
        var assignedIndices = Set<Int>()

        if let det = detResult, (!det.bubbleBoxes.isEmpty || !det.textBoxes.isEmpty) {
            struct Region {
                let rect: CGRect
                let isBubble: Bool
            }

            var regions: [Region] = det.bubbleBoxes.map { Region(rect: $0, isBubble: true) }
            for tb in det.textBoxes {
                let tbArea = max(1.0, tb.width * tb.height)
                let alreadyCovered = det.bubbleBoxes.contains { bb in
                    let inter = bb.intersection(tb)
                    return !inter.isNull && (inter.width * inter.height) / tbArea >= 0.5
                }
                if !alreadyCovered {
                    regions.append(Region(rect: tb, isBubble: false))
                }
            }

            var regionMembers: [[RawObs]] = Array(repeating: [], count: regions.count)
            for (idx, obs) in rawList.enumerated() {
                let obsCenter = CGPoint(x: obs.rect.midX, y: obs.rect.midY)
                let obsArea = max(1.0, obs.rect.width * obs.rect.height)
                var bestRegionIdx: Int?
                var bestScore: CGFloat = 0

                for (rIdx, region) in regions.enumerated() {
                    let expanded = region.rect.insetBy(dx: -4, dy: -4)
                    let inter = expanded.intersection(obs.rect)
                    guard !inter.isNull else { continue }
                    let overlap = (inter.width * inter.height) / obsArea
                    let containsCenter = expanded.contains(obsCenter)
                    guard overlap >= 0.40 || containsCenter else { continue }
                    let bonus: CGFloat = region.isBubble ? 0.15 : 0.0
                    let score = overlap + (containsCenter ? 0.25 : 0.0) + bonus
                    if score > bestScore {
                        bestScore = score
                        bestRegionIdx = rIdx
                    }
                }

                if let rIdx = bestRegionIdx {
                    regionMembers[rIdx].append(obs)
                    assignedIndices.insert(idx)
                }
            }

            // Fallback: if the AI detector found a text/bubble box where full-page Vision OCR missed text
            // (e.g. small, stylized, or free-text on artwork), run a tight upscaled cropped Vision OCR pass.
            let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
            for (rIdx, region) in regions.enumerated() where regionMembers[rIdx].isEmpty {
                let cropRect = region.rect.insetBy(dx: -12, dy: -12).intersection(imgBounds).integral
                guard cropRect.width >= 14, cropRect.height >= 14,
                      let subCg = cgImage.cropping(to: cropRect) else {
                    continue
                }
                let ocrCg = Self.upscaleForTightOcrIfNeeded(subCg) ?? subCg
                let subReq = VNRecognizeTextRequest()
                subReq.recognitionLevel = .accurate
                subReq.automaticallyDetectsLanguage = true
                subReq.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
                subReq.usesLanguageCorrection = false
                subReq.minimumTextHeight = 0.03
                let subHandler = VNImageRequestHandler(cgImage: ocrCg, orientation: .up, options: [:])
                try? subHandler.perform([subReq])
                guard let subObs = subReq.results, !subObs.isEmpty else { continue }
                for obs in subObs {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, candidate.confidence >= 0.08 else { continue }
                    let bb = obs.boundingBox
                    let mappedRect = CGRect(
                        x: cropRect.minX + bb.minX * cropRect.width,
                        y: cropRect.minY + (1.0 - bb.maxY) * cropRect.height,
                        width: bb.width * cropRect.width,
                        height: bb.height * cropRect.height
                    )
                    regionMembers[rIdx].append(RawObs(rect: mappedRect, text: trimmed))
                }
            }

            for (rIdx, members) in regionMembers.enumerated() where !members.isEmpty {
                let unionBox = members.reduce(CGRect.null) { $0.union($1.rect) }
                let reg = regions[rIdx]
                builtGroups.append(
                    CandidateGroup(
                        box: unionBox,
                        bubbleBox: reg.isBubble ? reg.rect : nil,
                        members: members
                    )
                )
            }
        }

        // Proximity grouping fallback for any OCR lines outside ONNX detector regions (or when vision-only).
        let remaining = rawList.enumerated().compactMap { assignedIndices.contains($0.offset) ? nil : $0.element }
        if !remaining.isEmpty {
            let n = remaining.count
            var parent = Array(0..<n)

            func find(_ x: Int) -> Int {
                var v = x
                while parent[v] != v {
                    parent[v] = parent[parent[v]]
                    v = parent[v]
                }
                return v
            }

            func union(_ a: Int, _ b: Int) {
                let ra = find(a)
                let rb = find(b)
                if ra != rb { parent[rb] = ra }
            }

            for i in 0..<n {
                for j in (i + 1)..<n {
                    let r1 = remaining[i].rect
                    let r2 = remaining[j].rect
                    let refUnit = max(min(r1.height, r1.width), min(r2.height, r2.width), 18)
                    let gapX = max(refUnit * 1.25, imgW * 0.028)
                    let gapY = max(refUnit * 1.40, imgH * 0.025)
                    let horizontalClose = !CGRect(x: r1.minX - gapX, y: 0, width: r1.width + gapX * 2, height: 1)
                        .intersection(CGRect(x: r2.minX, y: 0, width: r2.width, height: 1)).isNull
                        || abs(r1.midX - r2.midX) <= max(r1.width, r2.width) * 0.55

                    if horizontalClose && r1.insetBy(dx: -gapX, dy: -gapY).intersects(r2) {
                        let merged = r1.union(r2)
                        if merged.width < imgW * 0.78 && merged.height < imgH * 0.46 {
                            union(i, j)
                        }
                    }
                }
            }

            var proxGroups: [Int: [RawObs]] = [:]
            for i in 0..<n {
                proxGroups[find(i), default: []].append(remaining[i])
            }
            for (_, members) in proxGroups {
                let unionBox = members.reduce(CGRect.null) { $0.union($1.rect) }
                builtGroups.append(CandidateGroup(box: unionBox, bubbleBox: nil, members: members))
            }
        }

        let sortedGroups = builtGroups.sorted { g1, g2 in
            if abs(g1.box.minY - g2.box.minY) > 40 {
                return g1.box.minY < g2.box.minY
            }
            return verticalMangaText ? (g1.box.maxX > g2.box.maxX) : (g1.box.minX < g2.box.minX)
        }

        let clusters = sortedGroups.enumerated().map { clusterIdx, grp -> TextCluster in
            let info = orderedText(from: grp.members)
            return TextCluster(
                id: clusterIdx,
                box: grp.box,
                text: info.joined,
                isVertical: info.avgVertical,
                bubbleBox: grp.bubbleBox,
                lineBoxes: grp.members.map(\.rect)
            )
        }

        return (clusters, detResult?.strokeMask)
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
        for cluster in clusters {
            let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !viText.isEmpty else { continue }

            let analysis = Self.analyzePerimeter(buffer: pixelBuffer, imgW: width, imgH: height, box: cluster.box)
            bubbleAnalyses[cluster.id] = analysis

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
                        externalStrokeMask: strokeMask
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
                        externalStrokeMask: strokeMask
                    )
                }

                if !handledByAiModel {
                    Self.diffusionInpaintTextStrokes(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        perimeterSamples: analysis.samples,
                        externalStrokeMask: strokeMask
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
        guard src.width < 180 || src.height < 140 else { return nil }
        let outW = min(640, src.width * 2)
        let outH = min(640, src.height * 2)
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

    /// Detects text stroke pixels by comparing against outer perimeter colors + local contrast,
    /// leaving surrounding artwork (ocean waves, gradients, screentones) untouched, then diffuses
    /// surrounding clean colors smoothly into ONLY the masked text stroke pixels.
    private static func diffusionInpaintTextStrokes(
        buffer: inout [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        perimeterSamples: [RgbPixel],
        externalStrokeMask: [UInt8]? = nil
    ) {
        let pad = 4
        let minX = max(0, Int(box.minX) - pad)
        let maxX = min(imgW - 1, Int(box.maxX) + pad)
        let minY = max(0, Int(box.minY) - pad)
        let maxY = min(imgH - 1, Int(box.maxY) + pad)

        let patchW = maxX - minX + 1
        let patchH = maxY - minY + 1
        guard patchW > 4, patchH > 4 else { return }

        // Border pixels (1px frame) are guaranteed unmasked anchor colors
        var mask = [Bool](repeating: false, count: patchW * patchH)
        var rArr = [Float](repeating: 0, count: patchW * patchH)
        var gArr = [Float](repeating: 0, count: patchW * patchH)
        var bArr = [Float](repeating: 0, count: patchW * patchH)
        let hasExternalMask = (externalStrokeMask?.count == imgW * imgH)

        // Precompute average perimeter luminance
        let avgPerimLum: Int = perimeterSamples.isEmpty
            ? 128
            : perimeterSamples.map(\.lum).reduce(0, +) / perimeterSamples.count

        for py in 0..<patchH {
            let gy = minY + py
            for px in 0..<patchW {
                let gx = minX + px
                let bIdx = (gy * imgW + gx) * 4
                let pIdx = py * patchW + px

                let r = Int(buffer[bIdx])
                let g = Int(buffer[bIdx + 1])
                let b = Int(buffer[bIdx + 2])
                rArr[pIdx] = Float(r)
                gArr[pIdx] = Float(g)
                bArr[pIdx] = Float(b)

                // Keep 2px outer border unmasked as diffusion boundary
                if px < 2 || px >= patchW - 2 || py < 2 || py >= patchH - 2 {
                    continue
                }

                if hasExternalMask, let ext = externalStrokeMask, ext[gy * imgW + gx] > 0 {
                    mask[pIdx] = true
                    continue
                }

                // Distance to closest background color found on perimeter
                var minPerimDist = 999
                for s in perimeterSamples {
                    let d = abs(r - s.r) + abs(g - s.g) + abs(b - s.b)
                    if d < minPerimDist {
                        minPerimDist = d
                        if d < 18 { break }
                    }
                }

                let lum = (299 * r + 587 * g + 114 * b) / 1000
                // Mark as text stroke if color deviates from perimeter OR is crisp white/dark stroke contrasting with avg perimeter
                let isOutlineOrForeignColor = minPerimDist > 52
                let isBrightTextOverDarkBg = avgPerimLum < 150 && lum > 228
                let isDarkTextOverBrightBg = avgPerimLum > 165 && lum < 75

                if isOutlineOrForeignColor || isBrightTextOverDarkBg || isDarkTextOverBrightBg {
                    mask[pIdx] = true
                }
            }
        }

        // Dilate mask by 2px so anti-aliased stroke edges and text shadows are cleanly removed
        var dilatedMask = mask
        for py in 2..<(patchH - 2) {
            for px in 2..<(patchW - 2) {
                if mask[py * patchW + px] {
                    for dy in -2...2 {
                        for dx in -2...2 {
                            dilatedMask[(py + dy) * patchW + (px + dx)] = true
                        }
                    }
                }
            }
        }

        // Initialize masked pixels from nearest horizontal/vertical unmasked edge
        for py in 2..<(patchH - 2) {
            for px in 2..<(patchW - 2) {
                let idx = py * patchW + px
                if !dilatedMask[idx] { continue }

                var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0
                var weight: Float = 0

                // Search 4 cardinal directions for closest unmasked background pixel
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    var sx = px + dx
                    var sy = py + dy
                    var dist = 1
                    while sx >= 0 && sx < patchW && sy >= 0 && sy < patchH && dist < 40 {
                        let sIdx = sy * patchW + sx
                        if !dilatedMask[sIdx] {
                            let w = 1.0 / Float(dist)
                            sumR += rArr[sIdx] * w
                            sumG += gArr[sIdx] * w
                            sumB += bArr[sIdx] * w
                            weight += w
                            break
                        }
                        sx += dx
                        sy += dy
                        dist += 1
                    }
                }

                if weight > 0 {
                    rArr[idx] = sumR / weight
                    gArr[idx] = sumG / weight
                    bArr[idx] = sumB / weight
                }
            }
        }

        // Multi-pass harmonic neighbor diffusion ONLY over masked pixels
        for _ in 0..<18 {
            for py in 2..<(patchH - 2) {
                for px in 2..<(patchW - 2) {
                    let idx = py * patchW + px
                    if !dilatedMask[idx] { continue }

                    let up = (py - 1) * patchW + px
                    let dn = (py + 1) * patchW + px
                    let lf = py * patchW + (px - 1)
                    let rt = py * patchW + (px + 1)

                    rArr[idx] = (rArr[up] + rArr[dn] + rArr[lf] + rArr[rt]) * 0.25
                    gArr[idx] = (gArr[up] + gArr[dn] + gArr[lf] + gArr[rt]) * 0.25
                    bArr[idx] = (bArr[up] + bArr[dn] + bArr[lf] + bArr[rt]) * 0.25
                }
            }
        }

        // Write ONLY masked pixels back to buffer (preserving all original background pixels!)
        for py in 2..<(patchH - 2) {
            let gy = minY + py
            for px in 2..<(patchW - 2) {
                let pIdx = py * patchW + px
                if !dilatedMask[pIdx] { continue }
                let bIdx = (gy * imgW + (minX + px)) * 4
                buffer[bIdx] = UInt8(max(0, min(255, Int(rArr[pIdx]))))
                buffer[bIdx + 1] = UInt8(max(0, min(255, Int(gArr[pIdx]))))
                buffer[bIdx + 2] = UInt8(max(0, min(255, Int(bArr[pIdx]))))
                buffer[bIdx + 3] = 255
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
        let lineMetrics = lines.compactMap { rect -> CGFloat? in
            let w = rect.width
            let h = rect.height
            guard w >= 4, h >= 4 else { return nil }
            let isVerticalCol = cluster.isVertical || (h > w * 1.65)
            return isVerticalCol ? w : h
        }
        guard !lineMetrics.isEmpty else { return userBase }

        let avgLineMetric = lineMetrics.reduce(0, +) / CGFloat(lineMetrics.count)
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
