# playlist-admin MCP Server

讓 AI（透過 MCP）直接調用桌面版 playlist-admin 的能力：播放控制、音樂庫查詢、歌詞、Podcast 訂閱搜尋、管線啟動/狀態、CLI 狀態與健康檢查、Podcast/課程 RAG 問答。

## 前提

- 先啟動桌面版 GUI，且在「設定 → 手機同步」開啟同步伺服器（控制伺服器 127.0.0.1:15488 與同步伺服器同生死）。
- Token 自動從資料目錄的 `data/config.json`（`sync_server_token`）讀取，不用另外設定；資料目錄預設 `~/Music/playlist-admin`，可用環境變數 `PA_BASE_PATH` 覆寫。

## OpenCode 設定

在 `opencode.json`（專案或全域）加入：

```jsonc
{
  "mcp": {
    "playlist-admin": {
      "type": "local",
      "command": ["playlist-admin-mcp"],
      "enabled": true
    }
  }
}
```

開發模式（在 repo 內執行）：`"command": ["node", "mcp/index.js"]`，並在該流程的 env 設 `PA_ROOT` 指向專案根目錄（或直接給 `PA_BASE_PATH`）。

## 工具一覽

| 工具 | 說明 |
|---|---|
| `now_playing` | 目前播放狀態 |
| `play` | 以查詢字串播放（本機優先，找不到走串流） |
| `play_playlist` | 播放指定歌單（可指定起始曲目） |
| `pause` / `resume` / `stop` | 暫停 / 繼續 / 停止 |
| `next_track` / `previous_track` | 上一首 / 下一首 |
| `seek` | 跳轉到指定秒數 |
| `set_volume` | 設定音量（0..1） |
| `get_queue` | 目前佇列 |
| `search_library` | 搜尋本機音樂庫與歌單名 |
| `list_playlists` | 全部歌單清單 |
| `get_lyrics` | 取得歌詞（同步/純文字） |
| `list_subscriptions` | Podcast 訂閱清單 |
| `search_podcasts` | 搜尋 Podcast 節目 |
| `pipeline_start` | 啟動音樂/Podcast 管線（非同步） |
| `pipeline_status` | 管線進度與日誌尾段 |
| `pipeline_cancel` | 取消管線 |
| `cli_status` | CLI 狀態摘要（引擎 exe） |
| `cli_doctor` | 音樂庫健康檢查 |
| `rag_query` | Podcast RAG 問答 |
| `study_query` | 課程 RAG 問答 |

## 安全模型

控制端點只綁 `127.0.0.1:15488`（loopback），不經隧道、不對區網開放，且帶與同步相同的 `x-sync-token` 驗證。MCP server 與 GUI 在同一台機器上執行即可。
