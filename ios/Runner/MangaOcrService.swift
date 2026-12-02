import CoreML
import Foundation
import Observation
import UIKit

enum MangaOcrModelState: Equatable {
    case notDownloaded
    case ready(sizeMB: Double)
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

struct BundledAiModelInfo: Identifiable, Equatable {
    var id: String { resourceName }
    let resourceName: String
    let title: String
    let role: String
    let isReady: Bool
}

/// Manages status and cleanup for bundled CoreML ANE models (`Manga-OCR` KV-cache,
/// `RT-DETR`, `PP-OCRv5`, `BrainOCR`, `ComicTextSeg`, `AOTInpainter`, `MI-GAN`).
/// All models ship inside the app bundle — zero runtime download required.
@MainActor
@Observable
final class MangaOcrModelManager {

    static let shared = MangaOcrModelManager()

    var state: MangaOcrModelState = .notDownloaded
    var bundledModels: [BundledAiModelInfo] = []

    private init() {
        Self.cleanupLegacyOnnxDownloadIfNeeded()
        refreshStatus()
    }

    nonisolated static let requiredMangaOcrResources: [(name: String, ext: String)] = [
        ("MangaOcrEncoder", "mlmodelc"),
        ("MangaOcrCrossKV", "mlmodelc"),
        ("MangaOcrDecoder", "mlmodelc"),
        ("manga_ocr_vocab", "txt"),
    ]

    nonisolated static let catalog: [(name: String, title: String, role: String)] = [
        ("MangaOcrEncoder", "Manga-OCR ViT Encoder (INT8 ANE)", "Nhận diện chữ dọc Nhật & furigana"),
        ("MangaOcrCrossKV", "Manga-OCR Cross-Attention K/V", "Tính K/V 1 lần cho decoder"),
        ("MangaOcrDecoder", "Manga-OCR KV-Cache Decoder (128 slot)", "Sinh chuỗi O(1)/token trên ANE"),
        ("RTDETRBubbleDetector", "RT-DETR Bubble Detector (INT8 ANE)", "Tách khung bóng thoại & chữ tự do"),
        ("PPOCRDet", "PP-OCRv5 DBNet Detector (FP16)", "Bắt từng dòng chữ nhỏ mọi kích thước"),
        ("PPOCRRec", "PP-OCRv5 Multilingual Rec (FP16)", "Đọc chữ Trung / Anh / Nhật ngang"),
        ("BrainOCR", "BrainOCR TPS-VGG-BiLSTM (FP16)", "Đọc chữ Hàn (Manhwa / Webtoon)"),
        ("ComicTextSeg", "ComicTextSeg Mask (1024px INT8)", "Tách mask từng nét chữ chuẩn xác"),
        ("AOTInpainter", "AOT Inpainter (512px INT8)", "Xóa chữ trên nền tranh phức tạp"),
        ("MIGAN", "MI-GAN CoreML Inpainter (512px FP16)", "Xóa chữ nét đậm & khung nền màu"),
    ]

    nonisolated static var areAllFilesPresent: Bool {
        requiredMangaOcrResources.allSatisfy { res in
            Bundle.main.url(forResource: res.name, withExtension: res.ext) != nil
        }
    }

    nonisolated static var bundledApproxSizeMB: Double {
        let fm = FileManager.default
        var bytes: Int64 = 0
        for (name, title, _) in catalog {
            _ = title
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                bytes += Self.directorySize(at: url, fm: fm)
            }
        }
        return Double(bytes) / (1024.0 * 1024.0)
    }

    nonisolated private static func directorySize(at url: URL, fm: FileManager) -> Int64 {
        guard let enumFiles = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var sum: Int64 = 0
        for case let fileUrl as URL in enumFiles {
            if let vals = try? fileUrl.resourceValues(forKeys: [.fileSizeKey]),
               let sz = vals.fileSize {
                sum += Int64(sz)
            }
        }
        return sum
    }

