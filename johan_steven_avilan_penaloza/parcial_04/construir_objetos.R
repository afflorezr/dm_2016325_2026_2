# construir_objetos.R — Taller 4
# Reconstruye con un solo comando todos los objetos precalculados a partir de la
# base: tablas corpus_texto, atributos_texto, emparejamientos_auto,
# candidatos_emparejamiento, productos_auto, temas, temas_anuncio, las vistas
# v_ultimo_precio_texto y v_canasta, y el archivo objetos_texto.rds.
#
# Funciona con cualquier directorio de trabajo: las rutas se calculan a partir
# de la ubicación de este archivo (no se usa setwd()). Desde la raíz del repositorio:
#   source("johan_steven_avilan_penaloza/parcial_04/construir_objetos.R")      # en R / RStudio
#   Rscript johan_steven_avilan_penaloza/parcial_04/construir_objetos.R        # en la terminal
#
# Lee las revisiones manuales de revisiones/pares_revisados.csv para fijar el
# estado (validada/rechazada) de los emparejamientos revisados.

carpeta_proyecto <- local({
  args <- commandArgs(trailingOnly = FALSE)
  f <- sub("^--file=", "", args[grep("^--file=", args)])
  if (length(f) == 1 && nzchar(f)) {
    dirname(normalizePath(f, winslash = "/"))
  } else {
    of <- NULL
    for (i in rev(seq_len(sys.nframe()))) {
      x <- sys.frame(i)$ofile
      if (!is.null(x)) { of <- x; break }
    }
    if (!is.null(of)) dirname(normalizePath(of, winslash = "/"))
    else if (file.exists("texto.R")) getwd()
    else file.path(getwd(), "johan_steven_avilan_penaloza", "parcial_04")
  }
})
ruta <- function(...) file.path(carpeta_proyecto, ...)
stopifnot("No se encontró texto.R en la carpeta del proyecto" = file.exists(ruta("texto.R")))

source(ruta("db.R"), encoding = "UTF-8")
source(ruta("texto.R"), encoding = "UTF-8")

con <- abrir_db(ruta("comparador_precios.sqlite"))
obj <- construir_objetos_texto(con, ruta("objetos_texto.rds"), revisiones = ruta("revisiones"))
cat(sprintf("Documentos: %d | vocabulario TF-IDF: %d | n-gramas de caracteres: %d | temas: %d\n",
            obj$n_docs, length(obj$tfidf$vocab), length(obj$chars$vocab), obj$k_temas))
cat(sprintf("Emparejamientos propuestos: %d\n",
            DBI::dbGetQuery(con, "SELECT COUNT(*) n FROM emparejamientos_auto")$n))
cerrar_db(con)
