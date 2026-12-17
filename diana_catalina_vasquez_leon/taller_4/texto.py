# -*- coding: utf-8 -*-
"""
texto.py - Taller 4, Minería de Datos (UNAL). Procesamiento de texto de los anuncios.

Esta primera parte contiene la normalización y la tokenización (sección 4.1 del enunciado).
Las demás partes (atributos, corrección de consulta, vectorización, ranking, emparejamiento) se agregan aquí
mismo, para que la aplicación y el documento llamen a las mismas funciones.

Decisiones (cada una se justifica en el documento taller_4.ipynb):
  1. HTML -> texto plano (etiquetas fuera, entidades convertidas). El texto original NUNCA se modifica.
  2. Unicode NFKC, minúsculas y sin tildes: "Sérum"/"serum", "Avène"/"avene" deben ser el mismo token.
  3. Número + unidad = un solo token con la unidad ya normalizada: "30 ml", "30ml", "x 30 ML" -> "30ml";
     "1,5 L" -> "1500ml"; "500 mg" -> "0.5g". La presentación identifica el producto y no se pierde.
  4. La "x" de "Frasco x 400 ml" se descarta; "Pack x3" queda "x3"; "2 %" -> "2pct"; número solo (SPF 50) se conserva.
  5. Puntuación a espacio ("pro-v" -> "pro v"). Se hace DESPUÉS de proteger las unidades y los decimales.
  6. Stopwords: lista corta propia. NO se eliminan "sin", "con", "para", "no", "libre": cambian el producto.
  7. Stemming ligero opcional (plurales). Es opcional porque en nombres de producto aporta poco y puede unir
     palabras distintas.
"""
import html
import re
import unicodedata
from collections import Counter

# --------------------------------------------------------------------------------------------- unidades
# (nombre en texto) -> (unidad base, factor). Misma convención del scraper (mL, g, und; mg -> g).
UNIDADES = {
    "ml": ("ml", 1.0), "mililitro": ("ml", 1.0), "mililitros": ("ml", 1.0), "cc": ("ml", 1.0),
    "l": ("ml", 1000.0), "lt": ("ml", 1000.0), "litro": ("ml", 1000.0), "litros": ("ml", 1000.0),
    "g": ("g", 1.0), "gr": ("g", 1.0), "grs": ("g", 1.0), "gramo": ("g", 1.0), "gramos": ("g", 1.0),
    "kg": ("g", 1000.0), "kilo": ("g", 1000.0), "kilos": ("g", 1000.0), "mg": ("g", 0.001),
    "und": ("und", 1.0), "unds": ("und", 1.0), "unidad": ("und", 1.0), "unidades": ("und", 1.0),
    "u": ("und", 1.0), "tab": ("und", 1.0), "tabs": ("und", 1.0), "tableta": ("und", 1.0),
    "tabletas": ("und", 1.0), "cap": ("und", 1.0), "capsulas": ("und", 1.0), "capsula": ("und", 1.0),
    "ud": ("und", 1.0), "uds": ("und", 1.0), "ampolla": ("und", 1.0), "ampollas": ("und", 1.0),
    "pieza": ("und", 1.0), "piezas": ("und", 1.0), "pza": ("und", 1.0), "pzas": ("und", 1.0),
    "parche": ("und", 1.0), "parches": ("und", 1.0), "sobre": ("und", 1.0), "sobres": ("und", 1.0),
}
_NOMBRES_UNIDAD = "|".join(sorted(UNIDADES, key=len, reverse=True))
# número (con coma o punto decimal) seguido de unidad. El número no puede ser parte de un número mayor ni de una palabra.
RE_CANTIDAD = re.compile(rf"(?:(?<![\w.,])|(?<=\bx))(\d+(?:[.,]\d+)?)\s*({_NOMBRES_UNIDAD})\b", re.I)
RE_PACK = re.compile(r"(?<![\w])x\s*(\d{1,2})(?![\w.,]|\s*(?:" + _NOMBRES_UNIDAD + r")\b)", re.I)
RE_ETIQUETA = re.compile(r"<[^>]+>")
RE_URL = re.compile(r"https?://\S+")
RE_EMOJI = re.compile("[\U0001F000-\U0001FAFF\u2600-\u27BF\uFE0F\u200d]")
RE_ESPACIOS = re.compile(r"\s+")

# Palabras vacías: solo artículos, preposiciones y conjunciones que no cambian el producto.
# Se dejan: sin, con, para, no, libre, mas, menos, ni (ver punto 6).
STOPWORDS = frozenset("""a al ante de del desde el la lo los las un una unos unas en y e o u que se su sus por es
ha al este esta estos estas ese esa como mi tu le les ya muy tambien""".split())
CONSERVADAS = frozenset({"sin", "con", "para", "no", "libre", "mas", "menos"})


