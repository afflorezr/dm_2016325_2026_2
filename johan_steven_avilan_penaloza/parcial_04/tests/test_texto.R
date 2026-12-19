# Pruebas del módulo de texto (Taller 4). Usan textos pequeños de ejemplo,
# nunca la base de la entrega.

# Índice de búsqueda sobre un corpus pequeño de ejemplo
corpus_prueba <- function() {
  textos <- c("Alcohol antiséptico MK botella x 700 ml",
              "Gasa estéril no tejida Alfasafe 3x3 caja x 12",
              "Micropore Nexcare piel 24 mm x 5 m",
              "Venda elástica Begut 3\" x 5 yardas",
              "Agua oxigenada JGB frasco x 120 ml")
  norm <- normalizar_texto(textos)
  ind <- indexar_corpus(norm, min_df_chars = 1)
  docs <- data.frame(id_anuncio = 1:5, extraer_contenido(norm), marca = NA_character_)
  c(ind, list(docs = docs, gaz = data.frame(forma = character(), canonica = character())))
}

test_that("normaliza un texto con HTML, entidades, tildes y mayúsculas", {
  x <- "<p><strong>ALCOHOL Antis&eacute;ptico</strong> Ñandú &amp; Cía 1.000 ML</p>"
  expect_equal(normalizar_texto(x), "alcohol antiseptico nandu cia 1000ml")
  expect_equal(normalizar_texto("Curitas para Niños 😀"), "curitas para ninos")
  # Los números y las unidades se conservan y se normalizan
  expect_equal(normalizar_texto("Alcohol 1,5 L"), "alcohol 1.5l")
  expect_equal(normalizar_texto("Algodón x 200 gr"), "algodon 200g")
})

test_that("extrae el contenido total y las unidades de un paquete múltiple", {
  r <- extraer_contenido(normalizar_texto("Pack x 3 de 200 g"))
  expect_equal(r$contenido_total, 600)
  expect_equal(r$n_unidades, 3)
  expect_equal(r$unidad, "g")
  r2 <- extraer_contenido(normalizar_texto("2 unidades de 400 g"))
  expect_equal(r2$contenido_total, 800)
  expect_equal(r2$n_unidades, 2)
  # Conteo y yardas convertidas a metros
  expect_equal(extraer_contenido(normalizar_texto("Caja x 30 tabletas"))$contenido_total, 30)
  r3 <- extraer_contenido(normalizar_texto("Esparadrapo 1X5Yds Leukoplast"))
  expect_equal(r3$unidad, "m")
  expect_equal(r3$contenido_total, 4.57)
})

test_that("corrige una palabra mal escrita, pero no una marca ni un número", {
  vocab <- c(alcohol = 30L, antiseptico = 20L, gasa = 25L, nexcare = 12L, venda = 15L)
  r <- corregir_consulta("alchol antiseptco", vocab)
  expect_equal(r$corregida, "alcohol antiseptico")
  expect_equal(unname(r$cambios["alchol"]), "alcohol")
  # "nexcar" sin el gazetteer se corregiría; con la marca en el gazetteer no se toca
  r2 <- corregir_consulta("nexcar 700", vocab, marcas = c("nexcar"))
  expect_equal(r2$corregida, "nexcar 700")
  r3 <- corregir_consulta("gasa 700 ml", vocab)
  expect_equal(r3$corregida, "gasa 700ml")
  expect_length(r3$cambios, 0)
})

test_that("en un corpus pequeño el documento con los términos de la consulta queda primero", {
  obj <- corpus_prueba()
  for (e in c("tfidf", "bm25", "hibrida")) {
    r <- buscar(obj, "alcohol antiseptico", e, n = 5)
    expect_equal(r$resultados$id_anuncio[1], 1L, info = e)
    r2 <- buscar(obj, "micropore 24 mm", e, n = 5)
    expect_equal(r2$resultados$id_anuncio[1], 3L, info = e)
  }
  # Consulta vacía y consulta sin relación con la categoría
  expect_equal(buscar(obj, "", "tfidf")$motivo, "vacia")
  expect_equal(buscar(obj, "champu anticaspa", "tfidf")$motivo, "sin_relevantes")
})

test_that("el emparejamiento rechaza anuncios casi idénticos con presentaciones distintas", {
  nombres <- c("Shampoo Pantene Restauración x 400 ml",
               "SHAMPOO PANTENE PRO-V RESTAURACION 400ML",
               "Shampoo Pantene Restauración 700 ml")
  d <- data.frame(id_anuncio = 1:3, nombre_original = nombres,
                  presentacion_texto_origen = NA_character_, marca_original = "Pantene")
  gaz <- construir_gazetteer(d$marca_original)
  at <- extraer_atributos(d, gaz)
  docs <- cbind(data.frame(comercio = c("A", "B", "B")), at)
  expect_false(atributos_compatibles(docs[1, ], docs[3, ])$ok)
  expect_match(atributos_compatibles(docs[1, ], docs[3, ])$motivo, "contenido")
  expect_true(atributos_compatibles(docs[1, ], docs[2, ])$ok)
  M <- matriz_nombres(normalizar_texto(nombres), max_df = 1)$M
  p <- emparejar(docs, M, umbral = 0.3)
  expect_equal(nrow(p), 1)
  expect_equal(c(p$id_anuncio_a, p$id_anuncio_b), c(1L, 2L))
})

test_that("unifica variantes de escritura de una marca con Levenshtein", {
  u <- unificar_marcas(c("L'Oréal", "LOREAL", "Leukoplast", "Leukplast", "MK", "3M"))
  canon <- setNames(u$canonica, u$forma)
  expect_equal(canon[["l oreal"]], canon[["loreal"]])
  expect_equal(canon[["leukplast"]], canon[["leukoplast"]])
  expect_false(canon[["mk"]] == canon[["3m"]])
})
