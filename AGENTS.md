# AGENTS.md

## Release 流程

版本號**不用手動改** `pubspec.yaml`。CI 自動從 git tag 填入。

### 步驟
1. 改好程式碼，commit 到 main
2. 本地編譯 + 測試：`flutter build windows --release --dart-define=APP_VERSION=<ver>-dev` → 跑 CLI smoke test
   （本地一律掛 `-dev` 後綴：`VersionChecker.isDevBuild` 會跳過自動更新檢查，
   否則本地舊版號會被線上 release 版觸發更新提示）
3. 跑 `dart analyze` 確認 0 errors
4. 決定版號（看 `git tag -l "v2.*" --sort=-v:refname` 最新是多少）
5. `git tag v2.x.x`
6. `git push origin main`
7. `git push origin v2.x.x`
8. CI 自動：build Windows → Inno Setup 打包 → 上傳 GitHub Release

### 版本號規則
- `pubspec.yaml` 裡的 `version` 保持不動（3.0.0-beta.1 或預設值即可）
- `package.json` 的 `version` 也**不用手動改** — CI（`npm-publish.yml` 的 Bump step）發版時會從 git tag 自動填入
- `lib/version.dart` 的 `APP_VERSION` 由 build 時的 `--dart-define=APP_VERSION=` 注入
- CI 從 tag 解析版本號：`v2.14.0` → `APP_VERSION=2.14.0`

### 範例
```bash
git tag v2.15.0
git push origin main
git push origin v2.15.0
# 完事，等 CI 跑完去 GitHub Releases 下載
```

## Build 驗證

```bash
dart analyze lib/services/groq_native_service.dart lib/services/download_service.dart lib/services/youtube_service.dart
```

修改任何 dart 檔後都要跑 `dart analyze` 確認 0 errors。

## 測試流程

改完程式碼後，必須本地編譯 + CLI 測試，全部通過才發版本。

### 步驟
```powershell
# 1. 編譯（本地一律 -dev，見 Release 流程說明）
flutter build windows --release --dart-define=APP_VERSION=<ver>-dev

# 2. CLI smoke test
$exe = "build\windows\x64\runner\Release\playlist-admin.exe"
$env:PA_CLI_ARGS = '["status"]'; & $exe  # 測 status
$env:PA_CLI_ARGS = '["podcast"]'; & $exe  # 測 podcast pipeline

# 3. RAG 測試
python rag/study_query.py "齒輪有哪些" --topk 3  # study RAG
python rag/query.py "test" --topk 1 --json       # podcast RAG

# 4. 新命令冒煙（有改相關程式才跑）
$env:PA_CLI_ARGS = '["favorite","list"]'; & $exe
$env:PA_CLI_ARGS = '["skill","list"]'; node cli/index.js skill list
# artwork backfill 會改 4600 檔，只跑一次驗證過就好，平常跳過
```

### 失敗處理
- `dart analyze` 有 error → 修好再重來
- CLI crash → 看 stderr 輸出，修 bug
- Podcast pipeline 卡住 → 確認 data 目錄的 rag 腳本是最新版
- YouTube 下載失敗 → 確認 `yt_cookies.txt` 存在且有效

### 已知缺陷追蹤
測試腳本會依照發現的缺陷更新。每次修 bug 後補測試案例。

## npm 發布

npm 包名：`playlist-admin`（帳號 `thumb2087`，已搶注）
版本號：跟 Flutter GUI 對齊（如 GUI v2.15.14 → npm 2.15.14）

### 步驟
**不用手動做任何事**：打 tag 推上去，CI（`npm-publish.yml`）自動完成：
1. 從 git tag 填入 `package.json` version
2. OIDC（Trusted Publishing）發佈到 npm → smoke test

（不需手動改 package.json、不需 npm login、不需 `npm publish`）

