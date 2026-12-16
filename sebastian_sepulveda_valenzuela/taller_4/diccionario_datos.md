# Diccionario de Datos — Comparador de Precios y Minería de Texto (Talleres 2 y 4)

**Asignatura:** Minería de Datos (2016325) — Universidad Nacional de Colombia  
**Estudiante:** Sebastián Sepúlveda Valenzuela  
**Categoría:** Cuidado y Limpieza del Hogar  
**Comercios:** Olímpica, Jumbo, Éxito  
**Motor de Base de Datos:** SQLite 3  

---

## 1. Tablas del Sistema

### 1.1. `comercios`
Almacena los establecimientos comerciales evaluados en el sistema comparador.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `comercio_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador único interno del comercio. |
| `nombre` | `TEXT` | N/A | `UNIQUE NOT NULL` ('Éxito', 'Olímpica', 'Jumbo') | Nombre comercial oficial del establecimiento. |
| `plataforma` | `TEXT` | N/A | 'VTEX', 'VTEX FastStore' | Plataforma de comercio electrónico subyacente. |
| `url_base` | `TEXT` | N/A | URLs válidas ('https://...') | Dominio base para consultas y enlaces web. |

---

### 1.2. `ejecuciones`
Auditoría y trazabilidad de cada sesión de recolección (web scraping en vivo o modo sin conexión).

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `ejecucion_id` | `TEXT` | N/A | `PRIMARY KEY` (ej. `EXEC_20261028_...`) | Identificador único alfanumérico de la ejecución. |
| `comercio_id` | `INTEGER` | N/A | `FOREIGN KEY (comercio_id) REFERENCES comercios` | Comercio sobre el cual se ejecutó la recolección. |
| `fecha_hora_inicio` | `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Marca de tiempo exacta del inicio de la recolección. |
| `fecha_hora_fin` | `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Marca de tiempo exacta de finalización de la recolección. |
| `registros_obtenidos`| `INTEGER` | Conteos | $\ge 0$ | Cantidad de observaciones válidas procesadas. |
| `registros_con_precio`| `INTEGER` | Conteos | $\ge 0$ | Cantidad de observaciones válidas con precio $>0$. |
| `total_sitio` | `INTEGER` | Conteos | $\ge 0$ | Total de productos reportados por la cabecera `resources`. |
| `estado` | `TEXT` | N/A | `'completa'`, `'parcial'`, `'fallida'` | Estado de integridad de la captura del comercio. |
| `nota` | `TEXT` | N/A | Texto descriptivo | Justificación metodológica o causa de fallo. |

---

### 1.3. `productos`
Catálogo maestro de productos normalizados y homologados entre comercios.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `producto_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador único del producto normalizado. |
| `ean` | `TEXT` | N/A | `UNIQUE`, dígitos de 8 a 14 caracteres | Código de barras estándar internacional (GTIN/EAN). |
| `nombre_estandar` | `TEXT` | N/A | `NOT NULL`, texto | Nombre representativo estandarizado del producto. |
| `marca_estandar` | `TEXT` | N/A | Texto | Marca comercial homologada (ej. 'Ariel', 'Axion'). |
| `subcategoria_estandar`| `TEXT` | N/A | Subcategorías homologadas | Subcategoría estándar en la taxonomía unificada. |
| `variante` | `TEXT` | N/A | Texto / NULL | Fragancia o variante específica (ej. 'Limón', 'Floral'). |
| `contenido_total` | `REAL` | Cantidad | $> 0$ / NULL | Magnitud numérica del contenido neto total. |
| `unidad_base` | `TEXT` | N/A | 'ml', 'g', 'und' / NULL | Unidad base original extraída en Taller 1. |
| `unidad_normalizada` | `TEXT` | N/A | `'mL'`, `'g'`, `'unidad'` / NULL | Unidad estandarizada oficial del Taller 2. |
| `unidades_por_paquete`| `INTEGER` | Conteos | $\ge 1$ (default 1) | Número de piezas o empaques contenidos en la oferta. |
| `concentracion` | `TEXT` | N/A | Texto / NULL | Concentración química cuando aplica. |
| `es_comparable` | `INTEGER` | Booleano | `0`, `1` | 1 si el producto se homologó entre los 3 comercios. |
| `es_canasta_8` | `INTEGER` | Booleano | `0`, `1` | 1 si pertenece al grupo canónico de los 8 comparables. |

