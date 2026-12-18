"""Evaluación del Taller 4: tablas y figuras que lee taller_4.qmd.

python evaluar.py --preparar   crea las plantillas que se marcan a mano (no borra las marcas que ya existen)
python evaluar.py              calcula todo con las marcas que haya y deja tablas y figuras en resultados/"""

import argparse
import json
import re
import time
from contextlib import closing

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
import pandas as pd
from sklearn.cluster import KMeans
from sklearn.metrics import silhouette_score

import construir
import scraper
import texto

CARPETA = scraper.CARPETA
TABLAS, FIGURAS = CARPETA / "resultados" / "tablas", CARPETA / "resultados" / "figuras"
REVISION = CARPETA / "revision"
CONSULTAS = CARPETA / "consultas_prueba.csv"
RELEVANCIA = REVISION / "relevancia.csv"          # una marca por consulta y anuncio
EVALUACION = CARPETA / "evaluacion_consultas.csv"  # las mismas marcas por estrategia y posición (lo que pide el enunciado)
ATRIBUTOS = REVISION / "atributos_revisados.csv"
PARES = construir.PARES
POR_COMERCIO = 10    # anuncios no comparables de cada comercio en la muestra de atributos
K = 5
COLORES = {"Exito": "#E0A100", "Farmatodo": "#1F5AA6", "Locatel": "#1E9E4A"}
NOMBRE = {"Exito": "Éxito", "Farmatodo": "Farmatodo", "Locatel": "Locatel"}
AZUL, NARANJA, GRIS = "#257de0", "#f47230", "#9c9c9c"


# -- datos comunes

def cargar():
    """Corpus, atributos y objetos calculados en memoria con las mismas funciones que usa construir.py."""
    with closing(scraper.conectar(scraper.BASE)) as con:
        corpus = texto.leer_corpus(con)
        base = pd.read_sql_query("""SELECT a.id_anuncio, a.ean, a.id_producto_comun, a.comparable, a.subcategoria_std, a.url,
                                           u.precio, u.fecha_consulta
                                    FROM anuncios a LEFT JOIN v_ultimo_precio u ON u.id_anuncio = a.id_anuncio
                                    WHERE a.en_categoria = 1 ORDER BY a.id_anuncio""", con)
        otros = pd.read_sql_query("SELECT comercio, nombre, motivo_exclusion FROM anuncios WHERE en_categoria = 0", con)
    atributos, gazetteer, uniones = texto.atributos_corpus(corpus)
    objetos = texto.construir_objetos(corpus, atributos, gazetteer, otros["nombre"])
    return {"corpus": corpus, "base": base, "otros": otros, "atributos": atributos, "uniones": uniones, "objetos": objetos}


def guardar(df, nombre):
    df.to_csv(TABLAS / f"{nombre}.csv", index=False)


def leer_marcas(ruta, columna):
    """Filas ya marcadas a mano; vacío si el archivo no existe."""
    if not ruta.exists():
        return pd.DataFrame()
    df = pd.read_csv(ruta)
    return df[df[columna].notna()].reset_index(drop=True)


def conservar(nuevo, ruta, clave, marcas):
    """Agrega las filas nuevas a una plantilla sin perder las marcas que ya tiene."""
    if ruta.exists():
        viejo = pd.read_csv(ruta).set_index(clave)
        nuevo = nuevo.set_index(clave)
        for c in marcas:
            nuevo[c] = viejo[c].reindex(nuevo.index).combine_first(nuevo[c]) if c in viejo else nuevo[c]
        nuevo = nuevo.reset_index()
    ruta.parent.mkdir(exist_ok=True)
    nuevo.to_csv(ruta, index=False)


# -- plantillas para la revisión a mano

def top_consultas(d):
    """Primeros resultados de cada consulta con las dos estrategias de la aplicación."""
    filas = []
    for c in pd.read_csv(CONSULTAS).itertuples():
        for e in texto.ESTRATEGIAS:
            for r in texto.buscar(c.consulta, d["objetos"], e, K)["resultados"].itertuples():
                filas.append((c.consulta, e, r.posicion, r.id_anuncio, r.puntaje))
    return pd.DataFrame(filas, columns=["consulta", "estrategia", "posicion", "id_anuncio", "puntaje"])


def pares_referencia(d):
    """Pares de comercios distintos que son el mismo producto según los comparables del Taller 1 o el EAN."""
    b, comercio = d["base"], d["corpus"]["comercio"].tolist()
    pares = {}
    for columna, origen in (("id_producto_comun", "comparable"), ("ean", "EAN")):
        for _, g in b[b[columna].notna()].groupby(columna):
            for x, i in enumerate(g.index):
                for j in g.index[x + 1:]:
                    if comercio[i] != comercio[j]:
                        pares.setdefault((i, j), origen)
    return pares


