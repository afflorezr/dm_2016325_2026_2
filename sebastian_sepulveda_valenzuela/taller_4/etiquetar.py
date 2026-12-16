"""
etiquetar.py
============
Herramienta Streamlit SOLO LOCAL para que el usuario diligencie manualmente
los archivos de evaluación del Taller 4:
  - Pestaña 1 ("Atributos"): `referencia_atributos.csv`
  - (En Fases 5 y 7 se añadirán las pestañas "Pares" y "Consultas").

NO se incluye en la navegación pública (`app.py`).
Guarda únicamente lo que el usuario marque, en UTF-8 sin BOM y separado por comas.

Uso desde PowerShell (dentro de `taller_4/`):
    .\\.venv\\Scripts\\python.exe -m streamlit run etiquetar.py
"""

import csv
import sqlite3
from pathlib import Path
from typing import Dict, List

import pandas as pd
import streamlit as st

import texto

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "comparador_precios.sqlite"
REF_ATRIBUTOS_CSV = BASE_DIR / "referencia_atributos.csv"
PARES_REVISADOS_CSV = BASE_DIR / "pares_revisados.csv"
EVAL_CONSULTAS_CSV = BASE_DIR / "evaluacion_consultas.csv"

ATRIBUTOS_SPEC = [
    ("marca", "Marca", "marca_extraida", "marca_correcto"),
    ("contenido", "Contenido", "contenido_extraido", "contenido_correcto"),
    ("unidad", "Unidad", "unidad_extraida", "unidad_correcto"),
    ("n_unidades", "N° unidades", "n_unidades_extraido", "n_unidades_correcto"),
    ("variante", "Variante", "variante_extraida", "variante_correcto"),
]

st.set_page_config(
    page_title="Etiquetado Local — Taller 4",
    page_icon="📝",
    layout="wide",
)


@st.cache_data(ttl=300)
def cargar_urls_anuncios() -> Dict[int, str]:
    """Lee enlaces de `anuncios` (solo lectura) para facilitar la verificación manual."""
    if not DB_PATH.exists():
        return {}
    conn = sqlite3.connect(DB_PATH)
    try:
        rows = conn.execute("SELECT anuncio_id, url FROM anuncios").fetchall()
        return {int(r[0]): (r[1] or "") for r in rows}
    finally:
        conn.close()


@st.cache_data(ttl=300)
def cargar_meta_anuncios() -> Dict[int, Dict[str, str]]:
    """Lee metadatos de visualización (solo lectura) para la pestaña de Consultas."""
    if not DB_PATH.exists():
        return {}
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    try:
        rows = conn.execute("""
            SELECT a.anuncio_id, c.nombre AS comercio, a.nombre_original, a.url,
                   at.marca, at.contenido_total, at.unidad, at.n_unidades, at.variante,
                   v.precio_actual, COALESCE(v.disponibilidad, 'disponible') AS disponibilidad
            FROM anuncios a
            JOIN comercios c ON c.comercio_id = a.comercio_id
            LEFT JOIN atributos_texto at ON at.anuncio_id = a.anuncio_id
            LEFT JOIN v_ultimo_precio v ON v.anuncio_id = a.anuncio_id
        """).fetchall()
        return {int(r["anuncio_id"]): dict(r) for r in rows}
    finally:
        conn.close()


def leer_csv_utf8(ruta: Path) -> tuple[List[str], List[Dict[str, str]]]:
    with open(ruta, "r", encoding="utf-8", newline="") as f:
        reader = csv.DictReader(f)
        fieldnames = list(reader.fieldnames or [])
        rows = [dict(r) for r in reader]
    return fieldnames, rows


def guardar_csv_utf8(ruta: Path, fieldnames: List[str], rows: List[Dict[str, str]]) -> None:
    """Guarda en UTF-8 sin BOM y con coma como delimitador."""
    with open(ruta, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames, delimiter=",")
        writer.writeheader()
        writer.writerows(rows)