# --------------------------------------------------------------------------------------------- pasos
def quitar_html(t):
    """Etiquetas -> espacio (para no pegar palabras: '</p><p>'), entidades -> carácter, URLs fuera."""
    t = RE_ETIQUETA.sub(" ", t if isinstance(t, str) else "")
    t = html.unescape(t)
    return RE_URL.sub(" ", t)


def quitar_emojis(t):
    return RE_EMOJI.sub(" ", t)


def sin_tildes(t):
    return "".join(c for c in unicodedata.normalize("NFD", t) if unicodedata.category(c) != "Mn")


def _fmt(v):
    """Número sin ceros sobrantes: 30.0 -> '30'; 0.5 -> '0.5'."""
    return f"{v:.4f}".rstrip("0").rstrip(".")


def unir_cantidades(t):
    """'30 ml' / '30ML' / '1,5 L' / '500 mg' -> '30ml' / '30ml' / '1500ml' / '0.5g' (una sola ficha por presentación)."""
    def cambiar(m):
        base, factor = UNIDADES[m.group(2).lower()]
        valor = float(m.group(1).replace(",", ".")) * factor
        return f" {_fmt(round(valor, 4))}{base} "
    return RE_CANTIDAD.sub(cambiar, t)


def unir_packs(t):
    """'x 3', 'X3' -> 'x3'. Solo si lo que sigue NO es una unidad (en 'x 30 ml' el 30 es contenido, no pack)."""
    return RE_PACK.sub(lambda m: f" x{m.group(1)} ", t)


RE_X_ANTES_CANTIDAD = re.compile(r"(?<!\w)x\s*(?=\d+(?:\.\d+)?(?:ml|g|und)\b)")
RE_PORCENTAJE = re.compile(r"(\d+(?:[.,]\d+)?)\s*%")


def quitar_x_de_presentacion(t):
    """'x 400ml' -> '400ml': la 'x' de 'Frasco x 400 ml' es un conector, no información (se aplica tras unir_cantidades)."""
    return RE_X_ANTES_CANTIDAD.sub(" ", t)


def unir_porcentajes(t):
    """'2 %' / '50%' -> '2pct' / '50pct': distingue concentración (ácido 2%) de un número suelto (SPF 2)."""
    return RE_PORCENTAJE.sub(lambda m: f" {m.group(1).replace(',', '.')}pct ", t)


def puntuacion_a_espacio(t):
    """Todo lo que no sea letra, dígito o la unión punto decimal entre dígitos (ya protegida) pasa a espacio."""
    t = re.sub(r"(?<=\d)\.(?=\d)", "\u0001", t)                # proteger decimales ('0.5g')
    t = re.sub(r"[^\w\s\u0001]", " ", t)
    t = t.replace("_", " ").replace("\u0001", ".")
    return RE_ESPACIOS.sub(" ", t).strip()


def stem_ligero(p):
    """Plural -> singular. Conserva tokens con dígitos (presentaciones) y palabras cortas."""
    if len(p) <= 4 or any(c.isdigit() for c in p):
        return p
    if p.endswith("ces"):
        return p[:-3] + "z"
    if p.endswith("es") and p[-3] in "lrnzdj":
        return p[:-2]
    if p.endswith("s") and not p.endswith("ss") and p[-2] in "aeiou":
        return p[:-1]
    return p


# --------------------------------------------------------------------------------------------- API pública
def normalizar(texto):
    """Texto crudo (puede traer HTML) -> texto plano normalizado, con presentaciones unidas. No tokeniza."""
    t = quitar_html(texto)
    t = unicodedata.normalize("NFKC", t).lower()
    t = quitar_emojis(sin_tildes(t))
    t = unir_cantidades(t)
    t = quitar_x_de_presentacion(t)
    t = unir_packs(t)
    t = unir_porcentajes(t)
    return puntuacion_a_espacio(t)


def tokenizar(texto, stopwords=True, stem=False):
    """Texto crudo -> lista de tokens. `stopwords` quita la lista corta; `stem` aplica stemming ligero."""
    toks = normalizar(texto).split()
    if stopwords:
        toks = [w for w in toks if w not in STOPWORDS]
    if stem:
        toks = [stem_ligero(w) for w in toks]
    return toks


def ngramas(tokens, n=2):
    """Bigramas (n=2), trigramas, etc., como cadenas 'a_b'."""
    return ["_".join(tokens[i:i + n]) for i in range(len(tokens) - n + 1)]


