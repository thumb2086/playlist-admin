// playlist-admin OpenTUI 前端（薄客戶端）
// 版面：狀態列 / 進度列 / 左分類清單+右詳情與日誌 / 鍵位提示 / 搜尋列。無多餘間距。
import {
  BoxRenderable,
  ScrollBoxRenderable,
  TextRenderable,
  createCliRenderer,
} from "@opentui/core";
import {
  COMMANDS,
  cancelExternal,
  cancelRun,
  ensureExe,
  filtered,
  getExe,
  grouped,
  np,
  pipe,
  pollNowPlaying,
  pollPipeline,
  pushLog,
  runCli,
  state,
  type Cmd,
} from "./core";

// 低對比深色底 + Spotify 綠只用在「品牌、選取、成功」；邊框一律不用，
// 靠三層底色（BG / PANEL / PANEL_2）分區，終端機才不會整片都是框線。
const FG = "#e6edf3";
const MUTED = "#6e7681";
const ACCENT = "#1DB954";
const ACCENT_SOFT = "#56d364";
const BG = "#0b0f14";
const PANEL = "#11161c";
const PANEL_2 = "#0e1318";
const HEADER_BG = "#0e1a12";
const SEL_FG = "#06180c";

// 非 TTY（管線/測試）不要建 renderer，否則會卡在事件迴圈不退出
if (!process.stdin.isTTY || !process.stdout.isTTY) {
  console.error("OpenTUI 需要互動式終端機（TTY）。請在終端機視窗執行 playlist-admin。");
  process.exit(1);
}

const renderer: any = await createCliRenderer({ exitOnCtrlC: false });

const root = new BoxRenderable(renderer, {
  flexDirection: "column",
  width: "100%",
  height: "100%",
  backgroundColor: BG,
});
renderer.root.add(root);

function bar(height = 1, bg?: string) {
  const t = new TextRenderable(renderer, { content: "", fg: FG, backgroundColor: bg ?? BG });
  (t as any).height = height;
  return t;
}

// 標頭：左品牌、右狀態（space-between；不支援時也只是靠左排在一起）。
const header = new BoxRenderable(renderer, {
  flexDirection: "row",
  width: "100%",
  height: 1,
  backgroundColor: HEADER_BG,
  justifyContent: "space-between",
});
const brandText = new TextRenderable(renderer, {
  content: " playlist-admin",
  fg: ACCENT,
  backgroundColor: HEADER_BG,
});
const statusText = new TextRenderable(renderer, {
  content: "",
  fg: MUTED,
  backgroundColor: HEADER_BG,
});
header.add(brandText);
header.add(statusText);
root.add(header);

const progressBar = bar(1);
root.add(progressBar);

const body = new BoxRenderable(renderer, { flexDirection: "row", flexGrow: 1 });
root.add(body);

const SIDEBAR_W = 32;
const listBox = new BoxRenderable(renderer, {
  width: SIDEBAR_W,
  flexDirection: "column",
  backgroundColor: PANEL,
});
body.add(listBox);

const rightCol = new BoxRenderable(renderer,
  { flexDirection: "column", flexGrow: 1, backgroundColor: BG });
body.add(rightCol);

const detailBox = new BoxRenderable(renderer, {
  height: 6,
  flexDirection: "column",
  backgroundColor: PANEL_2,
});
rightCol.add(detailBox);

/// 終端顯示寬度：CJK/全形算 2 欄，其餘算 1 欄（對齊用，不能只數字元）。
function dw(s: string): number {
  let w = 0;
  for (const ch of s) {
    const cp = ch.codePointAt(0) ?? 0;
    const wide =
      (cp >= 0x1100 && cp <= 0x115f) ||
      (cp >= 0x2e80 && cp <= 0xa4cf) ||
      (cp >= 0xac00 && cp <= 0xd7a3) ||
      (cp >= 0xf900 && cp <= 0xfaff) ||
      (cp >= 0xfe30 && cp <= 0xfe4f) ||
      (cp >= 0xff00 && cp <= 0xff60) ||
      (cp >= 0xffe0 && cp <= 0xffe6) ||
      cp >= 0x1f300;
    w += wide ? 2 : 1;
  }
  return w;
}

/// 把字串補到指定顯示寬度（右側留白）。
function padTo(s: string, width: number): string {
  const pad = width - dw(s);
  return pad > 0 ? s + " ".repeat(pad) : s;
}

