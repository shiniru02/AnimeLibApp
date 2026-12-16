#!/usr/bin/env python3
"""Builds the README showcase images: screenshots in rounded device frames
on a dark purple gradient, with a caption over each.
Usage: python3 tools/showcase.py <dir with raw PNG screenshots> <out dir>"""
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

SRC, OUT = sys.argv[1], sys.argv[2]
FONT = "/System/Library/Fonts/SFNS.ttf"
ACCENT = (155, 110, 245)


def font(size, weight):
    f = ImageFont.truetype(FONT, size)
    # Axes: width, optical size, grade, weight.
    f.set_variation_by_axes([100, min(max(size / 2, 17), 96), 400, weight])
    return f


def gradient(w, h):
    top, bottom = (38, 22, 70), (8, 6, 14)
    g = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(g)
    for y in range(h):
        t = y / max(h - 1, 1)
        d.line([(0, y), (w, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)))
    # A soft purple glow behind the phones.
    glow = Image.new("L", (w, h), 0)
    ImageDraw.Draw(glow).ellipse((w * 0.1, h * 0.25, w * 0.9, h * 1.1), fill=90)
    glow = glow.filter(ImageFilter.GaussianBlur(h * 0.18))
    g.paste(Image.new("RGB", (w, h), ACCENT), (0, 0), glow)
    return g


def framed(path, width):
    im = Image.open(path).convert("RGB")
    h = round(im.height * width / im.width)
    im = im.resize((width, h), Image.LANCZOS)
    bezel = max(10, min(width, h) // 34)
    r = int(min(width, h) * (0.12 if h > width * 1.5 or width > h * 1.5 else 0.05))
    W, H = width + bezel * 2, h + bezel * 2
    frame = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(frame)
    d.rounded_rectangle((0, 0, W - 1, H - 1), r + bezel, fill=(18, 18, 22, 255), outline=(70, 66, 84, 255), width=3)
    mask = Image.new("L", (width, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, width - 1, h - 1), r, fill=255)
    frame.paste(im, (bezel, bezel), mask)
    return frame


def shadowed(canvas, item, x, y):
    sh = Image.new("RGBA", (item.width + 160, item.height + 160), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle((80, 100, 80 + item.width, 100 + item.height), 80, fill=(0, 0, 0, 170))
    sh = sh.filter(ImageFilter.GaussianBlur(40))
    canvas.alpha_composite(sh, (x - 80, y - 80))
    canvas.alpha_composite(item, (x, y))


def caption(d, cx, y, title, sub, scale=1.0):
    t, s = font(int(46 * scale), 700), font(int(30 * scale), 400)
    d.text((cx, y), title, font=t, fill=(255, 255, 255), anchor="ma")
    d.text((cx, y + int(62 * scale)), sub, font=s, fill=(190, 180, 215), anchor="ma")


def row(items, name, phone=470, gap=90, pad=90, top=210):
    frames = [framed(f"{SRC}/{f}.png", phone) for f, _, _ in items]
    fw, fh = frames[0].size
    W = pad * 2 + fw * len(frames) + gap * (len(frames) - 1)
    H = top + fh + pad
    canvas = gradient(W, H).convert("RGBA")
    d = ImageDraw.Draw(canvas)
    for i, (fr, (_, title, sub)) in enumerate(zip(frames, items)):
        x = pad + i * (fw + gap)
        caption(d, x + fw // 2, 60, title, sub)
        shadowed(canvas, fr, x, top)
    canvas.convert("RGB").save(f"{OUT}/{name}.jpg", quality=86, optimize=True)


def wide(path, name, title, sub, width=1500, pad=90, top=210):
    fr = framed(f"{SRC}/{path}.png", width)
    W, H = fr.width + pad * 2, top + fr.height + pad
    canvas = gradient(W, H).convert("RGBA")
    caption(ImageDraw.Draw(canvas), W // 2, 60, title, sub)
    shadowed(canvas, fr, pad, top)
    canvas.convert("RGB").save(f"{OUT}/{name}.jpg", quality=86, optimize=True)


if len(sys.argv) > 3 and sys.argv[3] == "ipad":
    row([("ipad1", "Лента на iPad", "Широкая обложка и больше карточек"),
         ("ipad2", "Плеер на iPad", "Список серий всегда сбоку")], "showcase-ipad-1", phone=1000, gap=110)
    wide("ipad3", "showcase-ipad-2", "Библиотека на iPad", "Все списки аккаунта, девять обложек в ряд", width=1500)
    print("done"); sys.exit()

row([("feed", "Лента", "Новые серии и онгоинги"),
     ("title", "Тайтл", "Дата следующей серии"),
     ("player", "Плеер", "Опенинг и эндинг на шкале")], "showcase-1")
row([("dubs", "Озвучки", "AnimeLib и Kodik, ★ любимая"),
     ("library", "Мини-плеер", "Смотрите и листайте дальше"),
     ("smart", "Без ожидания", "Серии заранее на телефоне")], "showcase-2")
wide("full", "showcase-3", "На весь экран", "Субтитры, AirPlay, картинка в картинке")
print("done")