# --------------------------------------------------------------------------------------------- reporte del vocabulario
def efecto_en_vocabulario(textos):
    """Tamaño del vocabulario después de cada paso, para el informe (sección 4.1: 'efecto de cada paso')."""
    def vocab(f):
        v = set()
        for t in textos:
            v.update(f(t).split())
        return len(v)

    pasos = [
        ("1. Texto original, separado por espacios", lambda t: t),
        ("2. + HTML fuera", quitar_html),
        ("3. + minúsculas y Unicode NFKC", lambda t: unicodedata.normalize("NFKC", quitar_html(t)).lower()),
        ("4. + sin tildes ni emojis", lambda t: quitar_emojis(sin_tildes(unicodedata.normalize("NFKC", quitar_html(t)).lower()))),
        ("5. + presentaciones, packs y porcentajes unidos ('30 ml' -> '30ml')",
         lambda t: unir_porcentajes(unir_packs(quitar_x_de_presentacion(unir_cantidades(
             quitar_emojis(sin_tildes(unicodedata.normalize("NFKC", quitar_html(t)).lower()))))))),
        ("6. + puntuación fuera (= normalizar)", normalizar),
        ("7. + stopwords", lambda t: " ".join(tokenizar(t))),
        ("8. + stemming ligero", lambda t: " ".join(tokenizar(t, stem=True))),
    ]
    return [(nombre, vocab(f)) for nombre, f in pasos]


def frecuencias(textos, **kw):
    c = Counter()
    for t in textos:
        c.update(tokenizar(t, **kw))
    return c


# =============================================================================================================
# 4.2  Extracción de atributos con reglas: marca, contenido, unidades por paquete y variante
# =============================================================================================================
def distancia_levenshtein(a, b):
    """Distancia de edición (Levenshtein) con transposición de letras adyacentes a costo 1 (variante Damerau, 'optimal
    string alignment'): inserción, eliminación, sustitución y transposición. 'overture' -> 'overutre' vale 1, no 2.
    Con transposiciones sin contar, la variante estándar de la clase 22 se obtiene quitando la línea marcada."""
    if a == b:
        return 0
    n, m = len(a), len(b)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1):
        d[i][0] = i
    for j in range(m + 1):
        d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            costo = a[i - 1] != b[j - 1]
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + costo)
            if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:      # <- transposición (quitar para Levenshtein puro)
                d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
    return d[n][m]


# ----------------------------------------------------------------------------------------------- gazetteer de marcas
PALABRAS_RAZON_SOCIAL = frozenset({"laboratorios", "laboratorio", "labs", "lab", "colombia", "cosmetics", "cosmetica",
                                   "paris", "by"})
# Umbral de unificación (documentado en el informe): dos marcas son la misma si, ya normalizadas y sin la razón social,
# su distancia de Levenshtein es <= UMBRAL_EDICION[len(clave más corta) >= 10 ? 2 : 1] y la clave más corta tiene >= 5 letras.
# Con claves de 4 letras o menos no se unifica (Oxy/Oil, Heel/Hell son marcas distintas).
def _umbral(n):
    return 0 if n < 5 else (2 if n >= 10 else 1)


def clave_marca(marca):
    """'Loréal Paris' / 'LOREAL' -> 'loreal'; 'La Roche-Posay' -> 'la roche posay'. None si queda vacía."""
    if marca is None or not str(marca).strip():
        return None
    toks = [w for w in normalizar(str(marca)).split()]
    resto = [w for w in toks if w not in PALABRAS_RAZON_SOCIAL]
    toks = resto or toks
    return " ".join(toks) or None


def misma_marca(c1, c2):
    """Reglas: igualdad sin espacios ('skin help' = 'skinhelp'), o distancia de edición bajo el umbral."""
    if c1 == c2 or c1.replace(" ", "") == c2.replace(" ", ""):
        return True
    a, b = c1.replace(" ", ""), c2.replace(" ", "")
    return distancia_levenshtein(a, b) <= _umbral(min(len(a), len(b)))


