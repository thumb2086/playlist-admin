// CLI --help 全樹：top-level 分組說明＋22 個命令逐一中文 usage。
// cli_main.dart 每個命令分支「開頭第一行」先攔 wantsCommandHelp，
// 保證 --help / -h 在任何副作用（probe 引擎、開伺服器、掃目錄、寫檔）之前返回。
// 純資料＋純函式，不 import 任何 IO／引擎依賴（測試可直接載入）。

/// top-level usage（無參數 / --help / -h / help 印這份，exit 0）。
const String topUsage = '''
playlist-admin — 音樂庫管理 CLI（與 GUI／TUI 共用同一引擎）

用法:
  playlist-admin <命令> [參數]
  playlist-admin <命令> --help     查看該命令的詳細說明

管理
  version      顯示引擎版本與資料根目錄
  where        顯示資料路徑（音樂／歌單／Podcast）
  status       顯示庫狀態與引擎即時狀態        （--json）
  budget       流量預算檢視與今日基準重設      （--json）
  alias        搜尋別名管理（跨語言標題對應）
  sources      歌詞來源啟用／停用（provider 鏈）
  cookie       YouTube 登入 cookie 檢查／匯出
  engine       啟動常駐引擎（CLI／TUI／GUI 共用狀態）

查詢（唯讀）
  check        檢查缺漏：缺多少、磁碟夠不夠（不下載）（--json）
  estimate     下載用量預估（流量與磁碟）          （--json）
  playlists    歌單清單（名稱＋曲目數）            （--json）
  search       搜尋庫內曲目與歌單名
  misses       搜尋失敗記錄（list／clear）         （--json，僅 list）

下載與播放
  pipeline     完整音樂管線（有引擎在跑會轉發給它）
  podcast      Podcast 管線（有引擎在跑會轉發給它）
  play         播放歌曲（本機庫優先，找不到走串流）
  lyrics       批次下載全庫歌詞（LRCLib）

維護
  organize     歌單外歌曲移入「未分類」資料夾
  artwork      封面回填（backfill，全庫可重跑）
  metadata     補齊 ID3 metadata（enrich／artists／years／spotify）
  doctor       音訊庫健康檢查（覆蓋率／損毀／品質／語言／STT額度）
  favorite     我的最愛（list／add／remove／toggle）

詳細說明: playlist-admin <命令> --help
''';

