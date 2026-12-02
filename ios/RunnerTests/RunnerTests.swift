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
        for detId in ["vision-only", "bubble-detector", "comic-text-detector"] {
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
                snapExp.fulfill()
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
    }
}
