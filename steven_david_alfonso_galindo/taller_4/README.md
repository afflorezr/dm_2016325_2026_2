# Taller 4 · Buscador, emparejamiento y temas en el comparador de perfumes

La aplicación del Taller 2 ahora entiende el texto de los anuncios. Sobre los 3.883 perfumes de La Riviera, Falabella y Farmatodo agrega un buscador en lenguaje natural, un emparejamiento automático de presentaciones entre comercios y una agrupación de la categoría por temas. Todo está hecho en R.

Aplicación publicada: https://ptt228-steven0david-alfonso0galindo.shinyapps.io/comparador-perfumes/

Informe: `taller_4.qmd` y su versión en HTML, `taller_4.html`.

## Qué agrega el Taller 4

- **Buscar.** Se escribe lo que se busca con las propias palabras, con abreviaturas o errores ("dolce gabana ligth blue", "loción para caballero"). La aplicación muestra la consulta corregida ("Se buscó: …") con un enlace para buscar el texto original, y ordena los anuncios con TF-IDF + coseno, con BM25 o con las dos lado a lado, en 5, 10 o 20 resultados. Cada resultado trae la posición, el puntaje, el comercio, el nombre, la marca y la presentación extraídas, el último precio con su fecha, el precio por mL y el enlace. La estrella ★ marca el menor precio por mL entre los resultados relevantes. La búsqueda respeta todos los filtros del panel lateral.
- **Equivalentes.** Al seleccionar un anuncio en *Productos* o en *Buscar*, la aplicación muestra sus equivalentes en los otros comercios, con el puntaje, el precio, el precio por mL y el estado del emparejamiento (propuesta, validada o rechazada).
- **Temas.** Un filtro nuevo en el panel lateral y una pestaña con la composición de cada tema por comercio y su precio típico por mL.
- **Canasta ampliada.** Además de las presentaciones del catálogo, la canasta incluye las presentaciones nuevas que el emparejamiento encontró en los tres comercios y que se validaron a mano.

Todo el procesamiento de texto está en `texto.R`, que usan la aplicación, el informe y las pruebas.

## Cómo ejecutarla en otro computador

1. Abrir `app.R` en RStudio y fijar la carpeta de trabajo en `taller_4` con *Session → Set Working Directory → To Source File Location*.
2. Instalar las versiones exactas de los paquetes:
   ```r
   install.packages("renv")
   renv::restore()
   ```
3. Correr la aplicación:
   ```r
   shiny::runApp()
   ```

La base (`comparador_precios.sqlite`) ya trae las tablas nuevas, y la carpeta `objetos/`, los objetos precalculados, así que la aplicación funciona sin reconstruir nada.

## Cómo reconstruir los objetos

Desde la carpeta `taller_4`:

```r
Rscript reconstruir.R
```

Rehace en unos 5 segundos, a partir de la base, los documentos de texto, los atributos extraídos, el diccionario de marcas, el índice del buscador (TF-IDF y BM25), los pares y grupos del emparejamiento y la asignación de temas. Escribe las tablas nuevas en la base y los objetos en `objetos/`. Las revisiones a mano de `revision/` se vuelven a aplicar cada vez, así que no se pierden.

Cuando la base recibe anuncios nuevos, el botón **Actualizar precios** de la aplicación corre el scraper, el procesamiento del Taller 2 y luego esta misma reconstrucción, y la aplicación recarga los objetos sin reiniciarse.

Los temas se ajustan una sola vez y se guardan en `objetos/temas.rds`, junto con el análisis con el que se escogió k, para que no cambien de nombre ni de contenido con cada actualización: las reconstrucciones solo asignan cada anuncio al tema más cercano. Para volver a ajustarlos:

```r
Rscript -e 'source("reconstruir.R"); reconstruir_objetos(reajustar_temas = TRUE)'
```

`preparar_revisiones.R` escribe las plantillas de las revisiones a mano (muestras con semilla fija). Se corrió una vez y no sobrescribe archivos que ya existen.

## Pruebas

Desde la carpeta `taller_4`:

```r
Rscript -e 'testthat::test_dir("tests")'
```

