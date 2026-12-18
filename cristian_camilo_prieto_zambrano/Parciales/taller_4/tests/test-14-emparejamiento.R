test_that("el emparejamiento une la misma presentación y rechaza 400 mL frente a 700 mL", {
  m <- modelos_ejemplo()
  p <- emparejar(m$atributos, corpus_ejemplo$id_comercio, corpus_ejemplo$id_anuncio, m$char$M, umbral = 0.3)
  clave <- paste(p$id_anuncio_a, p$id_anuncio_b)
  expect_true("1 2" %in% clave)          # Pantene 400 ml en a y en b
  expect_false("2 3" %in% clave)         # 400 ml frente a 700 ml: otra presentación
  expect_false("1 3" %in% clave)         # mismo comercio, además
})

test_that("las reglas de atributos rechazan otra variante aunque el texto se parezca", {
  d <- data.frame(id_anuncio = 1:2, id_comercio = c("a", "b"),
                  nombre = c("Ensure Advance Vainilla 400 g", "Ensure Base Vainilla 400 g"),
                  marca = c("Ensure", "Ensure"))
  gz <- construir_gazetteer(d$marca)
  atr <- extraer_atributos(d, gz)
  ch <- construir_tfidf_char(normalizar(d$nombre), min_df = 1)
  expect_equal(nrow(emparejar(atr, d$id_comercio, d$id_anuncio, ch$M, umbral = 0)), 0)
})
