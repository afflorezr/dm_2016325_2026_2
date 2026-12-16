"""
paginas/buscador.py
===================
Página del Buscador Inteligente de Productos (Taller 4 - Fase 4).
Permite buscar por texto libre usando modelos sparse precalculados:
  - Estrategia A: TF-IDF de palabras (1-2 gramas) + similitud coseno.
  - Estrategia B: BM25 manual con `scipy.sparse`.
  - Estrategia C: Híbrida (BM25 + TF-IDF de caracteres + bonificación por marca/contenido/unidad).
  - Modo "Lado a lado": compara Estrategia A (TF-IDF) vs. Estrategia B (BM25).

Carga los artefactos con `@st.cache_resource` (cero reentrenamiento por búsqueda),
aplica los filtros del sidebar del Taller 2 (`render_sidebar_filtros`) y resalta
el menor precio unitario por unidad sin mezclar mL, g y unidad.
"""

from typing import Any, Dict, List, Optional

import pandas as pd
import streamlit as st

import texto
from db import obtener_catalogo_buscador, obtener_opciones_filtros
from ui_comun import (
    aplicar_estilos_comercio,
    formato_cop,
    formato_precio_unitario,
    render_sidebar_filtros,
)

aplicar_estilos_comercio()


@st.cache_resource(show_spinner="Cargando índices precalculados del buscador...")
def cargar_modelos_buscador() -> Dict[str, Any]:
    """Carga una única vez los índices sparse desde `modelos/` sin reentrenar."""
    return texto.cargar_artefactos_busqueda()


def _formatear_presentacion(row: pd.Series) -> str:
    cont = row.get("contenido_texto")
    uni = row.get("unidad_texto")
    n_u = row.get("n_unidades_texto")
    ct = row.get("contenido_total_texto")
    if pd.isna(cont) or not uni:
        return "N/D"
    cont_num = float(cont)
    cont_txt = f"{int(cont_num)}" if cont_num.is_integer() else f"{cont_num:g}"
    n_int = int(n_u) if pd.notna(n_u) else 1
    if n_int > 1:
        if uni == "unidad":
            return f"{n_int} unidades"
        ct_num = float(ct) if pd.notna(ct) else cont_num * n_int
        ct_txt = f"{int(ct_num)}" if ct_num.is_integer() else f"{ct_num:g}"
        return f"{cont_txt} {uni} × {n_int} ({ct_txt} {uni})"
    return f"{cont_txt} {uni}"


