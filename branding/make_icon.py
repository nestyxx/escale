"""Icône d'Escale : carré arrondi corail Arobase (#E8543F) + bouclier blanc + tracé de diagnostic.
Sortie : branding/icone.svg (README), src-tauri/icons/*, ui/logo.png. Usage : python branding/make_icon.py"""
from PIL import Image, ImageDraw
CORAL = (232, 84, 63, 255)
WHITE = (255, 255, 255, 255)
V = 1134.0  # espace de dessin (comme MailBridge)

def bez(p0, p1, p2, p3, n=40):
    return [tuple((1-t)**3*p0[i] + 3*(1-t)**2*t*p1[i] + 3*(1-t)*t**2*p2[i] + t**3*p3[i] for i in (0, 1))
            for t in [k/n for k in range(1, n+1)]]

def shield():
    pts = [(567, 245)]
    pts += bez((567, 245), (650, 300), (740, 320), (830, 325))
    pts += [(830, 560)]
    pts += bez((830, 560), (830, 740), (700, 850), (567, 905))
    pts += bez((567, 905), (434, 850), (304, 740), (304, 560))
    pts += [(304, 325)]
    pts += bez((304, 325), (394, 320), (484, 300), (567, 245))
    return pts

PULSE = [(404, 590), (498, 590), (545, 470), (610, 705), (655, 560), (730, 560)]
SW = 46

SVG = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {V:g} {V:g}"><rect width="{V:g}" height="{V:g}" rx="250" fill="#E8543F"/><path d="M567,245C650,300,740,320,830,325V560C830,740,700,850,567,905C434,850,304,740,304,560V325C394,320,484,300,567,245Z" fill="#fff"/><polyline points="{' '.join(f'{x},{y}' for x, y in PULSE)}" fill="none" stroke="#E8543F" stroke-width="{SW}" stroke-linecap="round" stroke-linejoin="round"/></svg>'''

def render(size, ss=4):
    S = size * ss; k = S / V
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, S-1, S-1), radius=250*k, fill=255)
    img.paste(Image.new("RGBA", (S, S), CORAL), (0, 0), m)
    d = ImageDraw.Draw(img)
    d.polygon([(x*k, y*k) for x, y in shield()], fill=WHITE)
    pl = [(x*k, y*k) for x, y in PULSE]
    r = SW*k/2
    import math
    for (x0, y0), (x1, y1) in zip(pl, pl[1:]):
        L = math.hypot(x1-x0, y1-y0); nx, ny = -(y1-y0)/L*r, (x1-x0)/L*r
        d.polygon([(x0+nx, y0+ny), (x1+nx, y1+ny), (x1-nx, y1-ny), (x0-nx, y0-ny)], fill=CORAL)
    for x, y in pl:
        d.ellipse((x-r, y-r, x+r, y+r), fill=CORAL)
    return img.resize((size, size), Image.LANCZOS)

if __name__ == "__main__":
    open("branding/icone.svg", "w", encoding="utf-8").write(SVG)
    big = render(1024); big.save("branding/icon-source.png")
    render(512).save("src-tauri/icons/icon.png")
    render(128).save("src-tauri/icons/128x128.png")
    render(32).save("src-tauri/icons/32x32.png")
    render(96).save("ui/logo.png")
    render(256).save("src-tauri/icons/icon.ico", sizes=[(16,16),(24,24),(32,32),(48,48),(64,64),(256,256)])
    print("ok")
