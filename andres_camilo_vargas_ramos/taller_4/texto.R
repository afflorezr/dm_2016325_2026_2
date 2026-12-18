
suppressPackageStartupMessages({
  library(dplyr)
  library(tibble)
})


limpiar_html <- function(x) {
  x <- as.character(x); x[is.na(x)] <- ""
  x <- gsub("<[^>]+>", " ", x)
  x <- gsub("&nbsp;", " ", x, fixed = TRUE)
  x <- gsub("&amp;",  "&", x, fixed = TRUE)
  gsub("\\s+", " ", trimws(x))
}

limpiar_descripcion_cruda <- function(x) {
  x <- limpiar_html(x)
  x <- gsub("(?i)^(ad\\s+)?(\\d+%\\s*)*(1ra\\.?\\s*compra\\s*app\\s*y\\s*web)?\\s*", "", x, perl = TRUE)
  x <- sub("\\$.*$", "", x)
  trimws(x)
}

quitar_tildes <- function(x) {
  chartr("áéíóúüñÁÉÍÓÚÜÑàèìòù", "aeiouunAEIOUUNaeiou", x)
}

# Normalización para tokenizar/vectorizar. Conserva números y unidades
# (separa "50mg" -> "50 mg", "x3" -> "x 3") porque definen la presentación.
normalizar_texto <- function(x) {
  x <- tolower(limpiar_html(x))
  x <- quitar_tildes(x)
  x <- gsub("[’'`´]", "", x)                              # l'oreal -> loreal
  x <- gsub("&", " y ", x, fixed = TRUE)
  x <- gsub("(?<=\\d)\\.(?=\\d{3}(?!\\d))", "", x, perl = TRUE)  # 1.000 -> 1000
  x <- gsub("(\\d)([a-z])", "\\1 \\2", x, perl = TRUE)
  x <- gsub("(?<=s)x(?=\\d)", " x ", x, perl = TRUE)     # "sobresx5" -> "sobres x 5"# "sobresx5" -> "sobres x 5"
  x <- gsub("(sobres?|tabletas?|capsulas?|grageas?|sachets?|cajas?|frascos?)x(?=\\d)", "\\1 x ", x, perl = TRUE)
  x <- gsub("[^a-z0-9.,]", " ", x)
  x <- gsub("(?<!\\d)[.,]|[.,](?!\\d)", " ", x, perl = TRUE)
  gsub("\\s+", " ", trimws(x))
}

# "1.000" -> 1000 (miles) ; "20.7" -> 20.7 ; "1,5" -> 1.5
parsear_numero <- function(x) {
  x <- as.character(x)
  miles <- grepl("^\\d{1,3}([.,]\\d{3})+$", x)
  as.numeric(ifelse(miles, gsub("[.,]", "", x), gsub(",", ".", x)))
}


# ---- 2. Presentación: contenido, unidad, paquetes ----------------------------

N_    <- "\\d+(?:[.,]\\d+)?"
U_MED <- "(?:ml|lts?|l|litros?|kgs?|grs?|gramos?|g)"
U_CNT <- "(?:tabletas?|tabs?|capsulas?|caps|grageas?|sobres?|sachets?|unds?|un|unidades|unidad|comprimidos?|ampollas?|pastillas?)"

# Concentraciones y dosis: NO son contenido ("500mg/5ml", "(200+200+20)Mg/5Ml", "45meq", "5 millones de UFC")
PAT_CONC <- paste(
  paste0("\\(\\s*", N_, "(?:\\s*\\+\\s*", N_, ")*\\s*\\)\\s*(?:(?:mg|mcg|ug|ui|meq|ufc)(?:\\s*/\\s*", N_, "?\\s*(?:ml|g|l))?|%)"),
  paste0(N_, "\\s*millones(?:\\s*de)?\\s*ufc"),
  paste0(N_, "\\s*(?:mg|mcg|ug|ui|meq|ufc|mmol)(?:\\s*/\\s*", N_, "?\\s*(?:ml|g|l|mg))?"),
  paste0(N_, "\\s*%"),
  sep = "|")

.a_base <- function(v, u) {
  if (grepl("^(l|lts?|litros?)$", u))      return(list(v * 1000, "mL"))
  if (u == "ml")                            return(list(v, "mL"))
  if (grepl("^kgs?$", u))                   return(list(v * 1000, "g"))
  list(v, "g")                                  # g, gr, grs, gramos
}

