# =============================================================================
# precalcular.R — reconstruye con un solo comando todos los objetos de texto
# del Taller 4 a partir de la base:
#
#     Rscript precalcular.R            (desde la carpeta taller_4/)
#
# Escribe en comparador_precios.sqlite (tablas nuevas; no toca las del T2):
#   texto_anuncios       texto limpio por anuncio (nombre, descripción, docs)
#   gazetteer_marcas     variantes de marca y su forma canónica
#   atributos_texto      marca, fabricante, contenido, unidades, sabor, línea
#   emparejamientos_auto pares propuestos entre comercios, con estado
#   temas                grupos temáticos (nombre y términos)
#   temas_anuncios       grupo de cada anuncio
# y el archivo modelos_texto.rds (BM25, TF-IDF de caracteres, vocabulario).
#
# Los estados "validada" / "rechazada" de los pares revisados a mano viven en
# pares_revisados.csv y se vuelven a aplicar en cada reconstrucción.
# =============================================================================

source("texto.R")
library(DBI)
library(RSQLite)

# Marcas de la regla del Taller 2 (MARCAS_STD de scraper.R), que se suman a
# los valores del campo marca de los sitios para construir el gazetteer.
MARCAS_T2 <- c("ensure", "glucerna", "pediasure", "prowhey", "proklein", "diben",
               "nutren", "fresubin", "fortisip", "ascenda", "enterex", "boost",
               "kalori", "nutrione", "supportan", "glutament", "ketocal", "monogen",
               "prosure", "pulmocare", "nepro", "casilan", "prosource", "frebini",
               "fortini", "anamix", "ensoy", "gerifood", "aukena", "klim",
               "argiment", "renament", "nutriadvance")

UMBRAL_EMPAREJAMIENTO <- 0.40     # elegido con la curva P/R/F1 (ver taller_4.qmd)
K_TEMAS <- 9                      # elegido por silueta e interpretación (ver .qmd)
METODO_EMPAREJAMIENTO <- "reglas(marca,contenido,unidades,sabor,linea)+coseno_char3-5"

ARCHIVO_MODELOS <- "modelos_texto.rds"
ARCHIVO_REVISADOS <- "pares_revisados.csv"
ARCHIVO_NOMBRES_TEMAS <- "nombres_temas.csv"

