import Network
import SwiftUI
import UIKit
import Vision
import WebKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {

    private func makePortraitComicSnapshot() -> UIImage {
        let size = CGSize(width: 780, height: 1350)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            // Ocean-blue gradient artwork background with waves
            UIColor(red: 0.08, green: 0.45, blue: 0.82, alpha: 1.0).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.28, green: 0.68, blue: 0.92, alpha: 0.45).setFill()
            for y in stride(from: 650, to: 1300, by: 48) {
                ctx.fill(CGRect(x: 0, y: y, width: 780, height: 14))
            }

            // Top-right white speech bubble with 2-line English dialogue
            let bubbleRect = CGRect(x: 410, y: 120, width: 310, height: 190)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: bubbleRect).fill()
            UIColor.black.setStroke()
            let stroke = UIBezierPath(ovalIn: bubbleRect)
            stroke.lineWidth = 4
            stroke.stroke()

            let bubbleStyle = NSMutableParagraphStyle()
            bubbleStyle.alignment = .center
            NSAttributedString(
                string: "PLEASE\nDON'T GO",
                attributes: [
                    .font: UIFont.boldSystemFont(ofSize: 28),
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: bubbleStyle,
                ]
            ).draw(in: CGRect(x: 445, y: 175, width: 240, height: 90))

            // Bottom-left white SFX / caption text directly over textured blue ocean
            NSAttributedString(
                string: "CRASH",
                attributes: [
                    .font: UIFont.boldSystemFont(ofSize: 42),
                    .foregroundColor: UIColor.white,
                ]
            ).draw(in: CGRect(x: 80, y: 960, width: 240, height: 65))

            // Bottom-right small whisper speech bubble
            let smallBubbleRect = CGRect(x: 430, y: 940, width: 210, height: 100)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: smallBubbleRect).fill()
            UIColor.black.setStroke()
            let smallStroke = UIBezierPath(ovalIn: smallBubbleRect)
            smallStroke.lineWidth = 3
            smallStroke.stroke()

            NSAttributedString(
                string: "quiet...",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 14, weight: .semibold),
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: bubbleStyle,
                ]
            ).draw(in: CGRect(x: 465, y: 976, width: 140, height: 30))
        }
    }

    private final class TestWebNavDelegate: NSObject, WKNavigationDelegate {
        var onFinish: (() -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFinish?()
        }
    }

    func testEasyListActuallyBlocksAdsInWKWebView() {
        let store = WKContentRuleListStore.default()!

        let networkJson = AdBlockRules.loadEasyListNetworkJson()
        XCTAssertGreaterThan(networkJson.utf8.count, 500_000)

        let cosmeticJson = AdBlockRules.loadEasyListCosmeticJson()
        XCTAssertNotNil(cosmeticJson)

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        let cosmeticScript = AdBlockRules.buildCosmeticScript(blockPopups: true, hideEmptyAdBoxes: true)
        ucc.addUserScript(WKUserScript(source: cosmeticScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        let compileExp = expectation(description: "Compile both EasyList rule lists")
        compileExp.expectedFulfillmentCount = 2

        store.compileContentRuleList(
            forIdentifier: "E2ETestEasyListNetV3",
            encodedContentRuleList: networkJson
        ) { list, err in
            XCTAssertNil(err)
            if let list = list { ucc.add(list) }
            compileExp.fulfill()
        }
        store.compileContentRuleList(
            forIdentifier: "E2ETestEasyListCosmetic",
            encodedContentRuleList: cosmeticJson ?? "[]"
        ) { list, err in
            XCTAssertNil(err)
            if let list = list { ucc.add(list) }
            compileExp.fulfill()
        }
        wait(for: [compileExp], timeout: 30.0)

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let navDelegate = TestWebNavDelegate()
        webView.navigationDelegate = navDelegate

        let loadExp = expectation(description: "Wait for test HTML load & JS evaluation")
        navDelegate.onFinish = {
            let checkJs = """
            const adBanner = document.getElementById('BannerAd');
            const adsDesktop = document.querySelector('.ads--desktop');
            const adContainer = document.querySelector('.ads-container');
            const mangaEl = document.getElementById('MangaPanel');
            let blockedFetch = false;
            try {
              await fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js');
            } catch (_) {
              blockedFetch = true;
            }
            return {
              adDisplay: getComputedStyle(adBanner).display,
              adsDesktopDisplay: getComputedStyle(adsDesktop).display,
              adContainerDisplay: getComputedStyle(adContainer).display,
              mangaDisplay: getComputedStyle(mangaEl).display,
              blockedFetch: blockedFetch
            };
            """
            webView.callAsyncJavaScript(checkJs, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .failure(let err):
                    XCTFail("JS check failed: \(err.localizedDescription)")
                case .success(let val):
                    let dict = val as? [String: Any]
                    XCTAssertEqual(dict?["adDisplay"] as? String, "none", "EasyList cosmetic rule should hide #BannerAd")
                    XCTAssertEqual(dict?["adsDesktopDisplay"] as? String, "none", "EasyList cosmetic rule should hide .ads--desktop")
                    XCTAssertEqual(dict?["adContainerDisplay"] as? String, "none", "Custom cosmetic shield should hide .ads-container")
                    XCTAssertEqual(dict?["mangaDisplay"] as? String, "block", "EasyList must NOT hide comic panel")
                    XCTAssertEqual(dict?["blockedFetch"] as? Bool, true, "EasyList network rule should block googlesyndication request")
                }
                loadExp.fulfill()
            }
        }

        let html = """
        <!doctype html>
        <html>
          <head><title>AdTest</title></head>
          <body>
            <div id="BannerAd" style="width:300px;height:120px;background:red;">AD</div>
            <div class="ads--desktop" style="width:300px;height:80px;">AD_DESKTOP</div>
            <div class="ads-container" style="width:300px;height:80px;">AD2</div>
            <div id="MangaPanel" style="width:300px;height:400px;">COMIC</div>
          </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/")!)
        wait(for: [loadExp], timeout: 15.0)
        withExtendedLifetime((webView, navDelegate)) {}
    }

    func testEndToEndDetectorAndInpainterPipelinesOnPortraitManga() throws {
        let image = makePortraitComicSnapshot()
        let cgImage = try XCTUnwrap(image.cgImage)
        let inpainter = MangaVisionInpainter.shared

        // 0. Vision-only detector + CoreGraphics smart fill
        let tVisionStart = CFAbsoluteTimeGetCurrent()
        let visionPipe = try inpainter.detectTextClusters(
            cgImage: cgImage,
            detectorModelId: "vision-only",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let tVisionDetect = CFAbsoluteTimeGetCurrent() - tVisionStart
        XCTAssertGreaterThanOrEqual(visionPipe.clusters.count, 3, "Vision-only should detect large SFX, normal bubble, and whisper bubble")
        let visionTranslations = Dictionary(uniqueKeysWithValues: visionPipe.clusters.map { c -> (Int, String) in
            let up = c.text.uppercased()
            if up.contains("CRASH") { return (c.id, "rầm") }
            if up.contains("QUIET") { return (c.id, "suỵt...") }
            return (c.id, "Không thể nào đâu được nhỉ")
        })
        let tVisionInpaintStart = CFAbsoluteTimeGetCurrent()
        let visionRendered = try XCTUnwrap(inpainter.eraseAndOverlayText(
            cgImage: cgImage,
            clusters: visionPipe.clusters,
            translations: visionTranslations,
            inpaintModelId: "coregraphics-smart",
            strokeMask: nil,
            preferredPtSize: 14,
            fontName: "system",
            autoFontSizeBySource: true,
            comicUppercaseDialogue: true
        ))
        let tVisionInpaint = CFAbsoluteTimeGetCurrent() - tVisionInpaintStart
        print(String(format: "PERF[vision-only + cg] detect=%.3fs render=%.3fs", tVisionDetect, tVisionInpaint))
        let bubbleArea = CGRect(x: 410, y: 120, width: 310, height: 190)
        let smallBubbleArea = CGRect(x: 430, y: 940, width: 210, height: 100)
        if let vCg = visionRendered.cgImage {
            let vReadback = try inpainter.detectTextClusters(
                cgImage: vCg,
                detectorModelId: "vision-only",
                verticalMangaText: true,
                groupSpeechBubbles: true
            )
            let vBubble = vReadback.clusters.first {
                $0.text.uppercased().contains("KHÔNG") || $0.text.uppercased().contains("KHONG")
            }
            XCTAssertNotNil(vBubble, "Vision-only Vietnamese text should render legibly; got: \(vReadback.clusters.map(\.text))")
            if let vb = vBubble {
                XCTAssertTrue(bubbleArea.contains(vb.box), "Vision-only box \(vb.box) must stay inside speech bubble \(bubbleArea)")
            }
            let sfxRead = vReadback.clusters.first { $0.text.uppercased().contains("RẦM") || $0.text.uppercased().contains("RAM") }
            let quietRead = vReadback.clusters.first { $0.text.uppercased().contains("SUỴT") || $0.text.uppercased().contains("SUYT") }
            XCTAssertNotNil(sfxRead, "Lowercase input should render uppercase SFX RẦM; got: \(vReadback.clusters.map(\.text))")
            XCTAssertNotNil(quietRead, "Small whisper bubble should stay legible; got: \(vReadback.clusters.map(\.text))")
            if let qr = quietRead {
                XCTAssertTrue(smallBubbleArea.contains(qr.box), "Small whisper box \(qr.box) must stay inside \(smallBubbleArea)")
            }
            if let sr = sfxRead, let qr = quietRead {
                XCTAssertGreaterThan(sr.box.height, qr.box.height * 1.4, "Source-matched font sizing should render SFX (\(sr.box.height)) much larger than whisper (\(qr.box.height))")
            }
        }

        // Verify offline Apple Translation language detection keeps Japanese Kanji aligned & splits English SFX
        let detectedOfflineLangs = AppleTranslationService.shared.detectSourceLanguages(
            for: [
                OcrClusterInput(id: 0, text: "待て！"),
                OcrClusterInput(id: 1, text: "大丈夫"),
                OcrClusterInput(id: 2, text: "CRASH"),
                OcrClusterInput(id: 3, text: "잠깐만"),
            ],
            preferredSourceCode: "auto"
        )
        XCTAssertEqual(detectedOfflineLangs[0], "ja")
        XCTAssertEqual(detectedOfflineLangs[1], "ja", "Kanji-only cluster on a Kana page should stay ja")
        XCTAssertEqual(detectedOfflineLangs[2], "en", "ASCII SFX should route to English")
        XCTAssertEqual(detectedOfflineLangs[3], "ko")

        let availExp = expectation(description: "Check Apple Translation LanguageAvailability cleanly")
        AppleTranslationService.shared.checkLanguageStatus(sourceCode: "ja") { status, message in
            XCTAssertTrue(["installed", "supported", "unsupported"].contains(status))
            XCTAssertFalse(message.isEmpty)
            availExp.fulfill()
        }
        wait(for: [availExp], timeout: 10.0)

        // 1. Bubble Detector + AOT Inpainting
        let tBubbleStart = CFAbsoluteTimeGetCurrent()
        let bubblePipe = try inpainter.detectTextClusters(
            cgImage: cgImage,
            detectorModelId: "bubble-detector",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let tBubbleDetect = CFAbsoluteTimeGetCurrent() - tBubbleStart
        XCTAssertGreaterThanOrEqual(bubblePipe.clusters.count, 2, "Should detect both bubble text and ocean text")
        XCTAssertTrue(
            bubblePipe.clusters.contains(where: { $0.bubbleBox != nil && $0.text.uppercased().contains("PLEASE") }),
            "Bubble detector should group speech bubble text with bubbleBox attached"
        )
        var mockViMap: [Int: String] = [:]
        for c in bubblePipe.clusters {
            let up = c.text.uppercased()
            if up.contains("CRASH") {
                mockViMap[c.id] = "rầm"
            } else if up.contains("QUIET") {
                mockViMap[c.id] = "suỵt..."
            } else {
                mockViMap[c.id] = "đừng đi mà"
            }
        }
        let tAotStart = CFAbsoluteTimeGetCurrent()
        let aotRendered = inpainter.eraseAndOverlayText(
            cgImage: cgImage,
            clusters: bubblePipe.clusters,
            translations: mockViMap,
            inpaintModelId: "aot-onnx",
            strokeMask: bubblePipe.strokeMask,
            preferredPtSize: 15,
            fontName: "system"
        )
        let tAotRender = CFAbsoluteTimeGetCurrent() - tAotStart
        print(String(format: "PERF[bubble-detector + aot-coreml] detect=%.3fs render=%.3fs", tBubbleDetect, tAotRender))
        XCTAssertNotNil(aotRendered)

        // Verify Vision OCR reads back Vietnamese text inside the speech bubble frame without overflowing outside
        let aotCg = try XCTUnwrap(aotRendered?.cgImage)
        let aotReadback = try inpainter.detectTextClusters(
            cgImage: aotCg,
            detectorModelId: "vision-only",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let bubbleCluster = aotReadback.clusters.first {
            $0.text.uppercased().contains("ĐỪNG") || $0.text.uppercased().contains("DUNG") || $0.text.uppercased().contains("MÀ")
        }
        XCTAssertNotNil(bubbleCluster, "Vietnamese text should be legible after AOT inpaint + overlay; got: \(aotReadback.clusters.map(\.text))")
        if let bc = bubbleCluster {
            XCTAssertTrue(bubbleArea.contains(bc.box), "Rendered Vietnamese box \(bc.box) must stay inside speech bubble \(bubbleArea)")
        }

        // 2. Comic Text Detector (CoreML seg) + MI-GAN CoreML & AOT CoreML
        let tCtdStart = CFAbsoluteTimeGetCurrent()
        let ctdPipe = try inpainter.detectTextClusters(
            cgImage: cgImage,
            detectorModelId: "comic-text-detector",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let tCtdDetect = CFAbsoluteTimeGetCurrent() - tCtdStart
        print(String(format: "PERF[comic-text-detector] detect=%.3fs", tCtdDetect))
        let strokeMask = try XCTUnwrap(ctdPipe.strokeMask)
        XCTAssertEqual(strokeMask.count, cgImage.width * cgImage.height)
        XCTAssertGreaterThan(strokeMask.filter { $0 > 0 }.count, 100, "CTD CoreML should output active stroke mask pixels")

        let ctdTranslations = Dictionary(uniqueKeysWithValues: ctdPipe.clusters.map { c -> (Int, String) in
            let up = c.text.uppercased()
            if up.contains("CRASH") { return (c.id, "RẦM") }
            if up.contains("QUIET") { return (c.id, "suỵt...") }
            return (c.id, "Không thể nào đâu được nhỉ")
        })
        for inpId in ["migan-coreml", "aot-onnx", "coregraphics-smart"] {
            let tInpStart = CFAbsoluteTimeGetCurrent()
            let rendered = try XCTUnwrap(inpainter.eraseAndOverlayText(
                cgImage: cgImage,
                clusters: ctdPipe.clusters,
                translations: ctdTranslations,
                inpaintModelId: inpId,
                strokeMask: strokeMask,
                preferredPtSize: 14,
                fontName: "AvenirNextCondensed-DemiBold",
                autoFontSizeBySource: true,
                comicUppercaseDialogue: true
            ))
            let tInp = CFAbsoluteTimeGetCurrent() - tInpStart
            print(String(format: "PERF[ctd + %@] render=%.3fs", inpId, tInp))
            let rCg = try XCTUnwrap(rendered.cgImage)
            let readback = try inpainter.detectTextClusters(
                cgImage: rCg,
                detectorModelId: "vision-only",
                verticalMangaText: true,
                groupSpeechBubbles: true
            )
            let renderedBubble = readback.clusters.first {
                $0.text.uppercased().contains("KHÔNG") || $0.text.uppercased().contains("KHONG")
            }
            XCTAssertNotNil(renderedBubble, "Long Vietnamese sentence should render legibly for \(inpId)")
            if let rb = renderedBubble {
                XCTAssertTrue(bubbleArea.contains(rb.box), "Rendered box \(rb.box) for \(inpId) must fit cleanly inside bubble \(bubbleArea)")
            }
        }
    }

    func testFreeTextWithoutBubbleAndFullHeightSnapshotScript() throws {
        // 1. Verify free-text without speech bubbles (maroon/black stylized webtoon narration)
        let size = CGSize(width: 780, height: 1100)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let freeTextImage = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.25, green: 0.04, blue: 0.14, alpha: 1.0).setFill()
            ctx.fill(CGRect(x: 0, y: 740, width: 780, height: 360))

            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            NSAttributedString(
                string: "STILL...",
                attributes: [
                    .font: UIFont(name: "MarkerFelt-Wide", size: 32) ?? UIFont.boldSystemFont(ofSize: 32),
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: pStyle,
                ]
            ).draw(in: CGRect(x: 420, y: 90, width: 240, height: 55))

            NSAttributedString(
                string: "SOMETHING\nABOUT THIS TIME FEELS\nESPECIALLY OMINOUS.",
                attributes: [
                    .font: UIFont(name: "ChalkboardSE-Bold", size: 30) ?? UIFont.boldSystemFont(ofSize: 30),
                    .foregroundColor: UIColor(red: 0.45, green: 0.02, blue: 0.08, alpha: 1.0),
                    .paragraphStyle: pStyle,
                ]
            ).draw(in: CGRect(x: 110, y: 450, width: 560, height: 150))
        }

        let cg = try XCTUnwrap(freeTextImage.cgImage)
        let inpainter = MangaVisionInpainter.shared
        for detId in ["hybrid-ai", "vision-only", "bubble-detector", "comic-text-detector"] {
            let res = try inpainter.detectTextClusters(
                cgImage: cg,
                detectorModelId: detId,
                verticalMangaText: true,
                groupSpeechBubbles: true
            )
            let joinedAll = res.clusters.map(\.text).joined(separator: " ").uppercased()
            XCTAssertTrue(joinedAll.contains("STILL"), "Detector \(detId) must detect free-text STILL; got: \(res.clusters.map(\.text))")
            XCTAssertTrue(joinedAll.contains("OMINOUS"), "Detector \(detId) must detect free-text OMINOUS; got: \(res.clusters.map(\.text))")

            let translations = Dictionary(uniqueKeysWithValues: res.clusters.map {
                ($0.id, $0.text.uppercased().contains("STILL") ? "VẪN..." : "Có điều gì đó lần này cảm thấy bất an lạ thường.")
            })
            let rendered = try XCTUnwrap(inpainter.eraseAndOverlayText(
                cgImage: cg,
                clusters: res.clusters,
                translations: translations,
                inpaintModelId: "coregraphics-smart",
                strokeMask: res.strokeMask,
                preferredPtSize: 14,
                fontName: "system",
                autoFontSizeBySource: true,
                comicUppercaseDialogue: true
            ))
            let rCg = try XCTUnwrap(rendered.cgImage)
            let readback = try inpainter.detectTextClusters(
                cgImage: rCg,
                detectorModelId: "vision-only",
                verticalMangaText: true,
                groupSpeechBubbles: true
            )
            let readText = readback.clusters.map(\.text).joined(separator: " ").uppercased()
            XCTAssertTrue(readText.contains("BẤT AN") || readText.contains("BAT AN"), "Rendered free-text pill should be legible for \(detId); got: \(readback.clusters.map(\.text))")
        }

        // 2. Verify prepareCleanSnapshot preserves FULL viewport height across multi-tile webtoon images
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: MangaPageScript.script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let navDelegate = TestWebNavDelegate()
        webView.navigationDelegate = navDelegate
        let snapExp = expectation(description: "Verify prepareCleanSnapshot keeps full height across stacked tiles")
        navDelegate.onFinish = {
            webView.evaluateJavaScript("window.__ttApi && window.__ttApi.prepareCleanSnapshot()") { val, err in
                XCTAssertNil(err)
                let dict = val as? [String: Any]
                XCTAssertEqual(dict?["y"] as? Double, 0.0, "Should never crop vertically inside viewport")
                XCTAssertEqual(dict?["height"] as? Double, 844.0, "Should preserve full viewport height so top/bottom tiles never slice")
                webView.evaluateJavaScript("Boolean(window.__ttApi && window.__ttApi.getScrollMetrics && window.__ttApi.scrollToY)") { apiOk, apiErr in
                    XCTAssertNil(apiErr)
                    XCTAssertEqual(apiOk as? Bool, true)
                    snapExp.fulfill()
                }
            }
        }
        let html = """
        <!doctype html>
        <html>
          <head><meta name="viewport" content="width=device-width, initial-scale=1.0" /></head>
          <body style="margin:0;background:#fff;">
            <img src="blob:https://comix.to/tile1" style="display:block;width:390px;height:420px;background:#fff;" />
            <img src="https://cdn.example.com/tile2.jpg" style="display:block;width:390px;height:424px;background:#312;" />
          </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://comix.to/")!)
        wait(for: [snapExp], timeout: 10.0)
        withExtendedLifetime((webView, navDelegate)) {}

        let bundle = Bundle.main
        for name in [
            "MangaOcrEncoder", "MangaOcrCrossKV", "MangaOcrDecoder",
            "RTDETRBubbleDetector", "PPOCRDet", "PPOCRRec", "BrainOCR",
            "ComicTextSeg", "AOTInpainter", "MIGAN",
        ] {
            XCTAssertNotNil(bundle.url(forResource: name, withExtension: "mlmodelc"), "Missing bundled CoreML model \(name).mlmodelc")
        }
        for vocabName in ["manga_ocr_vocab", "ppocrv5_vocab", "brainocr_vocab"] {
            XCTAssertNotNil(bundle.url(forResource: vocabName, withExtension: "txt"), "Missing vocab \(vocabName).txt")
        }
        XCTAssertTrue(MangaOcrModelManager.areAllFilesPresent)
    }

    func testMultilingualCoreMLPipelinesEndToEnd() throws {
        let inpainter = MangaVisionInpainter.shared
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true

        // 1. Japanese vertical manga speech bubbles -> Hybrid AI + MangaOcr KV-Cache
        let jpSize = CGSize(width: 780, height: 1000)
        let jpImg = UIGraphicsImageRenderer(size: jpSize, format: fmt).image { _ in
            UIColor(white: 0.92, alpha: 1.0).setFill()
            UIRectFill(CGRect(origin: .zero, size: jpSize))

            func drawBubble(_ rect: CGRect, columns: [String]) {
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor.black.setStroke()
                let border = UIBezierPath(ovalIn: rect)
                border.lineWidth = 4
                border.stroke()

                let font = UIFont(name: "HiraKakuProN-W6", size: 30) ?? UIFont.boldSystemFont(ofSize: 30)
                let colStep: CGFloat = 40
                var startX = rect.midX + CGFloat(columns.count - 1) * colStep * 0.5 - 15
                for col in columns {
                    var y = rect.minY + 34
                    for ch in col {
                        (String(ch) as NSString).draw(at: CGPoint(x: startX, y: y), withAttributes: [
                            .font: font,
                            .foregroundColor: UIColor.black,
                        ])
                        y += 32
                    }
                    startX -= colStep
                }
            }

            drawBubble(CGRect(x: 420, y: 100, width: 250, height: 280), columns: ["それは本当", "ですか！？"])
            drawBubble(CGRect(x: 110, y: 520, width: 240, height: 270), columns: ["絶対に", "許さない"])
        }
        let jpCg = try XCTUnwrap(jpImg.cgImage)
        let jpDet = try inpainter.detectTextClusters(
            cgImage: jpCg,
            detectorModelId: "hybrid-ai",
            ocrEngine: "auto",
            offlineSourceLanguage: "auto",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let jpJoined = jpDet.clusters.map(\.text).joined(separator: " ")
        print("E2E[JA] detected clusters:", jpDet.clusters.map(\.text))
        XCTAssertLessThanOrEqual(
            jpDet.clusters.count,
            4,
            "Japanese 2-bubble test should not explode into garbage boxes; got: \(jpDet.clusters.map(\.text))"
        )
        XCTAssertTrue(
            jpJoined.contains("本当") && jpJoined.contains("許"),
            "Manga-OCR CoreML should accurately recognize both vertical Japanese bubbles; got: \(jpDet.clusters.map(\.text))"
        )
        let jpTrans = Dictionary(uniqueKeysWithValues: jpDet.clusters.map {
            ($0.id, $0.text.contains("許") ? "Không đời nào tha thứ" : "Chuyện đó là thật sao?!")
        })
        let jpOut = try XCTUnwrap(inpainter.eraseAndOverlayText(
            cgImage: jpCg,
            clusters: jpDet.clusters,
            translations: jpTrans,
            inpaintModelId: "aot-onnx",
            strokeMask: nil,
            preferredPtSize: 14,
            fontName: "system"
        ))
        XCTAssertEqual(jpOut.cgImage?.width, 780)

        // 2. Chinese manhua speech bubble -> Hybrid AI + PPOCRDet + PPOCRRec
        let zhSize = CGSize(width: 780, height: 700)
        let zhImg = UIGraphicsImageRenderer(size: zhSize, format: fmt).image { _ in
            UIColor(red: 0.14, green: 0.20, blue: 0.30, alpha: 1.0).setFill()
            UIRectFill(CGRect(origin: .zero, size: zhSize))
            let bRect = CGRect(x: 170, y: 180, width: 440, height: 220)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: bRect).fill()
            UIColor.black.setStroke()
            let stroke = UIBezierPath(ovalIn: bRect)
            stroke.lineWidth = 4
            stroke.stroke()

            let p = NSMutableParagraphStyle()
            p.alignment = .center
            let zhFont = UIFont(name: "PingFangSC-Semibold", size: 32) ?? UIFont.boldSystemFont(ofSize: 32)
            NSAttributedString(string: "你好世界！\n欢迎来到这里", attributes: [
                .font: zhFont,
                .foregroundColor: UIColor.black,
                .paragraphStyle: p,
            ]).draw(in: CGRect(x: 205, y: 235, width: 370, height: 110))
        }
        let zhCg = try XCTUnwrap(zhImg.cgImage)
        let zhDet = try inpainter.detectTextClusters(
            cgImage: zhCg,
            detectorModelId: "hybrid-ai",
            ocrEngine: "auto",
            offlineSourceLanguage: "auto",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let zhJoined = zhDet.clusters.map(\.text).joined(separator: " ")
        print("E2E[ZH] detected clusters:", zhDet.clusters.map(\.text))
        XCTAssertLessThanOrEqual(
            zhDet.clusters.count,
            4,
            "Chinese 1-bubble test should not explode into garbage boxes; got: \(zhDet.clusters.map(\.text))"
        )
        XCTAssertTrue(
            (zhJoined.contains("你好") || zhJoined.contains("世界")) && zhJoined.contains("欢迎"),
            "PPOCRDet+PPOCRRec CoreML should recognize Chinese bubble text; got: \(zhDet.clusters.map(\.text))"
        )

        // 3. Korean manhwa speech bubbles -> Hybrid AI + PPOCRDet + BrainOCR CoreML
        let koSize = CGSize(width: 780, height: 760)
        let koImg = UIGraphicsImageRenderer(size: koSize, format: fmt).image { _ in
            UIColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0).setFill()
            UIRectFill(CGRect(origin: .zero, size: koSize))
            func drawKoBubble(_ rect: CGRect, _ text: String) {
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor.black.setStroke()
                let st = UIBezierPath(ovalIn: rect)
                st.lineWidth = 4
                st.stroke()
                let p = NSMutableParagraphStyle()
                p.alignment = .center
                let font = UIFont(name: "AppleSDGothicNeo-Bold", size: 32) ?? UIFont.boldSystemFont(ofSize: 32)
                NSAttributedString(string: text, attributes: [
                    .font: font,
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: p,
                ]).draw(in: rect.insetBy(dx: 28, dy: 48))
            }
            drawKoBubble(CGRect(x: 150, y: 90, width: 460, height: 170), "진짜 미쳤어?!")
            drawKoBubble(CGRect(x: 170, y: 410, width: 440, height: 170), "여기서 멈춰!")
        }
        let koCg = try XCTUnwrap(koImg.cgImage)
        let koDet = try inpainter.detectTextClusters(
            cgImage: koCg,
            detectorModelId: "hybrid-ai",
            ocrEngine: "auto",
            offlineSourceLanguage: "auto",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let koJoined = koDet.clusters.map(\.text).joined(separator: " ")
        print("E2E[KO] detected clusters:", koDet.clusters.map(\.text))
        XCTAssertTrue(
            koJoined.contains("진짜") || koJoined.contains("멈춰") || koJoined.contains("여기서"),
            "PPOCRDet+BrainOCR CoreML should recognize Korean manhwa bubbles; got: \(koDet.clusters.map(\.text))"
        )

        // 4. Complex patterned artwork background -> automatic ComicTextSeg stroke mask + AOTInpainter + overlay
        let artSize = CGSize(width: 720, height: 640)
        let artImg = UIGraphicsImageRenderer(size: artSize, format: fmt).image { ctx in
            UIColor(red: 0.08, green: 0.16, blue: 0.34, alpha: 1.0).setFill()
            ctx.fill(CGRect(origin: .zero, size: artSize))
            UIColor(red: 0.18, green: 0.36, blue: 0.62, alpha: 0.55).setFill()
            for y in stride(from: 0, to: 640, by: 36) {
                ctx.fill(CGRect(x: 0, y: y, width: 720, height: 12))
            }
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            NSAttributedString(string: "DANGER ZONE", attributes: [
                .font: UIFont.boldSystemFont(ofSize: 44),
                .foregroundColor: UIColor.white,
                .paragraphStyle: p,
            ]).draw(in: CGRect(x: 110, y: 270, width: 500, height: 80))
        }
        let artCg = try XCTUnwrap(artImg.cgImage)
        let artDet = try inpainter.detectTextClusters(
            cgImage: artCg,
            detectorModelId: "hybrid-ai",
            ocrEngine: "auto",
            offlineSourceLanguage: "auto",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        XCTAssertTrue(artDet.clusters.contains { $0.text.uppercased().contains("DANGER") })
        let artTrans = Dictionary(uniqueKeysWithValues: artDet.clusters.map { ($0.id, "VÙNG NGUY HIỂM") })
        let artOut = try XCTUnwrap(inpainter.eraseAndOverlayText(
            cgImage: artCg,
            clusters: artDet.clusters,
            translations: artTrans,
            inpaintModelId: "aot-onnx",
            strokeMask: nil, // exercises automatic lazy ComicTextSeg strokeMask!
            preferredPtSize: 16,
            fontName: "system"
        ))
        let artRead = try inpainter.detectTextClusters(
            cgImage: try XCTUnwrap(artOut.cgImage),
            detectorModelId: "vision-only",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        let artReadText = artRead.clusters.map(\.text).joined(separator: " ").uppercased()
        XCTAssertTrue(
            artReadText.contains("NGUY") || artReadText.contains("VÙNG") || artReadText.contains("VUNG"),
            "Auto ComicTextSeg + AOTInpainter overlay should read back Vietnamese; got: \(artRead.clusters.map(\.text))"
        )
    }

    @MainActor
    func testBrowserLinkNavigationAndStability() async throws {
        let settings = AppSettingsStore.shared
        let ocrManager = MangaOcrModelManager.shared
        let webController = MangaWebViewController()
        let fullChapter = FullChapterTranslator()

        let rootView = MainTabView(
            settings: settings,
            ocrManager: ocrManager,
            webController: webController,
            fullChapter: fullChapter
        )

        let hostVC = UIHostingController(rootView: rootView)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = hostVC
        window.makeKeyAndVisible()
        hostVC.view.layoutIfNeeded()

        // 1. Immediate loadUrl while AdBlock/EasyList rules may still be compiling in init()
        webController.loadUrl("https://mangadex.org/")
        try await Task.sleep(for: .seconds(1.5))
        webController.loadUrl("https://comix.to/")
        try await Task.sleep(for: .seconds(1.5))

        // 2. Load multi-link interactive test HTML with <a href>, <a target="_blank">, and window.open()
        let html = """
        <!doctype html>
        <html>
          <head><meta name="viewport" content="width=device-width, initial-scale=1.0" /></head>
          <body style="margin:0;padding:20px;height:2200px;">
            <a id="sameTabLink" href="https://example.com/page2">Same Tab Link</a>
            <a id="blankLink" href="https://example.com/popup" target="_blank">Blank Link</a>
            <button id="winOpenBtn" onclick="window.open('https://ads.doubleclick.net/pop', '_blank')">Popup Ad</button>
          </body>
        </html>
        """
        webController.webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/")!)
        try await Task.sleep(for: .seconds(1.2))

        // Toggle fullscreen bar lock, scroll, switch modes
        settings.lockReaderBarsHidden = true
        hostVC.view.layoutIfNeeded()
        _ = await webController.scrollToY(500)
        try await Task.sleep(for: .milliseconds(300))

        // Trigger target="_blank" click (cross-host vs same-host) and sameTabLink click
        _ = try? await webController.webView.evaluateJavaScript("document.getElementById('winOpenBtn').click();")
        _ = try? await webController.webView.evaluateJavaScript("document.getElementById('blankLink').click();")
        try await Task.sleep(for: .milliseconds(600))
        _ = try? await webController.webView.evaluateJavaScript("document.getElementById('sameTabLink').click();")
        try await Task.sleep(for: .seconds(1.2))

        // Rapid config sync + reload + non-ASCII URL normalization
        settings.lockReaderBarsHidden = false
        webController.syncConfigFromStore()
        webController.loadUrl("https://example.com/truyện hay/chap 1")
        try await Task.sleep(for: .seconds(1.0))

        XCTAssertFalse(webController.currentUrl.isEmpty)
        XCTAssertTrue(webController.currentUrl.contains("example.com"))
        window.isHidden = true
        withExtendedLifetime((window, hostVC, webController)) {}
    }

    @MainActor
    func testAdBlockContentRuleListsCompileWithoutError() async throws {
        guard let store = WKContentRuleListStore.default() else {
            XCTFail("WKContentRuleListStore.default() returned nil")
            return
        }

        for (idx, payload) in [
            ("TestEasyListInline", AdBlockRules.easyListJson),
            ("TestMangaPopupInline", AdBlockRules.mangaPopupJson),
        ].enumerated() {
            let compiled: WKContentRuleList? = try await withCheckedThrowingContinuation { cont in
                store.compileContentRuleList(
                    forIdentifier: "\(payload.0)_\(idx)",
                    encodedContentRuleList: payload.1
                ) { list, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else {
                        cont.resume(returning: list)
                    }
                }
            }
            XCTAssertNotNil(compiled, "Expected \(payload.0) to compile without WKErrorDomain error 6")
        }
    }

    func testTallWebtoonPPOCRDetVerticalTileOffsets() throws {
        let pageSize = CGSize(width: 900, height: 1800)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let img = UIGraphicsImageRenderer(size: pageSize, format: fmt).image { _ in
            UIColor(white: 0.96, alpha: 1.0).setFill()
            UIRectFill(CGRect(origin: .zero, size: pageSize))

            func drawSpeechBubble(_ rect: CGRect, text: String) {
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor.black.setStroke()
                let border = UIBezierPath(ovalIn: rect)
                border.lineWidth = 4
                border.stroke()

                let p = NSMutableParagraphStyle()
                p.alignment = .center
                let font = UIFont.boldSystemFont(ofSize: 34)
                let attr = NSAttributedString(string: text, attributes: [
                    .font: font,
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: p,
                ])
                let measured = attr.boundingRect(
                    with: CGSize(width: rect.width * 0.82, height: rect.height),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                let drawY = rect.minY + (rect.height - measured.height) * 0.5
                attr.draw(in: CGRect(x: rect.minX + rect.width * 0.09, y: drawY, width: rect.width * 0.82, height: ceil(measured.height) + 4))
            }

            drawSpeechBubble(CGRect(x: 150, y: 120, width: 380, height: 210), text: "NO, THAT'S\nNOT IT!")
            drawSpeechBubble(CGRect(x: 240, y: 780, width: 420, height: 220), text: "STILL\nSOMETHING")
            drawSpeechBubble(CGRect(x: 260, y: 1380, width: 380, height: 200), text: "IT'S OKAY.")
        }

        let cg = try XCTUnwrap(img.cgImage)
        let dbLines = PPOCRDetCoreML.shared.detectLines(cgImage: cg)
        XCTAssertFalse(dbLines.isEmpty, "PPOCRDet should detect English lines on tall 900x1800 page")
        for line in dbLines {
            XCTAssertLessThan(
                line.height,
                220,
                "Tiled PPOCRDet line box must not invert vertically via stale offsetX; got \(line)"
            )
        }

        let det = try MangaVisionInpainter.shared.detectTextClusters(
            cgImage: cg,
            detectorModelId: "hybrid-ai",
            ocrEngine: "auto",
            offlineSourceLanguage: "en",
            verticalMangaText: true,
            groupSpeechBubbles: true
        )
        print("REGRESSION[900x1800] clusters:", det.clusters.map { "\($0.box) -> \($0.text)" })
        XCTAssertEqual(
            det.clusters.count,
            3,
            "Tall page should detect exact 3 speech bubbles without vertical stretch boxes; got: \(det.clusters.map(\.text))"
        )
        for cluster in det.clusters {
            XCTAssertLessThan(cluster.box.height, 350, "Cluster box should stay compact inside bubble; got \(cluster.box)")
        }
        let combined = det.clusters.map { $0.text.uppercased() }.joined(separator: " | ")
        XCTAssertTrue(combined.contains("THAT") || combined.contains("NOT"), "Missing top bubble text in: \(combined)")
        XCTAssertTrue(combined.contains("SOMETHING") || combined.contains("STILL"), "Missing middle bubble text in: \(combined)")
        XCTAssertTrue(combined.contains("OKAY"), "Missing bottom bubble text in: \(combined)")
    }

    @MainActor
    func testAdBlockRustEngineABPVNCosmeticAndScriptlets() throws {
        let mgr = AdBlockEngineManager.shared
        let ok = mgr.loadOrBuildEngineSync(
            abpvn: true,
            adGuardMobile: true,
            uBlockShield: true,
            signatureKey: "xctest-full"
        )
        XCTAssertTrue(ok, "adblock-rust engine must initialize from bundled ABPVN/AdGuard/uBlock lists")
        XCTAssertGreaterThan(mgr.activeListCount, 5)
        XCTAssertGreaterThan(mgr.totalRawRuleLines, 30_000)

        let mangaPage = URL(string: "https://nettruyen.com/truyen-tranh/chapter-1")!
        let popAdsUrl = URL(string: "https://popads.net/pop.js")!
        let shpUrl = URL(string: "https://shp.ee/abc123")!
        let googAdUrl = URL(string: "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js")!
        let hqqPopupUrl = URL(string: "https://hqq.to/e/12345")!
        let normalChapterUrl = URL(string: "https://mangadex.org/chapter/1")!
        let normalImageUrl = URL(string: "https://uploads.mangadex.org/data/abc/1.jpg")!

        XCTAssertTrue(mgr.shouldBlockNavigation(url: popAdsUrl, sourceUrl: mangaPage, isNewWindow: true, isMainFrame: true))
        XCTAssertTrue(mgr.shouldBlockNavigation(url: shpUrl, sourceUrl: mangaPage, isNewWindow: false, isMainFrame: true))
        XCTAssertTrue(mgr.shouldBlockRequest(url: googAdUrl.absoluteString, sourceUrl: mangaPage.absoluteString, resourceType: "script"))
        XCTAssertTrue(mgr.shouldBlockNavigation(url: hqqPopupUrl, sourceUrl: mangaPage, isNewWindow: true, isMainFrame: true))

        XCTAssertFalse(mgr.shouldBlockNavigation(url: normalChapterUrl, sourceUrl: nil, isNewWindow: false, isMainFrame: true))
        XCTAssertFalse(mgr.shouldBlockRequest(url: normalImageUrl.absoluteString, sourceUrl: normalChapterUrl.absoluteString, resourceType: "image"))

        // Verify per-domain cosmetic CSS & scriptlets from ABPVN.
        let cos24h = try XCTUnwrap(mgr.cosmeticResources(for: "https://24h.com.vn/"))
        XCTAssertTrue(cos24h.hideSelectors.contains("#background_bg_link") || cos24h.hideSelectors.contains(".adv-24h-mid"))

        let cosAnime = try XCTUnwrap(mgr.cosmeticResources(for: "https://animehay17.site/watch/1"))
        XCTAssertTrue(cosAnime.injectedScript.contains("abortOnPropertyRead"), "Expected ABPVN +js(aopr, ...) scriptlet in: \(cosAnime.injectedScript)")

        // Verify .dat serialize/deserialize cache reload succeeds cleanly.
        let reloaded = mgr.loadOrBuildEngineSync(
            abpvn: true,
            adGuardMobile: true,
            uBlockShield: true,
            signatureKey: "xctest-full"
        )
        XCTAssertTrue(reloaded)
        XCTAssertTrue(mgr.shouldBlockNavigation(url: shpUrl, sourceUrl: mangaPage, isNewWindow: true, isMainFrame: true))

        // Compile converted shards for ABPVN, AdGuard Mobile, and uBlock into real WebKit WKContentRuleListStore.
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        for groupId in ["abpvn", "adguard_mobile", "ublock_shield"] {
            let exp = expectation(description: "Compile \(groupId) WKContentRuleList shards")
            var compiledCount = 0
            mgr.compileRuleLists(
                forGroupId: groupId,
                store: store,
                generationCheck: { true },
                onCompiled: { _ in
                    compiledCount += 1
                    if compiledCount == 1 {
                        exp.fulfill()
                    }
                }
            )
            wait(for: [exp], timeout: 30.0)
            XCTAssertGreaterThanOrEqual(compiledCount, 1, "\(groupId) should compile cleanly into WKContentRuleList")
        }
    }

    @MainActor
    func testHardenedPopupRedirectAndDeepLinkShield() throws {
        XCTAssertTrue(AdBlockRules.isBlockedExternalScheme(URL(string: "shopee://home")!))
        XCTAssertTrue(AdBlockRules.isBlockedExternalScheme(URL(string: "lazada://item")!))
        XCTAssertTrue(AdBlockRules.isBlockedExternalScheme(URL(string: "itms-apps://itunes.apple.com/app/id123")!))
        XCTAssertFalse(AdBlockRules.isBlockedExternalScheme(URL(string: "https://mangadex.org/title/1")!))
        XCTAssertFalse(AdBlockRules.isBlockedExternalScheme(URL(string: "about:blank")!))

        XCTAssertTrue(AdBlockRules.isAffiliateOrStoreHijackUrl(URL(string: "https://apps.apple.com/app/id999")!, sourceHost: "nettruyen.com"))
        XCTAssertTrue(AdBlockRules.isAffiliateOrStoreHijackUrl(URL(string: "https://shp.ee/xyz")!, sourceHost: "truyenqq.vn"))
        XCTAssertTrue(AdBlockRules.isAffiliateOrStoreHijackUrl(URL(string: "https://s.shopee.vn/foo")!, sourceHost: "cmanga.vn"))
        XCTAssertFalse(AdBlockRules.isAffiliateOrStoreHijackUrl(URL(string: "https://cdn.nettruyen.com.vn/1.jpg")!, sourceHost: "www.nettruyen.com.vn"))

        XCTAssertEqual(AdBlockRules.registrableDomain(for: "cdn.nettruyen.com.vn"), "nettruyen.com.vn")
        XCTAssertEqual(AdBlockRules.registrableDomain(for: "m.youtube.com"), "youtube.com")

        final class BridgeSpy: NSObject, WKScriptMessageHandler {
            var blockedEvents = 0
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if let body = message.body as? [String: Any], (body["type"] as? String) == "adBlocked" {
                    blockedEvents += body["count"] as? Int ?? 1
                }
            }
        }

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        let spy = BridgeSpy()
        ucc.add(spy, name: "mangaBridge")
        let script = AdBlockRules.buildCosmeticScript(blockPopups: true, hideEmptyAdBoxes: true)
        ucc.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = ucc

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let navDelegate = TestWebNavDelegate()
        webView.navigationDelegate = navDelegate

        let exp = expectation(description: "Verify popup, anchor click, overlay trap, and manga panel in WKWebView")
        navDelegate.onFinish = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let js = """
                const popWin = window.open('https://evil-pop.com/offer', '_blank');
                const syntheticAnchor = document.createElement('a');
                syntheticAnchor.href = 'https://evil-pop.com/tab';
                syntheticAnchor.target = '_blank';
                syntheticAnchor.click();
                const overlay = document.getElementById('InvisTrap');
                const overlayDisplay = getComputedStyle(overlay).display;
                const overlayPtr = getComputedStyle(overlay).pointerEvents;
                const mangaDisplay = getComputedStyle(document.getElementById('MangaPanel')).display;
                return {
                  popClosedIsBool: popWin !== null && typeof popWin.closed === 'boolean',
                  overlayDisplay: overlayDisplay,
                  overlayPtr: overlayPtr,
                  mangaDisplay: mangaDisplay
                };
                """
                webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                    switch result {
                    case .failure(let err):
                        XCTFail("JS check failed: \(err.localizedDescription)")
                    case .success(let val):
                        let dict = val as? [String: Any]
                        XCTAssertEqual(dict?["popClosedIsBool"] as? Bool, true, "Blocked window.open should return harmless dummy window proxy")
                        XCTAssertEqual(dict?["overlayDisplay"] as? String, "none", "Transparent full-screen click trap must be hidden")
                        XCTAssertEqual(dict?["overlayPtr"] as? String, "none", "Transparent full-screen click trap must have pointer-events disabled")
                        XCTAssertEqual(dict?["mangaDisplay"] as? String, "block", "Comic panel must remain visible")
                    }
                    exp.fulfill()
                }
            }
        }

        let html = """
        <!doctype html>
        <html>
          <head><title>PopupShieldTest</title></head>
          <body>
            <div id="InvisTrap" style="position:fixed;left:0;top:0;width:390px;height:844px;z-index:999999;background:transparent;opacity:0;"></div>
            <div id="MangaPanel" style="width:360px;height:520px;display:block;">COMIC PAGE</div>
          </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://nettruyen.com/ch1")!)
        wait(for: [exp], timeout: 15.0)
        XCTAssertGreaterThanOrEqual(spy.blockedEvents, 2, "window.open + synthetic anchor + transparent overlay should emit adBlocked bridge events")
        withExtendedLifetime((webView, navDelegate, spy)) {}
    }

    @MainActor
    func testRawkumaDgaInlineScriptAndFakePushModalBlockedAtDocumentStart() throws {
        let mgr = AdBlockEngineManager.shared
        let ok = mgr.loadOrBuildEngineSync(
            abpvn: true,
            adGuardBase: true,
            adGuardMobile: true,
            uBlockShield: true,
            signatureKey: "xctest-rawkuma"
        )
        XCTAssertTrue(ok, "Engine must initialize with adguard_base enabled")

        let rawkumaChapter = URL(string: "https://rawkuma.net/manga/test/chapter-1/")!
        let bn1 = URL(string: "https://detoxifylagoonsnugness.com/bn.js")!
        let bn2 = URL(string: "https://randomdga.com/bn.js")!

        XCTAssertTrue(mgr.shouldBlockRequest(url: bn1.absoluteString, sourceUrl: rawkumaChapter.absoluteString, resourceType: "script"))
        XCTAssertTrue(mgr.shouldBlockRequest(url: bn2.absoluteString, sourceUrl: rawkumaChapter.absoluteString, resourceType: "script"))

        let cos = try XCTUnwrap(mgr.cosmeticResources(for: rawkumaChapter.absoluteString))
        XCTAssertTrue(cos.injectedScript.contains("abortCurrentScript"), "Expected abortCurrentScript in: \(cos.injectedScript)")
        XCTAssertTrue(cos.injectedScript.contains("DOMTokenList:"), "Expected DOMTokenList acs invocation")
        XCTAssertTrue(cos.injectedScript.contains("WebAssembly"), "Expected WebAssembly acs invocation")
        XCTAssertTrue(cos.injectedScript.contains("__ttAcsHooks_"), "Expected chained hook array in abortCurrentScript")

        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let cbExp = expectation(description: "Compile adguard_base WKContentRuleList shards")
        var compiledBaseCount = 0
        mgr.compileRuleLists(
            forGroupId: "adguard_base",
            store: store,
            generationCheck: { true },
            onCompiled: { _ in
                compiledBaseCount += 1
                if compiledBaseCount == 1 {
                    cbExp.fulfill()
                }
            }
        )
        wait(for: [cbExp], timeout: 30.0)
        XCTAssertGreaterThanOrEqual(compiledBaseCount, 1, "adguard_base should compile cleanly into WKContentRuleList")

        final class RawkumaSpy: NSObject, WKScriptMessageHandler {
            var blockedCount = 0
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if let body = message.body as? [String: Any], (body["type"] as? String) == "adBlocked" {
                    blockedCount += body["count"] as? Int ?? 1
                }
            }
        }

        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        let spy = RawkumaSpy()
        ucc.add(spy, name: "mangaBridge")
        // Install exact .atDocumentStart order: domain scriptlets first, then popup/cosmetic shield.
        ucc.addUserScript(WKUserScript(source: cos.injectedScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(
            source: AdBlockRules.buildCosmeticScript(blockPopups: true, hideEmptyAdBoxes: true),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        config.userContentController = ucc

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        let navDelegate = TestWebNavDelegate()
        webView.navigationDelegate = navDelegate

        let pageExp = expectation(description: "Verify DGA inline abort, fake push modal removal, and form submit block")
        navDelegate.onFinish = {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let js = """
                const frm = document.createElement('form');
                frm.action = 'https://evil-pop.com/push';
                frm.target = '_blank';
                document.body.appendChild(frm);
                frm.submit();
                const fakeModal = document.getElementById('FakePushModal');
                const mangaEl = document.getElementById('MangaPanel');
                return {
                  dgaSurvived: Boolean(window.__dgaInlineSurvived),
                  fakeModalDisplay: getComputedStyle(fakeModal).display,
                  mangaDisplay: getComputedStyle(mangaEl).display
                };
                """
                webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                    switch result {
                    case .failure(let err):
                        XCTFail("JS check failed: \(err.localizedDescription)")
                    case .success(let val):
                        let dict = val as? [String: Any]
                        XCTAssertEqual(dict?["dgaSurvived"] as? Bool, false, "Inline DGA script containing DOMTokenList: + document.createElement must be aborted synchronously")
                        XCTAssertEqual(dict?["fakeModalDisplay"] as? String, "none", "Fake Mobile Safari / E-CAPTCHA modal must be hidden")
                        XCTAssertEqual(dict?["mangaDisplay"] as? String, "block", "Comic panel must stay visible")
                    }
                    pageExp.fulfill()
                }
            }
        }

        let html = """
        <!doctype html>
        <html>
          <head><title>RawkumaTest</title></head>
          <body>
            <script type="application/javascript">var m={DOMTokenList:1}; var x=document.createElement('div'); window.__dgaInlineSurvived=true;</script>
            <div id="FakePushModal" style="position:fixed;left:0;top:200px;width:390px;height:260px;z-index:2147483647;background:#000;color:#fff;">Mobile Safari Quyền riêng tư Chú ý! Trang web này không nằm trong hệ thống thông báo của Mobile Safari. E-CAPTCHA</div>
            <div id="MangaPanel" style="width:360px;height:520px;display:block;">MANGA</div>
          </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: rawkumaChapter)
        wait(for: [pageExp], timeout: 15.0)
        XCTAssertGreaterThanOrEqual(spy.blockedCount, 2, "Should record blocked DGA abort, fake push overlay, and blank-target form submit")
        withExtendedLifetime((webView, navDelegate, spy)) {}

        // Also verify on iOS 26 WebKit that mutating WKUserContentController inside decidePolicyFor applies atDocumentStart for that navigation.
        final class DecidePolicyInjectorDelegate: NSObject, WKNavigationDelegate {
            let ucc: WKUserContentController
            var onFinish: ((WKWebView) -> Void)?
            init(ucc: WKUserContentController) { self.ucc = ucc }
            func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
                ucc.removeAllUserScripts()
                ucc.addUserScript(WKUserScript(
                    source: "window.__ttDecidePolicyInjected = true;",
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                ))
                decisionHandler(.allow)
            }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?(webView)
            }
        }

        let listener = try NWListener(using: .tcp, on: .any)
        let serverReady = expectation(description: "Loopback HTTP listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { serverReady.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                let body = "<!doctype html><html><body><script>window.__seenAtInline = Boolean(window.__ttDecidePolicyInjected);</script></body></html>"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        listener.start(queue: .global())
        wait(for: [serverReady], timeout: 5.0)
        let port = try XCTUnwrap(listener.port?.rawValue)
        defer { listener.cancel() }

        let navCfg = WKWebViewConfiguration()
        let navUcc = WKUserContentController()
        navCfg.userContentController = navUcc
        let navWv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: navCfg)
        let dpDelegate = DecidePolicyInjectorDelegate(ucc: navUcc)
        navWv.navigationDelegate = dpDelegate

        let navExp = expectation(description: "Verify decidePolicyFor atDocumentStart injection")
        dpDelegate.onFinish = { wv in
            wv.evaluateJavaScript("Boolean(window.__seenAtInline)") { val, _ in
                XCTAssertEqual(val as? Bool, true, "WKUserScript added inside decidePolicyFor must run before inline <script> on iOS")
                navExp.fulfill()
            }
        }
        navWv.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        wait(for: [navExp], timeout: 10.0)
        withExtendedLifetime((navWv, dpDelegate)) {}
    }

    @MainActor
    func testLiveMangaWebViewControllerLoadsMultipleSitesCleanly() throws {
        let s = AppSettingsStore.shared
        let prevAdBlock = s.adBlockEnabled
        let prevAbpvn = s.abpvnEnabled
        let prevAdGuardBase = s.adGuardBaseEnabled
        let prevAdGuardMobile = s.adGuardMobileEnabled
        let prevUBlock = s.uBlockShieldEnabled
        let prevEasy = s.easyListEnabled
        let prevPopup = s.mangaPopupEnabled
        let prevCosmetic = s.cosmeticCssEnabled
        let prevWhitelist = s.adBlockWhitelistedDomains
        defer {
            s.adBlockEnabled = prevAdBlock
            s.abpvnEnabled = prevAbpvn
            s.adGuardBaseEnabled = prevAdGuardBase
            s.adGuardMobileEnabled = prevAdGuardMobile
            s.uBlockShieldEnabled = prevUBlock
            s.easyListEnabled = prevEasy
            s.mangaPopupEnabled = prevPopup
            s.cosmeticCssEnabled = prevCosmetic
            s.adBlockWhitelistedDomains = prevWhitelist
        }

        s.adBlockEnabled = true
        s.abpvnEnabled = true
        s.adGuardBaseEnabled = true
        s.adGuardMobileEnabled = true
        s.uBlockShieldEnabled = true
        s.easyListEnabled = true
        s.mangaPopupEnabled = true
        s.cosmeticCssEnabled = true
        s.adBlockWhitelistedDomains = []

        let mgr = AdBlockEngineManager.shared
        XCTAssertTrue(
            mgr.loadOrBuildEngineSync(
                abpvn: true,
                adGuardBase: true,
                adGuardMobile: true,
                uBlockShield: true,
                signatureKey: "xctest-live-all"
            ),
            "Full AdBlock engine must initialize cleanly"
        )

        // Verify all 4 Rust filter groups build pure network-only WebKit shards (no css-display-none bloat).
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        for groupId in ["abpvn", "adguard_base", "adguard_mobile", "ublock_shield"] {
            let (_, shards) = mgr.buildContentBlockingShards(forGroupId: groupId)
            XCTAssertFalse(shards.isEmpty, "\(groupId) must emit at least one network shard")
            for shardJson in shards {
                XCTAssertFalse(shardJson.contains("\"css-display-none\""), "\(groupId) shard must omit css-display-none rules")
            }
            let compExp = expectation(description: "Compile network-only \(groupId) shards")
            var compiledCount = 0
            mgr.compileRuleLists(
                forGroupId: groupId,
                store: store,
                generationCheck: { true },
                onCompiled: { _ in
                    compiledCount += 1
                    if compiledCount == shards.count {
                        compExp.fulfill()
                    }
                }
            )
            wait(for: [compExp], timeout: 30.0)
        }

        let mvc = MangaWebViewController()
        let wv = mvc.ensureWebView()
        wv.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        let targets: [(url: String, hostSubstr: String, minBodyLen: Int)] = [
            ("https://comix.to/", "comix.to", 500),
            ("https://rawkuma.net/", "rawkuma.net", 500),
            ("https://www.google.com/", "google.com", 100),
            ("https://comic.naver.com/webtoon", "comic.naver.com", 100),
            ("https://example.com/", "example.com", 50),
        ]

        for target in targets {
            mvc.loadUrl(target.url)

            let deadline = Date().addingTimeInterval(25.0)
            var loadedHostOk = false
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                if let err = mvc.lastLoadError {
                    XCTFail("Navigation error while loading \(target.url): \(err)")
                    break
                }
                let host = (wv.url?.host ?? "").lowercased()
                if host.contains(target.hostSubstr), !wv.isLoading, wv.estimatedProgress >= 0.99 {
                    loadedHostOk = true
                    break
                }
            }
            XCTAssertTrue(
                loadedHostOk,
                "Timed out waiting for \(target.url); cur=\(wv.url?.absoluteString ?? "nil") prog=\(wv.estimatedProgress) loading=\(wv.isLoading) err=\(mvc.lastLoadError ?? "nil")"
            )
            XCTAssertNil(mvc.lastLoadError, "Expected no load error for \(target.url)")

            var bodyLen = 0
            var bodyDisp = ""
            var readyState = ""
            let jsDeadline = Date().addingTimeInterval(8.0)
            while Date() < jsDeadline {
                let evalExp = expectation(description: "Inspect DOM for \(target.url)")
                wv.evaluateJavaScript("JSON.stringify({ready: document.readyState, len: document.body ? document.body.innerText.trim().length : 0, disp: document.body ? getComputedStyle(document.body).display : 'none'})") { val, _ in
                    if let s = val as? String,
                       let data = s.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        readyState = obj["ready"] as? String ?? ""
                        bodyLen = obj["len"] as? Int ?? 0
                        bodyDisp = obj["disp"] as? String ?? ""
                    }
                    evalExp.fulfill()
                }
                wait(for: [evalExp], timeout: 5.0)
                if readyState == "complete" && bodyLen > target.minBodyLen && bodyDisp != "none" {
                    break
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            }

            XCTAssertGreaterThan(bodyLen, target.minBodyLen, "\(target.url) rendered blank/insufficient body (\(bodyLen) chars, ready=\(readyState))")
            XCTAssertNotEqual(bodyDisp, "none", "\(target.url) body display must not be hidden")
        }

        withExtendedLifetime(mvc) {}
    }

    func testQuietCutYPicksUniformGutterOverBusyPanel() throws {
        let width = 320
        let height = 600
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 255, count: height * bytesPerRow)

        // Draw high-frequency alternating vertical stripes everywhere EXCEPT rows 260...320 (clean white gutter)
        for y in 0..<height {
            let isGutter = (y >= 260 && y <= 320)
            guard !isGutter else { continue }
            for x in 0..<width {
                let off = y * bytesPerRow + x * 4
                let v: UInt8 = (((x / 4) + (y / 3)) % 2 == 0) ? 20 : 230
                rgba[off] = v
                rgba[off + 1] = v
                rgba[off + 2] = v
                rgba[off + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            XCTFail("Failed to create synthetic striped test CGImage")
            return
        }

        // targetY is 200 (busy striped area), searchRadius covers the clean 260...320 white gutter
        let chosenY = FullChapterTranslator.findQuietCutY(in: cg, targetY: 200, searchRadius: 150)
        XCTAssertTrue((260...320).contains(chosenY), "Expected quiet cut inside white gutter 260...320, got \(chosenY)")
    }

    func testMergeAndPadPatchRectsClampsAndMergesOverlaps() {
        let clusters = [
            TextCluster(id: 1, box: CGRect(x: 10, y: 10, width: 60, height: 30), text: "A", isVertical: false),
            TextCluster(id: 2, box: CGRect(x: 65, y: 12, width: 55, height: 32), text: "B", isVertical: false),
            TextCluster(id: 3, box: CGRect(x: 400, y: 500, width: 80, height: 40), text: "C", isVertical: false),
            TextCluster(id: 4, box: CGRect(x: 200, y: 200, width: 40, height: 20), text: "noise", isVertical: false),
        ]
        // Only clusters 1, 2, 3 are translated; cluster 4 is omitted (untranslated/noise)
        let merged = FullChapterTranslator.mergeAndPadPatchRects(
            clusters: clusters,
            translatedIds: [1, 2, 3],
            imageWidth: 500,
            imageHeight: 530,
            padding: 20,
            mergeGap: 8
        )

        XCTAssertEqual(merged.count, 2, "Adjacent clusters 1 & 2 must merge while distant cluster 3 stays separate")
        let first = merged[0]
        XCTAssertEqual(first.minX, 0, accuracy: 0.5, "Top-left padded rect must clamp to minX = 0")
        XCTAssertEqual(first.minY, 0, accuracy: 0.5, "Top-left padded rect must clamp to minY = 0")
        XCTAssertGreaterThanOrEqual(first.maxX, 140)

        let second = merged[1]
        XCTAssertEqual(second.maxX, 500, accuracy: 0.5, "Bottom-right padded rect must clamp to imageWidth = 500")
        XCTAssertEqual(second.maxY, 530, accuracy: 0.5, "Bottom-right padded rect must clamp to imageHeight = 530")
    }

    func testGeminiRollingContextPromptCapsAt12AndOmitsWhenEmpty() {
        let emptyPrompt = GeminiTranslateService.buildTranslationPrompt(
            inputJsonString: "[{\"id\":0,\"text\":\"Hi\"}]",
            translationStyle: "Tự nhiên",
            previousContext: []
        )
        XCTAssertFalse(emptyPrompt.contains("Ngữ cảnh các câu thoại vừa dịch"), "Empty context must omit context block")

        let manyPairs = (0..<18).map { i in
            TranslatedBubblePair(original: "SRC_\(i)", translated: "DST_\(i)")
        }
        let ctxPrompt = GeminiTranslateService.buildTranslationPrompt(
            inputJsonString: "[{\"id\":0,\"text\":\"Hi\"}]",
            translationStyle: "Tự nhiên",
            previousContext: manyPairs
        )
        XCTAssertTrue(ctxPrompt.contains("KHÔNG dịch lại"), "Rolling context block must instruct Gemini not to re-translate")
        XCTAssertFalse(ctxPrompt.contains("SRC_0 => DST_0"), "Oldest items beyond 12 must be dropped")
        XCTAssertFalse(ctxPrompt.contains("SRC_5 => DST_5"), "Item 5 (outside last 12 of 0..<18) must be dropped")
        XCTAssertTrue(ctxPrompt.contains("SRC_6 => DST_6"), "Item 6 (first of last 12) must be kept")
        XCTAssertTrue(ctxPrompt.contains("SRC_17 => DST_17"), "Latest item 17 must be kept")
    }
}
