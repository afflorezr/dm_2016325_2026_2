# =============================================================================
# reconstruir_objetos.R - Reconstruye todos los objetos del Taller 4 con un solo comando.
#
#   Rscript reconstruir_objetos.R          (desde la carpeta taller_4/)
#
# Qué hace, en orden:
#   1. Clasifica en la categoría los anuncios observados que no tenían fila en anuncios_std
#      (regla de la estandarización del Taller 2) y lo registra en la tabla correcciones.
#   2. Construye el corpus (anuncios de la categoría con al menos una observación válida) y
#      extrae marca, presentación y variante con reglas (texto.R).
#   3. Construye el índice de búsqueda (BoW/TF-IDF, BM25, n-gramas de caracteres, LSA) y lo guarda
#      en objetos/busqueda.rds junto con el gazetteer de marcas.
#   4. Calcula las propuestas de emparejamiento entre comercios, elige el umbral con la
#      referencia de comparables y de EAN, y las guarda en la tabla emparejamientos_auto.
#      Aplica las decisiones de revision/pares_revisados.csv y forma los productos validados.
#   5. Agrupa el corpus por temas (K-means sobre LSA), los cruza con la categoría de cada comercio
#      y guarda temas, temas_anuncio y temas_cruce.
#   6. Actualiza los resultados de revisión preservando las etiquetas coincidentes y calcula
#      las métricas de la evaluación con las revisiones que ya estén completas.
#   7. Escribe los resultados en resultados/ (CSV que usa taller_4.Rmd).
#
# Es idempotente: se puede ejecutar de nuevo después de cada revisión manual.
# Requiere: comparador_precios.sqlite (Taller 2 con sus correcciones). No consulta los sitios.
# =============================================================================

invisible(Sys.setlocale("LC_CTYPE", "C.UTF-8"))
SEMILLA <- 2026L
suppressPackageStartupMessages({ library(DBI); library(RSQLite) })
source("db.R")
source("validacion.R")
source("scraper.R")
source("texto.R")

dir.create("objetos", showWarnings = FALSE)
dir.create("resultados", showWarnings = FALSE)
dir.create("revision", showWarnings = FALSE)

TIEMPOS <- list()
cronometro <- function(nombre, expr) {
  t <- proc.time()[["elapsed"]]
  v <- force(expr)
  TIEMPOS[[nombre]] <<- round(proc.time()[["elapsed"]] - t, 2)
  message(sprintf("[%s] %s: %.1f s", format(Sys.time(), "%H:%M:%S"), nombre, TIEMPOS[[nombre]]))
  v
}
escribir <- function(x, archivo) utils::write.csv(x, archivo, row.names = FALSE, na = "", fileEncoding = "UTF-8")
leer <- function(archivo) utils::read.csv(archivo, stringsAsFactors = FALSE, check.names = FALSE, na.strings = c("", "NA"),
                                          fileEncoding = "UTF-8")
fmt_num <- function(x) ifelse(is.na(x), NA_character_,
                              ifelse(x == round(x), sprintf("%d", as.integer(round(x))), sprintf("%.2f", x)))

con <- db_con()
on.exit(dbDisconnect(con), add = TRUE)
crear_esquema(con)
preparar_base(con)
FECHA <- format(Sys.Date())

