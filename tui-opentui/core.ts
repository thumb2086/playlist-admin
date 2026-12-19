// playlist-admin OpenTUI 薄客戶端核心
// 邏輯全在 Dart 引擎；這個檔只負責找 exe、spawn、串流 stdout、解析進度。
import { spawn, type ChildProcessWithoutNullStreams } from "child_process";
import { existsSync } from "fs";
import * as os from "os";
import * as path from "path";

export interface Cmd {
  id: string;
  label: string;
  category: string;
  desc: string;
  args: string[];
  /** 快速鍵（單字元，瀏覽模式下按下直接執行） */
  hotkey?: string;
}

export const COMMANDS: Cmd[] = [
  { id: "pipeline", label: "音樂同步", category: "同步", desc: "下載新歌、補 metadata／歌詞／封面、LUFS（完整音樂 pipeline）", args: ["pipeline"], hotkey: "p" },
  { id: "podcast", label: "Podcast 同步", category: "同步", desc: "下載新集數、逐字稿辨識、重建 RAG 索引", args: ["podcast"], hotkey: "o" },
  { id: "check", label: "缺漏檢查", category: "同步", desc: "只檢查還缺幾首／幾集與流量預估，不下載任何東西", args: ["check"], hotkey: "c" },
  { id: "estimate", label: "用量預估", category: "同步", desc: "估計還需要多少網路流量與磁碟空間", args: ["estimate"], hotkey: "e" },
  { id: "lyrics", label: "歌詞下載", category: "維護", desc: "批次下載全庫歌詞存成 .lrc", args: ["lyrics", "download"] },
  { id: "organize", label: "整理音樂庫", category: "維護", desc: "歌單內的歌留原位，其餘移到未分類並重寫歌單", args: ["organize"] },
  { id: "artwork", label: "補嵌封面", category: "維護", desc: "掃全庫補上內嵌封面（已有封面自動跳過）", args: ["artwork"] },
  { id: "doctor", label: "健康檢查", category: "維護", desc: "逐字稿覆蓋率、音檔完整性、STT 額度快速檢查", args: ["doctor", "--fast"], hotkey: "d" },
  { id: "status", label: "狀態總覽", category: "系統", desc: "版本、音樂庫與設定摘要", args: ["status"], hotkey: "s" },
  { id: "favorite", label: "收藏清單", category: "系統", desc: "列出收藏的歌曲", args: ["favorite", "list"] },
  { id: "version", label: "版本", category: "系統", desc: "CLI 與 GUI 版本（不一致會警告）", args: ["version"], hotkey: "v" },
];

export interface Progress {
  done: number;
  total: number;
  pct: number;
  label: string;
}

export const state = {
  logs: [] as string[],
  query: "",
  running: false,
  exe: null as string | null,
  exeChecked: false,
  progress: null as Progress | null,
  lastCmd: "",
  lastExit: null as number | null,
  startedAt: 0,
};

let currentChild: ChildProcessWithoutNullStreams | null = null;

// 順序：明確指定 → 正式安裝版（per-user）→ 開發版建置 → 目前工作目錄相對建置。
const EXE_CANDIDATES = [
  process.env.PA_EXE,
  path.join(
    process.env.LOCALAPPDATA ?? path.join(os.homedir(), "AppData/Local"),
    "Programs/playlist-admin/playlist-admin.exe",
  ),
  path.join(
    os.homedir(),
    "Desktop/thumb/01_Active/playlist-admin/src/build/windows/x64/runner/Release/playlist-admin.exe",
  ),
  path.join(process.cwd(), "build/windows/x64/runner/Release/playlist-admin.exe"),
].filter((p): p is string => !!p);

export function ensureExe(): string | null {
  if (state.exeChecked) return state.exe;
  state.exeChecked = true;
  for (const cand of EXE_CANDIDATES) {
    if (cand && existsSync(cand)) {
      state.exe = cand;
      return cand;
    }
  }
  return null;
}

