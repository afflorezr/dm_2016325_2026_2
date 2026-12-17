# Diccionario de datos

Base: `comparador_precios.sqlite`. Las fechas están en ISO 8601 con la hora de Colombia (`AAAA-MM-DDTHH:MM:SS-05:00`) y los precios en pesos colombianos (COP). Las unidades de contenido son `g` (gramos), `ml` (mililitros) y `und` (unidades).

## Tablas

### comercios
Una fila por comercio.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_comercio | INTEGER | Identificador | 1, 2, 3 |
| nombre | TEXT | Nombre del comercio | Exito, Farmatodo, Locatel |
| url_categoria | TEXT | Página de la categoría en el sitio | URL |

### ejecuciones
Una fila por comercio en cada ejecución del scraper.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_ejecucion | TEXT | Identificador de la ejecución (fecha y hora de inicio) | AAAAMMDDTHHMMSS |
| comercio | TEXT | Comercio | Exito, Farmatodo, Locatel |
| inicio, fin | TEXT | Fecha y hora de inicio y fin de la consulta al comercio | ISO 8601 |
| registros | INTEGER | Filas descargadas (presentaciones) | 0 o más |
| en_categoria | INTEGER | Filas que cumplen la delimitación de la categoría | 0 o más |
| total_sitio | INTEGER | Total de productos que reporta el sitio | NULL si no lo reporta |
| estado | TEXT | Resultado de la ejecución | completa, parcial, fallida |
| carpeta_raw | TEXT | Carpeta de las copias crudas | raw/comercio/fecha/id_ejecucion |
| insertadas | INTEGER | Observaciones insertadas | 0 o más |
| rechazadas | INTEGER | Observaciones que no pasaron la validación | 0 o más |
| comparables | INTEGER | Productos comparables observados con datos válidos | 0 a 11 |
| motivo | TEXT | Por qué la ejecución es parcial o fallida | texto o NULL |

### productos
Una fila por presentación común a los tres comercios (los productos comparables).

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_producto_comun | TEXT | Identificador de la presentación común | marca_nombre_sabor_contenido |
| nombre_comun | TEXT | Nombre para mostrar | texto |
| marca_std | TEXT | Marca estandarizada | texto |
| subcategoria_std | TEXT | Subcategoría | proteína, creatina, aminoácidos, preentreno, ganador de peso, gel, barra, bebida deportiva |
| nombre_std | TEXT | Nombre sin marca, sabor ni contenido | texto |
| variante | TEXT | Sabor | texto o NULL |
| contenido | REAL | Contenido total de la presentación | número, en la unidad |
| unidad | TEXT | Unidad del contenido | g, ml, und |
| unidades_empaque | INTEGER | Unidades dentro del empaque | 1 o más |
| regla | TEXT | Cómo se formó el grupo | EAN, manual |

### anuncios
Una fila por presentación publicada por un comercio. Guarda el texto original y los campos estandarizados.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_anuncio | INTEGER | Identificador | entero |
| comercio | TEXT | Comercio | Exito, Farmatodo, Locatel |
| id_producto_comercio | TEXT | Identificador del producto en el sitio | texto |
| sku | TEXT | Identificador de la presentación en el sitio | texto |
| ean | TEXT | Código de barras | texto o NULL |
| nombre | TEXT | Nombre como lo publica el sitio | texto |
| texto_original | TEXT | Nombre, nombre de la presentación y descripción del anuncio | texto |
| categoria_sitio | TEXT | Categoría que le da el sitio | texto |
| marca_sitio | TEXT | Marca que publica el sitio | texto o NULL |
| marca_std | TEXT | Marca estandarizada | texto o NULL |
| subcategoria_std | TEXT | Subcategoría (ver productos) | texto o NULL |
| nombre_std | TEXT | Nombre estandarizado | texto o NULL |
| variante | TEXT | Sabor | texto o NULL |
| contenido | REAL | Contenido total de la presentación | número o NULL |
| unidad | TEXT | Unidad del contenido | g, ml, und o NULL |
| unidades_empaque | INTEGER | Unidades dentro del empaque | 1 o más, o NULL |
| con_descripcion | INTEGER | El anuncio tiene descripción | 0, 1 |
| en_categoria | INTEGER | Cumple la delimitación de nutrición deportiva | 0, 1 |
| motivo_exclusion | TEXT | Por qué no cumple la delimitación | texto o NULL |
| url | TEXT | Enlace al anuncio | URL o NULL |
| id_producto_comun | TEXT | Presentación común a la que pertenece | id de productos o NULL |
| comparable | INTEGER | Pertenece a una presentación común | 0, 1 |

