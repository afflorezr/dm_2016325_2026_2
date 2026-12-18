# construir_objetos.R
# Reconstruye con UN SOLO COMANDO todos los objetos precalculados del Taller 4
# a partir de comparador_precios.sqlite (no consulta los sitios):
#
#   Rscript construir_objetos.R            todo (incluye el conteo de excluidos desde raw/)
#   Rscript construir_objetos.R --rapido   sin el conteo de excluidos
#
# Escribe:
#   en la base   corpus_texto, atributos_texto, marcas_gazetteer, marcas_unificadas,
#                emparejamientos_auto, referencia_emparejamiento, temas,
#                temas_anuncios, corpus_excluidos
#   objetos/     indice_texto.rds (lo carga la app), resultados_construccion.rds
#                (lo lee taller_4.qmd) y hallazgos_borrador.md
#   revision/    plantillas para las revisiones a mano (no se sobrescriben)
#   raíz         evaluacion_consultas.csv y pares_revisados.csv, a partir de lo
#                marcado a mano en revision/
#
# La app también llama construir_objetos(..., completo = FALSE) después del
# botón "Actualizar precios" si entraron anuncios nuevos.

DIR_REVISION <- "revision"
SEMILLA <- 2026
ALFA_EMPAREJAMIENTO <- 0.5
K_TEMAS <- 4:15
N_MUESTRA_ATRIBUTOS <- 30

# Primeras palabras que no son marca (además de PALABRAS_NO_MARCA del Taller 1)
PALABRAS_NO_MARCA_T4 <- c(
  "solo", "online", "promo", "pague", "lleve", "inhalacion", "aerosol", "oral", "jeringa", "nuevo",
  "nueva", "tos", "gripa", "pediatrico", "adulto", "adultos", "gotas", "polvo", "granulado",
  "granulos", "suspension", "solucion", "ampolla", "pack", "combo", "kit", "alivio", "extracto",
  "propionato", "furoato", "clorhidrato", "diclorhidrato", "maleato", "bromuro", "sodico",
  "unguento", "pastillas", "pastilla", "crema", "spray", "vaporizador", "humidificador", "jbe",
  "jarabe", "tabletas", "capsulas", "sobres", "caja", "frasco", "inhalador", "nasal", "antigripal")
# Principios activos y términos terapéuticos (con las erratas del corpus): no son marca.
# Es función porque usa PRINCIPIOS_ACTIVOS de texto.R.
regex_no_marca_t4 <- function() paste0(
  "^(?:", paste(PRINCIPIOS_ACTIVOS, collapse = "|"), ")$|",
  "loratadin|ceti?ri[zc]+in+a|fexofenad|oximetaz|xilometaz|acetilcist|ambroxol|guaifen|guayacol|",
  "fluticas|salbutam|budesonid|montelukast|hedera|carbo?x?i?metilcist|carbocist|fenile?r?fina|",
  "dextrometor|clorfenir|difenhidr|ketotif|bilastin|desloratad|levoceti|antigrip|antihistamin|",
  "antialerg|expector|mucolit|descongest|antitusiv|broncodilat|resfriad|alergi|^asma$|^tos$")

mensaje <- function(...) message(format(Sys.time(), "%H:%M:%S"), " · ", ...)

semillas_taller1 <- function() {
  rbind(data.frame(patron = unname(MARCAS_COMERCIALES), canonica = names(MARCAS_COMERCIALES),
                   tipo = "marca", stringsAsFactors = FALSE),
        data.frame(patron = unname(LABORATORIOS), canonica = names(LABORATORIOS),
                   tipo = "laboratorio", stringsAsFactors = FALSE))
}

# ---------- Referencia para EVALUAR el emparejamiento (no es entrada del método) ----------

ean_farmatodo <- function(base) {
  ft <- base$comercio == "Farmatodo"
  e <- campo_ficha(base$ficha[ft], "C.{1,2}digo de barras")
  data.frame(id_anuncio = base$id_anuncio[ft], ean = stri_extract_first_regex(e, "\\d{8,14}"),
             stringsAsFactors = FALSE)[!is.na(stri_extract_first_regex(e, "\\d{8,14}")), ]
}

