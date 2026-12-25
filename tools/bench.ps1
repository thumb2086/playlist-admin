# R17 效能基準量測腳本（tools/bench.ps1）
#
# 跑四段量測並印表（只印數字，不寫 repo 檔案；合成刷新的原始數字由
# test/perf_baseline_test.dart 落地在 build/bench/，已被 .gitignore 排除）：
#   1. CLI 冷啟動：["status"] 與 ["--help"] 各 3 次取中位數（Start-Process -Wait）。
#   2. GUI 冷啟動：Start-Process build exe → 每 100ms 輪詢「視窗可見」
#      與「自己 PID 的同步／控制埠上線 + HTTP 回應」，量 3 次取中位數。
#   3. 啟動鉤子分解：抓最新一次 run 的 session log 裡 [啟動計時] 行印出。
#   4. 合成刷新基準：flutter test test/perf_baseline_test.dart（50 歌單×40 條目）。
#
# 與使用者安裝版共存的安全設計（紅線：不得動使用者安裝版行程）：
#   - 單實例鎖在 %TEMP%\PlaylistAdmin.lock：本腳本把子行程的 TEMP/TMP
#     指到隔離資料夾，鎖檔不衝突，使用者開著的 App 完全不受影響。
#   - 使用者實例佔用 15487/15488 時，build exe 會自動往上拿後續埠；
#     判準用「OwningProcess = 自己啟的 PID」，絕不會把使用者實例誤當量測結果。
#   - 結束只 kill 自己啟的行程（以執行檔路徬 = build exe 為判準）。
#
# 用法：pwsh tools/bench.ps1   （需先 flutter build windows --release
#       --dart-define=APP_VERSION=<ver>-dev；-dev 後綴讓更新檢查與
#       WhatsNew 自動靜默，量測不受網路下載干擾）

param(
    # GUI 輪詢最長等待秒數
    [int]$GuiTimeoutSec = 120
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$Repo = Split-Path $PSScriptRoot -Parent
$Exe = Join-Path $Repo 'build\windows\x64\runner\Release\playlist-admin.exe'
$Isolation = Join-Path $Repo 'build\bench\isotmp'

if (-not (Test-Path $Exe)) {
    Write-Host "找不到 build exe：$Exe"
    Write-Host '先執行：flutter build windows --release --dart-define=APP_VERSION=v2.18.31-dev'
    exit 1
}

function Get-Median([double[]]$v) {
    $s = $v | Sort-Object
    return [math]::Round($s[[int](($s.Count - 1) / 2)], 0)
}

$script:Rows = [System.Collections.Generic.List[string]]::new()
function Add-Row([string]$Item, [string]$Metric, [string]$Value) {
    $script:Rows.Add(('{0,-26} {1,-22} {2,10}' -f $Item, $Metric, $Value))
}

# ════════════ 1. CLI 冷啟動 ════════════
Write-Host "`n== 1. CLI 冷啟動（Start-Process -Wait，3 次取中位數）==" -ForegroundColor Cyan

function Measure-CliRun([string]$JsonArgs) {
    $env:PA_CLI_ARGS = $JsonArgs
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $Exe -PassThru -Wait -WindowStyle Hidden
    $sw.Stop()
    $env:PA_CLI_ARGS = $null
    if ($p.ExitCode -ne 0) { throw "CLI run 失敗（exit=$($p.ExitCode)，args=$JsonArgs）" }
    return $sw.Elapsed.TotalMilliseconds
}

foreach ($case in @(@('status', '["status"]'), @('--help', '["--help"]'))) {
    $ms = @(for ($i = 0; $i -lt 3; $i++) { Measure-CliRun $case[1] })
    $med = Get-Median $ms
    Add-Row ('CLI ' + $case[0]) '3 次中位數 (ms)' "$med"
    Add-Row '' '各次 (ms)' ($ms -join ' / ')
}

# ════════════ 2. GUI 冷啟動 ════════════
Write-Host "`n== 2. GUI 冷啟動（TEMP 隔離鎖檔；只 kill 自己啟的行程；3 次取中位數）==" -ForegroundColor Cyan

# 清掉上次量測可能殘留的 build exe 行程（以路徑為判準，絕不碰安裝版）。
Get-Process playlist-admin -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith((Split-Path $Exe -Parent)) } |
    ForEach-Object { Stop-Process -Id $_.Id -Force }

