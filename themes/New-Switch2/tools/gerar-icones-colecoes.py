#!/usr/bin/env python3
"""
 @project New Switch 2 · Tema para Batocera-EmulationStation
 @module Gerador dos ícones das coleções (todos os jogos, favoritos etc.)
 @author amaro-netto / Amaro Amarante da Silva Netto
 @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
 @contact contato@amaronetto.com.br
 @date 22/12/2026
 * SOBRE OS DIREITOS AUTORAIS:
 A arquitetura, design estrutural e desenvolvimento deste tema foram realizados
 pelo autor supracitado, que o distribui sob a licença CC0 1.0.
 * Ficam resguardados os direitos morais do autor original, sendo vedada a
 remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).

Uso: python3 tools/gerar-icones-colecoes.py [pasta_saida]
Gera PNG 512x512 com fundo transparente em _inc/logos/ (ou na pasta indicada).
"""
import io, sys, pathlib
import cairosvg
from PIL import Image, ImageDraw, ImageFont

RAIZ = pathlib.Path(__file__).resolve().parent.parent
SAIDA = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else RAIZ / "_inc/logos"
FONTE = RAIZ / "_inc/fonts/Nunito-ExtraBold.ttf"
S = 512
TURQUESA = (0, 214, 201, 255)      # CTRL+3 #00D6C9
BRANCO = (255, 255, 255, 255)
CINZA = "#5F6368"

st = 'fill="none" stroke="#000" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"'
def svg(corpo):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">{corpo}</svg>'

ICONES = {
    "auto-allgames": ("TODOS OS JOGOS", svg(
        f'<rect {st} x="8" y="8" width="13" height="13" rx="2"/><rect {st} x="27" y="8" width="13" height="13" rx="2"/>'
        f'<rect {st} x="8" y="27" width="13" height="13" rx="2"/><rect {st} x="27" y="27" width="13" height="13" rx="2"/>')),
    "auto-lastplayed": ("RECENTES", svg(
        f'<path {st} d="M9 24a15 15 0 1 0 4.4-10.6"/><path {st} d="M8 8v7h7"/><path {st} d="M24 15v10l6 4"/>')),
    "auto-favorites": ("FAVORITOS", svg(
        '<path fill="#000" d="M24 41 8.5 26.2C4 21.8 4.3 14.6 9.3 10.9c4.2-3.1 9.9-2.2 13.2 1.6L24 14.2l1.5-1.7c3.3-3.8 9-4.7 13.2-1.6 5 3.7 5.3 10.9.8 15.3Z"/>')),
    "auto-neverplayed": ("NUNCA JOGADOS", svg(
        f'<path {st} d="M24 6l3.6 10.4L38 20l-10.4 3.6L24 34l-3.6-10.4L10 20l10.4-3.6Z"/><path {st} d="M38 32v8M34 36h8"/>')),
    "auto-at2players": ("2 JOGADORES", svg(
        f'<circle {st} cx="16" cy="15" r="6"/><circle {st} cx="32" cy="15" r="6"/>'
        f'<path {st} d="M5 39a11 11 0 0 1 22 0M21 39a11 11 0 0 1 22 0"/>')),
    "auto-at4players": ("4 JOGADORES", svg(
        f'<circle {st} cx="14" cy="10" r="4.5"/><circle {st} cx="34" cy="10" r="4.5"/>'
        f'<path {st} d="M6 23a8 8 0 0 1 16 0M26 23a8 8 0 0 1 16 0"/>'
        f'<circle {st} cx="14" cy="29" r="4.5"/><circle {st} cx="34" cy="29" r="4.5"/>'
        f'<path {st} d="M6 42a8 8 0 0 1 16 0M26 42a8 8 0 0 1 16 0"/>')),
    "auto-retroachievements": ("CONQUISTAS", svg(
        f'<path {st} d="M15 7h18v10a9 9 0 0 1-18 0Z"/><path {st} d="M15 11H8v3a7 7 0 0 0 7 7M33 11h7v3a7 7 0 0 1-7 7M24 26v7M16 41h16l-2-8H18Z"/>')),
    "arcade": ("ARCADE", svg(
        f'<circle {st} cx="24" cy="11" r="6"/><path {st} d="M24 17v13"/>'
        f'<rect {st} x="7" y="30" width="34" height="11" rx="3"/><circle fill="#000" cx="35" cy="26" r="2.8"/>')),
    "auto-verticalarcade": ("ARCADE VERTICAL", svg(
        f'<rect {st} x="14" y="5" width="20" height="38" rx="3"/><path {st} d="M19 11h10v17H19Z"/><circle fill="#000" cx="24" cy="36" r="2.6"/>')),
    "auto-lightgun": ("PISTOLA", svg(
        f'<path {st} d="M6 15h30l4 5H22l-3 4h-4l-3 10H6l4-14H6Z"/><path {st} d="M36 15v-4"/>')),
    "auto-wheel": ("VOLANTE", svg(
        f'<circle {st} cx="24" cy="24" r="17"/><circle {st} cx="24" cy="24" r="4"/><path {st} d="M7.5 21h12.5M28 21h12.5M24 28v13"/>')),
    "auto-trackball": ("TRACKBALL", svg(
        f'<path {st} d="M6 34h36v7H6Z"/><circle {st} cx="24" cy="21" r="12"/><path {st} d="M17 16a8 8 0 0 1 6-4"/>')),
    "auto-spinner": ("SPINNER", svg(
        f'<circle {st} cx="24" cy="24" r="8"/><path {st} d="M24 6a18 18 0 0 1 17 12M24 42A18 18 0 0 1 7 30"/>'
        f'<path {st} d="M41 11v7h-7M7 37v-7h7"/>')),
    "custom-collections": ("COLEÇÕES", svg(
        f'<path {st} d="M5 13a3 3 0 0 1 3-3h10l4 5h18a3 3 0 0 1 3 3v19a3 3 0 0 1-3 3H8a3 3 0 0 1-3-3Z"/><path {st} d="M5 21h38"/>')),
}


