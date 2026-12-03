import CoreML
import Foundation
import UIKit

/// Unified output returned by CoreML comic detectors (`RT-DETR`, `PPOCRDet`, `ComicTextSeg`).
struct MangaDetectionResult {
    let textBoxes: [CGRect]      // text inside bubbles (RT-DETR class 1, or Seg blocks)
    let bubbleBoxes: [CGRect]    // speech/thought bubble containers (RT-DETR class 0)
    let freeTextBoxes: [CGRect]  // free text outside bubbles (RT-DETR class 2)
    let dbLineBoxes: [CGRect]    // fine-grained text lines from PP-OCRv5 DBNet
    let strokeMask: [UInt8]?     // optional pixel-level stroke mask from ComicTextSeg
}

// MARK: - Shared CoreML Hub (Neural Engine / GPU / CPU)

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
        config.computeUnits = preferredComputeUnits(for: resourceName)

        do {
            let loaded = try MLModel(contentsOf: compiledUrl, configuration: config)
            models[resourceName] = loaded
            return loaded
        } catch {
            NSLog("Failed to load CoreML model \(resourceName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Pins FP16-sensitive detection/OCR/AOT models to CPU Float32 (matching EasyComix) while allowing
    /// FP16-stable MI-GAN to leverage the Neural Engine.
    private static func preferredComputeUnits(for resourceName: String) -> MLComputeUnits {
        switch resourceName {
        case "MIGAN":
            return .cpuAndNeuralEngine
        default:
            return .cpuOnly
        }
    }

    /// Pre-loads core detection CoreML models on a background thread so first translation has zero cold-start stutter.
    static func warmUpAllOnDevice() {
        #if !targetEnvironment(simulator)
        let names = [
            "RTDETRBubbleDetector",
            "PPOCRDet",
        ]
        for name in names {
            _ = model(forResource: name)
        }
        #endif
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

        var maskBytes = [UInt8](repeating: 0, count: actualCropW * actualCropH)
        var packedPerim = [UInt8]()
        packedPerim.reserveCapacity(perimeterSamples.count * 3)
        for s in perimeterSamples {
            packedPerim.append(UInt8(max(0, min(255, s.r))))
            packedPerim.append(UInt8(max(0, min(255, s.g))))
            packedPerim.append(UInt8(max(0, min(255, s.b))))
        }

        let extCount = Int32(externalStrokeMask?.count ?? 0)
        let perimLen = Int32(perimeterSamples.count)
        let dilateRad: Int32 = isUniformBubble ? 0 : (externalStrokeMask != nil ? 4 : 3)
        let uniformFlag: UInt8 = isUniformBubble ? 1 : 0

        buffer.withUnsafeBufferPointer { bufPtr in
            let bufBase = bufPtr.baseAddress
            _ = maskBytes.withUnsafeMutableBufferPointer { maskPtr in
                let maskBase = maskPtr.baseAddress
                func callBuild(_ perimPtr: UnsafePointer<UInt8>?, _ pCount: Int32, _ extPtr: UnsafePointer<UInt8>?, _ extLen: Int32) -> Int32 {
                    manga_build_stroke_mask(
                        bufBase,
                        Int32(imgW),
                        Int32(imgH),
                        Int32(cropX),
                        Int32(cropY),
                        Int32(actualCropW),
                        Int32(actualCropH),
                        Int32(localHoleMinX),
                        Int32(localHoleMaxX),
                        Int32(localHoleMinY),
                        Int32(localHoleMaxY),
                        uniformFlag,
                        Int32(perimeterAvgLum),
                        perimPtr,
                        pCount,
                        extPtr,
                        extLen,
                        dilateRad,
                        maskBase
                    )
                }

                if packedPerim.isEmpty {
                    if let ext = externalStrokeMask {
                        return ext.withUnsafeBufferPointer { extPtr in
                            callBuild(nil, 0, extPtr.baseAddress, extCount)
                        }
                    }
                    return callBuild(nil, 0, nil, 0)
                } else {
                    return packedPerim.withUnsafeBufferPointer { perimPtr in
                        if let ext = externalStrokeMask {
                            return ext.withUnsafeBufferPointer { extPtr in
                                callBuild(perimPtr.baseAddress, perimLen, extPtr.baseAddress, extCount)
                            }
                        }
                        return callBuild(perimPtr.baseAddress, perimLen, nil, 0)
                    }
                }
            }
        }

        let eraseMaskCrop = maskBytes.map { $0 != 0 }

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
        let maskBytes: [UInt8] = c.eraseMaskCrop.map { $0 ? 1 : 0 }
        var alpha = [Float](repeating: 0.0, count: c.actualCropW * c.actualCropH)
        maskBytes.withUnsafeBufferPointer { mPtr in
            alpha.withUnsafeMutableBufferPointer { aPtr in
                manga_feather_alpha(
                    mPtr.baseAddress,
                    Int32(c.actualCropW),
                    Int32(c.actualCropH),
                    Int32(c.localHoleMinX),
                    Int32(c.localHoleMaxX),
                    Int32(c.localHoleMinY),
                    Int32(c.localHoleMaxY),
                    2,
                    aPtr.baseAddress
                )
            }
        }
        return alpha
    }
}

// MARK: - Shared Geometry, Resampling & Tensor Utilities

struct ScoredBox {
    let rect: CGRect
    let score: Float
}

enum CoreMLVisionOps {
    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        if inter.isNull || inter.isEmpty { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        return unionArea > 0 ? interArea / unionArea : 0
    }

    static func nms(_ boxes: [ScoredBox], iouThreshold: CGFloat) -> [CGRect] {
        guard !boxes.isEmpty else { return [] }
        var flatBoxes = [Float]()
        flatBoxes.reserveCapacity(boxes.count * 4)
        var scores = [Float]()
        scores.reserveCapacity(boxes.count)
        for b in boxes {
            flatBoxes.append(Float(b.rect.minX))
            flatBoxes.append(Float(b.rect.minY))
            flatBoxes.append(Float(b.rect.maxX))
            flatBoxes.append(Float(b.rect.maxY))
            scores.append(b.score)
        }
        var keepIndices = [Int32](repeating: -1, count: boxes.count)
        let keptCount = flatBoxes.withUnsafeBufferPointer { bPtr in
            scores.withUnsafeBufferPointer { sPtr in
                keepIndices.withUnsafeMutableBufferPointer { kPtr in
                    manga_nms_boxes(
                        bPtr.baseAddress,
                        sPtr.baseAddress,
                        Int32(boxes.count),
                        Float(iouThreshold),
                        kPtr.baseAddress,
                        Int32(boxes.count)
                    )
                }
            }
        }
        guard keptCount > 0 else { return [] }
        return (0..<Int(keptCount)).compactMap { idx -> CGRect? in
            let orig = Int(keepIndices[idx])
            guard orig >= 0, orig < boxes.count else { return nil }
            return boxes[orig].rect
        }
    }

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
        let ok: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: basePtr,
                      width: canvasW,
                      height: canvasH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            // CGBitmapContext origin is bottom-left; drawing at y = canvasH - drawH puts content at top-left in memory.
            ctx.draw(cgImage, in: CGRect(x: 0, y: canvasH - drawH, width: drawW, height: drawH))
            return true
        }
        return ok ? rgba : nil
    }

    /// Generates overlapping vertical tile rectangles when `imgH` exceeds `triggerRatio * imgW`.
    static func verticalTiles(imgW: Int, imgH: Int, triggerRatio: Double, tileHeightRatio: Double, strideFraction: Double) -> [CGRect] {
        guard Double(imgH) > Double(imgW) * triggerRatio else {
            return [CGRect(x: 0, y: 0, width: imgW, height: imgH)]
        }
        let tileH = max(256, min(imgH, Int((Double(imgW) * tileHeightRatio).rounded())))
        let stepY = max(128, Int((Double(tileH) * strideFraction).rounded()))
        var tiles: [CGRect] = []
        var y = 0
        while y < imgH {
            let h = min(tileH, imgH - y)
            let rectY = (h < tileH && y > 0) ? max(0, imgH - tileH) : y
            let rectH = imgH - rectY > tileH ? tileH : (imgH - rectY)
            tiles.append(CGRect(x: 0, y: rectY, width: imgW, height: rectH))
            if rectY + rectH >= imgH { break }
            y += stepY
        }
        return tiles
    }

    static func loadVocabPreservingSpace(resourceName: String) -> [String]? {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "txt"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }
        return lines.isEmpty ? nil : lines
    }

    /// Decodes CTC sequence `[1, T, V]` into string + calibrated `[0..1]` mean softmax confidence.
    static func decodeCtc(logitsArr: MLMultiArray, vocab: [String]) -> (text: String, confidence: Float)? {
        let timeSteps = logitsArr.shape[1].intValue
        let vocabCount = logitsArr.shape[2].intValue
        let sT = logitsArr.strides[1].intValue
        let sV = logitsArr.strides[2].intValue

        let isFp16 = (logitsArr.dataType == .float16)
        let f16 = isFp16 ? logitsArr.dataPointer.assumingMemoryBound(to: Float16.self) : nil
        let f32 = isFp16 ? nil : logitsArr.dataPointer.assumingMemoryBound(to: Float32.self)

        var outChars = ""
        var confSum: Float = 0
        var confCount = 0
        var prevIdx = -1

        for t in 0..<timeSteps {
            let base = t * sT
            var bestIdx = 0
            var bestVal: Float = -1e9
            var minVal: Float = 1e9
            var sumVal: Float = 0
            for v in 0..<vocabCount {
                let off = base + v * sV
                let p = isFp16 ? Float(f16![off]) : f32![off]
                if p > bestVal {
                    bestVal = p
                    bestIdx = v
                }
                if p < minVal { minVal = p }
                sumVal += p
            }

            if bestIdx != 0 && bestIdx != prevIdx && bestIdx < vocab.count {
                let calibratedProb: Float
                if minVal >= -0.002 && bestVal <= 1.002 && abs(sumVal - 1.0) <= 0.08 {
                    calibratedProb = max(0, min(1, bestVal))
                } else {
                    var expSum: Float = 0
                    for v in 0..<vocabCount {
                        let off = base + v * sV
                        let p = isFp16 ? Float(f16![off]) : f32![off]
                        expSum += expf(p - bestVal)
                    }
                    calibratedProb = expSum > 0 ? min(1.0, 1.0 / expSum) : 0
                }
                outChars += vocab[bestIdx]
                confSum += calibratedProb
                confCount += 1
            }
            prevIdx = bestIdx
        }

        let trimmed = outChars.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, confCount > 0 else { return nil }
        return (trimmed, confSum / Float(confCount))
    }
}

