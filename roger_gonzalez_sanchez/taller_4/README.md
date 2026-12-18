# Taller 4 · Minería de texto en el comparador de precios (Shiny)

Minería de Datos, Universidad Nacional de Colombia. Roger González Sánchez.

- **Lenguaje:** R. Aplicación Shiny + bslib, documento en Quarto y pruebas con testthat.
- **Categoría:** medicamentos para alergias y síntomas respiratorios (la misma de los talleres 1 y 2).
- **Comercios:** Farmatodo, Cruz Verde y La Rebaja.
- **Base:** `comparador_precios.sqlite` del Taller 2, con las tablas nuevas del Taller 4. No se volvió a ejecutar el scraper.

## Aplicación publicada

**https://ndb7gu-roger-gonzalez0sanchez.shinyapps.io/comparador_precios_t4/**

La versión del Taller 2 sigue en https://ndb7gu-roger-gonzalez0sanchez.shinyapps.io/comparador_precios/.

## Qué agrega el Taller 4

| Pestaña | Qué hace |
|---|---|
| **Buscador** | Búsqueda en lenguaje natural con corrección de errores («Se buscó: …» y enlace para buscar el texto original). Tres estrategias (TF-IDF + coseno, BM25 e híbrida), una sola o dos lado a lado, 5, 10 o 20 resultados, y los filtros del panel lateral. Cada resultado trae puntaje, comercio, nombre original, marca y presentación extraídas, último precio con su fecha, precio por unidad de contenido y enlace; ★ marca el menor precio por unidad sin mezclar unidades. |
| **Equivalentes** | Para un anuncio, sus equivalentes propuestos en los otros comercios con puntaje, precio, precio unitario y estado (propuesta, validada o rechazada), con botones para validar o rechazar. |
| **Temas** | Grupos encontrados con k-means esférico sobre el TF-IDF del texto: gráfico interactivo con la composición por comercio y el precio mediano, términos y ejemplos de cada tema, y la tabla cruzada con las subcategorías de cada comercio. El tema también es un filtro del panel lateral. |
| **Canasta** | Además de los 8 comparables, los productos con emparejamientos validados en los tres comercios («Emparejado: …»). |

Se conservan todas las funcionalidades del Taller 2 (resumen, gráficos, productos, cambios de precio, canasta y actualización).

## Estructura de archivos (lo nuevo está marcado con ★)

```
taller_4/
├── global.R, ui.R, server.R   app del Taller 2 ampliada (★ Buscador, Equivalentes, Temas, canasta ampliada)
├── db.R                       acceso a datos (★ consultas del corpus, emparejamientos, temas)
├── ★ texto.R                  normalización, atributos, corrección, vectorización, ranking,
│                              emparejamiento, temas y métricas (lo usan la app, el script, el documento y las pruebas)
├── ★ construir_objetos.R      reconstruye con un solo comando todos los objetos precalculados
├── ★ taller_4.qmd / taller_4.html   documento reproducible
├── ★ consultas_evaluacion.csv las 8 consultas y su criterio de relevancia (escritos antes de ver resultados)
├── ★ evaluacion_consultas.csv marcas de relevancia: consulta, estrategia, posicion, id_anuncio, relevante
├── ★ pares_revisados.csv      pares de emparejamiento revisados a mano
├── ★ revision/                revisiones a mano: atributos, relevancia, pares y nombres de temas
├── ★ objetos/                 indice_texto.rds (buscador), resultados_construccion.rds (documento)
├── ★ sql/esquema_taller4.sql  tablas y vista nuevas
├── actualizacion.R, validacion.R, analisis.R, presentacion.R, scraper.R, R/   del Taller 2
├── comparador_precios.sqlite  base con las tablas nuevas
├── raw/                       copias crudas (modo sin conexión y EAN de La Rebaja para evaluar)
├── tests/                     pruebas del Taller 2 + ★ test_texto.R
├── renv.lock                  versiones fijas (no se agregaron paquetes: Matrix y stringi ya estaban)
└── README.md
```

Tablas nuevas de la base (no se modificó ninguna tabla ni texto de los talleres anteriores): `corpus_texto`, `atributos_texto`, `marcas_gazetteer`, `marcas_unificadas`, `emparejamientos_auto`, `referencia_emparejamiento` (solo evaluación), `temas`, `temas_anuncios`, `corpus_excluidos` y la vista `v_anuncios_texto`. Ver `diccionario_datos.md`.

## Instalación

Requisitos: R 4.4 o superior, RStudio (trae Quarto) o Quarto 1.4+.

```r
install.packages("renv")
renv::restore()
```

## Reconstruir los objetos precalculados (un solo comando)

Desde la carpeta `taller_4/`:

```bash
Rscript construir_objetos.R            # todo (1 a 3 minutos)
Rscript construir_objetos.R --rapido   # igual, sin el conteo de excluidos desde raw/
```

Lee la base (no consulta los sitios), escribe las tablas nuevas, `objetos/indice_texto.rds`, `objetos/resultados_construccion.rds` y `objetos/hallazgos_borrador.md`, y arma `evaluacion_consultas.csv` y `pares_revisados.csv` a partir de los archivos de `revision/`.

## Ejecutar la aplicación

Abrir `taller_4.Rproj` en RStudio, abrir `server.R` y pulsar **Run App**, o en la consola: `shiny::runApp()`.