def construir_gazetteer(marcas):
    """Lista de marcas tal como las publican los comercios (con repeticiones) -> dict clave_normalizada -> marca canónica.
    Agrupa las variantes de escritura; el nombre canónico es la grafía más frecuente (sin espacios sobrantes)."""
    cuentas = Counter(str(m).strip() for m in marcas if m is not None and str(m).strip())
    por_clave = {}
    for m, n in cuentas.items():
        k = clave_marca(m)
        if k:
            por_clave.setdefault(k, Counter())[m] += n
    claves = sorted(por_clave, key=lambda k: -sum(por_clave[k].values()))
    grupos = []                                             # cada grupo: [clave_representante, [claves miembros]]
    for k in claves:                                        # las más frecuentes primero: son el representante
        for g in grupos:
            if misma_marca(k, g[0]):
                g[1].append(k)
                break
        else:
            grupos.append([k, [k]])
    gaz, fusiones = {}, []
    for rep, miembros in grupos:
        grafias = Counter()
        for k in miembros:
            grafias.update(por_clave[k])
        # grafía canónica: la más frecuente; entre iguales, la que tiene tildes/minúsculas mezcladas (no todo MAYÚSCULAS)
        canon = sorted(grafias, key=lambda g: (-grafias[g], g.isupper(), g))[0]
        for k in miembros:
            gaz[k] = canon
        if len(miembros) > 1:
            fusiones.append((canon, sorted(set(g for k in miembros for g in por_clave[k]))))
    gaz["__fusiones__"] = fusiones
    return gaz


def buscar_marca(texto_norm, gaz, max_palabras=4):
    """Busca en un texto ya normalizado la marca más larga del gazetteer (y, a igual largo, la más a la izquierda)."""
    toks = texto_norm.split()
    mejor = None
    for i in range(len(toks)):
        for n in range(min(max_palabras, len(toks) - i), 0, -1):
            k = " ".join(toks[i:i + n])
            if k in gaz and k != "__fusiones__":
                if mejor is None or n > mejor[0]:
                    mejor = (n, gaz[k])
                break
    return mejor[1] if mejor else None


# ----------------------------------------------------------------------------------------------- contenido y paquetes
RE_MEDIDA = re.compile(r"(?<![\w.])(\d+(?:\.\d+)?)(ml|g|und)\b")
RE_PACK_X = re.compile(r"(?<![\w.])x(\d{1,2})(?![\w.])")
RE_N_DE_MEDIDA = re.compile(r"(?<![\w.])(\d{1,2})und de (\d+(?:\.\d+)?)(ml|g)\b")          # '2 unidades de 400 g'
RE_PACK_PALABRA = re.compile(r"\b(?:pack|paquete|caja|combo|set|kit)\s*(?:de\s*)?x?(\d{1,2})\b|\b(\d{1,2})\s*pack\b")
RE_CONTENEDOR = re.compile(r"\b(?:caja|cja|unidad|bolsa|sachet|paquete|kit|set|combo)\s+x(\d{1,3})\b")
PALABRAS_KIT = re.compile(r"\b(kit|combo|set|duo|dueto|trio|rutina|estuche|set)\b")


def extraer_contenido(titulo, presentacion=None, texto_completo=None):
    """Devuelve dict(contenido_unitario, unidad, n_unidades, contenido_total, fuente_contenido, ambiguo, es_kit).
    Orden de búsqueda: título -> presentación -> primeras 300 letras del texto completo. Dentro del título, si hay
    varias medidas distintas se toma la última (convención del scraper: 'Frasco x 100 ml' va al final) y se marca ambiguo."""
    res = dict(contenido_unitario=None, unidad=None, n_unidades=1, contenido_total=None, fuente_contenido=None,
               ambiguo=0, es_kit=0)
    nt = normalizar(titulo)
    res["es_kit"] = int(bool(PALABRAS_KIT.search(nt)))
    for fuente, crudo in (("titulo", titulo), ("presentacion", presentacion), ("texto", (texto_completo or "")[:300])):
        t = normalizar(crudo) if crudo else ""
        m_n_de = RE_N_DE_MEDIDA.search(t)
        medidas = [(float(v), u) for v, u in RE_MEDIDA.findall(t)]
        if m_n_de:                                                            # '2 unidades de 400 g'
            res.update(n_unidades=int(m_n_de.group(1)), contenido_unitario=float(m_n_de.group(2)), unidad=m_n_de.group(3))
        elif medidas:
            fisicas = [x for x in medidas if x[1] in ("ml", "g")]
            elegidas = fisicas or medidas
            if len({v for v in elegidas}) > 1:
                res["ambiguo"] = 1
            res["contenido_unitario"], res["unidad"] = elegidas[-1]
        if res["contenido_unitario"] is None:                                 # 'Caja x 1', 'Unidad x 1', 'KIT x 6'
            m_cont = RE_CONTENEDOR.search(t)
            if m_cont:
                res.update(contenido_unitario=float(m_cont.group(1)), unidad="und")
        if res["contenido_unitario"] is not None:
            m_pack = RE_PACK_X.search(t) or RE_PACK_PALABRA.search(t)
            if m_pack and not m_n_de and res["unidad"] != "und":      # 'x 15 und' ya ES la cantidad, no un paquete
                n = next(int(g) for g in m_pack.groups() if g)
                if n > 1:
                    res["n_unidades"] = n
            res["fuente_contenido"] = fuente
            res["contenido_total"] = round(res["contenido_unitario"] * res["n_unidades"], 4)
            return res
    return res


