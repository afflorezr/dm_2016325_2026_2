# =============================================================================
# texto.R - Procesamiento de texto del Taller 4 (clases 22 y 23)
#
# Funciones puras: no leen ni escriben la base. Las usan la aplicación (app.R, db.R),
# el script de reconstrucción (reconstruir_objetos.R), el documento (taller_4.Rmd) y las
# pruebas (tests/). Así la aplicación y el documento usan exactamente el mismo código.
#
# Secciones:
#   1. Limpieza de HTML y normalización del texto
#   2. Tokenización y palabras vacías
#   3. Atributos con reglas: presentación (contenido, unidad, número de unidades) y variante
#   4. Gazetteer de marcas (distancia de Levenshtein para unificar escrituras)
#   5. Corrección ortográfica de la consulta (distancia de edición)
#   6. Representaciones vectoriales: BoW, TF-IDF, BM25, n-gramas de caracteres y LSA
#   7. Ranking de recuperación
#   8. Emparejamiento de anuncios entre comercios
#   9. Temas (K-means sobre LSA), métricas de evaluación
#
# Dependencias: stringi y Matrix (ambas en renv.lock). Nada más.
# =============================================================================

suppressPackageStartupMessages({
  library(stringi)
  library(Matrix)
})
if (!grepl("utf-?8", Sys.getlocale("LC_CTYPE"), ignore.case = TRUE))
  suppressWarnings(Sys.setlocale("LC_CTYPE", "C.UTF-8"))

# ---- 1. Limpieza de HTML y normalización del texto ----------------------------------

# Quita etiquetas HTML y decodifica las entidades más frecuentes. Las etiquetas de bloque
# (<br>, <p>, <div>, ...) se reemplazan por un espacio para no pegar palabras.
quitar_html <- function(x) {
  x <- as.character(x)
  x[is.na(x)] <- ""
  x <- stri_replace_all_regex(x, "<(br|/p|/div|/li|/h[1-6]|/tr|/td|/ul|/ol)\\b[^>]*>", " ",
                              case_insensitive = TRUE)
  x <- stri_replace_all_regex(x, "<[^>]*>", " ")
  x <- stri_replace_all_fixed(x, c("&nbsp;", "&#160;", "\u00a0"), " ", vectorize_all = FALSE)
  x <- stri_replace_all_fixed(x, c("&amp;", "&quot;", "&#34;", "&#39;", "&apos;", "&#x27;"),
                              c("&", "\"", "\"", "'", "'", "'"), vectorize_all = FALSE)
  x <- stri_replace_all_fixed(x, c("&lt;", "&gt;"), " ", vectorize_all = FALSE)
  x <- stri_replace_all_regex(x, "&#?[A-Za-z0-9]+;", " ")        # otras entidades: espacio
  stri_replace_all_regex(x, "\\s+", " ")
}

# Texto normalizado para comparar: HTML fuera, minúsculas, sin tildes ni diéresis (ñ -> n),
# comillas y guiones unificados, emojis fuera, miles con punto quitados (1.000 -> 1000) y
# decimal con coma convertido en punto (1,5 -> 1.5). Los números y las unidades se conservan.
# El texto original de la base NO se modifica: esta función devuelve una copia.
normalizar_texto <- function(x) {
  x <- quitar_html(x)
  x <- stri_trans_nfkc(x)
  x <- stri_trans_tolower(x)
  x <- stri_trans_general(x, "NFD; [:Nonspacing Mark:] Remove; NFC")
  x <- stri_replace_all_fixed(x, "\u00b0", " ")                 # grado: N\u00b0 0 -> N 0
  x <- stri_replace_all_regex(x, "[\u2018\u2019\u00b4`]", "'")
  x <- stri_replace_all_regex(x, "[\u201c\u201d]", "\"")
  x <- stri_replace_all_regex(x, "[\u2013\u2014]", "-")
  x <- stri_replace_all_regex(x, "[\\p{Extended_Pictographic}\\x{fe0f}\\x{200d}]", " ")
  x <- stri_replace_all_regex(x, "(?<=\\d)\\.(?=\\d{3}(?!\\d))", "")   # 1.000 -> 1000
  x <- stri_replace_all_regex(x, "(?<=\\d),(?=\\d)", ".")              # 1,5 -> 1.5
  x <- stri_replace_all_regex(x, "\\s+", " ")
  stri_trim_both(x)
}

# Marca si un texto parece HTML o contiene emojis (se reporta en el corpus)
tiene_html <- function(x) {
  x <- as.character(x); x[is.na(x)] <- ""
  stri_detect_regex(x, "<[A-Za-z/][^>]*>")
}
tiene_emoji <- function(x) {
  x <- as.character(x); x[is.na(x)] <- ""
  stri_detect_regex(x, "[\\p{Extended_Pictographic}]")
}

# ---- 2. Tokenización y palabras vacías ---------------------------------------------------

# Palabras vacías revisadas a mano. NO se quitan "con", "sin", "para", "no", "mas", "contra",
# "sobre" ni "x": cambian el producto ("sin fragancia" no es "con fragancia"; "para bebé";
# "no comedogénico"; "más volumen") o indican la presentación ("x 3").
STOPWORDS_ES <- c("a", "al", "de", "del", "el", "la", "las", "lo", "los", "un", "una", "unas", "unos",
                  "y", "e", "o", "u", "en", "es", "se", "su", "sus", "que", "por", "le", "ya", "como",
                  "este", "esta", "estos", "estas", "ese", "esa", "eso", "muy", "tambien", "son", "ser", "hay")

# Lista corta de palabras frecuentes en inglés (heurística para marcar textos en otro idioma)
PALABRAS_INGLES <- c("the", "and", "with", "for", "your", "you", "skin", "is", "are", "of", "to", "our")

# Tokens: letras (incluye otros alfabetos) y números con decimal opcional. Así "400ml" da
# "400" y "ml", y "1.5 l" da "1.5" y "l".
tokenizar <- function(x, quitar_stopwords = TRUE) {
  toks <- stri_extract_all_regex(normalizar_texto(x), "\\p{L}+|\\d+(?:\\.\\d+)?")
  lapply(toks, function(t) {
    t <- t[!is.na(t)]
    if (quitar_stopwords) t[!(t %in% STOPWORDS_ES)] else t
  })
}

