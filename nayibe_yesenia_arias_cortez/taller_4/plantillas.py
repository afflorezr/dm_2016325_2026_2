"""
plantillas.py — Taller 4: genera las PLANTILLAS de revisión manual con las columnas a llenar VACÍAS.

    python plantillas.py referencia_atributos     # §4.2: comparables + 30 anuncios aleatorios no comparables
    python plantillas.py pares_revisados          # §6.1: ≥ 30 pares propuestos fuera de la referencia
    python plantillas.py evaluacion_consultas     # §8: top 5 de cada consulta y estrategia (relevante vacía)

Las marcas las pone la estudiante a mano. Este script NUNCA sobrescribe un archivo que ya existe (para no borrar
una revisión hecha); si se quiere regenerar, hay que borrar o renombrar el archivo primero.
"""
from __future__ import annotations

import sys
from pathlib import Path

import pandas as pd

import db

BASE_DIR = Path(__file__).resolve().parent
REVISION_DIR = BASE_DIR / "revision_manual"
SEMILLA = 2026


def _escribir(tabla: pd.DataFrame, nombre: str) -> Path:
    REVISION_DIR.mkdir(exist_ok=True)
    ruta = REVISION_DIR / nombre
    if ruta.exists():
        raise FileExistsError(f"{ruta} ya existe: no se sobrescribe una revisión manual.")
    tabla.to_csv(ruta, index=False, encoding="utf-8")
    return ruta


def referencia_atributos(n_aleatorios: int = 30, db_path: Path = db.DB_PATH) -> Path:
    corpus = db.leer_corpus(db_path)
    ids = db.referencia_identificadores(db_path)
    corpus = corpus.merge(ids[["id_comercio", "sku_comercio", "comparable"]], on=["id_comercio", "sku_comercio"])
    comparables = corpus[corpus["comparable"] == 1]
    otros = corpus[corpus["comparable"] != 1].sample(n_aleatorios, random_state=SEMILLA)
    filas = pd.concat([comparables.assign(muestra="comparable"), otros.assign(muestra="aleatorio")])
    plantilla = filas[["id_comercio", "sku_comercio", "comercio", "muestra", "nombre_original", "url"]].copy()
    for col in ["marca_real", "contenido_real", "unidad_real", "n_unidades_real", "variante_real", "notas"]:
        plantilla[col] = ""
    return _escribir(plantilla, "referencia_atributos.csv")


def pares_revisados(db_path: Path = db.DB_PATH) -> Path:
    """Pares propuestos por el método que NO están en la referencia de comparables: puntaje alto, cerca del
    umbral, en desacuerdo con el EAN y sin EAN para comparar. La columna `correcto` (1 = mismo producto,
    0 = no) queda vacía. No se muestran los EAN para no sesgar la revisión."""
    import texto
    pares = db.resumen_emparejamientos(db_path)
    pares = pares[pares["fuente_estado"] != "comparables"].copy()
    ids = db.referencia_identificadores(db_path).astype({"sku_comercio": str})
    con_ean = set(zip(ids.loc[ids["ean_norm"].notna(), "id_comercio"], ids.loc[ids["ean_norm"].notna(), "sku_comercio"]))
    pares["sin_ean"] = [(a, sa) not in con_ean or (b, sb) not in con_ean
                        for a, sa, b, sb in zip(pares["id_comercio_a"], pares["sku_a"], pares["id_comercio_b"], pares["sku_b"])]
    u = texto.UMBRAL_EMPAREJAMIENTO
    grupos = [
        ("puntaje alto (≥ 0.8)", pares[pares["puntaje"] >= 0.8], 10),
        (f"cerca del umbral ({u} a {u + 0.1:.1f})", pares[pares["puntaje"] < u + 0.1], 10),
        ("desacuerdo con el EAN", pares[pares["desacuerdo_ean"] == 1], 10),
        ("sin EAN para comparar", pares[pares["sin_ean"]], 6),
    ]
    elegidos, usados = [], set()
    for motivo, grupo, n in grupos:
        grupo = grupo[[i not in usados for i in grupo.index]]
        muestra = grupo.sample(min(n, len(grupo)), random_state=SEMILLA)
        usados |= set(muestra.index)
        elegidos.append(muestra.assign(motivo_seleccion=motivo))
    sel = pd.concat(elegidos)
    corpus = db.leer_corpus(db_path).astype({"sku_comercio": str})
    info = corpus.set_index(["id_comercio", "sku_comercio"])[["comercio", "nombre_original", "url"]]
    for lado, c, s_ in (("a", "id_comercio_a", "sku_a"), ("b", "id_comercio_b", "sku_b")):
        datos = info.loc[list(zip(sel[c], sel[s_]))].reset_index(drop=True)
        sel = sel.reset_index(drop=True)
        sel[f"comercio_{lado}"], sel[f"nombre_{lado}"], sel[f"url_{lado}"] = (
            datos["comercio"], datos["nombre_original"], datos["url"])
    plantilla = sel[["id_comercio_a", "sku_a", "comercio_a", "nombre_a", "url_a", "id_comercio_b", "sku_b",
                     "comercio_b", "nombre_b", "url_b", "puntaje", "motivo_seleccion"]].copy()
    plantilla["correcto"] = ""
    plantilla["notas"] = ""
    return _escribir(plantilla, "pares_revisados.csv")


def evaluacion_consultas(k: int = 5) -> Path:
    """Top 5 de cada consulta de revision_manual/consultas_evaluacion.csv con cada estrategia, con la misma
    función de búsqueda de la app (corrección activada, sin filtros). La columna `relevante` (0 o 1) queda vacía.
    Se incluyen nombre y enlace solo para facilitar la revisión."""
    import build_index
    import texto
    consultas = pd.read_csv(REVISION_DIR / "consultas_evaluacion.csv")
    indices = texto.cargar_indices(build_index.RUTA_BUSCADOR)
    corpus = db.leer_corpus().astype({"sku_comercio": str}).set_index(["id_comercio", "sku_comercio"])
    filas = []
    for c in consultas.itertuples():
        for estrategia in ("bm25", "char"):
            r = texto.buscar(c.consulta, indices, estrategia, k)
            for x in r["resultados"].itertuples():
                info = corpus.loc[(x.id_comercio, str(x.sku_comercio))]
                filas.append({"consulta": c.consulta, "estrategia": estrategia, "posicion": x.posicion,
                              "id_anuncio": f"{x.id_comercio}:{x.sku_comercio}", "consulta_usada": r["consulta_usada"],
                              "comercio": info["comercio"], "nombre_original": info["nombre_original"],
                              "url": info["url"], "relevante": ""})
    return _escribir(pd.DataFrame(filas), "evaluacion_consultas.csv")


if __name__ == "__main__":
    for nombre in sys.argv[1:] or ["referencia_atributos"]:
        print(globals()[nombre]())