### 注意
- 發佈走 npm Trusted Publishing（OIDC），不需要任何 npm token/secret
- 包含：`cli/index.js`、`rag/*.py`、`rag/README.md`、`.opencode/skills/<name>/SKILL.md`（新增 skill 記得加進 `files`，npm 不收沒列的 dot 路徑）
- 版本略過發失敗時看 workflow log：E_STAGE_REQUIRED/EOTP/403 各對應 token 型態問題（已由 OIDC 根除）

## RAG 腳本同步

`rag/*.py` 是唯一真相來源。release 打包的是 `assets/tools/rag/`。
CI（flutter-release.yml）在每次 build 前自動同步，本地改完不用手動複製。
`tools/flutter_download_bridge.py` → `assets/tools/` 同理自動同步。

## opencode Skill 同步

`.opencode/skills/<name>/SKILL.md` 是唯一真相來源（三個地方吃它）：
1. **npm 包**：`package.json` files 已列 dot 路徑（已驗證 `npm pack --dry-run` 會收）
2. **GUI assets**：CI 同步到 `assets/skills/`（設定頁「安裝 Skill」按鈕讀這份）
3. **GUI 安裝包**：CI 在 ISCC 前複製到 `Release/skills/`（Inno recursesubdirs 自動收，給 `playlist-admin skill install` 用）
本地改完 skill 後，`Copy-Item .opencode/skills/* assets/skills/ -Recurse -Force`（CI 只在 GitHub 跑）。
**注意**：Flutter 目錄 asset 只收**直接檔案**（實測：子目錄不會遞迴），
所以每新增一個 skill 都要在 `pubspec.yaml` 加一行顯式路徑（如 `assets/skills/xxx/SKILL.md`），
否則打包會靜默漏掉（`flutter build bundle` + 查 `AssetManifest.bin` 有無字串可驗）。

