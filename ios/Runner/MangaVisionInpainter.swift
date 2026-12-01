import UIKit
import Vision
import WebKit

struct TextCluster {
    let id: Int
    var box: CGRect       // Top-left pixel coordinates in image space
    var text: String
    var isVertical: Bool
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
    /// sends ONLY the recognized text strings to Gemini, erases original text, and overlays Vietnamese text.
    func translateSnapshotUIImage(
        _ uiImage: UIImage,
        modelId: String,
        inpaintModelId: String = "coregraphics-smart",
        apiKey: String,
        translationStyle: String,
        fontSizeScale: Double,
        fontName: String,
        verticalMangaText: Bool,
        groupSpeechBubbles: Bool,
        completion: @escaping (Result<(Data, Int, [TranslatedBubblePair]), Error>) -> Void
    ) {
        guard let cgImage = uiImage.cgImage else {
            completion(.failure(MangaPipelineError.invalidImageData))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let clusters = try self.detectTextClusters(
                    cgImage: cgImage,
                    verticalMangaText: verticalMangaText,
                    groupSpeechBubbles: groupSpeechBubbles
                )

                guard !clusters.isEmpty else {
                    completion(.failure(MangaPipelineError.noTextDetected))
                    return
                }

                let inputs = clusters.map { OcrClusterInput(id: $0.id, text: $0.text) }

                // Send ONLY text strings to Gemini (never send the image!)
                GeminiTranslateService.shared.translateClusters(
                    clusters: inputs,
                    modelId: modelId,
                    apiKey: apiKey,
                    translationStyle: translationStyle
                ) { result in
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
                                preferredPtSize: fontSizeScale,
                                fontName: fontName
                            ), let outData = rendered.jpegData(compressionQuality: 0.92) else {
                                completion(.failure(MangaPipelineError.invalidImageData))
                                return
                            }
                            completion(.success((outData, clusters.count, pairs)))
                        }
                    }
                }
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func detectTextClusters(
        cgImage: CGImage,
        verticalMangaText: Bool,
        groupSpeechBubbles: Bool
    ) throws -> [TextCluster] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
        // False keeps short SFX and stylized comic fonts from getting dropped
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.012

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return []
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
            guard !trimmed.isEmpty, candidate.confidence >= 0.15 else { continue }

            let bb = obs.boundingBox
            let rect = CGRect(
                x: bb.minX * imgW,
                y: (1.0 - bb.maxY) * imgH,
                width: bb.width * imgW,
                height: bb.height * imgH
            )
            if rect.width < 8 || rect.height < 8 { continue }
            rawList.append(RawObs(rect: rect, text: trimmed))
        }

        guard !rawList.isEmpty else { return [] }

        if !groupSpeechBubbles {
            return rawList.enumerated().map { idx, item in
                TextCluster(
                    id: idx,
                    box: item.rect,
                    text: item.text,
                    isVertical: item.rect.height > item.rect.width * 1.25
                )
            }
        }

        let n = rawList.count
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
                let r1 = rawList[i].rect
                let r2 = rawList[j].rect
                let refUnit = max(min(r1.height, r1.width), min(r2.height, r2.width), 18)
                let gapX = max(refUnit * 1.25, imgW * 0.028)
                let gapY = max(refUnit * 1.05, imgH * 0.020)

                if r1.insetBy(dx: -gapX, dy: -gapY).intersects(r2) {
                    let merged = r1.union(r2)
                    if merged.width < imgW * 0.70 && merged.height < imgH * 0.42 {
                        union(i, j)
                    }
                }
            }
        }

        var groups: [Int: [RawObs]] = [:]
        for i in 0..<n {
            groups[find(i), default: []].append(rawList[i])
        }

        var clusters: [TextCluster] = []
        let sortedGroupKeys = groups.keys.sorted { k1, k2 in
            let r1 = groups[k1]!.reduce(CGRect.null) { $0.union($1.rect) }
            let r2 = groups[k2]!.reduce(CGRect.null) { $0.union($1.rect) }
            if abs(r1.minY - r2.minY) > 40 {
                return r1.minY < r2.minY
            }
            return verticalMangaText ? (r1.maxX > r2.maxX) : (r1.minX < r2.minX)
        }

        for (clusterIdx, key) in sortedGroupKeys.enumerated() {
            let members = groups[key]!
            let unionBox = members.reduce(CGRect.null) { $0.union($1.rect) }
            let avgVertical = members.filter { $0.rect.height > $0.rect.width * 1.15 }.count >= (members.count + 1) / 2

            let orderedMembers = members.sorted { a, b in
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

            let joinedText = orderedMembers.map(\.text).joined(separator: " ")
            clusters.append(
                TextCluster(
                    id: clusterIdx,
                    box: unionBox,
                    text: joinedText,
                    isVertical: avgVertical
                )
            )
        }

        return clusters
    }

    private func eraseAndOverlayText(
        cgImage: CGImage,
        clusters: [TextCluster],
        translations: [Int: String],
        inpaintModelId: String,
        preferredPtSize: Double,
        fontName: String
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

        // Step 1: Inpaint pixels directly in pixelBuffer (uniform bubble fill OR stroke-masked diffusion)
        var bubbleAnalyses: [Int: BgAnalysis] = [:]
        for cluster in clusters {
            let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !viText.isEmpty else { continue }

            let analysis = Self.analyzePerimeter(buffer: pixelBuffer, imgW: width, imgH: height, box: cluster.box)
            bubbleAnalyses[cluster.id] = analysis

            var handledByMigan = false
            if inpaintModelId == "migan-coreml" {
                let avgLum = analysis.samples.isEmpty
                    ? Int(analysis.luminance * 255)
                    : analysis.samples.map(\.lum).reduce(0, +) / analysis.samples.count
                let simpleSamples = analysis.samples.map { (r: $0.r, g: $0.g, b: $0.b) }
                handledByMigan = MIGANCoreMLInpainter.shared.inpaintRegion(
                    buffer: &pixelBuffer,
                    imgW: width,
                    imgH: height,
                    box: cluster.box,
                    isUniformBubble: analysis.isUniformBubble,
                    perimeterAvgLum: avgLum,
                    perimeterSamples: simpleSamples
                )
            }

            if !handledByMigan {
                if analysis.isUniformBubble {
                    Self.fillUniformBubble(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        bg: analysis.medianRgb
                    )
                } else {
                    Self.diffusionInpaintTextStrokes(
                        buffer: &pixelBuffer,
                        imgW: width,
                        imgH: height,
                        box: cluster.box,
                        perimeterSamples: analysis.samples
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

        return renderer.image { _ in
            UIImage(cgImage: cleanedCgImage).draw(in: CGRect(origin: .zero, size: imgSize))

            let resolutionFactor = max(1.0, CGFloat(width) / 390.0)
            let baseFontSize = CGFloat(preferredPtSize) * resolutionFactor

            for cluster in clusters {
                let viText = (translations[cluster.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !viText.isEmpty, let analysis = bubbleAnalyses[cluster.id] else { continue }

                var drawRect = cluster.box
                if analysis.isUniformBubble && cluster.box.height > cluster.box.width * 1.15 && analysis.luminance > 0.65 {
                    drawRect = Self.expandHorizontallyInsideBrightBubble(
                        buffer: pixelBuffer,
                        imgW: width,
                        imgH: height,
                        seedRect: cluster.box
                    )
                } else {
                    drawRect = cluster.box.insetBy(dx: -6, dy: -4).intersection(CGRect(origin: .zero, size: imgSize))
                }

                Self.drawFittedVietnameseText(
                    text: viText,
                    in: drawRect,
                    preferredFontSize: baseFontSize,
                    fontName: fontName,
                    isUniformBubble: analysis.isUniformBubble,
                    isLightBackground: analysis.luminance > 0.52
                )
            }
        }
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
        perimeterSamples: [RgbPixel]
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

    private static func expandHorizontallyInsideBrightBubble(
        buffer: [UInt8],
        imgW: Int,
        imgH: Int,
        seedRect: CGRect
    ) -> CGRect {
        let midY = max(0, min(imgH - 1, Int(seedRect.midY)))
        let maxExpand = min(Int(seedRect.height * 0.45), imgW / 7)

        func isBright(_ x: Int, _ y: Int) -> Bool {
            let idx = (y * imgW + x) * 4
            guard idx + 2 < buffer.count else { return false }
            let lum = (299 * Int(buffer[idx]) + 587 * Int(buffer[idx + 1]) + 114 * Int(buffer[idx + 2])) / 1000
            return lum > 175
        }

        var leftX = Int(seedRect.minX)
        var step = 0
        while leftX > 4 && step < maxExpand {
            if !isBright(leftX - 1, midY) { break }
            leftX -= 1
            step += 1
        }

        var rightX = Int(seedRect.maxX)
        step = 0
        while rightX < imgW - 4 && step < maxExpand {
            if !isBright(rightX + 1, midY) { break }
            rightX += 1
            step += 1
        }

        let safeLeft = min(Int(seedRect.minX), leftX + 4)
        let safeRight = max(Int(seedRect.maxX), rightX - 4)
        return CGRect(
            x: CGFloat(safeLeft),
            y: seedRect.minY,
            width: CGFloat(max(Int(seedRect.width), safeRight - safeLeft)),
            height: seedRect.height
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

    private static func drawFittedVietnameseText(
        text: String,
        in rect: CGRect,
        preferredFontSize: CGFloat,
        fontName: String,
        isUniformBubble: Bool,
        isLightBackground: Bool
    ) {
        guard rect.width > 12, rect.height > 12 else { return }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 1.06

        let fillColor: UIColor
        let outlineColor: UIColor?
        if isUniformBubble {
            fillColor = isLightBackground
                ? UIColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1.0)
                : UIColor.white
            outlineColor = isLightBackground ? nil : UIColor.black
        } else {
            fillColor = UIColor.white
            outlineColor = UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 0.96)
        }

        let minFontSize: CGFloat = 11.0
        var fontSize = max(minFontSize, min(preferredFontSize * 1.15, rect.height * 0.72))

        var chosenFont = resolveFont(named: fontName, size: fontSize)
        var chosenBounds = CGRect.zero

        while fontSize >= minFontSize {
            let font = resolveFont(named: fontName, size: fontSize)
            let measureAttr = NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .paragraphStyle: paragraph,
                ]
            )
            let bounds = measureAttr.boundingRect(
                with: CGSize(width: rect.width, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            chosenFont = font
            chosenBounds = bounds
            if bounds.height <= rect.height * 1.08 {
                break
            }
            fontSize -= 1.0
        }

        let verticalOffset = max(0, (rect.height - chosenBounds.height) * 0.5)
        let targetRect = CGRect(
            x: rect.minX,
            y: rect.minY + verticalOffset,
            width: rect.width,
            height: max(chosenBounds.height + 4, rect.height - verticalOffset)
        )

        if let outlineColor = outlineColor {
            let strokeAttr = NSAttributedString(
                string: text,
                attributes: [
                    .font: chosenFont,
                    .paragraphStyle: paragraph,
                    .strokeColor: outlineColor,
                    .strokeWidth: 7.5,
                ]
            )
            strokeAttr.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }

        let fillAttr = NSAttributedString(
            string: text,
            attributes: [
                .font: chosenFont,
                .paragraphStyle: paragraph,
                .foregroundColor: fillColor,
            ]
        )
        fillAttr.draw(with: targetRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}