const logScroll: any = new ScrollBoxRenderable(renderer, {
  flexGrow: 1,
  backgroundColor: BG,
  // 原生 sticky：新日誌抵達時維持在底部；使用者往上捲就自動暫停，
  // 捲回底部才恢復（不必自己維護旗標，滑鼠滾輪也一體適用）。
  stickyScroll: true,
  stickyStart: "bottom",
});
rightCol.add(logScroll);

const hintBar = bar(1);
const inputBar = bar(1, PANEL);
root.add(hintBar);
root.add(inputBar);
hintBar.content = "";
(inputBar as any).fg = FG;

let sel = 0;
let mode: "browse" | "search" | "prompt" = "browse";
let promptCmd: Cmd | null = null;
let promptBuf = "";
let renderedLogs = 0;
const logNodes: any[] = [];
let lastListSig = "";
let lastDetailId = "";
let lastStatusSig = "";

function colorFor(line: string): string {
  if (line.includes("❌") || /失敗|錯誤|error/i.test(line)) return "#ff7b72";
  if (line.includes("✅") || /成功|完成|已達標/.test(line)) return ACCENT_SOFT;
  if (line.startsWith("$ ")) return "#79c0ff";
  if (line.includes("[TUI]")) return MUTED;
  return "#c9d1d9";
}

function destroyChildren(box: BoxRenderable) {
  for (const child of [...box.getChildren()]) {
    try {
      box.remove(child);
    } catch {}
    try {
      child.destroy?.();
    } catch {}
  }
}

function selectedCmd(): Cmd | undefined {
  const list = filtered();
  if (list.length === 0) return undefined;
  sel = Math.max(0, Math.min(sel, list.length - 1));
  return list[sel];
}

// 分類圖示（純文字符號，任何終端都顯示）
const CAT_ICON: Record<string, string> = {
  同步: "♪",
  維護: "⚙",
  系統: "◈",
  音樂庫: "♫",
  播放: "▶",
};

/// 一行選單列：選取時整列綠底（TextRenderable 的背景不生效，改用 Box 包）。
function rowLine(content: string, on: boolean) {
  if (!on) {
    return new TextRenderable(renderer, { content, fg: FG, backgroundColor: PANEL });
  }
  const b = new BoxRenderable(renderer, {
    height: 1,
    width: "100%",
    backgroundColor: ACCENT,
    flexDirection: "row",
  });
  b.add(new TextRenderable(renderer, { content, fg: SEL_FG, backgroundColor: ACCENT }));
  return b;
}

function renderList() {
  const list = filtered();
  const sig = `${state.query}|${sel}|${list.length}`;
  if (sig === lastListSig) return;
  lastListSig = sig;
  destroyChildren(listBox);
  if (list.length === 0) {
    listBox.add(new TextRenderable(renderer, { content: "  （無符合的命令）", fg: MUTED }));
    return;
  }
  const inner = SIDEBAR_W - 1;
  let idx = 0;
  for (const g of grouped(list)) {
    listBox.add(
      new TextRenderable(renderer, {
        content: ` ${CAT_ICON[g.category] ?? "·"} ${g.category}`,
        fg: ACCENT,
        backgroundColor: PANEL,
      }),
    );
    for (const c of g.items) {
      const on = idx === sel;
      const hot = c.hotkey ?? "";
      const label = ` ${on ? "▸" : " "} ${c.label}`;
      const content = padTo(label, Math.max(dw(label) + 1, inner - dw(hot))) + hot;
      listBox.add(rowLine(content, on));
      idx++;
    }
  }
}

function renderDetail() {
  const c = selectedCmd();
  const id = c ? c.id : "(none)";
  if (id === lastDetailId) return;
  lastDetailId = id;
  destroyChildren(detailBox);
  if (!c) {
    detailBox.add(new TextRenderable(renderer, { content: "  沒有選取的命令", fg: MUTED }));
    return;
  }
  const exe = getExe() ?? ensureExe() ?? "找不到 exe";
  const shortExe = exe.length > 64 ? "…" + exe.slice(-63) : exe;
  const lines: [string, string][] = [
    [`▌ ▶ ${c.label}`, ACCENT_SOFT],
    [`▌ ${c.category}${c.hotkey ? ` · 快捷鍵 ${c.hotkey}` : ""}`, FG],
    [`▌ playlist-admin ${c.args.join(" ")}`, FG],
    [`▌ ${c.desc}`, MUTED],
    [`▌ 引擎 ${shortExe}`, MUTED],
  ];
  for (const [content, fg] of lines) {
    detailBox.add(new TextRenderable(renderer, { content, fg, backgroundColor: PANEL_2 }));
  }
}