# Idioma probable: "en" si aparecen al menos dos palabras frecuentes en inglés y son más del 5 %
idioma_probable <- function(x) {
  toks <- tokenizar(x, quitar_stopwords = FALSE)
  vapply(toks, function(t) {
    if (!length(t)) return(NA_character_)
    n_en <- sum(t %in% PALABRAS_INGLES)
    if (n_en >= 2 && n_en / length(t) > 0.05) "en" else "es"
  }, character(1))
}

# ---- 3. Atributos con reglas --------------------------------------------------------------
# Reglas aplicadas en orden de prioridad sobre el texto normalizado:
#   1. pack con masa o volumen: "pack x 3 de 200 g", "2 unidades de 400 g"  -> n = 3 (o 2), total = n x 200 g
#   2. masa o volumen: "Frasco x 30 ml", "(15 gr)" -> total = 30 mL (o 15 g); si hay "pack x2" sin unidad, n = 2
#   3. unidades declaradas con x: "x 6 unidades", "caja x 30 tabletas", "x3und" -> total = n unidades
#   4. unidades sin x: "6 unidades"
# Los números decimales se leen con punto (ya normalizados). Las unidades se llevan a mL, g o unidad.

UNIDAD_MASA <- "mililitros|mililitro|ml|litros|litro|lt|l|gramos|gramo|grs|gr|g|kilos|kilo|kg"
UNIDAD_CONTEO <- "unidades|unidad|und|u|tabletas|tableta|tab|capsulas|capsula|piezas|pieza|pzas|pza|pcs"

P_PACK_MASA_A <- paste0("\\b(\\d+)\\s*(?:unidades|unidad|und|u|piezas|pzas|paquetes|paquete)\\s*de\\s*(\\d+(?:\\.\\d+)?)\\s*(", UNIDAD_MASA, ")\\b")
P_PACK_MASA_B <- paste0("\\b(?:pack|paquete|caja|kit|set|combo|x)\\s*x?\\s*(\\d+)\\s*de\\s*(\\d+(?:\\.\\d+)?)\\s*(", UNIDAD_MASA, ")\\b")
P_MASA        <- paste0("\\b(\\d+(?:\\.\\d+)?)\\s*(", UNIDAD_MASA, ")\\b")
P_CONTEO_X    <- paste0("\\bx\\s*(\\d+)\\s*(", UNIDAD_CONTEO, ")\\b")
P_CONTEO      <- paste0("\\b(\\d+)\\s*(", UNIDAD_CONTEO, ")\\b")

# Factor para llevar la unidad declarada a la unidad normalizada (mL o g)
factor_masa <- function(u) ifelse(u %in% c("l", "lt", "litro", "litros", "kg", "kilo", "kilos"), 1000, 1)
unidad_masa <- function(u) ifelse(u %in% c("ml", "mililitro", "mililitros", "l", "lt", "litro", "litros"), "mL", "g")

# Presentación de cada anuncio. Devuelve un data.frame alineado con x:
#   contenido_unitario (mL, g o 1 unidad por pieza), unidad (mL, g, unidad),
#   n_unidades (piezas del pack; 1 si no hay pack), contenido_total, patron (regla aplicada)
atributos_presentacion <- function(x) {
  s <- normalizar_texto(x)
  n <- length(s)
  pa <- stri_match_first_regex(s, P_PACK_MASA_A)
  pb <- stri_match_first_regex(s, P_PACK_MASA_B)
  ma <- stri_match_first_regex(s, P_MASA)
  # "x N" en cualquier posición cuando el nombre declara pack, kit, set, combo o paquete
  px <- stri_match_first_regex(s, "\\bx\\s*(\\d+)\\b")
  px[!stri_detect_regex(s, "\\b(pack|kit|set|combo|paquete)\\b"), ] <- NA_character_
  cx <- stri_match_first_regex(s, P_CONTEO_X)
  cc <- stri_match_first_regex(s, P_CONTEO)

  tiene_a <- !is.na(pa[, 1]); tiene_b <- !is.na(pb[, 1]) & !tiene_a
  tiene_pack_masa <- tiene_a | tiene_b
  pk_n <- ifelse(tiene_a, as.numeric(pa[, 2]), as.numeric(pb[, 2]))
  pk_m <- ifelse(tiene_a, as.numeric(pa[, 3]), as.numeric(pb[, 3]))
  pk_u <- ifelse(tiene_a, pa[, 4], pb[, 4])
  masa_v <- as.numeric(ma[, 2]); masa_u <- ma[, 3]
  pack_sin_u <- as.numeric(px[, 2])
  cx_n <- as.numeric(cx[, 2]); cc_n <- as.numeric(cc[, 2])

  n_und <- rep(NA_real_, n); cu <- rep(NA_real_, n)
  unidad <- rep(NA_character_, n); patron <- rep(NA_character_, n)

  i1 <- which(tiene_pack_masa)
  n_und[i1] <- pk_n[i1]; cu[i1] <- pk_m[i1] * factor_masa(pk_u[i1]); unidad[i1] <- unidad_masa(pk_u[i1])
  patron[i1] <- "pack_masa"

  i2 <- which(!tiene_pack_masa & !is.na(masa_v))
  mult <- ifelse(is.na(pack_sin_u[i2]), 1, pack_sin_u[i2])
  n_und[i2] <- mult; cu[i2] <- masa_v[i2] * factor_masa(masa_u[i2]); unidad[i2] <- unidad_masa(masa_u[i2])
  patron[i2] <- ifelse(is.na(pack_sin_u[i2]), "masa", "masa_con_pack")

  i3 <- which(is.na(patron) & !is.na(cx_n))
  n_und[i3] <- cx_n[i3]; cu[i3] <- 1; unidad[i3] <- "unidad"; patron[i3] <- "conteo_x"

  i4 <- which(is.na(patron) & !is.na(cc_n))
  n_und[i4] <- cc_n[i4]; cu[i4] <- 1; unidad[i4] <- "unidad"; patron[i4] <- "conteo"

  # 5. "pack x2" sin unidad (p. ej. "Pack Pestañina x2"): N piezas de un producto
  i5 <- which(is.na(patron) & !is.na(pack_sin_u))
  n_und[i5] <- pack_sin_u[i5]; cu[i5] <- 1; unidad[i5] <- "unidad"; patron[i5] <- "pack_x"

  data.frame(contenido_unitario = cu, unidad = unidad, n_unidades = n_und,
             contenido_total = n_und * cu, patron = patron, stringsAsFactors = FALSE)
}

