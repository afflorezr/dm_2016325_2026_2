"""
texto.py
========
Módulo central de procesamiento de lenguaje natural (NLP) para el Taller 4.
Incluye:
  - Fase 1: limpieza, control anti-fuga, plantillas por comercio, abreviaturas,
    normalización, stopwords revisadas, stemming opcional y `documentos_texto`.
  - Fase 2: gazetteer de marcas (`rapidfuzz`), extracción de contenido/unidad/pack/variante,
    `atributos_texto` y generación de `referencia_atributos.csv`.
  - Fase 3: vocabulario con frecuencias, corrección ortográfica (Levenshtein ≤1/≤2)
    y diccionario de sinónimos/abreviaturas del dominio.

Restricción crítica anti-fuga:
  Ninguna función de generación de texto, extracción de atributos ni búsqueda lee
  `ean`, `sku`, `product_id_comercio`, `producto_id`, `comparable`,
  `nombre_estandar`, `marca_estandar`, `contenido_total`, `unidades_por_paquete`,
  ni las tablas `productos` o `comparables_8`.
"""

import csv
import html
import json
import re
import sqlite3
import time
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Set, Tuple

import joblib
import numpy as np
from rapidfuzz import fuzz
from rapidfuzz.distance import Levenshtein
from scipy import sparse
from sklearn.feature_extraction.text import CountVectorizer, TfidfVectorizer

try:
    import snowballstemmer
    _SPANISH_STEMMER = snowballstemmer.stemmer("spanish")
except ImportError:
    _SPANISH_STEMMER = None

from scraper import CATEGORIAS_EQUIVALENTES, check_product_scope

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "comparador_precios.sqlite"
MODELOS_DIR = BASE_DIR / "modelos"

# =====================================================================
# LISTA BLANCA DE FICHA TÉCNICA (CONTROL ANTI-FUGA Y ANTI-RELLENO)
# =====================================================================
# Se excluyen identificadores (ean, EAN, Referencia, SkuData, ProductData,
# Código de Importador, CARACTERÍSTICAS) y campos administrativos/de plantilla
# del comercio (Vendido por, Unidad de Medida, Unidad de Medida PUM Calculado,
# Factor Neto PUM, Factor Escurrido PUM, Ump del Empaque 1 (Out), IVA, Prime,
# Maximum_units_to_sell, Condicion del producto Jumbo, Envio dia siguiente,
# measurement_unit*, unit_multiplier*).
CLAVES_FICHA_PERMITIDAS: Tuple[str, ...] = (
    "Marca",
    "Contenido",
    "Contenido Neto",
    "Fragancia",
    "Aroma",
    "Color",
    "Tipo de Producto",
    "Tipo de producto",
    "Variedad",
    "Número de Piezas",
    "Tipo de Cuidado De Superficies",
    "Tipo de Cuidado De La Ropa",
    "Tipo de Lavaloza",
    "Tipo de Esponja",
    "Tipo de Blanqueador",
    "Tipo de Jabón",
    "Tipo de Cera",
    "Tipo de Cepillo",
    "Tipo",
    "Material",
    "Tono",
    "Capacidad",
    "Capacidad Neta",
    "Tamaño",
    "Presentación",
    "Formato",
    "Envase",
    "Uso",
    "Uso Recomendado",
    "Composición Material",
    "Componentes",
    "Pack-Unitario",
    "Cantidad de Piezas",
    "Ideal Para",
    "Peso del Producto",
    "Fabricante",
)

# =====================================================================
# FRASES DE PLANTILLA POR COMERCIO (DETECTADAS EMPÍRICAMENTE)
# =====================================================================
# 'contenido suministrado a almacenes exito directamente por' aparece en el
# 20.3 % (418/2058) de las descripciones de Éxito y 0.0 % en Olímpica/Jumbo.
# Se añaden variantes de mención comercial para evitar sesgo por tienda.
FRASES_PLANTILLA_COMERCIO: Tuple[str, ...] = (
    "contenido suministrado a almacenes exito directamente por",
    "suministrado a almacenes exito directamente por",
    "contenido suministrado a almacenes exito por",
    "contenido suministrado a almacenes exito",
    "el combo en exito que estabas buscando",
    "los repuestos de mopa en exito que estabas buscando",
    "en exito que estabas buscando",
    "aqui en el exito puedes adquirir",
    "encuentra en el exito",
    "disponible en exito",
    "en nuestras tienda jumbo com",
    "que te trae jumbo",
    "almacenes exito",
    "tiendas jumbo",
    "supertiendas olimpica",
    "tiendasjumbo co",
    "olimpica com",
    "exito com",
    "en el exito",
    "el exito",
)
_RE_PLANTILLAS = re.compile(
    r"\b(?:" + "|".join(re.escape(p) for p in FRASES_PLANTILLA_COMERCIO) + r")\b",
    flags=re.IGNORECASE,
)

# =====================================================================
# EXPANSIÓN DE ABREVIATURAS CONSTRUIDA DESDE EL CORPUS
# =====================================================================
# Pares con '/' detectados en nombres de catálogo (especialmente Olímpica)
ABREVIATURAS_BARRA: Tuple[Tuple[str, str], ...] = (
    ("l/loza", "lavaloza"),
    ("l/plato", "lavaplatos"),
    ("l/vidrio", "limpiavidrios"),
    ("l/piso", "limpiapisos"),
    ("l/tapiceria", "limpia tapiceria"),
    ("q/grasa", "quitagrasa"),
    ("q/mcha", "quitamanchas"),
    ("d/pack", "doypack"),
    ("sc/brite", "scotch brite"),
    ("meg/pack", "megapack"),
    ("p/lavar", "para lavar"),
    ("p/inod", "para inodoro"),
    ("p/alfomb", "para alfombras"),
    ("p/ropa", "para ropa"),
    ("p/alum", "para aluminio"),
    ("deseng/desinf", "desengrasante desinfectante"),
    ("eucalipto/lim", "eucalipto limon"),
    ("pepino/mel", "pepino melon"),
    ("vai/flo", "vainilla floral"),
    ("lavanda/sandia", "lavanda sandia"),
    ("c/u", "cada unidad"),
)

# Abreviaturas de token único (prefijos empíricos de términos frecuentes)
ABREVIATURAS_TOKEN: Dict[str, str] = {
    "liq": "liquido",
    "deterg": "detergente",
    "det": "detergente",
    "desinf": "desinfectante",
    "desin": "desinfectante",
    "limpiad": "limpiador",
    "esponj": "esponjilla",
    "aer": "aerosol",
    "jab": "jabon",
    "citr": "citrico",
    "ultr": "ultra",
    "alt": "alternativa",
    "lavaloz": "lavaloza",
    "deseng": "desengrasante",
    "frut": "frutos",
    "roj": "rojos",
    "domest": "domesticos",
    "antibact": "antibacterial",
    "conc": "concentrado",
    "orig": "original",
    "hoj": "hojas",
    "rept": "repuesto",
    "suav": "suavizante",
    "bicarb": "bicarbonato",
    "canel": "canela",
    "antigras": "antigrasa",
    "multiprop": "multiproposito",
}

ABREVIATURAS_MULTIPALABRA: Tuple[Tuple[str, str], ...] = (
    ("l piso", "limpiapisos"),
    ("l loza", "lavaloza"),
    ("l plato", "lavaplatos"),
    ("l vidrio", "limpiavidrios"),
)

# Variantes compuestas detectadas empíricamente ("A B" <-> "AB" presentes en el corpus)
COMPUESTOS_UNIFICADOS: Tuple[Tuple[str, str], ...] = (
    ("limpia pisos", "limpiapisos"),
    ("limpia piso", "limpiapisos"),
    ("limpia vidrios", "limpiavidrios"),
    ("limpia vidrio", "limpiavidrios"),
    ("lava loza", "lavaloza"),
    ("lava lozas", "lavalozas"),
    ("lava platos", "lavaplatos"),
    ("quita manchas", "quitamanchas"),
    ("quita grasa", "quitagrasa"),
    ("multi usos", "multiusos"),
    ("multi uso", "multiuso"),
    ("multi superficies", "multisuperficies"),
    ("multi proposito", "multiproposito"),
    ("micro fibra", "microfibra"),
    ("micro fibras", "microfibras"),
    ("doy pack", "doypack"),
    ("pre lavado", "prelavado"),
    ("pre planchado", "preplanchado"),
    ("quita motas", "quitamotas"),
    ("quita pelusas", "quitapelusas"),
    ("quita pelusa", "quitapelusa"),
    ("anti adherente", "antiadherente"),
    ("anti grasa", "antigrasa"),
    ("atrapa polvo", "atrapapolvo"),
    ("auto brillante", "autobrillante"),
    ("auto escurrible", "autoescurrible"),
    ("auto limpiante", "autolimpiante"),
    ("bio enzimas", "bioenzimas"),
    ("limpia hornos", "limpiahornos"),
    ("lava manos", "lavamanos"),
    ("super absorbente", "superabsorbente"),
    ("lustra muebles", "lustramuebles"),
    ("arranca grasa", "arrancagrasa"),
    ("cubre rasgunos", "cubrerasgunos"),
)
_RE_COMPUESTOS = re.compile(
    r"\b(" + "|".join(re.escape(src) for src, _ in COMPUESTOS_UNIFICADOS) + r")\b"
)
_MAPA_COMPUESTOS: Dict[str, str] = dict(COMPUESTOS_UNIFICADOS)

# =====================================================================
# STOPWORDS REVISADAS DEL DOMINIO
# =====================================================================
STOPWORDS_CONSERVADAS: Set[str] = {
    "sin", "con", "para", "libre", "extra", "anti", "doble", "triple", "no"
}

STOPWORDS_REVISADAS: Set[str] = {
    "el", "la", "los", "las", "un", "una", "unos", "unas",
    "de", "del", "al", "a", "en", "y", "o", "u", "e",
    "que", "es", "son", "se", "su", "sus", "por", "como",
    "pero", "si", "ya", "lo", "le", "les", "me", "te", "nos",
    "este", "esta", "estos", "estas", "ese", "esa", "esos", "esas",
    "aquel", "aquella", "ser", "estar", "tener", "hacer",
    "muy", "mas", "tambien", "ademas", "entre", "sobre",
    "hasta", "desde", "hacia", "segun", "donde", "cuando",
    "cual", "quien", "cada", "todo", "toda", "todos", "todas",
    "otro", "otra", "otros", "otras", "mismo", "misma",
    "tu", "mi", "nuestro", "nuestra", "nuestros", "nuestras",
    "puede", "pueden", "solo", "asi",
} - STOPWORDS_CONSERVADAS

# =====================================================================
# ALCANCE: EXCEPCIONES Y EXCLUSIONES MANUALES DOCUMENTADAS
# =====================================================================
EXCEPCIONES_EN_ALCANCE_IDS: Dict[int, str] = {
    2592: "Espuma limpiadora BINNER (mal clasificada en Suavizantes)",
    1141: "Blanqueador Ultralimp Limón 4 Lt (subcategoría Marcas Propias)",
    1: "Bolsa Compostable (mal clasificada en Papeles Desechables)",
    43: "Detergente en Polvo Ariel (mal clasificado en Papeles Desechables)",
    169: "Paño reutilizable Ultralimp (mal clasificado en Papeles Desechables)",
    444: "Paño reutilizable Ultralimp color (mal clasificado en Papeles Desechables)",
    761: "Paño reutilizable Ultralimp blanco (mal clasificado en Papeles Desechables)",
    2669: "Paños Scotch Brite microfibra (mal clasificados en Servilletas)",
    2803: "Paño de esponja Task (mal clasificado en Servilletas)",
    2815: "Paños Task microfibra (mal clasificados en Servilletas)",
    2935: "Trapero Giratorio Mágico (mal clasificado en Suavizantes)",
    2337: "Detergente líquido Vel Rosita con suavizante (es detergente, no suavizante)",
    2879: "Detergente líquido Vel Rosita con suavizante (es detergente, no suavizante)",
    9227: "Detergente y Suavizante Ariel (es detergente)",
    9252: "Detergente Ariel Suavizante (es detergente)",
    9253: "Detergente Ariel Suavizante (es detergente)",
}

EXCLUSIONES_MANUALES: Dict[int, str] = {
    87: "Revisión manual: Suavizante Suavitel (abreviatura 'Suav' en Cuidado de la Ropa)",
    8762: "Revisión manual: Suavizante en perlas Suavitel (fuera de delimitación)",
    8847: "Revisión manual: Suavizante en perlas Suavitel (fuera de delimitación)",
    9059: "Revisión manual: Spray antiarrugas Suavitel (suavizante fuera de delimitación)",
    10516: "Revisión manual: Toalla de cocina desechable Scott (mal clasificada en Lavalozas)",
    10629: "Revisión manual: Servilletas desechables (mal clasificadas en Lavalozas)",
    10653: "Revisión manual: Servilletas desechables (mal clasificadas en Lavalozas)",
    1137: "Revisión manual: Shampoo capilar Dove (higiene personal, mal clasificado en Ropa)",
    6954: "Revisión manual: Cepillo de dientes para niños (higiene personal)",
    7099: "Revisión manual: Manguera de agua 30M (jardinería/ferretería)",
    7100: "Revisión manual: Manguera de agua 30M (jardinería/ferretería)",
    7289: "Revisión manual: Manguera expandible y cepillo autolavado (ferretería/autos)",
    7318: "Revisión manual: Manguera estándar (jardinería/ferretería)",
}

_MAPA_COMERCIO_SLUG: Dict[str, str] = {
    "Olímpica": "Olimpica",
    "Jumbo": "Jumbo",
    "Éxito": "Exito",
}

_UNIDADES_CONTENIDO = r"ml|l|lt|lts|cc|g|gr|kg|oz|mg"
_UNIDADES_UNIR = (
    r"ml|l|lt|lts|cc|g|gr|kg|oz|mg|"
    r"und|unds|un|unidades|unidad|"
    r"rollo|rollos|hojas|hoj|piezas|pzas|pastillas|tabletas|bolsas|cm|mm|m"
)
_RE_DIMENSION = re.compile(
    r"\b(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)\s*(cm|mm|m)\b",
    flags=re.IGNORECASE,
)
_RE_X_CONTENIDO = re.compile(
    rf"(?<![\da-z])x\s*(\d+(?:\.\d+)?)\s*({_UNIDADES_CONTENIDO})\b",
    flags=re.IGNORECASE,
)
_RE_NUM_UNIDAD = re.compile(
    rf"\b(\d+(?:\.\d+)?)\s+({_UNIDADES_UNIR})\b",
    flags=re.IGNORECASE,
)
_RE_PACK_X_NUM = re.compile(r"\bx\s+(\d+)\b", flags=re.IGNORECASE)
_RE_MULT_NUMS = re.compile(r"\b(\d+)\s*[x×]\s*(\d+(?:\.\d+)?)\b", flags=re.IGNORECASE)
_RE_MILES = re.compile(r"(?<!\d)(\d{1,3}(?:\.\d{3})+)(?!\d|[.,]\d)")
_RE_DECIMAL_COMA = re.compile(r"(\d),(\d)")
_RE_CODIGO_ETIQUETADO = re.compile(
    r"\b(?:ean|sku|invima|registro\s*sanitario|codigo\s*(?:de\s*barras)?)\s*[:#.\-]?\s*[\w\-]+\b",
    flags=re.IGNORECASE,
)
_RE_DIGITOS_LARGOS = re.compile(r"\b\d{8,14}\b")
_RE_STYLE_SCRIPT = re.compile(r"<(style|script)\b[^>]*>.*?</\1>", flags=re.IGNORECASE | re.DOTALL)
_RE_HTML_TAG = re.compile(r"<[^>]+>")
_RE_PA_NUMERAL = re.compile(r"\bpa#o(s?)\b", flags=re.IGNORECASE)
_RE_NO_ALNUM_PUNTO = re.compile(r"(?<!\d)\.|\.(?!\d)|[^\w\s.]")

# =====================================================================
# FASE 1: FUNCIONES DEL PIPELINE DE LIMPIEZA Y NORMALIZACIÓN
# =====================================================================

def quitar_html(texto: Optional[str]) -> str:
    """Decodifica entidades HTML, elimina bloques style/script y etiquetas HTML."""
    if not texto:
        return ""
    s = html.unescape(str(texto))
    s = _RE_STYLE_SCRIPT.sub(" ", s)
    s = _RE_HTML_TAG.sub(" ", s)
    return re.sub(r"\s+", " ", s).strip()


def limpiar_codigos_identificacion(texto: str) -> str:
    """Elimina códigos EAN, SKU, INVIMA y secuencias numéricas largas (>=8 dígitos)."""
    if not texto:
        return ""
    s = _RE_CODIGO_ETIQUETADO.sub(" ", texto)
    s = _RE_DIGITOS_LARGOS.sub(" ", s)
    return re.sub(r"\s+", " ", s).strip()


def quitar_tildes_y_unicode(texto: str) -> str:
    """Aplica NFKD, elimina tildes/diacríticos y caracteres no ASCII (emojis/símbolos)."""
    if not texto:
        return ""
    s = _RE_PA_NUMERAL.sub(lambda m: f"pano{m.group(1)}", texto)
    s = unicodedata.normalize("NFKD", s)
    s = "".join(ch for ch in s if unicodedata.category(ch) != "Mn")
    s = s.encode("ascii", "ignore").decode("ascii")
    return re.sub(r"\s+", " ", s).strip()


def a_minusculas(texto: str) -> str:
    """Convierte el texto a minúsculas."""
    return (texto or "").lower()


def expandir_abreviaturas_barra(texto: str) -> str:
    """Expande abreviaturas con '/' antes de limpiar puntuación."""
    if not texto:
        return ""
    s = texto
    for abr, exp in ABREVIATURAS_BARRA:
        s = re.sub(rf"(?<!\w){re.escape(abr)}(?!\w)", exp, s, flags=re.IGNORECASE)
    return s


def normalizar_numeros_y_unidades(texto: str) -> str:
    """
    Normaliza formatos numéricos colombianos ('1.000' -> '1000', '1,5 l' -> '1.5 l'),
    mantiene dimensiones unidas ('51x 75 cm' -> '51x75cm'), quita el prefijo 'x' en
    contenidos ('x1.5l' -> '1.5l', 'x 2l' -> '2l') y une número con unidad.
    """
    if not texto:
        return ""
    s = _RE_MILES.sub(lambda m: m.group(1).replace(".", ""), texto)
    s = _RE_DECIMAL_COMA.sub(r"\1.\2", s)
    s = _RE_DIMENSION.sub(lambda m: f"{m.group(1)}x{m.group(2)}{m.group(3).lower()}", s)
    s = _RE_X_CONTENIDO.sub(r"\1\2", s)
    s = _RE_MULT_NUMS.sub(r"\1x \2", s)
    s = _RE_PACK_X_NUM.sub(r"x\1", s)
    s = _RE_NUM_UNIDAD.sub(r"\1\2", s)
    return re.sub(r"\s+", " ", s).strip()


def limpiar_puntuacion(texto: str) -> str:
    """Elimina signos de puntuación preservando puntos decimales dentro de números."""
    if not texto:
        return ""
    s = _RE_NO_ALNUM_PUNTO.sub(" ", texto)
    s = s.replace("_", " ")
    return re.sub(r"\s+", " ", s).strip()


def limpiar_plantillas_comercio(texto: str) -> str:
    """Elimina frases de plantilla propias de un comercio para evitar sesgo."""
    if not texto:
        return ""
    s = _RE_PLANTILLAS.sub(" ", texto)
    return re.sub(r"\s+", " ", s).strip()


def expandir_abreviaturas(texto: str) -> str:
    """Expande abreviaturas de catálogo (p. ej. 'l piso' -> 'limpia pisos', 'deterg' -> 'detergente')."""
    if not texto:
        return ""
    s = texto
    for abr, exp in ABREVIATURAS_MULTIPALABRA:
        s = re.sub(rf"\b{re.escape(abr)}\b", exp, s)
    toks = [ABREVIATURAS_TOKEN.get(t, t) for t in s.split()]
    return " ".join(toks)


def unificar_compuestos(texto: str) -> str:
    """Unifica variantes compuestas empíricas del dominio (ej. 'limpia pisos' -> 'limpiapisos')."""
    if not texto:
        return ""
    return _RE_COMPUESTOS.sub(lambda m: _MAPA_COMPUESTOS[m.group(1)], texto)


