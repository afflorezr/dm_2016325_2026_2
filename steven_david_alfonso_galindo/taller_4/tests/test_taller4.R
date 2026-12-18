# Pruebas del Taller 4 (módulo texto.R). Usan datos pequeños escritos aquí,
# nunca la base de la entrega. Se corren junto con las del Taller 2:
#   Rscript -e 'testthat::test_dir("tests")'

library(testthat)
source("../texto.R", encoding = "UTF-8")

# Corpus pequeño de ejemplo, con los campos que produce extraer_atributos()
corpus_ejemplo <- c(
  "Perfume Versace Eros EDT 100 ml",
  "Perfume Dolce & Gabbana Light Blue Pour Homme 100 ml",
  "Armaf Club de Nuit Iconic EDP 105 ml",
  "Perfume Mujer Good Girl 50 ml Eau de Parfum",
  "Perfume Unisex Oud Royal EDP 100 ml")

test_that("1. normaliza un texto con HTML, tildes y mayúsculas", {
  x <- normalizar_texto("<p>Perfume ÁGATA Ruiz <b>De Beso</b> x 100 ML &amp; Más</p>")
  expect_equal(x, "perfume agata ruiz de beso x 100ml y mas")
  # el código interno de La Riviera no llega al texto procesado
  expect_equal(normalizar_texto("VERSACE, EROS EDT, V115-016, 100 ML"), "versace eros edt 100ml")
  # decimales y miles
  expect_equal(normalizar_texto("Colonia 1.000 ml"), "colonia 1000ml")
  expect_equal(normalizar_texto("Perfume 1,5 L"), "perfume 1.5l")
  # las siglas con puntos se unen; los decimales y "J.Lo" no se tocan
  expect_equal(normalizar_texto("AFNAN, 9 P.M. REBEL EDP, N218-010, 100ML"), "afnan 9 pm rebel edp 100ml")
  expect_equal(normalizar_texto("Colonia C.L.U.B 3.4 oz"), "colonia club 3.4oz")
  expect_equal(normalizar_texto("J.Lo Glow"), "j lo glow")
})

test_that("2. extrae el contenido de un paquete múltiple", {
  p <- extraer_contenido(normalizar_texto(c("Pack x 3 de 200 g", "2 unidades de 400 g",
                                            "Perfume EDP 100 ML caja x 1", "3.4 FL OZ")))
  expect_equal(p$contenido[1], 200)
  expect_equal(p$unidades[1], 3)
  expect_equal(p$contenido_total[1], 600)
  expect_equal(p$unidad[1], "g")
  expect_equal(p$contenido_total[2], 800)
  expect_equal(p$unidades[3], 1)          # "caja x 1" no es un paquete
  expect_equal(p$contenido[4], 101)       # onzas a mL
  # una "L" con apóstrofo no es un litro: "N° 5 L'Eau" no dice el tamaño
  expect_true(is.na(extraer_contenido(normalizar_texto("N° 5 L'Eau"))$contenido))
})

test_that("3. corrige una palabra mal escrita y no corrige marcas ni números", {
  voc <- construir_vocabulario(tokenizar(normalizar_texto(corpus_ejemplo)))
  r <- corregir_consulta("versase eros 100 ml", voc, marcas = c("versace", "armaf"))
  expect_equal(unname(r$cambios), "versace")
  expect_equal(r$corregida, "versace eros 100ml")
  # una marca del diccionario que no está en el corpus no se toca
  expect_length(corregir_consulta("armaff 105 ml", voc, marcas = "armaff")$cambios, 0)
  # los números y tamaños tampoco ("105ml" no se vuelve "100ml")
  expect_equal(corregir_consulta("club 105ml", voc)$corregida, "club 105ml")
  # una palabra válida del español que no está en el corpus no se corrige
  expect_length(corregir_consulta("perfume con olor a oud", voc)$cambios, 0)
  # un alias de marca se cambia por la marca de los anuncios, y sus palabras
  # no se corrigen ("paco" no se vuelve "paso")
  voc2 <- construir_vocabulario(list(c("one", "million", "rabanne"), c("paso", "doble")))
  r <- corregir_consulta("One Milion Paco Rabanne", voc2, marcas = "rabanne",
                         alias = c("paco rabanne" = "rabanne"))
  expect_equal(r$corregida, "one million rabanne")
  expect_equal(corregir_consulta("paco", voc2, alias = c("paco rabanne" = "rabanne"))$corregida, "paco")
})