# Variante: tono, código de tono (T01, TN120, N°0), o sabor/fragancia/talla/etapa.
# Devuelve NA si el texto no declara ninguna. No reconoce nombres de tono sueltos
# ("Negra", "Bare Bliss"): esas variantes quedan sin extraer y se documentan como límite.
extraer_variante <- function(x) {
  s <- normalizar_texto(x)
  unidades_no <- "ml|gr|grs|g|l|lt|x|und|unidad|unidades|tubo|frasco|caja|pack|de|con|para"
  v1 <- stri_match_first_regex(s, paste0(
    "\\b(?:tono|color|tonalidad)\\s+((?!(?:", unidades_no, ")\\b)[a-z0-9]+",
    "(?:\\s+(?!(?:", unidades_no, ")\\b)[a-z]+)?)"))[, 2]
  # Un tono que empieza con palabra vacía ("color y les", "tono que desafía") no es una variante
  primera <- sub(" .*$", "", v1)
  v1 <- ifelse(!is.na(primera) & primera %in% STOPWORDS_ES, NA_character_, v1)
  v2 <- stri_match_first_regex(s, "\\b(tn|t|no|n)\\s*(\\d{1,3})\\b")
  v2 <- ifelse(is.na(v2[, 1]), NA_character_, paste0(v2[, 2], v2[, 3]))
  v3 <- stri_match_first_regex(s, "\\b(sabor|fragancia|talla|etapa)\\s+([a-z0-9]+)\\b")
  v3 <- ifelse(is.na(v3[, 1]), NA_character_, paste0(v3[, 2], "_", v3[, 3]))
  v <- ifelse(!is.na(v1), gsub(" ", "_", v1, fixed = TRUE), NA_character_)
  v <- ifelse(is.na(v), v2, v)
  v <- ifelse(is.na(v), v3, v)
  normalizar_codigo_variante(v)
}

# Códigos de tono escritos de varias maneras en distintas tiendas: "tn120", "t120", "120" y
# "T120" son el mismo tono. Se quitan el prefijo de letras y los ceros a la izquierda.
normalizar_codigo_variante <- function(v) {
  v <- ifelse(is.na(v), NA_character_, tolower(v))
  v <- ifelse(grepl("^(tn|t|n|no)[0-9]+$", v), sub("^(tn|t|n|no)", "", v), v)
  v <- ifelse(grepl("^0+[1-9][0-9]*$", v), sub("^0+", "", v), v)
  v
}

# ---- 4. Gazetteer de marcas ----------------------------------------------------------------

# Clave de comparación de una marca: solo letras y números en minúsculas, sin tildes
clave_marca <- function(x) {
  stri_replace_all_regex(normalizar_texto(x), "[^a-z0-9]", "")
}

# Construye el gazetteer a partir de las marcas publicadas en el corpus.
#  - Se cuentan las claves (L'Oréal = LOREAL = loreal) y se quitan sufijos genéricos
#    ("paris", "cosmeticos"): "loreal paris" pasa a "loreal".
#  - Dos claves se unifican si la distancia de Levenshtein es <= tol * largo (mínimo 1) y la
#    clave tiene al menos 6 caracteres. Por debajo de 6 caracteres solo se unifican iguales.
#  - Solo entran marcas con al menos min_freq anuncios.
# Devuelve un vector con nombre: clave (de la forma original y de la base) -> marca canónica.
construir_gazetteer <- function(marcas, min_freq = 3L, tol = 0.15) {
  marcas <- marcas[!is.na(marcas) & nzchar(trimws(marcas))]
  clave <- clave_marca(trimws(marcas))
  base <- sub("(paris|cosmeticos|cosmetics)$", "", clave)
  base <- ifelse(nchar(base) >= 3, base, clave)
  fb <- tapply(rep(1L, length(base)), base, sum)
  fb <- sort(fb, decreasing = TRUE)
  fb <- fb[fb >= min_freq & nchar(names(fb)) >= 3]
  canon <- character(0); asign <- character(0)
  for (b in names(fb)) {
    hit <- NA_character_
    if (length(canon) && nchar(b) >= 6) {
      d <- adist(b, canon)[1, ]
      j <- which.min(d)
      if (d[j] <= max(1, floor(tol * nchar(canon[j])))) hit <- canon[j]
    }
    if (is.na(hit)) { canon <- c(canon, b); hit <- b }
    asign[b] <- hit
  }
  # Forma de mostrar: la escritura original más frecuente de cada marca canónica
  orig_por_base <- split(trimws(marcas), base)
  mostrar <- vapply(canon, function(cn) {
    bs <- names(asign)[asign == cn]
    o <- unlist(orig_por_base[bs], use.names = FALSE)
    names(sort(table(o), decreasing = TRUE))[1]
  }, character(1))
  claves <- unique(c(clave, base))
  claves <- claves[claves %in% names(asign) | claves %in% clave]
  mapa <- vapply(claves, function(k) {
    b <- sub("(paris|cosmeticos|cosmetics)$", "", k)
    b <- if (nchar(b) >= 3) b else k
    if (b %in% names(asign)) mostrar[[asign[[b]]]] else NA_character_
  }, character(1))
  mapa <- mapa[!is.na(mapa)]
  setNames(as.character(mapa), names(mapa))
}

