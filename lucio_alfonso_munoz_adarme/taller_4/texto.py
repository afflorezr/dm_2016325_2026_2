"""Procesamiento de texto del comparador: normalización, atributos, corrección de la consulta,
vectorización, ranking, emparejamiento y temas. Lo usan la aplicación, construir.py, evaluar.py,
el documento y las pruebas."""

import html
import math
import re
import unicodedata
from collections import Counter
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
from scipy import sparse
from sklearn.decomposition import NMF, TruncatedSVD
from sklearn.feature_extraction.text import CountVectorizer, TfidfVectorizer
from sklearn.preprocessing import normalize

OBJETOS = Path(__file__).parent / "objetos"
SEMILLA = 2016325

# -- normalización

ETIQUETA_HTML = re.compile(r"<[^>]*>")
EMOJI = re.compile("[\U0001F000-\U0001FAFF\u2190-\u21FF\u2300-\u27BF\u2B00-\u2BFF\uFE0F\u200d]")


def quitar_html(texto):
    """HTML a texto plano: las etiquetas se cambian por espacios y las entidades (&oacute;) por su carácter."""
    texto = html.unescape(ETIQUETA_HTML.sub(" ", str(texto or "")))
    return re.sub(r"\s+", " ", texto).strip()


def quitar_tildes(texto):
    return "".join(c for c in unicodedata.normalize("NFKD", texto) if not unicodedata.combining(c))


def normalizar(texto):
    """Sin HTML, emojis ni tildes, en minúsculas y con espacios simples."""
    if texto is None or (isinstance(texto, float) and math.isnan(texto)):
        return ""
    texto = quitar_tildes(EMOJI.sub(" ", quitar_html(texto))).lower()
    return re.sub(r"\s+", " ", texto).strip()


# Unidad como aparece en el texto -> forma única del token
UNIDAD_TOKEN = {"kg": "kg", "kilo": "kg", "kilos": "kg", "g": "g", "gr": "g", "grs": "g", "gramo": "g", "gramos": "g",
                "mg": "mg", "lb": "lb", "lbs": "lb", "libra": "lb", "libras": "lb", "ml": "ml", "cc": "ml",
                "l": "l", "lt": "l", "lts": "l", "litro": "l", "litros": "l", "oz": "oz",
                "und": "und", "unds": "und", "unid": "und", "unidad": "und", "unidades": "und", "ud": "und", "uds": "und"}
PATRON_UNIDAD = "|".join(sorted(UNIDAD_TOKEN, key=len, reverse=True))


def unir_medidas(texto):
    """Deja cada medida en un solo token: "1.000 ml" -> 1000ml, "1,5 L" -> 1.5l, "x3" -> x 3, "200gr" -> 200g."""
    texto = re.sub(r"x(?=\d)", " x ", texto)
    texto = re.sub(r"\b(\d{1,3})[.,](\d{3})(?=\s*(?:g|gr|ml|mg|grs|gramos)\b)", r"\1\2", texto)
    texto = re.sub(r"(?<=\d),(?=\d)", ".", texto)
    return re.sub(rf"(\d+(?:\.\d+)?)\s*({PATRON_UNIDAD})\b", lambda m: f" {m[1]}{UNIDAD_TOKEN[m[2]]} ", texto)


# -- tokenización

# Lista general de palabras vacías del español (y las inglesas que aparecen en los nombres), revisada a mano:
# no están "sin", "cero" ni "no", y "con" solo se quita cuando no cambia el producto (ver quitar_vacias)
VACIAS = set("""a al algo ante asi aun cada como cual cuando de del desde donde dos e el ella ellos en entre era
es esa ese eso esta este esto fue ha hasta hay la las le les lo los mas me mi muy ni nos o os otra otro para pero
por porque que se ser si sobre son su sus tambien te ti tu tus u un una unas uno unos y ya x
the of and for with in to c""".split()) - {"sobre"}   # "sobre" es un empaque
CAMBIAN = {"cafeina", "azucar", "sabor"}   # "con cafeina" y "con azucar" son variantes del producto

FRASES = [   # expresiones que se llevan a una sola forma antes de separar palabras
    (r"pre[ -]?(?:entrenos?|entrenamiento|workout|work)\b", "preentreno"),
    (r"(?:proteina )?(?:de )?suero de leche", "whey"),
    (r"ganador(?:a)? (?:de )?(?:peso|masa)(?: muscular)?|mass gainer|\bgainer\b|hipercaloric[ao]", "ganador"),
    (r"galletas? (?:y|con|and|&) crema|cookies? ?(?:and|&|n'?|y|con)? ?(?:cream|crema)\b", "cookies cream"),
    (r"bebidas? (?:deportivas?|isotonicas?)", "bebida hidratante"),
    (r"green apple", "manzana verde"),
    (r"fruit punch|ponche de frutas", "ponche fruta"),
    (r"passion fruit", "maracuya"),
    (r"bcaa'?´?s?\b|bccas?\b", "bcaa"),
    (r"zero azucar|cero azucar|sugar free|sin azucar anadida", "sin azucar"),
    (r"bi-pro\b", "bipro"),
    (r"fit bar\b", "fitbar"),
    (r"iso[ -]?100\b", "iso100"),
    (r"whey[ ]?elite\b", "whey elite"),
    (r"loreal|l'oreal", "loreal"),
]
SINONIMOS = {   # después de quitar el plural
    "champu": "shampoo", "creatine": "creatina", "creatin": "creatina", "glutamine": "glutamina", "arginine": "arginina",
    "protein": "proteina", "proteica": "proteina", "proteico": "proteina", "protina": "proteina", "proteinica": "proteina",
    "prote": "proteina", "monohydrate": "monohidratada", "monohidrato": "monohidratada", "monohidrata": "monohidratada",
    "mono": "monohidratada", "isolated": "isolate", "isolatada": "isolate", "aislada": "isolate", "aislado": "isolate",
    "bar": "barra", "barrita": "barra", "energy": "energetico", "energetic": "energetico", "energetica": "energetico",
    "energia": "energetico", "enerigia": "energetico", "energizante": "energetico", "energico": "energetico",
    "hidrat": "hidratante", "rehidratante": "hidratante", "isotonica": "isotonico", "isotonic": "isotonico",
    "vegan": "vegana", "vegetal": "vegana", "vegano": "vegana", "veggie": "vegana", "soy": "soya",
    "strawberry": "fresa", "vanilla": "vainilla", "banana": "banano", "watermelon": "sandia", "coconut": "coco",
    "pineapple": "pina", "grape": "uva", "blueberry": "arandano", "blueberrie": "arandano", "cherry": "cereza",
    "lime": "lima", "coffee": "cafe", "cookie": "cookies", "capuccino": "capuchino", "cappuccino": "capuchino",
    "frapuccino": "capuchino", "amino": "aminoacido", "caps": "capsula", "tab": "tableta", "tabs": "tableta",
    "sachet": "sobre", "sachets": "sobre", "iso": "isolate",
    "stick": "sobre", "hydrolized": "hidrolizada", "hidrolyzed": "hidrolizada", "libra": "lb", "gel": "gel",
    "gomita": "goma", "masticable": "goma", "peanut": "mani", "caramel": "caramelo", "chocoavellana": "avellana",
    "bloqueador": "protector",
}
TERMINOS = set(SINONIMOS.values())
PATRON_TOKEN = re.compile(r"\d+(?:\.\d+)?[a-z]*|[a-z][a-z0-9]*")


