source("../../texto.R",encoding="UTF-8")
source("../../triadas.R",encoding="UTF-8")
testthat::test_that("acentos y HTML",{
 testthat::expect_equal(normalizar("<b>LOCIÓN</b> TÓPICA"),"locion topica")
})
testthat::test_that("contenido y cantidades",{
 a <- cantidad(c("Pack x 3 de 200 g","1,5 L","1.000 ml","caja x 30 tabletas","3 frascos con 120 ml","2 unidades de 400 g"))
 testthat::expect_equal(a$total,c(600,1500,1000,30,360,800))
 testthat::expect_equal(a$paquete,c(3,1,1,30,3,2))
})
testthat::test_that("se respetan marcas y números",{
 testthat::expect_equal(corregir("acicloivr Genfar 500",c("aciclovir","genfer"),"genfar"),"aciclovir genfar 500")
})
testthat::test_that("las dos estrategias priorizan el documento pertinente",{
 o <- list(m=vectorizar(c("gel corporal","aciclovir crema","jabon")))
 for(m in c("TF-IDF","BM25")) testthat::expect_equal(which.max(buscar(o,"aciclovir crema",m)),2L)
})
testthat::test_that("se bloquean presentaciones y variantes distintas",{
 d <- data.frame(producto_original=c("Dermac gel 400 ml","Dermac gel 700 ml","Dermac gel 400 ml","Dermac max gel 400 ml"),descripcion_original="",lab="ejemplo",total=c(400,700,400,400),unidad="mL",paquete=1,conc=NA_character_,forma="gel",comercio_id=1:4)
 p <- pares(d)
 testthat::expect_equal(p$j,3L)
})
testthat::test_that("una consulta sin vocabulario no tiene coincidencias",{
 testthat::expect_equal(buscar(list(m=vectorizar(c("gel","crema"))),"motor"),c(0,0))
})
testthat::test_that("solo triángulos validados entran en la canasta",{
 d <- data.frame(id=letters[1:3],comercio_id=1:3,producto_original="gel",comparable=0)
 p <- data.frame(i=c(1,1,2),j=c(2,3,3),estado="validada")
 testthat::expect_equal(nrow(triadas(d,p)),3L)
 p$estado[1] <- "propuesta"
 testthat::expect_equal(nrow(triadas(d,p)),0L)
})