def preparar(d):
    corpus, atributos = d["corpus"], d["atributos"]
    nombre, comercio = corpus["nombre"], corpus["comercio"]
    azar = np.random.default_rng(texto.SEMILLA)

    # relevancia: cada anuncio se marca una vez por consulta, en orden al azar y sin decir qué estrategia lo trajo
    top = top_consultas(d)
    union = top[["consulta", "id_anuncio"]].drop_duplicates()
    union = union.iloc[azar.permutation(len(union))]
    orden = {c: i for i, c in enumerate(pd.read_csv(CONSULTAS)["consulta"])}
    union = union.sort_values("consulta", key=lambda s: s.map(orden), kind="stable")
    union = union.merge(corpus[["id_anuncio", "comercio", "nombre"]], on="id_anuncio").assign(relevante=np.nan, revisado_en=None)
    conservar(union.astype({"revisado_en": object}), RELEVANCIA, ["consulta", "id_anuncio"], ["relevante", "revisado_en"])

    # atributos: los comparables y una muestra al azar de los demás. Empieza con lo que dicen las reglas y la persona corrige
    comparables = d["base"]["comparable"] == 1
    muestra = [i for c in NOMBRE for i in
               sorted(azar.choice(corpus.index[(comercio == c) & ~comparables], POR_COMERCIO, replace=False))]
    orden_comparables = d["base"][comparables].sort_values(["id_producto_comun", "id_anuncio"]).index
    filas = corpus.loc[[*orden_comparables, *muestra], ["id_anuncio", "comercio", "nombre", "marca_sitio"]]
    filas["grupo"] = ["comparable"] * len(orden_comparables) + ["muestra"] * len(muestra)
    filas = filas.merge(atributos[["id_anuncio", "marca", "contenido", "unidad", "unidades", "sabor"]], on="id_anuncio")
    campos = ["marca", "contenido", "unidad", "unidades", "sabor"]
    filas = filas.assign(comentario=None, revisado_en=None).astype({"comentario": object, "revisado_en": object})
    if ATRIBUTOS.exists():   # lo ya revisado no se vuelve a llenar con las reglas
        hechas = leer_marcas(ATRIBUTOS, "revisado_en").set_index("id_anuncio")
        filas = filas.set_index("id_anuncio").astype({c: object for c in campos})
        for i in hechas.index.intersection(filas.index):
            filas.loc[i, [*campos, "comentario", "revisado_en"]] = hechas.loc[i, [*campos, "comentario", "revisado_en"]]
        filas = filas.reset_index()
    filas.to_csv(ATRIBUTOS, index=False)

    # pares: lo que propone el método fuera de los comparables y los EAN con los que no coincide
    propuestos = {(r.i, r.j): r.puntaje for r in
                  texto.emparejar(atributos, comercio, d["objetos"]["m_caracteres"]).itertuples()}
    referencia = pares_referencia(d)
    filas = []
    for (i, j) in {**propuestos, **{p: None for p, o in referencia.items() if p not in propuestos}}:
        origen = referencia.get((i, j))
        if origen == "comparable":
            continue
        grupo = "EAN igual, no propuesto" if (i, j) not in propuestos else \
                "propuesto, sin EAN en común" if origen is None else "propuesto y mismo EAN"
        filas.append({"id_anuncio_a": corpus.at[i, "id_anuncio"], "comercio_a": comercio[i], "nombre_a": nombre[i],
                      "id_anuncio_b": corpus.at[j, "id_anuncio"], "comercio_b": comercio[j], "nombre_b": nombre[j],
                      "grupo": grupo, "puntaje": propuestos.get((i, j)), "mismo_producto": np.nan, "comentario": None,
                      "revisado_en": None})
    pares = pd.DataFrame(filas).astype({"comentario": object, "revisado_en": object})
    orden = {"EAN igual, no propuesto": 0, "propuesto, sin EAN en común": 1, "propuesto y mismo EAN": 2}
    pares = pares.sort_values("puntaje").sort_values("grupo", key=lambda s: s.map(orden), kind="stable")   # primero los dudosos
    conservar(pares, PARES, ["id_anuncio_a", "id_anuncio_b"], ["mismo_producto", "comentario", "revisado_en"])
    print(f"relevancia: {len(union)} marcas, atributos: {len(muestra) + len(orden_comparables)} anuncios, pares: {len(pares)}")


# -- corpus

INGLES = set("the and with for of your you is are this it from that which each can per not will have has".split())
ESPANOL = set("el la los las de del que con para una un es su por en se como más al y o no sin tu".split())


def idioma(t):
    """Idioma de una descripción según cuáles palabras vacías tiene más."""
    palabras = re.findall(r"[a-záéíóúñ]+", t.lower())
    en, es = sum(p in INGLES for p in palabras), sum(p in ESPANOL for p in palabras)
    return "corta" if en + es < 3 else "inglés" if en > es else "español"


