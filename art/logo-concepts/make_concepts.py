"""Four LOLO VPN logo concepts (green and black), each written as an SVG and
rendered with Pillow from the same shapes: a 1024 px PNG on a dark tile and
16/32 px tray previews, plus a contact sheet.

    python art/logo-concepts/make_concepts.py [out_dir]

Shapes are on a 1024 grid. Primitives:
  ('rrect', x0, y0, x1, y1, r, color)
  ('poly', [(x, y), ...], color)
  ('circle', cx, cy, r, color)
  ('ellipse', x0, y0, x1, y1, color)
  ('sector', cx, cy, r_out, r_in, a0, a1, color)   annular sector, degrees
                                                   clockwise from 3 o'clock
"""
import math
import os
import sys

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..', '..')
FONT = os.path.join(ROOT, 'app', 'assets', 'fonts', 'Inter', 'Inter-Bold.ttf')

GREEN = '#00E676'
DEEP = '#00B85C'
MINT = '#7DFFB8'
BLACK = '#000000'
TILE = '#0A0F0C'
PINK = '#FF5FA2'


def shield(cx, top, w, h, peak=0.12, waist=0.52):
    """A shield: a low peak, straight sides to waist of the height, then to
    the point."""
    x0, x1 = cx - w / 2, cx + w / 2
    return [(cx, top), (x1, top + h * peak), (x1, top + h * waist), (cx, top + h),
            (x0, top + h * waist), (x0, top + h * peak)]


def inset(poly, d):
    n = len(poly)
    area = sum(poly[i][0] * poly[(i + 1) % n][1] - poly[(i + 1) % n][0] * poly[i][1] for i in range(n))
    sign = 1 if area > 0 else -1
    lines = []
    for i in range(n):
        (x1, y1), (x2, y2) = poly[i], poly[(i + 1) % n]
        dx, dy = x2 - x1, y2 - y1
        ln = math.hypot(dx, dy)
        lines.append(((x1 - dy / ln * sign * d, y1 + dx / ln * sign * d), (dx, dy)))
    out = []
    for i in range(n):
        (p, r), (q, s) = lines[i - 1], lines[i]
        t = ((q[0] - p[0]) * s[1] - (q[1] - p[1]) * s[0]) / (r[0] * s[1] - r[1] * s[0])
        out.append((p[0] + r[0] * t, p[1] + r[1] * t))
    return out


# 1. Keyhole Shield: a solid green shield with a black keyhole. The simplest
#    silhouette; reads at 16 px as "a green shield with a dot".
def concept_1():
    s = shield(512, 150, 600, 724)
    return [
        ('poly', s, GREEN),
        ('poly', inset(s, 34), DEEP),
        ('poly', inset(s, 62), GREEN),
        ('circle', 512, 440, 92, BLACK),
        ('poly', [(462, 470), (562, 470), (600, 680), (424, 680)], BLACK),
    ]


# 2. Double-O Link: the two O's of LOLO as interlocked rings, a chain link
#    for a secure tunnel. Green and mint rings, woven over and under.
def concept_2():
    r_out, r_in = 250, 160
    a, b = (372, 512), (652, 512)
    return [
        ('sector', a[0], a[1], r_out, r_in, 0, 360, GREEN),
        ('sector', b[0], b[1], r_out, r_in, 0, 360, MINT),
        # Ring B passes over ring A at the top crossing, ring A over ring B
        # at the bottom one, each with a dark gap around it.
        ('sector', b[0], b[1], r_out + 22, r_in - 22, 205, 250, TILE),
        ('sector', b[0], b[1], r_out, r_in, 200, 255, MINT),
        ('sector', a[0], a[1], r_out + 22, r_in - 22, 25, 70, TILE),
        ('sector', a[0], a[1], r_out, r_in, 20, 75, GREEN),
    ]