# Marca de un texto: la ventana de 3, 2 o 1 palabras (sin espacios) que coincide con una clave
# del gazetteer. Gana la ventana más larga. Devuelve NA si no hay coincidencia.
marca_desde_texto <- function(x, gaz) {
  toks <- stri_extract_all_regex(normalizar_texto(x), "\\p{L}+|\\d+")
  vapply(toks, function(t) {
    t <- t[!is.na(t)]
    if (!length(t) || !length(gaz)) return(NA_character_)
    for (w in 3:1) {
      if (length(t) < w) next
      ventanas <- vapply(seq_len(length(t) - w + 1), function(j) paste(t[j:(j + w - 1)], collapse = ""), "")
      h <- which(ventanas %in% names(gaz))
      if (length(h)) return(unname(gaz[[ventanas[h[1]]]]))
    }
    NA_character_
  }, character(1), USE.NAMES = FALSE)
}

# Marca final: primero el nombre del anuncio; si no aparece, la marca publicada por el sitio
# (también pasada por el gazetteer). Devuelve list(marca, fuente).
extraer_marca <- function(nombre, marca_publicada, gaz) {
  m <- marca_desde_texto(nombre, gaz)
  fuente <- ifelse(is.na(m), NA_character_, "nombre")
  alt <- ifelse(is.na(marca_publicada), NA_character_,
                unname(gaz[clave_marca(marca_publicada)]))
  pendientes <- is.na(m) & !is.na(alt)
  m[pendientes] <- alt[pendientes]; fuente[pendientes] <- "marca publicada"
  list(marca = m, fuente = fuente)
}

# ---- 5. Corrección ortográfica de la consulta -----------------------------------------------
# Solo se corrige una palabra si: tiene al menos 4 letras, no tiene dígitos, no está en el
# vocabulario del corpus, no es marca del gazetteer ni palabra vacía, y existe una palabra del
# corpus con al menos min_df anuncios a distancia de edición <= 1 (4 a 6 letras) o <= 2 (7 o más).
# Entre los candidatos gana la de menor distancia y, en empate, la más frecuente.
# Bigramas del corpus: cuántos anuncios contienen cada par de palabras consecutivas
# (con palabras vacías ya quitadas). Sirven para desempatar correcciones por contexto.
bigramas_corpus <- function(lista_tokens, min_docs = 2L) {
  b <- lapply(lista_tokens, function(t) {
    if (length(t) > 1) unique(paste(t[-length(t)], t[-1])) else character(0)
  })
  tab <- table(unlist(b, use.names = FALSE))
  tab <- tab[tab >= min_docs]
  setNames(as.integer(tab), names(tab))
}

# Corrige la ortografía de una consulta con la distancia de Levenshtein y el vocabulario del corpus.
# Reglas:
#  - Solo se tocan palabras de al menos 4 letras, sin dígitos, que no son marca del gazetteer.
#  - Una palabra válida y frecuente (más de df_rara anuncios) nunca se corrige.
#  - Una palabra ausente del vocabulario (o muy rara, de df_rara anuncios o menos) se corrige
#    solo si hay una palabra a distancia 1 (4 a 6 letras) o 2 (7 letras o más) con al menos
#    min_df anuncios (ausente) o razon_rara veces más anuncios (rara).
#  - Entre los candidatos de menor distancia gana el que forma bigramas del corpus con las
#    palabras vecinas de la consulta ("protector solar" frente a "protector solo"); en empate,
#    el más frecuente.
corregir_consulta <- function(consulta, vocab, df, protegidas = character(0), min_df = 3L,
                              df_rara = 30L, razon_rara = 20L, bigramas = NULL) {
  tk_all <- tokenizar(consulta, quitar_stopwords = FALSE)[[1]]
  pos_ns <- which(!(tk_all %in% STOPWORDS_ES))     # posiciones de las palabras de contenido
  tk <- tk_all[pos_ns]
  salida <- tk_all                                 # el texto mostrado conserva las palabras vacías
  cambios <- data.frame(original = character(0), corregido = character(0), stringsAsFactors = FALSE)
  sug <- vocab[df >= min_df]; sug_df <- df[df >= min_df]
  for (k in seq_along(tk)) {
    t <- tk[k]
    if (nchar(t) < 4 || grepl("[0-9]", t) || t %in% protegidas) next
    df_t <- if (t %in% vocab) df[match(t, vocab)] else 0L
    if (df_t > df_rara) next
    d_max <- if (nchar(t) <= 6) 1 else 2
    dist <- adist(t, sug)[1, ]
    ok <- which(dist <= d_max & dist > 0 & sug_df >= (if (df_t == 0) min_df else razon_rara * df_t))
    if (!length(ok)) next
    ok <- ok[dist[ok] == min(dist[ok])]
    ctx <- rep(0, length(ok))
    if (!is.null(bigramas)) {
      if (k > 1) ctx <- ctx + bigram_count(bigramas, paste(tk[k - 1], sug[ok]))
      if (k < length(tk)) ctx <- ctx + bigram_count(bigramas, paste(sug[ok], tk[k + 1]))
    }
    mejor <- ok[order(-ctx, -sug_df[ok])][1]
    salida[pos_ns[k]] <- sug[mejor]
    cambios <- rbind(cambios, data.frame(original = t, corregido = sug[mejor], stringsAsFactors = FALSE))
  }
  list(texto = paste(salida, collapse = " "), tokens = salida, cambios = cambios)
}

# Conteo de bigramas (0 si no existe), vectorizado
bigram_count <- function(bigramas, claves) {
  v <- as.numeric(bigramas[claves])
  v[is.na(v)] <- 0
  v
}

# Categoría de cada anuncio según el comercio: el nivel más específico de la primera ruta de
# categoria_origen ("/Belleza/Maquillaje y cosméticos/Labios/Labiales y lápices/ || ..." -> "Labiales y lápices";
# "Rostro" -> "Rostro"). Sirve para comparar los temas con la clasificación de cada comercio.
categoria_comercio <- function(categoria_origen) {
  primera <- vapply(strsplit(as.character(categoria_origen), " || ", fixed = TRUE),
                    function(z) if (length(z)) z[1] else NA_character_, character(1))
  vapply(strsplit(primera, "/", fixed = TRUE), function(z) {
    z <- trimws(z[nzchar(trimws(z))])
    if (length(z)) z[length(z)] else NA_character_
  }, character(1))
}

