"""
texto.py — Taller 4 Minería de Datos (UNAL): procesamiento del texto de los anuncios.

Todo el procesamiento de texto del Taller 4 vive en este módulo. La aplicación (app.py y paginas/), el documento
reproducible (taller_4.ipynb) y el script de reconstrucción (build_index.py) llaman ESTAS funciones, así que el
método evaluado en el documento es exactamente el mismo que se despliega en la aplicación.

Bloques:
  1. Corpus: un documento por anuncio (nombre + presentación + descripción), sin identificadores.
  2. Normalización y tokenización (HTML, Unicode, tildes, minúsculas, números y unidades, stopwords revisadas,
     sinónimos mínimos).
  3. Extracción de atributos con reglas: marca (gazetteer del corpus unificado con Levenshtein), contenido y unidad
     normalizados, número de unidades en paquetes y variante.

Regla del taller (§6): el EAN o código de barras, el registro INVIMA, el SKU, el id común de los comparables y la
correspondencia manual NUNCA son entrada de estas funciones. El documento de cada anuncio se arma con una lista
cerrada de campos de texto y además se borran los patrones de esos identificadores (ver `_quitar_identificadores`).
Estas funciones no modifican el texto original de la base: devuelven columnas nuevas que build_index.py guarda en
tablas propias (`atributos_texto`, ...).
"""
from __future__ import annotations

import html
import re
import unicodedata
from collections import Counter

import pandas as pd
from rapidfuzz import fuzz

# ==============================================================================================================
# 1. Corpus
# ==============================================================================================================
# [TALLER 4]: campos del texto original que forman la descripción del anuncio (lista cerrada). Todo lo demás de la
# ficha (impuestos, proveedor, fotos, garantía, EAN, INVIMA, SKU, códigos internos, dimensiones…) se ignora.
CAMPOS_DESCRIPCION = {"DescripcionContenido", "Beneficios", "Características", "Modo de uso", "Detalles del producto",
                      "Instrucciones de uso"}
# Campos que describen la presentación (tamaño y empaque), además de la columna `presentacion_ficha`.
CAMPOS_PRESENTACION = {"Presentacionunidadmedida", "Contenido", "Unidades por Empaque"}

_RX_CLAVE = re.compile(r"^([A-Za-zÁÉÍÓÚáéíóúÑñ_ \-]{2,40}):\s?(.*)$")

# Identificadores que no pueden entrar a ningún método: EAN/GTIN (8 a 14 dígitos), "SKU12345", registros
# sanitarios (NSOC12345-21CO, INVIMA 2015M-0015945, RSA-...) y URL.
_RX_IDENTIFICADORES = [
    re.compile(r"\bSKU\s*\d+\b", re.I),
    re.compile(r"\b\d{8,14}\b"),
    re.compile(r"\b(?:INVIMA\s*)?\d{4}M-\d+(?:-R\d)?\b", re.I),
    re.compile(r"\b(?:NSO|NSOC|RSA|RSIA|NSA)[A-Z]?\d+[-\w]*\b", re.I),
    re.compile(r"https?://\S+", re.I),
    re.compile(r"\b(?:registro\s+(?:sanitario|invima)|invima)\s*:?", re.I),
]


def _quitar_identificadores(texto: str) -> str:
    for rx in _RX_IDENTIFICADORES:
        texto = rx.sub(" ", texto)
    return texto


def html_a_texto(texto) -> str:
    """Convierte HTML a texto plano: quita etiquetas, decodifica entidades (&ntilde; → ñ) y compacta espacios."""
    if texto is None or texto != texto:
        return ""
    texto = str(texto)
    texto = re.sub(r"(?is)<(script|style)\b.*?</\1>", " ", texto)
    texto = re.sub(r"(?i)<br\s*/?>|</p>|</li>|</h\d>", ". ", texto)
    texto = re.sub(r"<[^>]+>", " ", texto)
    texto = html.unescape(html.unescape(texto))  # algunas fichas vienen con entidades escapadas dos veces
    return re.sub(r"\s+", " ", texto).strip()


def separar_campos(texto_original: str) -> dict:
    """Separa el texto original de un anuncio en {campo: valor}. La primera línea es el nombre; las líneas que no
    empiezan con 'Clave:' se agregan al campo anterior (descripciones en varias líneas) o, si empiezan con '<'
    antes de cualquier clave útil, a 'HTML' (descripción HTML de Locatel)."""
    campos: dict[str, list[str]] = {}
    actual = None
    for i, linea in enumerate(str(texto_original or "").split("\n")):
        if i == 0:
            campos["Nombre"] = [linea]
            continue
        if i == 1 and linea.startswith(campos["Nombre"][0][:20]):
            continue  # segunda línea: el nombre repetido con el SKU
        m = _RX_CLAVE.match(linea)
        if m and not linea.lstrip().startswith("<"):
            actual = m.group(1).strip()
            campos.setdefault(actual, []).append(m.group(2))
        elif linea.lstrip().startswith("<") and actual not in CAMPOS_DESCRIPCION:
            actual = "HTML"
            campos.setdefault(actual, []).append(linea)
        elif actual:
            campos[actual].append(linea)
    return {k: "\n".join(v).strip() for k, v in campos.items()}


def construir_documento(nombre: str, texto_original: str, presentacion_ficha=None) -> dict:
    """Arma el documento de un anuncio con tres partes de texto plano: nombre, presentación y descripción.
    Solo usa campos de la lista cerrada y borra cualquier identificador que quede. No inventa texto: si el
    anuncio no tiene descripción, esa parte queda vacía."""
    campos = separar_campos(texto_original)
    presentacion = [str(presentacion_ficha)] if presentacion_ficha and presentacion_ficha == presentacion_ficha else []
    presentacion += [campos[c] for c in sorted(CAMPOS_PRESENTACION) if campos.get(c)]
    descripcion = [campos[c] for c in sorted(CAMPOS_DESCRIPCION) if campos.get(c)]
    if campos.get("HTML"):
        descripcion.append(campos["HTML"])
    partes = {
        "nombre": html_a_texto(nombre),
        "presentacion": html_a_texto(" | ".join(dict.fromkeys(presentacion))),
        "descripcion": html_a_texto(" ".join(descripcion)),
    }
    partes = {k: re.sub(r"\s+", " ", _quitar_identificadores(v)).strip() for k, v in partes.items()}
    # versión sin limpiar el HTML, solo para medir el efecto de cada paso de la normalización
    partes["documento_crudo"] = _quitar_identificadores(" . ".join([str(nombre)] + presentacion + descripcion))
    partes["documento"] = " . ".join(v for v in partes.values() if v)
    partes["documento_corto"] = " . ".join(v for v in (partes["nombre"], partes["presentacion"]) if v)
    return partes


def construir_corpus(anuncios: pd.DataFrame) -> pd.DataFrame:
    """Un documento por anuncio incluido. `anuncios` debe traer id_comercio, sku_comercio, nombre_original,
    texto_original_anuncio y presentacion_ficha (las demás columnas se conservan para describir el corpus, pero
    ninguna función de texto las lee)."""
    filas = [construir_documento(r.nombre_original, r.texto_original_anuncio, r.presentacion_ficha)
             for r in anuncios.itertuples()]
    return pd.concat([anuncios.reset_index(drop=True), pd.DataFrame(filas)], axis=1)


# ==============================================================================================================
# 2. Normalización y tokenización
# ==============================================================================================================
# [TALLER 4]: stopwords en español revisadas a mano. NO se quitan las palabras que cambian el producto:
# "sin" (sin sal, sin sulfatos), "con" (con keratina), "para" (para rizos, para hombre), "contra", "anti",
# "mas"/"plus", "extra", "doble", "x" (packs).
STOPWORDS = frozenset("""
a al ante bajo cabe de del desde durante e el ella ellas ellos en entre es esa ese eso esta este esto hacia hasta
la las le les lo los mediante o os por que se segun ser si sobre son su sus tras tu tus u un una unas uno unos y
ya tu te ti mi mis nos muy cual cuales como cuando donde quien tambien esto aqui ha han hay fue sea sean puede
pueden tiene tienen the of and to in for with your you is it on by
""".split())
PALABRAS_QUE_SE_CONSERVAN = frozenset({"sin", "con", "para", "contra", "anti", "mas", "plus", "extra", "doble", "x"})
assert not STOPWORDS & PALABRAS_QUE_SE_CONSERVAN

