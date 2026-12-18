# Comparador de precios: maquillaje (Taller 4)

**Estudiante:** Luisa Fernanda Angel Henao · Minería de Datos · Código 2016325

Ampliación del comparador del Taller 2 con tres funcionalidades construidas a partir del texto de los anuncios: un **buscador en lenguaje natural** (con corrección de la ortografía y precio por unidad), un **emparejamiento automático** del mismo producto entre Farmatodo, Éxito y Cromantic, y una **agrupación de la categoría por temas** comparada con la clasificación de cada comercio. Todo está en R: Shiny, SQLite, texto con `stringi` y álgebra dispersa con `Matrix`.

El informe reproducible con todo el proceso, las decisiones y los resultados está en **`taller_4.Rmd`** y su versión **`taller_4.html`**.

## Aplicación publicada

- **Taller 4 (esta entrega, con buscador, equivalentes y temas):**. https://luisafernandaangel.shinyapps.io/taller_4/.
- Taller 2 (versión anterior, sin buscador ni temas; no corresponde a esta entrega): https://luisafernandaangel.shinyapps.io/comparador-maquillaje/

## Qué contiene la entrega

| Archivo | Función |
|---|---|
| `app.R` | Aplicación del Taller 2 ampliada: pestañas **Buscador**, **Equivalentes** y **Temas**, filtro de tema y canasta con productos validados. |
| `texto.R` | Módulo de texto: normalización, tokenización, atributos con reglas, gazetteer de marcas, corrección de consultas, vectorización (BoW, TF-IDF, BM25, n-gramas de caracteres, LSA), ranking, emparejamiento y métricas. La app y el informe usan este mismo código. |
| `db.R` | Capa de datos del Taller 2 más las tablas `atributos_texto`, `emparejamientos_auto`, `grupos_producto`, `temas`, `temas_anuncio`, `temas_cruce` y las vistas `v_ultima_obs_anuncio`, `v_precio_anuncio` y `v_grupos_comparables`. |
| `reconstruir_objetos.R` | Un solo comando que reconstruye todos los objetos precalculados, las métricas y los archivos de `resultados/`. |
| `objetos/busqueda.rds` | Índice de búsqueda precalculado (vocabulario, matrices TF-IDF, BM25, caracteres y LSA) y gazetteer de marcas. La app lo carga; no lo reconstruye en cada búsqueda. |
| `revision/` | Archivos de revisión manual: `evaluacion_consultas.csv`, `pares_revisados.csv`, `referencia_atributos.csv`, `consultas_definidas.csv`, `detalle_candidatos.csv`, `temas_nombres.csv`. |
| `resultados/` | Tablas que usa el informe: corpus, vocabulario por paso, cobertura, umbrales, errores de comparables, temas, tiempos y tamaños. |
| `evaluacion_consultas.csv` | Copia en la raíz de `revision/evaluacion_consultas.csv`, con las columnas pedidas por el enunciado (`consulta`, `estrategia`, `posición`, `identificador_anuncio`, `relevante`). La fuente de verdad sigue siendo `revision/`. |
| `tests/` | `test_comparador.R` (Taller 2) y `test_texto.R` (Taller 4). |
| `comparador_precios.sqlite` | Base de datos con las tablas nuevas ya llenas. |
| `renv.lock` | Dependencias con versiones fijas (ver *Versiones*). |

## Reconstruir los objetos

Desde la carpeta `taller_4/`, con un solo comando:

```
Rscript reconstruir_objetos.R
```

El script construye el corpus y el índice, recalcula el emparejamiento y los temas, aplica las decisiones de revisión y actualiza los CSV del informe. Al cambiar los rankings, conserva las etiquetas de los anuncios conocidos para la misma consulta. Los tiempos medidos están en `resultados/tiempos.csv`. La reconstrucción se puede repetir con la base local.

Para generar el informe actualizado desde R:

```r
rmarkdown::render("taller_4.Rmd")
```

## Evidencia de evaluación

- `revision/evaluacion_consultas.csv`: relevancia por consulta, estrategia y anuncio. Las métricas por consulta y los promedios están en `resultados/busqueda_metricas.csv` y `resultados/busqueda_resumen.csv`.
- `revision/referencia_atributos.csv`: 54 fichas revisadas. Los campos sin evidencia suficiente quedan vacíos y el cálculo de exactitud muestra el denominador verificable.
- `revision/pares_revisados.csv`: decisiones y motivos por par. Incluye propuestas revisadas y casos de contraste. La precisión observada en esta muestra dirigida y su tamaño se informan en `resultados/emparejamiento_revision.csv`.
- `revision/temas_nombres.csv`: términos distintivos y nombres publicados de los grupos.