# La Rebaja no guardó el EAN en la base, pero sí en las copias crudas de raw/
# (campo items[].ean de VTEX). El sku de La Rebaja es el itemId.
ean_larebaja_raw <- function(dir_raw = file.path("raw", "larebaja")) {
  vacio <- data.frame(id_anuncio = character(0), ean = character(0), stringsAsFactors = FALSE)
  archivos <- list.files(dir_raw, pattern = "\\.json(\\.gz)?$", recursive = TRUE, full.names = TRUE)
  if (length(archivos) == 0) return(vacio)
  partes <- lapply(archivos, function(f) {
    d <- tryCatch(jsonlite::fromJSON(leer_texto_raw(f), simplifyVector = FALSE), error = function(e) NULL)
    if (!is.list(d) || length(d) == 0 || !is.null(names(d))) return(NULL)
    sku <- character(0); ean <- character(0)
    for (p in d) {
      if (!is.list(p) || is.null(p$items)) next
      for (it in p$items) {
        sku <- c(sku, as.character(it$itemId %||% NA))
        ean <- c(ean, as.character(it$ean %||% NA))
      }
    }
    data.frame(sku = sku, ean = ean, stringsAsFactors = FALSE)
  })
  r <- do.call(rbind, partes)
  if (is.null(r) || nrow(r) == 0) return(vacio)
  r$ean <- trimws(r$ean)
  r <- unique(r[!is.na(r$sku) & !is.na(r$ean) & nzchar(r$ean), ])
  data.frame(id_anuncio = paste0("larebaja:", r$sku), ean = r$ean, stringsAsFactors = FALSE)
}

construir_referencia <- function(con, base) {
  comp <- db_referencia_comparables(con)
  comp <- comp[comp$id_anuncio %in% base$id_anuncio, ]
  m <- merge(comp, comp, by = "id_producto_comun")
  m <- m[m$comercio.x < m$comercio.y, ]
  ref_comp <- data.frame(id_a = m$id_anuncio.x, id_b = m$id_anuncio.y, fuente = rep("comparables", nrow(m)),
                         en_uso = rep(1L, nrow(m)), nota = m$id_producto_comun, stringsAsFactors = FALSE)
  ef <- ean_farmatodo(base)
  el <- tryCatch(ean_larebaja_raw(), error = function(e) data.frame(id_anuncio = character(0), ean = character(0)))
  el <- el[el$id_anuncio %in% base$id_anuncio, ]
  ean <- rbind(ef, el)
  ean$comercio <- sub(":.*$", "", ean$id_anuncio)
  clave <- paste(ean$comercio, ean$ean)
  repetido <- ean$ean[duplicated(clave) | duplicated(clave, fromLast = TRUE)]
  me <- merge(ef, el, by = "ean")
  ref_ean <- data.frame(id_a = me$id_anuncio.x, id_b = me$id_anuncio.y, fuente = rep("ean", nrow(me)),
                        en_uso = as.integer(!(me$ean %in% repetido)),
                        nota = ifelse(me$ean %in% repetido, paste("EAN repetido en un comercio:", me$ean),
                                      paste("EAN", me$ean)), stringsAsFactors = FALSE)
  pares <- rbind(ref_comp, ref_ean)
  pares <- pares[!duplicated(clave_par(pares$id_a, pares$id_b)), ]
  ean_unico <- ean[!(ean$ean %in% repetido), ]
  list(pares = pares, ids_comparables = unique(comp$id_anuncio), comparables = comp,
       ean = setNames(ean_unico$ean, ean_unico$id_anuncio), n_ean_repetidos = length(unique(repetido)),
       n_ean_farmatodo = nrow(ef), n_ean_larebaja = nrow(el))
}

coincide_ean <- function(a, b, ean) {
  ea <- unname(ean[a]); eb <- unname(ean[b])
  ifelse(is.na(ea) | is.na(eb), NA_integer_, as.integer(ea == eb))
}

# ---------- Anuncios excluidos de la categoría (filtro de los talleres 1 y 2) ----------