def _construir_tabla_resultados(
    resultados: List[Dict[str, Any]],
    df_meta: pd.DataFrame,
) -> tuple[pd.DataFrame, Dict[str, Dict[str, Any]]]:
    """Combina el ranking de búsqueda con `v_ultimo_precio` y calcula el menor PUM por unidad."""
    if not resultados or df_meta.empty:
        return pd.DataFrame(), {}

    df_rank = pd.DataFrame(resultados)
    df = df_rank.merge(df_meta, on="anuncio_id", how="inner").sort_values("posicion")
    if df.empty:
        return pd.DataFrame(), {}

    # Determinar el menor precio unitario POR UNIDAD (mL, g, unidad) sin mezclar unidades
    # Los agotados (o precio NULL) nunca compiten
    mejores_por_unidad: Dict[str, Dict[str, Any]] = {}
    ids_mejor_pum: Dict[int, str] = {}

    for unidad in ("mL", "g", "unidad"):
        sub = df[
            (df["unidad_texto"] == unidad)
            & (df["disponibilidad"].str.lower() != "agotado")
            & (df["precio_actual"].notna())
            & (df["precio_actual"] > 0)
            & (df["precio_unitario_texto"].notna())
            & (df["precio_unitario_texto"] > 0)
        ]
        if sub.empty:
            continue
        min_pum = float(sub["precio_unitario_texto"].min())
        ganadores = sub[sub["precio_unitario_texto"] == min_pum]
        g0 = ganadores.iloc[0]
        mejores_por_unidad[unidad] = {
            "precio_unitario": min_pum,
            "comercio": g0["comercio"],
            "nombre": g0["nombre_original"],
            "anuncio_id": int(g0["anuncio_id"]),
        }
        for aid in ganadores["anuncio_id"].tolist():
            ids_mejor_pum[int(aid)] = f"🏆 Menor COP/{unidad}"

    filas_ui = []
    es_ganador_flags = []
    for _, r in df.iterrows():
        aid = int(r["anuncio_id"])
        es_agotado = str(r["disponibilidad"] or "").lower() == "agotado" or pd.isna(r["precio_actual"])
        precio_txt = "Agotado" if es_agotado else formato_cop(r["precio_actual"])
        fecha_raw = str(r["fecha_hora_consulta"] or "")
        fecha_txt = fecha_raw[:10] if fecha_raw else "N/D"
        pum_txt = (
            "Agotado"
            if es_agotado
            else formato_precio_unitario(r["precio_unitario_texto"], r["unidad_texto"])
        )
        marca_txt = str(r["marca_texto"]).title() if pd.notna(r["marca_texto"]) and str(r["marca_texto"]).strip() else "N/D"
        badge_mejor = ids_mejor_pum.get(aid, "")
        es_ganador_flags.append(bool(badge_mejor))

        filas_ui.append({
            "Pos.": int(r["posicion"]),
            "Puntaje": round(float(r["puntaje"]), 4),
            "Comercio": r["comercio"],
            "Nombre original": r["nombre_original"],
            "Marca extraída": marca_txt,
            "Presentación": _formatear_presentacion(r),
            "Último precio": precio_txt,
            "Fecha precio": fecha_txt,
            "Precio unitario": pum_txt,
            "Mejor PUM": badge_mejor,
            "Enlace": r["url"],
        })

    df_ui = pd.DataFrame(filas_ui)
    df_ui.attrs["ganadores"] = es_ganador_flags
    return df_ui, mejores_por_unidad


def _render_bloque_resultados(
    res_busq: Dict[str, Any],
    df_meta: pd.DataFrame,
    titulo_estrategia: str,
) -> None:
    st.markdown(f"#### {titulo_estrategia}")
    st.caption(f"⏱️ Tiempo de respuesta: **{res_busq['tiempo_ms']:.2f} ms** · Resultados: **{len(res_busq['resultados'])}**")

    if res_busq.get("mensaje"):
        st.warning(f"ℹ️ {res_busq['mensaje']}")
        return

    df_ui, mejores = _construir_tabla_resultados(res_busq["resultados"], df_meta)
    if df_ui.empty:
        st.info("ℹ️ Los resultados relevantes quedaron fuera de los filtros actuales del panel lateral. Intente ampliar el rango de precios o los comercios seleccionados.")
        return

    # Resumen destacado del menor precio unitario separado por unidad (sin mezclar mL con g)
    if mejores:
        cols_m = st.columns(len(mejores))
        for col, (uni, info_m) in zip(cols_m, mejores.items()):
            with col:
                st.success(
                    f"🏆 **Menor COP/{uni}:** {formato_precio_unitario(info_m['precio_unitario'], uni)}\n\n"
                    f"{info_m['comercio']} — {info_m['nombre'][:55]}"
                )

    ganadores_flags = df_ui.attrs.get("ganadores", [False] * len(df_ui))

    def _resaltar_fila(row: pd.Series):
        if ganadores_flags[row.name]:
            return ["background-color: #E8F5E9; font-weight: 600;"] * len(row)
        if row["Último precio"] == "Agotado":
            return ["color: #757575; font-style: italic;"] * len(row)
        return [""] * len(row)

    styler = df_ui.style.apply(_resaltar_fila, axis=1)

    st.dataframe(
        styler,
        column_config={
            "Pos.": st.column_config.NumberColumn("Pos.", format="%d", width="small"),
            "Puntaje": st.column_config.NumberColumn("Puntaje", format="%.4f", width="small"),
            "Enlace": st.column_config.LinkColumn("Tienda", display_text="Abrir ↗"),
        },
        width="stretch",
        hide_index=True,
    )