# ----------------------------------------------------------------------------------------------- variante
RE_SPF = re.compile(r"\bspf\s*(\d{2,3})\b")
RE_PCT = re.compile(r"\b(\d+(?:\.\d+)?)pct\b")
RE_PIEL = re.compile(r"\bpiel(?:es)?\s+((?:(?:grasas?|secas?|mixtas?|sensibles?|normales?|maduras?|acneicas?|atopicas?|reactivas?|oleosas?)\s*(?:a|y|e)?\s*)+)")
RE_FRAGANCIA = re.compile(r"\b(sin|con)\s+(fragancia|perfume|aroma|color|alcohol)\b")
RE_TEXTURA = re.compile(r"\b(light|ligera|ligero|rica|rich|ultra|fluido|gel|crema|serum|espuma|balsamo|locion|emulsion|aceite|agua micelar)\b")
RE_COLOR = re.compile(r"\b(beige|claro|medio|oscuro|nude|rosa|dorado|natural|bronze|dark|medium)\b")
RE_NUMERO_SUELTO = re.compile(r"(?<![\w.])(\d{1,3})(?![\w.])")


def extraer_variante(titulo):
    """Etiquetas de variante detectadas en el título: tipo de piel, SPF, concentración, fragancia, color, textura y número
    de línea ('Clarifying Lotion 2', 'Reedle Shot 100'). Devuelve un texto 'clave:valor|clave:valor' ordenado, o None."""
    t = normalizar(titulo)
    etiquetas = []
    for m in RE_SPF.finditer(t):
        etiquetas.append(f"spf:{m.group(1)}")
    for m in RE_PCT.finditer(t):
        etiquetas.append(f"conc:{m.group(1)}pct")
    m = RE_PIEL.search(t)
    if m:
        tipos = ["normal" if w == "normales" else w.rstrip("s") for w in m.group(1).split() if w not in ("a", "y", "e")]
        etiquetas.append("piel:" + "_".join(tipos))
    for m in RE_FRAGANCIA.finditer(t):
        etiquetas.append(f"{m.group(1)}_{m.group(2)}")
    for m in RE_COLOR.finditer(t):
        etiquetas.append(f"color:{m.group(1)}")
    for m in RE_TEXTURA.finditer(t):
        if m.group(1) in ("light", "ligera", "ligero", "rica", "rich"):
            etiquetas.append(f"textura:{m.group(1)}")
    # números sueltos (no medida, no pack, no spf): identifican la línea ('Lotion 2', 'Shot 100', 'Serum 16')
    sin_spf = RE_SPF.sub(" ", t)
    for m in RE_NUMERO_SUELTO.finditer(sin_spf):
        etiquetas.append(f"num:{m.group(1)}")
    return "|".join(sorted(set(etiquetas))) or None


# ----------------------------------------------------------------------------------------------- API de atributos
def extraer_atributos(titulo, gaz, marca_campo=None, presentacion=None, texto_completo=None):
    """Atributos de un anuncio. La marca se busca (1) en el título con el gazetteer, (2) si no está, en la marca que el comercio declara
    en su ficha (`marca_campo`, unificada con el gazetteer), (3) si tampoco, en el comienzo de la descripción. Se anota
    la fuente. La descripción va al final porque nombra otras marcas ('compatible con Cetaphil') y produce falsos positivos."""
    marca, fuente = buscar_marca(normalizar(titulo), gaz), "titulo"
    if marca is None and marca_campo and clave_marca(marca_campo):
        k = clave_marca(marca_campo)
        marca, fuente = gaz.get(k) or str(marca_campo).strip(), "campo"
    if marca is None and texto_completo:
        marca, fuente = buscar_marca(normalizar(texto_completo)[:600], gaz), "descripcion"
    if marca is None:
        fuente = None
    atr = extraer_contenido(titulo, presentacion, texto_completo)
    atr.update(marca=marca, fuente_marca=fuente, variante=extraer_variante(titulo))
    return atr


# =============================================================================================================
# 4.3 / 5  Tesauro, corrección de la consulta, representación vectorial y recuperación (TF-IDF+coseno y BM25)
# =============================================================================================================
import math