def singular(palabra):
    """Quita el plural: barras -> barra, geles -> gel. No toca palabras de cuatro letras o menos."""
    if len(palabra) <= 4 or not palabra.isalpha() or palabra == "cookies":
        return palabra
    if re.search(r"[aeiou][lrnd]es$", palabra):
        return palabra[:-2]
    return palabra[:-1] if re.search(r"[aeiou]s$", palabra) else palabra


def quitar_vacias(palabras):
    """Quita las palabras vacías, pero conserva "sin" siempre y "con" cuando distingue la variante."""
    salida = []
    for i, p in enumerate(palabras):
        if p == "con":
            if i + 1 < len(palabras) and palabras[i + 1] in CAMBIAN:
                salida.append(p)
        elif p not in VACIAS and not (len(p) == 1 and p.isalpha()):
            salida.append(p)
    return salida


def tokenizar(texto):
    """Procesamiento completo que usan el corpus y la consulta."""
    texto = normalizar(texto)
    for patron, forma in FRASES:
        texto = re.sub(patron, forma, texto)
    palabras = PATRON_TOKEN.findall(unir_medidas(texto))
    palabras = [SINONIMOS.get(s, s) for s in map(singular, quitar_vacias(palabras))]
    return palabras


def pasos_vocabulario(textos):
    """Vocabulario después de agregar cada paso del procesamiento, en orden."""
    textos = [str(t or "") for t in textos]
    pasos = []

    def anotar(nombre, listas):
        conteo = Counter(p for l in listas for p in l)
        pasos.append({"paso": nombre, "vocabulario": len(conteo), "tokens": sum(conteo.values()),
                      "una_vez": sum(v == 1 for v in conteo.values())})

    anotar("Texto original separado por espacios", [t.split() for t in textos])
    t = [quitar_html(x) for x in textos]
    anotar("Sin HTML", [x.split() for x in t])
    t = [x.lower() for x in t]
    anotar("Minúsculas", [x.split() for x in t])
    t = [quitar_tildes(EMOJI.sub(" ", x)) for x in t]
    anotar("Sin tildes ni emojis", [x.split() for x in t])
    anotar("Sin puntuación", [re.findall(r"[a-z0-9]+", x) for x in t])
    listas = [PATRON_TOKEN.findall(unir_medidas(x)) for x in t]
    anotar("Medidas en un solo token", listas)
    listas = [quitar_vacias(l) for l in listas]
    anotar("Sin palabras vacías (lista revisada)", listas)
    listas = [[singular(p) for p in l] for l in listas]
    anotar("Singular", listas)
    anotar("Sinónimos y frases", [tokenizar(x) for x in textos])
    return pd.DataFrame(pasos)


# -- distancia de edición

def distancia(a, b, tope=None):
    """Distancia de edición con intercambio de letras vecinas (Damerau-Levenshtein).

    Con tope, devuelve tope + 1 apenas se sabe que lo supera."""
    if a == b:
        return 0
    if tope is not None and abs(len(a) - len(b)) > tope:
        return tope + 1
    previa2, previa = None, list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        actual = [i]
        for j, cb in enumerate(b, 1):
            costo = min(previa[j] + 1, actual[j - 1] + 1, previa[j - 1] + (ca != cb))
            if i > 1 and j > 1 and ca == b[j - 2] and a[i - 2] == cb:
                costo = min(costo, previa2[j - 2] + 1)
            actual.append(costo)
        if tope is not None and min(actual) > tope:
            return tope + 1
        previa2, previa = previa, actual
    return previa[-1]


def similitud_cadenas(a, b):
    return 1 - distancia(a, b) / max(len(a), len(b), 1)


# -- marcas

UMBRAL_MARCA = 0.85   # similitud mínima para unir dos formas de escribir una marca
SIN_MARCA = {"", "generico", "generica", "presentacion", "sin marca", "otros", "locatel", "farmatodo", "exito"}
SUFIJOS_MARCA = re.compile(r"\b(?:sports? nutrition|nutrition|pharma|sport)$")
SUBMARCAS = [   # líneas que en el corpus aparecen junto a su casa fabricante (patrón en el nombre -> marca)
    (r"nutramer[ic]+an|\bbi ?-?pro\b|mega ?soy|crea ?stack|gluta ?stack|megaplex|radical|fit ?bar|\bgainz\b|mega ?carbs|"
     r"nitro ?shock|\bmyth\b|res\+?cue|100 ?%? +(?:cookies.*)?whey protein(?! con)", "Nutramerican"),
    (r"\biso ?-?100\b|dymat[iy]ze", "Dymatize"),
    (r"creatine time|whey ?elite|isolate gourmet|isolate army|whey army|glutamine fast|dylator|beef isolate", "Vitanas"),
    (r"optimum|gold standard", "Optimum Nutrition"),
    (r"muscle ?tech|nitro ?tech", "MuscleTech"),
    (r"protein choi[cs]e", "Protein Choice"),
    (r"new wealth", "New Wealth"),
    (r"hi protein", "Hi Protein"),
    (r"nutrefort", "Nutrefort"),
    (r"\bfarmatodo\b", "Farmatodo"),   # marca propia; si solo lo dice el sitio, no es la marca del producto
]
ALIAS_MARCA = {"ox electro": "ox", "sportiva": "benet", "roctane": "gu", "iso dymatize": "dymatize",
               "creatine time": "vitanas", "mega soy": "nutramerican", "crea stack": "nutramerican",
               "radical power": "nutramerican", "100% whey protein": "nutramerican", "whey protein": "",
               "res+cue": "nutramerican", "mega carbs": "nutramerican", "gainz": "nutramerican", "myth": "nutramerican",
               "megaplex": "nutramerican", "megaplex creatine power": "nutramerican", "fitbar": "nutramerican",
               "bipro": "nutramerican", "nitro tech": "muscletech", "creactina": "creactina"}