def normalizar(texto: Optional[str], expandir_abrev: bool = True) -> str:
    """
    Ejecuta la normalización base completa (sin eliminar stopwords ni stemming):
    HTML -> códigos -> NFKD/tildes -> minúsculas -> abreviaturas con '/' ->
    números y unidades -> puntuación -> plantillas de comercio -> abreviaturas -> compuestos.
    """
    if not texto:
        return ""
    s = quitar_html(texto)
    s = limpiar_codigos_identificacion(s)
    s = quitar_tildes_y_unicode(s)
    s = a_minusculas(s)
    s = expandir_abreviaturas_barra(s)
    s = normalizar_numeros_y_unidades(s)
    s = limpiar_puntuacion(s)
    s = limpiar_plantillas_comercio(s)
    if expandir_abrev:
        s = expandir_abreviaturas(s)
        s = unificar_compuestos(s)
    return s


def tokenizar(texto: str) -> List[str]:
    """Divide texto normalizado en lista de tokens."""
    if not texto:
        return []
    return [tok for tok in texto.split() if tok]


def filtrar_stopwords(tokens: List[str]) -> List[str]:
    """Filtra stopwords revisadas conservando modificadores clave de producto."""
    return [
        t for t in tokens
        if t not in STOPWORDS_REVISADAS and (len(t) > 1 or t in {"l", "g", "u", "m"})
    ]


def aplicar_stemming(tokens: List[str]) -> List[str]:
    """Aplica Snowball Stemmer en español, preservando tokens alfanuméricos de medida."""
    if _SPANISH_STEMMER is None:
        return list(tokens)
    salida = []
    for tok in tokens:
        if any(c.isdigit() for c in tok):
            salida.append(tok)
        else:
            salida.append(_SPANISH_STEMMER.stemWord(tok))
    return salida


def procesar_texto(
    texto: Optional[str],
    eliminar_stopwords: bool = True,
    usar_stemming: bool = False,
) -> str:
    """Aplica el pipeline completo de texto y retorna la cadena procesada."""
    s = normalizar(texto)
    toks = tokenizar(s)
    if eliminar_stopwords:
        toks = filtrar_stopwords(toks)
    if usar_stemming:
        toks = aplicar_stemming(toks)
    return " ".join(toks)


# =====================================================================
# EXTRACCIÓN DE CAMPOS Y CONTROL DE ALCANCE
# =====================================================================

def extraer_ficha_permitida(ficha_json: Optional[str]) -> str:
    """
    Extrae únicamente las claves permitidas en CLAVES_FICHA_PERMITIDAS
    desde `ficha_tecnica_original`. Nunca lee EAN, Referencia, SkuData ni ProductData.
    """
    if not ficha_json:
        return ""
    try:
        data = json.loads(ficha_json)
    except Exception:
        return ""
    if not isinstance(data, dict):
        return ""

    partes: List[str] = []
    for clave in CLAVES_FICHA_PERMITIDAS:
        if clave not in data:
            continue
        val = data[clave]
        if val is None or isinstance(val, dict):
            continue
        if isinstance(val, list):
            val_txt = " ".join(str(x) for x in val if x is not None and not isinstance(x, dict))
        else:
            val_txt = str(val)
        limpio = quitar_html(val_txt)
        if limpio and limpio.lower() not in {"no aplica", "n/a", "none", "null"}:
            partes.append(limpio)
    return " ".join(partes)


def _normalizar_marca_base(marca: Optional[str]) -> str:
    s = a_minusculas(quitar_tildes_y_unicode(marca or ""))
    s = re.sub(r"[^\w\s]", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def _componer_crudo_corto(nombre: str, marca: str, contenido_orig: str) -> str:
    """Combina nombre, marca (normalizando 'EXITO MARCA PROPIA') y contenido sin duplicar."""
    partes = [nombre.strip()]
    m_clean = _normalizar_marca_base(marca)
    if m_clean == "exito marca propia":
        marca_usar = "exito"
    elif m_clean in {"generico", "sin marca", "na", "n a", "sm"}:
        marca_usar = ""
    else:
        marca_usar = marca.strip()
    if marca_usar:
        partes.append(marca_usar)
    if contenido_orig.strip() and contenido_orig.strip().lower() != nombre.strip().lower():
        partes.append(contenido_orig.strip())
    return " ".join(p for p in partes if p)


def construir_textos_anuncio(row: Dict[str, Any]) -> Dict[str, Any]:
    """
    Construye `texto_corto` y `texto_largo` para un anuncio sin acceder a
    campos derivados ni identificadores de fuga.
    """
    nombre = row.get("nombre_original") or ""
    marca = row.get("marca_original") or ""
    contenido_orig = row.get("contenido_texto_original") or ""
    desc_raw = row.get("descripcion_original") or ""
    ficha_raw = row.get("ficha_tecnica_original") or ""

    desc_limpia = quitar_html(desc_raw)
    ficha_limpia = extraer_ficha_permitida(ficha_raw)

    crudo_corto = _componer_crudo_corto(nombre, marca, contenido_orig)
    crudo_largo = " ".join(p for p in (crudo_corto, ficha_limpia, desc_limpia) if p)

    texto_corto = procesar_texto(crudo_corto, eliminar_stopwords=True, usar_stemming=False)
    texto_largo = procesar_texto(crudo_largo, eliminar_stopwords=True, usar_stemming=False)
    n_tokens = len(tokenizar(texto_largo))
    tiene_descripcion = 1 if desc_limpia.strip() else 0

    return {
        "texto_corto": texto_corto,
        "texto_largo": texto_largo,
        "n_tokens": n_tokens,
        "tiene_descripcion": tiene_descripcion,
    }


def _normalizar_simple(texto: str) -> str:
    return quitar_tildes_y_unicode(texto or "").lower().strip()


def clasificar_alcance(
    anuncio_id: int,
    comercio: str,
    nombre_original: str,
    categoria_original: Optional[str],
) -> Tuple[int, Optional[str]]:
    """
    Determina si un anuncio pertenece al alcance de la categoría reutilizando
    `check_product_scope` y `CATEGORIAS_EQUIVALENTES` importados desde `scraper.py`,
    más excepciones documentadas y exclusiones por revisión manual.
    """
    if anuncio_id in EXCLUSIONES_MANUALES:
        return 0, EXCLUSIONES_MANUALES[anuncio_id]
    if anuncio_id in EXCEPCIONES_EN_ALCANCE_IDS:
        return 1, None

    cat = categoria_original or ""
    segmentos = [s for s in cat.strip("/").split("/") if s]
    subcat = segmentos[-1] if segmentos else ""
    subcat_norm = _normalizar_simple(subcat)

    slug = _MAPA_COMERCIO_SLUG.get(comercio)
    if slug and slug in CATEGORIAS_EQUIVALENTES:
        for exc in CATEGORIAS_EQUIVALENTES[slug]["excluidas"]:
            if _normalizar_simple(exc["nombre"]) == subcat_norm:
                return 0, f"Subcategoría excluida ({subcat}): {exc['motivo']}"

    if "granos" in subcat_norm or "/despensa/" in _normalizar_simple(cat):
        return 0, f"Subcategoría fuera de la categoría Aseo del Hogar ({subcat})"

    subcat_segura = "" if "ambientadores e insecticidas" in subcat_norm else subcat
    es_valido, motivo = check_product_scope(nombre_original or "", subcat_segura, "")

    if not es_valido:
        nom_norm = _normalizar_simple(nombre_original or "")
        if motivo and "Carbón" in motivo and any(
            w in nom_norm for w in ("bicarbonato", "percarbonato", "carbono", "axion carbon")
        ):
            return 1, None
        return 0, motivo

    return 1, None


def crear_tabla_documentos_texto(conn: sqlite3.Connection) -> None:
    """Crea la tabla `documentos_texto` si no existe."""
    conn.execute("""
        CREATE TABLE IF NOT EXISTS documentos_texto (
            anuncio_id INTEGER PRIMARY KEY,
            texto_corto TEXT NOT NULL,
            texto_largo TEXT NOT NULL,
            n_tokens INTEGER NOT NULL,
            tiene_descripcion INTEGER NOT NULL,
            en_alcance INTEGER NOT NULL,
            motivo_fuera_alcance TEXT,
            FOREIGN KEY (anuncio_id) REFERENCES anuncios(anuncio_id)
        );
    """)
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_docs_en_alcance ON documentos_texto(en_alcance);"
    )