def _fila_completa_atributos(row: Dict[str, str]) -> bool:
    return all((row.get(col_cor) or "").strip() != "" for _, _, _, col_cor in ATRIBUTOS_SPEC)


def _valor_confirmado(valor_ext: str) -> str:
    """Si el valor extraído está vacío y el usuario confirma ✅, guarda 'NINGUNA' para distinguirlo de sin revisar."""
    v = (valor_ext or "").strip()
    return v if v != "" else "NINGUNA"


def render_tab_atributos() -> None:
    st.subheader("🏷️ Revisión de atributos extraídos (`referencia_atributos.csv`)")
    if not REF_ATRIBUTOS_CSV.exists():
        st.error("No se encontró `referencia_atributos.csv`. Genéralo primero con `texto.generar_referencia_atributos_csv()`.")
        return

    fieldnames, rows = leer_csv_utf8(REF_ATRIBUTOS_CSV)
    if not rows:
        st.warning("`referencia_atributos.csv` está vacío.")
        return

    urls = cargar_urls_anuncios()
    total_filas = len(rows)
    completas = sum(1 for r in rows if _fila_completa_atributos(r))
    celdas_tot = total_filas * len(ATRIBUTOS_SPEC)
    celdas_ok = sum(
        1
        for r in rows
        for _, _, _, col_cor in ATRIBUTOS_SPEC
        if (r.get(col_cor) or "").strip() != ""
    )

    c1, c2, c3 = st.columns(3)
    c1.metric("Filas revisadas completas", f"{completas} / {total_filas}")
    c2.metric("Atributos etiquetados", f"{celdas_ok} / {celdas_tot}")
    c3.metric("Avance total", f"{100.0 * celdas_ok / max(1, celdas_tot):.1f} %")
    st.progress(celdas_ok / max(1, celdas_tot))

    # Filtro de navegación
    col_f1, col_f2 = st.columns([2, 3])
    with col_f1:
        filtro = st.radio(
            "Mostrar filas:",
            ["Solo pendientes", "Todas", "Solo completas"],
            horizontal=True,
            key="atr_filtro_vista",
        )

    indices_filtrados = [
        i for i, r in enumerate(rows)
        if filtro == "Todas"
        or (filtro == "Solo pendientes" and not _fila_completa_atributos(r))
        or (filtro == "Solo completas" and _fila_completa_atributos(r))
    ]

    if not indices_filtrados:
        st.success("🎉 ¡Todas las filas de este filtro ya están etiquetadas!")
    else:
        if "atr_pos_lista" not in st.session_state:
            st.session_state["atr_pos_lista"] = 0
        if st.session_state["atr_pos_lista"] >= len(indices_filtrados):
            st.session_state["atr_pos_lista"] = 0

        with col_f2:
            nav_c1, nav_c2, nav_c3 = st.columns([1, 2, 1])
            with nav_c1:
                if st.button("⬅️ Anterior", width="stretch", key="atr_prev"):
                    st.session_state["atr_pos_lista"] = max(0, st.session_state["atr_pos_lista"] - 1)
                    st.rerun()
            with nav_c2:
                pos_sel = st.selectbox(
                    "Ir a fila:",
                    options=list(range(len(indices_filtrados))),
                    index=st.session_state["atr_pos_lista"],
                    format_func=lambda k: (
                        f"#{rows[indices_filtrados[k]]['anuncio_id']} — "
                        f"[{rows[indices_filtrados[k]]['comercio']}] "
                        f"{rows[indices_filtrados[k]]['nombre_original'][:45]}"
                    ),
                    key="atr_sel_fila",
                    label_visibility="collapsed",
                )
                if pos_sel != st.session_state["atr_pos_lista"]:
                    st.session_state["atr_pos_lista"] = pos_sel
                    st.rerun()
            with nav_c3:
                if st.button("Siguiente ➡️", width="stretch", key="atr_next"):
                    st.session_state["atr_pos_lista"] = min(
                        len(indices_filtrados) - 1,
                        st.session_state["atr_pos_lista"] + 1,
                    )
                    st.rerun()

        idx = indices_filtrados[st.session_state["atr_pos_lista"]]
        row = rows[idx]
        aid = int(row["anuncio_id"])
        url = urls.get(aid, "")
        etiqueta_comp = "Comparable 8" if row.get("es_comparable_8") == "1" else "Muestra no comparable"

        st.divider()
        st.markdown(f"### Anuncio `#{aid}` · **{row['comercio']}** · `{etiqueta_comp}`")
        st.markdown(f"**Nombre original:** {row['nombre_original']}")
        info_cols = st.columns([2, 2, 2])
        info_cols[0].caption(f"Marca original en catálogo: `{row.get('marca_original') or '(vacía)'}`")
        info_cols[1].caption(f"Contenido total extraído: `{row.get('contenido_total_extraido') or '(vacío)'}`")
        if url:
            info_cols[2].markdown(f"[🔗 Abrir producto en {row['comercio']} ↗]({url})")
        else:
            info_cols[2].caption("Sin URL registrada")

        # Acciones rápidas sobre toda la fila
        col_all_ok, col_clr, _ = st.columns([1.8, 1.4, 3])
        with col_all_ok:
            if st.button("✅ Marcar los 5 atributos como correctos", type="primary", key=f"atr_all_ok_{aid}"):
                for _, _, col_ext, col_cor in ATRIBUTOS_SPEC:
                    row[col_cor] = _valor_confirmado(row.get(col_ext, ""))
                guardar_csv_utf8(REF_ATRIBUTOS_CSV, fieldnames, rows)
                if st.session_state["atr_pos_lista"] < len(indices_filtrados) - 1 and filtro == "Todas":
                    st.session_state["atr_pos_lista"] += 1
                st.rerun()
        with col_clr:
            if st.button("🔄 Limpiar esta fila", key=f"atr_clr_{aid}"):
                for _, _, _, col_cor in ATRIBUTOS_SPEC:
                    row[col_cor] = ""
                guardar_csv_utf8(REF_ATRIBUTOS_CSV, fieldnames, rows)
                st.rerun()

        st.markdown("---")
        # Controles por atributo (✅ / ❌ + valor corregido)
        for clave, titulo, col_ext, col_cor in ATRIBUTOS_SPEC:
            val_ext = (row.get(col_ext) or "").strip()
            val_cor = (row.get(col_cor) or "").strip()
            estado_badge = "⏳ Pendiente" if val_cor == "" else f"💾 Guardado: `{val_cor}`"

            c_lbl, c_ext, c_ok, c_in, c_bad = st.columns([1.1, 1.6, 0.9, 1.8, 1.1])
            with c_lbl:
                st.markdown(f"**{titulo}**")
                st.caption(estado_badge)
            with c_ext:
                st.code(val_ext if val_ext != "" else "(vacío)", language=None)
            with c_ok:
                if st.button("✅ Correcto", key=f"ok_{aid}_{clave}", width="stretch"):
                    row[col_cor] = _valor_confirmado(val_ext)
                    guardar_csv_utf8(REF_ATRIBUTOS_CSV, fieldnames, rows)
                    st.rerun()
            with c_in:
                nuevo_val = st.text_input(
                    f"Valor correcto ({titulo})",
                    value=val_cor,
                    placeholder="Escribe el valor real (o NINGUNA)",
                    key=f"inp_{aid}_{clave}",
                    label_visibility="collapsed",
                )
            with c_bad:
                if st.button("❌ Guardar", key=f"bad_{aid}_{clave}", width="stretch"):
                    if nuevo_val.strip() == "":
                        st.warning(f"Escribe el valor correcto para {titulo} antes de pulsar ❌ Guardar.")
                    else:
                        row[col_cor] = nuevo_val.strip()
                        guardar_csv_utf8(REF_ATRIBUTOS_CSV, fieldnames, rows)
                        st.rerun()

    # Vista previa de exactitud acumulada (solo sobre filas diligenciadas)
    with st.expander("📊 Exactitud parcial acumulada (solo atributos ya marcados)", expanded=False):
        metricas, errores = texto.evaluar_referencia_atributos(REF_ATRIBUTOS_CSV)
        st.dataframe(pd.DataFrame(metricas), width="stretch", hide_index=True)
        if errores:
            st.markdown("**Errores frecuentes detectados hasta ahora:**")
            st.dataframe(pd.DataFrame(errores), width="stretch", hide_index=True)