MOSTRAR_MARCA = {"new health": "New Wealth", "gu": "GU", "imn": "IMN", "fhn": "FHN", "tnt": "TNT", "tfp": "TFP", "sis": "SIS", "ox": "Ox",
                 "optimum": "Optimum Nutrition", "allen": "Allen Nutrition", "muscletech": "MuscleTech", "ic100": "IC100", "pwrlab": "PwrLab",
                 "elitemax": "Elitemax", "met-rx": "Met-Rx", "ffi group": "FFI Group", "warp": "Warp"}


def clave_marca(marca):
    """Forma corta de una marca del sitio: sin tildes ni sufijos genéricos (nutrition, pharma, sport)."""
    marca = normalizar(marca)
    marca = ALIAS_MARCA.get(marca, marca)
    corta = SUFIJOS_MARCA.sub("", marca).strip()
    if corta.endswith("pharma"):
        corta = corta[:-6]
    return "" if corta in SIN_MARCA else corta


def construir_gazetteer(marcas, umbral=UMBRAL_MARCA):
    """Diccionario {forma escrita: marca} a partir de las marcas del corpus.

    Las formas con similitud de edición mayor o igual al umbral se unen a la más frecuente."""
    conteo = Counter(filter(None, map(clave_marca, marcas)))
    canonicas, gazetteer, uniones = [], {}, []
    for forma, _ in conteo.most_common():
        junta = forma.replace(" ", "")
        parecidas = [(similitud_cadenas(junta, c.replace(" ", "")), c) for c in canonicas]
        s, mejor = max(parecidas, default=(0, None))
        if s >= umbral:
            gazetteer[forma] = gazetteer[mejor]
        else:
            canonicas.append(forma)
            gazetteer[forma] = MOSTRAR_MARCA.get(forma, forma.title())
        uniones.append({"forma": forma, "anuncios": conteo[forma], "mas_parecida": mejor, "similitud": round(s, 3),
                        "unida": s >= umbral, "marca": gazetteer[forma]})
    for patron, marca in SUBMARCAS:
        gazetteer.setdefault(normalizar(marca), marca)
    return gazetteer, pd.DataFrame(uniones)


def confundible(forma):
    """Marca que se parece tanto a una palabra de la categoría que no se puede buscar con errores (Creactina)."""
    return any(similitud_cadenas(forma, t) >= UMBRAL_MARCA for t in TERMINOS)


def extraer_marca(texto, gazetteer, marca_sitio=None):
    """(marca, de dónde salió): primero las líneas conocidas y el gazetteer en el nombre; si no, la marca del sitio."""
    texto = normalizar(texto)
    for patron, marca in SUBMARCAS:
        if re.search(patron, texto):
            return marca, "línea"
    palabras = re.findall(r"[a-z0-9+\-]+", texto)
    mejor = None
    for n in (4, 3, 2, 1):
        for i in range(len(palabras) - n + 1):
            trozo = " ".join(palabras[i:i + n])
            if trozo in gazetteer:
                return gazetteer[trozo], "nombre"
            junta = trozo.replace(" ", "")
            if len(junta) >= 7 and mejor is None:   # con menos letras un error puede ser otra palabra
                for forma, marca in gazetteer.items():
                    f = forma.replace(" ", "")
                    if (len(f) >= 7 and abs(len(f) - len(junta)) <= 2
                            and similitud_cadenas(junta, f) >= UMBRAL_MARCA and not confundible(f)):
                        mejor = marca
                        break
    if mejor:
        return mejor, "nombre (parecida)"
    clave = clave_marca(marca_sitio)
    return (gazetteer.get(clave, clave.title()), "sitio") if clave else (None, None)


# -- contenido y unidades del empaque

FACTOR = {"kg": ("g", 1000), "g": ("g", 1), "lb": ("g", 453.6), "ml": ("ml", 1), "l": ("ml", 1000)}
N = r"(\d+(?:\.\d+)?)"
M = r"(kg|g|lb|ml|l)\b"
CONTEO = (r"(?:und|capsulas?|caps?|tabletas?|tabs?|softgels?|sobres?|sticks?|sachets?|barras?|geles|gel|latas?|"
          r"botellas?|frascos?|tarros?|porciones(?= de)|gomas|cajas(?= de))")
ENTERO = r"(?<![\w.])(\d{1,3})"
PORCION_MAX = 100        # g o ml: "50g x 12" es un paquete, "500g x 100" son 100 porciones del mismo tarro
CONTENIDO_MIN = 5        # g o ml: menos de eso es un error del anuncio ("Proteína ... (2 gr)")
TOLERANCIA = 0.02        # 1.3 lb = 589,7 g y el empaque dice 600 g

PAQUETES = [   # (patrón, orden de los grupos: n = unidades, c = cantidad, u = unidad)
    (re.compile(rf"{ENTERO} ?(?:und|{CONTEO})? ?(?:x|de|por|c/u) ?{N}{M}"), "ncu"),   # 18 sobres x 12g, 3 x 200g
    (re.compile(rf"{N}{M} ?(?:x|por) ?{ENTERO}(?:und| ?{CONTEO})"), "cun"),          # 310ml x 24und
]
PORCION = re.compile(rf"{N}{M} ?x ?{ENTERO}(?![\w.])")                                # 50g x 12
TODAS = re.compile(rf"(?<![\w.]){N}{M}")
CUENTA = re.compile(rf"{ENTERO} ?{CONTEO}\b")
CAJA = re.compile(r"\b(?:caja|tubo|tarro|frasco|paquete|pack) ?x ?(\d{1,3})(?![\w.])")
SUELTO_FINAL = re.compile(r"\bx ?(\d{1,3})$")


def preparar_medidas(texto):
    texto = unir_medidas(normalizar(texto))
    texto = re.sub(r"[()|,;]", " ", texto)
    return re.sub(r"\s+", " ", re.sub(r"\bx (?:x|caja|paca)\b", "x", texto)).strip()