# Sinónimos y abreviaturas mínimos (forma → forma canónica), aplicados token a token después de quitar tildes.
SINONIMOS = {
    "champu": "shampoo", "champoo": "shampoo", "shampo": "shampoo", "sh": "shampoo", "shamp": "shampoo",
    "acond": "acondicionador", "acondic": "acondicionador", "acondi": "acondicionador", "acon": "acondicionador",
    "acondiconador": "acondicionador",
    "trat": "tratamiento", "tto": "tratamiento",
    "cr": "crema", "masc": "mascarilla",
    "unidades": "und", "unidad": "und", "unds": "und", "un": "und", "uds": "und", "ud": "und",
}
# Prefijos "anti" escritos separados o con guion: "anti caída" / "anti-caspa" → "anticaida", "anticaspa".
_RX_ANTI = re.compile(r"\banti[\s-]+(caida|caspa|canas|frizz|quiebre|edad|residuos|piojos|grasa)\b")

# Unidades de contenido → unidad normalizada y factor (todo se lleva a mL o g).
UNIDADES = {
    "ml": ("ml", 1), "mililitro": ("ml", 1), "mililitros": ("ml", 1), "cc": ("ml", 1), "cm3": ("ml", 1),
    "l": ("ml", 1000), "lt": ("ml", 1000), "lts": ("ml", 1000), "litro": ("ml", 1000), "litros": ("ml", 1000),
    "onz": ("ml", 29.5735), "oz": ("ml", 29.5735),
    "g": ("g", 1), "gr": ("g", 1), "grs": ("g", 1), "gramo": ("g", 1), "gramos": ("g", 1), "kg": ("g", 1000),
    "mg": ("g", 0.001), "miligramos": ("g", 0.001),
}
_PATRON_UNIDAD = "|".join(sorted(UNIDADES, key=len, reverse=True))
# Número: "1.000" (miles con punto), "1,5" o "1.5" (decimal), "400".
_NUM = r"\d{1,3}(?:\.\d{3})+(?!\d)|\d+(?:[.,]\d+)?"
_RX_CANTIDAD = re.compile(rf"(?<![\d.,])({_NUM})\s*({_PATRON_UNIDAD})\b")


def a_numero(texto: str) -> float:
    """'1.000' → 1000; '1,5' → 1.5; '400' → 400."""
    texto = texto.strip()
    if re.fullmatch(r"\d{1,3}(?:\.\d{3})+", texto):
        return float(texto.replace(".", ""))
    return float(texto.replace(",", "."))


def _formato(valor: float) -> str:
    return str(int(round(valor))) if abs(valor - round(valor)) < 1e-6 else f"{valor:.2f}".rstrip("0")


def sin_tildes(texto: str) -> str:
    texto = unicodedata.normalize("NFKD", texto)
    return "".join(c for c in texto if not unicodedata.combining(c))


def _unir_cantidad(m: re.Match) -> str:
    unidad, factor = UNIDADES[m.group(2)]
    return f" {_formato(a_numero(m.group(1)) * factor)}{unidad} "


# Pasos de la normalización, en orden. Cada paso recibe y devuelve texto (los dos últimos trabajan sobre tokens).
PASOS_NORMALIZACION = ["html", "nfkc_minusculas", "tildes", "numeros_unidades", "puntuacion", "stopwords",
                       "sinonimos"]


def normalizar(texto, pasos=None) -> str:
    """Normaliza un texto y devuelve los tokens separados por un espacio.
    'Shampoo <b>Pantene</b> Restauración X 1.000 mL' → 'shampoo pantene restauracion x 1000ml'.
    `pasos` permite aplicar solo una parte (se usa para medir el efecto de cada paso en el vocabulario)."""
    pasos = PASOS_NORMALIZACION if pasos is None else pasos
    texto = "" if texto is None or texto != texto else str(texto)
    if "html" in pasos:
        texto = html_a_texto(texto)
    if "nfkc_minusculas" in pasos:
        texto = unicodedata.normalize("NFKC", texto).lower()
    if "tildes" in pasos:
        texto = sin_tildes(texto)
    if "numeros_unidades" in pasos:
        texto = texto.replace("½", " 1/2 ")
        texto = _RX_CANTIDAD.sub(_unir_cantidad, texto)                      # "1,5 l" → "1500ml", "200 g" → "200g"
        texto = re.sub(r"\bx\s*(\d+)\b(?!\s*(?:ml|g)\b)", r" x\1 ", texto)   # "x 3" → "x3"
        texto = re.sub(r"(\d)\s*%", r"\1pct", texto)                         # "5 %" → "5pct"
        texto = _RX_ANTI.sub(r"anti\1", texto)
    if "puntuacion" in pasos:
        # Se conservan los decimales y los códigos de tono de los tintes ("5.4", "8-00" → "8.00").
        texto = re.sub(r"(\d)[,-](\d)", r"\1.\2", texto)
        tokens = re.findall(r"[a-z0-9]+(?:\.[0-9]+)*[a-z]*", texto)
    else:
        tokens = texto.split()
    if "stopwords" in pasos:
        tokens = [t for t in tokens if t not in STOPWORDS]
    if "sinonimos" in pasos:
        tokens = [SINONIMOS.get(t, t) for t in tokens]
    return " ".join(tokens)


def tokenizar(texto) -> list[str]:
    """Tokens del texto normalizado (la misma función la usan BM25, el corrector y las pruebas)."""
    return normalizar(texto).split()


def efecto_en_vocabulario(textos) -> pd.DataFrame:
    """Tamaño del vocabulario después de cada paso acumulado de la normalización (tabla del documento)."""
    filas = [{"paso": "texto crudo (separado por espacios)",
              "vocabulario": len({t for x in textos for t in str(x).split()})}]
    for i, paso in enumerate(PASOS_NORMALIZACION, start=1):
        pasos = PASOS_NORMALIZACION[:i]
        vocab = {t for x in textos for t in normalizar(x, pasos).split()}
        filas.append({"paso": f"+ {paso}", "vocabulario": len(vocab)})
    tabla = pd.DataFrame(filas)
    tabla["cambio"] = tabla["vocabulario"].diff().fillna(0).astype(int)
    tabla["cambio_pct"] = (100 * tabla["cambio"] / tabla["vocabulario"].shift(1)).round(1)
    return tabla


# ==============================================================================================================
# 3. Extracción de atributos con reglas
# ==============================================================================================================
# ---- 3.1 Marca: gazetteer construido con las marcas del corpus y unificado con Levenshtein --------------------
UMBRAL_MARCA = 90  # similitud de Levenshtein normalizada (rapidfuzz.fuzz.ratio, 0–100) para unir dos escrituras
# Abreviaturas que la distancia de edición no puede unir (documentadas una a una).
ALIAS_MARCA = {"h s": "head shoulders", "hs": "head shoulders", "ds": "ds labs", "nutribela15": "nutribela"}


def normalizar_marca(marca) -> str:
    """'L'Oréal Paris' → 'loreal paris'; 'HEAD & SHOULDERS' → 'head shoulders'; 'Olé Capilar' → 'ole capilar'."""
    if marca is None or marca != marca:
        return ""
    m = sin_tildes(unicodedata.normalize("NFKC", str(marca)).lower())
    m = re.sub(r"['’`´]", "", m)
    m = re.sub(r"\b(and|y|de|sas|s a s|colombia)\b", " ", m.replace("&", " "))
    m = re.sub(r"[^a-z0-9]+", " ", m).strip()
    return ALIAS_MARCA.get(m, m)


def _compacta(m: str) -> str:
    return m.replace(" ", "")


def construir_gazetteer(marcas_sitio, umbral: int = UMBRAL_MARCA) -> tuple[dict, pd.DataFrame]:
    """Construye el gazetteer de marcas a partir de las marcas publicadas por los comercios.
    Dos escrituras se unen si (a) su similitud de Levenshtein normalizada sin espacios es ≥ umbral
    ("red lac"/"redlac", "megacistin"/"mega lcistin") o (b) todas las palabras de la más corta (≥ 4 letras)
    están en la otra ("igora"/"igora vital", "salome"/"maria salome"). La forma canónica de cada grupo es la
    escritura más frecuente. Devuelve ({escritura_normalizada: canónica}, tabla de uniones para el documento)."""
    frec = Counter(normalizar_marca(m) for m in marcas_sitio if normalizar_marca(m))
    marcas = sorted(frec, key=lambda m: (-frec[m], m))
    padre = {m: m for m in marcas}

    def raiz(m):
        while padre[m] != m:
            m = padre[m]
        return m

    uniones = []
    for i, a in enumerate(marcas):
        for b in marcas[i + 1:]:
            sim = fuzz.ratio(_compacta(a), _compacta(b))
            corta, larga = sorted((a, b), key=len)
            contenida = len(_compacta(corta)) >= 4 and set(corta.split()) <= set(larga.split())
            if sim >= umbral or contenida:
                ra, rb = raiz(a), raiz(b)
                if ra != rb:
                    # la raíz del grupo es la marca más frecuente (las marcas están ordenadas por frecuencia)
                    if marcas.index(ra) < marcas.index(rb):
                        padre[rb] = ra
                    else:
                        padre[ra] = rb
                uniones.append({"marca_a": a, "marca_b": b, "similitud": round(sim, 1),
                                "regla": "contenida" if contenida and sim < umbral else "levenshtein"})
    gazetteer = {m: raiz(m) for m in marcas}
    for alias, canon in ALIAS_MARCA.items():
        gazetteer.setdefault(alias, gazetteer.get(canon, canon))
    return gazetteer, pd.DataFrame(uniones, columns=["marca_a", "marca_b", "similitud", "regla"])