def construir_documentos_texto(db_path: Path = DB_PATH) -> Dict[str, Any]:
    """Puebla de forma idempotente `documentos_texto` para los 6.919 anuncios."""
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        crear_tabla_documentos_texto(conn)
        filas = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original,
                   a.marca_original, a.contenido_texto_original,
                   a.categoria_original, a.descripcion_original,
                   a.ficha_tecnica_original
            FROM anuncios a
            JOIN comercios c ON c.comercio_id = a.comercio_id
            ORDER BY a.anuncio_id
        """).fetchall()

        registros = []
        en_alcance_cnt = 0
        fuera_alcance_cnt = 0

        for r in filas:
            row_dict = dict(r)
            textos = construir_textos_anuncio(row_dict)
            en_alcance, motivo = clasificar_alcance(
                anuncio_id=row_dict["anuncio_id"],
                comercio=row_dict["comercio"],
                nombre_original=row_dict["nombre_original"] or "",
                categoria_original=row_dict["categoria_original"],
            )
            if en_alcance == 1:
                en_alcance_cnt += 1
            else:
                fuera_alcance_cnt += 1
            registros.append((
                row_dict["anuncio_id"],
                textos["texto_corto"],
                textos["texto_largo"],
                textos["n_tokens"],
                textos["tiene_descripcion"],
                en_alcance,
                motivo,
            ))

        conn.execute("DELETE FROM documentos_texto;")
        conn.executemany("""
            INSERT INTO documentos_texto (
                anuncio_id, texto_corto, texto_largo, n_tokens,
                tiene_descripcion, en_alcance, motivo_fuera_alcance
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
        """, registros)
        conn.commit()
        return {
            "total": len(registros),
            "en_alcance": en_alcance_cnt,
            "fuera_alcance": fuera_alcance_cnt,
        }
    finally:
        conn.close()


def analizar_vocabulario_paso_a_paso(
    db_path: Path = DB_PATH,
    solo_en_alcance: bool = True,
) -> List[Dict[str, Any]]:
    """Calcula el tamaño del vocabulario y tokens después de cada etapa del pipeline."""
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        where_sql = "WHERE d.en_alcance = 1" if solo_en_alcance else ""
        filas = conn.execute(f"""
            SELECT a.nombre_original, a.marca_original, a.contenido_texto_original,
                   a.descripcion_original, a.ficha_tecnica_original
            FROM anuncios a
            JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            {where_sql}
        """).fetchall()
    finally:
        conn.close()

    crudos: List[str] = []
    for r in filas:
        ficha = extraer_ficha_permitida(r["ficha_tecnica_original"])
        corto = _componer_crudo_corto(
            r["nombre_original"] or "",
            r["marca_original"] or "",
            r["contenido_texto_original"] or "",
        )
        crudos.append(" ".join(p for p in (corto, ficha, r["descripcion_original"] or "") if p))

    def _stats(paso: str, lista_toks: List[List[str]]) -> Dict[str, Any]:
        vocab = set()
        total_toks = 0
        for toks in lista_toks:
            vocab.update(toks)
            total_toks += len(toks)
        return {"paso": paso, "vocabulario": len(vocab), "tokens_totales": total_toks}

    etapa_0 = [t.split() for t in crudos]
    s1 = [quitar_html(t) for t in crudos]
    etapa_1 = [t.split() for t in s1]
    s2 = [limpiar_codigos_identificacion(t) for t in s1]
    etapa_2 = [t.split() for t in s2]
    s3 = [expandir_abreviaturas_barra(a_minusculas(quitar_tildes_y_unicode(t))) for t in s2]
    etapa_3 = [t.split() for t in s3]
    s4 = [normalizar_numeros_y_unidades(t) for t in s3]
    etapa_4 = [t.split() for t in s4]
    s5 = [limpiar_puntuacion(t) for t in s4]
    etapa_5 = [tokenizar(t) for t in s5]
    s6 = [unificar_compuestos(expandir_abreviaturas(limpiar_plantillas_comercio(t))) for t in s5]
    etapa_6 = [tokenizar(t) for t in s6]
    etapa_7 = [filtrar_stopwords(toks) for toks in etapa_6]
    etapa_8 = [aplicar_stemming(toks) for toks in etapa_7]

    return [
        _stats("0. Texto crudo (split)", etapa_0),
        _stats("1. Quitar HTML y entidades", etapa_1),
        _stats("2. Limpiar códigos (EAN/SKU/INVIMA)", etapa_2),
        _stats("3. NFKD + minúsculas + abrev. '/'", etapa_3),
        _stats("4. Normalizar números, dimensiones y unidades", etapa_4),
        _stats("5. Limpiar puntuación", etapa_5),
        _stats("6. Eliminar plantillas + expandir abreviaturas", etapa_6),
        _stats("7. Stopwords revisadas (sin stemming)", etapa_7),
        _stats("8. Stemming Snowball español (comparación)", etapa_8),
    ]


# =====================================================================
# FASE 2: GAZETTEER DE MARCAS Y EXTRACCIÓN DE ATRIBUTOS CON REGLAS
# =====================================================================

_MARCAS_NOISE = {"generico", "sin marca", "na", "n a", "sm", ""}
_MARCAS_ALIAS_MANUALES: Dict[str, str] = {
    "exito marca propia": "exito",
    "t l d todos los dias": "todos los dias",
    "tld todos los dias": "todos los dias",
    "mr musculo": "mr musculo",
    "l oreal": "loreal",
    "rindex 10": "rindex",
    "little tress": "little trees",
    "perduoutletcom": "perduoutlet",
}
# Marcas cortas o palabras comunes en español que no deben extraerse por azar dentro
# de una frase genérica salvo coincidencia como token de marca explícito.
_MARCAS_AMBIGUAS: Set[str] = {
    "as", "mas", "extra", "ultra", "sol", "oro", "uno", "dos", "san",
    "universal", "natural", "superior", "original", "libre", "color",
    "blanco", "negro", "verde", "azul", "agua", "aire", "vida", "hogar",
    "casa", "limpia", "limpio", "fresco", "total", "max", "power",
    "top", "eco", "bio", "pro", "plus", "smart", "care", "soft", "clean",
    "fresh", "gold", "star", "alfa", "delta", "mega", "super", "multiuso",
    "diana",
}


def construir_gazetteer_marcas(
    db_path: Path = DB_PATH,
    umbral: float = 90.0,
) -> Dict[str, Any]:
    """
    Construye un gazetteer canónico de marcas alimentado desde `marca_original`
    (sin leer `marca_estandar`), unificando variantes con `rapidfuzz.fuzz.ratio >= umbral`.

    Retorna diccionario con:
      - `mapa_variante_a_canonica`: dict variante_normalizada -> marca_canonica
      - `canonicas`: lista de marcas canónicas ordenadas por longitud descendente
      - `fusiones`: lista de fusiones aceptadas (con puntaje)
      - `candidatas_rechazadas`: pares en [80, umbral) para análisis de umbral
    """
    conn = sqlite3.connect(db_path)
    try:
        filas = conn.execute("""
            SELECT a.marca_original
            FROM anuncios a
            LEFT JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            WHERE a.marca_original IS NOT NULL AND (d.en_alcance IS NULL OR d.en_alcance = 1)
        """).fetchall()
    finally:
        conn.close()

    conteo: Counter = Counter()
    ejemplos_raw: Dict[str, Set[str]] = defaultdict(set)
    for (m_raw,) in filas:
        m_norm = _normalizar_marca_base(m_raw)
        m_norm = _MARCAS_ALIAS_MANUALES.get(m_norm, m_norm)
        if m_norm in _MARCAS_NOISE:
            continue
        conteo[m_norm] += 1
        ejemplos_raw[m_norm].add(m_raw.strip())

    marcas_unicas = sorted(conteo.keys())
    padre = {m: m for m in marcas_unicas}

    def find(x: str) -> str:
        while padre[x] != x:
            padre[x] = padre[padre[x]]
            x = padre[x]
        return x

    def union(a: str, b: str) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            padre[rb] = ra

    fusiones: List[Dict[str, Any]] = []
    candidatas_rechazadas: List[Dict[str, Any]] = []

    for i, m1 in enumerate(marcas_unicas):
        for m2 in marcas_unicas[i + 1:]:
            if len(m1) < 4 or len(m2) < 4:
                continue
            sc = round(fuzz.ratio(m1, m2), 2)
            if sc >= umbral:
                union(m1, m2)
                fusiones.append({
                    "marca_a": m1,
                    "marca_b": m2,
                    "puntaje": sc,
                    "freq_a": conteo[m1],
                    "freq_b": conteo[m2],
                })
            elif sc >= 80.0:
                candidatas_rechazadas.append({
                    "marca_a": m1,
                    "marca_b": m2,
                    "puntaje": sc,
                    "freq_a": conteo[m1],
                    "freq_b": conteo[m2],
                })

    grupos: Dict[str, List[str]] = defaultdict(list)
    for m in marcas_unicas:
        grupos[find(m)].append(m)

    mapa_variante_a_canonica: Dict[str, str] = {}
    for _, miembros in grupos.items():
        canon = max(miembros, key=lambda x: (conteo[x], len(x)))
        for m in miembros:
            mapa_variante_a_canonica[m] = canon

    for alias, destino in _MARCAS_ALIAS_MANUALES.items():
        if destino in mapa_variante_a_canonica:
            mapa_variante_a_canonica[alias] = mapa_variante_a_canonica[destino]
        else:
            mapa_variante_a_canonica[alias] = destino

    # Añadir registro explícito de fusiones manuales/ortográficas
    fusiones.sort(key=lambda x: (-x["puntaje"], -(x["freq_a"] + x["freq_b"])))
    candidatas_rechazadas.sort(key=lambda x: (-x["puntaje"], -(x["freq_a"] + x["freq_b"])))

    canonicas = sorted(set(mapa_variante_a_canonica.values()), key=lambda x: (-len(x), x))
    return {
        "umbral": umbral,
        "mapa_variante_a_canonica": mapa_variante_a_canonica,
        "canonicas": canonicas,
        "frecuencias": dict(conteo),
        "fusiones": fusiones,
        "candidatas_rechazadas": candidatas_rechazadas,
    }


def _compilar_patron_gazetteer(gazetteer: Dict[str, Any]) -> Tuple[re.Pattern, Dict[str, str]]:
    variantes = sorted(gazetteer["mapa_variante_a_canonica"].keys(), key=lambda x: (-len(x), x))
    variantes_no_ambig = [v for v in variantes if v not in _MARCAS_AMBIGUAS and len(v) >= 2]
    patron = re.compile(r"\b(" + "|".join(re.escape(v) for v in variantes_no_ambig) + r")\b")
    return patron, gazetteer["mapa_variante_a_canonica"]


def extraer_marca(
    texto_corto: str,
    gazetteer: Dict[str, Any],
    patron_compilado: Optional[Tuple[re.Pattern, Dict[str, str]]] = None,
    marca_original_hint: Optional[str] = None,
) -> Optional[str]:
    """
    Extrae la marca canónica desde `texto_corto` usando el gazetteer.
    Si la marca es una palabra corta/ambigua (ej. 'as', 'mas', 'sol'), solo se
    acepta si coincide con el sufijo de marca o `marca_original_hint` explícito.
    """
    if not texto_corto:
        return None
    txt = normalizar(texto_corto, expandir_abrev=False)
    mapa = gazetteer["mapa_variante_a_canonica"]

    if patron_compilado is not None:
        pat, _ = patron_compilado
    else:
        pat, _ = _compilar_patron_gazetteer(gazetteer)

    m = pat.search(txt)
    if m:
        return mapa.get(m.group(1), m.group(1))

    # Respaldo controlado para marcas cortas/ambiguas presentes explícitamente en el texto
    if marca_original_hint:
        m_norm = _normalizar_marca_base(marca_original_hint)
        m_norm = _MARCAS_ALIAS_MANUALES.get(m_norm, m_norm)
        if m_norm in mapa and re.search(rf"\b{re.escape(m_norm)}\b", txt):
            return mapa[m_norm]
    return None


# =====================================================================
# FASE 2: EXTRACCIÓN DE CONTENIDO, UNIDAD, PACKS Y VARIANTE
# =====================================================================

_MAPA_UNIDAD_NORMALIZADA: Dict[str, Tuple[str, float]] = {
    "ml": ("mL", 1.0),
    "cc": ("mL", 1.0),
    "l": ("mL", 1000.0),
    "lt": ("mL", 1000.0),
    "lts": ("mL", 1000.0),
    "litro": ("mL", 1000.0),
    "litros": ("mL", 1000.0),
    "oz": ("mL", 29.5735),
    "g": ("g", 1.0),
    "gr": ("g", 1.0),
    "gramo": ("g", 1.0),
    "gramos": ("g", 1.0),
    "kg": ("g", 1000.0),
    "kilo": ("g", 1000.0),
    "kilos": ("g", 1000.0),
    "mg": ("g", 0.001),
    "und": ("unidad", 1.0),
    "unds": ("unidad", 1.0),
    "un": ("unidad", 1.0),
    "u": ("unidad", 1.0),
    "unidad": ("unidad", 1.0),
    "unidades": ("unidad", 1.0),
    "rollo": ("unidad", 1.0),
    "rollos": ("unidad", 1.0),
    "tableta": ("unidad", 1.0),
    "tabletas": ("unidad", 1.0),
    "pastilla": ("unidad", 1.0),
    "pastillas": ("unidad", 1.0),
    "pieza": ("unidad", 1.0),
    "piezas": ("unidad", 1.0),
    "pza": ("unidad", 1.0),
    "pzas": ("unidad", 1.0),
    "bolsa": ("unidad", 1.0),
    "bolsas": ("unidad", 1.0),
    "pano": ("unidad", 1.0),
    "panos": ("unidad", 1.0),
    "hoja": ("unidad", 1.0),
    "hojas": ("unidad", 1.0),
}

_U_MASS_VOL = r"ml|cc|lt|lts|litro|litros|l|gr|gramos|gramo|kg|kilos|kilo|mg|g|oz"
_U_COUNT = (
    r"unds|und|unidades|unidad|un|u|rollos|rollo|tabletas|tableta|"
    r"pastillas|pastilla|piezas|pieza|pzas|pza|bolsas|bolsa|panos|pano|hojas|hoja"
)
_RE_CLEAN_DIMS = re.compile(r"\b\d+(?:\.\d+)?\s*[x×]\s*\d+(?:\.\d+)?\s*(?:cm|mm|m)\b", re.I)

# Reglas ordenadas de más específica (packs con contenido) a más general
_RE_PACK_DE = re.compile(
    rf"\b(?:pack|paquete|caja|combo|set)?\s*(?:x\s*)?(\d+)\s*"
    rf"(?:unds|und|unidades|unidad|un|pzas|piezas|rollos|bolsas)?\s*"
    rf"(?:de|x)\s*(\d+(?:\.\d+)?)\s*({_U_MASS_VOL})\b",
    flags=re.IGNORECASE,
)
_RE_CONT_X_PACK = re.compile(
    rf"\b(\d+(?:\.\d+)?)\s*({_U_MASS_VOL})\s*[x×]\s*(\d+)\s*(?:unds|und|unidades|unidad|un)?\b",
    flags=re.IGNORECASE,
)
_RE_N_X_CONT = re.compile(
    rf"\b(\d+)\s*[x×]\s*(\d+(?:\.\d+)?)\s*({_U_MASS_VOL})\b",
    flags=re.IGNORECASE,
)
_RE_SIMPLE_MV = re.compile(
    rf"(?<![\da-z])(?:x\s*)?(\d+(?:\.\d+)?)\s*({_U_MASS_VOL})\b",
    flags=re.IGNORECASE,
)
_RE_PACK_SOLO_COUNT = re.compile(
    rf"\b(?:pack\s*)?(?:x\s*)?(\d+)\s*({_U_COUNT})\b",
    flags=re.IGNORECASE,
)
_RE_PACK_SIN_UNIDAD = re.compile(
    rf"\b(?:pack\s*x\s*|x)(\d+)(?!\.\d|\s*(?:{_U_MASS_VOL})\b)\b",
    flags=re.IGNORECASE,
)


def _convertir_a_base(valor: float, unidad_raw: str) -> Tuple[float, str]:
    u_base, factor = _MAPA_UNIDAD_NORMALIZADA[unidad_raw.lower()]
    return round(valor * factor, 2), u_base


def extraer_contenido_unidad(
    texto: Optional[str],
    texto_respaldo: Optional[str] = None,
) -> Tuple[Optional[float], Optional[str], int, Optional[float], str]:
    """
    Extrae `(contenido, unidad, n_unidades, contenido_total, regla_usada)`
    normalizando `unidad` a `'mL'`, `'g'` o `'unidad'`, con `contenido_total = contenido * n_unidades`.
    """
    for fuente_tag, raw in (("titulo", texto), ("ficha", texto_respaldo)):
        if not raw:
            continue
        s = quitar_tildes_y_unicode(quitar_html(raw)).lower()
        s = _RE_MILES.sub(lambda m: m.group(1).replace(".", ""), s)
        s = _RE_DECIMAL_COMA.sub(r"\1.\2", s)
        # Eliminar dimensiones tipo '51x75 cm' para no confundir con packs
        s_sin_dims = _RE_CLEAN_DIMS.sub(" ", s)

        # Caso especial: vasos/bowls/moldes desechables con capacidad en oz + cantidad en unds
        # ej. 'Vaso Tami 9 Oz X25 Unds' -> 25 unidades (no 9 oz líquido)
        m_vaso_oz = re.search(rf"\b\d+(?:\.\d+)?\s*oz\b.*\bx\s*(\d+)\s*({_U_COUNT})\b", s_sin_dims)
        if m_vaso_oz:
            n_u = max(1, int(m_vaso_oz.group(1)))
            return 1.0, "unidad", n_u, float(n_u), f"{fuente_tag}:capacidad_oz_con_unidades"

        # 1. 'Pack x 3 de 200 g' / '2 unidades de 400 g'
        m = _RE_PACK_DE.search(s_sin_dims)
        if m:
            n_u = int(m.group(1))
            val = float(m.group(2))
            if 1 <= n_u <= 200 and val > 0:
                cont, u_base = _convertir_a_base(val, m.group(3))
                return cont, u_base, n_u, round(cont * n_u, 2), f"{fuente_tag}:pack_de"

        # 2. '450 G X2 Unds' / '2.8L x2und'
        m = _RE_CONT_X_PACK.search(s_sin_dims)
        if m:
            val = float(m.group(1))
            n_u = int(m.group(3))
            if 1 <= n_u <= 200 and val > 0:
                cont, u_base = _convertir_a_base(val, m.group(2))
                return cont, u_base, n_u, round(cont * n_u, 2), f"{fuente_tag}:cont_x_pack"

        # 3. '2x450 g' / '2 x 1L'
        m = _RE_N_X_CONT.search(s_sin_dims)
        if m:
            n_u = int(m.group(1))
            val = float(m.group(2))
            if 1 <= n_u <= 200 and val > 0:
                cont, u_base = _convertir_a_base(val, m.group(3))
                return cont, u_base, n_u, round(cont * n_u, 2), f"{fuente_tag}:n_x_cont"

        # 4. Contenido simple en masa o volumen ('x1.5l', '1000 ml', '2 kg')
        m = _RE_SIMPLE_MV.search(s_sin_dims)
        if m:
            val = float(m.group(1))
            if val > 0:
                cont, u_base = _convertir_a_base(val, m.group(2))
                # Revisar si además hay multiplicador explícito como 'pack x3' fuera del span de contenido
                s_resto = s_sin_dims[:m.start()] + " " + s_sin_dims[m.end():]
                m_pk = _RE_PACK_SIN_UNIDAD.search(s_resto)
                if m_pk:
                    n_u = int(m_pk.group(1))
                    if 2 <= n_u <= 50:
                        return cont, u_base, n_u, round(cont * n_u, 2), f"{fuente_tag}:simple_mv_mas_pack"
                return cont, u_base, 1, cont, f"{fuente_tag}:simple_mv"

        # 5. Unidades contables ('30 und', '12 rollos', 'x10 unds')
        m = _RE_PACK_SOLO_COUNT.search(s_sin_dims)
        if m:
            n_u = int(m.group(1))
            if 1 <= n_u <= 2000:
                return 1.0, "unidad", n_u, float(n_u), f"{fuente_tag}:unidades_contables"

        # 6. 'pack x 3' o 'x3' sin unidad explícita -> unidad contable
        m = _RE_PACK_SIN_UNIDAD.search(s_sin_dims)
        if m:
            n_u = int(m.group(1))
            if 1 <= n_u <= 500:
                return 1.0, "unidad", n_u, float(n_u), f"{fuente_tag}:pack_sin_unidad"

    return None, None, 1, None, "sin_coincidencia"


_AROMAS_VARIANTE: Tuple[str, ...] = (
    "sin fragancia", "brisa marina", "frutos rojos", "te verde", "hierba buena",
    "manzana verde", "flores blancas", "limon", "lavanda", "floral", "manzana",
    "bebe", "citrico", "citrica", "vainilla", "pino", "eucalipto", "coco",
    "naranja", "jazmin", "canela", "menta", "maracuya", "sandia", "primavera",
    "oceano", "bicarbonato", "vinagre", "cloro", "original", "neutro",
    "manzanilla", "rosas", "durazno", "cedro", "almendra", "carbon", "marino",
    "tropical", "cereza", "bosque", "aloe",
)
_TIPOS_VARIANTE: Tuple[str, ...] = (
    "liquido", "liquida", "polvo", "crema", "gel", "barra", "aerosol", "spray",
    "espuma", "pastilla", "pastillas", "tableta", "tabletas", "doypack",
    "repuesto", "capsula", "capsulas", "perlas", "toallita", "toallitas",
    "microfibra",
)
_CONCENTRACIONES_VARIANTE: Tuple[str, ...] = (
    "triple poder", "doble poder", "oxigeno activo", "concentrado", "ultra",
    "max", "extra", "antibacterial", "desinfectante", "desengrasante",
    "multiusos", "blanqueador", "quitamanchas", "hipoalergenico",
)
_CANON_VARIANTE: Dict[str, str] = {
    "liquida": "liquido",
    "citrica": "citrico",
    "pastillas": "pastilla",
    "tabletas": "tableta",
    "capsulas": "capsula",
    "toallitas": "toallita",
}


def extraer_variante(
    texto_corto: str,
    ficha_json: Optional[str] = None,
) -> Optional[str]:
    """
    Extrae atributos de variante (fragancia/aroma, tipo/presentación y concentración)
    como cadena canónica ordenada o None si no detecta ninguno.
    """
    partes = [normalizar(texto_corto)]
    if ficha_json:
        try:
            d = json.loads(ficha_json)
            if isinstance(d, dict):
                for k in ("Fragancia", "Aroma", "Variedad", "Tipo de Lavaloza", "Tipo de Blanqueador", "Formato"):
                    v = d.get(k)
                    if v and str(v).lower() not in {"no aplica", "n/a", "sin fra"}:
                        partes.append(normalizar(str(v)))
        except Exception:
            pass
    txt = " ".join(p for p in partes if p)

    encontrados: List[str] = []
    for grupo in (_AROMAS_VARIANTE, _TIPOS_VARIANTE, _CONCENTRACIONES_VARIANTE):
        for term in grupo:
            if re.search(rf"\b{re.escape(term)}\b", txt):
                canon = _CANON_VARIANTE.get(term, term)
                if canon not in encontrados:
                    encontrados.append(canon)
    return " | ".join(encontrados) if encontrados else None


def _extraer_ficha_contenido_respaldo(ficha_json: Optional[str]) -> str:
    """
    Extrae texto de presentación únicamente desde las claves permitidas de presentación
    (`Contenido`, `Contenido Neto`, `Peso del Producto`). Nunca usa campos PUM ni identificadores.
    """
    if not ficha_json:
        return ""
    try:
        d = json.loads(ficha_json)
    except Exception:
        return ""
    if not isinstance(d, dict):
        return ""
    partes = []
    for k in ("Contenido", "Contenido Neto", "Peso del Producto"):
        v = d.get(k)
        if v in (None, "", []):
            continue
        if isinstance(v, list):
            val_s = " ".join(str(x).strip() for x in v if x not in (None, ""))
        else:
            val_s = str(v).strip()
        if val_s:
            partes.append(val_s)
    return " ".join(partes)


def crear_tabla_atributos_texto(conn: sqlite3.Connection) -> None:
    """Crea la tabla `atributos_texto` si no existe."""
    conn.execute("""
        CREATE TABLE IF NOT EXISTS atributos_texto (
            anuncio_id INTEGER PRIMARY KEY,
            marca TEXT,
            contenido REAL,
            unidad TEXT,
            n_unidades INTEGER NOT NULL,
            contenido_total REAL,
            variante TEXT,
            regla_usada TEXT NOT NULL,
            FOREIGN KEY (anuncio_id) REFERENCES anuncios(anuncio_id)
        );
    """)


def construir_atributos_texto(
    db_path: Path = DB_PATH,
    umbral_marca: float = 90.0,
) -> Dict[str, Any]:
    """
    Extrae y guarda atributos estructurados en `atributos_texto` para los 6.919 anuncios.
    Reporta métricas de cobertura sobre los anuncios en alcance (`en_alcance = 1`).
    """
    gazetteer = construir_gazetteer_marcas(db_path=db_path, umbral=umbral_marca)
    patron_comp = _compilar_patron_gazetteer(gazetteer)

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        crear_tabla_atributos_texto(conn)
        filas = conn.execute("""
            SELECT a.anuncio_id, a.nombre_original, a.marca_original,
                   a.contenido_texto_original, a.ficha_tecnica_original,
                   d.texto_corto, d.en_alcance
            FROM anuncios a
            JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            ORDER BY a.anuncio_id
        """).fetchall()

        registros = []
        for r in filas:
            marca = extraer_marca(
                texto_corto=r["texto_corto"],
                gazetteer=gazetteer,
                patron_compilado=patron_comp,
                marca_original_hint=r["marca_original"],
            )
            cont, uni, n_u, cont_tot, regla = extraer_contenido_unidad(
                r["nombre_original"] or "",
                texto_respaldo=_extraer_ficha_contenido_respaldo(r["ficha_tecnica_original"]),
            )
            if regla.startswith("ficha:"):
                regla = "ficha"
            variante = extraer_variante(r["texto_corto"], r["ficha_tecnica_original"])
            registros.append((
                r["anuncio_id"], marca, cont, uni, n_u, cont_tot, variante, regla
            ))

        conn.execute("DELETE FROM atributos_texto;")
        conn.executemany("""
            INSERT INTO atributos_texto (
                anuncio_id, marca, contenido, unidad, n_unidades,
                contenido_total, variante, regla_usada
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """, registros)
        conn.commit()
        return {"total_procesados": len(registros), "gazetteer": gazetteer}
    finally:
        conn.close()


def generar_referencia_atributos_csv(
    db_path: Path = DB_PATH,
    ruta_csv: Path = BASE_DIR / "referencia_atributos.csv",
    n_no_comparables: int = 40,
    seed: int = 42,
) -> Path:
    """
    Genera `referencia_atributos.csv` con todos los anuncios de los 8 comparables
    más una muestra aleatoria estratificada/fija de `n_no_comparables` anuncios en alcance
    que no pertenecen a los 8 comparables, dejando vacías las columnas `*_correcto`.
    """
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        comp_rows = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original,
                   a.marca_original, 1 AS es_comparable_8,
                   at.marca, at.contenido, at.unidad, at.n_unidades,
                   at.contenido_total, at.variante
            FROM anuncios a
            JOIN comparables_8 c8 ON c8.producto_id = a.producto_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            WHERE d.en_alcance = 1
            ORDER BY a.anuncio_id
        """).fetchall()

        no_comp_rows = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original,
                   a.marca_original, 0 AS es_comparable_8,
                   at.marca, at.contenido, at.unidad, at.n_unidades,
                   at.contenido_total, at.variante
            FROM anuncios a
            JOIN comercios c ON c.comercio_id = a.comercio_id
            JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            LEFT JOIN comparables_8 c8 ON c8.producto_id = a.producto_id
            WHERE c8.producto_id IS NULL AND d.en_alcance = 1
            ORDER BY a.anuncio_id
        """).fetchall()
    finally:
        conn.close()

    import random
    rng = random.Random(seed)
    muestra_no_comp = rng.sample(list(no_comp_rows), min(n_no_comparables, len(no_comp_rows)))
    muestra_no_comp.sort(key=lambda r: r["anuncio_id"])

    filas_todas = list(comp_rows) + muestra_no_comp
    columnas = [
        "anuncio_id", "comercio", "nombre_original", "marca_original", "es_comparable_8",
        "marca_extraida", "contenido_extraido", "unidad_extraida", "n_unidades_extraido",
        "contenido_total_extraido", "variante_extraida",
        "marca_correcto", "contenido_correcto", "unidad_correcto",
        "n_unidades_correcto", "variante_correcto",
    ]
    with open(ruta_csv, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=columnas)
        writer.writeheader()
        for r in filas_todas:
            writer.writerow({
                "anuncio_id": r["anuncio_id"],
                "comercio": r["comercio"],
                "nombre_original": r["nombre_original"],
                "marca_original": r["marca_original"] or "",
                "es_comparable_8": int(r["es_comparable_8"]),
                "marca_extraida": r["marca"] or "",
                "contenido_extraido": r["contenido"] if r["contenido"] is not None else "",
                "unidad_extraida": r["unidad"] or "",
                "n_unidades_extraido": r["n_unidades"],
                "contenido_total_extraido": r["contenido_total"] if r["contenido_total"] is not None else "",
                "variante_extraida": r["variante"] or "",
                "marca_correcto": "",
                "contenido_correcto": "",
                "unidad_correcto": "",
                "n_unidades_correcto": "",
                "variante_correcto": "",
            })
    return ruta_csv


def _norm_valor_ref(val: Any) -> str:
    if val is None:
        return ""
    s = a_minusculas(quitar_tildes_y_unicode(str(val))).strip()
    if s in {"ninguna", "ninguno", "n/a", "na", "none", "vacio", "(vacio)"}:
        return ""
    return s


def evaluar_referencia_atributos(
    ruta_csv: Path = BASE_DIR / "referencia_atributos.csv",
    tolerancia_rel: float = 0.02,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    """
    Calcula la exactitud por atributo y la tabla de errores frecuentes sobre
    `referencia_atributos.csv`, usando únicamente las filas donde la columna
    `*_correcto` haya sido diligenciada por el usuario.
    """
    ruta = Path(ruta_csv)
    if not ruta.exists():
        return [], []

    especs = [
        ("marca", "marca_extraida", "marca_correcto", "texto"),
        ("contenido", "contenido_extraido", "contenido_correcto", "float"),
        ("unidad", "unidad_extraida", "unidad_correcto", "texto"),
        ("n_unidades", "n_unidades_extraido", "n_unidades_correcto", "int"),
        ("variante", "variante_extraida", "variante_correcto", "texto"),
    ]
    aciertos = {a: 0 for a, _, _, _ in especs}
    evaluados = {a: 0 for a, _, _, _ in especs}
    errores_cnt: Counter = Counter()
    errores_ej: Dict[Tuple[str, str, str], List[str]] = defaultdict(list)

    with open(ruta, "r", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            for atr, col_ext, col_cor, tipo in especs:
                val_cor_raw = (row.get(col_cor) or "").strip()
                if val_cor_raw == "":
                    continue
                val_ext_raw = (row.get(col_ext) or "").strip()
                evaluados[atr] += 1

                ok = False
                if tipo == "float":
                    try:
                        v_cor = float(val_cor_raw.replace(",", "."))
                        v_ext = float(val_ext_raw.replace(",", "."))
                        ok = abs(v_ext - v_cor) <= max(1e-6, tolerancia_rel * abs(v_cor))
                    except ValueError:
                        ok = _norm_valor_ref(val_ext_raw) == _norm_valor_ref(val_cor_raw)
                elif tipo == "int":
                    try:
                        ok = int(float(val_ext_raw)) == int(float(val_cor_raw))
                    except ValueError:
                        ok = _norm_valor_ref(val_ext_raw) == _norm_valor_ref(val_cor_raw)
                else:
                    ok = _norm_valor_ref(val_ext_raw) == _norm_valor_ref(val_cor_raw)

                if ok:
                    aciertos[atr] += 1
                else:
                    clave = (atr, val_ext_raw or "(vacío)", val_cor_raw)
                    errores_cnt[clave] += 1
                    if len(errores_ej[clave]) < 3:
                        errores_ej[clave].append(f"#{row.get('anuncio_id')} {row.get('nombre_original', '')[:50]}")

    metricas: List[Dict[str, Any]] = []
    for atr, _, _, _ in especs:
        n_ev = evaluados[atr]
        n_ok = aciertos[atr]
        metricas.append({
            "atributo": atr,
            "evaluados": n_ev,
            "aciertos": n_ok,
            "exactitud_pct": round(100.0 * n_ok / n_ev, 2) if n_ev > 0 else None,
        })

    tabla_errores: List[Dict[str, Any]] = []
    for (atr, ext, cor), freq in errores_cnt.most_common():
        tabla_errores.append({
            "atributo": atr,
            "extraido": ext,
            "correcto": cor,
            "frecuencia": freq,
            "ejemplos": "; ".join(errores_ej[(atr, ext, cor)]),
        })
    return metricas, tabla_errores


def errores_frecuentes_atributos(
    ruta_csv: Path = BASE_DIR / "referencia_atributos.csv",
) -> List[Dict[str, Any]]:
    """Atajo para obtener solo la tabla de errores frecuentes de `referencia_atributos.csv`."""
    _, tabla_errores = evaluar_referencia_atributos(ruta_csv=ruta_csv)
    return tabla_errores


def refrescar_extraidos_referencia_atributos(
    anuncio_ids: Iterable[int],
    db_path: Path = DB_PATH,
    ruta_csv: Path = BASE_DIR / "referencia_atributos.csv",
) -> List[Dict[str, Any]]:
    """
    Actualiza únicamente las columnas `*_extraido`/`*_extraida` en `referencia_atributos.csv`
    para los `anuncio_ids` indicados desde `atributos_texto`, SIN tocar nunca las columnas
    `*_correcto` diligenciadas por el usuario. Guarda en UTF-8 sin BOM y coma.
    """
    ids_obj = {int(x) for x in anuncio_ids}
    ruta = Path(ruta_csv)
    if not ruta.exists() or not ids_obj:
        return []

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        ph = ",".join("?" * len(ids_obj))
        atr_map = {
            int(r["anuncio_id"]): dict(r)
            for r in conn.execute(
                f"SELECT * FROM atributos_texto WHERE anuncio_id IN ({ph})",
                sorted(ids_obj),
            ).fetchall()
        }
    finally:
        conn.close()

    with open(ruta, "r", encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        fieldnames = list(reader.fieldnames or [])
        rows = [dict(r) for r in reader]

    cambios: List[Dict[str, Any]] = []
    for row in rows:
        aid = int(row["anuncio_id"])
        if aid not in atr_map:
            continue
        bd = atr_map[aid]
        antes_marca = row.get("marca_extraida", "")
        row["marca_extraida"] = bd["marca"] or ""
        row["contenido_extraido"] = "" if bd["contenido"] is None else str(bd["contenido"])
        row["unidad_extraida"] = bd["unidad"] or ""
        row["n_unidades_extraido"] = str(bd["n_unidades"])
        row["contenido_total_extraido"] = "" if bd["contenido_total"] is None else str(bd["contenido_total"])
        row["variante_extraida"] = bd["variante"] or ""
        cambios.append({
            "anuncio_id": aid,
            "marca_antes": antes_marca,
            "marca_despues": row["marca_extraida"],
            "marca_correcto_actual": row.get("marca_correcto", ""),
        })

    with open(ruta, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames, delimiter=",")
        writer.writeheader()
        writer.writerows(rows)
    return cambios


# =====================================================================
# FASE 3: CORRECCIÓN ORTOGRÁFICA DE LA CONSULTA Y SINÓNIMOS DEL DOMINIO
# =====================================================================

DICCIONARIO_SINONIMOS_CONSULTA: Dict[str, str] = {
    "champu": "shampoo",
    "shampoo": "champu",
    "lavaloza": "lavaplatos",
    "lavaplatos": "lavaloza",
    "clorox": "blanqueador",
    "limpido": "blanqueador",
    "und": "unidades",
    "unds": "unidades",
    "unidades": "und",
    "aromatizante": "ambientador",
    "trapero": "mopa",
    "mopa": "trapero",
    "limpiapisos": "limpiador pisos",
}

SINONIMOS_FRASES_CONSULTA: Tuple[Tuple[str, str], ...] = (
    ("jabon en polvo", "detergente polvo"),
    ("jabon polvo", "detergente polvo"),
)


def construir_vocabulario_corpus(db_path: Path = DB_PATH) -> Counter:
    """Construye vocabulario con frecuencias desde `documentos_texto` en alcance."""
    conn = sqlite3.connect(db_path)
    try:
        filas = conn.execute("""
            SELECT texto_corto, texto_largo
            FROM documentos_texto
            WHERE en_alcance = 1
        """).fetchall()
    finally:
        conn.close()

    freq: Counter = Counter()
    for tc, tl in filas:
        freq.update(tokenizar(tl))
        freq.update(tokenizar(tc))
    return freq


def _es_numero_o_unidad(token: str) -> bool:
    if any(ch.isdigit() for ch in token):
        return True
    return token in _MAPA_UNIDAD_NORMALIZADA or token in {
        "ml", "l", "lt", "lts", "cc", "g", "gr", "kg", "oz", "mg",
        "und", "unds", "un", "unidad", "unidades", "pack",
    }


def corregir(
    consulta: str,
    vocabulario_freq: Optional[Counter] = None,
    marcas_gazetteer: Optional[Set[str]] = None,
) -> str:
    """
    Corrige errores de digitación en la consulta usando el vocabulario del corpus:
    - Tokens presentes en vocabulario, números/unidades o marcas del gazetteer NO se tocan.
    - En otro caso, busca el candidato más cercano por Levenshtein (≤1 para palabras
      cortas <=5 letras; ≤2 para palabras largas >=6 letras), desempatando por frecuencia.
    """
    if not consulta or not consulta.strip():
        return ""
    if vocabulario_freq is None:
        vocabulario_freq = construir_vocabulario_corpus()
    if marcas_gazetteer is None:
        marcas_gazetteer = set()

    # Tokenizar sin expandir sinónimos ni eliminar stopwords clave
    norm = normalizar(consulta, expandir_abrev=True)
    toks = tokenizar(norm)

    vocab_palabras = [w for w in vocabulario_freq.keys() if w.isalpha() and len(w) >= 3]
    corregidos: List[str] = []

    for tok in toks:
        if _es_numero_o_unidad(tok) or tok in marcas_gazetteer or len(tok) <= 2:
            corregidos.append(tok)
            continue

        freq_tok = vocabulario_freq.get(tok, 0)
        # Si es un término bien atestiguado en el corpus (>=10 apariciones), no se toca
        if freq_tok >= 10:
            corregidos.append(tok)
            continue

        # Si aparece pocas veces (<10), puede ser una errata presente en algún título crudo
        # (ej. 'detrgente' freq=6 vs 'detergente' freq=2631): solo se corrige a distancia 1
        # hacia un candidato al menos 20x más frecuente; si no existe en vocabulario, distancia <=1/<=2.
        if freq_tok > 0:
            mejor_w = tok
            mejor_freq = freq_tok
            for cand in vocab_palabras:
                if abs(len(cand) - len(tok)) > 1:
                    continue
                cand_f = vocabulario_freq[cand]
                if cand_f < max(20, 20 * freq_tok):
                    continue
                if Levenshtein.distance(tok, cand, score_cutoff=1) == 1 and cand_f > mejor_freq:
                    mejor_freq = cand_f
                    mejor_w = cand
            corregidos.append(mejor_w)
            continue

        max_dist = 1 if len(tok) <= 5 else 2
        mejor_w = tok
        mejor_score = (max_dist + 1, 0)  # (dist, -freq)

        for cand in vocab_palabras:
            if abs(len(cand) - len(tok)) > max_dist:
                continue
            d = Levenshtein.distance(tok, cand, score_cutoff=max_dist)
            if d <= max_dist:
                clave = (d, -vocabulario_freq[cand])
                if clave < mejor_score:
                    mejor_score = clave
                    mejor_w = cand
        corregidos.append(mejor_w)

    return " ".join(corregidos)


def expandir_sinonimos_consulta(consulta_corregida: str) -> str:
    """Aplica el diccionario de sinónimos del dominio sin perder el término original."""
    if not consulta_corregida:
        return ""
    s = consulta_corregida
    for fr, rep in SINONIMOS_FRASES_CONSULTA:
        if re.search(rf"\b{re.escape(fr)}\b", s):
            s = f"{s} {rep}"
    toks = tokenizar(s)
    extra = []
    for t in toks:
        sin = DICCIONARIO_SINONIMOS_CONSULTA.get(t)
        if sin:
            for st_tok in sin.split():
                if st_tok not in toks and st_tok not in extra:
                    extra.append(st_tok)
    return " ".join(toks + extra)


def procesar_consulta_usuario(
    consulta_original: str,
    vocabulario_freq: Optional[Counter] = None,
    marcas_gazetteer: Optional[Set[str]] = None,
) -> Dict[str, Any]:
    """
    Procesa la consulta para el buscador:
    retorna texto normalizado, texto corregido ortográficamente, texto con
    expansión de sinónimos y bandera `fue_corregida` para mostrar 'Se buscó: ...'.
    """
    norm = normalizar(consulta_original, expandir_abrev=True)
    corregida = corregir(consulta_original, vocabulario_freq, marcas_gazetteer)
    expandida = expandir_sinonimos_consulta(corregida)
    return {
        "original": (consulta_original or "").strip(),
        "normalizada": norm,
        "corregida": corregida,
        "expandida": expandida,
        "fue_corregida": bool(corregida and corregida != norm),
    }


# =====================================================================
# FASE 4: REPRESENTACIÓN SPARSE (TF-IDF PALABRAS, CHARS, BM25) Y BUSCADOR
# =====================================================================

_TOKEN_PATTERN_NLP = r"(?u)\b[a-z0-9]+(?:\.[0-9]+)?[a-z0-9]*\b"

PESO_DESC_TFIDF: float = 0.30
PESO_DESC_BM25: float = 0.30
PESO_SINONIMO_CONSULTA: float = 0.40
BM25_K1: float = 1.5
BM25_B_CORTO: float = 0.40
BM25_B_DESC: float = 0.50

UMBRALES_MINIMOS_BUSQUEDA: Dict[str, float] = {
    "tfidf": 0.08,
    "bm25": 0.80,
    "hibrida": 0.15,
}


def _dedup_corto(texto_corto: str) -> str:
    """Elimina tokens repetidos dentro de `texto_corto` (ej. marca o palabra duplicada en título)."""
    return " ".join(dict.fromkeys(tokenizar(texto_corto or "")))


def _extraer_texto_desc(texto_corto: str, texto_largo: str) -> str:
    """
    Obtiene únicamente los términos nuevos de ficha técnica + descripción que NO
    aparecen ya en `texto_corto`, evitando que una ficha que repite el título/marca
    otorgue doble puntaje a un comercio frente a otro.
    """
    set_c = set(tokenizar(texto_corto or ""))
    return " ".join(t for t in tokenizar(texto_largo or "") if t not in set_c)


def _construir_matriz_bm25(
    textos: List[str],
    min_df: int = 2,
    k1: float = 1.5,
    b: float = 0.75,
) -> Tuple[Optional[CountVectorizer], Optional[sparse.csr_matrix], Dict[str, Any]]:
    """
    Construye BM25 manualmente usando matrices dispersas (`scipy.sparse.csr_matrix`).
    Nunca llama a `.toarray()` sobre el corpus.
    """
    if not any((t or "").strip() for t in textos):
        return None, None, {"k1": float(k1), "b": float(b), "avgdl": 0.0, "n_docs": len(textos), "n_terms": 0}

    vec = CountVectorizer(
        ngram_range=(1, 1),
        min_df=min_df,
        token_pattern=_TOKEN_PATTERN_NLP,
        lowercase=False,
    )
    try:
        X_tf = vec.fit_transform(textos).tocsr().astype(np.float32)
    except ValueError:
        return None, None, {"k1": float(k1), "b": float(b), "avgdl": 0.0, "n_docs": len(textos), "n_terms": 0}

    n_docs, n_terms = X_tf.shape
    dl = np.asarray(X_tf.sum(axis=1), dtype=np.float32).ravel()
    # Promedio sobre documentos no vacíos en este campo (evita que descripciones vacías distorsionen avgdl)
    dl_pos = dl[dl > 0]
    avgdl = float(dl_pos.mean()) if dl_pos.size > 0 else 1.0
    df = np.bincount(X_tf.indices, minlength=n_terms).astype(np.float32)
    idf = np.log((n_docs - df + 0.5) / (df + 0.5) + 1.0).astype(np.float32)

    X_bm25 = X_tf.copy()
    indptr = X_bm25.indptr
    indices = X_bm25.indices
    data = X_bm25.data
    norm_dl = k1 * (1.0 - b + b * (dl / avgdl))
    for i in range(n_docs):
        ini, fin = indptr[i], indptr[i + 1]
        if ini == fin:
            continue
        tf_row = data[ini:fin]
        cols_row = indices[ini:fin]
        data[ini:fin] = idf[cols_row] * (tf_row * (k1 + 1.0)) / (tf_row + norm_dl[i])

    meta = {
        "k1": float(k1),
        "b": float(b),
        "avgdl": round(float(avgdl), 3),
        "n_docs": int(n_docs),
        "n_terms": int(n_terms),
    }
    return vec, X_bm25.tocsr(), meta


def construir_artefactos_en_memoria(
    textos_largo: List[str],
    textos_corto: Optional[List[str]] = None,
    anuncio_ids: Optional[List[int]] = None,
    marcas: Optional[List[Optional[str]]] = None,
    contenidos: Optional[List[Optional[float]]] = None,
    unidades: Optional[List[Optional[str]]] = None,
    vocabulario_freq: Optional[Counter] = None,
    gazetteer: Optional[Dict[str, Any]] = None,
    min_df: Optional[int] = None,
    max_df: float = 0.90,
) -> Dict[str, Any]:
    """
    Construye en memoria los índices sparse ponderados por campos:
      - TF-IDF palabras (1-2 gramas) sobre `texto_corto` (peso 1,0) + `texto_desc` (peso 0,30)
      - TF-IDF palabras (1-2 gramas) sobre `texto_largo` (para análisis global / temas)
      - TF-IDF caracteres (`char_wb`, 3-5) sobre `texto_corto`
      - BM25 manual por campos: `texto_corto` (b=0,40, peso 1,0) + `texto_desc` (b=0,50, peso 0,30)
    """
    n_docs = len(textos_largo)
    if textos_corto is None:
        textos_corto = list(textos_largo)
    if anuncio_ids is None:
        anuncio_ids = list(range(1, n_docs + 1))

    textos_corto_dedup = [_dedup_corto(tc) for tc in textos_corto]
    textos_desc = [_extraer_texto_desc(tc, tl) for tc, tl in zip(textos_corto, textos_largo)]

    eff_min_df = min_df if min_df is not None else (2 if n_docs >= 20 else 1)
    eff_max_df = max_df if n_docs >= 20 else 1.0

    # 1. TF-IDF palabras global sobre texto_largo (referencia y clustering)
    vec_pal = TfidfVectorizer(
        ngram_range=(1, 2),
        min_df=eff_min_df,
        max_df=eff_max_df,
        sublinear_tf=True,
        norm="l2",
        token_pattern=_TOKEN_PATTERN_NLP,
        lowercase=False,
        dtype=np.float32,
    )
    X_pal = vec_pal.fit_transform(textos_largo).tocsr()

    # 2. TF-IDF palabras por campos: campo corto (nombre+marca+presentación deduplicado) y campo descripción/ficha
    vec_pal_corto = TfidfVectorizer(
        ngram_range=(1, 2),
        min_df=eff_min_df,
        max_df=eff_max_df,
        sublinear_tf=True,
        norm="l2",
        token_pattern=_TOKEN_PATTERN_NLP,
        lowercase=False,
        dtype=np.float32,
    )
    X_pal_corto = vec_pal_corto.fit_transform(textos_corto_dedup).tocsr()

    vec_pal_desc: Optional[TfidfVectorizer] = None
    X_pal_desc: Optional[sparse.csr_matrix] = None
    if any(t.strip() for t in textos_desc):
        try:
            vec_pal_desc = TfidfVectorizer(
                ngram_range=(1, 2),
                min_df=eff_min_df,
                max_df=eff_max_df,
                sublinear_tf=True,
                norm="l2",
                token_pattern=_TOKEN_PATTERN_NLP,
                lowercase=False,
                dtype=np.float32,
            )
            X_pal_desc = vec_pal_desc.fit_transform(textos_desc).tocsr()
        except ValueError:
            vec_pal_desc, X_pal_desc = None, None

    # 3. TF-IDF caracteres (char_wb 3-5) sobre texto_corto
    vec_char = TfidfVectorizer(
        analyzer="char_wb",
        ngram_range=(3, 5),
        min_df=eff_min_df,
        max_df=min(0.95, eff_max_df) if n_docs >= 20 else 1.0,
        sublinear_tf=True,
        norm="l2",
        lowercase=False,
        dtype=np.float32,
    )
    X_char = vec_char.fit_transform(textos_corto_dedup).tocsr()

    # 4. BM25 manual por campos (corto con b=0.40 + descripción con b=0.50 y peso 0.30)
    vec_bm25_corto, X_bm25_corto, meta_bm25_corto = _construir_matriz_bm25(
        textos_corto_dedup, min_df=eff_min_df, k1=BM25_K1, b=BM25_B_CORTO
    )
    vec_bm25_desc, X_bm25_desc, meta_bm25_desc = _construir_matriz_bm25(
        textos_desc, min_df=eff_min_df, k1=BM25_K1, b=BM25_B_DESC
    )

    if vocabulario_freq is None:
        vocabulario_freq = Counter()
        for tl, tc in zip(textos_largo, textos_corto):
            vocabulario_freq.update(tokenizar(tl))
            vocabulario_freq.update(tokenizar(tc))

    if gazetteer is None:
        marcas_unicas = sorted({m for m in (marcas or []) if m})
        gazetteer = {
            "umbral": 90.0,
            "mapa_variante_a_canonica": {m: m for m in marcas_unicas},
            "canonicas": sorted(marcas_unicas, key=lambda x: (-len(x), x)),
            "frecuencias": {m: 1 for m in marcas_unicas},
            "fusiones": [],
            "candidatas_rechazadas": [],
        }

    marcas_set = set(gazetteer["mapa_variante_a_canonica"].keys()) | set(gazetteer["canonicas"])
    anuncio_a_fila = {int(aid): idx for idx, aid in enumerate(anuncio_ids)}

    def _stats_matriz(mat: Optional[sparse.csr_matrix], nombre: str) -> Dict[str, Any]:
        if mat is None:
            return {"nombre": nombre, "filas": n_docs, "columnas": 0, "nnz": 0, "proporcion_no_nula": 0.0, "proporcion_no_nula_pct": 0.0}
        filas_m, cols_m = mat.shape
        total_celdas = filas_m * cols_m
        nnz = int(mat.nnz)
        dens = (nnz / total_celdas) if total_celdas > 0 else 0.0
        return {
            "nombre": nombre,
            "filas": int(filas_m),
            "columnas": int(cols_m),
            "nnz": nnz,
            "proporcion_no_nula": round(dens, 6),
            "proporcion_no_nula_pct": round(dens * 100.0, 4),
        }

    estadisticas = {
        "n_documentos": int(n_docs),
        "min_df": int(eff_min_df),
        "max_df": float(eff_max_df),
        "ponderacion_campos": {
            "peso_corto": 1.0,
            "peso_desc_tfidf": PESO_DESC_TFIDF,
            "peso_desc_bm25": PESO_DESC_BM25,
            "bm25_k1": BM25_K1,
            "bm25_b_corto": BM25_B_CORTO,
            "bm25_b_desc": BM25_B_DESC,
        },
        "justificacion_parametros": (
            "Ponderación por campos (1,0 texto_corto + 0,30 descripción/ficha) y b=0,40 en BM25 "
            "para corregir el sesgo de longitud entre Éxito (51,7 % sin descripción) y Jumbo/Olímpica "
            "(89–99,8 % con descripción). min_df=2 filtra erratas únicas y max_df=0,90 descarta términos ubicuos."
        ),
        "matrices": {
            "tfidf_palabras": _stats_matriz(X_pal, "TF-IDF palabras global (1-2 gramas, texto_largo)"),
            "tfidf_corto": _stats_matriz(X_pal_corto, "TF-IDF campo corto (1-2 gramas, peso 1,0)"),
            "tfidf_desc": _stats_matriz(X_pal_desc, "TF-IDF campo descripción (1-2 gramas, peso 0,30)"),
            "tfidf_caracteres": _stats_matriz(X_char, "TF-IDF caracteres (char_wb 3-5, texto_corto)"),
            "bm25_corto": _stats_matriz(X_bm25_corto, "BM25 campo corto (k1=1,5, b=0,40, peso 1,0)"),
            "bm25_desc": _stats_matriz(X_bm25_desc, "BM25 campo descripción (k1=1,5, b=0,50, peso 0,30)"),
        },
        "bm25_meta": {"corto": meta_bm25_corto, "desc": meta_bm25_desc},
    }

    return {
        "vec_pal": vec_pal,
        "X_pal": X_pal,
        "vec_pal_corto": vec_pal_corto,
        "X_pal_corto": X_pal_corto,
        "vec_pal_desc": vec_pal_desc,
        "X_pal_desc": X_pal_desc,
        "vec_char": vec_char,
        "X_char": X_char,
        "vec_bm25": vec_bm25_corto,
        "X_bm25": X_bm25_corto,
        "vec_bm25_desc": vec_bm25_desc,
        "X_bm25_desc": X_bm25_desc,
        "meta_bm25": {"corto": meta_bm25_corto, "desc": meta_bm25_desc},
        "anuncio_ids": np.asarray(anuncio_ids, dtype=np.int64),
        "anuncio_a_fila": anuncio_a_fila,
        "marcas": list(marcas) if marcas is not None else [None] * n_docs,
        "contenidos": list(contenidos) if contenidos is not None else [None] * n_docs,
        "unidades": list(unidades) if unidades is not None else [None] * n_docs,
        "vocabulario_freq": vocabulario_freq,
        "gazetteer": gazetteer,
        "marcas_set": marcas_set,
        "estadisticas": estadisticas,
    }


def construir_indices_busqueda(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    min_df: int = 2,
    max_df: float = 0.90,
) -> Dict[str, Any]:
    """
    Construye y persiste en `modelos/` los índices dispersos (`.npz` + `.joblib`)
    sobre los anuncios en alcance (`en_alcance = 1`). Nunca usa `.toarray()`.
    """
    modelos_dir = Path(modelos_dir)
    modelos_dir.mkdir(parents=True, exist_ok=True)

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        filas = conn.execute("""
            SELECT d.anuncio_id, d.texto_corto, d.texto_largo,
                   at.marca, at.contenido_total, at.unidad
            FROM documentos_texto d
            LEFT JOIN atributos_texto at ON at.anuncio_id = d.anuncio_id
            WHERE d.en_alcance = 1
            ORDER BY d.anuncio_id
        """).fetchall()
    finally:
        conn.close()

    anuncio_ids = [int(r["anuncio_id"]) for r in filas]
    textos_corto = [r["texto_corto"] or "" for r in filas]
    textos_largo = [r["texto_largo"] or "" for r in filas]
    marcas = [r["marca"] for r in filas]
    contenidos = [r["contenido_total"] for r in filas]
    unidades = [r["unidad"] for r in filas]

    gazetteer = construir_gazetteer_marcas(db_path=db_path, umbral=90.0)
    vocab_freq = construir_vocabulario_corpus(db_path=db_path)

    artefactos = construir_artefactos_en_memoria(
        textos_largo=textos_largo,
        textos_corto=textos_corto,
        anuncio_ids=anuncio_ids,
        marcas=marcas,
        contenidos=contenidos,
        unidades=unidades,
        vocabulario_freq=vocab_freq,
        gazetteer=gazetteer,
        min_df=min_df,
        max_df=max_df,
    )

    sparse.save_npz(modelos_dir / "tfidf_palabras_matriz.npz", artefactos["X_pal"])
    sparse.save_npz(modelos_dir / "tfidf_corto_matriz.npz", artefactos["X_pal_corto"])
    if artefactos["X_pal_desc"] is not None:
        sparse.save_npz(modelos_dir / "tfidf_desc_matriz.npz", artefactos["X_pal_desc"])
    joblib.dump(
        {
            "vec_pal": artefactos["vec_pal"],
            "vec_pal_corto": artefactos["vec_pal_corto"],
            "vec_pal_desc": artefactos["vec_pal_desc"],
        },
        modelos_dir / "tfidf_palabras_vec.joblib",
        compress=3,
    )

    sparse.save_npz(modelos_dir / "tfidf_chars_matriz.npz", artefactos["X_char"])
    joblib.dump(artefactos["vec_char"], modelos_dir / "tfidf_chars_vec.joblib", compress=3)

    sparse.save_npz(modelos_dir / "bm25_matriz.npz", artefactos["X_bm25"])
    if artefactos["X_bm25_desc"] is not None:
        sparse.save_npz(modelos_dir / "bm25_desc_matriz.npz", artefactos["X_bm25_desc"])
    joblib.dump(
        {
            "vec_bm25": artefactos["vec_bm25"],
            "vec_bm25_desc": artefactos["vec_bm25_desc"],
            "meta_bm25": artefactos["meta_bm25"],
        },
        modelos_dir / "bm25_vec.joblib",
        compress=3,
    )

    joblib.dump(
        {
            "anuncio_ids": artefactos["anuncio_ids"],
            "anuncio_a_fila": artefactos["anuncio_a_fila"],
            "marcas": artefactos["marcas"],
            "contenidos": artefactos["contenidos"],
            "unidades": artefactos["unidades"],
            "vocabulario_freq": artefactos["vocabulario_freq"],
            "gazetteer": artefactos["gazetteer"],
            "marcas_set": artefactos["marcas_set"],
        },
        modelos_dir / "indice_anuncios.joblib",
        compress=3,
    )

    (modelos_dir / "estadisticas_indices.json").write_text(
        json.dumps(artefactos["estadisticas"], ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    return artefactos


def cargar_artefactos_busqueda(modelos_dir: Path = MODELOS_DIR) -> Dict[str, Any]:
    """Carga los índices precalculados desde `modelos/` sin reentrenar nada."""
    modelos_dir = Path(modelos_dir)
    X_pal = sparse.load_npz(modelos_dir / "tfidf_palabras_matriz.npz").tocsr()
    pal_pkg = joblib.load(modelos_dir / "tfidf_palabras_vec.joblib")
    if isinstance(pal_pkg, dict):
        vec_pal = pal_pkg["vec_pal"]
        vec_pal_corto = pal_pkg["vec_pal_corto"]
        vec_pal_desc = pal_pkg["vec_pal_desc"]
    else:
        vec_pal = pal_pkg
        vec_pal_corto = pal_pkg
        vec_pal_desc = None

    p_corto = modelos_dir / "tfidf_corto_matriz.npz"
    X_pal_corto = sparse.load_npz(p_corto).tocsr() if p_corto.exists() else X_pal
    p_desc = modelos_dir / "tfidf_desc_matriz.npz"
    X_pal_desc = sparse.load_npz(p_desc).tocsr() if p_desc.exists() else None

    X_char = sparse.load_npz(modelos_dir / "tfidf_chars_matriz.npz").tocsr()
    vec_char = joblib.load(modelos_dir / "tfidf_chars_vec.joblib")

    X_bm25 = sparse.load_npz(modelos_dir / "bm25_matriz.npz").tocsr()
    p_bm25_desc = modelos_dir / "bm25_desc_matriz.npz"
    X_bm25_desc = sparse.load_npz(p_bm25_desc).tocsr() if p_bm25_desc.exists() else None
    bm25_pkg = joblib.load(modelos_dir / "bm25_vec.joblib")

    idx_pkg = joblib.load(modelos_dir / "indice_anuncios.joblib")
    est_path = modelos_dir / "estadisticas_indices.json"
    estadisticas = json.loads(est_path.read_text(encoding="utf-8")) if est_path.exists() else {}

    return {
        "vec_pal": vec_pal,
        "X_pal": X_pal,
        "vec_pal_corto": vec_pal_corto,
        "X_pal_corto": X_pal_corto,
        "vec_pal_desc": vec_pal_desc,
        "X_pal_desc": X_pal_desc,
        "vec_char": vec_char,
        "X_char": X_char,
        "vec_bm25": bm25_pkg["vec_bm25"],
        "X_bm25": X_bm25,
        "vec_bm25_desc": bm25_pkg.get("vec_bm25_desc"),
        "X_bm25_desc": X_bm25_desc,
        "meta_bm25": bm25_pkg["meta_bm25"],
        "anuncio_ids": idx_pkg["anuncio_ids"],
        "anuncio_a_fila": idx_pkg["anuncio_a_fila"],
        "marcas": idx_pkg["marcas"],
        "contenidos": idx_pkg["contenidos"],
        "unidades": idx_pkg["unidades"],
        "vocabulario_freq": idx_pkg["vocabulario_freq"],
        "gazetteer": idx_pkg["gazetteer"],
        "marcas_set": idx_pkg["marcas_set"],
        "estadisticas": estadisticas,
    }


def _coseno_sparse(vec: Optional[TfidfVectorizer], X: Optional[sparse.csr_matrix], texto_consulta: str, n_docs: int) -> np.ndarray:
    if vec is None or X is None:
        return np.zeros(n_docs, dtype=np.float32)
    q_vec = vec.transform([texto_consulta]).tocsr()
    if q_vec.nnz == 0:
        return np.zeros(n_docs, dtype=np.float32)
    scores = X[:, q_vec.indices].dot(q_vec.data)
    return np.asarray(scores, dtype=np.float32).ravel()


def _factor_coordinacion_corto(toks_base: List[str], artefactos: Dict[str, Any]) -> np.ndarray:
    """Factor de coordinación (estilo Lucene): premia coincidir más términos distintos en `texto_corto`."""
    n_docs = artefactos["X_pal_corto"].shape[0]
    vec_bm = artefactos.get("vec_bm25")
    X_bm = artefactos.get("X_bm25")
    if vec_bm is None or X_bm is None or not toks_base:
        return np.ones(n_docs, dtype=np.float32)
    vocab = vec_bm.vocabulary_
    cols = list(dict.fromkeys(vocab[t] for t in toks_base if t in vocab))
    if not cols:
        return np.ones(n_docs, dtype=np.float32)
    hits = np.asarray((X_bm[:, cols] > 0).sum(axis=1), dtype=np.float32).ravel()
    return (0.5 + 0.5 * (hits / max(1, len(cols)))).astype(np.float32)


def _puntajes_tfidf(
    texto_base: str,
    artefactos: Dict[str, Any],
    texto_sinonimos: str = "",
) -> np.ndarray:
    """TF-IDF por campos con factor de coordinación: 1,0 * corto (+ 0,40 sinónimos) + 0,30 * desc."""
    n_docs = artefactos["X_pal_corto"].shape[0]
    toks_base = tokenizar(texto_base)
    coord = _factor_coordinacion_corto(toks_base, artefactos)
    s_corto = _coseno_sparse(artefactos["vec_pal_corto"], artefactos["X_pal_corto"], texto_base, n_docs)
    if texto_sinonimos:
        s_corto = s_corto + PESO_SINONIMO_CONSULTA * _coseno_sparse(
            artefactos["vec_pal_corto"], artefactos["X_pal_corto"], texto_sinonimos, n_docs
        )
    s_corto = s_corto * coord
    s_desc = _coseno_sparse(artefactos.get("vec_pal_desc"), artefactos.get("X_pal_desc"), texto_base, n_docs)
    return (s_corto + PESO_DESC_TFIDF * s_desc).astype(np.float32)


def _puntajes_char(texto_consulta: str, artefactos: Dict[str, Any]) -> np.ndarray:
    n_docs = artefactos["X_char"].shape[0]
    return _coseno_sparse(artefactos["vec_char"], artefactos["X_char"], texto_consulta, n_docs)


def _bm25_campo(vec: Optional[CountVectorizer], X: Optional[sparse.csr_matrix], toks: List[str], n_docs: int) -> np.ndarray:
    if vec is None or X is None:
        return np.zeros(n_docs, dtype=np.float32)
    vocab = vec.vocabulary_
    cols = list(dict.fromkeys(vocab[t] for t in toks if t in vocab))
    if not cols:
        return np.zeros(n_docs, dtype=np.float32)
    pesos = np.ones(len(cols), dtype=np.float32)
    scores = X[:, cols].dot(pesos)
    return np.asarray(scores, dtype=np.float32).ravel()


def _puntajes_bm25(
    texto_base: str,
    artefactos: Dict[str, Any],
    texto_sinonimos: str = "",
) -> np.ndarray:
    """BM25 por campos: 1,0 * BM25(corto, b=0,40) (+ 0,40 sinónimos) + 0,30 * BM25(desc, b=0,50)."""
    toks_base = tokenizar(texto_base)
    toks_sin = tokenizar(texto_sinonimos) if texto_sinonimos else []
    n_docs = artefactos["X_bm25"].shape[0]
    s_corto = _bm25_campo(artefactos["vec_bm25"], artefactos["X_bm25"], toks_base, n_docs)
    if toks_sin:
        s_corto = s_corto + PESO_SINONIMO_CONSULTA * _bm25_campo(
            artefactos["vec_bm25"], artefactos["X_bm25"], toks_sin, n_docs
        )
    s_desc = _bm25_campo(artefactos.get("vec_bm25_desc"), artefactos.get("X_bm25_desc"), toks_base, n_docs)
    return (s_corto + PESO_DESC_BM25 * s_desc).astype(np.float32)


def buscar_productos(
    consulta: str,
    artefactos: Dict[str, Any],
    estrategia: str = "bm25",
    top_k: int = 10,
    usar_correccion: bool = True,
    usar_sinonimos: bool = True,
    anuncio_ids_permitidos: Optional[Set[int]] = None,
    umbral_min: Optional[float] = None,
) -> Dict[str, Any]:
    """
    Ejecuta una búsqueda sobre los índices precalculados (`tfidf`, `bm25` o `hibrida`).
    Retorna lista ordenada de `{"posicion", "anuncio_id", "puntaje"}` y el tiempo en ms.
    """
    t0 = time.perf_counter()
    if not consulta or not consulta.strip():
        return {
            "consulta_info": {
                "original": "",
                "normalizada": "",
                "corregida": "",
                "expandida": "",
                "fue_corregida": False,
            },
            "estrategia": estrategia,
            "resultados": [],
            "tiempo_ms": round((time.perf_counter() - t0) * 1000.0, 2),
            "atributos_consulta": {"marca": None, "contenido_total": None, "unidad": None},
            "mensaje": "Ingrese un término de búsqueda para consultar el catálogo.",
        }

    info = procesar_consulta_usuario(
        consulta_original=consulta,
        vocabulario_freq=artefactos.get("vocabulario_freq"),
        marcas_gazetteer=artefactos.get("marcas_set"),
    )
    base_txt = info["corregida"] if usar_correccion else info["normalizada"]
    toks_base = filtrar_stopwords(tokenizar(base_txt))
    texto_base_modelo = " ".join(toks_base) if toks_base else base_txt

    texto_sin_modelo = ""
    if usar_sinonimos:
        exp_txt = expandir_sinonimos_consulta(base_txt)
        toks_exp = filtrar_stopwords(tokenizar(exp_txt))
        toks_extra = [t for t in toks_exp if t not in set(toks_base)]
        texto_sin_modelo = " ".join(toks_extra)

    est = estrategia.lower().strip()
    if est not in {"tfidf", "bm25", "hibrida"}:
        raise ValueError(f"Estrategia no soportada: {estrategia}")

    marca_q = None
    cont_tot_q = None
    uni_q = None
    if est == "hibrida":
        gaz = artefactos.get("gazetteer")
        if gaz and gaz.get("mapa_variante_a_canonica"):
            marca_q = extraer_marca(base_txt, gaz)
        _, uni_q, _, cont_tot_q, _ = extraer_contenido_unidad(consulta)

        s_bm25 = _puntajes_bm25(texto_base_modelo, artefactos, texto_sin_modelo)
        max_bm = float(s_bm25.max()) if s_bm25.size > 0 else 0.0
        s_bm_norm = (s_bm25 / max_bm) if max_bm > 0 else np.zeros_like(s_bm25)
        s_char = _puntajes_char(base_txt, artefactos)
        scores = 0.75 * s_bm_norm + 0.25 * s_char

        # Solo bonificar documentos que tengan señal textual mínima real
        tiene_senal = (s_bm25 > 0.0) | (s_char >= 0.20)
        if marca_q:
            marcas_arr = artefactos["marcas"]
            bono_m = np.fromiter(
                (0.20 if (m == marca_q and sig) else 0.0 for m, sig in zip(marcas_arr, tiene_senal)),
                dtype=np.float32,
                count=len(marcas_arr),
            )
            scores = scores + bono_m
        if uni_q:
            unis_arr = artefactos["unidades"]
            conts_arr = artefactos["contenidos"]
            bono_u = np.zeros(len(unis_arr), dtype=np.float32)
            for idx_u, (u_doc, c_doc, sig) in enumerate(zip(unis_arr, conts_arr, tiene_senal)):
                if not sig or u_doc != uni_q:
                    continue
                bono_u[idx_u] += 0.08
                if cont_tot_q and c_doc and abs(c_doc - cont_tot_q) <= 0.05 * cont_tot_q:
                    bono_u[idx_u] += 0.15
            scores = scores + bono_u
    elif est == "tfidf":
        scores = _puntajes_tfidf(texto_base_modelo, artefactos, texto_sin_modelo)
    else:
        scores = _puntajes_bm25(texto_base_modelo, artefactos, texto_sin_modelo)

    umbral = UMBRALES_MINIMOS_BUSQUEDA[est] if umbral_min is None else float(umbral_min)
    anuncio_ids = artefactos["anuncio_ids"]

    if anuncio_ids_permitidos is not None:
        mask_ids = np.fromiter(
            (int(aid) in anuncio_ids_permitidos for aid in anuncio_ids),
            dtype=bool,
            count=len(anuncio_ids),
        )
        scores = np.where(mask_ids, scores, -1.0)

    candidatos_idx = np.flatnonzero(scores >= umbral)
    if candidatos_idx.size == 0:
        return {
            "consulta_info": info,
            "estrategia": est,
            "resultados": [],
            "tiempo_ms": round((time.perf_counter() - t0) * 1000.0, 2),
            "atributos_consulta": {"marca": marca_q, "contenido_total": cont_tot_q, "unidad": uni_q},
            "mensaje": (
                f"Ningún producto del catálogo de aseo del hogar superó el umbral mínimo "
                f"de relevancia ({umbral:.2f}) para «{consulta.strip()}»."
            ),
        }

    orden = candidatos_idx[np.argsort(-scores[candidatos_idx])][:top_k]
    resultados = [
        {
            "posicion": pos,
            "anuncio_id": int(anuncio_ids[idx]),
            "puntaje": round(float(scores[idx]), 4),
        }
        for pos, idx in enumerate(orden, start=1)
    ]

    return {
        "consulta_info": info,
        "estrategia": est,
        "resultados": resultados,
        "tiempo_ms": round((time.perf_counter() - t0) * 1000.0, 2),
        "atributos_consulta": {"marca": marca_q, "contenido_total": cont_tot_q, "unidad": uni_q},
        "mensaje": None,
    }


# =====================================================================
# FASE 5: EMPAREJAMIENTO AUTOMÁTICO DE PRODUCTOS ENTRE COMERCIOS
# =====================================================================

_SET_AROMAS_CANON: Set[str] = {_CANON_VARIANTE.get(x, x) for x in _AROMAS_VARIANTE}
_SET_TIPOS_CANON: Set[str] = {_CANON_VARIANTE.get(x, x) for x in _TIPOS_VARIANTE}

UMBRAL_EMPAREJAMIENTO_DEFAULT: float = 0.45


def _descomponer_variante(variante: Optional[str]) -> Tuple[Set[str], Set[str]]:
    """Separa una variante en (conjunto_aromas, conjunto_tipos_fisicos)."""
    if not variante:
        return set(), set()
    partes = [p.strip().lower() for p in str(variante).split("|") if p.strip()]
    aromas = {p for p in partes if p in _SET_AROMAS_CANON}
    tipos = {p for p in partes if p in _SET_TIPOS_CANON}
    return aromas, tipos


def variante_compatible(var_a: Optional[str], var_b: Optional[str]) -> bool:
    """
    Evalúa compatibilidad de variante:
      - Si a uno de los anuncios le falta variante, no se rechaza.
      - Si ambos tienen aroma/fragancia, deben coincidir exactamente.
      - Si ambos tienen forma física (líquido, polvo, crema, barra, gel, etc.),
        deben compartir al menos una forma física.
    """
    if not var_a or not var_b:
        return True
    aromas_a, tipos_a = _descomponer_variante(var_a)
    aromas_b, tipos_b = _descomponer_variante(var_b)
    if aromas_a and aromas_b and aromas_a != aromas_b:
        return False
    if tipos_a and tipos_b and not (tipos_a & tipos_b):
        return False
    return True


def pasa_reglas_emparejamiento(
    atr_a: Dict[str, Any],
    atr_b: Dict[str, Any],
    tolerancia_contenido: float = 0.02,
) -> Tuple[bool, str]:
    """
    Reglas duras de emparejamiento entre dos anuncios:
      1. Ambos deben tener marca y contenido/unidad extraídos (no se inventan atributos).
      2. Misma marca unificada.
      3. Misma unidad (`mL`, `g` o `unidad`).
      4. Mismo `contenido_total` dentro de ±2 %.
      5. Mismo `n_unidades`.
      6. Variante compatible (si ambos la tienen).
    """
    ma = (atr_a.get("marca") or "").strip().lower()
    mb = (atr_b.get("marca") or "").strip().lower()
    ua = (atr_a.get("unidad") or "").strip()
    ub = (atr_b.get("unidad") or "").strip()
    ca = atr_a.get("contenido_total")
    cb = atr_b.get("contenido_total")
    na = int(atr_a.get("n_unidades") or 1)
    nb = int(atr_b.get("n_unidades") or 1)

    if not ma or not mb:
        return False, "falta_marca"
    if ca is None or cb is None or not ua or not ub:
        return False, "falta_contenido"
    if ma != mb:
        return False, "marca_distinta"
    if ua != ub:
        return False, "unidad_distinta"
    if na != nb:
        return False, "n_unidades_distinto"
    ca_f, cb_f = float(ca), float(cb)
    if ca_f <= 0 or cb_f <= 0:
        return False, "contenido_invalido"
    if abs(ca_f - cb_f) > tolerancia_contenido * max(ca_f, cb_f):
        return False, "contenido_fuera_tolerancia"
    if not variante_compatible(atr_a.get("variante"), atr_b.get("variante")):
        return False, "variante_incompatible"
    return True, "ok"


def emparejar_par_textos(
    texto_a: str,
    texto_b: str,
    gazetteer: Optional[Dict[str, Any]] = None,
    umbral: float = UMBRAL_EMPAREJAMIENTO_DEFAULT,
) -> Dict[str, Any]:
    """
    Evalúa si dos textos de producto son equivalentes (útil para pruebas unitarias
    sobre datos de juguete y verificación puntual).
    """
    tc_a = procesar_texto(texto_a, eliminar_stopwords=True, usar_stemming=False)
    tc_b = procesar_texto(texto_b, eliminar_stopwords=True, usar_stemming=False)

    if gazetteer is None:
        # Gazetteer mínimo de respaldo si se invoca sin BD
        marcas_toy = [
            "axion", "ariel", "fab", "fabuloso", "clorox", "blanqueador",
            "mr musculo", "scotch brite", "eterna", "ultralimp", "glade",
            "suavitel", "blancox", "vanish", "dersa", "task", "salvo",
        ]
        gazetteer = {
            "mapa_variante_a_canonica": {m: m for m in marcas_toy},
            "canonicas": sorted(marcas_toy, key=lambda x: (-len(x), x)),
        }

    ma = extraer_marca(tc_a, gazetteer)
    mb = extraer_marca(tc_b, gazetteer)
    ca, ua, na, cta, _ = extraer_contenido_unidad(texto_a)
    cb, ub, nb, ctb, _ = extraer_contenido_unidad(texto_b)
    va = extraer_variante(tc_a)
    vb = extraer_variante(tc_b)

    atr_a = {"marca": ma, "unidad": ua, "n_unidades": na, "contenido_total": cta, "variante": va}
    atr_b = {"marca": mb, "unidad": ub, "n_unidades": nb, "contenido_total": ctb, "variante": vb}
    ok, motivo = pasa_reglas_emparejamiento(atr_a, atr_b)

    vec = TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), sublinear_tf=True, norm="l2")
    X = vec.fit_transform([_dedup_corto(tc_a), _dedup_corto(tc_b)])
    sim = float((X[0].multiply(X[1])).sum())

    aceptado = bool(ok and sim >= umbral)
    return {
        "aceptado": aceptado,
        "puntaje": round(sim, 4),
        "motivo": "ok" if aceptado else (motivo if not ok else "bajo_umbral"),
        "atributos_a": atr_a,
        "atributos_b": atr_b,
    }


def obtener_estadisticas_no_emparejables(db_path: Path = DB_PATH) -> List[Dict[str, Any]]:
    """
    Reporta cuántos anuncios en alcance no pueden emparejarse por falta de marca
    o contenido extraído (sin inventar atributos), desglosado por comercio.
    """
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute("""
            SELECT c.nombre AS comercio,
                   at.marca, at.contenido_total, at.unidad
            FROM documentos_texto d
            JOIN anuncios a ON a.anuncio_id = d.anuncio_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            LEFT JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            WHERE d.en_alcance = 1
        """).fetchall()
    finally:
        conn.close()

    conteos: Dict[str, Counter] = defaultdict(Counter)
    for r in rows:
        com = r["comercio"]
        sin_m = not (r["marca"] and str(r["marca"]).strip())
        sin_c = (r["contenido_total"] is None) or (not r["unidad"])
        conteos[com]["total_en_alcance"] += 1
        if sin_m and sin_c:
            conteos[com]["sin_ambos"] += 1
            conteos[com]["sin_emparejar_atributos"] += 1
        elif sin_m:
            conteos[com]["solo_sin_marca"] += 1
            conteos[com]["sin_emparejar_atributos"] += 1
        elif sin_c:
            conteos[com]["solo_sin_contenido"] += 1
            conteos[com]["sin_emparejar_atributos"] += 1
        else:
            conteos[com]["emparejables"] += 1

    salida = []
    for com in sorted(conteos):
        c = conteos[com]
        tot = c["total_en_alcance"]
        salida.append({
            "comercio": com,
            "total_en_alcance": tot,
            "emparejables": c["emparejables"],
            "sin_emparejar_atributos": c["sin_emparejar_atributos"],
            "pct_sin_emparejar": round(100.0 * c["sin_emparejar_atributos"] / max(1, tot), 1),
            "solo_sin_marca": c["solo_sin_marca"],
            "solo_sin_contenido": c["solo_sin_contenido"],
            "sin_ambos": c["sin_ambos"],
        })
    return salida


def generar_candidatos_emparejamiento(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    top_k_bloqueo: int = 30,
) -> Dict[str, Any]:
    """
    Paso de bloqueo + reglas duras para el emparejamiento automático entre comercios.
    - NUNCA usa EAN, SKU, product_id_comercio ni la tabla `productos`.
    - Solo considera anuncios en alcance que tengan marca y contenido/unidad extraídos.
    - Bloqueo: para cada anuncio elegible, busca el top-k por coseno sobre el TF-IDF
      de caracteres (`char_wb` 3-5) de `texto_corto`, restringido a otros comercios.
    - Aplica las reglas duras (`pasa_reglas_emparejamiento`) y conserva, para cada par
      dirigido (anuncio -> otro comercio), el mejor candidato (máximo 1 equivalente por comercio).
    """
    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    X_char = art["X_char"]
    a2f = art["anuncio_a_fila"]

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        filas = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original,
                   at.marca, at.contenido, at.unidad, at.n_unidades,
                   at.contenido_total, at.variante
            FROM documentos_texto d
            JOIN anuncios a ON a.anuncio_id = d.anuncio_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            WHERE d.en_alcance = 1
            ORDER BY a.anuncio_id
        """).fetchall()
    finally:
        conn.close()

    atrs: Dict[int, Dict[str, Any]] = {}
    elegibles_por_com: Dict[str, List[int]] = defaultdict(list)
    for r in filas:
        aid = int(r["anuncio_id"])
        if aid not in a2f:
            continue
        d = dict(r)
        atrs[aid] = d
        if d["marca"] and str(d["marca"]).strip() and d["contenido_total"] is not None and d["unidad"]:
            elegibles_por_com[d["comercio"]].append(aid)

    comercios = sorted(elegibles_por_com.keys())
    # Similitud coseno sparse por bloque de comercio (solo otros comercios)
    mejor_por_anuncio_y_com: Dict[Tuple[int, str], Tuple[int, float]] = {}

    for i_c, com_a in enumerate(comercios):
        ids_a = elegibles_por_com[com_a]
        rows_a = [a2f[aid] for aid in ids_a]
        Xa = X_char[rows_a]

        for j_c in range(i_c + 1, len(comercios)):
            com_b = comercios[j_c]
            ids_b = elegibles_por_com[com_b]
            rows_b = [a2f[aid] for aid in ids_b]
            Xb = X_char[rows_b]

            # Producto sparse (|A| x |B|)
            S = (Xa @ Xb.T).tocsr()

            # Para cada anuncio en A, tomar top_k_bloqueo en B
            for idx_a, aid_a in enumerate(ids_a):
                ini, fin = S.indptr[idx_a], S.indptr[idx_a + 1]
                if ini == fin:
                    continue
                cols = S.indices[ini:fin]
                vals = S.data[ini:fin]
                if vals.size > top_k_bloqueo:
                    top_pos = np.argpartition(-vals, top_k_bloqueo)[:top_k_bloqueo]
                    cols = cols[top_pos]
                    vals = vals[top_pos]
                orden = np.argsort(-vals)
                atr_a = atrs[aid_a]
                for p in orden:
                    aid_b = ids_b[int(cols[p])]
                    sim = float(vals[p])
                    ok, _ = pasa_reglas_emparejamiento(atr_a, atrs[aid_b])
                    if ok:
                        prev_a = mejor_por_anuncio_y_com.get((aid_a, com_b))
                        if prev_a is None or sim > prev_a[1]:
                            mejor_por_anuncio_y_com[(aid_a, com_b)] = (aid_b, sim)
                        break

            # Simétrico: para cada anuncio en B, tomar top_k_bloqueo en A
            St = S.T.tocsr()
            for idx_b, aid_b in enumerate(ids_b):
                ini, fin = St.indptr[idx_b], St.indptr[idx_b + 1]
                if ini == fin:
                    continue
                cols = St.indices[ini:fin]
                vals = St.data[ini:fin]
                if vals.size > top_k_bloqueo:
                    top_pos = np.argpartition(-vals, top_k_bloqueo)[:top_k_bloqueo]
                    cols = cols[top_pos]
                    vals = vals[top_pos]
                orden = np.argsort(-vals)
                atr_b = atrs[aid_b]
                for p in orden:
                    aid_a = ids_a[int(cols[p])]
                    sim = float(vals[p])
                    ok, _ = pasa_reglas_emparejamiento(atr_b, atrs[aid_a])
                    if ok:
                        prev_b = mejor_por_anuncio_y_com.get((aid_b, com_a))
                        if prev_b is None or sim > prev_b[1]:
                            mejor_por_anuncio_y_com[(aid_b, com_a)] = (aid_a, sim)
                        break

    # Selección 1-a-1 (máximo un equivalente por comercio) ordenando pares candidatos por puntaje descendente
    # Conservamos pares donde ambos anuncios tienen el mismo mejor candidato o seleccionamos greedy 1-a-1 por par de comercios
    pares_candidatos: Dict[Tuple[int, int], float] = {}
    for (aid_src, _), (aid_dst, sim) in mejor_por_anuncio_y_com.items():
        par = (min(aid_src, aid_dst), max(aid_src, aid_dst))
        if par not in pares_candidatos or sim > pares_candidatos[par]:
            pares_candidatos[par] = sim

    # Garantizar estrictamente máximo 1 equivalente por (anuncio, comercio_destino)
    ordenados = sorted(pares_candidatos.items(), key=lambda x: (-x[1], x[0]))
    usado_en_com: Set[Tuple[int, str]] = set()
    pares_1a1: List[Dict[str, Any]] = []
    for (a, b), sim in ordenados:
        com_a = atrs[a]["comercio"]
        com_b = atrs[b]["comercio"]
        if (a, com_b) in usado_en_com or (b, com_a) in usado_en_com:
            continue
        usado_en_com.add((a, com_b))
        usado_en_com.add((b, com_a))
        pares_1a1.append({
            "anuncio_a": a,
            "anuncio_b": b,
            "comercio_a": com_a,
            "comercio_b": com_b,
            "puntaje": round(float(sim), 4),
        })

    return {
        "pares_candidatos_1a1": pares_1a1,
        "atributos_por_id": atrs,
        "no_emparejables": obtener_estadisticas_no_emparejables(db_path=db_path),
    }


