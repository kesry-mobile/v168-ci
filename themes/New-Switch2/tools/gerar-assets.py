#!/usr/bin/env python3
# ---------------------------------------------------------------------------
# @project New Switch 2 · Tema para Batocera-EmulationStation
# @module Gerador de arte original (molduras, ícones, avatares, fundos, sons)
# @author amaro-netto / Amaro Amarante da Silva Netto
# @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
# @contact contato@amaronetto.com.br
# @date 30/11/2026
# * SOBRE OS DIREITOS AUTORAIS:
# A arquitetura, design estrutural e desenvolvimento deste software foram
# realizados pelo autor supracitado. Os direitos patrimoniais pertencem ao
# próprio autor, que distribui este tema sob a licença CC0 1.0.
# * Ficam resguardados os direitos morais do autor original, sendo vedada a
# remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).
# ---------------------------------------------------------------------------
"""Gera toda a arte "neutra" do tema (sem marcas de terceiros).

Uso (na raiz do tema):  python3 tools/gerar-assets.py
Requer: Pillow (pip install pillow).
Toda a arte é branca/cinza e recebe a cor de destaque via <color> no XML.
"""
import math
import os
import struct
import wave
import random

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UI = os.path.join(ROOT, "_inc", "ui")
ICONS = os.path.join(ROOT, "_inc", "icons", "s2")
AVATARS = os.path.join(ROOT, "_inc", "avatars")
SOUNDS = os.path.join(ROOT, "_inc", "sounds")

for d in (UI, ICONS, AVATARS, SOUNDS):
    os.makedirs(d, exist_ok=True)

SS = 4  # supersampling para bordas suaves


def rounded(size, radius, fill=255, outline_w=0, path=None):
    w, h = size
    big = Image.new("L", (w * SS, h * SS), 0)
    d = ImageDraw.Draw(big)
    if outline_w:
        d.rounded_rectangle([0, 0, w * SS - 1, h * SS - 1], radius * SS, fill=fill)
        o = outline_w * SS
        d.rounded_rectangle([o, o, w * SS - 1 - o, h * SS - 1 - o], max(1, (radius - outline_w)) * SS, fill=0)
    else:
        d.rounded_rectangle([0, 0, w * SS - 1, h * SS - 1], radius * SS, fill=fill)
    mask = big.resize((w, h), Image.LANCZOS)
    img = Image.new("RGBA", (w, h), (255, 255, 255, 0))
    img.putalpha(mask)
    img.save(path)


def circle(size, path, ring=0):
    big = Image.new("L", (size * SS, size * SS), 0)
    d = ImageDraw.Draw(big)
    d.ellipse([0, 0, size * SS - 1, size * SS - 1], fill=255)
    if ring:
        r = ring * SS
        d.ellipse([r, r, size * SS - 1 - r, size * SS - 1 - r], fill=0)
    img = Image.new("RGBA", (size, size), (255, 255, 255, 0))
    img.putalpha(big.resize((size, size), Image.LANCZOS))
    img.save(path)


def gradient(size, vertical, path):
    w, h = size
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    px = img.load()
    n = h if vertical else w
    for i in range(n):
        a = int(255 * (i / (n - 1)) ** 1.6)
        for j in range(w if vertical else h):
            if vertical:
                px[j, i] = (0, 0, 0, a)
            else:
                px[i, j] = (0, 0, 0, a)
    img.save(path)


def glow_background(path):
    """Manchas de luz suaves (branco com alfa) para o fundo animado."""
    random.seed(30112026)
    w, h = 1920, 1080
    layer = Image.new("L", (w, h), 0)
    d = ImageDraw.Draw(layer)
    for cx, cy, r, a in [(260, 180, 420, 120), (1650, 260, 360, 90), (980, 980, 520, 110),
                         (1500, 900, 300, 70), (520, 760, 260, 60)]:
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=a)
    layer = layer.filter(ImageFilter.GaussianBlur(160))
    img = Image.new("RGBA", (w, h), (255, 255, 255, 0))
    img.putalpha(layer)
    img.save(path, optimize=True)


