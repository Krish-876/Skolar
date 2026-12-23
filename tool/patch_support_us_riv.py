"""Builds assets/animations/support_us.riv from design/review.riv.

The texts in review.riv are unnamed and set by keyframes, so the app can't
change them at runtime; this rewrites them in the file instead:

- the button label "Explore design" becomes "Support us", and the button's
  icon and label move right by half the width saved, so they stay centred;
- the heading over the QR, "Scan to explore", becomes "Star us on GitHub";
- the line under the QR (the artist's handle) becomes the repo link;
- both of those get a centred origin and sit on the QR's centre line, so they
  stay centred whatever their length.

- the background, near-black (#050505) in the file, becomes pure black
  (#000000), like the app's pages;
- the placeholder QR picture becomes assets/images/github_qr.png, the repo's
  QR (made by tool/generate_support_qr_test.dart), so the app draws nothing.

Every other byte is kept as it was.

    python tool/patch_support_us_riv.py
"""
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "design" / "review.riv"
DST = ROOT / "assets" / "animations" / "support_us.riv"
QR_PNG = ROOT / "assets" / "images" / "github_qr.png"
QR_ASSET_NAME = "QR scanner"  # the placeholder picture's name in the file
QR_SIZE = 227  # the size the file draws it at

LABEL = "Support us"
HEADING = "Star us on GitHub"
LINK = "github.com/Krish-876/Skolar"

# Component indices in the main artboard (counted from the artboard, 0).
ICON_NODE, HANDLE_TEXT, HANDLE_RUN = 11, 15, 20
HEADING_TEXT, HEADING_RUN, LABEL_TEXT, LABEL_RUN = 21, 26, 27, 32

# The background's colours: two full-size shapes, and the artboard's own fill
# behind them. None is animated.
BACKGROUND_FILLS = {66: 0xFF050505, 74: 0xFF050505, 76: 0xFF313131}
BLACK = 0xFF000000

# Widths at Inter 500, 33 (measured from the font embedded in the file).
OLD_LABEL_W, NEW_LABEL_W = 233.5, 172.7
# The QR's centre in the coordinates of the texts' parent while the sheet is
# open (parent at x 540, scale 1.05; QR centred at x 542.5).
QR_CENTRE_X = (542.5 - 540.0) / 1.05
SHEET_X = {HANDLE_TEXT: -78.5, HEADING_TEXT: -89.32}

X, TEXT, ORIGIN_X, COLOR_VALUE = 13, 268, 366, 37  # property keys
KEYED_OBJECT, KEYED_PROPERTY, KF_DOUBLE, KF_STRING = 25, 26, 30, 142
OBJECT_ID, PROPERTY_KEY, KF_VALUE, KF_STRING_VALUE = 51, 53, 70, 280
ARTBOARD, LINEAR_ANIMATION, STATE_MACHINE = 1, 31, 53
IMAGE_ASSET, FILE_ASSET_CONTENTS, ASSET_NAME, ASSET_BYTES = 105, 106, 203, 212
UINT, STRING, FLOAT, COLOR = 0, 1, 2, 3

data = SRC.read_bytes()
pos = 0