test_that("4. el documento con los términos de la consulta queda primero", {
  idx <- construir_indice(seq_along(corpus_ejemplo), normalizar_texto(corpus_ejemplo), max_df = 1)
  for (e in c("tfidf", "bm25")) {
    r <- buscar(idx, "club de nuit iconic", estrategia = e, k = 3)
    expect_equal(r$anuncio_id[1], 3)
    expect_true(r$relevante[1])
  }
  # una consulta de otra categoría no tiene resultados relevantes
  r <- buscar(idx, "bloqueador solar", "bm25", k = 3)
  expect_false(any(r$relevante))
})

test_that("5. el emparejamiento rechaza el mismo producto con otro tamaño", {
  nombres <- c("Shampoo Pantene Restauración x 400 ml",
               "SHAMPOO PANTENE PRO-V RESTAURACION 400ML",
               "Shampoo Pantene Restauración 700 ml")
  dic <- data.frame(forma = "pantene", marca = "pantene", frecuencia = 3)
  norm <- normalizar_texto(nombres)
  at <- cbind(anuncio_id = 1:3, comercio_id = c(1, 2, 3), extraer_atributos(norm, dic))
  at$linea <- extraer_linea(norm, at$marca)
  p <- emparejar(at, umbral = 0.3)
  propuestos <- paste(p$anuncio_id_a[p$propuesto], p$anuncio_id_b[p$propuesto])
  expect_true("1 2" %in% propuestos)       # 400 ml y 400 ml: mismo producto
  expect_false("1 3" %in% propuestos)      # 400 ml y 700 ml: no
  expect_false("2 3" %in% propuestos)
  # desempate por género: "9 PM Femme" (comercio 2) empata en texto con "9 P.M."
  # (sin género) y con "9 P.M. Pour Femme" del comercio 1; gana el de mujer
  nombres <- c("AFNAN, 9 P.M. EDP, N198-010, 100ML", "AFNAN, 9 P.M. POUR FEMME EDP, N201-010, 100ML",
               "Perfume Afnan 9 PM Femme EDP 100ml")
  dic <- data.frame(forma = "afnan", marca = "afnan", frecuencia = 3)
  norm <- normalizar_texto(nombres)
  at <- cbind(anuncio_id = 1:3, comercio_id = c(1, 1, 2), extraer_atributos(norm, dic))
  at$linea <- extraer_linea(norm, at$marca)
  p <- emparejar(at)
  propuestos <- paste(p$anuncio_id_a[p$propuesto], p$anuncio_id_b[p$propuesto])
  expect_equal(propuestos, "2 3")
})

test_that("6. el menor precio por unidad no mezcla unidades distintas", {
  m <- marcar_mas_barato(precio = c(100, 50, 30, 10), contenido_total = c(100, 100, 10, 100),
                         unidad = c("ml", "ml", "g", "ml"), relevante = c(TRUE, TRUE, TRUE, FALSE))
  expect_equal(m, c(FALSE, TRUE, TRUE, FALSE))   # el de 10 no es relevante
})

test_that("7. el EAN se normaliza; un EAN distinto no rechaza un par; el catálogo sí decide", {
  # UPC sin el cero inicial (como lo publica Farmatodo) = mismo código
  expect_equal(normalizar_gtin(c("85715166012", "085715166012", "0085715166012")),
               rep("00085715166012", 3))
  # registro sanitario, código corto y dígito de control errado no son EAN
  expect_true(all(is.na(normalizar_gtin(c("NSOC92672-19CO", "20", "085715166013", NA)))))
  ref <- data.frame(anuncio_id = 1:5, producto_id = c(NA, NA, "A", "B", NA),
                    ean = c("0085715166012", "7501234567893", NA, NA, "85715166012"))
  e <- estado_pares(a = c(1, 3, 1), b = c(2, 4, 5), referencia = ref)
  expect_equal(e$estado, c("propuesta", "rechazada", "validada"))
  rev <- data.frame(anuncio_a = 1, anuncio_b = 2, mismo_producto = 1)
  expect_equal(estado_pares(1, 2, ref, rev)$estado, "validada")
  # un grupo revisado como la misma presentación valida todos sus pares;
  # uno marcado 0 no cambia nada, porque no dice cuál anuncio sobra
  expect_equal(estado_pares(c(1, 2), c(2, 5), ref, grupos = data.frame(grupo = "1 2 5", mismo_producto = 1))$estado,
               c("validada", "validada"))
  expect_equal(estado_pares(1, 2, ref, grupos = data.frame(grupo = "1 2", mismo_producto = 0))$estado, "propuesta")
})
