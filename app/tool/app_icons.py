"""Makes every icon of the program from the LOLO logo, LOLO Bot, which it
draws itself (the geometry below; art/logo/lolo_logo.svg, which it also
writes, is the same logo as a vector): a round black head with a green rim,
two big green eyes with a white glint, a smile, and a pink ribbon bow on the
rim's upper left, tilted like a hair bow, on a near-black rounded tile.

The bow: two rounded, puffy loops, lighter at the top and deeper pink at the
bottom, each with a soft shadow where it folds into the knot, a soft
highlight along its upper curve and a crease; a rounded knot with a shine;
two short tails with notched ends; a thin dark-pink edge.

Smaller sizes draw it simpler, so it still reads: from a head of about 60 px
down to 22 px ('small') the rim is thicker, the eyes and smile bigger, the
bow flat pink with its folds, a dark gap around it; below that ('tiny',
16 px icons) no smile, no glints, no tails, and the bow larger, two loops
round a dark knot.

From it:

- Android (android/app/src/main/res): an adaptive icon for Android 8+, a
  near-black background layer and the bot as the foreground layer, 108 dp
  each, which the launcher crops to its own shape (round launchers too:
  ic_launcher_round); ic_launcher.png and ic_launcher_round.png for older
  Android; the Android TV banner (drawable-xhdpi/banner.png, 320 x 180 px):
  the bot and the name. The status bar icon (drawable/ic_stat_logo.xml, also
  the Quick Settings tile's) and the themed icon's monochrome layer
  (drawable/ic_launcher_monochrome.xml, Android 13+) are the bot's
  silhouette in white on transparent (the head with its eyes and smile cut
  out, and the bow above it), written here as vectors.
- macOS (macos/Runner/Assets.xcassets/AppIcon.appiconset): the tile in
  Apple's grid, a rounded square of 824 in 1024 with room for its shadow,
  in the sizes the icon set lists.
- Windows (windows/runner/resources/app_icon.ico, which the installer also
  uses): the tile in every size Explorer and the taskbar use.
- Linux (linux/runner/resources/app_icon.png, the menu's icon): the tile.
- The core (core/internal/desktop/appicon.ico, its executable's icon) and
  its web dashboard (core/internal/service/web/icon.png).
- The app's logo (assets/logo.png, the AppLogo in the app's header and on
  About) and the README's (docs/images/logo.png).
- The tray icons: the bot without the tile, its rim and eyes in the state's
  color: grey while off, green while on, red on an error, blue while
  Windows' system proxy points at the core, faded while asleep; while
  connecting the rim fills with green clockwise from the top (four frames).
  The app's tray (assets/tray: .ico for Windows, 64 px .png elsewhere):
  off, busy1 to busy4, on and idle, error. The core's tray
  (core/internal/desktop/tray: .ico for Windows, 32 px .png elsewhere):
  running, set, running-asleep, set-asleep, waiting (the first connecting
  frame), error, off.

Run from app/ after changing the logo or the colors (needs Pillow):

    python tool/app_icons.py
"""
import math
import os

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, '..')
ROOT = os.path.join(APP, '..')
CORE = os.path.join(ROOT, 'core')
RES = os.path.join(APP, 'android', 'app', 'src', 'main', 'res')
FONT = os.path.join(APP, 'assets', 'fonts', 'Inter', 'Inter-Bold.ttf')

GREEN = (0, 230, 118)
TILE = (10, 15, 12)
BLACK = (0, 0, 0)
WHITE = (255, 255, 255)
GREY = (150, 158, 154)
RED = (240, 60, 80)
BLUE = (96, 165, 250)
PINK = (255, 95, 162)
PINK_LIGHT = (255, 170, 205)
PINK_SHINE = (255, 214, 232)
PINK_DEEP = (214, 52, 126)
PINK_EDGE = (160, 28, 88)


def hexc(c):
    return '#%02X%02X%02X' % c[:3]


# ---------------------------------------------------------------- geometry
# Everything on a 1024 grid, y down.

HEAD = (512, 540)
R_OUT, R_IN = 360, 300
EYES = (417, 607)
EYE_Y, EYE_RX, EYE_RY = 520, 55, 80

# The bow's knot on the rim's upper left (115 degrees round from the top),
# tilted along it.
BOW_AT = (372, 244)
BOW_TILT = -20
BOW_SCALE = 0.86

# The bow in its own frame, the knot at (0, 0), before the tilt. Each shape
# is a start point and segments: a point (a line) or three (a cubic).
LOOP = ((12, -24), [((52, -132), (188, -160), (212, -72)),
                    ((232, 2), (176, 78), (104, 66)),
                    ((64, 60), (32, 40), (12, 22))])
FOLD = ((8, -30), [((44, -84), (104, -92), (124, -52)),
                   ((112, -16), (92, 16), (56, 34)),
                   ((36, 30), (18, 20), (8, 18))])
SHINE = ((78, -104), [((118, -136), (186, -126), (196, -74)),
                      ((172, -96), (124, -106), (78, -104))])
CREASE = ((26, -6), [((62, -26), (98, -38), (134, -40)),
                     ((98, -28), (62, -14), (26, 6))])
TAIL_R = ((30, 8), [((60, 44), (88, 86), (106, 132)),
                    (80, 126), (62, 156),
                    ((48, 116), (22, 74), (-12, 34))])
