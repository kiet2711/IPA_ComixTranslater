import SwiftUI

@main
struct TruyenTranslatorApp: App {
    @State private var settings = AppSettingsStore.shared
    @State private var ocrManager = MangaOcrModelManager.shared
    @State private var webController = MangaWebViewController()
    @State private var fullChapter = FullChapterTranslator()

    var body: some Scene {
        WindowGroup {
            MainTabView(
                settings: settings,
                ocrManager: ocrManager,
                webController: webController,
                fullChapter: fullChapter
            )
            .preferredColorScheme(settings.appTheme.colorScheme)
        }
    }
}