def es_combo(texto):
    """Combos de productos distintos: no tienen un solo contenido ni un precio por unidad que se pueda comparar."""
    t = normalizar(texto)
    return int(bool(re.search(r"\bcombo\b|\bkit\b|\boferta\b", t)) and not re.search(r"combo x \d+ frascos", t))


def extraer_contenido(texto):
    """(contenido total, unidad, unidades del empaque) en g, ml o und; None si el texto no lo dice."""
    if es_combo(texto):
        return None, None, None
    t = preparar_medidas(texto)
    todas = [(round(float(c) * FACTOR[u][1], 1), FACTOR[u][0]) for c, u in TODAS.findall(t)]
    medidas = [(c, u) for c, u in todas if c >= CONTENIDO_MIN]
    cuenta = CUENTA.search(t) or CAJA.search(t)

    paquetes = []   # (unidades, contenido de cada una, unidad)
    for patron, orden in PAQUETES:
        for m in patron.finditer(t):
            g = dict(zip(orden, m.groups()))
            paquetes.append((int(g["n"]), round(float(g["c"]) * FACTOR[g["u"]][1], 1), FACTOR[g["u"]][0]))
    if cuenta:
        paquetes += [(int(cuenta[1]), c, u) for c, u in todas]
    paquetes = [p for p in paquetes if 2 <= p[0] <= 60 and p[1] >= 1]

    # 1. el total está escrito: "25 sobres x 20 g 500 g", "18 sobres 216 g x 12 g c/u"
    for n, c, u in paquetes:
        escritos = [x for x, v in medidas if v == u and cerca(x, n * c, 0.05)]
        if escritos:
            return min(escritos, key=lambda x: abs(x - n * c)), u, n
    # 2. "x 25 unidades x 500 g": con muchas unidades, un gramaje alto es el total del empaque y no el de cada una
    for n, c, u in paquetes:
        if u == "g" and n >= 10 and c > PORCION_MAX:
            return c, u, n
    # 3. el total se calcula: "3 x 200 ml", "pack x 3 de 200 g", "50 g x 12"
    if paquetes:
        n, c, u = paquetes[0]
        return round(n * c, 1), u, n
    m = PORCION.search(t)
    if m and 2 <= int(m[3]) <= 60 and float(m[1]) * FACTOR[m[2]][1] <= PORCION_MAX:
        return round(int(m[3]) * float(m[1]) * FACTOR[m[2]][1], 1), FACTOR[m[2]][0], int(m[3])
    # 4. una sola medida (la última es la del empaque: "0.7 lb 360 g"), o solo la cuenta de unidades
    if medidas:
        return *medidas[-1], 1
    if cuenta or (cuenta := SUELTO_FINAL.search(t)):
        return float(cuenta[1]), "und", int(cuenta[1])
    return None, None, None


def cerca(a, b, tol=TOLERANCIA):
    return abs(a - b) <= tol * max(a, b)


# -- variante: sabor y cafeína

SABORES = {   # patrón sobre el texto normalizado -> sabor. El orden importa: primero las frases
    r"cookies? ?(?:and|&|n'?|y|con)? ?(?:cream|crema)\b|galletas? y crema|\bcookies?\b(?! dough| commotion)": "cookies and cream",
    r"frutos rojos?|\bberries\b|tri-berry": "frutos rojos", r"frutos amarillos": "frutos amarillos",
    r"frutos tropicales|\btropical\b": "tropical", r"fruit punch|ponche de frutas": "ponche de frutas",
    r"pina colada": "piña colada", r"fruto del dragon": "fruto del dragón", r"red velvet": "red velvet",
    r"birthday cake": "birthday cake", r"fruity pebbles": "fruity pebbles", r"glazed donut": "glazed donut",
    r"cheesecake": "cheesecake", r"pay de limon": "pay de limón", r"mocha": "mocha", r"\bchai\b": "chai",
    r"limonada (?:de )?coco": "coco", r"limonada rosada": "limonada rosada", r"strawberry lemonade|fresa limonada": "limonada de fresa",
    r"mora azul|moras?\b": "mora", r"arandanos?|blueberry": "arándano", r"fresas?\b|strawberry": "fresa",
    r"bananos?\b|banana": "banano", r"chocoavellana": "avellana y chocolate", r"chocolates?\b|\bcacao\b": "chocolate",
    r"vainilla|vanilla": "vainilla", r"pistacho": "pistacho", r"avellanas?": "avellana", r"macadamia": "macadamia",
    r"mango": "mango", r"maracuya|passion fruit": "maracuyá", r"gulupa": "gulupa", r"uchuva": "uchuva",
    r"pina\b|pineapple": "piña", r"naranja": "naranja", r"mandarina": "mandarina", r"lima\b": "lima",
    r"\blimon\b": "limón", r"limonada": "limonada", r"sandia|watermelon": "sandía", r"\buva\b|\bgrape\b": "uva",
    r"cereza|cherry": "cereza", r"\bmanza(?:na)?\b|green apple": "manzana", r"\bkiwi\b": "kiwi", r"guayaba": "guayaba",
    r"granada": "granada", r"\bcoco\b|coconut": "coco", r"cap+uc+h?ino|frapuc+ino": "capuchino",
    r"\bcafe\b(?!ina)|expreso": "café", r"arequipe": "arequipe", r"caramelo?\b": "caramelo", r"\bmani\b|peanut": "maní",
    r"mojito": "mojito", r"citrus": "citrus", r"brownie": "brownie", r"sin sabor|\bnatural\b(?! health| systems| freshly)|\bnaked\b": "sin sabor",
}


def extraer_sabor(texto):
    """Sabores que nombra el texto, en orden alfabético y separados por " y "; None si no nombra ninguno."""
    t = re.sub(r"crema de mani", "mani", normalizar(texto))
    encontrados = set()
    for patron, sabor in SABORES.items():
        t, n = re.subn(patron, " ", t)
        if n:
            encontrados |= set(sabor.split(" y "))
    if len(encontrados) > 1:
        encontrados.discard("sin sabor")
    return " y ".join(sorted(encontrados)) or None


def extraer_cafeina(texto):
    """"con", "sin" o None si el texto no habla de cafeína."""
    t = normalizar(texto)
    if re.search(r"sin cafeina|caffeine free", t):
        return "sin"
    return "con" if re.search(r"cafeina|caffeine|\bcaf\b", t) else None


