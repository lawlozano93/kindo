"""Board renderer.

Pure white background and pure black ink — the physical panel supplies the paper
tone, so rendering the cream would just wash out contrast.

Emoji are never drawn. On a 16-level grayscale panel they collapse into
indistinguishable smudges, so priority and done get their own visual language:
a left rule for priority, a filled box and strikethrough for done.
"""

from __future__ import annotations

import hashlib
import io
import sqlite3
from datetime import datetime
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

WHITE, BLACK, GREY, HAIRLINE = 255, 0, 128, 190

MARGIN = 56
BOX = 36
GAP = 26
# 300ppi means 70px is under 6mm — tighter than a fingertip reliably hits.
# At 104 the inset hit area is ~92px (~7.8mm), which is comfortable, and 12 rows
# still fit on the panel.
ROW_H = 104
HEADER_RULE_Y = 172
FIRST_ROW_Y = 218
FOOTER_H = 96

FONT_CANDIDATES = [
    "/System/Library/Fonts/Helvetica.ttc",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
]


def _font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    for path in FONT_CANDIDATES:
        if Path(path).exists():
            try:
                # Helvetica.ttc index 1 is Bold.
                return ImageFont.truetype(path, size, index=1 if bold and path.endswith(".ttc") else 0)
            except OSError:
                continue
    return ImageFont.load_default(size)


def content_hash(tasks: list[sqlite3.Row]) -> str:
    """Fingerprint of what's *visible*.

    Deliberately excludes any timestamp. If the hash moved on every render the
    Kindle would download the full PNG every poll, which is exactly the battery
    cost the /hash endpoint exists to avoid.
    """
    h = hashlib.sha256()
    for t in tasks:
        h.update(f"{t['message_id']}|{t['content']}|{t['done']}|{t['priority']}\n".encode())
    return h.hexdigest()[:16]


def _fit(text: str, font: ImageFont.FreeTypeFont, max_width: int) -> str:
    if font.getlength(text) <= max_width:
        return text
    ellipsis = "…"
    while text and font.getlength(text + ellipsis) > max_width:
        text = text[:-1]
    return text.rstrip() + ellipsis


def layout_size(width: int, height: int, rotate: int) -> tuple[int, int]:
    """Canvas to draw on, given the physical panel and a rotation."""
    return (height, width) if rotate in (90, 270) else (width, height)


def footer_buttons(lw: int, lh: int) -> list[tuple[str, int, int, int, int]]:
    """(name, left, right, top, bottom) in *layout* coordinates.

    Shared by the renderer and the hit map so the drawing and the touch targets
    can't drift apart.
    """
    fy = lh - FOOTER_H
    top, bottom = fy + 16, lh - 18
    mid = lw // 2
    return [
        ("__refresh", MARGIN, mid - 90, top, bottom),
        ("__rotate", mid - 74, mid + 74, top, bottom),
        ("__quit", mid + 90, lw - MARGIN, top, bottom),
    ]


def _to_panel(box: tuple[int, int, int, int], lw: int, lh: int, rotate: int) -> tuple:
    """Map a layout rect to panel coordinates after the image is rotated.

    The device does no maths, so hit areas have to arrive already expressed in
    the framebuffer's own axes.
    """
    left, right, top, bottom = box
    if rotate == 90:  # image rotated counter-clockwise to fill a portrait panel
        return (top, bottom, lw - right, lw - left)
    if rotate == 180:
        return (lw - right, lw - left, lh - bottom, lh - top)
    if rotate == 270:
        return (lh - bottom, lh - top, left, right)
    return (left, right, top, bottom)


def row_map(
    tasks: list[sqlite3.Row], width: int, height: int, rotate: int = 0
) -> list[tuple]:
    """Hit areas on the panel: (id, top, bottom, left, right, done).

    The server draws the board, so it already knows the geometry. Handing it to
    the client means the device needs no layout logic — just "a tap at
    (713, 340), what's that?"

    Only the footer controls are tappable. Ticking a task from the panel was
    tried and removed: a toggle needs immediate feedback to be safe, and on
    e-ink behind a poll loop there isn't any, so a tap that looked ignored got
    repeated and silently undone. Completion lives in Discord and Raycast, where
    the result is visible. These three are safe because a repeat is harmless.
    """
    lw, lh = layout_size(width, height, rotate)
    rows = []
    for name, left, right, top, bottom in footer_buttons(lw, lh):
        l, r, t, b = _to_panel((left, right, top, bottom), lw, lh, rotate)
        rows.append((name, t, b, l, r, 0))
    return rows


def _rotate_glyph(d: ImageDraw.ImageDraw, cx: int, cy: int, r: int) -> None:
    """A circular arrow, drawn rather than typeset.

    No glyph for this is guaranteed in the fonts available on the device, and an
    emoji would be a grey smudge on a 16-level panel.
    """
    d.arc([cx - r, cy - r, cx + r, cy + r], start=40, end=330, fill=BLACK, width=4)
    tip = (cx + r + 5, cy - 2)
    d.polygon([tip, (cx + r - 8, cy - 14), (cx + r - 12, cy + 4)], fill=BLACK)


