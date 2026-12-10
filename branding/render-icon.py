#!/usr/bin/env python3
"""Reproduce Pgg's icon.png from editable icon.svg. No network or external assets.
Dependencies (Alpine): apk add py3-pillow py3-cairosvg
Run: python3 branding/render-icon.py
"""
from io import BytesIO
from pathlib import Path

import cairosvg
from PIL import Image

HERE = Path(__file__).resolve().parent
SIZE, SCALE = 512, 4  # 2048px vector rasterization, then Lanczos antialiasing.
svg = (HERE / "icon.svg").read_bytes()
png = cairosvg.svg2png(bytestring=svg, output_width=SIZE * SCALE,
                      output_height=SIZE * SCALE)
with Image.open(BytesIO(png)) as image:
    image = image.convert("RGB").resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    image.save(HERE / "icon.png", optimize=True, compress_level=9)
print(f"{HERE / 'icon.png'}: {SIZE}x{SIZE}, RGB, opaque")