def presentacion(contenido, unidad, unidades):
    """Texto para mostrar: "900 g", "12 und", "720 g (12 und)"."""
    if contenido is None or contenido != contenido:
        return None
    texto = f"{contenido:,.0f}".replace(",", ".") if contenido == int(contenido) else f"{contenido:.1f}".replace(".", ",")
    extra = f" ({int(unidades)} und)" if unidad != "und" and unidades and unidades == unidades and unidades > 1 else ""
    return f"{texto} {unidad}{extra}"


# Palabras del nombre que no distinguen una línea de producto de otra: tipo, forma, empaque y relleno
GENERICAS = set("""proteina aminoacido preentreno barra gel bebida hidratante electrolito energetico isotonico
monohidratada whey vegana alimento nutritivo suplemento dietario deportivo nutricional nutrition polvo powder tarro frasco
bolsa caja paquete sobre doypack doy pack lata envase plastico pote tubo paca unidad individual servicio serv porcion
sabor pharma liquido tableta capsula goma recuperador pura suplecol cream creamy crema con sin base verde manza panela colombia""".split())


def extraer_linea(nombre, marca=None, sabor=None):
    """Palabras que identifican la línea del producto: el nombre sin marca, sabor, medidas ni palabras genéricas."""
    quitar = set(tokenizar(marca)) | set(tokenizar(sabor)) | GENERICAS
    palabras = [p for p in tokenizar(nombre) if p not in quitar and not p[0].isdigit()]
    return " ".join(dict.fromkeys(p for p in palabras if not p.startswith("nutram"))) or None


def extraer_atributos(nombre, gazetteer, marca_sitio=None):
    """Marca, línea, contenido, unidad, unidades, sabor y cafeína de un texto (anuncio o consulta)."""
    marca, origen = extraer_marca(nombre, gazetteer, marca_sitio)
    contenido, unidad, unidades = extraer_contenido(nombre)
    sabor = extraer_sabor(nombre)
    return {"marca": marca, "origen_marca": origen, "linea": extraer_linea(nombre, marca, sabor),
            "contenido": contenido, "unidad": unidad, "unidades": unidades, "sabor": sabor, "cafeina": extraer_cafeina(nombre), "combo": es_combo(nombre)}


# -- corpus

def tipo_producto(texto):
    """Tipo de producto con las reglas de palabras clave del Taller 1 (proteína, gel, barra...)."""
    from scraper import subcategoria
    return subcategoria(normalizar(texto))


def descripcion_limpia(nombre, texto_original):
    """Descripción en texto plano: lo que trae texto_original además del nombre, sin partes repetidas."""
    partes, vistas = [], {normalizar(nombre)}
    texto = str(texto_original or "").replace(str(nombre or ""), " ", 1)
    for parte in texto.split(" | "):
        parte = quitar_html(parte)
        clave = normalizar(parte)
        if clave and clave not in vistas:
            partes.append(parte)
            vistas.add(clave)
    return " ".join(partes) or None


def leer_corpus(con):
    """Un documento por anuncio de la categoría, con su descripción en texto plano."""
    df = pd.read_sql_query("""SELECT id_anuncio, comercio, nombre, texto_original, marca_sitio, categoria_sitio
                              FROM anuncios WHERE en_categoria = 1 ORDER BY id_anuncio""", con)
    df["descripcion"] = [descripcion_limpia(n, t) for n, t in zip(df["nombre"], df["texto_original"])]
    return df


def atributos_corpus(df):
    """(atributos de cada anuncio, gazetteer, tabla de uniones de marcas). No usa EAN, SKU ni los campos de los
    talleres anteriores: solo el nombre del anuncio y la marca que publica el sitio."""
    gazetteer, uniones = construir_gazetteer(df["marca_sitio"])
    filas = [extraer_atributos(n, gazetteer, m) for n, m in zip(df["nombre"], df["marca_sitio"])]
    atributos = pd.DataFrame(filas, index=df.index)
    atributos.insert(0, "id_anuncio", df["id_anuncio"])
    atributos["tipo"] = [tipo_producto(n) for n in df["nombre"]]
    atributos["presentacion"] = [presentacion(c, u, n) for c, u, n in
                                 zip(atributos["contenido"], atributos["unidad"], atributos["unidades"])]
    return atributos, gazetteer, uniones


# -- vectorización

def documento(nombre, marca=None, sabor=None):
    """Texto que se vectoriza: los tokens del nombre y la marca y el sabor estandarizados, si el nombre no los trae."""
    palabras = tokenizar(nombre)
    for extra in (marca, sabor):
        palabras += [p for p in tokenizar(extra) if extra and p not in palabras]
    return " ".join(palabras)


def vocabulario_palabras(documentos, min_bigrama=2):
    """Todas las palabras (una marca puede aparecer una sola vez) y los bigramas que están en min_bigrama documentos."""
    cv = CountVectorizer(token_pattern=r"\S+", lowercase=False, ngram_range=(1, 2), binary=True)
    df = np.asarray(cv.fit_transform(documentos).sum(axis=0)).ravel()
    return [t for t, i in sorted(cv.vocabulary_.items()) if " " not in t or df[i] >= min_bigrama]


def pesos_bm25(conteos, k1=1.5, b=0.75):
    """Matriz dispersa con el peso BM25 de cada término en cada anuncio; el puntaje es la suma de las columnas."""
    n, largo = conteos.shape[0], np.asarray(conteos.sum(axis=1)).ravel()
    df = np.bincount(conteos.indices, minlength=conteos.shape[1])
    idf = np.log(1 + (n - df + 0.5) / (df + 0.5))
    m = conteos.tocoo()
    norma = k1 * (1 - b + b * largo[m.row] / largo.mean())
    pesos = idf[m.col] * m.data * (k1 + 1) / (m.data + norma)
    return sparse.csr_matrix((pesos, (m.row, m.col)), shape=conteos.shape)


def vectorizar(documentos):
    """Representaciones del corpus: conteos y BM25 de palabras, TF-IDF de palabras, TF-IDF de caracteres y LSA."""
    vocabulario = vocabulario_palabras(documentos)
    opciones = dict(token_pattern=r"\S+", lowercase=False, ngram_range=(1, 2), vocabulary=vocabulario)
    contador = CountVectorizer(**opciones).fit(documentos)
    palabras = TfidfVectorizer(**opciones, sublinear_tf=True).fit(documentos)
    caracteres = TfidfVectorizer(analyzer="char_wb", ngram_range=(3, 5), min_df=2, lowercase=False,
                                 sublinear_tf=True, dtype=np.float32).fit(documentos)
    m_palabras = palabras.transform(documentos)
    svd = TruncatedSVD(min(100, m_palabras.shape[1] - 1, m_palabras.shape[0] - 1), random_state=SEMILLA).fit(m_palabras)
    return {"contador": contador, "v_palabras": palabras, "v_caracteres": caracteres, "svd": svd,
            "m_bm25": pesos_bm25(contador.transform(documentos)), "m_palabras": m_palabras,
            "m_caracteres": caracteres.transform(documentos),
            "m_lsa": normalize(svd.transform(m_palabras)).astype(np.float32)}


