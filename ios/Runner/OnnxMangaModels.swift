import CoreML
import Foundation
import OnnxRuntimeBindings
import UIKit

/// Output returned by comic detectors (`Comic Text & Bubble Detector` / `Comic Text Detector`).
struct MangaDetectionResult {
    let textBoxes: [CGRect]
    let bubbleBoxes: [CGRect]
    let strokeMask: [UInt8]?
}

// MARK: - Shared CoreML Hub (Neural Engine on Device, Exact CPU on VM Simulator)

enum CoreMLModelHub {
    private static let lock = NSLock()
    private static var models: [String: MLModel] = [:]

    static func isAvailable(resourceName: String) -> Bool {
        Bundle.main.url(forResource: resourceName, withExtension: "mlmodelc") != nil
    }

    static func model(forResource resourceName: String) -> MLModel? {
        lock.lock()
        defer { lock.unlock() }

        if let cached = models[resourceName] {
            return cached
        }

        guard let compiledUrl = Bundle.main.url(forResource: resourceName, withExtension: "mlmodelc") else {
            NSLog("CoreML model \(resourceName).mlmodelc not found in app bundle.")
            return nil
        }

        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        // Avoid macOS VM GPU/MPS reflect-pad driver divergence in Simulator; real iPhone uses full ANE+GPU.
        config.computeUnits = .cpuOnly
        #else
        config.computeUnits = .all
        #endif

        do {
            let loaded = try MLModel(contentsOf: compiledUrl, configuration: config)
            models[resourceName] = loaded
            return loaded
        } catch {
            NSLog("Failed to load CoreML model \(resourceName): \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Shared Crop, Stroke Mask & Alpha Feathering

enum MangaMaskHelper {
    struct CropMaskContext {
        let cropX: Int
        let cropY: Int
        let actualCropW: Int
        let actualCropH: Int
        let localHoleMinX: Int
        let localHoleMaxX: Int
        let localHoleMinY: Int
        let localHoleMaxY: Int
        let eraseMaskCrop: [Bool]
    }

    static func buildCropAndMask(
        buffer: [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        minCropSide: Int,
        isUniformBubble: Bool,
        perimeterAvgLum: Int,
        perimeterSamples: [(r: Int, g: Int, b: Int)],
        externalStrokeMask: [UInt8]?
    ) -> CropMaskContext? {
        let pad = 6
        let holeMinX = max(2, Int(box.minX) - pad)
        let holeMaxX = min(imgW - 3, Int(box.maxX) + pad)
        let holeMinY = max(2, Int(box.minY) - pad)
        let holeMaxY = min(imgH - 3, Int(box.maxY) + pad)
        let holeW = holeMaxX - holeMinX + 1
        let holeH = holeMaxY - holeMinY + 1
        guard holeW > 4, holeH > 4 else { return nil }

        let desiredSide = max(minCropSide, Int(Double(max(holeW, holeH)) * 1.6))
        let side = min(desiredSide, max(imgW, imgH))
        let actualCropW = min(imgW, side)
        let actualCropH = min(imgH, side)

        let centerX = (holeMinX + holeMaxX) / 2
        let centerY = (holeMinY + holeMaxY) / 2
        let cropX = max(0, min(imgW - actualCropW, centerX - actualCropW / 2))
        let cropY = max(0, min(imgH - actualCropH, centerY - actualCropH / 2))

        let localHoleMinX = holeMinX - cropX
        let localHoleMaxX = holeMaxX - cropX
        let localHoleMinY = holeMinY - cropY
        let localHoleMaxY = holeMaxY - cropY

        var eraseMaskCrop = [Bool](repeating: false, count: actualCropW * actualCropH)
        let hasExternalMask = (externalStrokeMask?.count == imgW * imgH)

        if isUniformBubble {
            for ly in localHoleMinY...localHoleMaxY {
                for lx in localHoleMinX...localHoleMaxX {
                    let gx = cropX + lx
                    let gy = cropY + ly
                    let idx = (gy * imgW + gx) * 4
                    let lum = (299 * Int(buffer[idx]) + 587 * Int(buffer[idx + 1]) + 114 * Int(buffer[idx + 2])) / 1000
                    if perimeterAvgLum > 180 && lum < 55 &&
                        (lx <= localHoleMinX + 2 || lx >= localHoleMaxX - 2 || ly <= localHoleMinY + 2 || ly >= localHoleMaxY - 2) {
                        continue
                    }
                    eraseMaskCrop[ly * actualCropW + lx] = true
                }
            }
        } else {
            var rawStrokeMask = [Bool](repeating: false, count: actualCropW * actualCropH)
            var extHits = 0
            if hasExternalMask, let ext = externalStrokeMask {
                for ly in localHoleMinY...localHoleMaxY {
                    let gy = cropY + ly
                    for lx in localHoleMinX...localHoleMaxX {
                        let gx = cropX + lx
                        if ext[gy * imgW + gx] > 0 {
                            rawStrokeMask[ly * actualCropW + lx] = true
                            extHits += 1
                        }
                    }
                }
            }

            if extHits < 8 {
                for ly in localHoleMinY...localHoleMaxY {
                    for lx in localHoleMinX...localHoleMaxX {
                        let gx = cropX + lx
                        let gy = cropY + ly
                        let idx = (gy * imgW + gx) * 4
                        let r = Int(buffer[idx])
                        let g = Int(buffer[idx + 1])
                        let b = Int(buffer[idx + 2])

                        var minPerimDist = 999
                        for s in perimeterSamples {
                            let d = abs(r - s.r) + abs(g - s.g) + abs(b - s.b)
                            if d < minPerimDist {
                                minPerimDist = d
                                if d < 18 { break }
                            }
                        }

                        let lum = (299 * r + 587 * g + 114 * b) / 1000
                        let isForeign = minPerimDist > 52
                        let isWhiteText = perimeterAvgLum < 150 && lum > 226
                        let isDarkText = perimeterAvgLum > 165 && lum < 75
                        if isForeign || isWhiteText || isDarkText {
                            rawStrokeMask[ly * actualCropW + lx] = true
                        }
                    }
                }
            }

            let dilate = 3
            for ly in max(1, localHoleMinY)...min(actualCropH - 2, localHoleMaxY) {
                for lx in max(1, localHoleMinX)...min(actualCropW - 2, localHoleMaxX) {
                    if rawStrokeMask[ly * actualCropW + lx] {
                        let y0 = max(0, ly - dilate)
                        let y1 = min(actualCropH - 1, ly + dilate)
                        let x0 = max(0, lx - dilate)
                        let x1 = min(actualCropW - 1, lx + dilate)
                        for dy in y0...y1 {
                            for dx in x0...x1 {
                                eraseMaskCrop[dy * actualCropW + dx] = true
                            }
                        }
                    }
                }
            }
        }

        return CropMaskContext(
            cropX: cropX,
            cropY: cropY,
            actualCropW: actualCropW,
            actualCropH: actualCropH,
            localHoleMinX: localHoleMinX,
            localHoleMaxX: localHoleMaxX,
            localHoleMinY: localHoleMinY,
            localHoleMaxY: localHoleMaxY,
            eraseMaskCrop: eraseMaskCrop
        )
    }

    static func featherAlpha(context c: CropMaskContext) -> [Float] {
        var alpha = [Float](repeating: 0.0, count: c.actualCropW * c.actualCropH)
        for i in 0..<c.eraseMaskCrop.count {
            alpha[i] = c.eraseMaskCrop[i] ? 1.0 : 0.0
        }
        var tempAlpha = alpha
        for _ in 0..<2 {
            for ly in max(1, c.localHoleMinY - 2)...min(c.actualCropH - 2, c.localHoleMaxY + 2) {
                for lx in max(1, c.localHoleMinX - 2)...min(c.actualCropW - 2, c.localHoleMaxX + 2) {
                    if c.eraseMaskCrop[ly * c.actualCropW + lx] {
                        tempAlpha[ly * c.actualCropW + lx] = 1.0
                        continue
                    }
                    var sum: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 {
                            sum += alpha[(ly + dy) * c.actualCropW + (lx + dx)]
                        }
                    }
                    tempAlpha[ly * c.actualCropW + lx] = sum / 9.0
                }
            }
            alpha = tempAlpha
        }
        return alpha
    }
}

// MARK: - Shared ONNX Runtime & Hardware Bitmap Helpers

private enum OnnxRuntimeHub {
    private static let lock = NSLock()
    private static var sharedEnv: ORTEnv?
    private static var sessions: [String: ORTSession] = [:]

    static func session(forResource resourceName: String) -> ORTSession? {
        lock.lock()
        defer { lock.unlock() }

        if let existing = sessions[resourceName] {
            return existing
        }

        guard let modelPath = Bundle.main.path(forResource: resourceName, ofType: "onnx") else {
            NSLog("ONNX model \(resourceName).onnx not found in app bundle.")
            return nil
        }

        do {
            if sharedEnv == nil {
                sharedEnv = try ORTEnv(loggingLevel: .warning)
            }
            guard let env = sharedEnv else { return nil }
            let options = try ORTSessionOptions()
            try options.setIntraOpNumThreads(4)
            try options.setGraphOptimizationLevel(.all)
            _ = try? options.appendExecutionProvider("xnnpack", providerOptions: ["intra_op_num_threads": "4"])
            let session = try ORTSession(env: env, modelPath: modelPath, sessionOptions: options)
            sessions[resourceName] = session
            return session
        } catch {
            NSLog("Failed to load ONNX session \(resourceName): \(error.localizedDescription)")
            return nil
        }
    }

    static func makeFloatValue(_ array: [Float], shape: [Int]) -> ORTValue? {
        var copy = array
        let data = NSMutableData(bytes: &copy, length: copy.count * MemoryLayout<Float>.stride)
        return try? ORTValue(
            tensorData: data,
            elementType: .float,
            shape: shape.map { NSNumber(value: $0) }
        )
    }

    static func makeInt64Value(_ array: [Int64], shape: [Int]) -> ORTValue? {
        var copy = array
        let data = NSMutableData(bytes: &copy, length: copy.count * MemoryLayout<Int64>.stride)
        return try? ORTValue(
            tensorData: data,
            elementType: .int64,
            shape: shape.map { NSNumber(value: $0) }
        )
    }

    private static func readTensorArray<T>(from value: ORTValue?) -> [T]? {
        guard let value = value, let data = try? value.tensorData() else { return nil }
        let stride = MemoryLayout<T>.stride
        let count = data.length / stride
        guard count > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: count * stride)
        data.getBytes(&out, length: count * stride)
        return out.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: T.self))
        }
    }