Si faltan los objetos precalculados, el Buscador lo dice y pide ejecutar `construir_objetos.R`.

## Documento

```bash
quarto render taller_4.qmd
```

## Pruebas

```bash
Rscript -e 'testthat::test_dir("tests")'
```

`tests/test_texto.R` (nuevas, con textos pequeños de ejemplo): normalización de HTML, tildes y mayúsculas; contenido de paquetes múltiples («Pack x 3 de 200 g» = 600 g y 3 unidades); corrección de una errata sin corregir marcas ni números; el documento con los términos de la consulta queda primero en las tres estrategias; el emparejamiento rechaza 400 ml frente a 700 ml; unificación de marcas con Levenshtein; menor precio por unidad sin mezclar unidades. Las pruebas del Taller 2 siguen en la carpeta; se corrigió `abrir_conexion()` en `db.R` para aceptar el argumento `crear` que ya usaba `tests/helper-cargar.R`.

## Revisiones a mano

| Archivo | Contenido |
|---|---|
| `revision/referencia_atributos.csv` | Referencia de la extracción: los anuncios comparables y 30 anuncios aleatorios con su marca, contenido, unidades y variante revisados. |
| `revision/juicios_relevancia.csv` | Relevancia (1 o 0) de cada anuncio que quedó entre los 5 primeros de alguna estrategia, según el criterio de cada consulta. |
| `revision/pares_revisados.csv` | Pares del emparejamiento revisados (puntaje alto, cerca del umbral, desacuerdo con el EAN y productos completos en los tres comercios), con `correcto` = 1 o 0. |
| `revision/nombres_temas.csv` | Nombre de cada tema. |

## Hallazgos

Cada conclusión se puede comprobar en la aplicación publicada.

1. **El emparejamiento automático amplía la comparación más allá de los 8 comparables.** Con un umbral de similitud de 0,35 el método propone 350 pares; frente a la referencia (comparables y EAN) logra precisión 0,95, exhaustividad 0,86 y F1 0,90, y 35 de los 36 pares revisados fuera de los comparables son el mismo producto. Sin contar los 8 comparables, 70 productos quedan disponibles en los tres comercios y 189 en al menos dos. *Dónde verlo:* pestaña Equivalentes (por ejemplo, Advil Gripa Max 400 mg x 6 cápsulas de Farmatodo) y la tabla «Cobertura del emparejamiento automático».
2. **Cruz Verde es la más barata también con la canasta ampliada.** Con los 4 productos nuevos validados en los tres comercios (Descongel Gripa x 10, Advil Gripa Max x 6, Fluimucil 200 mg x 10 sobres y Pax Día x 6 sobres), una unidad de cada uno cuesta $59.065 en Cruz Verde y $71.000 en Farmatodo (20 % más); en La Rebaja no se puede calcular porque el Fluimucil 200 mg y el Pax Día aparecen agotados o sin precio en esa ejecución. Con los 58 productos nuevos que tienen los tres pares propuestos (sin validar) la diferencia se mantiene: $2.473.042 en Cruz Verde frente a $2.562.100 en Farmatodo (3,6 % más). *Dónde verlo:* Canasta, ejecución del 14/11/2026, productos «Emparejado: …».
3. **La estrategia híbrida es la mejor y las tres fallan con el lenguaje coloquial.** Precision@5 y MRR@5 en las 8 consultas: híbrida 0,65 y 0,875; TF-IDF 0,60 y 0,875; BM25 0,55 y 0,81 (los promedios incluyen «protector solar spf 50», donde las tres responden correctamente que no hay anuncios relevantes). La híbrida gana en la consulta con errores («alegra fexofenadna 120»: 4 de 5 relevantes frente a 3 con TF-IDF y 2 con BM25) y en la abreviatura «jbe para la tos» (4 frente a 3). En «algo para la nariz tapada» las tres aciertan solo 1 de 5, porque los anuncios dicen descongestionante u oximetazolina y no nariz tapada. *Dónde verlo:* Buscador, con dos estrategias lado a lado.
4. **Cada comercio organiza la categoría con otro criterio.** La Rebaja agrupa 142 anuncios de 10 temas distintos en «Medicamentos con fórmula médica» (inhaladores, montelukast y antihistamínicos juntos); Cruz Verde pone los antihistamínicos en «Gripa y tos» (24 anuncios) y solo 2 anuncios en «Alergias»; Farmatodo reparte los productos Vick entre cinco clases. Los temas que salen del texto, en cambio, agrupan por tipo de producto (loratadina, inhaladores, jarabes para la tos, garganta). *Dónde verlo:* Temas, tabla «Tema frente a la subcategoría de cada comercio».

## Seguridad

- No hay credenciales en el repositorio (`.Renviron` y `rsconnect/` están en `.gitignore`).
- La consulta del buscador pasa por `validar_busqueda()` (máximo 60 caracteres y caracteres permitidos); el ranking se hace en R sobre el índice, sin SQL con texto del usuario. Las consultas a la base usan marcadores `?`.
- El EAN, el registro INVIMA, el SKU y la correspondencia manual no se usan como entrada del emparejamiento: solo en `referencia_emparejamiento` para evaluarlo.

## Declaración de uso de inteligencia artificial

Herramientas usadas: Kiro (agente de programación con modelos Claude de Anthropic). El detalle del uso se envió por correo al profesor.
