"""
paginas/emparejamiento.py
=========================
Página de Emparejamiento Automático de Productos entre Comercios (Taller 4 - Fase 5).
Permite elegir cualquier anuncio con equivalentes propuestos o validados y comparar
sus pares en los otros comercios con puntaje de similitud, último precio, precio
unitario (COP/mL, COP/g o COP/unidad), estado (`propuesta`/`validada`/`rechazada`)
y enlace clicable.
"""

import pandas as pd
import streamlit as st

from db import (
    obtener_anuncios_con_emparejamiento,
    obtener_equivalentes_de_anuncio,
    obtener_opciones_filtros,
    obtener_resumen_emparejamientos,
)
from ui_comun import (
    aplicar_estilos_comercio,
    formato_cop,
    formato_precio_unitario,
)

aplicar_estilos_comercio()

st.title("🔗 Emparejamiento Automático entre Comercios")
st.caption(
    "Equivalentes propuestos automáticamente a partir de similitud textual (`char_wb` 3–5 sobre "
    "`texto_corto`) y reglas duras de marca, contenido (±2 %), unidad, unidades por paquete y variante, "
    "sin usar EAN ni SKU como entrada."
)

# 1. KPIs globales de emparejamiento
resumen = obtener_resumen_emparejamientos()
if resumen["total_pares"] == 0:
    st.warning(
        "⚠️ La tabla `emparejamientos_auto` no tiene registros todavía. "
        "Ejecute `python construir_objetos.py` desde la carpeta `taller_4/`."
    )
    st.stop()

k1, k2, k3, k4 = st.columns(4)
k1.metric("Pares en tabla", f"{resumen['total_pares']:,}".replace(",", "."))
k2.metric(
    "Productos en 3 comercios",
    f"{resumen['productos_en_3_comercios']}",
    delta=f"+{resumen['nuevos_en_3_comercios']} nuevos (fuera de los 8)",
)
k3.metric(
    "Productos en ≥ 2 comercios",
    f"{resumen['productos_en_al_menos_2']}",
    delta=f"+{resumen['nuevos_en_al_menos_2']} nuevos",
)
n_val = resumen["por_estado"].get("validada", 0)
n_rec = resumen["por_estado"].get("rechazada", 0)
k4.metric("Pares revisados", f"{n_val + n_rec}", delta=f"{n_val} validados · {n_rec} rechazados")

st.divider()

# 2. Filtros para elegir el anuncio
opciones = obtener_opciones_filtros()
col_f1, col_f2, col_f3 = st.columns([2.2, 1.8, 2.0])
with col_f1:
    filtro_texto = st.text_input(
        "Filtrar anuncio por nombre o marca:",
        value="",
        placeholder="Ej.: axion, ariel, fabuloso, vanish...",
        key="emp_filtro_texto",
    ).strip()
with col_f2:
    comercios_sel = st.multiselect(
        "Comercio del anuncio base:",
        options=opciones["comercios"],
        default=opciones["comercios"],
        key="emp_comercios",
    )
with col_f3:
    estados_sel = st.multiselect(
        "Incluir estados de emparejamiento:",
        options=["propuesta", "validada", "rechazada"],
        default=["propuesta", "validada"],
        key="emp_estados",
    )

if not comercios_sel or not estados_sel:
    st.info("ℹ️ Seleccione al menos un comercio y un estado para explorar equivalentes.")
    st.stop()

df_anuncios = obtener_anuncios_con_emparejamiento(
    comercios=comercios_sel,
    estados=estados_sel,
    texto_filtro=filtro_texto,
)

if df_anuncios.empty:
    st.info("ℹ️ No se encontraron anuncios emparejados con ese filtro.")
    st.stop()

st.markdown(f"**Anuncios con equivalentes encontrados:** `{len(df_anuncios):,}`".replace(",", "."))

# Selector del anuncio
opciones_ids = df_anuncios["anuncio_id"].tolist()
etiquetas = {}
for _, r in df_anuncios.iterrows():
    aid = int(r["anuncio_id"])
    ct = r["contenido_total_texto"]
    uni = r["unidad_texto"] or ""
    pres = f"{ct:g} {uni}" if pd.notna(ct) and uni else "N/D"
    etiquetas[aid] = (
        f"[{r['comercio']}] {r['nombre_original']} — {pres} "
        f"({int(r['n_equivalentes'])} equiv., máx sim={r['mejor_puntaje']:.2f})"
    )

anuncio_sel_id = st.selectbox(
    "Seleccione un anuncio para ver sus equivalentes en los otros comercios:",
    options=opciones_ids,
    index=0,
    format_func=lambda aid: etiquetas[aid],
    key="emp_anuncio_sel",
)

base, df_eq = obtener_equivalentes_de_anuncio(int(anuncio_sel_id))
if base is None:
    st.warning("No se pudo cargar el anuncio seleccionado.")
    st.stop()