def pares_cercanos_marca(marcas_sitio, desde: int = 70) -> pd.DataFrame:
    """Pares de marcas distintas con similitud entre `desde` y 100, para justificar el umbral en el documento."""
    marcas = sorted({normalizar_marca(m) for m in marcas_sitio if normalizar_marca(m)})
    filas = [{"marca_a": a, "marca_b": b, "similitud": round(fuzz.ratio(_compacta(a), _compacta(b)), 1)}
             for i, a in enumerate(marcas) for b in marcas[i + 1:]]
    tabla = pd.DataFrame(filas)
    return tabla[tabla["similitud"] >= desde].sort_values("similitud", ascending=False).reset_index(drop=True)


def extraer_marca(nombre: str, marca_sitio, gazetteer: dict) -> str | None:
    """Marca canónica del anuncio: la primera escritura del gazetteer que aparece en el nombre (como palabras
    completas; con y sin espacios); si ninguna aparece, la marca publicada por el sitio unificada con el
    gazetteer. Devuelve None si no hay ninguna."""
    nombre_n = " " + re.sub(r"[^a-z0-9]+", " ", normalizar_marca(nombre)) + " "
    encontradas = []
    for escritura in gazetteer:
        if len(_compacta(escritura)) < 3:
            continue
        for forma in {escritura, _compacta(escritura)}:
            pos = nombre_n.find(f" {forma} ")
            if pos >= 0:
                encontradas.append((pos, -len(forma), gazetteer[escritura]))
    if encontradas:
        return min(encontradas)[2]
    propia = normalizar_marca(marca_sitio)
    return gazetteer.get(propia, propia) or None


# ---- 3.2 Contenido, unidad y número de unidades -----------------------------------------------------------------
_PALABRAS_UNIDAD = r"(?:und|unds|unidad|unidades|uds|ud|tubos?|sobres?|ampollas?|frascos?|sachets?|piezas?)"
_TIPOS_PRODUCTO = ["shampoo", "acondicionador", "tratamiento", "mascarilla", "crema", "gel", "serum", "oleo",
                   "aceite", "locion", "spray", "termoprotector", "tonico", "cera", "laca", "ampolla", "tinte"]
_RX_LITRO_SOLO = re.compile(r"\b(?:x\s*)?(?:1\s*)?litro\b")


def _cantidades(texto_n: str) -> list[tuple[float, str, int, int]]:
    """Cantidades con unidad en un texto ya normalizado ('400ml', '1500ml', '200g') con su posición."""
    return [(float(m.group(1)), m.group(2), m.start(), m.end())
            for m in re.finditer(r"\b(\d+(?:\.\d+)?)(ml|g)\b", texto_n)]


def extraer_contenido(nombre: str, presentacion: str = "") -> dict:
    """Extrae del nombre (y, si el nombre no dice nada, de la presentación de la ficha):
    contenido_unitario, unidad ('mL', 'g' o 'unidad'), n_unidades y contenido_total = unitario × unidades.
    Ejemplos: 'Pack x 3 de 200 g' → 200 g × 3 = 600 g; 'Shampoo 510ml + Acondicionador 490ml' → 2 unidades,
    1000 mL; '2 x 300ml' → 600 mL; 'Kit shampoo y acondicionador 325 ml c/u' → 2 × 325 = 650 mL;
    'Tratamiento x 3 und x 60 ml' → 180 mL; 'Tinte ... kit' → 1 unidad."""
    t = normalizar(nombre, PASOS_NORMALIZACION[:4])  # sin quitar puntuación: se necesita "+" y "c/u"
    fuente = "nombre"
    cants = _cantidades(t)
    if not cants and _RX_LITRO_SOLO.search(t):
        t = _RX_LITRO_SOLO.sub(" 1000ml ", t)
        cants = _cantidades(t)
    if not cants and presentacion:
        t2 = normalizar(presentacion, PASOS_NORMALIZACION[:4])
        cants2 = _cantidades(t2)
        if cants2:
            fuente, cants = "presentacion", cants2[:1]
            t = t + " " + t2[cants2[0][2]:cants2[0][3]]
    resultado = {"contenido_unitario": None, "unidad": None, "n_unidades": 1, "contenido_total": None,
                 "fuente_contenido": None}

    # número explícito de unidades: "x 3 und", "pack x 3", "2 x 300ml", "24 sobres", "x 2 tubos", "duo", "trio"
    n = None
    m = (re.search(rf"\b(?:pack|kit|caja|paquete|set)?\s*x\s*(\d{{1,2}})\s*{_PALABRAS_UNIDAD}?\b(?!\s*(?:ml|g)\b)", t)
         or re.search(rf"\b(\d{{1,2}})\s*{_PALABRAS_UNIDAD}\b", t)
         or re.search(r"(?<![\d.])\b(\d{1,2})\s*x\s*\d+(?:\.\d+)?(?:ml|g)\b", t)
         or re.search(r"\bpack\s*(?:de\s*)?(\d{1,2})\b", t))
    if m:
        n = int(m.group(1))
    elif re.search(r"\b(duo|dueto|doble\s+pack|2\s*en\s*1\s*pack)\b", t):
        n = 2
    elif re.search(r"\btrio\b", t):
        n = 3
    if n is not None and not 1 <= n <= 48:
        n = None
    cada_uno = bool(re.search(r"\bc\s*/\s*u\b|\bcada\s+uno\b|\bc/u\b", t))
    # Partes de un combo separadas por "+": solo cuenta como producto aparte la parte que nombra un tipo de
    # producto o un tamaño ("shampoo 510ml + acondicionador 490ml" → 2), no "Hidratación + Hialurón" (1).
    trozos = [p for p in re.split(r"\+", t) if p.strip()]
    # ("376 ml + 180 ml" también son 2: hay tamaño a ambos lados del "+").
    partes_mas = trozos[:1] + [p for p in trozos[1:] if any(re.search(rf"\b{tp}\b", p) for tp in _TIPOS_PRODUCTO)
                               or (_cantidades(p) and _cantidades(trozos[0]))]

    if cants:
        tamanos = [c for c in cants]
        unidad = tamanos[0][1]
        mismas = [c for c in tamanos if c[1] == unidad]
        if len(mismas) >= 2 and len(partes_mas) >= 2 and not cada_uno:
            # combo con tamaños distintos: "shampoo 510ml + acondicionador 490ml" → 2 unidades, 1000 ml
            total = sum(c[0] for c in mismas)
            resultado.update(contenido_unitario=None, n_unidades=len(mismas), contenido_total=total)
        else:
            unitario = mismas[0][0]
            if n is None and cada_uno:
                n = max(2, sum(1 for tp in _TIPOS_PRODUCTO if re.search(rf"\b{tp}\b", t)))
            if n is None and len(partes_mas) >= 2:
                n = len(partes_mas)
                total = unitario  # combo con un solo tamaño escrito: el tamaño se toma como total declarado
                resultado.update(contenido_unitario=None, n_unidades=n, contenido_total=total)
                unitario = None
            if unitario is not None:
                n = n or 1
                resultado.update(contenido_unitario=unitario, n_unidades=n, contenido_total=unitario * n)
        resultado["unidad"] = "mL" if unidad == "ml" else "g"
        resultado["fuente_contenido"] = fuente
    else:
        # sin cantidad en mL o g: se cuenta en unidades (tintes en kit, combos sin tamaño, ampollas)
        if n is None and len(partes_mas) >= 2:
            n = len(partes_mas)
        m_ficha = re.search(rf"\b(\d{{1,2}})(?:\.0+)?\s*(?:{_PALABRAS_UNIDAD}|ca|cajas?)\b",
                            normalizar(presentacion, PASOS_NORMALIZACION[:4])) if presentacion else None
        if n is None and m_ficha and 1 < int(m_ficha.group(1)) <= 48:
            n = int(m_ficha.group(1))  # p. ej. ficha "4.00 UNIDAD" para un estuche de 4
            fuente = "presentacion"
        elif not (m or len(partes_mas) >= 2 or "kit" in t):
            fuente = "supuesto"
        n = n or 1
        resultado.update(contenido_unitario=1.0, unidad="unidad", n_unidades=n, contenido_total=float(n),
                         fuente_contenido=fuente)
    return resultado