import numpy as np
from scipy import sparse
from sklearn.feature_extraction.text import CountVectorizer, TfidfTransformer

# Tesauro pequeño (clase 22, 'tesauros'): variantes de escritura/sinónimos -> forma canónica. Construido mirando los
# términos más frecuentes del corpus y las consultas típicas. Se aplica IGUAL a documentos y consultas.
TESAURO_FRASES = [("protector solar", "fotoprotector"), ("bloqueador solar", "fotoprotector"), ("filtro solar", "fotoprotector"),
                  ("proteccion solar", "fotoprotector"), ("agua micelar", "micelar"), ("contorno de ojos", "contorno ojos")]
TESAURO_PALABRAS = {"champu": "shampoo", "xampu": "shampoo", "bloqueador": "fotoprotector", "protector": "fotoprotector",
                    "suero": "serum", "sueros": "serum", "tab": "tableta", "tabs": "tableta", "tabletas": "tableta",
                    "capsulas": "capsula", "hidratante": "hidratacion", "limpiadora": "limpiador", "jabon": "limpiador",
                    "mascara": "mascarilla", "desmaquillador": "desmaquillante", "desmaquilladora": "desmaquillante",
                    "desmaquilladoras": "desmaquillante", "antiedad": "antiarrugas"}
# 'protector' solo pasa a 'fotoprotector' si le sigue 'solar' (lo resuelve la frase); aquí lo dejamos fuera de las palabras sueltas.
TESAURO_PALABRAS.pop("protector")


def tokenizar_busqueda(texto, stem=True):
    """Pipeline de recuperación: normalizar -> tesauro -> stopwords -> stemming ligero (plurales). Igual para docs y consulta."""
    t = " " + normalizar(texto) + " "
    for a, b in TESAURO_FRASES:
        t = t.replace(f" {a} ", f" {b} ")
    toks = [TESAURO_PALABRAS.get(w, w) for w in t.split()]
    toks = [w for w in toks if w not in STOPWORDS]
    return [stem_ligero(w) for w in toks] if stem else toks


def texto_de_anuncio(titulo, marca=None, presentacion=None, descripcion=None, max_desc=300):
    """Documento = título + marca + presentación + comienzo de la descripción (300 letras: la de Dermatodo llega a miles y
    ahogaría al título; la de Farmatodo suele ser el mismo título)."""
    partes = [titulo or "", marca or "", presentacion or "", quitar_html(descripcion)[:max_desc]]
    return " ".join(p for p in partes if isinstance(p, str) and p.strip())


def _ident(x):                                       # analizador identidad: los documentos ya llegan tokenizados
    return x


# ----------------------------------------------------------------------------------------------- corrección de la consulta
def _es_subsecuencia(corta, larga):
    it = iter(larga)
    return all(c in it for c in corta)


def corregir_consulta(consulta, vocab, protegidas=frozenset()):
    # `vocab`: dict palabra -> frecuencia (use ind["vocab_correccion"]: palabras del corpus antes del tesauro).
    """Corrige errores de digitación comparando cada palabra de la consulta con el vocabulario del corpus.
    Devuelve (consulta_corregida, cambios[(original, corregida)]). Qué NO se corrige:
      - palabras que ya están en el vocabulario del corpus (son válidas) ni marcas (`protegidas`);
      - tokens con dígitos ('400ml', 'x3', 'spf50'): son presentación, no palabras;
      - palabras de menos de 4 letras y stopwords;
    Qué se corrige: palabra desconocida con un candidato a distancia <= 1 (hasta 6 letras) o <= 2 (más de 6) de edición;
    gana la menor distancia; a igual distancia, el candidato que contiene todas las letras escritas; luego el más frecuente. Cada candidato debe empezar por la misma letra
    ('solr' -> 'solar'), lo que evita saltos absurdos y acelera la búsqueda."""
    salida, cambios = [], []
    for w in normalizar(consulta).split():
        nuevo = w
        w_canon = TESAURO_PALABRAS.get(w, w)
        if (any(c.isdigit() for c in w) or len(w) < 4 or w in STOPWORDS or w in protegidas or w in TESAURO_PALABRAS
                or w in vocab or w_canon in vocab or stem_ligero(w) in vocab):
            salida.append(w)
            continue
        mejor = None
        for cand, freq in vocab.items():
            if abs(len(cand) - len(w)) > 2 or cand[0] != w[0] or any(c.isdigit() for c in cand):
                continue
            d = distancia_levenshtein(w, cand)
            # desempate: menor distancia; luego que la palabra escrita sea subsecuencia del candidato (letra omitida, el
            # error más común: 'solr' -> 'solar', no 'solo'); luego el término más frecuente.
            clave = (d, not _es_subsecuencia(w, cand), -freq)
            if d <= (1 if len(w) <= 6 else 2) and (mejor is None or clave < mejor[0]):
                mejor = (clave, cand)
        if mejor:
            nuevo = mejor[1]
            cambios.append((w, nuevo))
        salida.append(nuevo)
    return " ".join(salida), cambios


