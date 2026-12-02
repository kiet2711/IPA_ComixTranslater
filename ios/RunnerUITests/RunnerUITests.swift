import XCTest

final class RunnerUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testTapWebLinkDirectlyWithoutSwipe() throws {
        let app = XCUIApplication()
        app.launch()

        let urlField = app.textFields["Nhập link web truyện..."]
        XCTAssertTrue(urlField.waitForExistence(timeout: 8), "URL input field should exist on Start Page")
        urlField.tap()
        urlField.typeText("https://example.com\n")

        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 8), "WKWebView should appear")
        sleep(4)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after loading example.com")

        let link = webView.links.firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8), "Expected HTML link inside loaded web page")
        if link.isHittable {
            link.tap()
        } else {
            link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after tapping link directly")

        // Tap inside WKWebView content and swipe up
        webView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        sleep(1)
        webView.swipeUp()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after tapping & swiping inside WKWebView")
    }

    @MainActor
    func testTapLinksBrowseAndToggleBars() throws {
        let app = XCUIApplication()
        app.launch()

        // 1. Tap MangaDex quick site link on Start Page
        let mangadexBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'MangaDex'")).firstMatch
        XCTAssertTrue(mangadexBtn.waitForExistence(timeout: 8), "Start Page should display MangaDex link")
        mangadexBtn.tap()

        // Allow page load, redirects, and WebKit script handlers to run
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 8), "WKWebView should mount after tapping site link")
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after tapping MangaDex link")

        // 2. Repeatedly swipe up & down inside WKWebView (exercises KVO scroll observer + UIKit gestures)
        webView.swipeUp()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after first swipeUp on WKWebView")
        webView.swipeDown()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after swipeDown on WKWebView")

        // Reveal chrome if auto-immersive engaged during swipeUp
        let showBarsIfHidden = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Hiện thanh'")).firstMatch
        if showBarsIfHidden.exists {
            showBarsIfHidden.tap()
            sleep(1)
        }

        // 3. Navigate via URL bar to example.com and tap a real clickable HTML <a> link inside WKWebView
        let urlField = app.textFields["Nhập link web truyện..."]
        XCTAssertTrue(urlField.waitForExistence(timeout: 5), "URL input field should be visible")
        urlField.tap()
        let clearUrlBtn = app.buttons["Xóa URL"]
        if clearUrlBtn.waitForExistence(timeout: 2) {
            clearUrlBtn.tap()
        }
        urlField.typeText("https://example.com\n")
        sleep(4)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after loading URL")

        let anyWebLink = webView.links.firstMatch
        if anyWebLink.waitForExistence(timeout: 6) && anyWebLink.isHittable {
            anyWebLink.tap()
            sleep(3)
            XCTAssertEqual(app.state, .runningForeground, "App must stay alive after tapping HTML link inside WKWebView")
        }

        // Scroll back to top if needed so top header bar is visible
        webView.swipeDown()
        sleep(1)
        if showBarsIfHidden.exists {
            showBarsIfHidden.tap()
            sleep(1)
        }

        // 4. Test always-hide bars button (locks 2 top headers + bottom tab bar hidden)
        let hideBarsBtn = app.buttons["Luôn ẩn 2 thanh header và thanh dưới để đọc truyện"]
        XCTAssertTrue(hideBarsBtn.waitForExistence(timeout: 5), "Lock-hide bars button should exist")
        hideBarsBtn.tap()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)

        // Swipe while bars are locked hidden
        webView.swipeUp()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive when scrolling with bars locked hidden")

        let showBarsBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Hiện thanh'")).firstMatch
        XCTAssertTrue(showBarsBtn.waitForExistence(timeout: 4), "Floating pill should offer 'Hiện thanh' when locked")
        showBarsBtn.tap()
        sleep(1)

        // 5. Return to Start Page (where bottom tab bar is shown) and switch to Dấu trang tab
        let homeBtn = app.buttons["Trang chủ trình duyệt"].firstMatch
        if homeBtn.waitForExistence(timeout: 3) {
            homeBtn.tap()
            sleep(1)
        }
        let bookmarksTab = app.tabBars.buttons["Dấu trang"].firstMatch
        XCTAssertTrue(bookmarksTab.waitForExistence(timeout: 5), "Dấu trang tab should be visible on Start Page")
        bookmarksTab.tap()

        let comixBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Comix.to'")).firstMatch
        XCTAssertTrue(comixBtn.waitForExistence(timeout: 5), "Bookmark list should contain Comix.to")
        comixBtn.tap()
        sleep(4)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after tapping Comix.to bookmark")

        webView.swipeUp()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive scrolling Comix.to")

        // 6. Verify Settings tab (from Start Page tab bar) and return cleanly to Browser tab
        if showBarsIfHidden.exists {
            showBarsIfHidden.tap()
            sleep(1)
        }
        if homeBtn.waitForExistence(timeout: 3) {
            homeBtn.tap()
            sleep(1)
        }
        let settingsTab = app.tabBars.buttons["Cài đặt"].firstMatch
        if settingsTab.waitForExistence(timeout: 4) {
            settingsTab.tap()
            sleep(1)
            let browserTab = app.tabBars.buttons["Trình duyệt"].firstMatch
            if browserTab.waitForExistence(timeout: 4) {
                browserTab.tap()
                sleep(1)
            }
        }
        XCTAssertEqual(app.state, .runningForeground, "App must stay alive after switching tabs")
    }
}
