# Pruebas del Taller 4 (texto.R). Usan textos pequeños de ejemplo, no la base.

test_that("normaliza un texto con HTML, tildes y mayúsculas sin perder números ni unidades", {
  x <- "<p>JARABE para la Tos&nbsp;Ni&ntilde;os <b>\u00c9XITO</b></p>"
  expect_equal(normalizar_texto_t4(x), "jarabe para la tos ninos exito")
  expect_equal(normalizar_texto_t4("Jarabe 1,5 L"), "jarabe 1500ml")
  expect_equal(normalizar_texto_t4("Frasco x 120 ML"), "frasco x120ml")
  expect_equal(normalizar_texto_t4("Loratadina10mg"), "loratadina 10mg")
  # las stopwords que cambian el producto se conservan
  t <- tokenizar("Jarabe sin azúcar para la tos", "stopwords")[[1]]
  expect_true(all(c("sin", "para") %in% t))
  expect_false("la" %in% t)
})

test_that("extrae el contenido de un paquete múltiple", {
  r <- extraer_contenido_t4(c("Pack x 3 de 200 g", "2 unidades de 400 g", "Caja x 30 tabletas",
                              "Inhalador x 200 dosis", "Jarabe frasco x 120 ml"))
  expect_equal(r$contenido_valor, c(600, 800, 30, 200, 120))
  expect_equal(r$contenido_unidad, c("g", "g", "unidad", "unidad", "mL"))
  expect_equal(r$n_unidades, c(3L, 2L, 30L, 1L, 1L))
  expect_equal(r$tipo_unidad[3:4], c("tableta", "dosis"))
})

test_that("corrige una palabra mal escrita y no corrige marcas ni números", {
  idx <- indice_prueba(c("Loratadina MK 10 mg caja x 10 tabletas", "Dolex Gripa x 12 tabletas",
                         "Acetilcisteina 600 mg x 10 sobres"))
  p <- preparar_consulta("loratadna 10 mg", idx)
  expect_equal(p$cambios$corregida, "loratadina")
  expect_equal(p$corregida, "loratadina 10mg")
  # "gripax" es una marca del gazetteer: no se cambia por "gripa" aunque esté a distancia 1
  expect_equal(preparar_consulta("gripax", idx)$corregida, "gripax")
  # el número no se "corrige" a 600
  p3 <- preparar_consulta("acetilcisteina 400", idx)
  expect_equal(p3$corregida, "acetilcisteina 400")
  expect_equal(nrow(p3$cambios), 0)
  # y se puede buscar el texto original
  expect_equal(preparar_consulta("loratadna", idx, corregir = FALSE)$corregida, "loratadna")
})

test_that("el documento con los términos de la consulta queda primero en las tres estrategias", {
  idx <- indice_prueba(c("Loratadina 10 mg x 10 tabletas", "Ambroxol jarabe 120 ml",
                         "Acetaminofen 500 mg x 20 tabletas"))
  prep <- preparar_consulta("ambroxol jarabe", idx)
  for (e in unname(ESTRATEGIAS)) {
    r <- buscar(prep, idx, e, n = 3)
    expect_equal(r$id_anuncio[1], "t:2", info = e)
  }
  # una consulta sin relación con el corpus no devuelve resultados relevantes
  expect_equal(nrow(buscar(preparar_consulta("zzzz", idx), idx, "bm25")), 0)
})

test_that("el emparejamiento rechaza dos anuncios casi idénticos con presentaciones distintas", {
  cp <- corpus_prueba(c("Shampoo Pantene Restauración x 400 ml",
                        "SHAMPOO PANTENE PRO-V RESTAURACION 400ML",
                        "Shampoo Pantene Restauración 700 ml"),
                      comercios = c("A", "B", "B"))
  atr <- extraer_atributos(cp, gaz_prueba)
  pares <- pares_candidatos(atr, representacion_emparejamiento(cp$doc_emparejamiento))
  expect_equal(pares$motivo[pares$id_b == "t:3"], "contenido distinto")
  expect_true(is.na(pares$motivo[pares$id_b == "t:2"]))
  prop <- proponer_pares(pares, umbral = 0)
  expect_equal(nrow(prop), 1)
  expect_equal(prop$id_b, "t:2")
})

test_that("unifica variantes de escritura de una marca con Levenshtein sin unir marcas distintas", {
  u <- unificar_marcas(c("Tecnoquimicas", "Tecnoquimica", "La Sante", "Lasante", "Brontol", "Bronxol"))
  canon <- setNames(u$clave_canonica, u$forma)
  expect_equal(canon[["tecnoquimicas"]], canon[["tecnoquimica"]])
  expect_false(canon[["brontol"]] == canon[["bronxol"]])
  expect_equal(sum(u$forma == "lasante"), 1)   # "La Sante" y "Lasante" quedan en una sola forma
})

test_that("marca el menor precio por unidad sin mezclar unidades", {
  m <- marcar_mas_barato(c(100, 80, 5, 7), c("mL", "mL", "tableta", "tableta"))
  expect_equal(m, c(FALSE, TRUE, TRUE, FALSE))
})
