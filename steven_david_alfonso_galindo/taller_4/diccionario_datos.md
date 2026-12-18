# Diccionario de datos

Base `comparador_precios.sqlite`. Categoría: perfumes (Parfum, EDP, EDT y EDC) en La Riviera, Falabella y Farmatodo. Los precios están en pesos colombianos (COP) e incluyen IVA, como los muestra el sitio. Las fechas y horas están en formato ISO 8601 con la zona de Colombia (`-05:00`). Un dato que el sitio no muestra queda en `NULL`.

## Tablas

### comercios
Un registro por comercio.

| Columna | Tipo | Descripción |
|---|---|---|
| comercio_id | INTEGER | Llave. 1 La Riviera, 2 Falabella, 3 Farmatodo |
| nombre | TEXT | Nombre que se muestra en la aplicación |
| clave | TEXT | Nombre corto usado en las carpetas de `raw/` |
| sitio_web | TEXT | Dirección del sitio |
| url_categoria | TEXT | Página de la categoría de perfumes |
| metodo_extraccion | TEXT | Cómo se obtienen los datos (HTML, JSON o servicio interno) |

### ejecuciones
Una fila por ejecución del scraper y comercio.

| Columna | Tipo | Descripción |
|---|---|---|
| id_ejecucion | TEXT | Identificador de la ejecución, `AAAAMMDDTHHMMSS` (hora de inicio) |
| comercio_id | INTEGER | Comercio (llave foránea a `comercios`) |
| fecha_hora_inicio | TEXT | Inicio de la recolección del comercio |
| fecha_hora_fin | TEXT | Fin de la recolección |
| modo | TEXT | `en_linea` (consulta los sitios) o `sin_conexion` (reprocesa `raw/`) |
| n_registros | INTEGER | Productos distintos obtenidos |
| n_total_sitio | INTEGER | Total que muestra el sitio, si lo muestra |
| estado | TEXT | `completa`, `parcial` o `fallida` |
| detalle | TEXT | Explicación del estado, o el motivo de la falla |

### productos
Catálogo de las presentaciones comparables (`datos/catalogo_comparables.csv`).

| Columna | Tipo | Descripción |
|---|---|---|
| producto_id | TEXT | Llave, p. ej. `VERSACE-EROS-EDT-100` |
| familia | TEXT | Mismo perfume en distintos tamaños |
| marca, linea | TEXT | Marca y línea del perfume |
| concentracion | TEXT | `Extrait`, `Parfum`, `EDP`, `EDT` o `EDC` |
| contenido | REAL | Contenido de la presentación |
| unidad | TEXT | Siempre `ml` |
| unidades | INTEGER | Frascos por presentación (1) |
| genero | TEXT | `Hombre`, `Mujer` o `Unisex` |
| subcategoria | TEXT | `Perfume de hombre`, `Perfume de mujer` o `Perfume unisex` |
| descripcion | TEXT | Nombre legible |

### anuncios
Un producto publicado por un comercio. Se conserva entre ejecuciones.

| Columna | Tipo | Descripción |
|---|---|---|
| anuncio_id | INTEGER | Llave |
| comercio_id | INTEGER | Comercio |
| id_producto_comercio | TEXT | Identificador del producto en el sitio. Único por comercio |
| sku, ean | TEXT | Código del comercio y código de barras, si el sitio los muestra. **Taller 4:** el EAN de La Riviera se recuperó de `raw/` (`corregir_ean_riviera.R`, 780 anuncios, registrado en `correcciones`). Solo se usa como referencia para evaluar el emparejamiento, nunca como entrada |
| url_producto | TEXT | Enlace al anuncio |
| marca_std, linea_std, concentracion_std, genero_std | TEXT | Campos estandarizados por `procesamiento.R` |
| contenido_ml | REAL | Contenido de un frasco, en mL |
| unidades | INTEGER | Frascos en el anuncio |
| subcategoria_std | TEXT | Subcategoría estándar (igual a `productos.subcategoria`) |
| excluido | INTEGER | 1 si no es un perfume de la categoría, 0 si lo es |
| motivo_exclusion | TEXT | Regla de exclusión que aplicó |
| producto_id | TEXT | Presentación comparable a la que corresponde, o NULL |
| regla_correspondencia | TEXT | Cómo se asignó la presentación |
| contenido_total | REAL | **Nuevo.** `contenido_ml × unidades` |
| unidad_norm | TEXT | **Nuevo.** Unidad del contenido total: `mL`, `g` o `unidad` (en perfumes, `mL`) |

