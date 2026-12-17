#!/usr/bin/env python3
"""Build offline equirectangular planet textures (requires ffmpeg). Earth input: NASA SVS Blue Marble #2915.

Usage: python3 scripts/generate-planet-atlases.py /path/to/bluemarble-2048.png
The other four surfaces are procedural and do not use reference-app assets.
Outputs 2:1 textures sampled directly by MolePlanetTexture at display refresh;
the filename is kept for the documented workflow.
"""
from math import cos, pi, sin
from pathlib import Path
import random
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1] / 'desktop/Sources/ResourceManagement/Resources'


def texture(kind):
    rng = random.Random(72 if kind == 'Moon' else 481 if kind == 'Mars' else 142)
    # Large albedo patches and smaller craters are periodic around longitude.
    spots = [(rng.uniform(-pi, pi), rng.uniform(-1.4, 1.4), rng.uniform(.07, .27), rng.uniform(.08, .31)) for _ in range(38)]
    endpoints = {
        'Moon': ((88, 98, 108), (225, 229, 226)),
        'Mars': ((91, 33, 23), (246, 170, 111)),
        'Slate': ((80, 73, 68), (231, 224, 202)),
        'Giant': ((111, 58, 42), (251, 224, 176)),
    }
    low, high = endpoints[kind]
    data = bytearray()
    for y in range(256):
        v = (0.5 - y / 256) * pi
        for x in range(512):
            u = (x / 512 - .5) * 2 * pi
            irregular = sin(u*3+v*4)*sin(v*8-u) + .40*sin(u*7-v*12)*cos(u*2+v*18)
            fine = sin(u*31 + v*18) * sin(v*53-u*17) * .032 + rng.uniform(-.045, .045)
            if kind == 'Giant':
                swirl = sin(u*2+v*3)*.06 + sin(u*5-v*7)*.018
                t = .65 + .17*sin((v+swirl)*31) + .09*sin((v+swirl)*65) + .09*irregular + fine
            else:
                t = .60 + irregular * (.22 if kind == 'Mars' else .16) + fine
                for sx, sy, r, strength in spots:
                    dx = (u - sx + pi) % (2*pi) - pi
                    dy = v - sy
                    q = (dx*dx+dy*dy)/(r*r)
                    if q < 1:
                        t -= strength * (1-q)
                    elif q < 1.25:
                        t += strength * (1.25-q) * .72
            t = max(0., min(1., t))
            data.extend(round(a + (b-a)*t) for a,b in zip(low, high))
    return data, 512, 256


def encode(kind, data, width, height):
    target = ROOT / ('Planet'+kind+'.jpg')
    if target.exists():
        raise SystemExit(f'Won\'t overwrite {target}; regenerate in an isolated checkout.')
    image = subprocess.check_output(['ffmpeg','-v','error','-f','rawvideo','-pix_fmt','rgb24',
                                     '-s',f'{width}x{height}','-i','-','-frames:v','1',
                                     '-f','image2pipe','-c:v','mjpeg','-q:v','2','-'],input=data)
    with target.open('xb') as file:
        file.write(image)
    print(kind,len(image),flush=True)


def main():
    if len(sys.argv) != 2 or not ROOT.is_dir():
        raise SystemExit(__doc__)
    earth = subprocess.check_output(['ffmpeg','-v','error','-i',sys.argv[1],'-vf','scale=1024:512',
                                     '-frames:v','1','-f','rawvideo','-pix_fmt','rgb24','-'])
    assert len(earth)==1024*512*3
    for kind in ('Earth','Moon','Mars','Slate','Giant'):
        data, width, height = (earth,1024,512) if kind=='Earth' else texture(kind)
        encode(kind, data, width, height)


if __name__=='__main__':
    main()
