# texto.R
# Taller 4: procesamiento del texto de los anuncios.
# Aquí están TODAS las funciones de texto que usan la app (global.R / server.R),
# el script de reconstrucción (construir_objetos.R), el documento (taller_4.qmd)
# y las pruebas (tests/test_texto.R). Ninguno de ellos repite este código.
#
#   1. Normalización y tokenización ............ normalizar_texto_t4(), tokenizar()
#   2. Corpus (documento de cada anuncio) ...... componer_corpus()
#   3. Gazetteer de marcas y Levenshtein ....... construir_gazetteer(), unificar_marcas()
#   4. Extracción de atributos con reglas ...... extraer_atributos(), contenido_desde_texto()
#   5. Representación vectorial e índice ....... construir_indice()
#   6. Corrección de la consulta ............... corregir_tokens(), preparar_consulta()
#   7. Ranking (TF-IDF, BM25, híbrida) ......... buscar()
#   8. Emparejamiento entre comercios .......... pares_candidatos(), proponer_pares()
#   9. Temas (k-means esférico) ................ kmeans_esferico(), silueta_coseno()
#  10. Métricas ................................ metricas_busqueda(), curva_umbral()
#
# Paquetes: stringi y Matrix (ya estaban en renv.lock del Taller 2) y
# utils::adist (R base) para la distancia de Levenshtein.

suppressPackageStartupMessages({
  library(Matrix)
  library(stringi)
})

`%||%` <- function(a, b) if (is.null(a)) b else a

# Objetos precalculados (los crea construir_objetos.R)
RUTA_INDICE <- file.path("objetos", "indice_texto.rds")
RUTA_RESULTADOS <- file.path("objetos", "resultados_construccion.rds")

# =====================================================================
# 1. NORMALIZACIÓN Y TOKENIZACIÓN
# =====================================================================

# Orden de los pasos. normalizar_texto_t4(x, hasta = paso) aplica todos los
# pasos hasta ese (incluido). El documento reporta el vocabulario tras cada uno.
PASOS_NORMALIZACION <- c("original", "html", "minusculas", "unicode", "puntuacion",
                         "numeros_unidades", "sinonimos", "stopwords", "stemming")

ENTIDADES_HTML <- c(nbsp = " ", amp = " y ", lt = " ", gt = " ", quot = " ", apos = "'",
                    ordm = "o", ordf = "a", deg = " ", middot = " ", reg = " ", trade = " ",
                    copy = " ", ndash = " ", mdash = " ", hellip = " ", laquo = " ",
                    raquo = " ", iexcl = " ", iquest = " ", bull = " ", times = "x",
                    micro = "\u00b5", szlig = "ss")

RX_HTML <- "<[a-zA-Z/!][^>]*>|&[a-zA-Z]+;|&#[0-9]+;"
RX_EMOJI <- "[\\x{1F000}-\\x{1FAFF}\\x{2600}-\\x{27BF}\\x{2B00}-\\x{2BFF}\\x{FE0F}]"

# Quita etiquetas HTML y decodifica entidades (&oacute; &nbsp; &#243;).
quitar_html_t4 <- function(x) {
  x <- as.character(x)
  x[is.na(x)] <- ""
  x <- stri_replace_all_regex(x, "<[^>]*>", " ")
  x <- stri_replace_all_regex(x, "&([A-Za-z])(acute|grave|uml|circ|tilde|cedil|ring);", "$1")
  x <- stri_replace_all_fixed(x, paste0("&", names(ENTIDADES_HTML), ";"),
                              unname(ENTIDADES_HTML), vectorize_all = FALSE)
  m <- gregexpr("&#[0-9]{2,6};", x)
  regmatches(x, m) <- lapply(regmatches(x, m), function(v) {
    if (length(v) == 0) return(v)
    vapply(as.integer(gsub("[^0-9]", "", v)), function(k) intToUtf8(k), character(1))
  })
  stri_replace_all_regex(x, "&#[xX][0-9a-fA-F]+;|&[a-zA-Z]+;", " ")
}

paso_minusculas <- function(x) stri_trans_tolower(x)

# µg -> mcg y µl -> ul ANTES de quitar tildes (si no, "50µl" quedaría "50l" =
# 50 litros). Luego NFKC (NBSP -> espacio, ² -> 2) y transliteración a ASCII
# (tildes, ñ -> n). Los emojis y símbolos quedan fuera en el paso siguiente.
paso_unicode <- function(x) {
  x <- stri_replace_all_regex(x, "[\u00b5\u03bc][gG]", "mcg")
  x <- stri_replace_all_regex(x, "[\u00b5\u03bc][lL]", "ul")
  x <- stri_replace_all_regex(x, "[\u00ae\u2122\u00a9]", " ")
  x <- stri_trans_nfkc(x)
  stri_trans_general(x, "Latin-ASCII")
}

# Puntuación: se conserva lo que define la presentación (decimales, %, / de las
# concentraciones y + de las combinaciones). "1.000 ml" -> "1000 ml"; "1,5" -> "1.5".
paso_puntuacion <- function(x) {
  x <- stri_replace_all_regex(x, "\\b0[.,]\\s+(?=\\d)", "0.")          # "0. 05%" -> "0.05%"
  x <- stri_replace_all_regex(x, "(?<=\\b[1-9]\\d{0,2})\\.(?=\\d{3}\\s*(?:ml|l|g|mg|kg)\\b)", "")
  x <- stri_replace_all_regex(x, "(?<=\\d),(?=\\d)", ".")
  x <- stri_replace_all_regex(x, "[^a-z0-9.%+/ ]", " ")
  x <- stri_replace_all_regex(x, "(?<!\\d)\\.|\\.(?!\\d)", " ")
  x <- stri_replace_all_regex(x, "(?<![0-9a-z%])/|/(?![0-9a-z])", " ")
  x <- stri_replace_all_fixed(x, "+", " + ")
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

fmt_num <- function(v) format(v, scientific = FALSE, trim = TRUE, drop0trailing = TRUE)

# Reemplaza "número + unidad" multiplicando el número (litros -> mL, kg -> g).
convertir_numero_unidad <- function(x, patron, factor, unidad) {
  m <- gregexpr(patron, x, perl = TRUE)
  regmatches(x, m) <- lapply(regmatches(x, m), function(v) {
    if (length(v) == 0) return(v)
    num <- as.numeric(sub("^([0-9]+(?:\\.[0-9]+)?).*$", "\\1", v, perl = TRUE))
    paste0(vapply(num * factor, fmt_num, character(1)), unidad)
  })
  x
}

# Números y unidades: se separan letras y dígitos pegados ("loratadina10mg") y
# luego se une cada número con su unidad en un solo token ("400 ml" -> "400ml",
# "1,5 L" -> "1500ml", "x 3" -> "x3"). Así la presentación no se pierde y la
# consulta "400 ml" produce el mismo token que el anuncio "400ML".
paso_numeros_unidades <- function(x) {
  x <- stri_replace_all_regex(x, "([a-z])(\\d)", "$1 $2")
  x <- stri_replace_all_regex(x, "(\\d)([a-z])", "$1 $2")
  x <- convertir_numero_unidad(x, "\\b[0-9]+(?:\\.[0-9]+)?\\s*(?:l|lt|lts|litro|litros)\\b", 1000, "ml")
  x <- convertir_numero_unidad(x, "\\b[0-9]+(?:\\.[0-9]+)?\\s*(?:kg|kilo|kilos)\\b", 1000, "g")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*(?:ml|mililitros?|cc)\\b", "$1ml")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*(?:mcg|ug)\\b", "$1mcg")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*mg\\b", "$1mg")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*(?:g|gr|grs|gramos?)\\b", "$1g")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*ui\\b", "$1ui")
  x <- stri_replace_all_regex(x, "\\b(\\d+(?:\\.\\d+)?)\\s*%", "$1%")
  x <- stri_replace_all_regex(x, "\\bx\\s*(\\d)", "x$1")
  x <- stri_replace_all_regex(x, "\\bpor\\s+(\\d)", "x$1")
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

# Sinónimos, abreviaturas y erratas frecuentes del corpus (forma -> forma canónica).
SINONIMOS <- c(
  tab = "tableta", tabs = "tableta", tabletas = "tableta", comprimido = "tableta",
  comprimidos = "tableta", comp = "tableta", tbs = "tableta", tabl = "tableta",
  gragea = "tableta", grageas = "tableta", pastilla = "tableta", pastillas = "tableta",
  masticable = "tableta", masticables = "tableta",
  cap = "capsula", caps = "capsula", capsulas = "capsula", gelcap = "capsula",
  gelcaps = "capsula", softgel = "capsula", softgels = "capsula", perla = "capsula",
  perlas = "capsula", quickgels = "capsula",
  sob = "sobre", sobres = "sobre", sachet = "sobre", sachets = "sobre",
  jbe = "jarabe", jarabes = "jarabe",
  und = "unidad", unds = "unidad", unid = "unidad", unidades = "unidad",
  dos = "dosis", dosi = "dosis",
  susp = "suspension", suspencion = "suspension", inh = "inhalador", inhaladores = "inhalador",
  gripe = "gripa", gripas = "gripa", antigripales = "antigripal",
  antialergico = "antihistaminico", antialergicos = "antihistaminico",
  antihistaminicos = "antihistaminico",
  paracetamol = "acetaminofen", guayacolato = "guaifenesina",
  cetrizina = "cetirizina", cetirizinna = "cetirizina", levocetiricina = "levocetirizina",
  fenilerfina = "fenilefrina", benzocain = "benzocaina",
  carboximetilcisteina = "carbocisteina", carbximetilcisteina = "carbocisteina",
  carbocisteina = "carbocisteina",
  cja = "caja", bliester = "blister", fco = "frasco",
  pediatrica = "pediatrico", pediatricas = "pediatrico", pediatricos = "pediatrico",
  infantil = "pediatrico", infantiles = "pediatrico", kids = "pediatrico",
  ninos = "pediatrico", nino = "pediatrico", nina = "pediatrico", ninas = "pediatrico",
  adultos = "adulto",
  mentolado = "mentol", mentolada = "mentol", vicks = "vick"
)

# Stopwords en español REVISADAS: se quitaron de la lista las palabras que
# cambian el producto (sin, con, para, más, noche, día...). Ver el documento.
PALABRAS_PROTEGIDAS <- c("sin", "con", "para", "mas", "menos", "no", "noche", "dia",
                         "max", "plus", "forte", "d", "f", "adulto", "pediatrico")
