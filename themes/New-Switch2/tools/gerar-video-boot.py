#!/usr/bin/env python3
"""
 @project New Switch 2 · Tema para Batocera-EmulationStation
 @module Gerador do vídeo de inicialização (boot) no estilo "entrando no perfil"
 @author amaro-netto / Amaro Amarante da Silva Netto
 @company CTRL+3 · ctrl3.com.br (desenvolvedor da empresa)
 @contact contato@amaronetto.com.br
 @date 22/12/2026
 * SOBRE OS DIREITOS AUTORAIS:
 A arquitetura, design estrutural e desenvolvimento deste tema foram realizados
 pelo autor supracitado, que o distribui sob a licença CC0 1.0.
 * Ficam resguardados os direitos morais do autor original, sendo vedada a
 remoção deste aviso de autoria do código-fonte (Lei 9.609/1998).

O Batocera toca um vídeo de /userdata/splash/ antes de abrir a interface.
O tema não consegue animar o próprio splash (o EmulationStation não roda
animações nessa tela), então a animação vai neste vídeo.

Uso:
  python3 tools/gerar-video-boot.py [--avatar custom-avatar.png] [--nome Jogador]
                                    [--cor 00D6C9] [--saida extras/boot/new-switch2-boot.mp4]
Precisa de Pillow, cairosvg (se o avatar for .svg) e ffmpeg.
"""
import argparse, io, math, pathlib, re, subprocess
from PIL import Image, ImageDraw, ImageFont

RAIZ = pathlib.Path(__file__).resolve().parent.parent
W, H, FPS, DUR = 1920, 1080, 30, 5.0
BG1, BG2 = (22, 23, 27), (14, 15, 18)
TEXT, TEXT2 = (242, 243, 245), (163, 166, 174)


def nick_padrao():
    xml = (RAIZ / "custom-username.xml").read_text(encoding="utf-8")
    m = re.search(r"<custom\.nick>(.*?)</custom\.nick>", xml)
    return m.group(1).strip() if m else "Jogador"


def abrir_avatar(caminho, px):
    caminho = pathlib.Path(caminho)
    if caminho.suffix.lower() == ".svg":
        import cairosvg
        png = cairosvg.svg2png(url=str(caminho), output_width=px, output_height=px)
        im = Image.open(io.BytesIO(png)).convert("RGBA")
    else:
        im = Image.open(caminho).convert("RGBA")
    s = min(im.size)
    im = im.crop(((im.width - s) // 2, (im.height - s) // 2, (im.width + s) // 2, (im.height + s) // 2))
    return im.resize((px, px), Image.LANCZOS)


def ease_out_back(t):
    c1, c3 = 1.70158, 2.70158
    return 1 + c3 * (t - 1) ** 3 + c1 * (t - 1) ** 2


def clamp(v, a=0.0, b=1.0):
    return max(a, min(b, v))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--avatar", default=str(RAIZ / "custom-avatar.png"))
    ap.add_argument("--nome", default=nick_padrao())
    ap.add_argument("--cor", default="00D6C9")
    ap.add_argument("--saida", default=str(RAIZ / "extras/boot/new-switch2-boot.mp4"))
    a = ap.parse_args()
    cor = tuple(int(a.cor[i:i + 2], 16) for i in (0, 2, 4))

    # fundo em degradê (desenhado uma vez)
    fundo = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(fundo)
    for y in range(H):
        k = y / H
        d.line((0, y, W, y), fill=tuple(int(BG1[i] * (1 - k) + BG2[i] * k) for i in range(3)))

    R = 230                      # raio final do avatar
    ANEL = 16
    base = Image.new("RGBA", (2 * (R + ANEL), 2 * (R + ANEL)), (0, 0, 0, 0))
    bd = ImageDraw.Draw(base)
    bd.ellipse((0, 0, base.width - 1, base.height - 1), fill=cor + (255,))
    bd.ellipse((ANEL - 4, ANEL - 4, base.width - ANEL + 3, base.height - ANEL + 3), fill=BG1 + (255,))
    av = abrir_avatar(a.avatar, 2 * R)
    m = Image.new("L", av.size, 0)
    ImageDraw.Draw(m).ellipse((0, 0, 2 * R - 1, 2 * R - 1), fill=255)
    av.putalpha(Image.composite(av.getchannel("A"), m, m))
    base.alpha_composite(av, (ANEL, ANEL))

    fonte = ImageFont.truetype(str(RAIZ / "_inc/fonts/Nunito-ExtraBold.ttf"), 64)
    fonte_p = ImageFont.truetype(str(RAIZ / "_inc/fonts/Nunito-SemiBold.ttf"), 26)
    cx, cy = W // 2, int(H * 0.42)

    saida = pathlib.Path(a.saida)
    saida.parent.mkdir(parents=True, exist_ok=True)
    ff = subprocess.Popen(
        ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
         "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-preset", "medium",
         "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(saida)],
        stdin=subprocess.PIPE)

    total = int(DUR * FPS)
    for f in range(total):
        t = f / FPS
        im = fundo.copy()
        # 1) avatar surge com zoom (0,3s a 1,3s)
        p = clamp((t - 0.3) / 1.0)
        if p > 0:
            esc = 0.35 + 0.65 * ease_out_back(p)
            op = clamp(p * 1.6)
            sz = max(2, int(base.width * esc))
            a_img = base.resize((sz, sz), Image.BILINEAR)
            if op < 1:
                a_img.putalpha(a_img.getchannel("A").point(lambda v: int(v * op)))
            im.paste(a_img, (cx - sz // 2, cy - sz // 2), a_img)
        d = ImageDraw.Draw(im)
        # 2) nome sobe e aparece (1,2s a 1,9s)
        p2 = clamp((t - 1.2) / 0.7)
        if p2 > 0:
            k = 1 - (1 - p2) ** 3
            y = cy + R + ANEL + 80 + int(30 * (1 - k))
            c = tuple(int(BG1[i] + (TEXT[i] - BG1[i]) * k) for i in range(3))
            d.text((cx, y), a.nome, font=fonte, fill=c, anchor="mm")
        # 3) bolinhas girando (a partir de 1,6s)
        p3 = clamp((t - 1.6) / 0.4)
        if p3 > 0:
            yb = int(H * 0.86)
            for i in range(8):
                ang = i / 8 * 2 * math.pi + t * 2 * math.pi * 0.9
                fase = ((i / 8) + t * 0.9) % 1.0
                br = (0.25 + 0.75 * fase) * p3
                col = tuple(int(BG1[j] + (cor[j] - BG1[j]) * br) for j in range(3))
                x = cx + 34 * math.cos(ang)
                y = yb + 34 * math.sin(ang)
                d.ellipse((x - 7, y - 7, x + 7, y + 7), fill=col)
        # assinatura
        d.text((W - 40, H - 30), "New Switch 2 · por Amaro Netto", font=fonte_p, fill=TEXT2, anchor="rs")
        ff.stdin.write(im.tobytes())
    ff.stdin.close()
    ff.wait()
    print("Gerado", saida)


if __name__ == "__main__":
    main()
