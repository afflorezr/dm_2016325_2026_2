source("../../validacion.R",encoding="UTF-8")
testthat::test_that("precios ausentes, infinitos o no positivos se rechazan",{
 testthat::expect_equal(fallas_positividad(c(NA,0,-1,Inf,0.5,3500)),c(TRUE,TRUE,TRUE,TRUE,FALSE,FALSE))
})
testthat::test_that("paneles sin consultas directas",{
 for(f in c("../../app.R","../../panel.R"))
 testthat::expect_false(any(grepl("dbGetQuery|SELECT +[a-zA-Z_*]",readLines(f,encoding="UTF-8"))))
})
