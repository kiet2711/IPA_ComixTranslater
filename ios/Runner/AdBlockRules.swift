import Foundation

/// Provides curated Apple Safari Content Blocker JSON rule lists and cosmetic CSS/JS
/// for blocking ads, popunders, and redirect trackers directly inside WKWebView.
enum AdBlockRules {

    /// Loads the full EasyList Safari Content Blocker JSON (~45,000 network rules) from app bundle,
    /// falling back to the inline curated list if the bundle resource is missing.
    static func loadEasyListNetworkJson() -> String {
        if let url = Bundle.main.url(forResource: "easylist_ios", withExtension: "json"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.isEmpty {
            return text
        }
        return easyListJson
    }

    /// Loads bundled EasyList cosmetic CSS selector hiding rules (`css-display-none`).
    static func loadEasyListCosmeticJson() -> String? {
        guard let url = Bundle.main.url(forResource: "easylist_cosmetic_ios", withExtension: "json"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func serializeRules(_ rules: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static let easyListDomains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com",
        "adnxs.com", "rubiconproject.com", "pubmatic.com", "openx.net", "criteo.com", "criteo.net",
        "taboola.com", "outbrain.com", "mgid.com", "adskeeper.co.uk", "adskeeper.com",
        "revcontent.com", "exoclick.com", "exosrv.com", "realsrv.com", "trafficjunky.net",
        "juicyads.com", "popads.net", "popcash.net", "propellerads.com", "propu.sh",
        "onclickads.net", "adsterra.com", "highperformanceformat.com", "profitabledisplaycontent.com",
        "effectivegatecpm.com", "acscdn.com", "a-ads.com", "hilltopads.net", "tsyndicate.com",
        "magsrv.com", "scorecardresearch.com", "quantserve.com", "hotjar.com", "mc.yandex.ru"
    ]

    private static let easyListSubdomains: [String] = [
        "ad", "ads", "adserver", "banner", "pop", "popup", "tracker", "tracking"
    ]

    private static let easyListPathFragments: [String] = [
        "/ads/", "/adserver/", "/pagead/", "/popunder", "/prebid", "/vast.", "/banner_ad", "/ad_banner"
    ]

    private static let mangaPopupFragments: [String] = [
        "popunder", "popads", "popcash", "onclick", "monetag", "alwingulla",
        "glorycat", "waytogrow", "acint", "admaven", "betteradsystem",
        "adtng", "bidgear", "galaksion", "richpush"
    ]

    /// Core EasyList + Privacy network rules compiled via WKContentRuleListStore.
    /// Safari Content Blocker `url-filter` does NOT support `|` alternation, so each
    /// pattern is emitted as an individual ASCII rule dictionary.
    static let easyListJson: String = {
        var rules: [[String: Any]] = easyListDomains.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(escaped)[/?#:&=]"],
                "action": ["type": "block"],
            ]
        }
        rules.append(contentsOf: easyListSubdomains.map { sub in
            [
                "trigger": [
                    "url-filter": "^https?://([^/]+\\.)?\(sub)\\.[^/]+/.*",
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        })
        rules.append(contentsOf: easyListPathFragments.map { frag in
            let escaped = frag.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": [
                    "url-filter": ".*\(escaped).*",
                    "load-type": ["third-party"],
                    "resource-type": ["script", "image", "raw", "document"],
                ],
                "action": ["type": "block"],
            ]
        })
        return serializeRules(rules)
    }()

    /// Manga-site popup & redirect blocker rules.
    /// Note: Safari Content Blocker syntax does not support "popup" in resource-type or `|` alternation;
    /// popup/tab blocking is handled additionally via JS window.open + WKUIDelegate.
    static let mangaPopupJson: String = {
        let rules: [[String: Any]] = mangaPopupFragments.map { kw in
            [
                "trigger": [
                    "url-filter": ".*\(kw).*",
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }
        return serializeRules(rules)
    }()

    /// Cosmetic CSS selector hiding & window.open/popunder shield injected at documentStart/End.
    static func buildCosmeticScript(blockPopups: Bool, hideEmptyAdBoxes: Bool) -> String {
        let popupGuard = blockPopups ? """
        (function() {
          const origOpen = window.open;
          window.open = function(url, target, features) {
            try {
              if (!url) return null;
              const u = new URL(url, location.href);
              if (u.hostname !== location.hostname) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
                  window.webkit.messageHandlers.mangaBridge.postMessage({ type: 'adBlocked', count: 1 });
                }
                return null;
              }
            } catch (_) {
              return null;
            }
            return origOpen ? origOpen.call(window, url, target, features) : null;
          };
        })();
        """ : ""

        let cosmeticCss = hideEmptyAdBoxes ? """
        (function() {
          const css = `
            ins.adsbygoogle,
            iframe[src*="ads"],
            iframe[src*="doubleclick"],
            iframe[src*="mgid"],
            iframe[src*="exoclick"],
            div[id*="mgid"],
            div[id*="taboola"],
            div[id*="outbrain"],
            div[class*="ad-banner"],
            div[class*="ads-banner"],
            div[class*="banner-ads"],
            div[class*="popup-ads"],
            div[class*="floating-ads"],
            div[class*="sticky-ads"],
            .ads-container,
            .ad-wrapper,
            .advertisement,
            [data-ad-slot] {
              display: none !important;
              visibility: hidden !important;
              height: 0 !important;
              pointer-events: none !important;
            }
          `;
          function injectStyle() {
            if (document.getElementById('tt-adblock-css')) return;
            const style = document.createElement('style');
            style.id = 'tt-adblock-css';
            style.textContent = css;
            (document.head || document.documentElement).appendChild(style);
          }
          if (document.head || document.documentElement) {
            injectStyle();
          } else {
            document.addEventListener('DOMContentLoaded', injectStyle, { once: true });
          }
        })();
        """ : ""

        return popupGuard + "\n" + cosmeticCss
    }

    static let knownAdDomainFragments: [String] = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "popads.net",
        "popcash.net",
        "exoclick.com",
        "juicyads.com",
        "adsterra.com",
        "propellerads.com",
        "mgid.com",
        "adskeeper.com",
        "taboola.com",
        "outbrain.com",
        "admaven",
        "hilltopads",
        "acscdn.com",
        "highperformanceformat.com"
    ]

    static func isLikelyAdUrl(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let full = url.absoluteString.lowercased()
        for frag in knownAdDomainFragments {
            if host.contains(frag) || full.contains(frag) {
                return true
            }
        }
        return false
    }
}