// MARK: - 1. RT-DETR Bubble & Free-Text Detector (`RTDETRBubbleDetector.mlmodelc`, Apache-2.0)

final class RTDETRBubbleDetectorCoreML {

    static let shared = RTDETRBubbleDetectorCoreML()
    private init() {}

    private let resourceName = "RTDETRBubbleDetector"
    private let inputSize = 640
    private let bubbleThreshold: Float = 0.70
    private let textBubbleThreshold: Float = 0.70
    private let freeTextThreshold: Float = 0.70

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
    }

    func detect(cgImage: CGImage) -> MangaDetectionResult? {
        guard let model = CoreMLModelHub.model(forResource: resourceName) else {
            return nil
        }

        let imgW = cgImage.width
        let imgH = cgImage.height
        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)

        var rawBubbles: [ScoredBox] = []
        var rawTextBubbles: [ScoredBox] = []
        var rawFreeTexts: [ScoredBox] = []

        func runTile(_ tileCg: CGImage, offsetX: CGFloat, offsetY: CGFloat, tileW: CGFloat, tileH: CGFloat) {
            guard let rgba = CoreMLVisionOps.renderResizedRgba(
                cgImage: tileCg,
                canvasW: inputSize,
                canvasH: inputSize,
                drawW: inputSize,
                drawH: inputSize
            ),
            let inputArray = try? MLMultiArray(
                shape: [1, 3, NSNumber(value: inputSize), NSNumber(value: inputSize)],
                dataType: .float32
            ) else {
                return
            }

            let iC = inputArray.strides[1].intValue
            let iY = inputArray.strides[2].intValue
            let iX = inputArray.strides[3].intValue
            let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
            let inv255: Float32 = 1.0 / 255.0
            rgba.withUnsafeBufferPointer { buf in
                for y in 0..<inputSize {
                    let rowSrc = y * inputSize
                    let rowDst = y * iY
                    for x in 0..<inputSize {
                        let s = (rowSrc + x) * 4
                        let d = rowDst + x * iX
                        ptr[0 * iC + d] = Float32(buf[s]) * inv255
                        ptr[1 * iC + d] = Float32(buf[s + 1]) * inv255
                        ptr[2 * iC + d] = Float32(buf[s + 2]) * inv255
                    }
                }
            }

            guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
                "images": MLFeatureValue(multiArray: inputArray)
            ]),
            let out = try? model.prediction(from: provider),
            let scoresArr = out.featureValue(for: "scores")?.multiArrayValue,
            let boxesArr = out.featureValue(for: "boxes")?.multiArrayValue else {
                return
            }

            let qCount = scoresArr.shape[1].intValue
            let numCls = scoresArr.shape[2].intValue
            let sQ = scoresArr.strides[1].intValue
            let sC = scoresArr.strides[2].intValue
            let bQ = boxesArr.strides[1].intValue
            let bK = boxesArr.strides[2].intValue

            let scoresFp16 = (scoresArr.dataType == .float16)
            let boxesFp16 = (boxesArr.dataType == .float16)
            let sF16 = scoresFp16 ? scoresArr.dataPointer.assumingMemoryBound(to: Float16.self) : nil
            let sF32 = scoresFp16 ? nil : scoresArr.dataPointer.assumingMemoryBound(to: Float32.self)
            let bF16 = boxesFp16 ? boxesArr.dataPointer.assumingMemoryBound(to: Float16.self) : nil
            let bF32 = boxesFp16 ? nil : boxesArr.dataPointer.assumingMemoryBound(to: Float32.self)

            @inline(__always) func readScore(_ q: Int, _ c: Int) -> Float {
                let off = q * sQ + c * sC
                return scoresFp16 ? Float(sF16![off]) : sF32![off]
            }
            @inline(__always) func readBox(_ q: Int, _ k: Int) -> CGFloat {
                let off = q * bQ + k * bK
                return CGFloat(boxesFp16 ? Float(bF16![off]) : bF32![off])
            }

            for q in 0..<qCount {
                let c0 = (numCls > 0) ? readScore(q, 0) : 0
                let c1 = (numCls > 1) ? readScore(q, 1) : 0
                let c2 = (numCls > 2) ? readScore(q, 2) : 0

                // EasyComix RTDETRBubbleDetector: class 0 is background / empty bubble contour -> skip whenever argmax == 0.
                guard c1 > c0 || c2 > c0 else { continue }
                let isFreeText = c2 > c1
                let score = isFreeText ? c2 : c1
                let thresh = isFreeText ? freeTextThreshold : bubbleThreshold
                guard score >= thresh else { continue }

                let cx = readBox(q, 0)
                let cy = readBox(q, 1)
                let bw = readBox(q, 2)
                let bh = readBox(q, 3)

                let rect = CGRect(
                    x: offsetX + (cx - bw * 0.5) * tileW,
                    y: offsetY + (cy - bh * 0.5) * tileH,
                    width: bw * tileW,
                    height: bh * tileH
                ).intersection(imgBounds)

                guard !rect.isNull, rect.width >= 8, rect.height >= 10 else { continue }
                let isDegenerateFullFrame = rect.width > CGFloat(imgW) * 0.90 && rect.height > CGFloat(imgH) * 0.85
                guard !isDegenerateFullFrame else { continue }

                if isFreeText {
                    rawFreeTexts.append(ScoredBox(rect: rect, score: score))
                } else {
                    rawBubbles.append(ScoredBox(rect: rect, score: score))
                    rawTextBubbles.append(ScoredBox(rect: rect, score: score))
                }
            }
        }

        let tiles = CoreMLVisionOps.verticalTiles(
            imgW: imgW,
            imgH: imgH,
            triggerRatio: 2.40,
            tileHeightRatio: 1.25,
            strideFraction: 0.72
        )
        for tileRect in tiles {
            if tileRect.width == CGFloat(imgW) && tileRect.height == CGFloat(imgH) {
                runTile(cgImage, offsetX: 0, offsetY: 0, tileW: CGFloat(imgW), tileH: CGFloat(imgH))
            } else if let cropped = cgImage.cropping(to: tileRect) {
                runTile(cropped, offsetX: tileRect.minX, offsetY: tileRect.minY, tileW: tileRect.width, tileH: tileRect.height)
            }
        }

        // Also run 1 global full-page pass for moderately tall strips so huge speech bubbles spanning tiles aren't clipped.
        if tiles.count > 1 && Double(imgH) <= Double(imgW) * 2.8 {
            runTile(cgImage, offsetX: 0, offsetY: 0, tileW: CGFloat(imgW), tileH: CGFloat(imgH))
        }

        return MangaDetectionResult(
            textBoxes: CoreMLVisionOps.nms(rawTextBubbles, iouThreshold: 0.50),
            bubbleBoxes: CoreMLVisionOps.nms(rawBubbles, iouThreshold: 0.55),
            freeTextBoxes: CoreMLVisionOps.nms(rawFreeTexts, iouThreshold: 0.50),
            dbLineBoxes: [],
            strokeMask: nil
        )
    }
}