New-Item -ItemType Directory -Force -Path $Isolation | Out-Null
$origTemp, $origTmp = $env:TEMP, $env:TMP

function Measure-GuiRun {
    $env:TEMP = $Isolation
    $env:TMP = $Isolation
    # 外來埠預掃：量測前先記下範圍內已被別的行程佔用的埠（通常是使用者
    # 安裝版），之後 tick 只 TCP-connect 其餘埠——不用每 tick 查歸屬。
    $foreign = @{}
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPort -ge 15487 -and $_.LocalPort -le 15495 } |
        ForEach-Object { $foreign[[int]$_.LocalPort] = $true }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $Exe -PassThru
    $winMs = $null; $syncMs = $null; $syncPort = 0; $ctlMs = $null; $httpMs = $null
    $ctlPort = 0
    try {
        while ($sw.Elapsed.TotalSeconds -lt $GuiTimeoutSec) {
            # (a) 視窗可見（獨立量，不拿埠時間兜底）
            if ($null -eq $winMs) {
                $proc = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
                if ($proc -and $proc.MainWindowHandle -ne 0) { $winMs = $sw.Elapsed.TotalMilliseconds }
            }
            # (b) 埠探索：同步埠（0.0.0.0）與控制埠（127.0.0.1）都要抓，
            #     兩者都到手才停；新連得上又非外來的埠查一次歸屬即可。
            if ($null -eq $ctlMs) {
                for ($port = 15487; $port -le 15495; $port++) {
                    if ($foreign.ContainsKey($port)) { continue }
                    $tcp = [Net.Sockets.TcpClient]::new()
                    $connected = $false
                    try {
                        $iar = $tcp.BeginConnect('127.0.0.1', $port, $null, $null)
                        if ($iar.AsyncWaitHandle.WaitOne(60)) {
                            $tcp.EndConnect($iar)
                            $connected = $tcp.Connected
                        }
                    } catch {} finally { $tcp.Close() }
                    if (-not $connected) { continue }
                    $own = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
                        Where-Object { $_.OwningProcess -eq $p.Id }
                    if (-not $own) { $foreign[$port] = $true; continue }
                    if ($own.LocalAddress -eq '127.0.0.1') {
                        if ($null -eq $ctlMs) {
                            $ctlPort = $port; $ctlMs = $sw.Elapsed.TotalMilliseconds
                        }
                    } else {
                        if ($null -eq $syncMs) {
                            $syncPort = $port; $syncMs = $sw.Elapsed.TotalMilliseconds
                        }
                    }
                }
            }
            # (c) 控制埠 HTTP 確認：任何回應（含 401）都算（找到控制埠後每輪重試）
            if ($null -eq $httpMs -and $ctlPort -gt 0) {
                try {
                    Invoke-WebRequest -Uri "http://127.0.0.1:$ctlPort/control/state" `
                        -TimeoutSec 1 -UseBasicParsing -ErrorAction Stop | Out-Null
                    $httpMs = $sw.Elapsed.TotalMilliseconds
                } catch {
                    if ($_.Exception.Response) { $httpMs = $sw.Elapsed.TotalMilliseconds }
                }
            }
            # (d) 收工條件
            if ($null -ne $winMs -and $null -ne $httpMs) { break }
            # 同步埠出現但控制埠 10 秒沒跟上（例如同步未開）→ 收工記 n/a。
            if ($null -ne $syncMs -and $null -eq $ctlMs -and
                ($sw.Elapsed.TotalMilliseconds - $syncMs) -gt 10000) { break }
            # 行程提前死亡（例如鎖檔失敗退出）→ 收工。
            if ($p.HasExited) { break }
            Start-Sleep -Milliseconds 100
        }
    } finally {
        Get-Process -Id $p.Id -ErrorAction SilentlyContinue | Stop-Process -Force
        try { Wait-Process -Id $p.Id -Timeout 15 -ErrorAction Stop } catch {}
        $env:TEMP, $env:TMP = $origTemp, $origTmp
    }
    return [pscustomobject]@{
        WinMs = $winMs; SyncMs = $syncMs; SyncPort = $syncPort
        CtlMs = $ctlMs; HttpMs = $httpMs; Port = $ctlPort
    }
}

$gui = @(for ($i = 0; $i -lt 3; $i++) {
    $r = Measure-GuiRun
    Write-Host ("  run{0}: 視窗={1}ms 同步埠={2}(port {3})ms 控制埠={4}ms HTTP={5}ms" -f `
        ($i + 1), $r.WinMs, $r.SyncMs, $r.SyncPort, $r.CtlMs, $r.HttpMs)
    Start-Sleep -Milliseconds 400
    $r
})

if ($gui[0].WinMs) {
    Add-Row 'GUI 冷啟動 → 視窗可見' '3 次中位數 (ms)' "$(Get-Median ($gui | ForEach-Object { if ($_.WinMs) { $_.WinMs } }))"
}
if ($gui[0].SyncMs) {
    Add-Row 'GUI 冷啟動 → 同步埠上線' '3 次中位數 (ms)' "$(Get-Median ($gui | ForEach-Object { if ($_.SyncMs) { $_.SyncMs } }))"
}
if ($gui[0].HttpMs) {
    Add-Row 'GUI 冷啟動 → 控制埠 HTTP' '3 次中位數 (ms)' "$(Get-Median ($gui | ForEach-Object { if ($_.HttpMs) { $_.HttpMs } }))"
    Add-Row '（量測實例埠位）' '同步/控制' "$($gui[0].SyncPort) / $($gui[0].Port)"
}

# ════════════ 3. 啟動鉤子分解（session log） ════════════
Write-Host "`n== 3. 啟動鉤子分解（最新一次 run 的 [啟動計時] DEBUG 行）==" -ForegroundColor Cyan
$logDir = "C:\Users\CPXru\Music\playlist-admin\data\logs"
$latest = Get-ChildItem $logDir -Filter 'session_*.log' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -gt (Get-Date).AddMinutes(-15) } |
    Sort-Object LastWriteTime -Descending |
    Where-Object { (Select-String -Path $_.FullName -Pattern '系統啟動 v.*-dev' -Quiet) } |
    Select-Object -First 1
