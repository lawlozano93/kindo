"""Generate the Kindo app icon.

A checkbox with a check that breaks out of its own frame. Monochrome on purpose —
the product's whole identity is e-ink, so the icon is paper and ink, no colour.

Rendered at 4x and downsampled, which anti-aliases the diagonals far better than
drawing at final size.

    uv run python -m scripts.make_icon
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent.parent / "assets" / "icon"

SIZE = 1024
SS = 4  # supersample factor

PAPER = (237, 234, 226)
INK = (22, 21, 15)


def draw_icon(bg: tuple[int, int, int], fg: tuple[int, int, int]) -> Image.Image:
    n = SIZE * SS
    img = Image.new("RGB", (n, n), bg)
    d = ImageDraw.Draw(img)

    def s(v: float) -> float:
        return v * SS

    # Rounded tile. Radius ~22% reads as a squircle at icon sizes.
    d.rounded_rectangle([0, 0, n - 1, n - 1], radius=s(228), fill=bg)

    # Portrait frame at the Kindle's own 0.74 screen ratio, so the mark reads as
    # a checked *screen* rather than a generic checkbox.
    d.rounded_rectangle([s(268), s(248), s(668), s(788)], radius=s(34), outline=fg, width=int(s(52)))

    check = [(s(356), s(542)), (s(492), s(672)), (s(768), s(302))]

    # Knock a gap where the check crosses the frame, so the two strokes read as
    # separate objects instead of a collision.
    d.line(check, fill=bg, width=int(s(96)), joint="curve")
    d.line(check, fill=fg, width=int(s(58)), joint="curve")

    for point in (check[0], check[-1]):
        r = s(29)
        d.ellipse([point[0] - r, point[1] - r, point[0] + r, point[1] + r], fill=fg)

    img = img.resize((SIZE, SIZE), Image.LANCZOS)

    # Round the actual corners so the PNG has transparency outside the tile.
    mask = Image.new("L", (SIZE * SS, SIZE * SS), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, SIZE * SS - 1, SIZE * SS - 1], radius=s(228), fill=255
    )
    mask = mask.resize((SIZE, SIZE), Image.LANCZOS)

    out = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out


def contact_sheet(icons: list[tuple[str, Image.Image]]) -> Image.Image:
    """Legibility check — the only test that matters for an icon."""
    sizes = [256, 128, 64, 32, 16]
    pad, gap = 40, 34
    width = pad * 2 + sum(sizes) + gap * (len(sizes) - 1)
    row_h = 256 + 46
    sheet = Image.new("RGB", (width, pad * 2 + row_h * len(icons)), (150, 148, 142))
    d = ImageDraw.Draw(sheet)

    for row, (_, icon) in enumerate(icons):
        y0 = pad + row * row_h
        x = pad
        for size in sizes:
            small = icon.resize((size, size), Image.LANCZOS)
            sheet.paste(small, (x, y0 + (256 - size) // 2), small)
            d.text((x, y0 + 268), f"{size}px", fill=(60, 58, 52))
            x += size + gap
    return sheet


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)

    variants = [
        ("kindo-paper", draw_icon(PAPER, INK)),
        ("kindo-ink", draw_icon(INK, PAPER)),
    ]

    for name, icon in variants:
        icon.save(OUT / f"{name}-1024.png")
        for size in (512, 256, 128, 64, 32, 16):
            icon.resize((size, size), Image.LANCZOS).save(OUT / f"{name}-{size}.png")

    contact_sheet(variants).save(OUT / "preview.png")
    print(f"wrote {len(list(OUT.glob('*.png')))} files to {OUT}")


if __name__ == "__main__":
    main()
