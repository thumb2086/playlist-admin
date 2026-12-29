#!/usr/bin/env node
// playlist-admin MCP server（ArtCraft 式）：讓 AI 直接調用桌面版能力。
// 播放控制走 GUI 的 loopback 控制伺服器（127.0.0.1:15488 起，不經隧道）；
// status/doctor 走 CLI 引擎 exe、rag/study 走同包 cli/index.js。
// 協定面不用 console.log（stdout 是 MCP 傳輸通道），日誌一律走 stderr。
import { execSync, spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import { z } from 'zod';

const here = path.dirname(fileURLToPath(import.meta.url));
const pkgRoot = path.dirname(here);

function pkgVersion() {
  try {
    return (
      JSON.parse(fs.readFileSync(path.join(pkgRoot, 'package.json'), 'utf8'))
        .version || '0.0.0'
    );
  } catch {
    return '0.0.0';
  }
}

// ── 設定 / Token 解析（每次呼叫重讀，Token 輪替不用重啟 MCP）──────────────
function dataBase() {
  return (
    process.env.PA_BASE_PATH ||
    path.join(os.homedir(), 'Music', 'playlist-admin')
  );
}

function readConfig() {
  const base = dataBase();
  for (const f of [
    path.join(base, 'data', 'config.json'),
    path.join(base, 'config.json'),
  ]) {
    try {
      return JSON.parse(fs.readFileSync(f, 'utf8'));
    } catch {}
  }
  return {};
}

function token() {
  const raw = readConfig().sync_server_token || '';
  if (!raw.startsWith('dpapi:')) return raw;
  // R42：sync_server_token 已納入 DPAPI 加密（與 app 內其他憑證一致）。
  // MCP 在 app 外讀 config.json，需自行解密——同使用者＋同機的 Windows
  // ProtectedData（CurrentUser 範圍），與 app 的 SecretProtector 語意相同。
  try {
    const b64 = raw.slice('dpapi:'.length);
    return execSync(
      `powershell -NoProfile -Command "Add-Type -AssemblyName System.Security; [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String('${b64}'), $null, 'CurrentUser'))"`,
      { encoding: 'utf8' }
    ).trim();
  } catch (e) {
    console.error('[mcp] sync token 解密失敗（換機器或帳號？）：', e.message);
    return '';
  }
}

// ── 本機 HTTP（控制伺服器 15488 起、同步伺服器 15487 起，自動探測埠位）──
let cachedControlPort = 0;
let cachedSyncPort = 0;

function httpJson(port, method, urlPath, body) {
  return new Promise((resolve, reject) => {
    const data = body ? JSON.stringify(body) : null;
    const req = http.request(
      {
        host: '127.0.0.1',
        port,
        path: urlPath,
        method,
        timeout: 10000,
        headers: {
          'x-sync-token': token(),
          ...(data
            ? {
                'content-type': 'application/json',
                'content-length': Buffer.byteLength(data),
              }
            : {}),
        },
      },
      (res) => {
        let t = '';
        res.on('data', (c) => (t += c));
        res.on('end', () => {
          let j = null;
          try {
            j = JSON.parse(t);
          } catch {}
          resolve({ status: res.statusCode, body: j, text: t });
        });
      },
    );
    req.on('timeout', () => req.destroy(new Error('timeout')));
    req.on('error', reject);
    if (data) req.write(data);
    req.end();
  });
}

async function probePort(base, testPath) {
  for (let p = base; p < base + 8; p++) {
    try {
      const r = await httpJson(p, 'GET', testPath);
      if (r.status === 200 || r.status === 401) return p;
    } catch {}
  }
  return 0;
}

async function control(method, urlPath, body) {
  if (!cachedControlPort) {
    cachedControlPort = await probePort(15488, '/control/state');
  }
  if (!cachedControlPort) {
    throw new Error(
      '桌面 GUI 未啟動或同步伺服器未開啟（設定 → 手機同步）。控制伺服器與同步伺服器一起啟動。',
    );
  }
  try {
    const r = await httpJson(cachedControlPort, method, urlPath, body);
    if (r.status === 401) {
      cachedControlPort = 0;
      throw new Error(
        'Token 不符：請確認 data/config.json 的 sync_server_token，或在 GUI 設定頁重新產生。',
      );
    }
    if (r.status >= 400) {
      throw new Error((r.body && r.body.error) || `HTTP ${r.status}`);
    }
    return r.body;
  } catch (e) {
    if (String(e.message || '').includes('ECONNREFUSED')) {
      cachedControlPort = 0;
      throw new Error(
        '連不到本機控制伺服器（GUI 未啟動或同步伺服器未開啟，請先開桌面版並在設定頁開啟手機同步）。',
      );
    }
    throw e;
  }
}

async function syncGet(urlPath) {
  if (!cachedSyncPort) {
    cachedSyncPort = await probePort(15487, '/api/ping');
  }
  if (!cachedSyncPort) {
    throw new Error('同步伺服器未啟動（GUI 設定 → 手機同步開啟）。');
  }
  try {
    const r = await httpJson(cachedSyncPort, 'GET', urlPath);
    if (r.status === 401) {
      cachedSyncPort = 0;
      throw new Error('Token 不符（見 data/config.json 的 sync_server_token）。');
    }
    if (r.status >= 400) {
      throw new Error((r.body && r.body.error) || `HTTP ${r.status}`);
    }
    return r.body;
  } catch (e) {
    if (String(e.message || '').includes('ECONNREFUSED')) {
      cachedSyncPort = 0;
      throw new Error('連不到同步伺服器（GUI 未啟動或同步未開啟）。');
    }
    throw e;
  }
}

// ── CLI 引擎定位與執行（與 cli/index.js 同-discovery）────────────────────
function exeCandidates(root) {
  return [
    path.join(root, 'playlist-admin.exe'),
    path.join(root, 'build', 'windows', 'x64', 'runner', 'Release', 'playlist-admin.exe'),
    path.join(root, 'build', 'windows', 'x64', 'runner', 'Debug', 'playlist-admin.exe'),
  ];
}

function findExe() {
  const dirs = [];
  if (process.env.PA_ROOT) dirs.push(process.env.PA_ROOT);
  // 開發版：cwd 往上找 pubspec.yaml
  let dir = process.cwd();
  for (;;) {
    if (fs.existsSync(path.join(dir, 'pubspec.yaml'))) {
      dirs.push(dir);
      break;
    }
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  // 安裝版：per-user 優先，其次系統目錄
  const lad =
    process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local');
  dirs.push(path.join(lad, 'Programs', 'playlist-admin'));
  dirs.push(path.join(lad, 'playlist-admin'));
  const pf = process.env.ProgramFiles || 'C:\\Program Files';
  const pfx = process.env['ProgramFiles(x86)'] || 'C:\\Program Files (x86)';
  dirs.push(path.join(pf, 'playlist-admin'), path.join(pfx, 'playlist-admin'));
  for (const d of dirs) {
    const hit = exeCandidates(d).find((c) => fs.existsSync(c));
    if (hit) return hit;
  }
  return null;
}

function runEngine(args, timeoutMs = 300000) {
  return new Promise((resolve, reject) => {
    const exe = findExe();
    if (!exe) {
      reject(
        new Error(
          '找不到 playlist-admin.exe（GUI 未安裝？或設 PA_ROOT 指向專案/安裝目錄）',
        ),
      );
      return;
    }
    const child = spawn(exe, [], {
      windowsHide: true,
      env: {
        ...process.env,
        PA_CLI_ARGS: JSON.stringify(args),
        ...(process.env.PA_ROOT ? {} : {}),
      },
    });
    let out = '';
    let err = '';
    const timer = setTimeout(() => {
      child.kill();
      reject(new Error(`引擎逾時（${Math.round(timeoutMs / 1000)} 秒）`));
    }, timeoutMs);
    child.stdout.on('data', (d) => (out += d));
    child.stderr.on('data', (d) => (err += d));
    child.on('error', (e) => {
      clearTimeout(timer);
      reject(e);
    });
    child.on('exit', (code) => {
      clearTimeout(timer);
      resolve({ code, stdout: out, stderr: err });
    });
  });
}

function runCliJs(args, timeoutMs = 300000) {
  return new Promise((resolve, reject) => {
    const script = path.join(pkgRoot, 'cli', 'index.js');
    const child = spawn(process.execPath, [script, ...args], {
      windowsHide: true,
    });
    let out = '';
    let err = '';
    const timer = setTimeout(() => {
      child.kill();
      reject(new Error(`逾時（${Math.round(timeoutMs / 1000)} 秒）`));
    }, timeoutMs);
    child.stdout.on('data', (d) => (out += d));
    child.stderr.on('data', (d) => (err += d));
    child.on('error', (e) => {
      clearTimeout(timer);
      reject(e);
    });
    child.on('exit', (code) => {
      clearTimeout(timer);
      resolve({ code, stdout: out, stderr: err });
    });
  });
}

// ── 工具結果包裝 ─────────────────────────────────────────────────────────
function ok(data) {
  return {
    content: [
      {
        type: 'text',
        text: typeof data === 'string' ? data : JSON.stringify(data, null, 2),
      },
    ],
  };
}

function fail(e) {
  return {
    isError: true,
    content: [{ type: 'text', text: `錯誤: ${e.message || e}` }],
  };
}

async function wrap(fn) {
  try {
    return ok(await fn());
  } catch (e) {
    return fail(e);
  }
}

function trimText(s, max = 8000) {
  const t = String(s || '').trim();
  return t.length > max ? t.slice(0, max) + '\n…（已截斷）' : t;
}

// ── 工具註冊 ─────────────────────────────────────────────────────────────
const server = new McpServer({ name: 'playlist-admin', version: pkgVersion() });

server.tool('now_playing', '目前播放狀態（曲名/歌手/進度/音量/佇列）', {}, async () =>
  wrap(() => control('GET', '/control/state')),
);

server.tool(
  'play',
  '播放（查字串：本機檔案優先，找不到走串流）',
  { query: z.string().describe('歌曲名或歌手 - 曲名') },
  async ({ query }) => wrap(() => control('POST', '/control/play', { query })),
);

server.tool(
  'play_playlist',
  '播放歌單（以歌單名，index 體會從第幾首開始，預設 0）',
  {
    name: z.string().describe('歌單名（不含 .m3u8）'),
    index: z.number().int().optional().describe('起始曲目索引，預設 0'),
  },
  async ({ name, index }) =>
    wrap(() =>
      control('POST', '/control/play-playlist', {
        name,
        index: index ?? 0,
      }),
    ),
);

server.tool('pause', '暫停播放', {}, async () =>
  wrap(() => control('POST', '/control/pause', {})),
);

server.tool('resume', '繼續播放', {}, async () =>
  wrap(() => control('POST', '/control/resume', {})),
);

server.tool('stop', '停止並清除目前曲目', {}, async () =>
  wrap(() => control('POST', '/control/stop', {})),
);

server.tool('next_track', '下一首', {}, async () =>
  wrap(() => control('POST', '/control/next', {})),
);

server.tool('previous_track', '上一首', {}, async () =>
  wrap(() => control('POST', '/control/previous', {})),
);

server.tool(
  'seek',
  '跳轉到指定秒數',
  { positionSec: z.number().describe('目標位置（秒）') },
  async ({ positionSec }) =>
    wrap(() => control('POST', '/control/seek', { positionSec })),
);

server.tool(
  'set_volume',
  '設定音量（0 到 1）',
  { value: z.number().min(0).max(1).describe('音量 0..1') },
  async ({ value }) => wrap(() => control('POST', '/control/volume', { value })),
);

server.tool('get_queue', '目前播放佇列（索引與曲目標題）', {}, async () =>
  wrap(() => control('GET', '/control/queue')),
);

server.tool(
  'search_library',
  '搜尋本機音樂庫與歌單名（關鍵字比對檔名）',
  { query: z.string().describe('搜尋關鍵字') },
  async ({ query }) =>
    wrap(() =>
      control('GET', `/control/search?q=${encodeURIComponent(query)}`),
    ),
);

server.tool('list_playlists', '列出全部歌單（名稱與 Spotify URL）', {}, async () =>
  wrap(() => syncGet('/api/playlists')),
);

server.tool(
  'get_lyrics',
  '取得歌曲歌詞（同步 LRC 與純文字）',
  {
    title: z.string().describe('曲名'),
    artist: z.string().optional().describe('歌手（可空）'),
  },
  async ({ title, artist }) =>
    wrap(() =>
      control(
        'GET',
        `/control/lyrics?title=${encodeURIComponent(title)}&artist=${encodeURIComponent(artist || '')}`,
      ),
    ),
);

server.tool('list_subscriptions', '列出 Podcast 訂閱（節目名與 RSS）', {}, async () =>
  wrap(() => control('GET', '/control/podcasts/subscriptions')),
);

server.tool(
  'search_podcasts',
  '搜尋 Podcast 節目（Apple Podcasts 目錄）',
  { query: z.string().describe('節目名關鍵字') },
  async ({ query }) =>
    wrap(() =>
      control(
        'GET',
        `/control/podcasts/search?q=${encodeURIComponent(query)}`,
      ),
    ),
);

server.tool(
  'pipeline_start',
  '啟動管線（music=音樂完整流程，podcast=Podcast 同步+RAG）。非同步：立即回傳，進度用 pipeline_status 查。',
  { target: z.enum(['music', 'podcast']).describe('管線目標') },
  async ({ target }) =>
    wrap(() => control('POST', '/control/pipeline/start', { target })),
);

server.tool(
  'pipeline_status',
  '管線狀態（執行中目標、進度、日誌尾段）',
  {},
  async () => wrap(() => control('GET', '/control/pipeline/status')),
);

server.tool('pipeline_cancel', '取消執行中的管線', {}, async () =>
  wrap(() => control('POST', '/control/pipeline/cancel', {})),
);

server.tool('cli_status', 'CLI 狀態摘要（音樂庫路徑/歌單數/版本）', {}, async () =>
  wrap(async () => {
    const r = await runEngine(['status']);
    return trimText(r.stdout || r.stderr);
  }),
);

server.tool(
  'cli_doctor',
  '音樂庫健康檢查（doctor）',
  { fast: z.boolean().optional().describe('快速模式（跳過慢速探測）') },
  async ({ fast }) =>
    wrap(async () => {
      const r = await runEngine(
        ['doctor', ...(fast ? ['--fast'] : [])],
        600000,
      );
      return trimText(r.stdout || r.stderr, 12000);
    }),
);

server.tool(
  'rag_query',
  '查詢 Podcast RAG 知識庫（逐字稿問答）',
  {
    question: z.string().describe('問題'),
    topK: z.number().int().optional().describe('取幾段證據，預設 5'),
    show: z.string().optional().describe('只查某節目（可空）'),
  },
  async ({ question, topK, show }) =>
    wrap(async () => {
      const args = [
        'rag',
        'query',
        question,
        '--topk',
        String(topK ?? 5),
        ...(show ? ['--show', show] : []),
        '--json',
      ];
      const r = await runCliJs(args, 300000);
      const t = trimText(r.stdout || r.stderr, 12000);
      try {
        return JSON.parse(t);
      } catch {
        return t;
      }
    }),
);

server.tool(
  'study_query',
  '查詢課程 RAG 知識庫（PDF/課本問答）',
  {
    question: z.string().describe('問題'),
    topK: z.number().int().optional().describe('取幾段證據，預設 5'),
    category: z.string().optional().describe('只查某分類（可空）'),
  },
  async ({ question, topK, category }) =>
    wrap(async () => {
      const args = [
        'study',
        'query',
        question,
        '--topk',
        String(topK ?? 5),
        ...(category ? ['--category', category] : []),
        '--json',
      ];
      const r = await runCliJs(args, 300000);
      const t = trimText(r.stdout || r.stderr, 12000);
      try {
        return JSON.parse(t);
      } catch {
        return t;
      }
    }),
);

// ── 啟動（stdio）─────────────────────────────────────────────────────────
const transport = new StdioServerTransport();
await server.connect(transport);
console.error(
  `[playlist-admin-mcp] 已啟動（stdio v${pkgVersion()}，資料目錄 ${dataBase()}）`,
);
