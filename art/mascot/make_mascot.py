"""LOLO VPN mascot, built and rendered by Blender (Cycles on the CPU, so it
runs headless without a GPU).

A round black buddy with neon green eyes, a pink bow on its head, an
antenna with a glowing tip and the app's shield on its belly. Frame 0 is
the idle pose; frames 1-24 are one of four one second moves, picked with
MASCOT_MOVE:

    clap   three claps with a happy bounce
    heart  blows a pink heart that floats up and fades
    jump   three hops up and down
    roll   a full 360 degree roll, landing back in the idle pose

    MASCOT_MOVE=heart blender -b --python art/mascot/make_mascot.py -- OUT_DIR

writes OUT_DIR/frame_00.png ... frame_24.png (transparent, 512 px); the
clap run also saves art/mascot/lolo_mascot.blend. art/mascot/pack_sheet.py
turns the frames into the app's sprite sheets.
"""

import math
import os
import sys

import bmesh
import bpy
from mathutils import Quaternion, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[sys.argv.index("--") + 1] if "--" in sys.argv else "/tmp/mascot"
SIZE = int(os.environ.get("MASCOT_SIZE", "512"))
SAMPLES = int(os.environ.get("MASCOT_SAMPLES", "96"))
ONLY = os.environ.get("MASCOT_FRAMES")  # "0,7" renders just those frames
MOVE = os.environ.get("MASCOT_MOVE", "clap")