# 3. LOLO Bot: the mascot's head, a round black orb with a green rim, two
#    big glowing eyes and a small pink bow. Friendly; at 16 px a green ring
#    with two eyes.
def concept_3():
    return [
        ('circle', 512, 540, 360, GREEN),
        ('circle', 512, 540, 300, BLACK),
        ('ellipse', 362, 440, 472, 600, GREEN),
        ('ellipse', 552, 440, 662, 600, GREEN),
        ('circle', 438, 480, 22, '#FFFFFF'),
        ('circle', 628, 480, 22, '#FFFFFF'),
        ('sector', 512, 610, 90, 62, 30, 150, GREEN),
        ('poly', [(512, 190), (420, 130), (420, 250)], PINK),
        ('poly', [(512, 190), (604, 130), (604, 250)], PINK),
        ('circle', 512, 190, 34, PINK),
    ]


# 4. Padlock L: a green padlock whose body carries a black L, the shackle
#    black-outlined so the lock reads closed. Square and bold for tiny sizes.
def concept_4():
    return [
        ('sector', 512, 420, 230, 150, 180, 360, GREEN),
        ('rrect', 282, 410, 362, 470, 0, GREEN),
        ('rrect', 662, 410, 742, 470, 0, GREEN),
        ('rrect', 212, 450, 812, 890, 90, GREEN),
        ('rrect', 392, 545, 482, 800, 12, BLACK),
        ('rrect', 392, 710, 652, 800, 12, BLACK),
    ]


CONCEPTS = [
    ('Keyhole Shield', concept_1),
    ('Double-O Link', concept_2),
    ('LOLO Bot', concept_3),
    ('Padlock L', concept_4),
]


def rgba(c):
    c = c.lstrip('#')
    return tuple(int(c[i:i + 2], 16) for i in (0, 2, 4)) + (255,)


