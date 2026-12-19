"""TVTouch app icon, Liquid Glass ready (Apple HIG "App icons"):
simple filled overlapping shapes, no text, no thin lines, no custom glow/shadow/specular
(the system adds those), unmasked square layers, content kept central."""
from PIL import Image, ImageDraw
import os
OUT = "/home/user/tvtouch/design/icon"
S = 4096; K = S / 1024
def R(*v): return [int(round(x * K)) for x in v]

# Shapes in 1024-unit space (shared by PNG renders and SVG layers).
SCREEN = (196, 236, 828, 636, 72)          # x0 y0 x1 y1 radius
RIPPLE = (668, 404, 150)                   # cx cy r: contact ripple at the fingertip
TIP    = (668, 404)                        # fingertip centre
FINGER_W, FINGER_L, FINGER_ANGLE = 184, 1000, 34   # capsule width, length, lean (degrees)
BEAM   = [(512, 744), (236, 636), (788, 636)]
SENSOR = (400, 744, 624, 812, 34)
LENS   = (512, 778, 14)

ORANGE_TOP, ORANGE_BOT = (255, 140, 82), (236, 78, 44)
INK = (27, 36, 51)

def gradient(top, bot):
    g = Image.linear_gradient("L").resize((S, S))
    return Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), g)

def draw_fg(img, screen, ripple, dot, beam, sensor, lens):
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    def over(draw_fn):
        nonlocal img
        tmp = Image.new("RGBA", (S, S), (0, 0, 0, 0)); draw_fn(ImageDraw.Draw(tmp)); img.alpha_composite(tmp)
    x0, y0, x1, y1, r = SCREEN
    over(lambda d: d.polygon([tuple(R(*p)) for p in BEAM], fill=beam))
    over(lambda d: d.rounded_rectangle(R(x0, y0, x1, y1), radius=int(r * K), fill=screen))
    cx, cy, rr = RIPPLE
    over(lambda d: d.ellipse(R(cx - rr, cy - rr, cx + rr, cy + rr), fill=ripple))
    # Finger: a capsule whose rounded tip rests on the screen, leaning in from the lower right.
    w, L = FINGER_W * K, FINGER_L * K
    cap = Image.new("RGBA", (int(w), int(L)), (0, 0, 0, 0))
    ImageDraw.Draw(cap).rounded_rectangle((0, 0, int(w) - 1, int(L) - 1), radius=int(w / 2), fill=dot)
    rot = cap.rotate(FINGER_ANGLE, expand=True, resample=Image.BICUBIC)
    import math
    a = math.radians(FINGER_ANGLE)
    # Tip circle centre sits w/2 below the capsule top; find it after rotation (about the centre).
    ox, oy = 0, -(L / 2 - w / 2)
    tx = ox * math.cos(a) + oy * math.sin(a); ty = -ox * math.sin(a) + oy * math.cos(a)
    px = int(TIP[0] * K - (rot.width / 2 + tx)); py = int(TIP[1] * K - (rot.height / 2 + ty))
    tmp = Image.new("RGBA", (S, S), (0, 0, 0, 0)); tmp.alpha_composite(rot, (max(px, 0), max(py, 0)) if px >= 0 and py >= 0 else (0, 0))
    if px < 0 or py < 0:
        tmp = Image.new("RGBA", (S, S), (0, 0, 0, 0)); tmp.paste(rot, (px, py), rot)
    img.alpha_composite(tmp)
    x0, y0, x1, y1, r = SENSOR
    over(lambda d: d.rounded_rectangle(R(x0, y0, x1, y1), radius=int(r * K), fill=sensor))
    cx, cy, rr = LENS
    over(lambda d: d.ellipse(R(cx - rr, cy - rr, cx + rr, cy + rr), fill=lens))
    return img

def save(img, name, opaque=True):
    img = img.resize((1024, 1024), Image.LANCZOS)
    (img.convert("RGB") if opaque else img).save(os.path.join(OUT, name), optimize=True)

# Default (light): warm signal-orange background, white glass screen, ink touch.
base = gradient(ORANGE_TOP, ORANGE_BOT).convert("RGBA")
save(draw_fg(base, (255, 255, 255, 235), INK + (46,), INK + (255,), (255, 255, 255, 84),
             (255, 255, 255, 255), INK + (255,)), "AppIcon.png")
# Dark: transparent background (the system supplies the dark backdrop), same features,
# the accent moves to the shapes.
dark = Image.new("RGBA", (S, S), (0, 0, 0, 0))
save(draw_fg(dark, (236, 236, 240, 225), (255, 120, 70, 70), (255, 118, 66, 255), (236, 236, 240, 60),
             (236, 236, 240, 255), (30, 30, 34, 255)), "AppIcon-dark.png", opaque=False)
# Tinted: grayscale artwork on black; the system tints it.
tint = Image.new("RGBA", (S, S), (0, 0, 0, 255))
save(draw_fg(tint, (210, 210, 210, 255), (255, 255, 255, 90), (255, 255, 255, 255), (210, 210, 210, 70),
             (235, 235, 235, 255), (0, 0, 0, 255)), "AppIcon-tinted.png")

# SVG layers for Icon Composer (background is set in Icon Composer as a gradient).
def svg(name, body):
    open(os.path.join(OUT, "layers", name), "w").write(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">{body}</svg>\n')
x0, y0, x1, y1, r = SCREEN
svg("1-beam.svg", f'<polygon points="{" ".join(f"{x},{y}" for x, y in BEAM)}" fill="#FFFFFF"/>')
svg("2-screen.svg", f'<rect x="{x0}" y="{y0}" width="{x1-x0}" height="{y1-y0}" rx="{r}" fill="#FFFFFF"/>')
cx, cy, rr = RIPPLE; svg("3-ripple.svg", f'<circle cx="{cx}" cy="{cy}" r="{rr}" fill="#1B2433"/>')
svg("4-finger.svg", f'<rect x="{TIP[0]-FINGER_W/2}" y="{TIP[1]-FINGER_W/2}" width="{FINGER_W}" height="{FINGER_L}" rx="{FINGER_W/2}" fill="#1B2433" transform="rotate({-FINGER_ANGLE} {TIP[0]} {TIP[1]})"/>')
x0, y0, x1, y1, r = SENSOR; cx, cy, rr = LENS
svg("5-sensor.svg", f'<rect x="{x0}" y="{y0}" width="{x1-x0}" height="{y1-y0}" rx="{r}" fill="#FFFFFF"/><circle cx="{cx}" cy="{cy}" r="{rr}" fill="#1B2433"/>')
print("ok")
