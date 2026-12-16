"""
paginas/temas.py
================
Página de Descubrimiento de Temas / Clustering (Taller 4 - Fase 6).
Visualiza los temas descubiertos con LSA (`TruncatedSVD` + normalización) y K-means:
  - Filtro interactivo por tema y comercio.
  - Composición por comercio para cada tema (gráfico Plotly).
  - Precio unitario mediano por tema y comercio separado estrictamente por unidad
    (`mL`, `g`, `unidad`) sin mezclar unidades.
  - Términos representativos, muestra de anuncios y tabla cruzada tema × categoría original.
"""

import json
from pathlib import Path

import pandas as pd
import plotly.express as px
import streamlit as st

from db import (
    obtener_composicion_temas_por_comercio,
    obtener_cruzada_tema_categoria,
    obtener_opciones_filtros,
    obtener_precio_unitario_mediano_por_tema,
    obtener_productos_de_tema,
    obtener_temas_resumen_db,
)
from ui_comun import (
    COLORES_COMERCIO,
    aplicar_estilos_comercio,
    formato_cop,
    formato_precio_unitario,
)

aplicar_estilos_comercio()

BASE_DIR = Path(__file__).resolve().parent.parent
TEMAS_JSON = BASE_DIR / "modelos" / "temas_resumen.json"


@st.cache_data(ttl=600)
def cargar_resumen_temas_json():
    if not TEMAS_JSON.exists():
        return {}
    return json.loads(TEMAS_JSON.read_text(encoding="utf-8"))


st.title("🧩 Temas y Agrupación del Catálogo")
st.caption(
    "Clustering jerárquico de 2 niveles sobre TF-IDF temático (sin marcas ni medidas) con LSA "
    "(`TruncatedSVD` 120 componentes + normalización L2) y K-means: Nivel 1 (`k = 13`) y "
    "Nivel 2 (`k_sub = 5`) sobre los grupos heterogéneos con más de 1.000 anuncios."
)

df_temas = obtener_temas_resumen_db()
if df_temas.empty:
    st.warning("⚠️ No se encontraron datos en `temas_anuncio`. Ejecute `python construir_objetos.py`.")
    st.stop()

res_json = cargar_resumen_temas_json()
info_por_id = {int(t["tema_id"]): t for t in res_json.get("temas", [])}
terminos_por_id = {tid: t.get("terminos_top10", []) for tid, t in info_por_id.items()}

# 1. Gráficos globales: composición por comercio + PUM mediano por tema (separado por unidad)
df_comp = obtener_composicion_temas_por_comercio()

st.subheader("1. Composición de cada tema por comercio")
fig_comp = px.bar(
    df_comp,
    y="Tema",
    x="Anuncios",
    color="Comercio",
    orientation="h",
    barmode="stack",
    color_discrete_map=COLORES_COMERCIO,
    title=f"Distribución de anuncios en los {len(df_temas)} temas (clustering jerárquico de 2 niveles)",
    height=640,
)
fig_comp.update_layout(yaxis={"categoryorder": "total ascending"}, legend_title_text="Comercio")
st.plotly_chart(fig_comp, width="stretch")

st.divider()

st.subheader("2. Precio unitario mediano por tema (separado por unidad)")
st.caption("Se filtra estrictamente por unidad normalizada (`mL`, `g` o `unidad`) para nunca mezclar magnitudes distintas; se excluyen agotados.")

unidad_sel = st.radio(
    "Seleccione la unidad para comparar el precio unitario mediano:",
    options=["mL", "g", "unidad"],
    horizontal=True,
    key="temas_unidad_pum",
)
df_pum = obtener_precio_unitario_mediano_por_tema(unidad_sel)

if df_pum.empty:
    st.info(f"ℹ️ No hay suficientes productos disponibles con unidad `{unidad_sel}` para calcular medianas.")
