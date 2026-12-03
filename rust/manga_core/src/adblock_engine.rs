use adblock::blocker::BlockerResult;
use adblock::content_blocking::{CbResourceType, CbRule, CbType};
use adblock::cosmetic_filter_cache::ProceduralOrActionFilter;
use adblock::engine::Engine;
use adblock::lists::{FilterSet, ParseOptions};
use adblock::request::Request;
use adblock::resources::{PermissionMask, Resource, ResourceType};
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine as _;
use serde_json::json;
use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use std::sync::RwLock;

struct AdblockState {
    engine: Engine,
    popup_engine: Engine,
}

static ENGINE_STATE: RwLock<Option<AdblockState>> = RwLock::new(None);

const DAT_MAGIC: &[u8; 8] = b"MNGADB01";

fn make_scriptlet(name: &str, aliases: &[&str], js_source: &str) -> Resource {
    Resource {
        name: name.to_string(),
        aliases: aliases.iter().map(|s| s.to_string()).collect(),
        kind: ResourceType::Template,
        content: BASE64_STANDARD.encode(js_source.as_bytes()),
        dependencies: Vec::new(),
        permission: PermissionMask::default(),
    }
}

/// Core uBlock Origin / AdGuard compatible scriptlets used heavily by ABPVN, AdGuard Popups,
/// and uAssets to neutralize popunders, anti-adblock checks, click hijack listeners, and ad timers.
/// Note: every function starts with `function <ident>(` so `adblock` 0.13.6 deduplicates definitions
/// and safely emits `ident("arg1", ...)` calls.
pub fn default_scriptlet_resources() -> Vec<Resource> {
    vec![
        make_scriptlet(
            "abort-current-script.js",
            &["acs.js"],
            r#"function abortCurrentScript(target, needle, context) {
  try {
    if (!target) return;
    if (!window.__ttAcsErrInstalled) {
      window.__ttAcsErrInstalled = true;
      window.addEventListener('error', function(ev) {
        try {
          const msg = (ev && (ev.message || (ev.error && ev.error.message))) || '';
          if (typeof msg === 'string' && /^__tt(?:Acs|Aopr|Aopw|Aost)_/.test(msg)) {
            if (ev.preventDefault) ev.preventDefault();
            if (ev.stopImmediatePropagation) ev.stopImmediatePropagation();
          }
        } catch (_) {}
      }, true);
    }
    const parts = String(target).split('.');
    const prop = parts.pop();
    let owner = window;
    for (const p of parts) {
      if (!owner || (typeof owner !== 'object' && typeof owner !== 'function')) return;
      owner = owner[p];
    }
    if (!owner || !prop) return;
    const nonce = '__ttAcs_' + Math.random().toString(36).slice(2);
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    const hookFn = function(txt) {
      if (!re || re.test(txt)) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
            window.webkit.messageHandlers.mangaBridge.postMessage({ type: 'adBlocked', count: 1 });
          }
        } catch (_) {}
        throw new ReferenceError(nonce);
      }
    };
    const hookKey = '__ttAcsHooks_' + prop;
    if (!Array.isArray(owner[hookKey])) {
      const hooks = [];
      let desc = Object.getOwnPropertyDescriptor(owner, prop);
      let dOwner = Object.getPrototypeOf(owner);
      let protoDesc = desc;
      while (!protoDesc && dOwner) {
        protoDesc = Object.getOwnPropertyDescriptor(dOwner, prop);
        dOwner = Object.getPrototypeOf(dOwner);
      }
      if (protoDesc && protoDesc.configurable === false) return;
      const origGet = protoDesc && protoDesc.get;
      const origSet = protoDesc && protoDesc.set;
      let curVal = origGet ? undefined : owner[prop];
      Object.defineProperty(owner, hookKey, { value: hooks, configurable: true, enumerable: false });
      const runHooks = function() {
        try {
          const cs = document.currentScript;
          if (!cs) return;
          const txt = (cs.textContent || '') + '\n' + (cs.src || '');
          for (let i = 0; i < hooks.length; i++) {
            hooks[i](txt);
          }
        } catch (e) {
          if (e && typeof e.message === 'string' && e.message.indexOf('__ttAcs_') === 0) throw e;
        }
      };
      Object.defineProperty(owner, prop, {
        configurable: true,
        get() { runHooks(); return origGet ? origGet.call(this) : curVal; },
        set(v) { runHooks(); if (origSet) origSet.call(this, v); else curVal = v; }
      });
    }
    owner[hookKey].push(hookFn);
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "abort-on-property-read.js",
            &["aopr.js"],
            r#"function abortOnPropertyRead(chain) {
  try {
    if (!chain) return;
    const parts = String(chain).split('.');
    const nonce = '__ttAopr_' + Math.random().toString(36).slice(2);
    const abortFn = () => { throw new ReferenceError(nonce); };
    const prevErr = window.onerror;
    window.onerror = function(msg) {
      if (typeof msg === 'string' && msg.indexOf(nonce) !== -1) return true;
      return prevErr ? prevErr.apply(this, arguments) : false;
    };
    function trap(obj, idx) {
      if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
      const key = parts[idx];
      if (idx === parts.length - 1) {
        const desc = Object.getOwnPropertyDescriptor(obj, key);
        if (desc && desc.configurable === false) return;
        Object.defineProperty(obj, key, { configurable: true, get: abortFn, set() {} });
        return;
      }
      let next = obj[key];
      if (next && (typeof next === 'object' || typeof next === 'function')) {
        trap(next, idx + 1);
      } else {
        const desc = Object.getOwnPropertyDescriptor(obj, key);
        if (desc && desc.configurable === false) return;
        Object.defineProperty(obj, key, {
          configurable: true,
          get() { return next; },
          set(v) { next = v; trap(v, idx + 1); }
        });
      }
    }
    trap(window, 0);
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "abort-on-property-write.js",
            &["aopw.js"],
            r#"function abortOnPropertyWrite(chain) {
  try {
    if (!chain) return;
    const parts = String(chain).split('.');
    const nonce = '__ttAopw_' + Math.random().toString(36).slice(2);
    const prevErr = window.onerror;
    window.onerror = function(msg) {
      if (typeof msg === 'string' && msg.indexOf(nonce) !== -1) return true;
      return prevErr ? prevErr.apply(this, arguments) : false;
    };
    let obj = window;
    for (let i = 0; i < parts.length - 1; i++) {
      if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
      obj = obj[parts[i]];
    }
    const prop = parts[parts.length - 1];
    if (!obj || !prop) return;
    const desc = Object.getOwnPropertyDescriptor(obj, prop);
    if (desc && desc.configurable === false) return;
    let cur = obj[prop];
    Object.defineProperty(obj, prop, {
      configurable: true,
      get() { return cur; },
      set() { throw new ReferenceError(nonce); }
    });
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "addEventListener-defuser.js",
            &["aeld.js", "no-addEventListener-if.js", "prevent-addEventListener.js"],
            r#"function addEventListenerDefuser(typePat, fnPat) {
  try {
    const mkMatch = p => {
      if (!p) return null;
      const s = String(p);
      if (s.startsWith('/') && s.lastIndexOf('/') > 0) {
        const last = s.lastIndexOf('/');
        return new RegExp(s.slice(1, last), s.slice(last + 1));
      }
      return { test: v => String(v).indexOf(s) !== -1 };
    };
    const tMatch = mkMatch(typePat);
    const fMatch = mkMatch(fnPat);
    const wmKey = Symbol.for('__ttAeldMatchers');
    const wm = window[wmKey] || (window[wmKey] = new WeakMap());
    const targets = [EventTarget.prototype, window, document];
    for (const tgt of targets) {
      if (!tgt || typeof tgt.addEventListener !== 'function') continue;
      if (tgt !== EventTarget.prototype && tgt.addEventListener === EventTarget.prototype.addEventListener && wm.has(EventTarget.prototype)) {
        continue;
      }
      let matchers = wm.get(tgt);
      if (Array.isArray(matchers)) {
        matchers.push([tMatch, fMatch]);
        if (tgt === EventTarget.prototype) break;
        continue;
      }
      matchers = [[tMatch, fMatch]];
      wm.set(tgt, matchers);
      const orig = tgt.addEventListener;
      const wrapFn = typeof Proxy === 'function'
        ? new Proxy(orig, {
            apply(target, thisArg, args) {
              try {
                const type = args[0];
                const listener = args[1];
                const fnStr = typeof listener === 'function'
                  ? Function.prototype.toString.call(listener)
                  : (listener && listener.handleEvent ? String(listener.handleEvent) : '');
                for (let i = 0; i < matchers.length; i++) {
                  const tm = matchers[i][0];
                  const fm = matchers[i][1];
                  if ((!tm || tm.test(String(type || ''))) && (!fm || fm.test(fnStr))) {
                    return undefined;
                  }
                }
              } catch (_) {}
              return Reflect.apply(target, thisArg || tgt, args);
            }
          })
        : function(type, listener, options) {
            try {
              const fnStr = typeof listener === 'function'
                ? Function.prototype.toString.call(listener)
                : (listener && listener.handleEvent ? String(listener.handleEvent) : '');
              for (let i = 0; i < matchers.length; i++) {
                const tm = matchers[i][0];
                const fm = matchers[i][1];
                if ((!tm || tm.test(String(type || ''))) && (!fm || fm.test(fnStr))) {
                  return undefined;
                }
              }
            } catch (_) {}
            return orig.call(this, type, listener, options);
          };
      tgt.addEventListener = wrapFn;
      if (tgt === EventTarget.prototype) break;
    }
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "set-constant.js",
            &["set.js"],
            r#"function setConstant(chain, rawVal) {
  try {
    if (!chain) return;
    const valMap = {
      'undefined': undefined,
      'false': false,
      'true': true,
      'null': null,
      'noopFunc': function() {},
      'trueFunc': function() { return true; },
      'falseFunc': function() { return false; },
      'emptyArr': [],
      'emptyObj': {},
      'emptyStr': '',
      '': ''
    };
    let val;
    if (Object.prototype.hasOwnProperty.call(valMap, rawVal)) {
      val = valMap[rawVal];
    } else if (/^-?\d+(\.\d+)?$/.test(String(rawVal))) {
      val = Number(rawVal);
    } else {
      val = String(rawVal);
    }
    const parts = String(chain).split('.');
    function apply(obj, idx) {
      if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
      const key = parts[idx];
      if (idx === parts.length - 1) {
        const desc = Object.getOwnPropertyDescriptor(obj, key);
        if (desc && desc.configurable === false) return;
        Object.defineProperty(obj, key, {
          configurable: true,
          get() { return val; },
          set() {}
        });
        return;
      }
      if (obj[key] && (typeof obj[key] === 'object' || typeof obj[key] === 'function')) {
        apply(obj[key], idx + 1);
      } else {
        let cur = obj[key];
        const desc = Object.getOwnPropertyDescriptor(obj, key);
        if (desc && desc.configurable === false) return;
        Object.defineProperty(obj, key, {
          configurable: true,
          get() { return cur; },
          set(v) { cur = v; apply(v, idx + 1); }
        });
      }
    }
    apply(window, 0);
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "no-setTimeout-if.js",
            &["nostif.js", "prevent-setTimeout.js"],
            r#"function noSetTimeoutIf(needle, delayMatch) {
  try {
    const orig = window.setTimeout;
    if (!orig) return;
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    const sym = Symbol.for('__ttNoSetTimeoutIf');
    let matchers = window[sym];
    if (!Array.isArray(matchers)) {
      matchers = [[re, delayMatch]];
      window[sym] = matchers;
      window.setTimeout = typeof Proxy === 'function'
        ? new Proxy(orig, {
            apply(target, thisArg, args) {
              try {
                const fn = args[0];
                const delay = args[1];
                const fnStr = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
                for (let i = 0; i < matchers.length; i++) {
                  const mRe = matchers[i][0];
                  const mDelay = matchers[i][1];
                  const delayOk = !mDelay || String(delay || 0) === String(mDelay);
                  if (delayOk && (!mRe || mRe.test(fnStr))) {
                    return 0;
                  }
                }
              } catch (_) {}
              return Reflect.apply(target, window, args);
            }
          })
        : function(fn, delay) {
            try {
              const fnStr = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
              for (let i = 0; i < matchers.length; i++) {
                const mRe = matchers[i][0];
                const mDelay = matchers[i][1];
                const delayOk = !mDelay || String(delay || 0) === String(mDelay);
                if (delayOk && (!mRe || mRe.test(fnStr))) {
                  return 0;
                }
              }
            } catch (_) {}
            return orig.apply(window, arguments);
          };
    } else {
      matchers.push([re, delayMatch]);
    }
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "no-setInterval-if.js",
            &["nosiif.js", "prevent-setInterval.js"],
            r#"function noSetIntervalIf(needle, delayMatch) {
  try {
    const orig = window.setInterval;
    if (!orig) return;
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    const sym = Symbol.for('__ttNoSetIntervalIf');
    let matchers = window[sym];
    if (!Array.isArray(matchers)) {
      matchers = [[re, delayMatch]];
      window[sym] = matchers;
      window.setInterval = typeof Proxy === 'function'
        ? new Proxy(orig, {
            apply(target, thisArg, args) {
              try {
                const fn = args[0];
                const delay = args[1];
                const fnStr = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
                for (let i = 0; i < matchers.length; i++) {
                  const mRe = matchers[i][0];
                  const mDelay = matchers[i][1];
                  const delayOk = !mDelay || String(delay || 0) === String(mDelay);
                  if (delayOk && (!mRe || mRe.test(fnStr))) {
                    return 0;
                  }
                }
              } catch (_) {}
              return Reflect.apply(target, window, args);
            }
          })
        : function(fn, delay) {
            try {
              const fnStr = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
              for (let i = 0; i < matchers.length; i++) {
                const mRe = matchers[i][0];
                const mDelay = matchers[i][1];
                const delayOk = !mDelay || String(delay || 0) === String(mDelay);
                if (delayOk && (!mRe || mRe.test(fnStr))) {
                  return 0;
                }
              }
            } catch (_) {}
            return orig.apply(window, arguments);
          };
    } else {
      matchers.push([re, delayMatch]);
    }
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "no-window-open-if.js",
            &["nowoif.js", "window.open-defuser.js", "prevent-window-open.js"],
            r#"function noWindowOpenIf(pattern) {
  try {
    const orig = window.open;
    const negate = pattern && String(pattern).startsWith('!');
    const clean = negate ? String(pattern).slice(1) : (pattern || '');
    const re = clean ? (clean.startsWith('/') && clean.lastIndexOf('/') > 0
      ? new RegExp(clean.slice(1, clean.lastIndexOf('/')), clean.slice(clean.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(clean) !== -1 }) : { test: () => true };
    const dummy = {
      closed: false, close() {}, focus() {}, blur() {}, postMessage() {},
      location: { href: 'about:blank', replace() {}, assign() {} },
      document: { write() {}, writeln() {}, open() {}, close() {} }
    };
    const sym = Symbol.for('__ttNoWindowOpenIf');
    let matchers = window[sym];
    if (!Array.isArray(matchers)) {
      matchers = [[re, !!negate]];
      window[sym] = matchers;
      if (orig) {
        window.open = typeof Proxy === 'function'
          ? new Proxy(orig, {
              apply(target, thisArg, args) {
                try {
                  const s = String(args[0] || '');
                  for (let i = 0; i < matchers.length; i++) {
                    const hit = matchers[i][0].test(s);
                    if (matchers[i][1] ? !hit : hit) {
                      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
                        window.webkit.messageHandlers.mangaBridge.postMessage({ type: 'adBlocked', count: 1 });
                      }
                      return dummy;
                    }
                  }
                } catch (_) {}
                return Reflect.apply(target, window, args);
              }
            })
          : function(url, target, features) {
              try {
                const s = String(url || '');
                for (let i = 0; i < matchers.length; i++) {
                  const hit = matchers[i][0].test(s);
                  if (matchers[i][1] ? !hit : hit) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mangaBridge) {
                      window.webkit.messageHandlers.mangaBridge.postMessage({ type: 'adBlocked', count: 1 });
                    }
                    return dummy;
                  }
                }
              } catch (_) {}
              return orig.call(window, url, target, features);
            };
      }
    } else {
      matchers.push([re, !!negate]);
    }
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "remove-attr.js",
            &["ra.js"],
            r#"function removeAttr(attrs, selector) {
  try {
    if (!attrs) return;
    const attrList = String(attrs).split('|').map(s => s.trim()).filter(Boolean);
    const sel = selector || ('[' + attrList.join('],[') + ']');
    const run = () => {
      try {
        document.querySelectorAll(sel).forEach(el => {
          for (const a of attrList) el.removeAttribute(a);
        });
      } catch (_) {}
    };
    run();
    document.addEventListener('DOMContentLoaded', run, { once: true });
    new MutationObserver(run).observe(document.documentElement || document, { childList: true, subtree: true, attributes: true });
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "remove-class.js",
            &["rc.js"],
            r#"function removeClass(classes, selector) {
  try {
    if (!classes) return;
    const clsList = String(classes).split('|').map(s => s.trim()).filter(Boolean);
    const sel = selector || ('.' + clsList.join(',.'));
    const run = () => {
      try {
        document.querySelectorAll(sel).forEach(el => {
          for (const c of clsList) el.classList.remove(c);
        });
      } catch (_) {}
    };
    run();
    document.addEventListener('DOMContentLoaded', run, { once: true });
    new MutationObserver(run).observe(document.documentElement || document, { childList: true, subtree: true, attributes: true });
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "no-fetch-if.js",
            &["prevent-fetch.js"],
            r#"function noFetchIf(propsPat) {
  try {
    const orig = window.fetch;
    if (!orig) return;
    const re = propsPat ? (propsPat.startsWith('/') && propsPat.lastIndexOf('/') > 0
      ? new RegExp(propsPat.slice(1, propsPat.lastIndexOf('/')), propsPat.slice(propsPat.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(propsPat) !== -1 }) : null;
    window.fetch = typeof Proxy === 'function'
      ? new Proxy(orig, {
          apply(target, thisArg, args) {
            try {
              const input = args[0];
              const u = typeof input === 'string' ? input : (input && input.url ? input.url : '');
              if (!re || re.test(u)) {
                return Promise.resolve(new Response('', { status: 200, statusText: 'OK' }));
              }
            } catch (_) {}
            return Reflect.apply(target, window, args);
          }
        })
      : function(input) {
          try {
            const u = typeof input === 'string' ? input : (input && input.url ? input.url : '');
            if (!re || re.test(u)) {
              return Promise.resolve(new Response('', { status: 200, statusText: 'OK' }));
            }
          } catch (_) {}
          return orig.apply(window, arguments);
        };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "json-prune.js",
            &[],
            r#"function jsonPrune(rawPaths, rawNeedlePaths) {
  try {
    const paths = String(rawPaths || '').split(/\s+/).filter(Boolean);
    const needles = String(rawNeedlePaths || '').split(/\s+/).filter(Boolean);
    if (!paths.length) return;
    const hasPath = (obj, path) => {
      const parts = path.split('.');
      let cur = obj;
      for (const p of parts) {
        if (!cur || typeof cur !== 'object' || !(p in cur)) return false;
        cur = cur[p];
      }
      return true;
    };
    const delPath = (obj, path) => {
      const parts = path.split('.');
      let cur = obj;
      for (let i = 0; i < parts.length - 1; i++) {
        if (!cur || typeof cur !== 'object') return;
        cur = cur[parts[i]];
      }
      if (cur && typeof cur === 'object') delete cur[parts[parts.length - 1]];
    };
    const origParse = JSON.parse;
    const applyPrune = res => {
      try {
        if (res && typeof res === 'object') {
          if (!needles.length || needles.every(n => hasPath(res, n))) {
            for (const p of paths) delPath(res, p);
          }
        }
      } catch (_) {}
      return res;
    };
    JSON.parse = typeof Proxy === 'function'
      ? new Proxy(origParse, {
          apply(target, thisArg, args) {
            return applyPrune(Reflect.apply(target, thisArg, args));
          }
        })
      : function() {
          return applyPrune(origParse.apply(this, arguments));
        };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "window-close-if.js",
            &[],
            r#"function windowCloseIf() {
  try { window.close = function() {}; } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "no-xhr-if.js",
            &["prevent-xhr.js"],
            r#"function noXhrIf(propsPat) {
  try {
    const proto = XMLHttpRequest.prototype;
    if (!proto || !proto.open || !proto.send) return;
    const re = propsPat ? (propsPat.startsWith('/') && propsPat.lastIndexOf('/') > 0
      ? new RegExp(propsPat.slice(1, propsPat.lastIndexOf('/')), propsPat.slice(propsPat.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(propsPat) !== -1 }) : null;
    const origOpen = proto.open;
    const origSend = proto.send;
    proto.open = function(method, url) {
      try {
        const u = String(url || '');
        if (!re || re.test(u)) {
          this.__ttBlockedXhr = true;
          return;
        }
      } catch (_) {}
      this.__ttBlockedXhr = false;
      return origOpen.apply(this, arguments);
    };
    proto.send = function() {
      if (this.__ttBlockedXhr) {
        try {
          Object.defineProperty(this, 'readyState', { value: 4, configurable: true });
          Object.defineProperty(this, 'status', { value: 200, configurable: true });
          Object.defineProperty(this, 'responseText', { value: '', configurable: true });
          if (typeof this.onreadystatechange === 'function') this.onreadystatechange();
          if (typeof this.onload === 'function') this.onload();
        } catch (_) {}
        return;
      }
      return origSend.apply(this, arguments);
    };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "abort-on-stack-trace.js",
            &["aost.js"],
            r#"function abortOnStackTrace(chain, needle) {
  try {
    if (!chain || !needle) return;
    if (!window.__ttAcsErrInstalled) {
      window.__ttAcsErrInstalled = true;
      window.addEventListener('error', function(ev) {
        try {
          const msg = (ev && (ev.message || (ev.error && ev.error.message))) || '';
          if (typeof msg === 'string' && /^__tt(?:Acs|Aopr|Aopw|Aost)_/.test(msg)) {
            if (ev.preventDefault) ev.preventDefault();
            if (ev.stopImmediatePropagation) ev.stopImmediatePropagation();
          }
        } catch (_) {}
      }, true);
    }
    const nonce = '__ttAost_' + Math.random().toString(36).slice(2);
    const re = needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 };
    const checkStack = () => {
      const err = new Error();
      if (err.stack && re.test(err.stack)) {
        throw new ReferenceError(nonce);
      }
    };
    const parts = String(chain).split('.');
    const prop = parts.pop();
    let owner = window;
    for (const p of parts) {
      if (!owner || (typeof owner !== 'object' && typeof owner !== 'function')) return;
      owner = owner[p];
    }
    if (!owner || !prop) return;
    const desc = Object.getOwnPropertyDescriptor(owner, prop);
    if (desc && desc.configurable === false) return;
    let curVal = desc && desc.get ? undefined : owner[prop];
    const origGet = desc && desc.get;
    const origSet = desc && desc.set;
    Object.defineProperty(owner, prop, {
      configurable: true,
      get() { checkStack(); return origGet ? origGet.call(this) : curVal; },
      set(v) { checkStack(); if (origSet) origSet.call(this, v); else curVal = v; }
    });
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "remove-node-text.js",
            &["rmnt.js"],
            r#"function removeNodeText(nodeName, textPat) {
  try {
    if (!nodeName) return;
    const tagUpper = String(nodeName).trim().toUpperCase();
    const re = textPat ? (textPat.startsWith('/') && textPat.lastIndexOf('/') > 0
      ? new RegExp(textPat.slice(1, textPat.lastIndexOf('/')), textPat.slice(textPat.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(textPat) !== -1 }) : null;
    const checkAndRemove = (root) => {
      try {
        const list = (root && root.querySelectorAll) ? root.querySelectorAll(nodeName) : document.querySelectorAll(nodeName);
        for (let i = 0; i < list.length; i++) {
          const el = list[i];
          if (!el || !el.parentNode) continue;
          const txt = el.textContent || '';
          if (!re || re.test(txt)) {
            el.textContent = '';
            el.remove();
          }
        }
      } catch (_) {}
    };
    checkAndRemove(document);
    new MutationObserver((mutations) => {
      for (const m of mutations) {
        for (const n of m.addedNodes) {
          if (n && n.nodeType === 1) {
            if (n.nodeName === tagUpper && (!re || re.test(n.textContent || ''))) {
              n.textContent = '';
              n.remove();
            } else if (n.querySelectorAll) {
              checkAndRemove(n);
            }
          }
        }
      }
    }).observe(document.documentElement || document, { childList: true, subtree: true });
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "noeval-if.js",
            &["prevent-eval-if.js"],
            r#"function noevalIf(needle) {
  try {
    const origEval = window.eval;
    if (!origEval) return;
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    window.eval = typeof Proxy === 'function'
      ? new Proxy(origEval, {
          apply(target, thisArg, args) {
            try {
              if (!re || re.test(String(args[0] || ''))) return undefined;
            } catch (_) {}
            return Reflect.apply(target, window, args);
          }
        })
      : function(code) {
          try {
            if (!re || re.test(String(code || ''))) return undefined;
          } catch (_) {}
          return origEval.apply(window, arguments);
        };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "adjust-setTimeout.js",
            &["nano-setTimeout-booster.js", "nano-stb.js"],
            r#"function adjustSetTimeout(needle, delay, boost) {
  try {
    const orig = window.setTimeout;
    if (!orig) return;
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    const mult = Math.max(0.02, Math.min(50, parseFloat(boost || '0.05') || 0.05));
    window.setTimeout = typeof Proxy === 'function'
      ? new Proxy(orig, {
          apply(target, thisArg, args) {
            try {
              const fn = args[0];
              const ms = args[1];
              const s = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
              if ((!re || re.test(s)) && (!delay || String(ms || 0) === String(delay))) {
                const nextArgs = args.slice();
                nextArgs[1] = Math.max(1, Math.round((Number(ms) || 0) * mult));
                return Reflect.apply(target, window, nextArgs);
              }
            } catch (_) {}
            return Reflect.apply(target, window, args);
          }
        })
      : function(fn, ms) {
          try {
            const s = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
            if ((!re || re.test(s)) && (!delay || String(ms || 0) === String(delay))) {
              return orig.call(window, fn, Math.max(1, Math.round((Number(ms) || 0) * mult)));
            }
          } catch (_) {}
          return orig.apply(window, arguments);
        };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "adjust-setInterval.js",
            &["nano-setInterval-booster.js", "nano-sib.js"],
            r#"function adjustSetInterval(needle, delay, boost) {
  try {
    const orig = window.setInterval;
    if (!orig) return;
    const re = needle ? (needle.startsWith('/') && needle.lastIndexOf('/') > 0
      ? new RegExp(needle.slice(1, needle.lastIndexOf('/')), needle.slice(needle.lastIndexOf('/') + 1))
      : { test: s => s.indexOf(needle) !== -1 }) : null;
    const mult = Math.max(0.02, Math.min(50, parseFloat(boost || '0.05') || 0.05));
    window.setInterval = typeof Proxy === 'function'
      ? new Proxy(orig, {
          apply(target, thisArg, args) {
            try {
              const fn = args[0];
              const ms = args[1];
              const s = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
              if ((!re || re.test(s)) && (!delay || String(ms || 0) === String(delay))) {
                const nextArgs = args.slice();
                nextArgs[1] = Math.max(10, Math.round((Number(ms) || 0) * mult));
                return Reflect.apply(target, window, nextArgs);
              }
            } catch (_) {}
            return Reflect.apply(target, window, args);
          }
        })
      : function(fn, ms) {
          try {
            const s = typeof fn === 'function' ? Function.prototype.toString.call(fn) : String(fn || '');
            if ((!re || re.test(s)) && (!delay || String(ms || 0) === String(delay))) {
              return orig.call(window, fn, Math.max(10, Math.round((Number(ms) || 0) * mult)));
            }
          } catch (_) {}
          return orig.apply(window, arguments);
        };
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "set-local-storage-item.js",
            &[],
            r#"function setLocalStorageItem(key, val) {
  try {
    if (key) window.localStorage.setItem(String(key), String(val === '$remove$' ? '' : (val || '')));
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "set-session-storage-item.js",
            &[],
            r#"function setSessionStorageItem(key, val) {
  try {
    if (key) window.sessionStorage.setItem(String(key), String(val === '$remove$' ? '' : (val || '')));
  } catch (_) {}
}"#,
        ),
        make_scriptlet(
            "set-cookie.js",
            &[],
            r#"function setCookie(name, val, path) {
  try {
    if (name) document.cookie = encodeURIComponent(name) + '=' + encodeURIComponent(val || '') + '; path=' + (path || '/') + '; SameSite=Lax';
  } catch (_) {}
}"#,
        ),
    ]
}

fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

fn str_to_c_char(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(cs) => cs.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

/// Extracts `$popup` / `$popunder` network rules (rewritten to `$document,subdocument,other`
/// because `adblock` 0.13.6 treats `popup` as an unrecognized option and drops the line).
/// Also keeps `@@` document/all/popup exceptions so allowlists are respected consistently.
fn extract_popup_rules_text(combined: &str) -> String {
    let mut out = String::new();
    for raw_line in combined.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('!') || line.starts_with('[') {
            continue;
        }
        // Skip cosmetic/scriptlet lines (only need network rules in popup engine).
        if line.contains("##") || line.contains("#@#") || line.contains("#?#") || line.contains("#$#") {
            continue;
        }
        let Some((pat, opts_part)) = line.rsplit_once('$') else {
            continue;
        };
        if pat.is_empty() || opts_part.is_empty() {
            continue;
        }
        let mut saw_popup = false;
        let mut is_document_exception = false;
        let mut rewritten_opts: Vec<&str> = Vec::new();
        for opt in opts_part.split(',') {
            let trimmed = opt.trim();
            if trimmed.eq_ignore_ascii_case("popup") || trimmed.eq_ignore_ascii_case("popunder") {
                saw_popup = true;
                rewritten_opts.push("document");
                rewritten_opts.push("subdocument");
                rewritten_opts.push("other");
            } else {
                if line.starts_with("@@")
                    && (trimmed.eq_ignore_ascii_case("document")
                        || trimmed.eq_ignore_ascii_case("doc")
                        || trimmed.eq_ignore_ascii_case("all"))
                {
                    is_document_exception = true;
                }
                rewritten_opts.push(trimmed);
            }
        }
        if saw_popup || is_document_exception {
            out.push_str(pat);
            out.push('$');
            out.push_str(&rewritten_opts.join(","));
            out.push('\n');
        }
    }
    out
}

fn build_state_from_lists(combined_lists: &str) -> AdblockState {
    let mut main_set = FilterSet::new(false);
    main_set.add_filter_list(combined_lists.to_string(), ParseOptions::default());
    let mut engine = Engine::new_with_filter_set(main_set);
    engine.use_resources(default_scriptlet_resources());

    let popup_text = extract_popup_rules_text(combined_lists);
    let mut popup_set = FilterSet::new(false);
    popup_set.add_filter_list(popup_text, ParseOptions::default());
    let popup_engine = Engine::new_with_filter_set(popup_set);

    AdblockState {
        engine,
        popup_engine,
    }
}

fn should_block_with_engine(engine: &Engine, url: &str, source_url: &str, req_type: &str) -> bool {
    let Ok(req) = Request::new(url, source_url, req_type, "get") else {
        return false;
    };
    let res: BlockerResult = engine.check_network_request(&req);
    res.should_block()
}

fn sanitize_cb_rule(mut rule: CbRule) -> Option<CbRule> {
    let uf = &rule.trigger.url_filter;
    if uf.is_empty() || uf.len() > 512 || !uf.is_ascii() {
        return None;
    }
    // Reject constructs rejected by WebKit's Yarr / DFABytecode compiler.
    if uf.contains("(?")
        || uf.contains("+?")
        || uf.contains("*?")
        || uf.contains("??")
        || uf.contains("\\d")
        || uf.contains("\\w")
        || uf.contains("\\s")
        || uf.contains("\\b")
        || uf.contains('{')
    {
        return None;
    }
    if let Some(sel) = &rule.action.selector {
        if sel.is_empty() || !sel.is_ascii() {
            return None;
        }
    }
    let valid_domains = |domains: &Option<Vec<String>>| -> bool {
        match domains {
            None => true,
            Some(list) => {
                !list.is_empty()
                    && list
                        .iter()
                        .all(|d| !d.is_empty() && d.is_ascii() && !d.starts_with('.') && !d.contains(char::is_whitespace))
            }
        }
    };
    if !valid_domains(&rule.trigger.if_domain) || !valid_domains(&rule.trigger.unless_domain) {
        return None;
    }
    let valid_top_urls = |urls: &Option<Vec<String>>| -> bool {
        match urls {
            None => true,
            Some(list) => !list.is_empty() && list.iter().all(|u| !u.is_empty() && u.is_ascii()),
        }
    };
    if !valid_top_urls(&rule.trigger.if_top_url) || !valid_top_urls(&rule.trigger.unless_top_url) {
        return None;
    }

    // Safari / WKContentRuleListStore compiles cleanly when unsupported `popup` resource_type is stripped.
    if let Some(ref mut rtypes) = rule.trigger.resource_type {
        if rtypes.contains(&CbResourceType::Popup) {
            rtypes.remove(&CbResourceType::Popup);
            if rtypes.is_empty() {
                return None;
            }
        }
    }
    Some(rule)
}

#[no_mangle]
pub extern "C" fn manga_adblock_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn manga_adblock_free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        unsafe {
            let slice_ptr = ptr::slice_from_raw_parts_mut(ptr, len);
            let _ = Box::from_raw(slice_ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn manga_adblock_init_from_lists(combined_lists_utf8: *const c_char) -> i32 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(combined) = cstr_to_str(combined_lists_utf8) else {
            return 0;
        };
        let state = build_state_from_lists(combined);
        let Ok(mut guard) = ENGINE_STATE.write() else {
            return 0;
        };
        *guard = Some(state);
        1
    }));
    res.unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn manga_adblock_load_dat(data: *const u8, len: usize) -> i32 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if data.is_null() || len < 16 {
            return 0;
        }
        let bytes = unsafe { std::slice::from_raw_parts(data, len) };

        let state = if bytes.starts_with(DAT_MAGIC) && bytes.len() >= 8 + 8 + 8 {
            let main_len = u64::from_le_bytes(bytes[8..16].try_into().unwrap()) as usize;
            let popup_len_off = 16usize.saturating_add(main_len);
            if popup_len_off.saturating_add(8) > bytes.len() {
                return 0;
            }
            let popup_len =
                u64::from_le_bytes(bytes[popup_len_off..popup_len_off + 8].try_into().unwrap())
                    as usize;
            let end_off = popup_len_off + 8 + popup_len;
            if end_off != bytes.len() {
                return 0;
            }
            let main_slice = &bytes[16..16 + main_len];
            let popup_slice = &bytes[popup_len_off + 8..end_off];

            let mut engine = Engine::default();
            if engine.deserialize(main_slice).is_err() {
                return 0;
            }
            engine.use_resources(default_scriptlet_resources());

            let mut popup_engine = Engine::default();
            if popup_len > 0 && popup_engine.deserialize(popup_slice).is_err() {
                return 0;
            }
            AdblockState {
                engine,
                popup_engine,
            }
        } else {
            let mut engine = Engine::default();
            if engine.deserialize(bytes).is_err() {
                return 0;
            }
            engine.use_resources(default_scriptlet_resources());
            AdblockState {
                engine,
                popup_engine: Engine::default(),
            }
        };

        let Ok(mut guard) = ENGINE_STATE.write() else {
            return 0;
        };
        *guard = Some(state);
        1
    }));
    res.unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn manga_adblock_serialize_dat(out_len: *mut usize) -> *mut u8 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        if out_len.is_null() {
            return ptr::null_mut();
        }
        let Ok(guard) = ENGINE_STATE.read() else {
            return ptr::null_mut();
        };
        let Some(state) = guard.as_ref() else {
            return ptr::null_mut();
        };
        let main_bytes = state.engine.serialize();
        let popup_bytes = state.popup_engine.serialize();

        let mut blob = Vec::with_capacity(8 + 8 + main_bytes.len() + 8 + popup_bytes.len());
        blob.extend_from_slice(DAT_MAGIC);
        blob.extend_from_slice(&(main_bytes.len() as u64).to_le_bytes());
        blob.extend_from_slice(&main_bytes);
        blob.extend_from_slice(&(popup_bytes.len() as u64).to_le_bytes());
        blob.extend_from_slice(&popup_bytes);

        let boxed = blob.into_boxed_slice();
        let len = boxed.len();
        let raw_ptr = Box::into_raw(boxed) as *mut u8;
        unsafe {
            *out_len = len;
        }
        raw_ptr
    }));
    res.unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn manga_adblock_check_request(
    url: *const c_char,
    source_url: *const c_char,
    request_type: *const c_char,
) -> i32 {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(url_str) = cstr_to_str(url) else {
            return 0;
        };
        let src_str = cstr_to_str(source_url).unwrap_or("");
        let rtype = cstr_to_str(request_type).unwrap_or("other");

        let Ok(guard) = ENGINE_STATE.read() else {
            return 0;
        };
        let Some(state) = guard.as_ref() else {
            return 0;
        };

        if rtype.eq_ignore_ascii_case("popup") {
            if should_block_with_engine(&state.popup_engine, url_str, src_str, "document")
                || should_block_with_engine(&state.popup_engine, url_str, src_str, "other")
                || should_block_with_engine(&state.engine, url_str, src_str, "document")
                || should_block_with_engine(&state.engine, url_str, src_str, "other")
            {
                return 1;
            }
            return 0;
        }

        if rtype.eq_ignore_ascii_case("document") {
            if should_block_with_engine(&state.engine, url_str, src_str, "document") {
                return 1;
            }
            return 0;
        }

        if should_block_with_engine(&state.engine, url_str, src_str, rtype) {
            return 1;
        }
        0
    }));
    res.unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn manga_adblock_url_cosmetic_resources(url: *const c_char) -> *mut c_char {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(url_str) = cstr_to_str(url) else {
            return ptr::null_mut();
        };
        let Ok(guard) = ENGINE_STATE.read() else {
            return ptr::null_mut();
        };
        let Some(state) = guard.as_ref() else {
            return ptr::null_mut();
        };
        let cos = state.engine.url_cosmetic_resources(url_str);
        let mut hide_selectors: Vec<String> = cos.hide_selectors.into_iter().collect();
        hide_selectors.sort();

        let mut procedural_css: Vec<(String, String)> = Vec::new();
        for raw_json in cos.procedural_actions.iter() {
            if let Ok(parsed) = serde_json::from_str::<ProceduralOrActionFilter>(raw_json) {
                if let Some((sel, style)) = parsed.as_css() {
                    procedural_css.push((sel, style));
                }
            }
        }
        procedural_css.sort();

        let mut exceptions: Vec<String> = cos.exceptions.into_iter().collect();
        exceptions.sort();

        let payload = json!({
            "hide_selectors": hide_selectors,
            "procedural_css": procedural_css,
            "injected_script": cos.injected_script,
            "exceptions": exceptions,
            "generichide": cos.generichide,
        });
        match serde_json::to_string(&payload) {
            Ok(json) => str_to_c_char(json),
            Err(_) => ptr::null_mut(),
        }
    }));
    res.unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn manga_adblock_hidden_class_id_selectors(
    classes_json: *const c_char,
    ids_json: *const c_char,
    exceptions_json: *const c_char,
) -> *mut c_char {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let classes_str = cstr_to_str(classes_json).unwrap_or("[]");
        let ids_str = cstr_to_str(ids_json).unwrap_or("[]");
        let exceptions_str = cstr_to_str(exceptions_json).unwrap_or("[]");

        let classes: Vec<String> = serde_json::from_str(classes_str).unwrap_or_default();
        let ids: Vec<String> = serde_json::from_str(ids_str).unwrap_or_default();
        let exceptions_vec: Vec<String> = serde_json::from_str(exceptions_str).unwrap_or_default();
        let exceptions: HashSet<String> = exceptions_vec.into_iter().collect();

        let Ok(guard) = ENGINE_STATE.read() else {
            return str_to_c_char("[]".to_string());
        };
        let Some(state) = guard.as_ref() else {
            return str_to_c_char("[]".to_string());
        };

        let hidden = state
            .engine
            .hidden_class_id_selectors(&classes, &ids, &exceptions);
        match serde_json::to_string(&hidden) {
            Ok(json) => str_to_c_char(json),
            Err(_) => str_to_c_char("[]".to_string()),
        }
    }));
    res.unwrap_or_else(|_| str_to_c_char("[]".to_string()))
}