    static func readFloatArray(from value: ORTValue?) -> [Float]? {
        readTensorArray(from: value)
    }

    static func readInt64Array(from value: ORTValue?) -> [Int64]? {
        readTensorArray(from: value)
    }
}

private struct ScoredBox {
    let rect: CGRect
    let score: Float
}

private enum OnnxBoxOps {
    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        if inter.isNull || inter.isEmpty { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        return unionArea > 0 ? interArea / unionArea : 0
    }

    static func nms(_ boxes: [ScoredBox], iouThreshold: CGFloat) -> [CGRect] {
        let sorted = boxes.sorted { $0.score > $1.score }
        var kept: [CGRect] = []
        for candidate in sorted {
            let overlaps = kept.contains { iou($0, candidate.rect) > iouThreshold }
            if !overlaps {
                kept.append(candidate.rect)
            }
        }
        return kept
    }

    /// Renders `cgImage` into a fixed `canvasW x canvasH` RGBA buffer at top-left `(0, 0, drawW, drawH)`
    /// using C CoreGraphics hardware resampling, avoiding slow nested Swift loops.
    static func renderResizedRgba(
        cgImage: CGImage,
        canvasW: Int,
        canvasH: Int,
        drawW: Int,
        drawH: Int,
        fillGray: UInt8 = 114
    ) -> [UInt8]? {
        let bytesPerRow = canvasW * 4
        var rgba = [UInt8](repeating: fillGray, count: canvasH * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: canvasW,
            height: canvasH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        // CGBitmapContext origin is bottom-left, so placing top-left content draws at y = canvasH - drawH.
        ctx.draw(cgImage, in: CGRect(x: 0, y: canvasH - drawH, width: drawW, height: drawH))
        return rgba
    }
}

// MARK: - 1. Comic Text And Bubble Detector (`detector-v4-s_int8.onnx`, Apache-2.0)

final class ComicTextBubbleDetectorOnnx {