    /// Removes any legacy 117 MB on-demand ONNX download folder left from previous versions.
    nonisolated static func cleanupLegacyOnnxDownloadIfNeeded() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let legacyDir = appSupport.appendingPathComponent("MangaOcrModel", isDirectory: true)
        if fm.fileExists(atPath: legacyDir.path) {
            try? fm.removeItem(at: legacyDir)
        }
    }

    func refreshStatus() {
        bundledModels = Self.catalog.map { item in
            let ok = Bundle.main.url(forResource: item.name, withExtension: "mlmodelc") != nil
            return BundledAiModelInfo(resourceName: item.name, title: item.title, role: item.role, isReady: ok)
        }
        if Self.areAllFilesPresent {
            state = .ready(sizeMB: Self.bundledApproxSizeMB)
        } else {
            state = .failed("Thiếu model CoreML Manga-OCR trong gói ứng dụng.")
        }
    }
}

// MARK: - 3-Model CoreML ANE Manga-OCR Engine (Static KV-Cache)

/// Runs bundled Apache-2.0 `kha-white/manga-ocr-base` converted to 3 iOS 18 CoreML ANE models:
/// 1. `MangaOcrEncoder` (`[1, 3, 224, 224]` grayscale-RGB -> `[1, 197, 768]`)
/// 2. `MangaOcrCrossKV` (`[1, 197, 768]` -> `cross_k/cross_v [2, 12, 197, 64]`, once per crop)
/// 3. `MangaOcrDecoder` (1-token step with static 128-slot Float16 self-attention KV-cache)
final class MangaOcrService {

    static let shared = MangaOcrService()
    private init() {}

    private let inferLock = NSLock()
    private var cachedVocab: [String]?

    private let imageSize = 224
    private let maxCacheLen = 128
    private let maxDecodeTokens = 112
    private let clsTokenId: Int32 = 2
    private let sepTokenId: Int32 = 3
    private let padTokenId: Int32 = 0

    var isModelReady: Bool {
        MangaOcrModelManager.areAllFilesPresent
    }

    func invalidateVocabCache() {
        inferLock.lock()
        cachedVocab = nil
        inferLock.unlock()
    }