def draw(shapes, size, tile=True):
    """The shapes on a size px square, supersampled 4x."""
    k = size * 4 / 1024
    img = Image.new('RGBA', (size * 4, size * 4), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if tile:
        d.rounded_rectangle([0, 0, size * 4 - 1, size * 4 - 1], radius=round(230 * k), fill=rgba(TILE))
    for sh in shapes:
        kind, *a = sh
        color = a[-1]
        if not tile and color == TILE:
            color = '#000000'
        fill = rgba(color)
        if kind == 'rrect':
            x0, y0, x1, y1, r = a[:5]
            d.rounded_rectangle([x0 * k, y0 * k, x1 * k, y1 * k], radius=r * k, fill=fill)
        elif kind == 'poly':
            d.polygon([(x * k, y * k) for x, y in a[0]], fill=fill)
        elif kind == 'circle':
            cx, cy, r = a[:3]
            d.ellipse([(cx - r) * k, (cy - r) * k, (cx + r) * k, (cy + r) * k], fill=fill)
        elif kind == 'ellipse':
            x0, y0, x1, y1 = a[:4]
            d.ellipse([x0 * k, y0 * k, x1 * k, y1 * k], fill=fill)
        elif kind == 'sector':
            cx, cy, ro, ri, a0, a1 = a[:6]
            mask = Image.new('L', img.size, 0)
            md = ImageDraw.Draw(mask)
            box = [(cx - ro) * k, (cy - ro) * k, (cx + ro) * k, (cy + ro) * k]
            if a1 - a0 >= 360:
                md.ellipse(box, fill=255)
            else:
                md.pieslice(box, a0, a1, fill=255)
            md.ellipse([(cx - ri) * k, (cy - ri) * k, (cx + ri) * k, (cy + ri) * k], fill=0)
            img.paste(fill, (0, 0), mask)
    return img.resize((size, size), Image.LANCZOS)


def svg(shapes):
    out = ['<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">',
           '  <rect width="1024" height="1024" rx="230" fill="%s"/>' % TILE]
    for sh in shapes:
        kind, *a = sh
        color = a[-1]
        if kind == 'rrect':
            x0, y0, x1, y1, r = a[:5]
            out.append('  <rect x="%g" y="%g" width="%g" height="%g" rx="%g" fill="%s"/>' % (x0, y0, x1 - x0, y1 - y0, r, color))
        elif kind == 'poly':
            out.append('  <polygon points="%s" fill="%s"/>' % (' '.join('%.1f,%.1f' % p for p in a[0]), color))
        elif kind == 'circle':
            out.append('  <circle cx="%g" cy="%g" r="%g" fill="%s"/>' % (a[0], a[1], a[2], color))
        elif kind == 'ellipse':
            x0, y0, x1, y1 = a[:4]
            out.append('  <ellipse cx="%g" cy="%g" rx="%g" ry="%g" fill="%s"/>' % ((x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2, (y1 - y0) / 2, color))
        elif kind == 'sector':
            cx, cy, ro, ri, a0, a1 = a[:6]
            if a1 - a0 >= 360:
                d = ('M%g,%g a%g,%g 0 1,0 %g,0 a%g,%g 0 1,0 %g,0 Z M%g,%g a%g,%g 0 1,1 %g,0 a%g,%g 0 1,1 %g,0 Z'
                     % (cx - ro, cy, ro, ro, 2 * ro, ro, ro, -2 * ro, cx - ri, cy, ri, ri, 2 * ri, ri, ri, -2 * ri))
                out.append('  <path fill-rule="evenodd" d="%s" fill="%s"/>' % (d, color))
            else:
                p = lambda r, t: (cx + r * math.cos(math.radians(t)), cy + r * math.sin(math.radians(t)))
                large = 1 if a1 - a0 > 180 else 0
                (x1, y1), (x2, y2), (x3, y3), (x4, y4) = p(ro, a0), p(ro, a1), p(ri, a1), p(ri, a0)
                d = 'M%.1f,%.1f A%g,%g 0 %d,1 %.1f,%.1f L%.1f,%.1f A%g,%g 0 %d,0 %.1f,%.1f Z' % (
                    x1, y1, ro, ro, large, x2, y2, x3, y3, ri, ri, large, x4, y4)
                out.append('  <path d="%s" fill="%s"/>' % (d, color))
    out.append('</svg>\n')
    return '\n'.join(out)


def pixel_up(img, k):
    return img.resize((img.width * k, img.height * k), Image.NEAREST)


def concept_png(name, shapes, n):
    """1024 px: the logo on a dark background, with its tray previews (16
    and 32 px, actual size and enlarged, on dark and light taskbars)."""
    W = 1024
    out = Image.new('RGBA', (W, W + 260), rgba('#050706'))
    out.alpha_composite(draw(shapes, 1024), (0, 0))
    d = ImageDraw.Draw(out)
    font = ImageFont.truetype(FONT, 30)
    d.text((32, W + 18), '%d  %s' % (n, name), font=font, fill=rgba(GREEN))
    x = 32
    for bar in ('#1F1F1F', '#E6E6E6'):
        d.rounded_rectangle([x, W + 70, x + 470, W + 240], radius=12, fill=rgba(bar))
        t16, t32 = draw(shapes, 16, tile=False), draw(shapes, 32, tile=False)
        out.alpha_composite(t16, (x + 16, W + 82))
        out.alpha_composite(t32, (x + 48, W + 74))
        out.alpha_composite(pixel_up(t16, 8), (x + 96, W + 96))
        out.alpha_composite(pixel_up(t32, 4), (x + 240, W + 96))
        out.alpha_composite(draw(shapes, 64), (x + 390, W + 96))
        x += 490
    return out


def main():
    out_dir = sys.argv[1] if len(sys.argv) > 1 else HERE
    os.makedirs(out_dir, exist_ok=True)
    sheets = []
    for n, (name, make) in enumerate(CONCEPTS, 1):
        shapes = make()
        with open(os.path.join(HERE, 'concept_%d.svg' % n), 'w', newline='\n') as f:
            f.write(svg(shapes))
        img = concept_png(name, shapes, n)
        img.save(os.path.join(out_dir, 'logo_concept_%d.png' % n), optimize=True)
        sheets.append(img)
    w = 520
    scaled = [s.resize((w, round(s.height * w / s.width)), Image.LANCZOS) for s in sheets]
    sheet = Image.new('RGBA', (w * 4 + 50, scaled[0].height + 100), rgba('#050706'))
    d = ImageDraw.Draw(sheet)
    d.text((24, 22), 'LOLO VPN logo concepts', font=ImageFont.truetype(FONT, 40), fill=rgba(GREEN))
    for i, s in enumerate(scaled):
        sheet.alpha_composite(s, (10 + i * (w + 10), 90))
    sheet.save(os.path.join(out_dir, 'logo_concepts.png'), optimize=True)


if __name__ == '__main__':
    main()