---

### 1.4. `anuncios`
Catálogo de ofertas o publicaciones individuales por comercio (nivel SKU).

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `anuncio_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador único interno del anuncio. |
| `comercio_id` | `INTEGER` | N/A | `FOREIGN KEY REFERENCES comercios` | Comercio que publica el anuncio. |
| `sku` | `TEXT` | N/A | `NOT NULL`, alfanumérico | Identificador del artículo/SKU en la tienda. |
| `ean` | `TEXT` | N/A | Dígitos GTIN / NULL | Código EAN asociado a este SKU. |
| `product_id_comercio`| `TEXT` | N/A | Numérico | ID de producto del catálogo VTEX. |
| `url` | `TEXT` | N/A | URL web completa | Enlace directo a la publicación en la tienda. |
| `nombre_original` | `TEXT` | N/A | `NOT NULL`, texto crudo | Título del producto tal como figura en el sitio. |
| `descripcion_original`| `TEXT` | N/A | Texto / NULL | Descripción cruda del producto. |
| `ficha_tecnica_original`| `TEXT` | N/A | JSON en texto / NULL | Atributos y especificaciones técnicas crudas. |
| `marca_original` | `TEXT` | N/A | Texto crudo / NULL | Marca original declarada por el comercio. |
| `categoria_original`| `TEXT` | N/A | Texto crudo | Ruta de navegación o categoría cruda del sitio. |
| `contenido_texto_original`| `TEXT` | N/A | Texto crudo | Fragmento de texto donde se detectó el contenido. |
| `nombre_estandar` | `TEXT` | N/A | Texto limpio | Nombre normalizado a nivel de anuncio. |
| `marca_estandar` | `TEXT` | N/A | Texto limpio | Marca homologada a nivel de anuncio. |
| `subcategoria_estandar`| `TEXT`| N/A | Texto limpio | Subcategoría unificada. |
| `contenido_total` | `REAL` | Cantidad | $> 0$ / NULL | Magnitud numérica de contenido calculada. |
| `unidad_base` | `TEXT` | N/A | 'ml', 'g', 'und' / NULL | Unidad base histórica. |
| `unidad_normalizada` | `TEXT` | N/A | `'mL'`, `'g'`, `'unidad'` / NULL | Unidad normalizada estándar. |
| `unidades_por_paquete`| `INTEGER` | Conteos | $\ge 1$ | Unidades de empaque. |
| `producto_id` | `INTEGER` | N/A | `FOREIGN KEY REFERENCES productos` | Vínculo al catálogo maestro normalizado. |
| `comparable` | `INTEGER` | Booleano | `0`, `1` | Indicador de comparabilidad del anuncio. |

*Restricción de unicidad:* `UNIQUE(comercio_id, sku)`.

---

### 1.5. `observaciones`
Registro temporal de precios, disponibilidad y promociones capturados por anuncio y ejecución.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `observacion_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador único de la observación. |
| `anuncio_id` | `INTEGER` | N/A | `FOREIGN KEY REFERENCES anuncios` | Anuncio observado. |
| `ejecucion_id` | `TEXT` | N/A | `FOREIGN KEY REFERENCES ejecuciones` | Ejecución en la que se recolectó. |
| `precio_actual` | `REAL` | COP | $> 0$ (o NULL únicamente si `disponibilidad = 'agotado'`) | Precio de venta vigente al consumidor. El precio solo puede ser NULL si el producto está reportado como `'agotado'` (sin oferta comercial activa en tienda). Si el producto está disponible o el precio es $\le 0$, se rechaza. |
| `precio_antes` | `REAL` | COP | $\ge 0$ / NULL | Precio de lista previo a descuentos. |
| `es_promocion` | `INTEGER` | Booleano | `0`, `1`, NULL | 1 si `precio_actual < precio_antes`. |
| `disponibilidad` | `TEXT` | N/A | `'disponible'`, `'agotado'` | Estado de inventario según el sitio web. |
| `fecha_hora_consulta`| `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Marca de tiempo exacta de la petición HTTP. |
| `descartada` | `INTEGER` | Booleano | `0`, `1` (default 0) | 1 si la observación fue excluida por auditoría. |
| `motivo_descarte`| `TEXT` | N/A | Texto explicativo / NULL | Razón de la exclusión si `descartada = 1`. |

*Restricciones de unicidad:*
- `UNIQUE(anuncio_id, fecha_hora_consulta)`
- `UNIQUE(anuncio_id, ejecucion_id)` (vía índice único `uidx_obs_anuncio_ejecucion`).

---

### 1.6. `descartados`
Registro de productos excluidos del alcance de la categoría durante la recolección.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `descarte_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador único del descarte. |
| `comercio` | `TEXT` | N/A | 'Éxito', 'Olímpica', 'Jumbo' | Comercio de origen. |
| `ejecucion_id` | `TEXT` | N/A | Alfanumérico | Ejecución donde se detectó el descarte. |
| `sku` | `TEXT` | N/A | Alfanumérico | SKU del producto descartado. |
| `nombre` | `TEXT` | N/A | Texto crudo | Nombre del producto descartado. |
| `categoria_original`| `TEXT` | N/A | Texto crudo | Categoría cruda de origen. |
| `motivo` | `TEXT` | N/A | Texto descriptivo | Regla de exclusión aplicada (ej. papel higiénico). |
| `fecha_descarte`| `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Fecha del descarte. |

---

### 1.7. `correspondencia_rechazada`
Auditoría de candidatos a producto comparable rechazados por inconsistencias entre comercios.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `rechazo_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador del rechazo de correspondencia. |
| `ean` | `TEXT` | N/A | GTIN analizado | Código de barras que no superó los criterios. |
| `nombre_referencia`| `TEXT` | N/A | Texto | Nombre de referencia en los anuncios. |
| `marca_referencia` | `TEXT` | N/A | Texto | Marca de referencia. |
| `motivo` | `TEXT` | N/A | Texto explicativo | Razón de rechazo (contenido dispar, marcas disímiles). |
| `fecha_rechazo` | `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Fecha de evaluación. |

---

### 1.8. `correcciones`
Registro auditable de modificaciones a datos existentes (correcciones del Taller 1).

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `correccion_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador de la corrección. |
| `fecha` | `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Fecha de aplicación de la corrección. |
| `tabla` | `TEXT` | N/A | Nombre de la tabla ('productos', etc.) | Tabla afectada. |
| `registro_id` | `TEXT` | N/A | Identificador del registro | ID de la fila modificada. |
| `campo` | `TEXT` | N/A | Nombre de la columna | Campo corregido. |
| `valor_anterior`| `TEXT` | N/A | Valor previo / NULL | Estado antes del cambio. |
| `valor_nuevo` | `TEXT` | N/A | Valor nuevo | Estado después del cambio. |
| `motivo` | `TEXT` | N/A | Justificación técnica | Causa o fundamento de la corrección. |

---

### 1.9. `rechazos`
Registro de registros individuales que no superan las validaciones de calidad de Pandera antes de su inserción.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `rechazo_id` | `INTEGER` | N/A | `PRIMARY KEY AUTOINCREMENT` | Identificador del rechazo. |
| `ejecucion_id` | `TEXT` | N/A | Alfanumérico | Ejecución en la que se presentó el rechazo. |
| `comercio` | `TEXT` | N/A | 'Éxito', 'Olímpica', 'Jumbo' | Comercio asociado. |
| `sku` | `TEXT` | N/A | SKU del artículo | Identificador en la tienda. |
| `datos_json` | `TEXT` | JSON | Estructura de la fila | Datos crudos del registro rechazado. |
| `regla` | `TEXT` | N/A | 'precio_no_positivo', 'precio_nulo_no_agotado', 'pandera_schema_error', 'duplicado_ejecucion', etc. | Nombre de la regla violada. |
| `motivo` | `TEXT` | N/A | Explicación detallada | Razón por la cual se bloqueó la inserción. |
| `fecha` | `TEXT` | ISO 8601 | YYYY-MM-DDTHH:MM:SS-05:00 | Momento de la validación. |

---

### 1.10. `comparables_8`
Catálogo estricto y documentado de los 8 productos de consumo masivo presentes en los tres comercios.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `producto_id` | `INTEGER` | N/A | `PRIMARY KEY REFERENCES productos` | Identificador del producto en el catálogo maestro. |
| `ean` | `TEXT` | N/A | `UNIQUE NOT NULL` | Código de barras EAN exacto. |
| `nombre_referencia`| `TEXT` | N/A | Texto | Nombre unificado para presentación. |
| `marca` | `TEXT` | N/A | Texto | Marca oficial. |
| `subcategoria` | `TEXT` | N/A | Texto | Subcategoría asignada. |
| `contenido_total` | `REAL` | Cantidad | $> 0$ | Contenido neto estandarizado. |
| `unidad_normalizada`| `TEXT` | N/A | `'mL'`, `'g'`, `'unidad'` | Unidad para cálculo de precios unitarios. |

---

## 2. Vistas SQL

### 2.1. `v_observaciones`
Join plano desnormalizado de todas las observaciones con metadatos de producto, comercio y precios unitarios.
- **Columnas:** `observacion_id`, `ejecucion_id`, `comercio_id`, `comercio`, `anuncio_id`, `sku`, `ean`, `url`, `nombre_original`, `nombre`, `marca`, `subcategoria`, `contenido_total`, `unidad_normalizada`, `unidades_por_paquete`, `producto_id`, `es_comparable`, `es_canasta_8`, `precio_actual`, `precio_antes`, `es_promocion`, `disponibilidad`, `fecha_hora_consulta`, `descartada`, `motivo_descarte`, `precio_unitario`.

### 2.2. `v_ultimo_precio`
Presenta exclusivamente la observación más reciente de cada anuncio activo (`descartada = 0`), resolviendo empates por `observacion_id DESC`.
- **Columnas:** `observacion_id`, `ejecucion_id`, `comercio_id`, `comercio`, `anuncio_id`, `sku`, `ean`, `url`, `nombre`, `marca`, `subcategoria`, `contenido_total`, `unidad_normalizada`, `unidades_por_paquete`, `producto_id`, `es_comparable`, `es_canasta_8`, `precio_actual`, `precio_antes`, `es_promocion`, `disponibilidad`, `fecha_hora_consulta`, `precio_unitario`.

### 2.3. `v_comparables`
Vista enfocada en los 8 productos comparables presentes en los tres comercios, calculando el precio unitario exacto por `mL`, `g` o `unidad`.
- **Columnas:** `observacion_id`, `ejecucion_id`, `comercio_id`, `comercio`, `producto_id`, `ean`, `nombre`, `marca`, `subcategoria`, `contenido_total`, `unidad_normalizada`, `anuncio_id`, `sku`, `url`, `precio_actual`, `precio_antes`, `es_promocion`, `disponibilidad`, `fecha_hora_consulta`, `precio_unitario`.

### 2.4. `v_cambios_precio`
Calcula la evolución y variaciones de precio (en COP y porcentaje) para el mismo anuncio en el mismo comercio a través de funciones de ventana `LAG()`.
- **Columnas:** `observacion_id`, `anuncio_id`, `comercio_id`, `comercio`, `sku`, `ean`, `url`, `nombre`, `marca`, `subcategoria`, `contenido_total`, `unidad_normalizada`, `es_comparable`, `es_canasta_8`, `ejecucion_anterior_id`, `ejecucion_actual_id`, `precio_anterior`, `precio_actual`, `cambio_cop`, `cambio_porcentaje`, `tipo_cambio` ('subida', 'bajada', 'sin_cambio', 'nuevo'), `fecha_anterior`, `fecha_actual`, `descartada`.

### 2.5. `v_disponibilidad`
Cruza el producto cartesiano de los 8 productos comparables contra todas las ejecuciones y comercios. Si un producto no fue capturado en una ejecución dada, deriva el estado `'no_observado'` sin insertar filas artificiales en la base de datos.
- **Columnas:** `ejecucion_id`, `comercio_id`, `comercio`, `fecha_hora_inicio`, `producto_id`, `ean`, `nombre`, `marca`, `observacion_id`, `precio_actual`, `estado_disponibilidad` ('disponible', 'agotado', 'no_observado').

### 2.6. `v_ejecuciones_resumen`
Resumen de control por ejecución: total capturado, registros con precio, tamaño oficial del catálogo y cobertura de los 8 comparables.
- **Columnas:** `ejecucion_id`, `comercio_id`, `comercio`, `fecha_hora_inicio`, `fecha_hora_fin`, `registros_obtenidos`, `registros_con_precio`, `total_sitio`, `estado`, `nota`, `anuncios_observados`, `comparables_8_observados`.

---

## 3. Tablas Nuevas del Taller 4 (Minería de Texto)

Todas las tablas siguientes son derivadas a partir de los campos de texto originales de `anuncios` sin modificar las tablas históricas ni usar campos de fuga (`ean`, `sku`, `product_id_comercio`, `producto_id`, `comparable`, `productos`, `comparables_8`) como entrada.

### 3.1. `documentos_texto`
Almacena las representaciones textuales limpias y normalizadas de los 6.919 anuncios, junto con el indicador de alcance.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `anuncio_id` | `INTEGER` | N/A | `PRIMARY KEY REFERENCES anuncios` | Identificador del anuncio asociado. |
| `texto_corto` | `TEXT` | N/A | `NOT NULL` | Texto normalizado de nombre + marca + presentación (homogéneo entre comercios). |
| `texto_largo` | `TEXT` | N/A | `NOT NULL` | `texto_corto` + ficha técnica filtrada por lista blanca (36 claves) + descripción limpia sin HTML ni plantillas comerciales. |
| `n_tokens` | `INTEGER` | Conteos | $\ge 0$ | Número de tokens en `texto_largo` tras stopwords revisadas. |
| `tiene_descripcion` | `INTEGER` | Booleano | `0`, `1` | 1 si `descripcion_original` aporta texto no vacío tras limpiar HTML. |
| `en_alcance` | `INTEGER` | Booleano | `0`, `1` | 1 si el anuncio pertenece a Cuidado y limpieza del hogar (6.828 en alcance; 91 fuera por reglas T2 + 13 exclusiones manuales). |
| `motivo_fuera_alcance` | `TEXT` | N/A | Texto / `NULL` | Razón de exclusión cuando `en_alcance = 0`. |

*Índices:* `idx_docs_en_alcance ON documentos_texto(en_alcance)`.

---

### 3.2. `atributos_texto`
Atributos estructurados extraídos exclusivamente por reglas de texto y gazetteer (`rapidfuzz`, umbral `90,0`) para los 6.919 anuncios.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `anuncio_id` | `INTEGER` | N/A | `PRIMARY KEY REFERENCES anuncios` | Identificador del anuncio asociado. |
| `marca` | `TEXT` | N/A | Texto en minúsculas / `NULL` | Marca canónica extraída desde `texto_corto` con el gazetteer unificado. |
| `contenido` | `REAL` | Cantidad | $> 0$ / `NULL` | Contenido unitario normalizado a la unidad base (`mL`, `g` o `unidad`). |
| `unidad` | `TEXT` | N/A | `'mL'`, `'g'`, `'unidad'` / `NULL` | Unidad física normalizada. |
| `n_unidades` | `INTEGER` | Conteos | $\ge 1$, `NOT NULL` | Número de unidades o piezas del empaque/pack (1 si es individual). |
| `contenido_total` | `REAL` | Cantidad | $> 0$ / `NULL` | `contenido × n_unidades`, base para el cálculo de precio unitario en el buscador y el emparejamiento. |
| `variante` | `TEXT` | N/A | Texto separado por ` \| ` / `NULL` | Aroma/fragancia, formato físico y concentración detectados (ej. `limon \| liquido`). |
| `regla_usada` | `TEXT` | N/A | `NOT NULL` (`titulo:*`, `ficha`, `sin_coincidencia`) | Regla que produjo la extracción; `'ficha'` indica respaldo desde `Contenido`, `Contenido Neto` o `Peso del Producto` sin usar campos PUM. |

---

### 3.3. `emparejamientos_auto`
Pares de anuncios equivalentes entre comercios distintos propuestos por similitud textual (`char_wb` 3–5 sobre `texto_corto`) + reglas duras.

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `anuncio_a` | `INTEGER` | N/A | `PRIMARY KEY (anuncio_a, anuncio_b)`, `anuncio_a < anuncio_b` | Primer anuncio del par (`FOREIGN KEY REFERENCES anuncios`). |
| `anuncio_b` | `INTEGER` | N/A | `PRIMARY KEY (anuncio_a, anuncio_b)` | Segundo anuncio del par en un comercio distinto (`FOREIGN KEY REFERENCES anuncios`). |
| `puntaje` | `REAL` | Similitud | $[0, 1]$ | Similitud coseno sobre TF-IDF de caracteres (`char_wb` 3–5) de `texto_corto`. |
| `metodo` | `TEXT` | N/A | `NOT NULL` (ej. `char_tfidf_3_5+reglas_duras@u=0.45`) | Identificador del método y umbral aplicado. |
| `estado` | `TEXT` | N/A | `'propuesta'`, `'validada'`, `'rechazada'` | Estado de revisión del par; los tríos en `'validada'` se habilitan automáticamente en `paginas/canasta.py`. |
| `fecha` | `TEXT` | ISO 8601 | UTC (`YYYY-MM-DDTHH:MM:SSZ`) | Fecha de generación del registro. |
| `fuente_validacion` | `TEXT` | N/A | `'revisión manual Taller 1'`, `'revisión manual Taller 4'` / `NULL` | Origen trazable de la validación o rechazo (los pares de `comparables_8` se marcan desde Taller 1; los de `pares_revisados.csv` desde Taller 4). |

*Índices:* `idx_emp_auto_estado ON emparejamientos_auto(estado)`.

---

### 3.4. `temas_anuncio`
Asignación de cada anuncio en alcance (`6.828` filas) a uno de los 21 temas descubiertos mediante clustering jerárquico de 2 niveles (LSA 120 componentes + K-means).

| Columna | Tipo SQLite | Unidad | Valores Posibles / Restricciones | Significado / Descripción |
| :--- | :--- | :--- | :--- | :--- |
| `anuncio_id` | `INTEGER` | N/A | `PRIMARY KEY REFERENCES anuncios` | Identificador del anuncio en alcance. |
| `tema_id` | `INTEGER` | N/A | `0..20`, `NOT NULL` | Identificador numérico del tema asignado. |
| `nombre_tema` | `TEXT` | N/A | `NOT NULL` | Etiqueta descriptiva en español del tema (Nivel 1 o subgrupo de Nivel 2). |

*Índices:* `idx_temas_tema_id ON temas_anuncio(tema_id)`.

---

## 4. Artefactos de Evaluación (CSV) y Modelos Precalculados (`modelos/`)

### 4.1. Archivos CSV de evaluación manual (UTF-8 sin BOM, delimitador `,`)
- **`referencia_atributos.csv`:** 64 filas (24 anuncios de `comparables_8` + 40 no comparables con semilla fija `42`) con columnas extraídas y columnas `*_correcto` diligenciadas manualmente por el estudiante.
- **`pares_revisados.csv`:** 40 pares propuestos fuera de `comparables_8` (15 de puntaje alto formando 5 tríos completos en los 3 comercios, 15 cerca del umbral `0,45` y 10 donde difieren método y EAN) con columna `correcto` diligenciada manualmente.
- **`evaluacion_consultas.csv`:** 135 filas (9 consultas × 3 estrategias `tfidf`/`bm25`/`hibrida` × top 5) con columnas `(consulta, estrategia, posicion, anuncio_id, relevante)` diligenciada manualmente.

### 4.2. Artefactos dispersos en `modelos/` (<5 MB totales)
- `tfidf_palabras_matriz.npz`, `tfidf_corto_matriz.npz`, `tfidf_desc_matriz.npz`, `tfidf_palabras_vec.joblib`: matrices CSR sparse y vectorizadores TF-IDF (1–2 gramas) global y por campos.
- `tfidf_chars_matriz.npz`, `tfidf_chars_vec.joblib`: matriz CSR sparse y vectorizador `char_wb` (3–5) sobre `texto_corto` (buscador híbrido y bloqueo de emparejamiento).
- `bm25_matriz.npz`, `bm25_desc_matriz.npz`, `bm25_vec.joblib`: matrices CSR sparse precalculadas de BM25 manual por campos (`k1=1,5`, `b=0,40` corto / `b=0,50` descripción).
- `indice_anuncios.joblib`: mapeo `anuncio_id ↔ fila`, vocabulario con frecuencias, gazetteer de marcas y atributos cacheados para bonificación híbrida.
- `estadisticas_indices.json` y `temas_resumen.json`: metadatos de dimensiones, densidad, curvas de silueta (Nivel 1 y Nivel 2) y términos representativos por tema.
