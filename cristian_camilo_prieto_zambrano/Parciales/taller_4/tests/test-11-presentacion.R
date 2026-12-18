test_that("un paquete múltiple da el contenido total y el número de unidades", {
  d <- data.frame(id_anuncio = 1, nombre = "Pack x 3 de 200 g", marca = NA)
  a <- extraer_atributos(d, construir_gazetteer(character()))
  expect_equal(a$contenido, 200)
  expect_equal(a$unidad, "g")
  expect_equal(a$n_unidades, 3L)
  expect_equal(a$contenido_total, 600)
})

test_that("se leen otras formas de escribir paquetes y combos", {
  n <- normalizar(c("Glucerna 237ml X 6Und", "Oferta Glucerna Vainilla 237ml Botella X 8",
                    "Nutren Senior 200ml Pague 4 Lleve 6", "Nutren Senior 740g X2",
                    "Producto sin empaque 400 g"))
  expect_equal(extraer_n_unidades(n), c(6L, 8L, 6L, 2L, 1L))
  p <- extraer_presentacion(normalizar(c("Oferta Glucerna X 850g + 400g", "Ensure 400 g + 1 Botella X 220 ml")))
  expect_equal(p$contenido, c(1250, NA))
  expect_equal(p$es_combo, c(TRUE, TRUE))
})

test_that("las unidades se normalizan a g y mL", {
  p <- extraer_presentacion(normalizar(c("x 1 kg", "x 1,5 L", "Lata X 8 Onzas X 237 Ml")))
  expect_equal(p$contenido, c(1000, 1500, 237))
  expect_equal(p$unidad, c("g", "mL", "mL"))
})
