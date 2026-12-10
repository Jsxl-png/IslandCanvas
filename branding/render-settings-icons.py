#!/usr/bin/env python3
"""Create normal 29-point Settings icons from the unchanged original store art.
Run: python3 branding/render-settings-icons.py (requires py3-pillow).
The store's 512px PNG is read-only input; output is 29/@2x58/@3x87 RGB PNG.
"""
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
DESTINATIONS = (ROOT / 'prefs/Resources',
                ROOT / 'layout/Library/PreferenceLoader/Preferences')
with Image.open(ROOT / 'branding/icon.png') as original:
    original = original.convert('RGB')
    for scale in (1, 2, 3):
        pixels = 29 * scale
        suffix = '' if scale == 1 else f'@{scale}x'
        icon = original.resize((pixels, pixels), Image.Resampling.LANCZOS)
        for directory in DESTINATIONS:
            directory.mkdir(parents=True, exist_ok=True)
            path = directory / f'IslandCanvas{suffix}.png'
            icon.save(path, optimize=True, compress_level=9)
            print(f'{path.relative_to(ROOT)}: {pixels}x{pixels} ({29}pt @{scale}x)')