typealias ComicTextBubbleDetectorOnnx = RTDETRBubbleDetectorCoreML

// MARK: - 2. PP-OCRv5 DBNet Line Detector (`PPOCRDet.mlmodelc`, Apache-2.0)

final class PPOCRDetCoreML {

    static let shared = PPOCRDetCoreML()
    private init() {}

    private let resourceName = "PPOCRDet"
    private let inputSize = 960
    private let inferLock = NSLock()

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
    }

    func detectLines(cgImage: CGImage) -> [CGRect] {
        guard let model = CoreMLModelHub.model(forResource: resourceName) else {
            return []
        }

        inferLock.lock()
        defer { inferLock.unlock() }

        let imgW = cgImage.width
        let imgH = cgImage.height
        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        var rawLines: [ScoredBox] = []

        func runTile(_ tileCg: CGImage, offsetX: CGFloat, offsetY: CGFloat, tileW: Int, tileH: Int) {
            let scale = min(Double(inputSize) / Double(max(1, tileW)), Double(inputSize) / Double(max(1, tileH)))
            let drawW = max(32, min(inputSize, Int((Double(tileW) * scale).rounded())))
            let drawH = max(32, min(inputSize, Int((Double(tileH) * scale).rounded())))

            guard let rgba = CoreMLVisionOps.renderResizedRgba(
                cgImage: tileCg,
                canvasW: inputSize,
                canvasH: inputSize,
                drawW: drawW,
                drawH: drawH,
                fillGray: 255
            ),
            let inputArray = try? MLMultiArray(
                shape: [1, 3, NSNumber(value: inputSize), NSNumber(value: inputSize)],
                dataType: .float32
            ) else {
                return
            }

            let iC = inputArray.strides[1].intValue
            let iY = inputArray.strides[2].intValue
            let iX = inputArray.strides[3].intValue
            let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
            let inv255: Float = 1.0 / 255.0

            // EasyComix PPOCRv6TextDetector preprocessing: RGB channel order with ImageNet mean/std.
            let m0: Float = 0.485, m1: Float = 0.456, m2: Float = 0.406
            let invS0: Float = 1.0 / 0.229, invS1: Float = 1.0 / 0.224, invS2: Float = 1.0 / 0.225

            rgba.withUnsafeBufferPointer { buf in
                for y in 0..<inputSize {
                    let rowSrc = y * inputSize
                    let rowDst = y * iY
                    for x in 0..<inputSize {
                        let s = (rowSrc + x) * 4
                        let d = rowDst + x * iX
                        let r = Float(buf[s]) * inv255
                        let g = Float(buf[s + 1]) * inv255
                        let b = Float(buf[s + 2]) * inv255
                        ptr[0 * iC + d] = (r - m0) * invS0
                        ptr[1 * iC + d] = (g - m1) * invS1
                        ptr[2 * iC + d] = (b - m2) * invS2
                    }
                }
            }

            guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
                "x": MLFeatureValue(multiArray: inputArray)
            ]),
            let out = try? model.prediction(from: provider),
            let probArr = out.featureValue(for: "prob_map")?.multiArrayValue else {
                return
            }

            let pY = probArr.strides[2].intValue
            let pX = probArr.strides[3].intValue
            let isFp16 = (probArr.dataType == .float16)
            let f16 = isFp16 ? probArr.dataPointer.assumingMemoryBound(to: Float16.self) : nil
            let f32 = isFp16 ? nil : probArr.dataPointer.assumingMemoryBound(to: Float32.self)

            var denseProb = [Float](repeating: 0, count: drawW * drawH)
            for y in 0..<drawH {
                let rowSrc = y * pY
                let rowDst = y * drawW
                for x in 0..<drawW {
                    let off = rowSrc + x * pX
                    denseProb[rowDst + x] = isFp16 ? Float(f16![off]) : f32![off]
                }
            }

            let maxBoxes = 512
            var outXyxy = [Float](repeating: 0, count: maxBoxes * 4)
            let foundCount = denseProb.withUnsafeBufferPointer { pPtr in
                outXyxy.withUnsafeMutableBufferPointer { oPtr in
                    manga_db_postprocess(
                        pPtr.baseAddress,
                        Int32(drawW),
                        Int32(drawH),
                        0.20,
                        0.45,
                        1.40,
                        oPtr.baseAddress,
                        Int32(maxBoxes)
                    )
                }
            }

            guard foundCount > 0 else { return }
            let sx = CGFloat(tileW) / CGFloat(drawW)
            let sy = CGFloat(tileH) / CGFloat(drawH)

            for i in 0..<Int(foundCount) {
                let x1 = offsetX + CGFloat(outXyxy[i * 4 + 0]) * sx
                let y1 = offsetY + CGFloat(outXyxy[i * 4 + 1]) * sy
                let x2 = offsetX + CGFloat(outXyxy[i * 4 + 2]) * sx
                let y2 = offsetY + CGFloat(outXyxy[i * 4 + 3]) * sy
                guard x2 > x1, y2 > y1 else { continue }
                let rect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).intersection(imgBounds)
                guard !rect.isNull, rect.width >= 5, rect.height >= 5 else { continue }
                rawLines.append(ScoredBox(rect: rect, score: Float(rect.width * rect.height)))
            }
        }

        let tiles = CoreMLVisionOps.verticalTiles(
            imgW: imgW,
            imgH: imgH,
            triggerRatio: 1.25,
            tileHeightRatio: 1.00,
            strideFraction: 0.72
        )
        for tileRect in tiles {
            if tileRect.width == CGFloat(imgW) && tileRect.height == CGFloat(imgH) {
                runTile(cgImage, offsetX: 0, offsetY: 0, tileW: imgW, tileH: imgH)
            } else if let cropped = cgImage.cropping(to: tileRect) {
                runTile(
                    cropped,
                    offsetX: tileRect.minX,
                    offsetY: tileRect.minY,
                    tileW: Int(tileRect.width),
                    tileH: Int(tileRect.height)
                )
            }
        }
        // Dense high-res manga pages/double-spreads (1450px+): add 2x2 overlapping passes so tiny Japanese kanji keep >= 5px height on 960x960.
        if tiles.count == 1 && max(imgW, imgH) >= 1450 {
            let hw = Int(Double(imgW) * 0.58)
            let hh = Int(Double(imgH) * 0.58)
            let quads = [
                CGRect(x: 0, y: 0, width: hw, height: hh),
                CGRect(x: imgW - hw, y: 0, width: hw, height: hh),
                CGRect(x: 0, y: imgH - hh, width: hw, height: hh),
                CGRect(x: imgW - hw, y: imgH - hh, width: hw, height: hh),
            ]
            for qRect in quads {
                if let cropped = cgImage.cropping(to: qRect) {
                    runTile(cropped, offsetX: qRect.minX, offsetY: qRect.minY, tileW: hw, tileH: hh)
                }
            }
        }

        return CoreMLVisionOps.nms(rawLines, iouThreshold: 0.45)
    }
}