STOPWORDS_ES <- setdiff(c(
  "a", "al", "ante", "bajo", "cabe", "de", "del", "desde", "e", "el", "en", "entre",
  "hacia", "hasta", "la", "las", "lo", "los", "o", "u", "un", "una", "unos", "unas",
  "y", "que", "su", "sus", "por", "segun", "tras", "cual", "como", "este", "esta",
  "estos", "estas", "ese", "esa", "es", "son", "se", "le", "les", "mi", "tu", "x",
  "n", "ni", "muy", "tambien", "ya"), PALABRAS_PROTEGIDAS)

por_token <- function(x, f) {
  partes <- stri_split_fixed(x, " ", omit_empty = TRUE)
  vapply(partes, function(t) paste(f(t), collapse = " "), character(1))
}

aplicar_sinonimos <- function(t) {
  r <- unname(SINONIMOS[t])
  ifelse(is.na(r), t, r)
}

quitar_stopwords <- function(t) t[!(t %in% STOPWORDS_ES) & !(t %in% c("+", "/", "%", "."))]

# Stemming ligero de plurales (no se usa un stemmer completo: con nombres de
# productos y marcas recorta de más). Tokens con dígitos y terminados en "is"
# (dosis, rinitis) no se tocan.
stem_es_ligero <- function(t) {
  if (length(t) == 0) return(t)
  n <- nchar(t)
  libre <- !stri_detect_regex(t, "\\d") & !stri_detect_regex(t, "is$")
  es <- libre & n > 6 & stri_detect_regex(t, "[lrndzj]es$")
  t[es] <- stri_sub(t[es], 1, n[es] - 2)
  n <- nchar(t)
  s <- libre & !es & n >= 5 & stri_detect_regex(t, "[aeiou]s$")
  t[s] <- stri_sub(t[s], 1, n[s] - 1)
  t
}