# El orden importa: se usa la primera que coincide.
PATRONES_PRES <- list(
  a  = paste0("\\bx\\s*(\\d+)\\s*(?:unidades|und|packs?)?\\s*de\\s*(", N_, ")\\s*(", U_MED, ")\\b"),  # pack x 3 de 200 g
  b  = paste0("\\b(\\d+)\\s*(?:unidades|unds?|packs?)\\s*de\\s*(", N_, ")\\s*(", U_MED, ")\\b"),      # 2 unidades de 400 g
  c  = paste0("\\b(\\d+)\\s*x\\s*(", N_, ")\\s*(", U_MED, ")\\b"),                                    # 3 x 200 g
  c2 = paste0("\\b(\\d+)\\s*", U_CNT, "\\s*x\\s*(", N_, ")\\s*(", U_MED, ")\\b"),                     # 8 sobres x 5 g
  d  = paste0("\\bx\\s*(", N_, ")\\s*(", U_MED, ")\\b"),                                              # x 400 ml
  e  = paste0("\\bx\\s*(\\d+)\\s*(", U_CNT, ")\\b"),                                                  # x 20 tabletas
  f  = paste0("\\b(\\d+)\\s*(", U_CNT, ")\\b"),                                                       # 8 sobres
  h  = paste0("\\b(", N_, ")\\s*(", U_MED, ")\\b"),                                                   # 625 ml
  k  = "\\b(?:caja|frasco|bolsa|estuche|pote)\\s+(?:por\\s+)?(\\d+)\\b",                              # Caja 10 / Caja por 24
  g  = "\\bx\\s*(\\d+)\\b"                                                                            # frasco x 60
)

extraer_presentacion <- function(x) {
  vacio <- list(contenido = NA_real_, unidad = NA_character_, n_paquetes = NA_integer_,
                contenido_total = NA_real_, unidad_norm = NA_character_,
                concentracion = NA_character_, patron = NA_character_)
  if (is.null(x) || is.na(x) || !nzchar(x)) return(vacio)
  
  t <- quitar_tildes(tolower(limpiar_html(x)))
  t <- gsub("\\d+\\s*x\\s*10\\s*\\^\\s*\\d+(?:\\s*/\\s*[a-z]+)?", " ", t, perl = TRUE)  # 1x10^9/g
  conc <- regmatches(t, gregexpr(PAT_CONC, t, perl = TRUE))[[1]]
  t <- gsub(PAT_CONC, " ", t, perl = TRUE)
  t <- gsub("(\\d)([a-z])", "\\1 \\2", t, perl = TRUE)
  t <- gsub("(?<=s)x(?=\\d)", " x ", t, perl = TRUE)          # "sobresx5" -> "sobres x 5"
  t <- gsub("(sobres?|tabletas?|capsulas?|grageas?|sachets?|cajas?|frascos?)x(?=\\d)", "\\1 x ", t, perl = TRUE)
  t <- gsub("\\s+", " ", t)
  
  out <- vacio
  if (length(conc)) out$concentracion <- paste(gsub("\\s+", "", conc), collapse = ";")
  
  for (nm in names(PATRONES_PRES)) {
    r <- regmatches(t, regexec(PATRONES_PRES[[nm]], t, perl = TRUE))[[1]]
    if (length(r) == 0) next
    if (nm %in% c("a", "b", "c", "c2")) {          # paquete múltiple con medida
      n <- as.integer(r[2]); b <- .a_base(parsear_numero(r[3]), r[4])
      out$contenido <- b[[1]]; out$unidad <- b[[2]]; out$n_paquetes <- n
      out$contenido_total <- n * b[[1]]; out$unidad_norm <- b[[2]]
    } else if (nm %in% c("d", "h")) {              # una medida
      b <- .a_base(parsear_numero(r[2]), r[3])
      out$contenido <- b[[1]]; out$unidad <- b[[2]]; out$n_paquetes <- 1L
      out$contenido_total <- b[[1]]; out$unidad_norm <- b[[2]]
    } else {                                       # conteo de unidades (e, f, k, g)
      n <- as.numeric(r[2])
      out$contenido <- n; out$unidad <- "unidad"; out$n_paquetes <- 1L
      out$contenido_total <- n; out$unidad_norm <- "unidad"
    }
    out$patron <- nm
    break
  }
  out
}
  # ---- 3. Variante (sabor, modificador comercial, concentración) ---------------
