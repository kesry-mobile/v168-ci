#!/usr/bin/env python3
# ---------------------------------------------------------------------------
# @project New Switch 2 · Tema para Batocera-EmulationStation
# @module Gerador das medidas por proporção de tela (_inc/config/layout.xml)
# @author amaro-netto / Amaro Amarante da Silva Netto
# @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
# @contact contato@amaronetto.com.br
# @date 30/11/2026
# * Os direitos patrimoniais pertencem ao próprio autor (licença CC0 1.0).
# * Ficam resguardados os direitos morais do autor original, sendo vedada a
# remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).
# ---------------------------------------------------------------------------
"""O EmulationStation mede tudo em frações da largura (x) e da altura (y).
Para os blocos ficarem quadrados como no Switch 2, a largura de cada bloco
depende da proporção da tela. Este script calcula os números e grava
_inc/config/layout.xml. Rode de novo se mudar alguma medida abaixo:

    python3 tools/gerar-layout.py
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "_inc", "config", "layout.xml")

# nome do subset -> altura / largura
RATIOS = {
    "16-9": 9 / 16, "16-10": 10 / 16, "4-3": 3 / 4, "3-2": 2 / 3,
    "21-9": 9 / 21, "5-3": 3 / 5, "5-4": 4 / 5,
}
LIB_COLS = {"16-9": 6, "16-10": 6, "4-3": 5, "3-2": 5, "21-9": 8, "5-3": 6, "5-4": 4}

ROW_X = 0.06      # borda esquerda do bloco selecionado
ROW_Y = 0.30      # topo da fileira de blocos (Home)
TILE = 0.30       # altura do bloco (fração da altura da tela)
GAP = 0.022       # espaço entre blocos (fração da largura)
COUNT = 13        # blocos desenhados por vez (precisa cobrir a tela inteira)

HERO_Y = 0.69     # fileira menor da view Destaque
HERO_TILE = 0.19

AVATAR = 0.075
SHORTCUT = 0.085
SHORTCUT_GAP = 0.028


def f(v):
    return f"{v:.6f}".rstrip("0").rstrip(".")


def block(name, r):
    tw = r * TILE
    pitch = tw + GAP
    car_w = COUNT * pitch
    frame_h = TILE + 0.022
    hw = r * HERO_TILE
    hpitch = hw + GAP * 0.8
    hcar_w = COUNT * hpitch
    hframe_h = HERO_TILE + 0.016
    sw = r * SHORTCUT
    total = 6 * sw + 5 * SHORTCUT_GAP
    sx0 = 0.5 - total / 2 + sw / 2
    v = {
        # fileira principal (system e gamecarousel)
        "rowX": ROW_X, "rowY": ROW_Y, "tileW": tw, "tileH": TILE,
        "rowCarouselW": car_w,
        "rowLogoSizeRel": tw / car_w, "rowLogoPosRel": ROW_X / car_w,
        "rowFrameW": r * frame_h, "rowFrameH": frame_h,
        "rowFrameX": ROW_X + tw / 2, "rowFrameY": ROW_Y + TILE / 2,
        "rowTitleY": ROW_Y - 0.078,
        "rowInfoY": ROW_Y + TILE + 0.03,
        # fileira menor (view Destaque)
        "heroY": HERO_Y, "heroTileW": hw, "heroTileH": HERO_TILE,
        "heroCarouselW": hcar_w,
        "heroLogoSizeRel": hw / hcar_w, "heroLogoPosRel": ROW_X / hcar_w,
        "heroFrameW": r * hframe_h, "heroFrameH": hframe_h,
        "heroFrameX": ROW_X + hw / 2, "heroFrameY": HERO_Y + HERO_TILE / 2,
        # topo
        "avatarW": r * AVATAR, "avatarH": AVATAR,
        "avatarRingW": r * (AVATAR + 0.012), "avatarRingH": AVATAR + 0.012,
        "avatarCenterX": 0.04 + r * AVATAR / 2,
        "userNameX": 0.04 + r * AVATAR + 0.012,
        # atalhos redondos
        "shortcutW": sw, "shortcutH": SHORTCUT,
        "shortcutIconW": sw * 0.5, "shortcutIconH": SHORTCUT * 0.5,
        # biblioteca
        "libCols": LIB_COLS[name], "fullCols": LIB_COLS[name] + 2,
        # mídia do detalhes
        "mediaW": 0.40, "mediaH": 0.42,
    }
    for i in range(6):
        v[f"shortcut{i + 1}X"] = sx0 + i * (sw + SHORTCUT_GAP)
    lines = [f'    <variables ifSubset="aspect-ratio:{name}">']
    for k, val in v.items():
        val = f(val) if isinstance(val, float) else str(val)
        lines.append(f"        <{k}>{val}</{k}>")
    lines.append("    </variables>")
    return "\n".join(lines)


HEADER = """<?xml version="1.0" encoding="UTF-8"?>
<!--
 @project New Switch 2 · Tema para Batocera-EmulationStation
 @module Medidas por proporção de tela (ARQUIVO GERADO por tools/gerar-layout.py)
 @author amaro-netto / Amaro Amarante da Silva Netto
 @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
 @contact contato@amaronetto.com.br
 @date 30/11/2026
 * Ficam resguardados os direitos morais do autor original, sendo vedada a
 remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).
-->
<theme>
    <formatVersion>7</formatVersion>
"""

os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w", encoding="utf-8") as fh:
    fh.write(HEADER)
    fh.write("\n".join(block(n, r) for n, r in RATIOS.items()))
    fh.write("\n</theme>\n")
print("Gerado", os.path.relpath(OUT, ROOT))