# The app's green, 0xFF00E676, in linear light.
def srgb(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


GREEN = (srgb(0x00 / 255), srgb(0xE6 / 255), srgb(0x76 / 255), 1.0)


def front_y(x, z, lift=0.0):
    """Where the body's front surface is at (x, z), plus lift towards the
    camera."""
    q = 1 - x * x - ((z - 1) / 0.95) ** 2
    return -0.9 * math.sqrt(max(0.0, q)) - lift

# --------------------------------------------------------------- scene ----
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = SAMPLES
scene.cycles.use_denoising = False
scene.cycles.max_bounces = 6
scene.render.film_transparent = True
scene.render.resolution_x = SIZE
scene.render.resolution_y = SIZE
scene.render.filter_size = 1.2
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGBA"
scene.view_settings.view_transform = "Standard"
scene.view_settings.look = "None"
scene.frame_start = 0
scene.frame_end = 24
scene.render.fps = 24
for vl in scene.view_layers:
    vl.cycles.use_denoising = False

world = bpy.data.worlds.new("World")
scene.world = world
world.use_nodes = True
bg = world.node_tree.nodes["Background"]
bg.inputs[0].default_value = (0.05, 0.07, 0.06, 1)
bg.inputs[1].default_value = 0.6


# ----------------------------------------------------------- materials ----
def principled(name, color, rough=0.4, coat=0.0, emit=None, strength=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes["Principled BSDF"]
    p.inputs["Base Color"].default_value = color
    p.inputs["Roughness"].default_value = rough
    p.inputs["Coat Weight"].default_value = coat
    p.inputs["Coat Roughness"].default_value = 0.08
    if emit:
        p.inputs["Emission Color"].default_value = emit
        p.inputs["Emission Strength"].default_value = strength
    return m


def glow(name, strength):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    em = nt.nodes.new("ShaderNodeEmission")
    em.inputs[0].default_value = GREEN
    em.inputs[1].default_value = strength
    nt.links.new(em.outputs[0], out.inputs[0])
    return m


BODY = principled("Body", (0.008, 0.01, 0.009, 1), rough=0.3, coat=0.45)
SOFT = principled("Soft", (0.03, 0.036, 0.033, 1), rough=0.5, coat=0.3)
EYE = glow("Eye", 1.25)
TIP = glow("Tip", 1.3)
LINE = glow("Line", 1.2)
CHEEK = principled("Cheek", (0.0, 0.25, 0.08, 1), rough=0.6,
                   emit=GREEN, strength=0.35)
HAND = principled("Hand", GREEN, rough=0.4, coat=0.3, emit=GREEN,
                  strength=0.45)
PUPIL = principled("Pupil", (0.0, 0.0, 0.0, 1), rough=0.1, coat=1.0)
# Pink for the bow and the heart, 0xFF5FA8 in linear light.
PINK = (srgb(0xFF / 255), srgb(0x5F / 255), srgb(0xA8 / 255), 1.0)
BOW = principled("Bow", PINK, rough=0.35, coat=0.6, emit=PINK, strength=0.35)
KNOT = principled("Knot", tuple(c * 0.7 for c in PINK[:3]) + (1,),
                  rough=0.35, coat=0.6, emit=PINK, strength=0.25)


def fading(name, color, strength):
    """A glowing color whose "Fade" input (0 shown, 1 gone) can be keyed."""
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    p = nt.nodes.new("ShaderNodeBsdfPrincipled")
    p.inputs["Base Color"].default_value = color
    p.inputs["Roughness"].default_value = 0.3
    p.inputs["Coat Weight"].default_value = 0.5
    p.inputs["Emission Color"].default_value = color
    p.inputs["Emission Strength"].default_value = strength
    tr = nt.nodes.new("ShaderNodeBsdfTransparent")
    mix = nt.nodes.new("ShaderNodeMixShader")
    mix.name = "Fade"
    nt.links.new(p.outputs[0], mix.inputs[1])
    nt.links.new(tr.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs[0])
    return m


HEART = fading("Heart", PINK, 0.6)


# --------------------------------------------------------------- helpers --
def link(obj, parent=None):
    if obj.name not in scene.collection.objects:
        scene.collection.objects.link(obj)
    if parent is not None:
        obj.parent = parent
    return obj


def mesh_obj(name, bm, mat, parent=None, smooth=True):
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    if smooth:
        for poly in me.polygons:
            poly.use_smooth = True
    ob = bpy.data.objects.new(name, me)
    ob.data.materials.append(mat)
    return link(ob, parent)


def sphere(name, mat, loc, scale, parent=None, segs=48):
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=segs, v_segments=segs // 2,
                              radius=1.0)
    ob = mesh_obj(name, bm, mat, parent)
    ob.location = loc
    ob.scale = scale
    return ob


def capsule(name, mat, length, radius, parent=None):
    """A rounded rod hanging down from its origin along -Z."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=24, v_segments=16, radius=radius)
    for v in bm.verts:
        if v.co.z < 0:
            v.co.z -= length
    ob = mesh_obj(name, bm, mat, parent)
    return ob


def arc(name, mat, radius, thick, keep_top, parent=None, span=1.0):
    """Half a ring facing the camera: the top half (an eye "^") or the
    bottom half (a smile)."""
    bm = bmesh.new()
    rings = 32
    seg = 12
    start = math.pi * (1 - span) / 2
    sweep = math.pi * span
    grid = []
    for i in range(rings + 1):
        a = start + sweep * i / rings
        if not keep_top:
            a = -a
        ring = []
        for j in range(seg):
            b = 2 * math.pi * j / seg
            r = radius + thick * math.cos(b)
            ring.append(bm.verts.new((r * math.cos(a),
                                      thick * math.sin(b),
                                      r * math.sin(a))))
        grid.append(ring)
    for i in range(rings):
        for j in range(seg):
            bm.faces.new((grid[i][j], grid[i][(j + 1) % seg],
                          grid[i + 1][(j + 1) % seg], grid[i + 1][j]))
    # Round caps.
    for i in (0, rings):
        c = sum((v.co for v in grid[i]), Vector()) / seg
        cv = bm.verts.new(c)
        for j in range(seg):
            f = (grid[i][j], grid[i][(j + 1) % seg], cv)
            bm.faces.new(f if i == rings else f[::-1])
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    return mesh_obj(name, bm, mat, parent)


def shield(name, mat, parent):
    """The app icon's shield as a glowing outline."""
    corners = [(0.0, 0.25), (0.21, 0.18), (0.21, 0.0), (0.0, -0.24),
               (-0.21, 0.0), (-0.21, 0.18)]
    cz = 0.62
    pts = []
    for i, (x0, z0) in enumerate(corners):
        x1, z1 = corners[(i + 1) % len(corners)]
        for k in range(12):
            t = k / 12
            x, z = x0 + (x1 - x0) * t, cz + z0 + (z1 - z0) * t
            pts.append((x, front_y(x, z, 0.012), z))
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = 0.026
    cu.bevel_resolution = 4
    sp = cu.splines.new("POLY")
    sp.points.add(len(pts) - 1)
    for p, (x, y, z) in zip(sp.points, pts):
        p.co = (x, y, z, 1)
    sp.use_cyclic_u = True
    ob = bpy.data.objects.new(name, cu)
    ob.data.materials.append(mat)
    return link(ob, parent)


# --------------------------------------------------------------- mascot ---
# Mover sits at the body's middle, so the roll turns him about it; Root
# hangs from it at the floor, so the squash keeps his feet down.
mover = link(bpy.data.objects.new("Mover", None))
mover.location = (0, 0, 1.0)
root = link(bpy.data.objects.new("Root", None), mover)
root.location = (0, 0, -1.0)

body = sphere("Body", BODY, (0, 0, 1.0), (1.0, 0.9, 0.95), root, segs=64)

# Feet stay under the body.
for s in (-1, 1):
    sphere(f"Foot.{'L' if s < 0 else 'R'}", SOFT, (0.42 * s, -0.18, 0.1),
           (0.3, 0.36, 0.16), root)

# Face: big glowing eyes with a dark pupil glint, happy "^" eyes for the
# clap, a smile, soft green cheeks.
face_z = 1.17
eyes_open = []
eyes_happy = []
for s in (-1, 1):
    side = "L" if s < 0 else "R"
    x = 0.33 * s
    y = -0.9 * math.sqrt(max(0.0, 1 - x * x - ((face_z - 1) / 0.95) ** 2))
    e = sphere(f"Eye.{side}", EYE, (x, y + 0.02, face_z), (0.13, 0.07, 0.19),
               root)
    g = sphere(f"Glint.{side}", PUPIL, (x + 0.035 * s, y - 0.035, face_z + 0.05),
               (0.045, 0.02, 0.06), root, segs=24)
    eyes_open += [e, g]
    h = arc(f"HappyEye.{side}", EYE, 0.12, 0.035, keep_top=True, parent=root)
    h.location = (x, y - 0.01, face_z - 0.06)
    h.rotation_euler = (math.radians(-8), 0, 0)
    eyes_happy.append(h)
    cx = 0.5 * s
    c = sphere(f"Cheek.{side}", CHEEK, (cx, front_y(cx, 1.0, -0.02), 1.0),
               (0.1, 0.04, 0.06), root, segs=24)
    c.rotation_euler = (0, 0, math.radians(-34 * s))

mouth = arc("Mouth", LINE, 0.1, 0.025, keep_top=False, parent=root, span=0.8)
mouth.location = (0, front_y(0, 0.98, -0.005), 0.98)
mouth.rotation_euler = (math.radians(-12), 0, 0)

# The shield on the belly, tilted to lie on the curve.
shield("Shield", LINE, root)

# Antenna with a glowing tip (a signal, a tunnel, a VPN).
antenna = link(bpy.data.objects.new("Antenna", None), root)
antenna.location = (0.08, 0, 1.9)
antenna.rotation_euler = (0, math.radians(10), 0)
stalk = capsule("Stalk", SOFT, 0.28, 0.035, antenna)
stalk.rotation_euler = (math.pi, 0, 0)  # point up
tip = sphere("Tip", TIP, (0, 0, 0.34), (0.09, 0.09, 0.09), antenna, segs=32)

# A pink bow on top of his head, a little to the left of the antenna.
def lobe(name, side, parent):
    """One loop of the bow: an egg narrowing towards the knot."""
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=32, v_segments=16, radius=1.0)
    for v in bm.verts:
        u = (v.co.x * side + 1) / 2  # 0 at the knot, 1 at the far end
        w = 0.3 + 0.7 * math.sin(min(1.0, u * 1.25) * math.pi / 2)
        v.co.z *= w
        v.co.y *= w
        v.co.x += side
    ob = mesh_obj(name, bm, BOW, parent)
    ob.scale = (0.2, 0.1, 0.17)
    ob.rotation_euler = (0, math.radians(-14 * side), 0)
    return ob


