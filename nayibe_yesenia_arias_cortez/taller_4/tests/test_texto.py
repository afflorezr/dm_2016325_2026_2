"""
tests/test_texto.py — Taller 4: pruebas del procesamiento de texto (§9).

Usan textos y corpus PEQUEÑOS escritos aquí (nunca la base de la entrega) y las mismas funciones de texto.py que
usan la aplicación y el documento.
"""
import pandas as pd
import pytest

import texto


# 1. Normalización de un texto con HTML, tildes y mayúsculas (y números/unidades que no se pierden).
def test_normalizacion_html_tildes_mayusculas():
    crudo = "<p><b>CHAMPÚ</b> Reparación &amp; Nutrición</p><br/>Frasco X 1.000 mL"
    assert texto.normalizar(crudo) == "shampoo reparacion nutricion frasco x 1000ml"


def test_normalizacion_conserva_sin_con_para_y_unidades():
    tokens = texto.tokenizar("Shampoo SIN sal para rizos con Keratina 1,5 L x3 200g")
    for palabra in ("sin", "para", "con", "1500ml", "x3", "200g"):
        assert palabra in tokens


# 2. Extracción del contenido en un paquete múltiple.
def test_pack_x3_de_200g_da_600g_y_3_unidades():
    r = texto.extraer_contenido("Pack x 3 de 200 g")
    assert r["n_unidades"] == 3
    assert r["unidad"] == "g"
    assert r["contenido_unitario"] == 200
    assert r["contenido_total"] == 600


@pytest.mark.parametrize("nombre, total, n", [
    ("Oferta Shampoo Savital X 510ml + Acondicionador 490ml", 1000, 2),
    ("Kit Shampoo y Acondicionador Skala 325 Ml C/u", 650, 2),
    ("Tratamiento Ds Spectral X 3 Und X 60 Ml", 180, 3),
    ("Acondicionador Dove Hidratación + Hialuron Vit 370 Ml", 370, 1),
])
def test_contenido_de_combos_y_kits(nombre, total, n):
    r = texto.extraer_contenido(nombre)
    assert (r["contenido_total"], r["n_unidades"]) == (total, n)


# 3. Corrección de una palabra mal escrita y NO corrección de una marca ni de un número.
@pytest.fixture
def corrector():
    docs = ["shampoo anticaspa 400ml", "shampoo anticaspa sedal 400ml", "acondicionador keratina sedal",
            "acondicionador keratina pantene", "mascarilla keratina 300g", "shampoo pantene 400ml"]
    return texto.construir_corrector(docs, marcas={"sedal", "pantene", "savital"})


def test_corrige_palabra_mal_escrita(corrector):
    consulta, corregida = texto.corregir_consulta("champu antikaspa", corrector)
    assert consulta == "shampoo anticaspa"
    assert corregida


def test_no_corrige_marca_ni_numero(corrector):
    # "savital" es marca (no está en estos documentos, pero sí en el gazetteer) y "410ml" tiene dígitos.
    consulta, corregida = texto.corregir_consulta("savital 410 ml keratna", corrector)
    assert consulta.split() == ["savital", "410ml", "keratina"]
    assert texto.corregir_token("savital", corrector) == "savital"
    assert texto.corregir_token("410ml", corrector) == "410ml"


# 4. En un corpus pequeño, el documento que contiene los términos de la consulta queda primero.
@pytest.fixture
def indices_pequenos():
    corpus = pd.DataFrame({
        "id_comercio": ["a", "a", "b", "b", "c"],
        "sku_comercio": ["1", "2", "3", "4", "5"],
        "nombre": ["Shampoo Pantene Restauración 400 ml", "Acondicionador Dove Nutrición 370 ml",
                   "Crema para peinar Sedal Rizos 300 ml", "Tinte Igora Rubio Claro", "Gel Ego Fijador 240 ml"],
        "presentacion": ["400 ML", "370 ML", "300 ML", "1 UNIDAD", "240 ML"],
        "descripcion": ["", "Nutre el cabello seco.", "Define los rizos.", "", "Fijación fuerte."],
    })
    corpus["documento_corto"] = corpus["nombre"] + " . " + corpus["presentacion"]
    atributos = corpus[["id_comercio", "sku_comercio"]].assign(
        documento_corto_normalizado=corpus["documento_corto"].map(texto.normalizar))
    return texto.construir_indices(atributos, corpus, marcas={"pantene", "dove", "sedal", "igora", "ego"})


@pytest.mark.parametrize("estrategia", ["bm25", "char"])
def test_documento_con_los_terminos_queda_primero(indices_pequenos, estrategia):
    r = texto.buscar("crema peinar rizos", indices_pequenos, estrategia, k=5)
    primero = r["resultados"].iloc[0]
    assert (primero["id_comercio"], primero["sku_comercio"]) == ("b", "3")
    assert bool(primero["relevante"])


def test_consulta_vacia_da_mensaje(indices_pequenos):
    r = texto.buscar("   ", indices_pequenos, "bm25")
    assert r["resultados"].empty and r["mensaje"]


# 5. El emparejamiento rechaza dos anuncios casi idénticos con presentaciones distintas (400 ml vs 700 ml)
#    y acepta la misma presentación escrita de otra forma.
def _preparar(nombres):
    anuncios = pd.DataFrame({"id_comercio": [c for c, _ in nombres], "sku_comercio": [str(i) for i in range(len(nombres))],
                             "nombre_original": [n for _, n in nombres]})
    gaz = {"pantene": "pantene"}
    atributos = []
    for r in anuncios.itertuples():
        atributos.append({"id_comercio": r.id_comercio, "sku_comercio": r.sku_comercio,
                          "marca": texto.extraer_marca(r.nombre_original, "Pantene", gaz),
                          **texto.extraer_contenido(r.nombre_original),
                          "variante": texto.extraer_variante(r.nombre_original)})
    return texto.preparar_emparejamiento(pd.DataFrame(atributos), anuncios)


def test_rechaza_400ml_vs_700ml():
    prep = _preparar([("a", "Shampoo Pantene Restauración x 400 ml"), ("b", "Shampoo Pantene Restauración 700 ml")])
    assert texto.emparejar(prep, umbral=0.0).empty


def test_empareja_la_misma_presentacion_escrita_distinto():
    prep = _preparar([("a", "Shampoo Pantene Restauración x 400 ml"),
                      ("b", "SHAMPOO PANTENE PRO-V RESTAURACION 400ML"),
                      ("b", "Shampoo Pantene Restauración 700 ml")])
    pares = texto.emparejar(prep)
    assert len(pares) == 1
    assert set(pares.iloc[0][["sku_a", "sku_b"]]) == {"0", "1"}


def test_documento_no_contiene_identificadores():
    doc = texto.construir_documento(
        "Shampoo X 400 ml", "Shampoo X 400 ml\nShampoo X 400 ml SKU12345\nRegistro Invima: NSOC27846-24CO\n"
        "ML_EAN: 7709091662236\nDescripcionContenido: <p>Limpia</p>", "400 ML")
    for prohibido in ("12345", "7709091662236", "NSOC", "Invima"):
        assert prohibido not in doc["documento"]