export function getExe(): string | null {
  return state.exe;
}

export function pushLog(line: string) {
  state.logs.push(line);
  // 進度解析：[n/total] 或百分比
  const m = line.match(/\[(\d+)\s*\/\s*(\d+)\]/);
  if (m) {
    const done = Number(m[1]);
    const total = Number(m[2]);
    if (total > 0) {
      state.progress = { done, total, pct: Math.min(100, (done / total) * 100), label: line.trim() };
    }
  } else {
    const p = line.match(/(\d+(?:\.\d+)?)\s*%/);
    if (p && /進度|progress|完成|building|索引/i.test(line)) {
      const pct = Math.min(100, Number(p[1]));
      state.progress = { done: Math.round(pct), total: 100, pct, label: line.trim() };
    }
  }
  if (state.logs.length > 10000) state.logs.splice(0, state.logs.length - 10000);
}

export function filtered(): Cmd[] {
  const q = state.query.trim().toLowerCase();
  if (!q) return COMMANDS;
  return COMMANDS.filter(
    (c) =>
      c.label.toLowerCase().includes(q) ||
      c.desc.toLowerCase().includes(q) ||
      c.category.toLowerCase().includes(q) ||
      c.args.join(" ").toLowerCase().includes(q),
  );
}

/** 依分類分組（保留 COMMANDS 出現順序） */
export function grouped(list: Cmd[]): { category: string; items: Cmd[] }[] {
  const out: { category: string; items: Cmd[] }[] = [];
  for (const c of list) {
    let g = out.find((x) => x.category === c.category);
    if (!g) {
      g = { category: c.category, items: [] };
      out.push(g);
    }
    g.items.push(c);
  }
  return out;
}

export function cancelRun(): boolean {
  if (currentChild && !currentChild.killed) {
    try {
      currentChild.kill();
      pushLog("[TUI] 已取消執行中的命令");
      return true;
    } catch {
      return false;
    }
  }
  return false;
}

export function runCli(args: string[], onDone?: (code: number | null) => void) {
  const exe = ensureExe();
  if (!exe) {
    pushLog("找不到 playlist-admin.exe，請先 flutter build windows 或安裝正式版");
    onDone?.(null);
    return;
  }
  if (state.running) {
    pushLog("已有命令在執行，先按 c 取消或等它完成");
    onDone?.(null);
    return;
  }
  state.running = true;
  state.progress = null;
  state.lastExit = null;
  state.startedAt = Date.now();
  const cmd = COMMANDS.find((c) => c.args.join(" ") === args.join(" "));
  state.lastCmd = cmd ? cmd.label : args.join(" ");
  pushLog(`$ playlist-admin ${args.join(" ")}`);
  const child = spawn(exe, [], {
    env: { ...process.env, PA_CLI_ARGS: JSON.stringify(args) },
    windowsHide: true,
  });
  currentChild = child;
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  let buf = "";
  const onData = (d: string) => {
    buf += d;
    let idx: number;
    while ((idx = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, idx).replace(/\r$/, "");
      buf = buf.slice(idx + 1);
      if (line.trim().length > 0) pushLog(line);
    }
  };
  child.stdout.on("data", onData);
  child.stderr.on("data", onData);
  child.on("close", (code) => {
    if (buf.trim().length > 0) pushLog(buf.trim());
    buf = "";
    state.running = false;
    state.lastExit = code;
    if (currentChild === child) currentChild = null;
    const secs = state.startedAt ? Math.round((Date.now() - state.startedAt) / 1000) : 0;
    pushLog(`[TUI] 結束：代碼 ${code ?? '無'}（${secs} 秒）`);
    onDone?.(code);
  });
  child.on("error", (err) => {
    pushLog(`[TUI] 無法啟動引擎：${err.message}`);
    state.running = false;
    if (currentChild === child) currentChild = null;
    onDone?.(null);
  });
}
