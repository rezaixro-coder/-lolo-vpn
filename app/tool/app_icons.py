"""Makes every icon of the program from the LOLO logo, which it draws itself
(the geometry below; art/logo/lolo_logo.svg is the same logo as a vector):
a shield, its outline in LOLO green (#00E676) with a soft glow, black
inside, the word LOLO in green across its upper half, on a near-black
rounded tile.

Small sizes cannot carry the word, so up to 24 px (and in the tray at every
size) the logo is the small mark: the green shield outline with a smaller
solid shield inside it. The tray, the notification icon and the
home-screen widget use that mark too.

From it:

- Android (android/app/src/main/res): an adaptive icon for Android 8+, a
  near-black background layer and the shield as the foreground layer,
  108 dp each, which the launcher crops to its own shape; ic_launcher.png
  for older Android, the tile, rounded; the Android TV banner
  (drawable-xhdpi/banner.png, 320 x 180 px): the shield and the name. The
  status bar icon (drawable/ic_stat_logo.xml, also the Quick Settings
  tile's) and the themed icon's monochrome layer
  (drawable/ic_launcher_monochrome.xml, Android 13+) are the small mark in
  white on transparent, written here as vectors; so is the shield on the
  home-screen widget's buttons (drawable/widget_button_*.xml).
- macOS (macos/Runner/Assets.xcassets/AppIcon.appiconset): the tile in
  Apple's grid, a rounded square of 824 in 1024 with room for its shadow,
  in the sizes the icon set lists.
- Windows (windows/runner/resources/app_icon.ico, which the installer also
  uses): the tile in every size Explorer and the taskbar use.
- Linux (linux/runner/resources/app_icon.png, the menu's icon): the tile.
- The core (core/internal/desktop/appicon.ico, its executable's icon) and
  its web dashboard (core/internal/service/web/icon.png).
- The app's logo (assets/logo.png) and the README's (docs/images/logo.png).
- The tray icons: the small mark, its outline green while on and grey
  while off, the inner shield in the state's color; while connecting the
  inner shield fills from the bottom (four frames). The app's tray
  (assets/tray: .ico for Windows, 64 px .png elsewhere): off, busy1 to
  busy4, on and idle (green), error (red). The core's tray
  (core/internal/desktop/tray: .ico for Windows, 32 px .png elsewhere): one
  icon per state, green while the proxy runs, blue while Windows' system
  proxy points at it, faded while asleep, red on an error, the first
  connecting frame while waiting, grey when off.

Run from app/ after changing the logo or the colors (needs Pillow):

    python tool/app_icons.py
"""
import os

from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, '..')
ROOT = os.path.join(APP, '..')
CORE = os.path.join(ROOT, 'core')
RES = os.path.join(APP, 'android', 'app', 'src', 'main', 'res')
FONT = os.path.join(APP, 'assets', 'fonts', 'Inter', 'Inter-Bold.ttf')

GREEN = (0, 230, 118)
TILE = (5, 8, 6)
BLACK = (0, 0, 0)
GREY = (150, 158, 154)
RED = (240, 60, 80)
BLUE = (96, 165, 250)

# The shield in a 164 x 184 box: a low peak at the top, straight sides,
# straight edges down to the point. STROKE is the outline's width.
SHIELD = [(82, 0), (164, 22), (164, 96), (82, 184), (0, 96), (0, 22)]
SW, SH = 164, 184
STROKE = 13
# The small mark's outline and the gap inside it, thicker so 16 px keeps
# a whole pixel of each.
MARK_STROKE, MARK_GAP = 24, 16
# The word: cap height and its middle, in the same box.
TEXT_CAP, TEXT_Y = 16, 73
# On the 256 px tile the box sits at (46, 32).
TILE_BOX = (46, 32)


def offset(poly, d):
    """The convex polygon poly moved inward by d (miter joins)."""
    n = len(poly)
    # Clockwise in screen coordinates: the inward normal of (dx, dy) is
    # (-dy, dx) normalized, pointing to the right of the direction.
    area = sum(poly[i][0] * poly[(i + 1) % n][1] - poly[(i + 1) % n][0] * poly[i][1] for i in range(n))
    sign = 1 if area > 0 else -1
    lines = []
    for i in range(n):
        (x1, y1), (x2, y2) = poly[i], poly[(i + 1) % n]
        dx, dy = x2 - x1, y2 - y1
        length = (dx * dx + dy * dy) ** 0.5
        nx, ny = -dy / length * sign, dx / length * sign
        lines.append(((x1 + nx * d, y1 + ny * d), (dx, dy)))
    out = []
    for i in range(n):
        (p, r), (q, s) = lines[i - 1], lines[i]
        cross = r[0] * s[1] - r[1] * s[0]
        t = ((q[0] - p[0]) * s[1] - (q[1] - p[1]) * s[0]) / cross
        out.append((p[0] + r[0] * t, p[1] + r[1] * t))
    return out