def evaluar_corpus(d):
    corpus, objetos = d["corpus"], d["objetos"]
    original = corpus["texto_original"].fillna("")
    desc = corpus["descripcion"].fillna("")
    largo = corpus["nombre"].map(lambda t: len(texto.tokenizar(t)))
    excluidos = d["otros"].groupby("comercio").size()
    marcas = pd.DataFrame({
        "comercio": corpus["comercio"], "anuncios": 1, "sin_descripcion": desc == "",
        "descripcion_corta": (desc != "") & (desc.str.split().str.len() < 10),
        "con_html": original.str.contains(r"<[a-zA-Z/][^>]*>"),
        "con_emojis": original.map(lambda t: bool(texto.EMOJI.search(t))),
        "descripcion_en_ingles": desc.map(idioma) == "inglés",
        "nombre_repetido": corpus.assign(n=corpus["nombre"].map(texto.normalizar)).duplicated(["comercio", "n"], keep=False),
        "nombre_con_5_tokens_o_menos": largo <= 5})
    t = marcas.groupby("comercio").sum()
    t.loc["Total"] = t.sum()
    t["fuera_de_la_categoria"] = [*excluidos.reindex(t.index[:-1]), excluidos.sum()]
    guardar(t.astype(int).T.rename_axis("medida").reset_index(), "corpus_resumen")

    largos = pd.DataFrame({"comercio": corpus["comercio"], "nombre": largo, "descripcion": desc.str.split().str.len()})
    filas = [{"comercio": c, "campo": campo, "mediana": s.median(), "minimo": s.min(), "maximo": s.max()}
             for c, g in largos.groupby("comercio") for campo in ("nombre", "descripcion")
             for s in [g.loc[g[campo] > 0, campo]]]
    guardar(pd.DataFrame(filas), "corpus_longitud")
    fig, ejes = plt.subplots(1, 3, figsize=(10, 3), sharex=True, sharey=True, layout="constrained")
    for ax, c in zip(ejes, NOMBRE):
        ax.hist(largos.loc[largos["comercio"] == c, "nombre"], bins=range(1, 32, 2), color=COLORES[c], edgecolor="white")
        ax.axvline(largos.loc[largos["comercio"] == c, "nombre"].median(), color="#191919", lw=1, ls="--")
        ax.set(title=NOMBRE[c], xlabel="Tokens del nombre")
    ejes[0].set_ylabel("Anuncios")
    figura(fig, "corpus_longitud")

    guardar(texto.pasos_vocabulario(corpus["nombre"]).assign(campo="nombre"), "texto_pasos_nombre")
    guardar(texto.pasos_vocabulario(corpus["nombre"] + " " + corpus["texto_original"].fillna("")).assign(
        campo="nombre y descripción"), "texto_pasos_todo")
    ejemplos = [1160, 1300, 356, 1377, 207]
    e = corpus[corpus["id_anuncio"].isin(ejemplos)]
    guardar(pd.DataFrame({"nombre": e["nombre"], "tokens": [" ".join(texto.tokenizar(n)) for n in e["nombre"]]}), "texto_ejemplos")
    presencia = corpus["comercio"].groupby(d["atributos"]["marca"]).nunique()
    guardar(presencia.value_counts().rename_axis("comercios").reset_index(name="marcas"), "marcas_comercios")
    guardar(d["uniones"].query("similitud >= 0.6").sort_values("similitud", ascending=False), "marcas_uniones")
    correcciones = ["creatna monohidratda", "proteian vegna", "kreatina", "gatorad uva", "iso 100 dimatize chocolate",
                    "megaplx 908 g", "elitemax 500g", "whey", "shampoo anticaspa", "crema para la cara", "zubu"]
    r = [texto.corregir_consulta(c, objetos["diccionario"]) for c in correcciones]
    guardar(pd.DataFrame({"consulta": correcciones, "se_busca": [x[0] for x in r],
                          "cambios": [", ".join(f"{a} → {b}" for a, b in x[1]) or "ninguno" for x in r]}), "texto_correccion")


# -- atributos

def mismo_sabor(a, b):
    def partes(x):
        return frozenset(filter(None, re.split(r"\s+y\s+|,", texto.normalizar(x)))) if isinstance(x, str) else frozenset()
    return partes(a) == partes(b)


def evaluar_atributos(d):
    ref = leer_marcas(ATRIBUTOS, "revisado_en")
    if ref.empty:
        return
    regla = d["atributos"].set_index("id_anuncio")
    iguales = {
        "marca": lambda a, b: texto.normalizar(a) == texto.normalizar(b),
        "contenido y unidad": None,
        "unidades": lambda a, b: (pd.isna(a) and pd.isna(b)) or a == b,
        "sabor": mismo_sabor}
    filas, errores = [], []
    for r in ref.itertuples():
        x = regla.loc[r.id_anuncio]
        for atributo, igual in iguales.items():
            if igual is None:
                real, ext = texto.presentacion(r.contenido, r.unidad, 1), texto.presentacion(x["contenido"], x["unidad"], 1)
                bien = (pd.isna(r.contenido) and pd.isna(x["contenido"])) or \
                       (r.unidad == x["unidad"] and texto.cerca(float(r.contenido), float(x["contenido"]), 0.005))
            else:
                real, ext = getattr(r, atributo), x[atributo]
                bien = igual(ext, real)
            filas.append((r.grupo, atributo, bien))
            if not bien:
                errores.append((atributo, r.nombre, ext, real, r.comentario))
    t = pd.DataFrame(filas, columns=["grupo", "atributo", "bien"])
    res = t.pivot_table(index="atributo", columns="grupo", values="bien", aggfunc=lambda s: 100 * s.mean(), sort=False)
    res["total"] = t.groupby("atributo", sort=False)["bien"].mean() * 100
    res["errores"] = (~t["bien"]).groupby(t["atributo"], sort=False).sum()
    guardar(res.reset_index(), "atributos_exactitud")
    guardar(pd.DataFrame(errores, columns=["atributo", "nombre", "extraido", "correcto", "comentario"]), "atributos_errores")


