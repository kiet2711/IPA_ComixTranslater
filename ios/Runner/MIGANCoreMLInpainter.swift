import CoreML
import Foundation
import UIKit

/// Runs on-device MI-GAN CoreML (`MIGAN.mlpackage` -> `MIGAN.mlmodelc`) for comic text/bubble inpainting.
/// Crops a local square region around each text box, builds a 512x512 4-channel tensor
/// ([mask_01 - 0.5, rgb_norm * mask_01]), runs Neural Engine / GPU / CPU inference,
/// and smoothly blends ONLY the erased region back into the full-resolution RGBA buffer.
final class MIGANCoreMLInpainter {

    static let shared = MIGANCoreMLInpainter()
    private init() {}

    private let modelSize = 512
    private var cachedModel: MLModel?
    private let modelLock = NSLock()

    var isAvailable: Bool {
        return loadModel() != nil
    }

    private func loadModel() -> MLModel? {
        modelLock.lock()
        defer { modelLock.unlock() }
        if let m = cachedModel { return m }

        guard let compiledUrl = Bundle.main.url(forResource: "MIGAN", withExtension: "mlmodelc") else {
            NSLog("MIGAN.mlmodelc not found in app bundle.")
            return nil
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all
        do {
            let model = try MLModel(contentsOf: compiledUrl, configuration: config)
            cachedModel = model
            return model
        } catch {
            NSLog("Failed to load MIGAN CoreML model: \(error.localizedDescription)")
            return nil
        }
    }

    /// Returns true if MI-GAN successfully inpainted the region into `buffer`.
    func inpaintRegion(
        buffer: inout [UInt8],
        imgW: Int,
        imgH: Int,
        box: CGRect,
        isUniformBubble: Bool,
        perimeterAvgLum: Int,
        perimeterSamples: [(r: Int, g: Int, b: Int)]
    ) -> Bool {
        guard let model = loadModel() else { return false }

        // 1. Determine square crop centered on `box` with rich surrounding context
        let pad = 6
        let holeMinX = max(2, Int(box.minX) - pad)
        let holeMaxX = min(imgW - 3, Int(box.maxX) + pad)
        let holeMinY = max(2, Int(box.minY) - pad)
        let holeMaxY = min(imgH - 3, Int(box.maxY) + pad)
        let holeW = holeMaxX - holeMinX + 1
        let holeH = holeMaxY - holeMinY + 1
        guard holeW > 4, holeH > 4 else { return false }

        let desiredSide = max(modelSize, Int(Double(max(holeW, holeH)) * 1.6))
        let side = min(desiredSide, max(imgW, imgH))
        let actualCropW = min(imgW, side)
        let actualCropH = min(imgH, side)

        let centerX = (holeMinX + holeMaxX) / 2
        let centerY = (holeMinY + holeMaxY) / 2
        var cropX = centerX - actualCropW / 2
        var cropY = centerY - actualCropH / 2
        cropX = max(0, min(imgW - actualCropW, cropX))
        cropY = max(0, min(imgH - actualCropH, cropY))

        // 2. Build full-crop binary erase mask (true = erase/inpaint, false = keep original)
        var eraseMaskCrop = [Bool](repeating: false, count: actualCropW * actualCropH)
        let localHoleMinX = holeMinX - cropX
        let localHoleMaxX = holeMaxX - cropX
        let localHoleMinY = holeMinY - cropY
        let localHoleMaxY = holeMaxY - cropY

        if isUniformBubble {
            // Inside a uniform speech bubble: erase the entire tight text rectangle (protecting black outer edges)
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
            // Over textured artwork/ocean waves: erase ONLY text strokes + 3px dilation
            var rawStrokeMask = [Bool](repeating: false, count: actualCropW * actualCropH)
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

            // Dilate 3px so text outlines and shadows are cleanly covered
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

        // Verify there is at least some pixel to erase
        if !eraseMaskCrop.contains(true) {
            return true
        }

        // 3. Resize crop & mask to 512x512 and populate MLMultiArray [1, 4, 512, 512]
        guard let inputArray = try? MLMultiArray(shape: [1, 4, NSNumber(value: modelSize), NSNumber(value: modelSize)], dataType: .float32) else {
            return false
        }

        let sC = inputArray.strides[1].intValue
        let sY = inputArray.strides[2].intValue
        let sX = inputArray.strides[3].intValue
        let inPtr = inputArray.dataPointer.assumingMemoryBound(to: Float32.self)

        let scaleX = Float(actualCropW) / Float(modelSize)
        let scaleY = Float(actualCropH) / Float(modelSize)

        for my in 0..<modelSize {
            let sy = min(actualCropH - 1, Int(Float(my) * scaleY))
            let gy = cropY + sy
            for mx in 0..<modelSize {
                let sx = min(actualCropW - 1, Int(Float(mx) * scaleX))
                let gx = cropX + sx

                let bIdx = (gy * imgW + gx) * 4
                let r = Float(buffer[bIdx])
                let g = Float(buffer[bIdx + 1])
                let b = Float(buffer[bIdx + 2])

                let isErased = eraseMaskCrop[sy * actualCropW + sx]
                let mask01: Float = isErased ? 0.0 : 1.0

                let baseOffset = my * sY + mx * sX
                inPtr[0 * sC + baseOffset] = mask01 - 0.5
                inPtr[1 * sC + baseOffset] = (r / 127.5 - 1.0) * mask01
                inPtr[2 * sC + baseOffset] = (g / 127.5 - 1.0) * mask01
                inPtr[3 * sC + baseOffset] = (b / 127.5 - 1.0) * mask01
            }
        }

        // 4. Execute CoreML MI-GAN prediction
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["input_4ch": MLFeatureValue(multiArray: inputArray)]),
              let outFeatures = try? model.prediction(from: provider),
              let outArray = outFeatures.featureValue(for: "output_rgb")?.multiArrayValue else {
            return false
        }

        let oC = outArray.strides[1].intValue
        let oY = outArray.strides[2].intValue
        let oX = outArray.strides[3].intValue

        // Create soft feathered alpha mask on the crop (0.0 = original, 1.0 = MI-GAN)
        var alpha = [Float](repeating: 0.0, count: actualCropW * actualCropH)
        for i in 0..<eraseMaskCrop.count {
            alpha[i] = eraseMaskCrop[i] ? 1.0 : 0.0
        }
        // Simple 2-pass 3x3 box feather on alpha around masked edge for seamless composite
        var tempAlpha = alpha
        for _ in 0..<2 {
            for ly in max(1, localHoleMinY - 2)...min(actualCropH - 2, localHoleMaxY + 2) {
                for lx in max(1, localHoleMinX - 2)...min(actualCropW - 2, localHoleMaxX + 2) {
                    if eraseMaskCrop[ly * actualCropW + lx] {
                        tempAlpha[ly * actualCropW + lx] = 1.0
                        continue
                    }
                    var sum: Float = 0
                    for dy in -1...1 {
                        for dx in -1...1 {
                            sum += alpha[(ly + dy) * actualCropW + (lx + dx)]
                        }
                    }
                    tempAlpha[ly * actualCropW + lx] = sum / 9.0
                }
            }
            alpha = tempAlpha
        }

        // 5. Bilinear sample MI-GAN 512x512 RGB output back onto crop & composite masked pixels
        let invScaleX = Float(modelSize - 1) / Float(max(1, actualCropW - 1))
        let invScaleY = Float(modelSize - 1) / Float(max(1, actualCropH - 1))

        func readOut(_ c: Int, _ my: Int, _ mx: Int) -> Float {
            let offset = c * oC + my * oY + mx * oX
            if outArray.dataType == .float16 {
                let ptr = outArray.dataPointer.assumingMemoryBound(to: Float16.self)
                return Float(ptr[offset])
            }
            let ptr = outArray.dataPointer.assumingMemoryBound(to: Float32.self)
            return ptr[offset]
        }

        let yStart = max(0, localHoleMinY - 2)
        let yEnd = min(actualCropH - 1, localHoleMaxY + 2)
        let xStart = max(0, localHoleMinX - 2)
        let xEnd = min(actualCropW - 1, localHoleMaxX + 2)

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

                func sampleBilinear(_ c: Int) -> Float {
                    let v00 = readOut(c, y0, x0)
                    let v01 = readOut(c, y0, x1)
                    let v10 = readOut(c, y1, x0)
                    let v11 = readOut(c, y1, x1)
                    let top = v00 + (v01 - v00) * wx
                    let bot = v10 + (v11 - v10) * wx
                    return top + (bot - top) * wy
                }

                let predR = sampleBilinear(0)
                let predG = sampleBilinear(1)
                let predB = sampleBilinear(2)

                let gx = cropX + lx
                let bIdx = (gy * imgW + gx) * 4
                let origR = Float(buffer[bIdx])
                let origG = Float(buffer[bIdx + 1])
                let origB = Float(buffer[bIdx + 2])

                let finalR = origR * (1.0 - a) + predR * a
                let finalG = origG * (1.0 - a) + predG * a
                let finalB = origB * (1.0 - a) + predB * a

                buffer[bIdx] = UInt8(max(0, min(255, Int(finalR.rounded()))))
                buffer[bIdx + 1] = UInt8(max(0, min(255, Int(finalG.rounded()))))
                buffer[bIdx + 2] = UInt8(max(0, min(255, Int(finalB.rounded()))))
                buffer[bIdx + 3] = 255
            }
        }

        return true
    }
}