def placed(poly, x, y, k):
    return [(x + px * k, y + py * k) for px, py in poly]


def shield_layer(size, box, k, word=True, glow=True, inner=None, outline=GREEN, fill_level=1.0):
    stroke = MARK_STROKE if inner or not word else STROKE
    """A size px transparent layer with the shield drawn at box (x, y),
    scaled by k from the 164 x 184 box. word: the word LOLO inside; inner:
    the small mark's inner solid shield in that color, filled up to
    fill_level of its height. Drawn at 4x."""
    s = 4
    big = Image.new('RGBA', (size * s, size * s), (0, 0, 0, 0))
    x, y = box[0] * s, box[1] * s
    kk = k * s
    outer = placed(SHIELD, x, y, kk)
    if glow:
        halo = Image.new('RGBA', big.size, (0, 0, 0, 0))
        ImageDraw.Draw(halo).polygon(outer, fill=GREEN + (150,))
        halo = halo.filter(ImageFilter.GaussianBlur(6 * kk))
        big.alpha_composite(halo)
    d = ImageDraw.Draw(big)
    d.polygon(outer, fill=outline + (255,))
    d.polygon(placed(offset(SHIELD, stroke), x, y, kk), fill=BLACK + (255,))
    if inner:
        core = offset(SHIELD, MARK_STROKE + MARK_GAP)
        mask = Image.new('L', big.size, 0)
        ImageDraw.Draw(mask).polygon(placed(core, x, y, kk), fill=255)
        if fill_level < 1.0:
            top = min(p[1] for p in core)
            bottom = max(p[1] for p in core)
            cut = y + (bottom - (bottom - top) * fill_level) * kk
            ImageDraw.Draw(mask).rectangle([0, 0, big.width, cut], fill=0)
        big.paste(inner + (255,), (0, 0), mask)
    if word:
        cap = TEXT_CAP * kk
        font = ImageFont.truetype(FONT, round(cap / 0.727))
        left, top, right, bottom = d.textbbox((0, 0), 'LOLO', font=font)
        cx, cy = x + SW / 2 * kk, y + TEXT_Y * kk
        d.text((cx - (left + right) / 2, cy - (top + bottom) / 2), 'LOLO', font=font, fill=GREEN + (255,))
    return big.resize((size, size), Image.LANCZOS)


def tile(size, small=None, radius=0.24, body=None):
    """The app icon: the near-black rounded tile with the shield. small: the
    small mark instead of the word (default for 24 px and less). body: the
    tile's side when smaller than size (macOS), centered."""
    if small is None:
        small = size <= 32
    n = size
    b = body or size
    off = (n - b) / 2
    out = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    ImageDraw.Draw(out).rounded_rectangle([off, off, off + b - 1, off + b - 1], radius=round(b * radius), fill=TILE + (255,))
    if small:
        k = b * 0.80 / SH
    else:
        k = b / 256
    w, h = SW * k, SH * k
    box = ((n - w) / 2, (n - h) / 2 if small else off + TILE_BOX[1] * k)
    art = shield_layer(n, box, k, word=not small, glow=not small, inner=GREEN if small else None)
    out.alpha_composite(art)
    return out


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
        # The shield 46% of the canvas high, inside the 72 dp safe area.
        sk = px * 0.46 / SH
        fg = shield_layer(px, ((px - SW * sk) / 2, (px - SH * sk) / 2), sk)
        fg.save(os.path.join(folder, 'ic_launcher_foreground.png'), optimize=True)
        Image.new('RGBA', (px, px), TILE + (255,)).save(os.path.join(folder, 'ic_launcher_background.png'), optimize=True)
        tile(round(48 * k), small=False, radius=0.2).save(os.path.join(folder, 'ic_launcher.png'), optimize=True)