# Anuncios de la categoría (unidad de análisis = anuncio, no observación)
leer_corpus <- function(con) {
  dbGetQuery(con, "
    SELECT id_anuncio, id_comercio, nombre, marca, texto_original, subcategoria,
           subcategoria_std, url, id_producto, comparable
    FROM anuncios WHERE excluido = 0 ORDER BY id_anuncio")
}

nombrar_temas <- function(terminos, archivo = ARCHIVO_NOMBRES_TEMAS) {
  auto <- vapply(terminos, function(t) paste(head(t, 3), collapse = " / "), character(1))
  if (file.exists(archivo)) {
    nm <- read.csv(archivo, stringsAsFactors = FALSE, encoding = "UTF-8")
    # el nombre manual solo se usa si los términos del grupo no cambiaron
    clave <- vapply(terminos, function(t) paste(head(t, 3), collapse = " / "), character(1))
    i <- match(clave, nm$terminos_clave)
    auto[!is.na(i)] <- nm$nombre[i[!is.na(i)]]
  }
  auto
}

precalcular <- function(db = "comparador_precios.sqlite", k_temas = K_TEMAS,
                        umbral = UMBRAL_EMPAREJAMIENTO, verbose = TRUE) {
  t0 <- Sys.time()
  con <- dbConnect(SQLite(), db)
  on.exit(dbDisconnect(con), add = TRUE)
  an <- leer_corpus(con)

  # 1. Texto procesado (el original no se modifica)
  tx  <- separar_texto_original(an$texto_original)
  nom <- normalizar(an$nombre)
  des <- normalizar(tx$descripcion)

  # 2. Gazetteer y atributos
  gz  <- construir_gazetteer(an$marca, MARCAS_T2)
  atr <- extraer_atributos(an, gz, tx$descripcion)

  # 3. Representaciones del buscador
  docA <- paste(nom, nom, des)                                     # BM25
  docB <- paste(nom, ifelse(is.na(atr$marca), "", atr$marca))      # n-gramas
  modelos <- list(
    ids       = an$id_anuncio,
    bm25      = construir_bm25(docA),
    char      = construir_tfidf_char(docB),
    atributos = atr,
    gazetteer = gz,
    vocab     = vocabulario_corpus(paste(nom, des)),
    creado    = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
    n_anuncios = nrow(an))

  # 4. Emparejamiento
  pares <- emparejar(atr, an$id_comercio, an$id_anuncio, modelos$char$M, umbral)
  pares$comercio_a <- an$id_comercio[match(pares$id_anuncio_a, an$id_anuncio)]
  pares$comercio_b <- an$id_comercio[match(pares$id_anuncio_b, an$id_anuncio)]
  pares$metodo <- METODO_EMPAREJAMIENTO
  pares$estado <- "propuesta"
  pares$fecha  <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  if (file.exists(ARCHIVO_REVISADOS)) {
    rev <- read.csv(ARCHIVO_REVISADOS, stringsAsFactors = FALSE)
    rev <- rev[rev$estado %in% c("validada", "rechazada"), ]
    k_p <- paste(pmin(pares$id_anuncio_a, pares$id_anuncio_b), pmax(pares$id_anuncio_a, pares$id_anuncio_b))
    k_r <- paste(pmin(rev$id_anuncio_a, rev$id_anuncio_b), pmax(rev$id_anuncio_a, rev$id_anuncio_b))
    i <- match(k_p, k_r)
    pares$estado[!is.na(i)] <- rev$estado[i[!is.na(i)]]
  }

  # 4b. Grupos: (i) con los pares propuestos no rechazados, para contar
  # cuántos productos quedan en 2 o 3 comercios (sección 6.1.3); (ii) con
  # los pares validados a mano, para la canasta.
  comercio_de <- setNames(an$id_comercio, an$id_anuncio)
  es_comp <- setNames(an$id_producto, an$id_anuncio)
  g_prop <- resumir_grupos(pares[pares$estado != "rechazada", ], comercio_de)
  gp <- unique(g_prop[g_prop$valido, c("grupo", "n_comercios")])
  # un grupo "nuevo" no es uno de los 10 comparables del Taller 1/2
  nuevos <- vapply(gp$grupo, function(k) all(is.na(es_comp[as.character(g_prop$id_anuncio[g_prop$grupo == k])])), logical(1))
  modelos$resumen_emparejamiento <- list(
    pares = nrow(pares),
    grupos_3_comercios = sum(gp$n_comercios == 3), grupos_2_o_mas = nrow(gp),
    nuevos_3_comercios = sum(gp$n_comercios == 3 & nuevos), nuevos_2_o_mas = sum(nuevos),
    grupos_conflicto = length(unique(g_prop$grupo[!g_prop$valido])))
  g_val <- resumir_grupos(pares[pares$estado == "validada", ], comercio_de)
  g_val <- g_val[g_val$valido & g_val$n_comercios == 3, ]
  if (nrow(g_val) > 0) {
    ks <- sort(unique(g_val$grupo))
    g_val$id_grupo <- sprintf("A%02d", match(g_val$grupo, ks))
    g_val$nombre <- vapply(g_val$grupo, function(k) {
      i <- g_val$id_anuncio[g_val$grupo == k]
      an$nombre[match(i, an$id_anuncio)][which.min(nchar(an$nombre[match(i, an$id_anuncio)]))]
    }, character(1))
    # Los grupos que son exactamente un comparable P01-P10 ya están en la canasta
    ya <- vapply(g_val$grupo, function(k) all(!is.na(es_comp[as.character(g_val$id_anuncio[g_val$grupo == k])])), logical(1))
    g_val <- g_val[!ya, ]
  }
  grupos_canasta <- if (nrow(g_val) > 0) g_val[, c("id_grupo", "nombre", "id_anuncio", "id_comercio")]
                    else data.frame(id_grupo = character(), nombre = character(), id_anuncio = integer(), id_comercio = character())

  # 5. Temas (LSA + K-means), sin marcas ni presentaciones
  tt <- tokens_tema(paste(nom, des), gz)
  plantilla <- terminos_plantilla(tt, an$id_comercio)
  Xt <- tfidf_palabras(quitar_terminos(tt, plantilla))
  ft <- ajustar_temas(Xt, k_temas)
  terminos <- terminos_por_grupo(Xt, ft$grupo)
  nombres <- nombrar_temas(terminos)
  temas <- data.frame(grupo = seq_along(terminos), nombre = nombres,
                      terminos = vapply(terminos, paste, character(1), collapse = ", "),
                      n_anuncios = as.integer(table(factor(ft$grupo, levels = seq_along(terminos)))),
                      stringsAsFactors = FALSE)
  modelos$temas <- list(plantilla = plantilla, silueta = silueta_media(ft$Z, ft$grupo), k = k_temas,
                        varianza_lsa = ft$varianza)

  # 6. Escritura (tablas propias del Taller 4, se reemplazan completas)
  dbWithTransaction(con, {
    dbWriteTable(con, "texto_anuncios", data.frame(
      id_anuncio = an$id_anuncio, nombre_limpio = nom, descripcion_limpia = des,
      documento_bm25 = docA, documento_char = docB,
      n_palabras = lengths(tokenizar(paste(nom, des))),
      tenia_html = as.integer(grepl("<[a-zA-Z/][^>]*>", an$texto_original)),
      tenia_nota_edicion = as.integer(grepl(PATRON_NOTAS_EDICION, an$texto_original, perl = TRUE))),
      overwrite = TRUE)
    dbWriteTable(con, "gazetteer_marcas", gz, overwrite = TRUE)
    dbWriteTable(con, "atributos_texto", atr, overwrite = TRUE)
    dbWriteTable(con, "emparejamientos_auto",
                 pares[, c("id_anuncio_a", "id_anuncio_b", "comercio_a", "comercio_b",
                           "puntaje", "metodo", "estado", "fecha")], overwrite = TRUE)
    dbWriteTable(con, "grupos_emparejados", grupos_canasta, overwrite = TRUE)
    dbWriteTable(con, "temas", temas, overwrite = TRUE)
    dbWriteTable(con, "temas_anuncios", data.frame(id_anuncio = an$id_anuncio, grupo = ft$grupo),
                 overwrite = TRUE)
  })
  saveRDS(modelos, ARCHIVO_MODELOS, compress = "xz")

  if (verbose) {
    cat(sprintf("Anuncios: %d | vocabulario BM25: %d | n-gramas: %d | pares: %d | temas: %d (silueta %.3f)\n",
                nrow(an), length(modelos$bm25$vocab), length(modelos$char$vocab),
                nrow(pares), k_temas, modelos$temas$silueta))
    r <- modelos$resumen_emparejamiento
    cat(sprintf("Productos emparejados: %d en 3 comercios, %d en 2 o más (nuevos: %d y %d); grupos con conflicto: %d; en la canasta: %d\n",
                r$grupos_3_comercios, r$grupos_2_o_mas, r$nuevos_3_comercios, r$nuevos_2_o_mas,
                r$grupos_conflicto, length(unique(grupos_canasta$id_grupo))))
    cat(sprintf("Tiempo total: %.1f s\n", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  }
  invisible(modelos)
}

if (sys.nframe() == 0) precalcular()
