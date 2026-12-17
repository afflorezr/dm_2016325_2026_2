archivos <- c("app.R","db.R","scraper.R","canasta.R","comparacion_ejecuciones.R","actualizacion_t2.R","validacion.R","previsualizacion_t2.R","paso23_disponibilidad_t2.R","texto.R","modelo.R","triadas.R","panel.R","indice.rds","comparador_precios.sqlite","pares_revisados.csv","capturas.zip","renv.lock")
stopifnot(all(file.exists(archivos)))
if(!requireNamespace("rsconnect",quietly=TRUE)) stop("Instala rsconnect con install.packages('rsconnect').")
cuentas <- rsconnect::accounts()
cuentas <- cuentas[cuentas$server=="shinyapps.io",,drop=FALSE]
if(nrow(cuentas)!=1) stop("Configura una sola cuenta shinyapps.io en rsconnect o selecciona manualmente la que corresponde.")
cuenta <- cuentas$name[1]
nombre_app <- "dermatologia-taller-4"
dep <- rsconnect::appDependencies(".",appFiles=archivos,dependencyResolution="library")
stopifnot(nrow(dep)>0)
ok <- rsconnect::deployApp(appDir=".",appName=nombre_app,appFiles=archivos,account=cuenta,server="shinyapps.io",launch.browser=TRUE,dependencyResolution="library")
if(!isTRUE(ok)) stop("No se pudo confirmar el despliegue. Revisa el registro y vuelve a intentar.")
apps <- rsconnect::applications(account=cuenta,server="shinyapps.io")
url <- apps$url[apps$name==nombre_app]
if(length(url)!=1 || !grepl("^https://",url)) stop("Aplicación desplegada; verifica manualmente la dirección pública en el panel de shinyapps.io.")
lineas <- readLines("README.md",encoding="UTF-8")
lineas[grepl("^\\*\\*Aplicación del Taller 4",lineas)] <- paste0("**Aplicación del Taller 4** · [Abrir aplicación publicada](",url,").")
writeLines(lineas,"README.md",useBytes=TRUE)
cat("\nURL PÚBLICA CONFIRMADA:",url,"\n")
