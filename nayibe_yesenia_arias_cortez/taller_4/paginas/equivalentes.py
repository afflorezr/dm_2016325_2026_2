"""
paginas/equivalentes.py — Taller 4: equivalentes de un anuncio en los otros comercios (§6.2).

Los emparejamientos los calcula build_index.py con texto.emparejar (texto del nombre + atributos extraídos, sin
EAN ni SKU) y se guardan en la tabla emparejamientos_auto. Esta página solo los lee. Sin SQL.
"""
import pandas as pd
import streamlit as st

import componentes as cp
import texto

st.title("Equivalentes entre comercios")
st.write("Elija un anuncio y vea qué anuncio de cada uno de los otros comercios es, según el texto, exactamente el "
         "mismo producto (misma marca, tipo, variante y presentación). El emparejamiento no usa códigos de barras: "
         "el EAN y la revisión manual solo sirven para **validar** los pares.")

pares = cp.obtener("resumen_emparejamientos")
precios = cp.obtener("ultimo_precio_anuncios", {})
atributos = cp.obtener("atributos_anuncios")
if pares is None or precios is None or atributos is None:
    st.stop()

# Indicadores: cuántos productos quedan disponibles en 2 y en 3 comercios gracias al emparejamiento.
todos = texto.grupos_de_productos(pares)
validados = texto.grupos_de_productos(pares[pares["estado"] == "validada"])
g_todos, g_val = todos.drop_duplicates("id_grupo"), validados.drop_duplicates("id_grupo")
k1, k2, k3, k4 = st.columns(4)
cp.tarjeta(k1, "Pares propuestos", f"{len(pares)}", f"umbral de similitud {texto.UMBRAL_EMPAREJAMIENTO}")
cp.tarjeta(k2, "Pares validados", f"{(pares['estado'] == 'validada').sum()}",
           "por comparables, EAN compartido o revisión manual")
cp.tarjeta(k3, "Productos en los 3 comercios", f"{((g_todos['n_comercios'] == 3) & g_todos['consistente']).sum()}",
           f"propuestos · {((g_val['n_comercios'] == 3) & g_val['consistente']).sum()} validados")
cp.tarjeta(k4, "Productos en ≥ 2 comercios", f"{g_todos['consistente'].sum()}",
           f"propuestos · {g_val['consistente'].sum()} validados (antes: 18 comparables)")

datos = precios.merge(atributos, on=["id_comercio", "sku_comercio"], how="left").astype({"sku_comercio": str})
con_pares = set(zip(pares["id_comercio_a"], pares["sku_a"])) | set(zip(pares["id_comercio_b"], pares["sku_b"]))
solo_con = st.toggle("Mostrar solo anuncios que tienen equivalentes", value=True)
opciones = datos[[(c, s) in con_pares for c, s in zip(datos["id_comercio"], datos["sku_comercio"])]] if solo_con \
    else datos
opciones = opciones.sort_values(["nombre_original", "comercio"])
etiquetas = {f"{r.id_comercio}|{r.sku_comercio}": f"{r.nombre_original} · {r.comercio}" for r in opciones.itertuples()}
elegido = st.selectbox("Anuncio", list(etiquetas), format_func=etiquetas.get, placeholder="Escriba para buscar…")
if not elegido:
    st.stop()
id_comercio, sku = elegido.split("|")
equivalentes = cp.obtener("equivalentes_de", id_comercio, sku)
if equivalentes is None:
    st.stop()

base = datos[(datos["id_comercio"] == id_comercio) & (datos["sku_comercio"] == sku)]
tabla = pd.concat([base.assign(puntaje=None, estado="anuncio elegido", fuente_estado=None),
                   equivalentes.astype({"sku_comercio": str}).merge(datos, on=["id_comercio", "sku_comercio"],
                                                                     how="left")])
tabla["precio_unitario"] = tabla["precio"] / tabla["contenido_total"]
tabla["presentacion"] = [texto.presentacion_legible(r.contenido_unitario, r.unidad, r.n_unidades, r.contenido_total)
                         for r in tabla.itertuples()]
NOMBRES_ESTADO = {"validada": "✅ validada", "propuesta": "🟡 propuesta", "rechazada": "❌ rechazada",
                  "anuncio elegido": "— anuncio elegido"}
FUENTES = {"comparables": "comparable del Taller 2", "ean": "EAN compartido", "revision_manual": "revisión manual"}
st.dataframe(pd.DataFrame({
    "Comercio": tabla["comercio"], "Anuncio": tabla["nombre_original"], "Marca": tabla["marca"].fillna("—").str.title(),
    "Presentación": tabla["presentacion"],
    "Puntaje": tabla["puntaje"], "Estado": tabla["estado"].map(NOMBRES_ESTADO),
    "Validado por": tabla["fuente_estado"].map(FUENTES).fillna(""),
    "Último precio": tabla["precio"].map(cp.formato_cop),
    "Precio por unidad": [cp.formato_unitario(v, u) for v, u in zip(tabla["precio_unitario"], tabla["unidad"])],
    "Fecha": tabla["fecha_hora_consulta"].map(cp.formato_fecha), "Enlace": tabla["url"],
}), hide_index=True, width="stretch",
    column_config={"Enlace": st.column_config.LinkColumn("Enlace", display_text="Abrir"),
                   "Puntaje": st.column_config.NumberColumn(format="%.3f")})
if equivalentes.empty:
    cp.sin_datos("Este anuncio no tiene equivalentes propuestos en otros comercios con el umbral elegido.")
else:
    completos = (equivalentes["estado"] == "validada").sum() == 2
    if completos:
        st.success("Este producto tiene emparejamientos **validados en los tres comercios**: puede agregarlo en la "
                   "página **Canasta** (opción «incluir productos emparejados automáticamente»).", icon="🧺")
    else:
        st.info("Para agregarlo a la canasta se necesitan emparejamientos validados con los otros dos comercios.")
st.caption("Puntaje: similitud coseno entre los nombres (TF-IDF de n-gramas de 3 a 5 caracteres), después de exigir "
           "la misma marca, tipo, variante compatible y la misma presentación. Precios de la última observación.")
