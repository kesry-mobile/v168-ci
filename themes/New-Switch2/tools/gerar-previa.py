#!/usr/bin/env python3
# @project New Switch 2 · @module Gerador da prévia ilustrativa (docs/img) · @author amaro-netto / Amaro Amarante da Silva Netto
# @company CTRL+3 · ctrl3.com.br · @contact contato@amaronetto.com.br · @date 30/11/2026
# Ficam resguardados os direitos morais do autor original (Lei 9.609/1998).
# Uso: python3 tools/gerar-previa.py  (requer pillow e cairosvg)
import sys, os
from PIL import Image, ImageDraw, ImageFont
R=os.getcwd(); W,H=1920,1080
def hx(c,a=255): c=c.lstrip('#'); return (int(c[0:2],16),int(c[2:4],16),int(c[4:6],16),a)
dark=dict(bg='16171B',bg2='0E0F12',card='2A2B31',text='F2F3F5',text2='A3A6AE',line='3A3C44')
light=dict(bg='EDEDEF',bg2='DADBDF',card='FFFFFF',text='26272B',text2='6B6E76',line='C9CBD1')
F=lambda w,s: ImageFont.truetype(f'{R}/_inc/fonts/Nunito-{w}.ttf', int(s*H))
def tint(path,size,color):
    im=Image.open(path).convert('RGBA').resize(size,Image.LANCZOS)
    a=im.split()[3]; c=Image.new('RGBA',size,hx(color)); c.putalpha(a.point(lambda v:v*hx(color)[3]//255) if False else a); return c
import io, cairosvg
def svgimg(path,size,color):
    png=cairosvg.svg2png(url=path,output_width=size[0],output_height=size[1])
    im=Image.open(io.BytesIO(png)).convert('RGBA'); c=Image.new('RGBA',im.size,hx(color)); c.putalpha(im.split()[3]); return c
def svg(name,size,color):
    # desenha ícones simples como círculos (prévia)
    im=Image.new('RGBA',size,(0,0,0,0)); d=ImageDraw.Draw(im); d.ellipse([size[0]*.25,size[1]*.25,size[0]*.75,size[1]*.75],outline=hx(color),width=4); return im
def base(s,acc):
    im=Image.new('RGBA',(W,H)); d=ImageDraw.Draw(im)
    b1,b2=hx(s['bg']),hx(s['bg2'])
    for y in range(H):
        t=y/H; d.line([(0,y),(W,y)],fill=tuple(int(b1[i]*(1-t)+b2[i]*t) for i in range(3))+(255,))
    glow=Image.open(f'{R}/_inc/ui/bg-glow.png').resize((W,H)); g=Image.new('RGBA',(W,H),hx(acc)); g.putalpha(glow.split()[3].point(lambda v:v//4)); im.alpha_composite(g)
    r=0.5625; aw,ah=int(r*0.075*W),int(0.075*H); cx,cy=int((0.04+r*0.075/2)*W),int(0.08*H)
    ring=tint(f'{R}/_inc/ui/ring.png',(int(aw*1.16),int(ah*1.16)),acc); im.alpha_composite(ring,(cx-ring.width//2,cy-ring.height//2))
    av=Image.open(f'{R}/_inc/images/user-icon.png').convert('RGBA').resize((aw,ah)); m=Image.new('L',(aw,ah),0); ImageDraw.Draw(m).ellipse([0,0,aw,ah],fill=255); av.putalpha(Image.composite(av.split()[3],m,m)); im.alpha_composite(av,(cx-aw//2,cy-ah//2))
    d=ImageDraw.Draw(im); d.text((int((0.04+r*0.075+0.012)*W),cy),'Amaro',font=F('SemiBold',0.03),fill=hx(s['text']),anchor='lm')
    d.text((int(0.825*W),int(0.08*H)),'22:34',font=F('SemiBold',0.03),fill=hx(s['text']),anchor='lm')
    d.text((int(0.905*W),int(0.08*H)),'87%',font=F('SemiBold',0.026),fill=hx(s['text']),anchor='lm')
    for ic,x0 in [('_inc/icons/network-icon-on.svg',0.878),('_inc/icons/battery-icon-100.svg',0.945)]:
        g2=svgimg(f'{R}/'+ic,(int(0.022*W),int(0.036*H)) if 'batt' in ic else (int(0.022*W),int(0.034*H)),s['text']); im.alpha_composite(g2,(int(x0*W),int(0.063*H)))
    d.line([(int(0.04*W),int(0.885*H)),(int(0.96*W),int(0.885*H))],fill=hx(s['line']),width=2)
    x=0.96*W
    for k,lbl in reversed([('A','Abrir'),('B','Voltar'),('X','Busca'),('Y','Favorito')]):
        tw_=d.textlength(lbl,font=F('SemiBold',0.026)); d.text((x,0.94*H),lbl,font=F('SemiBold',0.026),fill=hx(s['text']),anchor='rm'); x-=tw_+14
        rr=0.016*H; d.ellipse([x-2*rr,0.94*H-rr,x,0.94*H+rr],fill=hx(s['text'])); d.text((x-rr,0.94*H),k,font=F('ExtraBold',0.02),fill=hx(s['bg']),anchor='mm'); x-=2*rr+40
    return im
def row(im,s,acc,tiles,title,info):
    r=0.5625; tw,th=int(r*0.30*W),int(0.30*H); pitch=tw+int(0.012*W); x0,y0=int(0.06*W),int(0.30*H)
    d=ImageDraw.Draw(im)
    for i,t in enumerate(tiles):
        x=x0+i*pitch
        if x>W: break
        card=tint(f'{R}/_inc/ui/tile-card.png',(tw,th),s['card']); im.alpha_composite(card,(x,y0))
        if t and os.path.exists(t):
            a=Image.open(t).convert('RGBA').resize((tw,th)); m=Image.open(f'{R}/_inc/ui/tile-card.png').resize((tw,th)).split()[3]
            a.putalpha(Image.composite(a.split()[3],m,m)); im.alpha_composite(a,(x,y0))
        elif t:
            d.multiline_text((x+tw//2,y0+th//2),t,font=F('ExtraBold',0.03),fill=hx(s['text']),anchor='mm',align='center')
    fw,fh=int(r*0.334*W),int(0.334*H); fr=tint(f'{R}/_inc/ui/tile-frame.png',(fw,fh),acc)
    im.alpha_composite(fr,(x0+tw//2-fw//2,y0+th//2-fh//2))
    d.text((x0,int(0.238*H)),title,font=F('ExtraBold',0.04),fill=hx(acc))
    d.text((x0,int(0.63*H)),info,font=F('SemiBold',0.026),fill=hx(s['text2']))
def home_system(s,acc,out):
    im=base(s,acc); L=f'{R}/_inc/logos/'
    row(im,s,acc,[L+'snes.png',L+'nes.png',L+'megadrive.png',L+'gba.png',L+'mastersystem.png',L+'gb.png','Nintendo\n64',L+'nds.png'],'Super Nintendo','Nintendo  ·  1990  ·  console')
    d=ImageDraw.Draw(im); d.text((int(0.94*W),int(0.63*H)),'124 jogos disponíveis',font=F('SemiBold',0.026),fill=hx(s['text2']),anchor='ra')
    d.multiline_text((int(0.06*W),int(0.675*H)),'Console de 16 bits da Nintendo de 1990 (Super Famicom no Japão). Ficou famoso pelos gráficos em Mode 7,\npelo som caprichado e por alguns dos RPGs e jogos de plataforma mais amados da história.',font=F('Regular',0.024),fill=hx(s['text']),spacing=10)
    r=0.5625; sw=r*0.085; tot=6*sw+5*0.028; x=0.5-tot/2+sw/2
    cols=['FF3C50','FF8A00','00A8F0',s['text'],s['text'],s['text']]
    for i in range(6):
        cx=int((x+i*(sw+0.028))*W); cy=int(0.835*H); dd=int(sw*W)
        c=tint(f'{R}/_inc/ui/circle.png',(dd,dd),s['card']); im.alpha_composite(c,(cx-dd//2,cy-dd//2))
        ic=svgimg(f'{R}/_inc/icons/s2/'+['news','shop','album','controller','settings','power'][i]+'.svg',(dd//2,dd//2),cols[i]); im.alpha_composite(ic,(cx-dd//4,cy-dd//4))
    im.convert('RGB').save(out)
home_system(dark,'00D6C9','docs/img/previa-home-escuro.png')
home_system(light,'FF3C50','docs/img/previa-home-claro.png')