def construir_referencia_evaluacion_emparejamiento(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
) -> Dict[str, Any]:
    """
    Construye la referencia de evaluación (SOLO para medir P/R/F1, nunca como entrada):
      - Todos los pares de los 8 comparables (`comparables_8`, 24 pares).
      - Pares entre comercios distintos con mismo EAN en alcance, excluyendo EAN sospechosos:
          1) EAN repetidos dentro de un mismo comercio (ambigüedad 1-a-N).
          2) Pares con nombres muy distintos / incompatibles (`sim_char < 0.15` y marca distinta,
             o diferencia de contenido >10 % cuando ambos se extrajeron).
    """
    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    X_char = art["X_char"]
    a2f = art["anuncio_a_fila"]

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original, a.ean, a.producto_id,
                   at.marca, at.contenido_total, at.unidad
            FROM documentos_texto d
            JOIN anuncios a ON a.anuncio_id = d.anuncio_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            LEFT JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            WHERE d.en_alcance = 1
        """).fetchall()
        c8_rows = conn.execute("""
            SELECT c8.producto_id, a.anuncio_id
            FROM comparables_8 c8
            JOIN anuncios a ON a.producto_id = c8.producto_id
            JOIN documentos_texto d ON d.anuncio_id = a.anuncio_id
            WHERE d.en_alcance = 1
        """).fetchall()
    finally:
        conn.close()

    by_id = {int(r["anuncio_id"]): dict(r) for r in rows}

    # Pares de los 8 comparables
    c8_grupos: Dict[int, List[int]] = defaultdict(list)
    for r in c8_rows:
        c8_grupos[int(r["producto_id"])].append(int(r["anuncio_id"]))
    pares_c8: Set[Tuple[int, int]] = set()
    for aids in c8_grupos.values():
        aids_s = sorted(aids)
        for i in range(len(aids_s)):
            for j in range(i + 1, len(aids_s)):
                pares_c8.add((aids_s[i], aids_s[j]))

    # Agrupar por EAN
    ean_com: Dict[str, Dict[str, List[int]]] = defaultdict(lambda: defaultdict(list))
    for aid, r in by_id.items():
        ean = (r["ean"] or "").strip()
        if ean and len(ean) >= 8 and ean.isdigit():
            ean_com[ean][r["comercio"]].append(aid)

    eans_repetidos_intra = [
        ean for ean, cd in ean_com.items()
        if len(cd) >= 2 and any(len(v) > 1 for v in cd.values())
    ]

    pares_ean_validos: Set[Tuple[int, int]] = set()
    pares_ean_excluidos_sospechosos: List[Dict[str, Any]] = []

    for ean, cd in ean_com.items():
        if len(cd) < 2:
            continue
        if any(len(v) > 1 for v in cd.values()):
            continue
        coms = sorted(cd.keys())
        for i in range(len(coms)):
            for j in range(i + 1, len(coms)):
                a, b = sorted((cd[coms[i]][0], cd[coms[j]][0]))
                if (a, b) in pares_c8:
                    pares_ean_validos.add((a, b))
                    continue
                ra, rb = by_id[a], by_id[b]
                fa, fb = a2f[a], a2f[b]
                sim = float((X_char[fa].multiply(X_char[fb])).sum())
                # Verificar señales fuertes de EAN sospechoso/corrupto
                ma, mb = (ra["marca"] or ""), (rb["marca"] or "")
                ca, cb = ra["contenido_total"], rb["contenido_total"]
                ua, ub = ra["unidad"], rb["unidad"]
                motivo_sosp = None
                if ma and mb and ma != mb and sim < 0.30:
                    motivo_sosp = f"marca_distinta_y_baja_sim ({ma} vs {mb}, sim={sim:.2f})"
                elif ca and cb and ua and ub and ua == ub and abs(ca - cb) > 0.15 * max(ca, cb) and sim < 0.35:
                    motivo_sosp = f"contenido_incompatible_y_baja_sim ({ca}{ua} vs {cb}{ub}, sim={sim:.2f})"
                elif ca and cb and ua and ub and ua != ub and sim < 0.25:
                    motivo_sosp = f"unidad_distinta_y_baja_sim ({ua} vs {ub}, sim={sim:.2f})"

                if motivo_sosp:
                    pares_ean_excluidos_sospechosos.append({
                        "ean": ean,
                        "anuncio_a": a,
                        "anuncio_b": b,
                        "nombre_a": ra["nombre_original"],
                        "nombre_b": rb["nombre_original"],
                        "motivo": motivo_sosp,
                    })
                else:
                    pares_ean_validos.add((a, b))

    referencia_total = pares_c8 | pares_ean_validos
    # También subconjunto evaluable (ambos anuncios tienen marca y contenido)
    referencia_evaluable = {
        (a, b) for (a, b) in referencia_total
        if by_id[a]["marca"] and by_id[b]["marca"]
        and by_id[a]["contenido_total"] is not None and by_id[b]["contenido_total"] is not None
        and by_id[a]["unidad"] and by_id[b]["unidad"]
    }

    return {
        "pares_c8": pares_c8,
        "pares_referencia": referencia_total,
        "pares_referencia_evaluable": referencia_evaluable,
        "eans_repetidos_intra_comercio": sorted(eans_repetidos_intra),
        "pares_ean_sospechosos_excluidos": pares_ean_excluidos_sospechosos,
    }


def evaluar_emparejamiento_umbrales(
    pares_candidatos_1a1: List[Dict[str, Any]],
    pares_referencia: Set[Tuple[int, int]],
    umbrales: Optional[List[float]] = None,
) -> List[Dict[str, Any]]:
    """Calcula Precisión, Recall y F1 para cada umbral de similitud textual."""
    if umbrales is None:
        umbrales = [round(0.20 + 0.05 * i, 2) for i in range(15)]  # 0.20 .. 0.90

    curva: List[Dict[str, Any]] = []
    for u in umbrales:
        prop = {
            (p["anuncio_a"], p["anuncio_b"])
            for p in pares_candidatos_1a1
            if p["puntaje"] >= u
        }
        tp = len(prop & pares_referencia)
        fp = len(prop - pares_referencia)
        fn = len(pares_referencia - prop)
        prec = tp / (tp + fp) if (tp + fp) > 0 else 0.0
        rec = tp / (tp + fn) if (tp + fn) > 0 else 0.0
        f1 = (2 * prec * rec / (prec + rec)) if (prec + rec) > 0 else 0.0
        curva.append({
            "umbral": u,
            "propuestos": len(prop),
            "tp": tp,
            "fp": fp,
            "fn": fn,
            "precision": round(prec, 4),
            "recall": round(rec, 4),
            "f1": round(f1, 4),
        })
    return curva


def contar_productos_agrupados_emparejamiento(
    pares: List[Dict[str, Any]],
    anuncio_a_comercio: Dict[int, str],
    ids_comparables_8: Set[int],
) -> Dict[str, Any]:
    """
    Agrupa pares propuestos en componentes conexos válidos (sin duplicar comercio
    en un grupo) y cuenta cuántos productos quedan en 3 comercios y en ≥2 comercios
    (total y nuevos fuera de los 8 comparables).
    """
    adj: Dict[int, List[int]] = defaultdict(list)
    nodos: Set[int] = set()
    for p in pares:
        a, b = int(p["anuncio_a"]), int(p["anuncio_b"])
        adj[a].append(b)
        adj[b].append(a)
        nodos.add(a)
        nodos.add(b)

    visitados: Set[int] = set()
    grupos_3 = []
    grupos_2 = []
    grupos_3_nuevos = []
    grupos_2_nuevos = []

    for n in sorted(nodos):
        if n in visitados:
            continue
        comp = []
        cola = [n]
        visitados.add(n)
        while cola:
            cur = cola.pop()
            comp.append(cur)
            for nxt in adj[cur]:
                if nxt not in visitados:
                    visitados.add(nxt)
                    cola.append(nxt)
        coms = {anuncio_a_comercio.get(x, "") for x in comp}
        es_c8 = any(x in ids_comparables_8 for x in comp)
        if len(coms) >= 3:
            grupos_3.append(comp)
            if not es_c8:
                grupos_3_nuevos.append(comp)
        elif len(coms) == 2:
            grupos_2.append(comp)
            if not es_c8:
                grupos_2_nuevos.append(comp)

    return {
        "productos_en_3_comercios": len(grupos_3),
        "productos_en_2_comercios": len(grupos_2),
        "productos_en_al_menos_2": len(grupos_3) + len(grupos_2),
        "nuevos_en_3_comercios": len(grupos_3_nuevos),
        "nuevos_en_al_menos_2": len(grupos_3_nuevos) + len(grupos_2_nuevos),
    }


def generar_linea_base_solo_similitud(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    top_k_bloqueo: int = 30,
) -> List[Dict[str, Any]]:
    """
    Línea base de emparejamiento SOLO con similitud textual (`char_wb` 3-5 sobre
    `texto_corto`), sin aplicar reglas duras de marca, contenido, unidad ni variante.
    Conserva máximo un equivalente por comercio (selección 1-a-1 greedy).
    """
    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    X_char = art["X_char"]
    a2f = art["anuncio_a_fila"]

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        filas = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio
            FROM documentos_texto d
            JOIN anuncios a ON a.anuncio_id = d.anuncio_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            WHERE d.en_alcance = 1
            ORDER BY a.anuncio_id
        """).fetchall()
    finally:
        conn.close()

    com_por_id: Dict[int, str] = {}
    ids_por_com: Dict[str, List[int]] = defaultdict(list)
    for r in filas:
        aid = int(r["anuncio_id"])
        if aid not in a2f:
            continue
        com_por_id[aid] = r["comercio"]
        ids_por_com[r["comercio"]].append(aid)

    comercios = sorted(ids_por_com.keys())
    mejor_dir: Dict[Tuple[int, str], Tuple[int, float]] = {}

    for i_c, com_a in enumerate(comercios):
        ids_a = ids_por_com[com_a]
        Xa = X_char[[a2f[aid] for aid in ids_a]]
        for j_c in range(i_c + 1, len(comercios)):
            com_b = comercios[j_c]
            ids_b = ids_por_com[com_b]
            Xb = X_char[[a2f[aid] for aid in ids_b]]
            S = (Xa @ Xb.T).tocsr()

            for idx_a, aid_a in enumerate(ids_a):
                ini, fin = S.indptr[idx_a], S.indptr[idx_a + 1]
                if ini == fin:
                    continue
                cols = S.indices[ini:fin]
                vals = S.data[ini:fin]
                p_best = int(np.argmax(vals))
                mejor_dir[(aid_a, com_b)] = (ids_b[int(cols[p_best])], float(vals[p_best]))

            St = S.T.tocsr()
            for idx_b, aid_b in enumerate(ids_b):
                ini, fin = St.indptr[idx_b], St.indptr[idx_b + 1]
                if ini == fin:
                    continue
                cols = St.indices[ini:fin]
                vals = St.data[ini:fin]
                p_best = int(np.argmax(vals))
                mejor_dir[(aid_b, com_a)] = (ids_a[int(cols[p_best])], float(vals[p_best]))

    pares_cand: Dict[Tuple[int, int], float] = {}
    for (src, _), (dst, sim) in mejor_dir.items():
        par = (min(src, dst), max(src, dst))
        if par not in pares_cand or sim > pares_cand[par]:
            pares_cand[par] = sim

    usado: Set[Tuple[int, str]] = set()
    salida: List[Dict[str, Any]] = []
    for (a, b), sim in sorted(pares_cand.items(), key=lambda x: (-x[1], x[0])):
        ca, cb = com_por_id[a], com_por_id[b]
        if (a, cb) in usado or (b, ca) in usado:
            continue
        usado.add((a, cb))
        usado.add((b, ca))
        salida.append({
            "anuncio_a": a,
            "anuncio_b": b,
            "comercio_a": ca,
            "comercio_b": cb,
            "puntaje": round(float(sim), 4),
        })
    return salida