contar_excluidos_taller1 <- function(con) {
  ej <- dbGetQuery(con, "SELECT id_ejecucion, comercio FROM ejecuciones
                         WHERE modo = 'online' AND estado = 'COMPLETA' ORDER BY fecha_inicio DESC")
  if (nrow(ej) == 0) return(data.frame())
  ultima <- ej$id_ejecucion[1]
  nombres <- vapply(COMERCIOS, function(c) c$nombre, character(1))
  claves <- names(COMERCIOS)[nombres %in% ej$comercio[ej$id_ejecucion == ultima]]
  do.call(rbind, lapply(claves, function(cl) {
    r <- tryCatch({
      crudo <- suppressMessages(FUNCIONES_SCRAPE[[cl]](offline = TRUE, fecha_offline = fecha_de_id(ultima),
                                                       id_ejecucion_offline = ultima))
      aud <- attr(filtrar_categoria_respiratorios(crudo, verbose = FALSE), "auditoria_filtro")
      aud <- as.data.frame(aud)
      aud$decision <- ifelse(aud$incluido, "incluido", "excluido")
      aud$motivo <- sub(":.*$", "", aud$motivo_filtro)
      t <- aggregate(sku_comercio ~ comercio + decision + motivo, data = aud,
                     FUN = function(z) length(unique(z)))
      names(t)[names(t) == "sku_comercio"] <- "anuncios"
      t$id_ejecucion <- ultima
      t
    }, error = function(e) data.frame(comercio = nombres[[cl]], decision = "sin dato",
                                      motivo = paste("No se pudo reprocesar raw/:", conditionMessage(e)),
                                      anuncios = NA_integer_, id_ejecucion = ultima))
    r
  }))
}

# ---------- Plantillas de revisión a mano ----------

escribir_csv <- function(d, ruta) utils::write.csv(d, ruta, row.names = FALSE, na = "", fileEncoding = "UTF-8")
# Lee los CSV de revisión aunque se hayan guardado desde Excel en español
# (separador ";", coma decimal y marca BOM al inicio).
leer_csv <- function(ruta) {
  primera <- readLines(ruta, n = 1, warn = FALSE, encoding = "UTF-8")
  n_pc <- lengths(regmatches(primera, gregexpr(";", primera)))
  n_c <- lengths(regmatches(primera, gregexpr(",", primera)))
  lector <- if (n_pc > n_c) utils::read.csv2 else utils::read.csv
  lector(ruta, stringsAsFactors = FALSE, fileEncoding = "UTF-8-BOM", na.strings = c("", "NA"))
}

plantilla_atributos <- function(corpus, atr, ids_comparables, ruta) {
  if (file.exists(ruta)) return(invisible(FALSE))
  set.seed(SEMILLA)
  otros <- setdiff(corpus$id_anuncio, ids_comparables)
  muestra <- c(ids_comparables, sample(otros, min(N_MUESTRA_ATRIBUTOS, length(otros))))
  tipo <- ifelse(muestra %in% ids_comparables, "comparable", "aleatorio")
  cp <- corpus[match(muestra, corpus$id_anuncio), ]
  a <- atr[match(muestra, atr$id_anuncio), ]
  d <- data.frame(id_anuncio = muestra, tipo_muestra = tipo, comercio = cp$comercio, nombre = cp$nombre,
                  presentacion = cp$presentacion,
                  marca_ref = a$marca, contenido_valor_ref = a$contenido_valor,
                  contenido_unidad_ref = a$contenido_unidad, n_unidades_ref = a$n_unidades,
                  variante_ref = a$variante, revisado = 0L, comentario = NA_character_,
                  stringsAsFactors = FALSE)
  escribir_csv(d, ruta)
  invisible(TRUE)
}

# Muestra de pares para revisar a mano (sección 6.1, punto 4): puntaje alto,
# cerca del umbral, desacuerdos con el EAN y triángulos completos (tres
# comercios) que, si se validan, entran a la canasta.
plantilla_pares <- function(prop, pares, ref, corpus, atr, umbral, ruta) {
  if (file.exists(ruta)) return(invisible(FALSE))
  clave_ref <- clave_par(ref$pares$id_a, ref$pares$id_b)
  prop$clave <- clave_par(prop$id_a, prop$id_b)
  prop$coincide_ean <- coincide_ean(prop$id_a, prop$id_b, ref$ean)
  fuera <- prop[!(prop$clave %in% clave_ref) & !(prop$id_a %in% ref$ids_comparables) &
                  !(prop$id_b %in% ref$ids_comparables), ]
  fuera <- fuera[order(-fuera$similitud), ]
  sel <- list()
  sel$alto <- head(fuera, 10)
  cerca <- fuera[order(fuera$similitud), ]
  sel$cerca_umbral <- head(cerca[!(cerca$clave %in% sel$alto$clave), ], 10)
  sel$ean_distinto <- head(prop[which(prop$coincide_ean == 0), ], 8)
  cob <- cobertura_pares(fuera)
  tri <- cob[cob$triangulo, ]
  if (nrow(tri) > 0) {
    set.seed(SEMILLA)
    tri <- tri[sample(nrow(tri), min(4, nrow(tri))), ]
    ids_tri <- unlist(strsplit(tri$anuncios, " | ", fixed = TRUE))
    sel$triangulo <- fuera[fuera$id_a %in% ids_tri & fuera$id_b %in% ids_tri, ]
  }
  # pares con el mismo EAN que el método NO propuso (el EAN dice que son iguales)
  ean_ref <- ref$pares[ref$pares$fuente == "ean" & ref$pares$en_uso == 1, ]
  no_prop <- ean_ref[!(clave_par(ean_ref$id_a, ean_ref$id_b) %in% prop$clave), ]
  if (nrow(no_prop) > 0) {
    # mismo sentido que pares_candidatos(): Farmatodo (a) < La Rebaja (b)
    np <- data.frame(id_a = no_prop$id_a, id_b = no_prop$id_b, stringsAsFactors = FALSE)
    np <- merge(np, pares[, c("id_a", "id_b", "similitud", "motivo")], all.x = TRUE)
    np$motivo[is.na(np$similitud)] <- "marca distinta o desconocida"
    set.seed(SEMILLA)
    np <- np[sample(nrow(np), min(5, nrow(np))), ]
    np$comercio_a <- corpus$comercio[match(np$id_a, corpus$id_anuncio)]
    np$comercio_b <- corpus$comercio[match(np$id_b, corpus$id_anuncio)]
    np$clave <- clave_par(np$id_a, np$id_b)
    np$coincide_ean <- 1L
    sel$ean_no_propuesto <- np
  }
  filas <- do.call(rbind, lapply(names(sel), function(t) {
    d <- sel[[t]]
    if (is.null(d) || nrow(d) == 0) return(NULL)
    data.frame(tipo_muestra = t, id_anuncio_a = d$id_a, id_anuncio_b = d$id_b, puntaje = d$similitud,
               propuesto = as.integer(t != "ean_no_propuesto"), coincide_ean = d$coincide_ean,
               motivo_regla = if ("motivo" %in% names(d)) d$motivo else NA_character_,
               stringsAsFactors = FALSE)
  }))
  if (is.null(filas)) return(invisible(FALSE))
  filas <- filas[!duplicated(clave_par(filas$id_anuncio_a, filas$id_anuncio_b)), ]
  info <- function(ids, sufijo) {
    cp <- corpus[match(ids, corpus$id_anuncio), ]
    a <- atr[match(ids, atr$id_anuncio), ]
    d <- data.frame(cp$comercio, cp$nombre, cp$presentacion, a$marca, a$presentacion_extraida, a$variante,
                    stringsAsFactors = FALSE)
    names(d) <- paste0(c("comercio", "nombre", "presentacion", "marca", "contenido", "variante"), sufijo)
    d
  }
  d <- cbind(id_revision = seq_len(nrow(filas)), filas[, c("tipo_muestra", "id_anuncio_a")],
             info(filas$id_anuncio_a, "_a"), id_anuncio_b = filas$id_anuncio_b, info(filas$id_anuncio_b, "_b"),
             filas[, c("puntaje", "propuesto", "coincide_ean", "motivo_regla")],
             umbral = umbral, correcto = NA_integer_, comentario = NA_character_)
  escribir_csv(d, ruta)
  invisible(TRUE)
}

# ---------- Construcción completa ----------

construir_objetos <- function(ruta_bd = RUTA_BD, completo = TRUE, contar_excluidos = completo) {
  t_total <- Sys.time()
  dir.create("objetos", showWarnings = FALSE)
  dir.create(DIR_REVISION, showWarnings = FALSE)
  con <- abrir_conexion(ruta_bd)
  on.exit(cerrar_conexion(con), add = TRUE)
  db_inicializar(con)
  fecha <- ahora()
  tiempos <- list()
  cronometro <- function(paso, t0) tiempos[[paso]] <<- round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 2)

  # 1. Corpus ---------------------------------------------------------
  t0 <- Sys.time(); mensaje("Corpus: un documento por anuncio")
  base <- db_corpus_base(con)
  corpus <- componer_corpus(base)
  corpus$marca_taller1 <- base$marca_taller1
  corpus$n_observaciones <- base$n_observaciones
  corpus$fecha_construccion <- fecha
  cronometro("corpus", t0)

  # 2. Gazetteer y atributos ------------------------------------------
  t0 <- Sys.time(); mensaje("Gazetteer de marcas y extracción de atributos")
  gz <- construir_gazetteer(corpus$nombre, corpus$proveedor, semillas_taller1(),
                            palabras_no_marca = unique(c(PALABRAS_NO_MARCA, PALABRAS_NO_MARCA_T4)),
                            regex_no_marca = regex_no_marca_t4())
  atr <- extraer_atributos(corpus, gz$gazetteer)
  atr$fecha_construccion <- fecha
  cronometro("atributos", t0)

  # 3. Índice del buscador ------------------------------------------------
  t0 <- Sys.time(); mensaje("Índice del buscador (TF-IDF, BM25, n-gramas de caracteres)")
  indice <- construir_indice(corpus, atr, gz$gazetteer)
  saveRDS(indice, RUTA_INDICE)
  cronometro("indice", t0)

  # 4. Emparejamiento -------------------------------------------------
  t0 <- Sys.time(); mensaje("Emparejamiento entre comercios")
  ref <- construir_referencia(con, base)
  ref_uso <- ref$pares[ref$pares$en_uso == 1, ]
  repr <- representacion_emparejamiento(corpus$doc_emparejamiento)
  pares <- pares_candidatos(atr, repr, alfa = ALFA_EMPAREJAMIENTO)
  evaluable <- function(a, b) (a %in% ref$ids_comparables | b %in% ref$ids_comparables) |
    (a %in% names(ref$ean) & b %in% names(ref$ean))
  curva <- curva_umbral(pares, ref_uso, evaluable)
  umbral <- elegir_umbral(curva)
  prop <- proponer_pares(pares, umbral)
  metodo <- sprintf("reglas de atributos + %.1f coseno n-gramas de caracteres + %.1f coseno palabras; mejor mutuo",
                    ALFA_EMPAREJAMIENTO, 1 - ALFA_EMPAREJAMIENTO)
  emp <- data.frame(id_anuncio_a = prop$id_a, id_anuncio_b = prop$id_b, comercio_a = prop$comercio_a,
                    comercio_b = prop$comercio_b, puntaje = prop$similitud, sim_char = prop$sim_char,
                    sim_palabras = prop$sim_palabras, metodo = rep(metodo, nrow(prop)),
                    umbral = rep(umbral, nrow(prop)), estado = rep("propuesta", nrow(prop)),
                    fuente_estado = rep("metodo", nrow(prop)), stringsAsFactors = FALSE)
  k_emp <- clave_par(emp$id_anuncio_a, emp$id_anuncio_b)
  k_comp <- clave_par(ref_uso$id_a[ref_uso$fuente == "comparables"], ref_uso$id_b[ref_uso$fuente == "comparables"])
  emp$en_referencia <- as.integer(k_emp %in% clave_par(ref_uso$id_a, ref_uso$id_b))
  emp$coincide_ean <- coincide_ean(emp$id_anuncio_a, emp$id_anuncio_b, ref$ean)
  emp$fecha <- rep(fecha, nrow(emp))
  # Estados: la correspondencia manual de los comparables valida o rechaza
  valida_manual <- k_emp %in% k_comp
  contradice <- !valida_manual & (emp$id_anuncio_a %in% ref$ids_comparables | emp$id_anuncio_b %in% ref$ids_comparables)
  emp$estado[valida_manual] <- "validada"; emp$fuente_estado[valida_manual] <- "correspondencia_manual"
  emp$estado[contradice] <- "rechazada"; emp$fuente_estado[contradice] <- "correspondencia_manual"
  # ... y lo que se revisó a mano (archivo) o en la app tiene la última palabra
  previos <- db_estados_revisados(con)
  ruta_rev <- file.path(DIR_REVISION, "pares_revisados.csv")
  revisados <- if (file.exists(ruta_rev)) leer_csv(ruta_rev) else data.frame()
  if (nrow(revisados) > 0) {
    rv <- revisados[!is.na(revisados$correcto) & revisados$propuesto == 1, ]
    i <- match(clave_par(rv$id_anuncio_a, rv$id_anuncio_b), k_emp)
    ok <- !is.na(i)
    emp$estado[i[ok]] <- ifelse(rv$correcto[ok] == 1, "validada", "rechazada")
    emp$fuente_estado[i[ok]] <- "revision_manual"
  }
  if (nrow(previos) > 0) {
    i <- match(clave_par(previos$id_anuncio_a, previos$id_anuncio_b), k_emp)
    ok <- !is.na(i) & previos$fuente_estado == "app"
    emp$estado[i[ok]] <- previos$estado[ok]; emp$fuente_estado[i[ok]] <- "app"
    # decisiones de personas sobre pares que el método ya no propone: se conservan
    viejos <- previos[is.na(i), setdiff(names(previos), "id_par"), drop = FALSE]
    if (nrow(viejos) > 0) emp <- rbind(emp, viejos[, names(emp)])
  }
  db_reemplazar_tabla(con, "emparejamientos_auto", emp)
  db_reemplazar_tabla(con, "referencia_emparejamiento",
                      data.frame(id_anuncio_a = ref$pares$id_a, id_anuncio_b = ref$pares$id_b,
                                 fuente = ref$pares$fuente, en_uso = ref$pares$en_uso, nota = ref$pares$nota))
  cobertura <- cobertura_pares(prop, excluir = ref$ids_comparables)
  cronometro("emparejamiento", t0)

  # 5. Temas ------------------------------------------------------------
  t0 <- Sys.time(); mensaje("Temas: k-means esférico y silueta")
  mt <- matriz_temas(corpus$doc_temas)
  filas <- which(!mt$vacios)
  Xt <- mt$X[filas, , drop = FALSE]
  sil <- do.call(rbind, lapply(K_TEMAS, function(k) {
    km <- kmeans_esferico(Xt, k, n_inicios = 8, semilla = SEMILLA)
    data.frame(k = k, silueta = round(silueta_coseno(Xt, km$grupos), 4), objetivo = round(km$objetivo, 2))
  }))
  k_elegido <- sil$k[which.max(sil$silueta)]
  km <- kmeans_esferico(Xt, k_elegido, n_inicios = 15, semilla = SEMILLA)
  sim_centro <- as.matrix(Xt %*% t(km$centros))[cbind(seq_along(filas), km$grupos)]
  terminos <- terminos_principales(km$centros, mt$vocab, 8)
  nombre_auto <- vapply(strsplit(terminos, ", ", fixed = TRUE), function(t) paste(head(t, 3), collapse = " / "), character(1))
  ejemplos <- vapply(seq_len(k_elegido), function(g) {
    j <- filas[km$grupos == g]
    s <- sim_centro[km$grupos == g]
    paste(head(corpus$nombre[j][order(-s)], 3), collapse = " || ")
  }, character(1))
  temas <- data.frame(id_tema = seq_len(k_elegido), nombre = nombre_auto, nombre_auto = nombre_auto,
                      terminos = terminos, ejemplos = ejemplos,
                      n_anuncios = as.integer(tabulate(km$grupos, k_elegido)), stringsAsFactors = FALSE)
  ruta_nombres <- file.path(DIR_REVISION, "nombres_temas.csv")
  if (file.exists(ruta_nombres)) {
    nn <- leer_csv(ruta_nombres)
    if (nrow(nn) == k_elegido && all(nn$id_tema == temas$id_tema) && all(nn$nombre_auto == temas$nombre_auto)) {
      ok <- !is.na(nn$nombre) & nzchar(nn$nombre)
      temas$nombre[ok] <- nn$nombre[ok]
    } else {
      warning("revision/nombres_temas.csv es de otra agrupación (cambió k o los términos); se usan los nombres automáticos.")
    }
  } else {
    escribir_csv(temas[, c("id_tema", "nombre_auto", "terminos", "ejemplos", "nombre")], ruta_nombres)
  }
  asign <- rep(0L, nrow(corpus)); asign[filas] <- km$grupos
  sim_asign <- rep(NA_real_, nrow(corpus)); sim_asign[filas] <- round(sim_centro, 4)
  if (any(asign == 0L)) {
    temas <- rbind(temas, data.frame(id_tema = 0L, nombre = "Sin términos suficientes", nombre_auto = "sin términos",
                                     terminos = "", ejemplos = paste(head(corpus$nombre[asign == 0L], 3), collapse = " || "),
                                     n_anuncios = sum(asign == 0L)))
  }
  db_reemplazar_tabla(con, "temas", temas)
  db_reemplazar_tabla(con, "temas_anuncios",
                      data.frame(id_anuncio = corpus$id_anuncio, comercio = corpus$comercio,
                                 sku_comercio = corpus$sku_comercio, id_tema = asign, similitud = sim_asign))
  cronometro("temas", t0)

  # 6. Tablas de texto en la base ---------------------------------------
  db_reemplazar_tabla(con, "corpus_texto", corpus)
  db_reemplazar_tabla(con, "atributos_texto", atr)
  db_reemplazar_tabla(con, "marcas_gazetteer", gz$gazetteer)
  db_reemplazar_tabla(con, "marcas_unificadas", gz$fusiones)
  excluidos <- if (contar_excluidos) {
    mensaje("Conteo de anuncios excluidos (reprocesa raw/ con el filtro del Taller 1)")
    contar_excluidos_taller1(con)
  } else db_leer_tabla(con, "corpus_excluidos")
  if (contar_excluidos && nrow(excluidos) > 0) db_reemplazar_tabla(con, "corpus_excluidos", excluidos)

  # 7. Evaluación del buscador (solo en la construcción completa) -----------
  tiempo_ms <- list()
  res <- NULL
  if (completo) {
  t0 <- Sys.time(); mensaje("Consultas de evaluación")
  consultas <- leer_csv("consultas_evaluacion.csv")
  res <- do.call(rbind, lapply(seq_len(nrow(consultas)), function(i) {
    prep <- preparar_consulta(consultas$consulta[i], indice)
    do.call(rbind, lapply(unname(ESTRATEGIAS), function(e) {
      tt <- system.time(for (r in 1:5) r_e <- buscar(prep, indice, e, n = 5))[["elapsed"]] / 5
      tiempo_ms[[paste(consultas$id_consulta[i], e)]] <<- round(1000 * tt, 2)
      if (nrow(r_e) == 0) r_e <- data.frame(posicion = NA_integer_, id_anuncio = NA_character_, puntaje = NA_real_)
      data.frame(id_consulta = consultas$id_consulta[i], consulta = consultas$consulta[i], estrategia = e,
                 r_e, consulta_corregida = prep$corregida, stringsAsFactors = FALSE)
    }))
  }))
  cp <- corpus[match(res$id_anuncio, corpus$id_anuncio), ]
  ap <- atr[match(res$id_anuncio, atr$id_anuncio), ]
  res$comercio <- cp$comercio; res$nombre <- cp$nombre; res$presentacion_extraida <- ap$presentacion_extraida
  escribir_csv(res, file.path(DIR_REVISION, "resultados_consultas.csv"))
  ruta_juicios <- file.path(DIR_REVISION, "juicios_relevancia.csv")
  nuevos <- unique(res[!is.na(res$id_anuncio), c("id_consulta", "consulta", "id_anuncio", "comercio", "nombre",
                                                  "presentacion_extraida")])
  nuevos$criterio <- consultas$criterio_relevancia[match(nuevos$id_consulta, consultas$id_consulta)]
  nuevos$relevante <- NA_integer_
  juicios <- if (file.exists(ruta_juicios)) leer_csv(ruta_juicios) else nuevos[0, ]
  faltan <- nuevos[!(paste(nuevos$id_consulta, nuevos$id_anuncio) %in% paste(juicios$id_consulta, juicios$id_anuncio)), ]
  if (nrow(faltan) > 0) {
    juicios <- rbind(juicios[, names(nuevos)], faltan)
    juicios <- juicios[order(juicios$id_consulta, juicios$comercio, juicios$nombre), ]
    escribir_csv(juicios, ruta_juicios)
  }
  ev <- res[, c("id_consulta", "consulta", "estrategia", "posicion", "id_anuncio")]
  ev$relevante <- juicios$relevante[match(paste(ev$id_consulta, ev$id_anuncio), paste(juicios$id_consulta, juicios$id_anuncio))]
  ev$relevante[is.na(ev$id_anuncio)] <- 0L
  sin_marcar <- sum(is.na(ev$relevante))
  escribir_csv(ev[, c("consulta", "estrategia", "posicion", "id_anuncio", "relevante")], "evaluacion_consultas.csv")
  if (sin_marcar > 0) mensaje("Faltan ", sin_marcar, " marcas de relevancia en ", ruta_juicios)
  cronometro("consultas", t0)
  }

  # 8. Plantillas de las revisiones a mano y archivo de pares revisados ----
  if (completo) {
    plantilla_atributos(corpus, atr, ref$ids_comparables, file.path(DIR_REVISION, "referencia_atributos.csv"))
    plantilla_pares(prop, pares, ref, corpus, atr, umbral, ruta_rev)
  }
  if (file.exists(ruta_rev)) file.copy(ruta_rev, "pares_revisados.csv", overwrite = TRUE)

  # 9. Ejemplos de corrección de consultas ---------------------------------
  ejemplos_corr <- c("loratadna 10 mg", "alegra fexofenadna 120", "acetilsisteina 600", "jarave para la tos",
                     "dolex gripa", "advil 400", "muxol 120 ml", "ambroxl ninos")
  correccion <- do.call(rbind, lapply(ejemplos_corr, function(q) {
    p <- preparar_consulta(q, indice)
    data.frame(consulta = q, se_busco = p$corregida,
               cambios = if (nrow(p$cambios)) paste(paste0(p$cambios$original, " -> ", p$cambios$corregida,
                                                           " (d=", p$cambios$distancia, ")"), collapse = "; ") else "",
               stringsAsFactors = FALSE)
  }))

  tiempos[["total"]] <- round(as.numeric(difftime(Sys.time(), t_total, units = "secs")), 2)
  resultados <- list(
    fecha = fecha, tiempos = tiempos, tiempo_consulta_ms = tiempo_ms,
    vocabulario_pasos = vocabulario_por_paso(corpus$doc_busqueda),
    vocabulario_pasos_nombre = vocabulario_por_paso(corpus$nombre),
    representaciones = resumen_representaciones(indice),
    dim_emparejamiento = c(palabras = repr$dim_palabras, char = repr$dim_char),
    curva = curva, umbral = umbral, alfa = ALFA_EMPAREJAMIENTO,
    motivos = as.data.frame(table(motivo = ifelse(is.na(pares$motivo), "compatible", pares$motivo))),
    n_pares_misma_marca = nrow(pares), n_propuestos = nrow(prop),
    cobertura = cobertura, referencia = list(n_comparables = sum(ref$pares$fuente == "comparables"),
                                             n_ean = sum(ref$pares$fuente == "ean"),
                                             n_ean_en_uso = sum(ref$pares$fuente == "ean" & ref$pares$en_uso == 1),
                                             n_ean_repetidos = ref$n_ean_repetidos,
                                             n_ean_farmatodo = ref$n_ean_farmatodo,
                                             n_ean_larebaja = ref$n_ean_larebaja),
    pares_no_recuperados = {
      k_prop <- clave_par(prop$id_a, prop$id_b)
      nr <- ref_uso[!(clave_par(ref_uso$id_a, ref_uso$id_b) %in% k_prop), ]
      kp <- clave_par(pares$id_a, pares$id_b)
      j <- match(clave_par(nr$id_a, nr$id_b), kp)
      cbind(nr, similitud = pares$similitud[j],
            motivo = ifelse(is.na(j), "marca distinta o desconocida", ifelse(is.na(pares$motivo[j]), "compatible (no fue el mejor mutuo o bajo el umbral)", pares$motivo[j])))
    },
    silueta = sil, k_temas = k_elegido, vocab_temas = length(mt$vocab),
    excluidos = excluidos, fusiones = gz$fusiones,
    gazetteer_fuentes = as.data.frame(table(fuente = gz$gazetteer$fuente, tipo = gz$gazetteer$tipo)),
    correccion = correccion, resultados_consultas = res
  )
  if (completo) saveRDS(resultados, RUTA_RESULTADOS)
  if (completo) tryCatch(escribir_hallazgos(con, resultados, corpus),
                         error = function(e) mensaje("No se escribió el borrador de hallazgos: ", conditionMessage(e)))
  mensaje("Listo en ", tiempos[["total"]], " s. Umbral de emparejamiento: ", umbral,
          ". Pares propuestos: ", nrow(prop), ". Temas: ", k_elegido, ".")
  invisible(resultados)
}

