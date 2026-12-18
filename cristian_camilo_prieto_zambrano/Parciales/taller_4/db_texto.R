# =============================================================================
# db_texto.R — Taller 4: consultas de la aplicación sobre las tablas de texto
# (atributos_texto, emparejamientos_auto, temas, grupos_emparejados).
# Como en el Taller 2, la interfaz no contiene SQL y todo valor del usuario
# va como parámetro.
# =============================================================================

# Último precio observado de cada anuncio de la categoría, con los filtros del
# panel lateral (salvo la búsqueda por palabras, que el buscador reemplaza).
# "vigente": la observación con precio más reciente del anuncio; una corrida
# específica: la observación de esa corrida.
precios_anuncios <- function(con, f = list()) {
  f <- completar_filtros(f)
  extra_cte <- ""; p_cte <- list()
  if (!identical(f$corrida, "vigente")) {
    if (!is.character(f$corrida) || !grepl("^\\d{8}T\\d{6}$", f$corrida))
      error_entrada("La ejecución seleccionada no es válida.")
    extra_cte <- "AND corrida = ?"; p_cte <- list(f$corrida)
  }
  w <- armar_filtros(f, usar = c("comercio", "subcategoria", "marca", "precio", "promocion", "comparable"),
                     condiciones_extra = "rn = 1")
  consultar(con, paste0("
    WITH ult AS (
      SELECT v.*, ROW_NUMBER() OVER (PARTITION BY id_anuncio ORDER BY orden_ejecucion DESC) AS rn
      FROM v_observaciones v WHERE precio IS NOT NULL ", extra_cte, ")
    SELECT id_anuncio, id_comercio, comercio, nombre, marca, subcategoria, precio, promocion,
           disponibilidad, fecha_hora_consulta, corrida, url, comparable, id_producto
    FROM ult ", w$where), c(p_cte, w$params))
}

leer_atributos <- function(con) {
  dbGetQuery(con, "
    SELECT t.*, tm.grupo AS tema, te.nombre AS nombre_tema
    FROM atributos_texto t
    LEFT JOIN temas_anuncios tm ON tm.id_anuncio = t.id_anuncio
    LEFT JOIN temas te ON te.grupo = tm.grupo")
}

leer_temas <- function(con) dbGetQuery(con, "SELECT * FROM temas ORDER BY grupo")

# Precio por unidad de contenido con los atributos extraídos del texto: COP
# por g, por mL o por unidad (si no hay contenido pero sí varias unidades).
precio_por_unidad <- function(precio, contenido_total, unidad, n_unidades) {
  u <- ifelse(!is.na(contenido_total) & contenido_total > 0, unidad,
              ifelse(!is.na(n_unidades) & n_unidades > 1, "unidad", NA_character_))
  base <- ifelse(u == "unidad", n_unidades, contenido_total)
  list(valor = ifelse(is.na(u), NA_real_, precio / base), unidad = u)
}

# Une resultados del buscador (ids en orden) con precios y atributos.
# Marca, dentro de cada unidad, la opción de menor precio por unidad.
tabla_resultados <- function(ids, puntajes, precios, atributos) {
  if (length(ids) == 0) return(data.frame())
  d <- data.frame(posicion = seq_along(ids), id_anuncio = ids, puntaje = puntajes)
  d <- merge(d, precios, by = "id_anuncio")
  d <- merge(d, atributos[, c("id_anuncio", "marca", "contenido", "unidad", "n_unidades",
                              "contenido_total", "es_combo", "sabor", "nombre_tema")],
             by = "id_anuncio", suffixes = c("_sitio", ""))
  d <- d[order(d$posicion), ]
  pu <- precio_por_unidad(d$precio, d$contenido_total, d$unidad, d$n_unidades)
  d$precio_unitario <- pu$valor; d$unidad_pu <- pu$unidad
  d$mas_barato <- FALSE
  for (u in unique(stats::na.omit(d$unidad_pu))) {
    i <- which(d$unidad_pu == u & !is.na(d$precio_unitario))
    d$mas_barato[i[which.min(d$precio_unitario[i])]] <- TRUE
  }
  d
}

# Equivalentes propuestos de un anuncio en los otros comercios
equivalentes <- function(con, id_anuncio) {
  dbGetQuery(con, "
    SELECT CASE WHEN e.id_anuncio_a = ? THEN e.id_anuncio_b ELSE e.id_anuncio_a END AS id_anuncio,
           e.puntaje, e.estado, e.metodo
    FROM emparejamientos_auto e
    WHERE e.id_anuncio_a = ? OR e.id_anuncio_b = ?
    ORDER BY e.puntaje DESC", params = list(id_anuncio, id_anuncio, id_anuncio))
}

# Grupos de anuncios con emparejamientos VALIDADOS que cubren los tres
# comercios (un anuncio por comercio). Se construyen en precalcular.R y la
# canasta los usa como productos adicionales (A01, A02, ...).
leer_grupos <- function(con) {
  if (!"grupos_emparejados" %in% dbListTables(con)) return(data.frame())
  dbGetQuery(con, "SELECT * FROM grupos_emparejados ORDER BY id_grupo, id_comercio")
}