# ---- 3.3 Variante -----------------------------------------------------------------------------------------------
# [TALLER 4]: léxico de variantes construido revisando las palabras más frecuentes de los nombres del corpus
# (tipo de cabello, beneficio, ingrediente o fragancia y color). Se guarda la forma canónica.
LEXICO_VARIANTE = {
    # tipo de cabello
    "rizos": "rizos", "rizo": "rizos", "crespos": "rizos", "crespo": "rizos", "crespa": "rizos", "ondas": "rizos",
    "liso": "liso", "lisso": "liso", "lacio": "liso", "seco": "seco", "graso": "graso", "grasa": "graso",
    "mixto": "mixto", "normal": "normal", "tenido": "tenido", "coloreado": "tenido", "danado": "danado",
    "danos": "danado", "dano": "danado", "maltratado": "danado", "fino": "fino", "delgado": "fino",
    "canas": "canas", "anticanas": "canas", "hombre": "hombre", "hombres": "hombre", "men": "hombre",
    "mens": "hombre", "nino": "infantil", "ninos": "infantil", "kids": "infantil",
    # beneficio
    "anticaspa": "anticaspa", "caspa": "anticaspa", "anticaida": "anticaida", "caida": "anticaida",
    "crecimiento": "crecimiento", "crece": "crecimiento", "reparacion": "reparacion", "repara": "reparacion",
    "reparador": "reparacion", "reparadora": "reparacion", "repair": "reparacion", "restauracion": "restauracion",
    "reconstruccion": "reconstruccion", "hidratacion": "hidratacion", "hidratante": "hidratacion",
    "hidra": "hidratacion", "nutricion": "nutricion", "nutre": "nutricion", "nutritivo": "nutricion",
    "volumen": "volumen", "engrosador": "volumen", "brillo": "brillo", "gloss": "brillo", "frizz": "antifrizz",
    "antifrizz": "antifrizz", "control": "control", "fuerza": "fuerza", "fortalecimiento": "fuerza",
    "fortalecedor": "fuerza", "fuerte": "fuerza", "suave": "suavidad", "suavidad": "suavidad",
    "limpieza": "limpieza", "purificacion": "limpieza", "detox": "limpieza", "aclarante": "aclarante",
    "matizante": "matizante", "matiza": "matizante", "termoprotector": "termoprotector", "proteccion": "proteccion",
    "definidos": "definicion", "definido": "definicion", "intensiva": "intensivo", "intensivo": "intensivo",
    "revitalizacion": "revitalizacion", "revitaliza": "revitalizacion", "revitalizante": "revitalizacion",
    "sensitive": "sensible", "sal": "sinsal", "sulfatos": "sinsulfatos", "amoniaco": "sinamoniaco",
    # ingrediente o fragancia
    "keratina": "keratina", "keratin": "keratina", "biokeratina": "keratina", "argan": "argan", "coco": "coco",
    "coconut": "coco", "coconuts": "coco", "sabila": "sabila", "aloe": "sabila", "cebolla": "cebolla",
    "romero": "romero", "manzanilla": "manzanilla", "chamomile": "manzanilla", "aguacate": "aguacate",
    "biotina": "biotina", "colageno": "colageno", "collagen": "colageno", "hialuronico": "hialuronico",
    "hialuron": "hialuronico", "bambu": "bambu", "miel": "miel", "ajo": "ajo", "jalea": "jalea", "henna": "henna",
    "mango": "mango", "sandia": "sandia", "papaya": "papaya", "pina": "pina", "jojoba": "jojoba", "ortiga": "ortiga",
    "almendras": "almendras", "cafeina": "cafeina", "aminoacidos": "aminoacidos", "aminoacido": "aminoacidos",
    "proteinas": "proteinas", "multivitaminas": "vitaminas", "vitaminas": "vitaminas", "placenta": "placenta",
    "carbon": "carbon", "seda": "seda", "glycolic": "glicolico", "ferulico": "ferulico", "celulas": "celulas_madre",
    "ceramidas": "ceramidas", "omega": "omega", "mosqueta": "rosa_mosqueta", "quina": "quina", "propoleo": "propoleo",
    # color (tintes)
    "negro": "negro", "castano": "castano", "rubio": "rubio", "caoba": "caoba", "chocolate": "chocolate",
    "cenizo": "cenizo", "cobrizo": "cobrizo", "rojo": "rojo", "violeta": "violeta", "borgona": "borgona",
    "plata": "plata", "silver": "plata", "dorado": "dorado", "beige": "beige", "azul": "azul", "claro": "claro",
    "oscuro": "oscuro", "mediano": "medio", "medio": "medio", "luminoso": "claro",
}
_RX_TONO = re.compile(r"(?<![\w.])(\d{1,3}(?:\.\d{1,2})?)(?![\w.])")


def extraer_variante(nombre: str) -> str | None:
    """Variante del anuncio: formas canónicas del léxico que aparecen en el nombre, ordenadas y separadas por
    espacio ('Shampoo Pantene Restauración' → 'restauracion'), más el código de tono en los tintes ('tono_5.4').
    'sin' + palabra se conserva unido ('sin sal' → 'sinsal'). None si no se reconoce ninguna."""
    tokens = normalizar(nombre).split()
    encontradas = set()
    for i, tok in enumerate(tokens):
        forma = LEXICO_VARIANTE.get(tok)
        if forma in ("sinsal", "sinsulfatos", "sinamoniaco"):
            if i > 0 and tokens[i - 1] == "sin":
                encontradas.add(forma)
        elif forma:
            encontradas.add(forma)
    if re.search(r"\b(tinte|tintura|coloracion|retocador|igora|koleston|palette|luminance|coloriss|nutrisse|"
                 r"excellence|casting|bigen|color)\b", " ".join(tokens)):
        sin_cant = re.sub(r"\b\d+(?:\.\d+)?(?:ml|g|pct)\b|\bx\d+\b", " ", " ".join(tokens))
        for tono in _RX_TONO.findall(sin_cant):
            encontradas.add(f"tono_{tono}")
    return " ".join(sorted(encontradas)) or None


# ---- 3.4 Todo junto ---------------------------------------------------------------------------------------------
def extraer_atributos(corpus: pd.DataFrame, gazetteer: dict | None = None) -> pd.DataFrame:
    """Atributos de todos los anuncios del corpus (una fila por anuncio). Usa solo nombre_original, la
    presentación del documento y la marca publicada por el sitio (texto, no identificador)."""
    if gazetteer is None:
        gazetteer, _ = construir_gazetteer(corpus["marca_original"])
    filas = []
    for r in corpus.itertuples():
        cont = extraer_contenido(r.nombre_original, r.presentacion)
        filas.append({
            "id_comercio": r.id_comercio, "sku_comercio": r.sku_comercio,
            "marca": extraer_marca(r.nombre_original, r.marca_original, gazetteer),
            **cont,
            "variante": extraer_variante(r.nombre_original),
            "es_kit": int(cont["n_unidades"] > 1 or bool(re.search(
                r"(?i)\b(kit|combo|pack|duo|oferta)\b|\+", r.nombre_original))),
        })
    return pd.DataFrame(filas)


# ==============================================================================================================
# Descripción del corpus (§3) — tablas para el documento
# ==============================================================================================================
_RX_EMOJI = re.compile("[\U0001F300-\U0001FAFF\U00002600-\U000027BF\U0001F000-\U0001F2FF]")
_PALABRAS_INGLES = {"the", "and", "with", "for", "your", "hair", "this", "care", "repair", "oil", "of"}
LARGO_CORTO = 8  # tokens: un documento con menos de 8 tokens normalizados se considera "muy corto"