// MARK: - 3. PP-OCRv5 Multilingual Line Recognizer (`PPOCRRec.mlmodelc`, Apache-2.0)

final class PPOCRRecCoreML {

    static let shared = PPOCRRecCoreML()
    private init() {}

    private let resourceName = "PPOCRRec"
    private let inputH = 48
    private let inputW = 640
    private let lock = NSLock()
    private var cachedVocab: [String]?

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
            && Bundle.main.url(forResource: "ppocrv5_vocab", withExtension: "txt") != nil
    }

    private func loadVocab() -> [String]? {
        if let v = cachedVocab { return v }
        let v = CoreMLVisionOps.loadVocabPreservingSpace(resourceName: "ppocrv5_vocab")
        cachedVocab = v
        return v
    }

    /// Recognizes a single horizontal text line crop (Chinese, English, Japanese horizontal).
    func recognize(cropCgImage: CGImage) -> (text: String, confidence: Float)? {
        lock.lock()
        defer { lock.unlock() }

        guard let model = CoreMLModelHub.model(forResource: resourceName),
              let vocab = loadVocab() else {
            return nil
        }

        let srcW = max(1, cropCgImage.width)
        let srcH = max(1, cropCgImage.height)
        let ratio = Double(srcW) / Double(srcH)
        let resizedW = min(inputW, max(8, Int(ceil(Double(inputH) * ratio))))

        let bytesPerRow = resizedW * 4
        var rgba = [UInt8](repeating: 255, count: inputH * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: resizedW,
            height: inputH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropCgImage, in: CGRect(x: 0, y: 0, width: resizedW, height: inputH))

        guard let inputArray = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: inputH), NSNumber(value: inputW)],
            dataType: .float32
        ) else {
            return nil
        }

        // Default zero = normalized mid-gray (0.0) for right padding [resizedW ..< inputW]
        let totalElems = max(inputArray.count, inputArray.strides[0].intValue * inputArray.shape[0].intValue)
        memset(inputArray.dataPointer, 0, totalElems * MemoryLayout<Float32>.stride)
        let sC = inputArray.strides[1].intValue
        let sY = inputArray.strides[2].intValue
        let sX = inputArray.strides[3].intValue
        let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)

        // Exact verified PP-OCRv5_mobile_rec preprocessing: BGR (v / 127.5) - 1.0
        for y in 0..<inputH {
            let srcRow = y * bytesPerRow
            let dstRow = y * sY
            for x in 0..<resizedW {
                let bIdx = srcRow + x * 4
                let r = Float(rgba[bIdx]) / 127.5 - 1.0
                let g = Float(rgba[bIdx + 1]) / 127.5 - 1.0
                let b = Float(rgba[bIdx + 2]) / 127.5 - 1.0
                let dst = dstRow + x * sX
                ptr[0 * sC + dst] = b
                ptr[1 * sC + dst] = g
                ptr[2 * sC + dst] = r
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "x": MLFeatureValue(multiArray: inputArray)
        ]),
        let out = try? model.prediction(from: provider),
        let logitsArr = out.featureValue(for: "logits")?.multiArrayValue else {
            return nil
        }

        return CoreMLVisionOps.decodeCtc(logitsArr: logitsArr, vocab: vocab)
    }
}