normalizar_texto_t4 <- function(x, hasta = "numeros_unidades") {
  k <- match(hasta, PASOS_NORMALIZACION)
  if (is.na(k)) stop("Paso de normalización desconocido: ", hasta)
  x <- as.character(x)
  x[is.na(x)] <- ""
  if (k >= 2) x <- quitar_html_t4(x)
  if (k >= 3) x <- paso_minusculas(x)
  if (k >= 4) x <- paso_unicode(x)
  if (k >= 5) x <- paso_puntuacion(x)
  if (k >= 6) x <- paso_numeros_unidades(x)
  if (k >= 7) x <- por_token(x, aplicar_sinonimos)
  if (k >= 8) x <- por_token(x, quitar_stopwords)
  if (k >= 9) x <- por_token(x, stem_es_ligero)
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

tokenizar <- function(x, hasta = "stemming") {
  stri_split_regex(normalizar_texto_t4(x, hasta), "\\s+", omit_empty = TRUE)
}

bigramas <- function(t) if (length(t) < 2) character(0) else paste(t[-length(t)], t[-1], sep = "_")

# n-gramas de caracteres de cada token, con espacio al inicio y al final
# (" lor", "lora", ...). Toleran erratas y abreviaturas.
ngramas_caracteres <- function(tokens_lista, n_min = 3, n_max = 5) {
  lapply(tokens_lista, function(toks) {
    if (length(toks) == 0) return(character(0))
    w <- paste0(" ", toks, " ")
    unlist(lapply(w, function(s) {
      L <- nchar(s)
      unlist(lapply(n_min:n_max, function(n) {
        if (L < n) character(0) else stri_sub(s, seq_len(L - n + 1), length = n)
      }), use.names = FALSE)
    }), use.names = FALSE)
  })
}

# Vocabulario tras cada paso (para el documento): tamaño y tokens totales.
vocabulario_por_paso <- function(textos) {
  do.call(rbind, lapply(PASOS_NORMALIZACION, function(p) {
    tk <- tokenizar(textos, p)
    u <- unlist(tk, use.names = FALSE)
    data.frame(paso = p, vocabulario = length(unique(u)), tokens = length(u),
               tokens_por_documento = round(mean(lengths(tk)), 2))
  }))
}

# =====================================================================
# 2. CORPUS: UN DOCUMENTO POR ANUNCIO
# =====================================================================

# Valor de un campo "Nombre: valor | Otro: valor" de la ficha técnica.
campo_ficha <- function(ficha, campo) {
  ficha <- as.character(ficha)
  m <- stri_match_first_regex(ficha, paste0("(?:^|\\|)\\s*", campo, ":\\s*([^|]*)"))[, 2]
  m <- stri_trim_both(stri_replace_all_regex(m, "\\s+", " "))
  m[!is.na(m) & !nzchar(m)] <- NA_character_
  m
}

unir_campos <- function(...) {
  partes <- lapply(list(...), function(p) {
    p <- as.character(p)
    p[is.na(p)] <- ""
    stri_trim_both(p)
  })
  out <- do.call(paste, c(partes, sep = " "))
  stri_trim_both(stri_replace_all_regex(out, "\\s+", " "))
}

PALABRAS_INGLES <- c("the", "and", "with", "for", "of", "night", "day", "relief", "cough",
                     "cold", "flu", "kids", "children", "adults", "free", "drops", "quick",
                     "quickgels", "fast", "total")

# base: una fila por anuncio (db_corpus_base()). Devuelve los documentos y las
# banderas que pide la sección 3. Los campos con EAN, registro sanitario,
# códigos internos o categorías del sitio NO entran al texto.
componer_corpus <- function(base, repeticiones_boilerplate = 5, min_caracteres_desc = 15,
                            min_tokens_corto = 5) {
  desc_plana <- stri_trim_both(stri_replace_all_regex(quitar_html_t4(base$descripcion), "\\s+", " "))
  clave_desc <- normalizar_texto_t4(desc_plana, "puntuacion")
  frec <- table(clave_desc[nzchar(clave_desc)])
  n_rep <- as.integer(frec)[match(clave_desc, names(frec))]
  repetida <- nzchar(clave_desc) & !is.na(n_rep) & n_rep >= repeticiones_boilerplate
  clave_nombre <- normalizar_texto_t4(base$nombre, "puntuacion")
  clave_nom_pres <- normalizar_texto_t4(unir_campos(base$nombre, base$presentacion), "puntuacion")
  contenida <- rep(FALSE, length(clave_desc))
  con_desc <- nzchar(clave_desc)
  if (any(con_desc)) contenida[con_desc] <- stri_detect_fixed(clave_nom_pres[con_desc], clave_desc[con_desc])
  igual_nombre <- con_desc & (clave_desc == clave_nombre | clave_desc == clave_nom_pres | contenida)
  desc_util <- nzchar(clave_desc) & !repetida & !igual_nombre & nchar(desc_plana) >= min_caracteres_desc
  principio <- campo_ficha(base$ficha, "Principio activo")
  proveedor <- campo_ficha(base$ficha, "Proveedor")
  pres <- as.character(base$presentacion)
  pres[!is.na(pres) & !nzchar(stri_trim_both(pres))] <- NA_character_

  doc_busqueda <- unir_campos(base$nombre, pres, ifelse(desc_util, desc_plana, NA), principio, proveedor)
  doc_emparejamiento <- unir_campos(base$nombre, pres)
  doc_temas <- unir_campos(base$nombre, pres, principio)

  campos <- cbind(nombre = TRUE, presentacion = !is.na(pres), descripcion = desc_util,
                  principio_activo = !is.na(principio), proveedor = !is.na(proveedor))
  campos_usados <- apply(campos, 1, function(f) paste(colnames(campos)[f], collapse = "+"))

  toks <- tokenizar(doc_busqueda, "stemming")
  originales <- cbind(base$nombre, base$presentacion, base$descripcion, base$ficha)
  originales[is.na(originales)] <- ""
  tenia_html <- apply(originales, 1, function(f) any(stri_detect_regex(f, RX_HTML)))
  tiene_emoji <- apply(originales, 1, function(f) any(stri_detect_regex(f, RX_EMOJI)))
  tokens_min <- tokenizar(doc_busqueda, "unicode")
  ingles <- vapply(tokens_min, function(t) sum(t %in% PALABRAS_INGLES), integer(1))

  clave_dup <- paste(base$comercio, clave_nom_pres)
  dup <- duplicated(clave_dup) | duplicated(clave_dup, fromLast = TRUE)
  clave_nom <- paste(base$comercio, clave_nombre)
  dup_nombre <- duplicated(clave_nom) | duplicated(clave_nom, fromLast = TRUE)

  data.frame(
    id_anuncio = base$id_anuncio, comercio = base$comercio, sku_comercio = base$sku_comercio,
    nombre = base$nombre, presentacion = pres, descripcion_util = ifelse(desc_util, desc_plana, NA),
    principio_activo = principio, proveedor = proveedor,
    doc_busqueda = doc_busqueda, doc_emparejamiento = doc_emparejamiento, doc_temas = doc_temas,
    texto_normalizado = vapply(toks, paste, character(1), collapse = " "),
    n_tokens = lengths(toks), n_caracteres = nchar(doc_busqueda), campos_usados = campos_usados,
    sin_descripcion = as.integer(!desc_util),
    descripcion_repetida = as.integer(repetida),
    descripcion_igual_nombre = as.integer(igual_nombre & !repetida),
    texto_corto = as.integer(lengths(toks) < min_tokens_corto),
    tenia_html = as.integer(tenia_html), tiene_emoji = as.integer(tiene_emoji),
    palabras_ingles = ingles, posible_otro_idioma = as.integer(ingles >= 2),
    repetido_en_comercio = as.integer(dup), mismo_nombre_en_comercio = as.integer(dup_nombre),
    categoria_comercio = categoria_comercio(base$comercio, base$categoria_origen, base$ficha),
    stringsAsFactors = FALSE
  )
}

# Subcategoría que usa CADA comercio (solo para comparar con los temas; no
# entra al texto ni al clustering).
categoria_comercio <- function(comercio, categoria_origen, ficha) {
  out <- rep(NA_character_, length(comercio))
  categoria_origen <- as.character(categoria_origen)
  ft <- which(comercio == "Farmatodo")
  if (length(ft)) out[ft] <- campo_ficha(ficha[ft], "Clase")
  lr <- which(comercio == "La Rebaja")
  if (length(lr)) {
    primera <- vapply(stri_split_fixed(vacio_si_na(categoria_origen[lr]), "|"),
                      function(s) stri_trim_both(s[1]), character(1))
    seg <- stri_split_fixed(stri_replace_all_regex(primera, "^/+|/+$", ""), "/", omit_empty = TRUE)
    out[lr] <- vapply(seg, function(s) if (length(s) == 0) NA_character_ else s[length(s)], character(1))
  }
  cv <- which(!(comercio %in% c("Farmatodo", "La Rebaja")))
  if (length(cv)) out[cv] <- categoria_origen[cv]
  out[is.na(out) | !nzchar(out)] <- "Sin categoría"
  stri_trans_totitle(stri_trans_tolower(out))
}

# =====================================================================
# 3. GAZETTEER DE MARCAS Y UNIFICACIÓN CON LEVENSHTEIN
# =====================================================================

compactar <- function(x) {
  x <- stri_trans_tolower(stri_trans_general(as.character(x), "Latin-ASCII"))
  stri_replace_all_regex(x, "[^a-z0-9]", "")
}

escapar_regex <- function(x) stri_replace_all_regex(x, "([.\\\\|()\\[\\]{}^$*+?])", "\\\\$1")

RUIDO_PROVEEDOR <- c("s", "a", "sa", "sas", "ltda", "limitada", "colombia", "colombi", "col",
                     "de", "del", "laboratorios", "laboratorio", "lab", "labs", "farmaceutica",
                     "farmaceuticos", "pharma", "y", "cia", "inc", "ltd", "zona", "franca", "ci",
                     "otc", "eticos", "healthcare", "healthcar", "health", "consumer", "sucursal",
                     "the", "co", "e")

limpiar_proveedor <- function(x) {
  t <- tokenizar(x, "puntuacion")
  vapply(t, function(w) {
    w <- w[!(w %in% RUIDO_PROVEEDOR) & !stri_detect_regex(w, "\\d")]
    paste(w, collapse = " ")
  }, character(1))
}

# Une formas de una misma marca ("tecnoquimica" / "tecnoquimicas",
# "conogestex" / "congestex"). Dos formas compactas se unen si
#   similitud = 1 - Levenshtein / max(largo) >= umbral  (y ambas tienen >= 6 letras), o
#   una es prefijo de la otra y la corta tiene >= 7 letras (nombres truncados).
# Devuelve un data.frame forma -> canonica con la distancia que decidió.
unificar_marcas <- function(formas, prioridad = rep(0, length(formas)), umbral = 0.88,
                            min_largo = 6, min_prefijo = 7) {
  formas <- as.character(formas)
  clave <- compactar(formas)
  ok <- nzchar(clave)
  formas <- formas[ok]; clave <- clave[ok]; prioridad <- prioridad[ok]
  u <- unique(clave)
  n <- length(u)
  padre <- seq_len(n)
  raiz <- function(i) { while (padre[i] != i) i <- padre[i]; i }
  if (n >= 2) {
    d <- utils::adist(u)
    largo <- nchar(u)
    for (i in 1:(n - 1)) for (j in (i + 1):n) {
      mx <- max(largo[i], largo[j]); mn <- min(largo[i], largo[j])
      sim <- 1 - d[i, j] / mx
      por_lev <- mn >= min_largo && sim >= umbral
      corto <- if (largo[i] <= largo[j]) u[i] else u[j]
      largo_s <- if (largo[i] <= largo[j]) u[j] else u[i]
      por_prefijo <- mn >= min_prefijo && startsWith(largo_s, corto)
      if (por_lev || por_prefijo) {
        ri <- raiz(i); rj <- raiz(j)
        if (ri != rj) padre[rj] <- ri
      }
    }
  }
  grupo <- vapply(seq_len(n), raiz, integer(1))
  # canónica del grupo: mayor prioridad (semilla del Taller 1), luego la más frecuente
  frec <- table(clave)
  prio <- tapply(prioridad, clave, max)
  canon_clave <- vapply(seq_len(n), function(i) {
    miembros <- u[grupo == grupo[i]]
    o <- order(-prio[miembros], -as.integer(frec[miembros]), nchar(miembros), miembros)
    miembros[o[1]]
  }, character(1))
  forma_de_clave <- tapply(formas, clave, function(f) names(sort(table(f), decreasing = TRUE))[1])
  distinta <- u != canon_clave
  distancia <- rep(NA_real_, n); similitud <- rep(NA_real_, n); regla <- rep(NA_character_, n)
  for (i in which(distinta)) {
    distancia[i] <- as.numeric(utils::adist(u[i], canon_clave[i]))
    similitud[i] <- round(1 - distancia[i] / max(nchar(u[i]), nchar(canon_clave[i])), 3)
    corto <- min(nchar(u[i]), nchar(canon_clave[i]))
    pref <- startsWith(u[i], canon_clave[i]) || startsWith(canon_clave[i], u[i])
    regla[i] <- if (corto >= min_largo && similitud[i] >= umbral) "levenshtein"
                else if (pref && corto >= min_prefijo) "prefijo" else "transitiva"
  }
  data.frame(forma = u, clave_canonica = canon_clave,
             canonica = unname(forma_de_clave[canon_clave]),
             regla = regla, distancia = distancia, similitud = similitud,
             stringsAsFactors = FALSE)
}

# Gazetteer construido con el corpus:
#   - semillas: diccionarios del Taller 1 (MARCAS_COMERCIALES, LABORATORIOS), con sus regex;
#   - primera palabra de los nombres que no es principio activo ni descriptor
#     ("Rinolast Fexofenadina..." -> Rinolast);
#   - proveedores/laboratorios de la ficha técnica (Farmatodo y La Rebaja).
# Luego se unifican las variantes con unificar_marcas().
construir_gazetteer <- function(nombres, proveedores, semillas, palabras_no_marca = character(0),
                                regex_no_marca = NULL, umbral = 0.88) {
  semillas$fuente <- "taller1"
  nom_norm <- normalizar_texto_t4(nombres, "puntuacion")
  primera <- stri_extract_first_regex(nom_norm, "^[a-z][a-z0-9]*")
  primera[is.na(primera)] <- ""
  conocidas <- function(x) {
    hit <- rep(FALSE, length(x))
    for (p in semillas$patron) hit <- hit | stri_detect_regex(x, p)
    hit
  }
  cand <- unique(primera[nchar(primera) >= 3 & !stri_detect_regex(primera, "\\d") &
                            !(primera %in% palabras_no_marca)])
  if (!is.null(regex_no_marca)) cand <- cand[!stri_detect_regex(cand, regex_no_marca)]
  cand <- cand[!conocidas(cand)]
  nuevas_marca <- data.frame(patron = paste0("\\b", escapar_regex(cand), "\\b"),
                             canonica = stri_trans_totitle(cand), tipo = rep("marca", length(cand)),
                             fuente = rep("corpus_primer_token", length(cand)), stringsAsFactors = FALSE)
  prov <- unique(limpiar_proveedor(proveedores[!is.na(proveedores)]))
  prov <- prov[nchar(prov) >= 3]
  prov <- prov[!conocidas(prov)]
  nuevas_lab <- data.frame(patron = paste0("\\b", escapar_regex(prov), "\\b"),
                           canonica = stri_trans_totitle(prov), tipo = rep("laboratorio", length(prov)),
                           fuente = rep("corpus_proveedor", length(prov)), stringsAsFactors = FALSE)
  gaz <- rbind(semillas[, c("patron", "canonica", "tipo", "fuente")], nuevas_marca, nuevas_lab)
  uni <- unificar_marcas(gaz$canonica, prioridad = as.integer(gaz$fuente == "taller1"), umbral = umbral)
  gaz$canonica <- uni$canonica[match(compactar(gaz$canonica), uni$forma)]
  gaz$clave_marca <- compactar(gaz$canonica)
  gaz$n_anuncios <- vapply(gaz$patron, function(p) sum(stri_detect_regex(nom_norm, p)), integer(1))
  rownames(gaz) <- NULL
  list(gazetteer = gaz, fusiones = uni[!is.na(uni$regla), ])
}

# Primera coincidencia del gazetteer: marca comercial antes que laboratorio,
# luego la que aparece antes en el texto y luego la más larga.
detectar_marca <- function(texto, gaz) {
  n <- length(texto)
  mejor <- rep(NA_character_, n)
  clave <- rep(Inf, n)
  if (n == 0 || is.null(gaz) || nrow(gaz) == 0) return(mejor)
  texto[is.na(texto)] <- ""
  for (j in seq_len(nrow(gaz))) {
    loc <- stri_locate_first_regex(texto, gaz$patron[j])
    ok <- !is.na(loc[, 1])
    if (!any(ok)) next
    k <- (if (gaz$tipo[j] == "marca") 0 else 1e6) + loc[, 1] * 1000 - (loc[, 2] - loc[, 1])
    gana <- ok & k < clave
    mejor[gana] <- gaz$canonica[j]
    clave[gana] <- k[gana]
  }
  mejor
}

# =====================================================================
# 4. EXTRACCIÓN DE ATRIBUTOS CON REGLAS
# =====================================================================

FORMAS_UNIDAD <- c(tableta = "tableta", capsula = "capsula", sobre = "sobre", unidad = "unidad",
                   ampolla = "ampolla", ampollas = "ampolla", vial = "unidad", viales = "unidad",
                   parche = "unidad", parches = "unidad", jeringa = "unidad", jeringas = "unidad",
                   chicle = "unidad", chicles = "unidad", ovulo = "unidad", ovulos = "unidad",
                   frasquito = "unidad")
RX_FORMAS <- paste(names(FORMAS_UNIDAD)[order(-nchar(names(FORMAS_UNIDAD)))], collapse = "|")
RX_DOSIS <- "dosis|puff|inhalaciones|pulsaciones|atomizaciones|aplicaciones"
RX_ENVASES <- "(?:cajas?|frascos?|envases?|tubos?|latas?|potes?|botellas?|unidad|blister)"

forma_presente <- function(s) {
  f <- stri_extract_first_regex(s, paste0("\\b(?:", RX_FORMAS, ")\\b"))
  if (is.na(f)) NA_character_ else unname(FORMAS_UNIDAD[f])
}

# Contenido de UN texto normalizado hasta "sinonimos".
# Devuelve valor (en mL, g o unidad), unidad, n (unidades del paquete) y tipo
# (tableta, capsula, sobre, dosis, ampolla, unidad) cuando la unidad es "unidad".
#   "pack x3 de 200g"      -> 600 g, n = 3
#   "2 unidad de 400g"     -> 800 g, n = 2
#   "caja x30 tableta"     -> 30 unidad (tableta), n = 30
#   "frasco x120ml"        -> 120 mL, n = 1
#   "inhalador x200 dosis" -> 200 unidad (dosis), n = 1
contenido_desde_texto <- function(t) {
  vacio <- list(valor = NA_real_, unidad = NA_character_, n = NA_integer_, tipo = NA_character_)
  if (is.na(t) || !nzchar(t)) return(vacio)
  # las concentraciones (8mg/5ml, 25/125, 500 + 2 + 10mg) no son contenido
  s <- stri_replace_all_regex(t, "\\S*\\d\\S*/\\S*", " ")
  s <- stri_replace_all_regex(s, "(?:\\d+(?:\\.\\d+)?\\s*\\+\\s*)+\\d+(?:\\.\\d+)?\\S*", " ")
  mult <- 1
  m <- stri_match_first_regex(s, paste0("\\b(?:pack|paquete|kit|combo)\\s*(?:de|por)?\\s*x?(\\d{1,2})\\b",
                                        "(?!\\s*(?:", RX_FORMAS, "|", RX_DOSIS, ")\\b)"))
  if (!is.na(m[1, 1])) {
    mult <- as.numeric(m[1, 2])
    s <- stri_replace_first_fixed(s, m[1, 1], " ")
  }
  # N envases de un volumen o peso: "2 frascos de 120ml", "2 cajas x50g", "120ml x2"
  m <- stri_match_first_regex(s, paste0("\\b(\\d{1,2})\\s*", RX_ENVASES, "?\\s*(?:x|de|por)\\s*x?",
                                        "(\\d+(?:\\.\\d+)?)(ml|g)\\b"))
  if (!is.na(m[1, 1]) && as.numeric(m[1, 2]) >= 2) {
    n <- as.numeric(m[1, 2]) * mult
    return(list(valor = as.numeric(m[1, 3]) * n, unidad = if (m[1, 4] == "ml") "mL" else "g",
                n = as.integer(n), tipo = NA_character_))
  }
  m <- stri_match_first_regex(s, paste0("\\b(\\d+(?:\\.\\d+)?)(ml|g)\\s*x(\\d{1,2})\\b(?!\\s*(?:",
                                        RX_FORMAS, ")\\b)"))
  if (!is.na(m[1, 1]) && as.numeric(m[1, 4]) >= 2) {
    n <- as.numeric(m[1, 4]) * mult
    return(list(valor = as.numeric(m[1, 2]) * n, unidad = if (m[1, 3] == "ml") "mL" else "g",
                n = as.integer(n), tipo = NA_character_))
  }
  # dosis de inhaladores y aerosoles
  d <- stri_match_all_regex(s, paste0("\\bx?(\\d+)\\s*(?:", RX_DOSIS, ")\\b"))[[1]]
  if (!is.na(d[1, 1])) {
    v <- max(as.numeric(d[, 2]))
    if (v > 1) return(list(valor = v * mult, unidad = "unidad", n = as.integer(mult), tipo = "dosis"))
  }
  # conteo de tabletas, cápsulas, sobres...: "x30 tableta", "tableta x30"
  a <- stri_match_all_regex(s, paste0("\\bx?(\\d+)\\s*(", RX_FORMAS, ")\\b"))[[1]]
  b <- stri_match_all_regex(s, paste0("\\b(", RX_FORMAS, ")\\s*x(\\d+)\\b"))[[1]]
  cand <- rbind(if (!is.na(a[1, 1])) data.frame(v = as.numeric(a[, 2]), f = a[, 3], stringsAsFactors = FALSE),
                if (!is.na(b[1, 1])) data.frame(v = as.numeric(b[, 3]), f = b[, 2], stringsAsFactors = FALSE))
  vol <- stri_match_all_regex(s, "(?<![\\d.])(\\d+(?:\\.\\d+)?)(ml|g)\\b")[[1]]
  hay_vol <- !is.na(vol[1, 1])
  if (!is.null(cand)) cand <- cand[cand$v > 0, , drop = FALSE]
  if (!is.null(cand) && nrow(cand) > 0) {
    i <- which.max(cand$v)
    v <- cand$v[i]
    if (!(v == 1 && hay_vol && mult == 1)) {
      tipo <- unname(FORMAS_UNIDAD[cand$f[i]])
      if (tipo == "unidad" && stri_detect_regex(s, "\\bsobre\\b|granulad")) tipo <- "sobre"
      return(list(valor = v * mult, unidad = "unidad", n = as.integer(v * mult), tipo = tipo))
    }
  }
  # "caja x12", "blister x10" sin la palabra de la forma
  m <- stri_match_first_regex(s, "\\b(?:caja|blister|estuche|empaque|paquete|display|sobre)\\s*x?(\\d+)\\b")
  if (!is.na(m[1, 1]) && !(as.numeric(m[1, 2]) == 1 && hay_vol)) {
    v <- as.numeric(m[1, 2]) * mult
    tipo <- forma_presente(s)
    if (is.na(tipo) && stri_detect_regex(s, "\\bsobre\\b")) tipo <- "sobre"
    return(list(valor = v, unidad = "unidad", n = as.integer(v), tipo = tipo))
  }
  # un sobre suelto ("sobre x3g" = 1 sobre de 3 g)
  if (stri_detect_regex(s, "\\bsobre\\b") && (!hay_vol || all(vol[, 3] == "g"))) {
    return(list(valor = mult, unidad = "unidad", n = as.integer(mult), tipo = "sobre"))
  }
  if (hay_vol) {
    k <- nrow(vol)
    return(list(valor = as.numeric(vol[k, 2]) * mult, unidad = if (vol[k, 3] == "ml") "mL" else "g",
                n = as.integer(mult), tipo = NA_character_))
  }
  m <- stri_match_first_regex(s, "\\bx(\\d+)\\s*$")
  if (!is.na(m[1, 1])) {
    v <- as.numeric(m[1, 2]) * mult
    return(list(valor = v, unidad = "unidad", n = as.integer(v), tipo = forma_presente(s)))
  }
  if (mult > 1) return(list(valor = mult, unidad = "unidad", n = as.integer(mult), tipo = forma_presente(s)))
  vacio
}

extraer_contenido_t4 <- function(texto, ya_normalizado = FALSE) {
  t <- if (ya_normalizado) as.character(texto) else normalizar_texto_t4(texto, "sinonimos")
  r <- lapply(t, contenido_desde_texto)
  data.frame(contenido_valor = vapply(r, function(z) as.numeric(z$valor), numeric(1)),
             contenido_unidad = vapply(r, function(z) as.character(z$unidad), character(1)),
             n_unidades = vapply(r, function(z) as.integer(z$n), integer(1)),
             tipo_unidad = vapply(r, function(z) as.character(z$tipo), character(1)),
             stringsAsFactors = FALSE)
}

# Concentración: todos los números de expresiones de potencia (120mg, 0.05%,
# 8mg/5ml, 500 + 2 + 10mg, 25/125). Se guarda como conjunto "2|5|500".
extraer_concentracion <- function(t) {
  pats <- c("(?:\\d+(?:\\.\\d+)?\\s*\\+\\s*)+\\d+(?:\\.\\d+)?(?:mg|mcg|g|%)",
            "\\d+(?:\\.\\d+)?(?:mg|mcg|g|%|ui)?/\\d+(?:\\.\\d+)?(?:mg|mcg|g|ml|%|ul)?(?:/\\d+(?:\\.\\d+)?(?:mg|mcg|ml)?)?",
            "(?<![\\d.])\\d+(?:\\.\\d+)?(?:mg|mcg|ui|%)(?![a-z0-9])")
  vapply(as.character(t), function(s) {
    if (is.na(s)) return("")
    nums <- character(0)
    for (p in pats) {
      m <- stri_extract_all_regex(s, p)[[1]]
      m <- m[!is.na(m)]
      if (length(m)) nums <- c(nums, unlist(stri_extract_all_regex(m, "\\d+(?:\\.\\d+)?")))
      s <- stri_replace_all_regex(s, p, " ")
    }
    if (length(nums) == 0) return("")
    v <- sort(unique(as.numeric(nums)))
    paste(vapply(v, fmt_num, character(1)), collapse = "|")
  }, character(1), USE.NAMES = FALSE)
}

PRINCIPIOS_ACTIVOS <- c(
  "loratadina", "desloratadina", "cetirizina", "levocetirizina", "fexofenadina", "bilastina",
  "rupatadina", "ebastina", "ketotifeno", "clorfeniramina", "dexclorfeniramina", "difenhidramina",
  "hidroxicina", "ciproheptadina", "acetaminofen", "ibuprofeno", "fenilefrina", "pseudoefedrina",
  "oximetazolina", "xilometazolina", "nafazolina", "acetilcisteina", "ambroxol", "bromhexina",
  "guaifenesina", "dextrometorfano", "carbocisteina", "dihidrocodeina", "hedera", "montelukast",
  "budesonida", "fluticasona", "salbutamol", "beclometasona", "mometasona", "ipratropio",
  "tiotropio", "formoterol", "salmeterol", "olopatadina", "azelastina", "benzocaina",
  "cetilpiridinio", "cafeina", "teofilina", "indacaterol", "glicopirronio", "vilanterol",
  "umeclidinio", "mepolizumab", "omalizumab", "erdosteina", "cloperastina", "dropropizina",
  "terbutalina", "aminofilina", "ciclesonida", "triamcinolona", "doxofilina", "acebrofilina")
SABORES <- c("limon", "panela", "miel", "naranja", "cereza", "menta", "mentol", "eucalipto",
             "fresa", "uva", "mora", "jengibre", "manzanilla", "canela", "mandarina", "maracuya",
             "frutos", "chocolate", "vainilla", "durazno", "pina", "frambuesa", "tutti")
MODIFICADORES <- c("noche", "dia", "forte", "plus", "max", "extra", "d", "duo", "ns", "sinus",
                   "fast", "total", "f", "flem")
POBLACION_PEDIATRICA <- c("pediatrico", "junior", "jr", "bebe", "bebes", "lactante", "lactantes")

conjunto_tokens <- function(t, lista) {
  vapply(stri_split_fixed(as.character(t), " ", omit_empty = TRUE), function(w) {
    paste(sort(unique(w[w %in% lista])), collapse = "|")
  }, character(1))
}

texto_variante <- function(concentracion, sabor, poblacion, modificadores) {
  if (length(concentracion) == 0) return(character(0))
  partes <- cbind(ifelse(nzchar(concentracion), paste0("conc. ", gsub("|", "/", concentracion, fixed = TRUE)), ""),
                  gsub("|", " ", sabor, fixed = TRUE),
                  ifelse(is.na(poblacion), "", poblacion),
                  gsub("|", " ", modificadores, fixed = TRUE))
  v <- apply(partes, 1, function(p) paste(p[nzchar(p)], collapse = "; "))
  v[!nzchar(v)] <- NA_character_
  v
}

texto_presentacion <- function(valor, unidad, n, tipo) {
  ifelse(is.na(valor), NA_character_,
         ifelse(unidad == "unidad",
                paste(vapply(valor, fmt_num, character(1)), ifelse(is.na(tipo), "unidad", tipo)),
                ifelse(!is.na(n) & n > 1,
                       paste0(n, " x ", vapply(valor / pmax(n, 1), fmt_num, character(1)), " ", unidad,
                              " (", vapply(valor, fmt_num, character(1)), " ", unidad, ")"),
                       paste(vapply(valor, fmt_num, character(1)), unidad))))
}

# Atributos de todos los anuncios. corpus: salida de componer_corpus() con
# marca_taller1 (campo del Taller 1 que traía la marca reportada por el sitio).
extraer_atributos <- function(corpus, gaz) {
  t_attr <- normalizar_texto_t4(unir_campos(corpus$nombre, corpus$presentacion), "sinonimos")
  t_nombre <- normalizar_texto_t4(corpus$nombre, "puntuacion")
  marca <- detectar_marca(t_nombre, gaz)
  fuente <- ifelse(is.na(marca), NA_character_, "nombre")
  falta <- is.na(marca)
  if (any(falta) && "proveedor" %in% names(corpus)) {
    m2 <- detectar_marca(limpiar_proveedor(corpus$proveedor[falta]), gaz)
    m2[is.na(corpus$proveedor[falta])] <- NA
    marca[falta] <- m2
    fuente[falta][!is.na(m2)] <- "proveedor"
  }
  falta <- is.na(marca)
  if (any(falta) && "marca_taller1" %in% names(corpus)) {
    t1 <- corpus$marca_taller1[falta]
    m3 <- detectar_marca(normalizar_texto_t4(t1, "puntuacion"), gaz)
    m3 <- ifelse(is.na(m3), t1, m3)
    marca[falta] <- m3
    fuente[falta][!is.na(m3)] <- "campo_marca_taller1"
  }
  cont <- extraer_contenido_t4(t_attr, ya_normalizado = TRUE)
  conc <- extraer_concentracion(t_attr)
  pa <- conjunto_tokens(t_attr, PRINCIPIOS_ACTIVOS)
  sab <- conjunto_tokens(t_attr, SABORES)
  ped <- conjunto_tokens(t_attr, POBLACION_PEDIATRICA)
  adu <- conjunto_tokens(t_attr, "adulto")
  pob <- ifelse(nzchar(ped), "pediatrico", ifelse(nzchar(adu), "adulto", NA_character_))
  mods <- conjunto_tokens(t_attr, MODIFICADORES)
  unidad_precio <- ifelse(cont$contenido_unidad == "unidad",
                          ifelse(is.na(cont$tipo_unidad), "unidad", cont$tipo_unidad),
                          cont$contenido_unidad)
  data.frame(
    id_anuncio = corpus$id_anuncio, comercio = corpus$comercio,
    marca = marca, clave_marca = compactar(marca), marca_fuente = fuente,
    cont, unidad_precio = unidad_precio,
    presentacion_extraida = texto_presentacion(cont$contenido_valor, cont$contenido_unidad,
                                               cont$n_unidades, cont$tipo_unidad),
    concentracion = conc, principio_activo = pa, sabor = sab, poblacion = pob,
    modificadores = mods, variante = texto_variante(conc, sab, pob, mods),
    stringsAsFactors = FALSE
  )
}

# =====================================================================
# 5. REPRESENTACIÓN VECTORIAL E ÍNDICE
# =====================================================================

contar_terminos <- function(tokens_lista, vocab = NULL) {
  n <- length(tokens_lista)
  i <- rep.int(seq_len(n), lengths(tokens_lista))
  t <- unlist(tokens_lista, use.names = FALSE)
  if (is.null(t)) t <- character(0)
  if (is.null(vocab)) vocab <- sort(unique(t))
  j <- match(t, vocab)
  ok <- !is.na(j)
  sparseMatrix(i = i[ok], j = j[ok], x = rep(1, sum(ok)), dims = c(n, length(vocab)))
}

frecuencia_documental <- function(m) as.numeric(colSums(m > 0))
idf_suave <- function(df, N) log((1 + N) / (1 + df)) + 1

normalizar_filas <- function(m) {
  nr <- sqrt(as.numeric(rowSums(m^2)))
  nr[nr == 0] <- 1
  Diagonal(x = 1 / nr) %*% m
}

# TF sublineal (1 + log tf) por IDF suavizado, filas con norma L2 = 1.
ponderar_tfidf <- function(m, idf) {
  m <- as(m, "CsparseMatrix")
  if (length(m@x)) m@x <- 1 + log(m@x)
  normalizar_filas(m %*% Diagonal(x = idf))
}

pesos_bm25 <- function(m, k1 = 1.2, b = 0.75) {
  N <- nrow(m)
  df <- frecuencia_documental(m)
  idf <- log(1 + (N - df + 0.5) / (df + 0.5))
  dl <- as.numeric(rowSums(m))
  avgdl <- mean(dl)
  mt <- as(as(m, "CsparseMatrix"), "TsparseMatrix")
  d <- mt@i + 1L
  t <- mt@j + 1L
  tf <- mt@x
  w <- idf[t] * tf * (k1 + 1) / (tf + k1 * (1 - b + b * dl[d] / avgdl))
  list(W = sparseMatrix(i = d, j = t, x = w, dims = dim(m)), idf = idf, avgdl = avgdl)
}

filtrar_vocabulario <- function(m, vocab, min_df = 1, max_prop = 1, conservar = NULL) {
  df <- frecuencia_documental(m)
  keep <- df >= min_df & df <= max_prop * nrow(m)
  if (!is.null(conservar)) keep <- keep | (vocab %in% conservar & df > 0)
  list(m = m[, keep, drop = FALSE], vocab = vocab[keep], df = df[keep])
}

proporcion_no_cero <- function(m) length(m@x) / (as.numeric(nrow(m)) * ncol(m))

# Índice precalculado del buscador. Se guarda en objetos/indice_texto.rds y la
# app lo carga una vez: no reconstruye vocabulario ni matrices en cada búsqueda.
construir_indice <- function(corpus, atributos, gaz, min_df_bigramas = 2, min_df_char = 2,
                             k1 = 1.2, b = 0.75) {
  ids <- corpus$id_anuncio
  N <- length(ids)
  tok <- tokenizar(corpus$doc_busqueda, "stemming")

  # palabras: unigramas + bigramas (los bigramas con df >= min_df_bigramas)
  vocab_uni <- sort(unique(unlist(tok, use.names = FALSE)))
  uni <- contar_terminos(tok, vocab_uni)
  big_tok <- lapply(tok, bigramas)
  vocab_big <- sort(unique(unlist(big_tok, use.names = FALSE)))
  mb <- contar_terminos(big_tok, vocab_big)
  fb <- filtrar_vocabulario(mb, vocab_big, min_df = min_df_bigramas)
  m_pal <- cbind(uni, fb$m)
  vocab_pal <- c(vocab_uni, fb$vocab)
  idf_pal <- idf_suave(frecuencia_documental(m_pal), N)
  X_tfidf <- ponderar_tfidf(m_pal, idf_pal)

  # BM25 sobre unigramas
  bm <- pesos_bm25(uni, k1 = k1, b = b)

  # n-gramas de caracteres (3 a 5) de los tokens
  chr <- ngramas_caracteres(tok)
  vocab_chr <- sort(unique(unlist(chr, use.names = FALSE)))
  mc <- contar_terminos(chr, vocab_chr)
  fc <- filtrar_vocabulario(mc, vocab_chr, min_df = min_df_char)
  idf_chr <- idf_suave(fc$df, N)
  X_char <- ponderar_tfidf(fc$m, idf_chr)

  # vocabulario para corregir la consulta: tokens del corpus antes de stopwords
  t_corr <- unlist(lapply(tokenizar(corpus$doc_busqueda, "sinonimos"), unique), use.names = FALSE)
  t_corr <- t_corr[nchar(t_corr) >= 3 & !stri_detect_regex(t_corr, "\\d")]
  vc <- table(t_corr)
  vocab_corr <- setNames(as.integer(vc), names(vc))
  extra <- setdiff(c(names(SINONIMOS), unname(SINONIMOS)), names(vocab_corr))
  vocab_corr <- c(vocab_corr, setNames(rep(1L, length(extra)), extra))

  protegidas <- unique(c(gaz$clave_marca,
                         unlist(tokenizar(gaz$canonica, "puntuacion"), use.names = FALSE)))
  protegidas <- protegidas[nchar(protegidas) >= 2]

  a <- atributos[match(ids, atributos$id_anuncio), ]
  list(
    ids = ids, comercio = corpus$comercio, fecha = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
    vocab_palabras = vocab_pal, idf_palabras = idf_pal, X_tfidf = X_tfidf,
    n_unigramas = length(vocab_uni), n_bigramas = length(fb$vocab),
    vocab_uni = vocab_uni, W_bm25 = bm$W, idf_bm25 = bm$idf, avgdl = bm$avgdl, k1 = k1, b = b,
    vocab_char = fc$vocab, idf_char = idf_chr, X_char = X_char,
    vocab_correccion = vocab_corr, protegidas = protegidas,
    atributos = a[, c("id_anuncio", "marca", "clave_marca", "contenido_valor", "contenido_unidad",
                      "n_unidades", "tipo_unidad")],
    gazetteer = gaz[, c("patron", "canonica", "tipo", "clave_marca")],
    pesos_hibrida = c(char = 0.6, bm25 = 0.4, marca = 0.10, contenido = 0.15),
    parametros = list(min_df_bigramas = min_df_bigramas, min_df_char = min_df_char,
                      n_char = c(3, 5))
  )
}

resumen_representaciones <- function(indice) {
  f <- function(nombre, m, vocab, filtro) {
    data.frame(representacion = nombre, documentos = nrow(m), dimension = ncol(m),
               no_cero = length(m@x), proporcion_no_cero = round(proporcion_no_cero(m), 5),
               terminos_por_documento = round(length(m@x) / nrow(m), 1),
               filtrado = filtro, stringsAsFactors = FALSE)
  }
  rbind(
    f("TF-IDF palabras (unigramas + bigramas)", indice$X_tfidf, indice$vocab_palabras,
      paste0("unigramas sin filtro (", indice$n_unigramas, "); bigramas con df >= ",
             indice$parametros$min_df_bigramas, " (", indice$n_bigramas, ")")),
    f("BM25 (unigramas)", indice$W_bm25, indice$vocab_uni, "sin filtro"),
    f("TF-IDF n-gramas de caracteres (3-5)", indice$X_char, indice$vocab_char,
      paste0("df >= ", indice$parametros$min_df_char))
  )
}

# =====================================================================
# 6. CORRECCIÓN DE LA CONSULTA
# =====================================================================

# Palabras válidas del español que no están en el corpus y no se corrigen.
PALABRAS_COMUNES <- c("remedio", "remedios", "medicamento", "medicina", "algo", "bueno", "barato",
                      "barata", "mejor", "precio", "dolor", "cabeza", "garganta", "nariz", "tapada",
                      "congestion", "fiebre", "seca", "humeda", "flema", "flemas", "alergia",
                      "alergias", "gripa", "resfriado", "tos", "nino", "bebe", "adulto", "solar",
                      "protector", "crema", "bloqueador", "shampoo", "champu", "vitamina",
                      "pastilla", "pastillas", "jarabe", "gotas", "spray", "nasal", "ojos")

# Corrige cada palabra de la consulta con la distancia de Levenshtein frente al
# vocabulario del corpus. NO se corrigen: palabras del vocabulario, marcas del
# gazetteer, tokens con números, palabras de menos de 4 letras, stopwords y
# palabras comunes. Distancia máxima: 1 para 4-5 letras, 2 para 6 o más.
# Empates: la palabra con más documentos en el corpus.
corregir_tokens <- function(toks, vocab, protegidas = character(0)) {
  palabras <- names(vocab)
  frec <- unname(vocab)
  nuevos <- toks
  cambios <- data.frame(original = character(0), corregida = character(0), distancia = integer(0),
                        stringsAsFactors = FALSE)
  sin_dig <- !stri_detect_regex(palabras, "\\d")
  for (k in seq_along(toks)) {
    w <- toks[k]
    if (nchar(w) < 4 || stri_detect_regex(w, "\\d") || w %in% palabras || w %in% protegidas ||
        w %in% STOPWORDS_ES || w %in% PALABRAS_COMUNES || w %in% PALABRAS_PROTEGIDAS) next
    sel <- sin_dig & abs(nchar(palabras) - nchar(w)) <= 2
    if (!any(sel)) next
    cand <- palabras[sel]
    d <- as.integer(utils::adist(w, cand))
    dmax <- if (nchar(w) <= 5) 1L else 2L
    ok <- d <= dmax
    if (!any(ok)) next
    c2 <- cand[ok]; d2 <- d[ok]; f2 <- frec[sel][ok]
    o <- order(d2, -f2, c2)
    nuevos[k] <- c2[o[1]]
    cambios <- rbind(cambios, data.frame(original = w, corregida = c2[o[1]], distancia = d2[o[1]],
                                         stringsAsFactors = FALSE))
  }
  list(tokens = nuevos, cambios = cambios)
}

# Consulta lista para buscar: texto normalizado, corrección, tokens y los
# atributos que se reconocen en ella (marca y contenido).
preparar_consulta <- function(consulta, indice, corregir = TRUE) {
  consulta <- as.character(consulta %||% "")
  base <- normalizar_texto_t4(consulta, "sinonimos")
  toks <- stri_split_fixed(base, " ", omit_empty = TRUE)[[1]]
  corr <- if (corregir && length(toks)) corregir_tokens(toks, indice$vocab_correccion, indice$protegidas)
          else list(tokens = toks, cambios = data.frame(original = character(0), corregida = character(0),
                                                       distancia = integer(0)))
  corregida <- paste(aplicar_sinonimos(corr$tokens), collapse = " ")
  finales <- stri_split_fixed(por_token(por_token(corregida, quitar_stopwords), stem_es_ligero), " ",
                              omit_empty = TRUE)[[1]]
  cont <- contenido_desde_texto(corregida)
  tiene_cont <- stri_detect_regex(corregida, "\\d+(?:\\.\\d+)?(?:ml|g)\\b|\\bx\\d+|\\d+\\s*(?:tableta|capsula|sobre|dosis|unidad)")
  marca <- detectar_marca(normalizar_texto_t4(corregida, "puntuacion"), indice$gazetteer)
  list(original = consulta, normalizada = base, corregida = corregida,
       hubo_correccion = nrow(corr$cambios) > 0, cambios = corr$cambios, tokens = finales,
       vacia = length(finales) == 0,
       atributos = list(clave_marca = if (is.na(marca)) NA_character_ else compactar(marca),
                        marca = marca,
                        contenido_valor = if (tiene_cont) cont$valor else NA_real_,
                        contenido_unidad = if (tiene_cont) cont$unidad else NA_character_))
}

# =====================================================================
# 7. RANKING
# =====================================================================

ESTRATEGIAS <- c("TF-IDF palabras + coseno" = "tfidf", "BM25" = "bm25",
                 "Híbrida (n-gramas de caracteres + BM25 + atributos)" = "hibrida")
UMBRAL_RELEVANCIA <- c(tfidf = 0.05, bm25 = 1e-9, hibrida = 0.12)

vector_consulta <- function(tokens, vocab) {
  j <- match(tokens, vocab)
  j <- j[!is.na(j)]
  if (length(j) == 0) return(NULL)
  tab <- table(j)
  sparseMatrix(i = rep(1L, length(tab)), j = as.integer(names(tab)), x = as.numeric(tab),
               dims = c(1L, length(vocab)))
}

# Producto matriz dispersa x vector de la consulta (n x 1) a vector numérico
a_vector <- function(m) as.vector(as.matrix(m))

coseno_consulta <- function(q, X, idf) {
  if (is.null(q)) return(rep(0, nrow(X)))
  q@x <- 1 + log(q@x)
  q <- normalizar_filas(q %*% Diagonal(x = idf))
  a_vector(X %*% t(q))
}

puntaje_tfidf <- function(tokens, indice) {
  coseno_consulta(vector_consulta(c(tokens, bigramas(tokens)), indice$vocab_palabras),
                  indice$X_tfidf, indice$idf_palabras)
}

puntaje_bm25 <- function(tokens, indice) {
  q <- vector_consulta(unique(tokens), indice$vocab_uni)
  if (is.null(q)) return(rep(0, length(indice$ids)))
  a_vector(indice$W_bm25 %*% t(q))
}

puntaje_char <- function(tokens, indice) {
  coseno_consulta(vector_consulta(ngramas_caracteres(list(tokens))[[1]], indice$vocab_char),
                  indice$X_char, indice$idf_char)
}

# Componentes de la estrategia híbrida (también sirven para explicar un resultado).
componentes_hibrida <- function(prep, indice) {
  p <- indice$pesos_hibrida
  cc <- puntaje_char(prep$tokens, indice)
  bm <- puntaje_bm25(prep$tokens, indice)
  bn <- if (max(bm) > 0) bm / max(bm) else bm
  a <- indice$atributos
  q <- prep$atributos
  b_marca <- if (!is.na(q$clave_marca)) as.numeric(!is.na(a$clave_marca) & a$clave_marca == q$clave_marca) else rep(0, nrow(a))
  b_cont <- if (!is.na(q$contenido_valor)) {
    as.numeric(!is.na(a$contenido_valor) & a$contenido_unidad == q$contenido_unidad &
                 abs(a$contenido_valor - q$contenido_valor) <= 0.02 * pmax(a$contenido_valor, q$contenido_valor))
  } else rep(0, nrow(a))
  b_cont[is.na(b_cont)] <- 0
  data.frame(char = cc, bm25 = bm, bm25_norm = bn, bonus_marca = p[["marca"]] * b_marca,
             bonus_contenido = p[["contenido"]] * b_cont,
             total = p[["char"]] * cc + p[["bm25"]] * bn + p[["marca"]] * b_marca + p[["contenido"]] * b_cont)
}

puntajes <- function(prep, indice, estrategia) {
  switch(estrategia,
         tfidf = puntaje_tfidf(prep$tokens, indice),
         bm25 = puntaje_bm25(prep$tokens, indice),
         hibrida = {
           h <- componentes_hibrida(prep, indice)
           # sin ninguna palabra en común, se exige parecido de caracteres alto
           ifelse(h$bm25 > 0 | h$char >= 0.3, h$total, 0)
         },
         stop("Estrategia desconocida: ", estrategia))
}

# Devuelve los anuncios relevantes ordenados (empates: id_anuncio).
# permitidos: ids que dejan pasar los filtros de la app (NULL = todos).
buscar <- function(prep, indice, estrategia = "hibrida", n = 10, permitidos = NULL) {
  vacio <- data.frame(posicion = integer(0), id_anuncio = character(0), puntaje = numeric(0))
  if (is.null(prep) || isTRUE(prep$vacia)) return(vacio)
  s <- puntajes(prep, indice, estrategia)
  ok <- s > UMBRAL_RELEVANCIA[[estrategia]]
  if (!is.null(permitidos)) ok <- ok & indice$ids %in% permitidos
  idx <- which(ok)
  if (length(idx) == 0) return(vacio)
  idx <- idx[order(-s[idx], indice$ids[idx])]
  idx <- head(idx, n)
  data.frame(posicion = seq_along(idx), id_anuncio = indice$ids[idx], puntaje = round(s[idx], 4),
             stringsAsFactors = FALSE)
}

# Marca, entre los resultados relevantes, el menor precio por unidad en cada
# unidad (no se compara un precio por mL con uno por tableta).
marcar_mas_barato <- function(precio_unitario, unidad_precio, relevante = rep(TRUE, length(precio_unitario))) {
  marca <- rep(FALSE, length(precio_unitario))
  ok <- relevante & !is.na(precio_unitario) & !is.na(unidad_precio)
  for (u in unique(unidad_precio[ok])) {
    sel <- which(ok & unidad_precio == u)
    if (length(sel) >= 1) marca[sel[precio_unitario[sel] == min(precio_unitario[sel])]] <- TRUE
  }
  marca
}

# =====================================================================
# 8. EMPAREJAMIENTO ENTRE COMERCIOS
# =====================================================================

vacio_si_na <- function(x) { x <- as.character(x); x[is.na(x)] <- ""; x }

conjuntos_compatibles <- function(x, y, modo = c("subconjunto", "interseccion")) {
  modo <- match.arg(modo)
  sx <- strsplit(vacio_si_na(x), "|", fixed = TRUE)
  sy <- strsplit(vacio_si_na(y), "|", fixed = TRUE)
  vapply(seq_along(sx), function(i) {
    p <- sx[[i]]; q <- sy[[i]]
    if (length(p) == 0 || length(q) == 0) return(TRUE)
    if (modo == "subconjunto") all(p %in% q) || all(q %in% p) else length(intersect(p, q)) > 0
  }, logical(1))
}

# Reglas de "misma presentación". Devuelve el primer motivo que falla o NA si
# el par es compatible. a y b: data.frames de atributos con el mismo número de filas.
motivo_incompatible <- function(a, b, tolerancia = 0.02) {
  n <- nrow(a)
  motivo <- rep(NA_character_, n)
  poner <- function(cond, texto) {
    cond[is.na(cond)] <- FALSE
    sel <- is.na(motivo) & cond
    motivo[sel] <<- texto
  }
  poner(is.na(a$clave_marca) | is.na(b$clave_marca) | !nzchar(vacio_si_na(a$clave_marca)), "marca desconocida")
  poner(a$clave_marca != b$clave_marca, "marca distinta")
  poner(is.na(a$contenido_valor) | is.na(b$contenido_valor), "contenido desconocido")
  poner(a$contenido_unidad != b$contenido_unidad |
          abs(a$contenido_valor - b$contenido_valor) > tolerancia * pmax(a$contenido_valor, b$contenido_valor),
        "contenido distinto")
  poner(a$contenido_unidad %in% c("mL", "g") & a$n_unidades != b$n_unidades, "número de unidades distinto")
  poner(!conjuntos_compatibles(a$principio_activo, b$principio_activo, "interseccion"), "principio activo distinto")
  poner(!conjuntos_compatibles(a$concentracion, b$concentracion, "subconjunto"), "concentración distinta")
  poner(!conjuntos_compatibles(a$sabor, b$sabor, "subconjunto"), "sabor distinto")
  poner((a$poblacion %in% "pediatrico" & b$poblacion %in% "adulto") |
          (a$poblacion %in% "adulto" & b$poblacion %in% "pediatrico"), "población distinta")
  poner(vacio_si_na(a$modificadores) != vacio_si_na(b$modificadores), "variante distinta (noche, día, forte...)")
  motivo
}

clave_par <- function(a, b) ifelse(a < b, paste(a, b, sep = "~"), paste(b, a, sep = "~"))

# Matrices de similitud para el emparejamiento: TF-IDF de n-gramas de
# caracteres y de palabras sobre nombre + presentación (los mismos campos en
# los tres comercios).
representacion_emparejamiento <- function(textos, min_df_char = 2) {
  tok <- tokenizar(textos, "stemming")
  vw <- sort(unique(unlist(tok, use.names = FALSE)))
  mw <- contar_terminos(tok, vw)
  Xw <- ponderar_tfidf(mw, idf_suave(frecuencia_documental(mw), length(textos)))
  chr <- ngramas_caracteres(tok)
  vc <- sort(unique(unlist(chr, use.names = FALSE)))
  mc <- contar_terminos(chr, vc)
  fc <- filtrar_vocabulario(mc, vc, min_df = min_df_char)
  Xc <- ponderar_tfidf(fc$m, idf_suave(fc$df, length(textos)))
  list(Xw = Xw, Xc = Xc, dim_palabras = ncol(Xw), dim_char = ncol(Xc))
}

# Coseno entre las filas ia[k] e ib[k] (filas con norma 1), por bloques para no
# crear matrices grandes.
similitud_filas <- function(X, ia, ib, bloque = 4000) {
  out <- numeric(length(ia))
  if (length(ia) == 0) return(out)
  for (s in seq(1, length(ia), by = bloque)) {
    e <- min(length(ia), s + bloque - 1)
    out[s:e] <- as.numeric(rowSums(X[ia[s:e], , drop = FALSE] * X[ib[s:e], , drop = FALSE]))
  }
  out
}

# Todos los pares de anuncios de comercios distintos con la misma marca, con
# su motivo de rechazo (NA = compatible) y su similitud textual:
#   similitud = alfa * coseno(n-gramas de caracteres) + (1 - alfa) * coseno(palabras)
# Los pares de marcas distintas (o desconocidas) ya fallan la primera regla.
pares_candidatos <- function(atr, repr, alfa = 0.5) {
  atr$fila <- seq_len(nrow(atr))
  x <- atr[!is.na(atr$clave_marca) & nzchar(atr$clave_marca), c("fila", "comercio", "clave_marca")]
  p <- merge(x, x, by = "clave_marca", suffixes = c("_a", "_b"))
  p <- p[p$comercio_a < p$comercio_b, ]
  if (nrow(p) == 0) return(data.frame())
  a <- atr[p$fila_a, ]
  b <- atr[p$fila_b, ]
  sc <- similitud_filas(repr$Xc, p$fila_a, p$fila_b)
  sw <- similitud_filas(repr$Xw, p$fila_a, p$fila_b)
  data.frame(id_a = a$id_anuncio, id_b = b$id_anuncio, comercio_a = a$comercio, comercio_b = b$comercio,
             sim_char = round(sc, 4), sim_palabras = round(sw, 4),
             similitud = round(alfa * sc + (1 - alfa) * sw, 4),
             motivo = motivo_incompatible(a, b), stringsAsFactors = FALSE)
}

# Propuesta: pares compatibles con similitud >= umbral en los que cada anuncio
# es el MEJOR del otro en ese comercio (mejor mutuo; uno a uno por comercio).
proponer_pares <- function(pares, umbral) {
  if (nrow(pares) == 0) return(pares)
  cand <- pares[is.na(pares$motivo) & pares$similitud >= umbral, ]
  if (nrow(cand) == 0) return(cand)
  cand <- cand[order(-cand$similitud, cand$id_a, cand$id_b), ]
  mejor_a <- !duplicated(paste(cand$id_a, cand$comercio_b))
  mejor_b <- !duplicated(paste(cand$id_b, cand$comercio_a))
  out <- cand[mejor_a & mejor_b, ]
  rownames(out) <- NULL
  out
}

# Precisión, exhaustividad y F1 frente a la referencia. Un par propuesto se
# puede evaluar si está en la referencia o si alguno de sus anuncios tiene
# referencia conocida en ese otro comercio (comparable o EAN en ambos).
evaluar_pares <- function(propuestos, referencia, evaluable_fun) {
  clave_ref <- clave_par(referencia$id_a, referencia$id_b)
  if (nrow(propuestos) == 0) {
    return(data.frame(propuestos = 0, evaluables = 0, verdaderos_positivos = 0,
                      precision = NA_real_, exhaustividad = 0, f1 = 0))
  }
  k <- clave_par(propuestos$id_a, propuestos$id_b)
  en_ref <- k %in% clave_ref
  ev <- en_ref | evaluable_fun(propuestos$id_a, propuestos$id_b)
  tp <- sum(en_ref)
  prec <- if (sum(ev) > 0) tp / sum(ev) else NA_real_
  rec <- tp / length(unique(clave_ref))
  f1 <- if (!is.na(prec) && (prec + rec) > 0) 2 * prec * rec / (prec + rec) else 0
  data.frame(propuestos = nrow(propuestos), evaluables = sum(ev), verdaderos_positivos = tp,
             precision = prec, exhaustividad = rec, f1 = f1)
}

curva_umbral <- function(pares, referencia, evaluable_fun, umbrales = seq(0, 0.9, by = 0.05)) {
  do.call(rbind, lapply(umbrales, function(u) {
    cbind(umbral = u, evaluar_pares(proponer_pares(pares, u), referencia, evaluable_fun))
  }))
}

# Umbral: el mayor cuyo F1 está a menos de 0,01 del F1 máximo (entre dos
# umbrales casi iguales en F1 se prefiere el más exigente: más precisión).
elegir_umbral <- function(curva, tolerancia = 0.01) {
  max(curva$umbral[curva$f1 >= max(curva$f1, na.rm = TRUE) - tolerancia], na.rm = TRUE)
}

# Grupos de anuncios con emparejamientos validados en TODOS los comercios:
# un anuncio por comercio y los pares entre ellos validados.
grupos_validados <- function(pares, comercios) {
  vacio <- data.frame(id_grupo = character(0), id_anuncio = character(0), comercio = character(0))
  if (is.null(pares) || nrow(pares) == 0) return(vacio)
  nodos <- unique(c(pares$id_anuncio_a, pares$id_anuncio_b))
  com <- setNames(c(pares$comercio_a, pares$comercio_b), c(pares$id_anuncio_a, pares$id_anuncio_b))
  padre <- setNames(nodos, nodos)
  raiz <- function(i) { while (padre[[i]] != i) i <- padre[[i]]; i }
  for (r in seq_len(nrow(pares))) {
    x <- raiz(pares$id_anuncio_a[r]); y <- raiz(pares$id_anuncio_b[r])
    if (x != y) padre[[y]] <- x
  }
  g <- vapply(nodos, raiz, character(1))
  claves <- clave_par(pares$id_anuncio_a, pares$id_anuncio_b)
  out <- list()
  for (gr in unique(g)) {
    miembros <- nodos[g == gr]
    cm <- unname(com[miembros])
    if (length(miembros) != length(comercios) || !setequal(cm, comercios) || anyDuplicated(cm)) next
    todos <- combn(miembros, 2, function(z) clave_par(z[1], z[2]))
    if (!all(todos %in% claves)) next
    out[[length(out) + 1]] <- data.frame(id_grupo = NA_character_, id_anuncio = miembros, comercio = cm,
                                         stringsAsFactors = FALSE)
  }
  if (length(out) == 0) return(vacio)
  for (i in seq_along(out)) out[[i]]$id_grupo <- sprintf("EMP_%03d", i)
  do.call(rbind, out)
}

# =====================================================================
# 9. TEMAS: K-MEANS ESFÉRICO SOBRE TF-IDF (COSENO)
# =====================================================================

# Tokens para los temas: sin números ni palabras de empaque (dicen poco del tema).
PALABRAS_EMPAQUE <- c("caja", "frasco", "blister", "unidad", "estuche", "empaque", "paquete",
                      "display", "sobre", "tableta", "capsula", "x", "oral", "recubierta",
                      "recubierto", "solo", "online", "promo", "pague", "lleve", "envase", "lata",
                      "pote", "tubo", "inhalar", "uso")

matriz_temas <- function(textos, min_df = 3, max_prop = 0.5) {
  tok <- tokenizar(textos, "stemming")
  tok <- lapply(tok, function(t) t[!stri_detect_regex(t, "\\d") & nchar(t) >= 3 & !(t %in% PALABRAS_EMPAQUE)])
  vocab <- sort(unique(unlist(tok, use.names = FALSE)))
  m <- contar_terminos(tok, vocab)
  f <- filtrar_vocabulario(m, vocab, min_df = min_df, max_prop = max_prop)
  X <- ponderar_tfidf(f$m, idf_suave(f$df, length(textos)))
  list(X = X, vocab = f$vocab, df = f$df, vacios = as.numeric(rowSums(f$m)) == 0)
}

kmeans_esferico <- function(X, k, n_inicios = 10, iter_max = 100, semilla = 2026) {
  n <- nrow(X)
  mejor <- NULL
  for (s in seq_len(n_inicios)) {
    set.seed(semilla + s)
    C <- as.matrix(X[sample.int(n, k), , drop = FALSE])
    asign <- rep(0L, n)
    for (it in seq_len(iter_max)) {
      sim <- as.matrix(X %*% t(C))
      nueva <- max.col(sim, ties.method = "first")
      if (all(nueva == asign)) break
      asign <- nueva
      G <- sparseMatrix(i = seq_len(n), j = asign, x = rep(1, n), dims = c(n, k))
      C <- as.matrix(t(G) %*% X)
      vacios <- which(rowSums(C) == 0)
      if (length(vacios) > 0) {
        lejos <- order(sim[cbind(seq_len(n), asign)])[seq_along(vacios)]
        C[vacios, ] <- as.matrix(X[lejos, , drop = FALSE])
      }
      C <- C / pmax(sqrt(rowSums(C^2)), 1e-12)
    }
    sim <- as.matrix(X %*% t(C))
    obj <- sum(sim[cbind(seq_len(n), asign)])
    if (is.null(mejor) || obj > mejor$objetivo) mejor <- list(grupos = asign, centros = C, objetivo = obj)
  }
  mejor
}

# Silueta promedio con distancia coseno (1 - similitud). Usa la matriz
# documento-documento solo para esta medida (n de unos cientos).
silueta_coseno <- function(X, grupos, max_docs = 1500, semilla = 2026) {
  n <- nrow(X)
  if (n > max_docs) {
    set.seed(semilla)
    sel <- sort(sample.int(n, max_docs))
    X <- X[sel, , drop = FALSE]; grupos <- grupos[sel]; n <- max_docs
  }
  grupos <- as.integer(factor(grupos))
  k <- max(grupos)
  if (k < 2) return(NA_real_)
  D <- 1 - as.matrix(tcrossprod(X))
  diag(D) <- 0
  G <- sparseMatrix(i = seq_len(n), j = grupos, x = rep(1, n), dims = c(n, k))
  sumas <- as.matrix(D %*% G)
  tam <- as.numeric(colSums(G))
  propio <- sumas[cbind(seq_len(n), grupos)]
  a <- ifelse(tam[grupos] > 1, propio / pmax(tam[grupos] - 1, 1), 0)
  medias <- sweep(sumas, 2, tam, "/")
  medias[cbind(seq_len(n), grupos)] <- Inf
  b <- apply(medias, 1, min)
  s <- ifelse(tam[grupos] > 1, (b - a) / pmax(a, b, 1e-12), 0)
  mean(s)
}

terminos_principales <- function(centros, vocab, n = 8) {
  apply(centros, 1, function(w) paste(vocab[order(-w)][seq_len(min(n, length(w)))], collapse = ", "))
}

# =====================================================================
# 10. MÉTRICAS DEL BUSCADOR
# =====================================================================

# evaluacion: consulta, estrategia, posicion, id_anuncio, relevante (0/1).
# Precision@5 = relevantes entre los 5 primeros / 5 (si devolvió menos de 5,
# los puestos vacíos cuentan como no relevantes). MRR@5 = media de 1/rango del
# primer relevante (0 si no hay). nDCG@5 con ganancia binaria; el ideal usa
# los relevantes encontrados por cualquier estrategia para esa consulta.
metricas_busqueda <- function(evaluacion, k = 5) {
  e <- evaluacion[which(evaluacion$posicion <= k & !is.na(evaluacion$id_anuncio)), ]
  e$relevante <- as.integer(e$relevante)
  r1 <- which(e$relevante == 1)
  total_rel <- if (length(r1)) tapply(e$id_anuncio[r1], e$consulta[r1], function(z) length(unique(z)))
               else integer(0)
  combos <- unique(evaluacion[, c("consulta", "estrategia")])
  out <- do.call(rbind, lapply(seq_len(nrow(combos)), function(i) {
    d <- e[e$consulta == combos$consulta[i] & e$estrategia == combos$estrategia[i], ]
    d <- d[order(d$posicion), ]
    rel <- d$relevante[!is.na(d$relevante)]
    pos <- d$posicion[!is.na(d$relevante)]
    p5 <- sum(rel) / k
    rr <- if (any(rel == 1)) 1 / min(pos[rel == 1]) else 0
    dcg <- sum(rel / log2(pos + 1))
    n_ideal <- min(k, if (combos$consulta[i] %in% names(total_rel)) total_rel[[combos$consulta[i]]] else 0)
    idcg <- if (n_ideal > 0) sum(1 / log2(seq_len(n_ideal) + 1)) else 0
    data.frame(consulta = combos$consulta[i], estrategia = combos$estrategia[i],
               devueltos = nrow(d), relevantes = sum(rel), precision_5 = p5, rr_5 = rr,
               ndcg_5 = if (idcg > 0) dcg / idcg else NA_real_, stringsAsFactors = FALSE)
  }))
  out
}

resumen_metricas <- function(m) {
  do.call(rbind, lapply(split(m, m$estrategia), function(d) {
    data.frame(estrategia = d$estrategia[1], consultas = nrow(d),
               precision_5 = mean(d$precision_5), mrr_5 = mean(d$rr_5),
               ndcg_5 = mean(d$ndcg_5, na.rm = TRUE))
  }))
}

# =====================================================================
# 11. EVALUACIÓN DE LA EXTRACCIÓN Y COBERTURA DEL EMPAREJAMIENTO
# =====================================================================

tokens_variante <- function(x) {
  vapply(tokenizar(vacio_si_na(x), "sinonimos"), function(t) {
    t <- t[!(t %in% c("conc", ";", "/"))]
    paste(sort(unique(unlist(stri_split_fixed(t, "/")))), collapse = " ")
  }, character(1))
}

# ref: referencia revisada a mano (columnas *_ref y revisado = 1).
# atr: atributos extraídos. Devuelve una fila por anuncio y atributo con acierto 0/1.
exactitud_atributos <- function(ref, atr) {
  ref <- ref[!is.na(ref$revisado) & ref$revisado == 1, ]
  if (nrow(ref) == 0) return(data.frame())
  a <- atr[match(ref$id_anuncio, atr$id_anuncio), ]
  num_igual <- function(x, y) (is.na(x) & is.na(y)) |
    (!is.na(x) & !is.na(y) & abs(as.numeric(x) - as.numeric(y)) <= 0.01 * pmax(abs(as.numeric(x)), 1e-9))
  txt <- function(x) { x <- vacio_si_na(x); stri_trim_both(x) }
  filas <- list(
    marca = compactar(txt(ref$marca_ref)) == compactar(txt(a$marca)),
    contenido = num_igual(ref$contenido_valor_ref, a$contenido_valor) &
      txt(ref$contenido_unidad_ref) == txt(a$contenido_unidad),
    n_unidades = num_igual(ref$n_unidades_ref, a$n_unidades),
    variante = tokens_variante(ref$variante_ref) == tokens_variante(a$variante)
  )
  do.call(rbind, lapply(names(filas), function(at) {
    data.frame(id_anuncio = ref$id_anuncio, tipo_muestra = ref$tipo_muestra, atributo = at,
               acierto = as.integer(filas[[at]]),
               referencia = switch(at, marca = txt(ref$marca_ref),
                                   contenido = paste(txt(ref$contenido_valor_ref), txt(ref$contenido_unidad_ref)),
                                   n_unidades = txt(ref$n_unidades_ref), variante = txt(ref$variante_ref)),
               extraido = switch(at, marca = txt(a$marca),
                                 contenido = paste(txt(a$contenido_valor), txt(a$contenido_unidad)),
                                 n_unidades = txt(a$n_unidades), variante = txt(a$variante)),
               nombre = ref$nombre, stringsAsFactors = FALSE)
  }))
}

# Componentes conexas de los pares propuestos: cada componente es un producto
# disponible en varios comercios. Devuelve una fila por componente.
cobertura_pares <- function(pares, excluir = character(0)) {
  vacio <- data.frame(componente = integer(0), n_anuncios = integer(0), n_comercios = integer(0),
                      consistente = logical(0), triangulo = logical(0), anuncios = character(0))
  if (is.null(pares) || nrow(pares) == 0) return(vacio)
  if ("id_a" %in% names(pares)) { a <- pares[["id_a"]]; b <- pares[["id_b"]] }
  else { a <- pares[["id_anuncio_a"]]; b <- pares[["id_anuncio_b"]] }
  ca <- pares$comercio_a; cb <- pares$comercio_b
  nodos <- unique(c(a, b))
  com <- setNames(c(ca, cb), c(a, b))
  padre <- setNames(nodos, nodos)
  raiz <- function(i) { while (padre[[i]] != i) i <- padre[[i]]; i }
  for (r in seq_along(a)) {
    x <- raiz(a[r]); y <- raiz(b[r])
    if (x != y) padre[[y]] <- x
  }
  g <- vapply(nodos, raiz, character(1))
  claves <- clave_par(a, b)
  out <- lapply(seq_along(unique(g)), function(i) {
    m <- nodos[g == unique(g)[i]]
    cm <- unname(com[m])
    tri <- length(m) == 3 && length(unique(cm)) == 3 &&
      all(combn(m, 2, function(z) clave_par(z[1], z[2])) %in% claves)
    data.frame(componente = i, n_anuncios = length(m), n_comercios = length(unique(cm)),
               consistente = !anyDuplicated(cm), triangulo = tri,
               anuncios = paste(sort(m), collapse = " | "), stringsAsFactors = FALSE)
  })
  out <- do.call(rbind, out)
  if (length(excluir)) {
    out$incluye_comparable <- vapply(strsplit(out$anuncios, " | ", fixed = TRUE),
                                     function(m) any(m %in% excluir), logical(1))
  } else out$incluye_comparable <- FALSE
  out
}