# Filtrar equivalentes según estados seleccionados
if not df_eq.empty:
    df_eq = df_eq[df_eq["estado"].isin(estados_sel)].copy()

# 3. Tarjeta del anuncio base
st.subheader("📌 Anuncio seleccionado")
es_agot_base = str(base["disponibilidad"] or "").lower() == "agotado" or pd.isna(base["precio_actual"])
precio_base_txt = "Agotado" if es_agot_base else formato_cop(base["precio_actual"])
pum_base_txt = (
    "Agotado"
    if es_agot_base
    else formato_precio_unitario(base["precio_unitario_texto"], base["unidad_texto"])
)
pres_base = (
    f"{float(base['contenido_total_texto']):g} {base['unidad_texto']}"
    if pd.notna(base["contenido_total_texto"]) and base["unidad_texto"]
    else "N/D"
)

with st.container(border=True):
    b1, b2, b3, b4 = st.columns([3.0, 1.4, 1.4, 1.2])
    with b1:
        st.markdown(f"**{base['nombre_original']}**")
        st.caption(
            f"Comercio: **{base['comercio']}** · Marca extraída: `{(base['marca_texto'] or 'N/D')}` · "
            f"Presentación: `{pres_base}` · Variante: `{(base['variante_texto'] or 'N/D')}`"
        )
    with b2:
        st.metric("Último precio", precio_base_txt)
    with b3:
        st.metric("Precio unitario", pum_base_txt)
    with b4:
        if base.get("url"):
            st.markdown(f"[🔗 Ver en {base['comercio']} ↗]({base['url']})")

# 4. Tabla de equivalentes en los otros comercios
st.subheader("🔄 Equivalentes encontrados en otros comercios")
if df_eq.empty:
    st.info("ℹ️ Este anuncio no tiene equivalentes en los estados seleccionados.")
else:
    # Comparativo de menor precio unitario entre anuncio base + equivalentes disponibles (misma unidad)
    candidatos_pum = []
    if not es_agot_base and base["precio_unitario_texto"] is not None:
        candidatos_pum.append((base["comercio"], base["precio_unitario_texto"], base["unidad_texto"]))
    for _, r in df_eq.iterrows():
        es_ag = str(r["disponibilidad"] or "").lower() == "agotado" or pd.isna(r["precio_actual"])
        if not es_ag and pd.notna(r["precio_unitario_texto"]) and r["estado"] != "rechazada":
            candidatos_pum.append((r["comercio"], float(r["precio_unitario_texto"]), r["unidad_texto"]))

    if len(candidatos_pum) >= 2:
        mejor_com, mejor_pum, uni_ref = min(candidatos_pum, key=lambda x: x[1])
        peor_pum = max(x[1] for x in candidatos_pum)
        ahorro_pct = ((peor_pum - mejor_pum) / peor_pum * 100.0) if peor_pum > 0 else 0.0
        st.success(
            f"🏆 Menor precio unitario disponible en **{mejor_com}**: "
            f"**{formato_precio_unitario(mejor_pum, uni_ref)}** "
            f"(ahorro de {ahorro_pct:.1f} % frente al comercio más costoso)."
        )

    BADGE_ESTADO = {
        "validada": "✅ Validada",
        "propuesta": "🟡 Propuesta",
        "rechazada": "❌ Rechazada",
    }

    filas_ui = []
    for _, r in df_eq.iterrows():
        es_ag = str(r["disponibilidad"] or "").lower() == "agotado" or pd.isna(r["precio_actual"])
        pres_eq = (
            f"{float(r['contenido_total_texto']):g} {r['unidad_texto']}"
            if pd.notna(r["contenido_total_texto"]) and r["unidad_texto"]
            else "N/D"
        )
        filas_ui.append({
            "Comercio": r["comercio"],
            "Nombre original": r["nombre_original"],
            "Marca": (r["marca_texto"] or "N/D").title(),
            "Presentación": pres_eq,
            "Variante": r["variante_texto"] or "N/D",
            "Puntaje": round(float(r["puntaje"]), 4),
            "Último precio": "Agotado" if es_ag else formato_cop(r["precio_actual"]),
            "Precio unitario": "Agotado" if es_ag else formato_precio_unitario(r["precio_unitario_texto"], r["unidad_texto"]),
            "Estado": BADGE_ESTADO.get(r["estado"], r["estado"]),
            "Fuente validación": r.get("fuente_validacion") or "—",
            "Enlace": r["url"],
        })

    st.dataframe(
        pd.DataFrame(filas_ui),
        column_config={
            "Puntaje": st.column_config.NumberColumn("Puntaje", format="%.4f", width="small"),
            "Enlace": st.column_config.LinkColumn("Tienda", display_text="Abrir ↗"),
        },
        width="stretch",
        hide_index=True,
    )
