import Foundation

/// Provides curated Apple Safari Content Blocker JSON rule lists, multi-part TLD domain
/// helpers, external scheme / affiliate hijack guards, and hardened JS/CSS shields
/// for blocking ads, popunders, click-hijacks, and redirect trackers in WKWebView.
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

    // MARK: - Domain, Scheme & Redirect Hijack Guards

    private static let multiPartTlds: Set<String> = [
        "com.vn", "net.vn", "org.vn", "edu.vn", "gov.vn", "info.vn", "biz.vn", "int.vn",
        "ac.vn", "pro.vn", "health.vn", "name.vn",
        "co.uk", "org.uk", "me.uk", "ac.uk", "gov.uk",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "ed.jp",
        "com.au", "net.au", "org.au", "edu.au",
        "com.br", "net.br", "org.br",
        "com.cn", "net.cn", "org.cn",
        "com.tw", "org.tw", "net.tw",
        "com.hk", "org.hk",
        "co.kr", "or.kr",
        "co.id", "or.id", "web.id",
        "com.sg", "com.my", "co.th", "in.th", "com.ph"
    ]

    /// Extracts eTLD+1 registrable domain (e.g. `cdn.nettruyen.com.vn` -> `nettruyen.com.vn`).
    static func registrableDomain(for host: String) -> String {
        let cleaned = host.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        guard !cleaned.isEmpty else { return "" }
        let parts = cleaned.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return cleaned }
        let tail2 = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
        if parts.count >= 3 && multiPartTlds.contains(tail2) {
            return "\(parts[parts.count - 3]).\(tail2)"
        }
        return tail2
    }

    private static let allowedWebSchemes: Set<String> = [
        "http", "https", "about", "data", "blob"
    ]

    private static let hijackSchemes: Set<String> = [
        "shopee", "lazada", "itms-apps", "itms-appss", "itms-services",
        "tg", "telegram", "momo", "zalopay", "tiktok", "snssdk1180",
        "intent", "market", "viber", "zalo", "fb", "fbapi", "fb-messenger"
    ]

    /// Blocks external app-launch / universal-link hijacks (`shopee://`, `lazada://`, `itms-apps://`, etc.)
    /// as well as any unknown non-web custom URI scheme.
    static func isBlockedExternalScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        if hijackSchemes.contains(scheme) {
            return true
        }
        return !allowedWebSchemes.contains(scheme)
    }

    private static let affiliateHijackHosts: Set<String> = [
        "apps.apple.com",
        "itunes.apple.com",
        "shp.ee",
        "shope.ee",
        "s.shopee.vn",
        "c.lazada.vn",
        "s.lazada.vn",
        "go.isclix.com",
        "click.accesstrade.vn",
        "fast.accesstrade.com.vn"
    ]

    static func isAffiliateOrStoreHijackUrl(_ url: URL, sourceHost: String) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let targetDomain = registrableDomain(for: host)
        let sourceDomain = registrableDomain(for: sourceHost)
        let isSameSite = !sourceDomain.isEmpty && sourceDomain == targetDomain
        if isSameSite {
            return false
        }
        if affiliateHijackHosts.contains(host) {
            return true
        }
        if (host == "shopee.vn" || host == "www.shopee.vn"),
           url.path.lowercased().hasPrefix("/universal-link") {
            return true
        }
        return false
    }

    private static let authAndChallengeHosts: Set<String> = [
        "challenges.cloudflare.com",
        "accounts.google.com",
        "appleid.apple.com",
        "hcaptcha.com",
        "newassets.hcaptcha.com",
        "recaptcha.net",
        "www.google.com"
    ]

    static func isAuthOrChallengeHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if authAndChallengeHosts.contains(lower) {
            return true
        }
        return lower.hasSuffix(".hcaptcha.com") || lower.hasSuffix(".challenges.cloudflare.com")
    }

    // MARK: - Hardened Pop-up, Popunder, Click-Hijack & Generic Cosmetic Script

    /// Cosmetic CSS selector hiding, popunder/click-hijack shields & DOM scanner injected at documentStart.
    static func buildCosmeticScript(blockPopups: Bool, hideEmptyAdBoxes: Bool) -> String {
        let popupGuard = blockPopups ? """
        (function() {
          const HIJACK_HOSTS = [
            'apps.apple.com', 'itunes.apple.com', 'shp.ee', 'shope.ee', 's.shopee.vn',
            'c.lazada.vn', 's.lazada.vn', 'go.isclix.com', 'click.accesstrade.vn',
            'fast.accesstrade.com.vn', 'popads.net', 'popcash.net', 'monetag.com',
            'adsterra.com', 'propellerads.com', 'exoclick.com', 'hilltopads.net',
            'admaven.com', 'galaksion.com', 'richpush.co', 'clickadu.com'
          ];
          const HIJACK_SCHEMES = /^(shopee|lazada|itms-appss?|itms-services|tg|telegram|momo|zalopay|tiktok|snssdk1180|intent|market|viber|zalo|fb|fbapi|fb-messenger):/i;
          function postBridge(payload) {
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
                window.webkit.messageHandlers.mangaBridge.postMessage(payload);
              }
            } catch (_) {}
          }
          function makeDummyWin() {
            return {
              closed: false,
              opener: null,
              close: function() {},
              focus: function() {},
              blur: function() {},
              postMessage: function() {},
              location: { href: 'about:blank', replace: function() {}, assign: function() {} },
              document: { write: function() {}, writeln: function() {}, open: function() {}, close: function() {} }
            };
          }
          function isBadTargetUrl(rawUrl) {
            if (!rawUrl) return false;
            const s = String(rawUrl).trim();
            if (HIJACK_SCHEMES.test(s)) return true;
            try {
              const u = new URL(s, location.href);
              const h = (u.hostname || '').toLowerCase();
              for (let i = 0; i < HIJACK_HOSTS.length; i++) {
                if (h === HIJACK_HOSTS[i] || h.endsWith('.' + HIJACK_HOSTS[i])) return true;
              }
              if ((h === 'shopee.vn' || h === 'www.shopee.vn') && u.pathname.toLowerCase().indexOf('/universal-link') === 0) {
                return true;
              }
              if (h === 'accounts.google.com' || h === 'appleid.apple.com' || h === 'challenges.cloudflare.com' || h.endsWith('.challenges.cloudflare.com')) {
                return false;
              }
              return h !== location.hostname;
            } catch (_) {
              return true;
            }
          }
          const origOpen = window.open;
          const handleWindowOpen = function(url, target, features) {
            try {
              if (!url || String(url).trim() === '' || String(url).trim() === 'about:blank') {
                postBridge({ type: 'adBlocked', count: 1 });
                return makeDummyWin();
              }
              if (isBadTargetUrl(url)) {
                postBridge({ type: 'adBlocked', count: 1 });
                return makeDummyWin();
              }
            } catch (_) {
              return makeDummyWin();
            }
            return origOpen ? Reflect.apply(origOpen, window, [url, target, features]) : makeDummyWin();
          };
          if (origOpen && typeof Proxy === 'function') {
            window.open = new Proxy(origOpen, {
              apply(target, thisArg, args) {
                return handleWindowOpen(args[0], args[1], args[2]);
              }
            });
          } else {
            window.open = handleWindowOpen;
          }
          const origAnchorClick = HTMLAnchorElement.prototype.click;
          const handleAnchorClick = function(targetEl, args) {
            try {
              const href = targetEl.getAttribute('href') || targetEl.href || '';
              const target = (targetEl.getAttribute('target') || '').toLowerCase();
              const rect = targetEl.isConnected ? targetEl.getBoundingClientRect() : { width: 0, height: 0 };
              const invisibleOrDetached = !targetEl.isConnected || (rect.width <= 1 && rect.height <= 1);
              if (HIJACK_SCHEMES.test(href) || ((target === '_blank' || invisibleOrDetached) && isBadTargetUrl(href))) {
                postBridge({ type: 'adBlocked', count: 1 });
                return;
              }
            } catch (_) {}
            return origAnchorClick.apply(targetEl, args);
          };
          HTMLAnchorElement.prototype.click = typeof Proxy === 'function'
            ? new Proxy(origAnchorClick, {
                apply(target, thisArg, args) {
                  return handleAnchorClick(thisArg, args);
                }
              })
            : function() {
                return handleAnchorClick(this, arguments);
              };
          if (typeof HTMLFormElement !== 'undefined' && HTMLFormElement.prototype && HTMLFormElement.prototype.submit) {
            const origFormSubmit = HTMLFormElement.prototype.submit;
            const handleFormSubmit = function(formEl, args) {
              try {
                const target = (formEl.getAttribute('target') || '').toLowerCase();
                const action = formEl.getAttribute('action') || formEl.action || '';
                const rect = formEl.isConnected ? formEl.getBoundingClientRect() : { width: 0, height: 0 };
                const hiddenOrDetached = !formEl.isConnected || (rect.width <= 1 && rect.height <= 1);
                if ((target === '_blank' || hiddenOrDetached) && action && isBadTargetUrl(action)) {
                  postBridge({ type: 'adBlocked', count: 1 });
                  return;
                }
              } catch (_) {}
              return origFormSubmit.apply(formEl, args);
            };
            HTMLFormElement.prototype.submit = typeof Proxy === 'function'
              ? new Proxy(origFormSubmit, {
                  apply(target, thisArg, args) {
                    return handleFormSubmit(thisArg, args);
                  }
                })
              : function() {
                  return handleFormSubmit(this, arguments);
                };
          }
          try {
            if (window.Notification && typeof window.Notification.requestPermission === 'function') {
              window.Notification.requestPermission = function(cb) {
                if (typeof cb === 'function') { try { cb('denied'); } catch (_) {} }
                return Promise.resolve('denied');
              };
            }
          } catch (_) {}
          function isTransparentClickTrap(el) {
            if (!el || el === document.documentElement || el === document.body) return false;
            if (el.id && el.id.indexOf('tt-') === 0) return false;
            try {
              const st = getComputedStyle(el);
              if (!st || st.display === 'none' || st.visibility === 'hidden' || st.pointerEvents === 'none') return false;
              const pos = st.position;
              if (pos !== 'fixed' && pos !== 'absolute') return false;
              const z = parseInt(st.zIndex, 10);
              if (isNaN(z) || z < 999) return false;
              const vw = window.innerWidth || document.documentElement.clientWidth || 390;
              const vh = window.innerHeight || document.documentElement.clientHeight || 844;
              const minW = Math.min(vw * 0.45, 300);
              const minH = Math.min(vh * 0.45, 400);
              const rect = el.getBoundingClientRect();
              if (rect.width < minW || rect.height < minH) return false;
              if (el.querySelector('img')) return false;
              const txt = (el.textContent || '').trim();
              if (txt.length > 0) return false;
              const op = parseFloat(st.opacity);
              const bg = st.backgroundColor || '';
              const bgTransparent = bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)' || /rgba\\([^)]*,\\s*0(\\.0\\d*)?\\s*\\)/.test(bg);
              return op < 0.08 || bgTransparent;
            } catch (_) {
              return false;
            }
          }
          const FAKE_PUSH_PHRASES = [
            'e-captcha',
            'mobile safari quyền riêng tư',
            'hệ thống thông báo của mobile safari',
            'nhấp vào cho phép nếu bạn không phải là robot',
            'click allow if you are not a robot',
            'nhấp vào "ok" rồi "cho phép"',
            'nhấp vào \\"ok\\" rồi \\"cho phép\\"',
            'tap allow to continue',
            'press allow to verify'
          ];
          function isFakePushAdOverlay(el) {
            if (!el || el === document.documentElement || el === document.body) return false;
            if (el.id && el.id.indexOf('tt-') === 0) return false;
            if (el.tagName === 'IFRAME') {
              const s = (el.src || '').toLowerCase();
              if (s.indexOf('cloudflare') !== -1 || s.indexOf('hcaptcha') !== -1 || s.indexOf('recaptcha') !== -1) return false;
            }
            if (el.querySelector && el.querySelector('iframe[src*="cloudflare"], iframe[src*="hcaptcha"], iframe[src*="recaptcha"]')) {
              return false;
            }
            try {
              const st = getComputedStyle(el);
              if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
              const pos = st.position;
              if (pos !== 'fixed' && pos !== 'absolute') return false;
              const z = parseInt(st.zIndex, 10);
              if (isNaN(z) || z < 999) return false;
              const rawTxt = (el.innerText || el.textContent || '').slice(0, 600).toLowerCase();
              if (!rawTxt) return false;
              for (let i = 0; i < FAKE_PUSH_PHRASES.length; i++) {
                if (rawTxt.indexOf(FAKE_PUSH_PHRASES[i]) !== -1) return true;
              }
              return false;
            } catch (_) {
              return false;
            }
          }
          function neutralizeElement(el) {
            if (!el || el.dataset && el.dataset.ttAdBlocked === '1') return;
            try {
              if (el.dataset) el.dataset.ttAdBlocked = '1';
              el.style.setProperty('pointer-events', 'none', 'important');
              el.style.setProperty('display', 'none', 'important');
              el.style.setProperty('visibility', 'hidden', 'important');
              postBridge({ type: 'adBlocked', count: 1 });
            } catch (_) {}
          }
          document.addEventListener('click', function(ev) {
            try {
              if (!ev.isTrusted) return;
              const tgt = ev.target && ev.target.nodeType === 1 ? ev.target : (ev.target ? ev.target.parentElement : null);
              if (!tgt) return;
              const anchor = tgt.closest ? tgt.closest('a[href]') : null;
              if (anchor) {
                const href = anchor.href || anchor.getAttribute('href') || '';
                const vw = window.innerWidth || 390;
                const vh = window.innerHeight || 844;
                const rect = anchor.getBoundingClientRect();
                const ast = getComputedStyle(anchor);
                const invisAnchor = parseFloat(ast.opacity) < 0.08
                  || (rect.width >= Math.min(vw * 0.4, 280) && rect.height >= Math.min(vh * 0.4, 360) && !anchor.querySelector('img') && (anchor.textContent || '').trim().length === 0);
                if (HIJACK_SCHEMES.test(href) || invisAnchor) {
                  ev.preventDefault();
                  ev.stopImmediatePropagation();
                  neutralizeElement(anchor);
                  return;
                }
                if (href) {
                  let uHost = '';
                  try { uHost = new URL(href, location.href).hostname.toLowerCase(); } catch (_) {}
                  if (uHost && HIJACK_HOSTS.some(h => uHost === h || uHost.endsWith('.' + h))) {
                    ev.preventDefault();
                    ev.stopImmediatePropagation();
                    postBridge({ type: 'adBlocked', count: 1 });
                    return;
                  }
                  if (uHost && uHost !== location.hostname && uHost.indexOf('.') !== -1) {
                    postBridge({ type: 'trustedClick', href: href });
                  } else if (href.indexOf('http') === 0) {
                    postBridge({ type: 'trustedClick', href: href });
                  }
                }
              }
              if (isTransparentClickTrap(tgt) || isFakePushAdOverlay(tgt)) {
                ev.preventDefault();
                ev.stopImmediatePropagation();
                neutralizeElement(tgt);
              }
            } catch (_) {}
          }, true);
          let scanTimer = null;
          function neutralizeTraps() {
            try {
              const badScripts = document.querySelectorAll('script[data-clbaid]');
              for (let i = 0; i < badScripts.length; i++) {
                badScripts[i].remove();
              }
              const all = document.body ? document.body.querySelectorAll('div, a, ins, section, aside') : [];
              for (let i = 0; i < all.length && i < 500; i++) {
                const el = all[i];
                if (isTransparentClickTrap(el) || isFakePushAdOverlay(el)) {
                  neutralizeElement(el);
                }
              }
            } catch (_) {}
          }
          function scheduleTrapScan() {
            if (scanTimer) clearTimeout(scanTimer);
            scanTimer = setTimeout(neutralizeTraps, 150);
          }
          document.addEventListener('DOMContentLoaded', function() {
            neutralizeTraps();
            setTimeout(neutralizeTraps, 400);
            setTimeout(neutralizeTraps, 1200);
            try {
              new MutationObserver(scheduleTrapScan).observe(document.documentElement || document, {
                childList: true,
                subtree: true
              });
            } catch (_) {}
          }, { once: true });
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
            div[class*="catfish"],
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

          if (window === window.top) {
            const seenClasses = new Set();
            const seenIds = new Set();
            let scanDebounce = null;
            function collectAndSendCosmeticTokens() {
              try {
                if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.mangaBridge) return;
                const newClasses = [];
                const newIds = [];
                const nodes = document.querySelectorAll('[id], [class]');
                const cap = Math.min(nodes.length, 1500);
                for (let i = 0; i < cap; i++) {
                  const el = nodes[i];
                  const idVal = el.id;
                  if (idVal && idVal.indexOf('tt-') !== 0 && !seenIds.has(idVal)) {
                    seenIds.add(idVal);
                    newIds.push(idVal);
                  }
                  const clsList = el.classList;
                  if (clsList && clsList.length) {
                    for (let j = 0; j < clsList.length; j++) {
                      const c = clsList[j];
                      if (c && !seenClasses.has(c)) {
                        seenClasses.add(c);
                        newClasses.push(c);
                      }
                    }
                  }
                }
                if (newClasses.length > 0 || newIds.length > 0) {
                  window.webkit.messageHandlers.mangaBridge.postMessage({
                    type: 'cosmeticScan',
                    classes: newClasses.slice(0, 600),
                    ids: newIds.slice(0, 300)
                  });
                }
              } catch (_) {}
            }
            function scheduleCosmeticScan() {
              if (scanDebounce) clearTimeout(scanDebounce);
              scanDebounce = setTimeout(collectAndSendCosmeticTokens, 160);
            }
            document.addEventListener('DOMContentLoaded', function() {
              collectAndSendCosmeticTokens();
              try {
                new MutationObserver(scheduleCosmeticScan).observe(document.documentElement || document, {
                  childList: true,
                  subtree: true
                });
              } catch (_) {}
            }, { once: true });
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