def render_tab_pares() -> None:
    st.subheader("🔗 Revisión manual de pares propuestos (`pares_revisados.csv`)")
    if not PARES_REVISADOS_CSV.exists():
        st.info("Todavía no se ha generado `pares_revisados.csv`.")
        return

    fieldnames, rows = leer_csv_utf8(PARES_REVISADOS_CSV)
    if not rows:
        st.warning("`pares_revisados.csv` está vacío.")
        return

    total = len(rows)
    revisados = sum(1 for r in rows if (r.get("correcto") or "").strip() != "")
    n_si = sum(1 for r in rows if (r.get("correcto") or "").strip().lower() in {"1", "si", "true"})
    n_no = sum(1 for r in rows if (r.get("correcto") or "").strip().lower() in {"0", "no", "false"})

    c1, c2, c3, c4 = st.columns(4)
    c1.metric("Pares revisados", f"{revisados} / {total}")
    c2.metric("Validados (✅)", f"{n_si}")
    c3.metric("Rechazados (❌)", f"{n_no}")
    c4.metric("Avance", f"{100.0 * revisados / max(1, total):.1f} %")
    st.progress(revisados / max(1, total))

    col_f1, col_f2 = st.columns([2, 3])
    with col_f1:
        filtro = st.radio(
            "Mostrar pares:",
            ["Solo pendientes", "Todos", "Ya revisados"],
            horizontal=True,
            key="par_filtro_vista",
        )

    indices = [
        i for i, r in enumerate(rows)
        if filtro == "Todos"
        or (filtro == "Solo pendientes" and (r.get("correcto") or "").strip() == "")
        or (filtro == "Ya revisados" and (r.get("correcto") or "").strip() != "")
    ]

    if not indices:
        st.success("🎉 ¡Todos los pares de este filtro ya están revisados!")
    else:
        if "par_pos_lista" not in st.session_state:
            st.session_state["par_pos_lista"] = 0
        if st.session_state["par_pos_lista"] >= len(indices):
            st.session_state["par_pos_lista"] = 0

        with col_f2:
            n1, n2, n3 = st.columns([1, 2, 1])
            with n1:
                if st.button("⬅️ Anterior", width="stretch", key="par_prev"):
                    st.session_state["par_pos_lista"] = max(0, st.session_state["par_pos_lista"] - 1)
                    st.rerun()
            with n2:
                pos_sel = st.selectbox(
                    "Ir a par:",
                    options=list(range(len(indices))),
                    index=st.session_state["par_pos_lista"],
                    format_func=lambda k: (
                        f"Par #{rows[indices[k]]['par_id']} ({rows[indices[k]]['grupo_muestra']}, "
                        f"sim={rows[indices[k]]['puntaje']})"
                    ),
                    key="par_sel",
                    label_visibility="collapsed",
                )
                if pos_sel != st.session_state["par_pos_lista"]:
                    st.session_state["par_pos_lista"] = pos_sel
                    st.rerun()
            with n3:
                if st.button("Siguiente ➡️", width="stretch", key="par_next"):
                    st.session_state["par_pos_lista"] = min(len(indices) - 1, st.session_state["par_pos_lista"] + 1)
                    st.rerun()

        idx = indices[st.session_state["par_pos_lista"]]
        r = rows[idx]
        pid = r["par_id"]
        estado_act = (r.get("correcto") or "").strip()

        st.divider()
        st.markdown(
            f"### Par `#{pid}` · Grupo: `{r['grupo_muestra']}` · "
            f"Puntaje: **`{r['puntaje']}`** · ¿Mismo EAN?: `{r['coincide_ean']}` · "
            f"Marca actual: `{estado_act or 'pendiente'}`"
        )

        col_a, col_b = st.columns(2)
        with col_a:
            st.markdown(f"#### 🏪 {r['comercio_a']} (`#{r['anuncio_a']}`)")
            st.markdown(f"**{r['nombre_a']}**")
            st.write(f"- Marca: `{r['marca_a'] or 'N/D'}`")
            st.write(f"- Presentación: `{r['presentacion_a'] or 'N/D'}`")
            st.write(f"- Variante: `{r['variante_a'] or 'N/D'}`")
            st.write(f"- Precio: **{r['precio_a']}**")
            if r.get("url_a"):
                st.markdown(f"[🔗 Abrir en {r['comercio_a']} ↗]({r['url_a']})")

        with col_b:
            st.markdown(f"#### 🏪 {r['comercio_b']} (`#{r['anuncio_b']}`)")
            st.markdown(f"**{r['nombre_b']}**")
            st.write(f"- Marca: `{r['marca_b'] or 'N/D'}`")
            st.write(f"- Presentación: `{r['presentacion_b'] or 'N/D'}`")
            st.write(f"- Variante: `{r['variante_b'] or 'N/D'}`")
            st.write(f"- Precio: **{r['precio_b']}**")
            if r.get("url_b"):
                st.markdown(f"[🔗 Abrir en {r['comercio_b']} ↗]({r['url_b']})")

        st.markdown("---")
        b1, b2, b3 = st.columns([1.5, 1.5, 1.2])
        with b1:
            if st.button("✅ Sí son el mismo producto", type="primary", width="stretch", key=f"par_ok_{pid}"):
                r["correcto"] = "1"
                guardar_csv_utf8(PARES_REVISADOS_CSV, fieldnames, rows)
                if filtro == "Todos" and st.session_state["par_pos_lista"] < len(indices) - 1:
                    st.session_state["par_pos_lista"] += 1
                st.rerun()
        with b2:
            if st.button("❌ No son el mismo producto", width="stretch", key=f"par_no_{pid}"):
                r["correcto"] = "0"
                guardar_csv_utf8(PARES_REVISADOS_CSV, fieldnames, rows)
                if filtro == "Todos" and st.session_state["par_pos_lista"] < len(indices) - 1:
                    st.session_state["par_pos_lista"] += 1
                st.rerun()
        with b3:
            if st.button("🔄 Limpiar marca", width="stretch", key=f"par_clr_{pid}"):
                r["correcto"] = ""
                guardar_csv_utf8(PARES_REVISADOS_CSV, fieldnames, rows)
                st.rerun()

    st.caption(
        "Cuando termines de revisar pares, ejecuta `python construir_objetos.py` (o pulsa el botón abajo) "
        "para aplicar tus estados `validada`/`rechazada` en la tabla `emparejamientos_auto`."
    )
    if st.button("💾 Sincronizar revisiones con la base de datos (`emparejamientos_auto`)", key="btn_sync_pares"):
        res_sync = texto.aplicar_revisiones_pares_csv(db_path=DB_PATH, ruta_csv=PARES_REVISADOS_CSV)
        st.success(
            f"Sincronizado: {res_sync['validadas']} validadas, "
            f"{res_sync['rechazadas']} rechazadas, {res_sync['pendientes']} pendientes."
        )


