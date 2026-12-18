test_that("se corrige una palabra mal escrita y no se corrigen marcas ni números", {
  vocab <- vocabulario_corpus(normalizar(c("shampoo anticaspa 400 ml", "protector solar 50 ml",
                                           "shampoo pantene restauracion")))
  r <- corregir_consulta("shampoo antikaspa", vocab)
  expect_equal(r$corregida, "shampoo anticaspa")
  r2 <- corregir_consulta("protector solr", vocab)
  expect_equal(r2$corregida, "protector solar")
  # "pantine" estaría a 1 edición de "pantene", pero es una marca protegida;
  # el número 401 no se cambia por 400
  r3 <- corregir_consulta("pantine 401", vocab, protegidas = c("pantine"))
  expect_equal(r3$corregida, "pantine 401")
})

test_that("las palabras cortas y las válidas del corpus no se corrigen", {
  vocab <- vocabulario_corpus(normalizar(c("leche en polvo", "lecho")))
  expect_equal(corregir_consulta("lecho", vocab)$corregida, "lecho")
  expect_equal(corregir_consulta("sal", vocab)$corregida, "sal")
})
