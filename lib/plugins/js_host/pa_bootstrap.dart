/// 注入每個 JS 插件的 bootstrap：定義 pa.* 能力介面與訊息路由。
///
/// 設計要點：
/// - 只暴露 pa.fetch（白名單強制在 Dart 端）、pa.log、三種 register*。
/// - Dart→JS 一律走 `__paDeliver(<json 字串字面值>)`（雙引號字面值，單引號安全）。
/// - 插件拿不到 dart:io／process／require／XMLHttpRequest／fetch（xhr:false）。
const String paBootstrapJs = r'''
var __PA = { pending: {}, reqSeq: 0, providers: { lyrics: [], audioSource: [], metadata: [] } };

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
  // 歌詞來源：def = { id, priority, fetch(artist, track, album, durationSec) -> Promise<result|null> }
  registerLyricsProvider: function (def) {
    __paRegister('lyrics', def, function (d) { return typeof d.fetch === 'function'; });
    return true;
  },
  // 音源解析：def = { id, priority, resolve(query) -> Promise<{url, headers?, ext?}|null> }
  registerAudioSourceResolver: function (def) {
    __paRegister('audioSource', def, function (d) { return typeof d.resolve === 'function'; });
    return true;
  },
  // 標籤補充：def = { id, priority, fetch(stem, title, artist) -> Promise<{title?, artist?, album?, year?}|null> }
  registerMetadataProvider: function (def) {
    __paRegister('metadata', def, function (d) { return typeof d.fetch === 'function'; });
    return true;
  }
};

function __paRegister(kind, def, validFn) {
  if (!def || !validFn(def)) { throw new Error('register 需要對應的處理函式'); }
  var id = String(def.id || 'js-plugin');
  var list = __PA.providers[kind];
  for (var i = 0; i < list.length; i++) { if (list[i].id === id) { throw new Error('id 重複註冊: ' + id); } }
  def.id = id;
  def.priority = Number(def.priority) || 50;
  list.push(def);
  list.sort(function (a, b) { return a.priority - b.priority; });
}

// 沙盒 Dart 依 kind 呼叫對應處理函式；結果經 PA_CALL_DONE 回傳。
function __paInvoke(callId, kind, argsJson) {
  var args = JSON.parse(argsJson);
  var list = __PA.providers[kind] || [];
  if (list.length === 0) {
    sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: false, error: '未註冊 provider' }));
    return;
  }
  var def = list[0]; // priority 最小者
  Promise.resolve()
    .then(function () {
      if (kind === 'lyrics') {
        return def.fetch(args.artist, args.track, args.album, args.durationSec);
      }
      if (kind === 'audioSource') {
        return def.resolve(args.query);
      }
      return def.fetch(args.stem, args.title, args.artist);
    })
    .then(function (result) {
      var clean = (result && typeof result === 'object') ? result : null;
      if (kind === 'lyrics' && clean &&
          typeof clean.syncedLyrics !== 'string' && typeof clean.plainLyrics !== 'string') {
        clean = null; // 沒有歌詞內容視同找不到
      }
      if (kind === 'audioSource' && clean) {
        var u = typeof clean.url === 'string' ? clean.url.trim() : '';
        if (u.length < 8 || u.indexOf('http://') !== 0 && u.indexOf('https://') !== 0) {
          clean = null; // url 缺失或非 http(s) 視同找不到
        }
      }
      sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: true, value: clean }));
    })
    .catch(function (e) {
      sendMessage('PA_CALL_DONE', JSON.stringify({ callId: callId, ok: false, error: String(e && e.message ? e.message : e) }));
    });
}
''';