# =====================================================================
# INTERFAZ PRINCIPAL DE LA PÁGINA
# =====================================================================

st.title("🔍 Buscador Inteligente de Productos")
st.caption(
    "Busque por nombre, marca, fragancia o presentación sobre el catálogo de aseo del hogar "
    "(Éxito, Jumbo y Olímpica) utilizando índices dispersos precalculados."
)

# 1. Cargar modelos precalculados con @st.cache_resource
try:
    artefactos = cargar_modelos_buscador()
except FileNotFoundError:
    st.error(
        "⚠️ No se encontraron los modelos precalculados en `modelos/`. "
        "Ejecute `python construir_objetos.py` desde la carpeta `taller_4/`."
    )
    st.stop()

# 2. Filtros del sidebar del Taller 2
opciones = obtener_opciones_filtros()
filtros = render_sidebar_filtros(
    comercios_disponibles=opciones["comercios"],
    subcategorias_disponibles=opciones["subcategorias"],
    marcas_disponibles=opciones["marcas"],
    precio_min_max=opciones["precio_min_max"],
    ejecuciones_disponibles=opciones["ejecuciones"],
    key_prefix="buscador",
)

# 3. Controles de búsqueda
OPCIONES_ESTRATEGIA = {
    "Estrategia B — BM25": "bm25",
    "Estrategia A — TF-IDF palabras (coseno)": "tfidf",
    "Estrategia C — Híbrida (BM25 + caracteres + atributos)": "hibrida",
    "Lado a lado (TF-IDF vs. BM25)": "lado_a_lado",
}

col_q, col_est, col_k = st.columns([3.2, 2.2, 0.9])
with col_q:
    consulta_input = st.text_input(
        "¿Qué producto estás buscando?",
        value="",
        placeholder="Ej.: lavaplatos axion limon, detrgente liquido arial, suavizante 1 litro...",
        key="buscador_consulta_principal",
    )
with col_est:
    estrategia_label = st.selectbox(
        "Estrategia de ranking:",
        options=list(OPCIONES_ESTRATEGIA.keys()),
        index=0,
        key="buscador_estrategia",
    )
with col_k:
    top_k = st.selectbox(
        "Top K:",
        options=[5, 10, 20],
        index=1,
        key="buscador_top_k",
    )

# Si el usuario escribió texto en el filtro lateral pero dejó vacío el cuadro principal, usarlo
consulta_activa = consulta_input.strip() or (filtros.get("texto") or "").strip()

# Estado para permitir "Buscar en cambio: <texto original>"
if "buscador_omitir_correccion_para" not in st.session_state:
    st.session_state["buscador_omitir_correccion_para"] = ""

if consulta_activa != st.session_state["buscador_omitir_correccion_para"]:
    usar_correccion = True
else:
    usar_correccion = False

if not consulta_activa:
    st.info(
        "ℹ️ Escriba una consulta en el campo superior para buscar productos. "
        "Puede probar con nombres literales (*lavaplatos axion limon*), sinónimos (*jabon en polvo*), "
        "errores de digitación (*detrgente liquido arial*) o presentaciones (*suavizante 1 litro*)."
    )
    est_idx = artefactos.get("estadisticas", {})
    if est_idx:
        with st.expander("📐 Información de los índices sparse cargados en memoria", expanded=False):
            st.write(f"Documentos en alcance indexados: **{est_idx.get('n_documentos', 0):,}**".replace(",", "."))
            st.caption(est_idx.get("justificacion_parametros", ""))
            mats = est_idx.get("matrices", {})
            if mats:
                df_m = pd.DataFrame(list(mats.values()))[
                    ["nombre", "filas", "columnas", "nnz", "proporcion_no_nula_pct"]
                ]
                df_m.columns = ["Matriz", "Documentos", "Términos / N-gramas", "Entradas no nulas", "Densidad (%)"]
                st.dataframe(df_m, width="stretch", hide_index=True)
    st.stop()