bow = link(bpy.data.objects.new("Bow", None), root)
bow.location = (-0.36, -0.16, 1.9)
bow.rotation_euler = (math.radians(-12), math.radians(22), 0)
for s in (-1, 1):
    lobe(f"BowLoop.{'L' if s < 0 else 'R'}", s, bow)
sphere("BowKnot", KNOT, (0, -0.03, 0), (0.085, 0.08, 0.095), bow, segs=24)

# The heart LOLO blows: two puffy capsules leaning together into a V (a
# metaball, so they melt into one smooth heart), flat towards the camera.
def heart_obj():
    mb = bpy.data.metaballs.new("Heart")
    mb.resolution = 0.012
    mb.render_resolution = 0.008
    for side in (-1, 1):
        # A round lobe at the top ...
        el = mb.elements.new(type="BALL")
        el.co = (0.1 * side, 0, 0.06)
        el.radius = 0.15
        # ... and a capsule from it down to the tip.
        el = mb.elements.new(type="CAPSULE")
        el.co = (0.06 * side, 0, -0.06)
        el.radius = 0.1
        el.size_x = 0.11
        angle = math.atan2(0.9, 0.55 * side)
        el.rotation = Quaternion((0, 1, 0), -angle)
    el = mb.elements.new(type="BALL")
    el.co = (0, 0, -0.02)
    el.radius = 0.12
    ob = bpy.data.objects.new("Heart", mb)
    ob.data.materials.append(HEART)
    ob.scale = (1.0, 0.45, 1.0)
    return link(ob)


