# playlist-admin ↔ Spotube 功能補足計畫（v2.17+）

> 本計畫以 Spotube v6 beta 的功能矩陣為對照，對齊到本 app 的「Sync + Pipeline 工具」定位，
> 並區分**歌詞 provider／音源插件**、**本機 GUI 播放器**、**行動端**、**桌面系統整合**四大軸線。
>
> 先前已完成：Lyrics Provider 層（v2.16.0）、Spotify PKCE OAuth（v2.17.0-alpha.1）。
>
> 2026-12-25 對齊：v2.18.10–v2.18.28 已出貨 19 版（托盤熱鍵、離線防護、JSPF、智慧過渡、安全加固、收藏下載、佇列持久化續播、搜尋歷史、智慧歌單、CLI 硬化、關閉收尾、Scrobble、佇列排序、播放歷史修復），狀態見矩陣各列「狀態」欄，逐版對照見 §2.5。
>
> ---
>
> ## §1 現況盤點（本 app 已具備）
>
> - GUI (Flutter, Windows primarily)：Home, Search, Jam, Library, Pipeline, Stats, Settings, PlaylistDetail, AudioExtractor, Download, Lyrics, Sync
> - 音樂來源：YouTube via yt-dlp、Spotify metadata (GQL persisted)、RSS podcast pipeline
> - 播放：media_kit (Windows) / just_audio (mobile 已有 queue)
> - 同步：mobile sync server + desktop sync client
> - Pipeline：scrape/import/download/metadata/lyrics/LUFS/RAG, podcast transc ceiling
> - Jam relay：Cloudflare DO WebSocket
> - TUI：16+ screen 但 args ad-hoc
>
> ---
>
> ## §2 待補功能（Spotube parity）— 分級
>
> ### P0 (v2.17–v2.18, 6–8 weeks) — playback core & library sources
>
> | # | 項目 | 內容 | 依賴 | 狀態（2026-12-25 對齊） |
> |---|---|---|---|---|
> | P0-1 | Spotify OAuth Library Sync | 已有 PKCE service，下一步 library API + 匯入 | v2.17.0-alpha.1 | ✅ 已出貨（PKCE＝v2.17.0-alpha.1；library API＋匯入早於 v2.18.9 落地） |
> | P0-2 | Spotify Library Tab (Playlists/Liked Songs/Albums/Podcasts) | 前端 tab + m3u8 materialize | P0-1 | ✅ 已出貨（歌單／收藏分頁早於 v2.18.9；藝人分頁＋JSPF 匯入匯出 v2.18.12；收藏接下載佇列 v2.18.15） |
> | P0-3 | Playable stream resolver 抽象 | `AudioSourceProvider` (yt-dlp/YT Music/Tidal) | v2.16 plugin layer pattern | 未出貨（維持 YouTube＋本機＋RSS 三源，見 §3） |
> | P0-4 | 播放列 UX 完善 | queue、shuffle、repeat(one/all)、crossfade、normalization (LUFS 已有) | — | ✅ 大部分已出貨（佇列持久化＋斷點續播 v2.18.16；佇列手動排序＋「播放下一首」 v2.18.27；crossfade v2.18.13＋智慧過渡 v2.18.20；shuffle／LUFS 既有；repeat 未做） |
> | P0-5 | Lyrics 時間同步頁 | 已有 lyrics_page，加 auto-scroll + sync-offset 調整 + 翻譯 ShowOnTop | — | 部分已出貨（行同步歌詞 v2.18.7 落地；auto-scroll／sync-offset 未做） |
> | P0-6 | 全域 hotkey + system tray (desktop) | Win32 MPRFd + tray icon + mini-player window | media_kit Win32 | ✅ v2.18.10 已出貨（系統托盤＋全域快捷鍵；v2.18.18 離開前 flush／熱鍵註冊失敗可見化／音訊裝置還原跡證；mini-player window 未做） |
> | P0-7 | Android background playback + notification | audio_service (just_audio) 已 partially; confirm service lifecycle | — | 未出貨（本輪無新進展） |
>
> ### P1 (v2.18–v2.20, 6–10 weeks) — discover/search/streaming ecosystem
>
> | # | 項目 | 內容 | 狀態（2026-12-25 對齊） |
> |---|---|---|---|
> | P1-1 | Browse/Home 面 | Spotify browseAll/hubs + featured/playlist cards（homepage feed） | 未出貨 |
> | P1-2 | Search autocomplete + filter | typed query, results grouped, recent history | ✅ v2.18.19 已出貨（最近搜尋 chips＋本地建議列＋`data/search_history.json` 上限 20；v2.18.21 修復手機線上搜尋死路） |
> | P1-3 | Genre/ mood browse | api genre seeds, category rails | 未出貨 |
> | P1-4 | Last.fm / ListenBrainz scrobbling | scrobble track, love/unlove; provider interface | ✅ v2.18.26 已出貨（Last.fm＋ListenBrainz token 偵測制、播滿一半或 4 分鐘計一次、離線緩衝 500 筆；love/unlove 未做） |
> | P1-5 | Liked songs bulk import | like → enqueue download | ✅ v2.18.15 已出貨（Spotify 收藏單軌＋全部批次加入下載佇列，同 query 自動去重） |
> | P1-6 | Blacklist / filter preferences | exclude artists/keywords/regions | 未出貨 |
> | P1-7 | Equalizer & audio settings | media_kit/exo eq, balance, ReplayGain | 部分已出貨（EQ 既有；音訊輸出裝置選擇 v2.18.13 補全：雙播放器同設＋config 持久化＋啟動還原；balance／ReplayGain 未做） |
> | P1-8 | Podcast browse + subscribe (Spotify show catalog search) | already search page; add subscribe button | 未出貨 |
> | P1-9 | Android Auto / Apple CarPlay | Android Auto media browser; requires ExoPlayer ↔ CarAudio API | 未出貨 |
> | P1-10 | Local stats & insights dashboard (extension) | stats_page 已有，加 top songs/artist/genre heatmap | 未出貨（stats_page 既有，本輪無新進展） |
>
> ### P2 (v2.20+, long tail)
>
> | # | 項目 | 內容 | 狀態（2026-12-25 對齊） |
> |---|---|---|---|
> | P2-1 | Plugin runtime (external) | Zipline-like sandboxed host not feasible in Flutter desktop without major rewiring; instead: **Dart package plugins compiled-in** via `PluginRegistry`（現有）+ config enable/disable | ✅ v2.18.4 已出貨（QuickJS 隔離沙盒落地，見 §4；Dart 編譯期 provider 介面照舊保留） |
> | P2-2 | Offline mode | download cache index, mark offline, no-network playback | ✅ v2.18.11 已出貨（串流前連線探測＋佇列離線可播標記）；v2.18.17 補齊（頂欄離線膠囊＋30 秒回線輪詢＋音樂庫「離線可播」過濾） |
> | P2-3 | Smart playlists (dynamic/rule-based) | filter spec, auto-updating m3u8 | ✅ v2.18.22 已出貨（常播／最愛／隨機三來源＋歌手包含過濾；「智慧-」前綴動態 m3u8，App 啟動自動重算） |
> | P2-4 | Recent played history + resume | PlayerController already tracks current path; persist & resume UI | ✅ v2.18.16 已出貨（`data/queue_state.json` 斷點續播：重啟還原佇列、按播放從上次位置接續）；v2.18.28 播放歷史欄序統一＋`_repaired:2` 一次修復 |
> | P2-5 | Sleep timer / crossfade UI | injected in player bar | 部分已出貨（crossfade UI 既有；v2.18.13 智慧過渡＝結尾靜音偵測提前接歌、v2.18.20 硬化＋快取鍵版本化；sleep timer 未做） |
> | P2-6 | Multi-device playback (Jam session v2) | extend existing Jam DO with presence, queue voting | 未出貨（Jam DO 既有） |
> | P2-7 | Web version (Spotify web player equivalent offline) | Flutter web compile + audio_web | 未出貨 |
>
> ### §2.5 出貨紀錄（v2.18.10–v2.18.28；2026-12-25 對齊，事實來源＝git tag＋commit 訊息）
>
> | 版本 | Commit | 功能 |
> |---|---|---|
> | v2.18.10 | 66ac8f1 | Windows 系統托盤＋全域快捷鍵（P0-6） |
> | v2.18.11 | 7a97a6c | 離線防護：串流前連線探測＋佇列離線可播標記（P2-2 前半） |
> | v2.18.12 | 89bc441 | JSPF 匯入匯出＋批次歌單匯出＋Spotify 追蹤藝人分頁（P0-2） |
> | v2.18.13 | 15cf268 | 智慧過渡（結尾靜音偵測）＋音訊輸出裝置補全（P0-4／P1-7／P2-5） |
> | v2.18.14 | ddd5a41 | 安全加固：config 金鑰 DPAPI＋目錄穿越防護＋cmd 注入面移除 |
> | v2.18.15 | 4fef081 | Spotify 收藏歌曲接下載佇列：單軌＋全部批次（P1-5） |
> | v2.18.16 | 1127e0c | 佇列持久化＋斷點續播（P2-4） |
> | v2.18.17 | f3228c0 | 離線可見性：頂欄離線膠囊＋30 秒回線輪詢＋音樂庫離線過濾（P2-2 後半） |
> | v2.18.18 | 1c4eeec | 托盤／熱鍵／音訊裝置收尾：離開前 flush 設定、熱鍵註冊失敗可見化（P0-6 硬化） |
> | v2.18.19 | 8820d60 | 搜尋歷史＋自動完成：最近搜尋 chips、建議列、`data/search_history.json`（P1-2） |
> | v2.18.20 | 4817d89 | 智慧過渡硬化＋啟動連線探測＋判同共用化（track_matching.dart） |
> | v2.18.21 | 20b8f47 | 手機線上搜尋死路修復（onQueryChanged→searchOnline） |
> | v2.18.22 | 25c2117 | 智慧歌單：規則式動態 m3u8，常播／最愛／隨機（P2-3） |
> | v2.18.23 | 211688e | CLI 硬化：`--help` 全樹（22 命令）＋`--json` 唯讀六命令（Milestone 3.1） |
> | v2.18.24 | ce3a260 | 關閉收尾：視窗 X flush＋佇列斷點最終落檔（逾時保護防卡死） |
> | v2.18.25 | d68e051 | UI 可測性：殼層微元件抽取＋widget 煙霧測試 |
> | v2.18.26 | 5ee0e67 | Scrobble 聽歌統計：Last.fm＋ListenBrainz，token 偵測制（P1-4） |
> | v2.18.27 | bc5c6be | 佇列手動排序＋「播放下一首」（P0-4） |
> | v2.18.28 | a0055fb | 播放歷史欄序統一＋既有資料一次修復（`_repaired:2` 冪等） |
>
> ---
>
> ## §3 Audio source provider feasibility (important caveat)
>
> Spotube's "audio source plugin" lets a plugin return YouTube/Invidious/etc. streams. **Spotify's official track has no playable stream URL** (ToS: 3rd-party can't stream Spotify content). So playback here will remain YouTube-based + cached m3u8 + RSS podcasts. Web API only supplies metadata + library. Configure `AudioSourceProvider` with:
> - `YouTubeProvider` (existing yt-dlp/youtube-dl)
> - `InvidiousProvider` (fallback with direct url)
> - `LocalProvider` (for downloaded files)
> - `PodcastRssProvider` (RSS enclosures)
>
> This mirrors Spotube's split without DRM violation.
>
> ---
>
> ## §4 Plugin ecosystem compat strategy（2026-12-24 更新為現況）
>
> Spotube v6 是 Kotlin/JS via Zipline——不直接移植。**實際落地（v2.18.4 起）**：本 app 已實作 **QuickJS 隔離沙盒**（`lib/plugins/js_host/`：`js_plugin_host.dart` 每插件一個 isolate＋逾時看門狗、`js_plugin_sandbox.dart` 白名單 fetch、`js_plugin_manifest.dart`），JS 插件從 `Music\playlist-admin\plugins\` 載入並接進 `LyricsProviderRegistry`；設定頁有來源開關（`settings_screen.dart`）。策略：**不追 Zipline 完全相容**，文件見 `docs/PLUGINS.md`；Dart 端 `Plugin`／`LyricsProvider` 介面仍保留給編譯期 provider。優點：供應鏈風險低、可測試；取捨：沒有「從 hub 安裝任意插件」。
>
> ---
>
> ## §5 Suggested execution order
>
> 1. M1 (v2.17.0): Spotify PKCE login UI + library sync (P0-1/P0-2)
> 2. M2 (v2.18.0): searchable albums/liked + download enqueue (P0-4 + P0-6)
> 3. M3 (v2.19.0): audio source provider + desktop integrations — **M3.1 已於 v2.18.23 落地**（CLI `--help` 全樹＋`--json` 六命令）；desktop integrations 大半隨 v2.18.10–v2.18.18 出貨
> 4. M4 (v2.20.0): P1 features + stats — P1-2／P1-4／P1-5 已提前出貨（v2.18.19／v2.18.26／v2.18.15）
>
> Each milestone ships a tagged release (already validated release pipeline).
>
> ---
>
> ## §6 養護／測試
>
> - Mock Spotify Web API in unit tests for `/me/playlists` and token refresh
> - Desktop GUI smoke (drag&drop install, tray controls), mobile (Android Auto minimal)
> - TUI `--json` smoke output stability (M3) — ✅ 已落地：CLI `--json` 六命令（v2.18.23，JSON 組裝全抽純函式可單測）；GUI widget 煙霧測試另於 v2.18.25 建立（`test/widgets_smoke_test.dart`）
>
> ---
>
> ## §7 開放問題（請回答）
>
> 1. ** priorities**: 哪些 P1 項目是必要的（例如 scrobbling、Android Auto）？或全部 P0 先？
> 2. **account linkage**: 要求所有使用者自建 Spotify Developer app，還是本 app 用 centralized OAuth broker?
> 3. **release cadence**: 每 milestone 一次 tag（CI 已穩定 JDK17），或更細？