`tests/test_taller4.R` agrega siete pruebas con datos pequeños, nunca con la base de la entrega: la normalización de un texto con HTML, tildes y mayúsculas; el contenido de un paquete múltiple ("Pack x 3 de 200 g" da 600 g y 3 unidades) y que "N° 5 L'Eau" no se lea como 5 litros; la corrección de una palabra mal escrita y la no corrección de una marca, un número o una palabra válida; que en un corpus pequeño el documento con los términos de la consulta quede primero con las dos estrategias; que el emparejamiento rechace dos anuncios casi idénticos de 400 mL y 700 mL; que el menor precio por unidad no mezcle unidades; y la normalización del EAN y los estados de los pares. Las pruebas del Taller 2 (`tests/test_taller2.R`) siguen pasando.

## Informe

```r
quarto render taller_4.qmd
```

El informe llama a las mismas funciones de `texto.R` y `db.R` que la aplicación y lee los objetos que deja `reconstruir.R`.

## Estructura de archivos

| Archivo | Contenido |
|---|---|
| `app.R` | Interfaz y servidor. Pestañas del Taller 2 más *Buscar* y *Temas*, equivalentes y filtro de tema |
| `db.R` | Conexión y todas las consultas, con parámetros |
| `texto.R` | **Nuevo.** Normalización, extracción de atributos, diccionario de marcas, corrección de consultas, TF-IDF, BM25, ranking, emparejamiento y temas |
| `reconstruir.R` | **Nuevo.** Reconstruye con un comando todos los objetos precalculados |
| `preparar_revisiones.R` | **Nuevo.** Plantillas de las revisiones a mano |
| `corregir_ean_riviera.R` | **Nuevo.** Recupera de `raw/` el EAN de La Riviera, que la base del Taller 2 no tenía |
| `taller_4.qmd`, `taller_4.html` | **Nuevo.** Informe reproducible |
| `evaluacion_consultas.csv` | **Nuevo.** Marcas de relevancia de los 5 primeros resultados de cada consulta y estrategia |
| `revision/` | **Nuevo.** Revisiones a mano: atributos, pares, grupos, nombres de los temas, consultas, criterio de relevancia y hoja de trabajo de la evaluación del buscador |
| `objetos/` | **Nuevo.** Objetos precalculados (`.rds`) |
| `sql/migracion_t4.sql` | **Nuevo.** Tablas, índices y vista del Taller 4 |
| `scraper.R` | Scraper. En el Taller 4 guarda también el EAN de La Riviera |
| `validacion.R`, `procesamiento.R` | Validación con pointblank y estandarización (talleres 1 y 2) |
| `correcciones_t2.R`, `corregir_joyas.R`, `corregir_falabella.R`, `corregir_rechazos.R` | Correcciones de la base del Taller 2 |
| `sql/esquema.sql`, `sql/migracion_t2.sql` | Esquema y migración de los talleres anteriores |
| `datos/catalogo_comparables.csv` | Catálogo de presentaciones comparables |
| `comparador_precios.sqlite` | Base de datos, con las tablas nuevas |
| `diccionario_datos.md` | Cada tabla, vista y columna, incluidas las del Taller 4 |
| `raw/` | Copias crudas de cada consulta, por comercio y fecha |
| `tests/` | Pruebas con testthat |
| `renv.lock` | Versiones de los paquetes |

## Cambios frente al Taller 2

- **Retroalimentación: colores fijos por comercio.** El diagrama de cajas del *Resumen* asignaba los colores por el orden de las cajas. Ahora todos los gráficos toman el color por el nombre del comercio, de una sola paleta (`COLORES_COMERCIO` en `db.R`): La Riviera verde, Falabella naranja y Farmatodo morado.
- **EAN de La Riviera.** La base del Taller 2 no tenía el código de barras de La Riviera. `corregir_ean_riviera.R` lo recuperó de `raw/` para 780 de sus 788 anuncios y dejó cada cambio en la tabla `correcciones`. El scraper ahora lo guarda. Solo se usa como referencia para evaluar el emparejamiento.
- **Actualización.** El botón *Actualizar precios* también reconstruye los objetos de texto.