if ($latest) {
    Write-Host "log: $($latest.Name)"
    $lines = Select-String -Path $latest.FullName -Pattern '\[啟動計時\]' |
        ForEach-Object { ($_.Line -replace '^\[[^\]]+\]\s*\[DEBUG\]\s*', '') }
    foreach ($l in $lines) { Write-Host "  $l" }
    Add-Row '啟動鉤子分解' '行數' "$($lines.Count)"
} else {
    Write-Host '  15 分鐘內沒有 -dev 版的量測 session log（或 debug 模式未開）。'
    Add-Row '啟動鉤子分解' '結果' '無 log'
}

# ════════════ 4. 合成刷新基準 ════════════
Write-Host "`n== 4. 合成刷新基準（flutter test：50 歌單×40 條目×2000 音檔）==" -ForegroundColor Cyan
$benchJson = Join-Path $Repo 'build\bench\perf_baseline_refresh.json'
Remove-Item $benchJson -ErrorAction SilentlyContinue
Push-Location $Repo
try {
    & flutter test test/perf_baseline_test.dart --reporter compact 2>&1 |
        ForEach-Object { "$_" } | Select-String -Pattern 'bench|passed|failed' |
        ForEach-Object { Write-Host "  $_" }
    if (Test-Path $benchJson) {
        $j = Get-Content $benchJson -Raw | ConvertFrom-Json
        Add-Row '合成刷新 refresh()' '3 次中位數 (ms)' "$($j.median_ms)"
        Add-Row '' '各次 (ms)' (($j.runs_ms | ForEach-Object { $_ }) -join ' / ')
    } else {
        Add-Row '合成刷新 refresh()' '結果' '測試未產出數字'
    }
} finally { Pop-Location }

# ════════════ 總表 ════════════
Write-Host "`n══════════ R17 基準量測結果（$(Get-Date -Format 'yyyy-MM-dd HH:mm')）══════════" -ForegroundColor Green
Write-Host ('{0,-26} {1,-22} {2,10}' -f '項目', '指標', '數值')
Write-Host ('-' * 60)
foreach ($r in $script:Rows) { Write-Host $r }
