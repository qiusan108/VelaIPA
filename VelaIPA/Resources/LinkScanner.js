/* Shared by JavaScriptCore, WKWebView, and the Node regression suite.
 * This scans text only. Page scripts are never evaluated by this parser. */
(function (root) {
  'use strict';
  function unescapeText(value) {
    return String(value).replace(/\\\//g, '/').replace(/\\u([0-9a-f]{4})/gi,
      function (_, h) { return String.fromCharCode(parseInt(h, 16)); })
      .replace(/&amp;/gi, '&').replace(/&quot;/gi, '"').replace(/&apos;|&#39;/gi, "'")
      .replace(/&#x([0-9a-f]+);/gi, function (_, h) { return String.fromCharCode(parseInt(h, 16)); })
      .replace(/&#([0-9]+);/g, function (_, n) { return String.fromCharCode(parseInt(n, 10)); });
  }
  function kind(value) {
    if (/^itms-services:\/\//i.test(value)) return 'install';
    if (/^https?:\/\/testflight\.apple\.com\/join\//i.test(value)) return 'testflight';
    if (/\.ipa(?:[?#]|$)/i.test(value)) return 'ipa';
    if (/\.plist(?:[?#]|$)/i.test(value)) return 'manifest';
    return null;
  }
  function scan(text) {
    var source = unescapeText(String(text).slice(0, 2097152));
    var found = [], seen = Object.create(null), match;
    function add(raw) {
      var k = kind(raw);
      if (k && !seen[raw] && found.length < 128) {
        seen[raw] = true; found.push({raw: raw, kind: k});
      }
    }
    // Absolute URLs and install URLs, preserving signed query strings verbatim.
    var absolute = /(?:itms-services|https?):\/\/[^\s<>"'`\\]+/gi;
    while ((match = absolute.exec(source))) add(match[0]);
    // Relative paths in HTML attributes or quoted JS/JSON strings.
    var quoted = /["']([^"'<>\s]+)["']/g;
    while ((match = quoted.exec(source))) add(match[1]);
    if (!/[\s<>"']/.test(source)) add(source);
    return found;
  }
  root.VelaLinkScanner = {scan: scan, kind: kind, unescapeText: unescapeText};
  if (typeof module !== 'undefined' && module.exports) module.exports = root.VelaLinkScanner;
})(typeof globalThis !== 'undefined' ? globalThis : this);