def analizar_recall_comparables_8(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    umbral: float = UMBRAL_EMPAREJAMIENTO_DEFAULT,
) -> Dict[str, Any]:
    """
    Evalúa el recall exacto del método automático sobre los 24 pares de `comparables_8`
    y diagnostica la causa puntual de cada par no recuperado.
    """
    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    X_char = art["X_char"]
    a2f = art["anuncio_a_fila"]
    ref = construir_referencia_evaluacion_emparejamiento(db_path=db_path, modelos_dir=modelos_dir)

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        emp_map = {
            (int(r["anuncio_a"]), int(r["anuncio_b"])): float(r["puntaje"])
            for r in conn.execute("SELECT anuncio_a, anuncio_b, puntaje FROM emparejamientos_auto").fetchall()
        }
        meta = {
            int(r["anuncio_id"]): dict(r)
            for r in conn.execute("""
                SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original,
                       at.marca, at.unidad, at.n_unidades, at.contenido_total, at.variante
                FROM anuncios a
                JOIN comercios c ON c.comercio_id = a.comercio_id
                LEFT JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            """).fetchall()
        }
    finally:
        conn.close()

    recuperados = 0
    fallidos = []
    for a, b in sorted(ref["pares_c8"]):
        if (a, b) in emp_map:
            recuperados += 1
            continue
        ra, rb = meta[a], meta[b]
        sim = float((X_char[a2f[a]].multiply(X_char[a2f[b]])).sum())
        ok_regla, mot_regla = pasa_reglas_emparejamiento(ra, rb)
        if not ok_regla:
            causa = f"regla_dura ({mot_regla})"
        elif sim < umbral:
            causa = f"similitud_bajo_umbral (sim={sim:.3f} < {umbral:.2f})"
        else:
            causa = f"desplazado_por_1a1_o_bloqueo (sim={sim:.3f}, otro anuncio de igual marca/presentación obtuvo mayor similitud)"
        fallidos.append({
            "anuncio_a": a,
            "comercio_a": ra["comercio"],
            "nombre_a": ra["nombre_original"],
            "anuncio_b": b,
            "comercio_b": rb["comercio"],
            "nombre_b": rb["nombre_original"],
            "similitud": round(sim, 4),
            "causa": causa,
        })

    total = len(ref["pares_c8"])
    return {
        "total_pares_c8": total,
        "recuperados": recuperados,
        "recall_c8": round(recuperados / max(1, total), 4),
        "fallidos": fallidos,
    }