# ----------------------------------------------------------------------------------------------- representación e índice
def construir_indice(docs, ids, k1=1.2, b=0.75, min_df=1):
    """docs: lista de textos crudos (uno por anuncio); ids: identificador de cada anuncio. Devuelve un dict serializable con
    las dos representaciones: TF-IDF (L2 normalizado, coseno = producto punto) y BM25 (pesos precalculados). Matrices dispersas."""
    tokens = [tokenizar_busqueda(d) for d in docs]
    vocab_correccion = Counter()                          # palabras tal como se escriben (sin tesauro ni stemming): para el corrector
    for d in docs:
        vocab_correccion.update(set(tokenizar(d, stopwords=True, stem=False)))
    cv = CountVectorizer(analyzer=_ident, min_df=min_df)
    conteos = cv.fit_transform(tokens).tocsr().astype(np.float32)          # documentos x vocabulario
    N = conteos.shape[0]
    tfidf = TfidfTransformer(sublinear_tf=True).fit(conteos)               # idf suavizado + tf sublineal + norma L2
    X_tfidf = tfidf.transform(conteos).tocsr()
    df = np.asarray((conteos > 0).sum(axis=0)).ravel()
    idf_bm25 = np.log(1 + (N - df + 0.5) / (df + 0.5)).astype(np.float32)  # idf de BM25 (siempre > 0)
    dl = np.asarray(conteos.sum(axis=1)).ravel()
    avgdl = float(dl.mean())
    X = conteos.tocoo()
    denom = X.data + k1 * (1 - b + b * dl[X.row] / avgdl)
    W = sparse.csr_matrix((X.data * (k1 + 1) / denom * idf_bm25[X.col], (X.row, X.col)), shape=conteos.shape)
    return dict(ids=list(ids), vocab=cv.vocabulary_, tfidf=X_tfidf, bm25=W, idf_bm25=idf_bm25, idf_tfidf=tfidf.idf_.astype(np.float32),
                df=df, k1=k1, b=b, vocab_correccion=dict(vocab_correccion), n_docs=N, doc_len=dl, frecuencia={t: int(df[i]) for t, i in cv.vocabulary_.items()})


def vector_consulta(consulta, ind):
    """Consulta -> (lista de índices de términos del vocabulario, conteos). Los términos fuera del vocabulario se ignoran."""
    c = Counter(w for w in tokenizar_busqueda(consulta) if w in ind["vocab"])
    return [ind["vocab"][w] for w in c], [c[w] for w in c]


def buscar(consulta, ind, estrategia="tfidf", k=10, mascara=None):
    """Devuelve lista de (posición_en_índice, puntaje) ordenada de mayor a menor. `mascara` (bool por documento) aplica los
    filtros del panel lateral antes de ordenar. Estrategias: 'tfidf' (coseno) o 'bm25'. Puntaje 0 = sin coincidencias."""
    cols, cnt = vector_consulta(consulta, ind)
    if not cols:
        return []
    if estrategia == "tfidf":
        q = np.zeros(ind["tfidf"].shape[1], dtype=np.float32)
        q[cols] = np.array(cnt, dtype=np.float32)
        q = (1 + np.log(q[cols])) * ind["idf_tfidf"][cols]                 # mismo esquema que los documentos
        norma = np.linalg.norm(q)
        puntajes = ind["tfidf"][:, cols] @ (q / norma) if norma else np.zeros(ind["n_docs"])
    elif estrategia == "bm25":
        puntajes = ind["bm25"][:, cols] @ np.ones(len(cols), dtype=np.float32)   # consulta binaria: cada término cuenta una vez
    else:
        raise ValueError(f"estrategia desconocida: {estrategia}")
    puntajes = np.asarray(puntajes).ravel()
    if mascara is not None:
        puntajes = np.where(mascara, puntajes, 0.0)
    orden = np.argsort(-puntajes, kind="stable")[:k]
    return [(int(i), float(puntajes[i])) for i in orden if puntajes[i] > 0]

