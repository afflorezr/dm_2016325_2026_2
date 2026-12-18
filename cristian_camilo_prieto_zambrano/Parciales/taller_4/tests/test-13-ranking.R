test_that("el documento con los términos de la consulta queda primero (ambas estrategias)", {
  m <- modelos_ejemplo()
  a <- buscar("acondicionador rizos", m, "A", k = 3)
  b <- buscar("acondicionador rizos", m, "B", k = 3)
  expect_equal(m$ids[a$filas[1]], 4L)
  expect_equal(m$ids[b$filas[1]], 4L)
})

test_that("una consulta sin palabras del corpus no devuelve resultados", {
  m <- modelos_ejemplo()
  expect_length(buscar("bloqueador solar 400", m, "A")$filas, 0)
  expect_length(buscar("", m, "B")$filas, 0)
})