def crear_tabla_emparejamientos_auto(conn: sqlite3.Connection) -> None:
    """Crea la tabla `emparejamientos_auto` (con `fuente_validacion`) si no existe."""
    conn.execute("""
        CREATE TABLE IF NOT EXISTS emparejamientos_auto (
            anuncio_a INTEGER NOT NULL,
            anuncio_b INTEGER NOT NULL,
            puntaje REAL NOT NULL,
            metodo TEXT NOT NULL,
            estado TEXT NOT NULL CHECK (estado IN ('propuesta', 'validada', 'rechazada')),
            fecha TEXT NOT NULL,
            fuente_validacion TEXT,
            PRIMARY KEY (anuncio_a, anuncio_b),
            FOREIGN KEY (anuncio_a) REFERENCES anuncios(anuncio_id),
            FOREIGN KEY (anuncio_b) REFERENCES anuncios(anuncio_id)
        );
    """)
    # Migración segura si la tabla ya existía sin `fuente_validacion`
    cols = {r[1] for r in conn.execute("PRAGMA table_info(emparejamientos_auto)").fetchall()}
    if "fuente_validacion" not in cols:
        conn.execute("ALTER TABLE emparejamientos_auto ADD COLUMN fuente_validacion TEXT;")
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_emp_auto_estado ON emparejamientos_auto(estado);"
    )


