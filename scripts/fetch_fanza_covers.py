#!/usr/bin/env python3
"""按番号从 FANZA/DMM 图床取官方 package 大图(800×538)，落到图床的 jp/ 目录。

为什么要做这个：客户端原来是自己直连 pics.dmm.co.jp 取官图，
国内网络根本连不上，所以用户「一张官网图都没看见过」。
把官图预先生成到自家图床，客户端就不需要碰 DMM 了。

用法:  python3 fetch_fanza_covers.py <live_dir> [并发]
输出:  <live_dir>/jp/<pickcode>_s.jpg (560 宽)  +  <live_dir>/jp/<pickcode>.jpg (800 原生)
"""
import json, os, re, sys, subprocess
from concurrent.futures import ThreadPoolExecutor

try:
    from PIL import Image
except Exception:
    Image = None


def stub_sheet(path):
    """是不是「图还没印出来」那张占位图。

    4.434：以前这里只卡宽度 < 640，结果 DMM 那版 800×538 的灰板
    （灰底 + 白纸图标 + NOW PRINTING，十五 KB）尺寸完全合格，被当成官图
    收进了随包封面 —— 用户那屏 LTXDA 整片 NOW PRINTING 就是这 13 张。
    现在按内容判：整张一点颜色都没有（饱和度 ≈ 0）且又灰又亮 = 没有这张图。
    """
    if Image is None:
        return False
    try:
        im = Image.open(path).convert("RGB")
    except Exception:
        return True
    if im.size[0] < 640:
        return True
    im = im.resize((16, 16))
    px = list(im.getdata())
    sat = sum((max(q) - min(q)) / (max(q) or 1) for q in px) / len(px)
    ls = [(r * 3 + g * 6 + b) / 10 for r, g, b in px]
    bright = sum(1 for l in ls if l > 90) / len(ls)
    mean = sum(ls) / len(ls)
    if sat < 0.02 and bright > 0.9 and mean > 165:
        return True
    return False

LIVE = sys.argv[1] if len(sys.argv) > 1 else "/var/deepbot/sessions/727390837/ws/nightvault-live"
PAR = int(sys.argv[2]) if len(sys.argv) > 2 else 8
OUT = os.path.join(LIVE, "jp")
os.makedirs(OUT, exist_ok=True)

d = json.load(open(os.path.join(LIVE, "115-jp.json")))
items = d["items"] if isinstance(d, dict) else d


def stem(f):
    for suf in ("_s.jpg", ".jpg", ".webp"):
        if f.endswith(suf):
            return f[: -len(suf)]
    return f


have = set()
for sub in ("eu", "milfy", "cvcode", "jp"):
    p = os.path.join(LIVE, sub)
    if os.path.isdir(p):
        have |= {stem(f) for f in os.listdir(p)}
        have |= {stem(f).upper() for f in os.listdir(p)}

todo = []
for it in items:
    pc = it.get("pc", "")
    code = (it.get("code") or "").upper()
    if not pc or pc in have:
        continue
    if re.fullmatch(r"FC2[-_ ]?PPV", code or "-"):
        continue
    todo.append((pc, code, it.get("title", "")))

print("todo", len(todo), flush=True)


def ids(code: str):
    """番号 -> 可能的 content_id 列表（digital 要补零到 5 位，mono 不补）"""
    m = re.fullmatch(r"([A-Z]+)[-_ ]?0*(\d{1,6})", code)
    if not m:
        return []
    lab, num = m.group(1), m.group(2)
    lab = lab.lower()
    out = []
    for width in (5, 3):
        out.append(("digital/video", f"{lab}{num.zfill(width)}"))
    out.append(("mono/movie/adult", f"{lab}{num}"))
    seen, uniq = set(), []
    for kind, cid in out:
        if (kind, cid) in seen:
            continue
        seen.add((kind, cid))
        uniq.append((kind, cid))
    return uniq


def fetch(url, path):
    r = subprocess.run(["curl", "-sfL", "-m", "25", "--retry", "1", "-o", path, url])
    return r.returncode == 0


def work(job):
    pc, code, title = job
    big = os.path.join(OUT, pc + ".jpg")
    small = os.path.join(OUT, pc + "_s.jpg")
    if os.path.exists(small) and os.path.getsize(small) > 5000:
        return (pc, "skip")
    for kind, cid in ids(code):
        url = f"https://pics.dmm.co.jp/{kind}/{cid}/{cid}pl.jpg"
        tmp = os.path.join(OUT, f".{pc}.tmp")
        if not fetch(url, tmp):
            continue
        try:
            size = subprocess.run(["identify", "-format", "%w %h", tmp],
                                  capture_output=True, text=True, timeout=20).stdout.split()
            w, h = int(size[0]), int(size[1])
        except Exception:
            os.unlink(tmp)
            continue
        # 占位图有两种：90×122 的小方块（宽度不够），
        # 和 800×538 的灰板（尺寸合格、内容是 NOW PRINTING）。两种都要扔。
        if w < 640 or stub_sheet(tmp):
            os.unlink(tmp)
            continue
        os.replace(tmp, big)
        subprocess.run(["convert", big, "-resize", "560x", "-quality", "82", small])
        return (pc, "ok")
    return (pc, "miss")


with ThreadPoolExecutor(max_workers=PAR) as ex:
    done = 0
    stat = {"ok": 0, "miss": 0, "skip": 0}
    for pc, r in ex.map(work, todo):
        stat[r] = stat.get(r, 0) + 1
        done += 1
        if done % 50 == 0:
            print(done, stat, flush=True)
print("DONE", stat, flush=True)