Restricción de unicidad: `(comercio, id_producto_comercio, sku)`.

### observaciones
Una fila por precio de un anuncio en una ejecución.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_observacion | INTEGER | Identificador | entero |
| id_anuncio | INTEGER | Anuncio observado | id de anuncios |
| id_ejecucion | TEXT | Ejecución | id de ejecuciones |
| precio | REAL | Precio de venta (COP) | mayor que 0; NULL solo en observaciones descartadas del Taller 1 |
| precio_antes | REAL | Precio antes del descuento (COP) | número o NULL |
| promocion | INTEGER | El precio es menor que el precio antes | 0, 1 |
| disponibilidad | TEXT | Disponibilidad según el sitio | disponible, agotado |
| vendedor | TEXT | Vendedor (en Éxito puede ser un tercero) | texto |
| fecha_consulta | TEXT | Fecha y hora de la consulta | ISO 8601 |
| descartada | INTEGER | La observación no cumple la validación | 0, 1 |
| motivo_descarte | TEXT | Motivo del descarte | texto o NULL |

Restricción de unicidad: `(id_anuncio, id_ejecucion)`, que impide insertar dos veces la misma observación. El tercer estado de disponibilidad, "no observado", no se guarda como fila: es un anuncio sin observación en la ejecución (ver `v_disponibilidad`).

### rechazos
Observaciones que no pasaron la validación y no se insertaron.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_rechazo | INTEGER | Identificador | entero |
| id_ejecucion, comercio | TEXT | Ejecución y comercio | ver ejecuciones |
| id_producto_comercio, sku, nombre | TEXT | Datos del anuncio rechazado | texto |
| precio | REAL | Precio recibido (COP) | número o NULL |
| url | TEXT | Enlace recibido | URL o NULL |
| fecha_consulta | TEXT | Fecha y hora de la consulta | ISO 8601 |
| motivo | TEXT | Regla que no cumple | precio ausente, precio no mayor que cero, URL ausente, URL no válida, comercio ausente, fecha y hora de consulta ausente, observación duplicada en la ejecución |

### correcciones
Cambios hechos a la base del Taller 1 y al estado de una ejecución.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_correccion | INTEGER | Identificador | entero |
| fecha | TEXT | Fecha de la corrección | ISO 8601 |
| tabla | TEXT | Tabla corregida | anuncios, observaciones, productos, ejecuciones |
| id_registro | INTEGER | id_anuncio, id_observacion, o rowid en productos y ejecuciones | entero |
| campo | TEXT | Columna corregida | texto |
| valor_anterior, valor_nuevo | TEXT | Valor antes y después | texto o NULL |
| motivo | TEXT | Razón de la corrección | texto |

### atributos_texto
Taller 4. Una fila por anuncio de la categoría, con lo que las reglas leen en su nombre. La llena `construir.py`; no cambia los campos estandarizados de `anuncios`.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_anuncio | INTEGER | Anuncio | id de anuncios |
| texto_normalizado | TEXT | Tokens del nombre (más la marca y el sabor estandarizados) que se vectorizan | texto |
| marca | TEXT | Casa fabricante | texto o NULL |
| origen_marca | TEXT | De dónde salió la marca | línea, nombre, nombre (parecida), sitio |
| linea | TEXT | Palabras del nombre que identifican la línea del producto | texto o NULL |
| contenido | REAL | Contenido total del empaque | número, en la unidad, o NULL |
| unidad | TEXT | Unidad del contenido | g, ml, und o NULL |
| unidades | INTEGER | Unidades dentro del empaque | 1 o más, o NULL |
| presentacion | TEXT | Contenido para mostrar | "900 g", "720 g (12 und)" |
| sabor | TEXT | Sabor o sabores, en orden alfabético | texto o NULL |
| cafeina | TEXT | Si el nombre dice que tiene o no cafeína | con, sin o NULL |
| combo | INTEGER | Combo de productos distintos (no tiene contenido) | 0, 1 |
| tipo | TEXT | Tipo de producto según las palabras clave del Taller 1 | ver subcategoria_std |
| id_tema | INTEGER | Tema de mayor peso | id de temas o NULL |
| peso_tema | REAL | Parte del peso del anuncio que se lleva ese tema | 0 a 1 |