def aplicar_revisiones_pares_csv(
    db_path: Path = DB_PATH,
    ruta_csv: Path = BASE_DIR / "pares_revisados.csv",
) -> Dict[str, int]:
    """
    Lee `pares_revisados.csv` y actualiza en `emparejamientos_auto` el campo `estado`
    a `'validada'` o `'rechazada'` (y `fuente_validacion = 'revisión manual Taller 4'`)
    únicamente para las filas donde el usuario haya marcado la columna `correcto`.
    """
    ruta = Path(ruta_csv)
    if not ruta.exists():
        return {"validadas": 0, "rechazadas": 0, "pendientes": 0}

    validadas = 0
    rechazadas = 0
    pendientes = 0

    conn = sqlite3.connect(db_path)
    try:
        crear_tabla_emparejamientos_auto(conn)
        with open(ruta, "r", encoding="utf-8", newline="") as f:
            for row in csv.DictReader(f):
                val = _norm_valor_ref(row.get("correcto"))
                if val == "":
                    pendientes += 1
                    continue
                a = int(row["anuncio_a"])
                b = int(row["anuncio_b"])
                a, b = min(a, b), max(a, b)
                if val in {"1", "si", "true", "yes", "correcto", "ok", "validada"}:
                    estado = "validada"
                    validadas += 1
                elif val in {"0", "no", "false", "incorrecto", "rechazada"}:
                    estado = "rechazada"
                    rechazadas += 1
                else:
                    pendientes += 1
                    continue
                conn.execute(
                    """
                    UPDATE emparejamientos_auto
                    SET estado = ?, fuente_validacion = 'revisión manual Taller 4'
                    WHERE anuncio_a = ? AND anuncio_b = ?
                    """,
                    (estado, a, b),
                )
        conn.commit()
    finally:
        conn.close()
    return {"validadas": validadas, "rechazadas": rechazadas, "pendientes": pendientes}


