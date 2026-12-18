# Pruebas del Taller 4 (módulo texto.R). Usan datos pequeños de ejemplo, no la base de la entrega.
library(testthat)
source("../texto.R")

test_that("la normalización quita HTML, tildes y mayúsculas sin tocar números ni unidades", {
  entrada <- "<p><b>LÁPIZ</b> Labial&nbsp;Mate&amp;Brillo 1,5 L N°0</p>"
  salida <- normalizar_texto(entrada)
  expect_false(grepl("<", salida, fixed = TRUE))              # sin etiquetas
  expect_false(grepl("&nbsp;|&amp;", salida))                 # sin entidades
  expect_true(grepl("lapiz labial mate", salida))             # minúsculas y sin tildes
  expect_true(grepl("1.5 l", salida, fixed = TRUE))           # decimal con coma -> punto, unidad conservada
  expect_true(grepl("n 0", salida, fixed = TRUE))             # el grado no pega las letras con el número
  expect_equal(normalizar_texto("1.000 ml"), "1000 ml")       # separador de miles
})

test_that("un pack x 3 de 200 g da 600 g y 3 unidades", {
  a <- atributos_presentacion(c("Pack x 3 de 200 g", "2 unidades de 400 g", "Labial Tubo x 4 ml",
                                "Caja x 30 tabletas"))
  expect_equal(a$contenido_total[1], 600)
  expect_equal(a$n_unidades[1], 3)
  expect_equal(a$unidad[1], "g")
  expect_equal(a$contenido_total[2], 800)
  expect_equal(a$contenido_total[3], 4)                       # "x 4 ml" es contenido, no un pack
  expect_equal(a$n_unidades[3], 1)
  expect_equal(a$contenido_total[4], 30)
  expect_equal(a$unidad[4], "unidad")
})

test_that("la corrección arregla una palabra mal escrita y no toca marcas ni números", {
  vocab <- c("pestanina", "essence", "labial", "champu", "solar", "protector")
  df <- c(40L, 120L, 300L, 20L, 80L, 90L)
  bigramas <- c("protector solar" = 5L)
  cor <- corregir_consulta("protector solr 400", vocab, df, protegidas = c("loreal"),
                           bigramas = bigramas)
  expect_equal(cor$texto, "protector solar 400")               # corrección por contexto y número intacto
  cor2 <- corregir_consulta("loreal labial", vocab, df, protegidas = c("loreal"))
  expect_equal(cor2$texto, "loreal labial")                    # una marca no se corrige aunque no esté en el vocabulario
  cor3 <- corregir_consulta("pestaina", vocab, df)
  expect_equal(cor3$texto, "pestanina")
  expect_equal(nrow(cor3$cambios), 1)
})

test_that("en un corpus pequeño, el anuncio con los términos de la consulta queda primero", {
  docs <- data.frame(
    anuncio_id = 1:3, comercio = c("farmatodo", "exito", "cromantic"),
    nombre = c("Labial Mate Essence 4 ml", "Base liquida Catrice 30 ml", "Sombra de ojos Samy paleta"),
    marca = c("ESSENCE", "CATRICE", "SAMY"), marca_fuente = "nombre",
    contenido_unitario = c(4, 30, 1), unidad = c("mL", "mL", "unidad"), n_unidades = c(1, 1, 1),
    contenido_total = c(4, 30, 1), patron = "masa", variante = NA_character_, stringsAsFactors = FALSE)
  idx <- construir_indice(docs, texto_para_indice(docs$nombre, rep(NA, 3), docs$marca),
                          docs$nombre, min_df = 1L, k_lsa = 2L)
  for (estrategia in c("tfidf_palabras", "bm25", "hibrida")) {
    r <- buscar("labial mate", idx, gaz = character(0), estrategia = estrategia, k = 3L)
    expect_gt(nrow(r$resultados), 0)
    expect_equal(docs$anuncio_id[r$resultados$fila[1]], 1L)
  }
  vacia <- buscar("champu anticaspa", idx, estrategia = "tfidf_palabras", k = 3L)
  expect_equal(nrow(vacia$resultados), 0)                      # ningún anuncio relevante: sin resultados
})

