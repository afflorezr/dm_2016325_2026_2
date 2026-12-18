# =============================================================================
# correcciones_taller2.R - Correcciones de la base según la retroalimentación del Taller 2
# Se ejecuta una vez desde la carpeta taller_4/:  Rscript correcciones_taller2.R
# Es idempotente: si una corrección ya se aplicó, no la repite.
# Cada cambio queda en la tabla 'correcciones'. No se borra ninguna observación.
# =============================================================================
source("db.R")
source("validacion.R")
source("scraper.R")

con <- db_con()
on.exit(dbDisconnect(con))
crear_esquema(con)
preparar_base(con)
hoy <- format(Sys.Date())
ya <- function(registro) {
  dbGetQuery(con, "SELECT COUNT(*) AS n FROM correcciones WHERE registro = ?", params = list(registro))$n > 0
}

dbWithTransaction(con, {

  # 1. Farmatodo en la ejecución del Taller 1 --------------------------------------------
  # Las observaciones y copias crudas de Farmatodo guardadas con el id 20261009T235308 no son
  # del 9-10 de octubre: se capturaron el 10 de noviembre (meta.json: 2026-11-10T22:30:51-05:00),
  # al repetir el comercio con ese id. La versión anterior del scraper borró las observaciones
  # originales del Taller 1 (3.389) y su carpeta raw/, por lo que no se pueden recuperar.
  # Se marcan como descartadas (no se borran) y la ejecución de ese comercio como descartada.
  reg <- "observaciones: ejecucion 20261009T235308, comercio farmatodo"
  if (!ya(reg)) {
    n <- dbExecute(con, "UPDATE observaciones SET descartada = 1,
                           motivo_descarte = 'capturada el 2026-11-10 con el id de la ejecución del Taller 1'
                         WHERE ejecucion_id = '20261009T235308' AND comercio = 'farmatodo' AND descartada = 0")
    registrar_correccion(con, reg, sprintf("descartada = 0 (%d observaciones)", n), "descartada = 1",
      "Las observaciones son del 2026-11-10 (meta.json de raw/farmatodo/20261009T235308) y no del Taller 1; reemplazaron sin registro las 3.389 originales del 2026-10-10, que no se pueden recuperar", hoy)
  }
  reg <- "ejecuciones: 20261009T235308 / farmatodo"
  if (!ya(reg)) {
    ant <- dbGetQuery(con, "SELECT inicio, estado FROM ejecuciones WHERE ejecucion_id = '20261009T235308'
                            AND comercio = 'farmatodo'")
    dbExecute(con, "UPDATE ejecuciones SET inicio = '2026-11-10T22:30:51-05:00', estado = 'descartada',
                      notas = notas || ' | DESCARTADA en el Taller 2: captura del 2026-11-10 guardada con el id del Taller 1'
                    WHERE ejecucion_id = '20261009T235308' AND comercio = 'farmatodo'")
    registrar_correccion(con, reg, sprintf("inicio = %s; estado = %s", ant$inicio, ant$estado),
      "inicio = 2026-11-10T22:30:51-05:00; estado = descartada",
      "La hora real de la captura es la de meta.json; la ejecución de ese comercio no corresponde al Taller 1", hoy)
  }

  # 2. Ejecución interrumpida de Éxito ----------------------------------------------------
  reg <- "ejecuciones: 20261110T223804 / exito"
  if (!ya(reg)) {
    dbExecute(con, "UPDATE ejecuciones SET estado = 'fallida', notas = 'interrumpida sin registros (quedó en curso)'
                    WHERE ejecucion_id = '20261110T223804' AND comercio = 'exito'")
    registrar_correccion(con, reg, "estado = parcial; notas = en curso", "estado = fallida",
      "La ejecución se interrumpió sin insertar registros; quedaba como parcial y 'en curso'", hoy)
  }

  # 3. Productos comparables ----------------------------------------------------------------
  # P07, P08 y P10 no están en los tres comercios (ver correcciones del 2026-11-11): quedan inactivos.
  for (p in c("P07", "P08", "P10")) {
    reg <- paste0("productos: ", p)
    if (!ya(reg)) {
      dbExecute(con, "UPDATE productos SET activo = 0 WHERE producto_comun_id = ?", params = list(p))
      registrar_correccion(con, reg, "activo = 1", "activo = 0",
                           "No se observa en los tres comercios; no cuenta como comparable", hoy)
    }
  }
  # P11: pestañina Essence I Love Curl, mismo EAN (4059729541833) en los tres comercios y en ambas
  # ejecuciones de Éxito y Cromantic. Misma regla de correspondencia del Taller 1 (EAN).
  reg <- "productos: P11"
  if (!ya(reg)) {
    dbExecute(con, "INSERT INTO productos (producto_comun_id, nombre_ref, marca_std, contenido, unidad, regla,
                      clave_correspondencia, n_comercios, activo)
                    VALUES ('P11', 'Pestañina Essence I Love Curl Volumen a prueba de agua 10 ml', 'ESSENCE',
                            10, 'mL', 'EAN', '4059729541833', 3, 1)")
    registrar_correccion(con, reg, "no existía", "P11, EAN 4059729541833",
      "Se completan los ocho productos comparables con un producto presente en los tres comercios (regla EAN)", hoy)
    ids <- dbGetQuery(con, "SELECT s.anuncio_id, a.comercio, a.sku_comercio FROM anuncios_std s
                            JOIN anuncios a USING (anuncio_id) WHERE s.ean_std = '4059729541833'")
    for (i in seq_len(nrow(ids))) {
      dbExecute(con, "UPDATE anuncios_std SET producto_comun_id = 'P11', comparable = 1 WHERE anuncio_id = ?",
                params = list(ids$anuncio_id[i]))
      registrar_correccion(con, sprintf("anuncios_std: %s sku %s", ids$comercio[i], ids$sku_comercio[i]),
                           "sin producto asignado", "P11", "Coincidencia por EAN 4059729541833", hoy)
    }
  }
})

# 4. Controles de comparables para las ejecuciones existentes ---------------------------------
ej <- dbGetQuery(con, "SELECT ejecucion_id, comercio FROM v_ejecuciones_validas")
for (i in seq_len(nrow(ej))) verificar_comparables(con, ej$ejecucion_id[i], ej$comercio[i])

print(dbGetQuery(con, "SELECT * FROM correcciones"))
print(dbGetQuery(con, "SELECT * FROM controles"))
