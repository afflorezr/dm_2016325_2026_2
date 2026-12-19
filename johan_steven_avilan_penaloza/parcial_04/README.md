# Taller 4 — Minería de texto en el comparador de precios: primeros auxilios y curación

**Autor:** Johan Steven Avilan Peñaloza  
**Curso:** Minería de Datos (2016325)  
**Lenguaje:** R (Shiny). Scraping, acceso a datos, procesamiento de texto, aplicación, documento y pruebas están en R.

Este taller amplía la aplicación del Taller 2 (Farmatodo, La Rebaja y Locatel) con tres funcionalidades construidas solo con el texto de los anuncios:

1. **Buscador en lenguaje natural** (pestaña *Buscador*): el usuario escribe con sus palabras («alchol 700 ml», «curitas para niños») y recibe los anuncios de los tres comercios ordenados por relevancia, con el último precio observado (y su fecha), el precio por unidad de contenido y la opción más barata por unidad marcada con ★, sin mezclar unidades. Tres estrategias: TF-IDF de palabras con coseno, BM25 e híbrida (n-gramas de caracteres + sinónimos + atributos), una sola o lado a lado; 5, 10 o 20 resultados; corrección de errores de digitación con la opción de buscar el texto original; combinable con los filtros del panel lateral del Taller 2 y con los temas.
2. **Emparejamiento automático del mismo producto entre comercios** (pestaña *Equivalentes*, y debajo de los resultados del buscador): similitud coseno sobre n-gramas de caracteres + reglas sobre marca, contenido, unidades y variante extraídos del texto. **No usa EAN, registro INVIMA, SKU ni la correspondencia manual** (solo sirven para evaluar). Los pares se pueden validar o rechazar, y los productos con pares validados en los tres comercios se agregan a la **canasta**.
3. **Agrupación por temas** (pestaña *Temas*): k-means esférico sobre TF-IDF de los nombres, con nombre para cada tema, composición por comercio, precio típico y tabla cruzada con las subcategorías de cada comercio. Los temas también filtran el buscador.

Se conservan todas las funcionalidades del Taller 2: dashboard (*Resumen*), *Cambios de precio*, *Canasta* y *Actualización* (ver `README_taller_2.md`).

## Aplicación publicada

**https://1bat7z-johan-avilan.shinyapps.io/comparador-precios/**

En shinyapps.io los cambios a la base (validar o rechazar pares, actualizar precios) no se conservan al reiniciar la aplicación, y la actualización en línea funciona solo localmente (los comercios bloquean los servidores de despliegue); en el servidor use el modo sin conexión.

## Cómo reconstruir los objetos, ejecutar la aplicación y correr las pruebas

Requiere R 4.1 o superior (en Windows, R 4.2 o superior para que las rutas con tilde, como `Minería`, se lean en UTF-8). Todos los comandos se ejecutan **desde la raíz del repositorio** (por ejemplo `C:/Users/HP/Documents/2026-2/Minería/dm_2016325_2026_2`), y ninguno usa `setwd()` ni rutas absolutas. En la consola de RStudio, con ese directorio de trabajo:

```r
renv::restore(lockfile = "johan_steven_avilan_penaloza/parcial_04/renv.lock")   # versiones fijas de renv.lock; no hay paquetes nuevos

source("johan_steven_avilan_penaloza/parcial_04/construir_objetos.R")          # reconstruye los objetos (~15 s)
shiny::runApp("johan_steven_avilan_penaloza/parcial_04")                       # ejecuta la aplicación
testthat::test_dir("johan_steven_avilan_penaloza/parcial_04/tests")            # 84 verificaciones: 51 del Taller 2 + 33 del Taller 4
rmarkdown::render("johan_steven_avilan_penaloza/parcial_04/taller_4.Rmd")      # documento reproducible -> taller_4.html
```

Desde una terminal en la misma raíz funciona igual: `Rscript johan_steven_avilan_penaloza/parcial_04/construir_objetos.R`. `construir_objetos.R` encuentra su propia carpeta; `runApp`, `test_dir` y `render` se ubican en la carpeta de la aplicación, de las pruebas y del documento, así que los comandos también funcionan si el directorio de trabajo es `parcial_04/` (quitando el prefijo de la ruta).

