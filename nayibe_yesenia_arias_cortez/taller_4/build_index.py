"""
build_index.py — Taller 4 Minería de Datos (UNAL): reconstruye con UN comando todos los objetos precalculados.

    python build_index.py

Lee la base (comparador_precios.sqlite), llama las funciones de texto.py y guarda:
  * tabla `atributos_texto` (documento, texto normalizado y atributos extraídos de cada anuncio);
  * (fases siguientes) índices del buscador en indices/, `emparejamientos_auto` y `grupos_texto`.
No modifica ninguna tabla de los talleres 1 y 2. La aplicación solo LEE estos objetos (no los recalcula en cada
búsqueda); el botón "Actualizar precios" vuelve a ejecutar `reconstruir()` al terminar.
"""
from __future__ import annotations

import datetime as dt
import time
from pathlib import Path

import db
import texto

BASE_DIR = Path(__file__).resolve().parent
INDICES_DIR = BASE_DIR / "indices"


def construir_atributos(db_path: Path = db.DB_PATH):
    corpus = texto.construir_corpus(db.leer_corpus(db_path))
    gazetteer, _ = texto.construir_gazetteer(corpus["marca_original"])
    atributos = texto.extraer_atributos(corpus, gazetteer)
    tabla = corpus[["id_comercio", "sku_comercio", "documento", "documento_corto"]].merge(
        atributos, on=["id_comercio", "sku_comercio"])
    tabla["documento_normalizado"] = tabla["documento"].map(texto.normalizar)
    tabla["documento_corto_normalizado"] = tabla["documento_corto"].map(texto.normalizar)
    tabla["fecha_proceso"] = dt.datetime.now().isoformat(timespec="seconds")
    db.guardar_tabla_taller4(tabla, "atributos_texto", db_path)
    return corpus, tabla, gazetteer


RUTA_BUSCADOR = INDICES_DIR / "buscador.joblib"


def construir_buscador(corpus, atributos, gazetteer, ruta: Path = RUTA_BUSCADOR) -> dict:
    marcas = set(gazetteer) | set(gazetteer.values())
    indices = texto.construir_indices(atributos, corpus, marcas)
    ruta.parent.mkdir(exist_ok=True)
    texto.guardar_indices(indices, ruta)
    return indices


def construir_emparejamientos(corpus, atributos, db_path: Path = db.DB_PATH) -> dict:
    import evaluacion  # solo para el ESTADO de los pares (validada/propuesta/rechazada), no para proponerlos
    prep = texto.preparar_emparejamiento(atributos, corpus)
    pares = texto.emparejar(prep, texto.UMBRAL_EMPAREJAMIENTO)
    pares["metodo"] = texto.METODO_EMPAREJAMIENTO
    pares["umbral"] = texto.UMBRAL_EMPAREJAMIENTO
    ref = evaluacion.identificadores(db_path)
    pares = evaluacion.asignar_estados(pares, ref, evaluacion.leer_revision_pares())
    pares["fecha_proceso"] = dt.datetime.now().isoformat(timespec="seconds")
    db.guardar_tabla_taller4(pares, "emparejamientos_auto", db_path)
    productos = productos_validados(pares, prep["datos"], ref)
    db.guardar_tabla_taller4(productos, "productos_auto", db_path)
    db.crear_vistas_taller4(db_path)
    return {"prep": prep, "pares": pares, "productos_auto": productos}


def productos_validados(pares, datos, ref):
    """Productos para la canasta ampliada: grupos de pares validados con un anuncio por comercio en los tres
    comercios y que no eran comparables del Taller 2."""
    grupos = texto.grupos_de_productos(pares[pares["estado"] == "validada"])
    grupos = grupos[grupos["consistente"] & (grupos["n_comercios"] == 3)]
    comparables = set(zip(ref.loc[ref["comparable"] == 1, "id_comercio"], ref.loc[ref["comparable"] == 1, "sku_comercio"]))
    ya = grupos[[(c, s) in comparables for c, s in zip(grupos["id_comercio"], grupos["sku_comercio"])]]["id_grupo"]
    grupos = grupos[~grupos["id_grupo"].isin(set(ya))]
    d = datos.astype({"sku_comercio": str})
    grupos = grupos.merge(d[["id_comercio", "sku_comercio", "nombre_original", "marca", "contenido_total", "unidad"]],
                          on=["id_comercio", "sku_comercio"])
    # nombre del grupo: el nombre más corto entre sus anuncios (suele ser el más limpio)
    nombre = grupos.loc[grupos["nombre_original"].str.len().groupby(grupos["id_grupo"]).idxmin()].set_index(
        "id_grupo")["nombre_original"]
    grupos["nombre_grupo"] = grupos["id_grupo"].map(nombre).str.upper()
    grupos["marca"] = grupos["marca"].str.upper()
    return grupos[["id_grupo", "id_comercio", "sku_comercio", "nombre_grupo", "marca", "contenido_total", "unidad"]]


def construir_grupos(corpus, atributos, db_path: Path = db.DB_PATH) -> dict:
    datos = atributos[["id_comercio", "sku_comercio", "marca"]].merge(
        corpus[["id_comercio", "sku_comercio", "nombre_original"]], on=["id_comercio", "sku_comercio"])
    marcas = {p for m in datos["marca"].dropna() for p in m.split()}
    res = texto.agrupar(datos["nombre_original"], marcas)
    desc = res["descripcion"]
    grupos = datos[["id_comercio", "sku_comercio"]].assign(id_grupo=res["etiquetas"])
    grupos = grupos.merge(desc[["id_grupo", "nombre_grupo"]], on="id_grupo")
    db.guardar_tabla_taller4(grupos, "grupos_texto", db_path)
    db.guardar_tabla_taller4(desc, "grupos_descripcion", db_path)
    return {"grupos": grupos, "descripcion": desc, **res}


def reconstruir(db_path: Path = db.DB_PATH, log=print, ruta_buscador: Path = RUTA_BUSCADOR) -> dict:
    inicio = time.perf_counter()
    corpus, atributos, gazetteer = construir_atributos(db_path)
    log(f"atributos_texto: {len(atributos)} anuncios, {len(set(gazetteer.values()))} marcas en el gazetteer")
    indices = construir_buscador(corpus, atributos, gazetteer, ruta_buscador)
    log(f"buscador: BM25 {indices['bm25']['pesos'].shape}, TF-IDF char {indices['char']['matriz'].shape} → "
        f"{ruta_buscador.name} ({ruta_buscador.stat().st_size / 1e6:.1f} MB)")
    emp = construir_emparejamientos(corpus, atributos, db_path)
    log(f"emparejamientos_auto: {len(emp['pares'])} pares "
        f"({emp['pares']['estado'].value_counts().to_dict()})")
    gr = construir_grupos(corpus, atributos, db_path)
    log(f"grupos_texto: {len(gr['descripcion'])} grupos (LSA {texto.N_COMPONENTES_LSA} + K-means)")
    segundos = round(time.perf_counter() - inicio, 1)
    log(f"Reconstrucción terminada en {segundos} s")
    return {"anuncios": len(atributos), "segundos": segundos}


if __name__ == "__main__":
    reconstruir()