def render(
    tasks: list[sqlite3.Row],
    width: int,
    height: int,
    changed_at: str | None = None,
    rotate: int = 0,
) -> bytes:
    # Draw on a canvas shaped for the reading orientation, then turn the finished
    # image to fit the panel. The Basic 4 reports canRotate=0 and has no
    # accelerometer, so the rotation has to happen in our pixels, not the OS's.
    width, height = layout_size(width, height, rotate)

    img = Image.new("L", (width, height), WHITE)
    d = ImageDraw.Draw(img)

    f_date = _font(46, bold=True)
    f_count = _font(32)
    f_row = _font(38)
    f_row_bold = _font(38, bold=True)
    f_foot = _font(24)

    open_tasks = [t for t in tasks if not t["done"]]
    done_tasks = [t for t in tasks if t["done"]]

    d.text((MARGIN, 48), datetime.now().strftime("%A %-d %B"), font=f_date, fill=BLACK)
    if changed_at:
        # "updated as of" was a lie: the hash deliberately ignores the clock so
        # an unchanged board isn't re-downloaded every poll, which means this
        # stamp only moves when the content does. Say what it actually is —
        # liveness is the client's job, and it prints "offline" when polls fail.
        d.text((MARGIN, 110), f"last change {changed_at}", font=f_foot, fill=GREY)
    count = f"{len(open_tasks)} open"
    d.text((width - MARGIN - f_count.getlength(count), 64), count, font=f_count, fill=BLACK)
    d.rectangle([MARGIN, HEADER_RULE_Y, width - MARGIN, HEADER_RULE_Y + 3], fill=BLACK)

    text_x = MARGIN + BOX + GAP
    max_text = width - text_x - MARGIN
    capacity = (height - FIRST_ROW_Y - FOOTER_H) // ROW_H

    if not tasks:
        msg = "Nothing to do"
        f_empty = _font(44)
        d.text(
            ((width - f_empty.getlength(msg)) / 2, height / 2 - 40),
            msg,
            font=f_empty,
            fill=GREY,
        )
    else:
        y = FIRST_ROW_Y
        drawn = 0
        for task in open_tasks + done_tasks:
            if drawn >= capacity:
                break
            if drawn == len(open_tasks) and done_tasks and open_tasks:
                d.rectangle([MARGIN, y - 14, width - MARGIN, y - 13], fill=HAIRLINE)

            done = bool(task["done"])
            ink = GREY if done else BLACK
            box = [MARGIN, y + 6, MARGIN + BOX, y + 6 + BOX]

            if done:
                d.rounded_rectangle(box, radius=5, fill=ink)
            else:
                d.rounded_rectangle(box, radius=5, outline=ink, width=3)

            if task["priority"] and not done:
                d.rectangle([24, y + 2, 31, y + ROW_H - 22], fill=BLACK)

            font = f_row_bold if (task["priority"] and not done) else f_row
            # Carry-over is automatic — a task simply stays until ticked. The age
            # badge is what makes that visible, so a task quietly rotting for a
            # week actually says so.
            age = task["age_days"] if "age_days" in task.keys() else 0
            badge = f"{age}d" if (age and age >= 1 and not done) else ""
            badge_w = int(f_foot.getlength(badge)) + 20 if badge else 0

            label = _fit(task["content"], font, max_text - badge_w)
            d.text((text_x, y + 2), label, font=font, fill=ink)
            if badge:
                d.text((width - MARGIN - badge_w + 20, y + 12), badge, font=f_foot, fill=GREY)

            if done:
                # Anchor to the font's ascent so the line crosses the x-height
                # rather than landing on the baseline and reading as an underline.
                ascent, _ = font.getmetrics()
                mid = y + 2 + int(ascent * 0.58)
                d.rectangle([text_x, mid, text_x + font.getlength(label), mid + 2], fill=ink)

            y += ROW_H
            drawn += 1

        hidden = len(tasks) - drawn
        if hidden > 0:
            d.text((text_x, y + 6), f"+{hidden} more", font=f_foot, fill=GREY)

    # Draw the footer as buttons rather than words. They're the only things on
    # the panel that respond to touch, so they should look like it.
    d.rectangle([MARGIN, height - FOOTER_H, width - MARGIN, height - FOOTER_H + 1], fill=HAIRLINE)

    for name, left, right, top, bottom in footer_buttons(width, height):
        d.rounded_rectangle([left, top, right, bottom], radius=10, outline=BLACK, width=2)
        if name == "__rotate":
            _rotate_glyph(d, (left + right) // 2, (top + bottom) // 2, 17)
        else:
            label = "Refresh" if name == "__refresh" else "Quit"
            tw = f_count.getlength(label)
            d.text((left + (right - left - tw) / 2, top + 14), label, font=f_count, fill=BLACK)

    if rotate:
        # ROTATE_90 is counter-clockwise; combined with the layout swap above this
        # puts the top of the board along the panel's left edge.
        img = img.transpose(
            {90: Image.ROTATE_90, 180: Image.ROTATE_180, 270: Image.ROTATE_270}[rotate]
        )

    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()