function appendLogs() {
  if (state.logs.length < renderedLogs) {
    for (const n of logNodes) {
      try {
        logScroll.remove(n);
      } catch {}
      try {
        n.destroy?.();
      } catch {}
    }
    logNodes.length = 0;
    renderedLogs = 0;
  }
  while (renderedLogs < state.logs.length) {
    const line = state.logs[renderedLogs++];
    const t = new TextRenderable(renderer, { content: line, fg: colorFor(line) });
    logScroll.add(t);
    logNodes.push(t);
  }
  // 捲動交給 ScrollBox 的 sticky 行為，不再手動跳底（手動跳底會蓋掉使用者上捲）。
}

function scrollLogsBy(delta: number) {
  try {
    logScroll.scrollBy(delta);
  } catch {
    try {
      (logScroll as any).scrollTop =
        Math.max(0, Number((logScroll as any).scrollTop ?? 0) + delta);
    } catch {}
  }
}

function progressText(): string {
  const p = state.progress;
  if (p) {
    const filled = Math.max(0, Math.min(20, Math.round((p.pct / 100) * 20)));
    const barStr = "█".repeat(filled) + "░".repeat(20 - filled);
    const label = p.label.length > 40 ? p.label.slice(0, 40) + "…" : p.label;
    return ` ${barStr} ${Math.round(p.pct)}% (${p.done}/${p.total}) ${label}`;
  }
  if (state.running) return ` 執行中：${state.lastCmd} …`;
  // GUI/引擎在本機跑的 pipeline：TUI 顯示同一份進度（控制伺服器輪詢）。
  if (pipe.running) {
    const filled = Math.max(0, Math.min(20, Math.round(pipe.progress * 20)));
    const barStr = "█".repeat(filled) + "░".repeat(20 - filled);
    const name = pipe.target === "music" ? "音樂同步" : "Podcast 同步";
    return ` ${barStr} ${Math.round(pipe.progress * 100)}% ${name}（GUI/引擎執行中）`;
  }
  return "";
}

