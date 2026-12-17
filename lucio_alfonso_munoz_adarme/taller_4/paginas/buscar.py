import time

import streamlit as st

import db
import texto
import validacion
from comun import ETIQUETA, fecha, filtrar, mostrar_equivalentes, numero, objetos_buscador, panel_filtros, pesos

NOMBRE_UNIDAD = {"g": "gramo", "ml": "mililitro", "und": "unidad"}

f = panel_filtros(buscador=True)
st.title("Buscar productos")
st.caption("Escriba lo que busca con sus palabras: no importan las tildes, las abreviaturas ni los errores de digitación. "
           "Los resultados van del más al menos parecido, con el último precio observado de cada anuncio (COP).")

consulta = st.text_input("¿Qué busca?", placeholder="Ejemplo: proteina going chocolate 600 g", max_chars=60)
c = st.columns([3, 1])
modo = c[0].radio("Estrategia", ["hibrida", "bm25", "ambas"], horizontal=True,
                  format_func=lambda x: texto.ESTRATEGIAS.get(x, "Las dos, lado a lado"))
n = c[1].selectbox("Resultados", [5, 10, 20], index=1)

try:
    consulta = validacion.validar_texto(consulta)
except ValueError as e:
    st.error(str(e))
    st.stop()
if not consulta:
    st.info("La búsqueda está vacía. Escriba el nombre, la marca, el sabor o la presentación de un producto.")
    st.stop()

objetos = objetos_buscador()
corregida, cambios = texto.corregir_consulta(consulta, objetos["diccionario"])
corregir = True
if cambios:
    st.write(f"Se buscó: **{corregida}**")
    corregir = not st.checkbox(f"Buscar el texto original: {consulta}")

anuncios = db.anuncios_buscador()
permitidos = filtrar(anuncios, f)["id_anuncio"]


def preparar(estrategia):
    """Resultados de una estrategia con los datos de cada anuncio, y el más barato por unidad de contenido."""
    inicio = time.perf_counter()
    r = texto.buscar(consulta, objetos, estrategia, n, permitidos, corregir)["resultados"]
    ms = 1000 * (time.perf_counter() - inicio)
    r = r.merge(anuncios, on="id_anuncio").sort_values("posicion").reset_index(drop=True)
    # el más barato se busca entre los resultados del mismo tipo que el primero (una barra no compite con un tarro de
    # proteína) y con al menos la mitad de su puntaje, por separado para cada unidad (g, ml, und)
    comparables = r[(r["tipo"] == r["tipo"].iloc[0]) & (r["puntaje"] >= r["puntaje"].iloc[0] / 2)] if len(r) else r
    minimos = comparables.groupby("unidad")["precio_unidad"].min()
    r["mejor"] = [f"Sí, por {x.unidad}" if x.Index in comparables.index
                  and x.precio_unidad == minimos.get(x.unidad) else "" for x in r.itertuples()]
    return r, ms


def mostrar(r, ms, estrategia, elegible):
    if r.empty:
        st.warning("Ningún anuncio es relevante para esta búsqueda. Pruebe con otras palabras o quite algún filtro: "
                   "aquí solo hay proteínas, creatinas, aminoácidos, preentrenos, geles, barras y bebidas deportivas.")
        return None
    for x in r[r["mejor"] != ""].drop_duplicates("unidad").itertuples():
        st.success(f"Menor precio por {NOMBRE_UNIDAD[x.unidad]}: {x.nombre.strip()} en {ETIQUETA[x.comercio]}, {pesos(x.precio)} "
                   f"({pesos(x.precio_unidad, 2)} por {x.unidad})")
    tabla = r[["posicion", "puntaje", "comercio", "nombre", "presentacion", "precio", "precio_unidad", "mejor", "marca",
               "fecha_consulta", "url"]].copy()
    tabla["comercio"] = tabla["comercio"].map(ETIQUETA)
    tabla["fecha_consulta"] = tabla["fecha_consulta"].map(lambda x: fecha(x) if isinstance(x, str) else "sin precio")
    evento = st.dataframe(tabla, hide_index=True, key=f"tabla_{estrategia}", on_select="rerun" if elegible else "ignore",
                          selection_mode="single-row", column_config={
        "posicion": st.column_config.NumberColumn("#", width=35),
        "puntaje": st.column_config.NumberColumn("Puntaje", format="%.2f"),
        "comercio": "Comercio", "nombre": st.column_config.TextColumn("Nombre", width=300), "marca": "Marca",
        "presentacion": "Presentación",
        "precio": st.column_config.NumberColumn("Último precio", format="$ %,.0f"),
        "precio_unidad": st.column_config.NumberColumn("COP por g, ml o und", format="$ %,.2f"), "mejor": "Más barato", "fecha_consulta": "Fecha del precio",
        "url": st.column_config.LinkColumn("Anuncio")})
    st.caption(f"{len(r)} resultados en {numero(ms, 0)} milisegundos. El puntaje sirve para comparar los resultados de una misma "
               "búsqueda y estrategia. El precio por unidad usa la unidad de la presentación (los combos no "
               "tienen), y el menor se busca entre los resultados del mismo tipo de producto que el primero. Los anuncios "
               "sin precio son los que no tienen una observación válida en la base.")
    return int(r.loc[evento.selection.rows[0], "id_anuncio"]) if elegible and evento.selection.rows else None


if modo == "ambas":
    for columna, estrategia in zip(st.columns(2), ("hibrida", "bm25")):
        with columna:
            st.subheader(texto.ESTRATEGIAS[estrategia])
            mostrar(*preparar(estrategia), estrategia, False)
else:
    r, ms = preparar(modo)
    elegido = mostrar(r, ms, modo, True)
    if not r.empty:
        st.subheader("El mismo producto en los otros comercios")
        if elegido is None:
            st.info("Marque la casilla de un resultado de la tabla para ver sus equivalentes en los otros comercios.")
        else:
            mostrar_equivalentes(elegido)