else:
    fig_pum = px.bar(
        df_pum,
        x="PUM Mediano",
        y="Tema",
        color="Comercio",
        orientation="h",
        barmode="group",
        color_discrete_map=COLORES_COMERCIO,
        hover_data=["Productos con PUM"],
        title=f"Precio unitario mediano por tema y comercio (COP / {unidad_sel})",
        height=600,
    )
    fig_pum.update_layout(
        xaxis_title=f"COP / {unidad_sel}",
        yaxis={"categoryorder": "total ascending"},
        legend_title_text="Comercio",
    )
    st.plotly_chart(fig_pum, width="stretch")

st.divider()

# 3. Exploración detallada por tema seleccionado
st.subheader("3. Explorar anuncios de un tema")
opciones_filt = obtener_opciones_filtros()
col_t1, col_t2 = st.columns([2.5, 2.0])
with col_t1:
    tema_sel_id = st.selectbox(
        "Seleccione un tema:",
        options=df_temas["tema_id"].tolist(),
        format_func=lambda tid: (
            f"Tema {tid} — {df_temas.loc[df_temas['tema_id'] == tid, 'nombre_tema'].values[0]} "
            f"({int(df_temas.loc[df_temas['tema_id'] == tid, 'n_anuncios'].values[0])} anuncios)"
        ),
        key="temas_sel_id",
    )
with col_t2:
    comercios_sel = st.multiselect(
        "Filtrar por comercio:",
        options=opciones_filt["comercios"],
        default=opciones_filt["comercios"],
        key="temas_sel_comercios",
    )

top_terms = terminos_por_id.get(int(tema_sel_id), [])
meta_tema = info_por_id.get(int(tema_sel_id), {})
if meta_tema:
    niv = meta_tema.get("nivel", 1)
    padre = meta_tema.get("tema_padre")
    etiqueta_jer = f"Nivel {niv}" + (f" (subgrupo de *{padre}*)" if padre else " (tema principal)")
    st.caption(f"🌳 Jerarquía: **{etiqueta_jer}**")
if top_terms:
    st.markdown("**10 términos más representativos:** " + " · ".join(f"`{t}`" for t in top_terms))

df_prods = obtener_productos_de_tema(int(tema_sel_id), comercios=comercios_sel, limite=250)
if df_prods.empty:
    st.info("ℹ️ No hay anuncios para la combinación de tema y comercio seleccionada.")
else:
    df_ui = df_prods.copy()
    df_ui["Presentación"] = df_ui.apply(
        lambda r: f"{float(r['Contenido']):g} {r['Unidad']}" if pd.notna(r["Contenido"]) and pd.notna(r["Unidad"]) else "N/D",
        axis=1,
    )
    df_ui["Último precio"] = df_ui.apply(
        lambda r: "Agotado" if str(r["Disponibilidad"]).lower() == "agotado" or pd.isna(r["Precio (COP)"]) else formato_cop(r["Precio (COP)"]),
        axis=1,
    )
    df_ui["PUM"] = df_ui.apply(
        lambda r: "Agotado" if str(r["Disponibilidad"]).lower() == "agotado" or pd.isna(r["Precio (COP)"]) else formato_precio_unitario(r["Precio Unitario"], r["Unidad"]),
        axis=1,
    )
    cols_ver = ["Comercio", "Nombre original", "Marca", "Presentación", "Último precio", "PUM", "Categoría original", "Enlace"]
    st.dataframe(
        df_ui[cols_ver],
        column_config={"Enlace": st.column_config.LinkColumn("Tienda", display_text="Abrir ↗")},
        width="stretch",
        hide_index=True,
        height=420,
    )

# 4. Tabla cruzada Tema × categoría original por comercio
with st.expander("📋 Tabla cruzada: Tema × subcategoría original por comercio", expanded=False):
    com_cruz = st.radio(
        "Comercio:",
        options=opciones_filt["comercios"],
        horizontal=True,
        key="temas_com_cruzada",
    )
    df_cruz = obtener_cruzada_tema_categoria(com_cruz)
    st.dataframe(df_cruz, width="stretch")