test_that("el emparejamiento rechaza dos anuncios casi idénticos con presentaciones distintas", {
  docs <- data.frame(
    anuncio_id = c(1L, 2L, 3L), comercio = c("farmatodo", "exito", "exito"),
    marca = c("ESSENCE", "ESSENCE", "ESSENCE"),
    contenido_total = c(400, 700, 400), unidad = c("mL", "mL", "mL"), n_unidades = c(1, 1, 1),
    variante = c(NA, NA, NA), stringsAsFactors = FALSE)
    nombres <- c("Shampoo Essence Mate Restauracion 400 ml", "Shampoo Essence Mate Restauracion 700 ml",
                 "SHAMPOO ESSENCE MATE RESTAURACION 400ML")
  X <- pesos_tfidf(matriz_conteo(tokenizar(nombres), vocabulario(tokenizar(nombres), 1L)$terminos),
                   vocabulario(tokenizar(nombres), 1L)$df)$X
  cand <- candidatos_emparejamiento(docs, X, min_puntaje = 0.2)
  pares <- paste(cand$anuncio_a, cand$anuncio_b)
  expect_false("1 2" %in% pares)                               # 400 mL frente a 700 mL: no se empareja
  expect_true("1 3" %in% pares)                                # 400 mL frente a 400 mL: sí se empareja
  expect_false(any(pares == "2 3"))
})

test_that("una variante declarada distinta impide el emparejamiento y la ausencia exige más puntaje", {
  docs <- data.frame(
    anuncio_id = c(1L, 2L, 3L), comercio = c("farmatodo", "exito", "cromantic"),
    marca = "LOREAL PARIS", contenido_total = 4, unidad = "mL", n_unidades = 1,
    variante = c("420", "421", NA), stringsAsFactors = FALSE)
  nombres <- c("Labial Infallible Matte 420 vino", "Labial Infallible Matte 421 vino",
               "Labial Infallible Matte vino")
  X <- pesos_tfidf(matriz_conteo(tokenizar(nombres), vocabulario(tokenizar(nombres), 1L)$terminos),
                   vocabulario(tokenizar(nombres), 1L)$df)$X
  cand <- candidatos_emparejamiento(docs, X, min_puntaje = 0.2)
  pares <- paste(cand$anuncio_a, cand$anuncio_b)
  expect_false("1 2" %in% pares)                               # variantes 420 y 421 distintas: conflicto
  expect_true("1 3" %in% pares)                                # una variante ausente: el par sigue siendo candidato
  expect_true(cand$sin_variante[pares == "1 3"])
  # Con un umbral sin variante de 0.99, el par sin variante no pasa (su puntaje es menor)
  expect_false("1 3" %in% paste(aplicar_umbral(cand, 0.1, 0.99)$anuncio_a, aplicar_umbral(cand, 0.1, 0.99)$anuncio_b))
  expect_equal(normalizar_codigo_variante(c("tn120", "T120", "120", "t01")), c("120", "120", "120", "1"))
})

test_that("los grupos validados unen pares y se detectan anuncios de una misma tienda repetidos", {
  pares <- data.frame(anuncio_a = c(1L, 2L, 4L), anuncio_b = c(2L, 3L, 5L), stringsAsFactors = FALSE)
  g <- grupos_validados(pares)
  expect_equal(g$grupo[g$anuncio_id == 1], g$grupo[g$anuncio_id == 3])   # 1-2 y 2-3 forman un solo grupo
  expect_false(g$grupo[g$anuncio_id == 4] == g$grupo[g$anuncio_id == 1])
  expect_equal(length(unique(g$grupo)), 2)
})
