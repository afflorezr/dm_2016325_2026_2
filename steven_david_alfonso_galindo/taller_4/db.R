# db.R · Consultas a comparador_precios.sqlite
# Cada función recibe la conexión y los filtros y devuelve un data.frame.
# Lo que escribe el usuario va como parámetro (?) o con glue_sql(), nunca
# pegado al texto del SQL.

library(DBI)
library(RSQLite)
library(glue)

RUTA_BD <- "comparador_precios.sqlite"

# Mismo color para cada comercio en la aplicación y en el documento del
# Taller 4 (retroalimentación del Taller 2).
COLORES_COMERCIO <- c("La Riviera" = "#1b9e77", "Falabella" = "#d95f02", "Farmatodo" = "#7570b3")

# Conexión de la aplicación (se cierra con onStop() en app.R). La migración
# no se aplica aquí sino en conectar_bd() de scraper.R.
abrir_conexion <- function(ruta = RUTA_BD) {
  con <- dbConnect(RSQLite::SQLite(), ruta)
  dbExecute(con, "PRAGMA busy_timeout = 10000")   # espera si el scraper está escribiendo
  con
}

# ---- Validación de la búsqueda por texto ----
# Solo letras, números, espacios y . - &, máximo 60 caracteres. Si el texto no
# cumple, se devuelve "" y la búsqueda no se aplica.
limpiar_busqueda <- function(texto, max_caracteres = 60) {
  if (is.null(texto) || is.na(texto)) return("")
  texto <- trimws(texto)
  if (nchar(texto) > max_caracteres) return("")
  if (!grepl("^[[:alnum:][:space:]áéíóúÁÉÍÓÚñÑüÜ.&-]*$", texto)) return("")
  texto
}

# Condición SQL de la búsqueda: cada palabra debe estar en el nombre o en la
# marca. Así "Versace Eros" encuentra también los anuncios que traen la marca
# en un campo aparte.
condicion_busqueda <- function(con, texto, columna_nombre) {
  palabras <- strsplit(trimws(limpiar_busqueda(texto)), " +")[[1]]
  if (length(palabras) == 0) return(DBI::SQL("1 = 1"))
  partes <- vapply(palabras, function(p) {
    patron <- paste0("%", p, "%")
    glue_sql("({`columna_nombre`} LIKE {patron} OR marca LIKE {patron})", .con = con)
  }, character(1))
  DBI::SQL(paste(partes, collapse = " AND "))
}

