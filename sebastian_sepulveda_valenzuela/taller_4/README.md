# Comparador de Precios y Minería de Texto — Cuidado y Limpieza del Hogar (Taller 4)

**Asignatura:** Minería de Datos (Código: 2016325) — Semestre 2026-2  
**Institución:** Universidad Nacional de Colombia — Sede Bogotá  
**Estudiante:** Sebastián Sepúlveda Valenzuela  
**Enlace a la Aplicación Publicada:** [https://comparador-taller4-sebastian.streamlit.app/](https://comparador-taller4-sebastian.streamlit.app/)  

---

## 1. Descripción del Proyecto

Este proyecto corresponde a la entrega del **Taller 4 de Minería de Datos**, construido sobre la plataforma analítica multipágina del Taller 2 (**Streamlit + SQLite**) para la categoría **Cuidado y limpieza del hogar** en **Almacenes Éxito, Tiendas Jumbo y Supertiendas Olímpica**.

Sobre los **6.919 anuncios** originales (sin modificar `anuncios` ni las tablas históricas del Taller 2), el proyecto incorpora un pipeline completo y reproducible de **minería de texto (NLP)** centralizado en `texto.py`:
1. **Limpieza, control anti-fuga y normalización** (`documentos_texto`): lista blanca explícita de ficha técnica (36 claves), eliminación empírica de plantillas comerciales, expansión de abreviaturas y unificación empírica de 34 compuestos (`limpia pisos` → `limpiapisos`, `quita manchas` → `quitamanchas`, etc.).
2. **Extracción de atributos con reglas y gazetteer** (`atributos_texto`): marcas unificadas con `rapidfuzz` (umbral `90,0`), contenido normalizado (`mL`, `g`, `unidad`), packs, respaldo desde ficha (`regla_usada = 'ficha'`, sin campos PUM) y variantes.
3. **Corrección ortográfica de consultas y sinónimos del dominio:** distancia de Levenshtein (`≤1`/`≤2`) preservando marcas y medidas, más expansión controlada de sinónimos con botón *"Buscar en cambio"*.
4. **Buscador inteligente con índices sparse por campos** (`paginas/buscador.py`): TF-IDF palabras (1–2 gramas) por campos, BM25 manual con `scipy.sparse` por campos (`b=0,40` corto / `b=0,50` descripción) y estrategia híbrida, cargados con `@st.cache_resource` (cero reentrenamiento por consulta).
5. **Emparejamiento automático entre comercios** (`emparejamientos_auto`, `paginas/emparejamiento.py` y extensión de `paginas/canasta.py`): bloqueo top-30 por similitud de caracteres (`char_wb` 3–5) + reglas duras de marca, contenido (±2 %), unidad, `n_unidades` y variante, sin usar EAN ni SKU como entrada.
6. **Descubrimiento de temas mediante clustering jerárquico de 2 niveles** (`temas_anuncio`, `paginas/temas.py`): LSA (`TruncatedSVD` 120 componentes + normalización L2) + K-means en Nivel 1 (`k = 13`) y Nivel 2 (`k_sub = 5` en grupos >1.000 anuncios), logrando 21 familias interpretables.

> **Control estricto anti-fuga:** ni el buscador, ni el extractor de atributos, ni el emparejamiento ni el clustering leen `ean`, `sku`, `product_id_comercio`, `producto_id`, `comparable`, `productos`, `comparables_8` ni columnas derivadas del Taller 2. Esos campos se usan exclusivamente para evaluación.

---

## 2. Requisitos del Sistema y Comandos en PowerShell (Windows)

### 2.1. Requisitos Previos
* **Python 3.11** (versión fijada en `.python-version` para Streamlit Community Cloud).
* Git instalado.

### 2.2. Instalación y Ejecución Local (PowerShell)

1. **Ubicarse en la carpeta del proyecto:**
   ```powershell
   cd sebastian_sepulveda_valenzuela\taller_4
   ```

2. **Crear el entorno virtual e instalar dependencias fijadas (`==`, UTF-8 sin BOM):**
   ```powershell
   py -3.11 -m venv .venv
   .\.venv\Scripts\python.exe -m pip install -r requirements.txt
   ```
   *(Si tu política de ejecución permite scripts, también puedes activar con `.\.venv\Scripts\Activate.ps1`.)*

3. **Reconstruir tablas derivadas de NLP y modelos sparse en `modelos/`:**
   ```powershell
   .\.venv\Scripts\python.exe construir_objetos.py
   ```
   *Reconstruye de forma idempotente `documentos_texto`, `atributos_texto`, los índices sparse en `modelos/`, `emparejamientos_auto` (aplicando revisiones manuales de `pares_revisados.csv` si existen) y `temas_anuncio`. Nunca sobrescribe etiquetas diligenciadas en los CSV.*

4. **Ejecutar la aplicación web Streamlit:**
   ```powershell
   .\.venv\Scripts\python.exe -m streamlit run app.py
   ```
   *Se abrirá en `http://localhost:8501` con las 9 páginas (6 del Taller 2 + Buscador, Emparejamiento y Temas).*

5. **Ejecutar la suite completa de pruebas automatizadas (Taller 2 + Taller 4):**
   ```powershell
   .\.venv\Scripts\python.exe -m pytest tests -q
   ```
   *Ejecuta las **29 pruebas unitarias** (22 del Taller 2 + 7 de `tests/test_texto.py` sobre datos de juguete).*

6. **Exportar el notebook reproducible a HTML:**
   ```powershell
   .\.venv\Scripts\python.exe -m nbconvert --to html --execute taller_4.ipynb
   ```

---

## 3. Cómo se Actualizan los Modelos y las Tablas de NLP

Existen dos mecanismos equivalentes para mantener sincronizados los modelos con nuevas capturas de precios:
1. **Desde la interfaz web (`paginas/actualizar.py`):** al finalizar una actualización exitosa (en línea o en modo sin conexión desde `raw/`), la aplicación invoca automáticamente `construir_objetos.reconstruir(DB_PATH)` y limpia tanto `st.cache_data` como `st.cache_resource` para recargar los nuevos índices sin reiniciar el servidor.
2. **Desde consola (PowerShell):** ejecutando `.\.venv\Scripts\python.exe construir_objetos.py`, que reconstruye todas las tablas derivadas y persiste los archivos `.npz`/`.joblib` (<5 MB en total) en `modelos/`.

> **Persistencia en Streamlit Community Cloud:** el almacenamiento en la nube es efímero, por lo que `comparador_precios.sqlite` y `modelos/` se versionan precalculados en el repositorio para garantizar arranques instantáneos y cero reentrenamiento por consulta.

---

## 4. Estructura de Archivos del Proyecto

```text
sebastian_sepulveda_valenzuela/
  taller_4/
    app.py                     # Punto de entrada y navegación multipágina (9 páginas; excluye etiquetar.py)
    paginas/
      resumen.py               # Resumen ejecutivo (T2)
      buscador.py              # Buscador inteligente TF-IDF / BM25 / Híbrida / Lado a lado (T4)
      emparejamiento.py        # Explorador de equivalentes automáticos entre comercios (T4)
      temas.py                 # Temas del catálogo (clustering jerárquico 2 niveles, PUM por unidad) (T4)
      explorar.py              # Catálogo interactivo con filtros (T2)
      cambios.py               # Cambios de precio entre sesiones (T2)
      canasta.py               # Canasta familiar (8 comparables + emparejamientos validados en 3 comercios)
      actualizar.py            # Actualización de precios + reconstrucción de modelos NLP
      acerca.py                # Ficha técnica y documentación
    texto.py                   # Módulo central de NLP (importado por la app y el notebook)
    construir_objetos.py       # Reconstrucción reproducible de tablas NLP y modelos sparse
    db.py                      # Capa de acceso a datos SQLite (toda consulta SQL vive aquí)
    scraper.py                 # Scraper oficial del T1/T2
    validacion.py              # Esquemas Pandera (regla precio NULL solo si agotado)
    migraciones.py             # Migraciones de esquema T2
    ui_comun.py                # Formatos COP, paleta de colores y sidebar unificado
    etiquetar.py               # Herramienta SOLO LOCAL para revisión manual (no publicada en app.py)
    modelos/                   # Matrices sparse .npz, vectorizadores .joblib y metadatos JSON (<5 MB total)
    comparador_precios.sqlite  # Base SQLite con tablas T2 + 4 tablas nuevas T4
    taller_4.ipynb             # Notebook reproducible (importa texto.py)
    taller_4.html              # Versión HTML ejecutada del notebook
    evaluacion_criterio.md     # Criterio de relevancia y consultas fijadas a priori
    referencia_atributos.csv   # Referencia manual de atributos (64 filas: 24 comparables + 40 muestra)
    pares_revisados.csv        # Muestra manual de pares propuestos (40 filas: 5 tríos + 15 umbral + 10 EAN)
    evaluacion_consultas.csv   # Evaluación manual top 5 × 9 consultas × 3 estrategias
    tests/
      conftest.py              # Fixtures temporales (tmp_path)
      test_taller2.py          # 22 pruebas del Taller 2
      test_parser.py           # Pruebas parser T2
      test_correspondencia.py  # Pruebas correspondencia T2
      test_texto.py            # 7 pruebas unitarias del Taller 4 sobre datos de juguete
    sql/vistas.sql             # 6 vistas SQL del Taller 2
    raw/                       # Copias crudas .json.gz
    certs/jumbo_chain.pem      # Cadena SSL Tiendas Jumbo
    requirements.txt           # Dependencias fijadas con == (UTF-8 sin BOM)
    .python-version            # Python 3.11
    diccionario_datos.md       # Diccionario completo de tablas, vistas, CSV y modelos
    README.md                  # Este documento
```

---

## 5. Hallazgos (máximo 1 página, ≥3 conclusiones verificables en la app)

### Hallazgo 1 — Buscador ponderado por campos: corrección del sesgo de longitud y ventaja de la estrategia Híbrida en alcance
*Verificable en **Buscador** (`paginas/buscador.py`) y `taller_4.ipynb` (Secciones 5 y 8).*
- Al ponderar los campos (`1,0 × texto_corto + 0,30 × descripción_nueva`, `b = 0,40` en corto), se eliminó el sesgo de longitud que inicialmente relegaba a Jumbo fuera del top 10 y colocaba 9 de 10 resultados en Éxito: los 3 anuncios del comparable *Axion limón 750 ml* pasaron a ocupar las **posiciones 1–3** en las tres estrategias.
- En la evaluación manual de **9 consultas × top 5 × 3 estrategias (135 juicios)**, la estrategia **Híbrida** gana claramente en las **7 consultas dentro del alcance** (**Precision@5 = 0,8571**, **MRR@5 = 0,9286**, **nDCG@5 = 0,9516**) frente a **TF-IDF** (0,8571 / 0,8333 / 0,8908) y **BM25** (0,8000 / 0,8571 / 0,8525), y también lidera sobre las **8 consultas principales** (**P@5 = 0,7500**, **MRR@5 = 0,8125**, **nDCG@5 = 0,8326**). Al incluir la consulta #9 adicional (`suavizante 1 litro`, categoría excluida con remanentes), **TF-IDF** lidera en P@5 (**0,7556**) y nDCG@5 (**0,8039**), y **BM25** en MRR@5 (**0,7778**).
- La corrección ortográfica (`detrgente liquido arial` → `detergente liquido ariel`) y la expansión de sinónimos (`jabon en polvo`) alcanzan **P@5 = 1,00** y **nDCG@5 = 1,00** en las tres estrategias, con latencias de búsqueda de pocos milisegundos gracias a los índices sparse en caché (`@st.cache_resource`).

### Hallazgo 2 — Extracción confiable de atributos, emparejamiento sin EAN y ampliación real de la canasta
*Verificable en **Emparejamiento** (`paginas/emparejamiento.py`) y **Canasta** (`paginas/canasta.py`).*
- Sobre los **64 anuncios** de `referencia_atributos.csv`, las reglas + gazetteer logran **100,0 %** de exactitud en `n_unidades` (64/64), **95,31 %** en `contenido` y `unidad` (61/64), **93,75 %** en `marca` (60/64) y **81,25 %** en `variante` (52/64).
- El método de emparejamiento (`char_wb` 3–5 + reglas duras a `umbral = 0,45`, sin leer EAN ni SKU) propone **947 pares** entre comercios. En la revisión manual de **40 pares** (`pares_revisados.csv`), la precisión fue **100,0 % (15/15)** en los 5 tríos de puntaje alto, **60,0 % (9/15)** cerca del umbral y **40,0 % (4/10)** donde difiere el EAN (**70,0 % global**, 28/40). Además, **21/21 pares con EAN coincidente (100 %)** fueron correctos y **7/19 pares sin coincidencia de EAN (36,8 %)** también resultaron equivalentes reales, confirmando que la evaluación contra EAN es una cota inferior conservadora.
- Tras sincronizar las validaciones en SQLite (**47 pares validados**: 19 del Taller 1 + 28 del Taller 4; 12 rechazados), la pestaña **Canasta** suma **5 productos nuevos validados en los 3 comercios** (*Axion limón 720 ml*, *Límpido limón 1800 ml*, *Woolite ropa oscura 900 ml*, *Fabuloso lavanda 500 ml* y *Clorox gel magia floral 500 ml*). Con los 8 canónicos + los 3 nuevos con precio simultáneo en la última sesión (11 productos), la canasta óptima combinada cuesta **$134.625 COP** frente a **$142.335 COP** en Olímpica (mejor comercio único), un ahorro de **$7.710 COP (5,42 %)**.

### Hallazgo 3 — Clustering jerárquico de 2 niveles y divergencias taxonómicas entre supermercados
*Verificable en **Temas** (`paginas/temas.py`) y `taller_4.ipynb` (Sección 7).*
- El clustering jerárquico de 2 niveles (LSA 120 componentes, 53,3 % de varianza explicada; K-means Nivel 1 `k = 13` + Nivel 2 `k_sub = 5` en los dos grupos > 1.000 anuncios) organiza los **6.828 anuncios en alcance** en **21 familias funcionales** interpretables, separando *Ambientadores y aromatizantes* (299 anuncios), *Limpiapisos* (288), *Blanqueadores y desinfectantes con cloro* (267), *Quitamanchas de ropa* (142) y *Ceras y brilladores para pisos* (124).
- La tabla cruzada tema vs. subcategoría original evidencia divergencias taxonómicas sistemáticas entre cadenas: en *Ambientadores y aromatizantes* (299), Jumbo (131) y Éxito (43) los clasifican en ambientadores mientras Olímpica mezcla 100 anuncios en *Cuidado De Superficies*; en *Lavalozas líquidos y en crema* (366), Olímpica agrupa 29 anuncios en *Cuidado De Superficies* frente a *Lavalozas* en Éxito (295) y Jumbo (35); y en *Limpiapisos* (288), cada cadena usa una etiqueta distinta (*Jabones, detergentes y limpiadores* en Éxito, *Cuidado De Superficies* en Olímpica y *Desinfectantes* en Jumbo). Esto justifica el buscador y el descubrimiento de temas basados en texto por encima de los filtros de categoría originales.

---

## 6. Despliegue en Streamlit Community Cloud

1. Subir la rama `taller4` a GitHub (`git push -u origin taller4`).
2. Ingresar a [share.streamlit.io](https://share.streamlit.io/) → **Create app** → **Deploy a public app from GitHub**.
3. Configurar:
   - **Repository:** `ssepulvedav/dm_2016325_2026_2`
   - **Branch:** `taller4`
   - **Main file path:** `sebastian_sepulveda_valenzuela/taller_4/app.py`
   - **Python version (Advanced settings):** `3.11`
4. Aplicación desplegada y verificada en [https://comparador-taller4-sebastian.streamlit.app/](https://comparador-taller4-sebastian.streamlit.app/).

---

## 7. Declaración de Uso de Inteligencia Artificial

* **Herramientas y modelos utilizados:**
  - Taller 2 (base heredada): **Antigravity CLI / IDE** con **Gemini 3.8 Flash (Medium)**.
  - Taller 4 (desarrollo de NLP, buscador, emparejamiento, clustering, pruebas y documentación): **Antigravity CLI** con **Gemini 4 Neon (High)**.
* **Partes del trabajo donde se empleó IA:**
  1. Diseño e implementación modular de `texto.py`, `construir_objetos.py`, consultas SQL en `db.py` y páginas multipágina (`paginas/buscador.py`, `paginas/emparejamiento.py`, `paginas/temas.py`, extensión de `paginas/canasta.py` y `paginas/actualizar.py`).
  2. Diagnóstico y corrección del sesgo de longitud entre comercios mediante ponderación por campos en TF-IDF y BM25 manual con `scipy.sparse`.
  3. Implementación de la herramienta local de apoyo al etiquetado (`etiquetar.py`), pruebas unitarias sobre datos de juguete (`tests/test_texto.py`) y estructuración del notebook `taller_4.ipynb`.
* **Decisiones y verificación humana:**
  - **Cero etiquetas inventadas por IA:** todas las etiquetas de relevancia (`evaluacion_consultas.csv`), revisión de pares (`pares_revisados.csv`) y referencia de atributos (`referencia_atributos.csv`) fueron diligenciadas manualmente por el estudiante mediante `etiquetar.py`.
  - **Revisión metodológica:** el estudiante auditó la lista blanca de ficha técnica, las 13 exclusiones manuales, la corrección del sesgo de longitud en el ranking, el error detectado antes de etiquetar en la consulta 4 (`suavizante 1 litro` → `limpiapisos 2 litros`), el clustering jerárquico de 2 niveles y los nombres de los temas.
  - **Verificación técnica automatizada:** ejecución de `pytest tests -q` (29/29 pruebas pasando), pruebas `AppTest` sobre todas las páginas Streamlit, auditoría anti-fuga (0 EAN/SKU en textos procesados) y verificación de tamaño de archivos (<100 MB) y codificación UTF-8 sin BOM.