## Ejecución local

Desde la carpeta `taller_4/`:

1. Abrir `taller_4.Rproj` en RStudio (o fijar `taller_4/` como directorio de trabajo).
2. Instalar las dependencias con las versiones del lockfile: `renv::restore()`.
3. Construir los objetos (si cambió la base o las revisiones): `Rscript reconstruir_objetos.R`.
4. Ejecutar la aplicación: `shiny::runApp()`.

La base `comparador_precios.sqlite` ya contiene los datos y las tablas del Taller 4. El botón **Actualizar precios** consulta los sitios (tarda unos 20 minutos), guarda los precios y después reconstruye los objetos de búsqueda, equivalentes y temas. El modo sin conexión reprocesa las copias crudas de `raw/`.

Para volver a aplicar las correcciones de la base (es idempotente): `Rscript correcciones_taller2.R`.

Para el modo en línea de Farmatodo, copie `.Renviron.example` a `.Renviron` y complete `FARMATODO_ALGOLIA_KEY` con la clave de búsqueda pública del sitio. El archivo `.Renviron` no se versiona; la clave no debe escribirse en el código ni subirse al repositorio.

## Pruebas

Desde la carpeta `taller_4/`:

```
Rscript -e 'testthat::test_dir("tests")'
```

Son 15 pruebas (68 verificaciones): 8 del Taller 2, que siguen pasando, y 7 del Taller 4 sobre datos pequeños de ejemplo, no sobre la base de la entrega. Las del Taller 4 cubren: la normalización con HTML, tildes y mayúsculas; el pack `Pack x 3 de 200 g` (600 g y 3 unidades); la corrección de una palabra mal escrita sin corregir una marca ni un número; que el documento con los términos de la consulta quede primero y que una consulta ajena no devuelva resultados; que 400 ml y 700 ml no se emparejen; que las variantes distintas no se emparejen y que la variante ausente exija más puntaje; y la unión de pares validados en productos.

## Estructura de archivos

```
taller_4/
├── app.R                          Interfaz y servidor (Shiny + bslib + highcharter).
├── db.R                           Capa de datos: esquema, vistas, consultas parametrizadas.
├── texto.R                        Procesamiento de texto, atributos, índice, ranking y emparejamiento.
├── reconstruir_objetos.R          Reconstrucción de objetos, métricas y archivos de revisión (un comando).
├── scraper.R                      Extracción (Taller 1) y función general ejecutar_scraping().
├── validacion.R                   Reglas de validación antes de insertar y validación del texto de búsqueda.
├── correcciones_taller2.R         Correcciones de la base (quedan en la tabla correcciones).
├── comparador_precios.sqlite      Base de datos con las tablas del Taller 4.
├── objetos/busqueda.rds           Índice de búsqueda precalculado y gazetteer de marcas.
├── revision/                      Archivos de revisión manual (ver arriba).
├── resultados/                    Tablas de resultados que usa el informe.
├── taller_4.Rmd / taller_4.html   Informe reproducible y su versión HTML.
├── diccionario_datos.md           Tablas, vistas, columnas y valores posibles (incluye las del Taller 4).
├── raw/                           Copias crudas (JSON comprimido) por comercio y ejecución.
├── tests/                         Pruebas automáticas (testthat).
├── renv.lock                      Dependencias con versiones fijas.
├── (rsconnect/)                   La crea RStudio al publicar la app del Taller 4; no se incluye en la entrega.
└── README.md
```

## Datos


### Ejecuciones

| Ejecución | Fecha | Farmatodo | Éxito | Cromantic |
|---|---|---|---|---|
| 20261009T235308 | 9-10 de octubre de 2026 (Taller 1) | **descartada** (ver correcciones) | completa (9.662 SKU) | completa (1.189 SKU) |
| 20261110T223804 | 10 de noviembre de 2026 | completa (3.745 SKU) | fallida (interrumpida) | — |
| 20261110T225816 | 10 de noviembre de 2026 | completa (3.741 SKU) | completa (9.694 SKU) | completa (1.144 SKU) |

