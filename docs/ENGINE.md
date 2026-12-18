# 引擎架構（前後端分離）

像 OpenCode 那樣：**一個狀態持有者（引擎），多個客戶端（GUI、CLI、TUI、MCP）**。
CLI 啟動的管線在 GUI 看得到，GUI 播放的歌 CLI 查得到。

```
┌────────────── 引擎（唯一狀態持有者）──────────────┐
│  ControlApi：管線執行／播放器／日誌環形緩衝        │
│  HTTP 127.0.0.1:15488（loopback-only，不經隧道）   │
└──────┬─────────────┬─────────────┬───────────────┘
     GUI          CLI/TUI        MCP (mcp/index.js)
```

## 誰是擁有者

- `playlist-admin engine`：常駐引擎（GUI 關閉時也能持有）。
- GUI 開啟「設定 → 手機同步」時，同步伺服器會內建一個控制伺服器（同一份 ControlApi）。
- 兩者同時存在時，先啟動者佔用 15488，另一個自動 +1（15489…）。
- 客戶端一律從 15488 起依序探測，找到第一個就用它。

## 客戶端行為

| 客戶端 | 行為 |
|---|---|
| CLI `pipeline` / `podcast` | 探測到控制伺服器就轉發並增量串流日誌；`--local` 強制本機執行 |
| CLI `play` | 有伺服器就交給它播放（同一個播放器）；沒有才在本行程播 |
| CLI `status` | 本機資訊 + 控制端點的即時播放/管線狀態 |
| TUI | 走同一批 CLI 命令，因此自動同步 |
| GUI 管線頁 | 探測到「外部引擎」（非自己的控制伺服器）時轉發執行、同步日誌/進度、取消轉發 |
| MCP | 所有工具都打這組端點 |

## 端點（皆需 `x-sync-token`，Token 在 `data/config.json` 的 `sync_server_token`）

| 端點 | 說明 |
|---|---|
| `GET /control/state` | 播放器狀態（曲名/歌手/進度/音量/佇列） |
| `POST /control/play` `{query}` | 播放（本機優先，找不到走串流） |
| `POST /control/play-playlist` `{name,index}` | 播放歌單 |
| `POST /control/pause|resume|stop|next|previous` | 播放控制 |
| `POST /control/seek` `{positionSec}` / `POST /control/volume` `{value}` | 跳轉／音量 |
| `GET /control/queue` | 目前佇列 |
| `GET /control/search?q=` | 搜尋音樂庫與歌單名 |
| `GET /control/lyrics?title=&artist=` | 歌詞 |
| `GET /control/podcasts` / `GET /control/podcasts/search?q=` | 訂閱／搜尋節目 |
| `POST /control/pipeline/start` `{target: music|podcast}` | 啟動管線（非同步） |
| `GET /control/pipeline/status[?from=N]` | 狀態、進度、日誌（`from` 增量讀取，回 `logStart`/`logTotal`） |
| `POST /control/pipeline/cancel` | 取消管線 |

## 已知限制

- 引擎的播放器沒有 System Media Transport Controls（無視窗模式沒有 SMTC 通道；已防護不崩潰）。
- GUI 播放器是 GUI 行程自己的實例：GUI 開著時 CLI `play` 會轉發給 GUI 的控制伺服器，因此聽到的是 GUI 的播放器；引擎在 GUI 關閉時才是唯一播放者。
- 手機同步仍只服務 GUI 的同步伺服器（引擎不提供檔案同步）。
