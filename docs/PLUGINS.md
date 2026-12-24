# JS 插件（插件沙盒 Phase B）

 playlist-admin 支援以 JavaScript 撰寫的來源插件，跑在獨立 isolate 的 QuickJS 沙盒裡。

## 安裝位置

```
<音樂庫根目錄>/plugins/<插件id>/
  plugin.json   # manifest（id 必須與資料夾同名）
  main.js       # 進入點（manifest.entry）
```

- Windows 預設根目錄：`C:\Users\<你>\Music\playlist-admin\plugins\`
- 放好之後在 設定 → 歌詞與管線 按「重新載入插件」，或重啟 App。
- 範例插件在 repo 的 `docs/plugins/sample-lyrics/`，整個資料夾複製到 plugins/ 即可試用。

## manifest（plugin.json）

| 欄位 | 必填 | 說明 |
|---|---|---|
| id | ✔ | 插件 id，必須與資料夾同名；也是「來源管理」的開關 id |
| name |  | 顯示名稱 |
| version |  | 版本字串 |
| api |  | 插件 API 版本，目前只支援 `1` |
| capability | ✔ | `lyrics`（歌詞來源）／`audioSource`（音源解析）／`metadata`（標籤補充） |
| entry |  | 進入點檔名，預設 `main.js` |
| allowedDomains | ✔ | 允許 fetch 的網域白名單（精確 host 或其子網域） |

## 沙盒安全模型

- 每個插件一個 **獨立 isolate**：插件 `while(true)` 掛死時看門狗直接擊殺該 isolate（初始化 8 秒／單次呼叫 40 秒），App 不受影響。
- 網路只開 `pa.fetch`，**Dart 端**強制核對 `allowedDomains`（插件繞不過）；僅允許 http(s)、回應上限 1 MB、單次 15 秒逾時。
- 沙盒內**不存在** `dart:io`、`process`、`require`、檔案系統、未封裝的 `fetch`／`XMLHttpRequest`。
- 插件可隨時在 設定 → 來源管理 或 `sources disable <id>` 停用（與內建來源同一套開關）。

## JS API

```js
pa.fetch(url, {headers?, timeoutMs?})   // Promise<{status, body}>，限白名單網域
pa.log(msg)                              // 寫 log
pa.registerLyricsProvider({              // 歌詞來源（capability: lyrics）
  id: 'my-source',
  priority: 50,                          // 越小越先試（LRCLib=10、Lyrics.ovh=30）
  fetch(artist, track, album, durationSec)
    // -> Promise<{syncedLyrics?, plainLyrics?, ...} | null>
})
pa.registerAudioSourceResolver({         // 音源解析（capability: audioSource）
  id: 'my-audio',
  priority: 50,
  resolve(query)                         // query = 「歌手 - 歌名」查詢字串
    // -> Promise<{url, headers?, ext?} | null>
})                                       // 呼叫時機：YouTube 直連失敗後、經電腦轉播之前
pa.registerMetadataProvider({            // 標籤補充（capability: metadata）
  id: 'my-meta',
  priority: 50,
  fetch(stem, title, artist)             // stem = 檔名（不含副檔名）
    // -> Promise<{title?, artist?, album?, year?} | null>
})                                       // 呼叫時機：Spotify cache 未命中後；只填空欄位
```

回 `null`（或沒有內容欄位／url 非 http(s)）＝找不到，自動交棒下一個來源。
所有能力都受「來源管理」開關（`sources disable <id>`）控制。