heart = heart_obj()
heart.hide_render = MOVE != "heart"

# Arms: a pivot at each shoulder that tracks a hand target; the clap moves
# the targets.
SHOULDER = (0.72, -0.48, 0.9)
CLAP = (0.15, -1.08, 0.72)  # a hand's centre when they meet
ARM = math.dist(SHOULDER, CLAP) - 0.06
targets = {}
for s in (-1, 1):
    side = "L" if s < 0 else "R"
    pivot = link(bpy.data.objects.new(f"Shoulder.{side}", None), root)
    pivot.location = (SHOULDER[0] * s, SHOULDER[1], SHOULDER[2])
    t = link(bpy.data.objects.new(f"HandTarget.{side}", None), root)
    targets[s] = t
    con = pivot.constraints.new("DAMPED_TRACK")
    con.target = t
    con.track_axis = "TRACK_NEGATIVE_Z"
    capsule(f"Arm.{side}", BODY, ARM, 0.11, pivot)
    sphere(f"Hand.{side}", HAND, (0, 0, -ARM - 0.06), (0.17, 0.17, 0.17),
           pivot, segs=32)

# --------------------------------------------------------------- lights ---
def light(name, kind, loc, energy, color=(1, 1, 1), size=2.0):
    ld = bpy.data.lights.new(name, kind)
    ld.energy = energy
    ld.color = color
    if kind == "AREA":
        ld.size = size
    ob = bpy.data.objects.new(name, ld)
    ob.location = loc
    con = ob.constraints.new("TRACK_TO")
    con.target = body
    con.track_axis = "TRACK_NEGATIVE_Z"
    con.up_axis = "UP_Y"
    return link(ob)


light("Key", "AREA", (-3.0, -4.5, 4.5), 380, (1, 1, 1), 3.0)
light("Fill", "AREA", (3.5, -4.0, 2.0), 70, (0.85, 1.0, 0.92), 3.0)
light("RimL", "AREA", (-3.2, 3.0, 2.8), 320, GREEN[:3], 1.5)
light("RimR", "AREA", (3.2, 3.0, 2.8), 320, GREEN[:3], 1.5)
light("RimLow", "AREA", (0, 3.5, 0.4), 260, GREEN[:3], 3.0)
light("Top", "AREA", (0, 1.5, 5.0), 250, (0.7, 1.0, 0.8), 2.0)

# --------------------------------------------------------------- camera ---
cd = bpy.data.cameras.new("Camera")
cd.type = "ORTHO"
cd.ortho_scale = 3.3
cam = link(bpy.data.objects.new("Camera", cd))
cam.location = (0, -10, 2.2)
look = Vector((0, 0, 1.2)) - cam.location
cam.rotation_euler = look.to_track_quat("-Z", "Y").to_euler()
scene.camera = cam