### temas
Taller 4. Una fila por tema del modelo NMF.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_tema | INTEGER | Identificador | 0 a 12 |
| nombre | TEXT | Nombre puesto a mano | texto |
| terminos | TEXT | Diez términos con más peso, en orden | texto separado por comas |

### emparejamientos_auto
Taller 4. Una fila por par de anuncios de comercios distintos que el método propone como el mismo producto.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_par | INTEGER | Identificador | entero |
| id_anuncio_a, id_anuncio_b | INTEGER | Anuncios del par (a menor que b) | id de anuncios |
| puntaje | REAL | Similitud del texto ajustada | 0,3 a 1 |
| metodo | TEXT | Método que lo propuso | texto |
| estado | TEXT | Resultado de la revisión a mano | propuesta, validada, rechazada |
| revisado_en | TEXT | Cuándo se revisó | ISO 8601, "Taller 1" (comparables) o NULL |

### grupos_auto
Taller 4. Anuncios que quedan unidos por pares validados y que no son comparables del Taller 2. Los grupos de 3 comercios entran a la canasta.

| Columna | Tipo | Significado | Valores |
|---|---|---|---|
| id_grupo | TEXT | Identificador del producto | auto_ y el menor id_anuncio |
| nombre | TEXT | Nombre para mostrar (el más corto del grupo) | texto |
| comercios | INTEGER | Comercios distintos en el grupo | 2, 3 |
| id_anuncio | INTEGER | Anuncio del grupo | id de anuncios |

## Índices

| Índice | Columnas | Uso |
|---|---|---|
| idx_observaciones_ejecucion | observaciones (id_ejecucion) | filtro por ejecución |
| idx_observaciones_anuncio | observaciones (id_anuncio) | historial de un anuncio |
| idx_observaciones_precio | observaciones (precio) | rango de precio |
| idx_anuncios_filtros | anuncios (comercio, en_categoria, subcategoria_std, marca_std) | filtros del panel lateral |
| idx_anuncios_comun | anuncios (comparable, id_producto_comun) | comparables y canasta |

## Vistas

| Vista | Una fila por | Columnas principales |
|---|---|---|
| v_observaciones | observación no descartada | datos del anuncio y de la observación, y `precio_unidad` = precio / contenido (COP por g, ml o und) |
| v_ultimo_precio | anuncio | su observación más reciente |
| v_cambios_precio | observación cuyo precio cambió frente a la anterior del mismo anuncio | precio, precio_anterior, id_ejecucion, id_ejecucion_anterior |
| v_comparables | precio de una presentación comparable en una ejecución | producto, comercio, precio, precio_unidad, disponibilidad |
| v_disponibilidad | comparable de un comercio en cada ejecución de ese comercio | disponibilidad: disponible, agotado o no observado |
| v_ejecuciones | ejecución | inicio, número de comercios completos, parciales y fallidos, insertadas y rechazadas |
| v_canasta | precio de un producto de la canasta en una ejecución y comercio | comparables y grupos validados en los 3 comercios |
| v_buscador | anuncio de la categoría | atributos del texto, tema, último precio con su fecha y `precio_unidad` con el contenido leído del texto |

## Archivos de revisión a mano

| Archivo | Una fila por | Columnas que se marcan |
|---|---|---|
| `evaluacion_consultas.csv` | consulta, estrategia y posición (primeros 5) | `relevante`: 1 o 0 |
| `revision/relevancia.csv` | consulta y anuncio; de aquí sale el anterior | `relevante`, `revisado_en` |
| `revision/pares_revisados.csv` | par de anuncios | `mismo_producto`: 1 o 0, `comentario`, `revisado_en` |
| `revision/atributos_revisados.csv` | anuncio | `marca`, `contenido`, `unidad`, `unidades`, `sabor`, `comentario`, `revisado_en` |
