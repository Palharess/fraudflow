"""Generates docs/architecture.svg and docs/architecture.png from one geometry.

Usage: python docs/generate_diagram.py   (requires Pillow)
"""
import sys
from pathlib import Path
from xml.sax.saxutils import escape

from PIL import Image, ImageDraw, ImageFont

SAIDA = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).parent
SAIDA.mkdir(parents=True, exist_ok=True)

L, A = 1320, 670
TINTA, CINZA = "#1f2933", "#52606d"
TITULO = "FraudFlow · system architecture"

# Faixas: (x, y, w, h, título, cor de fundo, cor do título)
FAIXAS = [
    (15, 40, 1050, 150, "BATCH LAYER · historical data and model training", "#e8f0fe", "#1a56db"),
    (15, 205, 1050, 245, "STREAMING LAYER · real-time scoring", "#e6f6ec", "#0e7a3d"),
    (1085, 40, 220, 615, "MODEL AND SERVICES", "#fff4e0", "#b45309"),
    (15, 470, 1050, 185, "ORCHESTRATION · n8n on a Compute Engine VM", "#f3e8fd", "#7e22ce"),
]

# Caixas: nome → (x, y, w, h, linha 1, linha 2, destaque)
CAIXAS = {
    "raw":      (30, 95, 175, 62, "Cloud Storage", "raw/train/fraudTrain.csv", False),
    "bronze":   (240, 95, 175, 62, "bronze.transactions", "load job · raw strings", False),
    "silver":   (450, 95, 175, 62, "silver.transactions", "typed, clean, deduplicated", False),
    "gold":     (660, 95, 175, 62, "gold.ml_input", "model input", False),
    "bqml":     (870, 95, 175, 62, "BigQuery ML", "fraud_boosted + TRANSFORM", True),
    "gerador":  (30, 300, 175, 62, "Event generator", "Cloud Run Job · fraudTest", True),
    "pubsub":   (240, 300, 175, 62, "Pub/Sub", "transactions topic", True),
    "dataflow": (450, 300, 175, 62, "Dataflow", "cleans, scores in batches", True),
    "stream":   (660, 262, 175, 62, "silver.transactions_", "stream · score + decision", False),
    "erros":    (660, 352, 175, 58, "silver.transactions_", "stream_errors (+ reason)", False),
    "views":    (870, 262, 175, 62, "Gold · views", "decisions, alerts, KPIs", True),
    "rotulos":  (870, 365, 175, 58, "bronze.rotulos_holdout", "labels that arrive later", False),
    "registry": (1105, 80, 180, 58, "Vertex AI", "Model Registry", False),
    "export":   (1105, 170, 180, 58, "Cloud Storage", "EXPORT MODEL · artifact", False),
    "api":      (1105, 285, 180, 62, "Cloud Run · fraudflow-api", "model + decision policy", True),
    "apibq":    (1105, 385, 180, 62, "Cloud Run · api-bq", "ML.PREDICT (fallback)", False),
    "painel":   (1105, 520, 180, 62, "Cloud Run · dashboard", "live Gold + send a fraud", True),
    "w01":      (30, 510, 235, 56, "01 · Health (every 5 min)", "APIs, Dataflow, scoring", False),
    "w02":      (290, 510, 235, 56, "02 · Alerts (every minute)", "newly flagged, by email", True),
    "w03":      (550, 510, 235, 56, "03 · Evaluation (daily, 6 am)", "decisions vs. true labels", False),
    "w04":      (810, 510, 235, 56, "04 · Generator (weekdays, 9 am)", "triggers the Cloud Run Job", False),
    "email":    (410, 594, 255, 46, "Email (SMTP)", "alerts, health, failures, report", False),
}


def lado(nome, onde):
    x, y, w, h, *_ = CAIXAS[nome]
    return {"e": (x, y + h / 2), "d": (x + w, y + h / 2), "c": (x + w / 2, y), "b": (x + w / 2, y + h)}[onde]


# Setas: (pontos, rótulo, posição do rótulo, tracejada)
SETAS = [
    ([lado("raw", "d"), lado("bronze", "e")], "", None, False),
    ([lado("bronze", "d"), lado("silver", "e")], "", None, False),
    ([lado("silver", "d"), lado("gold", "e")], "", None, False),
    ([lado("gold", "d"), lado("bqml", "e")], "", None, False),
    ([lado("gerador", "d"), lado("pubsub", "e")], "", None, False),
    ([lado("pubsub", "d"), lado("dataflow", "e")], "", None, False),
    ([lado("dataflow", "d"), (642, 331), (642, 293), lado("stream", "e")], "", None, False),
    ([lado("dataflow", "d"), (642, 331), (642, 381), lado("erros", "e")], "", None, False),
    ([lado("stream", "d"), lado("views", "e")], "", None, False),
    ([lado("silver", "b"), (537, 222), (957, 222), lado("views", "c")],
     "history joins in (vw_transactions_unified)", (747, 238), False),
    ([lado("dataflow", "b"), (537, 440), (1075, 440), (1075, 316), lado("api", "e")],
     "POST /v1/score/lote · up to 50 per call, with retries", (760, 434), False),
    ([lado("bqml", "d"), (1070, 126), (1070, 109), lado("registry", "e")], "", None, False),
    ([lado("bqml", "d"), (1070, 126), (1070, 199), lado("export", "e")], "", None, False),
    ([lado("export", "b"), lado("api", "c")], "Docker image", (1245, 262), False),
    ([(927, 510), (927, 458), (117, 458), lado("gerador", "b")], "triggers the generator", (870, 484), True),
    ([(470, 566), (470, 594)], "", None, False),
    ([(600, 566), (600, 594)], "", None, False),
]