def describir_corpus(corpus: pd.DataFrame, texto_original: pd.Series) -> dict:
    """Indicadores del corpus que pide §3: anuncios por comercio, campos usados, textos sin descripción o muy
    cortos, HTML, emojis, otros idiomas, repetidos, longitud y vocabulario."""
    d = corpus.copy()
    d["tokens"] = d["documento"].map(lambda x: len(tokenizar(x)))
    d["tokens_nombre"] = d["nombre"].map(lambda x: len(tokenizar(x)))
    d["tiene_html"] = texto_original.str.contains(r"<[a-zA-Z/][^>]*>|&[a-z]+;", regex=True).values
    d["tiene_emoji"] = texto_original.map(lambda x: bool(_RX_EMOJI.search(str(x)))).values
    d["ingles"] = d["documento"].map(
        lambda x: (lambda t: len(t) >= 20 and sum(w in _PALABRAS_INGLES for w in t) / len(t) > 0.08)(
            normalizar(x, PASOS_NORMALIZACION[:5]).split()))
    nom_norm = d["nombre"].map(normalizar)
    d["nombre_repetido_mismo_comercio"] = nom_norm.groupby(d["id_comercio"]).transform(
        lambda s: s.duplicated(keep=False)).values
    por_comercio = d.groupby("comercio").agg(
        anuncios=("sku_comercio", "size"),
        con_presentacion=("presentacion", lambda s: int((s != "").sum())),
        con_descripcion=("descripcion", lambda s: int((s != "").sum())),
        muy_cortos=("tokens", lambda s: int((s < LARGO_CORTO).sum())),
        con_html=("tiene_html", "sum"), con_emoji=("tiene_emoji", "sum"), en_ingles=("ingles", "sum"),
        nombre_repetido=("nombre_repetido_mismo_comercio", "sum"),
        mediana_tokens=("tokens", "median"), mediana_tokens_nombre=("tokens_nombre", "median"),
    ).reset_index()
    vocab_doc = {t for x in d["documento"] for t in tokenizar(x)}
    vocab_nombre = {t for x in d["nombre"] for t in tokenizar(x)}
    return {"por_comercio": por_comercio, "longitudes": d[["comercio", "tokens", "tokens_nombre"]],
            "vocabulario_documento": len(vocab_doc), "vocabulario_nombre": len(vocab_nombre),
            "repetidos": d.loc[d["nombre_repetido_mismo_comercio"], ["comercio", "sku_comercio", "nombre"]]}


# ==============================================================================================================
# 4. Corrección de la consulta (§4.3)
# ==============================================================================================================
# [TALLER 4]: distancia de edición (Levenshtein) contra el vocabulario del corpus. Reglas para NO dañar la consulta:
#   * no se corrige un token que ya está en el vocabulario, que tiene dígitos ("400ml", "x3", "5.4") o que es
#     (parte de) una marca del gazetteer;
#   * no se corrigen tokens de menos de 4 letras;
#   * distancia máxima 1 para palabras de 4 a 7 letras y 2 para palabras de 8 o más;
#   * solo se proponen palabras del corpus que aparecen en al menos 2 anuncios (para no "corregir" hacia un error
#     de digitación del propio corpus); en empate gana la más frecuente.
from rapidfuzz import process
from rapidfuzz.distance import Indel, Levenshtein


def construir_corrector(documentos_normalizados, marcas) -> dict:
    frec = Counter(t for doc in documentos_normalizados for t in set(doc.split()))
    palabras_marca = {p for m in marcas for p in str(m).split()} | {str(m).replace(" ", "") for m in marcas}
    candidatos = sorted(t for t, n in frec.items() if n >= 2 and len(t) >= 3 and not any(c.isdigit() for c in t))
    return {"vocabulario": set(frec), "frecuencia": dict(frec), "candidatos": candidatos,
            "marcas": palabras_marca}


def distancia_maxima(token: str) -> int:
    return 0 if len(token) < 4 else 1 if len(token) <= 7 else 2


def corregir_token(token: str, corrector: dict) -> str:
    if (token in corrector["vocabulario"] or any(c.isdigit() for c in token) or token in corrector["marcas"]
            or distancia_maxima(token) == 0):
        return token
    maximo = distancia_maxima(token)
    opciones = process.extract(token, corrector["candidatos"], scorer=Levenshtein.distance,
                               score_cutoff=maximo, limit=20)
    if not opciones:
        return token
    # empate en Levenshtein: gana la de menor distancia Indel (solo inserciones y borrados: "solr" → "solar" antes
    # que "solo", porque omitir una letra es el error más común al digitar) y luego la más frecuente.
    # Si sigue el empate, se prefiere completar la palabra antes que acortarla y después la más frecuente.
    mejor = min(opciones, key=lambda o: (o[1], Indel.distance(token, o[0]), len(o[0]) < len(token),
                                         -corrector["frecuencia"].get(o[0], 0), o[0]))
    return mejor[0]


def corregir_consulta(consulta: str, corrector: dict) -> tuple[str, bool]:
    """Devuelve (consulta normalizada y corregida, hubo_correccion). 'champu antikaspa' → ('shampoo anticaspa',
    True). La comparación es contra la consulta normalizada: cambiar "champú" por "shampoo" (sinónimo) no cuenta
    como corrección ortográfica."""
    tokens = tokenizar(consulta)
    corregidos = [corregir_token(t, corrector) for t in tokens]
    return " ".join(corregidos), corregidos != tokens


# ==============================================================================================================
# 5. Representaciones vectoriales y recuperación (§5)
# ==============================================================================================================
# Estrategia A — BM25 sobre palabras normalizadas. El documento es nombre ×2 + presentación + descripción: el
# nombre se repite para darle más peso (en La Rebaja y Locatel la descripción tiene 10 veces más palabras que el
# nombre y describe beneficios genéricos). Parámetros clásicos k1 = 1.5, b = 0.75.
# Estrategia B — TF-IDF de n-gramas de caracteres (char_wb, 3 a 5) sobre nombre + presentación, con similitud
# coseno: tolera abreviaturas, palabras pegadas ("400ml"/"x400ml"), plurales y errores que no corrige el corrector.
import numpy as np
import scipy.sparse as sp
from sklearn.feature_extraction.text import CountVectorizer, TfidfVectorizer
from sklearn.preprocessing import normalize as normalizar_filas

BM25_K1, BM25_B = 1.5, 0.75
# Un resultado se considera relevante si en BM25 contiene MÁS de la mitad de las palabras de la consulta
# (cobertura > 0.5) y en TF-IDF de caracteres si su coseno es ≥ 0.25. Así "pañales bebé" (fuera de la
# categoría) no devuelve un champú solo porque su descripción dice "bebé".
UMBRAL_RELEVANCIA = {"bm25": 0.5, "char": 0.25}
NOMBRES_ESTRATEGIA = {"bm25": "A · BM25 (palabras)", "char": "B · TF-IDF de caracteres (coseno)"}


def texto_bm25(nombre: str, presentacion: str, descripcion: str) -> str:
    return normalizar(" . ".join([nombre, nombre, presentacion or "", descripcion or ""]))


def _analizador_espacios(texto: str) -> list[str]:
    return texto.split()


def construir_bm25(textos_normalizados, k1: float = BM25_K1, b: float = BM25_B) -> dict:
    """Precalcula la matriz de pesos BM25 (documentos × términos, dispersa): el puntaje de una consulta es la suma
    de las columnas de sus términos, así que buscar no recalcula nada del corpus."""
    vect = CountVectorizer(analyzer=_analizador_espacios, min_df=1, dtype=np.float32)
    tf = vect.fit_transform(textos_normalizados).tocsr().astype(np.float32)
    n_docs = tf.shape[0]
    df = np.bincount(tf.indices, minlength=tf.shape[1])
    idf = np.log1p((n_docs - df + 0.5) / (df + 0.5)).astype(np.float32)
    largo = np.asarray(tf.sum(axis=1)).ravel()
    norma = k1 * (1 - b + b * largo / largo.mean())
    pesos = tf.copy()
    filas = np.repeat(np.arange(n_docs), np.diff(tf.indptr))
    pesos.data = idf[tf.indices] * tf.data * (k1 + 1) / (tf.data + norma[filas])
    return {"vocabulario": vect.vocabulary_, "pesos": pesos.tocsc(), "idf": idf, "largo_medio": float(largo.mean())}


def construir_tfidf_char(textos_normalizados, min_df: int = 2, max_features: int = 50000) -> dict:
    min_df = min_df if len(textos_normalizados) >= 100 else 1  # en corpus diminutos (pruebas) no se filtra
    vect = TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), min_df=min_df, max_features=max_features,
                           sublinear_tf=True, dtype=np.float32)
    matriz = vect.fit_transform(textos_normalizados).tocsr()
    return {"vectorizador": vect, "matriz": matriz}


def grupos_consulta(consulta_normalizada: str) -> list[list[str]]:
    """Cada palabra de la consulta con sus formas equivalentes. Un número sin unidad ("champú 400") se busca
    también como "400ml" y "400g", porque en el corpus los tamaños quedaron unidos a su unidad."""
    grupos = []
    for t in consulta_normalizada.split():
        grupos.append([t, f"{t}ml", f"{t}g"] if re.fullmatch(r"\d+(?:\.\d+)?", t) and float(t) >= 10 else [t])
    return grupos