TAIL_L = ((-30, 8), [((-50, 48), (-64, 92), (-70, 140)),
                     (-47, 128), (-24, 150),
                     ((-22, 110), (-4, 72), (12, 34))])
KNOT = ((0, -42), [((32, -42), (44, -20), (44, 2)),
                   ((44, 28), (28, 44), (0, 44)),
                   ((-28, 44), (-44, 28), (-44, 2)),
                   ((-44, -20), (-32, -42), (0, -42))])
KNOT_SHINE = ((-20, -26), [((-8, -36), (14, -34), (22, -22)),
                           ((8, -26), (-8, -22), (-24, -10)),
                           ((-26, -16), (-24, -22), (-20, -26))])


def mirror(shape):
    start, segs = shape
    flip = lambda p: (-p[0], p[1])
    return flip(start), [tuple(flip(p) for p in s) if isinstance(s[0], tuple) else flip(s) for s in segs]


def bezier(p0, p1, p2, p3, n=24):
    out = []
    for i in range(1, n + 1):
        t = i / n
        u = 1 - t
        out.append((u ** 3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t ** 3 * p3[0],
                    u ** 3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t ** 3 * p3[1]))
    return out


def transform(shape, at, tilt, scale):
    """The shape with every point (control points too) moved into the grid."""
    c, s = math.cos(math.radians(tilt)), math.sin(math.radians(tilt))
    f = lambda p: (at[0] + (p[0] * c - p[1] * s) * scale, at[1] + (p[0] * s + p[1] * c) * scale)
    start, segs = shape
    return f(start), [tuple(f(p) for p in seg) if isinstance(seg[0], tuple) else f(seg) for seg in segs]


def points(shape):
    start, segs = shape
    pts = [start]
    for seg in segs:
        if isinstance(seg[0], tuple):
            pts += bezier(pts[-1], *seg)
        else:
            pts.append(seg)
    return pts


def path_data(shape, k=1.0, dx=0.0, dy=0.0):
    """The shape as SVG / VectorDrawable path data."""
    p = lambda q: '%.2f,%.2f' % (q[0] * k + dx, q[1] * k + dy)
    start, segs = shape
    out = 'M' + p(start)
    for seg in segs:
        out += ('C' + ' '.join(p(q) for q in seg)) if isinstance(seg[0], tuple) else 'L' + p(seg)
    return out + 'Z'


def bow_args(detail):
    if detail == 'tiny':
        return dict(at=(392, 226), tilt=-12, scale=BOW_SCALE * 1.45)
    return dict(at=BOW_AT, tilt=BOW_TILT, scale=BOW_SCALE * (1.0 if detail == 'full' else 1.12))


def bow_parts(detail):
    """The bow's shapes in drawing order: (shape, fill, kind). fill is a
    color, a color with alpha, or ('grad', top, bottom); kind: 'solid' (with
    its edge), 'soft' (blurred, inside the solid before it) or 'crease'."""
    loop_fill = ('grad', PINK_LIGHT, PINK_DEEP)
    parts = []
    if detail != 'tiny':
        tail = ('grad', PINK, PINK_DEEP) if detail == 'full' else PINK_DEEP
        parts += [(TAIL_L, tail, 'solid'), (TAIL_R, tail, 'solid')]
    for side in (lambda x: x, mirror):
        parts.append((side(LOOP), loop_fill if detail == 'full' else PINK, 'solid'))
        if detail == 'full':
            parts.append((side(FOLD), PINK_DEEP + (200,), 'soft'))
            parts.append((side(SHINE), PINK_SHINE + (230,), 'soft'))
            parts.append((side(CREASE), PINK_EDGE + (150,), 'crease'))
        elif detail == 'small':
            parts.append((side(FOLD), PINK_DEEP + (200,), 'soft'))
    knot = {'full': ('grad', PINK_LIGHT, PINK), 'small': PINK, 'tiny': PINK_EDGE}[detail]
    parts.append((KNOT, knot, 'solid'))
    if detail == 'full':
        parts.append((KNOT_SHINE, WHITE + (170,), 'soft'))
    return parts


def detail_for(head_px):
    """How much the head can carry at head_px pixels across."""
    if head_px >= 60:
        return 'full'
    if head_px >= 22:
        return 'small'
    return 'tiny'


# ----------------------------------------------------------------- raster

def gradient(size, top, bottom, y0, y1):
    col = Image.new('RGBA', (1, size[1]))
    for y in range(size[1]):
        t = min(1.0, max(0.0, (y - y0) / max(1.0, y1 - y0)))
        col.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    return col.resize(size)