    static let shared = ComicTextBubbleDetectorOnnx()
    private init() {}

    private let resourceName = "detector-v4-s_int8"
    private let inputSize = 640
    private let bubbleConfidenceThreshold: Float = 0.30
    private let freeTextConfidenceThreshold: Float = 0.22

    var isAvailable: Bool {
        Bundle.main.url(forResource: resourceName, withExtension: "onnx") != nil
    }

    func detect(cgImage: CGImage) -> MangaDetectionResult? {
        guard let session = OnnxRuntimeHub.session(forResource: resourceName),
              let rgba = OnnxBoxOps.renderResizedRgba(
                  cgImage: cgImage,
                  canvasW: inputSize,
                  canvasH: inputSize,
                  drawW: inputSize,
                  drawH: inputSize
              ) else {
            return nil
        }

        let imgW = cgImage.width
        let imgH = cgImage.height
        let planeSize = inputSize * inputSize
        var chw = [Float](repeating: 0, count: 3 * planeSize)
        let inv255: Float = 1.0 / 255.0

        rgba.withUnsafeBufferPointer { buf in
            chw.withUnsafeMutableBufferPointer { dst in
                for i in 0..<planeSize {
                    let s = i * 4
                    dst[i] = Float(buf[s]) * inv255
                    dst[planeSize + i] = Float(buf[s + 1]) * inv255
                    dst[2 * planeSize + i] = Float(buf[s + 2]) * inv255
                }
            }
        }

        guard let imgVal = OnnxRuntimeHub.makeFloatValue(chw, shape: [1, 3, inputSize, inputSize]),
              let sizeVal = OnnxRuntimeHub.makeInt64Value([Int64(imgW), Int64(imgH)], shape: [1, 2]) else {
            return nil
        }

        guard let outputs = try? session.run(
            withInputs: ["images": imgVal, "orig_target_sizes": sizeVal],
            outputNames: Set(["labels", "boxes", "scores"]),
            runOptions: nil
        ),
        let labels = OnnxRuntimeHub.readInt64Array(from: outputs["labels"]),
        let boxes = OnnxRuntimeHub.readFloatArray(from: outputs["boxes"]),
        let scores = OnnxRuntimeHub.readFloatArray(from: outputs["scores"]) else {
            return nil
        }

        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        var rawBubbles: [ScoredBox] = []
        var rawTexts: [ScoredBox] = []

        let count = min(labels.count, min(scores.count, boxes.count / 4))
        for i in 0..<count {
            let label = labels[i]
            let score = scores[i]
            let threshold = (label == 0) ? bubbleConfidenceThreshold : freeTextConfidenceThreshold
            guard score >= threshold else { continue }
            let x1 = CGFloat(boxes[i * 4 + 0])
            let y1 = CGFloat(boxes[i * 4 + 1])
            let x2 = CGFloat(boxes[i * 4 + 2])
            let y2 = CGFloat(boxes[i * 4 + 3])
            let rect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).intersection(imgBounds)
            guard !rect.isNull, rect.width >= 10, rect.height >= 10 else { continue }

            if label == 0 {
                rawBubbles.append(ScoredBox(rect: rect, score: score))
            } else if label == 1 || label == 2 {
                rawTexts.append(ScoredBox(rect: rect, score: score))
            }
        }