// MARK: - 4. BrainOCR Korean Line Recognizer (`BrainOCR.mlmodelc`, Apache-2.0)

final class BrainOcrCoreML {

    static let shared = BrainOcrCoreML()
    private init() {}

    private let resourceName = "BrainOCR"
    private let inputH = 64
    private let inputW = 100
    private let lock = NSLock()
    private var cachedVocab: [String]?

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
            && Bundle.main.url(forResource: "brainocr_vocab", withExtension: "txt") != nil
    }

    private func loadVocab() -> [String]? {
        if let v = cachedVocab { return v }
        let v = CoreMLVisionOps.loadVocabPreservingSpace(resourceName: "brainocr_vocab")
        cachedVocab = v
        return v
    }

    /// Recognizes a single horizontal Korean/English line crop via TPS + VGG + BiLSTM CoreML.
    func recognize(cropCgImage: CGImage) -> (text: String, confidence: Float)? {
        lock.lock()
        defer { lock.unlock() }

        guard let model = CoreMLModelHub.model(forResource: resourceName),
              let vocab = loadVocab() else {
            return nil
        }

        let srcW = max(1, cropCgImage.width)
        let srcH = max(1, cropCgImage.height)
        let ratio = Double(srcW) / Double(srcH)
        let resizedW = min(inputW, max(1, Int(ceil(Double(inputH) * ratio))))

        let bytesPerRow = resizedW * 4
        var rgba = [UInt8](repeating: 255, count: inputH * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba,
            width: resizedW,
            height: inputH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropCgImage, in: CGRect(x: 0, y: 0, width: resizedW, height: inputH))

        guard let inputArray = try? MLMultiArray(
            shape: [1, 1, NSNumber(value: inputH), NSNumber(value: inputW)],
            dataType: .float32
        ) else {
            return nil
        }

        let sY = inputArray.strides[2].intValue
        let sX = inputArray.strides[3].intValue
        let ptr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)

        // Exact Pororo NormalizePAD: grayscale (gray / 127.5 - 1.0), edge-column replicated right padding.
        for y in 0..<inputH {
            let srcRow = y * bytesPerRow
            let dstRow = y * sY
            var lastVal: Float = 1.0
            for x in 0..<resizedW {
                let bIdx = srcRow + x * 4
                let gray = 0.299 * Float(rgba[bIdx]) + 0.587 * Float(rgba[bIdx + 1]) + 0.114 * Float(rgba[bIdx + 2])
                let norm = gray / 127.5 - 1.0
                ptr[dstRow + x * sX] = norm
                lastVal = norm
            }
            if resizedW < inputW {
                for x in resizedW..<inputW {
                    ptr[dstRow + x * sX] = lastVal
                }
            }
        }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [
            "x": MLFeatureValue(multiArray: inputArray)
        ]),
        let out = try? model.prediction(from: provider),
        let logitsArr = out.featureValue(for: "logits")?.multiArrayValue else {
            return nil
        }

        return CoreMLVisionOps.decodeCtc(logitsArr: logitsArr, vocab: vocab)
    }
}