# 4. Consultar metadatos filtrados desde db.py (sin SQL en la vista)
df_meta = obtener_catalogo_buscador(
    comercios=filtros["comercios"],
    subcategoria=filtros["subcategoria"],
    marca=filtros["marca"],
    precio_min=filtros["precio_min"],
    precio_max=filtros["precio_max"],
    solo_promociones=filtros["solo_promociones"],
    solo_comparables=filtros["solo_comparables"],
)

if df_meta.empty:
    st.warning("⚠️ No hay anuncios que cumplan los filtros actuales del panel lateral.")
    st.stop()

ids_permitidos = set(int(x) for x in df_meta["anuncio_id"].tolist())

# 5. Ejecutar búsqueda (previsualización de corrección ortográfica)
info_prev = texto.procesar_consulta_usuario(
    consulta_original=consulta_activa,
    vocabulario_freq=artefactos["vocabulario_freq"],
    marcas_gazetteer=artefactos["marcas_set"],
)

if info_prev["fue_corregida"]:
    col_corr, col_btn = st.columns([3.5, 1.5])
    if usar_correccion:
        with col_corr:
            st.info(f"✏️ **Se buscó:** `{info_prev['corregida']}`")
        with col_btn:
            if st.button(f"Buscar en cambio: {consulta_activa}", key="btn_buscar_original"):
                st.session_state["buscador_omitir_correccion_para"] = consulta_activa
                st.rerun()
    else:
        with col_corr:
            st.caption(f"Buscando el texto original sin corrección: `{consulta_activa}`")
        with col_btn:
            if st.button(f"Volver a: {info_prev['corregida']}", key="btn_volver_corregida"):
                st.session_state["buscador_omitir_correccion_para"] = ""
                st.rerun()

modo_est = OPCIONES_ESTRATEGIA[estrategia_label]

if modo_est == "lado_a_lado":
    res_tfidf = texto.buscar_productos(
        consulta=consulta_activa,
        artefactos=artefactos,
        estrategia="tfidf",
        top_k=top_k,
        usar_correccion=usar_correccion,
        anuncio_ids_permitidos=ids_permitidos,
    )
    res_bm25 = texto.buscar_productos(
        consulta=consulta_activa,
        artefactos=artefactos,
        estrategia="bm25",
        top_k=top_k,
        usar_correccion=usar_correccion,
        anuncio_ids_permitidos=ids_permitidos,
    )
    col_a, col_b = st.columns(2)
    with col_a:
        _render_bloque_resultados(res_tfidf, df_meta, "Estrategia A — TF-IDF palabras (coseno)")
    with col_b:
        _render_bloque_resultados(res_bm25, df_meta, "Estrategia B — BM25")
else:
    res = texto.buscar_productos(
        consulta=consulta_activa,
        artefactos=artefactos,
        estrategia=modo_est,
        top_k=top_k,
        usar_correccion=usar_correccion,
        anuncio_ids_permitidos=ids_permitidos,
    )
    if modo_est == "hibrida":
        at_q = res.get("atributos_consulta", {})
        chips = []
        if at_q.get("marca"):
            chips.append(f"Marca detectada: **{at_q['marca']}**")
        if at_q.get("contenido_total") and at_q.get("unidad"):
            chips.append(f"Presentación detectada: **{at_q['contenido_total']:g} {at_q['unidad']}**")
        if chips:
            st.caption("🎯 Bonificación híbrida activa → " + " · ".join(chips))
    _render_bloque_resultados(res, df_meta, estrategia_label)