# ---------------------------------------------------------------- moods ---
# MASCOT_MOOD=sleepy or worried renders LOLO's two resting moods instead of
# a move: two stills each (a and b), which art/mascot/pack_moods.py packs
# into app/assets/mascot/lolo_moods.png. The app shows sleepy while the VPN
# is off and worried after a connect failed.
#
#   sleepy   eyes closed (two glowing arcs), a small mouth, the antenna
#            drooping and its tip dim, "z"s floating up; b breathes in
#   worried  raised inner brows, a small frown, hands up by his face and
#            a drop of sweat; b leans the other way
#
#   MASCOT_MOOD=sleepy blender -b --python art/mascot/make_mascot.py -- OUT
#
# writes OUT/mood_a.png and OUT/mood_b.png.
MOOD = os.environ.get("MASCOT_MOOD", "")


def letter_z(name, size, loc, parent):
    cu = bpy.data.curves.new(name, "FONT")
    cu.body = "z"
    cu.size = size
    cu.extrude = 0.02
    cu.align_x = "CENTER"
    cu.align_y = "CENTER"
    ob = bpy.data.objects.new(name, cu)
    ob.data.materials.append(LINE)
    ob.location = loc
    ob.rotation_euler = (math.radians(90), 0, math.radians(-12))
    return link(ob, parent)


def render_still(path):
    scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    print("RENDERED", path, flush=True)


if MOOD:
    IDLE_HANDS = {-1: (-1.15, -0.72, 0.28), 1: (1.15, -0.72, 0.28)}
    NERVOUS_HANDS = {-1: (-0.34, -1.1, 0.4), 1: (0.34, -1.1, 0.4)}
    heart.hide_render = True
    for ob in eyes_happy:
        ob.hide_render = True
    for s, t in targets.items():
        t.location = IDLE_HANDS[s] if MOOD == "sleepy" else NERVOUS_HANDS[s]
    os.makedirs(OUT, exist_ok=True)
    if MOOD == "sleepy":
        for ob in eyes_open:
            ob.hide_render = True
        for s in (-1, 1):
            x = 0.33 * s
            y = front_y(x, face_z)
            shut = arc(f"SleepyEye.{'L' if s < 0 else 'R'}", EYE, 0.11, 0.03,
                       keep_top=False, parent=root, span=0.9)
            shut.location = (x, y - 0.01, face_z + 0.02)
            shut.rotation_euler = (math.radians(-8), 0, 0)
        mouth.scale = (0.55, 0.55, 0.45)
        antenna.rotation_euler = (0, math.radians(38), 0)
        TIP.node_tree.nodes["Emission"].inputs[1].default_value = 0.35
        zs = [letter_z("Z.1", 0.22, (0.78, -0.9, 1.95), root),
              letter_z("Z.2", 0.3, (1.02, -0.9, 2.3), root)]
        mover.rotation_euler = (0, math.radians(6), 0)
        root.scale = (1.01, 1.01, 0.98)
        render_still(os.path.join(OUT, "mood_a.png"))
        # Breathing in: a little taller, the "z"s drift up.
        root.scale = (0.99, 0.99, 1.02)
        zs[0].location.z += 0.12
        zs[1].location.z += 0.12
        zs[1].scale = (1.12, 1.12, 1.12)
        render_still(os.path.join(OUT, "mood_b.png"))
    elif MOOD == "worried":
        for s in (-1, 1):
            side = "L" if s < 0 else "R"
            x = 0.33 * s
            z = face_z + 0.29
            brow = capsule(f"Brow.{side}", LINE, 0.2, 0.028, root)
            # Lying across, the inner end (towards the middle) raised.
            brow.location = (x + 0.1 * s, front_y(x, z, 0.01), z - 0.03)
            brow.rotation_euler = (0, math.radians(90 * s + 20 * s), 0)
        for ob in eyes_open:
            ob.scale = (ob.scale[0] * 0.92, ob.scale[1], ob.scale[2] * 0.85)
        mouth.hide_render = True
        frown = arc("Frown", LINE, 0.09, 0.024, keep_top=True, parent=root,
                    span=0.75)
        frown.location = (0, front_y(0, 1.0, -0.005), 1.0)
        frown.rotation_euler = (math.radians(-12), 0, 0)
        SWEAT = principled("Sweat", (0.35, 0.75, 1.0, 1), rough=0.05,
                           coat=1.0, emit=(0.35, 0.75, 1.0, 1), strength=0.5)
        drop = sphere("Sweat", SWEAT, (0.7, -0.66, 1.55), (0.09, 0.06, 0.13),
                      root, segs=24)
        mover.rotation_euler = (0, math.radians(-4), 0)
        render_still(os.path.join(OUT, "mood_a.png"))
        mover.rotation_euler = (0, math.radians(4), 0)
        drop.location.z -= 0.08
        render_still(os.path.join(OUT, "mood_b.png"))
    else:
        raise SystemExit("MASCOT_MOOD is sleepy or worried")
    raise SystemExit(0)

