import pandas as pd
import pytest

import texto

NOMBRES = ["Shampoo Pantene Restauración x 400 ml", "Proteína Going Sabor Chocolate Frasco x 600 gr",
           "Gel Energizante Going Guayaba Sobre x 33 gr", "Creatina Monohidratada Elitemax 500Gr",
           "Creatina Monohidratada Pura 300 g Vitalis Navitas", "Bebida Hidratante Gatorade Uva X 500ml",
           "Barra de Proteína Going Chocolate x 60 gr", "Proteína Whey Elitemax Vainilla x 2 lb"]
MARCAS = ["Pantene", "Going", "Going", "ELITE MAX", "Vitalis Navitas", "Gatorade", "Going", "Elitemax"]


@pytest.fixture(scope="module")
def objetos():
    """Buscador construido con ocho anuncios de ejemplo."""
    corpus = pd.DataFrame({"id_anuncio": range(1, 9), "nombre": NOMBRES, "marca_sitio": MARCAS, "descripcion": None})
    atributos, gazetteer, _ = texto.atributos_corpus(corpus)
    return texto.construir_objetos(corpus, atributos, gazetteer, ["Crema dental x 75 ml", "Crema dental x 100 ml"])


def atributos(nombre, marca):
    gazetteer, _ = texto.construir_gazetteer([marca])
    return texto.extraer_atributos(nombre, gazetteer)


def test_normalizar_html_tildes_y_mayusculas():
    original = "<p><strong>PROTE&Iacute;NA</strong>&nbsp;de  Suero ✔️</p><br/>Sabor Maracuyá"
    assert texto.normalizar(original) == "proteina de suero sabor maracuya"
    assert texto.normalizar(None) == ""


def test_tokenizar_conserva_medidas_y_negaciones():
    assert texto.tokenizar("Creatina 1.000 ml, 1,5 L, x3 y 200gr") == ["creatina", "1000ml", "1.5l", "3", "200g"]
    assert texto.tokenizar("Gel sin cafeína con azúcar") == ["gel", "sin", "cafeina", "con", "azucar"]
    assert texto.tokenizar("Champús y Creatine") == texto.tokenizar("shampoo creatina")


def test_contenido_de_paquetes_multiples():
    assert texto.extraer_contenido("Pack x 3 de 200 g") == (600, "g", 3)
    assert texto.extraer_contenido("2 unidades de 400 g") == (800, "g", 2)
    assert texto.extraer_contenido("Lata 310 mL X 24 und") == (7440, "ml", 24)
    assert texto.extraer_contenido("caja x 30 tabletas") == (30, "und", 30)
    assert texto.extraer_contenido("Caja X 25 Sobres X 20 G 500 G") == (500, "g", 25)   # el total ya está escrito
    assert texto.extraer_contenido("Creatina 500g x 100") == (500, "g", 1)               # 100 porciones, no 100 tarros


def test_marcas_escritas_de_varias_formas():
    gazetteer, _ = texto.construir_gazetteer(["L'Oréal"] * 3 + ["LOREAL", "Elitemax", "ELITE MAX", "Dymatize", "Dymatyze"])
    assert gazetteer["elite max"] == gazetteer["elitemax"]
    assert gazetteer["dymatyze"] == gazetteer["dymatize"]
    assert gazetteer["loreal"] == gazetteer["l'oreal"]
    assert gazetteer["loreal"] != gazetteer["elitemax"]


def test_distancia_de_edicion():
    assert texto.distancia("creatina", "creatina") == 0
    assert texto.distancia("creatna", "creatina") == 1
    assert texto.distancia("proteian", "proteina") == 1     # letras vecinas intercambiadas
    assert texto.distancia("gel", "barra", tope=1) == 2     # se detiene al superar el tope


def test_corrige_errores_pero_no_marcas_ni_numeros(objetos):
    d = objetos["diccionario"]
    assert texto.corregir_consulta("creatna monohidratda 500", d) == (
        "creatina monohidratada 500", [("creatna", "creatina"), ("monohidratda", "monohidratada")])
    for consulta in ("elitemax 500g", "gatorade", "crema dental", "x 400 ml"):   # marca, marca, fuera de la categoría, medida
        assert texto.corregir_consulta(consulta, d)[1] == []


@pytest.mark.parametrize("estrategia", list(texto.ESTRATEGIAS))
def test_el_documento_con_los_terminos_queda_primero(objetos, estrategia):
    primero = texto.buscar("proteina going chocolate 600 g", objetos, estrategia, 5)["resultados"]
    assert primero.iloc[0]["id_anuncio"] == 2
    assert primero["puntaje"].is_monotonic_decreasing
    assert texto.buscar("detergente para ropa", objetos, estrategia, 5)["resultados"].empty
    assert texto.buscar("", objetos, estrategia, 5)["resultados"].empty


def test_la_busqueda_respeta_los_filtros(objetos):
    r = texto.buscar("creatina monohidratada", objetos, "hibrida", 5, permitidos=[5, 6])["resultados"]
    assert r["id_anuncio"].tolist() == [5]


def test_emparejamiento_exige_la_misma_presentacion():
    a = atributos("Shampoo Pantene Restauración x 400 ml", "Pantene")
    igual = atributos("SHAMPOO PANTENE PRO-V RESTAURACION 400ML", "Pantene")
    otra = atributos("Shampoo Pantene Restauración 700 ml", "Pantene")
    assert texto.comparar_atributos(a, igual)[0]
    assert texto.comparar_atributos(a, otra)[:2] == (False, "presentación")
    vainilla = atributos("Proteína Going Vainilla x 600 g", "Going")
    chocolate = atributos("Proteína Going Chocolate x 600 g", "Going")
    assert texto.comparar_atributos(vainilla, chocolate)[:2] == (False, "sabor")


def test_emparejar_propone_el_par_correcto():
    corpus = pd.DataFrame({"id_anuncio": [1, 2, 3], "marca_sitio": "Pantene", "descripcion": None, "nombre": [
        "Shampoo Pantene Restauración x 400 ml", "SHAMPOO PANTENE PRO-V RESTAURACION 400ML",
        "Shampoo Pantene Restauración 700 ml"]})
    atr, gazetteer, _ = texto.atributos_corpus(corpus)
    m = texto.construir_objetos(corpus, atr, gazetteer, [])["m_caracteres"]
    pares = texto.emparejar(atr, pd.Series(["Exito", "Locatel", "Locatel"]), m)
    assert pares[["i", "j"]].values.tolist() == [[0, 1]]