def construir_emparejamientos_auto(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    umbral: float = UMBRAL_EMPAREJAMIENTO_DEFAULT,
    top_k_bloqueo: int = 30,
    ruta_pares_csv: Path = BASE_DIR / "pares_revisados.csv",
) -> Dict[str, Any]:
    """
    Ejecuta el emparejamiento automático, persiste los pares que superan `umbral` en
    `emparejamientos_auto`, marca los pares pertenecientes a los 8 comparables como
    `'validada'` con `fuente_validacion = 'revisión manual Taller 1'`, y aplica las
    revisiones manuales de `pares_revisados.csv` si existen.
    """
    from datetime import datetime, timezone

    gen = generar_candidatos_emparejamiento(
        db_path=db_path, modelos_dir=modelos_dir, top_k_bloqueo=top_k_bloqueo
    )
    pares_todos = gen["pares_candidatos_1a1"]
    pares_sel = [p for p in pares_todos if p["puntaje"] >= umbral]

    fecha_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    metodo = f"char_tfidf_3_5+reglas_duras@u={umbral:.2f}"

    conn = sqlite3.connect(db_path)
    try:
        crear_tabla_emparejamientos_auto(conn)
        c8_rows = conn.execute("""
            SELECT c8.producto_id, a.anuncio_id
            FROM comparables_8 c8
            JOIN anuncios a ON a.producto_id = c8.producto_id
        """).fetchall()
        c8_por_prod: Dict[int, List[int]] = defaultdict(list)
        ids_c8: Set[int] = set()
        for pid, aid in c8_rows:
            c8_por_prod[int(pid)].append(int(aid))
            ids_c8.add(int(aid))
        pares_c8: Set[Tuple[int, int]] = set()
        for aids in c8_por_prod.values():
            aids_s = sorted(aids)
            for i in range(len(aids_s)):
                for j in range(i + 1, len(aids_s)):
                    pares_c8.add((aids_s[i], aids_s[j]))

        registros_ins = []
        validados_t1 = 0
        for p in pares_sel:
            par = (int(p["anuncio_a"]), int(p["anuncio_b"]))
            if par in pares_c8:
                estado = "validada"
                fuente = "revisión manual Taller 1"
                validados_t1 += 1
            else:
                estado = "propuesta"
                fuente = None
            registros_ins.append((par[0], par[1], p["puntaje"], metodo, estado, fecha_iso, fuente))

        conn.execute("DELETE FROM emparejamientos_auto;")
        conn.executemany(
            """
            INSERT INTO emparejamientos_auto (
                anuncio_a, anuncio_b, puntaje, metodo, estado, fecha, fuente_validacion
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            registros_ins,
        )
        conn.commit()
    finally:
        conn.close()

    rev = aplicar_revisiones_pares_csv(db_path=db_path, ruta_csv=ruta_pares_csv)
    anuncio_a_com = {aid: d["comercio"] for aid, d in gen["atributos_por_id"].items()}
    agrup = contar_productos_agrupados_emparejamiento(pares_sel, anuncio_a_com, ids_c8)

    return {
        "umbral": umbral,
        "metodo": metodo,
        "total_candidatos_1a1": len(pares_todos),
        "pares_propuestos": len(pares_sel),
        "validados_taller1": validados_t1,
        "revisiones": rev,
        "agrupacion": agrup,
        "no_emparejables": gen["no_emparejables"],
        "pares_candidatos_1a1": pares_todos,
        "pares_seleccionados": pares_sel,
    }


def generar_pares_revisados_csv(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    ruta_csv: Path = BASE_DIR / "pares_revisados.csv",
    umbral: float = UMBRAL_EMPAREJAMIENTO_DEFAULT,
    seed: int = 42,
) -> Path:
    """
    Genera `pares_revisados.csv` con 40 pares propuestos fuera de los 8 comparables:
      - 15 de puntaje alto = 5 productos con trío completo (A-B, A-C, B-C en los 3 comercios)
        para que al validarlos puedan agregarse directamente a la canasta;
      - 15 cerca del umbral;
      - 10 donde el método y el EAN no coinciden.
    La columna `correcto` queda completamente VACÍA para que la llene el usuario.
    """
    import random

    rng = random.Random(seed)
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        rows_emp = conn.execute("""
            SELECT ea.anuncio_a, ea.anuncio_b, ea.puntaje
            FROM emparejamientos_auto ea
            ORDER BY ea.puntaje DESC, ea.anuncio_a, ea.anuncio_b
        """).fetchall()
        ids_c8 = {
            int(r[0]) for r in conn.execute(
                "SELECT a.anuncio_id FROM anuncios a JOIN comparables_8 c8 ON c8.producto_id = a.producto_id"
            ).fetchall()
        }
        meta = {
            int(r["anuncio_id"]): dict(r)
            for r in conn.execute("""
                SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original, a.ean, a.url,
                       at.marca, at.contenido, at.unidad, at.n_unidades, at.contenido_total, at.variante,
                       v.precio_actual, v.disponibilidad
                FROM anuncios a
                JOIN comercios c ON c.comercio_id = a.comercio_id
                LEFT JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
                LEFT JOIN v_ultimo_precio v ON v.anuncio_id = a.anuncio_id
            """).fetchall()
        }
    finally:
        conn.close()

    def _mismo_ean(a: int, b: int) -> bool:
        ea = (meta[a].get("ean") or "").strip()
        eb = (meta[b].get("ean") or "").strip()
        return bool(ea and eb and ea == eb)

    def _tiene_precio_activo(aid: int) -> bool:
        m = meta[aid]
        return str(m.get("disponibilidad") or "").lower() != "agotado" and m.get("precio_actual") is not None and float(m["precio_actual"]) > 0

    fuera_c8 = [
        (int(r["anuncio_a"]), int(r["anuncio_b"]), float(r["puntaje"]), _mismo_ean(int(r["anuncio_a"]), int(r["anuncio_b"])))
        for r in rows_emp
        if int(r["anuncio_a"]) not in ids_c8 and int(r["anuncio_b"]) not in ids_c8
    ]
    edge_score = {(a, b): sc for a, b, sc, _ in fuera_c8}
    adj_fuera: Dict[int, Set[int]] = defaultdict(set)
    for a, b, _, _ in fuera_c8:
        adj_fuera[a].add(b)
        adj_fuera[b].add(a)

    # 1. Encontrar todos los tríos completos (triángulos A-B, A-C, B-C en 3 comercios distintos)
    trios: List[Tuple[int, float, Tuple[int, int, int]]] = []
    nodos_ord = sorted(adj_fuera.keys())
    for i, a in enumerate(nodos_ord):
        for b in sorted(x for x in adj_fuera[a] if x > a):
            comunes = adj_fuera[a] & adj_fuera[b]
            for c in sorted(x for x in comunes if x > b):
                coms_3 = {meta[a]["comercio"], meta[b]["comercio"], meta[c]["comercio"]}
                if len(coms_3) == 3:
                    p1, p2, p3 = (a, b), (a, c), (b, c)
                    sc_min = min(edge_score[p1], edge_score[p2], edge_score[p3])
                    sc_avg = (edge_score[p1] + edge_score[p2] + edge_score[p3]) / 3.0
                    activos = int(_tiene_precio_activo(a) and _tiene_precio_activo(b) and _tiene_precio_activo(c))
                    trios.append((activos, round(sc_avg, 4), (a, b, c)))

    # Priorizar tríos con precio activo en los 3 comercios y mayor similitud promedio, sin compartir nodos
    trios.sort(key=lambda x: (-x[0], -x[1], x[2]))
    usados_pares: Set[Tuple[int, int]] = set()
    usados_nodos_trio: Set[int] = set()
    seleccion: List[Tuple[str, int, int, float, bool]] = []
    n_trios = 0

    for _, _, (a, b, c) in trios:
        if n_trios >= 5:
            break
        if {a, b, c} & usados_nodos_trio:
            continue
        n_trios += 1
        usados_nodos_trio.update((a, b, c))
        for x, y in ((a, b), (a, c), (b, c)):
            usados_pares.add((x, y))
            seleccion.append((f"puntaje_alto_trio_{n_trios}", x, y, edge_score[(x, y)], _mismo_ean(x, y)))

    # 2. 10 pares donde el método y el EAN NO coinciden
    pool_dif = [x for x in fuera_c8 if not x[3] and (x[0], x[1]) not in usados_pares]
    rng.shuffle(pool_dif)
    for a, b, sc, me in pool_dif[:10]:
        usados_pares.add((a, b))
        seleccion.append(("difiere_ean", a, b, sc, me))

    # 3. 15 pares cerca del umbral
    pool_cerca = [x for x in fuera_c8 if (x[0], x[1]) not in usados_pares]
    pool_cerca.sort(key=lambda x: (abs(x[2] - umbral), x[0], x[1]))
    banda_cerca = pool_cerca[:45]
    rng.shuffle(banda_cerca)
    for a, b, sc, me in banda_cerca[:15]:
        usados_pares.add((a, b))
        seleccion.append(("cerca_umbral", a, b, sc, me))

    def _orden_grupo(grp: str) -> Tuple[int, str]:
        if grp.startswith("puntaje_alto"):
            return (0, grp)
        if grp == "cerca_umbral":
            return (1, grp)
        return (2, grp)

    seleccion.sort(key=lambda x: (_orden_grupo(x[0]), -x[3]))

    def _fmt_pres(m: Dict[str, Any]) -> str:
        ct, u, nu = m.get("contenido_total"), m.get("unidad"), m.get("n_unidades")
        if ct is None or not u:
            return ""
        nu_s = f" (x{nu})" if nu and int(nu) > 1 else ""
        return f"{ct:g} {u}{nu_s}"

    def _fmt_precio(m: Dict[str, Any]) -> str:
        if str(m.get("disponibilidad") or "").lower() == "agotado" or m.get("precio_actual") is None:
            return "Agotado"
        return str(int(round(float(m["precio_actual"]))))

    columnas = [
        "par_id", "grupo_muestra",
        "anuncio_a", "comercio_a", "nombre_a", "marca_a", "presentacion_a", "variante_a", "precio_a", "url_a",
        "anuncio_b", "comercio_b", "nombre_b", "marca_b", "presentacion_b", "variante_b", "precio_b", "url_b",
        "puntaje", "coincide_ean", "correcto",
    ]
    ruta = Path(ruta_csv)
    with open(ruta, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=columnas, delimiter=",")
        writer.writeheader()
        for idx, (grp, a, b, sc, me) in enumerate(seleccion, start=1):
            ma_d, mb_d = meta[a], meta[b]
            writer.writerow({
                "par_id": idx,
                "grupo_muestra": grp,
                "anuncio_a": a,
                "comercio_a": ma_d["comercio"],
                "nombre_a": ma_d["nombre_original"],
                "marca_a": ma_d.get("marca") or "",
                "presentacion_a": _fmt_pres(ma_d),
                "variante_a": ma_d.get("variante") or "",
                "precio_a": _fmt_precio(ma_d),
                "url_a": ma_d.get("url") or "",
                "anuncio_b": b,
                "comercio_b": mb_d["comercio"],
                "nombre_b": mb_d["nombre_original"],
                "marca_b": mb_d.get("marca") or "",
                "presentacion_b": _fmt_pres(mb_d),
                "variante_b": mb_d.get("variante") or "",
                "precio_b": _fmt_precio(mb_d),
                "url_b": mb_d.get("url") or "",
                "puntaje": round(sc, 4),
                "coincide_ean": "si" if me else "no",
                "correcto": "",
            })
    return ruta


# =====================================================================
# FASE 6: MODELADO DE TEMAS / CLUSTERING JERÁRQUICO DE 2 NIVELES (LSA + K-MEANS)
# =====================================================================

K_TEMAS_DEFAULT: int = 13
UMBRAL_SUBCLUSTERING: int = 1000
K_SUB_DEFAULT: int = 5

NOMBRES_TEMAS_NIVEL1: Dict[int, str] = {
    0: "Limpiapisos",
    1: "Detergentes líquidos para ropa",
    2: "Limpiadores multiusos y de superficies",
    3: "Bolsas de basura y reciclaje",
    4: "Lavalozas líquidos y en crema",
    5: "Blanqueadores y desinfectantes con cloro",
    6: "Ceras y brilladores para pisos",
    7: "Esponjas y fibras de cocina",
    8: "Detergentes en polvo",
    9: "Líquidos varios, ambientadores y jabones (Nivel 1)",
    10: "Guantes domésticos y de cocina",
    11: "Traperos y repuestos de microfibra",
    12: "Implementos, quitamanchas y accesorios (Nivel 1)",
}

NOMBRES_TEMAS_NIVEL2: Dict[Tuple[int, int], str] = {
    (9, 0): "Limpiavidrios",
    (9, 1): "Desinfectantes de baño y lavaplatos líquidos",
    (9, 2): "Ambientadores y aromatizantes",
    (9, 3): "Desengrasantes, quitagrasa y esponjillas",
    (9, 4): "Jabones en barra y líquidos",
    (12, 0): "Escobas y desmanchadores de ropa",
    (12, 1): "Paños de microfibra y desechables de mesa",
    (12, 2): "Quitamanchas de ropa (líquido y polvo)",
    (12, 3): "Trapeadores, baldes y accesorios de hogar",
    (12, 4): "Cepillos sanitarios y multiusos",
}

_CONSERVAR_TEMAS: Set[str] = {
    "limpia", "limpio", "blanco", "negro", "verde", "azul", "hogar", "casa",
    "agua", "aire", "pino", "limon", "coco", "floral", "lavanda", "aroma",
    "cloro", "jabon", "crema", "polvo", "gel", "spray", "extra", "ultra",
    "super", "total", "max", "bio", "eco", "natural", "original", "multiusos",
    "multiuso", "bolsa", "bolsas", "esponja", "trapero", "escoba", "guante",
    "cera", "piso", "pisos", "ropa", "cocina", "bano", "vidrios", "plato",
    "vaso", "cubierto", "papel", "limpiapisos", "limpiavidrios", "lavaloza",
    "lavalozas", "lavaplatos", "quitamanchas", "quitagrasa", "microfibra",
    "ambientador", "ambientadores", "insecticida", "blanqueador",
}

_STOP_TEMAS_EXTRA: Set[str] = {
    "con", "para", "sin", "no", "mas", "libre", "extra", "doble", "triple",
    "anti", "producto", "uso", "ideal", "dias", "todos", "lote", "unidad",
    "unidades", "und", "unds", "pack", "combo", "oferta", "precio", "especial",
    "marca", "propia", "nueva", "nuevo", "grande", "pequeno", "mediano",
}


def crear_tabla_temas_anuncio(conn: sqlite3.Connection) -> None:
    """Crea la tabla `temas_anuncio` si no existe."""
    conn.execute("""
        CREATE TABLE IF NOT EXISTS temas_anuncio (
            anuncio_id INTEGER PRIMARY KEY,
            tema_id INTEGER NOT NULL,
            nombre_tema TEXT NOT NULL,
            FOREIGN KEY (anuncio_id) REFERENCES anuncios(anuncio_id)
        );
    """)
    conn.execute("CREATE INDEX IF NOT EXISTS idx_temas_tema_id ON temas_anuncio(tema_id);")


def construir_temas_anuncio(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    k: int = K_TEMAS_DEFAULT,
    k_sub: int = K_SUB_DEFAULT,
    umbral_subclustering: int = UMBRAL_SUBCLUSTERING,
    n_componentes_lsa: int = 120,
    evaluar_rango_k: bool = True,
) -> Dict[str, Any]:
    """
    Clustering jerárquico de 2 niveles sobre TF-IDF temático + LSA (`TruncatedSVD`
    120 componentes + normalización L2) + K-means:
      - Nivel 1: K-means (`k = 13`) sobre todos los anuncios en alcance.
      - Nivel 2: para cada grupo heterogéneo con más de `umbral_subclustering`
        anuncios (>1.000), se vuelve a aplicar K-means (`k_sub = 5`) sobre la misma
        representación LSA para separar subfamilias propias (ambientadores,
        quitamanchas, limpiavidrios, cepillos, etc.).
    Guarda `temas_resumen.json` en `modelos/` y puebla `temas_anuncio`.
    """
    from sklearn.cluster import KMeans
    from sklearn.decomposition import TruncatedSVD
    from sklearn.metrics import silhouette_score
    from sklearn.preprocessing import Normalizer

    modelos_dir = Path(modelos_dir)
    modelos_dir.mkdir(parents=True, exist_ok=True)

    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    marcas_toks: Set[str] = set()
    for m in art["marcas_set"]:
        for t in m.split():
            if len(t) >= 3 and t not in _CONSERVAR_TEMAS:
                marcas_toks.add(t)
    stop_tema = _STOP_TEMAS_EXTRA | marcas_toks

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute("""
            SELECT d.anuncio_id, c.nombre AS comercio, a.nombre_original,
                   a.categoria_original, d.texto_corto, d.texto_largo
            FROM documentos_texto d
            JOIN anuncios a ON a.anuncio_id = d.anuncio_id
            JOIN comercios c ON c.comercio_id = a.comercio_id
            WHERE d.en_alcance = 1
            ORDER BY d.anuncio_id
        """).fetchall()
    finally:
        conn.close()

    def _limpiar_toks_tema(txt: str) -> str:
        return " ".join(
            t for t in tokenizar(txt)
            if t.isalpha() and len(t) >= 3 and t not in stop_tema
        )

    anuncio_ids = [int(r["anuncio_id"]) for r in rows]
    tc = [_limpiar_toks_tema(_dedup_corto(r["texto_corto"])) for r in rows]
    td = [_limpiar_toks_tema(_extraer_texto_desc(r["texto_corto"], r["texto_largo"])) for r in rows]

    vec_c = TfidfVectorizer(
        ngram_range=(1, 2), min_df=5, max_df=0.60, sublinear_tf=True, norm="l2", dtype=np.float32
    )
    Xc = vec_c.fit_transform(tc).tocsr()
    vec_d = TfidfVectorizer(
        ngram_range=(1, 1), min_df=8, max_df=0.50, sublinear_tf=True, norm="l2", dtype=np.float32
    )
    Xd = vec_d.fit_transform(td).tocsr()
    X_tema = sparse.hstack([Xc, Xd * 0.35], format="csr")
    feat_c = np.asarray(vec_c.get_feature_names_out())

    n_comp = min(n_componentes_lsa, X_tema.shape[1] - 1, X_tema.shape[0] - 1)
    svd = TruncatedSVD(n_components=n_comp, random_state=42)
    X_lsa = Normalizer(copy=False).fit_transform(svd.fit_transform(X_tema))
    var_exp = round(float(svd.explained_variance_ratio_.sum()), 4)

    # Nivel 1: barrido de k + ajuste elegido
    curva_k: List[Dict[str, Any]] = []
    km1_elegido = None
    lab1 = None
    rango_k = range(6, 15) if evaluar_rango_k else [k]
    for k_i in rango_k:
        km = KMeans(n_clusters=k_i, random_state=42, n_init=10)
        lab = km.fit_predict(X_lsa)
        sil = float(silhouette_score(X_lsa, lab, metric="cosine", sample_size=min(3000, len(rows)), random_state=42))
        curva_k.append({
            "k": int(k_i),
            "silueta_coseno": round(sil, 4),
            "inercia": round(float(km.inertia_), 2),
        })
        if k_i == k:
            km1_elegido = km
            lab1 = lab

    if km1_elegido is None:
        km1_elegido = KMeans(n_clusters=k, random_state=42, n_init=10)
        lab1 = km1_elegido.fit_predict(X_lsa)

    # Nivel 2: subdividir clusters heterogéneos > umbral_subclustering usando la misma representación X_lsa
    final_tema_id = np.full(len(rows), -1, dtype=np.int32)
    final_tema_nom: List[str] = [""] * len(rows)
    detalle_temas: List[Dict[str, Any]] = []
    curvas_nivel2: Dict[str, List[Dict[str, Any]]] = {}

    next_id = 0

    def _registrar_grupo(idx_arr: np.ndarray, centro_vec: np.ndarray, nombre: str, nivel: int, padre: Optional[str]) -> None:
        nonlocal next_id
        tid = next_id
        next_id += 1
        final_tema_id[idx_arr] = tid
        for pos_i in idx_arr:
            final_tema_nom[int(pos_i)] = nombre

        mean_v = np.asarray(Xc[idx_arr].mean(axis=0)).ravel()
        top_terms = [str(feat_c[j]) for j in np.argsort(-mean_v)[:10]]
        c_norm = centro_vec / (np.linalg.norm(centro_vec) + 1e-12)
        sims = X_lsa[idx_arr] @ c_norm
        top_ej = [
            {
                "anuncio_id": anuncio_ids[int(i)],
                "comercio": rows[int(i)]["comercio"],
                "nombre_original": rows[int(i)]["nombre_original"],
            }
            for i in idx_arr[np.argsort(-sims)[:5]]
        ]
        coms_cnt = Counter(rows[int(i)]["comercio"] for i in idx_arr)
        detalle_temas.append({
            "tema_id": int(tid),
            "nombre_tema": nombre,
            "nivel": int(nivel),
            "tema_padre": padre,
            "n_anuncios": int(len(idx_arr)),
            "por_comercio": dict(sorted(coms_cnt.items())),
            "terminos_top10": top_terms,
            "ejemplos_top5": top_ej,
        })

    for cid in range(k):
        idx = np.flatnonzero(lab1 == cid)
        nom_l1 = NOMBRES_TEMAS_NIVEL1.get(cid, f"Tema {cid}")
        if len(idx) <= umbral_subclustering:
            _registrar_grupo(idx, km1_elegido.cluster_centers_[cid], nom_l1, nivel=1, padre=None)
        else:
            X_sub = X_lsa[idx]
            curva_s = []
            km2_sel = None
            lab2_sel = None
            rango_s = range(3, 8) if evaluar_rango_k else [k_sub]
            for ks in rango_s:
                km2 = KMeans(n_clusters=ks, random_state=42, n_init=10)
                l2 = km2.fit_predict(X_sub)
                sil2 = float(silhouette_score(X_sub, l2, metric="cosine", sample_size=min(2000, len(idx)), random_state=42))
                curva_s.append({"k_sub": int(ks), "silueta_coseno": round(sil2, 4), "inercia": round(float(km2.inertia_), 2)})
                if ks == k_sub:
                    km2_sel = km2
                    lab2_sel = l2
            if km2_sel is None:
                km2_sel = KMeans(n_clusters=k_sub, random_state=42, n_init=10)
                lab2_sel = km2_sel.fit_predict(X_sub)
            curvas_nivel2[f"L1-T{cid} ({nom_l1}, n={len(idx)})"] = curva_s
            for scid in range(k_sub):
                sub_global = idx[np.flatnonzero(lab2_sel == scid)]
                nom_l2 = NOMBRES_TEMAS_NIVEL2.get((cid, scid), f"{nom_l1} — Subgrupo {scid}")
                _registrar_grupo(sub_global, km2_sel.cluster_centers_[scid], nom_l2, nivel=2, padre=nom_l1)

    conn = sqlite3.connect(db_path)
    try:
        crear_tabla_temas_anuncio(conn)
        conn.execute("DELETE FROM temas_anuncio;")
        conn.executemany(
            "INSERT INTO temas_anuncio (anuncio_id, tema_id, nombre_tema) VALUES (?, ?, ?)",
            [(anuncio_ids[i], int(final_tema_id[i]), final_tema_nom[i]) for i in range(len(anuncio_ids))],
        )
        conn.commit()
    finally:
        conn.close()

    resumen = {
        "metodo": "Clustering jerárquico de 2 niveles (LSA 120 + K-means)",
        "k_nivel1": int(k),
        "k_sub_nivel2": int(k_sub),
        "k_elegido": int(len(detalle_temas)),
        "umbral_subclustering": int(umbral_subclustering),
        "n_componentes_lsa": int(n_comp),
        "varianza_explicada": var_exp,
        "dimension_tfidf_tema": [int(X_tema.shape[0]), int(X_tema.shape[1])],
        "curva_k": curva_k,
        "curvas_nivel2": curvas_nivel2,
        "temas": detalle_temas,
    }
    (modelos_dir / "temas_resumen.json").write_text(
        json.dumps(resumen, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    return resumen


# =====================================================================
# FASE 7: EVALUACIÓN DEL BUSCADOR (8 CONSULTAS Y MÉTRICAS @5)
# =====================================================================

CONSULTAS_EVALUACION_FASE7: Tuple[Tuple[str, str], ...] = (
    ("1. Literal", "lavaplatos axion limon"),
    ("2. Sinónimo / abreviatura", "jabon en polvo"),
    ("3. Con errores de digitación", "detrgente liquido arial"),
    ("4. Con presentación (en alcance)", "limpiapisos 2 litros"),
    ("5. General", "ambientadores"),
    ("6. Específica", "fabuloso lavanda 1000 ml"),
    ("7. Fuera de la categoría", "arroz diana 500 g"),
    ("8. Fallo esperado en alguna estrategia", "limpiador de pisos sin cloro"),
    ("9. Adicional fuera de categoría (antes #4)", "suavizante 1 litro"),
)


def generar_evaluacion_consultas_csv(
    modelos_dir: Path = MODELOS_DIR,
    ruta_csv: Path = BASE_DIR / "evaluacion_consultas.csv",
    estrategias: Tuple[str, ...] = ("tfidf", "bm25", "hibrida"),
    top_k: int = 5,
) -> Path:
    """
    Ejecuta las 8 consultas fijadas a priori en cada estrategia y escribe
    `evaluacion_consultas.csv` con columnas `(consulta, estrategia, posicion, anuncio_id, relevante)`
    y `relevante` VACÍO para que lo diligencie el usuario.
    """
    art = cargar_artefactos_busqueda(modelos_dir=modelos_dir)
    filas = []
    for _, consulta in CONSULTAS_EVALUACION_FASE7:
        for est in estrategias:
            res = buscar_productos(
                consulta=consulta,
                artefactos=art,
                estrategia=est,
                top_k=top_k,
                usar_correccion=True,
                usar_sinonimos=True,
            )
            for item in res["resultados"]:
                filas.append({
                    "consulta": consulta,
                    "estrategia": est,
                    "posicion": int(item["posicion"]),
                    "anuncio_id": int(item["anuncio_id"]),
                    "relevante": "",
                })

    ruta = Path(ruta_csv)
    with open(ruta, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(
            f,
            fieldnames=["consulta", "estrategia", "posicion", "anuncio_id", "relevante"],
            delimiter=",",
        )
        writer.writeheader()
        writer.writerows(filas)
    return ruta


def evaluar_consultas_metricas(
    ruta_csv: Path = BASE_DIR / "evaluacion_consultas.csv",
    k: int = 5,
) -> Dict[str, Any]:
    """
    Calcula Precision@5, MRR@5 y nDCG@5 por consulta y por estrategia a partir
    de las etiquetas manuales en `evaluacion_consultas.csv`. Ignora filas sin etiquetar.
    """
    import math

    ruta = Path(ruta_csv)
    if not ruta.exists():
        return {"resumen_estrategia": [], "detalle_consulta": [], "filas_etiquetadas": 0, "filas_totales": 0}

    grupos: Dict[Tuple[str, str], List[Tuple[int, int]]] = defaultdict(list)
    totales = 0
    etiquetadas = 0

    with open(ruta, "r", encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            totales += 1
            val = _norm_valor_ref(row.get("relevante"))
            if val in {"1", "si", "true"}:
                rel = 1
            elif val in {"0", "no", "false"}:
                rel = 0
            else:
                continue
            etiquetadas += 1
            grupos[(row["consulta"], row["estrategia"])].append((int(row["posicion"]), rel))

    detalle: List[Dict[str, Any]] = []
    por_est: Dict[str, List[Dict[str, float]]] = defaultdict(list)

    for (consulta, est), pares in sorted(grupos.items()):
        pares.sort(key=lambda x: x[0])
        rels = [rel for _, rel in pares[:k]]
        if not rels:
            continue
        p_at_k = sum(rels) / float(k)
        mrr = 0.0
        for pos_idx, rel in enumerate(rels, start=1):
            if rel == 1:
                mrr = 1.0 / pos_idx
                break
        dcg = sum(rel / math.log2(pos_idx + 1) for pos_idx, rel in enumerate(rels, start=1))
        ideal_rels = sorted(rels, reverse=True)
        idcg = sum(rel / math.log2(pos_idx + 1) for pos_idx, rel in enumerate(ideal_rels, start=1))
        ndcg = (dcg / idcg) if idcg > 0 else 0.0

        rec = {
            "consulta": consulta,
            "estrategia": est,
            "n_etiquetados": len(rels),
            "relevantes": sum(rels),
            "precision_at_5": round(p_at_k, 4),
            "mrr_at_5": round(mrr, 4),
            "ndcg_at_5": round(ndcg, 4),
        }
        detalle.append(rec)
        por_est[est].append(rec)

    resumen: List[Dict[str, Any]] = []
    for est, items in sorted(por_est.items()):
        resumen.append({
            "estrategia": est,
            "consultas_evaluadas": len(items),
            "precision_at_5_media": round(float(np.mean([x["precision_at_5"] for x in items])), 4),
            "mrr_at_5_media": round(float(np.mean([x["mrr_at_5"] for x in items])), 4),
            "ndcg_at_5_media": round(float(np.mean([x["ndcg_at_5"] for x in items])), 4),
        })

    return {
        "resumen_estrategia": resumen,
        "detalle_consulta": detalle,
        "filas_etiquetadas": etiquetadas,
        "filas_totales": totales,
    }