def glifo(svg_txt, px, cor):
    svg_txt = svg_txt.replace('"#000"', f'"{cor}"')
    png = cairosvg.svg2png(bytestring=svg_txt.encode(), output_width=px, output_height=px)
    return Image.open(io.BytesIO(png)).convert("RGBA")


def gerar(nome, rotulo, svg_txt):
    ss = 2  # desenha em 2x e reduz, para bordas suaves
    W = S * ss
    im = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    cx, cy, r, anel = W // 2, int(W * 0.40), int(W * 0.33), int(W * 0.028)
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=TURQUESA)
    ri = r - anel
    d.ellipse((cx - ri, cy - ri, cx + ri, cy + ri), fill=BRANCO)
    g = glifo(svg_txt, int(r * 1.05), CINZA)
    im.alpha_composite(g, (cx - g.width // 2, cy - g.height // 2))
    # rótulo embaixo, encolhe até caber
    tam = int(W * 0.085)
    while True:
        f = ImageFont.truetype(str(FONTE), tam)
        x0, y0, x1, y1 = d.textbbox((0, 0), rotulo, font=f)
        if x1 - x0 <= W * 0.94 or tam < 20:
            break
        tam -= 2
    ty = int(W * 0.87)
    d.text((cx, ty), rotulo, font=f, fill=TURQUESA, anchor="mm")
    im = im.resize((S, S), Image.LANCZOS)
    SAIDA.mkdir(parents=True, exist_ok=True)
    im.save(SAIDA / f"{nome}.png")
    return im


if __name__ == "__main__":
    for nome, (rotulo, s) in ICONES.items():
        gerar(nome, rotulo, s)
        print("ok", nome)
