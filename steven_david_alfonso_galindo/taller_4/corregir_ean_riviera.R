# corregir_ean_riviera.R · Quinta corrección (Taller 4)
# La versión del scraper usada en el Taller 2 no guardaba el código de barras
# (EAN) de La Riviera, que el Taller 1 corregido sí leía del JSON de Wix. Este
# script lo recupera de las copias de raw/ de cada ejecución con la misma
# función del scraper (ean_la_riviera) y lo escribe solo donde estaba vacío.
#
# El EAN se usa únicamente como referencia para evaluar el emparejamiento del
# Taller 4. Nunca es una entrada del método.
#
# Se corre una vez, desde la carpeta taller_4:
#   source("corregir_ean_riviera.R")
# Si se corre otra vez no cambia nada, porque solo llena EAN vacíos.

source("scraper.R", encoding = "UTF-8")

con <- conectar_bd()

archivos <- list.files(file.path("raw", "la_riviera"), pattern = "_pagina_\\d+\\.html\\.gz$",
                       recursive = TRUE, full.names = TRUE)
leer <- function(ruta) {
  texto <- paste(readLines(gzfile(ruta), warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  ean_la_riviera(texto) |> mutate(archivo = ruta)
}
codigos <- bind_rows(lapply(archivos, leer))

# Un mismo anuncio puede traer EAN distintos en dos fechas: se reporta y se
# usa el de la copia más reciente.
distintos <- codigos |> group_by(id_producto_comercio) |> summarise(n = n_distinct(ean)) |> filter(n > 1)
if (nrow(distintos) > 0) {
  message(nrow(distintos), " anuncios tienen EAN distintos entre ejecuciones; se usa el más reciente")
}
codigos <- codigos |> arrange(desc(archivo)) |> distinct(id_producto_comercio, .keep_all = TRUE)

actual <- dbGetQuery(con, "
  SELECT anuncio_id, id_producto_comercio, ean
    FROM anuncios
   WHERE comercio_id = (SELECT comercio_id FROM comercios WHERE clave = 'la_riviera')")
actual$nuevo <- codigos$ean[match(actual$id_producto_comercio, codigos$id_producto_comercio)]
cambia <- actual[is.na(actual$ean) & !is.na(actual$nuevo), ]

dbWithTransaction(con, {
  if (nrow(cambia) > 0) {
    dbExecute(con, "UPDATE anuncios SET ean = ? WHERE anuncio_id = ? AND ean IS NULL",
              params = list(cambia$nuevo, cambia$anuncio_id))
    dbAppendTable(con, "correcciones", data.frame(
      fecha = ahora_iso(), tabla = "anuncios", registro_id = as.character(cambia$anuncio_id),
      campo = "ean", valor_anterior = NA_character_, valor_nuevo = cambia$nuevo,
      motivo = "EAN de La Riviera leído de la copia cruda (JSON de Wix, sku); el scraper del Taller 2 no lo guardaba"))
  }
})

message("Anuncios de La Riviera: ", nrow(actual),
        " · con EAN recuperado: ", nrow(cambia),
        " · sin EAN en raw/: ", sum(is.na(actual$nuevo)))
dbDisconnect(con)
