# Diccionario de datos: `comparador_precios.sqlite`

Categoría: maquillaje y cosméticos. Comercios: Farmatodo, Éxito y Cromantic.
Moneda de todos los precios: pesos colombianos (COP). Fechas en formato ISO 8601 con zona horaria de Bogotá (`2026-11-10T22:58:16-05:00`).
Identificador de ejecución: fecha y hora de inicio en formato `AAAAMMDDTHHMMSS` (por ejemplo, `20261110T225816`).

## Tablas

### `comercios`
| Columna | Tipo | Significado | Valores posibles |
|---|---|---|---|
| comercio | TEXT (clave) | Código del comercio | `farmatodo`, `exito`, `cromantic` |
| nombre | TEXT | Nombre del comercio | |
| base_url | TEXT | Sitio web del comercio | URL |

### `ejecuciones`
Una fila por ejecución del scraper y comercio. Clave: (`ejecucion_id`, `comercio`).

| Columna | Tipo | Significado | Valores posibles |
|---|---|---|---|
| ejecucion_id | TEXT | Identificador de la ejecución | `AAAAMMDDTHHMMSS` |
| comercio | TEXT | Comercio consultado | ver `comercios` |
| inicio, fin | TEXT | Fecha y hora de inicio y fin de la recolección del comercio | ISO 8601 |
| modo | TEXT | Origen de los datos | `online` (consulta los sitios), `offline` (reprocesa `raw/`) |
| n_registros | INTEGER | Observaciones válidas insertadas | ≥ 0 |
| n_productos | INTEGER | SKU distintos recolectados | ≥ 0 |
| total_sitio | INTEGER | Total de productos que informa el sitio (si lo informa) | NULL si el sitio no lo reporta |
| estado | TEXT | Resultado de la ejecución para el comercio | `completa`, `parcial`, `fallida`, `descartada` |
| notas | TEXT | Detalle de la recolección, motivo de falla y resultado de la validación | |

### `anuncios`
Un anuncio (SKU) de un comercio. Clave única: (`comercio`, `sku_comercio`).

| Columna | Tipo | Significado |
|---|---|---|
| anuncio_id | INTEGER (clave) | Identificador interno |
| comercio | TEXT | Comercio |
| producto_id | TEXT | Identificador del producto en el sitio |
| sku_comercio | TEXT | SKU del anuncio en el sitio (cada tono o tamaño es un SKU) |
| ean | TEXT | Código de barras publicado por el sitio (puede ser NULL) |
| referencia | TEXT | Referencia del fabricante |
| nombre_original, marca_original, descripcion_original | TEXT | Textos tal como los publica el sitio |
| categoria_origen | TEXT | Ruta de categorías del sitio |
| categoria_consulta | TEXT | Categoría consultada (`maquillaje`) |
| url | TEXT | Enlace al anuncio |
| texto_original | TEXT | Texto completo del anuncio usado en la búsqueda |
| primera_ejecucion | TEXT | Ejecución en la que se vio el anuncio por primera vez |

### `observaciones`
Precio de un anuncio en una ejecución. Unicidad: (`ejecucion_id`, `comercio`, `anuncio_id`) y (`comercio`, `anuncio_id`, `fecha_hora`).

| Columna | Tipo | Significado | Unidad / valores |
|---|---|---|---|
| obs_id | INTEGER (clave) | Identificador | |
| ejecucion_id, comercio | TEXT | Ejecución y comercio (referencia a `ejecuciones`) | |
| anuncio_id | INTEGER | Anuncio observado | |
| fecha_hora | TEXT | Fecha y hora de la consulta | ISO 8601 |
| precio | REAL | Precio de venta | COP; NULL si el sitio no lo publica (solo se acepta en agotados) |
| precio_lista | REAL | Precio antes del descuento | COP |
| en_promocion | INTEGER | Precio de venta menor que el precio de lista | 1 sí, 0 no |
| disponible | INTEGER | Disponibilidad según el sitio | 1 disponible, 0 agotado, NULL el sitio no informa |
| moneda | TEXT | Moneda | `COP` |
| url | TEXT | Enlace al anuncio | |
| descartada | INTEGER | Observación descartada por una corrección (no se borra) | 0 válida, 1 descartada |
| motivo_descarte | TEXT | Motivo del descarte | |

