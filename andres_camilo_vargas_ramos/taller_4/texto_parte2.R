# =============================================================================
# texto.R — PARTE 2 (pegar al final de texto.R, después de migrar_esquema_t4)
# Tokenización, índice (TF-IDF y BM25, matrices dispersas), corrección de
# consultas, búsqueda y construcción de objetos precalculados.
# Requiere el paquete Matrix (viene con R).
# =============================================================================

suppressPackageStartupMessages(library(Matrix))

# Palabras genéricas revisadas a mano a partir de top_primeros_tokens()
GENERICAS <- union(GENERICAS, c("caja", "leche", "aceite", "oferta", "bicarbonato", "bis"))

# ---- 7. Tokenización ---------------------------------------------------------
# Stopwords: solo conectores. Se CONSERVAN "sin", "con" y "para" porque cambian
# el producto ("sin azúcar", "con zinc", "para niños").
STOPWORDS <- c("de", "del", "la", "las", "el", "los", "en", "y", "a", "al", "por", "un", "una", "o", "e", "x")

ABREVIATURAS <- c(tab = "tableta", tabs = "tableta", caps = "capsula", fco = "frasco",
                  un = "unidad", und = "unidad", unds = "unidad",
                  gr = "g", grs = "g", gramo = "g", gramos = "g",
                  lt = "l", lts = "l", litro = "l", litros = "l",
                  mililitros = "ml", sales = "sal")

EXCEP_STEM <- c("plus", "gas", "mas", "lactobacillus", "bacillus", "kids", "citrus", "dos", "tres")

# Stemming mínimo del español: plurales ("tabletas" -> "tableta", "unidades" -> "unidad")
stem_es <- function(w) {
  salida <- w
  cand <- !(w %in% EXCEP_STEM) & !grepl("[0-9]", w) & nchar(w) > 3
  salida[cand & grepl("(ones|ades|ores)$", w)] <- sub("es$", "", w[cand & grepl("(ones|ades|ores)$", w)])
  resto <- cand & !grepl("(ones|ades|ores)$", w) & grepl("[^s]s$", w)
  salida[resto] <- sub("s$", "", w[resto])
  salida
}

tokenizar <- function(x) {
  lapply(strsplit(normalizar_texto(x), " ", fixed = TRUE), function(w) {
    w <- w[nzchar(w)]
    hay <- w %in% names(ABREVIATURAS)
    w[hay] <- unname(ABREVIATURAS[w[hay]])
    w <- stem_es(w)
    w[!(w %in% STOPWORDS)]
  })
}

# ---- 8. Índice: TF-IDF (coseno) y BM25, todo disperso ------------------------
construir_indice <- function(tokens, ids, min_df = 1, k1 = 1.2, b = 0.75) {
  N <- length(tokens)
  df_tab <- table(unlist(lapply(tokens, unique)))
  vocab  <- sort(names(df_tab)[df_tab >= min_df])
  trip <- lapply(seq_len(N), function(d) {
    m <- match(tokens[[d]], vocab); m <- m[!is.na(m)]
    if (!length(m)) return(NULL)
    tb <- table(m)
    data.frame(i = d, j = as.integer(names(tb)), x = as.numeric(tb))
  })
  tr <- do.call(rbind, trip)
  tf <- sparseMatrix(i = tr$i, j = tr$j, x = tr$x, dims = c(N, length(vocab)),
                     dimnames = list(NULL, vocab))
  dl <- as.numeric(rowSums(tf)); avgdl <- mean(dl)
  df <- diff(tf@p); names(df) <- vocab

  # TF-IDF: tf sublineal * idf suavizado, filas normalizadas (L2) -> producto punto = coseno
  idf_t <- log((1 + N) / (1 + df)) + 1
  X <- tf; X@x <- 1 + log(X@x)
  X <- X %*% Diagonal(x = idf_t)
  nr <- sqrt(as.numeric(rowSums(X^2)))
  X <- Diagonal(x = 1 / pmax(nr, 1e-12)) %*% X

  # BM25: saturación de tf con normalización por longitud
  idf_b <- log(1 + (N - df + 0.5) / (df + 0.5))
  Wt <- as(tf, "TsparseMatrix")
  Wt@x <- Wt@x * (k1 + 1) / (Wt@x + k1 * (1 - b + b * dl[Wt@i + 1] / avgdl))
  W <- as(Wt, "CsparseMatrix") %*% Diagonal(x = idf_b)

  list(vocab = vocab, df = df, N = N, ids = ids, dl = dl, avgdl = avgdl,
       idf_tfidf = idf_t, idf_bm25 = idf_b, X_tfidf = as(X, "CsparseMatrix"),
       W_bm25 = as(W, "CsparseMatrix"), tf = tf, k1 = k1, b = b, min_df = min_df)
}