Cada observación se puede rastrear hasta su copia cruda en `raw/<comercio>/<ejecucion_id>/` y hasta su fila en la tabla `ejecuciones`.

**Pendiente para cumplir el historial:** hoy solo hay **una** ejecución completa de los tres comercios (10 de noviembre). Para tener dos fechas distintas en los tres comercios falta hacer una nueva ejecución en línea en la ejecución local (botón **Actualizar precios**, modo *En línea*, o `source("db.R"); source("validacion.R"); source("scraper.R"); ejecutar_scraping()`).

### Correcciones a la base (tabla `correcciones`)

- **Farmatodo en la ejecución del Taller 1.** Las 3.747 observaciones de Farmatodo con el id `20261009T235308` se capturaron el 10 de noviembre (`raw/farmatodo/20261009T235308/meta.json`), no en octubre. La versión anterior del scraper, al repetir un comercio con un id existente, borraba sus observaciones y su carpeta `raw/`. Así se perdieron las 3.389 observaciones originales del 10 de octubre, que no se pueden recuperar. Esas observaciones quedan **marcadas como descartadas** (no se borran), la ejecución de Farmatodo queda en estado `descartada` y se corrige su hora de inicio. El scraper ya no permite reutilizar un id en línea: cada ejecución crea uno nuevo y nunca borra datos.
- **Ejecución `20261110T223804` de Éxito:** se interrumpió sin registros. Pasa de `parcial` a `fallida`.
- **Productos comparables:** P07, P08 y P10 no están en los tres comercios (correcciones del 11-11) y quedan inactivos. Se agrega **P11** (pestañina Essence I Love Curl, 10 ml, EAN 4059729541833), presente en los tres comercios con la misma regla EAN del Taller 1. Quedan **8 comparables**: P01–P06, P09 y P11. En las 6 ejecuciones válidas por comercio están los 8 (tabla `controles`).

### Validación antes de insertar

`validacion.R` define reglas explícitas: precio numérico y mayor que cero (un precio ausente solo se acepta si el sitio marca el producto como agotado, y queda NULL), comercio, URL, fecha y hora de consulta y SKU presentes, y sin observaciones duplicadas en la ejecución. Las observaciones que no cumplen no se insertan y quedan en la tabla `rechazos` con la regla y el motivo. Después de insertar, se verifica que estén los productos comparables en cada comercio (tabla `controles`).

### Disponibilidad

La base distingue: `disponible`, `agotado` (según el sitio) y `sin dato del sitio` en cada observación. La vista `v_comparables` agrega `no observado` cuando el anuncio no apareció en una ejecución, que no se interpreta como agotado.

### Vistas SQL que usa la aplicación

| Vista | Para qué se usa |
|---|---|
| `v_observaciones` | Observaciones válidas (no descartadas) con los campos estandarizados: marca, tipo de producto, presentación, contenido y unidad normalizados (mL, g, unidad), precio por unidad, disponibilidad y si es comparable. Es la base de los filtros cuando se elige una ejecución específica. |
| `v_ultimo_precio` | Las observaciones de la ejecución válida más reciente de cada comercio. Es la fuente por defecto de indicadores, tabla y gráficos. |
| `v_cambios_precio` | Cambios de precio del mismo anuncio en el mismo comercio entre la ejecución válida más reciente y la anterior. Alimenta el indicador de cambios de la última ejecución. |
| `v_comparables` | Cada producto comparable en cada ejecución válida de cada comercio, con su precio, precio por unidad y disponibilidad (incluye `no observado`). Alimenta el gráfico de evolución, el precio por unidad y la canasta. |
| `v_ejecuciones_validas` | Ejecuciones con datos válidos por comercio, numeradas de la más reciente a la más antigua. |

El detalle de cada columna está en `diccionario_datos.md`.


## La aplicación