### `anuncios_std`
Campos estandarizados de cada anuncio (Taller 1, ampliados en el Taller 2).

| Columna | Tipo | Significado | Unidad / valores |
|---|---|---|---|
| anuncio_id | INTEGER | Anuncio | |
| ean_std | TEXT | EAN sin ceros a la izquierda | |
| marca_std | TEXT | Marca en mayúsculas | |
| subcategoria_std | TEXT | Subcategoría asignada en el Taller 1 (según el árbol de cada sitio) | |
| tipo_producto | TEXT | Subcategoría homogénea entre comercios, a partir del nombre | `base`, `corrector`, `polvo`, `rubor`, `sombra`, `pestañina`, `labios`, `delineador`, `otro` |
| nombre_std, linea_producto | TEXT | Nombre normalizado y línea del producto | |
| contenido | REAL | Contenido total de la presentación | en la unidad de `unidad` |
| unidad | TEXT | Unidad normalizada del contenido | `mL`, `g`, `und` (unidad); NULL si el anuncio no publica el contenido |
| en_categoria | INTEGER | Pertenece a la categoría estudiada | 1 sí, 0 no |
| motivo_exclusion | TEXT | Motivo por el que no pertenece a la categoría | |
| producto_comun_id | TEXT | Producto comparable asignado | `P01`… |
| comparable | INTEGER | El anuncio corresponde a un producto comparable | 1 sí, 0 no |

### `productos`
Productos comparables entre comercios.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| producto_comun_id | TEXT | Código del producto comparable | `P01`…`P11` |
| nombre_ref, marca_std | TEXT | Nombre y marca de referencia | |
| contenido, unidad | REAL, TEXT | Presentación de referencia | `mL`, `g` |
| regla | TEXT | Regla de correspondencia | `EAN` |
| clave_correspondencia | TEXT | Valor usado para emparejar (EAN) | |
| n_comercios | INTEGER | Comercios en que se encontró | |
| activo | INTEGER | Cuenta como comparable en la aplicación | 1 sí (P01–P06, P09, P11), 0 no (P07, P08, P10) |

### `correcciones`
Registro de cada corrección hecha a la base (Taller 1 y Taller 2).

| Columna | Tipo | Significado |
|---|---|---|
| fecha | TEXT | Fecha de la corrección (AAAA-MM-DD) |
| registro | TEXT | Tabla y registro afectado |
| valor_anterior, valor_nuevo | TEXT | Valor antes y después |
| motivo | TEXT | Por qué se corrigió |

### `rechazos`
Observaciones que no superaron la validación y no se insertaron. Unicidad: (`ejecucion_id`, `comercio`, `sku_comercio`, `regla`).

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| rechazo_id | INTEGER | Identificador | |
| ejecucion_id, comercio, sku_comercio | TEXT | Origen de la observación | |
| nombre_original, url, fecha_hora | TEXT | Datos de la observación rechazada | |
| precio | REAL | Precio recibido | COP |
| regla | TEXT | Regla que no cumplió | `precio_valido`, `comercio_presente`, `url_presente`, `fecha_presente`, `anuncio_presente`, `sin_duplicados` |
| motivo | TEXT | Descripción de la regla | |
| fecha_registro | TEXT | Cuándo se registró el rechazo | ISO 8601 |

### `controles`
Controles por ejecución y comercio. Clave: (`ejecucion_id`, `comercio`, `regla`).

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| regla | TEXT | Control aplicado | `comparables_presentes` |
| cumple | INTEGER | Resultado | 1 sí, 0 no |
| detalle | TEXT | Productos comparables faltantes, si los hay | |
| fecha_registro | TEXT | Cuándo se hizo el control | ISO 8601 |

## Vistas
Todas excluyen las observaciones descartadas.

