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
import unicodedata
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

from rapidfuzz import fuzz
from rapidfuzz.distance import Levenshtein

try:
    import snowballstemmer
    _SPANISH_STEMMER = snowballstemmer.stemmer("spanish")
except ImportError:
    _SPANISH_STEMMER = None

from scraper import CATEGORIAS_EQUIVALENTES, check_product_scope

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "comparador_precios.sqlite"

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
    ("l/piso", "limpia pisos"),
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
    ("l piso", "limpia pisos"),
    ("l loza", "lavaloza"),
    ("l plato", "lavaplatos"),
    ("l vidrio", "limpiavidrios"),
)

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


def normalizar(texto: Optional[str], expandir_abrev: bool = True) -> str:
    """
    Ejecuta la normalización base completa (sin eliminar stopwords ni stemming):
    HTML -> códigos -> NFKD/tildes -> minúsculas -> abreviaturas con '/' ->
    números y unidades -> puntuación -> plantillas de comercio -> abreviaturas.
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
    s6 = [expandir_abreviaturas(limpiar_plantillas_comercio(t)) for t in s5]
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
    if not ficha_json:
        return ""
    try:
        d = json.loads(ficha_json)
    except Exception:
        return ""
    if not isinstance(d, dict):
        return ""
    partes = []
    for k in ("Contenido Neto", "Contenido", "Capacidad", "Capacidad Neta", "Peso del Producto", "Número de Piezas"):
        v = d.get(k)
        if v not in (None, "", []):
            if k == "Número de Piezas" and str(v).strip().isdigit():
                partes.append(f"{str(v).strip()} piezas")
            else:
                partes.append(str(v))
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
            respaldo_cont = " ".join(
                p for p in (
                    r["contenido_texto_original"] or "",
                    _extraer_ficha_contenido_respaldo(r["ficha_tecnica_original"]),
                ) if p
            )
            cont, uni, n_u, cont_tot, regla = extraer_contenido_unidad(
                r["nombre_original"] or "",
                texto_respaldo=respaldo_cont,
            )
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
    return a_minusculas(quitar_tildes_y_unicode(str(val))).strip()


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
