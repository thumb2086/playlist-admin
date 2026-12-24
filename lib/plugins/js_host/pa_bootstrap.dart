/// 注入每個 JS 插件的 bootstrap：定義 pa.* 能力介面與訊息路由。
///
/// 設計要點：
/// - 只暴露 pa.fetch（白名單強制在 Dart 端）、pa.log、pa.registerLyricsProvider。
/// - Dart→JS 一律走 `__paDeliver(<json 字串字面值>)`（雙引號字面值，單引號安全）。
/// - 插件拿不到 dart:io／process／require／XMLHttpRequest／fetch（xhr:false）。
const String paBootstrapJs = r'''
var __PA = { pending: {}, reqSeq: 0, providers: {}, providerOrder: [] };

// Dart→JS 投遞（沙盒 Dart 用 __paDeliver(...) 呼叫；避免 rt.sendMessage 的單引號插值問題）
function __paDeliver(jsonStr) {
  var m = JSON.parse(jsonStr);
  if (m.ch === 'fetch_res') {
    var p = __PA.pending[m.reqId];
    if (p) { delete __PA.pending[m.reqId]; if (m.ok) { p.resolve(m.value); } else { p.reject(new Error(m.error || 'fetch failed')); } }
  }
}

var pa = {
  version: 1,
  log: function (msg) {
    sendMessage('PA_LOG', JSON.stringify({ msg: String(msg) }));
    return undefined;
  },
  // 白名單 fetch：Dart 端核對 allowedDomains 後才發 HTTP。
  fetch: function (url, opts) {
    opts = opts || {};
    return new Promise(function (resolve, reject) {
      var reqId = 'r' + (++__PA.reqSeq);
      __PA.pending[reqId] = { resolve: resolve, reject: reject };
      var headers = {};
      if (opts.headers) { for (var k in opts.headers) { headers[k] = String(opts.headers[k]); } }
      sendMessage('PA_FETCH', JSON.stringify({
        reqId: reqId, url: String(url), headers: headers, timeoutMs: opts.timeoutMs || 0
      }));
    });
  },
  // 註冊歌詞來源：def = { id, priority, fetch(artist, track, album, durationSec) -> Promise<result|null> }
  registerLyricsProvider: function (def) {
    if (!def || typeof def.fetch !== 'function') { throw new Error('registerLyricsProvider 需要 fetch 函式'); }
    var id = String(def.id || 'js-plugin');
    if (__PA.providers[id]) { throw new Error('id 重複註冊: ' + id); }
    __PA.providers[id] = def;
    __PA.providerOrder.push(id);
    return true;
  }
};

// 沙盒 Dart 呼叫已註冊 provider 的 fetch；結果經 PA_CALL_DONE 回傳。
function __paInvoke(callId, argsJson) {
  var args = JSON.parse(argsJson);
  var id = __PA.providerOrder[0];
  var def = __PA.providers[id];
  if (!def) {
    sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: false, error: '未註冊 provider' }));
    return;
  }
  Promise.resolve()
    .then(function () {
      return def.fetch(args.artist, args.track, args.album, args.durationSec);
    })
    .then(function (result) {
      var clean = (result && typeof result === 'object') ? result : null;
      if (clean && typeof clean.syncedLyrics !== 'string' && typeof clean.plainLyrics !== 'string') {
        clean = null; // 沒有歌詞內容視同找不到
      }
      sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: true, value: clean }));
    })
    .catch(function (e) {
      sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: false, error: String(e && e.message ? e.message : e) }));
    });
}
''';