// MARK: - 5. Comic Text Seg CoreML (`ComicTextSeg.mlmodelc`, GPL-3.0)

final class ComicTextDetectorOnnx {

    static let shared = ComicTextDetectorOnnx()
    private init() {}

    private let resourceName = "ComicTextSeg"
    private let inputSize = 1024

    var isAvailable: Bool {
        CoreMLModelHub.isAvailable(resourceName: resourceName)
    }

    func segmentStrokeMask(cgImage: CGImage) -> [UInt8]? {
        detect(cgImage: cgImage, extractBoxes: false)?.strokeMask
    }

    func detect(cgImage: CGImage, extractBoxes: Bool = true) -> MangaDetectionResult? {
        guard let model = CoreMLModelHub.model(forResource: resourceName) else {
            return nil
        }

        let imgW = cgImage.width
        let imgH = cgImage.height
        let scale = min(Double(inputSize) / Double(imgW), Double(inputSize) / Double(imgH))
        let newW = max(1, min(inputSize, Int((Double(imgW) * scale).rounded())))
        let newH = max(1, min(inputSize, Int((Double(imgH) * scale).rounded())))

        guard let rgba = CoreMLVisionOps.renderResizedRgba(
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

        let iC = inputArray.strides[1].intValue
        let iY = inputArray.strides[2].intValue
        let iX = inputArray.strides[3].intValue
        let inPtr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)
        let inv255: Float32 = 1.0 / 255.0

        // BGR planar [0..1] matching dmMaze/comic-text-detector preprocess_img.
        rgba.withUnsafeBufferPointer { buf in
            for y in 0..<inputSize {
                let rowSrc = y * inputSize
                let rowDst = y * iY
                for x in 0..<inputSize {
                    let s = (rowSrc + x) * 4
                    let d = rowDst + x * iX
                    inPtr[0 * iC + d] = Float32(buf[s + 2]) * inv255
                    inPtr[1 * iC + d] = Float32(buf[s + 1]) * inv255
                    inPtr[2 * iC + d] = Float32(buf[s]) * inv255
                }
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

        var fullMask = [UInt8](repeating: 0, count: imgW * imgH)
        let sxScale = Float(newW) / Float(imgW)
        let syScale = Float(newH) / Float(imgH)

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

        guard extractBoxes else {
            return MangaDetectionResult(
                textBoxes: [],
                bubbleBoxes: [],
                freeTextBoxes: [],
                dbLineBoxes: [],
                strokeMask: fullMask
            )
        }

        // High-res 256x256 connected-components via Rust FFI (4x sharper than legacy 64x64 grid).
        var validSeg = [Float](repeating: 0, count: newW * newH)
        for y in 0..<newH {
            let rowBase = y * sY
            let outRow = y * newW
            for x in 0..<newW {
                let off = rowBase + x * sX
                validSeg[outRow + x] = isFp16 ? Float(f16Ptr![off]) : f32Ptr![off]
            }
        }

        let maxBoxes = 256
        var outXyxy = [Float](repeating: 0, count: maxBoxes * 4)
        let kept = validSeg.withUnsafeBufferPointer { sPtr in
            outXyxy.withUnsafeMutableBufferPointer { oPtr in
                manga_extract_seg_boxes(
                    sPtr.baseAddress,
                    Int32(newW),
                    1,
                    Int32(newW),
                    Int32(newH),
                    256,
                    0.38,
                    oPtr.baseAddress,
                    Int32(maxBoxes)
                )
            }
        }

        let imgBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        let ratioX = CGFloat(imgW) / CGFloat(newW)
        let ratioY = CGFloat(imgH) / CGFloat(newH)
        var textBoxes: [CGRect] = []
        if kept > 0 {
            textBoxes.reserveCapacity(Int(kept))
            for i in 0..<Int(kept) {
                let x1 = CGFloat(outXyxy[i * 4 + 0]) * ratioX
                let y1 = CGFloat(outXyxy[i * 4 + 1]) * ratioY
                let x2 = CGFloat(outXyxy[i * 4 + 2]) * ratioX
                let y2 = CGFloat(outXyxy[i * 4 + 3]) * ratioY
                let box = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
                    .insetBy(dx: -4, dy: -4)
                    .intersection(imgBounds)
                if !box.isNull && box.width >= 14 && box.height >= 12 {
                    textBoxes.append(box)
                }
            }
        }

        return MangaDetectionResult(
            textBoxes: textBoxes,
            bubbleBoxes: [],
            freeTextBoxes: [],
            dbLineBoxes: [],
            strokeMask: fullMask
        )
    }
}

// MARK: - 6. AOT Inpainting CoreML (`AOTInpainter.mlmodelc`, MIT, INT8/FP16 Neural Engine)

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