# ---- 1. Anuncios sin clasificación de categoría ------------------------------------------------
sin_fila <- dbGetQuery(con, "SELECT a.anuncio_id, a.comercio FROM anuncios a
                             LEFT JOIN anuncios_std s USING (anuncio_id) WHERE s.anuncio_id IS NULL")
if (nrow(sin_fila) > 0) {
  por_comercio <- table(sin_fila$comercio)
  estandarizar_anuncios_nuevos(con)
  registrar_correccion(con, "anuncios_std: anuncios sin clasificación de categoría",
    "sin fila en anuncios_std", "en_categoria = 1 (regla de la estandarización)",
    sprintf("%d anuncios observados en ejecuciones válidas no tenían fila en anuncios_std (%s). Se clasifican en la categoría con la misma regla de la aplicación del Taller 2. Su clasificación uno a uno no se revisó; ver resultados/corpus_resumen.csv.",
            nrow(sin_fila), paste(names(por_comercio), por_comercio, sep = " = ", collapse = ", ")),
    fecha = FECHA)
  message("Clasificados por regla de estandarización: ", nrow(sin_fila))
}

# ---- 2. Corpus ---------------------------------------------------------------------------------
corpus <- cronometro("corpus", dbGetQuery(con, "
  SELECT a.anuncio_id, a.comercio, a.nombre_original, a.marca_original, a.descripcion_original,
         a.categoria_origen, s.ean_std, s.tipo_producto, s.producto_comun_id,
         CASE WHEN s.comparable = 1 AND p.activo = 1 THEN 1 ELSE 0 END AS comparable_activo
  FROM anuncios a
  JOIN anuncios_std s USING (anuncio_id)
  LEFT JOIN productos p ON p.producto_comun_id = s.producto_comun_id
  WHERE s.en_categoria = 1 AND a.anuncio_id IN (SELECT anuncio_id FROM observaciones WHERE descartada = 0)
  ORDER BY a.anuncio_id"))
n_docs <- nrow(corpus)
message("Corpus: ", n_docs, " anuncios")

# Exclusiones que se reportan (anuncios fuera de la categoría y categoría sin observación válida)
exclusiones <- dbGetQuery(con, "SELECT
    (SELECT COUNT(*) FROM anuncios) AS anuncios_totales,
    (SELECT COUNT(*) FROM anuncios_std WHERE en_categoria = 0) AS fuera_de_categoria,
    (SELECT COUNT(*) FROM anuncios_std s WHERE s.en_categoria = 1
       AND s.anuncio_id NOT IN (SELECT anuncio_id FROM observaciones WHERE descartada = 0)) AS categoria_sin_observacion_valida")
motivos <- dbGetQuery(con, "SELECT COALESCE(motivo_exclusion, '(sin motivo)') AS motivo, COUNT(*) AS anuncios
                            FROM anuncios_std WHERE en_categoria = 0 GROUP BY 1 ORDER BY 2 DESC")
escribir(motivos, "resultados/exclusiones_por_motivo.csv")

# ---- 3. Atributos con reglas --------------------------------------------------------------------
gaz <- cronometro("gazetteer", construir_gazetteer(corpus$marca_original))
m_marca <- extraer_marca(corpus$nombre_original, corpus$marca_original, gaz)
pres_n <- atributos_presentacion(corpus$nombre_original)
pres_d <- atributos_presentacion(corpus$descripcion_original)
usa_d <- is.na(pres_n$contenido_total) & !is.na(pres_d$contenido_total)
pres <- pres_n
pres[usa_d, ] <- pres_d[usa_d, ]
pres$fuente_presentacion <- ifelse(usa_d, "descripción", ifelse(is.na(pres_n$contenido_total), NA, "nombre"))
# La variante se extrae solo del nombre: en la descripción aparecen frases ("color que desafía")
# que no son tonos y producirían conflictos falsos entre tiendas.
variante <- extraer_variante(corpus$nombre_original)
presentacion <- ifelse(is.na(pres$contenido_total), NA_character_,
  ifelse(pres$n_unidades > 1 & pres$unidad != "unidad",
         paste0(fmt_num(pres$contenido_total), " ", pres$unidad, " (", fmt_num(pres$n_unidades), " × ",
                fmt_num(pres$contenido_unitario), " ", pres$unidad, ")"),
         paste(fmt_num(pres$contenido_total), pres$unidad)))

docs <- data.frame(anuncio_id = corpus$anuncio_id, comercio = corpus$comercio,
                   nombre = corpus$nombre_original, marca = m_marca$marca, marca_fuente = m_marca$fuente,
                   presentacion = presentacion, contenido_unitario = pres$contenido_unitario,
                   unidad = pres$unidad, n_unidades = pres$n_unidades, contenido_total = pres$contenido_total,
                   patron = pres$patron, fuente_presentacion = pres$fuente_presentacion, variante = variante,
                   stringsAsFactors = FALSE)


# ---- 4. Índice de búsqueda ---------------------------------------------------------------------
txt_indice <- texto_para_indice(corpus$nombre_original, corpus$descripcion_original, corpus$marca_original)
txt_nombre <- corpus$nombre_original
idx <- cronometro("indice", construir_indice(docs, txt_indice, txt_nombre, min_df = 2L, k_lsa = 100L))
saveRDS(list(idx = idx, gaz = gaz, n_docs = n_docs, creado = format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
        "objetos/busqueda.rds")
message("Índice: ", length(idx$palabras$terminos), " términos de palabras; ",
        length(idx$caracteres$terminos), " de caracteres")

# ---- 5. Cobertura, descripción del corpus y vocabulario -------------------------------------------
desc_util <- descripcion_util(corpus$nombre_original, corpus$descripcion_original)
html_flag <- tiene_html(corpus$descripcion_original)
emo_flag <- tiene_emoji(corpus$descripcion_original) | tiene_emoji(corpus$nombre_original)
idioma <- idioma_probable(txt_indice)
toks_indice <- tokenizar(txt_indice)
n_tok <- lengths(toks_indice)
cat_com <- categoria_comercio(corpus$categoria_origen)

# Anuncios repetidos dentro de la misma tienda (mismo texto normalizado de nombre y descripción)
clave_rep <- paste(corpus$comercio, normalizar_texto(txt_indice))
n_repetidos <- sum(duplicated(clave_rep))

resumen <- data.frame(
  indicador = c("anuncios en la base", "anuncios fuera de la categoría (Taller 1)",
                "anuncios de la categoría sin observación válida", "anuncios del corpus",
                "anuncios del corpus sin descripción útil", "anuncios con HTML en la descripción",
                "anuncios con emojis", "anuncios con probable texto en inglés",
                "anuncios repetidos dentro de la misma tienda", "marca extraída (cobertura %)",
                "presentación extraída (cobertura %)", "variante extraída (cobertura %)"),
  valor = c(exclusiones$anuncios_totales, exclusiones$fuera_de_categoria,
            exclusiones$categoria_sin_observacion_valida, n_docs,
            sum(!desc_util), sum(html_flag), sum(emo_flag), sum(idioma == "en", na.rm = TRUE), n_repetidos,
            round(100 * mean(!is.na(docs$marca)), 1), round(100 * mean(!is.na(docs$contenido_total)), 1),
            round(100 * mean(!is.na(docs$variante)), 1)),
  stringsAsFactors = FALSE)
escribir(resumen, "resultados/corpus_resumen.csv")

por_tienda <- do.call(rbind, lapply(split(seq_len(n_docs), corpus$comercio), function(i) data.frame(
  comercio = corpus$comercio[i[1]], anuncios = length(i),
  sin_descripcion_util = sum(!desc_util[i]),
  marca_pct = round(100 * mean(!is.na(docs$marca[i])), 1),
  presentacion_pct = round(100 * mean(!is.na(docs$contenido_total[i])), 1),
  variante_pct = round(100 * mean(!is.na(docs$variante[i])), 1),
  stringsAsFactors = FALSE)))
escribir(por_tienda, "resultados/corpus_por_tienda.csv")
escribir(data.frame(cuantil = c("mínimo", "P25", "mediana", "P75", "P90", "máximo"),
                    tokens = as.numeric(quantile(n_tok, c(0, .25, .5, .75, .9, 1))),
                    caracteres = as.numeric(quantile(nchar(txt_indice), c(0, .25, .5, .75, .9, 1)))),
         "resultados/corpus_longitud.csv")

# Efecto de cada paso del procesamiento sobre el tamaño del vocabulario
pasos_vocabulario <- function(textos, min_df = 2L) {
  distintos <- function(lista) length(unique(unlist(lista, use.names = FALSE)))
  total <- function(lista) sum(lengths(lista))
  pasos <- list()
  # A. separación por espacios, sin normalizar (minúsculas)
  a <- lapply(stri_split_regex(tolower(textos), "\\s+"), function(z) z[nzchar(z)])
  pasos[[1]] <- c("A. Separación por espacios, en minúsculas", distintos(a), total(a))
  # B. + HTML, tildes, emojis (letras y dígitos juntos, sin reglas numéricas)
  sin_html <- quitar_html(textos)
  b0 <- stri_trans_general(stri_trans_tolower(sin_html), "NFD; [:Nonspacing Mark:] Remove; NFC")
  b0 <- stri_replace_all_regex(b0, "[\\p{Extended_Pictographic}\\x{fe0f}\\x{200d}]", " ")
  b <- stri_extract_all_regex(b0, "[\\p{L}\\p{N}]+")
  pasos[[2]] <- c("B. + HTML, tildes, mayúsculas y emojis", distintos(b), total(b))
  # C. + reglas numéricas (1.000 = 1000; 1,5 = 1.5) y separación letra-número
  c_ <- tokenizar(textos, quitar_stopwords = FALSE)
  pasos[[3]] <- c("C. + números y unidades (decimal, miles, letra-número)", distintos(c_), total(c_))
  # D. + palabras vacías revisadas
  d <- tokenizar(textos, quitar_stopwords = TRUE)
  pasos[[4]] <- c("D. + palabras vacías revisadas", distintos(d), total(d))
  # E. + filtro por frecuencia (al menos min_df anuncios)
  voc <- vocabulario(d, min_df)
  pasos[[5]] <- c(sprintf("E. + filtro por frecuencia (min_df = %d)", min_df), length(voc$terminos), total(d))
  do.call(rbind, pasos)
}
pv <- pasos_vocabulario(txt_indice)
tab_pv <- data.frame(paso = pv[, 1], terminos_distintos = as.integer(pv[, 2]), tokens_totales = as.integer(pv[, 3]),
                     stringsAsFactors = FALSE)
escribir(tab_pv, "resultados/vocabulario_pasos.csv")

# ---- 6. Base de datos: atributos del corpus ------------------------------------------------------
invisible(cronometro("base_atributos", dbWithTransaction(con, {
  dbExecute(con, "DELETE FROM atributos_texto")
  dbWriteTable(con, "atributos_texto", data.frame(
    anuncio_id = corpus$anuncio_id, marca = docs$marca, marca_fuente = docs$marca_fuente,
    presentacion = docs$presentacion, contenido_unitario = docs$contenido_unitario, unidad = docs$unidad,
    n_unidades = docs$n_unidades, contenido_total = docs$contenido_total, patron = docs$patron,
    variante = docs$variante, tiene_html = as.integer(html_flag), tiene_emoji = as.integer(emo_flag),
    idioma = idioma, desc_util = as.integer(desc_util), n_tokens = as.integer(n_tok),
    categoria_comercio = cat_com, stringsAsFactors = FALSE), append = TRUE)
})))

# Cobertura de cada atributo por tienda (para el informe)
cobertura <- do.call(rbind, lapply(c("marca", "presentacion", "variante"), function(att) {
  v <- docs[[if (att == "presentacion") "contenido_total" else att]]
  data.frame(atributo = att, tienda = c("todas", unique(corpus$comercio)),
             cobertura_pct = round(100 * c(mean(!is.na(v)), tapply(!is.na(v), corpus$comercio, mean)[unique(corpus$comercio)]), 1),
             stringsAsFactors = FALSE)
}))
escribir(cobertura, "resultados/atributos_cobertura.csv")

# ---- 7. Emparejamiento entre comercios ------------------------------------------------------------
X_nom <- pesos_tfidf(matriz_conteo(tokenizar(txt_nombre), vocabulario(tokenizar(txt_nombre), 2L)$terminos),
                     vocabulario(tokenizar(txt_nombre), 2L)$df)$X
cand <- cronometro("candidatos_emparejamiento", candidatos_emparejamiento(docs, X_nom, min_puntaje = 0.2))
message("Candidatos con puntaje >= 0.2 y atributos iguales: ", nrow(cand))

clave_par <- function(a, b) paste(pmin(a, b), pmax(a, b), sep = "-")
ids <- corpus$anuncio_id
fila_de <- setNames(seq_len(n_docs), ids)

# Pares de referencia 1: productos comparables activos (24 pares positivos con 8 productos y 3 tiendas)
comp <- which(corpus$comparable_activo == 1)
U_c <- do.call(rbind, lapply(seq_len(length(comp) - 1), function(i) {
  j <- (i + 1):length(comp)
  j <- j[corpus$comercio[comp[j]] != corpus$comercio[comp[i]]]
  if (!length(j)) return(NULL)
  data.frame(a = ids[comp[i]], b = ids[comp[j]], ca = corpus$comercio[comp[i]], cb = corpus$comercio[comp[j]],
             pc_a = corpus$producto_comun_id[comp[i]], pc_b = corpus$producto_comun_id[comp[j]],
             stringsAsFactors = FALSE)
}))
U_c$referencia <- !is.na(U_c$pc_a) & U_c$pc_a == U_c$pc_b
U_c$clave <- clave_par(U_c$a, U_c$b)

# Pares de referencia 2: EAN compartido entre tiendas distintas (consistente con marca y contenido)
ean <- corpus$ean_std; ean[!is.na(ean) & !nzchar(ean)] <- NA
grupos_ean <- split(which(!is.na(ean)), ean[!is.na(ean)])
grupos_ean <- grupos_ean[lengths(grupos_ean) >= 2]
P_ean <- do.call(rbind, lapply(grupos_ean, function(ix) {
  if (length(unique(corpus$comercio[ix])) < 2) return(NULL)
  cmb <- t(utils::combn(ix, 2))
  cmb <- cmb[corpus$comercio[cmb[, 1]] != corpus$comercio[cmb[, 2]], , drop = FALSE]
  if (!nrow(cmb)) return(NULL)
  data.frame(ia = cmb[, 1], ib = cmb[, 2], stringsAsFactors = FALSE)
}))
P_ean$a <- ids[P_ean$ia]; P_ean$b <- ids[P_ean$ib]
P_ean$ean <- ean[P_ean$ia]
P_ean$ean_b <- ean[P_ean$ib]
ok_marca <- !is.na(docs$marca[P_ean$ia]) & !is.na(docs$marca[P_ean$ib]) & docs$marca[P_ean$ia] == docs$marca[P_ean$ib]
ok_cont <- !is.na(docs$contenido_total[P_ean$ia]) & !is.na(docs$contenido_total[P_ean$ib]) &
  abs(docs$contenido_total[P_ean$ia] - docs$contenido_total[P_ean$ib]) < 1e-6
P_ean$consistente <- ok_marca & ok_cont
P_ean$clave <- clave_par(P_ean$a, P_ean$b)
message("Pares EAN entre tiendas: ", nrow(P_ean), " (consistentes: ", sum(P_ean$consistente), ")")

# Métricas para cada umbral
grilla <- seq(0.30, 0.95, by = 0.05)
tabla_umbral <- do.call(rbind, lapply(grilla, function(th) {
  acc <- aplicar_umbral(cand, th, min(th + 0.10, 1))
  Q <- clave_par(acc$anuncio_a, acc$anuncio_b)
  # comparables
  mc <- metricas_pares(U_c$clave %in% Q, U_c$referencia)
  # EAN (solo pares consistentes como referencia); universo = referencia u otra propuesta
  Pk <- P_ean$clave[P_ean$consistente]
  U <- union(Pk, Q)
  me <- metricas_pares(U %in% Q, U %in% Pk)
  data.frame(umbral = th, umbral_sin_variante = min(th + 0.10, 1), propuestas = nrow(acc),
             comparables_tp = mc$verdaderos_positivos, comparables_fp = mc$falsos_positivos,
             comparables_fn = mc$falsos_negativos, comparables_precision = mc$precision,
             comparables_exhaustividad = mc$exhaustividad, comparables_f1 = mc$f1,
             ean_tp = me$verdaderos_positivos, ean_fp = me$falsos_positivos, ean_fn = me$falsos_negativos,
             ean_precision = me$precision, ean_exhaustividad = me$exhaustividad, ean_f1 = me$f1,
             stringsAsFactors = FALSE)
}))
escribir(tabla_umbral, "resultados/emparejamiento_umbrales.csv")
mejor <- which.max(ifelse(is.na(tabla_umbral$ean_f1), -1, tabla_umbral$ean_f1 + 1e-6 * tabla_umbral$ean_precision))
UMBRAL <- tabla_umbral$umbral[mejor]
UMBRAL_SV <- tabla_umbral$umbral_sin_variante[mejor]
message("Umbral elegido: ", UMBRAL, " (sin variante: ", UMBRAL_SV, ")")

acc <- aplicar_umbral(cand, UMBRAL, UMBRAL_SV)
acc$clave <- clave_par(acc$anuncio_a, acc$anuncio_b)
acc$ean_a <- ean[fila_de[as.character(acc$anuncio_a)]]
acc$ean_b <- ean[fila_de[as.character(acc$anuncio_b)]]
acc$ean_coincide <- ifelse(is.na(acc$ean_a) | is.na(acc$ean_b), NA, acc$ean_a == acc$ean_b)

# Los casos de contraste sirven para medir errores, fuera de las propuestas del método.
rev_path <- "revision/pares_revisados.csv"
revision_pares <- if (file.exists(rev_path)) leer(rev_path) else NULL
propuesta_revisada <- if (!is.null(revision_pares)) {
  clave_par(revision_pares$anuncio_a, revision_pares$anuncio_b) %in% acc$clave
} else logical(0)

# Reconstruye las propuestas y aplica a cada par vigente su decisión registrada en el CSV.
ref_empar <- list(comparables = U_c, ean = P_ean)
resumen_empar <- cronometro("base_emparejamientos", dbWithTransaction(con, {
  dbExecute(con, "DELETE FROM emparejamientos_auto WHERE metodo IN ('texto+atributos', 'revisión manual')")
  if (nrow(acc) > 0) {
    dbExecute(con, "INSERT OR IGNORE INTO emparejamientos_auto (anuncio_a, anuncio_b, comercio_a, comercio_b,
                      puntaje, sin_variante, metodo, estado, fecha_estado)
                    VALUES (?, ?, ?, ?, ?, ?, 'texto+atributos', 'propuesta', ?)",
              params = list(acc$anuncio_a, acc$anuncio_b, acc$comercio_a, acc$comercio_b, acc$puntaje,
                            as.integer(acc$sin_variante), rep(FECHA, nrow(acc))))
  }
  if (any(propuesta_revisada)) {
    rv <- revision_pares[propuesta_revisada & revision_pares$es_mismo_producto %in% c(0, 1), , drop = FALSE]
    if (nrow(rv)) {
      dbExecute(con, "UPDATE emparejamientos_auto SET estado = ?, fecha_estado = ?
                      WHERE anuncio_a = ? AND anuncio_b = ?",
                params = list(ifelse(rv$es_mismo_producto == 1, "validada", "rechazada"),
                              rep(FECHA, nrow(rv)), pmin(rv$anuncio_a, rv$anuncio_b),
                              pmax(rv$anuncio_a, rv$anuncio_b)))
    }
  }
  dbGetQuery(con, "SELECT estado, COUNT(*) AS pares FROM emparejamientos_auto GROUP BY estado ORDER BY estado")
}))

# Productos validados: componentes de los pares validados; cada componente debe tener como máximo
# un anuncio por tienda (si no, se descarta y se reporta)
validados <- dbGetQuery(con, "SELECT anuncio_a, anuncio_b FROM emparejamientos_auto WHERE estado = 'validada'")
g_val <- grupos_validados(validados)
if (nrow(g_val) > 0) {
  g_val$comercio <- corpus$comercio[match(g_val$anuncio_id, ids)]
  dup <- aggregate(anuncio_id ~ grupo + comercio, data = g_val, FUN = length)
  grupos_malos <- unique(dup$grupo[dup$anuncio_id > 1])
  g_val <- g_val[!g_val$grupo %in% grupos_malos, , drop = FALSE]
  n_tiendas <- tapply(g_val$comercio, g_val$grupo, function(x) length(unique(x)))
} else {
  grupos_malos <- integer(0); n_tiendas <- integer(0)
}
invisible(dbWithTransaction(con, {
  dbExecute(con, "DELETE FROM grupos_producto")
  if (nrow(g_val) > 0) {
    nombres <- vapply(split(g_val$anuncio_id, g_val$grupo), function(a) {
      i <- fila_de[as.character(a[1])]
      corpus$nombre_original[i]
    }, character(1))
    gid <- sprintf("G%03d", as.integer(names(nombres)))
    dbExecute(con, "INSERT INTO grupos_producto (grupo_id, anuncio_id, comercio, nombre_grupo) VALUES (?, ?, ?, ?)",
              params = list(gid[match(g_val$grupo, as.integer(names(nombres)))], g_val$anuncio_id,
                            g_val$comercio, nombres[match(g_val$grupo, as.integer(names(nombres)))]))
  }
}))

# Productos propuestos (antes de revisar). Un producto es un conjunto de anuncios con a lo sumo un
# anuncio por tienda. Se forma en orden de puntaje: un par entra al producto de sus dos anuncios si
# no rompe la regla de una tienda por producto. Cada anuncio queda en un solo producto.
grupos_propuestos <- function(pares, tienda_de) {
  o <- order(-pares$puntaje)
  cl <- setNames(rep(NA_integer_, length(unique(c(pares$anuncio_a, pares$anuncio_b)))),
                 unique(c(pares$anuncio_a, pares$anuncio_b)))
  miembros <- list()
  for (k in o) {
    a <- as.character(pares$anuncio_a[k]); b <- as.character(pares$anuncio_b[k])
    ca <- cl[a]; cb <- cl[b]
    if (is.na(ca) && is.na(cb)) {
      id <- length(miembros) + 1L; miembros[[id]] <- c(a, b); cl[c(a, b)] <- id
    } else if (is.na(ca) != is.na(cb)) {
      x <- if (is.na(ca)) a else b; id <- if (is.na(ca)) cb else ca
      if (!tienda_de[x] %in% tienda_de[miembros[[id]]]) { miembros[[id]] <- c(miembros[[id]], x); cl[x] <- id }
    } else if (ca != cb) {
      if (!any(tienda_de[miembros[[ca]]] %in% tienda_de[miembros[[cb]]])) {
        miembros[[ca]] <- c(miembros[[ca]], miembros[[cb]]); cl[miembros[[cb]]] <- ca; miembros[[cb]] <- character(0)
      }
    }
  }
  miembros <- miembros[lengths(miembros) > 0]
  data.frame(producto = rep(seq_along(miembros), lengths(miembros)), anuncio_id = as.integer(unlist(miembros)),
             stringsAsFactors = FALSE)
}
tienda_de <- setNames(corpus$comercio, as.character(ids))
g_prop <- grupos_propuestos(acc, tienda_de)
n_tiendas_prop <- tapply(tienda_de[as.character(g_prop$anuncio_id)], g_prop$producto, function(x) length(unique(x)))
prop_por_grupo <- data.frame(grupo = names(n_tiendas_prop), tiendas = as.integer(n_tiendas_prop))
resumen_emparejamiento <- data.frame(
  indicador = c("umbral elegido", "umbral sin variante", "pares propuestos",
                "productos propuestos en las tres tiendas (un anuncio por tienda)",
                "productos propuestos en al menos dos tiendas (un anuncio por tienda)",
                "pares validados", "pares rechazados", "productos validados en las tres tiendas",
                "productos validados en al menos dos tiendas", "productos validados descartados por duplicidad"),
  valor = c(UMBRAL, UMBRAL_SV, nrow(acc),
            sum(prop_por_grupo$tiendas == 3), sum(prop_por_grupo$tiendas >= 2),
            nrow(validados),
            dbGetQuery(con, "SELECT COUNT(*) AS n FROM emparejamientos_auto WHERE estado = 'rechazada'")$n,
            sum(n_tiendas == 3), sum(n_tiendas >= 2), length(grupos_malos)),
  stringsAsFactors = FALSE)
escribir(resumen_emparejamiento, "resultados/emparejamiento_resumen.csv")

# Errores frente a la referencia de comparables (24 pares positivos): por qué no se propusieron
pos_c <- U_c[U_c$referencia, , drop = FALSE]
ra <- fila_de[as.character(pos_c$a)]; rb <- fila_de[as.character(pos_c$b)]
completo <- function(r) !is.na(docs$marca[r]) & !is.na(docs$contenido_total[r]) & !is.na(docs$unidad[r]) & !is.na(docs$n_unidades[r])
misma_presentacion <- paste(docs$marca[ra], docs$contenido_total[ra], docs$unidad[ra], docs$n_unidades[ra]) ==
  paste(docs$marca[rb], docs$contenido_total[rb], docs$unidad[rb], docs$n_unidades[rb])
conflicto_var <- !is.na(docs$variante[ra]) & !is.na(docs$variante[rb]) & docs$variante[ra] != docs$variante[rb]
puntaje_c <- as.numeric(Matrix::rowSums(X_nom[ra, , drop = FALSE] * X_nom[rb, , drop = FALSE]))
propuesto_c <- pos_c$clave %in% clave_par(acc$anuncio_a, acc$anuncio_b)
motivo_c <- ifelse(!(completo(ra) & completo(rb)), "falta marca, presentación o unidades en un anuncio",
             ifelse(!misma_presentacion, "marca o presentación distintas según el texto",
             ifelse(conflicto_var, "variante declarada distinta",
             ifelse(propuesto_c, "propuesto", "puntaje de texto menor que el umbral"))))
escribir(data.frame(producto = pos_c$pc_a, anuncio_a = pos_c$a, comercio_a = pos_c$ca,
                    anuncio_b = pos_c$b, comercio_b = pos_c$cb, puntaje_texto = round(puntaje_c, 3),
                    resultado = motivo_c, stringsAsFactors = FALSE), "resultados/emparejamiento_comparables.csv")

# Referencia EAN: pares entre tiendas por motivo de consistencia
marca_a <- docs$marca[P_ean$ia]; marca_b <- docs$marca[P_ean$ib]
cont_a <- docs$contenido_total[P_ean$ia]; cont_b <- docs$contenido_total[P_ean$ib]
motivo_ean <- ifelse(!is.na(marca_a) & !is.na(marca_b) & marca_a != marca_b, "marca distinta",
              ifelse(is.na(cont_a) | is.na(cont_b), "presentación ausente en un anuncio",
              ifelse(abs(cont_a - cont_b) > 1e-6, "contenido distinto", "consistente")))
escribir(as.data.frame(table(motivo = motivo_ean), stringsAsFactors = FALSE), "resultados/referencia_ean.csv")

# Archivo para la revisión manual de pares (solo si no existe): 36 pares con motivo de selección
if (!file.exists("revision/pares_revisados.csv")) {
  set.seed(SEMILLA)
  es_comp <- function(x) x %in% ids[comp]
  pick <- function(d, n) if (nrow(d) > n) d[sample(nrow(d), n), , drop = FALSE] else d
  bloque <- function(d, motivo) data.frame(anuncio_a = d$anuncio_a, anuncio_b = d$anuncio_b,
                                          comercio_a = d$comercio_a, comercio_b = d$comercio_b,
                                          puntaje = d$puntaje, sin_variante = d$sin_variante,
                                          ean_a = d$ean_a, ean_b = d$ean_b, motivo = motivo,
                                          stringsAsFactors = FALSE)
  puntaje_de <- function(d) as.numeric(Matrix::rowSums(X_nom[fila_de[as.character(d$a)], , drop = FALSE] *
                                                        X_nom[fila_de[as.character(d$b)], , drop = FALSE]))
  sin_puntaje <- function(d) data.frame(anuncio_a = d$a, anuncio_b = d$b, comercio_a = corpus$comercio[d$ia],
                                        comercio_b = corpus$comercio[d$ib], puntaje = puntaje_de(d),
                                        sin_variante = FALSE, ean_a = d$ean, ean_b = d$ean_b,
                                        stringsAsFactors = FALSE)
  base_p <- acc[!es_comp(acc$anuncio_a) & !es_comp(acc$anuncio_b), , drop = FALSE]
  umbral_par <- ifelse(base_p$sin_variante, UMBRAL_SV, UMBRAL)
  alto <- base_p[base_p$puntaje >= 0.9, , drop = FALSE]
  cerca <- base_p[base_p$puntaje < umbral_par + 0.05, , drop = FALSE]
  ean_no <- base_p[!is.na(base_p$ean_coincide) & !base_p$ean_coincide, , drop = FALSE]
  ean_ok <- P_ean[P_ean$consistente & !es_comp(P_ean$a) & !es_comp(P_ean$b), , drop = FALSE]
  ean_si_no <- ean_ok[!ean_ok$clave %in% acc$clave, , drop = FALSE]
  ean_inc <- P_ean[!P_ean$consistente & !es_comp(P_ean$a) & !es_comp(P_ean$b), , drop = FALSE]
  muestra <- do.call(rbind, list(
    bloque(pick(alto, 12), "puntaje alto (>= 0.9)"),
    bloque(pick(cerca, 10), "cerca del umbral"),
    bloque(pick(ean_no, 10), "propuesto pero el EAN no coincide"),
    bloque(pick(sin_puntaje(ean_si_no), 6), "EAN coincide pero no se propuso"),
    bloque(pick(sin_puntaje(ean_inc), 6), "EAN coincide pero marca o contenido difieren")))
  muestra <- muestra[!duplicated(muestra[, c("anuncio_a", "anuncio_b")]), , drop = FALSE]
  n_propuestos <- sum(clave_par(muestra$anuncio_a, muestra$anuncio_b) %in% base_p$clave)
  if (n_propuestos < 30) {
    ya <- clave_par(muestra$anuncio_a, muestra$anuncio_b)
    resto <- base_p[!base_p$clave %in% ya, , drop = FALSE]
    muestra <- rbind(muestra, bloque(pick(resto, 30 - n_propuestos), "muestra aleatoria de propuestas"))
  }
  salida <- data.frame(par_id = seq_len(nrow(muestra)), anuncio_a = muestra$anuncio_a, anuncio_b = muestra$anuncio_b,
                       comercio_a = muestra$comercio_a, comercio_b = muestra$comercio_b,
                       nombre_a = docs$nombre[fila_de[as.character(muestra$anuncio_a)]],
                       nombre_b = docs$nombre[fila_de[as.character(muestra$anuncio_b)]],
                       puntaje = round(muestra$puntaje, 3), sin_variante = as.integer(muestra$sin_variante),
                       motivo_seleccion = muestra$motivo,
                       ean_a = ean[fila_de[as.character(muestra$anuncio_a)]],
                       ean_b = ean[fila_de[as.character(muestra$anuncio_b)]],
                       es_mismo_producto = NA, comentario = NA, stringsAsFactors = FALSE)
  escribir(salida, "revision/pares_revisados.csv")
  message("Archivo de revisión de pares creado con ", nrow(salida), " pares")
}

# Separa la precisión observada en la muestra dirigida de los contrastes fuera del ranking.
rv <- leer("revision/pares_revisados.csv")
rv$propuesto_actual <- clave_par(rv$anuncio_a, rv$anuncio_b) %in% acc$clave
es_operativa <- rv$motivo_seleccion == "validación operativa del grupo de tres comercios"
muestra_eval <- rv$propuesto_actual & !es_operativa
exito_rev <- sum(rv$es_mismo_producto[muestra_eval] == 1, na.rm = TRUE)
decididos <- sum(muestra_eval & rv$es_mismo_producto %in% c(0, 1))
escribir(data.frame(propuestas_muestra = sum(muestra_eval), propuestas_revisadas = decididos,
                    verdaderos = exito_rev, rechazados = decididos - exito_rev,
                    precision_muestra = if (decididos > 0) exito_rev / decididos else NA_real_,
                    contrastes = sum(!rv$propuesto_actual),
                    contrastes_sin_decision = sum(!rv$propuesto_actual & is.na(rv$es_mismo_producto))),
         "resultados/emparejamiento_revision.csv")

# ---- 8. Temas: K-means sobre LSA de palabras de contenido ---------------------------------------
# Para agrupar por tipo de producto (y no por la forma de escribir la presentación) se usan solo
# palabras de contenido: sin números, unidades ni palabras de presentación. Esta es una decisión
# del Taller 4; la búsqueda sí conserva números y unidades.
# Para los temas se usan las palabras del nombre (la descripción de Éxito y Cromantic contiene texto
# genérico de la tienda) sin marcas, números, presentación ni palabras de 1-2 letras.
marcas_tok <- unique(names(gaz))
toks_nombre <- tokenizar(corpus$nombre_original)
tok_cont <- lapply(toks_nombre, function(t) t[!grepl("^[0-9.]+$", t) & !(t %in% TOKENS_PRESENTACION) &
                                               !(t %in% marcas_tok) & nchar(t) >= 3])
voc_t <- vocabulario(tok_cont, 2L)
X_t <- pesos_tfidf(matriz_conteo(tok_cont, voc_t$terminos), voc_t$df)$X
L_t <- lsa(X_t, k = 50L, seed = SEMILLA)
Z <- L_t$Z
ks <- c(6L, 8L, 10L, 12L, 15L, 20L)
set.seed(SEMILLA)
sel <- cronometro("temas_k", lapply(ks, function(k) {
  km <- stats::kmeans(Z, centers = k, nstart = 5, iter.max = 50)
  list(k = k, cl = km$cluster, sil = silueta_muestra(Z, km$cluster, n = 2000L, seed = SEMILLA))
}))
tabla_k <- data.frame(k = ks, silueta = round(vapply(sel, function(s) s$sil, numeric(1)), 4),
                      tamano_minimo = vapply(sel, function(s) min(table(s$cl)), integer(1)),
                      tamano_maximo = vapply(sel, function(s) max(table(s$cl)), integer(1)))
escribir(tabla_k, "resultados/temas_seleccion_k.csv")
# Criterio de elección de K (fijado antes de ver los temas): la mayor silueta entre los valores de K
# cuyo tema más pequeño tiene al menos el 2 % de los anuncios (evita temas residuales).
valido_k <- tabla_k$tamano_minimo >= 0.02 * n_docs
elegido <- sel[[which(valido_k)[which.max(tabla_k$silueta[valido_k])]]]
cl <- elegido$cl
K <- elegido$k
# Términos distintivos de cada tema: cociente entre su media de TF-IDF y la media de la categoría
M <- Matrix::sparseMatrix(i = seq_along(cl), j = cl, x = 1, dims = c(length(cl), K))
cnt <- as.numeric(table(factor(cl, levels = seq_len(K))))
S <- as.matrix(Matrix::crossprod(M, X_t)) / cnt
mu <- as.numeric(Matrix::colMeans(X_t))
lift <- sweep(S, 2, mu + 1e-4, "/")
lift[S < 0.02] <- 0
terminos_tema <- lapply(seq_len(K), function(k) voc_t$terminos[order(-lift[k, ])[1:8]])
tipo_dom <- vapply(seq_len(K), function(k) {
  t <- table(corpus$tipo_producto[cl == k])
  names(t)[which.max(t)]
}, character(1))
nombre_prov <- vapply(seq_len(K), function(k) sprintf("%s: %s", tipo_dom[k],
                                                    paste(terminos_tema[[k]][1:3], collapse = ", ")), character(1))
tabla_temas <- data.frame(tema_id = seq_len(K), nombre_provisional = nombre_prov,
                          anuncios = as.integer(cnt), tipo_dominante = tipo_dom,
                          terminos = vapply(terminos_tema, paste, character(1), collapse = ", "),
                          stringsAsFactors = FALSE)
# El archivo de nombres refleja siempre los temas actuales (nombre provisional y términos) y conserva
# los nombres que ya escribió el estudiante, emparejados por los términos distintivos, que identifican el tema aunque cambie su número.
nombre_previo <- rep(NA_character_, nrow(tabla_temas))
if (file.exists("revision/temas_nombres.csv")) {
  previo <- leer("revision/temas_nombres.csv")
  nombre_previo <- previo$nombre[match(tabla_temas$terminos, previo$terminos)]
}
escribir(data.frame(tema_id = tabla_temas$tema_id, nombre_provisional = tabla_temas$nombre_provisional,
                    terminos = tabla_temas$terminos, nombre = nombre_previo, stringsAsFactors = FALSE),
         "revision/temas_nombres.csv")
nombres_rev <- leer("revision/temas_nombres.csv")
nombre_final <- ifelse(!is.na(nombres_rev$nombre[match(tabla_temas$tema_id, nombres_rev$tema_id)]),
                       nombres_rev$nombre[match(tabla_temas$tema_id, nombres_rev$tema_id)],
                       tabla_temas$nombre_provisional)
tabla_temas$nombre <- nombre_final
escribir(tabla_temas, "resultados/temas_resumen.csv")

cat_com[is.na(cat_com)] <- "(sin categoría)"
cruce <- as.data.frame(table(tema = cl, comercio = corpus$comercio, categoria = cat_com), stringsAsFactors = FALSE)
cruce <- cruce[cruce$Freq > 0, ]
names(cruce) <- c("tema_id", "comercio", "categoria_comercio", "n")
cruce$tema_id <- as.integer(as.character(cruce$tema_id))
escribir(cruce[order(cruce$tema_id, cruce$comercio, -cruce$n), ], "resultados/temas_cruce.csv")

nmi_tabla <- do.call(rbind, c(
  lapply(sort(unique(corpus$comercio)), function(cm) {
    i <- corpus$comercio == cm
    data.frame(comparacion = paste("temas vs categoría de", cm), nmi = round(nmi(cl[i], cat_com[i]), 3),
               anuncios = sum(i), stringsAsFactors = FALSE)
  }),
  list(data.frame(comparacion = "temas vs tipo de producto (homogéneo, Taller 2)",
                  nmi = round(nmi(cl, corpus$tipo_producto), 3), anuncios = n_docs, stringsAsFactors = FALSE))))
escribir(nmi_tabla, "resultados/temas_nmi.csv")

invisible(cronometro("base_temas", dbWithTransaction(con, {
  dbExecute(con, "DELETE FROM temas_cruce"); dbExecute(con, "DELETE FROM temas_anuncio"); dbExecute(con, "DELETE FROM temas")
  dbWriteTable(con, "temas", data.frame(tema_id = tabla_temas$tema_id, nombre = tabla_temas$nombre,
                                        nombre_provisional = tabla_temas$nombre_provisional,
                                        n_anuncios = tabla_temas$anuncios, terminos = tabla_temas$terminos,
                                        tipo_dominante = tabla_temas$tipo_dominante, stringsAsFactors = FALSE),
               append = TRUE)
  dbWriteTable(con, "temas_anuncio", data.frame(anuncio_id = corpus$anuncio_id, tema_id = as.integer(cl)),
               append = TRUE)
  dbWriteTable(con, "temas_cruce", cruce, append = TRUE)
})))

# ---- 9. Evaluación del buscador ------------------------------------------------------------------------
if (!file.exists("revision/consultas_definidas.csv")) {
  escribir(data.frame(
    id = 1:8,
    tipo = c("términos literales", "sinónimo o abreviatura", "errores de digitación", "presentación",
             "subcategoría general", "específica (marca, variante y presentación)",
             "producto fuera de la categoría", "estrategias poco relevantes"),
    consulta = c("pestañina essence", "bloqueador solar", "pestaina essense", "base 15 g",
                 "sombras de ojos", "labial maybelline vinyl ink 4 ml", "champu anticaspa 400 ml", "mate"),
    criterio_relevancia = c(
      "Relevante si el anuncio es una pestañina (máscara para pestañas) de la marca Essence.",
      "Relevante si el anuncio es un protector o bloqueador solar. La consulta usa 'bloqueador', que no aparece en los anuncios: se evalúa la intención.",
      "Relevante si el anuncio es una pestañina de la marca Essence (la consulta tiene dos errores de digitación).",
      "Relevante si el anuncio es una base de maquillaje con contenido de 15 g.",
      "Relevante si el anuncio es una sombra de ojos individual o una paleta de sombras.",
      "Relevante si el anuncio es un labial Maybelline Vinyl Ink de cualquier tono, con presentación de 4,2 mL.",
      "Relevante si el anuncio es un champú anticaspa de 400 mL. El corpus es de maquillaje: lo esperado es que ningún anuncio sea relevante.",
      "Relevante si el anuncio es un producto de maquillaje con acabado mate, indicado en el nombre o la descripción."),
    stringsAsFactors = FALSE), "revision/consultas_definidas.csv")
}
consultas <- leer("revision/consultas_definidas.csv")
ESTRATEGIAS_EVAL <- names(ESTRATEGIAS)

detalle <- do.call(rbind, lapply(seq_len(nrow(consultas)), function(q) {
  do.call(rbind, lapply(ESTRATEGIAS_EVAL, function(e) {
    r <- buscar(consultas$consulta[q], idx, gaz, e, k = 5L)$resultados
    if (!nrow(r)) return(NULL)
    data.frame(consulta = consultas$consulta[q], estrategia = e, posicion = seq_len(nrow(r)),
               anuncio_id = corpus$anuncio_id[r$fila], puntaje = round(r$puntaje, 4), stringsAsFactors = FALSE)
  }))
}))
precios <- dbGetQuery(con, "SELECT p.anuncio_id, p.precio, p.fecha_consulta, p.url, u.disponibilidad
                            FROM v_precio_anuncio p LEFT JOIN v_ultima_obs_anuncio u USING (anuncio_id)")
detalle$nombre <- docs$nombre[match(detalle$anuncio_id, ids)]
detalle$comercio <- corpus$comercio[match(detalle$anuncio_id, ids)]
detalle$marca <- docs$marca[match(detalle$anuncio_id, ids)]
detalle$presentacion <- docs$presentacion[match(detalle$anuncio_id, ids)]
detalle$precio_ultimo <- precios$precio[match(detalle$anuncio_id, precios$anuncio_id)]
detalle$fecha_ultimo <- precios$fecha_consulta[match(detalle$anuncio_id, precios$anuncio_id)]
detalle$url <- precios$url[match(detalle$anuncio_id, precios$anuncio_id)]
detalle$disponible_ultima <- precios$disponibilidad[match(detalle$anuncio_id, precios$anuncio_id)]

ruta_ev <- "revision/evaluacion_consultas.csv"
ev <- data.frame(consulta = detalle$consulta, estrategia = detalle$estrategia,
                 "posición" = detalle$posicion, identificador_anuncio = detalle$anuncio_id,
                 relevante = NA_integer_, stringsAsFactors = FALSE, check.names = FALSE)
if (file.exists(ruta_ev)) {
  anterior <- leer(ruta_ev)
  marcadas <- anterior[anterior$relevante %in% c(0, 1), , drop = FALSE]
  clave_ev <- function(d) paste(d$consulta, d$identificador_anuncio, sep = "\n")
  etiquetas <- split(marcadas$relevante, clave_ev(marcadas))
  inconsistentes <- vapply(etiquetas, function(x) length(unique(x)) > 1L, logical(1))
  if (any(inconsistentes)) stop("Hay etiquetas contradictorias para el mismo anuncio y consulta.")
  ev$relevante <- marcadas$relevante[match(clave_ev(ev), clave_ev(marcadas))]
  # Conserva las etiquetas anteriores por si esos anuncios vuelven a aparecer tras una actualización.
  archivo <- "revision/historial_relevancia.csv"
  historial <- if (file.exists(archivo)) leer(archivo) else anterior[FALSE, ]
  historial <- rbind(marcadas, historial)
  historial <- historial[!duplicated(clave_ev(historial)), , drop = FALSE]
  sin_etiqueta <- is.na(ev$relevante)
  ev$relevante[sin_etiqueta] <- historial$relevante[match(clave_ev(ev[sin_etiqueta, ]), clave_ev(historial))]
  escribir(historial, archivo)
}
escribir(ev, ruta_ev)
escribir(detalle, "revision/detalle_candidatos.csv")

met <- do.call(rbind, lapply(seq_len(nrow(consultas)), function(q) {
  do.call(rbind, lapply(ESTRATEGIAS_EVAL, function(e) {
    sel_ev <- ev[ev$consulta == consultas$consulta[q] & ev$estrategia == e, , drop = FALSE]
    sel_ev <- sel_ev[order(sel_ev[["posición"]]), , drop = FALSE]
    n_cand <- nrow(sel_ev)
    pendientes <- sum(is.na(sel_ev$relevante))
    rel <- as.numeric(sel_ev$relevante)
    completo <- pendientes == 0
    data.frame(consulta_id = consultas$id[q], tipo = consultas$tipo[q], consulta = consultas$consulta[q],
               estrategia = e, resultados = n_cand, etiquetas_pendientes = pendientes,
               precision_at_5 = if (completo) round(precision_en_k(rel, 5), 3) else NA_real_,
               rr_at_5 = if (completo) round(rr_en_k(rel, 5), 3) else NA_real_,
               ndcg_at_5 = if (completo) round(ndcg_en_k(rel, 5), 3) else NA_real_,
               stringsAsFactors = FALSE)
  }))
}))
escribir(met, "resultados/busqueda_metricas.csv")
resumen_busqueda <- do.call(rbind, lapply(ESTRATEGIAS_EVAL, function(e) {
  m <- met[met$estrategia == e, ]
  ok <- !is.na(m$precision_at_5)
  data.frame(estrategia = e, consultas_evaluadas = sum(ok), consultas_totales = nrow(m),
             precision_at_5 = if (any(ok)) round(mean(m$precision_at_5[ok]), 3) else NA_real_,
             mrr_at_5 = if (any(ok)) round(mean(m$rr_at_5[ok]), 3) else NA_real_,
             ndcg_at_5 = if (any(ok)) round(mean(m$ndcg_at_5[ok]), 3) else NA_real_,
             stringsAsFactors = FALSE)
}))
escribir(resumen_busqueda, "resultados/busqueda_resumen.csv")

# Consultas: texto corregido y cambios aplicados (para el informe)
corr <- do.call(rbind, lapply(consultas$consulta, function(q) {
  r <- buscar(q, idx, gaz, "hibrida", k = 5L)
  data.frame(consulta = q, corregida = r$corregida,
             cambios = paste0(r$cambios$original, " → ", r$cambios$corregido, collapse = "; "),
             stringsAsFactors = FALSE)
}))
escribir(corr, "resultados/consultas_corregidas.csv")

# Tiempo de respuesta: 8 consultas x 5 estrategias x 3 repeticiones
tiempos_q <- do.call(rbind, lapply(ESTRATEGIAS_EVAL, function(e) {
  ms <- vapply(rep(consultas$consulta, 3), function(q) {
    t <- proc.time()[["elapsed"]]; buscar(q, idx, gaz, e, k = 10L)
    (proc.time()[["elapsed"]] - t) * 1000
  }, numeric(1))
  data.frame(estrategia = e, mediana_ms = round(median(ms), 1), maximo_ms = round(max(ms), 1))
}))
escribir(tiempos_q, "resultados/tiempos_busqueda.csv")

# ---- 10. Exactitud de los atributos (referencia revisada a mano) ----------------------------------------
if (!file.exists("revision/referencia_atributos.csv")) {
  set.seed(SEMILLA)
  comp_rows <- which(corpus$comparable_activo == 1)
  otros <- setdiff(seq_len(n_docs), comp_rows)
  muestra_ids <- c(comp_rows, sample(otros, 30))
  ref <- data.frame(anuncio_id = ids[muestra_ids], comercio = corpus$comercio[muestra_ids],
                    grupo_muestra = c(rep("comparable activo", length(comp_rows)), rep("aleatorio", 30)),
                    nombre = corpus$nombre_original[muestra_ids],
                    marca_propuesta = docs$marca[muestra_ids], contenido_propuesto = docs$contenido_total[muestra_ids],
                    unidad_propuesta = docs$unidad[muestra_ids], n_unidades_propuesto = docs$n_unidades[muestra_ids],
                    variante_propuesta = docs$variante[muestra_ids],
                    marca_ref = NA, contenido_ref = NA, unidad_ref = NA, n_unidades_ref = NA, variante_ref = NA,
                    stringsAsFactors = FALSE)
  escribir(ref, "revision/referencia_atributos.csv")
  message("Creado revision/referencia_atributos.csv con ", nrow(ref), " anuncios para revisar")
}
refa <- leer("revision/referencia_atributos.csv")
pos <- fila_de[as.character(refa$anuncio_id)]
norm_marca <- function(x) ifelse(is.na(x) | !nzchar(trimws(x)), NA_character_, clave_marca(x))
norm_num <- function(x) ifelse(is.na(x), NA_character_, formatC(as.numeric(x), format = "f", digits = 2))
norm_txt <- function(x) ifelse(is.na(x) | !nzchar(trimws(x)), NA_character_, tolower(gsub("\\s+", "_", trimws(x))))
atr <- list(
  marca = list(prop = norm_marca(docs$marca[pos]), ref = norm_marca(refa$marca_ref)),
  contenido_total = list(prop = norm_num(docs$contenido_total[pos]), ref = norm_num(refa$contenido_ref)),
  unidad = list(prop = norm_txt(docs$unidad[pos]), ref = norm_txt(refa$unidad_ref)),
  n_unidades = list(prop = norm_num(docs$n_unidades[pos]), ref = norm_num(refa$n_unidades_ref)),
  variante = list(prop = norm_txt(docs$variante[pos]), ref = norm_txt(refa$variante_ref)))
exact <- do.call(rbind, lapply(names(atr), function(a) {
  e <- exactitud(atr[[a]]$prop, atr[[a]]$ref)
  data.frame(atributo = a, revisados = as.integer(e[["n"]]), exactitud = e[["exactitud"]],
             estado = if (e[["n"]] == 0) "sin evidencia verificable" else
               if (e[["n"]] < nrow(refa)) sprintf("verificable en %d de %d", e[["n"]], nrow(refa)) else "verificable en toda la muestra",
             stringsAsFactors = FALSE)
}))
escribir(exact, "resultados/atributos_exactitud.csv")

# ---- 11. Resúmenes de tiempos y tamaños ----------------------------------------------------------------
TIEMPOS$total <- round(sum(unlist(TIEMPOS)), 1)
escribir(data.frame(etapa = names(TIEMPOS), segundos = unlist(TIEMPOS), row.names = NULL), "resultados/tiempos.csv")
tam <- file.info(c(list.files("objetos", full.names = TRUE), "comparador_precios.sqlite"))
escribir(data.frame(archivo = basename(rownames(tam)), megabytes = round(tam$size / 1e6, 2), row.names = NULL),
         "resultados/tamanos.csv")

pico_mb <- tryCatch({
  l <- grep("^VmHWM:", readLines("/proc/self/status"), value = TRUE)
  round(as.numeric(gsub("[^0-9]", "", l)) / 1024, 1)
}, error = function(e) NA_real_)
escribir(data.frame(indicador = "pico de memoria residente del proceso de reconstrucción (MB)", valor = pico_mb),
         "resultados/memoria.csv")
message("Listo. Consulte resultados/ y revision/.")
invisible(TRUE)
