#!/usr/bin/env python3
"""
gen_page.py — 抓上游账号，生成 ShareID 能解析的静态 HTML

用于 GitHub Pages 方案：不需要服务器，不需要 Worker。
Actions 定时跑本脚本，把结果 commit 到仓库，Pages 直接托管。

输出：
  docs/index.html    —— 数据源主页（IPA 指向这里）
  docs/data.json     —— 同时存一份结构化数据，方便排查

用法：
  python3 gen_page.py                 # 抓上游并生成
  python3 gen_page.py --seed seed.json # 上游挂了用种子
"""

import argparse
import json
import os
import re
import sys
import urllib.request
from datetime import datetime, timezone, timedelta

UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) "
      "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")

SOURCES = [
    "https://www.taozi55.com/gongxiang/",
]

RE_ACC = re.compile(r'(?s)<li class="acc">(.*?)</li>')
RE_TAG = re.compile(r'(?s)class="acc-tag">(.*?)<')
RE_OK = re.compile(r'(?s)class="acc-ok">(.*?)<')
RE_COPY = re.compile(r'(?s)data-copy="(.*?)"')
RE_TIME = re.compile(r'来源检测时间\s*([0-9:\- ]+)')
RE_UPDATED = re.compile(r'更新于\s*([0-9]{1,2}:[0-9]{2})')

TZ = timezone(timedelta(hours=8))


def esc(s):
    return (str(s or "")
            .replace("&", "&amp;").replace("<", "&lt;")
            .replace(">", "&gt;").replace('"', "&quot;"))


def fetch(url):
    req = urllib.request.Request(url)
    req.add_header("User-Agent", UA)
    req.add_header("Accept", "text/html,application/xhtml+xml")
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode("utf-8", "replace")


def parse(html):
    accounts = []
    for item in RE_ACC.findall(html):
        cp = RE_COPY.findall(item)
        if len(cp) < 2:
            continue
        tag = RE_TAG.search(item)
        ok = RE_OK.search(item)
        t = RE_TIME.search(item)
        accounts.append({
            "account": cp[0],
            "password": cp[1],
            "region": tag.group(1) if tag else "未标注地区",
            "status": ok.group(1) if ok else "可用",
            "checkedAt": t.group(1).strip() if t else "",
        })
    upd = RE_UPDATED.search(html)
    return accounts, (upd.group(1) if upd else "")


def render(accounts, updated_at, note=""):
    rows = []
    for i, a in enumerate(accounts, 1):
        acc = esc(a["account"])
        pwd = esc(a["password"])
        rows.append(
            '<li class="acc">'
            f'<p class="acc-head"><span class="acc-no">{i:02d}</span>'
            f'<span class="acc-tag">{esc(a["region"])}</span>'
            f'<span class="acc-ok">{esc(a["status"])}</span></p>'
            '<div class="acc-row"><span class="acc-k">账号</span>'
            f'<span class="acc-v">{acc}</span>'
            f'<button type="button" class="acc-btn" data-copy="{acc}">复制账号</button></div>'
            '<div class="acc-row"><span class="acc-k">密码</span>'
            f'<span class="acc-v">{pwd}</span>'
            f'<button type="button" class="acc-btn" data-copy="{pwd}">复制密码</button></div>'
            + (f'<p class="meta">来源检测时间 {esc(a["checkedAt"])}</p>' if a["checkedAt"] else "")
            + '</li>'
        )

    note_html = f'<p class="meta">{esc(note)}</p>' if note else ""
    return (
        '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<title>共享 Apple ID</title>'
        '<style>'
        'body{font-family:-apple-system,sans-serif;margin:0;padding:16px;background:#f5f5f7}'
        '.acc{list-style:none;background:#fff;border-radius:12px;padding:14px;margin:0 0 12px}'
        '.acc-head{display:flex;gap:8px;margin:0 0 10px}'
        '.acc-tag,.acc-ok{font-size:12px;padding:2px 8px;border-radius:6px;background:#eef}'
        '.acc-ok{background:#e8f7ee;color:#137a3f}'
        '.acc-row{display:flex;align-items:center;gap:8px;margin:6px 0}'
        '.acc-k{color:#888;font-size:12px;width:36px}'
        '.acc-v{flex:1;font-family:ui-monospace,monospace;font-size:13px}'
        '.acc-btn{font-size:12px;padding:4px 10px;border:0;border-radius:6px;background:#007aff;color:#fff}'
        '.meta{color:#888;font-size:12px}ul{padding:0;margin:0}'
        '</style></head><body>'
        f'<p class="meta">更新于 {esc(updated_at)}</p>{note_html}<ul>'
        + "".join(rows) +
        '</ul></body></html>'
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="docs")
    ap.add_argument("--seed")
    a = ap.parse_args()

    os.makedirs(a.out, exist_ok=True)

    accounts = []
    updated = ""
    note = ""

    for src in SOURCES:
        try:
            html = fetch(src)
            accs, upd = parse(html)
            if accs:
                accounts = accs
                updated = upd
                print(f"✓ {src} -> {len(accs)} 条")
                break
            print(f"✗ {src} -> 0 条", file=sys.stderr)
        except Exception as e:
            print(f"✗ {src} -> {e}", file=sys.stderr)

    if not accounts and a.seed and os.path.exists(a.seed):
        with open(a.seed, encoding="utf-8") as f:
            data = json.load(f)
        accounts = data.get("accounts", data) if isinstance(data, dict) else data
        note = f"上游不可达，使用上次缓存（{len(accounts)} 条）"
        print(f"⚠ 回退到种子 {len(accounts)} 条")

    if not accounts:
        print("error: 没有任何数据，不覆盖现有页面", file=sys.stderr)
        return 1

    now = datetime.now(TZ)
    if not updated:
        updated = now.strftime("%H:%M")

    html = render(accounts, updated, note)
    with open(os.path.join(a.out, "index.html"), "w", encoding="utf-8") as f:
        f.write(html)

    with open(os.path.join(a.out, "data.json"), "w", encoding="utf-8") as f:
        json.dump({
            "updatedAt": updated,
            "generatedAt": now.isoformat(),
            "count": len(accounts),
            "accounts": accounts,
        }, f, ensure_ascii=False, indent=1)

    # 同时更新种子，下次上游挂了能兜底
    with open(os.path.join(a.out, "seed.json"), "w", encoding="utf-8") as f:
        json.dump({"accounts": accounts}, f, ensure_ascii=False, indent=1)

    print(f"生成 {a.out}/index.html  ({len(accounts)} 条, 更新于 {updated})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