def read_varuint():
    global pos
    result = shift = 0
    while True:
        b = data[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not b & 0x80:
            return result
        shift += 7


def varuint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


assert data[:4] == b"RIVE"
pos = 4
header = [read_varuint() for _ in range(3)]  # major, minor, file id
keys = []
while (k := read_varuint()) != 0:
    keys.append(k)
field_types = {}
for i, k in enumerate(keys):
    if i % 4 == 0:
        packed = struct.unpack_from("<I", data, pos)[0]
        pos += 4
    field_types[k] = (packed >> ((i % 4) * 2)) & 3

# The table of contents lists only some properties; the types of the core ones
# this file uses (as rive-runtime's core registry defines them) are kept here.
for k, ft in json.loads((ROOT / "tool" / "rive_property_types.json").read_text()).items():
    field_types.setdefault(int(k), ft)
if ORIGIN_X not in keys:
    keys.append(ORIGIN_X)

objects = []  # (type, [(key, raw value bytes)])
while pos < len(data):
    t = read_varuint()
    props = []
    while (k := read_varuint()) != 0:
        ft = field_types[k]
        start = pos
        if ft == UINT:
            read_varuint()
        elif ft == STRING:
            n = read_varuint()
            pos += n
        else:
            pos += 4
        props.append((k, data[start:pos]))
    objects.append([t, props])


def s(text):
    raw = text.encode("utf-8")
    return varuint(len(raw)) + raw


def f(value):
    return struct.pack("<f", value)


def get_f(raw):
    return struct.unpack("<f", raw)[0]


def decode_varuint(raw):
    value = 0
    for i, b in enumerate(raw):
        value |= (b & 0x7F) << (7 * i)
    return value


def read_string(raw):
    """A string property's text (its raw bytes start with the length)."""
    n = 0
    while raw[n] & 0x80:
        n += 1
    return raw[n + 1:].decode("utf-8")


def shift_x(props, dx):
    return [(k, f(get_f(v) + dx)) if k == X else (k, v) for k, v in props]


x_shift = {
    ICON_NODE: (OLD_LABEL_W - NEW_LABEL_W) / 2,
    LABEL_TEXT: (OLD_LABEL_W - NEW_LABEL_W) / 2,
    HANDLE_TEXT: QR_CENTRE_X - SHEET_X[HANDLE_TEXT],
    HEADING_TEXT: QR_CENTRE_X - SHEET_X[HEADING_TEXT],
}
new_text = {LABEL_RUN: LABEL, HEADING_RUN: HEADING, HANDLE_RUN: LINK}
changes = {"strings": 0, "x": 0, "origin": 0, "qr": 0, "black": 0}

qr = QR_PNG.read_bytes()
assert qr[:8] == b"\x89PNG\r\n\x1a\n", f"{QR_PNG.name} is not a PNG"
assert struct.unpack(">II", qr[16:24]) == (QR_SIZE, QR_SIZE), (
    f"{QR_PNG.name} must be {QR_SIZE}x{QR_SIZE}"
)
asset_name = None

artboard = 0
index = -1
in_animations = False
keyed_object = keyed_property = None
for obj in objects:
    t, props = obj
    if t == IMAGE_ASSET or t == 141:  # image or font asset
        asset_name = read_string(dict(props).get(ASSET_NAME, b"\x00"))
        continue
    if t == FILE_ASSET_CONTENTS:
        if asset_name == QR_ASSET_NAME:
            obj[1] = [(k, varuint(len(qr)) + qr) if k == ASSET_BYTES else (k, v)
                      for k, v in props]
            changes["qr"] += 1
        continue
    if t == ARTBOARD:
        artboard += 1
        index = 0
        in_animations = False
        continue
    if artboard != 1:
        continue  # only the main artboard is changed
    if t in (LINEAR_ANIMATION, STATE_MACHINE):
        in_animations = True
    if not in_animations:
        index += 1
        if index in new_text:
            obj[1] = [(k, s(new_text[index])) if k == TEXT else (k, v)
                      for k, v in props]
            changes["strings"] += 1
        if index in x_shift:
            obj[1] = shift_x(obj[1], x_shift[index])
            changes["x"] += 1
        if index in BACKGROUND_FILLS:
            colour = struct.unpack("<I", dict(obj[1])[COLOR_VALUE])[0]
            assert colour == BACKGROUND_FILLS[index], (
                f"component {index} is #{colour:08x}, not the background colour"
            )
            obj[1] = [(k, struct.pack("<I", BLACK)) if k == COLOR_VALUE else (k, v)
                      for k, v in obj[1]]
            changes["black"] += 1
        if index in (HANDLE_TEXT, HEADING_TEXT):
            obj[1] = [(k, v) for k, v in obj[1] if k != ORIGIN_X]
            obj[1].append((ORIGIN_X, f(0.5)))
            changes["origin"] += 1
        continue
    if t == KEYED_OBJECT:
        keyed_object = decode_varuint(dict(props).get(OBJECT_ID, b"\x00"))
    elif t == KEYED_PROPERTY:
        keyed_property = decode_varuint(dict(props).get(PROPERTY_KEY, b"\x00"))
    elif t == KF_STRING and keyed_property == TEXT and keyed_object in new_text:
        obj[1] = [(k, s(new_text[keyed_object])) if k == KF_STRING_VALUE else (k, v)
                  for k, v in props]
        changes["strings"] += 1
    elif t == KF_DOUBLE and keyed_property == X and keyed_object in x_shift:
        dx = x_shift[keyed_object]
        has_value = any(k == KF_VALUE for k, _ in props)
        if has_value:
            obj[1] = [(k, f(get_f(v) + dx)) if k == KF_VALUE else (k, v)
                      for k, v in props]
        else:  # value left at its default, 0
            obj[1] = props + [(KF_VALUE, f(dx))]
        changes["x"] += 1

out = bytearray(b"RIVE")
for n in header:
    out += varuint(n)
for k in keys:
    out += varuint(k)
out += varuint(0)
for i in range(0, len(keys), 4):
    packed = 0
    for j, k in enumerate(keys[i:i + 4]):
        packed |= field_types[k] << (j * 2)
    out += struct.pack("<I", packed)
for t, props in objects:
    out += varuint(t)
    for k, v in props:
        out += varuint(k) + v
    out += varuint(0)

DST.write_bytes(bytes(out))
assert changes["qr"] == 1, "the placeholder QR picture was not found"
assert changes["black"] == len(BACKGROUND_FILLS), "a background fill is missing"
print(f"wrote {DST.relative_to(ROOT)} ({len(out)} bytes): {changes}")
