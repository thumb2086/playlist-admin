# 遠端同步（非區網）

區網同步只能在同一 Wi-Fi。出門在外想補歌單、歌曲、封面、歌詞，有兩條路：

## 配對方式（OpenCode 式一次性連結）

不用手打 Token：電腦「設定 → 手機同步」按「產生一次性配對連結」，手機掃 QR 或把連結貼到同步頁網址欄，兌換成功後自動記錄網址與 Token，之後點「同步歌單」直接用。連結只能用一次、5 分鐘過期。遠端使用時把連結的主機部分換成你的隧道網址（如 `https://sync.你的網域/auth/connect/<碼>`），配對碼不用變。

下方兩條傳輸路線擇一即可（配對碼兩條路都適用）。

## 方式 A：Tailscale（最省事，零程式碼改動）

1. 電腦裝 Tailscale（tailscale.com 下載），登入帳號。
2. 手機裝 Tailscale App，登入同一個帳號。
3. 電腦端打開「設定 → 手機同步（區網）」開關（Token 留空）。
4. 手機「歌單庫 → 同步圖示」：IP 欄填電腦的 Tailscale IP（`100.x.x.x`，在 Tailscale App 或電腦端 Tailscale 圖示裡看得到），port `15487`，Token 留空，連線即可。

全程 WireGuard 加密、不用開任何路由器孔，人在哪都連得到（有網路即可）。

## 方式 B：Cloudflare Tunnel + Token（本版程式碼支援）

適合已有 Cloudflare 帳號與網域的人。用 Tunnel 把家裡電腦的同步伺服器接上一個 https 網址，再用 Token 驗證（沒 Token 別人就算掃到網址也下載不到東西）。

1. Cloudflare Zero Trust 主控台（one.dash.cloudflare.com）→ Networks → Tunnels → 建立 Tunnel（取名 playlist-admin，類型 cloudflared）。
2. Public Hostname 加一條：`sync.<你的網域>` → `http://localhost:15487`。
3. 在 Tunnel 頁面複製連接器 Token（認證碼，不要貼公開聊天室；交給代理人時用私密管道）。
4. 電腦下載 cloudflared.exe（GitHub cloudflare/cloudflared releases，不用安裝），執行：
   `cloudflared.exe tunnel run --token <Token>`
   保持執行中；要開機自動跑可在工作排程器建一個登入時觸發的任務執行同一行。
5. 電腦端「設定 → 手機同步」：開關打開，Token 欄填一串長隨機字串（至少 16 字元，自己定，不要跟別的服務共用）。
6. 手機同步頁：IP 欄貼 `https://sync.<你的網域>`（port 不用填）、Token 欄填同一串，按「連線」→「同步歌單」/「一鍵同步」。

## 同步內容

一次同步包含：歌單（m3u8 與 Spotify URL 對照）、歌曲 mp3（只補缺的、不在歌單的不搬）、歌單封面、單曲封面、歌詞（.lrc/.txt）。手機上的歌詞在播放頁會優先讀本機檔，離線也看得到。

## 安全與流量提醒

- **Token 留空 = 只限區網。** 千萬不要在路由器做 port forwarding 把 15487 直接開到網際網路又不設 Token——那等於把整個音樂庫開放給全世界下載。
- Token 建議 32 字元以上英文數字混合；懷疑外洩就改掉（電腦與手機兩邊都要改）。
- 補齊 566 首的單曲封面+歌詞約數十 MB；若要補的是歌曲本體（GB 級），出門用行動數據前先確認是吃到飽方案。
