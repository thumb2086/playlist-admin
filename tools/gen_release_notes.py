#!/usr/bin/env python3
"""從 tagged commit 的訊息擷取「更新說明」區塊，驗證通過才產出 Release body。

規則（CI 發行閘門）：
- 被 tag 的那個 commit，其訊息必須包含更新說明區塊，例如：

      feat(...)：...

      更新說明：
      - 新增 ○○
      - 修正 □□

  標題也接受英文 `Release-Notes:`（git trailer 慣例）。
- 有區塊且內容非空 → 寫出 release_notes.md（`## 更新內容` + 條列），
  workflow 以此作為 GitHub Release body，App 更新後抓這份跳出說明。
- 沒有區塊（或只有 TODO 這類佔位字）→ exit 1 中斷發行：
  沒附更新內容的 tag 不會建置、不會發 Release。

本機在打 tag 前先自查：
    python tools/gen_release_notes.py --out release_notes.md
    python tools/gen_release_notes.py --message-file <commit訊息檔>
"""
import argparse
import os
import re
import subprocess
import sys

# Use explicit Unicode character for full-width colon to avoid source encoding issues
_FULLWIDTH_COLON = "\uFF1A"
# Properly escape the full-width colon for regex character class
BLOCK_RE = re.compile(r"(更新說明|Release-Notes)[" + re.escape(_FULLWIDTH_COLON) + r":]", re.MULTILINE)
BULLET_RE = re.compile(r"^([-*+•]|\d+[.)])\s+")
TRAILER_RE = re.compile(r"^[A-Za-z][\w-]*:\s")
PLACEHOLDERS = {"", "todo", "tbd", "n/a", "none", "無", "待補", "稍後補"}


def git(repo, *args):
    # Windows 主控台是 cp950，commit 訊息是 UTF-8，必須吃 bytes 再以 UTF-8 解碼
    # 使用 git 的配置強制 UTF-8 輸出
    env = os.environ.copy()
    env["LC_ALL"] = "C.UTF-8"
    env["LANG"] = "C.UTF-8"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    
    # 強制 git 使用 UTF-8
    cmd = ["git", "-C", repo, "-c", "i18n.logOutputEncoding=UTF-8", "-c", "i18n.commitEncoding=UTF-8", *args]
    r = subprocess.run(
        cmd,
        capture_output=True, timeout=60, env=env,
    )
    if r.returncode != 0:
        print(f"DEBUG git failed: returncode={r.returncode}, stderr={r.stderr}", file=sys.stderr)
        return ""
    # Decode as UTF-8 explicitly
    decoded = (r.stdout or b"").decode("utf-8", errors="replace")
    print(f"DEBUG git stdout: {repr(decoded[:500])}", file=sys.stderr)
    return decoded


def strip_bullet(s):
    return BULLET_RE.sub("", s.strip()).strip()


def extract_items(message):
    print(f"DEBUG extract_items: message length={len(message)}", file=sys.stderr)
    print(f"DEBUG extract_items: message={repr(message[:500])}", file=sys.stderr)
    lines = message.splitlines()
    for i, raw in enumerate(lines):
        stripped = raw.strip()
        m = BLOCK_RE.search(stripped)
        print(f"DEBUG line {i}: stripped={repr(stripped)}, match={m is not None}", file=sys.stderr)
        if not m:
            continue
        items = []
        # The matched line contains the header, extract the rest after the colon
        header_end = m.end()
        rest = stripped[header_end:].strip()
        if rest:
            items.append(strip_bullet(rest))
        for raw2 in lines[i + 1:]:
            s = raw2.strip()
            if not s:
                if items:
                    break
                continue
            if items and TRAILER_RE.match(s):
                break
            items.append(strip_bullet(s))
        return [t for t in items
                if t.lower() not in PLACEHOLDERS]
    return []


def main():
    ap = argparse.ArgumentParser(description="擷取 tagged commit 的更新說明區塊")
    ap.add_argument("--tag", default="HEAD", help="被 tag 的 commit（預設 HEAD）")
    ap.add_argument("--out", default="release_notes.md", help="輸出檔")
    ap.add_argument("--message-file", default="",
                    help="直接讀訊息檔（本機自查/測試用，不查 git）")
    ap.add_argument("--repo", default=".", help="repo 路徑")
    args = ap.parse_args()

    if args.message_file:
        # Try multiple encodings to handle BOM and different encodings
        for enc in ("utf-8-sig", "utf-8", "utf-16", "cp950"):
            try:
                with open(args.message_file, "r", encoding=enc) as f:
                    message = f.read()
                print(f"DEBUG: read message_file with encoding={enc}", file=sys.stderr)
                break
            except UnicodeDecodeError:
                continue
        else:
            # Fallback: read as bytes and decode with replace
            with open(args.message_file, "rb") as f:
                message = f.read().decode("utf-8", errors="replace")
            print("DEBUG: read message_file with fallback utf-8 replace", file=sys.stderr)
    else:
        message = git(args.repo, "log", "-1", "--pretty=format:%B", args.tag)

    # Strip BOM if present
    if message.startswith("\ufeff"):
        message = message[1:]

    items = extract_items(message)
    if not items:
        # 驗證失敗絕不留下舊檔假裝通過
        if os.path.exists(args.out):
            os.remove(args.out)
        print("ERROR: tagged commit 缺少更新說明區塊，阻擋發行。", file=sys.stderr)
        print("請在該 commit 的訊息加上（標題與內文都要）：", file=sys.stderr)
        print("更新說明：", file=sys.stderr)
        print("- <這版改了什麼>", file=sys.stderr)
        print("- <或修正了什麼>", file=sys.stderr)
        return 1

    body = "## 更新內容\n\n" + "\n".join(f"* {t}" for t in items) + "\n"
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(body)
    print(f"wrote {args.out}: {len(items)} release-note items")
    return 0


if __name__ == "__main__":
    sys.exit(main())
