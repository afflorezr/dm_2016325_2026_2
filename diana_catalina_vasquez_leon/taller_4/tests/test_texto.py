import pandas as pd
import texto


def test_normalizar_y_unidades():
    res = texto.normalizar("<p>Sérum Avène 30 ml</p> 1,5 L 500 mg 2 %")
    assert "serum" in res
    assert "avene" in res
    assert "30ml" in res
    assert "1500ml" in res
    assert "0.5g" in res
    assert "2pct" in res


def test_stopwords_conservan_negaciones():
    toks = texto.tokenizar("Crema sin fragancia para piel grasa con urea")
    assert "sin" in toks
    assert "para" in toks
    assert "con" in toks
    assert "de" not in texto.tokenizar("Crema de manos")


def test_gazetteer_unifica_marcas():
    marcas = ["L'Oréal Paris", "LOREAL", "L'Oréal", "La Roche-Posay", "La Roche Posay"]
    gaz = texto.construir_gazetteer(marcas)
    assert gaz[texto.clave_marca("LOREAL")] == gaz[texto.clave_marca("L'Oréal Paris")]
    assert gaz[texto.clave_marca("La Roche-Posay")] == gaz[texto.clave_marca("La Roche Posay")]


def test_emparejar_comercios_bajo_misma_marca_y_contenido():
    df = pd.DataFrame([
        {"id": 1, "comercio": "Farmatodo", "titulo": "Protector Solar Anthelios 50+ 50 ml", "marca": "La Roche-Posay", "unidad": "ml", "n_unidades": 1, "contenido_total": 50.0, "variante": "spf:50"},
        {"id": 2, "comercio": "Dermatodo", "titulo": "Fotoprotector Anthelios SPF 50 50ml", "marca": "La Roche Posay", "unidad": "ml", "n_unidades": 1, "contenido_total": 50.0, "variante": "spf:50"},
        {"id": 3, "comercio": "Dermatodo", "titulo": "Fotoprotector Anthelios SPF 30 50ml", "marca": "La Roche Posay", "unidad": "ml", "n_unidades": 1, "contenido_total": 50.0, "variante": "spf:30"},
    ])
    docs = [texto.texto_de_anuncio(r["titulo"], r["marca"]) for _, r in df.iterrows()]
    ind = texto.construir_indice(docs, df["id"].tolist())
    pares = texto.emparejar_comercios(df, ind, umbral_coseno=0.45)
    assert len(pares) == 1
    assert set([pares.loc[0, "id_a"], pares.loc[0, "id_b"]]) == {1, 2}


def test_agrupar_temas_nmf_y_kmeans():
    docs = [
        "Protector solar spf 50 50ml",
        "Fotoprotector fps 50 fluido 50ml",
        "Serum vitamina c 30ml antioxidante",
        "Suero vitamina c concentrado 30ml",
    ]
    ind = texto.construir_indice(docs, [1, 2, 3, 4])
    res_nmf = texto.agrupar_temas_nmf(ind, n_temas=2)
    res_km = texto.agrupar_kmeans(ind, n_grupos=2)
    assert len(res_nmf["temas_doc"]) == 4
    assert len(res_km["grupos_doc"]) == 4
    assert res_km["silhouette_coseno"] is not None