# Listas semilla: se revisan y amplían con los n-gramas más frecuentes del corpus.
SABORES <- c("limonada rosada", "frutos rojos", "tutti frutti", "fresa", "uva", "coco", "manzana",
             "cereza", "menta", "naranja", "limon", "durazno", "maracuya", "kiwi", "mora", "mango",
             "lulo", "guanabana", "vainilla", "chocolate", "pina", "cola", "banano", "melocoton")
MODIFICADORES <- c("triple accion", "doble accion", "forte", "plus", "max", "active", "junior",
                   "pediatrico", "infantil", "original", "compuesto", "dos", "sensitive", "ultra",
                   "sin azucar", "con zinc", "zinc", "masticable", "efervescente")

extraer_variante <- function(x, conc = NA_character_) {
  t <- paste0(" ", normalizar_texto(x), " ")
  hallar <- function(vocab) {
    v <- vocab[vapply(vocab, function(w) grepl(paste0(" ", w, " "), t, fixed = TRUE), logical(1))]
    sort(v)
  }
  partes <- c(hallar(SABORES), hallar(MODIFICADORES), if (!is.na(conc)) conc)
  if (length(partes)) paste(partes, collapse = "|") else NA_character_
}

# ---- 4. Marcas: unificación con Levenshtein y gazetteer ---------------------

# Distancia de Levenshtein normalizada (0 = igual, 1 = totalmente distinta)
dist_lev_norm <- function(a, b) {
  d <- drop(adist(a, b)); d / pmax(nchar(a), nchar(b), 1)
}

# Une variantes de escritura de una misma marca ("L'Oréal", "LOREAL", "loreal paris").
# Agrupa de forma voraz por frecuencia con umbral de distancia normalizada.
unificar_marcas <- function(marcas, umbral = 0.2) {
  m <- trimws(as.character(marcas)); m[m == ""] <- NA
  norm <- normalizar_texto(m)
  tab  <- sort(table(norm[!is.na(norm) & nzchar(norm)]), decreasing = TRUE)
  canon <- character(0); mapa <- setNames(character(0), character(0))
  for (u in names(tab)) {
    if (length(canon)) {
      d <- adist(u, canon)[1, ] / pmax(nchar(u), nchar(canon))
      # una marca contenida en otra ("loreal" en "loreal paris") también se une
      cont <- vapply(canon, function(cn) grepl(paste0("\\b", cn, "\\b"), u) || grepl(paste0("\\b", u, "\\b"), cn), logical(1))
      j <- which(d <= umbral | cont)
      if (length(j)) { mapa[u] <- canon[j[1]]; next }
    }
    canon <- c(canon, u); mapa[u] <- u
  }
  tibble(original = m, norm = norm, marca_canon = unname(mapa[norm]))
}

# Primeras palabras de los nombres que son demasiado genéricas para ser marca.
# Revisar a mano con top_primeros_tokens() y ampliar.
GENERICAS <- c("suero", "sales", "suspension", "solucion", "polvo", "capsulas", "tabletas", "tableta",
               "probiotico", "probioticos", "hidroxido", "enema", "sobre", "sobres", "bebida", "jarabe",
               "gel", "crema", "caja", "frasco", "oral", "sal", "agua", "leche", "hioscina", "aluminio")

top_primeros_tokens <- function(nombres, n = 60) {
  p <- vapply(strsplit(normalizar_texto(nombres), " "), function(z) if (length(z)) z[1] else NA_character_, "")
  head(sort(table(p), decreasing = TRUE), n)
}

# Gazetteer = marcas del campo del sitio (unificadas) + primeras palabras frecuentes de los nombres
construir_gazetteer <- function(nombres, marcas, min_freq = 2, extra_genericas = character()) {
  um <- unificar_marcas(marcas)
  p  <- top_primeros_tokens(nombres, n = Inf)
  prod <- setdiff(names(p)[p >= min_freq & nchar(names(p)) >= 4], c(GENERICAS, extra_genericas))
  entradas <- unique(c(um$marca_canon[!is.na(um$marca_canon)], prod))
  entradas <- entradas[nzchar(entradas)]
  list(entradas = entradas[order(-nchar(entradas))], mapa_laboratorio = um)
}

