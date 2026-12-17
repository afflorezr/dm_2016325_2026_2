"""Reconstruye con un solo comando todo lo que se calcula a partir de la base: python construir.py

Lee los anuncios de la categoría, extrae sus atributos, arma las representaciones del buscador, ajusta los temas y propone
los emparejamientos. Deja las tablas atributos_texto, temas, emparejamientos_auto y grupos_auto en la base y los objetos
en objetos/. No cambia ninguna tabla de los talleres anteriores."""

import argparse
import time
from contextlib import closing

import pandas as pd

import scraper
import texto

PARES = scraper.CARPETA / "revision" / "pares_revisados.csv"
METODO = "coseno TF-IDF de caracteres + reglas de marca, presentación, sabor y línea"


def revisiones(con):
    """Estado de los pares que ya revisó una persona: los comparables del Taller 1 y pares_revisados.csv."""
    estados = {}
    comparables = pd.read_sql_query("""SELECT a.id_anuncio AS a, b.id_anuncio AS b FROM anuncios a JOIN anuncios b
                                       ON a.id_producto_comun = b.id_producto_comun AND a.id_anuncio < b.id_anuncio
                                       AND a.comercio != b.comercio
                                       WHERE a.comparable = 1 AND b.comparable = 1""", con)
    for r in comparables.itertuples():
        estados[(r.a, r.b)] = ("validada", "Taller 1")
    if PARES.exists():
        pares = pd.read_csv(PARES).dropna(subset=["mismo_producto"])
        for r in pares.itertuples():
            par = tuple(sorted((int(r.id_anuncio_a), int(r.id_anuncio_b))))
            estados[par] = ("validada" if r.mismo_producto == 1 else "rechazada", r.revisado_en)
    return estados


def agrupar(pares, corpus, atributos):
    """Une los pares validados en grupos (A-B y B-C son el mismo producto) y le pone nombre a cada grupo."""
    padre = {}

    def raiz(x):
        while padre.setdefault(x, x) != x:
            x = padre[x]
        return x

    for r in pares.itertuples():
        padre[max(raiz(r.id_anuncio_a), raiz(r.id_anuncio_b))] = min(raiz(r.id_anuncio_a), raiz(r.id_anuncio_b))
    ficha = corpus[["id_anuncio", "comercio", "nombre"]].merge(
        atributos[["id_anuncio", "marca", "presentacion"]], on="id_anuncio").set_index("id_anuncio")
    grupos = {}
    for x in padre:
        grupos.setdefault(raiz(x), []).append(x)
    filas = []
    for g, miembros in grupos.items():
        f = ficha.loc[miembros]
        nombre = min(f["nombre"], key=len).strip()   # el nombre más corto es el que menos repite datos
        filas += [(f"auto_{g}", nombre, f["comercio"].nunique(), x) for x in miembros]
    return pd.DataFrame(filas, columns=["id_grupo", "nombre", "comercios", "id_anuncio"])


def reconstruir(db=scraper.BASE, carpeta=texto.OBJETOS, ajustar_temas=True):
    """Calcula y guarda todo. Con ajustar_temas=False conserva el modelo de temas y solo clasifica los anuncios nuevos,
    para que los temas no cambien de nombre ni de número cada vez que se actualizan los precios."""
    inicio = time.perf_counter()
    with closing(scraper.conectar(db)) as con:
        corpus = texto.leer_corpus(con)
        otros = pd.read_sql_query("SELECT nombre FROM anuncios WHERE en_categoria = 0", con)["nombre"]
        atributos, gazetteer, _ = texto.atributos_corpus(corpus)
        objetos = texto.construir_objetos(corpus, atributos, gazetteer, otros)

        documentos = [texto.documento_tema(n, m, s) for n, m, s in
                      zip(corpus["nombre"], atributos["marca"], atributos["sabor"])]
        if not ajustar_temas and (carpeta / "temas.joblib").exists():
            temas = texto.cargar_objeto("temas", carpeta)
        else:
            temas = dict(zip(("vectorizador", "modelo", "tabla"), texto.ajustar_temas(documentos)))
        tema, peso = texto.asignar_temas(documentos, temas["vectorizador"], temas["modelo"])
        atributos = atributos.assign(texto_normalizado=objetos["documentos"], id_tema=tema, peso_tema=peso.round(3))
        atributos["id_tema"] = atributos["id_tema"].where(atributos["id_tema"] >= 0)

        pares = texto.emparejar(atributos, corpus["comercio"], objetos["m_caracteres"])
        ids = corpus["id_anuncio"].to_numpy()
        pares = pd.DataFrame({"id_anuncio_a": ids[pares["i"]], "id_anuncio_b": ids[pares["j"]],
                              "puntaje": pares["puntaje"].round(4), "metodo": METODO})
        estados = revisiones(con)
        revisado = [estados.get((a, b), ("propuesta", None)) for a, b in zip(pares["id_anuncio_a"], pares["id_anuncio_b"])]
        pares["estado"], pares["revisado_en"] = zip(*revisado)
        grupos = agrupar(pares[pares["estado"] == "validada"], corpus, atributos)
        comparables = pd.read_sql_query("SELECT id_anuncio FROM anuncios WHERE comparable = 1", con)["id_anuncio"]
        repetidos = grupos.loc[grupos["id_anuncio"].isin(comparables), "id_grupo"]
        grupos = grupos[~grupos["id_grupo"].isin(repetidos)]   # los comparables ya están en la canasta

        with con:
            for tabla in ("atributos_texto", "temas", "emparejamientos_auto", "grupos_auto"):
                con.execute(f"DELETE FROM {tabla}")
            for tabla, datos in (("atributos_texto", atributos), ("temas", temas["tabla"]),
                                 ("emparejamientos_auto", pares), ("grupos_auto", grupos)):
                datos = scraper.a_null(datos)
                con.executemany(f"INSERT INTO {tabla} ({', '.join(datos.columns)}) "
                                f"VALUES ({', '.join('?' * len(datos.columns))})", datos.itertuples(index=False, name=None))
    texto.guardar_objeto(objetos, "buscador", carpeta)
    texto.guardar_objeto(temas, "temas", carpeta)
    return {"anuncios": len(corpus), "vocabulario": objetos["m_bm25"].shape[1], "temas": len(temas["tabla"]),
            "pares": len(pares), "validados": int((pares["estado"] == "validada").sum()),
            "grupos_3_comercios": int(grupos.loc[grupos["comercios"] == 3, "id_grupo"].nunique()),
            "segundos": round(time.perf_counter() - inicio, 1)}


if __name__ == "__main__":
    p = argparse.ArgumentParser(description="Reconstruye las tablas y los objetos precalculados del Taller 4")
    p.add_argument("--conservar-temas", action="store_true", help="no vuelve a ajustar el modelo de temas")
    for clave, valor in reconstruir(ajustar_temas=not p.parse_args().conservar_temas).items():
        print(f"{clave:20} {valor}")