## Despliegue

La aplicación está publicada en shinyapps.io, en la misma dirección del Taller 2. Las credenciales se configuraron en la consola con `rsconnect::setAccountInfo()` y no están en ningún archivo del proyecto. Para publicarla, desde la carpeta `taller_4`:

```r
rsconnect::deployApp(appName = "comparador-perfumes", forceUpdate = TRUE)
```

`forceUpdate = TRUE` reemplaza la aplicación que ya tiene ese nombre (la del Taller 2), así que la dirección no cambia. Los paquetes que se instalan en el servidor salen de `renv.lock`.

En la plataforma gratuita los cambios en la base no se conservan cuando el servidor se reinicia, y los comercios suelen bloquear las consultas desde servidores en la nube. Por eso, en la versión publicada, la actualización en línea puede fallar: la aplicación lo informa y ofrece el modo sin conexión, que reprocesa `raw/`.

## Hallazgos

Datos de la ejecución del 10/11/2026 (`20261110T180740`). Precios en pesos colombianos.

**1. El emparejamiento casi cuadruplica la canasta comparable, y Falabella sigue siendo la más barata.** En el Taller 2 la canasta dependía del catálogo hecho a mano: 21 presentaciones con precio en los tres comercios en noviembre. El emparejamiento encontró 68 presentaciones nuevas en los tres comercios (y 348 en al menos dos); 62 se confirmaron a mano y 57 de ellas tienen precio en los tres en noviembre, así que la canasta pasa a 78 presentaciones. Una unidad de cada una cuesta $29.211.880 en Falabella, un 21 % menos que en La Riviera ($37.065.600) o en Farmatodo ($37.068.240), y Falabella tiene el menor precio en 58 de las 78. Con solo el catálogo, Farmatodo era el segundo más barato; con la canasta ampliada empata con La Riviera. Se ve en la pestaña *Canasta*, con el grupo "Emparejamiento automático", y en la sección 4.4 del informe.

**2. El buscador encuentra el perfume, pero confunde sus versiones y presentaciones.** En las ocho consultas evaluadas, con las dos estrategias el primer resultado es relevante en todas las que tienen respuesta (MRR@5 = 0,875, el máximo posible); los errores vienen después. BM25 (Precision@5 = 0,625) acierta más cuando la consulta pide género o concentración, pero no castiga las palabras de más: con "versace eros parfum 100 ml" pone el Eros Flame en el segundo lugar. TF-IDF (0,575) sí las castiga, pero sube anuncios cortos a los que les falta "parfum" o "para hombre". La estrella del menor precio hereda el problema: en "good girl 50 ml" cae en otra versión o en otro tamaño. Se ve en la pestaña *Buscar*, con las dos estrategias lado a lado.

**3. En La Riviera el filtro de género casi no sirve, y los temas lo suplen.** La Riviera casi nunca escribe el género en el nombre: 636 de sus 746 anuncios no tienen subcategoría de hombre, mujer o unisex en el filtro del Taller 2, y 277 (37 %) caen en el tema *Eau de parfum sin género en el nombre*, contra el 5 % de Falabella. Se ve en la pestaña *Temas*, en el gráfico de composición por comercio, y con el filtro de subcategoría del panel lateral.

**4. El precio típico de un tema depende de qué marcas vende cada comercio.** En el tema *Extractos de perfume*, la mediana de La Riviera es de $14.967 por mL, cinco veces la de Falabella ($2.975) y más de cuatro veces la de Farmatodo ($3.440). No es que La Riviera cobre más por lo mismo: en ese tema tiene casas de nicho que Falabella y Farmatodo casi no venden, como Regalien (50 mL a $1.399.900) o Senzatto (30 mL a $449.000). Se ve en la pestaña *Temas*, en el gráfico de precio típico, y filtrando el tema en *Productos*.

Estos resultados describen una fecha y la categoría de perfumes de tres comercios. Los temas se construyen solo con los nombres, que son cortos, así que reflejan más la forma de escribir de cada comercio (concentración y género) que el olor o el estilo del perfume.
