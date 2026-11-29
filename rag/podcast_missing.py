#!/usr/bin/env python3
"""Podcast 缺集估算（唯一真相來源）。

Dart 端字元正規化（RegExp 的 \\p{L}／手寫區段）與 Python 的 str.isalnum()
語意對不上，實測會把 0 缺誤判成 256 缺。這支腳本用 isalnum() 直接比對，
Dart 只負責顯示 JSON 結果。

輸出（stdout，UTF-8 JSON）：
  [{"show": str, "rss": int, "local": int, "missing": int, "bytes": int}, ...]
"""
from __future__ import annotations

import json
import os
import re
import sys
import urllib.request

AUDIO_EXT = ('.mp3', '.wav', '.m4a', '.flac', '.aac', '.opus')
UA = 'Mozilla/5.0'
DEFAULT_BYTES = 30 * 1024 * 1024  # 無 length 也無 duration 時，當 30 分鐘


def norm(s: str) -> str:
    """與 Python 的 isalnum() 一致：字母與數字以外的全濾掉。"""
    s = s.lower().replace('/', '_').replace('\\', '_')
    return ''.join(ch for ch in s if ch.isalnum())


def fetch(url: str) -> str:
    req = urllib.request.Request(url, headers={'User-Agent': UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode('utf-8', 'replace')


def parse_items(xml: str):
    """回傳 [(正規化標題, 原始標題, 位元組)]。"""
    out = []
    for m in re.finditer(r'<item>(.*?)</item>', xml, re.S):
        item = m.group(1)
        t = re.search(r'<title>(.*?)</title>', item, re.S)
        if not t:
            continue
        raw = t.group(1).replace('<![CDATA[', '').replace(']]>', '').strip()
        key = norm(raw)
        if not key:
            continue
        size = 0
        ln = re.search(r'length="(\d+)"', item)
        if ln:
            size = int(ln.group(1) or 0)
        else:
            du = re.search(
                r'<itunes:duration>(\d+):(\d+):(\d+)</itunes:duration>', item)
            if du:
                secs = int(du.group(1)) * 3600 + int(du.group(2)) * 60 + int(du.group(3))
                size = secs // 60 * 1024 * 1024 // 2  # 約 1MB/分鐘
        out.append((key, raw, size or DEFAULT_BYTES))
    return out


def local_names(d: str) -> set[str]:
    if not os.path.isdir(d):
        return set()
    names = set()
    for f in os.listdir(d):
        stem, _ = os.path.splitext(f)
        n = norm(stem)
        if n:
            names.add(n)
    return names


def main() -> int:
    cfg_path = os.path.join(
        os.environ.get('PA_BASE_PATH')
        or os.path.join(os.path.expanduser('~'), 'Music', 'playlist-admin'),
        'config.json')
    with open(cfg_path, encoding='utf-8') as fh:
        cfg = json.load(fh)
    subs = cfg.get('podcast_subscriptions') or {}
    base = os.path.join(os.path.dirname(cfg_path), 'podcasts')

    rows = []
    for show, url in subs.items():
        u = (url or '').lower()
        if not (u.startswith('http://') or u.startswith('https://')):
            continue  # 本機路徑型訂閱（補習班音檔）不是 RSS
        local = local_names(os.path.join(base, show))
        try:
            items = parse_items(fetch(url))
        except Exception as exc:  # 網路/解析失敗不應讓整支腳本掛掉
            rows.append({'show': show, 'rss': 0, 'local': len(local),
                         'missing': 0, 'bytes': 0, 'error': str(exc)[:120]})
            continue
        missing = 0
        size = 0
        for key, _raw, nbytes in items:
            if key in local:
                continue
            hit = False
            for n in local:
                if key in n or n in key:
                    hit = True
                    break
            if hit:
                continue
            missing += 1
            size += nbytes
        rows.append({'show': show, 'rss': len(items), 'local': len(local),
                     'missing': missing, 'bytes': size})

    out = sys.argv[1] if len(sys.argv) > 1 else None
    if out:
        with open(out, 'w', encoding='utf-8') as fh:
            json.dump(rows, fh, ensure_ascii=False)
    else:
        sys.stdout.buffer.write(
            json.dumps(rows, ensure_ascii=False).encode('utf-8') + b'\n')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())