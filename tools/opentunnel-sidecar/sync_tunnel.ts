// playlist-admin 桌面版的 OpenTunnel 橋接程序（同一個 opentunnel 服務，
// 與 OpenCode 手機版各自獨立的 profile/路由，互不干擾）。
//
// 由 Dart 端 TunnelService 以子程序啟動：stdout 的 TUNNEL_URL= 行是公開網址，
// event: 行當日誌。父程序結束時 stdin 管道關閉 → 自行關閉隧道並結束，
// 避免主程式關掉後留下孤兒程序。
import { create } from "@opentunnel/client"

const port = process.env.PA_SYNC_PORT ?? "15487"
const target = `127.0.0.1:${port}`

const client = create()
const connection = await client.tunnel.connect({
  profile: "playlist-admin",
  routes: { sync: target },
  onEvent: (e) => console.log("event:", JSON.stringify(e).slice(0, 200)),
})
console.log("TUNNEL_URL=" + connection.urls.sync)

process.stdin.on("end", async () => {
  try {
    await connection.close()
  } catch {}
  process.exit(0)
})
process.stdin.resume()

for await (const event of connection.events) {
  console.log("event:", JSON.stringify(event).slice(0, 200))
}