# =============================================================================================================
# 6. Emparejamiento automático entre comercios (similitud textual + reglas de atributos)
# =============================================================================================================
def _variantes_compatibles(v1, v2):
    if not v1 or not v2:
        return True
    s1, s2 = set(v1.split("|")), set(v2.split("|"))
    for prefijo in ("spf:", "conc:", "num:", "color:"):
        e1 = {x for x in s1 if x.startswith(prefijo)}
        e2 = {x for x in s2 if x.startswith(prefijo)}
        if e1 and e2 and e1 != e2:
            return False
    return True


def _mismo_contenido(a, b, tol=0.05):
    if a.get("unidad") != b.get("unidad"):
        return False
    if a.get("n_unidades", 1) != b.get("n_unidades", 1):
        return False
    c1, c2 = a.get("contenido_total"), b.get("contenido_total")
    if c1 is None or c2 is None:
        return True
    return abs(c1 - c2) / max(c1, c2, 1e-6) <= tol


def emparejar_comercios(df_anuncios, ind, umbral_coseno=0.45, exigir_marca=True):
    import pandas as pd

    X = ind["tfidf"]
    n = X.shape[0]
    comercios = df_anuncios["comercio"].to_numpy()
    registros = df_anuncios.to_dict("records")

    pares = []
    bloque = 500
    for i0 in range(0, n, bloque):
        i1 = min(i0 + bloque, n)
        sim = (X[i0:i1] @ X.T).toarray()
        for off in range(i1 - i0):
            i = i0 + off
            js = np.where((np.arange(n) > i) & (comercios != comercios[i]) & (sim[off] >= umbral_coseno))[0]
            if len(js) == 0:
                continue
            a = registros[i]
            for j in js:
                b = registros[j]
                if exigir_marca and a.get("marca") and b.get("marca"):
                    if clave_marca(a["marca"]) != clave_marca(b["marca"]):
                        continue
                if not _mismo_contenido(a, b):
                    continue
                if not _variantes_compatibles(a.get("variante"), b.get("variante")):
                    continue
                pares.append({
                    "id_a": a["id"],
                    "comercio_a": a["comercio"],
                    "titulo_a": a["titulo"],
                    "id_b": b["id"],
                    "comercio_b": b["comercio"],
                    "titulo_b": b["titulo"],
                    "similitud_coseno": round(float(sim[off, j]), 4),
                    "marca": a.get("marca") or b.get("marca"),
                    "contenido_total": a.get("contenido_total") or b.get("contenido_total"),
                    "unidad": a.get("unidad") or b.get("unidad"),
                })

    res = pd.DataFrame(pares)
    if not res.empty:
        res = res.sort_values("similitud_coseno", ascending=False).reset_index(drop=True)
    return res


# =============================================================================================================
# 7. Agrupación temática (tópicos con NMF o clustering con K-Means sobre TF-IDF)
# =============================================================================================================
from sklearn.cluster import KMeans
from sklearn.decomposition import NMF
from sklearn.metrics import silhouette_score


def agrupar_temas_nmf(ind, n_temas=8, n_terminos=8, random_state=42):
    X = ind["tfidf"]
    modelo = NMF(n_components=n_temas, init="nndsvda", random_state=random_state, max_iter=300)
    W = modelo.fit_transform(X)
    H = modelo.components_

    inv_vocab = {idx: term for term, idx in ind["vocab"].items()}
    terminos_por_tema = {}
    for k in range(n_temas):
        top_idx = np.argsort(-H[k])[:n_terminos]
        terminos_por_tema[k] = [inv_vocab[i] for i in top_idx]

    return {
        "modelo": modelo,
        "temas_doc": W.argmax(axis=1),
        "puntaje_doc": W.max(axis=1),
        "terminos_por_tema": terminos_por_tema,
    }


def agrupar_kmeans(ind, n_grupos=8, n_terminos=8, random_state=42):
    X = ind["tfidf"]
    km = KMeans(n_clusters=n_grupos, random_state=random_state, n_init=10)
    etiquetas = km.fit_predict(X)
    sil = silhouette_score(X, etiquetas, metric="cosine") if n_grupos > 1 else None

    inv_vocab = {idx: term for term, idx in ind["vocab"].items()}
    terminos_por_grupo = {}
    for k in range(n_grupos):
        top_idx = np.argsort(-km.cluster_centers_[k])[:n_terminos]
        terminos_por_grupo[k] = [inv_vocab[i] for i in top_idx]

    return {
        "modelo": km,
        "grupos_doc": etiquetas,
        "silhouette_coseno": float(sil) if sil is not None else None,
        "terminos_por_grupo": terminos_por_grupo,
    }
