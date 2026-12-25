# 效能基準（R17 建立；v2.18.31）

量測日期：2026-12-25（Windows 11 26H2；開發機即使用者日常機，
量測時背景有使用者安裝版 v2.18.30 伺服器在跑，屬真實使用情境）。
之後每大版本可用 `tools/bench.ps1` 重跑對照（需先 build `-dev` 版）。

## 量測方法

- **GUI 冷啟動（外部）**：`Start-Process` build exe（GUI 模式）→ 每 100ms
  輪詢三個訊號：主視窗 HWND 可見（`Get-Process.MainWindowHandle`）、
  「自己啟的 PID」的同步埠上線（15487–15495 範圍內 `Get-NetTCPConnection`
  歸屬比對）、控制埠 HTTP 回應（GET `/control/state`，401 也算——帶
  token 驗證，任何回應＝伺服器活著）。量 3 次取中位數。
- **單實例鎖隔離**：鎖檔在 `%TEMP%\PlaylistAdmin.lock`；量測把子行程的
  `TEMP/TMP` 指到 `build/bench/isotmp`，使用者開著的 App 不受影響、
  量測實例也照常啟動。埠位同理：使用者實例占 15487/15488 時量測實例
  自動拿 15489/15490，判準一律「歸屬＝自己啟的 PID」，不會誤量。
- **CLI 冷啟動**：`Start-Process -Wait` 跑 `["status"]` 與 `["--help"]`
  各 3 次取中位數（含行程 spawn 引擎初始化，是使用者實感值）。
- **合成刷新基準**：unit test（`test/perf_baseline_test.dart`）temp 目錄
  造 50 歌單×40 條目＋2000 個音檔，`Stopwatch` 量 `LibraryViewModel.refresh()`
  3 次取中位數；斷言只上限（<5 秒）防 CI flake。HistoryRecorder 注入
  temp 路徑，不碰真實 AppData。
- **啟動鉤子分解**：程式內 `StartupTiming`（`lib/services/startup_timing.dart`）
  在各鉤子前後記 `Stopwatch`，寫 DEBUG 級 session log（`[啟動計時] …`；
  設定頁 debug 模式開時才落盤＝release 預設靜默）。外部量測與內部分解
  互補：外部含 exe/Dart VM 啟動成本，內部給逐鉤子歸因。

## 基準數字（v2.18.31 修後；中位數）

| 指標 | 修前（v2.18.30+量測儀器） | 修後 | 變化 |
|---|---:|---:|---:|
| GUI 內部：bootstrap 完成 | 659 ms（累計） | 12 ms | −647 ms |
| GUI 內部：第一幀 | 737 ms（累計） | 141 ms | −596 ms |
| GUI 外部：視窗可見 | 1152 ms | 565 ms | −587 ms（−51%） |
| GUI 外部：同步埠上線 | 1498 ms | 908 ms | −590 ms |
| GUI 外部：控制埠 HTTP 回應 | 2278 ms | 1578 ms | −700 ms |
| CLI `status` | 335 ms | 334 ms | 不變（預期） |
| CLI `--help` | 329 ms | 330 ms | 不變（預期） |
| 合成刷新 50×40×2000 | 188 ms | 189 ms | 不變（預期） |

機器背景補充：真實音樂庫 1359 檔（4.85 GB）、15 張 m3u8、Spotify
已登入（session token 快過期——本次量測的啟動續期有真的打網路）。

## 啟動鉤子分解（修後一次 run 的 log）

| 鉤子 | 耗時 | 執行時點 |
|---|---:|---|
| config 載入 | 4 ms（累計） | bootstrap（必要，保留） |
| Spotify session 載入 | 0 ms（續期改背景） | bootstrap |
| 播放器初始化（media_kit/mpv） | 0 ms（同步段） | bootstrap（必要，保留） |
| Groq 金鑰接線 | 0 ms | bootstrap |
| 媒體工作階段初始化 | 0 ms（Windows no-op） | bootstrap |
| Scrobble 掛線 | 0 ms | bootstrap（純接線） |
| 佇列還原 | 0 ms（無存檔即回） | init 內 unawaited |
| 音訊裝置還原 | 0 ms（未選裝置即回） | init 內 unawaited |
| 播放歷史修復 repairOnce | 0 ms（無歷史檔即回） | 首幀後 unawaited |
| 同步伺服器啟動（含埠綁定） | 1 ms | 首幀後 unawaited |
| LUFS 預載 | 292 ms（挪到第一幀後） | post-frame（R17 修正） |
| 智慧歌單重生成 | 84 ms（無規則時的載入掃描） | 首幀後 unawaited |
| 連線探測 probe | 85 ms（網路 RTT） | 首幀後 unawaited |
| 托盤同步 | 367 ms | 首幀後 unawaited（平台通道排隊） |
| 全域熱鍵註冊 | 367 ms | 首幀後 unawaited |

修前對照：Spotify session 載入 649–874 ms（兩輪網路波動）**同步阻塞
在第一幀前**；LUFS 預載 136–292 ms 的 JSON 解析與第一幀搶 UI isolate。
其餘鉤子皆 <100 ms 或已在首幀後 fire-and-forget——未動。

## v2.18.31 的兩個修正（行為不變只挪時點）

1. **Spotify 啟動續期改 fire-and-forget**（`spotify_session.dart`）：
   過期/快過期 token 的啟動續期原本 `await` 在 bootstrap——與執行期間
   「定時器觸發的續期」改為同一套語意（完成時 notifyListeners，首頁
   `_onSession` 收到自動重載）。cookie/登入狀態載入仍同步。
2. **LUFS 預載挪到第一幀後**（`player_controller.dart`）：GUI 走
   `addPostFrameCallback`；CLI／引擎無 Flutter 綁定（`WidgetsBinding.instance`
   丟例外）→ catch 走舊路立即載。預載仍在任何播放開始前完成。

沒修的與理由：托盤/熱鍵 367 ms 已在首幀後 unawaited（數字是平台通道
排隊的完成時間，不是首幀成本）；智慧歌單 84 ms／probe 85 ms／歷史修復
0 ms 皆 <100 ms 且已非同步；config 4 ms、播放器同步段 0 ms 為必要路徑。

## 重跑方式

```powershell
flutter build windows --release --dart-define=APP_VERSION=v2.18.31-dev
pwsh tools/bench.ps1
```

注意：`-dev` 後綴讓更新檢查與「這次更新了什麼」對話框自動靜默（量測
不受干擾）；要看到 `[啟動計時]` 分解需在設定頁開 debug 模式。

## 無法可靠量測的部分（誠實清單）

- 「第一幀」內部累計從 main() 起算，不含 exe 載入＋Dart VM 初始化
  （外部數字含，兩者相差約 400–500 ms，隨磁碟快取浮動）。
- Spotify 續期的網路耗時隨 Spotify 端波動（同機兩輪 649/874 ms）；
  token 沒過期時此鉤子 <5 ms，量測當天剛好命中過期情境。
- run 間的離群值（3 次中 1 次視窗慢 ~1.7 s）是磁碟/CPU 背景雜訊，
  取中位數吸收；單次數字不可作為回歸判定。
- 合成刷新基準是合成值（2000 個 64B 假檔 vs 真實 1359 檔＋讀內容），
  只供版本間相對比較，不代表真實庫刷新秒數。
