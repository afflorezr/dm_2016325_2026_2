"""
paginas/grupos.py — Taller 4: grupos temáticos de la categoría (§7).

Los grupos salen del texto de los anuncios (TF-IDF del nombre sin marcas ni números → LSA → K-means, en
texto.agrupar) y NO de las categorías de los sitios. Se muestran su composición por comercio y su precio típico,
y se pueden usar como filtro. Respeta los filtros del panel lateral. Sin SQL.
"""
import pandas as pd
import plotly.express as px
import streamlit as st

import componentes as cp
import texto

st.title("Grupos temáticos")
st.write("Agrupación de los anuncios por la similitud de su texto, sin usar las categorías de los comercios. "
         "Cada grupo tiene un nombre según sus palabras más representativas.")

filtros = cp.filtros_actuales()
precios = cp.obtener("ultimo_precio_anuncios", filtros)
grupos = cp.obtener("grupos_anuncios")
descripcion = cp.obtener("descripcion_grupos")
atributos = cp.obtener("atributos_anuncios")
if any(x is None for x in (precios, grupos, descripcion, atributos)):
    st.stop()
datos = (precios.merge(grupos, on=["id_comercio", "sku_comercio"])
                .merge(atributos, on=["id_comercio", "sku_comercio"], how="left"))
if datos.empty:
    cp.sin_datos()
    st.stop()

elegidos = st.multiselect("Filtrar por grupo", list(descripcion["nombre_grupo"]), placeholder="Todos los grupos")
if elegidos:
    datos = datos[datos["nombre_grupo"].isin(elegidos)]

# Gráfico 1: composición de cada grupo por comercio (número de anuncios).
composicion = datos.groupby(["nombre_grupo", "comercio"]).size().reset_index(name="anuncios")
orden = composicion.groupby("nombre_grupo")["anuncios"].sum().sort_values().index.tolist()
fig = px.bar(composicion, y="nombre_grupo", x="anuncios", color="comercio", orientation="h",
             color_discrete_map=cp.mapa_colores(), category_orders={"nombre_grupo": orden},
             labels={"nombre_grupo": "", "anuncios": "Anuncios (número)", "comercio": "Comercio"},
             title="Composición de cada grupo por comercio")
fig.update_layout(height=120 + 38 * len(orden), legend_title_text="")
st.plotly_chart(fig, width="stretch")

# Gráfico 2: precio típico (mediana del último precio) de cada grupo en cada comercio.
tipico = datos.groupby(["nombre_grupo", "comercio"])["precio"].median().reset_index(name="mediana")
fig2 = px.bar(tipico, y="nombre_grupo", x="mediana", color="comercio", barmode="group", orientation="h",
              color_discrete_map=cp.mapa_colores(), category_orders={"nombre_grupo": orden},
              labels={"nombre_grupo": "", "mediana": "Precio típico (mediana, COP)", "comercio": "Comercio"},
              title="Precio típico de cada grupo por comercio (mediana del último precio)")
fig2.update_layout(height=160 + 48 * len(orden), legend_title_text="")
fig2.update_traces(hovertemplate="%{y}<br>%{x:$,.0f} COP")
st.plotly_chart(fig2, width="stretch")
st.caption(f"{cp.describir_periodo(filtros).capitalize()}. Precios en COP. La mediana no se ve afectada por los "
           "pocos productos muy caros de cada grupo.")

# Descripción de los grupos: términos y ejemplos.
st.subheader("¿Qué hay en cada grupo?")
desc = descripcion[descripcion["nombre_grupo"].isin(datos["nombre_grupo"].unique())]
st.dataframe(desc.rename(columns={"nombre_grupo": "Grupo", "n_anuncios": "Anuncios", "terminos": "Términos más "
                                  "representativos", "ejemplos": "Ejemplos (los más cercanos al centro)"})
             [["Grupo", "Anuncios", "Términos más representativos", "Ejemplos (los más cercanos al centro)"]],
             hide_index=True, width="stretch")

st.subheader("Anuncios del grupo")
datos["presentacion"] = [texto.presentacion_legible(r.contenido_unitario, r.unidad, r.n_unidades,
                                                    r.contenido_total) for r in datos.itertuples()]
st.dataframe(pd.DataFrame({
    "Grupo": datos["nombre_grupo"], "Comercio": datos["comercio"], "Anuncio": datos["nombre_original"],
    "Categoría del comercio": datos["subcategoria"], "Presentación": datos["presentacion"],
    "Último precio": datos["precio"].map(cp.formato_cop), "Enlace": datos["url"]}).sort_values(["Grupo", "Anuncio"]),
    hide_index=True, width="stretch", column_config={"Enlace": st.column_config.LinkColumn(display_text="Abrir")})
