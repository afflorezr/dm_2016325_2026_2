# -*- coding: utf-8 -*-
"""paginas/buscador.py - Buscador y exploración de temas (Taller 4)."""
import numpy as np
import pandas as pd
import streamlit as st

import datos
import texto

st.title("Buscador y temas")

ind_u = st.session_state.get("indice_texto")
res_nmf_u = st.session_state.get("modelo_nmf")

if ind_u is None or res_nmf_u is None:
    st.error("No se encontraron los modelos cargados en st.session_state.")
    st.stop()


@st.cache_data(show_spinner=False)
def cargar_observaciones(v):
    """Carga los campos necesarios de la tabla observaciones en SQLite."""
    query = """
        SELECT
            id_observacion,
            titulo_original AS titulo,
            COALESCE(NULLIF(TRIM(marca_estandar), ''), marca_original) AS marca,
            comercio,
            precio_vigente AS precio,
            presentacion_original AS presentacion
        FROM observaciones
    """
    with datos._con() as con:
        return pd.read_sql_query(query, con)


df_cat = cargar_observaciones(datos.version())

# Tabla alineada con el orden del índice (1703 docs) para poder filtrar con `mascara`
df_idx = pd.DataFrame({
    "pos": np.arange(len(ind_u["ids"])),
    "id_observacion": ind_u["ids"],
    "tema_nmf": np.asarray(res_nmf_u["temas_doc"], dtype=int),
    "puntaje_nmf": np.asarray(res_nmf_u["puntaje_doc"], dtype=float),
})
if not df_cat.empty:
    df_idx = df_idx.merge(df_cat, on="id_observacion", how="left")

tab_buscador, tab_temas = st.tabs(["Buscador", "Temas NMF"])

with tab_buscador:
    col_q, col_m, col_k = st.columns([3, 1, 1])
    with col_q:
        consulta = st.text_input(
            "Buscar producto",
            placeholder="Ej: protector solar toque seco, sérum vitamina c...",
        )
    with col_m:
        metodo = st.selectbox("Método", ["TF-IDF", "BM25"])
    with col_k:
        top_k = st.number_input("Resultados", min_value=5, max_value=50, value=10, step=5)

    # Filtros rápidos
    col_f1, col_f2 = st.columns(2)
    comercios_disp = sorted(df_idx["comercio"].dropna().unique().tolist()) if "comercio" in df_idx.columns else []
    temas_disp = sorted(df_idx["tema_nmf"].unique().tolist())

    with col_f1:
        sel_comercios = st.multiselect("Filtrar por comercio", comercios_disp, default=[])
    with col_f2:
        sel_temas = st.multiselect("Filtrar por Tema NMF", temas_disp, default=[])

    # Construir máscara booleana alineada con el índice
    mascara = np.ones(len(df_idx), dtype=bool)
    if sel_comercios and "comercio" in df_idx.columns:
        mascara &= df_idx["comercio"].isin(sel_comercios).to_numpy()
    if sel_temas:
        mascara &= df_idx["tema_nmf"].isin(sel_temas).to_numpy()

    if consulta:
        consulta_corr, cambios = texto.corregir_consulta(consulta, ind_u["vocab_correccion"])
        if cambios:
            cambios_txt = ", ".join(f"`{orig}` → `{corr}`" for orig, corr in cambios)
            st.info(f"¿Quisiste decir **{consulta_corr}**? (correcciones: {cambios_txt})")

        estrategia = "tfidf" if metodo == "TF-IDF" else "bm25"
        resultados = texto.buscar(
            consulta_corr, ind_u, estrategia=estrategia, k=int(top_k), mascara=mascara
        )

        if not resultados:
            st.warning("No se encontraron coincidencias para esta consulta con los filtros actuales.")
        else:
            n_res = len(resultados)
            etiqueta = "resultado" if n_res == 1 else "resultados"
            st.caption(f"Mostrando {n_res} {etiqueta} ordenados por **{metodo}**.")
            posiciones = [pos for pos, _ in resultados]
            puntajes = [round(p, 4) for _, p in resultados]

            df_res = df_idx.iloc[posiciones].copy()
            df_res["Puntaje"] = puntajes
            df_res = df_res.rename(columns={"tema_nmf": "Tema NMF"})

            cols_mostrar = [
                c for c in [
                    "titulo", "marca", "comercio", "precio",
                    "presentacion", "Puntaje", "Tema NMF", "id_observacion",
                ]
                if c in df_res.columns
            ]
            st.dataframe(
                df_res[cols_mostrar],
                width="stretch",
                hide_index=True,
                column_config={
                    "titulo": st.column_config.TextColumn("Título", width="large"),
                    "precio": st.column_config.NumberColumn("Precio (COP)", format="$ %,.0f"),
                    "Puntaje": st.column_config.NumberColumn("Puntaje", format="%.4f"),
                },
            )
with tab_temas:
    terminos = res_nmf_u["terminos_por_tema"]
    st.subheader(f"Temas descubiertos ({len(terminos)})")
    conteos = df_idx["tema_nmf"].value_counts().to_dict()

    filas = []
    if isinstance(terminos, dict):
        items_temas = terminos.items()
    else:
        items_temas = enumerate(terminos)

    for tema_id, lista_palabras in items_temas:
        filas.append({
            "Tema": int(tema_id),
            "Documentos": conteos.get(int(tema_id), 0),
            "Términos principales": ", ".join(lista_palabras) if isinstance(lista_palabras, (list, tuple)) else str(lista_palabras),
        })

    df_temas = pd.DataFrame(filas).sort_values("Tema")
    st.dataframe(df_temas, width="stretch", hide_index=True)

    st.divider()
    st.subheader("Explorar productos por tema")
    col_t1, col_t2 = st.columns([2, 1])
    with col_t1:
        opciones_tema = {
            row["Tema"]: f"Tema {row['Tema']} ({row['Documentos']} docs) — {row['Términos principales'][:60]}..."
            for _, row in df_temas.iterrows()
        }
        tema_elegido = st.selectbox(
            "Selecciona un tema",
            options=list(opciones_tema.keys()),
            format_func=lambda k: opciones_tema[k],
        )
    with col_t2:
        top_n_tema = st.number_input("Productos a mostrar", min_value=5, max_value=100, value=15, step=5)

    df_tema_prod = (
        df_idx[df_idx["tema_nmf"] == tema_elegido]
        .sort_values("puntaje_nmf", ascending=False)
        .head(int(top_n_tema))
        .copy()
    )
    df_tema_prod = df_tema_prod.rename(columns={"puntaje_nmf": "Afinidad NMF"})

    cols_tema = [
        c for c in [
            "titulo", "marca", "comercio", "precio",
            "presentacion", "Afinidad NMF", "id_observacion",
        ]
        if c in df_tema_prod.columns
    ]
    st.dataframe(
        df_tema_prod[cols_tema],
        width="stretch",
        hide_index=True,
        column_config={
            "precio": st.column_config.NumberColumn("Precio (COP)", format="$ %,.0f"),
            "Afinidad NMF": st.column_config.NumberColumn("Afinidad NMF", format="%.4f"),
        },
    )