# ------------------------------------------------------------------ SVG
svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{L}" height="{A}" viewBox="0 0 {L} {A}" '
       f'font-family="Arial, Helvetica, sans-serif">',
       '<defs><marker id="p" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" '
       f'orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" fill="{CINZA}"/></marker></defs>',
       f'<rect width="{L}" height="{A}" fill="#ffffff"/>',
       f'<text x="15" y="26" font-size="18" font-weight="bold" fill="{TINTA}">{escape(TITULO)}</text>']
for x, y, w, h, titulo, fundo, cor in FAIXAS:
    svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" fill="{fundo}"/>')
    svg.append(f'<text x="{x + 12}" y="{y + 22}" font-size="13" font-weight="bold" fill="{cor}">{escape(titulo)}</text>')
for pontos, rotulo, pos, tracejada in SETAS:
    caminho = " ".join(f"{px:.0f},{py:.0f}" for px, py in pontos)
    estilo = ' stroke-dasharray="6 4"' if tracejada else ""
    svg.append(f'<polyline points="{caminho}" fill="none" stroke="{CINZA}" stroke-width="1.6"{estilo} marker-end="url(#p)"/>')
    if rotulo:
        if pos is None:
            (x1, y1), (x2, y2) = pontos[0], pontos[1]
            pos = ((x1 + x2) / 2, y1 - 7)
        svg.append(f'<text x="{pos[0]:.0f}" y="{pos[1]:.0f}" font-size="11" text-anchor="middle" fill="{CINZA}">{escape(rotulo)}</text>')
for x, y, w, h, l1, l2, destaque in CAIXAS.values():
    borda = TINTA if destaque else "#9aa5b1"
    svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="7" fill="#ffffff" stroke="{borda}" '
               f'stroke-width="{2 if destaque else 1.2}"/>')
    svg.append(f'<text x="{x + w / 2:.0f}" y="{y + h / 2 - 4:.0f}" font-size="13" font-weight="bold" '
               f'text-anchor="middle" fill="{TINTA}">{escape(l1)}</text>')
    svg.append(f'<text x="{x + w / 2:.0f}" y="{y + h / 2 + 14:.0f}" font-size="11" text-anchor="middle" '
               f'fill="{CINZA}">{escape(l2)}</text>')
svg.append("</svg>")
(SAIDA / "architecture.svg").write_text("\n".join(svg), encoding="utf-8")

# ------------------------------------------------------------------ PNG
E = 2  # escala, para a imagem ficar nítida no PDF
img = Image.new("RGB", (L * E, A * E), "white")
d = ImageDraw.Draw(img)
FONTES = {False: ["C:/Windows/Fonts/arial.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"],
          True: ["C:/Windows/Fonts/arialbd.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]}


def fonte(tam, negrito=False):
    caminho = next(p for p in FONTES[negrito] if Path(p).is_file())
    return ImageFont.truetype(caminho, tam * E)
s = lambda *v: [c * E for c in v]


def seta(pontos, tracejada):
    pts = [(px * E, py * E) for px, py in pontos]
    for (x1, y1), (x2, y2) in zip(pts, pts[1:]):
        if tracejada:
            comprimento = ((x2 - x1) ** 2 + (y2 - y1) ** 2) ** 0.5
            passos = int(comprimento // (10 * E))
            for i in range(0, passos, 1):
                if i % 2 == 0:
                    a, b = i / max(passos, 1), min((i + 1) / max(passos, 1), 1)
                    d.line([(x1 + (x2 - x1) * a, y1 + (y2 - y1) * a), (x1 + (x2 - x1) * b, y1 + (y2 - y1) * b)],
                           fill=CINZA, width=int(1.6 * E))
        else:
            d.line([(x1, y1), (x2, y2)], fill=CINZA, width=int(1.6 * E))
    (x1, y1), (x2, y2) = pts[-2], pts[-1]
    comprimento = ((x2 - x1) ** 2 + (y2 - y1) ** 2) ** 0.5 or 1
    ux, uy = (x2 - x1) / comprimento, (y2 - y1) / comprimento
    t = 9 * E
    d.polygon([(x2, y2), (x2 - ux * t - uy * t / 2, y2 - uy * t + ux * t / 2),
               (x2 - ux * t + uy * t / 2, y2 - uy * t - ux * t / 2)], fill=CINZA)


d.text((15 * E, 12 * E), TITULO, font=fonte(18, True), fill=TINTA)
for x, y, w, h, titulo, fundo, cor in FAIXAS:
    d.rounded_rectangle(s(x, y, x + w, y + h), radius=10 * E, fill=fundo)
    d.text(((x + 12) * E, (y + 9) * E), titulo, font=fonte(13, True), fill=cor)
for pontos, rotulo, pos, tracejada in SETAS:
    seta(pontos, tracejada)
    if rotulo:
        if pos is None:
            (x1, y1), (x2, y2) = pontos[0], pontos[1]
            pos = ((x1 + x2) / 2, y1 - 7)
        d.text((pos[0] * E, pos[1] * E), rotulo, font=fonte(11), fill=CINZA, anchor="ms")
for x, y, w, h, l1, l2, destaque in CAIXAS.values():
    d.rounded_rectangle(s(x, y, x + w, y + h), radius=7 * E, fill="white",
                        outline=TINTA if destaque else "#9aa5b1", width=int((2 if destaque else 1.2) * E))
    d.text(((x + w / 2) * E, (y + h / 2 - 4) * E), l1, font=fonte(13, True), fill=TINTA, anchor="ms")
    d.text(((x + w / 2) * E, (y + h / 2 + 14) * E), l2, font=fonte(11), fill=CINZA, anchor="ms")
img.save(SAIDA / "architecture.png", optimize=True)
print("ok", SAIDA)