        return MangaDetectionResult(
            textBoxes: OnnxBoxOps.nms(rawTexts, iouThreshold: 0.50),
            bubbleBoxes: OnnxBoxOps.nms(rawBubbles, iouThreshold: 0.55),
            strokeMask: nil
        )
    }
}

// MARK: - 2. Comic Text Detector CoreML Seg (`ComicTextSeg.mlmodelc`, GPL-3.0)

final class ComicTextDetectorOnnx {

    static let shared = ComicTextDetectorOnnx()
    private init() {}

    private let resourceName = "ComicTextSeg"
    private let inputSize = 1024

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
    }

    func detect(cgImage: CGImage) -> MangaDetectionResult? {
        guard let model = CoreMLModelHub.model(forResource: resourceName) else {
            return nil
        }

        let imgW = cgImage.width
        let imgH = cgImage.height
        let scale = min(Double(inputSize) / Double(imgW), Double(inputSize) / Double(imgH))
        let newW = max(1, min(inputSize, Int((Double(imgW) * scale).rounded())))
        let newH = max(1, min(inputSize, Int((Double(imgH) * scale).rounded())))

        guard let rgba = OnnxBoxOps.renderResizedRgba(
            cgImage: cgImage,
            canvasW: inputSize,
            canvasH: inputSize,
            drawW: newW,
            drawH: newH,
            fillGray: 114
        ) else {
            return nil
        }

        guard let inputArray = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: inputSize), NSNumber(value: inputSize)],
            dataType: .float32
        ) else {
            return nil
        }

        let planeSize = inputSize * inputSize
        let inPtr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let inv255: Float32 = 1.0 / 255.0

        // BGR planar [0..1] matching dmMaze/comic-text-detector preprocess_img.
        rgba.withUnsafeBufferPointer { buf in
            for i in 0..<planeSize {
                let s = i * 4
                inPtr[i] = Float32(buf[s + 2]) * inv255
                inPtr[planeSize + i] = Float32(buf[s + 1]) * inv255
                inPtr[2 * planeSize + i] = Float32(buf[s]) * inv255
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["images": MLFeatureValue(multiArray: inputArray)]),
              let outFeatures = try? model.prediction(from: provider),
              let segArray = outFeatures.featureValue(for: "seg")?.multiArrayValue else {
            return nil
        }

        let sY = segArray.strides[2].intValue
        let sX = segArray.strides[3].intValue
        let isFp16 = (segArray.dataType == .float16)
        let f16Ptr = isFp16 ? segArray.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let f32Ptr = isFp16 ? nil : segArray.dataPointer.assumingMemoryBound(to: Float32.self)

        func readSeg(_ y: Int, _ x: Int) -> Float {
            let offset = y * sY + x * sX
            return isFp16 ? Float(f16Ptr![offset]) : f32Ptr![offset]
        }

        var fullMask = [UInt8](repeating: 0, count: imgW * imgH)
        let sxScale = Float(newW) / Float(imgW)
        let syScale = Float(newH) / Float(imgH)

        // Precompute column mapping table once instead of float division per pixel.
        var sxTable = [Int](repeating: 0, count: imgW)
        for x in 0..<imgW {
            sxTable[x] = min(newW - 1, Int(Float(x) * sxScale))
        }

        for y in 0..<imgH {
            let sy = min(newH - 1, Int(Float(y) * syScale))
            let rowBase = sy * sY
            let outRow = y * imgW
            for x in 0..<imgW {
                let off = rowBase + sxTable[x] * sX
                let p = isFp16 ? Float(f16Ptr![off]) : f32Ptr![off]
                if p >= 0.28 {
                    fullMask[outRow + x] = 255
                }
            }
        }

        // Fast connected-component grid extraction over unpadded `seg` to supply coherent text block regions.
        let gridSize = 64
        var grid = [Bool](repeating: false, count: gridSize * gridSize)
        let cellW = max(1, newW / gridSize)
        let cellH = max(1, newH / gridSize)
        for gy in 0..<gridSize {
            let y0 = gy * cellH
            let y1 = min(newH, y0 + cellH)
            for gx in 0..<gridSize {
                let x0 = gx * cellW
                let x1 = min(newW, x0 + cellW)
                var active = false
                var sy = y0
                while sy < y1 && !active {
                    var sx = x0
                    while sx < x1 {
                        if readSeg(sy, sx) >= 0.25 {
                            active = true
                            break
                        }
                        sx += 2
                    }
                    sy += 2
                }
                grid[gy * gridSize + gx] = active
            }
        }

        var visited = [Bool](repeating: false, count: gridSize * gridSize)
        var textBoxes: [CGRect] = []
        let ratioX = CGFloat(imgW) / CGFloat(newW)
        let ratioY = CGFloat(imgH) / CGFloat(newH)
        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)

        for gy in 0..<gridSize {
            for gx in 0..<gridSize {
                let startIdx = gy * gridSize + gx
                guard grid[startIdx] && !visited[startIdx] else { continue }
                var queue = [(gx, gy)]
                visited[startIdx] = true
                var minGx = gx, maxGx = gx, minGy = gy, maxGy = gy
                var head = 0
                while head < queue.count {
                    let (cx, cy) = queue[head]
                    head += 1
                    minGx = min(minGx, cx); maxGx = max(maxGx, cx)
                    minGy = min(minGy, cy); maxGy = max(maxGy, cy)
                    for dy in -1...1 {
                        for dx in -1...1 {
                            let nx = cx + dx
                            let ny = cy + dy
                            guard nx >= 0 && nx < gridSize && ny >= 0 && ny < gridSize else { continue }
                            let nIdx = ny * gridSize + nx
                            if grid[nIdx] && !visited[nIdx] {
                                visited[nIdx] = true
                                queue.append((nx, ny))
                            }
                        }
                    }
                }
                let x = CGFloat(minGx * cellW) * ratioX
                let y = CGFloat(minGy * cellH) * ratioY
                let w = CGFloat((maxGx - minGx + 1) * cellW) * ratioX
                let h = CGFloat((maxGy - minGy + 1) * cellH) * ratioY
                let box = CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -6, dy: -6).intersection(imgBounds)
                if !box.isNull && box.width >= 12 && box.height >= 12 {
                    textBoxes.append(box)
                }
            }
        }

        return MangaDetectionResult(
            textBoxes: textBoxes,
            bubbleBoxes: [],
            strokeMask: fullMask
        )
    }
}

