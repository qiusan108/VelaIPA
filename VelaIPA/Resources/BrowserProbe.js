(function () {
  'use strict';
  if (window.__velaProbe) return;
  window.__velaProbe = true;
  var seen = new Set(), diagnosticSeen = new Set(), semanticCounts = Object.create(null), timer;
  var textLimit = 524288;
  function absoluteURL(raw) {
    if (typeof raw !== 'string' || raw.length > 16384) return null;
    try { return new URL(raw, document.baseURI).href; } catch (_) { return null; }
  }
  function diagnostic(stage, raw, details) {
    var absolute = absoluteURL(raw || '');
    if (!absolute || diagnosticSeen.size >= 512) return;
    var key = stage + '|' + absolute + '|' + (details && details.status || '');
    if (diagnosticSeen.has(key)) return;
    diagnosticSeen.add(key);
    var message = {
      event: 'diagnostic',
      stage: String(stage || '').slice(0, 40),
      url: absolute,
      method: String(details && details.method || '').slice(0, 16),
      status: String(details && details.status || '').slice(0, 8),
      contentType: String(details && details.contentType || '').split(';')[0].slice(0, 120),
      contentLength: String(details && details.contentLength || '').slice(0, 24)
    };
    try { window.webkit.messageHandlers.vela.postMessage(message); } catch (_) {}
  }
  function boolText(value) { return value ? 'yes' : 'no'; }
  function hasOwn(object, key) { return !!object && Object.prototype.hasOwnProperty.call(object, key); }
  function meaningful(raw) {
    if (raw === null || raw === undefined) return false;
    var text = String(raw).trim();
    if (!text || text === '""' || text === "''" || text === 'null' || text === 'undefined') return false;
    try { text = decodeURIComponent(text); } catch (_) {}
    try {
      var value = JSON.parse(text);
      if (value === null || value === undefined) return false;
      if (typeof value === 'string') return value.trim().length > 0;
      return true;
    } catch (_) {}
    return text.trim().length > 0;
  }
  function cookieHasValue(key) {
    try {
      var rows = String(document.cookie || '').split(';');
      for (var i = 0; i < rows.length; i++) {
        var row = rows[i].trim();
        var eq = row.indexOf('=');
        if (eq < 0) continue;
        var name = row.slice(0, eq).trim();
        try { name = decodeURIComponent(name); } catch (_) {}
        if (name === key) return meaningful(row.slice(eq + 1));
      }
    } catch (_) {}
    return false;
  }
  function localHasValue(key) {
    try { return meaningful(window.localStorage && window.localStorage.getItem(key)); } catch (_) { return false; }
  }
  function queryHasValue(key) {
    try {
      var params = new URLSearchParams(String(window.location && window.location.search || ''));
      return meaningful(params.get(key));
    } catch (_) { return false; }
  }
  function storageSnapshot(reason) {
    var message = {
      event: 'storage',
      reason: String(reason || '').slice(0, 32),
      cookieUDID: boolText(cookieHasValue('UDID')),
      cookieUDIDV3: boolText(cookieHasValue('UDIDV3')),
      localUDID: boolText(localHasValue('UDID')),
      localUDIDV3: boolText(localHasValue('UDIDV3')),
      queryUDID: boolText(queryHasValue('UDID')),
      queryUDIDV3: boolText(queryHasValue('UDIDV3'))
    };
    try { window.webkit.messageHandlers.vela.postMessage(message); } catch (_) {}
  }
  function scalar(value) {
    if (typeof value === 'number' && Number.isFinite(value)) return String(value);
    if (typeof value === 'boolean') return value ? 'true' : 'false';
    if (typeof value === 'string' && /^[A-Za-z0-9_.:-]{1,24}$/.test(value)) return value;
    return '';
  }
  function semanticState(text, responseURL) {
    var root;
    try { root = JSON.parse(text); } catch (_) { return; }
    if (!root || typeof root !== 'object') return;
    var url = absoluteURL(responseURL || '');
    if (!url) return;
    var pathname = '';
    try { pathname = new URL(url).pathname; } catch (_) {}
    if (!/^\/api\/(?:device\/(?:install(?:\/query)?|mdm_download)|ipa\/plistInfo\/|app\/AppDataInfo\/)/.test(pathname)) return;
    var objects = [root, root.data, root.data && root.data.data].filter(function (x) { return x && typeof x === 'object' && !Array.isArray(x); });
    var data = objects[objects.length - 1] || root;
    function present(keys) {
      return objects.some(function (obj) {
        return keys.some(function (key) {
          if (!hasOwn(obj, key)) return false;
          var value = obj[key];
          return value !== null && value !== undefined && value !== '';
        });
      });
    }
    function firstScalar(keys) {
      for (var i = objects.length - 1; i >= 0; i--) {
        for (var j = 0; j < keys.length; j++) {
          if (hasOwn(objects[i], keys[j])) {
            var value = scalar(objects[i][keys[j]]);
            if (value) return value;
          }
        }
      }
      return '';
    }
    var message = {
      event: 'semantic',
      url: url,
      endpoint: pathname.slice(0, 160),
      code: firstScalar(['code']),
      dataStatus: firstScalar(['status']),
      signType: firstScalar(['signType']),
      downloadType: firstScalar(['downloadType']),
      hasUDID: boolText(present(['udid', 'UDID', 'udidV3', 'UDIDV3'])),
      hasMobileConfig: boolText(present(['mobileConfig'])),
      hasPlist: boolText(present(['plistFullPath', 'manifestURL'])),
      hasIPA: boolText(present(['ipaURL', 'ipaPath']))
    };
    var key = [message.endpoint, message.code, message.dataStatus, message.signType, message.downloadType,
      message.hasUDID, message.hasMobileConfig, message.hasPlist, message.hasIPA].join('|');
    var repeat = (semanticCounts[key] || 0) + 1;
    semanticCounts[key] = repeat;
    message.repeat = String(repeat);
    if ([1, 2, 3, 5, 10, 20, 29].indexOf(repeat) >= 0) {
      try { window.webkit.messageHandlers.vela.postMessage(message); } catch (_) {}
    }
    storageSnapshot('api-response');
  }
  function emit(raw, source, forced) {
    var absolute = absoluteURL(raw);
    var schemeOK = absolute && /^(?:https?|itms-services):/i.test(absolute);
    if (!schemeOK || (!forced && !window.VelaLinkScanner.kind(absolute)) || seen.has(absolute) || seen.size >= 256) return;
    seen.add(absolute);
    window.webkit.messageHandlers.vela.postMessage({url: absolute, source: source});
  }
  function inspectStructured(text) {
    var root;
    try { root = JSON.parse(text); } catch (_) { return; }
    var count = 0;
    function walk(value, depth) {
      if (depth > 8 || count >= 128 || value === null || typeof value !== 'object') return;
      Object.keys(value).forEach(function (key) {
        if (count >= 128) return;
        count++;
        var child = value[key];
        if (typeof child === 'string' && /^(?:plistFullPath|manifestURL|ipaURL|ipaPath)$/i.test(key)) {
          emit(child, /plist|manifest/i.test(key) ? '接口清单' : '接口安装包', true);
        } else if (child && typeof child === 'object') {
          walk(child, depth + 1);
        }
      });
    }
    walk(root, 0);
  }
  function inspect(text, source, responseURL) {
    window.VelaLinkScanner.scan(text).forEach(function (x) { emit(x.raw, source, false); });
    inspectStructured(text);
    if (responseURL) semanticState(text, responseURL);
  }
  function scanDOM() {
    if (!document.documentElement) return;
    inspect(document.documentElement.outerHTML.slice(0, 2097152), '页面内容', '');
  }
  function schedule() { clearTimeout(timer); timer = setTimeout(scanDOM, 300); }
  function textResponse(type) {
    return /json|text|xml|javascript|x-www-form-urlencoded/i.test(type || '');
  }
  function readStreamBounded(response) {
    if (!response.body || typeof response.body.getReader !== 'function' || typeof TextDecoder === 'undefined') return;
    var reader = response.body.getReader(), decoder = new TextDecoder('utf-8'), total = 0, chunks = [], stopped = false;
    function stop() {
      if (stopped) return;
      stopped = true;
      try { reader.cancel(); } catch (_) {}
    }
    function pump() {
      return reader.read().then(function (part) {
        if (part.done) {
          chunks.push(decoder.decode());
          inspect(chunks.join(''), '接口响应', response.url);
          return;
        }
        var value = part.value;
        var size = value && (value.byteLength || value.length) || 0;
        total += size;
        if (total > textLimit) { stop(); return; }
        chunks.push(decoder.decode(value, {stream: true}));
        return pump();
      }).catch(function () {});
    }
    pump();
  }
  function observeResponse(response, source) {
    var type = response.headers && response.headers.get ? (response.headers.get('content-type') || '') : '';
    var lengthRaw = response.headers && response.headers.get ? response.headers.get('content-length') : null;
    diagnostic(source + '-response', response.url, {
      status: response.status || '',
      contentType: type,
      contentLength: lengthRaw || 'unknown'
    });
    emit(response.url, '网页请求');
    if (!textResponse(type) || window.VelaLinkScanner.kind(response.url) === 'ipa') return;
    var length = lengthRaw === null || lengthRaw === '' ? null : Number(lengthRaw);
    if (length !== null) {
      if (!Number.isFinite(length) || length < 0 || length > textLimit) return;
      try {
        response.clone().text().then(function (text) {
          if (text.length <= textLimit) inspect(text, '接口响应', response.url);
        }).catch(function () {});
      } catch (_) {}
      return;
    }
    try { readStreamBounded(response.clone()); } catch (_) {}
  }
  document.addEventListener('click', function (event) {
    var a = event.target.closest && event.target.closest('a[href]');
    if (a) emit(a.href, '点击链接');
  }, true);
  new MutationObserver(schedule).observe(document, {subtree: true, childList: true, attributes: true});
  document.addEventListener('DOMContentLoaded', function () { scanDOM(); storageSnapshot('dom-ready'); });
  window.addEventListener('load', function () { scanDOM(); storageSnapshot('load'); });
  window.addEventListener('vela-rescan', function () { seen.clear(); scanDOM(); storageSnapshot('rescan'); });
  window.addEventListener('vela-diagnostic-snapshot', function () { storageSnapshot('manual'); });

  var originalFetch = window.fetch;
  if (originalFetch) window.fetch = function () {
    var args = arguments;
    var input = args[0], init = args[1] || {};
    var raw = typeof input === 'string' ? input : input && input.url;
    var method = init.method || input && input.method || 'GET';
    diagnostic('fetch-request', raw, {method: method});
    return originalFetch.apply(this, args).then(function (response) {
      observeResponse(response, 'fetch');
      return response;
    }, function (error) {
      diagnostic('fetch-error', raw, {method: method});
      throw error;
    });
  };

  var open = XMLHttpRequest.prototype.open;
  var send = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (method, url) {
    this.__velaMethod = method || 'GET';
    this.__velaURL = absoluteURL(String(url || ''));
    return open.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function () {
    diagnostic('xhr-request', this.__velaURL || '', {method: this.__velaMethod || 'GET'});
    this.addEventListener('error', function () {
      diagnostic('xhr-error', this.responseURL || this.__velaURL || '', {method: this.__velaMethod || 'GET', status: this.status || ''});
    });
    this.addEventListener('timeout', function () {
      diagnostic('xhr-timeout', this.responseURL || this.__velaURL || '', {method: this.__velaMethod || 'GET', status: this.status || ''});
    });
    this.addEventListener('abort', function () {
      diagnostic('xhr-abort', this.responseURL || this.__velaURL || '', {method: this.__velaMethod || 'GET', status: this.status || ''});
    });
    this.addEventListener('load', function () {
      var type = '';
      var length = '';
      try {
        type = this.getResponseHeader('content-type') || '';
        length = this.getResponseHeader('content-length') || 'unknown';
      } catch (_) {}
      diagnostic('xhr-response', this.responseURL || this.__velaURL || '', {
        method: this.__velaMethod || 'GET',
        status: this.status || '',
        contentType: type,
        contentLength: length
      });
      emit(this.responseURL, '网页请求');
      try {
        if ((this.responseType === '' || this.responseType === 'text') && this.responseText.length <= textLimit)
          inspect(this.responseText, '接口响应', this.responseURL || this.__velaURL || '');
      } catch (_) {}
    });
    return send.apply(this, arguments);
  };

  if (typeof PerformanceObserver !== 'undefined') {
    try {
      new PerformanceObserver(function (list) {
        list.getEntries().forEach(function (entry) {
          diagnostic('resource', entry.name, {method: entry.initiatorType || ''});
        });
      }).observe({entryTypes: ['resource']});
    } catch (_) {}
  }
  scanDOM();
  storageSnapshot('initial');
})();