| Vista | Uso en la aplicación | Contenido |
|---|---|---|
| `v_ejecuciones_validas` | Lista de ejecuciones, cambios y canasta | Ejecuciones por comercio en estado `completa` o `parcial` con registros. `orden` = 1 para la más reciente de cada comercio. |
| `v_observaciones` | Base de filtros, tabla y gráficos | Observaciones válidas con campos estandarizados: `fecha_consulta`, `disponibilidad` (`disponible`, `agotado`, `sin dato del sitio`), `marca`, `tipo_producto`, `contenido_total`, `unidad` (`mL`, `g`, `unidad`), `presentacion`, `precio_unitario` (COP por mL, g o unidad), `comparable`, `producto_comun_id`. |
| `v_ultimo_precio` | Indicadores, tabla y gráficos con el filtro de ejecución en "Última de cada comercio" | Mismas columnas que `v_observaciones`, solo de la ejecución válida más reciente de cada comercio. |
| `v_cambios_precio` | Indicador "Cambios de precio en la última ejecución" | Mismo anuncio en el mismo comercio cuyo precio cambió entre la ejecución válida más reciente del comercio y la anterior: `precio_anterior`, `precio_reciente`, `diferencia_cop`, `diferencia_pct` (%). |
| `v_comparables` | Evolución del precio, precio por unidad y canasta | Cada producto comparable activo en cada ejecución válida de cada comercio. `disponibilidad` distingue `disponible`, `agotado` (según el sitio), `sin dato del sitio` y `no observado` (el anuncio no apareció en esa ejecución; no se interpreta como agotado). |

## Índices
- Unicidad: `ux_obs_ejecucion_anuncio` (observaciones: ejecución, comercio, anuncio), además de las claves únicas de cada tabla.
- Filtros de la aplicación: `ix_obs_ejecucion`, `ix_obs_comercio_ejec`, `ix_obs_anuncio`, `ix_obs_precio`, `ix_obs_promocion`, `ix_anuncios_comercio`, `idx_std_anuncio`, `ix_std_comun`, `ix_std_tipo`, `ix_std_marca`, `ix_std_comparable`.


---

# Taller 4: tablas, vistas y objetos nuevos

## Tablas nuevas

**`atributos_texto`** (un registro por anuncio del corpus; no sobrescribe los campos del Taller 2)

| Columna | Tipo | Descripción |
|---|---|---|
| `anuncio_id` | INTEGER (PK) | Anuncio al que pertenecen los atributos. |
| `marca` | TEXT | Marca canónica del gazetteer (p. ej. `LOREAL PARIS`), extraída del nombre o, si el nombre no la trae, de la marca publicada. |
| `marca_fuente` | TEXT | `nombre` o `marca publicada`. |
| `presentacion` | TEXT | Contenido total con unidad y, si hay pack, el detalle (p. ej. `600 g (3 × 200 g)`). |
| `contenido_unitario` | REAL | Contenido de cada pieza en mL, g o 1 unidad. |
| `unidad` | TEXT | `mL`, `g` o `unidad`. |
| `n_unidades` | REAL | Piezas del pack (1 si no hay pack). |
| `contenido_total` | REAL | `contenido_unitario × n_unidades`. Es el denominador del precio por unidad. |
| `patron` | TEXT | Regla que dio la presentación: `pack_masa`, `masa`, `masa_con_pack`, `conteo_x`, `conteo`, `pack_x`. |
| `variante` | TEXT | Tono, código de tono (normalizado: `tn120` → `120`), sabor, fragancia, talla o etapa, extraído del nombre. |
| `tiene_html`, `tiene_emoji` | INTEGER | Indicadores de calidad del texto original (0/1). |
| `idioma` | TEXT | `es` o `en` (heurística de palabras frecuentes). |
| `desc_util` | INTEGER | 1 si la descripción aporta información distinta del nombre. |
| `n_tokens` | INTEGER | Tokens del texto de búsqueda (nombre y descripción, sin palabras vacías). |
| `categoria_comercio` | TEXT | Nivel más específico de la categoría que asigna el comercio. |

**`emparejamientos_auto`** (propuestas de emparejamiento entre comercios)

