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
  cancelRun,
  ensureExe,
  filtered,
  getExe,
  grouped,
  pushLog,
  runCli,
  state,
  type Cmd,
} from "./core";

const FG = "#e6edf3";
const MUTED = "#8b949e";
const ACCENT = "#1DB954";
const ACCENT_SOFT = "#7ee2a0";
const BORDER = "#21262d";
const BG = "#0b0f14";
const PANEL = "#0d1117";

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

const statusBar = bar(1, "#12261a");
const progressBar = bar(1);
root.add(statusBar);
root.add(progressBar);

const body = new BoxRenderable(renderer, { flexDirection: "row", flexGrow: 1 });
root.add(body);

const listBox = new BoxRenderable(renderer, {
  width: 38,
  flexDirection: "column",
  backgroundColor: PANEL,
  border: true,
  borderColor: BORDER,
});
body.add(listBox);

const rightCol = new BoxRenderable(renderer, { flexDirection: "column", flexGrow: 1 });
body.add(rightCol);

const detailBox = new BoxRenderable(renderer, {
  height: 6,
  flexDirection: "column",
  backgroundColor: PANEL,
  border: true,
  borderColor: BORDER,
});
rightCol.add(detailBox);

const logScroll: any = new ScrollBoxRenderable(renderer, {
  flexGrow: 1,
  backgroundColor: BG,
  border: true,
  borderColor: BORDER,
});
rightCol.add(logScroll);

const hintBar = bar(1, "#12261a");
const inputBar = bar(1);
root.add(hintBar);
root.add(inputBar);

let sel = 0;
let mode: "browse" | "search" = "browse";
let renderedLogs = 0;
const logNodes: any[] = [];
let lastListSig = "";
let lastDetailId = "";
let lastStatusSig = "";

function colorFor(line: string): string {
  if (line.includes("❌") || /失敗|錯誤|error/i.test(line)) return "#ff7b72";
  if (line.includes("✅") || /成功|完成|已達標/.test(line)) return ACCENT_SOFT;
  if (line.startsWith("$ ")) return "#79c0ff";
  if (line.includes("[TUI]")) return "#d2a8ff";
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
  let idx = 0;
  for (const g of grouped(list)) {
    listBox.add(
      new TextRenderable(renderer, {
        content: `── ${g.category} ──`,
        fg: ACCENT_SOFT,
        backgroundColor: PANEL,
      }),
    );
    for (const c of g.items) {
      const on = idx === sel;
      const marker = on ? "›" : " ";
      const hot = c.hotkey ? ` [${c.hotkey}]` : "";
      listBox.add(
        new TextRenderable(renderer, {
          content: `${marker} ${c.label}${hot}`,
          fg: on ? "#06280f" : FG,
          backgroundColor: on ? ACCENT : PANEL,
        }),
      );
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
  const lines: [string, string][] = [
    [`▶ ${c.label}`, ACCENT_SOFT],
    [`分類：${c.category}${c.hotkey ? `  ·  快捷鍵 ${c.hotkey}` : ""}`, FG],
    [c.desc, MUTED],
    [`指令：playlist-admin ${c.args.join(" ")}`, FG],
    [`引擎：${exe}`, MUTED],
  ];
  for (const [content, fg] of lines) {
    detailBox.add(new TextRenderable(renderer, { content: ` ${content}`, fg, backgroundColor: PANEL }));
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
  try {
    logScroll.scrollTo(Number.POSITIVE_INFINITY);
  } catch {}
  try {
    (logScroll as any).scrollTop = 999999;
  } catch {}
}

function progressText(): string {
  const p = state.progress;
  if (p) {
    const filled = Math.max(0, Math.min(24, Math.round((p.pct / 100) * 24)));
    const barStr = "█".repeat(filled) + "░".repeat(24 - filled);
    const label = p.label.length > 48 ? p.label.slice(0, 48) + "…" : p.label;
    return ` 進度 ${barStr} ${Math.round(p.pct)}% (${p.done}/${p.total}) ${label}`;
  }
  if (state.running) return ` 執行中：${state.lastCmd} …`;
  return " 就緒";
}

function refresh() {
  const list = filtered();
  if (sel >= list.length) sel = Math.max(0, list.length - 1);
  const sig = `${state.running}|${state.lastExit}|${getExe() ? 1 : 0}`;
  if (sig !== lastStatusSig) {
    lastStatusSig = sig;
    statusBar.content =
      ` playlist-admin TUI   ${state.running ? "● 執行中 " + state.lastCmd : "○ 就緒"}` +
      `   引擎${getExe() ? "OK" : "未找到"}   exit=${state.lastExit ?? "-"}`;
  }
  progressBar.content = progressText();
  renderList();
  renderDetail();
  appendLogs();
  hintBar.content =
    " ↑↓/jk 選擇 · Enter 執行 · Tab 搜尋 · Esc 清除 · c 取消/檢查 · q 離開 ";
  inputBar.content =
    mode === "search"
      ? ` 搜尋> ${state.query}█`
      : state.query
        ? ` 篩選：${state.query}（Esc 清除）`
        : " 按 Tab 搜尋，或直接用快捷鍵 p/o/c/e/d/s/v";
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
    sel = 0;
    lastListSig = "";
    lastDetailId = "";
    return refresh();
  }
  if (name === "tab") {
    mode = mode === "search" ? "browse" : "search";
    return refresh();
  }
  if (name === "up" || (mode === "browse" && seq === "k")) return moveSel(-1);
  if (name === "down" || (mode === "browse" && seq === "j")) return moveSel(1);
  if (name === "return" || name === "enter") return runCmd(selectedCmd());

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