# -- emparejamiento entre comercios

UMBRAL_PAR = 0.30      # similitud mínima para proponer un par (se justifica en el documento)
SIN_DATO = 0.9         # factor del puntaje si solo uno de los dos anuncios dice el sabor
LINEA_PARCIAL = 0.85   # factor si cada anuncio nombra algo de la línea que el otro no ("Bipro Classic", "Bipro Mass")
MARGEN = 0.7           # un par que no es el mejor de los dos lados debe llegar al 70 % del mejor del otro anuncio


def mismo_contenido(a, b):
    """Mismo contenido (2 % de tolerancia) y mismo número de unidades. Si uno solo dice las unidades ("30 sachets")
    y el otro también el gramaje ("360 g x 30"), basta con que coincidan las unidades."""
    if a["contenido"] is None or b["contenido"] is None or a["unidades"] != b["unidades"]:
        return False
    if a["unidad"] == b["unidad"]:
        return cerca(a["contenido"], b["contenido"])
    return "und" in (a["unidad"], b["unidad"]) and a["unidades"] > 1


def comparar_atributos(a, b):
    """(cumple las reglas, motivo del rechazo, factor del puntaje) para dos anuncios de comercios distintos."""
    if a["combo"] or b["combo"]:
        return False, "combo", 0
    if not a["marca"] or a["marca"] != b["marca"]:
        return False, "marca", 0
    if not mismo_contenido(a, b):
        return False, "presentación", 0
    if a["sabor"] and b["sabor"] and a["sabor"] != b["sabor"]:
        return False, "sabor", 0
    if a["cafeina"] and b["cafeina"] and a["cafeina"] != b["cafeina"]:
        return False, "cafeína", 0
    la, lb = set((a["linea"] or "").split()), set((b["linea"] or "").split())
    if la and lb and not la & lb:
        return False, "línea", 0
    factor = 1 if bool(a["sabor"]) == bool(b["sabor"]) else SIN_DATO
    return True, None, factor * (LINEA_PARCIAL if la - lb and lb - la else 1)


def registros(atributos):
    """Atributos como lista de diccionarios, con None en los vacíos."""
    return atributos.astype(object).where(atributos.notna(), None).to_dict("records")


def pares_candidatos(atributos, comercios, similitud):
    """Todos los pares de comercios distintos que cumplen las reglas, con su puntaje."""
    filas, r, comercios = [], registros(atributos), list(comercios)
    por_marca = {}
    for i, a in enumerate(r):
        if a["marca"]:
            por_marca.setdefault(a["marca"], []).append(i)
    for grupo in por_marca.values():
        for x, i in enumerate(grupo):
            for j in grupo[x + 1:]:
                if comercios[i] != comercios[j]:
                    cumple, _, factor = comparar_atributos(r[i], r[j])
                    if cumple:
                        filas.append((i, j, comercios[i], comercios[j], factor * float(similitud[i, j])))
    return pd.DataFrame(filas, columns=["i", "j", "comercio_i", "comercio_j", "puntaje"])


def elegir_mejores(candidatos, umbral=UMBRAL_PAR):
    """Para cada anuncio, el candidato de mayor puntaje en cada uno de los otros comercios, si llega al umbral."""
    c = candidatos.copy()
    c["mejor_i"] = c.groupby(["i", "comercio_j"])["puntaje"].transform("max")
    c["mejor_j"] = c.groupby(["j", "comercio_i"])["puntaje"].transform("max")
    es_mejor = c["puntaje"] >= c[["mejor_i", "mejor_j"]].min(axis=1)
    cercano = c["puntaje"] >= MARGEN * c[["mejor_i", "mejor_j"]].max(axis=1)
    c = c[es_mejor & cercano & (c["puntaje"] >= umbral)]
    return c.drop(columns=["mejor_i", "mejor_j"]).sort_values("puntaje", ascending=False).reset_index(drop=True)


def emparejar(atributos, comercios, m_caracteres, umbral=UMBRAL_PAR):
    """Pares propuestos: coseno sobre TF-IDF de caracteres y reglas de marca, presentación, sabor y línea."""
    similitud = (m_caracteres @ m_caracteres.T).tocsr()
    return elegir_mejores(pares_candidatos(atributos, comercios, similitud), umbral)


# -- corrección ortográfica de la consulta

MIN_CANDIDATA = 2      # veces que debe aparecer una palabra en los nombres de los anuncios para proponerla
RAZON_ERROR = 20       # una palabra que aparece una o dos veces junto a otra 20 veces más frecuente es un error del anuncio


def contar_palabras(textos):
    return Counter(p for t in textos for p in re.findall(r"[a-z]+", normalizar(t)) if len(p) >= 3)


def construir_diccionario(corpus, otros_nombres, gazetteer):
    """Palabras que se pueden proponer como corrección (con su frecuencia) y palabras válidas, que no se corrigen.

    Cuentan los nombres de todos los anuncios de la base, también los que están fuera de la categoría: por eso "shampoo"
    no se cambia por otra palabra aunque aquí no se vendan champús. Las palabras de las descripciones, las marcas y los
    sinónimos también son válidas."""
    nombres, descripciones = contar_palabras(corpus["nombre"]), contar_palabras(corpus["descripcion"].dropna())
    fuera = contar_palabras(otros_nombres)
    marcas = {p for forma in gazetteer for p in forma.split() if p.isalpha()}
    terminos = marcas | TERMINOS | {"preentreno"}
    propuestas = nombres + fuera
    propuestas.update({p: MIN_CANDIDATA for p in terminos if p.isalpha() and len(p) >= 4})
    propuestas = {p: n for p, n in propuestas.items() if n >= MIN_CANDIDATA and len(p) >= 4 and p not in VACIAS}
    return {"propuestas": propuestas, "frecuencia": nombres + descripciones + fuera,
            "validas": terminos | VACIAS | set(SINONIMOS) | set(UNIDAD_TOKEN) | {"combo"}}