- **Filtros** (panel lateral, combinables): comercio (selección múltiple), subcategoría, marca, rango de precio, ejecución, solo promociones, solo comparables y búsqueda por palabras en el nombre o el texto del anuncio. La búsqueda se valida (máximo 50 caracteres; solo letras, números, espacios y `. , - +`) antes de usarse.
- **Resumen:** 6 indicadores calculados con SQL (productos y observaciones por comercio, fecha y estado de la última ejecución, proporción en promoción, mediana del precio, ahorro máximo entre comercios y cambios de precio en la última ejecución), la mediana del precio por subcategoría y 3 gráficos.
- **Productos:** tabla para ordenar y buscar, con descarga en CSV de los datos filtrados.
- **Precio por unidad:** comparación entre comercios en COP por mL o por g, sin mezclar unidades.
- **Cambios de precio:** compara dos ejecuciones (por defecto, las dos más recientes): productos que subieron o bajaron (COP y %), nuevos y que dejaron de observarse, con un umbral ajustable que resalta las variaciones grandes.
- **Canasta:** el usuario elige productos comparables y cantidades. Calcula el costo en cada comercio solo si tiene todos los productos, el costo mínimo comprando cada producto donde es más barato y el ahorro frente a comprar todo en un solo comercio.
- **Actualizar precios:** en segundo plano (`ExtendedTask`), sin bloquear la aplicación. Llama a `ejecutar_scraping()` de `scraper.R`, registra la ejecución, valida, inserta cada comercio en una transacción, tolera la falla de un comercio y muestra un resumen por comercio. Al terminar, refresca indicadores, gráficos y tablas (invalida la caché).
- **Ejecuciones y calidad:** estado de las ejecuciones, control de comparables, rechazos y correcciones.

Cada comercio conserva el mismo color en toda la aplicación (Farmatodo azul, Éxito ocre, Cromantic magenta).

### Gráficos (highcharter)

1. **Evolución del precio** de un producto comparable elegido por el usuario, con una serie por comercio.
2. **Precio por unidad de contenido** de los comparables entre comercios, una unidad a la vez.
3. **Distribución de precios** de la categoría por comercio (diagrama de caja; mínimo, cuartiles y máximo calculados en SQL).
4. **Gráfico libre: ¿qué comercio tiene el precio más bajo en los productos comparables?** Cuenta en cuántos productos comparables cada comercio tiene el precio más bajo (los empates cuentan para todos) y muestra el sobrecosto promedio frente al más barato. Responde la pregunta que se hace un consumidor que no quiere comparar producto por producto: *si voy a un solo comercio, ¿cuál me conviene?*


### Pestañas agregadas en el Taller 4

- **Buscador:** consulta en lenguaje natural. Muestra "Se buscó: …" con la consulta corregida (y permite buscar el texto original), la posición, el puntaje, el comercio, el nombre original, la marca y la presentación extraídas, el último precio observado con su fecha, el precio por unidad (COP por mL, g o unidad), la disponibilidad y el enlace. Marca el anuncio más barato por unidad entre los resultados relevantes, sin mezclar unidades. Permite elegir la estrategia, comparar dos estrategias lado a lado y mostrar 5, 10 o 20 resultados. Combina los filtros del panel lateral.
- **Equivalentes:** para un anuncio, muestra sus propuestas de emparejamiento en los otros comercios, con el puntaje, el precio, el precio por unidad y el estado (propuesta, validada o rechazada). Marca con «sí» la mejor propuesta de cada comercio, sin contar los pares rechazados. Si el anuncio pertenece a un producto validado en las tres tiendas, lo indica y ese producto puede agregarse a la canasta; si está validado solo en dos, lo indica y la canasta no lo acepta.
- **Temas:** composición de cada tema por comercio, precio mediano por tema y comercio, y cruce con la subcategoría que cada comercio asigna. El filtro del panel lateral aplica a las pestañas del Taller 2.

## Hallazgos del Taller 4

1. **La corrección recupera errores como `pestaina essense`**, con resultados de pestañinas Essence. El informe compara esta consulta con la versión literal por estrategia.
2. **Los tonos generan falsos equivalentes, incluso con similitud alta.** Las bases Ruby Rose FS50 y FS10 alcanzaron un puntaje de 0,912 y quedaron rechazadas en la revisión. La pestaña Equivalentes permite comprobar el estado. El polvo suelto Ruby Rose translúcido de 7,5 g quedó validado para la canasta en los tres comercios. Su último precio observado fue COP 30.800 en Éxito y COP 34.500 en Cromantic y Farmatodo.
3. **Los grupos temáticos se parecen más a Cromantic que a Farmatodo.** La tabla cruzada muestra que Cromantic usa más categorías por producto, mientras Farmatodo usa zonas del rostro.

## Hallazgos del Taller 2 (consumidor)


