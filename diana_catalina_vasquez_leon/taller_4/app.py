# -*- coding: utf-8 -*-
"""app.py - Punto de entrada de la aplicación Streamlit (comparador de precios).
Ejecutar:  streamlit run app.py"""
import joblib
import streamlit as st
from pathlib import Path

import datos
import ui

st.set_page_config(page_title="Comparador de precios", page_icon="🧴", layout="wide")
ui.aplicar_estilo()

BASE_DIR = Path(__file__).resolve().parent

@st.cache_resource
def cargar_modelos():
    ind = joblib.load(BASE_DIR / "indice_texto.joblib")
    modelo_nmf = joblib.load(BASE_DIR / "modelo_nmf.joblib")
    return ind, modelo_nmf


ind_u, res_nmf_u = cargar_modelos()
st.session_state["indice_texto"] = ind_u
st.session_state["modelo_nmf"] = res_nmf_u

pagina = st.navigation([
    st.Page("paginas/resumen.py", title="Resumen", default=True),
    st.Page("paginas/cambios.py", title="Cambios de precio"),
    st.Page("paginas/canasta.py", title="Canasta"),
    st.Page("paginas/actualizar.py", title="Actualizar precios"),
    st.Page("paginas/buscador.py", title="Buscador y temas"),
])
ui.verificar_base()
st.sidebar.caption(f"Datos al {ui.fecha_de_los_datos()}")
pagina.run()