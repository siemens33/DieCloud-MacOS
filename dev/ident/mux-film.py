#!/usr/bin/env python3
"""Mux the original processed image sequence and sound design into the app's local playback master."""
from pathlib import Path
import argparse, json, os, subprocess, tempfile, wave

def streams(file):
    return json.loads(subprocess.check_output([
        'ffprobe','-v','error','-show_entries','stream=codec_name,codec_type,width,height,r_frame_rate,nb_frames,duration,sample_rate,channels,pix_fmt',
        '-of','json',str(file)]))['streams']

def run():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('picture',type=Path);cli.add_argument('effects',type=Path);cli.add_argument('output',type=Path)
    p=cli.parse_args()
    v=streams(p.picture)
    if len(v)!=1 or not (v[0]['codec_name']=='h264' and v[0]['pix_fmt']=='yuv420p' and v[0]['nb_frames']=='162' and v[0]['r_frame_rate']=='30/1'):
        raise SystemExit('Expected 162 original H.264 / yuv420p picture frames at 30 fps')
    with wave.open(str(p.effects),'rb') as sound:
        if (sound.getnchannels(),sound.getframerate(),sound.getnframes())!=(2,48000,259200):
            raise SystemExit('Expected 259200 stereo effects samples at 48 kHz')
    with tempfile.TemporaryDirectory(dir=p.output.parent) as tmp:
        target=Path(tmp)/'ident.mp4'
        subprocess.run(['ffmpeg','-hide_banner','-loglevel','error','-i',str(p.picture),'-i',str(p.effects),
            '-map','0:v:0','-map','1:a:0','-map_metadata','-1','-c:v','copy','-c:a','aac','-b:a','160k',
            '-ar','48000','-movflags','+faststart',str(target)],check=True)
        s=streams(target)
        if len(s)!=2 or not (s[0]['nb_frames']=='162' and s[1]['codec_name']=='aac' and s[1]['channels']==2 and
                               all(abs(float(x['duration'])-5.4)<.003 for x in s) and target.stat().st_size<=12*1024**2):
            raise SystemExit('Unexpected track timings, codec, or excessive movie size')
        os.replace(target,p.output)
        print(f'{p.output}: {p.output.stat().st_size} bytes, 5.4 s, AVC/AAC stereo / 48 kHz')
if __name__=='__main__':run()
