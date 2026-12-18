test_that("la normalización quita HTML, entidades, tildes, mayúsculas y notas de edición", {
  x <- "<p><strong>FÓRMULA</strong> Nutricional &aacute;cida [VALIDAR sabor: dice fresa] para Niños</p>"
  expect_equal(normalizar(x), "formula nutricional acida para ninos")
})

test_that("la normalización conserva números y unidades en forma estándar", {
  expect_equal(normalizar("Ensure Tarro X 400Gr"), "ensure tarro x 400 g")
  expect_equal(normalizar("Botella 1.000 ml"), "botella 1000 ml")
  expect_equal(normalizar("Bebida 1,5 L x3"), "bebida 1.5 l x 3")
  expect_equal(normalizar("Pediasure 10+ Vainilla"), "pediasure 10plus vainilla")
})

test_that("las stopwords que cambian el producto se conservan", {
  tk <- tokenizar(normalizar("Bebida sin azúcar con fibra para diabetes de la casa"))[[1]]
  expect_true(all(c("sin", "con", "para") %in% tk))
  expect_false(any(c("de", "la") %in% tk))
})