# -- representación y búsqueda de productos conocidos

def evaluar_representacion(d):
    o = d["objetos"]
    filas = []
    for nombre, clave, filtro in (
            ("Bag of Words con pesos BM25", "m_bm25", "todas las palabras; bigramas en 2 anuncios o más"),
            ("TF-IDF de palabras", "m_palabras", "todas las palabras; bigramas en 2 anuncios o más"),
            ("TF-IDF de caracteres (3 a 5)", "m_caracteres", "n-gramas en 2 anuncios o más"),
            ("LSA (SVD de TF-IDF de palabras)", "m_lsa", "100 componentes")):
        m = o[clave]
        nnz = m.nnz if hasattr(m, "nnz") else m.size
        filas.append({"representacion": nombre, "dimension": m.shape[1], "filtro": filtro,
                      "pct_distinto_de_cero": 100 * nnz / (m.shape[0] * m.shape[1]), "por_anuncio": nnz / m.shape[0],
                      "kb": (m.data.nbytes + m.indices.nbytes + m.indptr.nbytes if hasattr(m, "nnz") else m.nbytes) / 1024})
    guardar(pd.DataFrame(filas), "repr_dimensiones")

    # consultas con respuesta conocida: el nombre común de cada comparable debe traer sus tres anuncios
    with closing(scraper.conectar(scraper.BASE)) as con:
        productos = pd.read_sql_query("SELECT id_producto_comun, marca_std || ' ' || nombre_comun AS consulta FROM productos", con)
    corpus, b = d["corpus"], d["base"]
    con_desc = d["atributos"].assign(
        nombre=[n + " " + " ".join(str(t or "").split()[:40]) for n, t in
                zip(corpus["nombre"], corpus["descripcion"].fillna(""))])
    docs = [texto.documento(n, m, s) for n, m, s in zip(con_desc["nombre"], con_desc["marca"], con_desc["sabor"])]
    con_descripcion = {**o, **texto.vectorizar(docs)}
    filas = []
    for campo, obj in (("nombre", o), ("nombre y descripción", con_descripcion)):
        for e in ("bm25", "tfidf", "lsa", "caracteres", "hibrida"):
            aciertos, primeros, tres = [], [], []
            for p in productos.itertuples():
                rel = set(b.index[b["id_producto_comun"] == p.id_producto_comun])
                orden = np.argsort(-texto.puntuar(p.consulta, obj, e), kind="stable")
                aciertos.append(len(rel & set(orden[:5])) / len(rel))
                tres.append(len(rel & set(orden[:3])) / len(rel))
                primeros.append(1 / (1 + next(k for k, x in enumerate(orden) if x in rel)))
            filas.append({"campo": campo, "estrategia": {**texto.ESTRATEGIAS, "tfidf": "TF-IDF de palabras", "lsa": "LSA",
                                                         "caracteres": "TF-IDF de caracteres"}[e],
                          "recall_3": np.mean(tres), "recall_5": np.mean(aciertos), "mrr": np.mean(primeros)})
    guardar(pd.DataFrame(filas), "repr_conocidos")

    tiempos = []
    for e in texto.ESTRATEGIAS:
        t = []
        for c in list(pd.read_csv(CONSULTAS)["consulta"]) * 20:
            ini = time.perf_counter()
            texto.buscar(c, o, e, 10)
            t.append(1000 * (time.perf_counter() - ini))
        tiempos.append({"estrategia": texto.ESTRATEGIAS[e], "mediana_ms": np.median(t), "p95_ms": np.percentile(t, 95)})
    guardar(pd.DataFrame(tiempos), "repr_tiempos")


# -- emparejamiento

def similitudes(d):
    """Cuatro medidas de similitud textual entre todos los anuncios."""
    o = d["objetos"]
    b = (o["m_bm25"][:, [i for t, i in o["contador"].vocabulary_.items() if " " not in t]] > 0).astype(float)
    comun, largo = (b @ b.T).toarray(), np.asarray(b.sum(axis=1)).ravel()
    return {"Coseno TF-IDF de caracteres": (o["m_caracteres"] @ o["m_caracteres"].T).toarray(),
            "Coseno TF-IDF de palabras": (o["m_palabras"] @ o["m_palabras"].T).toarray(),
            "Jaccard de palabras": comun / (largo[:, None] + largo[None, :] - comun),
            "Dice de palabras": 2 * comun / (largo[:, None] + largo[None, :])}


