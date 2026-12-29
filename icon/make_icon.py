"""Turns source.webp (supplied by the user) into the app and tray icons.

    python make_icon.py     -> icon.png (1024 px) and ../windows/icon.ico
"""

from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent

with Image.open(HERE / "source.webp") as source:
    image = source.convert("RGB").resize((1024, 1024), Image.LANCZOS)
image.save(HERE / "icon.png")
# Windows icons get rounded corners; iOS rounds its own.
mask = Image.new("L", (1024, 1024), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, 1023, 1023), radius=228, fill=255)
image.putalpha(mask)
image.save(HERE.parent / "windows" / "icon.ico",
           sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
print("icon written")