Periodo: ejecuciones `20261009T235308` (9-10 de octubre de 2026; solo Éxito y Cromantic, porque la parte de Farmatodo se descartó) y `20261110T225816` (10 de noviembre de 2026, los tres comercios). Todos se pueden verificar en la aplicación.

1. **Farmatodo tiene el precio más bajo en los 8 productos comparables** (10 de noviembre). En 6 de ellos empata con otro comercio. Éxito y Cromantic tienen el precio más bajo en 6 de 8, con un sobrecosto promedio frente al más barato de 1,72 % y 0,92 %. La mayor diferencia es la pestañina Essence I Love Extreme (P01): $19.000 en Éxito frente a $16.900 en Farmatodo, $2.100 de ahorro. *Verificar en: Resumen, gráfico libre e indicador de ahorro máximo; Precio por unidad.*
2. **Los precios de octubre eran de promoción y en noviembre subieron.** Entre el 9-10 de octubre y el 10 de noviembre, Éxito cambió el precio de 602 de los 2.857 anuncios observados en ambas fechas (484 subieron) y Cromantic el de 119 de 1.076 (112 subieron). Entre los comparables, las bases Essence en barra (P03–P05) pasaron de $14.950 (Cromantic) y $20.930 (Éxito) a $29.900, y la base Catrice mousse (P02) pasó de $17.450 a $34.900 en ambos. *Verificar en: Cambios de precio, con 20261009T235308 como anterior y 20261110T225816 como reciente, y en el gráfico de evolución.*
3. **Una canasta con los 8 comparables (una unidad de cada uno) cuesta lo mismo comprando todo en Farmatodo que repartiendo la compra:** $250.900 en Farmatodo frente a $253.900 en Éxito. En Cromantic no se puede comprar completa porque P03 (base Essence TN120) aparece agotado. Repartir la compra no ahorra nada frente a Farmatodo. *Verificar en: Canasta, ejecución 20261110T225816.*
4. **Las promociones casi solo se ven en Éxito:** el 16,9 % de sus productos con precio estaba en promoción el 10 de noviembre, frente al 0,5 % de Cromantic y el 0 % de Farmatodo. *Verificar en: indicador Productos en promoción, filtrando por comercio.*


## Seguridad


- **Credenciales:** no hay tokens ni secretos en el repositorio. `rsconnect::setAccountInfo()` se ejecuta solo en la consola de R, nunca en un archivo del proyecto. `.Rhistory`, `.RData`, `.Renviron` y `.Rproj.user/` están en `.gitignore`.
- **Consultas parametrizadas:** todo valor que ingresa el usuario va como parámetro (`?`). En el texto SQL solo se insertan los marcadores `?`. Los comodines de `LIKE` se escapan.
- **Validación de entradas:** el texto de búsqueda tiene longitud máxima y caracteres permitidos, y las cantidades de la canasta deben ser enteros entre 1 y 20.
- **Buenas prácticas de scraping:** pausas entre peticiones (2 s en VTEX y 0,3 s en Algolia), reintentos con espera creciente, tope de consultas por ejecución (1.500 en Algolia) y de resultados por búsqueda (2.500 en VTEX).


## Versiones

El lockfile (`renv.lock`) declara R 4.6.1. Para verificar el proyecto se usó R 4.5.3 con shiny 1.14.0, highcharter 0.9.5, DT 0.34.0, RSQLite 3.54.1, DBI 1.4.0, Matrix 1.7.6, stringi 1.8.9, testthat 3.3.2 y jsonlite 2.0.0. No fue posible usar R 4.6 porque shiny 1.14.0 no se distribuye para esa versión en conda-forge. Antes de entregar, conviene ejecutar `renv::snapshot()` en un entorno con R 4.6 para alinear el lockfile.

## Despliegue

App publicada: https://luisafernandaangel.shinyapps.io/taller_4/

Para publicarla de nuevo uso `rsconnect::deployApp(appName = "taller_4")` desde la carpeta `taller_4`. Si sale un error con `renv`, le cambio el nombre a `renv.lock` mientras publico y después lo vuelvo a poner.

Cosas a tener en cuenta:

- Si se actualizan los precios en la página publicada, esos cambios se pierden cuando la app se reinicia.
- Algunas tiendas pueden bloquear las consultas desde el servidor. En ese caso se puede usar el modo sin conexión, que trabaja con los datos ya guardados en `raw`. La actualización en línea funciona en el computador.

