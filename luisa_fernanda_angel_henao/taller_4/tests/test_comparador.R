# Pruebas automáticas del comparador. Usan datos pequeños en una base temporal:
# nunca la base de la entrega ni los sitios de los comercios.
# Ejecutar desde taller_4/:  Rscript -e 'testthat::test_dir("tests")'
library(testthat)
source("../db.R")
source("../validacion.R")
source("../scraper.R")

# ---- Utilidades de prueba --------------------------------------------------------
obs <- function(comercio, sku, precio, ean, fecha = "2026-11-01T10:00:00-05:00", disponible = 1L,
                nombre = paste("Producto", sku)) {
  data.frame(comercio = comercio, producto_id = sku, sku_comercio = sku, ean = ean, referencia = NA_character_,
             nombre_original = nombre, marca_original = "Marca", descripcion_original = nombre,
             categoria_origen = "Maquillaje", categoria_consulta = "maquillaje",
             url = paste0("https://ejemplo.co/", comercio, "/", sku), precio = precio, precio_lista = precio,
             en_promocion = 0L, disponible = disponible, moneda = "COP", texto_original = nombre,
             fecha_hora = fecha, stringsAsFactors = FALSE)
}

nueva_base <- function() {
  ruta <- tempfile(fileext = ".sqlite")
  con <- db_con(ruta)
  crear_esquema(con)
  preparar_base(con)
  dbExecute(con, "INSERT INTO productos (producto_comun_id, nombre_ref, regla, clave_correspondencia, activo)
                  VALUES ('P01', 'Pestañina', 'EAN', '111', 1), ('P02', 'Base', 'EAN', '222', 1)")
  con
}

cargar <- function(con, ejecucion_id, comercio, datos) {
  ctx <- list(ejecucion_id = ejecucion_id, modo = "online")
  registrar_ejecucion(con, ctx, comercio, datos$fecha_hora[1], datos$fecha_hora[1], nrow(datos),
                      nrow(datos), NA, "completa", "prueba")
  guardar_resultados(con, datos, ctx, comercio)
  estandarizar_anuncios_nuevos(con)
}

# ---- 1. Conversión de precios ------------------------------------------------------
test_that("convierte el precio en texto a número", {
  expect_equal(limpiar_precio("$ 12.900"), 12900)
  expect_equal(limpiar_precio("$1.234.567"), 1234567)
  expect_equal(limpiar_precio("12.900,50"), 12900.5)
  expect_true(is.na(limpiar_precio("Agotado")))
})

# ---- 2. Normalización de unidades ----------------------------------------------------
test_that("normaliza el contenido a mL, g o unidad", {
  r <- normalizar_unidad(c(1, 0.5, 30, 15, 3), c("L", "kg", "ml", "gr", "und"))
  expect_equal(r$contenido_total, c(1000, 500, 30, 15, 3))
  expect_equal(r$unidad, c("mL", "g", "mL", "g", "unidad"))
  e <- extraer_contenido(c("Base Fit Me Frasco x 30 ml", "Base CATRICE (15  gr)", "Labial sin tamaño"))
  expect_equal(e$contenido_total, c(30, 15, NA))
  expect_equal(e$unidad, c("mL", "g", NA))
})

# ---- 3. Ahorro con empates -------------------------------------------------------------
test_that("el ahorro con precios empatados es cero y lista los comercios empatados", {
  con <- nueva_base(); on.exit(dbDisconnect(con))
  cargar(con, "E1", "farmatodo", rbind(obs("farmatodo", "F1", 100, "111"), obs("farmatodo", "F2", 50, "222")))
  cargar(con, "E1", "exito",     rbind(obs("exito", "X1", 100, "111"), obs("exito", "X2", 50, "222")))
  items <- data.frame(producto_comun_id = c("P01", "P02"), cantidad = c(2, 1))
  pc <- canasta_por_comercio(con, items, "E1")
  mn <- canasta_minima(con, items, "E1")
  a <- ahorro_canasta(pc, mn)
  expect_equal(pc$total, c(250, 250))
  expect_equal(a$costo_minimo, 250)
  expect_equal(a$ahorro, 0)
  expect_equal(mn$donde_comprar[mn$producto_comun_id == "P01"], "exito, farmatodo")
})

# ---- 4. Insertar dos veces la misma ejecución no duplica ---------------------------------
test_that("insertar dos veces la misma ejecución no duplica observaciones", {
  con <- nueva_base(); on.exit(dbDisconnect(con))
  d <- rbind(obs("exito", "X1", 100, "111"), obs("exito", "X2", 50, "222"))
  cargar(con, "E1", "exito", d)
  guardar_resultados(con, d, list(ejecucion_id = "E1", modo = "offline"), "exito")
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM observaciones")$n, 2)
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM anuncios")$n, 2)
})

# ---- 5. Detección de cambios de precio ------------------------------------------------------
test_that("detecta cambios de precio, productos nuevos y no observados", {
  con <- nueva_base(); on.exit(dbDisconnect(con))
  cargar(con, "E1", "exito", rbind(obs("exito", "X1", 100, "111"), obs("exito", "X2", 50, "222"),
                                   obs("exito", "X3", 80, "333")))
  f2 <- "2026-11-10T10:00:00-05:00"
  cargar(con, "E2", "exito", rbind(obs("exito", "X1", 120, "111", f2), obs("exito", "X2", 50, "222", f2),
                                   obs("exito", "X4", 70, "444", f2)))
  r <- cambios_entre(con, "E1", "E2", umbral_pct = 15)
  expect_equal(nrow(r$cambios), 1)                       # X2 no cambió de precio
  expect_equal(r$cambios$diferencia_cop, 20)
  expect_equal(r$cambios$diferencia_pct, 20)
  expect_equal(r$cambios$variacion_grande, 1)            # 20 % >= umbral de 15 %
  expect_equal(r$nuevos$sku, "X4")
  expect_equal(r$no_observados$sku, "X3")
  expect_equal(dbGetQuery(con, "SELECT COUNT(*) AS n FROM v_cambios_precio")$n, 1)
})

# ---- 6. La canasta no se calcula si falta un producto ----------------------------------------
test_that("la canasta no se calcula en un comercio al que le falta un producto", {
  con <- nueva_base(); on.exit(dbDisconnect(con))
  cargar(con, "E1", "farmatodo", rbind(obs("farmatodo", "F1", 100, "111"), obs("farmatodo", "F2", 50, "222")))
  cargar(con, "E1", "cromantic", obs("cromantic", "C1", 90, "111"))
  items <- data.frame(producto_comun_id = c("P01", "P02"), cantidad = c(1, 1))
  pc <- canasta_por_comercio(con, items, "E1")
  expect_true(is.na(pc$total[pc$comercio == "cromantic"]))
  expect_equal(pc$faltantes[pc$comercio == "cromantic"], "P02")
  expect_equal(pc$total[pc$comercio == "farmatodo"], 150)
  a <- ahorro_canasta(pc, canasta_minima(con, items, "E1"))
  expect_equal(a$costo_minimo, 140)                      # P01 en Cromantic (90) + P02 en Farmatodo (50)
  expect_equal(a$ahorro, 10)                             # frente a todo en Farmatodo (150)
})

# ---- 7. Validación antes de insertar --------------------------------------------------------
test_that("la validación rechaza precios inválidos, campos ausentes y duplicados", {
  d <- rbind(obs("exito", "X1", 100, "111"),
             obs("exito", "X2", -5, "222"),                      # precio <= 0
             obs("exito", "X3", NA, "333", disponible = 1L),     # sin precio y disponible
             obs("exito", "X4", NA, "444", disponible = 0L),     # agotado sin precio: se acepta (NULL)
             obs("exito", "X1", 100, "111"))                     # duplicado
  d <- rbind(d, transform(obs("exito", "X5", 10, "555"), url = NA_character_))
  v <- validar_observaciones(d)
  expect_equal(nrow(v$validas), 2)
  expect_setequal(v$rechazadas$regla, c("precio_valido", "precio_valido", "sin_duplicados", "url_presente"))
})

# ---- 8. Validación del texto de búsqueda --------------------------------------------------
test_that("el texto de búsqueda se valida antes de usarse en una consulta", {
  expect_true(validar_busqueda("Pestañina vinyl ink")$ok)
  expect_false(validar_busqueda("'; DROP TABLE observaciones; --")$ok)
  expect_false(validar_busqueda(strrep("a", 51))$ok)
  expect_equal(validar_busqueda("  base   mate ")$texto, "base mate")
})