def puntajes_bm25(consulta_normalizada: str, indice: dict) -> tuple[np.ndarray, np.ndarray]:
    """Puntaje BM25 y cobertura (proporción de palabras de la consulta presentes) de cada documento."""
    n = indice["pesos"].shape[0]
    grupos = grupos_consulta(consulta_normalizada)
    puntaje, cubiertas = np.zeros(n, dtype=np.float32), np.zeros(n, dtype=np.float32)
    for grupo in grupos:
        columnas = [indice["vocabulario"][t] for t in grupo if t in indice["vocabulario"]]
        if columnas:
            bloque = indice["pesos"][:, columnas]
            puntaje += np.asarray(bloque.sum(axis=1)).ravel()
            cubiertas += np.asarray((bloque > 0).sum(axis=1)).ravel() > 0
    return puntaje, cubiertas / max(len(grupos), 1)


def puntajes_char(consulta_normalizada: str, indice: dict) -> np.ndarray:
    q = indice["vectorizador"].transform([consulta_normalizada])
    return np.asarray((indice["matriz"] @ q.T).todense()).ravel() if q.nnz else np.zeros(indice["matriz"].shape[0])


def buscar(consulta: str, indices: dict, estrategia: str = "bm25", k: int = 10, permitidos=None,
           corregir: bool = True) -> dict:
    """Busca la consulta y devuelve {'resultados': DataFrame(posicion, puntaje, id_comercio, sku_comercio,
    relevante), 'consulta_usada', 'corregida', 'mensaje'}. `permitidos` es un conjunto de (id_comercio, sku)
    que deja pasar los filtros del panel lateral (None = todos)."""
    vacio = pd.DataFrame(columns=["posicion", "puntaje", "id_comercio", "sku_comercio", "relevante"])
    if not consulta or not tokenizar(consulta):
        return {"resultados": vacio, "consulta_usada": "", "corregida": False,
                "mensaje": "Escriba qué producto busca, por ejemplo: champú anticaspa 400 ml."}
    if corregir:
        usada, corregida = corregir_consulta(consulta, indices["corrector"])
    else:
        usada, corregida = normalizar(consulta), False
    if estrategia == "bm25":
        puntajes, cobertura = puntajes_bm25(usada, indices["bm25"])
        criterio = cobertura
    else:
        puntajes = puntajes_char(usada, indices["char"])
        criterio = puntajes
    ids = indices["ids"]
    if estrategia == "bm25":
        # Primero los anuncios que contienen más palabras de la consulta; BM25 ordena dentro de cada nivel. Con
        # textos cortos esto evita que un término muy raro (p. ej. "400ml") gane a dos términos que sí describen
        # el producto ("shampoo anticaspa").
        orden = np.lexsort((-puntajes, -np.round(cobertura, 6)))
    else:
        orden = np.argsort(-puntajes, kind="stable")
    if permitidos is not None:
        mascara = np.fromiter(((c, s) in permitidos for c, s in zip(ids["id_comercio"], ids["sku_comercio"])),
                              bool, count=len(ids))
        orden = orden[mascara[orden]]
    orden = orden[puntajes[orden] > 0][:k]
    res = ids.iloc[orden][["id_comercio", "sku_comercio"]].reset_index(drop=True)
    res.insert(0, "puntaje", np.round(puntajes[orden], 4))
    res.insert(0, "posicion", np.arange(1, len(res) + 1))
    umbral = UMBRAL_RELEVANCIA[estrategia]
    res["relevante"] = (criterio[orden] > umbral) if estrategia == "bm25" else (criterio[orden] >= umbral)
    mensaje = None
    if not res["relevante"].any():
        mensaje = ("Ningún anuncio es suficientemente parecido a la consulta. Puede que el producto no pertenezca a "
                   "la categoría de cuidado capilar o que los filtros sean muy restrictivos.")
    return {"resultados": res, "consulta_usada": usada, "corregida": corregida, "mensaje": mensaje}


def construir_indices(atributos: pd.DataFrame, corpus: pd.DataFrame, marcas) -> dict:
    """Todos los objetos del buscador a partir de la tabla atributos_texto y del corpus (mismo orden)."""
    datos = atributos.merge(corpus[["id_comercio", "sku_comercio", "nombre", "presentacion", "descripcion"]],
                            on=["id_comercio", "sku_comercio"]).reset_index(drop=True)
    textos_a = [texto_bm25(r.nombre, r.presentacion, r.descripcion) for r in datos.itertuples()]
    textos_b = datos["documento_corto_normalizado"].tolist()
    return {"ids": datos[["id_comercio", "sku_comercio"]].copy(),
            "bm25": construir_bm25(textos_a),
            "char": construir_tfidf_char(textos_b),
            "corrector": construir_corrector(textos_a, marcas)}


def describir_representacion(indices: dict) -> pd.DataFrame:
    """Dimensión, vocabulario, filtrado y proporción de entradas distintas de cero de cada representación."""
    a, b = indices["bm25"]["pesos"], indices["char"]["matriz"]
    return pd.DataFrame([
        {"estrategia": NOMBRES_ESTRATEGIA["bm25"], "documentos": a.shape[0], "dimension": a.shape[1],
         "filtrado": "ninguno (min_df=1): las marcas y variantes raras son justo las que identifican el producto",
         "no_ceros": a.nnz, "proporcion_no_ceros": a.nnz / (a.shape[0] * a.shape[1])},
        {"estrategia": NOMBRES_ESTRATEGIA["char"], "documentos": b.shape[0], "dimension": b.shape[1],
         "filtrado": "min_df=2, máximo 50.000 n-gramas", "no_ceros": b.nnz,
         "proporcion_no_ceros": b.nnz / (b.shape[0] * b.shape[1])},
    ])


def guardar_indices(indices: dict, ruta) -> None:
    import joblib
    joblib.dump(indices, ruta, compress=3)


def cargar_indices(ruta) -> dict:
    import joblib
    return joblib.load(ruta)


def presentacion_legible(contenido_unitario, unidad, n_unidades, contenido_total) -> str:
    """'400 mL'; '3 × 200 g (600 g)'; '2 unidades (1000 mL)'; '1 unidad'."""
    if unidad is None or unidad != unidad:
        return "—"
    n = int(n_unidades or 1)
    if unidad == "unidad":
        return f"{n} unidad" + ("es" if n > 1 else "")
    total = f"{_formato(float(contenido_total))} {unidad}"
    if n == 1:
        return total
    if contenido_unitario is None or contenido_unitario != contenido_unitario:
        return f"{n} unidades ({total})"
    return f"{n} × {_formato(float(contenido_unitario))} {unidad} ({total})"


# ==============================================================================================================
# 6. Emparejamiento automático de productos entre comercios (§6)
# ==============================================================================================================
# [TALLER 4]: detección de near-duplicates entre comercios. Para cada anuncio y cada uno de los OTROS comercios:
#   1. bloqueo por presentación: misma unidad, mismo número de unidades y mismo contenido total;
#   2. misma marca (o la marca de uno aparece escrita en el nombre del otro: "Elvive" / "L'Oréal Elvive");
#   3. mismo tipo de producto (shampoo ≠ acondicionador) y variante compatible (sin variantes contradictorias,
#      p. ej. "rizos" vs "liso" o tono 5.4 vs 6.0);
#   4. similitud coseno de TF-IDF de n-gramas de caracteres de los NOMBRES ≥ umbral;
#   5. se queda el mejor candidato de cada comercio y se prefiere el par mutuo (cada uno es el mejor del otro).
# Ningún paso lee EAN, SKU, INVIMA, el id común ni la correspondencia manual: solo nombre y atributos extraídos.
TIPOS_PRODUCTO = {
    "shampoo": "shampoo", "acondicionador": "acondicionador", "tratamiento": "tratamiento",
    "mascarilla": "tratamiento", "mascara": "tratamiento", "crema": "crema_peinar", "peinar": "crema_peinar",
    "gel": "gel", "serum": "serum", "oleo": "serum", "aceite": "serum", "locion": "locion", "tonico": "locion",
    "ampolla": "ampolla", "ampollas": "ampolla", "spray": "spray", "laca": "spray", "termoprotector": "spray",
    "cera": "cera", "tinte": "tinte", "tintura": "tinte", "coloracion": "tinte", "retocador": "tinte",
    "decolorante": "decolorante", "oxigenta": "decolorante", "keratimask": "tratamiento",
}
# "tratamiento" es una palabra genérica: un comercio llama "Tratamiento Sellador de Puntas" a lo que otro llama
# "Serum Sellador de Puntas". Se acepta tratamiento con serum, ampolla o loción; los demás tipos deben coincidir.
TIPOS_GENERICOS = {"tratamiento": {"serum", "ampolla", "locion"}}
UMBRAL_EMPAREJAMIENTO = 0.5   # se justifica con la curva precisión/recall del documento (ver evaluar_umbral)
METODO_EMPAREJAMIENTO = "bloqueo(presentación)+marca+tipo+variante+coseno(TF-IDF char 3-5 del nombre)"