# Marca del producto = entrada del gazetteer que aparece primero en el nombre
# (a igual posición, la más larga). Si no hay, NA (se usa el laboratorio).
extraer_marca <- function(nombre, gaz) {
  t <- paste0(" ", normalizar_texto(nombre), " ")
  mejor <- NA_character_; pos_m <- Inf
  for (e in gaz$entradas) {
    p <- regexpr(paste0(" ", e, " "), t, fixed = TRUE)
    if (p > 0 && p < pos_m) { mejor <- e; pos_m <- p }
  }
  mejor
}

# ---- 5. Extracción completa sobre el corpus ---------------------------------

extraer_atributos <- function(corpus, gaz) {
  pres <- lapply(corpus$nombre_original, extraer_presentacion)
  lab  <- unificar_marcas(corpus$marca)$marca_canon
  tibble(
    comercio = corpus$comercio, sku = corpus$sku,
    texto_norm   = normalizar_texto(corpus$nombre_original),
    marca_producto = vapply(corpus$nombre_original, extraer_marca, "", gaz = gaz, USE.NAMES = FALSE),
    laboratorio  = lab,
    contenido       = vapply(pres, `[[`, 0,  "contenido"),
    unidad          = vapply(pres, `[[`, "", "unidad"),
    n_paquetes      = vapply(pres, `[[`, 0L, "n_paquetes"),
    contenido_total = vapply(pres, `[[`, 0,  "contenido_total"),
    unidad_norm     = vapply(pres, `[[`, "", "unidad_norm"),
    concentracion   = vapply(pres, `[[`, "", "concentracion"),
    patron          = vapply(pres, `[[`, "", "patron")
  ) |>
    mutate(marca_clave = coalesce(marca_producto, laboratorio),
           variante = mapply(extraer_variante, corpus$nombre_original, concentracion, USE.NAMES = FALSE))
}

aplicar_campos_colsubsidio <- function(at, con) {
  ex <- DBI::dbGetQuery(con, "SELECT sku, unidades, unidad_norm AS un_ex, presentacion FROM campos_extra_colsubsidio")
  at |>
    left_join(ex, by = "sku") |>
    mutate(
      es_cs     = comercio == "Colsubsidio" & !is.na(unidades),
      n_blister = suppressWarnings(as.numeric(sub("(?i)^\\s*blister\\s*x\\s*(\\d+)\\s*(un|tab)\\b.*$", "\\1",
                                                  presentacion, perl = TRUE))),
      patron          = ifelse(es_cs, ifelse(!is.na(n_blister), "colsubsidio_blister", "colsubsidio_unidades"), patron),
      contenido_total = ifelse(es_cs, ifelse(!is.na(n_blister), n_blister, unidades), contenido_total),
      unidad_norm     = ifelse(es_cs, un_ex, unidad_norm),
      n_paquetes      = ifelse(es_cs & is.na(n_paquetes), 1L, n_paquetes)
    ) |>
    select(-unidades, -un_ex, -presentacion, -n_blister, -es_cs)
}
# ---- 6. Esquema de las tablas nuevas (no toca las del Taller 2) --------------
migrar_esquema_t4 <- function(con) {
  DBI::dbExecute(con, "CREATE TABLE IF NOT EXISTS atributos_texto (
    comercio TEXT NOT NULL, sku TEXT NOT NULL,
    texto_norm TEXT, marca_producto TEXT, laboratorio TEXT, marca_clave TEXT,
    contenido REAL, unidad TEXT, n_paquetes INTEGER,
    contenido_total REAL, unidad_norm TEXT CHECK (unidad_norm IN ('mL','g','unidad') OR unidad_norm IS NULL),
    concentracion TEXT, variante TEXT, patron TEXT,
    PRIMARY KEY (comercio, sku))")
  DBI::dbExecute(con, "CREATE TABLE IF NOT EXISTS emparejamientos_auto (
    comercio_a TEXT NOT NULL, sku_a TEXT NOT NULL,
    comercio_b TEXT NOT NULL, sku_b TEXT NOT NULL,
    puntaje REAL NOT NULL, metodo TEXT NOT NULL,
    estado TEXT NOT NULL DEFAULT 'propuesta' CHECK (estado IN ('propuesta','validada','rechazada')),
    PRIMARY KEY (comercio_a, sku_a, comercio_b, sku_b, metodo))")
  invisible(TRUE)
}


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