# ------------------------------------------------------------ animation ---
def mirror(p):
    return {-1: (-p[0], p[1], p[2]), 1: p}


IDLE = mirror((1.15, -0.72, 0.28))
OPEN = mirror((0.66, -1.25, 0.9))
SHUT = mirror((CLAP[0], CLAP[1], CLAP[2]))
# Hands together at his mouth (the heart), then flung forward and out.
KISS = mirror((0.15, -1.1, 0.98))
SEND = mirror((0.85, -1.3, 1.25))
UP = mirror((1.15, -0.55, 1.55))  # hands up in the air (the jump)
TUCK = mirror((0.55, -0.95, 0.55))  # hands in close (the roll)

# Each move is a list of keys:
# (frame, hands, hop, squash, happy, roll in degrees)
MOVES = {
    "clap": [
        (0, IDLE, 0.0, 1.0, False, 0),
        (1, IDLE, 0.0, 1.0, False, 0),
        (4, OPEN, 0.14, 1.03, True, 0),
        (7, SHUT, 0.04, 0.95, True, 0),
        (9, OPEN, 0.14, 1.03, True, 0),
        (11, SHUT, 0.04, 0.95, True, 0),
        (13, OPEN, 0.14, 1.03, True, 0),
        (15, SHUT, 0.04, 0.95, True, 0),
        (18, OPEN, 0.1, 1.02, True, 0),
        (21, IDLE, 0.0, 1.0, False, 0),
        (24, IDLE, 0.0, 1.0, False, 0),
    ],
    "heart": [
        (0, IDLE, 0.0, 1.0, False, 0),
        (1, IDLE, 0.0, 1.0, False, 0),
        (5, KISS, 0.04, 0.96, True, 0),
        (8, KISS, 0.0, 0.95, True, 0),
        (11, SEND, 0.12, 1.04, True, 0),
        (15, SEND, 0.08, 1.02, True, 0),
        (20, IDLE, 0.0, 1.0, True, 0),
        (24, IDLE, 0.0, 1.0, False, 0),
    ],
    "jump": [
        (0, IDLE, 0.0, 1.0, False, 0),
        (1, IDLE, 0.0, 1.0, False, 0),
        (3, IDLE, 0.0, 0.88, True, 0),
        (6, UP, 0.32, 1.04, True, 0),
        (9, IDLE, 0.0, 0.88, True, 0),
        (12, UP, 0.32, 1.04, True, 0),
        (15, IDLE, 0.0, 0.88, True, 0),
        (18, UP, 0.24, 1.03, True, 0),
        (21, IDLE, 0.0, 0.92, True, 0),
        (24, IDLE, 0.0, 1.0, False, 0),
    ],
    "roll": [
        (0, IDLE, 0.0, 1.0, False, 0),
        (1, IDLE, 0.0, 1.0, False, 0),
        (4, TUCK, 0.0, 0.88, True, 0),
        (8, TUCK, 0.3, 1.0, True, 110),
        (12, TUCK, 0.38, 1.0, True, 200),
        (16, TUCK, 0.28, 1.0, True, 300),
        (19, TUCK, 0.0, 0.9, True, 360),
        (22, OPEN, 0.06, 1.02, True, 360),
        (24, IDLE, 0.0, 1.0, False, 360),
    ],
}
keys = MOVES[MOVE]