# ---- Peças de interface -------------------------------------------------
Image.new("RGBA", (8, 8), (255, 255, 255, 255)).save(os.path.join(UI, "pixel.png"))
rounded((512, 512), 64, path=os.path.join(UI, "tile-card.png"))
rounded((560, 560), 84, outline_w=12, path=os.path.join(UI, "tile-frame.png"))
rounded((48, 48), 12, path=os.path.join(UI, "ninepatch-card.png"))
rounded((48, 48), 14, outline_w=5, path=os.path.join(UI, "ninepatch-frame.png"))
rounded((640, 96), 48, path=os.path.join(UI, "pill.png"))
rounded((1200, 900), 40, path=os.path.join(UI, "panel.png"))
circle(256, os.path.join(UI, "circle.png"))
circle(256, os.path.join(UI, "ring.png"), ring=14)
gradient((4, 256), True, os.path.join(UI, "shade-bottom.png"))
gradient((256, 4), False, os.path.join(UI, "shade-right.png"))
glow_background(os.path.join(UI, "bg-glow.png"))

# ---- Ícones SVG (traço simples, cor aplicada pelo tema) ------------------
SVG = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">{}</svg>'
ST = 'fill="none" stroke="#FFFFFF" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"'
FL = 'fill="#FFFFFF"'
icons = {
    # selos de metadados
    "favorite": f'<path {FL} d="M24 41 8.5 26.2C4 21.8 4.3 14.6 9.3 10.9c4.2-3.1 9.9-2.2 13.2 1.6L24 14.2l1.5-1.7c3.3-3.8 9-4.7 13.2-1.6 5 3.7 5.3 10.9.8 15.3Z"/>',
    "kid": f'<circle {ST} cx="24" cy="24" r="17"/><circle {FL} cx="18" cy="21" r="2.4"/><circle {FL} cx="30" cy="21" r="2.4"/><path {ST} d="M17 29c4 4.5 10 4.5 14 0"/>',
    "gun": f'<path {ST} d="M6 15h30l4 5H22l-3 4h-4l-3 10H6l4-14H6Z"/><path {ST} d="M36 15v-4"/>',
    "wheel": f'<circle {ST} cx="24" cy="24" r="17"/><circle {ST} cx="24" cy="24" r="4"/><path {ST} d="M7.5 21h12.5M28 21h12.5M24 28v13"/>',
    "trophy": f'<path {ST} d="M15 7h18v10a9 9 0 0 1-18 0Z"/><path {ST} d="M15 11H8v3a7 7 0 0 0 7 7M33 11h7v3a7 7 0 0 1-7 7M24 26v7M16 41h16l-2-8H18Z"/>',
    "manual": f'<path {ST} d="M8 9h11a5 5 0 0 1 5 5v27a4 4 0 0 0-4-4H8ZM40 9H29a5 5 0 0 0-5 5v27a4 4 0 0 1 4-4h12Z"/>',
    "savestate": f'<path {ST} d="M9 9h24l6 6v24H9Z"/><path {ST} d="M16 9v9h14V9M16 39V28h16v11"/>',
    "netplay": f'<circle {ST} cx="14" cy="14" r="5"/><circle {ST} cx="34" cy="14" r="5"/><path {ST} d="M5 34a9 9 0 0 1 18 0M25 34a9 9 0 0 1 18 0"/>',
    "players": f'<circle {ST} cx="24" cy="15" r="7"/><path {ST} d="M10 41a14 14 0 0 1 28 0"/>',
    "calendar": f'<rect {ST} x="7" y="10" width="34" height="31" rx="5"/><path {ST} d="M7 19h34M16 6v8M32 6v8"/>',
    "genre": f'<path {ST} d="M6 24 24 6h17v17L23 41Z"/><circle {FL} cx="33" cy="15" r="3"/>',
    "time": f'<circle {ST} cx="24" cy="24" r="17"/><path {ST} d="M24 14v11l7 5"/>',
    # atalhos redondos da Home (decorativos)
    "news": f'<rect {ST} x="8" y="9" width="32" height="30" rx="4"/><path {ST} d="M14 17h20M14 24h20M14 31h12"/>',
    "shop": f'<path {ST} d="M10 16h28l-3 24H13Z"/><path {ST} d="M17 20v-6a7 7 0 0 1 14 0v6"/>',
    "album": f'<rect {ST} x="7" y="9" width="34" height="30" rx="5"/><circle {FL} cx="17" cy="19" r="3.5"/><path {ST} d="m9 35 10-10 7 7 5-5 9 9"/>',
    "controller": f'<rect {ST} x="5" y="14" width="38" height="22" rx="11"/><path {ST} d="M15 20v10M10 25h10"/><circle {FL} cx="32" cy="22" r="2.6"/><circle {FL} cx="37" cy="27" r="2.6"/>',
    "settings": f'<circle {ST} cx="24" cy="24" r="6"/><path {ST} d="M24 5v6M24 37v6M5 24h6M37 24h6M10.6 10.6l4.2 4.2M33.2 33.2l4.2 4.2M10.6 37.4l4.2-4.2M33.2 14.8l4.2-4.2"/>',
    "power": f'<path {ST} d="M24 6v17"/><path {ST} d="M14 12a15 15 0 1 0 20 0"/>',
}
for name, body in icons.items():
    with open(os.path.join(ICONS, f"{name}.svg"), "w", encoding="utf-8") as fh:
        fh.write(SVG.format(body))

