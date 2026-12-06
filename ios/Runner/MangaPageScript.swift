import Foundation

/// JavaScript injected into WKWebView to:
/// 1) Temporarily hide headers/navs/footers/sticky/fixed overlays for clean WKWebView snapshots.
/// 2) Compute the visible bounding rect of the center comic area inside the viewport.
/// 3) Extract center-column comic images for the optional "Ảnh giữa" clean reader tab.
enum MangaPageScript {

    static let script: String = """
    (function() {
      if (window.__ttInitialized) return;
      window.__ttInitialized = true;

      const TT_STATE = {
        ignoreHeaderFooterNav: true,
        centerColumnOnly: true,
        filterSmallIcons: true,
        hiddenBackup: []
      };

      const IGNORE_ANCESTOR_REGEX = /(^|[-_\\s])(header|navbar|nav-bar|top-bar|topbar|footer|sidebar|side-bar|comment|comments|disqus|fb-comments|related|recommend|suggest|widget|promo|sponsor|social|share|breadcrumb|pagination|menu|modal-ad|popup)([-_\\s]|$)/i;
      const COMIC_HINT_REGEX = /(reading-content|chapter-content|chapter_content|reader|viewer|comic|manga|webtoon|page-break|chapter-img|wp-manga|container-chapter)/i;
      const BAD_IMAGE_REGEX = /(logo|avatar|icon|favicon|spinner|loading|placeholder|blank\\.gif|1x1|pixel|doubleclick|googlesyndication|adserver|banner)/i;

      function postBridge(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
            window.webkit.messageHandlers.mangaBridge.postMessage(payload);
          }
        } catch (e) {}
      }

      function resolveImageUrl(img) {
        const attrs = [
          'data-full-src',
          'data-src',
          'data-original',
          'data-lazy-src',
          'data-lazy',
          'data-url',
          'data-cfsrc',
          'data-echo',
          'data-img',
          'src'
        ];
        for (const attr of attrs) {
          const val = img.getAttribute(attr);
          if (!val) continue;
          const trimmed = val.trim();
          if (!trimmed || trimmed.startsWith('data:image/gif') || trimmed.startsWith('data:image/svg')) {
            continue;
          }
          if (BAD_IMAGE_REGEX.test(trimmed) && attr !== 'src') continue;
          try {
            return new URL(trimmed, location.href).href;
          } catch (_) {}
        }
        const srcset = img.getAttribute('data-srcset') || img.getAttribute('srcset') || '';
        if (srcset) {
          let bestUrl = '';
          let bestW = -1;
          for (const part of srcset.split(',')) {
            const tokens = part.trim().split(/\\s+/);
            if (!tokens[0]) continue;
            const wMatch = tokens[1] ? parseInt(tokens[1], 10) : 0;
            const wScore = isNaN(wMatch) ? 0 : wMatch;
            if (!BAD_IMAGE_REGEX.test(tokens[0]) && wScore >= bestW) {
              bestW = wScore;
              bestUrl = tokens[0];
            }
          }
          if (bestUrl) {
            try {
              return new URL(bestUrl, location.href).href;
            } catch (_) {}
          }
        }
        return img.currentSrc || img.src || '';
      }

      function isInIgnoredZone(el) {
        if (!TT_STATE.ignoreHeaderFooterNav) return false;
        let cur = el.parentElement;
        while (cur && cur !== document.body) {
          const tag = cur.tagName;
          if (tag === 'HEADER' || tag === 'NAV' || tag === 'FOOTER' || tag === 'ASIDE') {
            return true;
          }
          const role = (cur.getAttribute('role') || '').toLowerCase();
          if (role === 'banner' || role === 'navigation' || role === 'contentinfo') {
            return true;
          }
          const idClass = (cur.id || '') + ' ' + (typeof cur.className === 'string' ? cur.className : '');
          if (COMIC_HINT_REGEX.test(idClass)) {
            return false;
          }
          if (IGNORE_ANCESTOR_REGEX.test(idClass)) {
            return true;
          }
          cur = cur.parentElement;
        }
        return false;
      }

      function isVisibleElement(el, rect) {
        const style = getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) {
          return false;
        }
        return rect.width > 10 && rect.height > 10;
      }

      function collectComicCandidates() {
        const vw = window.innerWidth || document.documentElement.clientWidth || 390;
        const allImgs = Array.from(document.querySelectorAll('img'));
        const candidates = [];

        for (const img of allImgs) {
          const rect = img.getBoundingClientRect();
          if (!isVisibleElement(img, rect)) continue;
          if (isInIgnoredZone(img)) continue;

          const url = resolveImageUrl(img);
          if (!url || (!url.startsWith('http') && !url.startsWith('data:image/') && !url.startsWith('blob:'))) continue;
          if (BAD_IMAGE_REGEX.test(url) && rect.width < vw * 0.55) continue;

          const natW = img.naturalWidth || rect.width;
          const natH = img.naturalHeight || rect.height;

          if (TT_STATE.filterSmallIcons) {
            const minWidth = Math.min(220, vw * 0.44);
            if (rect.width < minWidth && natW < 280) continue;
            if (rect.height < 65 && natH < 90) continue;
            const ratio = rect.width / Math.max(rect.height, 1);
            if (ratio > 4.2 && rect.height < 160) continue;
          }

          if (TT_STATE.centerColumnOnly) {
            const imgCenter = rect.left + rect.width / 2;
            const pageCenter = vw / 2;
            if (Math.abs(imgCenter - pageCenter) > vw * 0.28) continue;
            if (rect.width < vw * 0.40) continue;
          }

          candidates.push({
            img,
            url,
            rect,
            natW: Math.round(natW),
            natH: Math.round(natH),
            topDoc: rect.top + window.scrollY
          });
        }

        candidates.sort((a, b) => a.topDoc - b.topDoc);
        return candidates;
      }

      function extractCenterComicImages() {
        const candidates = collectComicCandidates();
        const payloadList = candidates.map((c, idx) => ({
          id: 'tt_' + idx + '_' + Math.abs(hashStr(c.url)),
          index: idx + 1,
          url: c.url,
          width: c.natW,
          height: c.natH
        }));

        postBridge({
          type: 'extractedImages',
          images: payloadList,
          pageUrl: location.href,
          title: document.title || ''
        });
        return payloadList;
      }

      function hashStr(str) {
        let h = 0;
        for (let i = 0; i < str.length; i++) {
          h = ((h << 5) - h) + str.charCodeAt(i);
          h |= 0;
        }
        return h;
      }

      function hasComicMediaInside(el, vw) {
        const media = el.querySelectorAll('img, canvas');
        for (const m of media) {
          const mr = m.getBoundingClientRect();
          if (mr.width >= Math.min(180, vw * 0.35) && mr.height >= 60) {
            return true;
          }
        }
        return false;
      }

      function shouldHideForCleanSnapshot(el) {
        if (!el || el === document.documentElement || el === document.body) return false;
        const vw = window.innerWidth || document.documentElement.clientWidth || 390;
        const vh = window.innerHeight || document.documentElement.clientHeight || 650;
        const rect = el.getBoundingClientRect();
        if (rect.width < 2 || rect.height < 2) return false;
        if (hasComicMediaInside(el, vw)) return false;

        const tag = el.tagName;
        if (tag === 'HEADER' || tag === 'NAV' || tag === 'FOOTER' || tag === 'ASIDE') {
          return true;
        }
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (role === 'banner' || role === 'navigation' || role === 'contentinfo') {
          return true;
        }
        const style = getComputedStyle(el);
        if (style.position === 'fixed' || style.position === 'sticky') {
          // Hide edge navbars or floating side action toolbars, never main comic layers
          const isHorizontalEdgeBar = rect.height < vh * 0.25 && (rect.top <= 60 || rect.bottom >= vh - 60);
          const isFloatingSideBar = rect.width < vw * 0.24 && rect.left > vw * 0.65;
          if (isHorizontalEdgeBar || isFloatingSideBar || rect.height < vh * 0.35) {
            return true;
          }
        }
        const idClass = (el.id || '') + ' ' + (typeof el.className === 'string' ? el.className : '');
        if (!COMIC_HINT_REGEX.test(idClass) && IGNORE_ANCESTOR_REGEX.test(idClass)) {
          if (rect.height < vh * 0.35) {
            return true;
          }
        }
        return false;
      }

      function findPrimaryScrollTarget() {
        const vw = window.innerWidth || document.documentElement.clientWidth || 390;
        const vh = window.innerHeight || document.documentElement.clientHeight || 650;
        const root = document.scrollingElement || document.documentElement || document.body;
        const rootOverflow = root ? (root.scrollHeight - vh) : 0;
        if (rootOverflow >= 120) {
          return { el: root, isWindow: true, vh: vh, vw: vw };
        }
        const candidates = document.querySelectorAll('div, main, section, article');
        let best = null;
        let bestOverflow = 0;
        for (const el of candidates) {
          const rect = el.getBoundingClientRect();
          if (rect.width < vw * 0.55 || rect.height < vh * 0.5) continue;
          const style = getComputedStyle(el);
          if (style.overflowY !== 'auto' && style.overflowY !== 'scroll') continue;
          const overflow = el.scrollHeight - el.clientHeight;
          if (overflow > bestOverflow) {
            bestOverflow = overflow;
            best = el;
          }
        }
        if (best && bestOverflow > 120) {
          return { el: best, isWindow: false, vh: best.clientHeight || vh, vw: vw };
        }
        return { el: root || document.body, isWindow: true, vh: vh, vw: vw };
      }

      function getScrollMetrics() {
        const t = findPrimaryScrollTarget();
        const scrollY = t.isWindow ? (window.scrollY || window.pageYOffset || (t.el ? t.el.scrollTop : 0) || 0) : (t.el ? t.el.scrollTop : 0);
        const scrollHeight = t.el ? t.el.scrollHeight : (document.documentElement.scrollHeight || t.vh);
        const maxScrollY = Math.max(0, scrollHeight - t.vh);
        return {
          scrollY: scrollY,
          scrollHeight: scrollHeight,
          viewportW: t.vw,
          viewportH: t.vh,
          maxScrollY: maxScrollY,
          isWindow: t.isWindow
        };
      }

      function scrollToY(targetY) {
        const t = findPrimaryScrollTarget();
        const scrollHeight = t.el ? t.el.scrollHeight : (document.documentElement.scrollHeight || t.vh);
        const maxScrollY = Math.max(0, scrollHeight - t.vh);
        const clamped = Math.max(0, Math.min(maxScrollY, targetY));
        if (t.isWindow) {
          window.scrollTo({ top: clamped, behavior: 'instant' });
        } else if (t.el) {
          t.el.scrollTop = clamped;
        }
        const actualY = t.isWindow ? (window.scrollY || window.pageYOffset || clamped) : (t.el ? t.el.scrollTop : clamped);

        // Check whether visible comic images in the current viewport have finished decoding
        let allVisibleImagesLoaded = true;
        const imgs = document.querySelectorAll('img');
        for (const img of imgs) {
          const r = img.getBoundingClientRect();
          if (r.width < 140 || r.height < 60) continue;
          if (r.bottom < 0 || r.top > t.vh) continue;
          const style = getComputedStyle(img);
          if (style.display === 'none' || style.visibility === 'hidden') continue;
          if (!img.complete || img.naturalWidth === 0) {
            allVisibleImagesLoaded = false;
            break;
          }
        }
        return {
          scrollY: actualY,
          maxScrollY: maxScrollY,
          allVisibleImagesLoaded: allVisibleImagesLoaded
        };
      }

      function prepareCleanSnapshot(opts) {
        const keepHidden = opts && opts.keepHidden === true;
        if (!keepHidden) {
          restoreAfterSnapshot();
        }
        const vw = window.innerWidth || document.documentElement.clientWidth || 390;
        const vh = window.innerHeight || document.documentElement.clientHeight || 650;

        // 1. Temporarily hide headers/navs/fixed bars without changing layout or scrollY
        if (TT_STATE.ignoreHeaderFooterNav && document.body && TT_STATE.hiddenBackup.length === 0) {
          const allEls = document.body.querySelectorAll('*');
          for (const el of allEls) {
            if (shouldHideForCleanSnapshot(el)) {
              TT_STATE.hiddenBackup.push({
                el: el,
                visibility: el.style.visibility,
                opacity: el.style.opacity
              });
              el.style.visibility = 'hidden';
              el.style.opacity = '0';
            }
          }
        }

        // 2. Always preserve FULL viewport height (0..vh) so multi-tile webtoon images
        //    and text without speech bubbles near tile seams are never sliced or cropped out.
        //    Only trim wide blank horizontal sidebars on wide/desktop layouts when safe.
        const candidates = collectComicCandidates();
        let minX = vw;
        let maxX = 0;
        let foundVisibleComic = false;

        for (const c of candidates) {
          const r = c.img.getBoundingClientRect();
          const ix1 = Math.max(0, r.left);
          const iy1 = Math.max(0, r.top);
          const ix2 = Math.min(vw, r.right);
          const iy2 = Math.min(vh, r.bottom);
          if (ix2 - ix1 > 60 && iy2 - iy1 > 40) {
            foundVisibleComic = true;
            minX = Math.min(minX, ix1);
            maxX = Math.max(maxX, ix2);
          }
        }

        if (foundVisibleComic && (maxX - minX) >= vw * 0.48 && (minX > 16 || maxX < vw - 16)) {
          return {
            x: Math.floor(minX),
            y: 0,
            width: Math.ceil(maxX - minX),
            height: vh,
            viewportW: vw,
            viewportH: vh,
            croppedToComic: true
          };
        }

        return {
          x: 0,
          y: 0,
          width: vw,
          height: vh,
          viewportW: vw,
          viewportH: vh,
          croppedToComic: false
        };
      }

      function restoreAfterSnapshot() {
        for (const item of TT_STATE.hiddenBackup) {
          item.el.style.visibility = item.visibility;
          item.el.style.opacity = item.opacity;
        }
        TT_STATE.hiddenBackup = [];
      }

      let canvasSeq = 0;

      function hasComicHintAncestor(el) {
        let cur = el.parentElement;
        while (cur && cur !== document.body) {
          const idClass = (cur.id || '') + ' ' + (typeof cur.className === 'string' ? cur.className : '');
          if (COMIC_HINT_REGEX.test(idClass)) {
            return cur;
          }
          cur = cur.parentElement;
        }
        return null;
      }

      function collectChapterMedia(opts) {
        const minDocY = (opts && typeof opts.minDocY === 'number') ? opts.minDocY : 0;
        const vw = window.innerWidth || document.documentElement.clientWidth || 390;
        const scrollY = window.scrollY || window.pageYOffset || 0;
        const allImgs = Array.from(document.querySelectorAll('img'));
        const rawItems = [];
        const confirmedParents = new Set();

        for (const img of allImgs) {
          if (isInIgnoredZone(img)) continue;
          const style = getComputedStyle(img);
          if (style.display === 'none' || style.visibility === 'hidden') continue;

          const url = resolveImageUrl(img);
          if (!url || (!url.startsWith('http') && !url.startsWith('data:image/') && !url.startsWith('blob:'))) continue;

          const rect = img.getBoundingClientRect();
          const natW = img.naturalWidth || 0;
          const natH = img.naturalHeight || 0;
          const effW = Math.max(natW, rect.width);
          const effH = Math.max(natH, rect.height);
          const minWidth = Math.min(200, vw * 0.42);

          if (BAD_IMAGE_REGEX.test(url) && effW < vw * 0.65) continue;

          const ratio = rect.height > 1 ? (rect.width / rect.height) : (natH > 1 ? (natW / natH) : 0);
          const isThinBanner = (ratio > 4.2 && effH < 160);
          if (isThinBanner) continue;

          const hintContainer = hasComicHintAncestor(img);
          const isCenterColumn = !TT_STATE.centerColumnOnly || rect.width === 0 || (Math.abs((rect.left + rect.width / 2) - vw / 2) <= vw * 0.30 && rect.width >= vw * 0.38);
          const confirmed = (effW >= minWidth && effH >= 65 && isCenterColumn);
          const isLazyPlaceholder = (hintContainer !== null && !BAD_IMAGE_REGEX.test(url) && (rect.width === 0 || rect.width >= vw * 0.35 || natW === 0));

          if (confirmed && img.parentElement) {
            confirmedParents.add(img.parentElement);
            if (img.parentElement.parentElement) {
              confirmedParents.add(img.parentElement.parentElement);
            }
          }

          let kind = 'img';
          if (url.startsWith('blob:')) kind = 'blob';
          else if (url.startsWith('data:image/')) kind = 'data';

          rawItems.push({
            el: img,
            parent: img.parentElement,
            grandparent: img.parentElement ? img.parentElement.parentElement : null,
            hintContainer: hintContainer,
            url: url,
            kind: kind,
            canvasId: null,
            width: Math.round(natW || rect.width || vw),
            height: Math.round(natH || rect.height || Math.round(vw * 1.4)),
            rectW: rect.width,
            topDoc: rect.top + scrollY,
            confirmed: confirmed,
            isLazyPlaceholder: isLazyPlaceholder
          });
        }

        let items = rawItems.filter(it => {
          if (it.confirmed || it.isLazyPlaceholder) return true;
          if (it.parent && confirmedParents.has(it.parent)) return !BAD_IMAGE_REGEX.test(it.url);
          if (it.grandparent && confirmedParents.has(it.grandparent)) return !BAD_IMAGE_REGEX.test(it.url);
          return false;
        });

        const confirmedWidths = items.filter(it => it.rectW > 10).map(it => it.rectW).sort((a, b) => a - b);
        if (confirmedWidths.length >= 3) {
          const medianW = confirmedWidths[Math.floor(confirmedWidths.length / 2)];
          items = items.filter(it => {
            if (it.hintContainer !== null) return true;
            if (it.rectW > 0 && it.rectW < Math.max(160, medianW * 0.52)) return false;
            return true;
          });
        }

        const canvases = Array.from(document.querySelectorAll('canvas'));
        for (const c of canvases) {
          if (isInIgnoredZone(c)) continue;
          const style = getComputedStyle(c);
          if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') === 0) continue;
          const rect = c.getBoundingClientRect();
          if (rect.width < 240 || rect.height < 140) continue;
          let cid = c.getAttribute('data-tt-canvas-id');
          if (!cid) {
            cid = 'ttc_' + (++canvasSeq);
            c.setAttribute('data-tt-canvas-id', cid);
          }
          items.push({
            url: 'canvas://' + cid,
            kind: 'canvas',
            canvasId: cid,
            width: Math.round(c.width || rect.width),
            height: Math.round(c.height || rect.height),
            topDoc: rect.top + scrollY
          });
        }

        items.sort((a, b) => a.topDoc - b.topDoc);

        const seen = new Set();
        const result = [];
        for (const it of items) {
          if (minDocY > 0 && (it.topDoc + Math.max(it.height, 120)) < minDocY) continue;
          if (it.kind !== 'canvas') {
            if (seen.has(it.url)) continue;
            seen.add(it.url);
          }
          result.push({
            index: result.length,
            url: it.url,
            kind: it.kind,
            canvasId: it.canvasId,
            width: it.width,
            height: it.height,
            topDoc: Math.round(it.topDoc)
          });
        }
        return result;
      }

      function nudgeLazyImages() {
        const imgs = document.querySelectorAll('img');
        for (const img of imgs) {
          if (img.getAttribute('loading') === 'lazy') {
            img.setAttribute('loading', 'eager');
          }
          const lazyUrl = resolveImageUrl(img);
          if (lazyUrl && (!img.src || img.src.startsWith('data:image/gif') || img.src.indexOf('placeholder') !== -1) && !img.src.startsWith('blob:')) {
            if (hasComicHintAncestor(img)) {
              img.src = lazyUrl;
            }
          }
        }
        return true;
      }

      window.__ttApi = {
        rescan: function(opts) {
          if (opts) {
            if (typeof opts.ignoreHeaderFooterNav === 'boolean') TT_STATE.ignoreHeaderFooterNav = opts.ignoreHeaderFooterNav;
            if (typeof opts.centerColumnOnly === 'boolean') TT_STATE.centerColumnOnly = opts.centerColumnOnly;
            if (typeof opts.filterSmallIcons === 'boolean') TT_STATE.filterSmallIcons = opts.filterSmallIcons;
          }
          return extractCenterComicImages();
        },
        collectChapterMedia: collectChapterMedia,
        nudgeLazyImages: nudgeLazyImages,
        prepareCleanSnapshot: prepareCleanSnapshot,
        restoreAfterSnapshot: restoreAfterSnapshot,
        getScrollMetrics: getScrollMetrics,
        scrollToY: scrollToY
      };

      let scanTimer = null;
      function scheduleRescan() {
        if (scanTimer) clearTimeout(scanTimer);
        scanTimer = setTimeout(extractCenterComicImages, 450);
      }

      window.addEventListener('load', scheduleRescan);
      document.addEventListener('scroll', scheduleRescan, { passive: true });
      if (typeof MutationObserver !== 'undefined') {
        const obs = new MutationObserver(scheduleRescan);
        if (document.body) {
          obs.observe(document.body, { childList: true, subtree: true });
        } else {
          document.addEventListener('DOMContentLoaded', function() {
            if (document.body) obs.observe(document.body, { childList: true, subtree: true });
          }, { once: true });
        }
      }
      setTimeout(extractCenterComicImages, 600);
    })();
    """
}