def medir(propuestos, referencia):
    tp = len(propuestos & referencia)
    p, r = tp / max(len(propuestos), 1), tp / max(len(referencia), 1)
    return {"pares": len(propuestos), "precision": p, "recall": r, "f1": 2 * p * r / (p + r) if tp else 0}


def evaluar_pares(d):
    corpus, atributos, b = d["corpus"], d["atributos"], d["base"]
    comercio = corpus["comercio"].tolist()
    pos = {x: i for i, x in enumerate(corpus["id_anuncio"])}
    origen = pares_referencia(d)
    cruda = set(origen)
    marcas = leer_marcas(PARES, "mismo_producto")
    si, no = set(), set()
    for r in marcas.itertuples():
        (si if r.mismo_producto == 1 else no).add(tuple(sorted((pos[r.id_anuncio_a], pos[r.id_anuncio_b]))))
    corregida = (cruda - no) | si
    guardar(pd.DataFrame([
        {"referencia": "Comparables del Taller 1", "pares": sum(o == "comparable" for o in origen.values())},
        {"referencia": "Otros pares con el mismo EAN", "pares": sum(o == "EAN" for o in origen.values())},
        {"referencia": "Pares con el mismo EAN que la revisión descartó", "pares": len(cruda & no)},
        {"referencia": "Pares sin EAN en común que la revisión confirmó", "pares": len(si - cruda)},
        {"referencia": "Referencia corregida", "pares": len(corregida)}]), "pares_referencia")

    sims = similitudes(d)
    distintos = np.triu(np.array(comercio)[:, None] != np.array(comercio)[None, :], 1)
    umbrales = np.round(np.arange(0.2, 0.96, 0.05), 2)
    filas = []
    for medida, s in sims.items():
        i, j = np.where(distintos & (s >= 0.2))
        solo_texto = pd.DataFrame({"i": i, "j": j, "comercio_i": np.array(comercio)[i], "comercio_j": np.array(comercio)[j],
                                   "puntaje": s[i, j]})
        for metodo, c in (("solo texto", solo_texto), ("texto y reglas", texto.pares_candidatos(atributos, comercio, s))):
            for u in umbrales:
                m = texto.elegir_mejores(c, u)
                prop = set(zip(m["i"], m["j"]))
                for ref, conjunto in (("inicial", cruda), ("corregida", corregida)):
                    filas.append({"medida": medida, "metodo": metodo, "umbral": u, "referencia": ref, **medir(prop, conjunto)})
    curva = pd.DataFrame(filas)
    guardar(curva, "pares_umbral")
    mejores = curva.loc[curva.groupby(["referencia", "metodo", "medida"], sort=False)["f1"].idxmax()]
    guardar(mejores.sort_values(["referencia", "f1"], ascending=[True, False]), "pares_metodos")

    pares = texto.emparejar(atributos, comercio, d["objetos"]["m_caracteres"])
    propuestos = {(r.i, r.j): r.puntaje for r in pares.itertuples()}
    final = [{"referencia": n, "pares_referencia": len(c), **medir(set(propuestos), c)} for n, c in
             (("Inicial (comparables y EAN)", cruda), ("Corregida con la revisión", corregida))]
    guardar(pd.DataFrame(final), "pares_final")

    fig, ejes = plt.subplots(1, 2, figsize=(10, 3.8), sharey=True, layout="constrained")
    ref = "corregida" if len(marcas) else "inicial"
    for ax, metodo in zip(ejes, ("solo texto", "texto y reglas")):
        g = curva[(curva["medida"] == "Coseno TF-IDF de caracteres") & (curva["metodo"] == metodo) & (curva["referencia"] == ref)]
        for c, color, etiqueta in (("precision", AZUL, "Precisión"), ("recall", NARANJA, "Exhaustividad"), ("f1", "#191919", "F1")):
            ax.plot(g["umbral"], g[c], color=color, label=etiqueta)
        ax.axvline(texto.UMBRAL_PAR, color=GRIS, lw=1, ls="--")
        ax.set(title=metodo.capitalize(), xlabel="Umbral de similitud", ylim=(0, 1.02))
    ejes[1].text(texto.UMBRAL_PAR + 0.01, 0.04, "umbral escogido", color="#666666", fontsize=9)
    fig.legend(*ejes[0].get_legend_handles_labels(), loc="outside lower center", ncols=3)
    figura(fig, "pares_umbral")

    # revisión a mano
    if len(marcas):
        g = marcas.groupby("grupo")["mismo_producto"].agg(["size", "sum", "mean"]).reset_index()
        g.columns = ["grupo", "revisados", "correctos", "pct_correctos"]
        g["pct_correctos"] *= 100
        guardar(g, "pares_revision")
        f = marcas.copy()
        f["revision"] = f["mismo_producto"].map({1: "mismo producto", 0: "distinto"})
        errores = f[(f["grupo"].str.startswith("propuesto") & (f["mismo_producto"] == 0))
                    | (f["grupo"].str.startswith("EAN") & (f["mismo_producto"] == 1))]
        guardar(errores[["grupo", "nombre_a", "nombre_b", "puntaje", "revision", "comentario"]], "pares_errores")
    # por qué las reglas no propusieron los pares con el mismo EAN
    r = texto.registros(atributos)
    perdidos = [{"nombre_a": corpus.at[i, "nombre"], "nombre_b": corpus.at[j, "nombre"],
                 "regla": texto.comparar_atributos(r[i], r[j])[1] or "puntaje", "es_el_mismo":
                 "sí (Taller 1)" if origen[(i, j)] == "comparable" else
                 {True: "sí", False: "no"}.get((i, j) in si if (i, j) in si | no else None, "sin revisar")}
                for i, j in sorted(cruda - set(propuestos))]
    guardar(pd.DataFrame(perdidos), "pares_no_propuestos")

    # productos que quedan comparables, agrupando los pares
    filas = []
    for nombre, conjunto in (("Comparables del Taller 2", {p for p, o in origen.items() if o == "comparable"}),
                             ("Propuestos por el método", set(propuestos)),
                             ("Propuestos y validados a mano", {p for p in propuestos if p in si or origen.get(p) == "comparable"})):
        t = pd.DataFrame([(corpus.at[i, "id_anuncio"], corpus.at[j, "id_anuncio"]) for i, j in conjunto],
                         columns=["id_anuncio_a", "id_anuncio_b"])
        g = construir.agrupar(t, corpus, atributos).drop_duplicates("id_grupo")
        filas.append({"conjunto": nombre, "pares": len(conjunto), "productos_2_o_mas": len(g),
                      "productos_3": int((g["comercios"] == 3).sum())})
    guardar(pd.DataFrame(filas), "pares_cobertura")


