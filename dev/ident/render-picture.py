#!/usr/bin/env python3
"""Render DieCloud's native icon as a displaced, bevelled 3D solid.
Build-only dependencies: C++17 compiler, OpenMP, NumPy, Pillow, SciPy,
fontTools + brotli, FFmpeg. The shipped app requires none of these.
No external assets, no music, no network.
"""
from pathlib import Path
import argparse, io, math, subprocess, tempfile
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter
from scipy.ndimage import distance_transform_edt, gaussian_filter
from fontTools.ttLib import TTFont
ROOT = Path(__file__).resolve().parents[2]
W, H, FPS, FRAMES = 1280,720,30,162
def path(points, curves):
    out=[points]
    for a,b,c in curves:
        p=np.array(out[-1]); a=np.array(a); b=np.array(b); c=np.array(c)
        for t in np.linspace(.0,1.0,45)[1:]:
            out.append(tuple((1-t)**3*p+3*(1-t)**2*t*a+3*(1-t)*t*t*b+t**3*c))
    return out
def relief():
    # The supplied logo is also used unmodified as the material colour.
    # Trace the actual outer D and inner counter, C and miniature cloud contour;
    # distance to the edges creates a sloped raised profile rather than a decal.
    icon=Image.open(ROOT/'resources/DieCloudeIcon.png').convert('RGB')
    mask=Image.new('L',(1024,1024)); d=ImageDraw.Draw(mask)
    D=path((236,297),[((305,297),(380,296),(408,297)),((497,299),(550,356),(550,459)),((550,556),(492,623),(405,627)),((349,628),(273,627),(235,627)),((235,520),(234,400),(236,297))])
    hole=path((279,335),[((318,335),(365,335),(404,335)),((472,338),(509,386),(509,460)),((509,532),(472,580),(408,588)),((366,590),(315,590),(280,590)),((280,503),(279,416),(279,335))])
    C=path((794,429),[((769,413),(741,411),(717,413)),((627,413),(566,468),(566,554)),((566,641),(625,688),(710,685)),((746,683),(771,675),(795,660)),((795,646),(795,627),(795,614)),((771,630),(742,646),(710,646)),((647,646),(609,608),(609,552)),((609,495),(650,454),(716,453)),((741,452),(770,457),(794,472)),((794,457),(794,444),(794,429))])
    d.polygon(D,fill=255);d.polygon(hole,fill=0);d.polygon(C,fill=255)
    cloud=Image.new('L',(1024,1024)); c=ImageDraw.Draw(cloud)
    cloudpoly=path((511,755),[((520,748),(530,745),(541,746)),((557,746),(567,760),(573,780)),((592,778),(604,792),(604,807)),((604,818),(595,826),(584,829)),((560,829),(532,829),(511,829)),((511,808),(511,776),(511,755))])
    c.polygon(cloudpoly,fill=255)
    for i,peak in enumerate([793,784,777,770,766,763,760]):
        x=423+i*13
        c.ellipse((x-2.8,peak,x+2.8,827),fill=255)
    def depth(m, height, bevel):
        a=np.array(m)>127
        dist=distance_transform_edt(a)-distance_transform_edt(~a)
        f=np.clip((dist+.5)/bevel,0,1)
        return height*(f*f*(3-2*f))
    z=gaussian_filter(depth(mask,.050,11)+depth(cloud,.023,4),.65).astype('float32')
    return np.array(icon,dtype='uint8'),z
def titles():
    f=TTFont(ROOT/'ui/fonts/onest-latin.woff2'); f.flavor=None
    raw=io.BytesIO(); f.save(raw); raw.seek(0)
    font=ImageFont.truetype(raw,60)
    if hasattr(font,'get_variation_axes'): font.set_variation_by_axes([530])
    layer=Image.new('L',(W,H)); d=ImageDraw.Draw(layer)
    text='DieCloud'; d.text((W/2,555),text,font=font,fill=255,anchor='mm')
    return layer
def smooth(x):
    x=max(0,min(1,x)); return x*x*(3-2*x)
def polish(frame,num,word):
    t=(num+.5)/FPS
    # Delicate optical bloom, applied only to actual reflected highlights.
    limit=Image.new('L',frame.size)
    lum=frame.convert('L').point(lambda x: max(0,(x-167)*2))
    glow=lum.filter(ImageFilter.GaussianBlur(10))
    a=np.asarray(frame).astype(np.int16)
    a += (np.array(glow,dtype=np.float32)[...,None]*.16).astype(np.int16)
    frame=Image.fromarray(np.uint8(np.clip(a,0,255)))
    alpha=smooth((t-2.87)/.92)
    if alpha:
        mask=word.point(lambda x: int(x*alpha*.97))
        frame.paste((225,229,237),(0,0,W,H),mask)
    tail=smooth((t-4.91)/.49)
    if tail: frame=Image.blend(frame,Image.new('RGB',(W,H),(17,19,24)),tail)
    return frame
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output',type=Path)
    parser.add_argument('--proof',action='store_true',help='render sample contact sheet only')
    parser.add_argument('--threads',default=6,type=int)
    args=parser.parse_args()
    args.output.parent.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(prefix='diecloud-picture-') as tmp:
        tmp=Path(tmp); rgb,z=relief()
        (tmp/'rgb.bin').write_bytes(rgb.tobytes()); (tmp/'z.bin').write_bytes(z.tobytes())
        program=tmp/'ray'
        subprocess.run(['g++','-std=c++17','-O3','-ffast-math','-fopenmp',str(ROOT/'dev/ident/ray-picture.cpp'),'-o',str(program)],check=True)
        frames=[0,24,51,61,65,68,83,115,142,154] if args.proof else list(range(FRAMES))
        cmd=[str(program),str(tmp/'rgb.bin'),str(tmp/'z.bin'),str(W),str(H),str(args.threads),*[str(n) for n in frames]]
        word=titles(); proc=subprocess.Popen(cmd,stdout=subprocess.PIPE)
        enc=None
        if not args.proof:
            enc=subprocess.Popen(['ffmpeg','-hide_banner','-loglevel','warning','-y','-f','rawvideo','-pix_fmt','rgb24','-s',f'{W}x{H}','-r',str(FPS),'-i','pipe:0','-an','-vcodec','libx264','-preset','medium','-crf','19','-pix_fmt','yuv420p','-movflags','+faststart',str(args.output)],stdin=subprocess.PIPE)
        else:
            sheet=Image.new('RGB',(960,math.ceil(len(frames)/2)*292),(18,20,24)); label=ImageDraw.Draw(sheet)
        for index,n in enumerate(frames):
            data=proc.stdout.read(W*H*3)
            if len(data)!=W*H*3: raise RuntimeError(f'Truncated frame {n}')
            frame=polish(Image.frombytes('RGB',(W,H),data),n,word)
            if enc: enc.stdin.write(frame.tobytes())
            else:
                x,y=index%2*480,index//2*292
                sheet.paste(frame.resize((480,270),Image.Resampling.LANCZOS),(x,y))
                label.text((x+10,y+274),f'{n/FPS:0.2f}s',fill='white')
            if index%15==0: print('Rendered',n,flush=True)
        if proc.wait()!=0: raise RuntimeError('ray renderer failed')
        if enc:
            enc.stdin.close()
            if enc.wait()!=0: raise RuntimeError('FFmpeg failed')
        else: sheet.save(args.output)
if __name__=='__main__': main()