### ⚠️ Data 目錄也要同步
App 實際執行的 RAG 腳本在 **data 目錄**（`C:\Users\CPXru\Music\playlist-admin\rag\`），不是 project 目錄。
改完 `rag/*.py` 後**必須**同步到 data 目錄，否則 app 用的是舊版：
```powershell
Copy-Item rag\*.py "C:\Users\CPXru\Music\playlist-admin\rag\" -Force
```
忘記同步的後果：`_SKIP_DIRS` filter 無效，課程逐字稿被灌進 podcast DB（曾灌入 11828 筆）。

## 等待長任務的正確做法（重要）

長任務（backfill／逐字稿重抓／metadata years 全庫這種 1~6 小時的）**不要**用
`& $exe > log 2>&1` 直接丟背景 —— PowerShell 重定向會**立刻回報「完成」**，
但 exe 其實還在跑，於是誤以為跑完了，接著做驗證/發版全都對不上。

**要開真正的等待器**：先拿到 PID，再跑一個會阻塞到行程結束的監看腳本。

```powershell
# 1. 背景啟動，取得 PID（用 Start-Process 才拿得到 $p.Id）
$env:PA_CLI_ARGS = '["metadata","years"]'
$p = Start-Process -FilePath build/windows/x64/runner/Release/playlist-admin.exe `
     -NoNewWindow -PassThru
$p.Id

# 2. 監看（每 30 秒檢查存活並印進度，行程結束才回報 → 通知主控接手）
python tools\wait_process.py $p.Id
```

`tools/wait_process.py` 是本專案的等待器：會定期檢查 PID、印出進度，
最後印摘要與 log 尾巴。**它結束 = 任務真的結束**，這時才動下一步
（驗證 → 發版）。

反面教訓：2026-10-12 補年份第一次就是用重定向丟背景，收到「完成」通知後
差點在 exe 還在跑時就去驗資料。

### 編譯前務必確認沒有執行中的 app
`flutter build windows` 會鎖 `WebView2Loader.dll`；使用者開著 app 時會
`MSB3027` 編譯失敗。編譯前先 `Get-Process playlist-admin`，
有的話請使用者關閉（或徵得同意後 `Stop-Process`）。

## 工作紀律

- 不要用 shell 寫檔案（Set-Content / echo 重定向會毀掉中文編碼）：讀用 Read，改用 Edit，驗證用 `python -c` 只印 ASCII。
- tool 輸出偶爾把中文顯示成 `?`（顯示假象）：拿不準時用 Python 比 bytes/hash，不要憑顯示下結論。

## STT 轉錄來源現況（2026-12-24 更新；2026-11-15 事件見「歷史」）

**歷史**：`stt.twonline.dpdns.org` 是繞過 Vercel 4.3MB body 限制而架設的 byte 代理（lease/report 計費）。全面遷移 CF 後該限制不存在；且 2026-11-15 該服務整體掛掉（CF 530 / error code 1033），整批分段轉錄 0 成功——當下曾應急改為 api.groq.com 直連。

**現行為**：預設走自家 CF 中轉 `https://groq.zixilive.dpdns.org`（`config.json` 的 `stt_base_url`，預設＝`defaultGroqBaseUrl`；Worker 上限 100 MB，不像 Vercel 卡 4.5 MB）。中轉認證吃 `stt_token`（`ak_`／`ROUTER_TOKEN`），**不吃 `gsk_`**。清空 `stt_base_url`（存空字串）＝直連 `https://api.groq.com/openai/v1/audio/transcriptions`（Bearer + `gsk_` 金鑰）。環境變數 `PA_STT_BASE_URL`／`PA_STT_TOKEN` 可覆寫一切。中轉整體故障（連線中止/5xx）時有 10 分鐘斷路器自動回退直連，`PA_TRANSCRIBE_FALLBACK_GROQ=0` 可關閉；有設端點但沒 token 時也直接走直連（`sttNeedsDirectFallback`）。pipeline 找不到有效 cookie 時會直接跳過下載並印出修復指令（`playlist-admin cookie export`），不再白跑 80 次重試。

**驗證**：2 秒靜音檔直連兩把 gsk_ 金鑰皆 HTTP 200；Cookie 預檢確認 13/13 登入 cookie 有效（2026-11-15 當時量測）。

## CLI 進階用法（v2.18.23 起）

- `--help`／`-h`／無參數 → 22 命令全樹說明（`lib/cli_usage.dart`，四組分類＋每命令用途／用法／參數／範例）；`help <命令>` 直達該命令說明。
- 每個命令分支「開頭第一行」先攔 `--help`／`-h`：pipeline 不會開跑、engine 不會啟動、organize 不會動檔案——副作用之前全部攔截。命令內**不**攔 `help`（`play help` 仍是歌名關鍵字，既有行為不變）。
- `--json` 唯讀六命令：`status`／`check`／`estimate`／`playlists`／`misses`／`budget`（`lib/cli_json.dart`，單行 JSON、snake_case、取不到＝null；`check --json`＝`check all --json`）。`misses clear`／`budget reset` 是寫入操作，**不**吃 `--json`。
- 純輸出組合（`--json`／`--help`／`-h`／`help` 開頭）下，runner 層（`windows/runner/main.cpp`）會過濾 media_kit 註冊時的 banner 行並跳過 media_kit 初始化；其他命令與 GUI 完全不受影響。
- `doctor` 健檢報告後會印「執行檔版本」（與 `version` 命令同款前綴正規化）。

## 桌面系統整合：托盤與全域熱鍵（v2.18.10 起；v2.18.18 收尾）

- `lib/services/tray_service.dart`（托盤圖示＋選單：顯示視窗／播放暫停／上下首／離開＋目前曲名）與 `lib/services/hotkey_service.dart`。
- 熱鍵：`Ctrl+Alt+P` 播放／暫停、`Ctrl+Alt+←` 上一首、`Ctrl+Alt+→` 下一首（視窗無焦點也生效，與 SMTC 系統媒體鍵不衝突）。
- config 欄位 `trayEnabled`／`globalHotkeysEnabled`（皆預設開，舊設定檔缺欄位吃預設）；設定頁「系統整合」區可即時開關（僅桌面顯示）。
- 熱鍵註冊失敗可見化（v2.18.18）：`HotkeyService.lastRegisterError` 逐鍵記錄哪個組合鍵被佔用，LogManager 記一條、設定頁小字顯示——「熱鍵沒反應」先看這裡與 log，不要先懷疑播放核心。
- 托盤「離開」與視窗 X 走同一條關閉收尾路徑（見下段）。

## 佇列持久化與斷點續播（v2.18.16 起）

- 檔案＝App 資料目錄 `data\queue_state.json`；調度在 `lib/services/queue_persistence.dart`，落檔走 JsonCacheStore（FileLock＋tmp 原子改名）。
- 形狀簽章 `paths.length|index|shuffle|title0|revision`（組裝在 `player_controller.dart`）變化才 debounce 2 秒寫；播放中位置每 5 秒節流寫。position tick 不觸發存檔（簽章不含位置）。
- `revision`＝排序版號（v2.18.27，`queue_state.dart`，move 時 `++`）：純排序時 length／index／shuffle／title0 全不變，**只有 revision 能觸發存檔**——改到佇列排序相關邏輯時，確認 revision 有跟著動，否則重開 App 順序會回跳。
- 還原語意：啟動 `setAll`＋目前曲資訊（位置僅顯示，**不**自動播放）；按播放從 `_restoredSeekMs` 斷點 seek 一次即清零；任何其他開播路徑（playFile／playItem／playStream／setQueue／clearQueue 等）先清斷點。壞檔吸收：index 越界 clamp、壞筆跳過；空佇列 no-op 不寫空檔。

## 關閉收尾（v2.18.24 起）——「App 關不掉／關了丟資料」先看這裡

- `lib/services/shutdown_flush.dart`：`ShutdownService`（WindowListener）。視窗 X（`setPreventClose(true)`＋`onWindowClose`）與托盤「離開」**同一條** `flushAndDestroy()` 路徑。
- 收尾做兩件事，並行＋個別 try/catch（一個失敗不影響另一個）：
  1. `ConfigService.save()`——音量／EQ 不再賭 500ms debounce 存檔視窗。
  2. `QueuePersistence.flushNow()`——取消 2 秒 debounce 計時器，當下佇列簽章＋位置立即落檔。
- 逾時保護：`Future.any([flush, Future.delayed(2秒)])`——慢鎖／滿碟不許把關閉卡死（逾時照樣 destroy；背景落檔稍後完成仍會寫完）。
- 再入防護：收尾進行中的第二次關閉請求（雙擊 X、X＋托盤離開）直接忽略；destroy 失敗會解開再入鎖，不會變成關不掉的殭屍視窗。
- 事故教訓：R1 時代「關閉瞬間最後 ≤5 秒位置會丟」是簽章制的已知妥協、托盤離開曾只 flush 設定不 flush 佇列——兩者都已在 v2.18.24 收斂到同一入口。之後收到「關了丟資料」類回報，先確認走的是這條收尾路徑、再查個別 flush 的例外日誌。

## 智慧歌單（v2.18.22 起）

- 規則存 `data\smart_playlists.json`（`SmartPlaylistSpec`：名稱／來源＝常播｜最愛｜隨機／歌手包含文字／上限預設 50）；服務在 `lib/services/smart_playlists.dart`。
- 生成「智慧-」前綴的動態 m3u8（一律用磁碟真實 stem，條目保證可解析）：建立規則時立即生成、App 啟動自動重算、刪規則一併刪對應檔（只刪「智慧-」前綴）。
- ⚠️ 孤兒清理豁免（R7 實測踩過）：`LibraryViewModel.refresh(cleanOrphans: true)`（手動刷新／下拉）會刪掉所有不在 `urlNames` 的非內部 m3u8——**「智慧-」前綴有被放行才保得住**。動到孤兒清理邏輯時，這是第一個要回歸測試的點，否則剛建好的智慧歌單會連檔被刪。
- 特性：`library_organizer` 的 keep 集合含所有非 `_unsorted` m3u8 的 stem，智慧歌單成員音檔不會被搬進未分類；「智慧-」非內部名，會出現在圖書館與同步（預期）。

## 搜尋歷史（v2.18.19 起）

- `data\search_history.json`（形狀 `{"queries": [...]}`，最新在前、上限 20）；服務在 `lib/services/search_history_service.dart`（純函式 `mergeHistory`／`suggestions`／`removeOne`）。
- 搜尋框有焦點且文字空 → 最近搜尋 chips（點擊＝填入＋搜尋、小 X 移除單筆、全部清除）；有文字 → 本地建議列（最多 8 列，歷史優先於 `config.searchNames` 別名）。
- 手機本機搜尋是逐鍵同步過濾，線上查詢另補純本地 350ms 暫停即記錄的 debounce；v2.18.21 才接通 `onQueryChanged→searchOnline`（此前手機線上區恆空——接線斷掉不會炸，只會「沒有線上結果」）。

## config 敏感欄位與 DPAPI（v2.18.14 起）

- `lib/services/secret_protector.dart`＋`config_service.dart` 的 `_sensitiveKeys` 清單：`groq_api_key`／`stt_token`／`github_token`＋Scrobble 四欄（`scrobble_lb_token`／`scrobble_lfm_api_key`／`scrobble_lfm_secret`／`scrobble_lfm_sk`）。Windows 上以 DPAPI（綁使用者帳戶＋機器）加密，格式 `dpapi:<base64>`。
- 舊明文設定檔讀取照用，下次存檔自動升級；解密失敗（換機／帳戶／毀損）視同未設定，不把垃圾當金鑰送 API。
- ⚠️ **新增任何會存進 config 的金鑰／token 欄位，記得加進 `_sensitiveKeys`**，否則以明文落盤——這是清單制，不會自動偵測新欄位。

## Scrobble 聽歌統計（v2.18.26 起）

- 觸發標準＝Last.fm 官方：播滿一半或 4 分鐘（先到者）計一次。總開關 `scrobbleEnabled` 關閉或不填任何憑證＝**零網路請求**（tick 與發送層雙重保證）。
- token 偵測制：填哪個服務的憑證就報哪個（ListenBrainz `submit-listens`；Last.fm `track.scrobble`＋`api_sig`），兩個都填就都報。
- 離線自動進緩衝（500 筆 FIFO），回線上事件一次補完；單發失敗不炸播放。憑證走 DPAPI（見上段）。
- 服務在 `lib/services/scrobble_service.dart`；只讀 PlayerController 狀態，不動播放核心。

## 播放歷史格式（v2.18.28 起）

- `data\playback_history.json` 新格式：`{"_repaired": <版號>, "entries": [...]}`；舊版純陣列照讀（`_repaired` 視為 0）。服務在 `lib/services/playback_history.dart`。
- `kHistoryRepairVersion = 2`：App 啟動 `repairOnce()` 一次修復（冪等，檔內版號防重跑）。以音樂庫實際檔案 stem 為權威，只互換欄位顛倒的記錄（「曲名 - 歌手」優先、「歌手 - 曲名」才對得上的筆互換），兩向皆無＝串流記錄不動；改寫前自動備份 `playback_history.json.bak-<日期>`（一次）。
- 段序權威＝「曲名 - 歌手」：與磁碟下載命名 `$title - $artist` 一致；`titleFromPath`／`artistFromPath`（playback_sources）與 `loadLocalItems`（playlist_parser）同切法。還原舊版 `queue_state.json` 的純路徑 titles 會以新段序重導。
- 啟動順序：**先修復歷史、再生成智慧歌單**（常播統計吃修正後的歷史）——動啟動流程時不要對調這兩步。