function refresh() {
  const list = filtered();
  if (sel >= list.length) sel = Math.max(0, list.length - 1);
  pollNowPlaying();
  pollPipeline();
  const mmss = (s: number) =>
    `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
  const npText = np.title
    ? `♪ ${np.title}${np.artist ? " · " + np.artist : ""} ${mmss(np.posSec)}/${mmss(np.durSec)}${np.playing ? "" : " ⏸"}`
    : "";
  const ext = !state.running && pipe.running;
  const sig = `${state.running}|${state.lastExit}|${getExe() ? 1 : 0}|${npText}|${pipe.running}|${ext ? pipe.target : ""}`;
  if (sig !== lastStatusSig) {
    lastStatusSig = sig;
    statusText.content =
      (state.running
        ? `● 執行中 ${state.lastCmd} · `
        : ext
          ? `● ${pipe.target === "music" ? "音樂同步" : "Podcast 同步"}（GUI/引擎）· `
          : "") +
      (npText ? npText + " · " : "") +
      `引擎${getExe() ? "正常" : "未找到"} · 上次 ${state.lastExit ?? "-"} `;
  }
  progressBar.content = progressText();
  (progressBar as any).fg = state.running || pipe.running ? ACCENT : MUTED;
  renderList();
  renderDetail();
  appendLogs();
  hintBar.content =
    " ↑↓ 選擇 · Enter 執行 · Tab 搜尋 · PgUp/PgDn 捲日誌 · End 最新 · c 取消 · q 離開 ";
  (hintBar as any).fg = MUTED;
  inputBar.content =
    mode === "prompt"
      ? ` ${promptCmd?.prompt ?? "輸入"} › ${promptBuf}█（Enter 執行 · Esc 取消）`
      : mode === "search"
        ? ` 搜尋 › ${state.query}█`
        : state.query
          ? ` 篩選 › ${state.query}（Esc 清除）`
          : " 快捷鍵 p o c e d s v · Tab 搜尋";
}

function moveSel(d: number) {
  const n = filtered().length;
  if (n === 0) return;
  sel = (sel + d + n) % n;
  lastDetailId = "";
  refresh();
}

function runCmd(c?: Cmd) {
  if (!c) return;
  if (state.running) {
    pushLog("已有命令在執行，按 c 取消");
    refresh();
    return;
  }
  if (c.prompt) {
    // 需要輸入的命令（搜尋、播放）：先進輸入模式，Enter 才執行。
    mode = "prompt";
    promptCmd = c;
    promptBuf = "";
    refresh();
    return;
  }
  mode = "browse";
  runCli(c.args, () => refresh());
  refresh();
}

function quit() {
  try {
    renderer.destroy();
  } catch {}
  process.exit(0);
}

renderer.keyInput.on("keypress", (e: any) => {
  const name = String(e?.name ?? "").toLowerCase();
  const seq: string = e?.sequence ?? "";
  if (e?.ctrlKey && name === "c") return quit();
  if (name === "escape") {
    mode = "browse";
    state.query = "";
    promptBuf = "";
    promptCmd = null;
    sel = 0;
    lastListSig = "";
    lastDetailId = "";
    return refresh();
  }
  if (name === "tab") {
    mode = mode === "search" ? "browse" : "search";
    return refresh();
  }
  // 日誌捲動（任何模式都可用）：PgUp/PgDn 十行，End 回到最新。
  if (name === "pageup") return scrollLogsBy(-10);
  if (name === "pagedown") return scrollLogsBy(10);
  if (name === "end") {
    try {
      logScroll.scrollTo(Number.POSITIVE_INFINITY);
    } catch {}
    return;
  }
  if (name === "home") {
    try {
      logScroll.scrollTo(0);
    } catch {}
    return;
  }
  if (name === "up" || (mode === "browse" && seq === "k")) return moveSel(-1);
  if (name === "down" || (mode === "browse" && seq === "j")) return moveSel(1);
  if (name === "return" || name === "enter") {
    if (mode === "prompt" && promptCmd) {
      const q = promptBuf.trim();
      const cmd = promptCmd;
      mode = "browse";
      promptBuf = "";
      promptCmd = null;
      if (q) runCli([...cmd.args, q], () => refresh());
      return refresh();
    }
    return runCmd(selectedCmd());
  }

  if (mode === "prompt") {
    if (name === "backspace" || seq === "\x7f" || seq === "\x08") {
      promptBuf = promptBuf.slice(0, -1);
      return refresh();
    }
    if (seq.length >= 1 && seq >= " ") {
      promptBuf += seq;
      return refresh();
    }
    return;
  }

  if (mode === "search") {
    if (name === "backspace" || seq === "\x7f" || seq === "\x08") {
      state.query = state.query.slice(0, -1);
      sel = 0;
      lastListSig = "";
      lastDetailId = "";
      return refresh();
    }
    if (seq.length === 1 && seq >= " ") {
      state.query += seq;
      sel = 0;
      lastListSig = "";
      lastDetailId = "";
      return refresh();
    }
    return;
  }

  // 瀏覽模式
  if (seq === "q") return quit();
  if (seq === "c" && state.running) {
    cancelRun();
    return refresh();
  }
  if (seq === "c" && pipe.running) {
    cancelExternal().then(() => refresh());
    pushLog("[TUI] 已送出取消（GUI/引擎 pipeline）");
    return refresh();
  }
  const hot = COMMANDS.find((c) => c.hotkey === seq);
  if (hot) return runCmd(hot);
  if (seq.length === 1 && seq >= " ") {
    mode = "search";
    state.query = seq;
    sel = 0;
    lastListSig = "";
    lastDetailId = "";
    return refresh();
  }
});

ensureExe();
pushLog("[TUI] playlist-admin OpenTUI（薄客戶端，邏輯走 Dart 引擎 exe）");
pushLog(
  getExe()
    ? `[TUI] 引擎：${getExe()}`
    : "[TUI] 找不到引擎 exe：先 flutter build windows 或安裝正式版，或設 PA_EXE",
);
pushLog("[TUI] 用 ↑↓ 選命令，Enter 執行；執行中按 c 取消");
refresh();
setInterval(refresh, 200);
