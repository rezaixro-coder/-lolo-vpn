"""Packs the mascot's rendered frames into one of the app's sprite sheets.

    python3 art/mascot/pack_sheet.py FRAMES_DIR app/assets/mascot/lolo_clap.png

FRAMES_DIR holds frame_00.png (idle) to frame_24.png (a move) from
make_mascot.py, one run per move (clap, heart, jump, roll), each packed into
app/assets/mascot/lolo_<move>.png. A sheet is 5 x 5 cells of 256 px, read
left to right, top to bottom; LoloMascot (app/lib/ui/lolo_mascot.dart)
shows cell 0 at rest and plays cells 1-24 once when the connection comes up.
"""

import os
import sys

from PIL import Image

CELL = 256
COLUMNS = 5
FRAMES = 25

src, out = sys.argv[1], sys.argv[2]
sheet = Image.new("RGBA", (CELL * COLUMNS, CELL * (FRAMES // COLUMNS)))
for i in range(FRAMES):
    frame = Image.open(os.path.join(src, f"frame_{i:02d}.png")).convert("RGBA")
    frame = frame.resize((CELL, CELL), Image.LANCZOS)
    sheet.paste(frame, ((i % COLUMNS) * CELL, (i // COLUMNS) * CELL))
os.makedirs(os.path.dirname(out), exist_ok=True)
sheet.save(out, optimize=True)
print(out, os.path.getsize(out), "bytes")