# ---- Opciones de los filtros ----
# Una ejecución en la que fallaron todos los comercios no tiene datos: queda
# en la tabla ejecuciones como registro, pero no se ofrece en la aplicación.
lista_ejecuciones <- function(con) {
  dbGetQuery(con, "SELECT id_ejecucion, fecha, inicio, comercios_completos, comercios
                     FROM v_ejecuciones
                    WHERE id_ejecucion IN (SELECT id_ejecucion FROM ejecuciones WHERE estado <> 'fallida')
                    ORDER BY id_ejecucion DESC")
}

ultima_ejecucion <- function(con) {
  dbGetQuery(con, "SELECT MAX(id_ejecucion) AS id FROM ejecuciones WHERE estado <> 'fallida'")$id
}

lista_comercios <- function(con) {
  dbGetQuery(con, "SELECT nombre FROM comercios ORDER BY comercio_id")$nombre
}

lista_subcategorias <- function(con) {
  dbGetQuery(con, "SELECT DISTINCT subcategoria FROM v_precios
                    WHERE subcategoria IS NOT NULL ORDER BY 1")$subcategoria
}

lista_marcas <- function(con) {
  dbGetQuery(con, "SELECT marca, COUNT(*) AS n FROM v_precios
                    WHERE marca IS NOT NULL GROUP BY marca ORDER BY marca")$marca
}

rango_precios <- function(con) {
  dbGetQuery(con, "SELECT MIN(precio) AS minimo, MAX(precio) AS maximo FROM v_precios")
}

lista_comparables <- function(con) {
  dbGetQuery(con, "SELECT DISTINCT producto_id, presentacion FROM v_comparables
                    ORDER BY presentacion")
}

# ---- Productos filtrados (tabla y gráfico de distribución) ----
# f es una lista con: ejecucion, comercios, subcategoria, marca, precio_min,
# precio_max, solo_promo, solo_comparables y busqueda. "Todas" en subcategoría
# o marca significa sin filtro.
precios_filtrados <- function(con, f) {
  if (length(f$comercios) == 0) return(data.frame())
  busqueda <- condicion_busqueda(con, f$busqueda, "nombre_original")
  # Taller 4: filtro por tema (f$tema es el tema_id; NULL o "Todos" = sin filtro)
  tema <- if (is.null(f$tema) || identical(f$tema, "Todos")) DBI::SQL("1 = 1") else
    glue_sql("anuncio_id IN (SELECT anuncio_id FROM temas_anuncios WHERE tema_id = {as.integer(f$tema)})", .con = con)
  sql <- glue_sql("
    SELECT anuncio_id, comercio, nombre_original AS nombre, marca, subcategoria,
           contenido_total, unidad_norm, precio,
           ROUND(precio / contenido_total, 1) AS precio_por_ml,
           promocion, disponibilidad, fecha_hora_consulta, url_producto
      FROM v_precios
     WHERE id_ejecucion = {f$ejecucion}
       AND comercio IN ({f$comercios*})
       AND precio BETWEEN {f$precio_min} AND {f$precio_max}
       AND ({f$subcategoria} = 'Todas' OR subcategoria = {f$subcategoria}
            OR ({f$subcategoria} = 'Sin clasificar' AND subcategoria IS NULL))
       AND ({f$marca} = 'Todas' OR marca = {f$marca})
       AND ({as.integer(f$solo_promo)} = 0 OR promocion = 1)
       AND ({as.integer(f$solo_comparables)} = 0 OR comparable = 1)
       AND {busqueda}
       AND {tema}
     ORDER BY comercio, precio", .con = con)
  dbGetQuery(con, sql)
}

# ---- Indicadores del resumen (todos para una ejecución) ----
productos_por_comercio <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT comercio, COUNT(DISTINCT anuncio_id) AS productos, COUNT(*) AS observaciones
      FROM v_precios WHERE id_ejecucion = ?
     GROUP BY comercio ORDER BY comercio", params = list(ejecucion))
}

estado_ejecucion <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT c.nombre AS comercio, e.estado, e.modo, e.fecha_hora_inicio, e.n_registros, e.detalle
      FROM ejecuciones e JOIN comercios c ON c.comercio_id = e.comercio_id
     WHERE e.id_ejecucion = ? ORDER BY c.comercio_id", params = list(ejecucion))
}

proporcion_promocion <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT ROUND(100.0 * SUM(promocion = 1) / COUNT(*), 1) AS porcentaje
      FROM v_precios WHERE id_ejecucion = ?", params = list(ejecucion))$porcentaje
}

# SQLite no tiene MEDIAN(): se ordenan los precios de cada subcategoría y se
# promedian el o los valores del centro.
mediana_por_subcategoria <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT subcategoria, AVG(precio) AS mediana, MAX(n) AS productos
      FROM (SELECT subcategoria, precio,
                   ROW_NUMBER() OVER (PARTITION BY subcategoria ORDER BY precio) AS fila,
                   COUNT(*)     OVER (PARTITION BY subcategoria)                 AS n
              FROM v_precios
             WHERE id_ejecucion = ? AND subcategoria IS NOT NULL)
     WHERE fila IN ((n + 1) / 2, (n + 2) / 2)
     GROUP BY subcategoria ORDER BY subcategoria", params = list(ejecucion))
}

# precio más bajo, más alto y diferencia de cada presentación comparable
ahorro_por_presentacion <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT presentacion, MIN(precio) AS precio_min, MAX(precio) AS precio_max,
           MAX(precio) - MIN(precio) AS ahorro, COUNT(DISTINCT comercio) AS comercios
      FROM v_comparables WHERE id_ejecucion = ?
     GROUP BY presentacion
    HAVING COUNT(DISTINCT comercio) > 1
     ORDER BY ahorro DESC", params = list(ejecucion))
}

numero_cambios <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT COUNT(*) AS cambios FROM v_cambios_precio
     WHERE id_ejecucion = ? AND cambio_cop <> 0", params = list(ejecucion))$cambios
}

# ---- Gráficos ----
# Evolución del precio de una presentación, una serie por comercio.
evolucion_precio <- function(con, producto_id) {
  dbGetQuery(con, "
    SELECT fecha, comercio, MIN(precio) AS precio
      FROM v_comparables WHERE producto_id = ?
     GROUP BY fecha, comercio ORDER BY fecha", params = list(producto_id))
}

# Precio por mL de las comparables (todas están en mL).
precio_por_ml <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT presentacion, comercio, MIN(precio_por_ml) AS precio_por_ml, unidad_norm
      FROM v_comparables WHERE id_ejecucion = ? AND unidad_norm = 'mL'
     GROUP BY presentacion, comercio ORDER BY presentacion", params = list(ejecucion))
}