### observaciones
Precio de un anuncio en una ejecución. Nunca se sobrescribe.

| Columna | Tipo | Descripción |
|---|---|---|
| observacion_id | INTEGER | Llave |
| anuncio_id | INTEGER | Anuncio observado |
| comercio_id | INTEGER | Comercio |
| id_ejecucion | TEXT | Ejecución en que se observó |
| fecha_hora_consulta | TEXT | Hora en que se descargó la página |
| nombre_original, marca_original, subcategoria_original, presentacion_original | TEXT | Textos tal como los muestra el sitio |
| contenido_original | REAL | Contenido que muestra el sitio |
| unidad_original | TEXT | Unidad que muestra el sitio |
| texto_original | TEXT | Texto completo del anuncio, sin limpiar |
| precio | REAL | Precio a pagar, en COP. Mayor que 0 |
| precio_antes | REAL | Precio tachado (antes del descuento), en COP |
| promocion | INTEGER | 1 si hay precio tachado o etiqueta de descuento, 0 si no |
| etiqueta_promocion | TEXT | Texto de la etiqueta (p. ej. `30% OFF`) |
| precio_condicionado | REAL | Precio con condición (p. ej. tarjeta CMR), en COP |
| condicion_precio | TEXT | Condición de ese precio |
| vendedor | TEXT | Vendedor, en los marketplaces |
| disponible | INTEGER | 1 disponible, 0 agotado según el sitio, NULL si el sitio no lo dice |
| url_extraccion | TEXT | Dirección que se consultó |
| archivo_raw | TEXT | Copia cruda en `raw/` de la que sale la observación |
| comparable | INTEGER | 1 si la presentación tiene precio en los tres comercios en esa ejecución |
| descartada | INTEGER | **Nuevo.** 1 si la observación no se usa: por un error o por ser una variante repetida del mismo producto en Falabella. Se registra en `correcciones` |

Restricciones: `UNIQUE (comercio_id, anuncio_id, fecha_hora_consulta)` y `UNIQUE (anuncio_id, id_ejecucion)`, que impide insertar dos veces la misma observación.

### correcciones (nueva)
Cada cambio a un dato ya guardado.

| Columna | Tipo | Descripción |
|---|---|---|
| correccion_id | INTEGER | Llave |
| fecha | TEXT | Cuándo se hizo |
| tabla | TEXT | Tabla afectada |
| registro_id | TEXT | Llave del registro (`anuncio_id` u `observacion_id`) |
| campo | TEXT | Columna cambiada |
| valor_anterior, valor_nuevo | TEXT | Valores antes y después |
| motivo | TEXT | Por qué se corrigió |

### rechazos (nueva)
Observaciones que no pasaron la validación de `validacion.R` y no se insertaron.

| Columna | Tipo | Descripción |
|---|---|---|
| rechazo_id | INTEGER | Llave |
| id_ejecucion, comercio_id | TEXT, INTEGER | Ejecución y comercio |
| id_producto_comercio, nombre_original | TEXT | Producto rechazado |
| precio | REAL | Precio leído (puede ser NULL) |
| regla | TEXT | Regla que no cumplió |
| fecha_hora_registro | TEXT | Cuándo se rechazó |

### controles_completitud (nueva)
Indicadores para verificar que cada ejecución trajo la categoría completa.

| Columna | Tipo | Descripción |
|---|---|---|
| id_ejecucion, comercio_id | TEXT, INTEGER | Ejecución y comercio |
| indicador | TEXT | Nombre del indicador. Falabella: `productos_obtenidos`, `total_sitio`, `cobertura_pct` (cuentan productos, no variantes). Farmatodo: `consultas_en_tope`, `tramos_finales` |
| valor | REAL | Valor |
| descripcion | TEXT | Qué mide |

## Tablas del Taller 4

Las crea `sql/migracion_t4.sql` y las llena `reconstruir.R` desde las tablas anteriores. No modifican ningún dato de los talleres 1 y 2, y se pueden recalcular en cualquier momento.

### documentos_texto
El documento de texto de cada anuncio de la categoría (no excluido), tomado de su observación más reciente que no esté descartada.