# ---- 6. Representaciones vectoriales --------------------------------------------------------

# Vocabulario: términos que aparecen en al menos min_df documentos (filtro por frecuencia)
vocabulario <- function(lista_tokens, min_df = 2L) {
  tab <- table(unlist(lapply(lista_tokens, unique), use.names = FALSE))
  tab <- tab[tab >= min_df]
  tab <- tab[order(names(tab), method = "radix")]
  list(terminos = names(tab), df = as.integer(tab))
}

# Matriz de conteos dispersa (documentos x términos). Términos fuera del vocabulario se ignoran.
matriz_conteo <- function(lista_tokens, terminos) {
  idx <- match(unlist(lista_tokens, use.names = FALSE), terminos)
  filas <- rep(seq_along(lista_tokens), lengths(lista_tokens))
  ok <- !is.na(idx)
  sparseMatrix(i = filas[ok], j = idx[ok], x = 1,
               dims = c(length(lista_tokens), length(terminos)), repr = "C")
}

# TF-IDF con tf sublineal (1 + log tf), idf suavizado log((1+N)/(1+df)) + 1 y normalización L2.
pesos_tfidf <- function(X, df) {
  n <- nrow(X)
  idf <- log((1 + n) / (1 + df)) + 1
  X <- as(X, "dgCMatrix")
  X@x <- 1 + log(X@x)
  X <- as(X %*% Diagonal(x = idf), "dgCMatrix")
  nrm <- sqrt(Matrix::rowSums(X^2)); nrm[nrm == 0] <- 1
  X <- as(Diagonal(x = 1 / nrm) %*% X, "dgCMatrix")
  list(X = X, idf = idf)
}

# Vector TF-IDF de una consulta con el mismo vocabulario e idf del corpus
vector_tfidf <- function(tokens, terminos, idf) {
  x <- matriz_conteo(list(tokens), terminos)
  if (length(x@x)) x@x <- 1 + log(x@x)
  v <- as(x %*% Diagonal(x = idf), "dgCMatrix")
  nrm <- sqrt(sum(v@x^2))
  if (nrm > 0) v <- v / nrm
  v
}

# Pesos BM25 por documento y término (k1 = 1,2 y b = 0,75 por defecto)
pesos_bm25 <- function(X, df, k1 = 1.2, b = 0.75) {
  X <- as(X, "dgCMatrix")
  n <- nrow(X)
  idf <- log(1 + (n - df + 0.5) / (df + 0.5))
  dl <- Matrix::rowSums(X)
  avgdl <- mean(dl)
  col <- rep(seq_len(ncol(X)), diff(X@p))
  fila <- X@i + 1L
  tf <- X@x
  X@x <- tf * (k1 + 1) / (tf + k1 * (1 - b + b * dl[fila] / avgdl)) * idf[col]
  X
}

# Vector binario de una consulta (cada término cuenta una vez, como en BM25 clásico)
vector_binario <- function(tokens, terminos) {
  idx <- unique(stats::na.omit(match(tokens, terminos)))
  sparseMatrix(i = idx, j = rep(1L, length(idx)), x = 1, dims = c(length(terminos), 1L))
}

# Análisis semántico latente: SVD truncada aleatorizada (Halko et al.) sobre la matriz TF-IDF.
# Devuelve V (términos x k) y Z (documentos x k, normalizados por fila).
lsa <- function(X, k = 100L, p = 10L, iter = 2L, seed = 2026L) {
  set.seed(seed)
  X <- as(X, "dgCMatrix")
  Om <- matrix(stats::rnorm(ncol(X) * (k + p)), ncol(X), k + p)
  Y <- as.matrix(X %*% Om)
  for (i in seq_len(iter)) {
    Q <- qr.Q(qr(Y))
    Zt <- as.matrix(crossprod(X, Q))
    Y <- as.matrix(X %*% qr.Q(qr(Zt)))
  }
  Q <- qr.Q(qr(Y))
  B <- as.matrix(crossprod(Q, X))                 # (k + p) x términos
  s <- svd(B, nu = 0, nv = k)
  V <- s$v[, seq_len(k), drop = FALSE]
  Z <- as.matrix(X %*% V)
  nrm <- sqrt(rowSums(Z^2)); nrm[nrm == 0] <- 1
  list(V = V, Z = Z / nrm, varianza_explicada = sum(s$d[seq_len(k)]^2) / sum(X@x^2))
}

# ---- 7. Ranking de recuperación ----------------------------------------------------------------
# Las estrategias devuelven un puntaje por documento (0 si no hay coincidencia). Una estrategia
# no devuelve resultados con puntaje menor que su umbral mínimo (ver UMBRAL_MIN_ESTRATEGIA).

ESTRATEGIAS <- c(
  tfidf_palabras = "TF-IDF de palabras (coseno)",
  bm25           = "BM25 (palabras)",
  tfidf_caracteres = "TF-IDF de n-gramas de caracteres (coseno)",
  lsa            = "LSA (SVD sobre TF-IDF de palabras)",
  hibrida        = "Híbrida: BM25 normalizado + atributos"
)
UMBRAL_MIN_ESTRATEGIA <- c(tfidf_palabras = 0.15, bm25 = 0.20, tfidf_caracteres = 0.35, lsa = 0.50, hibrida = 0.20)

# Tokens de contenido: palabras que describen el producto. Números, unidades y palabras de
# presentación ("x", "pack", "tono") no bastan por sí solas para considerar un anuncio relevante.
TOKENS_PRESENTACION <- c("ml", "mm", "gr", "grs", "g", "kg", "l", "lt", "und", "unidad", "unidades",
                         "tab", "tabletas", "pack", "caja", "set", "kit", "combo", "x", "tono", "color",
                         "pieza", "piezas", "pza", "pzas", "paquete")
contenido_tokens <- function(tokens) tokens[!grepl("^[0-9.]+$", tokens) & !(tokens %in% TOKENS_PRESENTACION)]