def extraer_tipo(nombre: str) -> str | None:
    """Tipo de producto: la primera palabra del nombre que es un tipo conocido ('Shampoo …' → 'shampoo'). En
    combos ('shampoo + acondicionador') se devuelve 'kit'."""
    tokens = tokenizar(nombre)
    tipos = [TIPOS_PRODUCTO[t] for t in tokens if t in TIPOS_PRODUCTO]
    if not tipos:
        return None
    if "+" in str(nombre) and len(set(tipos)) > 1:
        return "kit"
    return tipos[0]


def presentaciones_compatibles(a, b) -> bool:
    """Misma presentación: mismo número de unidades y mismo contenido total (tolerancia 1 %). mL y g se aceptan
    como equivalentes si el número coincide (las cremas y mascarillas se publican en g en un comercio y en mL en
    otro). Si un anuncio no declara tamaño ('supuesto', p. ej. un tinte en kit), solo se exige el mismo número de
    unidades."""
    if int(a.n_unidades or 1) != int(b.n_unidades or 1):
        return False
    if "supuesto" in (a.fuente_contenido, b.fuente_contenido):
        return True
    if a.unidad != b.unidad and {a.unidad, b.unidad} != {"mL", "g"}:
        return False
    ta, tb = a.contenido_total, b.contenido_total
    if ta is None or tb is None or ta != ta or tb != tb:
        return False
    return abs(float(ta) - float(tb)) <= 0.01 * max(float(ta), float(tb))


def marcas_compatibles(marca_a, marca_b, nombre_a: str, nombre_b: str) -> bool:
    if not marca_a or not marca_b or marca_a != marca_a or marca_b != marca_b:
        return False
    if marca_a == marca_b:
        return True
    na, nb = f" {normalizar_marca(nombre_a)} ", f" {normalizar_marca(nombre_b)} "
    return f" {marca_a} " in nb or f" {marca_b} " in na


def tipos_compatibles(tipo_a, tipo_b) -> bool:
    if not tipo_a or not tipo_b or tipo_a == tipo_b:
        return True
    return tipo_b in TIPOS_GENERICOS.get(tipo_a, set()) or tipo_a in TIPOS_GENERICOS.get(tipo_b, set())


def variantes_compatibles(var_a, var_b) -> bool:
    """Incompatibles si ambos tienen tono y los tonos difieren, o si ambos tienen variantes y no comparten
    ninguna. Si alguno no tiene variante reconocida, no se puede descartar."""
    a = set(str(var_a).split()) if var_a and var_a == var_a else set()
    b = set(str(var_b).split()) if var_b and var_b == var_b else set()
    tonos_a, tonos_b = {x for x in a if x.startswith("tono_")}, {x for x in b if x.startswith("tono_")}
    if tonos_a and tonos_b and not tonos_a & tonos_b:
        return False
    a, b = a - tonos_a, b - tonos_b
    return not (a and b and not a & b)


def preparar_emparejamiento(atributos: pd.DataFrame, nombres: pd.DataFrame) -> dict:
    """Une atributos y nombres, extrae el tipo y vectoriza los nombres (TF-IDF char_wb 3-5, normas L2)."""
    datos = atributos.merge(nombres[["id_comercio", "sku_comercio", "nombre_original"]],
                            on=["id_comercio", "sku_comercio"]).reset_index(drop=True)
    datos["tipo"] = datos["nombre_original"].map(extraer_tipo)
    marcas = {m for m in datos["marca"].dropna().unique() if len(m.replace(" ", "")) >= 3}
    datos["marcas_nombre"] = [
        sorted({r.marca} | {mc for mc in marcas if f" {mc} " in f" {normalizar_marca(r.nombre_original)} "}
               - {None}) for r in datos.itertuples()]
    datos["nombre_normalizado"] = datos["nombre_original"].map(normalizar)
    vect = TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), min_df=1, sublinear_tf=True, dtype=np.float32)
    matriz = vect.fit_transform(datos["nombre_normalizado"]).tocsr()
    return {"datos": datos, "matriz": matriz}


def candidatos(prep: dict, aplicar_reglas: bool = True) -> pd.DataFrame:
    """Todos los pares (a, b) de comercios distintos que pasan las reglas de atributos, con su coseno. Con
    aplicar_reglas=False solo se exige la misma presentación (sirve para mostrar qué aporta cada regla)."""
    d, m = prep["datos"], prep["matriz"]
    # Bloqueo por marca: cada anuncio entra al bloque de su marca y de toda marca del gazetteer que aparezca en su
    # nombre (así "Vichy Dercos" se compara con "Dercos"). Sin reglas, todos van a un solo bloque.
    bloques: dict[str, list[int]] = {}
    for i, r in enumerate(d.itertuples()):
        for marca in (r.marcas_nombre if aplicar_reglas else ["todas"]):
            bloques.setdefault(marca, []).append(i)
    vistos = set()
    filas = []
    for clave, idx in bloques.items():
        if len(idx) < 2:
            continue
        sims = (m[idx] @ m[idx].T).toarray()
        for x, i in enumerate(idx):
            for y in range(x + 1, len(idx)):
                j = idx[y]
                if (i, j) in vistos:
                    continue
                vistos.add((i, j))
                a, b = d.iloc[i], d.iloc[j]
                if a.id_comercio == b.id_comercio:
                    continue
                if not presentaciones_compatibles(a, b):
                    continue
                if aplicar_reglas:
                    if not marcas_compatibles(a.marca, b.marca, a.nombre_original, b.nombre_original):
                        continue
                    if not tipos_compatibles(a.tipo, b.tipo):
                        continue
                    if not variantes_compatibles(a.variante, b.variante):
                        continue
                filas.append((i, j, float(sims[x, y])))
    pares = pd.DataFrame(filas, columns=["i", "j", "puntaje"])
    return pares


def emparejar(prep: dict, umbral: float = UMBRAL_EMPAREJAMIENTO, pares: pd.DataFrame | None = None,
              solo_mutuos: bool = True) -> pd.DataFrame:
    """Elige, para cada anuncio y cada otro comercio, el mejor candidato con puntaje ≥ umbral; con solo_mutuos
    se conservan los pares en que cada anuncio es el mejor del otro. Devuelve una fila por par (a < b)."""
    d = prep["datos"]
    pares = candidatos(prep) if pares is None else pares
    pares = pares[pares["puntaje"] >= umbral]
    if pares.empty:
        return pd.DataFrame(columns=["id_comercio_a", "sku_a", "id_comercio_b", "sku_b", "puntaje"])
    ambos = pd.concat([pares.rename(columns={"i": "x", "j": "y"}), pares.rename(columns={"j": "x", "i": "y"})])
    ambos["comercio_y"] = d["id_comercio"].values[ambos["y"].values]
    ambos = ambos.sort_values(["x", "comercio_y", "puntaje", "y"], ascending=[True, True, False, True])
    mejor = ambos.drop_duplicates(["x", "comercio_y"])
    elegidos = set(zip(mejor["x"], mejor["y"]))
    if solo_mutuos:
        mejor = mejor[[(y, x) in elegidos for x, y in zip(mejor["x"], mejor["y"])]]
    mejor = mejor[mejor["x"] < mejor["y"]] if solo_mutuos else mejor
    if not solo_mutuos:
        mejor = mejor.assign(a=mejor[["x", "y"]].min(axis=1), b=mejor[["x", "y"]].max(axis=1)).drop_duplicates(
            ["a", "b"]).drop(columns=["x", "y"]).rename(columns={"a": "x", "b": "y"})
    return pd.DataFrame({
        "id_comercio_a": d["id_comercio"].values[mejor["x"].values], "sku_a": d["sku_comercio"].values[mejor["x"].values],
        "id_comercio_b": d["id_comercio"].values[mejor["y"].values], "sku_b": d["sku_comercio"].values[mejor["y"].values],
        "puntaje": mejor["puntaje"].round(4).values,
    })


def clave_par(c1, s1, c2, s2) -> tuple:
    return tuple(sorted([(c1, str(s1)), (c2, str(s2))]))