| Columna | Tipo | Descripción |
|---|---|---|
| anuncio_id | INTEGER | Llave (anuncio) |
| comercio_id | INTEGER | Comercio |
| id_ejecucion | TEXT | Ejecución de la que salió el texto |
| texto_documento | TEXT | Nombre del anuncio, más la marca y la presentación del sitio si no están en el nombre, más la descripción si existe |
| texto_normalizado | TEXT | `texto_documento` después de `normalizar_texto()` (sin HTML, sin código de La Riviera, minúsculas, sin tildes, unidades unificadas, sin puntuación) |
| tiene_descripcion | INTEGER | 1 si el anuncio trae descripción (solo algunos de Farmatodo) |
| n_tokens | INTEGER | Palabras después de tokenizar y quitar palabras vacías |
| subcategoria_sitio | TEXT | Clasificación del comercio: "Fragancias" en La Riviera, el código `merchantCategoryId` en Falabella y "subcategoría / clase" en Farmatodo. Solo se usa para comparar con los temas |

### atributos_texto
Atributos extraídos del texto con reglas (`extraer_atributos()`). No reemplazan `marca_std`, `contenido_ml` y demás campos de `anuncios`.

| Columna | Tipo | Descripción |
|---|---|---|
| anuncio_id | INTEGER | Llave |
| marca | TEXT | Marca canónica del diccionario (`marcas_diccionario`) |
| concentracion | TEXT | `Extrait`, `Elixir`, `Parfum`, `EDP`, `EDT` o `EDC`; NULL si el texto no lo dice |
| genero | TEXT | `Hombre`, `Mujer` o `Unisex`; NULL si no lo dice o dice ambos |
| contenido | REAL | Contenido de un envase |
| unidad | TEXT | `ml`, `g` o `unidad` |
| unidades | INTEGER | Envases en el anuncio (1 si no dice otra cosa) |
| contenido_total | REAL | `contenido × unidades` |
| linea | TEXT | Nombre sin marca, tamaño, concentración ni palabras genéricas; es el texto que compara el emparejamiento |

### marcas_diccionario
Diccionario de marcas (*gazetteer*) construido del corpus y unificado con la distancia de Levenshtein, más los alias revisados en el Taller 1.

| Columna | Tipo | Descripción |
|---|---|---|
| forma | TEXT | Llave. Forma normalizada en que aparece la marca ("paco rabanne", "d y g") |
| marca | TEXT | Forma canónica ("rabanne", "dolce y gabbana") |
| frecuencia | INTEGER | Anuncios en que aparece la forma (0 para los alias que solo vienen de la lista revisada) |

### emparejamientos_auto
Pares de anuncios de comercios distintos que el método propone como la misma presentación.

| Columna | Tipo | Descripción |
|---|---|---|
| anuncio_a, anuncio_b | INTEGER | Llave. Los dos anuncios, con `anuncio_a < anuncio_b` |
| puntaje | REAL | Coseno entre los TF-IDF de trigramas de caracteres de las líneas (0 a 1) |
| metodo | TEXT | Descripción del método y sus reglas |
| estado | TEXT | `propuesta`, `validada` o `rechazada` |
| fuente_estado | TEXT | De dónde sale el estado: `catálogo de comparables`, `EAN`, `revisión manual` (par) o `revisión manual del grupo`; NULL si es una propuesta sin verificar |
| fecha | TEXT | Cuándo se calculó |

### grupos_auto
Presentaciones que el emparejamiento encontró en varios comercios: componentes conexas de los pares que no están rechazados.

| Columna | Tipo | Descripción |
|---|---|---|
| grupo_id | TEXT | Identificador (`AUTO-0001`, …). Puede cambiar al reconstruir; las revisiones usan los anuncios, no este número |
| anuncio_id | INTEGER | Anuncio del grupo (llave junto con `grupo_id`) |
| comercio_id | INTEGER | Comercio del anuncio |
| descripcion | TEXT | Marca, línea, concentración y contenido extraídos |
| n_comercios | INTEGER | Comercios distintos en el grupo |
| validado | INTEGER | 1 si el grupo está unido solo por pares validados y cubre los tres comercios |

### temas y temas_anuncios
Temas encontrados con LSA y K-means sobre los nombres (`ajustar_temas()`), y el tema de cada anuncio.