texto_documento <- function(at) {
  num <- ifelse(is.na(at$contenido_total), NA_character_,
                format(at$contenido_total, scientific = FALSE, trim = TRUE, drop0trailing = TRUE))
  uni <- unname(c(mL = "ml", g = "g", unidad = "unidad")[at$unidad_norm])
  ya  <- mapply(function(n, t) !is.na(n) && grepl(paste0("(^| )", gsub("\\.", "\\\\.", n), "( |$)"), t),
                num, at$texto_norm, USE.NAMES = FALSE)
  extra <- ifelse(!is.na(num) & !ya, paste(num, uni), "")
  trimws(paste(at$texto_norm, extra))
}


extraer_pum_texto <- function(desc) {
  m <- regmatches(desc, regexec("PUM:\\s*([A-Za-zÁÉÍÓÚáéíóúñ]+)\\s+a\\s+\\$\\s*([0-9.,]+)", desc))
  tibble(pum_unidad = vapply(m, function(z) if (length(z)) tolower(z[2]) else NA_character_, ""),
         pum_valor  = vapply(m, function(z) if (length(z))
           as.numeric(gsub(",", ".", gsub("\\.", "", z[3]))) else NA_real_, 0))
}

completar_con_pum <- function(at, full) {
  p <- full |> filter(comercio == "Cruz Verde") |>
    transmute(comercio, sku,
              precio = ifelse(promocion == 1 & !is.na(precio_antes), precio_antes, precio),
              extraer_pum_texto(descripcion_original))
  at |> left_join(p, by = c("comercio", "sku")) |>
    mutate(usar = comercio == "Cruz Verde" & is.na(contenido_total) & !is.na(pum_valor) & pum_valor > 0,
           un_pum = case_when(pum_unidad == "gramo" ~ "g", pum_unidad == "mililitro" ~ "mL", TRUE ~ "unidad"),
           est    = ifelse(un_pum == "unidad", round(precio / pum_valor), round(precio / pum_valor, 1)),
           contenido_total = ifelse(usar, est, contenido_total),
           unidad_norm     = ifelse(usar, un_pum, unidad_norm),
           n_paquetes      = ifelse(usar & is.na(n_paquetes), 1L, n_paquetes),
           patron          = ifelse(usar, "pum_texto", patron)) |>
    select(-precio, -pum_unidad, -pum_valor, -usar, -un_pum, -est)
}
construir_objetos <- function(db = "comparador_precios.sqlite", dir = "objetos") {
  con <- DBI::dbConnect(RSQLite::SQLite(), db); on.exit(DBI::dbDisconnect(con))
  migrar_esquema_t4(con)
  full <- as_tibble(DBI::dbGetQuery(con,
                                    "SELECT comercio, sku, nombre_original, marca, url, comparable, precio, precio_antes,
            promocion, descripcion_original FROM v_ultimo_precio"))
  gaz <- construir_gazetteer(full$nombre_original, full$marca)
  at  <- extraer_atributos(full, gaz)
  if (DBI::dbExistsTable(con, "campos_extra_colsubsidio")) at <- aplicar_campos_colsubsidio(at, con)
  at  <- completar_con_pum(at, full)
  gaz <- construir_gazetteer(full$nombre_original, full$marca)
  if (DBI::dbExistsTable(con, "campos_extra_colsubsidio")) at <- aplicar_campos_colsubsidio(at, con)
  
  cols <- c("comercio", "sku", "texto_norm", "marca_producto", "laboratorio", "marca_clave",
            "contenido", "unidad", "n_paquetes", "contenido_total", "unidad_norm",
            "concentracion", "variante", "patron")
  DBI::dbExecute(con, "DELETE FROM atributos_texto")
  DBI::dbWriteTable(con, "atributos_texto", as.data.frame(at[, cols]), append = TRUE)
  idx <- construir_indice(tokenizar(texto_documento(at)), ids = paste(at$comercio, at$sku, sep = "|"))
  dir.create(dir, showWarnings = FALSE)
  saveRDS(idx, file.path(dir, "indice_texto.rds"))
  saveRDS(gaz, file.path(dir, "gazetteer.rds"))
  message("Objetos guardados en ", dir, "/. ", nrow(at), " anuncios, vocabulario de ", length(idx$vocab), " términos.")
  invisible(idx)
  
}



# =============================================================================
# texto.R — PARTE 3 (pegar al final de texto.R)
# Emparejamiento automático entre comercios: similitud textual + reglas de
# atributos. NO usa EAN, INVIMA, SKU ni la tabla correspondencia como entrada;
# correspondencia solo se lee en pares_referencia() para EVALUAR.
# =============================================================================

# Modificadores que cambian el producto. Los descriptivos ("con zinc",
# "masticable", "efervescente") se ignoran porque los comercios los omiten a veces.
CLAVES_VARIANTE <- c("forte", "plus", "max", "active", "junior", "pediatrico", "infantil",
                     "ultra", "dos", "compuesto", "sensitive", "original",
                     "triple accion", "doble accion")

igual_no_na <- function(x, y) !is.na(x) & !is.na(y) & x == y

partes_variante <- function(v) {
  if (is.na(v) || !nzchar(v)) character(0) else strsplit(v, "|", fixed = TRUE)[[1]]
}

# Mismo sabor y mismos modificadores clave (como conjuntos)
variante_compatible <- function(va, vb) {
  pa <- partes_variante(va); pb <- partes_variante(vb)
  sa <- sort(intersect(pa, SABORES)); sb <- sort(intersect(pb, SABORES))
  ka <- sort(intersect(pa, CLAVES_VARIANTE)); kb <- sort(intersect(pb, CLAVES_VARIANTE))
  sabor_ok <- length(sa) == 0 || length(sb) == 0 || identical(sa, sb)
  identical(ka, kb) && sabor_ok
}

clave_par <- function(id_a, id_b) ifelse(id_a < id_b, paste(id_a, id_b, sep = "||"), paste(id_b, id_a, sep = "||"))

# Todos los pares entre comercios distintos con similitud >= sim_min, con las
# reglas calculadas por separado (así se puede evaluar con y sin reglas).
generar_candidatos <- function(at, idx, sim_min = 0.2, tol = 0.001, tol_pum = 0.05) {
  ids <- paste(at$comercio, at$sku, sep = "|")
  stopifnot(all(ids %in% idx$ids))
  X <- idx$X_tfidf[match(ids, idx$ids), , drop = FALSE]
  S <- as.matrix(X %*% Matrix::t(X))
  w <- which(S >= sim_min & upper.tri(S), arr.ind = TRUE)
  i <- w[, 1]; j <- w[, 2]
  k <- at$comercio[i] != at$comercio[j]; i <- i[k]; j <- j[k]
  
  ma <- at$marca_producto[i]; mb <- at$marca_producto[j]
  marca_ok <- ifelse(!is.na(ma) & !is.na(mb), ma == mb,
                     ifelse(is.na(ma) & is.na(mb), igual_no_na(at$laboratorio[i], at$laboratorio[j]), FALSE))
  
  tolv <- ifelse((at$patron[i] %in% "pum_texto") | (at$patron[j] %in% "pum_texto"), tol_pum, tol)
  ca <- at$contenido_total[i]; cb <- at$contenido_total[j]
  contenido_ok <- igual_no_na(at$unidad_norm[i], at$unidad_norm[j]) & !is.na(ca) & !is.na(cb) &
    abs(ca - cb) <= tolv * pmax(ca, cb)
  
  paquetes_ok <- igual_no_na(at$n_paquetes[i], at$n_paquetes[j])
  variante_ok <- vapply(seq_along(i), function(n) variante_compatible(at$variante[i[n]], at$variante[j[n]]), logical(1))
  
  tibble(id_a = ids[i], id_b = ids[j],
         comercio_a = at$comercio[i], sku_a = at$sku[i],
         comercio_b = at$comercio[j], sku_b = at$sku[j],
         puntaje = S[cbind(i, j)],
         marca_ok, contenido_ok, paquetes_ok, variante_ok,
         reglas_ok = marca_ok & contenido_ok & paquetes_ok & variante_ok,
         key = clave_par(ids[i], ids[j]))
}

# Para cada anuncio y comercio destino conserva el mejor candidato; con mutuo = TRUE
# exige que cada uno sea el mejor del otro (empareja 1 a 1).
seleccionar_mejores <- function(p, mutuo = TRUE) {
  if (nrow(p) == 0) return(p)
  l <- bind_rows(
    p |> transmute(origen = id_a, com_dest = comercio_b, puntaje, key),
    p |> transmute(origen = id_b, com_dest = comercio_a, puntaje, key))
  mejor <- l |> group_by(origen, com_dest) |> slice_max(puntaje, n = 1, with_ties = FALSE) |> ungroup()
  keys <- if (mutuo) mejor |> count(key) |> filter(n == 2) |> pull(key) else unique(mejor$key)
  p |> filter(key %in% keys)
}

# Propone los emparejamientos para toda la categoría
emparejar_todo <- function(at, idx, umbral = 0.5, mutuo = TRUE, cand = NULL) {
  if (is.null(cand)) cand <- generar_candidatos(at, idx)
  cand |> filter(puntaje >= umbral, reglas_ok) |> seleccionar_mejores(mutuo)
}

# ---- Evaluación (SOLO aquí se usa correspondencia) ---------------------------
pares_referencia <- function(con) {
  corr <- as_tibble(DBI::dbGetQuery(con, "SELECT id_producto, comercio, sku FROM correspondencia")) |>
    mutate(id = paste(comercio, sku, sep = "|"))
  inner_join(corr, corr, by = "id_producto", suffix = c("_a", "_b"), relationship = "many-to-many") |>
    filter(comercio_a < comercio_b) |>
    transmute(id_producto, id_a = id_a, id_b = id_b, key = clave_par(id_a, id_b))
}

# Universo de evaluación: pares con al menos un anuncio comparable. Los pares que
# unen un comparable con un anuncio no comparable cuentan como falsos positivos
# (son candidatos a revisión manual: pueden ser aciertos que la referencia no tiene).
evaluar_umbrales <- function(cand, ref, umbrales = seq(0.3, 0.9, by = 0.1), usar_reglas = TRUE, mutuo = TRUE) {
  ids_comp <- unique(c(ref$id_a, ref$id_b))
  bind_rows(lapply(umbrales, function(u) {
    sel <- cand |> filter(puntaje >= u)
    if (usar_reglas) sel <- sel |> filter(reglas_ok)
    sel <- seleccionar_mejores(sel, mutuo)
    sel <- sel |> filter(id_a %in% ids_comp | id_b %in% ids_comp)
    tp <- sum(sel$key %in% ref$key)
    prec <- if (nrow(sel)) tp / nrow(sel) else NA_real_
    rec  <- tp / nrow(ref)
    tibble(umbral = u, reglas = usar_reglas, propuestos = nrow(sel), aciertos = tp,
           precision = prec, recall = rec,
           f1 = if (!is.na(prec) && (prec + rec) > 0) 2 * prec * rec / (prec + rec) else NA_real_)
  }))
}

# ---- Persistencia ------------------------------------------------------------
# No pisa los estados 'validada' / 'rechazada' puestos a mano.
guardar_emparejamientos <- function(con, pares, metodo) {
  DBI::dbExecute(con, "DELETE FROM emparejamientos_auto WHERE metodo = ? AND estado = 'propuesta'",
                 params = list(metodo))
  if (nrow(pares) == 0) return(invisible(0L))
  DBI::dbExecute(con,
                 "INSERT OR IGNORE INTO emparejamientos_auto (comercio_a, sku_a, comercio_b, sku_b, puntaje, metodo, estado)
     VALUES (?, ?, ?, ?, ?, ?, 'propuesta')",
                 params = list(pares$comercio_a, pares$sku_a, pares$comercio_b, pares$sku_b,
                               pares$puntaje, rep(metodo, nrow(pares))))
  invisible(nrow(pares))
}

componentes <- function(pares) {
  ids <- unique(c(pares$id_a, pares$id_b)); g <- setNames(seq_along(ids), ids)
  repeat {
    g0 <- g
    for (k in seq_len(nrow(pares))) {
      m <- min(g[pares$id_a[k]], g[pares$id_b[k]])
      g[pares$id_a[k]] <- m; g[pares$id_b[k]] <- m
    }
    if (identical(g, g0)) break
  }
  tibble(id = ids, grupo = unname(g))
}

cobertura_productos <- function(pares, ids_comparables = character(0)) {
  coms <- bind_rows(pares |> transmute(id = id_a, comercio = comercio_a),
                    pares |> transmute(id = id_b, comercio = comercio_b)) |> distinct()
  coms |> inner_join(componentes(pares), by = "id") |>
    group_by(grupo) |>
    summarise(n_comercios = n_distinct(comercio), n_anuncios = n(),
              es_comparable = any(id %in% ids_comparables), .groups = "drop")
}

