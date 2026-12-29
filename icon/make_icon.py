"""Draws the app icon (original artwork): a desktop window, an earbud and a cursor.

    python make_icon.py     -> icon.png (1024 px) and ../windows/icon.ico
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
S = 2048  # drawn at twice the final size, then scaled down for smooth edges


def gradient(size, top, bottom):
    ramp = Image.new("RGB", (1, size[1]))
    for y in range(size[1]):
        t = y / max(1, size[1] - 1)
        ramp.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return ramp.resize(size).convert("RGBA")


def shape(draw_on_mask, fill_top, fill_bottom, shadow=True):
    """A gradient-filled shape with a soft shadow, as one layer."""
    mask = Image.new("L", (S, S), 0)
    draw_on_mask(ImageDraw.Draw(mask))
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    if shadow:
        soft = mask.filter(ImageFilter.GaussianBlur(36)).point(lambda v: v * 2 // 5)
        layer.paste((5, 10, 50, 255), (0, 34), soft)
    box = mask.getbbox()
    fill = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    fill.paste(gradient((S, box[3] - box[1]), fill_top, fill_bottom), (0, box[1]))
    top = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    top.paste(fill, (0, 0), mask)
    return Image.alpha_composite(layer, top)


def window(d):
    # four panes, slightly rounded
    for x in (330, 1040):
        for y in (330, 900):
            d.rounded_rectangle((x, y, x + 670, y + 530), radius=56, fill=255)


def earbud(d):
    d.ellipse((300, 830, 900, 1390), fill=255)  # body
    d.rounded_rectangle((590, 1120, 800, 1800), radius=105, fill=255)  # stem


ARROW = [(1150, 900), (1150, 1700), (1350, 1520), (1480, 1810), (1650, 1735), (1520, 1450),
         (1780, 1440)]


def cursor(d):
    d.polygon(ARROW, fill=255)


def cursor_edge(d):
    d.polygon(ARROW, fill=255)
    d.line(ARROW + ARROW[:2], fill=255, width=90, joint="curve")


def make() -> Image.Image:
    icon = gradient((S, S), (86, 180, 255), (62, 52, 190))
    icon = Image.alpha_composite(icon, shape(window, (200, 232, 255), (130, 176, 250)))
    icon = Image.alpha_composite(icon, shape(earbud, (255, 255, 255), (214, 220, 232)))
    detail = ImageDraw.Draw(icon)
    detail.ellipse((380, 930, 560, 1180), fill=(58, 62, 78, 255))  # speaker mesh
    detail.rounded_rectangle((648, 1660, 742, 1762), radius=44, fill=(160, 168, 184, 255))
    icon = Image.alpha_composite(icon, shape(cursor_edge, (255, 255, 255), (255, 255, 255)))
    icon = Image.alpha_composite(icon, shape(cursor, (52, 58, 84), (14, 16, 32), shadow=False))
    return icon.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    image = make()
    image.convert("RGB").save(HERE / "icon.png")
    # Windows icons get rounded corners; iOS rounds its own.
    mask = Image.new("L", (1024, 1024), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 1023, 1023), radius=228, fill=255)
    rounded = image.copy()
    rounded.putalpha(mask)
    rounded.save(HERE.parent / "windows" / "icon.ico",
                 sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
    print("icon written")