`construir_objetos.R` crea o reemplaza, a partir de la base, las tablas `corpus_texto`, `atributos_texto`, `emparejamientos_auto`, `candidatos_emparejamiento`, `productos_auto`, `temas` y `temas_anuncio`, las vistas `v_ultimo_precio_texto` y `v_canasta`, y el archivo `objetos_texto.rds` (vocabularios, matrices dispersas TF-IDF/BM25/n-gramas, modelo de temas). No modifica ninguna columna de los talleres anteriores. Lee `revisiones/pares_revisados.csv` para fijar el estado de los pares revisados a mano.

**Actualización de las representaciones.** La aplicación carga `objetos_texto.rds` al iniciar y no reconstruye nada en cada búsqueda (una consulta tarda unos 5 ms). El objeto guarda una firma del corpus; cuando el botón de actualización del Taller 2 inserta anuncios nuevos, la aplicación detecta el cambio de firma y reconstruye los objetos en modo rápido (conserva el número de temas). Para un reajuste completo, ejecute `construir_objetos.R`.

## Estructura de archivos (nuevos en negrita)

```text
johan_steven_avilan_penaloza/parcial_04/
├── app.R                       # Interfaz Shiny: Taller 2 + Buscador, Equivalentes y Temas
├── db.R                        # Acceso a datos (Taller 2 + consultas de las funciones nuevas)
├── texto.R                     # **Normalización, atributos, corrección, vectorización, ranking, emparejamiento y temas**
├── construir_objetos.R         # **Reconstruye con un comando todos los objetos precalculados**
├── objetos_texto.rds           # **Objetos precalculados del buscador, el emparejamiento y los temas**
├── taller_4.Rmd / taller_4.html# **Documento reproducible**
├── evaluacion_consultas.csv    # **Marcas de relevancia (consulta, estrategia, posición, anuncio, relevante)**
├── revisiones/
│   ├── consultas.csv           # **Consultas de evaluación y criterio de relevancia**
│   ├── pares_revisados.csv     # **106 pares propuestos revisados a mano**
│   └── referencia_atributos.csv# **Referencia de atributos: 24 comparables + 30 anuncios aleatorios**
├── scraper.R, validacion.R, esquema.R   # Taller 1 y 2 (sin cambios)
├── comparador_precios.sqlite   # Base con las tablas nuevas
├── diccionario_datos.md        # Tablas y vistas (incluye las nuevas)
├── comparables.csv, raw/       # Taller 1 y 2
├── tests/                      # testthat (test_texto.R es nuevo)
├── renv.lock
├── README.md                   # Este archivo
└── README_taller_2.md          # README del Taller 2 (origen de los datos, validación, vistas)
```

## Resultados principales (detalle en `taller_4.html`)

| Componente | Resultado |
|---|---|
| Corpus | 625 anuncios (154 Farmatodo, 167 La Rebaja, 304 Locatel); 84 excluidos en talleres anteriores. Farmatodo no tiene descripción |
| Atributos con reglas (54 anuncios de referencia) | marca 94 %, contenido y unidad 91 %, unidades del paquete 100 %, variante 96 % |
| Emparejamiento (umbral 0,40) | precisión 0,77, exhaustividad 0,71, F1 0,74 contra comparables + EAN; F1 0,84 con la referencia revisada. Sin las reglas de atributos el F1 baja a 0,47 |
| Revisión manual | 106 pares fuera de la referencia: 78 correctos (74 %) |
| Buscador (9 consultas de la categoría) | Precision@5 / MRR@5: TF-IDF 0,82 / 0,89; BM25 0,82 / 0,89; híbrida 0,87 / 1,00 |
| Temas | 14 grupos (k-means esférico, silueta + interpretabilidad) |

## Hallazgos

Verificables en la aplicación publicada.