# -- temas

def evaluar_temas(d):
    corpus, atributos = d["corpus"], d["atributos"]
    docs = [texto.documento_tema(n, m, s) for n, m, s in zip(corpus["nombre"], atributos["marca"], atributos["sabor"])]
    v, x = texto.matriz_temas(docs)
    llenos = np.asarray(x.sum(axis=1)).ravel() > 0
    filas = []
    for k in range(4, 19):
        _, modelo, _ = texto.ajustar_temas(docs, k)
        t, _ = texto.asignar_temas(docs, v, modelo)
        cuenta = np.bincount(t[llenos], minlength=k)
        filas.append({"temas": k, "silueta": silhouette_score(x[llenos], t[llenos], metric="cosine"),
                      "coherencia": texto.coherencia(v, modelo, x), "mas_pequeno": int(cuenta.min())})
    k = pd.DataFrame(filas)
    guardar(k, "temas_k")
    grupos = KMeans(texto.N_TEMAS, n_init=10, random_state=texto.SEMILLA).fit_predict(x[llenos])   # alternativa descartada
    nmf, _ = texto.asignar_temas(docs, v, texto.ajustar_temas(docs)[1])
    guardar(pd.DataFrame([{"metodo": m, "silueta": silhouette_score(x[llenos], g, metric="cosine"),
                           "mayor": int(np.bincount(g).max()), "menor": int(np.bincount(g).min())}
                          for m, g in (("NMF", nmf[llenos]), ("K-means", grupos))]), "temas_metodos")
    fig, ejes = plt.subplots(1, 3, figsize=(10, 3), layout="constrained")
    for ax, (c, titulo) in zip(ejes, (("silueta", "Silueta (coseno)"), ("coherencia", "Coherencia NPMI"),
                                      ("mas_pequeno", "Anuncios en el tema más pequeño"))):
        ax.plot(k["temas"], k[c], color=AZUL, marker="o", ms=4)
        ax.axvline(texto.N_TEMAS, color=GRIS, lw=1, ls="--")
        ax.set(title=titulo, xlabel="Número de temas", xticks=range(4, 19, 2))
        ax.title.set_size(10)
    figura(fig, "temas_k")

    with closing(scraper.conectar(scraper.BASE)) as con:   # los temas que usa la aplicación
        t = pd.read_sql_query("""SELECT a.id_anuncio, a.comercio, a.nombre, a.categoria_sitio, a.subcategoria_std, m.nombre AS tema,
                                        m.terminos, x.peso_tema
                                 FROM anuncios a JOIN atributos_texto x ON x.id_anuncio = a.id_anuncio
                                 LEFT JOIN temas m ON m.id_tema = x.id_tema""", con)
    ejemplos = t.sort_values("peso_tema", ascending=False).groupby("tema")["nombre"].apply(
        lambda s: "; ".join(" ".join(n.split())[:60] for n in s.drop_duplicates().iloc[[0, len(s.drop_duplicates()) // 2]]))
    resumen = t.groupby("tema").agg(anuncios=("nombre", "size"), terminos=("terminos", "first"))
    resumen["terminos"] = resumen["terminos"].map(lambda s: ", ".join(s.split(", ")[:7]))
    guardar(resumen.join(ejemplos.rename("ejemplos")).sort_values("anuncios", ascending=False).reset_index(), "temas_resumen")
    t["subcategoria"] = t["categoria_sitio"].str.strip("/").str.split(r"/| > ", regex=True).str[-1]
    t.loc[t["comercio"] == "Exito", "subcategoria"] = "una sola categoría"
    cruce = pd.crosstab(t["tema"], [t["comercio"], t["subcategoria"]])
    guardar(cruce.stack([0, 1], future_stack=True).rename("anuncios").reset_index().query("anuncios > 0"), "temas_cruce_sitio")
    guardar(pd.crosstab(t["tema"], t["subcategoria_std"]).reset_index(), "temas_cruce_taller2")
    fig, ejes = plt.subplots(1, 2, figsize=(11, 5.2), sharey=True, layout="constrained", width_ratios=[5, 7])
    orden = resumen.sort_values("anuncios", ascending=False).index
    for ax, c in zip(ejes, ("Farmatodo", "Locatel")):
        m = cruce[c].reindex(orden)
        ax.imshow(m, cmap=matplotlib.colors.LinearSegmentedColormap.from_list("c", ["#ffffff", COLORES[c]]), aspect="auto")
        for a in range(m.shape[0]):
            for e in range(m.shape[1]):
                if m.iat[a, e]:
                    ax.text(e, a, m.iat[a, e], ha="center", va="center", fontsize=9,
                            color="white" if m.iat[a, e] > 0.6 * m.to_numpy().max() else "#191919")
        ax.set_xticks(range(m.shape[1]), m.columns, rotation=35, ha="right", rotation_mode="anchor")
        ax.set_yticks(range(m.shape[0]), m.index)
        ax.set_title(f"{c}: subcategorías del sitio")
        ax.grid(False)
        ax.spines[:].set_visible(False)
    figura(fig, "temas_cruce")


# -- buscador

def evaluar_buscador(d):
    top = top_consultas(d)
    marcas = leer_marcas(RELEVANCIA, "relevante")
    marcas = marcas if len(marcas) else pd.DataFrame(columns=["consulta", "id_anuncio", "relevante"])
    t = top.merge(marcas[["consulta", "id_anuncio", "relevante"]], on=["consulta", "id_anuncio"], how="left")
    t = t.merge(d["corpus"][["id_anuncio", "comercio", "nombre"]], on="id_anuncio")
    consultas = pd.read_csv(CONSULTAS)
    orden = {c: i for i, c in enumerate(consultas["consulta"])}
    t = t.sort_values(["consulta", "estrategia", "posicion"], key=lambda s: s.map(orden) if s.name == "consulta" else s)
    t.assign(relevante=t["relevante"].astype("Int64"))[["consulta", "estrategia", "posicion", "id_anuncio", "relevante",
                                                        "comercio", "nombre"]].to_csv(EVALUACION, index=False)
    if t["relevante"].isna().any():
        print(f"faltan {t.loc[t['relevante'].isna(), ['consulta', 'id_anuncio']].drop_duplicates().shape[0]} marcas de relevancia")
        if t["relevante"].isna().all():
            return
    filas = []
    for c in consultas.itertuples():
        ideales = int(marcas.loc[marcas["consulta"] == c.consulta, "relevante"].sum())
        for e in texto.ESTRATEGIAS:
            r = t[(t["consulta"] == c.consulta) & (t["estrategia"] == e)]["relevante"].fillna(0).to_numpy()
            dcg = sum(x / np.log2(i + 2) for i, x in enumerate(r))
            ideal = sum(1 / np.log2(i + 2) for i in range(min(ideales, K)))
            filas.append({"consulta": c.consulta, "tipo": c.tipo, "estrategia": e, "devueltos": len(r), "precision_5": r.sum() / K,
                          "rr_5": next((1 / (i + 1) for i, x in enumerate(r) if x), 0), "ndcg_5": dcg / ideal if ideal else 0})
    m = pd.DataFrame(filas)
    guardar(m, "busq_consultas")
    fuera = consultas.loc[consultas["tipo"].str.startswith("fuera"), "consulta"]
    partes = []
    for nombre, g in (("Todas las consultas", m), ("Sin la consulta fuera de la categoría", m[~m["consulta"].isin(fuera)])):
        x = g.groupby("estrategia")[["precision_5", "rr_5", "ndcg_5"]].mean().reset_index()
        partes.append(x.assign(conjunto=nombre, estrategia=x["estrategia"].map(texto.ESTRATEGIAS)))
    guardar(pd.concat(partes)[["conjunto", "estrategia", "precision_5", "rr_5", "ndcg_5"]], "busq_resumen")
    guardar(t[t["relevante"] == 0][["consulta", "estrategia", "posicion", "puntaje", "comercio", "nombre"]], "busq_irrelevantes")

    p = m.pivot(index="consulta", columns="estrategia", values="precision_5").reindex(consultas["consulta"][::-1])
    fig, ax = plt.subplots(figsize=(8, 4.4), layout="constrained")
    y = np.arange(len(p))
    ax.hlines(y, p.min(axis=1), p.max(axis=1), color="#c2c2c2", lw=2, zorder=1)
    ax.scatter(p["bm25"], y, s=110, facecolor="white", edgecolor=NARANJA, linewidth=2.5, label="BM25", zorder=2)
    ax.scatter(p["hibrida"], y, s=40, color=AZUL, label="Híbrida", zorder=3)
    ax.set_yticks(y, p.index)
    ax.set(xlabel="Precision@5", xlim=(-0.05, 1.05), title="Precision@5 por consulta")
    ax.legend(loc="lower center", bbox_to_anchor=(0.5, -0.32), ncols=2)
    figura(fig, "busq_precision")


# -- canasta ampliada y precios

def evaluar_precios(d):
    """Costo de la canasta ampliada y diferencias de precio entre los pares validados."""
    with closing(scraper.conectar(scraper.BASE)) as con:
        c = pd.read_sql_query("SELECT * FROM v_canasta", con)
        e = pd.read_sql_query("""SELECT a.comercio AS ca, b.comercio AS cb, a.precio AS pa, b.precio AS pb, e.estado,
                                        a.fecha_consulta AS fa, b.fecha_consulta AS fb
                                 FROM emparejamientos_auto e JOIN v_buscador a ON a.id_anuncio = e.id_anuncio_a
                                 JOIN v_buscador b ON b.id_anuncio = e.id_anuncio_b
                                 WHERE a.precio IS NOT NULL AND b.precio IS NOT NULL""", con)
    filas = []
    for ej, g in c.groupby("id_ejecucion"):
        t = g.pivot_table(index="id_producto_comun", columns="comercio", values="precio")
        completos = t.dropna()
        barato = completos.idxmin(axis=1).value_counts()
        for com in t.columns:
            filas.append({"id_ejecucion": ej, "comercio": com, "productos": len(completos), "costo": completos[com].sum(),
                          "mas_barato_en": int(barato.get(com, 0))})
    guardar(pd.DataFrame(filas), "canasta")
    # Farmatodo y Locatel en noviembre, la única ejecución reciente con los dos; sin los pares rechazados
    e = e[(e["estado"] != "rechazada") & (e["fa"].str[:7] == "2026-11") & (e["fb"].str[:7] == "2026-11")]
    f = np.where(e["ca"] == "Farmatodo", e["pa"], e["pb"])
    l = np.where(e["ca"] == "Farmatodo", e["pb"], e["pa"])
    guardar(pd.DataFrame([{"pares": len(e), "farmatodo": (f < l).sum(), "locatel": (l < f).sum(), "igual": (f == l).sum(),
                           "diferencia_mediana_pct": np.median(100 * np.abs(f - l) / np.maximum(f, l))}]), "precios_farmatodo_locatel")


# -- estilo de las figuras, el mismo del Taller 3

def estilo():
    plt.rcParams.update({
        "axes.edgecolor": "#c2c2c2", "axes.labelcolor": "#666666", "axes.titlecolor": "#191919", "axes.titlesize": 11,
        "axes.titleweight": "bold", "axes.titlelocation": "left", "xtick.color": "#666666", "ytick.color": "#666666",
        "xtick.labelsize": 9, "ytick.labelsize": 9, "axes.grid": True, "grid.color": "#e7e7e7", "grid.linewidth": 0.8,
        "axes.axisbelow": True, "axes.spines.top": False, "axes.spines.right": False, "legend.frameon": False,
        "legend.fontsize": 9, "savefig.dpi": 150, "lines.linewidth": 2})


def figura(fig, nombre):
    fig.savefig(FIGURAS / f"{nombre}.png", bbox_inches="tight")
    plt.close(fig)


def evaluar():
    for carpeta in (TABLAS, FIGURAS):
        carpeta.mkdir(parents=True, exist_ok=True)
    estilo()
    d = cargar()
    for paso in (evaluar_corpus, evaluar_atributos, evaluar_representacion, evaluar_pares, evaluar_temas, evaluar_buscador,
                 evaluar_precios):
        inicio = time.perf_counter()
        paso(d)
        print(f"{paso.__name__:24} {time.perf_counter() - inicio:5.1f} s")
    pendientes = {}
    for nombre, ruta, columna in (("relevancia", RELEVANCIA, "relevante"), ("atributos", ATRIBUTOS, "revisado_en"),
                                  ("pares", PARES, "mismo_producto")):
        total = pd.read_csv(ruta) if ruta.exists() else pd.DataFrame(columns=[columna])
        pendientes[nombre] = {"total": len(total), "revisados": int(total[columna].notna().sum())}
    (TABLAS / "revision_estado.json").write_text(json.dumps(pendientes, indent=2), encoding="utf-8")
    print("revisión a mano:", {k: f"{v['revisados']} de {v['total']}" for k, v in pendientes.items()})


if __name__ == "__main__":
    p = argparse.ArgumentParser(description="Evaluación del Taller 4")
    p.add_argument("--preparar", action="store_true", help="crea las plantillas para la revisión a mano")
    if p.parse_args().preparar:
        preparar(cargar())
    else:
        evaluar()
