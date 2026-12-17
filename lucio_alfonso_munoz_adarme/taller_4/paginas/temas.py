import plotly.express as px
import streamlit as st

import db
from comun import COLORES, ETIQUETA, fecha

st.title("Temas de la categoría")
st.caption("Grupos de anuncios con textos parecidos. Se encontraron con las palabras de los nombres, sin usar las categorías de "
           "los comercios; el nombre de cada tema se puso a mano según sus palabras más representativas.")

anuncios = db.anuncios_buscador()
anuncios["tema"] = anuncios["tema"].fillna("Sin tema")
anuncios["comercio"] = anuncios["comercio"].map(ETIQUETA)
orden = anuncios["tema"].value_counts().index.tolist()

st.subheader("Anuncios de cada comercio por tema")
conteo = anuncios.groupby(["tema", "comercio"]).size().reset_index(name="anuncios")
fig = px.bar(conteo, x="anuncios", y="tema", color="comercio", orientation="h", color_discrete_map=COLORES,
             category_orders={"tema": orden}, labels={"anuncios": "Anuncios", "tema": "", "comercio": "Comercio"})
fig.update_layout(height=480)
st.plotly_chart(fig)

st.subheader("Precio típico de cada tema")
medida = st.radio("Medida", ["Precio del anuncio", "Precio por gramo"], horizontal=True)
if medida == "Precio del anuncio":
    datos, columna, eje = anuncios, "precio", "Mediana del último precio (COP)"
else:
    datos, columna, eje = anuncios[anuncios["unidad"] == "g"], "precio_unidad", "Mediana del precio por gramo (COP)"
tipico = datos.dropna(subset=[columna]).groupby(["tema", "comercio"])[columna].agg(["median", "size"]).reset_index()
fig = px.scatter(tipico, x="median", y="tema", color="comercio", size="size", color_discrete_map=COLORES,
                 category_orders={"tema": orden},
                 labels={"median": eje, "tema": "", "comercio": "Comercio", "size": "Anuncios"})
fig.update_layout(height=480, xaxis_tickformat=",.0f")
st.plotly_chart(fig)
st.caption("El tamaño del punto es el número de anuncios con precio. Un tema mezcla presentaciones de distinto tamaño, así que el "
           "precio por gramo compara mejor que el precio del anuncio.")

st.subheader("Anuncios de un tema")
elegido = st.selectbox("Tema", orden)
terminos = dict(db.temas().itertuples(index=False, name=None))
if elegido in terminos:
    st.write(f"Palabras más representativas: {terminos[elegido]}")
tabla = anuncios[anuncios["tema"] == elegido].sort_values("nombre").copy()
tabla["fecha_consulta"] = tabla["fecha_consulta"].map(lambda x: fecha(x) if isinstance(x, str) else "sin precio")
st.dataframe(tabla[["comercio", "nombre", "marca", "presentacion", "subcategoria", "precio", "precio_unidad", "unidad",
                    "fecha_consulta", "url"]], hide_index=True, column_config={
    "comercio": "Comercio", "nombre": "Nombre", "marca": "Marca", "presentacion": "Presentación",
    "subcategoria": "Subcategoría (Taller 2)",
    "precio": st.column_config.NumberColumn("Último precio (COP)", format="$ %,.0f"),
    "precio_unidad": st.column_config.NumberColumn("Precio por unidad (COP)", format="$ %,.2f"),
    "unidad": "Unidad", "fecha_consulta": "Fecha del precio", "url": st.column_config.LinkColumn("Anuncio")})