// MARK: - 3. AOT Inpainting CoreML (`AOTInpainter.mlmodelc`, MIT, INT8/FP16 Neural Engine)

final class AOTOnnxInpainter {

    static let shared = AOTOnnxInpainter()
    private init() {}

    private let resourceName = "AOTInpainter"
    private let modelSize = 512

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
    }

    func inpaintRegion(
        buffer: inout [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        isUniformBubble: Bool,
        perimeterAvgLum: Int,
        perimeterSamples: [(r: Int, g: Int, b: Int)],
        externalStrokeMask: [UInt8]? = nil
    ) -> Bool {
        guard let model = CoreMLModelHub.model(forResource: resourceName),
              let ctx = MangaMaskHelper.buildCropAndMask(
                  buffer: buffer,
                  imgW: imgW,
                  imgH: imgH,
                  box: box,
                  minCropSide: modelSize,
                  isUniformBubble: isUniformBubble,
                  perimeterAvgLum: perimeterAvgLum,
                  perimeterSamples: perimeterSamples,
                  externalStrokeMask: externalStrokeMask
              ) else {
            return false
        }

        if !ctx.eraseMaskCrop.contains(true) {
            return true
        }

        let actualCropW = ctx.actualCropW
        let actualCropH = ctx.actualCropH
        let cropX = ctx.cropX
        let cropY = ctx.cropY

        guard let imageArray = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: modelSize), NSNumber(value: modelSize)],
            dataType: .float32
        ),
        let maskArray = try? MLMultiArray(
            shape: [1, 1, NSNumber(value: modelSize), NSNumber(value: modelSize)],
            dataType: .float32
        ) else {
            return false
        }

        let iC = imageArray.strides[1].intValue
        let iY = imageArray.strides[2].intValue
        let iX = imageArray.strides[3].intValue
        let imgPtr = imageArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let mPtr = maskArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let mY = maskArray.strides[2].intValue
        let mX = maskArray.strides[3].intValue

        let scaleX = Float(actualCropW) / Float(modelSize)
        let scaleY = Float(actualCropH) / Float(modelSize)

        for my in 0..<modelSize {
            let sy = min(actualCropH - 1, Int(Float(my) * scaleY))
            let gy = cropY + sy
            for mx in 0..<modelSize {
                let sx = min(actualCropW - 1, Int(Float(mx) * scaleX))
                let gx = cropX + sx

                let isHole = ctx.eraseMaskCrop[sy * actualCropW + sx]
                let maskVal: Float = isHole ? 1.0 : 0.0
                let keepWeight: Float = 1.0 - maskVal

                let bIdx = (gy * imgW + gx) * 4
                let r = (Float(buffer[bIdx]) / 127.5 - 1.0) * keepWeight
                let g = (Float(buffer[bIdx + 1]) / 127.5 - 1.0) * keepWeight
                let b = (Float(buffer[bIdx + 2]) / 127.5 - 1.0) * keepWeight

                mPtr[my * mY + mx * mX] = maskVal
                let imgBase = my * iY + mx * iX
                imgPtr[0 * iC + imgBase] = r
                imgPtr[1 * iC + imgBase] = g
                imgPtr[2 * iC + imgBase] = b
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: imageArray),
            "mask": MLFeatureValue(multiArray: maskArray),
        ]),
        let outFeatures = try? model.prediction(from: provider),
        let outArray = outFeatures.featureValue(for: "inpainted")?.multiArrayValue else {
            return false
        }

        let oC = outArray.strides[1].intValue
        let oY = outArray.strides[2].intValue
        let oX = outArray.strides[3].intValue
        let isFp16 = (outArray.dataType == .float16)
        let f16Ptr = isFp16 ? outArray.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let f32Ptr = isFp16 ? nil : outArray.dataPointer.assumingMemoryBound(to: Float32.self)

        func readOut(_ c: Int, _ my: Int, _ mx: Int) -> Float {
            let offset = c * oC + my * oY + mx * oX
            let v = isFp16 ? Float(f16Ptr![offset]) : f32Ptr![offset]
            return max(0, min(255, (v + 1.0) * 127.5))
        }

        let alpha = MangaMaskHelper.featherAlpha(context: ctx)
        let invScaleX = Float(modelSize - 1) / Float(max(1, actualCropW - 1))
        let invScaleY = Float(modelSize - 1) / Float(max(1, actualCropH - 1))

        let yStart = max(0, ctx.localHoleMinY - 2)
        let yEnd = min(actualCropH - 1, ctx.localHoleMaxY + 2)
        let xStart = max(0, ctx.localHoleMinX - 2)
        let xEnd = min(actualCropW - 1, ctx.localHoleMaxX + 2)

        for ly in yStart...yEnd {
            let fy = Float(ly) * invScaleY
            let y0 = min(modelSize - 1, Int(fy))
            let y1 = min(modelSize - 1, y0 + 1)
            let wy = fy - Float(y0)
            let gy = cropY + ly

            for lx in xStart...xEnd {
                let a = alpha[ly * actualCropW + lx]
                if a <= 0.01 { continue }

                let fx = Float(lx) * invScaleX
                let x0 = min(modelSize - 1, Int(fx))
                let x1 = min(modelSize - 1, x0 + 1)
                let wx = fx - Float(x0)

                func sampleRgb(_ c: Int) -> Float {
                    let v00 = readOut(c, y0, x0)
                    let v01 = readOut(c, y0, x1)
                    let v10 = readOut(c, y1, x0)
                    let v11 = readOut(c, y1, x1)
                    let top = v00 + (v01 - v00) * wx
                    let bot = v10 + (v11 - v10) * wx
                    return top + (bot - top) * wy
                }

                let predR = sampleRgb(0)
                let predG = sampleRgb(1)
                let predB = sampleRgb(2)

                let gx = cropX + lx
                let bIdx = (gy * imgW + gx) * 4
                let origR = Float(buffer[bIdx])
                let origG = Float(buffer[bIdx + 1])
                let origB = Float(buffer[bIdx + 2])

                buffer[bIdx] = UInt8(max(0, min(255, Int((origR * (1.0 - a) + predR * a).rounded()))))
                buffer[bIdx + 1] = UInt8(max(0, min(255, Int((origG * (1.0 - a) + predG * a).rounded()))))
                buffer[bIdx + 2] = UInt8(max(0, min(255, Int((origB * (1.0 - a) + predB * a).rounded()))))
                buffer[bIdx + 3] = 255
            }
        }

        return true
    }
}
