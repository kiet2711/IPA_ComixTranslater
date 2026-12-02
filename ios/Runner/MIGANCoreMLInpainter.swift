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

    var isAvailable: Bool {
        return CoreMLModelHub.isAvailable(resourceName: "MIGAN")
    }

    /// Returns true if MI-GAN successfully inpainted the region into `buffer`.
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
        guard let model = CoreMLModelHub.model(forResource: "MIGAN"),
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

                let isErased = ctx.eraseMaskCrop[sy * actualCropW + sx]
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
        let alpha = MangaMaskHelper.featherAlpha(context: ctx)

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

