# Observatorio de precios dermatológicos · Taller 4

Sebastián Orlando Olarte Rincón · Minería de Datos 2016325 · Universidad Nacional de Colombia

**Aplicación del Taller 4** · Pendiente de despliegue. La versión anterior está en [Taller 2](https://6mqo1q-sebastian0orlando-olarte0rincon.shinyapps.io/observatorio-precios-dermatologicos/).

## Ejecución

Abrir taller_4.Rproj en RStudio con R 4.5.1. El proyecto conserva el índice y la base listos para uso local. Para instalar las versiones registradas en un entorno limpio, ejecutar `install.packages("renv")` si hace falta y `renv::restore(prompt=FALSE)`.

| Operación | Comando desde la consola de R |
|---|---|
| Abrir el comparador | `shiny::runApp(".",launch.browser=TRUE)` |
| Reconstruir índice, grupos y tablas desde SQLite | `source("reconstruir.R",encoding="UTF-8")` |
| Pruebas con datos pequeños | `source("ejecutar_pruebas.R",encoding="UTF-8")` |
| Integridad y recorrido de la app local | `source("verificar.R",encoding="UTF-8")` |
| Revisar juicios en el equipo local | `source("revision.R",encoding="UTF-8")` |
| Reconstruir, probar y renderizar | `source("finalizar.R",encoding="UTF-8")` |
| Desplegar con la cuenta de shinyapps.io configurada | `source("publicar.R",encoding="UTF-8")` |

Cerrar la app antes de reconstruir. Para renderizar se necesita Pandoc, incluido en RStudio. La actualización sin conexión extrae capturas.zip en raw/ al primer uso. Reservar 600 MB de disco para el histórico. El modo en línea requiere acceso a las tiendas y escritura en SQLite. En shinyapps.io las escrituras locales pueden perderse al reiniciar. Conservar una copia de la base antes de actualizar. Si cambian anuncios o rankings se debe renovar la referencia de evaluación.

## Diseño y evaluación

La aplicación conserva los paneles del Taller 2. Buscador usa los filtros laterales y permite seleccionar un resultado para comparar sus equivalencias. El precio unitario se calcula con la cantidad normalizada. Los productos sin contenido verificable no reciben precio por unidad. Las ofertas pueden tener fechas distintas.

texto.R comparte normalización, extracción, corrección, representación, búsqueda y pares entre la aplicación y el informe. modelo.R compone el corpus, los grupos, las tablas y la evaluación. triadas.R exige tres enlaces validados para ampliar la canasta. Los precios y los identificadores de referencia quedan fuera de la similitud. El panel muestra los estados de las propuestas.

Las etiquetas iniciales fueron propuestas con asistencia de IA. El estudiante completó las 150 revisiones (80 posiciones de búsqueda, 16 pares y 54 referencias de atributos), registradas en los CSV. Cuatro etiquetas se corrigieron tras contrastar marca y tamaño con el criterio, con autorización del estudiante. El par de acetato de aluminio de 120 mL fue confirmado por el estudiante, aunque existe incertidumbre sobre la variante Winthrop y el pH. revision.R permite revisar las etiquetas si cambia el corpus. Ejecutar finalizar.R para actualizar métricas y tablas. El informe contrasta el orden de los anuncios con el archivo de evaluación. Las observaciones proceden de las capturas del Taller 2. La implementación, el diagnóstico y el informe se prepararon con asistencia de ChatGPT.

## Hallazgos

1. Al buscar **Virex 15 g** sin filtros, BM25 recupera tres presentaciones correctas en las cinco primeras posiciones y TF-IDF dos. En TF-IDF aparece una de 30 g en el tercer lugar.
2. **Aciclovir Genfar 5% 15 g** produce los tres comercios correctos en las primeras posiciones de BM25. TF-IDF ubica Cicloferin en la tercera posición. Compartir el principio activo no garantiza que el laboratorio coincida.
3. Los 464 anuncios incluyen 448 con cantidad calculable. Los restantes 16 conservan el precio del envase sin imputar el unitario.
4. El tema clotrimazol y crema agrupa 32 anuncios. Cafam aporta 7, Cruz Verde 13 y La Rebaja 12. La etiqueta general Dermatológicos de las dos primeras no distingue este grupo de otros principios activos.
5. Se generaron 16 pares adicionales, todos validados por el estudiante, y ninguna nueva tríada completa. Uno presenta incertidumbre documental (Winthrop/pH); con criterio conservador la proporción de aciertos sería 93,75 %. La canasta conserva sus ocho presentaciones históricas. No se extrapolan ahorros a productos sin cobertura completa.

## Publicación

El despliegue utiliza un nombre distinto al del Taller 2. publicar.R prepara las dependencias desde las bibliotecas instaladas (las versiones probadas se fijan en renv.lock) y registra la URL pública al confirmar la publicación. rsconnect es una herramienta de publicación del equipo local. Entregar esta carpeta en olarte_rincon_sebastian_orlando/taller_4/ mediante PR al repositorio del curso, sin credenciales, carpetas de entorno ni archivos temporales.

## Cambios derivados de la retroalimentación del Taller 2

La barra lateral expone Solo comparables y conserva la exclusión inversa en los filtros avanzados. Las consultas de ausencias, búsqueda y canasta se ejecutan desde db.R. Antes de insertar observaciones, validacion.R identifica precios y cantidades inválidas con checkmate y ejecuta el control de positividad por lote de pointblank cuando está instalado. checkmate está incluido en renv.lock y fue probado. pointblank es una comprobación adicional opcional; para habilitarla, ejecutar install.packages("pointblank") y repetir las pruebas. No estuvo instalado en el entorno de desarrollo. Los rechazos se conservan con su motivo.

## Declaración de uso de inteligencia artificial

ChatGPT trabajó sobre la copia de la aplicación y las capturas existentes de Cafam, Cruz Verde y La Rebaja. Generó funciones de extracción, los dos motores de búsqueda, el emparejamiento, el agrupamiento, las pruebas y el borrador del informe. También propuso etiquetas de relevancia y revisó textos de pares y atributos. El campo origen registra las confirmaciones humanas realizadas por el estudiante. ChatGPT detectó posteriormente cuatro etiquetas inconsistentes y las corrigió con autorización explícita. Se documentó también la incertidumbre de la variante del acetato de aluminio, conservando la decisión del estudiante. El procesamiento no agregó precios ni descripciones a los anuncios originales.
