# Makes Resources/AppIcon.png and Resources/AppIcon.iconset from a square image.
# Usage: python3 tools/make_icon.py Resources/AppIcon-source.jpg Resources
# Needs Pillow and numpy (pip3 install pillow numpy). Then ./make_app.sh builds the .icns.
from PIL import Image, ImageDraw, ImageFilter, ImageChops
import numpy as np, sys, os
src, outdir = sys.argv[1], sys.argv[2]
img = Image.open(src).convert("RGB")
w, h = img.size; s = min(w, h)
img = img.crop(((w-s)//2, (h-s)//2, (w-s)//2+s, (h-s)//2+s))
C, B = 1024, 824                    # canvas, icon body (Big Sur grid)
SS = 4                              # supersample for smooth mask edges
n = B*SS
# Superellipse (n≈5) approximates Apple's continuous-corner squircle.
y, x = np.mgrid[0:n, 0:n].astype(np.float64)
u = np.abs((x + 0.5) / (n/2) - 1); v = np.abs((y + 0.5) / (n/2) - 1)
mask = ((u**5 + v**5) <= 1).astype(np.uint8) * 255
mask = Image.fromarray(mask, "L").resize((B, B), Image.LANCZOS)
body = img.resize((B, B), Image.LANCZOS).convert("RGBA")
body.putalpha(mask)
# Subtle 1px inner highlight edge, like system icons.
canvas = Image.new("RGBA", (C, C), (0, 0, 0, 0))
off = (C - B)//2
shadow = Image.new("RGBA", (C, C), (0, 0, 0, 0))
sh_mask = Image.new("L", (C, C), 0); sh_mask.paste(mask, (off, off + 10))
shadow.putalpha(sh_mask.point(lambda a: int(a*0.5)).filter(ImageFilter.GaussianBlur(14)))
canvas = Image.alpha_composite(canvas, shadow)
layer = Image.new("RGBA", (C, C), (0, 0, 0, 0)); layer.paste(body, (off, off))
canvas = Image.alpha_composite(canvas, layer)
os.makedirs(outdir, exist_ok=True)
canvas.save(os.path.join(outdir, "AppIcon.png"))
iconset = os.path.join(outdir, "AppIcon.iconset"); os.makedirs(iconset, exist_ok=True)
for base in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        px = base*scale
        name = f"icon_{base}x{base}" + ("@2x" if scale == 2 else "") + ".png"
        canvas.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
print("ok")
