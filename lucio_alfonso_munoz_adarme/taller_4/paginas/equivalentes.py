import streamlit as st

import db
from comun import ETIQUETA, mostrar_equivalentes, numero

st.title("Equivalentes entre comercios")
st.caption("El programa lee el nombre de cada anuncio y propone cuál es el mismo producto (misma marca, sabor y presentación) "
           "en los otros comercios. No usa el código de barras ni ningún otro identificador.")

conteo = dict(db.resumen_emparejamientos().itertuples(index=False, name=None))
for columna, (estado, nombre) in zip(st.columns(3), (("validada", "Pares validados"), ("propuesta", "Pares por revisar"),
                                                     ("rechazada", "Pares rechazados"))):
    columna.metric(nombre, numero(conteo.get(estado, 0)), border=True)

st.subheader("Buscar los equivalentes de un anuncio")
anuncios = db.anuncios_buscador()
solo = st.checkbox("Mostrar solo anuncios que tienen equivalentes", value=True)
if solo:
    con_par = db.consultar("SELECT id_anuncio_a FROM emparejamientos_auto UNION SELECT id_anuncio_b FROM emparejamientos_auto")
    anuncios = anuncios[anuncios["id_anuncio"].isin(con_par.iloc[:, 0])]
anuncios = anuncios.sort_values(["comercio", "nombre"])
nombres = {r.id_anuncio: f"{ETIQUETA[r.comercio]}: {' '.join(r.nombre.split())}" for r in anuncios.itertuples()}
elegido = st.selectbox("Anuncio", list(nombres), format_func=nombres.get, index=None,
                       placeholder="Escriba parte del nombre")
if elegido is None:
    st.info("Elija un anuncio de la lista.")
else:
    mostrar_equivalentes(elegido)

st.subheader("Todos los emparejamientos")
estados = st.multiselect("Estado", ["validada", "propuesta", "rechazada"], default=["validada", "propuesta"])
datos = db.emparejamientos(tuple(estados)) if estados else None
if datos is None or datos.empty:
    st.warning("No hay pares con ese estado.")
else:
    for c in ("comercio_a", "comercio_b"):
        datos[c] = datos[c].map(ETIQUETA)
    st.dataframe(datos, hide_index=True, column_config={
        "comercio_a": "Comercio", "nombre_a": st.column_config.TextColumn("Anuncio", width=260),
        "precio_a": st.column_config.NumberColumn("Precio", format="$ %,.0f"),
        "comercio_b": "Otro comercio", "nombre_b": st.column_config.TextColumn("Equivalente", width=260),
        "precio_b": st.column_config.NumberColumn("Su precio", format="$ %,.0f"),
        "diferencia_pct": st.column_config.NumberColumn("Diferencia (%)", format="%.1f"),
        "puntaje": st.column_config.NumberColumn("Puntaje", format="%.2f"), "estado": "Estado"})
    st.caption("Precios en COP, los últimos observados. Los de Éxito son de octubre de 2026, porque desde noviembre el sitio "
               "bloquea las consultas automáticas.")