def render_tab_consultas() -> None:
    st.subheader("🔍 Evaluación manual de consultas (`evaluacion_consultas.csv`)")
    if not EVAL_CONSULTAS_CSV.exists():
        st.info("Todavía no se ha generado `evaluacion_consultas.csv`.")
        return

    fieldnames, rows = leer_csv_utf8(EVAL_CONSULTAS_CSV)
    if not rows:
        st.warning("`evaluacion_consultas.csv` está vacío.")
        return

    meta = cargar_meta_anuncios()

    # Agrupar pares únicos (consulta, anuncio_id) para juzgar cada producto por consulta una sola vez
    pares_unicos = []
    mapa_filas: Dict[tuple, List[int]] = {}
    for i, r in enumerate(rows):
        clave = (r["consulta"], int(r["anuncio_id"]))
        if clave not in mapa_filas:
            mapa_filas[clave] = []
            pares_unicos.append(clave)
        mapa_filas[clave].append(i)

    def _marca_par(clave: tuple) -> str:
        vals = {(rows[i].get("relevante") or "").strip() for i in mapa_filas[clave]}
        vals.discard("")
        return next(iter(vals)) if len(vals) == 1 else ""

    total_unicos = len(pares_unicos)
    revisados_unicos = sum(1 for c in pares_unicos if _marca_par(c) != "")
    filas_marcadas = sum(1 for r in rows if (r.get("relevante") or "").strip() != "")

    c1, c2, c3 = st.columns(3)
    c1.metric("Pares únicos (consulta, anuncio)", f"{revisados_unicos} / {total_unicos}")
    c2.metric("Filas etiquetadas en CSV", f"{filas_marcadas} / {len(rows)}")
    c3.metric("Avance", f"{100.0 * revisados_unicos / max(1, total_unicos):.1f} %")
    st.progress(revisados_unicos / max(1, total_unicos))

    col_f1, col_f2 = st.columns([2, 3])
    with col_f1:
        filtro = st.radio(
            "Mostrar pares:",
            ["Solo pendientes", "Todos", "Ya revisados"],
            horizontal=True,
            key="cons_filtro_vista",
        )

    pares_filtrados = [
        c for c in pares_unicos
        if filtro == "Todos"
        or (filtro == "Solo pendientes" and _marca_par(c) == "")
        or (filtro == "Ya revisados" and _marca_par(c) != "")
    ]

    if not pares_filtrados:
        st.success("🎉 ¡Todos los resultados de este filtro ya están etiquetados!")
    else:
        if "cons_pos_lista" not in st.session_state:
            st.session_state["cons_pos_lista"] = 0
        if st.session_state["cons_pos_lista"] >= len(pares_filtrados):
            st.session_state["cons_pos_lista"] = 0

        with col_f2:
            n1, n2, n3 = st.columns([1, 2, 1])
            with n1:
                if st.button("⬅️ Anterior", width="stretch", key="cons_prev"):
                    st.session_state["cons_pos_lista"] = max(0, st.session_state["cons_pos_lista"] - 1)
                    st.rerun()
            with n2:
                pos_sel = st.selectbox(
                    "Ir a resultado:",
                    options=list(range(len(pares_filtrados))),
                    index=st.session_state["cons_pos_lista"],
                    format_func=lambda k: (
                        f"«{pares_filtrados[k][0]}» — #{pares_filtrados[k][1]} "
                        f"({meta.get(pares_filtrados[k][1], {}).get('comercio', '')})"
                    ),
                    key="cons_sel",
                    label_visibility="collapsed",
                )
                if pos_sel != st.session_state["cons_pos_lista"]:
                    st.session_state["cons_pos_lista"] = pos_sel
                    st.rerun()
            with n3:
                if st.button("Siguiente ➡️", width="stretch", key="cons_next"):
                    st.session_state["cons_pos_lista"] = min(len(pares_filtrados) - 1, st.session_state["cons_pos_lista"] + 1)
                    st.rerun()

        clave_act = pares_filtrados[st.session_state["cons_pos_lista"]]
        consulta_act, aid_act = clave_act
        m = meta.get(aid_act, {})
        estado_act = _marca_par(clave_act)
        apariciones = [
            f"{rows[i]['estrategia']} (#{rows[i]['posicion']})"
            for i in mapa_filas[clave_act]
        ]

        st.divider()
        st.markdown(f"### Consulta: **`{consulta_act}`**")
        st.caption(f"Aparece en: {', '.join(apariciones)} · Marca actual: `{estado_act or 'pendiente'}`")

        with st.container(border=True):
            st.markdown(f"#### [{m.get('comercio', 'N/D')}] {m.get('nombre_original', f'Anuncio #{aid_act}')}")
            ct, uni, nu = m.get("contenido_total"), m.get("unidad"), m.get("n_unidades")
            pres = f"{float(ct):g} {uni}" if ct is not None and uni else "N/D"
            es_ag = str(m.get("disponibilidad") or "").lower() == "agotado" or m.get("precio_actual") is None
            precio_s = "Agotado" if es_ag else f"$ {int(round(float(m['precio_actual']))):,}".replace(",", ".")
            st.write(
                f"- **Marca extraída:** `{m.get('marca') or 'N/D'}` · "
                f"**Presentación:** `{pres}` (x{nu or 1}) · "
                f"**Variante:** `{m.get('variante') or 'N/D'}` · "
                f"**Precio:** **{precio_s}**"
            )
            if m.get("url"):
                st.markdown(f"[🔗 Abrir producto en {m.get('comercio', 'tienda')} ↗]({m['url']})")

        b1, b2, b3 = st.columns([1.5, 1.5, 1.2])
        with b1:
            if st.button("✅ Relevante (1)", type="primary", width="stretch", key=f"cons_ok_{aid_act}_{consulta_act}"):
                for i in mapa_filas[clave_act]:
                    rows[i]["relevante"] = "1"
                guardar_csv_utf8(EVAL_CONSULTAS_CSV, fieldnames, rows)
                if filtro == "Todos" and st.session_state["cons_pos_lista"] < len(pares_filtrados) - 1:
                    st.session_state["cons_pos_lista"] += 1
                st.rerun()
        with b2:
            if st.button("❌ Irrelevante (0)", width="stretch", key=f"cons_no_{aid_act}_{consulta_act}"):
                for i in mapa_filas[clave_act]:
                    rows[i]["relevante"] = "0"
                guardar_csv_utf8(EVAL_CONSULTAS_CSV, fieldnames, rows)
                if filtro == "Todos" and st.session_state["cons_pos_lista"] < len(pares_filtrados) - 1:
                    st.session_state["cons_pos_lista"] += 1
                st.rerun()
        with b3:
            if st.button("🔄 Limpiar marca", width="stretch", key=f"cons_clr_{aid_act}_{consulta_act}"):
                for i in mapa_filas[clave_act]:
                    rows[i]["relevante"] = ""
                guardar_csv_utf8(EVAL_CONSULTAS_CSV, fieldnames, rows)
                st.rerun()

    with st.expander("📊 Métricas parciales acumuladas (Precision@5, MRR@5, nDCG@5)", expanded=False):
        met = texto.evaluar_consultas_metricas(EVAL_CONSULTAS_CSV)
        if met["resumen_estrategia"]:
            st.dataframe(pd.DataFrame(met["resumen_estrategia"]), width="stretch", hide_index=True)
            st.dataframe(pd.DataFrame(met["detalle_consulta"]), width="stretch", hide_index=True)
        else:
            st.info("Aún no hay etiquetas diligenciadas en `evaluacion_consultas.csv`.")


st.title("📝 Herramienta Local de Etiquetado — Taller 4")
st.caption("Aplicación exclusivamente local. Guarda únicamente tus marcas en los CSV de evaluación (UTF-8 sin BOM, coma).")

tab_atr, tab_par, tab_con = st.tabs(["🏷️ Atributos", "🔗 Pares", "🔍 Consultas"])
with tab_atr:
    render_tab_atributos()
with tab_par:
    render_tab_pares()
with tab_con:
    render_tab_consultas()