# Bonificación de la estrategia híbrida: marca, contenido y unidad de la consulta frente al anuncio
bonus_atributos <- function(consulta_attr, docs) {
  b <- rep(0, nrow(docs))
  if (!is.null(consulta_attr$marca) && !is.na(consulta_attr$marca))
    b <- b + 0.25 * (!is.na(docs$marca) & docs$marca == consulta_attr$marca)
  if (!is.null(consulta_attr$contenido_total) && !is.na(consulta_attr$contenido_total))
    b <- b + 0.15 * (!is.na(docs$contenido_total) & abs(docs$contenido_total - consulta_attr$contenido_total) < 1e-6)
  if (!is.null(consulta_attr$unidad) && !is.na(consulta_attr$unidad))
    b <- b + 0.05 * (!is.na(docs$unidad) & docs$unidad == consulta_attr$unidad)
  b
}

# N-gramas de caracteres (3 a 5) de cada token, con marcas de inicio y fin "<" y ">".
# "labial" -> "<la", "lab", "abi", ... Tolera errores de digitación y variantes de escritura.
ngramas_caracteres <- function(tokens, n = 3:5) {
  out <- character(0)
  for (t in tokens) {
    w <- paste0("<", t, ">")
    L <- nchar(w)
    for (k in n) {
      if (L >= k) {
        st <- seq_len(L - k + 1L)
        out <- c(out, substring(w, st, st + k - 1L))
      }
    }
  }
  out
}

# Puntaje de todas las estrategias para una consulta ya tokenizada (lista de tokens sin palabras
# vacías). idx: índice construido por reconstruir_objetos.R (palabras, caracteres, lsa, docs).
# consulta_attr: list(marca, contenido_total, unidad) extraídos de la consulta.
puntajes_estrategias <- function(tokens, idx, consulta_attr = list()) {
  pal <- idx$palabras; car <- idx$caracteres
  N <- nrow(pal$X)
  s <- list()
  q1 <- vector_tfidf(tokens, pal$terminos, pal$idf)
  s$tfidf_palabras <- as.numeric(pal$X %*% t(q1))
  s$bm25_crudo <- as.numeric(pal$W25 %*% vector_binario(tokens, pal$terminos))
  q2 <- vector_tfidf(ngramas_caracteres(tokens), car$terminos, car$idf)
  s$tfidf_caracteres <- as.numeric(car$X %*% t(q2))
  qz <- as.numeric(q1 %*% idx$lsa$V)
  nq <- sqrt(sum(qz^2)); if (nq > 0) qz <- qz / nq
  s$lsa <- as.numeric(idx$lsa$Z %*% qz)
  # Máscara: solo son candidatos los anuncios que comparten al menos una palabra de contenido
  cont <- contenido_tokens(tokens)
  mascara <- if (length(cont)) as.numeric(pal$X %*% vector_binario(cont, pal$terminos)) > 0 else rep(FALSE, N)
  s$tfidf_palabras[!mascara] <- 0
  s$lsa[!mascara] <- 0
  # BM25 normalizado: se divide entre (k1 + 1) x suma de idf de las palabras de contenido de la
  # consulta que existen en el corpus. Las palabras desconocidas no penalizan (sinónimos, errores
  # no corregidos), y el resultado queda en una escala 0-1 comparable entre consultas.
  cont_voc <- unique(cont[cont %in% pal$terminos])
  j <- match(cont_voc, pal$terminos)
  idf_c <- log(1 + (N - pal$df[j] + 0.5) / (pal$df[j] + 0.5))
  denom <- 2.2 * sum(idf_c)
  bm_norm <- if (denom > 0) s$bm25_crudo / denom else rep(0, N)
  bm_norm[!mascara] <- 0
  s$bm25 <- bm_norm
  s$hibrida <- ifelse(bm_norm > 0, bm_norm + bonus_atributos(consulta_attr, idx$docs), 0)
  s$hibrida[!mascara] <- 0
  s$bm25_crudo <- NULL
  s
}

# Ranking: los mejores k documentos cuyo puntaje supera el umbral mínimo y que están permitidos
# (permitidos: vector lógico alineado con los documentos, por ejemplo por filtros del panel).
ranking <- function(puntajes, estrategia, k = 10L, permitidos = NULL) {
  p <- puntajes[[estrategia]]
  ok <- p > UMBRAL_MIN_ESTRATEGIA[[estrategia]]
  if (!is.null(permitidos)) ok <- ok & permitidos
  cand <- which(ok)
  if (!length(cand)) return(data.frame(fila = integer(0), puntaje = numeric(0)))
  o <- cand[order(-p[cand], seq_along(cand))][seq_len(min(k, length(cand)))]
  data.frame(fila = o, puntaje = p[o])
}

# Resultados relevantes para destacar la opción más barata por unidad: puntaje de al menos la
# mitad del mejor resultado (para las estrategias lexicales el puntaje 0 nunca es relevante).
es_relevante <- function(puntaje, maximo = max(puntaje)) {
  if (!length(puntaje) || maximo <= 0) return(rep(FALSE, length(puntaje)))
  puntaje >= 0.5 * maximo
}

# Texto que se indexa para buscar: nombre + descripción limpia. La descripción se omite cuando
# está vacía, cuando repite el nombre (en Farmatodo ocurre en casi todos los anuncios) o cuando
# el sitio no la publicó. Se limita a 1000 caracteres. La marca publicada se agrega solo si no
# aparece ya en el nombre.
texto_para_indice <- function(nombre, descripcion, marca_publicada = NA_character_) {
  n <- quitar_html(nombre)
  d <- quitar_html(descripcion)
  repetida <- is.na(d) | normalizar_texto(d) == normalizar_texto(n) | trimws(d) %in% c("", "NA", "None")
  d <- ifelse(repetida, "", substr(d, 1, 1000))
  m <- ifelse(is.na(marca_publicada), "", marca_publicada)
  en_nombre <- nzchar(m) & mapply(function(mm, nn) grepl(clave_marca(mm), clave_marca(nn), fixed = TRUE),
                                  m, n, USE.NAMES = FALSE)
  m <- ifelse(en_nombre | !nzchar(m), "", m)
  trimws(paste(n, d, m))
}

