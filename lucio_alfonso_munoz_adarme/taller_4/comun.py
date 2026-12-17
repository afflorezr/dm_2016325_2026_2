import streamlit as st

import construir
import db
import texto
import validacion
from scraper import COMERCIOS

COLORES = {"Éxito": "#E0A100", "Farmatodo": "#1F5AA6", "Locatel": "#1E9E4A"}   # los mismos del Taller 1
ETIQUETA = {"Exito": "Éxito", "Farmatodo": "Farmatodo", "Locatel": "Locatel"}


def numero(x, decimales=0):
    """Separador de miles con punto y decimales con coma: 259.600 o 271,01."""
    return f"{x:,.{decimales}f}".replace(",", "_").replace(".", ",").replace("_", ".")


def pesos(x, decimales=0):
    return "sin dato" if x is None or x != x else "$" + numero(x, decimales)


def fecha(iso):
    """2026-11-14T11:26:26-05:00 -> 14/11/2026 11:26"""
    return f"{iso[8:10]}/{iso[5:7]}/{iso[:4]} {iso[11:16]}" if iso else ""


def nombre_ejecucion(fila):
    return f"{fecha(fila.inicio)} ({fila.id_ejecucion})"


def elegir_ejecucion(etiqueta, clave, posicion=0, lugar=st):
    ej = db.ejecuciones()
    nombres = {r.id_ejecucion: nombre_ejecucion(r) for r in ej.itertuples()}
    return lugar.selectbox(etiqueta, list(nombres), index=posicion, format_func=nombres.get, key=clave)


def panel_filtros(buscador=False):
    """Filtros del panel lateral. En el buscador no van la ejecución (usa el último precio de cada anuncio) ni el texto."""
    subcategorias, marcas, tope = db.opciones()
    s = st.sidebar
    s.header("Filtros")
    id_ej = None if buscador else elegir_ejecucion("Ejecución", "f_ejecucion", lugar=s)
    comercios = s.multiselect("Comercio", COMERCIOS, default=COMERCIOS, format_func=ETIQUETA.get)
    subs = s.multiselect("Subcategoría", subcategorias, placeholder="Todas")
    marcas_elegidas = s.multiselect("Marca", marcas, placeholder="Todas")
    precio = s.slider("Precio (COP)", 0, int(tope) + 1000, (0, int(tope) + 1000), step=1000)
    solo_promo = s.checkbox("Solo promociones")
    solo_comp = s.checkbox("Solo comparables")
    if buscador:
        temas = s.multiselect("Tema", db.temas()["nombre"], placeholder="Todos")
        return {"comercios": comercios, "subcategorias": subs, "marcas": marcas_elegidas, "precio": precio,
                "solo_promocion": solo_promo, "solo_comparables": solo_comp, "temas": temas}
    texto = s.text_input("Buscar en el nombre o el texto del anuncio", max_chars=60)
    try:
        texto = validacion.validar_texto(texto)
    except ValueError as e:
        s.error(str(e))
        texto = ""
    return {"id_ej": id_ej, "comercios": tuple(comercios), "subcategorias": tuple(subs),
            "marcas": tuple(marcas_elegidas), "precio_min": precio[0], "precio_max": precio[1],
            "solo_promocion": solo_promo, "solo_comparables": solo_comp, "texto": texto}


def aviso_fallidas(id_ej):
    """cuando no hay datos en la ejecución elegida."""
    estado = db.estado_ejecucion(id_ej)
    for r in estado[estado["estado"] == "fallida"].itertuples():
        st.warning(f"{ETIQUETA[r.comercio]} no tiene datos en esta ejecución: {r.motivo}.")


# -- Taller 4

@st.cache_resource(show_spinner="Cargando el buscador...")
def _objetos(firma):
    """Objetos precalculados. Se leen una sola vez; si no corresponden a los anuncios de la base se reconstruyen."""
    try:
        objetos = texto.cargar_objeto("buscador")
        if (len(objetos["ids"]), int(objetos["ids"].sum())) == firma:
            return objetos
    except Exception:   # falta el archivo o se guardó con otra versión de scikit-learn
        pass
    construir.reconstruir(ajustar_temas=False)
    st.cache_data.clear()
    return texto.cargar_objeto("buscador")


def objetos_buscador():
    return _objetos(db.firma())


def filtrar(anuncios, f):
    """Aplica los filtros del panel lateral a la tabla de anuncios del buscador."""
    d = anuncios[anuncios["comercio"].isin(f["comercios"])]
    if f["precio"] != (0, int(db.opciones()[2]) + 1000):   # los anuncios sin precio solo salen si no se filtra
        d = d[d["precio"].between(*f["precio"])]
    for clave, columna in (("subcategorias", "subcategoria"), ("marcas", "marca_std"), ("temas", "tema")):
        if f[clave]:
            d = d[d[columna].isin(f[clave])]
    if f["solo_promocion"]:
        d = d[d["promocion"] == 1]
    return d[d["comparable"] == 1] if f["solo_comparables"] else d


def mostrar_equivalentes(id_anuncio):
    """Equivalentes propuestos de un anuncio en los otros comercios."""
    a = db.anuncios_buscador().set_index("id_anuncio").loc[id_anuncio]
    st.write(f"**{ETIQUETA[a.comercio]}:** {a.nombre} · {pesos(a.precio)}"
             + (f" · {pesos(a.precio_unidad, 2)} por {a.unidad}" if a.precio_unidad == a.precio_unidad else ""))
    otros = db.equivalentes(int(id_anuncio))
    if otros.empty:
        st.info("No se encontró el mismo producto, con la misma presentación, en los otros comercios.")
        return
    otros["comercio"] = otros["comercio"].map(ETIQUETA)
    otros["fecha_consulta"] = otros["fecha_consulta"].map(fecha)
    st.dataframe(otros, hide_index=True, column_config={
        "comercio": "Comercio", "nombre": "Nombre", "presentacion": "Presentación",
        "precio": st.column_config.NumberColumn("Precio (COP)", format="$ %,.0f"),
        "precio_unidad": st.column_config.NumberColumn("Precio por unidad (COP)", format="$ %,.2f"),
        "unidad": "Unidad", "fecha_consulta": "Fecha del precio",
        "puntaje": st.column_config.NumberColumn("Puntaje", format="%.2f"), "estado": "Estado",
        "url": st.column_config.LinkColumn("Anuncio")})
    st.caption("Propuesta: la encontró el método y falta revisarla. Validada o rechazada: la revisó una persona.")