def corregir_palabra(palabra, diccionario):
    """Palabra más cercana del corpus (distancia 1, o 2 si tiene 8 letras o más). Los números y las palabras de menos de
    cinco letras no se tocan: "cara" está a una letra de "caja" y de "para"."""
    validas, propia = diccionario["validas"], diccionario["frecuencia"].get(palabra, 0)
    if len(palabra) < 5 or not palabra.isalpha() or palabra in validas or singular(palabra) in validas or propia > 2:
        return palabra
    tope = 1 if propia or len(palabra) < 8 else 2   # si aparece en el corpus solo se acepta un error de una letra
    mejor = None
    for candidata, n in diccionario["propuestas"].items():
        if abs(len(candidata) - len(palabra)) > tope or (propia and n < RAZON_ERROR * propia):
            continue
        d = distancia(palabra, candidata, tope)
        if d <= tope and (d < 2 or candidata[0] == palabra[0]) and (mejor is None or (d, -n) < mejor[0]):
            mejor = ((d, -n), candidata)
    return mejor[1] if mejor else palabra


def corregir_consulta(consulta, diccionario):
    """(consulta corregida, lista de cambios). Conserva el orden, los números y los signos."""
    cambios = []

    def cambiar(m):
        original = m[0]
        nueva = corregir_palabra(original, diccionario)
        if nueva != original:
            cambios.append((original, nueva))
        return nueva

    return re.sub(r"(?<![\w.])[a-z]+(?![\w])", cambiar, normalizar(consulta)), cambios


# -- buscador

ESTRATEGIAS = {"bm25": "BM25 (palabras)", "hibrida": "Híbrida (caracteres + atributos)"}
PESO_TEXTO = 0.6       # la híbrida pesa 60 % el texto y 40 % la coincidencia de atributos
MIN_COBERTURA = 0.45   # un anuncio es relevante si tiene esta parte del peso IDF de las palabras de la consulta...
MIN_COSENO = 0.55      # ...o, en la híbrida, si el coseno de caracteres es alto aunque las palabras no sean iguales
MIN_ATRIBUTOS = 0.75   # ...o si cumple esta parte de los atributos de una consulta que dice el tipo de producto


def atributos_consulta(consulta, gazetteer):
    """Atributos que menciona la consulta. Un número sin unidad ("anticaspa 400") se compara con el contenido."""
    a = extraer_atributos(consulta, gazetteer)
    a["tipo"] = tipo_producto(consulta)
    a["numero"] = None
    if a["contenido"] is None:
        numeros = re.findall(r"(?<![\w.])(\d{2,4})(?![\w.%])", re.sub(r"iso ?100|100 ?%", "", normalizar(consulta)))
        a["numero"] = float(numeros[-1]) if numeros else None
    return a


def coincidencia_atributos(q, r):
    """Parte de los atributos de la consulta que cumple cada anuncio (0 a 1); None si la consulta no trae ninguno."""
    puntos = []
    if q["marca"]:
        puntos.append([x["marca"] == q["marca"] for x in r])
    if q["tipo"]:
        puntos.append([x["tipo"] == q["tipo"] for x in r])
    if q["unidad"] == "und":   # "barra x 12": importa cuántas unidades trae el empaque, no su gramaje
        puntos.append([x["unidades"] == q["unidades"] for x in r])
    elif q["contenido"]:
        puntos.append([bool(x["contenido"]) and x["unidad"] == q["unidad"] and cerca(x["contenido"], q["contenido"])
                       and (q["unidades"] == 1 or x["unidades"] == q["unidades"]) for x in r])
    elif q["numero"]:
        puntos.append([bool(x["contenido"]) and cerca(x["contenido"], q["numero"]) for x in r])
    if q["sabor"]:
        pedidos = set(q["sabor"].split(" y "))
        puntos.append([len(pedidos & set((x["sabor"] or "").split(" y "))) / len(pedidos) for x in r])
    if q["cafeina"]:
        puntos.append([1 if x["cafeina"] == q["cafeina"] else 0.5 if x["cafeina"] is None else 0 for x in r])
    return np.mean(np.array(puntos, dtype=float), axis=0) if puntos else None


def cobertura(palabras, objetos):
    """Parte del peso IDF de las palabras de la consulta que tiene cada anuncio. No cuenta los números, y una palabra
    que no está en el corpus pesa más que cualquiera conocida: así "crema para la cara" no devuelve cualquier crema."""
    idf, voc = objetos["v_palabras"].idf_, objetos["v_palabras"].vocabulary_
    palabras = [p for p in dict.fromkeys(palabras) if not p[0].isdigit()]
    pesos = np.array([idf[voc[p]] if p in voc else 1.5 * idf.max() for p in palabras])
    conocidas = [i for i, p in enumerate(palabras) if p in voc]
    if not conocidas:
        return np.zeros(len(objetos["ids"]))
    tiene = objetos["m_bm25"][:, [voc[palabras[i]] for i in conocidas]] > 0
    return np.asarray(tiene @ pesos[conocidas]).ravel() / pesos.sum()


def puntuar(consulta, objetos, estrategia="hibrida"):
    """Puntaje de cada anuncio para la consulta; 0 si no es relevante."""
    palabras = tokenizar(consulta)
    texto = [" ".join(palabras)]
    cubre = cobertura(palabras, objetos)
    if estrategia == "bm25":
        terminos = objetos["contador"].transform(texto).indices
        puntaje = np.asarray(objetos["m_bm25"][:, terminos].sum(axis=1)).ravel()
        return np.where(cubre >= MIN_COBERTURA, puntaje, 0)
    if estrategia == "tfidf":
        return np.where(cubre > 0, (objetos["m_palabras"] @ objetos["v_palabras"].transform(texto).T).toarray().ravel(), 0)
    if estrategia == "lsa":
        q = normalize(objetos["svd"].transform(objetos["v_palabras"].transform(texto)))
        return np.where(cubre > 0, np.clip((objetos["m_lsa"] @ q.T).ravel(), 0, None), 0)
    coseno = (objetos["m_caracteres"] @ objetos["v_caracteres"].transform(texto).T).toarray().ravel()
    relevante = (cubre >= MIN_COBERTURA) | (coseno >= MIN_COSENO)
    if estrategia == "hibrida":
        q = atributos_consulta(consulta, objetos["gazetteer"])
        atributos = coincidencia_atributos(q, objetos["registros"])
        if atributos is not None:
            if q["tipo"]:   # también es relevante un anuncio que cumple casi todo lo pedido con otras palabras
                relevante |= (atributos >= MIN_ATRIBUTOS) & (coseno > 0)
            coseno = PESO_TEXTO * coseno + (1 - PESO_TEXTO) * atributos
    return np.where(relevante, coseno, 0)


