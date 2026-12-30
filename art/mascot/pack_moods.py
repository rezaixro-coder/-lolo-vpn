"""Packs LOLO's two moods into the app's mood sheet.

    MASCOT_MOOD=sleepy blender -b --python art/mascot/make_mascot.py -- /tmp/sleepy
    MASCOT_MOOD=worried blender -b --python art/mascot/make_mascot.py -- /tmp/worried
    python3 art/mascot/pack_moods.py /tmp/sleepy /tmp/worried app/assets/mascot/lolo_moods.png

The sheet is 2 x 2 cells of 256 px: sleepy's mood_a and mood_b on the first
row, worried's on the second. LoloMascot (app/lib/ui/lolo_mascot.dart, the
LoloMood enum) rests on each mood's first cell and fades in from its second
as the mood begins.
"""

import os
import sys

from PIL import Image

CELL = 256

sleepy, worried, out = sys.argv[1], sys.argv[2], sys.argv[3]
sheet = Image.new("RGBA", (CELL * 2, CELL * 2))
for row, folder in enumerate((sleepy, worried)):
    for col, name in enumerate(("mood_a.png", "mood_b.png")):
        frame = Image.open(os.path.join(folder, name)).convert("RGBA")
        frame = frame.resize((CELL, CELL), Image.LANCZOS)
        sheet.paste(frame, (col * CELL, row * CELL))
os.makedirs(os.path.dirname(out), exist_ok=True)
sheet.save(out, optimize=True)
print(out, os.path.getsize(out), "bytes")