| Columna | Tipo | Descripción |
|---|---|---|
| `par_id` | INTEGER (PK) | Identificador del par. |
| `anuncio_a`, `anuncio_b` | INTEGER | Los dos anuncios (`anuncio_a < anuncio_b`). Único por par. |
| `comercio_a`, `comercio_b` | TEXT | Comercios de cada anuncio (distintos). |
| `puntaje` | REAL | Coseno del TF-IDF del nombre entre los dos anuncios. |
| `sin_variante` | INTEGER | 1 si al menos uno de los dos anuncios no declara variante (exige el umbral sin variante). |
| `metodo` | TEXT | `texto+atributos` (propuesta automática) o `revisión manual` (pares validados o rechazados a mano). |
| `estado` | TEXT | `propuesta`, `validada` o `rechazada`. Solo `validada` forma productos. |
| `fecha_estado` | TEXT | Fecha de la última decisión. |

**`grupos_producto`** (productos formados por pares validados; un anuncio por comercio)

| Columna | Tipo | Descripción |
|---|---|---|
| `grupo_id` | TEXT | Identificador `G001`, `G002`, … (usado en la canasta). |
| `anuncio_id` | INTEGER | Anuncio del grupo (único en toda la tabla). |
| `comercio` | TEXT | Comercio del anuncio. Clave con `grupo_id`: un solo anuncio por comercio y grupo. |
| `nombre_grupo` | TEXT | Marca, presentación y variante del primer anuncio del grupo. |

**`temas`** (agrupación de la categoría por similitud de nombre)

| Columna | Tipo | Descripción |
|---|---|---|
| `tema_id` | INTEGER (PK) | Número de tema (1 a K). |
| `nombre` | TEXT | Nombre definitivo (de `revision/temas_nombres.csv`) o provisional. |
| `nombre_provisional` | TEXT | Tipo dominante y tres términos distintivos. |
| `n_anuncios` | INTEGER | Anuncios del tema. |
| `terminos` | TEXT | Ocho términos distintivos (cociente frente a la media de la categoría). |
| `tipo_dominante` | TEXT | Tipo de producto homogéneo más frecuente del tema (Taller 2). |

**`temas_anuncio`**: `anuncio_id` (PK) y `tema_id`. Asigna cada anuncio del corpus a un tema.

**`temas_cruce`**: `tema_id`, `comercio`, `categoria_comercio`, `n`. Cuenta los anuncios de cada tema por subcategoría de cada comercio.

## Vistas nuevas y modificadas

- **`v_observaciones`** (modificada): agrega `tema_id` y `tema`.
- **`v_ultima_obs_anuncio`**: la observación válida más reciente de cada anuncio (aunque no tenga precio). Da la disponibilidad actual.
- **`v_precio_anuncio`**: la observación válida más reciente que trae precio de cada anuncio. Es el "último precio observado, con su fecha" del buscador.
- **`v_grupos_comparables`**: precios de cada anuncio de los grupos validados en cada ejecución válida. La canasta la une con `v_comparables`.

## Objetos precalculados y archivos

| Archivo | Contenido |
|---|---|
| `objetos/busqueda.rds` | Lista con `idx` (vocabulario y matrices TF-IDF de palabras, BM25, TF-IDF de n-gramas de caracteres, LSA, bigramas y documentos) y `gaz` (gazetteer de marcas). Lo genera `reconstruir_objetos.R`. |
| `revision/evaluacion_consultas.csv` | Columnas `consulta`, `estrategia`, `posición`, `identificador_anuncio`, `relevante` (0/1, a revisar). |
| `revision/pares_revisados.csv` | Pares propuestos para revisión, con su motivo de selección y `es_mismo_producto` (1/0, a revisar). |
| `revision/referencia_atributos.csv` | Anuncios de la referencia de atributos: valor propuesto y columnas `*_ref` (a revisar). |
| `revision/consultas_definidas.csv` | Las ocho consultas de la evaluación con su criterio de relevancia. |
| `revision/detalle_candidatos.csv` | Detalle de cada candidato de la evaluación (nombre, comercio, precio y enlace). |
| `revision/temas_nombres.csv` | Nombres de los temas (el campo `nombre` es opcional). |