# ---- Avatares originais --------------------------------------------------
AV = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96"><circle cx="48" cy="48" r="48" fill="{bg}"/>{g}</svg>'
WH = 'fill="#FFFFFF"'
WS = 'fill="none" stroke="#FFFFFF" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"'
avatars = {
    "controle": ("#00D6C9", f'<rect {WS} x="18" y="34" width="60" height="30" rx="15"/><path {WS} d="M33 42v14M26 49h14"/><circle {WH} cx="60" cy="45" r="4"/><circle {WH} cx="67" cy="53" r="4"/>'),
    "estrela": ("#FFB800", f'<path {WH} d="m48 18 9 19 21 3-15 14 4 21-19-10-19 10 4-21-15-14 21-3Z"/>'),
    "raio": ("#7A5CFF", f'<path {WH} d="M53 14 28 52h17l-4 30 27-40H51Z"/>'),
    "coracao": ("#FF3C50", f'<path {WH} d="M48 78 22 53c-7-7-7-18 1-24 7-5 16-3 21 3l4 4 4-4c5-6 14-8 21-3 8 6 8 17 1 24Z"/>'),
    "cogumelo": ("#3CDC64", f'<path {WH} d="M16 50a32 28 0 0 1 64 0Z"/><rect {WH} x="34" y="50" width="28" height="26" rx="8"/>'),
    "fantasma": ("#00A8F0", f'<path {WH} d="M24 78V44a24 24 0 0 1 48 0v34l-8-7-8 7-8-7-8 7-8-7Z"/><circle fill="#00A8F0" cx="39" cy="44" r="5"/><circle fill="#00A8F0" cx="57" cy="44" r="5"/>'),
}
for name, (bg, g) in avatars.items():
    with open(os.path.join(AVATARS, f"{name}.svg"), "w", encoding="utf-8") as fh:
        fh.write(AV.format(bg=bg, g=g))


# ---- Sons de navegação (sintetizados, sem amostras de terceiros) ---------
def tone(path, parts, rate=44100, vol=0.35):
    """parts = [(freq_inicial, freq_final, duracao_s)] tocados em sequência."""
    frames = bytearray()
    for f0, f1, dur in parts:
        n = int(rate * dur)
        phase = 0.0
        for i in range(n):
            t = i / n
            f = f0 + (f1 - f0) * t
            phase += 2 * math.pi * f / rate
            env = min(1.0, i / (rate * 0.003)) * (1 - t) ** 2.2
            s = math.sin(phase) * 0.8 + math.sin(phase * 2) * 0.2
            frames += struct.pack("<h", int(32767 * vol * env * s))
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(bytes(frames))


for pack, spec in {
    "clique": {"move": [(1900, 1700, 0.035)], "select": [(1200, 1500, 0.05), (1800, 2100, 0.06)], "open": [(700, 1100, 0.09)]},
    "bolha": {"move": [(600, 900, 0.05)], "select": [(500, 800, 0.06), (900, 1300, 0.07)], "open": [(400, 700, 0.12)]},
}.items():
    os.makedirs(os.path.join(SOUNDS, pack), exist_ok=True)
    for name, parts in spec.items():
        tone(os.path.join(SOUNDS, pack, f"{name}.wav"), parts)

print("Arte gerada em", os.path.relpath(UI, ROOT), os.path.relpath(ICONS, ROOT),
      os.path.relpath(AVATARS, ROOT), os.path.relpath(SOUNDS, ROOT))