#[no_mangle]
pub extern "C" fn manga_adblock_convert_to_content_blocking(
    list_utf8: *const c_char,
    max_rules_per_chunk: i32,
) -> *mut c_char {
    let res = catch_unwind(AssertUnwindSafe(|| {
        let Some(list_text) = cstr_to_str(list_utf8) else {
            return str_to_c_char("[]".to_string());
        };
        let mut set = FilterSet::new(true);
        set.add_filter_list(list_text.to_string(), ParseOptions::default());
        let Ok((cb_rules, _)) = set.into_content_blocking() else {
            return str_to_c_char("[]".to_string());
        };

        let mut normal_rules: Vec<CbRule> = Vec::new();
        let mut ignore_rules: Vec<CbRule> = Vec::new();
        for rule in cb_rules {
            let Some(clean) = sanitize_cb_rule(rule) else {
                continue;
            };
            if matches!(clean.action.typ, CbType::CssDisplayNone) {
                continue;
            }
            if matches!(clean.action.typ, CbType::IgnorePreviousRules) {
                ignore_rules.push(clean);
            } else {
                normal_rules.push(clean);
            }
        }

        if normal_rules.is_empty() {
            return str_to_c_char("[]".to_string());
        }

        let max_total_per_shard = 45_000usize;
        let requested_chunk = if max_rules_per_chunk <= 0 {
            35_000usize
        } else {
            (max_rules_per_chunk as usize).clamp(500, 40_000)
        };

        // Always keep `ignore-previous-rules` within the safe ceiling so WebKit stays fast.
        let max_exceptions_kept = 9_500usize;
        if ignore_rules.len() > max_exceptions_kept {
            // Keep tail first (which includes `ignore_previous_fp_documents()` added last by adblock-rust).
            let start = ignore_rules.len() - max_exceptions_kept;
            ignore_rules = ignore_rules.split_off(start);
        }

        let normal_chunk_cap = requested_chunk.min(max_total_per_shard.saturating_sub(ignore_rules.len()).max(500));
        let mut shards: Vec<String> = Vec::new();

        for chunk in normal_rules.chunks(normal_chunk_cap) {
            let mut shard_rules = Vec::with_capacity(chunk.len() + ignore_rules.len());
            shard_rules.extend_from_slice(chunk);
            shard_rules.extend_from_slice(&ignore_rules);
            if let Ok(shard_json) = serde_json::to_string(&shard_rules) {
                shards.push(shard_json);
            }
        }

        match serde_json::to_string(&shards) {
            Ok(out_json) => str_to_c_char(out_json),
            Err(_) => str_to_c_char("[]".to_string()),
        }
    }));
    res.unwrap_or_else(|_| str_to_c_char("[]".to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::sync::Mutex;

    // All FFI tests share global `ENGINE_STATE`; serialize them under parallel `cargo test`.
    static ENGINE_TEST_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn test_abpvn_network_popup_cosmetic_scriptlet_and_dat_roundtrip() {
        let _guard = ENGINE_TEST_LOCK.lock().unwrap();
        let sample_rules = r#"
! Title: ABPVN Test Rules
||popads.net^$third-party
||hqq.to^$popup
||shp.ee^$third-party
@@||cdn.nettruyen.com^$image
nettruyen.com##.ads-banner-top
nettruyen.com##.sticky-bet:style(opacity: 0 !important;)
nettruyen.com##+js(aopr, openAdModal)
nettruyen.com##+js(acs, document.createElement, popunder)
nettruyen.com##+js(aeld, click, popunder)
nettruyen.com##+js(set, isVip, true)
###BannerAdGlobal
"#;
        let c_rules = CString::new(sample_rules).unwrap();
        assert_eq!(manga_adblock_init_from_lists(c_rules.as_ptr()), 1);

        let pop_url = CString::new("https://popads.net/pop.js").unwrap();
        let src_url = CString::new("https://nettruyen.com/truyen-tranh/abc").unwrap();
        let popup_type = CString::new("popup").unwrap();
        assert_eq!(
            manga_adblock_check_request(pop_url.as_ptr(), src_url.as_ptr(), popup_type.as_ptr()),
            1
        );

        let hqq_url = CString::new("https://hqq.to/e/xyz").unwrap();
        assert_eq!(
            manga_adblock_check_request(hqq_url.as_ptr(), src_url.as_ptr(), popup_type.as_ptr()),
            1
        );

        let shp_url = CString::new("https://shp.ee/redirect123").unwrap();
        assert_eq!(
            manga_adblock_check_request(shp_url.as_ptr(), src_url.as_ptr(), popup_type.as_ptr()),
            1
        );

        // Normal manga chapter image must be allowed.
        let chapter_img = CString::new("https://cdn.nettruyen.com/data/001.jpg").unwrap();
        let img_type = CString::new("image").unwrap();
        assert_eq!(
            manga_adblock_check_request(chapter_img.as_ptr(), src_url.as_ptr(), img_type.as_ptr()),
            0
        );

        // Normal page visit itself must be allowed.
        let doc_type = CString::new("document").unwrap();
        assert_eq!(
            manga_adblock_check_request(src_url.as_ptr(), src_url.as_ptr(), doc_type.as_ptr()),
            0
        );

        // Cosmetic + scriptlet injection lookup.
        let cos_ptr = manga_adblock_url_cosmetic_resources(src_url.as_ptr());
        assert!(!cos_ptr.is_null());
        let cos_json = unsafe { CStr::from_ptr(cos_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cos_ptr);

        assert!(cos_json.contains(".ads-banner-top"), "cosmetic json: {cos_json}");
        assert!(cos_json.contains("sticky-bet"), "procedural json: {cos_json}");
        assert!(cos_json.contains("abortOnPropertyRead"), "aopr scriptlet missing: {cos_json}");
        assert!(cos_json.contains("abortCurrentScript"), "acs scriptlet missing: {cos_json}");
        assert!(cos_json.contains("addEventListenerDefuser"), "aeld scriptlet missing: {cos_json}");
        assert!(cos_json.contains("setConstant"), "set scriptlet missing: {cos_json}");

        // Generic hidden_class_id_selectors.
        let cls_c = CString::new("[]").unwrap();
        let ids_c = CString::new("[\"BannerAdGlobal\"]").unwrap();
        let exc_c = CString::new("[]").unwrap();
        let hid_ptr = manga_adblock_hidden_class_id_selectors(cls_c.as_ptr(), ids_c.as_ptr(), exc_c.as_ptr());
        let hid_json = unsafe { CStr::from_ptr(hid_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(hid_ptr);
        assert!(hid_json.contains("#BannerAdGlobal"), "hidden selectors: {hid_json}");

        // Serialize -> Deserialize DAT round-trip.
        let mut dat_len: usize = 0;
        let dat_ptr = manga_adblock_serialize_dat(&mut dat_len);
        assert!(!dat_ptr.is_null() && dat_len > 32);

        let empty_c = CString::new("").unwrap();
        assert_eq!(manga_adblock_init_from_lists(empty_c.as_ptr()), 1);
        assert_eq!(
            manga_adblock_check_request(hqq_url.as_ptr(), src_url.as_ptr(), popup_type.as_ptr()),
            0
        );

        assert_eq!(manga_adblock_load_dat(dat_ptr, dat_len), 1);
        manga_adblock_free_bytes(dat_ptr, dat_len);

        assert_eq!(
            manga_adblock_check_request(hqq_url.as_ptr(), src_url.as_ptr(), popup_type.as_ptr()),
            1
        );
        let cos_after_ptr = manga_adblock_url_cosmetic_resources(src_url.as_ptr());
        let cos_after = unsafe { CStr::from_ptr(cos_after_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cos_after_ptr);
        assert!(cos_after.contains("abortOnPropertyRead"));

        // Content Blocking JSON shard conversion.
        let cb_ptr = manga_adblock_convert_to_content_blocking(c_rules.as_ptr(), 35_000);
        let cb_outer = unsafe { CStr::from_ptr(cb_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cb_ptr);
        let shards: Vec<String> = serde_json::from_str(&cb_outer).unwrap();
        assert!(!shards.is_empty());
        assert!(shards[0].is_ascii());
        assert!(shards[0].contains("popads"));
    }

    #[test]
    fn test_rawkuma_rules_and_chained_acs_scriptlets() {
        let _guard = ENGINE_TEST_LOCK.lock().unwrap();
        let rules = r#"
.com/bn.js$3p
||detoxifylagoonsnugness.com^
rawkuma.net##+js(abort-current-script, document.createElement, DOMTokenList:)
rawkuma.net##+js(abort-current-script, document.createElement, break;case $.)
rawkuma.net##+js(abort-current-script, WebAssembly, atob)
rawkuma.net##+js(prevent-fetch, /ads/)
rawkuma.net##+js(rmnt, script, WebAssembly)
"#;
        let c_rules = CString::new(rules).unwrap();
        assert_eq!(manga_adblock_init_from_lists(c_rules.as_ptr()), 1);

        let src = CString::new("https://rawkuma.net/manga/test/chapter-1/").unwrap();
        let bn1 = CString::new("https://detoxifylagoonsnugness.com/bn.js").unwrap();
        let bn2 = CString::new("https://randomdga.com/bn.js").unwrap();
        let script_type = CString::new("script").unwrap();

        assert_eq!(manga_adblock_check_request(bn1.as_ptr(), src.as_ptr(), script_type.as_ptr()), 1);
        assert_eq!(manga_adblock_check_request(bn2.as_ptr(), src.as_ptr(), script_type.as_ptr()), 1);

        let cos_ptr = manga_adblock_url_cosmetic_resources(src.as_ptr());
        assert!(!cos_ptr.is_null());
        let cos_json = unsafe { CStr::from_ptr(cos_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cos_ptr);

        assert!(cos_json.contains("abortCurrentScript"), "missing abortCurrentScript: {cos_json}");
        assert!(cos_json.contains("DOMTokenList:"), "missing DOMTokenList invocation: {cos_json}");
        assert!(cos_json.contains("break;case $."), "missing second chained acs invocation: {cos_json}");
        assert!(cos_json.contains("WebAssembly"), "missing WebAssembly acs invocation: {cos_json}");
        assert!(cos_json.contains("noFetchIf"), "missing prevent-fetch alias: {cos_json}");
        assert!(cos_json.contains("removeNodeText"), "missing rmnt alias: {cos_json}");
        assert!(cos_json.contains("__ttAcsHooks_"), "missing chained hook array: {cos_json}");
    }

    #[test]
    fn test_content_blocking_skips_css_and_scriptlets_use_proxy() {
        let _guard = ENGINE_TEST_LOCK.lock().unwrap();
        let rules = r#"
||popads.net^$third-party
@@||cdn.example.com^$image
example.com##.ads-banner-top
###BannerAdGlobal
comix.to##+js(no-setInterval-if, /\+3e4>/, 3000)
comix.to##+js(no-setTimeout-if, popup, 500)
comix.to##+js(addEventListener-defuser, click, openAd)
comix.to##+js(no-window-open-if)
"#;
        let c_rules = CString::new(rules).unwrap();
        let cb_ptr = manga_adblock_convert_to_content_blocking(c_rules.as_ptr(), 35_000);
        let cb_outer = unsafe { CStr::from_ptr(cb_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cb_ptr);

        let shards: Vec<String> = serde_json::from_str(&cb_outer).unwrap();
        assert_eq!(shards.len(), 1);
        let entries: Vec<serde_json::Value> = serde_json::from_str(&shards[0]).unwrap();
        let types: Vec<String> = entries
            .iter()
            .filter_map(|v| v["action"]["type"].as_str().map(str::to_string))
            .collect();
        assert!(types.contains(&"block".to_string()), "expected block rule in: {types:?}");
        assert!(types.contains(&"ignore-previous-rules".to_string()), "expected ignore-previous-rules in: {types:?}");
        assert!(!types.contains(&"css-display-none".to_string()), "css-display-none must be omitted: {types:?}");

        assert_eq!(manga_adblock_init_from_lists(c_rules.as_ptr()), 1);
        let comix = CString::new("https://comix.to/").unwrap();
        let cos_ptr = manga_adblock_url_cosmetic_resources(comix.as_ptr());
        let cos_json = unsafe { CStr::from_ptr(cos_ptr) }.to_str().unwrap().to_string();
        manga_adblock_free_string(cos_ptr);

        for snippet in ["new Proxy(orig", "Reflect.apply(target"] {
            assert!(cos_json.contains(snippet), "missing {snippet} in {cos_json}");
        }
        assert!(cos_json.contains("noSetIntervalIf"));
        assert!(cos_json.contains("noSetTimeoutIf"));
        assert!(cos_json.contains("addEventListenerDefuser"));
        assert!(cos_json.contains("noWindowOpenIf"));
    }
}
