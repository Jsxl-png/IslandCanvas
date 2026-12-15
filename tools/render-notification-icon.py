#!/usr/bin/env python3
"""Render the original IslandCanvas notification-flight tile (not upstream artwork)."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'prefs/Resources/NotificationFlight'

def render(size):
    s = size / 96
    im = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    def xy(box): return tuple(round(x*s) for x in box)
    d.rounded_rectangle(xy((3, 3, 93, 93)), radius=24*s, fill=(20,39,63,255))
    d.rounded_rectangle(xy((4,4,92,92)), radius=23*s, outline=(255,255,255,40), width=max(1,round(s)))
    glow = Image.new('RGBA', (size,size), (0,0,0,0)); gd=ImageDraw.Draw(glow)
    gd.arc(xy((23,20,76,72)),195,337,fill=(72,246,220,165),width=max(1,round(5*s)))
    im.alpha_composite(glow.filter(ImageFilter.GaussianBlur(3*s))); d=ImageDraw.Draw(im)
    d.arc(xy((23,20,76,72)),195,337,fill=(104,255,226,255),width=max(1,round(2.2*s)))
    d.rounded_rectangle(xy((13,41,83,69)),radius=14*s,fill=(5,12,26,255),outline=(106,135,167,255),width=max(1,round(1.2*s)))
    d.rounded_rectangle(xy((28,46,55,64)),radius=6*s,fill=(246,252,255,255))
    d.polygon([xy((34,62)),xy((34,67)),xy((40,62))],fill=(246,252,255,255))
    d.rounded_rectangle(xy((33,51,50,53)),radius=s,fill=(66,113,150,255))
    d.rounded_rectangle(xy((33,56,46,58)),radius=s,fill=(66,113,150,255))
    d.line([xy((19,56)),xy((25,56))],fill=(255,188,99,255),width=max(1,round(2*s)))
    d.ellipse(xy((17,53.5,22,58.5)),fill=(255,215,144,255))
    for x,y,r in ((69,38,1.8),(76,51,1.2),(65,76,1.3)):
        d.ellipse(xy((x-r,y-r,x+r,y+r)),fill=(247,255,255,235))
    return im

if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    for scale, suffix in ((1,''),(2,'@2x'),(3,'@3x')):
        render(96*scale).save(OUT / ('custom-icon'+suffix+'.png'))
        render(29*scale).save(OUT / ('ListIcon'+suffix+'.png'))
        render(60*scale).save(OUT / ('avatar'+suffix+'.png'))
    print('Generated original icon in 29/58/87 and 60/120/180 sizes')