# Borrador con números para la sección de hallazgos del README (se revisa y
# se copia a mano; no reemplaza la lectura de los resultados).
escribir_hallazgos <- function(con, r, corpus) {
  cob <- r$cobertura
  nuevos3 <- sum(cob$n_comercios == 3 & cob$consistente & !cob$incluye_comparable)
  nuevos2 <- sum(cob$n_comercios >= 2 & cob$consistente & !cob$incluye_comparable)
  tri <- sum(cob$triangulo & !cob$incluye_comparable)
  # canasta ampliada con los triángulos propuestos (una unidad de cada uno)
  ej <- dbGetQuery(con, "SELECT id_ejecucion FROM v_ejecuciones WHERE estado = 'COMPLETA' AND n_comercios >= 3
                         ORDER BY fecha_inicio DESC LIMIT 1")$id_ejecucion
  texto_canasta <- "No se pudo calcular la canasta ampliada."
  if (length(ej) == 1 && tri > 0 && exists("calcular_canasta") && exists("cop")) {
    filas <- cob[cob$triangulo & !cob$incluye_comparable, ]
    g <- do.call(rbind, lapply(seq_len(nrow(filas)), function(i) {
      ids <- strsplit(filas$anuncios[i], " | ", fixed = TRUE)[[1]]
      cp <- corpus[match(ids, corpus$id_anuncio), ]
      data.frame(id_grupo = sprintf("TRI_%03d", i), nombre = cp$nombre[1], id_anuncio = ids,
                 comercio = cp$comercio, sku_comercio = cp$sku_comercio, stringsAsFactors = FALSE)
    }))
    precios <- db_precios_canasta_emparejados(con, ej, g)
    k <- calcular_canasta(precios, data.frame(id_comparable = unique(g$id_grupo), cantidad = 1))
    pc <- k$por_comercio
    texto_canasta <- paste0("Con los ", tri, " productos nuevos propuestos en los tres comercios (ejecución ", ej,
                            ", una unidad de cada uno): ",
                            paste0(pc$comercio, " = ", ifelse(pc$completa, cop(pc$total), paste("incompleta (faltan:", pc$faltan, ")")), collapse = "; "),
                            ". Mejor comercio: ", k$mejor_comercio, ".")
  }
  lineas <- c(
    "# Borrador de hallazgos (generado por construir_objetos.R)", "",
    paste0("- Corpus: ", nrow(corpus), " anuncios (", paste(names(table(corpus$comercio)), table(corpus$comercio), collapse = ", "), ")."),
    paste0("- Emparejamiento: umbral ", r$umbral, "; ", r$n_propuestos, " pares propuestos."),
    paste0("- Productos nuevos (sin contar los 8 comparables) disponibles en los tres comercios: ", nuevos3,
           " (", tri, " con los tres pares propuestos); en al menos dos comercios: ", nuevos2, "."),
    paste0("- ", texto_canasta),
    paste0("- Temas: k = ", r$k_temas, " (silueta ", max(r$silueta$silueta), ")."),
    "", "Completar con: precisión de la revisión manual, consultas donde falla el buscador (Precision@5 y MRR@5) y",
    "las diferencias de la tabla cruzada temas x subcategorías del documento.")
  writeLines(lineas, file.path("objetos", "hallazgos_borrador.md"), useBytes = TRUE)
}

# ---------- Ejecución con Rscript ----------
if (sys.nframe() == 0L) {
  argumentos <- commandArgs(trailingOnly = TRUE)
  suppressMessages(source("scraper.R", encoding = "UTF-8"))   # Taller 1: diccionarios, filtro y lectura de raw/
  source("db.R", encoding = "UTF-8")
  source("presentacion.R", encoding = "UTF-8")              # cop() para el borrador de hallazgos
  source("analisis.R", encoding = "UTF-8")                  # calcular_canasta()
  source("texto.R", encoding = "UTF-8")
  construir_objetos(RUTA_BD, completo = TRUE, contar_excluidos = !("--rapido" %in% argumentos))
}