# Descripción útil (no vacía y distinta del nombre), para reportar el corpus
descripcion_util <- function(nombre, descripcion) {
  n <- quitar_html(nombre); d <- quitar_html(descripcion)
  !(is.na(d) | normalizar_texto(d) == normalizar_texto(n) | trimws(d) %in% c("", "NA", "None"))
}

# Construye el índice de búsqueda con todas las representaciones. Las matrices se calculan una
# vez y se guardan (reconstruir_objetos.R); la aplicación solo las carga.
#   docs: data.frame de atributos alineado con texto_indice y texto_nombre
#   texto_indice: texto de búsqueda (nombre + descripción)
#   texto_nombre: solo el nombre (para n-gramas de caracteres)
construir_indice <- function(docs, texto_indice, texto_nombre, min_df = 2L, k_lsa = 100L) {
  tok <- tokenizar(texto_indice)
  voc <- vocabulario(tok, min_df)
  X0 <- matriz_conteo(tok, voc$terminos)
  tf <- pesos_tfidf(X0, voc$df)
  W25 <- pesos_bm25(X0, voc$df)
  L <- lsa(tf$X, k = k_lsa)
  ng <- lapply(tokenizar(texto_nombre), ngramas_caracteres)
  vc <- vocabulario(ng, min_df)
  car <- pesos_tfidf(matriz_conteo(ng, vc$terminos), vc$df)
  list(palabras = list(terminos = voc$terminos, df = voc$df, idf = tf$idf, X = tf$X, W25 = W25),
       caracteres = list(terminos = vc$terminos, df = vc$df, idf = car$idf, X = car$X),
       lsa = L, docs = docs, bigramas = bigramas_corpus(tok),
       params = list(min_df = min_df, k_lsa = k_lsa, n_docs = nrow(docs)))
}

# Búsqueda en lenguaje natural.
#  1. Corrige la ortografía de la consulta (si corregir = TRUE).
#  2. Tokeniza con las mismas reglas del corpus y extrae marca y presentación de la consulta.
#  3. Calcula el puntaje de la estrategia y devuelve los mejores k anuncios permitidos.
# gaz: gazetteer de marcas (construir_gazetteer). permitidos: vector lógico por documento.
buscar <- function(consulta, idx, gaz = character(0), estrategia = "hibrida", k = 10L,
                   permitidos = NULL, corregir = TRUE) {
  protegidas <- c(names(gaz), "ml", "gr", "kg", "und", "pack", "caja", "tono", "color")
  cor <- if (corregir) corregir_consulta(consulta, idx$palabras$terminos, idx$palabras$df, protegidas,
                                         bigramas = idx$bigramas)
         else list(texto = normalizar_texto(consulta), tokens = NULL,
                   cambios = data.frame(original = character(0), corregido = character(0)))
  tokens <- tokenizar(cor$texto)[[1]]
  pres <- atributos_presentacion(cor$texto)
  attr_q <- list(marca = extraer_marca(cor$texto, NA_character_, gaz)$marca[1],
                 contenido_total = pres$contenido_total[1], unidad = pres$unidad[1])
  p <- puntajes_estrategias(tokens, idx, attr_q)
  res <- ranking(p, estrategia, k = k, permitidos = permitidos)
  list(consulta = consulta, corregida = cor$texto, cambios = cor$cambios, tokens = tokens,
       atributos = attr_q, resultados = res, puntajes = p)
}

# ---- 8. Emparejamiento entre comercios ---------------------------------------------------------
# Regla de bloqueo (los atributos son obligatorios): la misma marca, el mismo contenido total,
# la misma unidad y el mismo número de unidades. La variante debe coincidir: si ninguno de los
# dos declara variante, el par solo es candidato con puntaje mayor o igual al umbral sin variante.
# Dentro de cada bloque se compara el texto del nombre con coseno sobre TF-IDF.
#
# docs: data.frame con anuncio_id, comercio, marca, contenido_total, unidad, n_unidades, variante
# X: matriz TF-IDF del nombre, filas alineadas con docs.
candidatos_emparejamiento <- function(docs, X, min_puntaje = 0.2) {
  ok <- !is.na(docs$marca) & !is.na(docs$contenido_total) & !is.na(docs$unidad) & !is.na(docs$n_unidades)
  clave <- paste(docs$marca, format(docs$contenido_total, scientific = FALSE, trim = TRUE),
                 docs$unidad, docs$n_unidades, sep = "|")
  bloques <- split(which(ok), clave[ok])
  out <- list()
  for (b in bloques) {
    if (length(b) < 2 || length(unique(docs$comercio[b])) < 2) next
    S <- as.matrix(X[b, , drop = FALSE] %*% t(X[b, , drop = FALSE]))
    ij <- which(upper.tri(S), arr.ind = TRUE)
    if (!nrow(ij)) next
    i <- b[ij[, 1]]; j <- b[ij[, 2]]
    va <- docs$variante[i]; vb <- docs$variante[j]
    distinto <- docs$comercio[i] != docs$comercio[j]
    # Conflicto de variante: ambas declaran una variante y no coincide. Si falta una, el par
    # queda como "sin variante" y necesita el umbral más alto (ver aplicar_umbral).
    conflicto <- !is.na(va) & !is.na(vb) & va != vb
    sc <- S[ij]
    keep <- distinto & !conflicto & sc >= min_puntaje
    if (!any(keep)) next
    out[[length(out) + 1]] <- data.frame(
      anuncio_a = docs$anuncio_id[i[keep]], anuncio_b = docs$anuncio_id[j[keep]],
      comercio_a = docs$comercio[i[keep]], comercio_b = docs$comercio[j[keep]],
      puntaje = sc[keep], sin_variante = is.na(va[keep]) | is.na(vb[keep]),
      marca = docs$marca[i[keep]], contenido_total = docs$contenido_total[i[keep]],
      unidad = docs$unidad[i[keep]], variante = ifelse(is.na(va[keep]), vb[keep], va[keep]),
      stringsAsFactors = FALSE)
  }
  if (!length(out)) return(data.frame())
  res <- do.call(rbind, out)
  # Orden canónico del par: anuncio_a < anuncio_b
  sw <- res$anuncio_a > res$anuncio_b
  tmp <- res$anuncio_a[sw]; res$anuncio_a[sw] <- res$anuncio_b[sw]; res$anuncio_b[sw] <- tmp
  tmp <- res$comercio_a[sw]; res$comercio_a[sw] <- res$comercio_b[sw]; res$comercio_b[sw] <- tmp
  res
}