1. **El emparejamiento automático amplía la comparación de 8 a 92 productos presentes en al menos dos comercios** (84 nuevos), y a **18 productos en los tres comercios** (12 nuevos). Con la canasta ampliada (8 comparables + 12 emparejados, una unidad de cada uno, captura del 13 de noviembre de 2026), **Farmatodo cuesta COP 369.745 frente a 466.805 en Locatel (20,8 % menos)** y 481.240 en La Rebaja a precios publicados, aunque en La Rebaja seis de esos productos figuraban agotados. Repartir la compra entre comercios ahorra solo COP 360 frente a comprar todo en Farmatodo. *Verificación:* pestaña **Canasta**, elegir los 20 productos, captura 2026-11-13, desmarcar «Contar solo productos disponibles»; la pestaña **Equivalentes** muestra los conteos.
2. **El buscador falla con sinónimos si no se le enseñan.** Para «yodo para heridas», TF-IDF y BM25 no devuelven ningún antiséptico yodado (Precision@5 = 0): la palabra «yodo» no aparece en ningún anuncio y el ranking queda guiado por «heridas», que se repite en descripciones de curas y apósitos de Locatel. La estrategia híbrida, con un diccionario pequeño de sinónimos, devuelve yodopovidona e Isodine (Precision@5 = 0,8). En cambio, los errores de digitación («alchol antiseptco») se resuelven bien en las tres estrategias gracias a la corrección. *Verificación:* **Buscador**, consulta «yodo para heridas», «Las tres lado a lado».
3. **Cada comercio organiza la categoría de forma distinta.** Farmatodo usa solo cuatro páginas y pone curitas, cintas microporosas, algodón y botiquines en la misma («curitas, algodones, adhesivos y botiquín»); los temas automáticos los separan. Los temas coinciden con la subcategoría del sitio en el 80 % de los anuncios, pero solo en el 41 % con la subcategoría común del Taller 2, porque esta junta esparadrapos y cintas microporosas que el texto separa. *Verificación:* pestaña **Temas**, tabla cruzada por comercio.
4. **El EAN no es una referencia perfecta.** De los 11 pares en que el método y el EAN no coinciden, 5 eran el mismo producto (por ejemplo, Isodine solución 120 mL o Esparadrapo Leukoplast tela 1 x 5 yd) y La Rebaja repite un mismo EAN en «CAJA X 100» y «CAJA X 1». *Verificación:* **Equivalentes**, anuncio «La Rebaja: ISODINE SOLUCION».

## Limitaciones

- Los nombres son textos muy cortos (mediana de 6 palabras) y Farmatodo no publica descripción: un dato que falta en el nombre (largo de una cinta, color, cantidad de sobres) no se puede extraer ni se inventa.
- Las reglas de atributos tienen errores conocidos (vendas «6x5» sin unidades, marca del sitio distinta de la del texto); ver la sección 3.2 del documento.
- El diccionario de sinónimos y de líneas de producto es pequeño y está hecho para esta categoría.
- Los temas incluyen un grupo mixto de anuncios con pocas palabras compartidas.
- Los precios son los del momento de cada captura; la canasta no incluye envío ni condiciones de las promociones.

## Seguridad y buenas prácticas

- Sin credenciales en el repositorio; `.gitignore` excluye `.Renviron` y `rsconnect/`. El token de shinyapps.io se configura en la consola con `rsconnect::setAccountInfo()`.
- Consultas parametrizadas; el texto de búsqueda se limpia (longitud y caracteres permitidos) antes de usarse.
- Matrices dispersas (`Matrix`), vocabulario limitado por frecuencia de documento; ningún archivo supera 100 MB; no se usan API de pago ni servicios externos.

## Declaración de uso de inteligencia artificial

Usé **Claude (Anthropic)** como asistente de programación en este taller: para diseñar y escribir el módulo `texto.R`, el script de reconstrucción, las pestañas nuevas de la aplicación, las pruebas, el documento `taller_4.Rmd` y este README. Las revisiones a mano (pares emparejados, referencia de atributos y marcas de relevancia) tuvieron una primera revisión asistida que verifiqué anuncio por anuncio. Soy responsable de todo el código y las marcas entregadas y puedo explicarlos.
