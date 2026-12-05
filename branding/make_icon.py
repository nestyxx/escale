"""Génère l'icône d'Escale : écran (diagnostic à distance) + bouclier coché (connexion sécurisée)."""
from PIL import Image, ImageDraw
S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
# fond : carré arrondi dégradé bleu nuit -> bleu Arobase
bg = Image.new("RGBA", (S, S))
px = bg.load()
for y in range(S):
    for x in range(S):
        t = (x + y) / (2 * S)
        px[x, y] = (int(15 + 10 * t), int(70 + 50 * t), int(125 + 45 * t), 255)
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, S - 1, S - 1), radius=230, fill=255)
img.paste(bg, (0, 0), mask)
d = ImageDraw.Draw(img)
W = (255, 255, 255, 255)
# écran
d.rounded_rectangle((170, 200, 854, 640), radius=46, outline=W, width=44)
d.rounded_rectangle((470, 668, 554, 760), radius=10, fill=W)
d.rounded_rectangle((330, 748, 694, 800), radius=26, fill=W)
# bouclier au centre de l'écran
cx, cy = 512, 420
sh = [(cx, cy - 150), (cx + 118, cy - 108), (cx + 118, cy + 10), (cx, cy + 150), (cx - 118, cy + 10), (cx - 118, cy - 108)]
d.polygon(sh, fill=(52, 211, 153, 255))
# coche
d.line([(cx - 52, cy - 6), (cx - 12, cy + 38), (cx + 62, cy - 52)], fill=(8, 60, 100, 255), width=34, joint="curve")
for (x, y) in [(cx - 52, cy - 6), (cx + 62, cy - 52)]:
    d.ellipse((x - 17, y - 17, x + 17, y + 17), fill=(8, 60, 100, 255))
img.save("branding/icon-source.png")