resumen_indice <- function(idx) {
  nz <- length(idx$tf@x)
  tibble(docs = idx$N, vocabulario = length(idx$vocab), no_ceros = nz,
         prop_no_ceros = nz / (idx$N * length(idx$vocab)),
         longitud_media = idx$avgdl, min_df = idx$min_df)
}

# ---- 9. Corrección de la consulta -------------------------------------------
# Solo se corrige un token si: no tiene dígitos, no está en el vocabulario (las
# marcas del corpus ya están ahí), tiene >= 4 letras y existe un término del
# vocabulario a distancia de edición <= 1 (palabras de 4-5 letras) o <= 2.
# Entre candidatos gana el más cercano y, a igual distancia, el más frecuente.
corregir_consulta <- function(consulta, idx) {
  tk <- tokenizar(consulta)[[1]]
  salida <- tk; cambios <- character(0)
  for (n in seq_along(tk)) {
    w <- tk[n]
    if (grepl("[0-9]", w) || w %in% idx$vocab || nchar(w) < 4) next
    d  <- adist(w, idx$vocab)[1, ]
    ok <- which(d <= if (nchar(w) <= 5) 1 else 2)
    if (!length(ok)) next
    mejor <- ok[order(d[ok], -idx$df[ok])][1]
    salida[n] <- idx$vocab[mejor]; cambios[w] <- idx$vocab[mejor]
  }
  list(original = consulta, corregida = paste(salida, collapse = " "), cambios = cambios)
}

# ---- 10. Búsqueda ------------------------------------------------------------
vector_consulta <- function(idx, tokens_q) {
  q <- numeric(length(idx$vocab))
  for (j in match(tokens_q, idx$vocab)) if (!is.na(j)) q[j] <- q[j] + 1
  q
}

buscar <- function(idx, consulta, estrategia = c("tfidf", "bm25"), k = 10, corregir = TRUE) {
  estrategia <- match.arg(estrategia)
  if (is.null(consulta) || is.na(consulta) || !nzchar(trimws(consulta)))
    return(list(estado = "vacia", mensaje = "Escriba qué producto busca.", resultados = tibble()))
  cor <- if (corregir) corregir_consulta(consulta, idx) else
    list(original = consulta, corregida = paste(tokenizar(consulta)[[1]], collapse = " "), cambios = character(0))
  tq <- tokenizar(cor$corregida)[[1]]
  q  <- vector_consulta(idx, tq)
  if (sum(q) == 0)
    return(list(estado = "sin_resultados", mensaje = "Ningún término de la consulta aparece en los anuncios.",
                consulta = cor, resultados = tibble()))
  s <- if (estrategia == "tfidf") {
    qv <- ifelse(q > 0, 1 + log(pmax(q, 1)), 0) * idx$idf_tfidf
    as.numeric(idx$X_tfidf %*% (qv / sqrt(sum(qv^2))))
  } else {
    as.numeric(idx$W_bm25 %*% q)
  }
  ord <- order(s, decreasing = TRUE); ord <- ord[s[ord] > 0]
  ord <- head(ord, k)
  list(estado = if (length(ord)) "ok" else "sin_resultados",
       mensaje = if (length(ord)) "" else "Ningún anuncio es relevante para la consulta.",
       consulta = cor, estrategia = estrategia,
       resultados = tibble(pos = seq_along(ord), fila = ord, id = idx$ids[ord], puntaje = s[ord]))
}

# ---- 11. Construcción de objetos precalculados (un solo comando) --------------
construir_objetos <- function(db = "comparador_precios.sqlite", dir = "objetos") {
  con <- DBI::dbConnect(RSQLite::SQLite(), db); on.exit(DBI::dbDisconnect(con))
  migrar_esquema_t4(con)
  full <- as_tibble(DBI::dbGetQuery(con,
    "SELECT comercio, sku, nombre_original, marca, url, comparable FROM v_ultimo_precio"))
  gaz <- construir_gazetteer(full$nombre_original, full$marca)
  at  <- extraer_atributos(full, gaz)
  if (DBI::dbExistsTable(con, "campos_extra_colsubsidio")) at <- aplicar_campos_colsubsidio(at, con)

  cols <- c("comercio", "sku", "texto_norm", "marca_producto", "laboratorio", "marca_clave",
            "contenido", "unidad", "n_paquetes", "contenido_total", "unidad_norm",
            "concentracion", "variante", "patron")
  DBI::dbExecute(con, "DELETE FROM atributos_texto")
  DBI::dbWriteTable(con, "atributos_texto", as.data.frame(at[, cols]), append = TRUE)

  idx <- construir_indice(tokenizar(at$texto_norm), ids = paste(at$comercio, at$sku, sep = "|"))
  dir.create(dir, showWarnings = FALSE)
  saveRDS(idx, file.path(dir, "indice_texto.rds"))
  saveRDS(gaz, file.path(dir, "gazetteer.rds"))
  message("Objetos guardados en ", dir, "/. ", nrow(at), " anuncios, vocabulario de ", length(idx$vocab), " términos.")
  invisible(idx)
}
