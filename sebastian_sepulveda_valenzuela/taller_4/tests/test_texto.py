"""
tests/test_texto.py
===================
Pruebas unitarias obligatorias del Taller 4 (Fase 8) ejecutadas exclusivamente
sobre datos de juguete en memoria, sin leer ni modificar la base real.

Cubre:
  1. Normalización HTML + tildes + minúsculas.
  2. Extracción de packs y conversión de unidades ("Pack x 3 de 200 g", "450 G X2 Unds", etc.).
  3. Corrección ortográfica ("detrgente" -> "detergente"; marcas y medidas intactas).
  4. Búsqueda en corpus de 5 documentos (Estrategia A TF-IDF y Estrategia B BM25).
  5. Emparejamiento automático (rechazo por tamaño distinto, aceptación por igual presentación).
  6. Control anti-fuga: ningún EAN, SKU ni código interno aparece en texto_corto o texto_largo.
  7. Unificación empírica de variantes compuestas ("limpia pisos" -> "limpiapisos").
"""

from collections import Counter

import texto


def test_normalizar_html_tildes_y_minusculas():
    assert texto.normalizar("<p>LAVAPLATOS Axión LIMÓN</p>") == "lavaplatos axion limon"


def test_extraccion_packs_y_unidades():
    # "Pack x 3 de 200 g" -> 600 g y 3 unidades
    cont, uni, n_u, total, _ = texto.extraer_contenido_unidad("Pack x 3 de 200 g")
    assert cont == 200.0
    assert uni == "g"
    assert n_u == 3
    assert total == 600.0

    # "450 G X2 Unds" -> 900 g y 2 unidades
    cont2, uni2, n_u2, total2, _ = texto.extraer_contenido_unidad("Lavaplatos Axion 450 G X2 Unds")
    assert cont2 == 450.0
    assert uni2 == "g"
    assert n_u2 == 2
    assert total2 == 900.0

    # Contenido con prefijo 'x' y unidad ('x1.5l') es contenido, no pack
    cont3, uni3, n_u3, total3, _ = texto.extraer_contenido_unidad("Limpiapisos Lavanda x1.5l")
    assert cont3 == 1500.0
    assert uni3 == "mL"
    assert n_u3 == 1
    assert total3 == 1500.0


def test_correccion_consulta_preserva_marcas_y_medidas():
    vocab_toy = Counter({
        "detergente": 500,
        "liquido": 400,
        "lavaplatos": 350,
        "limon": 300,
        "axion": 250,
        "ariel": 200,
        "blanqueador": 180,
    })
    marcas_toy = {"axion", "ariel", "fabuloso"}

    assert texto.corregir("detrgente", vocab_toy, marcas_toy) == "detergente"
    assert texto.corregir("axion", vocab_toy, marcas_toy) == "axion"
    assert texto.corregir("1000ml", vocab_toy, marcas_toy) == "1000ml"
    assert texto.corregir("detrgente axion 1000ml", vocab_toy, marcas_toy) == "detergente axion 1000ml"


def test_busqueda_corpus_5_documentos_ambas_estrategias():
    corpus_crudo = [
        "Escoba suave mango madera hogar",
        "Bolsa basura resistente negra grande 20 und",
        "Lavaplatos liquido Axion limon 750 ml desengrasante",
        "Ambientador aerosol vainilla hogar 360 ml",
        "Esponja cocina fibra inoxidable pack x3",
    ]
    textos_proc = [texto.procesar_texto(doc) for doc in corpus_crudo]
    art = texto.construir_artefactos_en_memoria(
        textos_largo=textos_proc,
        textos_corto=textos_proc,
        anuncio_ids=[101, 102, 103, 104, 105],
        marcas=[None, None, "axion", None, None],
        contenidos=[None, 20.0, 750.0, 360.0, 3.0],
        unidades=[None, "unidad", "mL", "mL", "unidad"],
    )

    for estrategia in ("tfidf", "bm25", "hibrida"):
        res = texto.buscar_productos(
            consulta="lavaplatos axion limon",
            artefactos=art,
            estrategia=estrategia,
            top_k=5,
            usar_correccion=False,
            umbral_min=0.0,
        )
        assert len(res["resultados"]) >= 1
        assert res["resultados"][0]["anuncio_id"] == 103, (
            f"Con estrategia {estrategia}, el documento #103 debía quedar primero."
        )


def test_emparejamiento_rechaza_tamanio_distinto_y_acepta_igual():
    # 400 ml vs 700 ml -> rechazado
    res_rech = texto.emparejar_par_textos(
        "Lavaplatos Axion Limón 400 ml",
        "LAVAPLATOS AXION LIMON 700ML",
    )
    assert res_rech["aceptado"] is False
    assert res_rech["motivo"] == "contenido_fuera_tolerancia"

    # 400 ml vs 400 ml -> aceptado
    res_ok = texto.emparejar_par_textos(
        "Lavaplatos Axion Limón 400 ml",
        "LAVAPLATOS AXION LIMON 400ML",
    )
    assert res_ok["aceptado"] is True
    assert res_ok["puntaje"] >= texto.UMBRAL_EMPAREJAMIENTO_DEFAULT


def test_antifuga_ningun_ean_ni_sku_en_textos():
    ean_ficticio = "7702010382147"
    sku_ficticio = "SKU99887766"
    pid_ficticio = "987654321"
    ficha_con_fuga = (
        '{"Marca": "Axion", "Fragancia": "Limón", '
        f'"EAN": "{ean_ficticio}", "Referencia": "{sku_ficticio}", '
        f'"SkuData": "{pid_ficticio}", "Vendido por": "Almacenes Exito"}}'
    )
    desc_con_fuga = (
        f"<p>Lavaplatos desengrasante. EAN: {ean_ficticio} SKU: {sku_ficticio} "
        f"INVIMA: NSOC12345-20CO codigo {pid_ficticio}</p>"
    )
    row_toy = {
        "nombre_original": "Lavaplatos Axión Limón 750 ml",
        "marca_original": "AXION",
        "contenido_texto_original": "750 ml",
        "descripcion_original": desc_con_fuga,
        "ficha_tecnica_original": ficha_con_fuga,
    }
    salida = texto.construir_textos_anuncio(row_toy)
    for campo_texto in (salida["texto_corto"], salida["texto_largo"]):
        assert ean_ficticio not in campo_texto
        assert sku_ficticio.lower() not in campo_texto
        assert pid_ficticio not in campo_texto
        assert "nsoc12345" not in campo_texto


def test_unificar_compuestos_dominio():
    assert texto.unificar_compuestos("limpia pisos") == "limpiapisos"
    assert texto.unificar_compuestos("limpia vidrios") == "limpiavidrios"
    assert texto.unificar_compuestos("quita manchas") == "quitamanchas"
    assert texto.unificar_compuestos("lava loza") == "lavaloza"
    assert "limpiapisos" in texto.normalizar("Limpia Pisos Fabuloso Lavanda 2 L")
