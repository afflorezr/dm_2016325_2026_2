"""
evaluacion.py — Taller 4: referencias para EVALUAR los métodos de texto.py.

Este es el ÚNICO módulo del Taller 4 que lee los identificadores que contienen la respuesta (EAN, id común de los
productos comparables). texto.py no lo importa y ninguna función de texto.py recibe esas columnas: aquí solo se
construyen los pares de referencia, se miden precisión/recall/F1, se revisan los EAN sospechosos y se marca el
estado de los emparejamientos que ya están confirmados.
"""
from __future__ import annotations

import itertools
from pathlib import Path

import pandas as pd

import db
import texto

BASE_DIR = Path(__file__).resolve().parent
RUTA_PARES_REVISADOS = BASE_DIR / "revision_manual" / "pares_revisados.csv"
RUTA_REFERENCIA_ATRIBUTOS = BASE_DIR / "revision_manual" / "referencia_atributos.csv"


def ean_valido(ean) -> bool:
    """GTIN-13 con dígito de control correcto."""
    if not isinstance(ean, str) or len(ean) != 13 or not ean.isdigit():
        return False
    suma = sum(int(d) * (3 if i % 2 else 1) for i, d in enumerate(ean[:12]))
    return (10 - suma % 10) % 10 == int(ean[12])


def identificadores(db_path: Path = db.DB_PATH) -> pd.DataFrame:
    ref = db.referencia_identificadores(db_path)
    ref["sku_comercio"] = ref["sku_comercio"].astype(str)
    ref["ean_ok"] = ref["ean_norm"].map(ean_valido)
    return ref


def _pares_por(grupos: pd.DataFrame, columna: str) -> set:
    pares = set()
    for _, g in grupos.groupby(columna):
        for (c1, s1), (c2, s2) in itertools.combinations(zip(g["id_comercio"], g["sku_comercio"]), 2):
            if c1 != c2:
                pares.add(texto.clave_par(c1, s1, c2, s2))
    return pares


def referencias(ref: pd.DataFrame) -> dict:
    """Pares positivos de referencia: (1) los productos comparables de los talleres anteriores (revisados a mano)
    y (2) los anuncios de comercios distintos que comparten un EAN válido. `universo_*` son los anuncios que se
    pueden evaluar con cada referencia."""
    comp = ref[ref["comparable"] == 1]
    con_ean = ref[ref["ean_ok"]]
    pos_comp, pos_ean = _pares_por(comp, "id_producto_comun"), _pares_por(con_ean, "ean_norm")
    return {
        "comparables": (pos_comp, set(zip(comp["id_comercio"], comp["sku_comercio"]))),
        "ean": (pos_ean, set(zip(con_ean["id_comercio"], con_ean["sku_comercio"]))),
        "comparables_y_ean": (pos_comp | pos_ean, set(zip(con_ean["id_comercio"], con_ean["sku_comercio"]))
                              | set(zip(comp["id_comercio"], comp["sku_comercio"]))),
    }


def ean_sospechosos(ref: pd.DataFrame, atributos: pd.DataFrame) -> pd.DataFrame:
    """Revisión de la referencia: anuncios sin EAN, EAN con dígito de control inválido y EAN compartido entre
    comercios con presentaciones extraídas distintas (posible EAN mal registrado o reutilizado)."""
    d = ref.merge(atributos[["id_comercio", "sku_comercio", "contenido_total", "unidad", "n_unidades"]].astype(
        {"sku_comercio": str}), on=["id_comercio", "sku_comercio"], how="left")
    filas = []
    for r in d.itertuples():
        if not isinstance(r.ean_norm, str) or not r.ean_norm:
            filas.append({"id_comercio": r.id_comercio, "sku_comercio": r.sku_comercio, "ean": None,
                          "problema": "sin EAN"})
        elif not r.ean_ok:
            filas.append({"id_comercio": r.id_comercio, "sku_comercio": r.sku_comercio, "ean": r.ean_norm,
                          "problema": "dígito de control inválido"})
    for ean, g in d[d["ean_ok"]].groupby("ean_norm"):
        if g["id_comercio"].nunique() > 1 and g[["contenido_total", "unidad", "n_unidades"]].round(1).astype(
                str).drop_duplicates().shape[0] > 1:
            for r in g.itertuples():
                filas.append({"id_comercio": r.id_comercio, "sku_comercio": r.sku_comercio, "ean": ean,
                              "problema": "mismo EAN con presentación extraída distinta (EAN reutilizado o error de extracción)"})
    return pd.DataFrame(filas, columns=["id_comercio", "sku_comercio", "ean", "problema"])


def leer_revision_pares(ruta: Path = RUTA_PARES_REVISADOS) -> pd.DataFrame | None:
    """Pares revisados a mano por la estudiante (columna `correcto` = 1 o 0). None si aún no hay revisión."""
    if not ruta.exists():
        return None
    rev = pd.read_csv(ruta, dtype={"sku_a": str, "sku_b": str})
    rev["correcto"] = pd.to_numeric(rev["correcto"], errors="coerce")
    rev = rev[rev["correcto"].isin([0, 1])]
    return rev if len(rev) else None


def asignar_estados(pares: pd.DataFrame, ref: pd.DataFrame, revision: pd.DataFrame | None = None) -> pd.DataFrame:
    """Estado de cada emparejamiento propuesto:
      * validada  → lo confirma la revisión manual de la estudiante (correcto = 1), la correspondencia de los
                    productos comparables (revisada a mano en los talleres anteriores) o un EAN válido compartido;
      * rechazada → la revisión manual dice correcto = 0;
      * propuesta → todo lo demás (incluye los desacuerdos con el EAN, que se marcan en `desacuerdo_ean` porque un
                    EAN puede estar mal registrado y por eso no rechazan el par automáticamente).
    El estado es una SALIDA para la aplicación; el método que propone los pares no ve estos identificadores."""
    refs = referencias(ref)
    ean = {(c, s): e for c, s, e, ok in zip(ref["id_comercio"], ref["sku_comercio"], ref["ean_norm"], ref["ean_ok"])
           if ok}
    manual = {}
    if revision is not None:
        manual = {texto.clave_par(r.id_comercio_a, r.sku_a, r.id_comercio_b, r.sku_b): int(r.correcto)
                  for r in revision.itertuples()}
    estados, fuentes, desacuerdos = [], [], []
    for r in pares.itertuples():
        k = texto.clave_par(r.id_comercio_a, r.sku_a, r.id_comercio_b, r.sku_b)
        ea, eb = ean.get(k[0]), ean.get(k[1])
        desacuerdo = int(ea is not None and eb is not None and ea != eb)
        if k in manual:
            estado, fuente = ("validada" if manual[k] == 1 else "rechazada"), "revision_manual"
        elif k in refs["comparables"][0]:
            estado, fuente = "validada", "comparables"
        elif ea is not None and ea == eb:
            estado, fuente = "validada", "ean"
        else:
            estado, fuente = "propuesta", None
        estados.append(estado)
        fuentes.append(fuente)
        desacuerdos.append(desacuerdo)
    return pares.assign(estado=estados, fuente_estado=fuentes, desacuerdo_ean=desacuerdos)
