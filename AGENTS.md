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