# Aplica el umbral: sin variante exige umbral_sin_variante (más alto, porque hay menos evidencia)
aplicar_umbral <- function(cand, umbral, umbral_sin_variante = umbral + 0.1) {
  if (!nrow(cand)) return(cand)
  cand[cand$puntaje >= ifelse(cand$sin_variante, umbral_sin_variante, umbral), , drop = FALSE]
}

# Métricas de un conjunto de pares predichos frente a los pares de referencia (mismo universo)
metricas_pares <- function(predichos, referencia) {
  tp <- sum(predichos & referencia)
  fp <- sum(predichos & !referencia)
  fn <- sum(!predichos & referencia)
  p <- if (tp + fp > 0) tp / (tp + fp) else NA_real_
  r <- if (tp + fn > 0) tp / (tp + fn) else NA_real_
  f1 <- if (!is.na(p) && !is.na(r) && p + r > 0) 2 * p * r / (p + r) else NA_real_
  data.frame(verdaderos_positivos = tp, falsos_positivos = fp, falsos_negativos = fn,
             precision = round(p, 3), exhaustividad = round(r, 3), f1 = round(f1, 3))
}

# Grupos de productos: componentes conexos de los pares validados (unión de conjuntos).
# pares: data.frame con anuncio_a, anuncio_b. Devuelve data.frame(anuncio_id, grupo) con
# grupo numerado en orden estable.
grupos_validados <- function(pares) {
  if (!nrow(pares)) return(data.frame(anuncio_id = integer(0), grupo = integer(0)))
  ids <- sort(unique(c(pares$anuncio_a, pares$anuncio_b)))
  padre <- seq_along(ids)
  raiz <- function(i) { while (padre[i] != i) i <- padre[i]; i }
  ia <- match(pares$anuncio_a, ids); ib <- match(pares$anuncio_b, ids)
  for (k in seq_along(ia)) {
    ra <- raiz(ia[k]); rb <- raiz(ib[k])
    if (ra != rb) padre[rb] <- ra
  }
  raices <- vapply(seq_along(ids), raiz, integer(1))
  data.frame(anuncio_id = ids, grupo = as.integer(factor(raices, levels = unique(raices))),
             stringsAsFactors = FALSE)
}

# ---- 9. Temas, evaluación y utilidades ------------------------------------------------------------

# Silueta media sobre una muestra aleatoria (distancia euclídea sobre el espacio LSA).
# a_i = distancia media a los demás puntos de su grupo; b_i = distancia media al grupo más cercano.
silueta_muestra <- function(Z, cl, n = 2000L, seed = 2026L) {
  set.seed(seed)
  idx <- if (nrow(Z) > n) sample(nrow(Z), n) else seq_len(nrow(Z))
  D <- as.matrix(stats::dist(Z[idx, , drop = FALSE]))
  c_ <- as.character(cl[idx])
  niveles <- sort(unique(c_))
  if (length(niveles) < 2) return(NA_real_)
  cuenta <- as.numeric(table(factor(c_, levels = niveles)))
  m <- nrow(D)
  S <- vapply(niveles, function(L) rowSums(D[, c_ == L, drop = FALSE]), numeric(m))
  own <- match(c_, niveles)
  a <- S[cbind(seq_len(m), own)] / pmax(cuenta[own] - 1, 1)
  M <- sweep(S, 2, cuenta, "/")
  M[cbind(seq_len(m), own)] <- Inf
  b <- apply(M, 1, min)
  s <- ifelse(cuenta[own] <= 1, 0, (b - a) / pmax(a, b))
  mean(s)
}

# Información mutua normalizada (NMI) entre dos particiones
nmi <- function(a, b) {
  tab <- table(a, b); n <- sum(tab)
  pij <- tab / n; pi_ <- rowSums(pij); pj <- colSums(pij)
  nz <- pij > 0
  mi <- sum(pij[nz] * log(pij[nz] / (outer(pi_, pj)[nz])))
  ha <- -sum(pi_[pi_ > 0] * log(pi_[pi_ > 0])); hb <- -sum(pj[pj > 0] * log(pj[pj > 0]))
  if (ha + hb == 0) return(NA_real_)
  2 * mi / (ha + hb)
}

# Precisión en k y MRR en k para una lista de relevancias (vector 0/1 en orden del ranking)
precision_en_k <- function(rel, k = 5L) {
  r <- rel[seq_len(min(k, length(rel)))]
  sum(r == 1, na.rm = TRUE) / k
}
rr_en_k <- function(rel, k = 5L) {
  r <- rel[seq_len(min(k, length(rel)))]
  pos <- which(r == 1)
  if (!length(pos)) 0 else 1 / pos[1]
}
# nDCG en k con relevancia binaria
ndcg_en_k <- function(rel, k = 5L) {
  r <- rel[seq_len(min(k, length(rel)))]
  if (!length(r)) return(0)
  dcg <- sum(r / log2(seq_along(r) + 1))
  ideal <- sort(r, decreasing = TRUE)
  idcg <- sum(ideal / log2(seq_along(ideal) + 1))
  if (idcg == 0) 0 else dcg / idcg
}

# Exactitud de un atributo: proporción de acuerdos entre la propuesta y la referencia revisada,
# calculada solo donde la referencia está completa
exactitud <- function(propuesta, referencia) {
  ok <- !is.na(referencia) & referencia != ""
  if (!any(ok)) return(c(n = 0, exactitud = NA_real_))
  p <- as.character(propuesta)[ok]; r <- as.character(referencia)[ok]
  p[is.na(p)] <- "<ausente>"
  c(n = sum(ok), exactitud = round(mean(p == r), 3))
}