def tv_banner():
    w, h = 320, 180
    out = Image.new('RGBA', (w, h), TILE + (255,))
    k = 120 / SH
    art = shield_layer(140, ((140 - SW * k) / 2, (140 - SH * k) / 2), k)
    font = ImageFont.truetype(FONT, 46)
    d = ImageDraw.Draw(out)
    left, top, right, bottom = d.textbbox((0, 0), 'LOLO', font=font)
    gap = 4
    x = (w - (SW * k + gap + right - left)) / 2
    out.alpha_composite(art, (round(x - (140 - SW * k) / 2), (h - 140) // 2))
    d.text((x + SW * k + gap + 10 - left, (h - (bottom - top)) / 2 - top), 'LOLO', font=font, fill=GREEN + (255,))
    out.save(os.path.join(RES, 'drawable-xhdpi', 'banner.png'), optimize=True)


def macos():
    folder = os.path.join(APP, 'macos', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset')
    size, body = 1024, 824
    off = (size - body) // 2
    shadow = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([off, off + 12, off + body - 1, off + body + 11], radius=round(body * 0.225), fill=(0, 0, 0, 90))
    big = shadow.filter(ImageFilter.GaussianBlur(14))
    big.alpha_composite(tile(size, small=False, radius=0.225, body=body))
    for n in [64, 128, 256, 512, 1024]:
        big.resize((n, n), Image.LANCZOS).save(os.path.join(folder, 'app_icon_%d.png' % n), optimize=True)
    for n in (16, 32):
        tile(n, small=True, radius=0.225, body=round(n * 0.875)).save(os.path.join(folder, 'app_icon_%d.png' % n), optimize=True)


def flat():
    logo = tile(256)
    logo.save(os.path.join(APP, 'assets', 'logo.png'), optimize=True)
    logo.save(os.path.join(ROOT, 'docs', 'images', 'logo.png'), optimize=True)
    logo.save(os.path.join(APP, 'linux', 'runner', 'resources', 'app_icon.png'), optimize=True)
    tile(192).save(os.path.join(CORE, 'internal', 'service', 'web', 'icon.png'), optimize=True)
    windows_ico(os.path.join(APP, 'windows', 'runner', 'resources', 'app_icon.ico'))
    windows_ico(os.path.join(CORE, 'internal', 'desktop', 'appicon.ico'))


def asleep(color):
    return tuple(round(c * 0.45 + g * 0.55) for c, g in zip(color, (120, 128, 124)))


def tray_icon(size, inner=None, outline=GREEN, level=1.0):
    """The small mark, filling the square, without the tile: the outline in
    outline, the inside black, the inner shield in inner up to level."""
    k = size * 0.98 / SH
    box = ((size - SW * k) / 2, (size - SH * k) / 2)
    return shield_layer(size, box, k, word=False, glow=False, inner=inner, outline=outline, fill_level=level)


TRAY_SIZES = [16, 20, 24, 32, 48, 64]


def tray_set(**kw):
    return {n: tray_icon(n, **kw) for n in TRAY_SIZES}


def tray():
    app = os.path.join(APP, 'assets', 'tray')
    icons = {
        'off': tray_set(outline=GREY),
        'on': tray_set(inner=GREEN),
        'idle': tray_set(inner=GREEN),
        'error': tray_set(inner=RED),
    }
    for frame in range(1, 5):
        icons['busy%d' % frame] = tray_set(inner=GREEN, level=frame / 4)
    for name, set_ in icons.items():
        save_ico(os.path.join(app, name + '.ico'), list(set_.values()))
        set_[64].save(os.path.join(app, name + '.png'), optimize=True)
    folder = os.path.join(CORE, 'internal', 'desktop', 'tray')
    states = {
        'running': tray_set(inner=GREEN),
        'set': tray_set(inner=BLUE),
        'running-asleep': tray_set(inner=asleep(GREEN), outline=asleep(GREEN)),
        'set-asleep': tray_set(inner=asleep(BLUE), outline=asleep(GREEN)),
        'waiting': tray_set(inner=GREEN, level=0.25),
        'error': tray_set(inner=RED),
        'off': tray_set(outline=GREY),
    }
    for name, set_ in states.items():
        save_ico(os.path.join(folder, name + '.ico'), list(set_.values()))
        set_[32].save(os.path.join(folder, name + '.png'), optimize=True)


def path_data(poly, x, y, k):
    pts = placed(poly, x, y, k)
    return 'M' + 'L'.join('%.3f,%.3f' % p for p in pts) + 'Z'


def mark_paths(x, y, k, fill='#FFFFFFFF'):
    """The small mark as vector paths: the outline (even-odd ring) and the
    inner shield."""
    ring = path_data(SHIELD, x, y, k) + path_data(offset(SHIELD, MARK_STROKE), x, y, k)
    core = path_data(offset(SHIELD, MARK_STROKE + MARK_GAP), x, y, k)
    return ('        <path\n            android:fillColor="%s"\n            android:fillType="evenOdd"\n'
            '            android:pathData="%s" />\n'
            '        <path\n            android:fillColor="%s"\n            android:pathData="%s" />\n') % (fill, ring, fill, core)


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
    # Status bar and Quick Settings: the mark 22 of the 24 dp high.
    k = 22 / SH
    with open(os.path.join(drawable, 'ic_stat_logo.xml'), 'w', newline='\n') as f:
        f.write(VECTOR % ('The notification\'s small icon and the Quick Settings tile\'s: the\n'
                          '     LOLO shield (outline and inner shield), white on transparent.',
                          24, 24, 24, 24, mark_paths(12 - SW * k / 2, 12 - SH * k / 2, k)))
    # Themed icon: as high as the foreground layer's shield (46% of 108).
    k = 108 * 0.46 / SH
    with open(os.path.join(drawable, 'ic_launcher_monochrome.xml'), 'w', newline='\n') as f:
        f.write(VECTOR % ('The launcher icon\'s monochrome layer (Android 13+ themed icons): the\n'
                          '     LOLO shield on the adaptive icon\'s 108 dp canvas; the launcher tints it.',
                          108, 108, 108, 108, mark_paths(54 - SW * k / 2, 54 - SH * k / 2, k)))
    # The widget's buttons: replace the shield between their markers.
    k = 50 / SH
    shield = path_data(SHIELD, 48 - SW * k / 2, 48 - SH * k / 2 + 1, k)
    for name in ('widget_button_on.xml', 'widget_button_off.xml', 'widget_button_connecting.xml'):
        path = os.path.join(drawable, name)
        with open(path, encoding='utf-8') as f:
            text = f.read()
        start = text.index('<!-- The shield')
        # The first run replaced a <group> with the shield's path; later
        # runs replace that path.
        if text[start:].split('\n', 2)[1].strip().startswith('<group'):
            end = text.index('</group>', start) + len('</group>')
        else:
            end = text.index('/>', start) + len('/>')
        new = ('<!-- The shield (the LOLO logo\'s, 46 x 50, made by tool/app_icons.py). -->\n'
               '    <path\n        android:fillColor="#FFFFFFFF"\n        android:pathData="%s" />' % shield)
        with open(path, 'w', newline='\n', encoding='utf-8') as f:
            f.write(text[:start] + new + text[end:])


def svg_master():
    """art/logo/lolo_logo.svg: the logo on its 256 tile, as a vector."""
    x, y = TILE_BOX
    pts = lambda poly: ' '.join('%.2f,%.2f' % p for p in placed(poly, x, y, 1))
    svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 256 256">
  <!-- The LOLO logo, the master of every icon (app/tool/app_icons.py draws the same). -->
  <defs><filter id="glow" x="-30%%" y="-30%%" width="160%%" height="160%%"><feGaussianBlur stdDeviation="6"/></filter></defs>
  <rect width="256" height="256" rx="61.4" fill="#050806"/>
  <polygon points="%s" fill="#00E676" opacity="0.6" filter="url(#glow)"/>
  <polygon points="%s" fill="#00E676"/>
  <polygon points="%s" fill="#000000"/>
  <text x="128" y="%.1f" text-anchor="middle" font-family="Inter" font-weight="700" font-size="22" fill="#00E676">LOLO</text>
</svg>
''' % (pts(SHIELD), pts(SHIELD), pts(offset(SHIELD, STROKE)), y + TEXT_Y + TEXT_CAP / 2)
    folder = os.path.join(ROOT, 'art', 'logo')
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, 'lolo_logo.svg'), 'w', newline='\n') as f:
        f.write(svg)


def main():
    svg_master()
    android()
    android_vectors()
    tv_banner()
    macos()
    flat()
    tray()


if __name__ == '__main__':
    main()