def evaluar_pares(propuestos: pd.DataFrame, positivos: set, universo: set) -> dict:
    """Precisión, recall y F1 contra la referencia. `positivos`: claves de pares de referencia; `universo`:
    anuncios con identificador válido para evaluar (un par propuesto solo cuenta si sus dos anuncios están en
    el universo; los demás quedan para la revisión manual)."""
    claves = {clave_par(r.id_comercio_a, r.sku_a, r.id_comercio_b, r.sku_b) for r in propuestos.itertuples()}
    evaluables = {k for k in claves if k[0] in universo and k[1] in universo}
    vp = len(evaluables & positivos)
    fp = len(evaluables - positivos)
    fn = len(positivos - claves)
    precision = vp / (vp + fp) if vp + fp else 0.0
    recall = vp / (vp + fn) if vp + fn else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    return {"propuestos": len(claves), "evaluables": len(evaluables), "vp": vp, "fp": fp, "fn": fn,
            "precision": round(precision, 4), "recall": round(recall, 4), "f1": round(f1, 4)}


def evaluar_umbral(prep: dict, positivos: set, universo: set, umbrales=None) -> pd.DataFrame:
    pares = candidatos(prep)
    umbrales = np.round(np.arange(0.2, 0.96, 0.05), 2) if umbrales is None else umbrales
    return pd.DataFrame([{"umbral": u, **evaluar_pares(emparejar(prep, u, pares), positivos, universo)}
                         for u in umbrales])


def grupos_de_productos(pares: pd.DataFrame) -> pd.DataFrame:
    """Componentes conexas de los pares (un grupo = un mismo producto en varios comercios). Devuelve
    id_grupo, id_comercio, sku_comercio, n_comercios, consistente (como máximo un anuncio por comercio)."""
    padre: dict = {}

    def raiz(x):
        padre.setdefault(x, x)
        while padre[x] != x:
            padre[x] = padre[padre[x]]
            x = padre[x]
        return x

    for r in pares.itertuples():
        a, b = raiz((r.id_comercio_a, str(r.sku_a))), raiz((r.id_comercio_b, str(r.sku_b)))
        if a != b:
            padre[b] = a
    nodos = list(padre)
    tabla = pd.DataFrame({"nodo": nodos, "raiz": [raiz(n) for n in nodos]})
    tabla["id_comercio"] = [n[0] for n in nodos]
    tabla["sku_comercio"] = [n[1] for n in nodos]
    orden = {r: f"A{i + 1:04d}" for i, r in enumerate(sorted(set(tabla["raiz"])))}
    tabla["id_grupo"] = tabla["raiz"].map(orden)
    tabla["n_comercios"] = tabla.groupby("id_grupo")["id_comercio"].transform("nunique")
    tabla["consistente"] = tabla.groupby("id_grupo")["id_comercio"].transform(lambda s: s.is_unique)
    return tabla[["id_grupo", "id_comercio", "sku_comercio", "n_comercios", "consistente"]].sort_values(
        ["id_grupo", "id_comercio"]).reset_index(drop=True)


# ==============================================================================================================
# 7. Agrupación de la categoría por temas (§7): TF-IDF → SVD truncada (LSA) → K-means
# ==============================================================================================================
# [TALLER 4]: se agrupa por el NOMBRE sin marcas ni números: así los grupos describen temas (tipo de producto y
# necesidad) y no marcas o tamaños. Las categorías de los sitios NO se usan para agrupar: solo para compararlas
# con los grupos en la tabla cruzada.
from sklearn.cluster import KMeans
from sklearn.decomposition import TruncatedSVD
from sklearn.metrics import silhouette_score

K_GRUPOS = 10          # elegido con la silueta y la interpretabilidad (ver el documento)
N_COMPONENTES_LSA = 50
SEMILLA = 2026


def texto_para_agrupar(nombre: str, marcas: set) -> str:
    return " ".join(t for t in tokenizar(nombre)
                    if t not in marcas and not any(c.isdigit() for c in t) and len(t) > 2)


def representacion_lsa(textos, n_componentes: int = N_COMPONENTES_LSA) -> dict:
    vect = TfidfVectorizer(min_df=3, ngram_range=(1, 2), sublinear_tf=True, dtype=np.float32)
    x = vect.fit_transform(textos)
    svd = TruncatedSVD(n_componentes, random_state=SEMILLA)
    z = normalizar_filas(svd.fit_transform(x))  # en LSA se normaliza para que K-means use el coseno
    return {"vectorizador": vect, "svd": svd, "z": z, "x": x}


def seleccionar_k(z, ks=range(5, 16)) -> pd.DataFrame:
    filas = []
    for k in ks:
        km = KMeans(k, n_init=10, random_state=SEMILLA).fit(z)
        tam = np.bincount(km.labels_)
        filas.append({"k": k, "silueta": round(float(silhouette_score(z, km.labels_)), 4),
                      "inercia": round(float(km.inertia_), 1), "grupo_mas_pequeno": int(tam.min()),
                      "grupo_mas_grande": int(tam.max())})
    return pd.DataFrame(filas)


# Nombres: se toma el término más representativo del grupo que pertenece a alguna familia y, dentro de la
# familia, los otros términos del top 3 afinan el nombre. Así el nombre se recalcula solo si los grupos cambian
# al actualizar la base. Un grupo cuyo tipo de producto dominante no llega al 60 % se marca como mixto.
FAMILIAS = {
    "tinte": "tinte", "rubio": "tinte", "negro": "tinte", "castano": "tinte", "cenizo": "tinte",
    "laca": "laca", "spray": "laca", "holding": "laca",
    "peinar": "peinar", "crema": "peinar",
    "anticaida": "anticaida", "locion": "anticaida",
    "anticaspa": "shampoo", "shampoo": "shampoo",
    "acondicionador": "acondicionador",
    "mascarilla": "mascarilla", "tratamiento": "tratamiento",
    "gel": "gel", "cera": "gel", "fijador": "gel",
}


def nombrar_grupo(terminos: list[str], pureza_tipo: float) -> str:
    top3 = {p for t in terminos[:3] for p in t.split()}
    familia = next((FAMILIAS[p] for t in terminos for p in t.split() if p in FAMILIAS), None)
    nombre = {
        "tinte": "Tintes rubios y castaños claros" if "rubio" in top3 else "Tintes oscuros (negro y castaño)",
        "laca": "Lacas y sprays de fijación",
        "peinar": "Cremas para peinar",
        "anticaida": "Anticaída (champús y lociones)",
        "shampoo": "Champús anticaspa y para cabello seco" if "anticaspa" in top3 else "Champús",
        "acondicionador": "Acondicionadores y kits champú + acondicionador",
        "mascarilla": "Mascarillas capilares",
        "tratamiento": "Tratamientos capilares",
        "gel": "Geles, ceras y fijadores",
    }.get(familia, f"Grupo: {', '.join(terminos[:2])}")
    return nombre + (" — grupo mixto" if pureza_tipo < 0.6 else "")


def agrupar(nombres: pd.Series, marcas: set, k: int = K_GRUPOS) -> dict:
    """Agrupa los anuncios y describe cada grupo (términos más representativos, ejemplos y nombre)."""
    textos = nombres.map(lambda n: texto_para_agrupar(n, marcas))
    rep = representacion_lsa(textos)
    km = KMeans(k, n_init=10, random_state=SEMILLA).fit(rep["z"])
    centros = rep["svd"].inverse_transform(km.cluster_centers_)
    terminos = np.array(rep["vectorizador"].get_feature_names_out())
    tipos = nombres.map(extraer_tipo).fillna("otro").values
    filas, nombres_usados = [], Counter()
    for g in range(k):
        miembros = np.where(km.labels_ == g)[0]
        top = terminos[np.argsort(-centros[g])[:10]].tolist()
        pureza = Counter(tipos[miembros]).most_common(1)[0][1] / len(miembros)
        nombre = nombrar_grupo(top, pureza)
        nombres_usados[nombre] += 1
        if nombres_usados[nombre] > 1:
            nombre = f"{nombre} ({top[0]})"
        # ejemplos: los 3 anuncios más cercanos al centro del grupo
        cercanos = miembros[np.argsort(-(rep["z"][miembros] @ km.cluster_centers_[g]))[:3]]
        filas.append({"id_grupo": g, "nombre_grupo": nombre, "n_anuncios": len(miembros),
                      "terminos": ", ".join(top), "ejemplos": " | ".join(nombres.iloc[cercanos]),
                      "pureza_tipo": round(pureza, 3)})
    descripcion = pd.DataFrame(filas)
    return {"etiquetas": km.labels_, "descripcion": descripcion, "representacion": rep, "modelo": km}


def tabla_cruzada(grupos: pd.DataFrame, columna_subcategoria: str = "subcategoria_original") -> pd.DataFrame:
    """Grupos × subcategoría de cada comercio (conteos). `grupos` trae comercio, nombre_grupo y la subcategoría."""
    sub = grupos[columna_subcategoria].fillna("").str.strip("/").str.split("/").str[-1].str.lower()
    return pd.crosstab([grupos["nombre_grupo"]], [grupos["comercio"], sub])