def morph(mask, radius, grow):
    """mask grown (grow) or shrunk by radius px. Large radii work on a smaller
    copy, which is quick and smooth enough for a soft edge."""
    if radius < 1:
        return mask
    f = max(1, int(radius // 3))
    small = mask.resize((max(1, mask.width // f), max(1, mask.height // f)), Image.BILINEAR) if f > 1 else mask
    n = max(1, round(radius / f)) * 2 + 1
    small = small.filter(ImageFilter.MaxFilter(n) if grow else ImageFilter.MinFilter(n))
    if f == 1:
        return small
    return small.resize(mask.size, Image.BILINEAR).point(lambda v: 0 if v < 64 else (255 if v > 192 else (v - 64) * 2))


def draw_bow(img, k, ox, oy, detail, tint=None):
    """The bow on img, k px per grid unit, the grid's origin at (ox, oy)."""
    tint = tint or (lambda c: c)
    a = bow_args(detail)
    scale = a['scale']
    raw = lambda shape: [(x * k + ox, y * k + oy) for x, y in points(transform(shape, a['at'], a['tilt'], scale))]
    # Work on the bow's own box, not the whole canvas.
    allpts = [p for shape, _, _ in bow_parts(detail) for p in raw(shape)]
    m = 30 * k + 4
    bx0 = max(0, int(min(p[0] for p in allpts) - m))
    by0 = max(0, int(min(p[1] for p in allpts) - m))
    bx1 = min(img.width, int(max(p[0] for p in allpts) + m) + 1)
    by1 = min(img.height, int(max(p[1] for p in allpts) + m) + 1)
    if bx1 <= bx0 or by1 <= by0:
        return
    local = img.crop((bx0, by0, bx1, by1))
    to_px = lambda shape: [(x - bx0, y - by0) for x, y in raw(shape)]
    if detail != 'full':
        # A dark gap round the bow, so it stands apart from the rim.
        union = Image.new('L', local.size, 0)
        for shape, _, kind in bow_parts(detail):
            if kind == 'solid':
                ImageDraw.Draw(union).polygon(to_px(shape), fill=255)
        local.paste(BLACK + (255,), (0, 0), morph(union, (22 if detail == 'tiny' else 14) * k, True))
    edge = 6 * scale * k
    clip = None
    for shape, fill, kind in bow_parts(detail):
        poly = to_px(shape)
        mask = Image.new('L', local.size, 0)
        ImageDraw.Draw(mask).polygon(poly, fill=255)
        if kind in ('soft', 'crease'):
            blur = (14 if kind == 'soft' else 3) * scale * k
            mask = ImageChops.multiply(mask.filter(ImageFilter.GaussianBlur(blur)), clip)
        if fill[0] == 'grad':
            ys = [p[1] for p in poly]
            paint = gradient(local.size, tint(fill[1]), tint(fill[2]), min(ys), max(ys))
        else:
            paint = Image.new('RGBA', local.size, tint(fill[:3]) + (255,))
            if len(fill) > 3:
                mask = mask.point(lambda v, al=fill[3]: v * al // 255)
        if kind == 'solid' and detail != 'tiny':
            local.paste(tint(PINK_EDGE) + (255,), (0, 0), mask)
            mask = morph(mask, edge, False)
        local.paste(paint, (0, 0), mask)
        if kind == 'solid':
            clip = mask
    img.paste(local, (bx0, by0))


def head_geometry(detail):
    r_in = {'full': R_IN, 'small': R_IN - 30, 'tiny': R_IN - 55}[detail]
    g = {'full': 1.0, 'small': 1.15, 'tiny': 1.3}[detail]
    smile = None
    if detail != 'tiny':
        smile = (512, 610, 90, 62) if detail == 'full' else (512, 630, 100, 62)
    return r_in, g, smile


def draw_head(img, k, ox, oy, detail, rim=GREEN, eyes=GREEN, level=None, rim_back=GREY):
    """The head; level: the rim filled with rim clockwise from the top up to
    that part of the circle, the rest rim_back."""
    d = ImageDraw.Draw(img)
    cx, cy = HEAD
    box = lambda x, y, rx, ry=None: [(x - rx) * k + ox, (y - (ry or rx)) * k + oy, (x + rx) * k + ox, (y + (ry or rx)) * k + oy]
    r_in, g, smile = head_geometry(detail)
    if level is None:
        d.ellipse(box(cx, cy, R_OUT), fill=rim + (255,))
    else:
        d.ellipse(box(cx, cy, R_OUT), fill=rim_back + (255,))
        if level > 0:
            d.pieslice(box(cx, cy, R_OUT), -90, -90 + 360 * level, fill=rim + (255,))
    d.ellipse(box(cx, cy, r_in), fill=BLACK + (255,))
    for ex in EYES:
        d.ellipse(box(ex, EYE_Y, EYE_RX * g, EYE_RY * g), fill=eyes + (255,))
        if detail != 'tiny':
            d.ellipse(box(ex + 21 * g, EYE_Y - 40 * g, 22 * g), fill=WHITE + (255,))
    if smile:
        sx, sy, ro, ri = smile
        mask = Image.new('L', img.size, 0)
        md = ImageDraw.Draw(mask)
        md.pieslice(box(sx, sy, ro), 30, 150, fill=255)
        md.ellipse(box(sx, sy, ri), fill=0)
        for a in (30, 150):
            r, w = (ro + ri) / 2, (ro - ri) / 2
            md.ellipse(box(sx + r * math.cos(math.radians(a)), sy + r * math.sin(math.radians(a)), w), fill=255)
        img.paste(eyes + (255,), (0, 0), mask)


_BOUNDS = {}


def bot_bounds(detail):
    """The drawing's box on the grid (head and bow)."""
    if detail not in _BOUNDS:
        rgba = Image.new('RGBA', (1024, 1024), (0, 0, 0, 0))
        draw_head(rgba, 1, 0, 0, detail)
        draw_bow(rgba, 1, 0, 0, detail)
        _BOUNDS[detail] = rgba.getchannel('A').getbbox()
    return _BOUNDS[detail]


def bot(size, span=None, detail=None, tile=None, radius=0.225, body=None, ss=4, **colors):
    """The bot on a size px transparent square. span: how much of the square
    the drawing (head and bow) takes, centered; None: the 1024 grid as it is
    (the tile's layout). tile: the rounded tile behind it, its side body
    (default size), centered. colors: draw_head's rim, eyes, level, and
    tint for the bow."""
    S = size * ss
    body = body or size
    img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
    off = (size - body) / 2 * ss
    if tile:
        ImageDraw.Draw(img).rounded_rectangle([off, off, off + body * ss - 1, off + body * ss - 1],
                                              radius=round(body * ss * radius), fill=tile + (255,))
    if span is None:
        k = body * ss / 1024
        detail = detail or detail_for(body * 2 * R_OUT / 1024)
        ox = oy = off
    else:
        guess = detail or detail_for(size * span * 2 * R_OUT / 800)
        x0, y0, x1, y1 = bot_bounds(guess)
        side = max(x1 - x0, y1 - y0)
        k = S * span / side
        detail = guess
        ox = S / 2 - (x0 + x1) / 2 * k
        oy = S / 2 - (y0 + y1) / 2 * k
    head = {n: colors[n] for n in ('rim', 'eyes', 'level', 'rim_back') if n in colors}
    draw_head(img, k, ox, oy, detail, **head)
    draw_bow(img, k, ox, oy, detail, tint=colors.get('tint'))
    return img.resize((size, size), Image.LANCZOS)


def tile(size, radius=0.225, body=None):
    """The app icon: the bot on the near-black rounded tile. Up to 32 px the
    bot fills more of the tile, so it reads."""
    if size <= 32:
        b = body or size
        out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
        off = (size - b) / 2 * 4
        big = Image.new('RGBA', (size * 4, size * 4), (0, 0, 0, 0))
        ImageDraw.Draw(big).rounded_rectangle([off, off, off + b * 4 - 1, off + b * 4 - 1], radius=round(b * 4 * radius), fill=TILE + (255,))
        out.alpha_composite(big.resize((size, size), Image.LANCZOS))
        out.alpha_composite(bot(size, span=0.9 * b / size))
        return out
    return bot(size, tile=TILE, radius=radius, body=body)


# ------------------------------------------------------------------ files

def save_ico(path, images):
    images = sorted(images, key=lambda i: i.width)
    images[-1].save(path, format='ICO', sizes=[(i.width, i.width) for i in images], append_images=images[:-1])


WINDOWS_SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256]


def windows_ico(path):
    save_ico(path, [tile(n) for n in WINDOWS_SIZES])


def android():
    density = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
    for dpi, k in density.items():
        folder = os.path.join(RES, 'mipmap-' + dpi)
        px = round(108 * k)
        # The bot 58% of the canvas, inside the 66 dp circle every launcher
        # shape keeps.
        bot(px, span=0.58, detail='full').save(os.path.join(folder, 'ic_launcher_foreground.png'), optimize=True)
        Image.new('RGBA', (px, px), TILE + (255,)).save(os.path.join(folder, 'ic_launcher_background.png'), optimize=True)
        n = round(48 * k)
        tile(n, radius=0.2).save(os.path.join(folder, 'ic_launcher.png'), optimize=True)
        tile(n, radius=0.5).save(os.path.join(folder, 'ic_launcher_round.png'), optimize=True)


def tv_banner():
    w, h = 320, 180
    out = Image.new('RGBA', (w, h), TILE + (255,))
    art = bot(140, span=0.92, detail='full')
    font = ImageFont.truetype(FONT, 46)
    d = ImageDraw.Draw(out)
    left, top, right, bottom = d.textbbox((0, 0), 'LOLO', font=font)
    gap = 10
    x = (w - (140 + gap + right - left)) / 2
    out.alpha_composite(art, (round(x), (h - 140) // 2))
    d.text((x + 140 + gap - left, (h - (bottom - top)) / 2 - top), 'LOLO', font=font, fill=GREEN + (255,))
    out.save(os.path.join(RES, 'drawable-xhdpi', 'banner.png'), optimize=True)


def macos():
    folder = os.path.join(APP, 'macos', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset')
    size, body = 1024, 824
    off = (size - body) // 2
    shadow = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([off, off + 12, off + body - 1, off + body + 11], radius=round(body * 0.225), fill=(0, 0, 0, 90))
    big = shadow.filter(ImageFilter.GaussianBlur(14))
    big.alpha_composite(bot(size, tile=TILE, radius=0.225, body=body, ss=2))
    for n in [64, 128, 256, 512, 1024]:
        big.resize((n, n), Image.LANCZOS).save(os.path.join(folder, 'app_icon_%d.png' % n), optimize=True)
    for n in (16, 32):
        tile(n, radius=0.225, body=round(n * 0.875)).save(os.path.join(folder, 'app_icon_%d.png' % n), optimize=True)


def flat():
    logo = tile(256)
    logo.save(os.path.join(APP, 'assets', 'logo.png'), optimize=True)
    logo.save(os.path.join(ROOT, 'docs', 'images', 'logo.png'), optimize=True)
    logo.save(os.path.join(APP, 'linux', 'runner', 'resources', 'app_icon.png'), optimize=True)
    tile(192).save(os.path.join(CORE, 'internal', 'service', 'web', 'icon.png'), optimize=True)
    windows_ico(os.path.join(APP, 'windows', 'runner', 'resources', 'app_icon.ico'))
    windows_ico(os.path.join(CORE, 'internal', 'desktop', 'appicon.ico'))


def faded(color):
    return tuple(round(c * 0.45 + g * 0.55) for c, g in zip(color, (120, 128, 124)))


def tray_icon(size, **colors):
    """The bot without the tile, filling the square."""
    return bot(size, span=0.98, **colors)


TRAY_SIZES = [16, 20, 24, 32, 48, 64]


def tray_set(**colors):
    return {n: tray_icon(n, **colors) for n in TRAY_SIZES}


def state(color):
    return dict(rim=color, eyes=color)


def tray_states():
    """Every tray icon, by its file's name: the app's and the core's."""
    off = state(GREY)
    asleep = dict(rim=faded(GREEN), eyes=faded(GREEN), tint=faded)
    app = {
        'off': off,
        'on': state(GREEN),
        'idle': state(GREEN),
        'error': state(RED),
    }
    for frame in range(1, 5):
        app['busy%d' % frame] = dict(rim=GREEN, eyes=GREEN, level=frame / 4, rim_back=GREY)
    core = {
        'running': state(GREEN),
        'set': state(BLUE),
        'running-asleep': asleep,
        'set-asleep': dict(rim=faded(BLUE), eyes=faded(BLUE), tint=faded),
        'waiting': app['busy1'],
        'error': state(RED),
        'off': off,
    }
    return app, core


def tray():
    app, core = tray_states()
    folder = os.path.join(APP, 'assets', 'tray')
    for name, colors in app.items():
        set_ = tray_set(**colors)
        save_ico(os.path.join(folder, name + '.ico'), list(set_.values()))
        set_[64].save(os.path.join(folder, name + '.png'), optimize=True)
    folder = os.path.join(CORE, 'internal', 'desktop', 'tray')
    for name, colors in core.items():
        set_ = tray_set(**colors)
        save_ico(os.path.join(folder, name + '.ico'), list(set_.values()))
        set_[32].save(os.path.join(folder, name + '.png'), optimize=True)


# ---------------------------------------------------------------- vectors

def circle_path(cx, cy, r):
    return 'M%.2f,%.2fa%.2f,%.2f 0 1,0 %.2f,0a%.2f,%.2f 0 1,0 %.2f,0Z' % (cx - r, cy, r, r, 2 * r, r, r, -2 * r)


def ellipse_path(cx, cy, rx, ry):
    return 'M%.2f,%.2fa%.2f,%.2f 0 1,0 %.2f,0a%.2f,%.2f 0 1,0 %.2f,0Z' % (cx - rx, cy, rx, ry, 2 * rx, rx, ry, -2 * rx)


def smile_path(sx, sy, ro, ri, k, dx, dy):
    """The smile, a band from 30 to 150 degrees with round ends."""
    p = lambda r, a: (sx + r * math.cos(math.radians(a)), sy + r * math.sin(math.radians(a)))
    w = (ro - ri) / 2
    f = lambda q: '%.2f,%.2f' % (q[0] * k + dx, q[1] * k + dy)
    a, b, c, d = p(ro, 30), p(ro, 150), p(ri, 150), p(ri, 30)
    return ('M%s A%.2f,%.2f 0 0,1 %s A%.2f,%.2f 0 0,1 %s A%.2f,%.2f 0 0,0 %s A%.2f,%.2f 0 0,1 %sZ'
            % (f(a), ro * k, ro * k, f(b), w * k, w * k, f(c), ri * k, ri * k, f(d), w * k, w * k, f(a)))


# The silhouette's bow: just off the head's upper left, a clear gap between
# them (white on white would merge them into a blob), without tails.
_A = math.radians(-110)
SILHOUETTE_BOW = dict(at=(512 + 444 * math.cos(_A), 540 + 444 * math.sin(_A)), tilt=-20, scale=0.9)


def silhouette_paths(k, dx, dy, fill='#FFFFFFFF'):
    """The bot's silhouette as VectorDrawable paths: the head with its eyes
    and smile cut out (even-odd), and the bow (two loops, the knot)."""
    cx, cy = HEAD
    g = 1.15
    head = circle_path(cx * k + dx, cy * k + dy, R_OUT * k)
    for ex in EYES:
        head += ellipse_path(ex * k + dx, EYE_Y * k + dy, EYE_RX * g * k, EYE_RY * g * k)
    head += smile_path(512, 640, 110, 62, k, dx, dy)
    bow = ''.join(path_data(transform(s, **SILHOUETTE_BOW), k, dx, dy) for s in (LOOP, mirror(LOOP), KNOT))
    return ('        <path\n            android:fillColor="%s"\n            android:fillType="evenOdd"\n'
            '            android:pathData="%s" />\n'
            '        <path\n            android:fillColor="%s"\n            android:pathData="%s" />\n') % (fill, head, fill, bow)


def silhouette_box():
    """The head and the silhouette's bow, on the grid."""
    pts = [p for s in (LOOP, mirror(LOOP), KNOT) for p in points(transform(s, **SILHOUETTE_BOW))]
    return (min(min(p[0] for p in pts), HEAD[0] - R_OUT), min(min(p[1] for p in pts), HEAD[1] - R_OUT),
            max(max(p[0] for p in pts), HEAD[0] + R_OUT), max(max(p[1] for p in pts), HEAD[1] + R_OUT))


def silhouette_fit(side, span):
    x0, y0, x1, y1 = silhouette_box()
    k = side * span / max(x1 - x0, y1 - y0)
    return k, side / 2 - (x0 + x1) / 2 * k, side / 2 - (y0 + y1) / 2 * k


VECTOR = '''<?xml version="1.0" encoding="utf-8"?>
<!-- %s
     Made by tool/app_icons.py. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="%ddp"
    android:height="%ddp"
    android:viewportWidth="%d"
    android:viewportHeight="%d">
    <group>
%s    </group>
</vector>
'''


def android_vectors():
    drawable = os.path.join(RES, 'drawable')
    # Status bar and Quick Settings: the bot 23 of the 24 dp.
    k, dx, dy = silhouette_fit(24, 23 / 24)
    with open(os.path.join(drawable, 'ic_stat_logo.xml'), 'w', newline='\n') as f:
        f.write(VECTOR % ('The notification\'s small icon and the Quick Settings tile\'s: LOLO\n'
                          '     Bot\'s silhouette (the head with its eyes and smile cut out, the\n'
                          '     bow), white on transparent.',
                          24, 24, 24, 24, silhouette_paths(k, dx, dy)))
    # Themed icon: as big as the foreground layer's bot (58% of 108).
    k, dx, dy = silhouette_fit(108, 0.58)
    with open(os.path.join(drawable, 'ic_launcher_monochrome.xml'), 'w', newline='\n') as f:
        f.write(VECTOR % ('The launcher icon\'s monochrome layer (Android 13+ themed icons): LOLO\n'
                          '     Bot\'s silhouette on the adaptive icon\'s 108 dp canvas; the launcher\n'
                          '     tints it.',
                          108, 108, 108, 108, silhouette_paths(k, dx, dy)))


def silhouette_preview(size):
    """The status bar icon as the vector draws it (for checking)."""
    s = 8
    img = Image.new('L', (size * s, size * s), 0)
    k, dx, dy = silhouette_fit(size * s, 23 / 24)
    d = ImageDraw.Draw(img)
    cx, cy = HEAD
    d.ellipse([(cx - R_OUT) * k + dx, (cy - R_OUT) * k + dy, (cx + R_OUT) * k + dx, (cy + R_OUT) * k + dy], fill=255)
    for ex in EYES:
        d.ellipse([(ex - EYE_RX * 1.15) * k + dx, (EYE_Y - EYE_RY * 1.15) * k + dy,
                   (ex + EYE_RX * 1.15) * k + dx, (EYE_Y + EYE_RY * 1.15) * k + dy], fill=0)
    sx, sy, ro, ri = 512, 640, 110, 62
    band = Image.new('L', img.size, 0)
    bd = ImageDraw.Draw(band)
    bd.pieslice([(sx - ro) * k + dx, (sy - ro) * k + dy, (sx + ro) * k + dx, (sy + ro) * k + dy], 30, 150, fill=255)
    bd.ellipse([(sx - ri) * k + dx, (sy - ri) * k + dy, (sx + ri) * k + dx, (sy + ri) * k + dy], fill=0)
    for a in (30, 150):
        r, w = (ro + ri) / 2, (ro - ri) / 2
        px, py = sx + r * math.cos(math.radians(a)), sy + r * math.sin(math.radians(a))
        bd.ellipse([(px - w) * k + dx, (py - w) * k + dy, (px + w) * k + dx, (py + w) * k + dy], fill=255)
    img = ImageChops.subtract(img, band)
    d = ImageDraw.Draw(img)
    for shape in (LOOP, mirror(LOOP), KNOT):
        d.polygon([(x * k + dx, y * k + dy) for x, y in points(transform(shape, **SILHOUETTE_BOW))], fill=255)
    return img.resize((size, size), Image.LANCZOS)


def svg_master():
    """art/logo/lolo_logo.svg: the logo on its tile, as a vector."""
    a = bow_args('full')
    defs, body = [], []
    gid = [0]

    def grad(top, bottom):
        gid[0] += 1
        defs.append('    <linearGradient id="g%d" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="%s"/>'
                    '<stop offset="1" stop-color="%s"/></linearGradient>' % (gid[0], hexc(top), hexc(bottom)))
        return 'url(#g%d)' % gid[0]

    clip = None
    for shape, fill, kind in bow_parts('full'):
        d = path_data(transform(shape, a['at'], a['tilt'], a['scale']))
        paint = grad(fill[1], fill[2]) if fill[0] == 'grad' else hexc(fill)
        opacity = '' if fill[0] == 'grad' or len(fill) == 3 else ' fill-opacity="%.2f"' % (fill[3] / 255)
        if kind == 'solid':
            gid[0] += 1
            clip = 'c%d' % gid[0]
            defs.append('    <clipPath id="%s"><path d="%s"/></clipPath>' % (clip, d))
            body.append('  <path d="%s" fill="%s" stroke="%s" stroke-width="%.1f" stroke-linejoin="round"/>'
                        % (d, paint, hexc(PINK_EDGE), 10 * a['scale']))
        else:
            blur = 'soft' if kind == 'soft' else 'crease'
            body.append('  <g clip-path="url(#%s)"><path d="%s" fill="%s"%s filter="url(#%s)"/></g>'
                        % (clip, d, paint, opacity, blur))
    r_in, g, smile = head_geometry('full')
    sx, sy, ro, ri = smile
    head = ['  <circle cx="512" cy="540" r="%d" fill="%s"/>' % (R_OUT, hexc(GREEN)),
            '  <circle cx="512" cy="540" r="%d" fill="#000000"/>' % r_in]
    for ex in EYES:
        head.append('  <ellipse cx="%d" cy="%d" rx="%d" ry="%d" fill="%s"/>' % (ex, EYE_Y, EYE_RX, EYE_RY, hexc(GREEN)))
        head.append('  <circle cx="%d" cy="%d" r="22" fill="#FFFFFF"/>' % (ex + 21, EYE_Y - 40))
    head.append('  <path d="%s" fill="%s"/>' % (smile_path(sx, sy, ro, ri, 1, 0, 0), hexc(GREEN)))
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
           '  <!-- LOLO Bot, the LOLO logo and the master of every icon (app/tool/app_icons.py draws the same). -->\n'
           '  <defs>\n'
           '    <filter id="soft" x="-50%%" y="-50%%" width="200%%" height="200%%"><feGaussianBlur stdDeviation="%.1f"/></filter>\n'
           '    <filter id="crease" x="-50%%" y="-50%%" width="200%%" height="200%%"><feGaussianBlur stdDeviation="%.1f"/></filter>\n'
           '%s\n  </defs>\n'
           '  <rect width="1024" height="1024" rx="230" fill="%s"/>\n%s\n%s\n</svg>\n'
           % (14 * a['scale'], 3 * a['scale'], '\n'.join(defs), hexc(TILE), '\n'.join(head), '\n'.join(body)))
    folder = os.path.join(ROOT, 'art', 'logo')
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, 'lolo_logo.svg'), 'w', newline='\n') as f:
        f.write(svg)


# ------------------------------------------------------------ the widget

WIDGET_STATES = {
    # name: (rim, eyes, halo alpha, closed eyes, rim arc)
    # Off: asleep, grey, his eyes closed. Connecting: a grey rim filling
    # with mint from the top, like the tray's frames. Connected: green.
    'off': ((92, 102, 97), (120, 130, 125), 0, True, None),
    'connecting': ((70, 78, 74), (124, 245, 181), 0x30, False, (124, 245, 181)),
    'on': (GREEN, GREEN, 0x40, False, None),
}


def widget_shapes(state, side=96):
    """The home-screen widget's button for one state: LOLO Bot's face on a
    near-black disc with a halo in the state's color. A list of
    (path data, fill, stroke, stroke width, gradient) in a side x side box,
    drawn in order; fill and stroke are (r, g, b, a) or None, gradient a
    (top color, bottom color, y0, y1) for a vertical fill."""
    rim, eyes, halo, closed, arc = WIDGET_STATES[state]
    c = side / 2
    out = []
    if halo:
        out.append((circle_path(c, c, side * 0.49), rim + (halo,) if arc is None else arc + (halo,), None, 0, None))
    out.append((circle_path(c, c, side * 0.455), TILE + (255,), (eyes if not closed else rim) + (90,), side * 0.012, None))
    # The bot with its bow, 0.74 of the side across, a little low so the
    # bow has room.
    pts = [p for sh in (LOOP, mirror(LOOP), KNOT, TAIL_L, TAIL_R) for p in points(transform(sh, BOW_AT, BOW_TILT, BOW_SCALE))]
    x0 = min(min(p[0] for p in pts), HEAD[0] - R_OUT)
    y0 = min(min(p[1] for p in pts), HEAD[1] - R_OUT)
    x1 = max(max(p[0] for p in pts), HEAD[0] + R_OUT)
    y1 = max(max(p[1] for p in pts), HEAD[1] + R_OUT)
    k = side * 0.70 / max(x1 - x0, y1 - y0)
    dx = c - (x0 + x1) / 2 * k
    dy = c - (y0 + y1) / 2 * k + side * 0.01
    hx, hy = HEAD[0] * k + dx, HEAD[1] * k + dy
    out.append((circle_path(hx, hy, R_OUT * k), rim + (255,), None, 0, None))
    if arc is not None:
        # Three quarters of the rim filled clockwise from the top.
        r = (R_OUT + R_IN) / 2 * k
        a0, a1 = -90, 180
        p0 = (hx + r * math.cos(math.radians(a0)), hy + r * math.sin(math.radians(a0)))
        p1 = (hx + r * math.cos(math.radians(a1)), hy + r * math.sin(math.radians(a1)))
        d = 'M%.2f,%.2f A%.2f,%.2f 0 1,1 %.2f,%.2f' % (p0[0], p0[1], r, r, p1[0], p1[1])
        out.append((d, None, arc + (255,), (R_OUT - R_IN) * k, None))
    out.append((circle_path(hx, hy, R_IN * k), (0, 0, 0, 255), None, 0, None))
    for ex in EYES:
        if closed:
            # Asleep: a closed eye, a soft curve like a smile.
            r = EYE_RX * 0.95 * k
            ey = (EYE_Y + 10) * k + dy
            d = 'M%.2f,%.2f A%.2f,%.2f 0 0,0 %.2f,%.2f' % (ex * k + dx - r, ey, r, r * 0.8, ex * k + dx + r, ey)
            out.append((d, None, eyes + (255,), 22 * k, None))
        else:
            out.append((ellipse_path(ex * k + dx, EYE_Y * k + dy, EYE_RX * k, EYE_RY * k), eyes + (255,), None, 0, None))
            out.append((circle_path((ex + 21) * k + dx, (EYE_Y - 40) * k + dy, 22 * k), WHITE + (255,), None, 0, None))
    sx, sy, ro, ri = 512, 610, 90, 62
    if closed:
        sx, sy, ro, ri = 512, 640, 60, 40
    out.append((smile_path(sx, sy, ro, ri, k, dx, dy), eyes + (255,), None, 0, None))
    for shape, fill, kind in bow_parts('small'):
        if kind != 'solid':
            continue
        d = path_data(transform(shape, BOW_AT, BOW_TILT, BOW_SCALE), k, dx, dy)
        if fill[0] == 'grad':
            out.append((d, None, PINK_EDGE + (255,), 7 * k, (fill[1], fill[2])))
        else:
            out.append((d, fill + (255,) if len(fill) == 3 else fill, PINK_EDGE + (255,), 7 * k, None))
    return out


def _argb(c):
    return '#%02X%02X%02X%02X' % (c[3], c[0], c[1], c[2])


def widget_vector(state, side=96):
    """The widget's button as a VectorDrawable."""
    paths = []
    for d, fill, stroke, width, grad in widget_shapes(state, side):
        attrs = ['android:pathData="%s"' % d]
        if fill is not None:
            attrs.append('android:fillColor="%s"' % _argb(fill))
        if stroke is not None:
            attrs += ['android:strokeColor="%s"' % _argb(stroke), 'android:strokeWidth="%.2f"' % width,
                      'android:strokeLineCap="round"', 'android:strokeLineJoin="round"']
        inner = ''
        if grad is not None:
            inner = ('\n        <aapt:attr name="android:fillColor">\n'
                     '            <gradient android:type="linear" android:startX="0" android:startY="%.2f"'
                     ' android:endX="0" android:endY="%.2f" android:startColor="%s" android:endColor="%s" />\n'
                     '        </aapt:attr>\n    ' % (side * 0.05, side * 0.35, _argb(grad[0] + (255,)), _argb(grad[1] + (255,))))
        paths.append('    <path\n        %s>%s</path>' % ('\n        '.join(attrs), inner))
    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<!-- The home-screen widget\'s button, %s: LOLO Bot\'s face on a dark disc\n'
            '     in the state\'s color. Made by tool/app_icons.py (widget_vectors). -->\n'
            '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
            '    xmlns:aapt="http://schemas.android.com/aapt"\n'
            '    android:width="%ddp"\n    android:height="%ddp"\n'
            '    android:viewportWidth="%d"\n    android:viewportHeight="%d">\n%s\n</vector>\n'
            % (state, side, side, side, side, '\n'.join(paths)))


def widget_svg(state, side=96):
    """The same button as SVG, for checking it (and for previews)."""
    defs, body = [], []
    for i, (d, fill, stroke, width, grad) in enumerate(widget_shapes(state, side)):
        css = lambda c: 'rgb(%d,%d,%d)" %s-opacity="%.3f' % (c[0], c[1], c[2], '%s', c[3] / 255)
        a = []
        if grad is not None:
            defs.append('<linearGradient id="g%d" gradientUnits="userSpaceOnUse" x1="0" y1="%.2f" x2="0" y2="%.2f">'
                        '<stop offset="0" stop-color="%s"/><stop offset="1" stop-color="%s"/></linearGradient>'
                        % (i, side * 0.05, side * 0.35, hexc(grad[0]), hexc(grad[1])))
            a.append('fill="url(#g%d)"' % i)
        elif fill is not None:
            a.append(('fill="' + css(fill) + '"') % 'fill')
        else:
            a.append('fill="none"')
        if stroke is not None:
            a.append(('stroke="' + css(stroke) + '"') % 'stroke')
            a.append('stroke-width="%.2f" stroke-linecap="round" stroke-linejoin="round"' % width)
        body.append('<path d="%s" %s/>' % (d, ' '.join(a)))
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d"><defs>%s</defs>%s</svg>'
            % (side, side, side, side, ''.join(defs), ''.join(body)))


def widget_vectors():
    """drawable/widget_button_{off,connecting,on}.xml."""
    drawable = os.path.join(RES, 'drawable')
    for state in WIDGET_STATES:
        with open(os.path.join(drawable, 'widget_button_%s.xml' % state), 'w', newline='\n') as f:
            f.write(widget_vector(state))


def main():
    svg_master()
    android()
    android_vectors()
    widget_vectors()
    tv_banner()
    macos()
    flat()
    tray()


if __name__ == '__main__':
    main()