def set_happy(f, happy):
    for ob in eyes_open:
        ob.hide_render = happy
        ob.keyframe_insert("hide_render", frame=f)
    for ob in eyes_happy:
        ob.hide_render = not happy
        ob.keyframe_insert("hide_render", frame=f)


for f, hands, hop, squash, happy, roll in keys:
    for s, t in targets.items():
        t.location = hands[s]
        t.keyframe_insert("location", frame=f)
    mover.location = (0, 0, 1.0 + hop)
    mover.keyframe_insert("location", frame=f)
    # Turning clockwise as seen from the camera (which looks along +Y).
    mover.rotation_euler = (0, math.radians(roll), 0)
    mover.keyframe_insert("rotation_euler", frame=f)
    root.scale = (2 - squash, 2 - squash, squash)
    root.keyframe_insert("scale", frame=f)
    antenna.rotation_euler = (0, math.radians(10 - (hop * 120)), 0)
    antenna.keyframe_insert("rotation_euler", frame=f)
    mouth.scale = (1.35, 1.35, 1.6) if happy else (1, 1, 1)
    mouth.keyframe_insert("scale", frame=f)
    set_happy(f, happy)

if MOVE == "clap":
    # Hands snap together at the claps.
    for t in targets.values():
        for fc in t.animation_data.action.fcurves:
            for kp in fc.keyframe_points:
                kp.interpolation = (
                    "QUAD" if int(kp.co.x) in (7, 11, 15) else "BEZIER")
    # Happy eyes come on a frame early (frame 2), go off at frame 20.
    for f, happy in ((2, True), (20, False)):
        set_happy(f, happy)
elif MOVE == "heart":
    set_happy(3, True)
    set_happy(22, False)
    # The heart pops out of his hands, floats up to the right and fades.
    fade = HEART.node_tree.nodes["Fade"].inputs[0]
    path = [
        (8, (0.0, -1.35, 1.05), 0.0, 1.0, 0),
        (11, (0.1, -1.4, 1.3), 1.1, 0.0, 0),
        (14, (0.35, -1.4, 1.65), 1.3, 0.0, -8),
        (18, (0.55, -1.4, 2.1), 1.25, 0.15, 6),
        (22, (0.75, -1.4, 2.5), 1.05, 1.0, -6),
    ]
    for f, loc, sc, gone, sway in path:
        heart.location = loc
        heart.keyframe_insert("location", frame=f)
        heart.scale = (sc, sc * 0.45, sc)
        heart.keyframe_insert("scale", frame=f)
        heart.rotation_euler = (0, math.radians(sway), 0)
        heart.keyframe_insert("rotation_euler", frame=f)
        fade.default_value = gone
        fade.keyframe_insert("default_value", frame=f)
    heart.scale = (0.001, 0.001, 0.001)
    heart.keyframe_insert("scale", frame=0)
    heart.keyframe_insert("scale", frame=7)
    heart.hide_render = True
    heart.keyframe_insert("hide_render", frame=0)
    heart.hide_render = False
    heart.keyframe_insert("hide_render", frame=8)
    heart.hide_render = True
    heart.keyframe_insert("hide_render", frame=23)
elif MOVE == "roll":
    # An even turn, so the roll reads as one steady somersault.
    for fc in mover.animation_data.action.fcurves:
        if fc.data_path == "rotation_euler":
            for kp in fc.keyframe_points:
                kp.interpolation = "LINEAR"
elif MOVE == "jump":
    # Gravity: fast off the ground, slow at the top.
    for fc in mover.animation_data.action.fcurves:
        if fc.data_path == "location":
            for kp in fc.keyframe_points:
                kp.interpolation = "SINE"

if MOVE == "clap":
    bpy.ops.wm.save_as_mainfile(
        filepath=os.path.join(HERE, "lolo_mascot.blend"), compress=True)

# --------------------------------------------------------------- render ---
os.makedirs(OUT, exist_ok=True)
frames = [int(x) for x in ONLY.split(",")] if ONLY else range(0, 25)
for f in frames:
    scene.frame_set(f)
    scene.render.filepath = os.path.join(OUT, f"frame_{f:02d}.png")
    bpy.ops.render.render(write_still=True)
    print("RENDERED", f, flush=True)
