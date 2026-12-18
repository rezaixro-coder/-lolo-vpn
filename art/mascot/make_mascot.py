"""LOLO VPN mascot, built and rendered by Blender (Cycles on the CPU, so it
runs headless without a GPU).

A round black buddy with neon green eyes, an antenna with a glowing tip and
the app's shield on its belly. Frame 0 is the idle pose; frames 1-24 are a
one second clap (three claps, a little hop, happy eyes).

    blender -b --python art/mascot/make_mascot.py -- OUT_DIR

writes OUT_DIR/frame_00.png ... frame_24.png (transparent, 512 px) and
saves art/mascot/lolo_mascot.blend. art/mascot/pack_sheet.py turns the
frames into the app's sprite sheet.
"""

import math
import os
import sys

import bmesh
import bpy
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[sys.argv.index("--") + 1] if "--" in sys.argv else "/tmp/mascot"
SIZE = int(os.environ.get("MASCOT_SIZE", "512"))
SAMPLES = int(os.environ.get("MASCOT_SAMPLES", "96"))
ONLY = os.environ.get("MASCOT_FRAMES")  # "0,7" renders just those frames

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
root = link(bpy.data.objects.new("Root", None))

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
cd.ortho_scale = 3.15
cam = link(bpy.data.objects.new("Camera", cd))
cam.location = (0, -10, 2.2)
look = Vector((0, 0, 1.12)) - cam.location
cam.rotation_euler = look.to_track_quat("-Z", "Y").to_euler()
scene.camera = cam

# ------------------------------------------------------------ animation ---
def mirror(p):
    return {-1: (-p[0], p[1], p[2]), 1: p}


IDLE = mirror((1.15, -0.72, 0.28))
OPEN = mirror((0.66, -1.25, 0.9))
SHUT = mirror((CLAP[0], CLAP[1], CLAP[2]))

# frame: (hands, hop, squash, happy)
keys = [
    (0, IDLE, 0.0, 1.0, False),
    (1, IDLE, 0.0, 1.0, False),
    (4, OPEN, 0.14, 1.03, True),
    (7, SHUT, 0.04, 0.95, True),
    (9, OPEN, 0.14, 1.03, True),
    (11, SHUT, 0.04, 0.95, True),
    (13, OPEN, 0.14, 1.03, True),
    (15, SHUT, 0.04, 0.95, True),
    (18, OPEN, 0.1, 1.02, True),
    (21, IDLE, 0.0, 1.0, False),
    (24, IDLE, 0.0, 1.0, False),
]

for f, hands, hop, squash, happy in keys:
    for s, t in targets.items():
        t.location = hands[s]
        t.keyframe_insert("location", frame=f)
    root.location = (0, 0, hop)
    root.keyframe_insert("location", frame=f)
    root.scale = (2 - squash, 2 - squash, squash)
    root.keyframe_insert("scale", frame=f)
    antenna.rotation_euler = (0, math.radians(10 - (hop * 120)), 0)
    antenna.keyframe_insert("rotation_euler", frame=f)
    mouth.scale = (1.35, 1.35, 1.6) if happy else (1, 1, 1)
    mouth.keyframe_insert("scale", frame=f)
    for ob in eyes_open:
        ob.hide_render = happy
        ob.keyframe_insert("hide_render", frame=f)
    for ob in eyes_happy:
        ob.hide_render = not happy
        ob.keyframe_insert("hide_render", frame=f)

# Hands snap together at the claps.
for t in targets.values():
    for fc in t.animation_data.action.fcurves:
        for kp in fc.keyframe_points:
            kp.interpolation = "QUAD" if int(kp.co.x) in (7, 11, 15) else "BEZIER"

# Happy eyes come on a frame early (frame 2), go off at frame 20.
for f, happy in ((2, True), (20, False)):
    for ob in eyes_open:
        ob.hide_render = happy
        ob.keyframe_insert("hide_render", frame=f)
    for ob in eyes_happy:
        ob.hide_render = not happy
        ob.keyframe_insert("hide_render", frame=f)

bpy.ops.wm.save_as_mainfile(filepath=os.path.join(HERE, "lolo_mascot.blend"),
                            compress=True)

# --------------------------------------------------------------- render ---
os.makedirs(OUT, exist_ok=True)
frames = [int(x) for x in ONLY.split(",")] if ONLY else range(0, 25)
for f in frames:
    scene.frame_set(f)
    scene.render.filepath = os.path.join(OUT, f"frame_{f:02d}.png")
    bpy.ops.render.render(write_still=True)
    print("RENDERED", f, flush=True)