| Tabla | Columna | Tipo | Descripción |
|---|---|---|---|
| temas | tema_id | INTEGER | Llave. 0 es "Sin tema" (nombres sin ninguna palabra frecuente) |
| temas | nombre | TEXT | Nombre revisado a mano (`revision/nombres_temas.csv`) o automático |
| temas | terminos | TEXT | Ocho términos con mayor TF-IDF medio en el tema |
| temas | n_anuncios | INTEGER | Anuncios del tema |
| temas_anuncios | anuncio_id | INTEGER | Llave |
| temas_anuncios | tema_id | INTEGER | Tema del anuncio |

## Vistas

| Vista | Qué devuelve | La usa |
|---|---|---|
| v_observaciones | Observaciones con comercio, anuncio y presentación (del Taller 1) | Consultas de revisión |
| v_ejecuciones | Una fila por ejecución: fecha, inicio, fin y comercios completos | Filtro de ejecución, indicador de la última ejecución |
| v_precios | Observaciones válidas (no excluidas, no descartadas, con precio) con los campos de la tabla de la app; `disponibilidad` en texto | Tabla, filtros, indicadores |
| v_ultimo_precio | `v_precios` de la ejecución más reciente | Resumen |
| v_comparables | Presentaciones comparables con `presentacion` y `precio_por_ml` (COP por mL) | Gráficos de evolución y precio por mL, canasta |
| v_cambios_precio | Cada observación con el precio del mismo anuncio en la ejecución anterior: `cambio_cop` y `cambio_pct` | Indicador de cambios, resumen de actualización |
| v_disponibilidad | Por anuncio y ejecución: `disponible`, `agotado`, `sin dato` o `no observado` | Disponibilidad |
| v_canasta_auto | **Taller 4.** Precios de los grupos validados en los tres comercios que no contienen un comparable del catálogo, con la misma forma que `v_comparables` (`producto_id` = `grupo_id`) | Canasta ampliada |

## Índices

`idx_obs_ejecucion`, `idx_obs_precio`, `idx_obs_fecha`, `idx_obs_comparable`, `idx_anuncios_producto`, `idx_anuncios_subcat` e `idx_anuncios_marca`, sobre las columnas que usan los filtros. En el Taller 4, `idx_emp_b` (pares por `anuncio_b`, para buscar los equivalentes de un anuncio) e `idx_temas_tema` (anuncios por tema, para el filtro de tema).

## Objetos precalculados (`objetos/`)

| Archivo | Contenido |
|---|---|
| `indice_busqueda.rds` | Vocabulario, idf, matriz TF-IDF dispersa (`dgCMatrix`), matriz de BM25 y sus parámetros, términos frecuentes, vocabulario del corrector, formas y alias de marca |
| `modelo_lineas.rds` | Vocabulario e idf de los trigramas de caracteres de las líneas (emparejamiento) |
| `temas.rds` | Modelo de temas: TF-IDF, base de la SVD, centros de K-means, términos y nombres, y el análisis con el que se escogió k (`seleccion_k`: silueta por k y grupos que aparecen con 12 y 15). Se reutiliza en cada reconstrucción |
| `resumen.rds` | Fecha, tiempos por paso y tamaño de los objetos de la última reconstrucción |

## Revisiones a mano (`revision/`)

| Archivo | Contenido |
|---|---|
| `referencia_atributos.csv` | Referencia de atributos: los comparables (con el catálogo del Taller 1) y 36 anuncios al azar revisados a mano |
| `pares_revisados.csv` | 36 pares revisados a mano (`mismo_producto` 1 o 0), por estrato |
| `grupos_revisados.csv` | Presentaciones nuevas en los tres comercios; `mismo_producto` = 1 las valida para la canasta |
| `nombres_temas.csv` | Nombre de cada tema, con los términos a los que corresponde |
| `consultas.csv`, `criterio_relevancia.md` | Las 8 consultas y el criterio de relevancia, escritos antes de ver resultados |
| `evaluacion_consultas.csv` | Hoja de trabajo de la evaluación del buscador: las mismas marcas de `evaluacion_consultas.csv` (en la carpeta `taller_4`) con el comercio, el nombre, el puntaje, la marca de cobertura de la aplicación (`relevante_segun_cobertura`) y comentarios |
