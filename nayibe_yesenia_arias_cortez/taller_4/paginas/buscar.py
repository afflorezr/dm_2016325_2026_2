"""
paginas/buscar.py — Taller 4: buscador en lenguaje natural (§5.3).

El usuario escribe lo que busca con sus palabras; la consulta se normaliza y se corrige con texto.py, y el
ranking sale de una representación numérica precalculada (BM25 o TF-IDF de caracteres, ver build_index.py).
Se combinan con los filtros del panel lateral del Taller 2. Esta página no contiene SQL.
"""
import time

import pandas as pd
import streamlit as st

import componentes
import texto

st.title("Buscar productos")
st.write("Escriba el producto con sus propias palabras (marca, tipo, variante o tamaño). Se toleran abreviaturas, "
         "palabras sin tilde y errores de digitación. Los resultados respetan los filtros del panel lateral.")

indices = componentes.indices_buscador()
if indices is None:
    st.stop()

filtros = componentes.filtros_actuales()
col1, col2, col3 = st.columns([3, 2, 1])
consulta = col1.text_input("¿Qué producto busca?", max_chars=80, placeholder="p. ej. champu anticaspa 400",
                           key="consulta_buscador")
modo = col2.radio("Estrategia", ["A · BM25 (palabras)", "B · TF-IDF de caracteres", "Las dos lado a lado"],
                  horizontal=False, help="A: BM25 sobre palabras normalizadas de nombre, presentación y descripción. "
                                         "B: similitud coseno sobre n-gramas de 3 a 5 caracteres de nombre y "
                                         "presentación.")
k = col3.selectbox("Resultados", [5, 10, 20], index=1)

# "Se buscó: …" con opción de buscar el texto original (sin corrección).
if st.session_state.get("ultima_consulta") != consulta:
    st.session_state["sin_correccion"] = False
    st.session_state["ultima_consulta"] = consulta
corregir = not st.session_state.get("sin_correccion", False)

precios = componentes.obtener("ultimo_precio_anuncios", filtros)
atributos = componentes.obtener("atributos_anuncios")
if precios is None or atributos is None:
    st.stop()
permitidos = set(zip(precios["id_comercio"], precios["sku_comercio"]))
if not permitidos:
    componentes.sin_datos("Ningún anuncio cumple los filtros del panel lateral. Quite algún filtro para buscar.")
    st.stop()

if not consulta or not texto.tokenizar(consulta):
    st.info("Escriba qué producto busca, por ejemplo: **champú anticaspa 400 ml** o **crema peinar rizos**.",
            icon="🔎")
    st.stop()

estrategias = {"A · BM25 (palabras)": ["bm25"], "B · TF-IDF de caracteres": ["char"],
               "Las dos lado a lado": ["bm25", "char"]}[modo]


def tabla_resultados(res: pd.DataFrame) -> pd.DataFrame:
    tabla = (res.merge(precios, on=["id_comercio", "sku_comercio"], how="left")
                .merge(atributos, on=["id_comercio", "sku_comercio"], how="left"))
    tabla["presentacion"] = [texto.presentacion_legible(r.contenido_unitario, r.unidad, r.n_unidades,
                                                        r.contenido_total) for r in tabla.itertuples()]
    tabla["precio_unitario"] = tabla["precio"] / tabla["contenido_total"]
    # Menor precio por unidad de contenido entre los resultados RELEVANTES, por separado para cada unidad
    # (nunca se compara COP/mL con COP/g).
    tabla["mas_barato"] = False
    relevantes = tabla[tabla["relevante"] & tabla["precio_unitario"].notna()]
    for unidad, grupo in relevantes.groupby("unidad"):
        tabla.loc[grupo["precio_unitario"].idxmin(), "mas_barato"] = True
    return tabla


def mostrar(tabla: pd.DataFrame, estrategia: str) -> None:
    vista = pd.DataFrame({
        "Pos.": tabla["posicion"],
        "Puntaje": tabla["puntaje"],
        "": ["⭐ menor precio por " + u if m else ("" if r else "poco relevante")
             for m, u, r in zip(tabla["mas_barato"], tabla["unidad"].fillna(""), tabla["relevante"])],
        "Comercio": tabla["comercio"],
        "Anuncio (nombre original)": tabla["nombre_original"],
        "Marca": tabla["marca"].fillna("—").str.title(),
        "Presentación": tabla["presentacion"],
        "Último precio": tabla["precio"].map(componentes.formato_cop),
        "Fecha": tabla["fecha_hora_consulta"].map(componentes.formato_fecha),
        "Precio por unidad": [componentes.formato_unitario(v, u) for v, u in
                              zip(tabla["precio_unitario"], tabla["unidad"])],
        "Enlace": tabla["url"],
    })
    st.dataframe(vista, hide_index=True, width="stretch",
                 column_config={"Enlace": st.column_config.LinkColumn("Enlace", display_text="Abrir"),
                                "Puntaje": st.column_config.NumberColumn(format="%.3f")})
    baratos = tabla[tabla["mas_barato"]]
    for fila in baratos.itertuples():
        st.success(f"Entre los resultados relevantes en **{fila.unidad}**, sale más barato en "
                   f"{componentes.nombre_con_color(fila.comercio)}: {fila.nombre_original} "
                   f"({componentes.formato_unitario(fila.precio_unitario, fila.unidad)}).", icon="💰")


columnas = st.columns(len(estrategias))
for columna, estrategia in zip(columnas, estrategias):
    with columna:
        inicio = time.perf_counter()
        r = texto.buscar(consulta, indices, estrategia, k, permitidos, corregir=corregir)
        milisegundos = (time.perf_counter() - inicio) * 1000
        st.subheader(texto.NOMBRES_ESTRATEGIA[estrategia])
        if r["corregida"]:
            st.markdown(f"Se buscó: **{r['consulta_usada']}**")
            if st.button(f"Buscar exactamente «{consulta}»", key=f"original_{estrategia}"):
                st.session_state["sin_correccion"] = True
                st.rerun()
        elif not corregir:
            st.caption(f"Búsqueda sin corrección ortográfica: {r['consulta_usada']}")
        st.caption(f"Respuesta en {milisegundos:.0f} ms · índices precalculados · {len(permitidos)} anuncios "
                   "cumplen los filtros")
        if r["resultados"].empty:
            st.warning("No se encontró ningún anuncio con esas palabras. Pruebe con otras palabras o quite filtros.")
            continue
        if r["mensaje"]:
            st.warning(r["mensaje"])
        mostrar(tabla_resultados(r["resultados"]), estrategia)