/// 每個命令的中文 usage：用途一行、用法列、參數列、範例一行。
const Map<String, String> commandUsages = {
  'version': '''
playlist-admin version — 顯示引擎版本與資料根目錄

用法:
  playlist-admin version | --version | -v

參數:
  （無）

範例:
  playlist-admin version
''',
  'where': '''
playlist-admin where — 顯示資料路徑（根目錄／音樂／歌單／Podcast）

用法:
  playlist-admin where

參數:
  （無）

範例:
  playlist-admin where
''',
  'engine': '''
playlist-admin engine — 啟動常駐引擎（CLI／TUI／GUI／MCP 共用同一份狀態）

用法:
  playlist-admin engine

參數:
  （無；Ctrl+C 結束）

範例:
  playlist-admin engine
''',
  'pipeline': '''
playlist-admin pipeline — 跑完整音樂管線（抓取→下載→建清單，各步驟皆為增量、可重跑）

用法:
  playlist-admin pipeline [--local]

參數:
  --local   強制在本行程跑（預設：有引擎／GUI 在跑會轉發給它）
  --step    已停用（步驟間有相依性，單跑容易留下不一致狀態）

範例:
  playlist-admin pipeline --local
''',
  'podcast': '''
playlist-admin podcast — 跑 Podcast 管線（訂閱抓取→下載→轉錄→RAG）

用法:
  playlist-admin podcast [--local]

參數:
  --local   強制在本行程跑（預設：有引擎／GUI 在跑會轉發給它）

範例:
  playlist-admin podcast
''',
  'check': '''
playlist-admin check — 檢查缺漏（不下載）：音樂／Podcast 缺多少、磁碟剩多少

用法:
  playlist-admin check [music|podcast|all] [--json]

參數:
  music    只檢查音樂
  podcast  只檢查 Podcast（含逐節目明細）
  all      兩者都查（預設）
  --json   輸出單行 JSON（機器可讀）

範例:
  playlist-admin check --json
''',
  'estimate': '''
playlist-admin estimate — 預估下載用量（網路流量與磁碟，音樂＋Podcast 全查）

用法:
  playlist-admin estimate [--json]

參數:
  --json   輸出單行 JSON（機器可讀）

範例:
  playlist-admin estimate
''',
  'status': '''
playlist-admin status — 顯示庫狀態；引擎／GUI 在跑時附即時播放與管線進度

用法:
  playlist-admin status [--json]

參數:
  --json   輸出單行 JSON（機器可讀；引擎沒跑時 engine 為 null）

範例:
  playlist-admin status --json
''',
  'play': '''
playlist-admin play — 播放歌曲（本機庫優先，找不到走本地串流端點）

用法:
  playlist-admin play <歌曲名或關鍵字>

參數:
  <歌曲名或關鍵字>   可空格分隔多字；有引擎在跑會交給引擎播（與 GUI 同步）

範例:
  playlist-admin play 夜曲
''',
  'playlists': '''
playlist-admin playlists — 列出歌單清單（名稱＋曲目數，依名稱排序）

用法:
  playlist-admin playlists [--json]

參數:
  --json   輸出單行 JSON（機器可讀）

範例:
  playlist-admin playlists
''',
  'search': '''
playlist-admin search — 搜尋庫內曲目與歌單名（純文字輸出）

用法:
  playlist-admin search <關鍵字>

參數:
  <關鍵字>   不分大小寫；曲目最多列 50 筆

範例:
  playlist-admin search 周杰倫
''',
  'alias': '''
playlist-admin alias — 搜尋別名管理（跨語言／異體標題對應，讓下載找得到）

用法:
  playlist-admin alias list
  playlist-admin alias set <歌名> <搜尋詞>
  playlist-admin alias remove <歌名>

參數:
  list      列出全部別名（預設）
  set       新增／覆寫單一別名
  remove    移除單一別名

範例:
  playlist-admin alias set 夜曲 "Nocturne Chopin"
''',
  'misses': '''
playlist-admin misses — 搜尋失敗記錄（清除後下次 pipeline 會重新嘗試）

用法:
  playlist-admin misses [list] [--json]
  playlist-admin misses clear

參數:
  list    列出全部失敗記錄（預設；--json 輸出單行 JSON）
  clear   清除全部記錄（寫入操作，不支援 --json）

範例:
  playlist-admin misses --json
''',
  'sources': '''
playlist-admin sources — 歌詞來源管理（provider 鏈，依 priority 排序）

用法:
  playlist-admin sources list
  playlist-admin sources enable <id>
  playlist-admin sources disable <id>

參數:
  list            列出全部來源（預設）
  enable/disable  開關單一來源（與設定頁「來源管理」同步）

範例:
  playlist-admin sources list
''',
  'organize': '''
playlist-admin organize — 整理庫：歌單外歌曲移入「未分類」資料夾（歌單內原位）

用法:
  playlist-admin organize

參數:
  （無）

範例:
  playlist-admin organize
''',
  'artwork': '''
playlist-admin artwork — 封面回填：backfill 全庫 mp3 內嵌封面（有圖跳過，可重跑）

用法:
  playlist-admin artwork backfill

參數:
  backfill   唯一子命令；先在 app 登入 Spotify 才能搜尋缺漏封面

範例:
  playlist-admin artwork backfill
''',
  'cookie': '''
playlist-admin cookie — YouTube 登入 cookie 檢查與匯出（yt-dlp 相容格式）

用法:
  playlist-admin cookie [check|export]

參數:
  check   檢查 yt_cookies.txt 是否有登入身分（預設）
  export  開專用 Chrome 視窗引導登入並匯出（不動平常使用的瀏覽器設定檔）

範例:
  playlist-admin cookie check
''',
  'doctor': '''
playlist-admin doctor — 音訊庫健康檢查（覆蓋率／損毀／截斷／語言／STT額度）

用法:
  playlist-admin doctor [--fast] [--verbose|-v] [--no-stt]

參數:
  --fast     快速模式（只看檔案大小，不解碼測長度）
  --verbose  詳細模式（列出問題檔案，最多 30 個）
  --no-stt   跳過 STT 中轉額度探測

範例:
  playlist-admin doctor --fast
''',
  'budget': '''
playlist-admin budget — 流量預算（上傳用量檢視；PA_UPLOAD_BUDGET_MB／PA_UPLOAD_DAILY_MB 設限）

用法:
  playlist-admin budget [today] [--json]
  playlist-admin budget reset

參數:
  （無子命令）  顯示本次與每日累計用量（--json 輸出單行 JSON）
  today        只顯示今日用量（--json 同）
  reset        重設「今日基準」（寫入操作，不支援 --json）

範例:
  playlist-admin budget --json
''',
  'lyrics': '''
playlist-admin lyrics — 批次下載全庫歌詞（LRCLib）→ 存 .lrc 到 lyrics/ 資料夾

用法:
  playlist-admin lyrics download [--limit N]

參數:
  download   唯一子命令
  --limit N  只處理前 N 首（試跑用）

範例:
  playlist-admin lyrics download --limit 10
''',
  'metadata': '''
playlist-admin metadata — 補齊 ID3 metadata（album／date／title／artist／中文歌手名）

用法:
  playlist-admin metadata <enrich|artists|years|spotify> [--limit N] [--all]

參數:
  enrich     從 spotify_cache＋cover_cache 補 album／date／title／artist
  artists    ID3 英文歌手名轉中文（對照表內）
  years      用 Spotify getTrack 補年份（需登入，每首一次請求，慢）
  spotify    以 Spotify 為準重寫（--all 全庫；預設只修有問題的）
  --limit N  試跑上限
  --all      配合 spotify：全庫重寫

範例:
  playlist-admin metadata enrich
''',
  'favorite': '''
playlist-admin favorite — 我的最愛（清單與加入／移除／切換）

用法:
  playlist-admin favorite [list]
  playlist-admin favorite <add|remove|toggle> <歌名或路徑>

參數:
  list                 列出我的最愛（預設）
  add/remove/toggle    對單一歌曲加入／移除／切換（可用檔名或完整路徑）

範例:
  playlist-admin favorite list
''',
};

/// 判定參數列是否要求說明（--help／-h／help 三種寫法）。
/// top-level 判定用（把 args.first 餵進來）；命令分支請改用 [wantsCommandHelp]，
/// 因為 play／search 會把「help」當一般關鍵字（例如 `play help` 是歌名）。
bool wantsHelp(List<String> args) =>
    args.contains('--help') || args.contains('-h') || args.contains('help');

/// 命令分支內的 --help 攔截：只認 --help 與 -h（任何副作用之前呼叫）。
bool wantsCommandHelp(List<String> args) =>
    args.contains('--help') || args.contains('-h');

/// 印 top-level usage（無參數／--help／help）。
void printTopUsage() {
  print(topUsage);
}

/// 印某個命令的 usage；未知命令 fallback 到 top-level（一樣 exit 0）。
void printUsage(String cmd) {
  final usage = commandUsages[cmd];
  if (usage != null) {
    print(usage);
    return;
  }
  printTopUsage();
}
