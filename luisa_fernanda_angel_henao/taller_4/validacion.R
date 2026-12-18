# =============================================================================
# validacion.R - Reglas que debe cumplir cada observación ANTES de insertarse
# Las que no cumplen no se insertan: se guardan en la tabla 'rechazos' con la regla y el motivo.
# También valida el texto de búsqueda que escribe el usuario en la aplicación.
# =============================================================================

# Cada regla devuelve TRUE para las filas que la cumplen.
REGLAS <- list(
  precio_valido = list(
    motivo = "precio no numérico o menor o igual a cero",
    # Un precio ausente solo se acepta si el sitio marca el producto como agotado:
    # el dato ausente queda como NULL, no se inventa.
    prueba = function(d) (is.numeric(d$precio) & !is.na(d$precio) & d$precio > 0) |
                         (is.na(d$precio) & d$disponible %in% 0L)),
  comercio_presente = list(
    motivo = "comercio ausente",
    prueba = function(d) !is.na(d$comercio) & nzchar(d$comercio)),
  url_presente = list(
    motivo = "URL ausente o no válida",
    prueba = function(d) !is.na(d$url) & grepl("^https?://", d$url)),
  fecha_presente = list(
    motivo = "fecha y hora de consulta ausente o con formato no válido",
    prueba = function(d) !is.na(d$fecha_hora) &
      grepl("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}", d$fecha_hora)),
  anuncio_presente = list(
    motivo = "identificador del anuncio (SKU) ausente",
    prueba = function(d) !is.na(d$sku_comercio) & nzchar(d$sku_comercio)),
  sin_duplicados = list(
    motivo = "observación duplicada en la misma ejecución",
    prueba = function(d) !duplicated(d[, c("comercio", "sku_comercio", "fecha_hora")]))
)

# Aplica todas las reglas. Devuelve las filas válidas y las rechazadas (con la primera regla que fallan).
validar_observaciones <- function(datos) {
  regla <- rep(NA_character_, nrow(datos))
  for (nm in names(REGLAS)) {
    ok <- REGLAS[[nm]]$prueba(datos)
    ok[is.na(ok)] <- FALSE
    regla[!ok & is.na(regla)] <- nm
  }
  rech <- datos[!is.na(regla), , drop = FALSE]
  rech$regla <- regla[!is.na(regla)]
  rech$motivo <- vapply(rech$regla, function(r) REGLAS[[r]]$motivo, character(1))
  list(validas = datos[is.na(regla), , drop = FALSE], rechazadas = rech)
}

registrar_rechazos <- function(con, rech, ejecucion_id) {
  if (is.null(rech) || nrow(rech) == 0) return(invisible(0L))
  dbExecute(con, "INSERT OR IGNORE INTO rechazos (ejecucion_id, comercio, sku_comercio, nombre_original, precio,
                    url, fecha_hora, regla, motivo, fecha_registro) VALUES (?,?,?,?,?,?,?,?,?,?)",
            params = list(rep(ejecucion_id, nrow(rech)), rech$comercio, rech$sku_comercio,
                          rech$nombre_original, rech$precio, rech$url, rech$fecha_hora,
                          rech$regla, rech$motivo, rep(format(Sys.time(), "%Y-%m-%dT%H:%M:%S"), nrow(rech))))
}

# Control por ejecución y comercio: deben estar los productos comparables activos.
# Se guarda en la tabla 'controles' y se devuelve el detalle de los faltantes.
verificar_comparables <- function(con, ejecucion_id, comercio) {
  falt <- dbGetQuery(con, "SELECT p.producto_comun_id FROM productos p WHERE p.activo = 1
      AND NOT EXISTS (SELECT 1 FROM observaciones o JOIN anuncios_std s ON s.anuncio_id = o.anuncio_id
                      WHERE o.ejecucion_id = ? AND o.comercio = ? AND o.descartada = 0
                        AND s.producto_comun_id = p.producto_comun_id AND s.comparable = 1)
      ORDER BY 1", params = list(ejecucion_id, comercio))$producto_comun_id
  n_act <- dbGetQuery(con, "SELECT COUNT(*) AS n FROM productos WHERE activo = 1")$n
  detalle <- if (length(falt)) paste0("Faltan ", length(falt), " de ", n_act, ": ", paste(falt, collapse = ", "))
             else paste0("Están los ", n_act, " productos comparables")
  dbExecute(con, "INSERT OR REPLACE INTO controles (ejecucion_id, comercio, regla, cumple, detalle, fecha_registro)
                  VALUES (?, ?, 'comparables_presentes', ?, ?, ?)",
            params = list(ejecucion_id, comercio, as.integer(length(falt) == 0), detalle,
                          format(Sys.time(), "%Y-%m-%dT%H:%M:%S")))
  list(cumple = length(falt) == 0, faltantes = falt, detalle = detalle)
}

# ---- Texto de búsqueda de la aplicación ---------------------------------------------
LARGO_MAX_BUSQUEDA <- 50L

# Devuelve list(ok, texto, mensaje). Solo letras (con tildes), números, espacios y . , - +
validar_busqueda <- function(x) {
  if (is.null(x) || length(x) != 1 || is.na(x)) return(list(ok = TRUE, texto = "", mensaje = NULL))
  x <- trimws(gsub("\\s+", " ", x))
  if (!nzchar(x)) return(list(ok = TRUE, texto = "", mensaje = NULL))
  if (nchar(x) > LARGO_MAX_BUSQUEDA)
    return(list(ok = FALSE, texto = "",
                mensaje = sprintf("La búsqueda admite máximo %d caracteres.", LARGO_MAX_BUSQUEDA)))
  if (!grepl("^[\\p{L}\\p{N} .,+-]+$", x, perl = TRUE))
    return(list(ok = FALSE, texto = "",
                mensaje = "La búsqueda solo admite letras, números, espacios y los signos . , - +"))
  list(ok = TRUE, texto = x, mensaje = NULL)
}