    private func loadVocab() -> [String]? {
        if let v = cachedVocab { return v }
        guard let url = Bundle.main.url(forResource: "manga_ocr_vocab", withExtension: "txt"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        let lines = raw.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        cachedVocab = lines
        return lines
    }

    /// Recognizes vertical or horizontal Japanese text from a cropped speech bubble / free-text image.
    /// Retries once with extra white padding if the initial tight crop yields empty or single-symbol noise.
    func recognize(cropCgImage: CGImage) -> String? {
        guard isModelReady else { return nil }

        inferLock.lock()
        defer { inferLock.unlock() }

        guard let encoder = CoreMLModelHub.model(forResource: "MangaOcrEncoder"),
              let crossKV = CoreMLModelHub.model(forResource: "MangaOcrCrossKV"),
              let decoder = CoreMLModelHub.model(forResource: "MangaOcrDecoder"),
              let vocab = loadVocab() else {
            return nil
        }

        let first = runCoreMLInference(
            cropCgImage: cropCgImage,
            paddingFraction: 0.06,
            encoder: encoder,
            crossKV: crossKV,
            decoder: decoder,
            vocab: vocab
        )
        if let text = first, !Self.shouldRetryWithMorePadding(text, crop: cropCgImage) {
            return text
        }

        // Retry with more white margin (especially helps very tall narrow strips or edge-touching glyphs).
        if let second = runCoreMLInference(
            cropCgImage: cropCgImage,
            paddingFraction: 0.16,
            encoder: encoder,
            crossKV: crossKV,
            decoder: decoder,
            vocab: vocab
        ), !second.isEmpty {
            if let f = first, f.count > second.count {
                return f
            }
            return second
        }
        return first
    }

    private static func shouldRetryWithMorePadding(_ text: String, crop: CGImage) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return min(crop.width, crop.height) >= 18
        }
        if trimmed.count == 1 && min(crop.width, crop.height) >= 30 {
            let purePunct = trimmed.unicodeScalars.allSatisfy {
                CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
            }
            return purePunct
        }
        return false
    }

    private func runCoreMLInference(
        cropCgImage: CGImage,
        paddingFraction: CGFloat,
        encoder: MLModel,
        crossKV: MLModel,
        decoder: MLModel,
        vocab: [String]
    ) -> String? {
        guard let pixelValues = buildPixelValues(from: cropCgImage, paddingFraction: paddingFraction) else {
            return nil
        }

        guard let encIn = try? MLDictionaryFeatureProvider(dictionary: [
            "pixel_values": MLFeatureValue(multiArray: pixelValues)
        ]),
        let encOut = try? encoder.prediction(from: encIn),
        let encoderHidden = encOut.featureValue(for: "encoder_hidden_states") else {
            return nil
        }

        guard let ckvIn = try? MLDictionaryFeatureProvider(dictionary: [
            "encoder_hidden_states": encoderHidden
        ]),
        let ckvOut = try? crossKV.prediction(from: ckvIn),
        let crossK = ckvOut.featureValue(for: "cross_k"),
        let crossV = ckvOut.featureValue(for: "cross_v") else {
            return nil
        }

        // Static Float16 KV-cache [1, 12, 128, 64] initialized to IEEE-754 +0.0 (zero bytes).
        guard var k0 = makeZeroFloat16Cache(),
              var v0 = makeZeroFloat16Cache(),
              var k1 = makeZeroFloat16Cache(),
              var v1 = makeZeroFloat16Cache(),
              let tokenIdArr = try? MLMultiArray(shape: [1, 1], dataType: .int32),
              let posArr = try? MLMultiArray(shape: [1], dataType: .int32) else {
            return nil
        }

        var currentToken = clsTokenId
        var generated: [Int32] = []
        var lastTok: Int32 = -1
        var consecutiveRepeat = 0

        for pos in 0..<maxDecodeTokens {
            tokenIdArr.dataPointer.assumingMemoryBound(to: Int32.self)[0] = currentToken
            posArr.dataPointer.assumingMemoryBound(to: Int32.self)[0] = Int32(pos)

            guard let decIn = try? MLDictionaryFeatureProvider(dictionary: [
                "token_id": MLFeatureValue(multiArray: tokenIdArr),
                "position": MLFeatureValue(multiArray: posArr),
                "cross_k": crossK,
                "cross_v": crossV,
                "k_cache_0_in": MLFeatureValue(multiArray: k0),
                "v_cache_0_in": MLFeatureValue(multiArray: v0),
                "k_cache_1_in": MLFeatureValue(multiArray: k1),
                "v_cache_1_in": MLFeatureValue(multiArray: v1),
            ]),
            let decOut = try? decoder.prediction(from: decIn),
            let nextTokArr = decOut.featureValue(for: "next_token")?.multiArrayValue,
            let nk0 = decOut.featureValue(for: "k_cache_0_out")?.multiArrayValue,
            let nv0 = decOut.featureValue(for: "v_cache_0_out")?.multiArrayValue,
            let nk1 = decOut.featureValue(for: "k_cache_1_out")?.multiArrayValue,
            let nv1 = decOut.featureValue(for: "v_cache_1_out")?.multiArrayValue else {
                break
            }

            let nextTok = Int32(nextTokArr[0].intValue)
            if nextTok == sepTokenId || nextTok == padTokenId {
                break
            }
            if nextTok == lastTok {
                consecutiveRepeat += 1
                if consecutiveRepeat >= 6 {
                    break
                }
            } else {
                lastTok = nextTok
                consecutiveRepeat = 0
            }

            generated.append(nextTok)
            currentToken = nextTok
            k0 = nk0
            v0 = nv0
            k1 = nk1
            v1 = nv1
        }

        return decodeWordPieceIds(generated, vocab: vocab)
    }

    private func makeZeroFloat16Cache() -> MLMultiArray? {
        guard let arr = try? MLMultiArray(
            shape: [1, 12, NSNumber(value: maxCacheLen), 64],
            dataType: .float16
        ) else {
            return nil
        }
        let totalElems = max(arr.count, arr.strides[0].intValue * arr.shape[0].intValue)
        memset(arr.dataPointer, 0, totalElems * 2)
        return arr
    }

    private func buildPixelValues(from cropCgImage: CGImage, paddingFraction: CGFloat) -> MLMultiArray? {
        let srcW = max(1, cropCgImage.width)
        let srcH = max(1, cropCgImage.height)
        let minSide = CGFloat(min(srcW, srcH))
        let pad = max(3.0, (minSide * paddingFraction).rounded())

        // Mildly widen extreme tall single-column Japanese strips so Kanji don't distort to 5x width.
        var paddedW = CGFloat(srcW) + pad * 2.0
        let paddedH = CGFloat(srcH) + pad * 2.0
        if paddedH > paddedW * 2.8 {
            paddedW = max(paddedW, paddedH * 0.42)
        }

        let targetW = imageSize
        let targetH = imageSize
        let bytesPerRow = targetW * 4
        var rgba = [UInt8](repeating: 255, count: targetH * bytesPerRow)

        let scaleX = CGFloat(targetW) / paddedW
        let scaleY = CGFloat(targetH) / paddedH
        let drawW = CGFloat(srcW) * scaleX
        let drawH = CGFloat(srcH) * scaleY
        let drawX = (CGFloat(targetW) - drawW) * 0.5
        let drawY = (CGFloat(targetH) - drawH) * 0.5

        let drawn: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: basePtr,
                      width: targetW,
                      height: targetH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else {
                return false
            }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            ctx.interpolationQuality = .high
            ctx.draw(cropCgImage, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
            return true
        }
        guard drawn else { return nil }

        guard let array = try? MLMultiArray(
            shape: [1, 3, NSNumber(value: targetH), NSNumber(value: targetW)],
            dataType: .float32
        ) else {
            return nil
        }

        let sC = array.strides[1].intValue
        let sY = array.strides[2].intValue
        let sX = array.strides[3].intValue
        let ptr = array.dataPointer.assumingMemoryBound(to: Float32.self)

        // Exact ViTFeatureExtractor grayscale-RGB normalization: (gray / 127.5) - 1.0
        for y in 0..<targetH {
            let srcRow = y * bytesPerRow
            let dstRow = y * sY
            for x in 0..<targetW {
                let bIdx = srcRow + x * 4
                let gray = 0.299 * Float(rgba[bIdx]) + 0.587 * Float(rgba[bIdx + 1]) + 0.114 * Float(rgba[bIdx + 2])
                let norm = gray / 127.5 - 1.0
                let dst = dstRow + x * sX
                ptr[0 * sC + dst] = norm
                ptr[1 * sC + dst] = norm
                ptr[2 * sC + dst] = norm
            }
        }

        return array
    }

    private func decodeWordPieceIds(_ ids: [Int32], vocab: [String]) -> String {
        var rawPieces: [String] = []
        rawPieces.reserveCapacity(ids.count)
        for tid in ids {
            let idx = Int(tid)
            if idx == Int(padTokenId) || idx == Int(clsTokenId) || idx == Int(sepTokenId) {
                continue
            }
            if idx >= 0 && idx < vocab.count {
                let piece = vocab[idx]
                if piece == "[PAD]" || piece == "[CLS]" || piece == "[SEP]" || piece == "[UNK]" || piece == "[MASK]" {
                    continue
                }
                rawPieces.append(piece)
            }
        }
        let joined = rawPieces.joined()
        var outBuf = [CChar](repeating: 0, count: 4096)
        let written = joined.withCString { srcPtr in
            outBuf.withUnsafeMutableBufferPointer { dstPtr in
                manga_ocr_postprocess(srcPtr, dstPtr.baseAddress, Int32(dstPtr.count))
            }
        }
        guard written > 0 else {
            return joined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(cString: outBuf).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