# Gráfico libre: en cuántas presentaciones cada comercio tiene el menor precio.
veces_mas_barato <- function(con, ejecucion) {
  dbGetQuery(con, "
    WITH precios AS (
      SELECT presentacion, comercio, MIN(precio) AS precio
        FROM v_comparables WHERE id_ejecucion = ?
       GROUP BY presentacion, comercio),
    minimos AS (SELECT presentacion, MIN(precio) AS minimo FROM precios GROUP BY presentacion)
    SELECT p.comercio, COUNT(*) AS veces
      FROM precios p JOIN minimos m
        ON m.presentacion = p.presentacion AND m.minimo = p.precio
     GROUP BY p.comercio ORDER BY veces DESC", params = list(ejecucion))
}

# ---- Cambios de precio entre dos ejecuciones ----
# Compara el mismo anuncio en el mismo comercio. Incluye los anuncios nuevos
# (solo en la ejecución B) y los que dejaron de observarse (solo en la A).
# grande = 1 cuando la variación supera el umbral en porcentaje.
# f son los mismos filtros del panel lateral (sin la ejecución); el rango de
# precio se aplica al precio más reciente que tenga el anuncio.
comparar_ejecuciones <- function(con, ejecucion_a, ejecucion_b, umbral = 10, f = NULL) {
  if (is.null(f)) {
    f <- list(comercios = c("La Riviera", "Falabella", "Farmatodo"), subcategoria = "Todas",
              marca = "Todas", precio_min = 0, precio_max = 1e9, solo_promo = FALSE,
              solo_comparables = FALSE, busqueda = "")
  }
  if (length(f$comercios) == 0) return(data.frame())
  busqueda <- condicion_busqueda(con, f$busqueda, "nombre")
  sql <- glue_sql("
    WITH a AS (SELECT * FROM v_precios WHERE id_ejecucion = {ejecucion_a}),
         b AS (SELECT * FROM v_precios WHERE id_ejecucion = {ejecucion_b}),
    union_ab AS (
      SELECT b.comercio, b.nombre_original AS nombre, b.marca,
             b.subcategoria, b.comparable, b.promocion, a.precio AS precio_a, b.precio AS precio_b
        FROM b LEFT JOIN a ON a.anuncio_id = b.anuncio_id
      UNION ALL
      SELECT a.comercio, a.nombre_original, a.marca,
             a.subcategoria, a.comparable, a.promocion, a.precio, NULL
        FROM a LEFT JOIN b ON b.anuncio_id = a.anuncio_id
       WHERE b.anuncio_id IS NULL)
    SELECT comercio, nombre, comparable, precio_a, precio_b,
           precio_b - precio_a                                   AS cambio_cop,
           ROUND(100.0 * (precio_b - precio_a) / precio_a, 1)    AS cambio_pct,
           CASE WHEN precio_a IS NULL THEN 'Nuevo'
                WHEN precio_b IS NULL THEN 'Dejó de observarse'
                WHEN precio_b > precio_a THEN 'Subió'
                ELSE 'Bajó' END                                  AS situacion,
           COALESCE(ABS(100.0 * (precio_b - precio_a) / precio_a) >= {umbral}, 0) AS grande
      FROM union_ab
     WHERE (precio_a IS NULL OR precio_b IS NULL OR precio_a <> precio_b)
       AND comercio IN ({f$comercios*})
       AND COALESCE(precio_b, precio_a) BETWEEN {f$precio_min} AND {f$precio_max}
       AND ({f$subcategoria} = 'Todas' OR subcategoria = {f$subcategoria}
            OR ({f$subcategoria} = 'Sin clasificar' AND subcategoria IS NULL))
       AND ({f$marca} = 'Todas' OR marca = {f$marca})
       AND ({as.integer(f$solo_promo)} = 0 OR promocion = 1)
       AND ({as.integer(f$solo_comparables)} = 0 OR comparable = 1)
       AND {busqueda}
     ORDER BY situacion, ABS(cambio_pct) DESC", .con = con)
  dbGetQuery(con, sql)
}

# ---- Canasta ----
# Si un comercio tiene varios anuncios de la misma presentación se toma el
# más barato.
precios_canasta <- function(con, ejecucion, productos) {
  if (length(productos) == 0) return(data.frame())
  # Taller 4: también los grupos validados del emparejamiento automático
  # (v_canasta_auto), si la base ya tiene las tablas del Taller 4.
  auto <- if (dbExistsTable(con, "grupos_auto")) "UNION ALL
    SELECT producto_id, presentacion, comercio, precio, id_ejecucion FROM v_canasta_auto" else ""
  sql <- glue_sql(paste0("
    SELECT producto_id, presentacion, comercio, MIN(precio) AS precio
      FROM (SELECT producto_id, presentacion, comercio, precio, id_ejecucion FROM v_comparables ",
    auto, ")
     WHERE id_ejecucion = {ejecucion} AND producto_id IN ({productos*})
     GROUP BY producto_id, presentacion, comercio"), .con = con)
  dbGetQuery(con, sql)
}

# Con los precios de precios_canasta() y las cantidades (vector con nombres
# = producto_id) calcula el total por comercio, el costo mínimo repartiendo la
# compra y el ahorro. Un comercio al que le falta algún producto no tiene total.
calcular_canasta <- function(precios, cantidades, nombres = names(cantidades)) {
  productos <- names(cantidades)
  comercios <- sort(unique(precios$comercio))
  if (length(comercios) == 0) {   # ninguna presentación elegida tiene precio en esa ejecución
    vacio <- data.frame(comercio = character(), total = numeric(), faltan = character())
    return(list(por_comercio = vacio, minimo = NA_real_, ahorro = NA_real_))
  }

  por_comercio <- data.frame(comercio = comercios, total = NA_real_, faltan = "")
  for (i in seq_along(comercios)) {
    p <- precios[precios$comercio == comercios[i], ]
    faltan <- setdiff(productos, p$producto_id)
    if (length(faltan) == 0) {
      por_comercio$total[i] <- sum(p$precio[match(productos, p$producto_id)] * cantidades)
    } else {
      por_comercio$faltan[i] <- paste(nombres[match(faltan, productos)], collapse = ", ")
    }
  }

  # costo mínimo: cada producto donde es más barato (NA si nadie lo vende)
  if (!all(productos %in% precios$producto_id)) {
    return(list(por_comercio = por_comercio, minimo = NA_real_, ahorro = NA_real_))
  }
  mas_barato <- tapply(precios$precio, precios$producto_id, min)
  minimo <- sum(mas_barato[productos] * cantidades)
  list(por_comercio = por_comercio, minimo = minimo,
       ahorro = calcular_ahorro(por_comercio$total, minimo))
}

# Ahorro frente a comprar todo en el comercio completo más barato. Si dos
# comercios empatan da igual cuál se tome, porque el total es el mismo.
calcular_ahorro <- function(totales, minimo) {
  totales <- totales[!is.na(totales)]
  if (length(totales) == 0 || is.na(minimo)) return(NA_real_)
  min(totales) - minimo
}

# ---- Resumen después de actualizar ----
resumen_actualizacion <- function(con, ejecucion) {
  anterior <- dbGetQuery(con, "SELECT MAX(id_ejecucion) AS id FROM ejecuciones
                                WHERE id_ejecucion < ?", params = list(ejecucion))$id
  dbGetQuery(con, "
    SELECT c.nombre AS comercio, e.estado,
           (SELECT COUNT(*) FROM observaciones o
             WHERE o.id_ejecucion = e.id_ejecucion AND o.comercio_id = e.comercio_id) AS recolectados,
           (SELECT COUNT(*) FROM observaciones o
             WHERE o.id_ejecucion = e.id_ejecucion AND o.comercio_id = e.comercio_id
               AND NOT EXISTS (SELECT 1 FROM observaciones o2
                                WHERE o2.anuncio_id = o.anuncio_id AND o2.id_ejecucion < o.id_ejecucion)) AS nuevos,
           (SELECT COUNT(*) FROM v_cambios_precio v
             WHERE v.id_ejecucion = e.id_ejecucion AND v.comercio_id = e.comercio_id
               AND v.cambio_cop <> 0) AS cambios_precio,
           (SELECT COUNT(*) FROM observaciones o
             WHERE o.id_ejecucion = ? AND o.comercio_id = e.comercio_id
               AND NOT EXISTS (SELECT 1 FROM observaciones o2
                                WHERE o2.anuncio_id = o.anuncio_id
                                  AND o2.id_ejecucion = e.id_ejecucion)) AS no_observados,
           e.detalle
      FROM ejecuciones e JOIN comercios c ON c.comercio_id = e.comercio_id
     WHERE e.id_ejecucion = ? ORDER BY c.comercio_id",
    params = list(if (is.na(anterior)) "" else anterior, ejecucion))
}

# =============================================================================
# Taller 4 · Consultas del módulo de texto
# =============================================================================
# El texto se procesa en texto.R; aquí solo se lee y se escribe la base.

# Corpus: un documento por anuncio de la categoría (excluido = 0). Se toma la
# observación más reciente de cada anuncio que no esté descartada (si todas lo
# están, la más reciente). No trae EAN, SKU ni producto_id: esos campos solo se
# leen con referencia_emparejamiento(), para evaluar.
corpus_anuncios <- function(con) {
  dbGetQuery(con, "
    WITH ult AS (
      SELECT o.*,
             ROW_NUMBER() OVER (PARTITION BY o.anuncio_id
                                ORDER BY o.descartada, o.id_ejecucion DESC,
                                         o.fecha_hora_consulta DESC) AS r
        FROM observaciones o)
    SELECT a.anuncio_id, a.comercio_id, c.nombre AS comercio, u.id_ejecucion,
           u.nombre_original, u.marca_original, u.presentacion_original,
           u.subcategoria_original, u.texto_original, a.url_producto
      FROM anuncios a
      JOIN comercios c ON c.comercio_id = a.comercio_id
      JOIN ult u ON u.anuncio_id = a.anuncio_id AND u.r = 1
     WHERE a.excluido = 0
     ORDER BY a.anuncio_id")
}

# Anuncios que quedan por fuera del corpus, por comercio y motivo.
excluidos_por_comercio <- function(con) {
  dbGetQuery(con, "
    SELECT c.nombre AS comercio, a.motivo_exclusion AS motivo, COUNT(*) AS anuncios
      FROM anuncios a JOIN comercios c ON c.comercio_id = a.comercio_id
     WHERE a.excluido = 1
     GROUP BY 1, 2 ORDER BY 1, 3 DESC")
}

# Solo para evaluar el emparejamiento: identificador común de los comparables
# (catálogo del Taller 1) y EAN. Nunca se pasa a las funciones del método.
referencia_emparejamiento <- function(con) {
  dbGetQuery(con, "
    SELECT anuncio_id, comercio_id, producto_id, ean
      FROM anuncios
     WHERE excluido = 0 AND (producto_id IS NOT NULL OR ean IS NOT NULL)")
}

# Último precio observado de cada anuncio en una ejecución (precio por
# contenido con los atributos del Taller 4).
precios_ejecucion <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT p.anuncio_id, p.comercio, p.precio, p.fecha, p.promocion,
           p.disponibilidad, p.subcategoria, p.url_producto, p.nombre_original
      FROM v_precios p
     WHERE p.id_ejecucion = ?
       AND p.observacion_id = (SELECT MIN(q.observacion_id) FROM v_precios q
                                WHERE q.anuncio_id = p.anuncio_id AND q.id_ejecucion = p.id_ejecucion)",
    params = list(ejecucion))
}

# Escribe una tabla derivada completa (se recalcula con reconstruir.R).
guardar_tabla <- function(con, nombre, datos) {
  dbWithTransaction(con, {
    dbExecute(con, paste0("DELETE FROM ", dbQuoteIdentifier(con, nombre)))
    if (nrow(datos) > 0) dbAppendTable(con, nombre, datos)
  })
  invisible(nrow(datos))
}

atributos_anuncios <- function(con) {
  dbGetQuery(con, "SELECT * FROM atributos_texto")
}

emparejamientos <- function(con, anuncio_id = NULL) {
  if (is.null(anuncio_id)) return(dbGetQuery(con, "SELECT * FROM emparejamientos_auto"))
  dbGetQuery(con, "SELECT * FROM emparejamientos_auto WHERE anuncio_a = ? OR anuncio_b = ?",
             params = list(anuncio_id, anuncio_id))
}

temas_anuncios <- function(con) {
  dbGetQuery(con, "SELECT t.anuncio_id, t.tema_id, m.nombre AS tema
                     FROM temas_anuncios t JOIN temas m ON m.tema_id = t.tema_id")
}

aplicar_migracion_t4 <- function(con, ruta = file.path("sql", "migracion_t4.sql")) {
  sql <- paste(readLines(ruta, encoding = "UTF-8"), collapse = "\n")
  sql <- gsub("--[^\n]*", "", sql)                       # comentarios fuera
  for (s in strsplit(sql, ";")[[1]]) if (nzchar(trimws(s))) dbExecute(con, s)
  invisible(TRUE)
}

# Presentaciones que se pueden agregar a la canasta: comparables del catálogo
# y grupos validados del emparejamiento automático.
lista_canasta <- function(con) {
  dbGetQuery(con, "
    SELECT DISTINCT producto_id, presentacion, 'Catálogo' AS origen FROM v_comparables
    UNION
    SELECT DISTINCT producto_id, presentacion, 'Emparejamiento automático' AS origen FROM v_canasta_auto
    ORDER BY origen, presentacion")
}

# Equivalentes propuestos de un anuncio en los otros comercios, con su precio
# en la ejecución elegida (NA si no se observó en esa ejecución). El nombre es
# el del anuncio en su observación más reciente (la misma que usa el corpus),
# no el documento de texto, que puede traer una descripción larga.
equivalentes <- function(con, anuncio_id, ejecucion) {
  dbGetQuery(con, "
    WITH p AS (
      SELECT CASE WHEN anuncio_a = :id THEN anuncio_b ELSE anuncio_a END AS otro,
             puntaje, estado, fuente_estado
        FROM emparejamientos_auto
       WHERE anuncio_a = :id OR anuncio_b = :id)
    SELECT p.otro AS anuncio_id, c.nombre AS comercio,
           (SELECT o.nombre_original FROM observaciones o
             WHERE o.anuncio_id = p.otro
             ORDER BY o.descartada, o.id_ejecucion DESC, o.fecha_hora_consulta DESC
             LIMIT 1) AS nombre,
           t.marca, p.puntaje, p.estado, p.fuente_estado,
           (SELECT MIN(v.precio) FROM v_precios v
             WHERE v.anuncio_id = p.otro AND v.id_ejecucion = :ej) AS precio,
           t.contenido_total, t.unidad, a.url_producto
      FROM p
      JOIN anuncios a ON a.anuncio_id = p.otro
      JOIN comercios c ON c.comercio_id = a.comercio_id
      JOIN atributos_texto t ON t.anuncio_id = p.otro
     ORDER BY p.puntaje DESC",
    params = list(id = anuncio_id, ej = ejecucion))
}

lista_temas <- function(con) {
  dbGetQuery(con, "SELECT tema_id, nombre, terminos, n_anuncios FROM temas ORDER BY tema_id = 0, n_anuncios DESC")
}

# Composición de cada tema por comercio y su precio típico (mediana) en una
# ejecución. La mediana se calcula en R (SQLite no la trae).
resumen_temas <- function(con, ejecucion) {
  d <- dbGetQuery(con, "
    SELECT m.tema_id, m.nombre AS tema, v.comercio, v.anuncio_id, MIN(v.precio) AS precio,
           MIN(v.precio) / t.contenido_total AS precio_por_ml
      FROM v_precios v
      JOIN temas_anuncios ta ON ta.anuncio_id = v.anuncio_id
      JOIN temas m ON m.tema_id = ta.tema_id
      JOIN atributos_texto t ON t.anuncio_id = v.anuncio_id
     WHERE v.id_ejecucion = ?
     GROUP BY m.tema_id, m.nombre, v.comercio, v.anuncio_id", params = list(ejecucion))
  if (nrow(d) == 0) return(data.frame())
  partes <- split(d, list(d$tema_id, d$comercio), drop = TRUE)
  do.call(rbind, lapply(partes, function(x) data.frame(
    tema_id = x$tema_id[1], tema = x$tema[1], comercio = x$comercio[1], anuncios = nrow(x),
    precio_mediano = median(x$precio), precio_ml_mediano = median(x$precio_por_ml, na.rm = TRUE))))
}

# Anuncios de una ejecución para escoger uno en la aplicación.
lista_anuncios <- function(con, ejecucion) {
  dbGetQuery(con, "
    SELECT DISTINCT v.anuncio_id, v.comercio || ' · ' || v.nombre_original AS etiqueta
      FROM v_precios v WHERE v.id_ejecucion = ? ORDER BY etiqueta", params = list(ejecucion))
}