def buscar(consulta, objetos, estrategia="hibrida", n=10, permitidos=None, corregir=True):
    """Resultados ordenados de mayor a menor puntaje.

    Devuelve un diccionario con la consulta usada, los cambios de la corrección y la tabla (posicion, id_anuncio,
    puntaje). permitidos limita la búsqueda a esos id_anuncio (los filtros de la aplicación)."""
    usada, cambios = corregir_consulta(consulta, objetos["diccionario"]) if corregir else (normalizar(consulta), [])
    puntaje = puntuar(usada, objetos, estrategia)
    if permitidos is not None:
        puntaje = np.where(np.isin(objetos["ids"], list(permitidos)), puntaje, 0)
    orden = [i for i in np.argsort(-puntaje, kind="stable")[:n] if puntaje[i] > 0]
    tabla = pd.DataFrame({"posicion": range(1, len(orden) + 1), "id_anuncio": objetos["ids"][orden],
                          "puntaje": puntaje[orden].round(4)})
    return {"consulta": usada, "cambios": cambios, "resultados": tabla}


# -- temas

N_TEMAS = 13           # se justifica en el documento con la silueta, la coherencia y el tamaño de los temas
SIN_TEMA = set("""tarro frasco bolsa caja paquete sobre doypack doy pack lata envase plastico pote paca tubo unidad
individual polvo und sabor con sin nutrition suplecol servicio pura cream creamy crema fruto rojo sport nuevo power pro
verde""".split())   # palabras de empaque y relleno que unían productos distintos
AMPLIAR = {"iso100": ["isolate", "proteina"], "bipro": ["proteina"], "whey": ["proteina"], "isolate": ["proteina"],
           "gourmet": ["proteina"], "crea": ["creatina"]}   # líneas cuyo nombre no dice qué son
NOMBRES_TEMAS = {   # nombre puesto a mano según los términos con más peso; la clave es el término que lo identifica
    "gel": "Geles y gomas energéticas", "monohidratada": "Creatina monohidratada", "stack": "Crea Stack y combos",
    "hidratante": "Hidratantes y electrolitos", "barra": "Barras y snacks de proteína", "whey": "Proteína whey",
    "bipro": "Línea Bipro", "isolate": "Proteína isolate", "preentreno": "Preentrenos", "vegana": "Proteína vegana",
    "ganador": "Ganadores de peso", "aminoacido": "Aminoácidos y glutamina", "tortilla": "Otras proteínas",
}


def documento_tema(nombre, marca=None, sabor=None):
    """Palabras que dicen qué es el producto: sin marca, sabor, medidas ni empaque."""
    quitar = set(tokenizar(marca)) | set(tokenizar(sabor)) | SIN_TEMA
    palabras = [p for p in tokenizar(nombre) if p not in quitar and not p[0].isdigit() and not p.startswith("nutram")]
    for p in list(palabras):
        palabras += [x for x in AMPLIAR.get(p, []) if x not in palabras]
    return " ".join(palabras)


def matriz_temas(documentos):
    v = TfidfVectorizer(token_pattern=r"\S+", lowercase=False, min_df=3, sublinear_tf=True)
    return v, v.fit_transform(documentos)


def ajustar_temas(documentos, k=N_TEMAS):
    """NMF sobre TF-IDF. Devuelve el vectorizador, el modelo y la tabla de temas con sus términos y su nombre."""
    v, x = matriz_temas(documentos)
    modelo = NMF(k, init="nndsvda", max_iter=1000, random_state=SEMILLA).fit(x)
    terminos, usados, filas = v.get_feature_names_out(), set(), []
    for t, pesos in enumerate(modelo.components_):
        orden = [terminos[i] for i in pesos.argsort()[::-1][:10] if pesos[i] > 0]
        clave = next((p for p in orden if p in NOMBRES_TEMAS and p not in usados), None)
        usados.add(clave)
        filas.append({"id_tema": t, "nombre": NOMBRES_TEMAS.get(clave, " / ".join(orden[:3])), "terminos": ", ".join(orden)})
    return v, modelo, pd.DataFrame(filas)


def asignar_temas(documentos, v, modelo):
    """(tema de mayor peso, parte del peso total que se lleva); -1 si ninguna palabra está en el vocabulario."""
    w = modelo.transform(v.transform(documentos))
    total = w.sum(axis=1)
    return np.where(total > 0, w.argmax(axis=1), -1), np.divide(w.max(axis=1), total, out=np.zeros(len(w)), where=total > 0)


def coherencia(v, modelo, x, n_terminos=8):
    """Coherencia NPMI media de los temas: qué tanto aparecen juntos sus términos en los mismos anuncios."""
    b = (x > 0).astype(float)
    n, df, juntos = x.shape[0], np.asarray(b.sum(axis=0)).ravel(), (b.T @ b).tocsr()
    valores = []
    for pesos in modelo.components_:
        top = pesos.argsort()[::-1][:n_terminos]
        for a in range(len(top)):
            for c in range(a):
                p = juntos[top[a], top[c]] / n
                valores.append(-1 if p == 0 else math.log(p * n * n / (df[top[a]] * df[top[c]])) / -math.log(p))
    return float(np.mean(valores))


# -- objetos precalculados

def construir_objetos(corpus, atributos, gazetteer, otros_nombres):
    """Todo lo que necesita el buscador, en un diccionario que se guarda con joblib. Las matrices son dispersas."""
    documentos = [documento(n, m, s) for n, m, s in zip(corpus["nombre"], atributos["marca"], atributos["sabor"])]
    return {"ids": corpus["id_anuncio"].to_numpy(dtype="int64"), "documentos": documentos, "gazetteer": gazetteer,
            "registros": registros(atributos), "diccionario": construir_diccionario(corpus, otros_nombres, gazetteer),
            **vectorizar(documentos)}


def guardar_objeto(objeto, nombre, carpeta=OBJETOS):
    Path(carpeta).mkdir(exist_ok=True)
    joblib.dump(objeto, Path(carpeta) / f"{nombre}.joblib", compress=3)


def cargar_objeto(nombre, carpeta=OBJETOS):
    return joblib.load(Path(carpeta) / f"{nombre}.joblib")
