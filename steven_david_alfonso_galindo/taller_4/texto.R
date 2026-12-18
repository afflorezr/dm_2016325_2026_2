# =============================================================================
# texto.R · Procesamiento de texto, buscador, emparejamiento y temas
# Taller 4 · Minería de Datos (2016325)
# =============================================================================
#
# Un solo módulo con todas las funciones de texto. Lo usan:
#   - reconstruir.R  (precalcula los objetos a partir de la base)
#   - app.R          (busca, muestra equivalentes y temas)
#   - taller_4.qmd   (documenta y evalúa)
#   - tests/         (pruebas con datos pequeños)
# Ninguna de esas piezas repite el código: todas llaman a estas funciones.
#
# Nunca modifica el texto original de la base: las versiones procesadas se
# guardan en tablas propias (documentos_texto, atributos_texto, ...).
# =============================================================================

suppressPackageStartupMessages({
  library(Matrix)
  library(stringi)
  library(stringdist)
})

# Parámetros del Taller 4. Los usan reconstruir.R, la aplicación y el
# documento, para que los tres trabajen con los mismos valores.
PARAMETROS_T4 <- list(
  min_df = 1, max_df = 0.5,          # vocabulario del buscador
  cobertura_min = 0.5,               # un resultado es relevante si cubre la mitad de la consulta
  umbral_emparejamiento = 0.7,       # coseno mínimo entre líneas (sección 6 del documento)
  margen_empate = 0.02,              # anuncios repetidos dentro de un comercio
  k_temas = 10, dimensiones_temas = 40, min_df_temas = 15
)

# -----------------------------------------------------------------------------
# 1. Normalización
# -----------------------------------------------------------------------------

# Quita etiquetas y entidades HTML. Los nombres de producto casi nunca traen
# HTML, pero el enunciado pide convertir a texto plano todo lo que lo tenga.
quitar_html <- function(x) {
  x <- stri_replace_all_regex(x, "<[^>]*>", " ")
  ent <- c("&nbsp;" = " ", "&amp;" = "&", "&quot;" = "\"", "&#39;" = "'",
           "&apos;" = "'", "&lt;" = "<", "&gt;" = ">")
  for (e in names(ent)) x <- stri_replace_all_fixed(x, e, ent[[e]])
  stri_replace_all_regex(x, "&#?[a-zA-Z0-9]+;", " ")
}

# Código interno que La Riviera escribe dentro del nombre ("ATK-017",
# "N212-010", "PGAB-120"). Funciona como un SKU, así que se retira del texto:
# usarlo en el emparejamiento sería usar un identificador del comercio.
PATRON_CODIGO <- "\\b[A-Za-z]{0,5}[0-9]{0,4}-[0-9]{3}\\b"

# Pegar número y unidad, y unificar decimales y miles:
#   "100 ML" -> "100ml"; "1,5 L" -> "1.5l"; "1.000 ml" -> "1000ml"; "3.4 FL OZ" -> "3.4oz"
normalizar_unidades <- function(x) {
  x <- stri_replace_all_regex(x, "(\\d)\\.(\\d{3})(?!\\d)", "$1$2")       # 1.000 -> 1000
  x <- stri_replace_all_regex(x, "(\\d),(\\d)", "$1.$2")                   # 1,5 -> 1.5
  x <- stri_replace_all_regex(x, "\\bfl\\.?\\s*oz\\b", "oz")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(ml|mililitros?|cc|m)\\b", "$1ml")   # "75M" es un error frecuente por "75ML"
  x <- stri_replace_all_regex(x, "(\\d)\\s*(l|lt|litros?)\\b(?!')", "$1l")       # "N° 5 L'Eau" no son 5 litros
  x <- stri_replace_all_regex(x, "(\\d)\\s*(oz|onzas?)\\b", "$1oz")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(g|gr|gramos?)\\b", "$1g")
  x <- stri_replace_all_regex(x, "\\bx\\s*(\\d)", "x$1")                   # "x 3" -> "x3"
  # Letras pegadas al tamaño: "moschino100ml" -> "moschino 100ml"
  x <- stri_replace_all_regex(x, "([a-z])(\\d+(?:\\.\\d+)?(?:ml|l|oz|g)\\b)", "$1 $2")
  x
}

# Normalización completa usada por el buscador y el emparejamiento.
#   "Perfume Ágata Ruiz <b>De Beso</b> x 100 ML" -> "perfume agata ruiz de beso x 100ml"
# pasos_normalizacion() devuelve el texto después de cada paso, para medir en
# el documento el efecto de cada uno sobre el vocabulario; normalizar_texto()
# devuelve solo el resultado final. Las dos usan exactamente el mismo código.
pasos_normalizacion <- function(x, quitar_codigo = TRUE) {
  x <- ifelse(is.na(x), "", x)
  r <- list(original = x)
  x <- stri_trans_nfkc(quitar_html(x));                          r$html_unicode <- x
  if (quitar_codigo) x <- stri_replace_all_regex(x, PATRON_CODIGO, " ")
  r$codigo_tienda <- x
  x <- stri_trans_tolower(x);                                     r$minusculas <- x
  x <- stri_trans_general(x, "Latin-ASCII");                      r$tildes <- x
  x <- stri_replace_all_regex(x, "\\p{So}|\\p{Cs}", " ")         # emojis y símbolos
  x <- stri_replace_all_regex(x, "\\s*&\\s*", " y ");             r$simbolos <- x
  x <- normalizar_unidades(x);                                    r$unidades <- x
  x <- stri_replace_all_regex(x, "[^a-z0-9. ]+", " ")             # el punto se queda solo en decimales
  # Siglas con puntos: "9 p.m." -> "9 pm", "r.e.m." -> "rem", "c.l.u.b" -> "club".
  # Sin esto quedan letras sueltas, que la tokenización descarta.
  x <- stri_replace_all_regex(x, "(?<=(?:^|[^a-z0-9.])[a-z]|\\.[a-z])\\.(?=[a-z](?:\\.|[^a-z0-9]|$))", "")
  x <- stri_replace_all_regex(x, "(?<![0-9])\\.|\\.(?![0-9])", " ")
  r$puntuacion <- stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
  r
}

normalizar_texto <- function(x, quitar_codigo = TRUE) {
  pasos_normalizacion(x, quitar_codigo)$puntuacion
}

# Campos de texto guardados como JSON (texto_original de Falabella y
# Farmatodo), convertidos a texto plano. La Riviera guarda el texto de la
# tarjeta, que solo repite el nombre y el precio.
#   descripcion: Farmatodo "largeDescription" (casi siempre vacía).
#   clasificacion: cómo clasifica el comercio el producto. Farmatodo
#     "subCategory" / "rms_class"; Falabella "merchantCategoryId" (código).
#     Solo se usa para comparar con los temas, nunca en el buscador.
campos_json <- function(texto_original) {
  vacio <- c(descripcion = NA_character_, clasificacion = NA_character_)
  m <- t(vapply(texto_original, function(x) {
    if (is.na(x) || !startsWith(x, "{")) return(vacio)
    j <- tryCatch(jsonlite::fromJSON(x, simplifyVector = FALSE), error = function(e) NULL)
    if (!is.list(j)) return(vacio)
    desc <- j[["largeDescription"]]
    desc <- if (is.character(desc) && nzchar(trimws(desc))) stri_trim_both(stri_replace_all_regex(quitar_html(desc), "\\s+", " ")) else NA_character_
    clas <- if (!is.null(j[["rms_class"]])) paste(j[["subCategory"]], j[["rms_class"]], sep = " / ")
            else if (!is.null(j[["merchantCategoryId"]])) j[["merchantCategoryId"]]
            else NA_character_
    c(descripcion = desc, clasificacion = as.character(clas))
  }, vacio, USE.NAMES = FALSE))
  colnames(m) <- names(vacio)
  m
}

# Documento de un anuncio: nombre + marca del sitio (si no está ya en el
# nombre) + presentación (si no está ya en el nombre) + descripción.
construir_documento <- function(nombre, marca_sitio = NA, presentacion = NA, descripcion = NA) {
  n <- paste0(" ", normalizar_texto(nombre), " ")
  nueva <- function(x) {
    xn <- normalizar_texto(x)
    ifelse(nzchar(xn) & !stri_detect_fixed(n, paste0(" ", xn, " ")), x, NA)
  }
  partes <- cbind(nombre, nueva(marca_sitio), nueva(presentacion), descripcion)
  apply(partes, 1, function(z) paste(z[!is.na(z) & nzchar(z)], collapse = " | "))
}

# -----------------------------------------------------------------------------
# 2. Tokenización, stopwords y raíces
# -----------------------------------------------------------------------------

# Lista revisada a mano, no la de un paquete aplicada a ciegas. Se quitan
# artículos y preposiciones que no distinguen productos. Se CONSERVAN:
#   "sin", "con" (sin alcohol, con vaporizador), "para" y "pour" (para hombre,
#   pour homme), "de" dentro de "eau de parfum" se resuelve antes con
#   sinónimos (edp), y las palabras de género (hombre, mujer, homme, femme).
STOPWORDS <- c("el", "la", "los", "las", "un", "una", "unos", "unas", "del",
               "al", "y", "o", "a", "en", "por", "de", "x", "the", "of",
               "and", "le", "les", "des", "du", "sp", "spray", "vapo",
               "vaporizador", "spr", "caja", "botella", "frasco", "unidad", "und",
               "producto", "original", "nuevo")

# Sinónimos y abreviaturas del dominio: se reescriben a una forma única
# antes de tokenizar, para que "eau de parfum", "edp" y "parfum edp" coincidan.
SINONIMOS <- c(
  "\\beau de parfum\\b"         = "edp",
  "\\beau de perfume\\b"        = "edp",
  "\\beau de toilett?e?\\b"     = "edt",
  "\\beau de toillete\\b"       = "edt",
  "\\beau de cologne\\b"        = "edc",
  "\\bagua de colonia\\b"       = "edc",
  "\\bextrait de parfum\\b"     = "extrait",
  "\\bext de parfum\\b"         = "extrait",
  "\\bext parfum\\b"            = "extrait",
  "\\bextrait parf\\b"          = "extrait",   # La Riviera recorta "parfum"
  "\\bext parf\\b"              = "extrait",
  "\\bparf\\b"                  = "parfum",
  "\\bextracto de perfume\\b"   = "extrait",
  "\\belixir de parfum\\b"      = "elixir",
  "\\bfragancias?\\b"           = "perfume",
  "\\bperfumes\\b"              = "perfume",
  "\\bcolonias?\\b"             = "colonia",
  "\\blocion(es)?\\b"           = "perfume",   # en Colombia, "loción" es perfume
  "\\bcaballeros?\\b"           = "hombre",
  "\\bhombres\\b"               = "hombre",
  "\\bmasculino\\b"             = "hombre",
  "\\bhomme\\b"                 = "hombre",
  "\\bmen\\b"                   = "hombre",
  "\\bman\\b"                   = "hombre",
  "\\buomo\\b"                  = "hombre",
  "\\bdamas?\\b"                = "mujer",
  "\\bmujeres\\b"               = "mujer",
  "\\bfemenino\\b"              = "mujer",
  "\\bfemme\\b"                 = "mujer",
  "\\bwomen\\b"                 = "mujer",
  "\\bwoman\\b"                 = "mujer",
  "\\bdonna\\b"                 = "mujer",
  "\\bpour\\b"                  = "para"
)

aplicar_sinonimos <- function(x) {
  for (p in names(SINONIMOS)) x <- stri_replace_all_regex(x, p, SINONIMOS[[p]])
  x
}

# Raíz en español con Snowball solo para palabras largas y no numéricas;
# los nombres de marca y línea suelen ser extranjeros y una raíz los dañaría,
# por eso stem = FALSE es el valor por defecto (ver taller_4.qmd, "Normalización y tokenización").
tokenizar <- function(x, stopwords = STOPWORDS, stem = FALSE, ngramas = 1) {
  x <- aplicar_sinonimos(x)
  toks <- stri_split_regex(x, "\\s+", omit_empty = TRUE)
  lapply(toks, function(t) {
    # Fuera las palabras vacías, las letras sueltas ("l" de "l'eau") y los
    # puntos sueltos; los números de un dígito sí se conservan ("toy 2").
    t <- t[!t %in% stopwords & !grepl("^([a-z]|\\.)$", t)]
    if (stem) {
      largo <- nchar(t) > 4 & !grepl("[0-9]", t)
      t[largo] <- SnowballC::wordStem(t[largo], language = "spanish")
    }
    if (ngramas >= 2 && length(t) >= 2) {
      t <- c(t, paste(head(t, -1), tail(t, -1), sep = "_"))
    }
    t
  })
}

# n-gramas de caracteres con bordes ("#eros#" -> "#er", "ero", "ros", "os#").
# Toleran errores de digitación y variantes de escritura de nombres cortos.
ngramas_caracteres <- function(x, n = 3) {
  lapply(stri_split_regex(x, "\\s+", omit_empty = TRUE), function(pal) {
    unlist(lapply(paste0("#", pal, "#"), function(p) {
      if (nchar(p) <= n) return(p)
      stri_sub(p, 1:(nchar(p) - n + 1), length = n)
    }), use.names = FALSE)
  })
}

# -----------------------------------------------------------------------------
# 3. Extracción de atributos con reglas
# -----------------------------------------------------------------------------

ML_POR_OZ <- 29.5735

# Contenido de UN envase y número de envases.
#   "Pack x 3 de 200 g"       -> 200 g, 3 unidades, total 600 g
#   "2 unidades de 100 ml"    -> 100 ml, 2 unidades
#   "EDP 100ML caja x 1"      -> 100 ml, 1 unidad
#   "3.4 oz"                  -> 101 ml (3,4 x 29,57, redondeado a mL entero)
# Recibe el texto ya normalizado.
extraer_contenido <- function(x) {
  n <- length(x)
  contenido <- rep(NA_real_, n); unidad <- rep(NA_character_, n)
  m <- stri_match_first_regex(x, "(\\d+(?:\\.\\d+)?)(ml|l|oz|g)\\b")
  v <- as.numeric(m[, 2]); u <- m[, 3]
  contenido <- ifelse(u == "l", v * 1000, ifelse(u == "oz", round(v * ML_POR_OZ), v))
  unidad <- ifelse(u %in% c("ml", "l", "oz"), "ml", ifelse(u == "g", "g", NA))

  # Paquetes múltiples. "x1" de las fichas de Farmatodo es una sola unidad.
  p1 <- stri_match_first_regex(x, "\\b(?:pack|paquete|kit|set|duo|trio)\\s*x?(\\d+)\\b")[, 2]
  p2 <- stri_match_first_regex(x, "\\b(\\d+)\\s*(?:unidades|uds|und|frascos)\\b")[, 2]
  p3 <- stri_match_first_regex(x, "\\bx(\\d+)\\s+(?:de\\s+)?\\d+(?:\\.\\d+)?(?:ml|g)\\b")[, 2]
  p4 <- stri_match_first_regex(x, "\\b(?:caja|botella|estuche)\\s*x(\\d+)\\b")[, 2]
  unidades <- suppressWarnings(as.integer(dplyr::coalesce(p1, p2, p3, p4)))
  unidades[is.na(unidades)] <- 1L
  # "x100" pegado al contenido ("x100ml") no es un paquete; p3 solo acepta x3 100ml.
  unidades[unidades > 24] <- 1L

  data.frame(contenido = contenido, unidad = unidad, unidades = unidades,
             contenido_total = contenido * unidades, stringsAsFactors = FALSE)
}

# Variante en perfumes: concentración (y en menor medida edición). Mismo orden
# de prioridad del Taller 1, del más al menos concentrado.
extraer_concentracion <- function(x) {
  x <- aplicar_sinonimos(x)
  dplyr::case_when(
    stri_detect_regex(x, "\\bextrait\\b|\\bextracto\\b")              ~ "Extrait",
    stri_detect_regex(x, "\\belixir\\b")                              ~ "Elixir",
    stri_detect_regex(x, "\\bparfum\\b(?! edp)|\\bperfume intenso\\b") &
      !stri_detect_regex(x, "\\bedp\\b")                              ~ "Parfum",
    stri_detect_regex(x, "\\bedp\\b")                                 ~ "EDP",
    stri_detect_regex(x, "\\bedt\\b")                                 ~ "EDT",
    stri_detect_regex(x, "\\bedc\\b|\\bcolonia\\b")                   ~ "EDC",
    TRUE ~ NA_character_
  )
}

extraer_genero <- function(x) {
  x <- aplicar_sinonimos(x)
  dplyr::case_when(
    stri_detect_regex(x, "\\bunisex\\b")                        ~ "Unisex",
    stri_detect_regex(x, "\\bhombre\\b") & !stri_detect_regex(x, "\\bmujer\\b") ~ "Hombre",
    stri_detect_regex(x, "\\bmujer\\b") & !stri_detect_regex(x, "\\bhombre\\b") ~ "Mujer",
    TRUE ~ NA_character_
  )
}

# -----------------------------------------------------------------------------
# 4. Marcas: diccionario construido del corpus y unificación con Levenshtein
# -----------------------------------------------------------------------------

# Candidatos a marca, sin usar identificadores:
#   Falabella y Farmatodo: el campo marca del sitio (marca_original).
#   La Riviera: los campos separados por coma que se repiten en varios
#   anuncios (la marca se repite; la línea casi nunca), ver candidatos_riviera().
# El diccionario son las formas normalizadas con su frecuencia.
construir_gazetteer <- function(candidatos, min_frec = 1) {
  cand <- normalizar_texto(candidatos)
  cand <- cand[nchar(cand) >= 2]
  tab <- sort(table(cand), decreasing = TRUE)
  tab <- tab[tab >= min_frec]
  data.frame(forma = names(tab), frecuencia = as.integer(tab), stringsAsFactors = FALSE)
}

# En La Riviera la marca es uno de los dos primeros campos del nombre. Se
# toma como candidato el campo que aparece en al menos min_frec anuncios.
candidatos_riviera <- function(nombres, min_frec = 3) {
  campos <- stri_split_fixed(nombres, ",")
  c12 <- normalizar_texto(unlist(lapply(campos, function(z) stri_trim_both(head(z, 2)))))
  tab <- table(c12)
  # Un campo con tamaño, código o concentración no es una marca.
  ok <- names(tab)[tab >= min_frec & !grepl("[0-9]|\\b(edp|edt|edc|parfum|eau|sp)\\b", names(tab))]
  c12[c12 %in% ok]
}

# Une formas escritas distinto ("loreal", "loreal paris", "l oreal") con la
# distancia de Levenshtein normalizada por la longitud. Cada forma se asigna a
# la forma más frecuente que esté a distancia normalizada <= umbral. Formas
# de menos de 5 letras solo se unen si son idénticas sin espacios (evita
# unir "dkny" con "dna" o "gap" con "gas").
unificar_marcas <- function(gaz, umbral = 0.2, alias = NULL) {
  formas <- gaz$forma
  compacta <- gsub(" ", "", formas)
  canon <- formas
  orden <- order(-gaz$frecuencia, nchar(formas))
  asignada <- rep(FALSE, length(formas))
  for (i in orden) {
    if (asignada[i]) next
    d <- stringdist(compacta[i], compacta, method = "lv") /
      pmax(nchar(compacta[i]), nchar(compacta))
    # prefijo: "loreal" dentro de "loreal paris", "carolina herrera" en "carolina herrera ny"
    pref <- startsWith(formas, paste0(formas[i], " "))
    cerca <- !asignada & (d <= umbral & pmin(nchar(compacta[i]), nchar(compacta)) >= 5 |
                            compacta == compacta[i] | pref)
    canon[cerca] <- formas[i]
    asignada[cerca] <- TRUE
  }
  if (!is.null(alias)) {
    a <- alias[canon]; canon[!is.na(a)] <- a[!is.na(a)]
  }
  data.frame(forma = formas, marca = canon, frecuencia = gaz$frecuencia,
             stringsAsFactors = FALSE)
}

# Diccionario completo: candidatos del corpus, unificación con Levenshtein y
# alias revisados a mano en el Taller 1 (ALIAS_MARCAS de procesamiento.R),
# que se agregan como formas del diccionario ("ahmed" -> "ahmed al maghribi").
construir_diccionario_marcas <- function(marca_sitio, nombre, alias = NULL, umbral = 0.2) {
  cand <- c(marca_sitio[!is.na(marca_sitio)], candidatos_riviera(nombre[is.na(marca_sitio)]))
  al <- NULL
  if (!is.null(alias)) {
    al <- setNames(normalizar_texto(alias), normalizar_texto(names(alias)))
  }
  dic <- unificar_marcas(construir_gazetteer(cand), umbral = umbral, alias = al)
  if (!is.null(al)) {
    extra <- data.frame(forma = names(al), marca = unname(al), frecuencia = 0L)
    extra$marca <- ifelse(extra$marca %in% dic$forma, dic$marca[match(extra$marca, dic$forma)], extra$marca)
    dic <- rbind(dic, extra[!extra$forma %in% dic$forma, ])
  }
  dic
}

# Marca de cada anuncio.
#   1. Si el sitio trae un campo de marca (Falabella, Farmatodo), se usa ese
#      campo normalizado y unificado con el diccionario.
#   2. Si no (La Riviera, que escribe "MARCA, LÍNEA, código, tamaño" pero a
#      veces "LÍNEA, MARCA, ..."), se busca en el nombre la forma más larga del
#      diccionario. Se recorre de la más larga a la más corta para que
#      "carolina herrera" gane sobre "herrera".
#   3. Si la forma del sitio no está en el diccionario, se acepta la marca
#      canónica más cercana con Levenshtein normalizado <= umbral.
extraer_marca <- function(x, diccionario, marca_sitio = NULL, umbral = 0.2) {
  canon <- setNames(diccionario$marca, diccionario$forma)
  res <- rep(NA_character_, length(x))
  if (!is.null(marca_sitio)) {
    ms <- normalizar_texto(marca_sitio)
    ms[ms == ""] <- NA
    res <- unname(canon[ms])
    falta <- which(!is.na(ms) & is.na(res))
    if (length(falta)) {
      comp <- gsub(" ", "", diccionario$forma)
      for (i in falta) {
        a <- gsub(" ", "", ms[i])
        d <- stringdist(a, comp, method = "lv") / pmax(nchar(a), nchar(comp))
        if (min(d) <= umbral && nchar(a) >= 5) res[i] <- diccionario$marca[which.min(d)]
      }
    }
  }
  formas <- diccionario$forma[order(-nchar(diccionario$forma))]
  formas <- formas[nchar(formas) >= 3]
  pend <- is.na(res)
  pad <- paste0(" ", x, " ")
  for (f in formas) {
    if (!any(pend)) break
    hit <- pend & stri_detect_fixed(pad, paste0(" ", f, " "))
    res[hit] <- canon[[f]]
    pend[hit] <- FALSE
  }
  res
}

# Tabla de atributos de cada anuncio (se guarda como atributos_texto).
extraer_atributos <- function(texto_norm, diccionario_marcas, marca_sitio = NULL) {
  cont <- extraer_contenido(texto_norm)
  data.frame(
    marca          = extraer_marca(texto_norm, diccionario_marcas, marca_sitio),
    concentracion  = extraer_concentracion(texto_norm),
    genero         = extraer_genero(texto_norm),
    contenido      = cont$contenido,
    unidad         = cont$unidad,
    unidades       = cont$unidades,
    contenido_total = cont$contenido_total,
    stringsAsFactors = FALSE
  )
}

# Texto corto de una presentación para mostrar en la aplicación:
#   "Versace eros · EDT · 100 mL"
describir_presentacion <- function(at) {
  marca <- ifelse(is.na(at$marca), "", tools::toTitleCase(at$marca))
  linea <- ifelse(is.na(at$linea), "", at$linea)
  conc <- ifelse(is.na(at$concentracion), "", at$concentracion)
  cont <- ifelse(is.na(at$contenido_total), "",
                 paste(format(at$contenido_total, trim = TRUE, drop0trailing = TRUE),
                       ifelse(at$unidad == "ml", "mL", at$unidad)))
  partes <- cbind(stri_trim_both(paste(marca, linea)), conc, cont)
  apply(partes, 1, function(z) paste(z[nzchar(z)], collapse = " · "))
}

# Línea o nombre del perfume: lo que queda al quitar marca, contenido,
# concentración, género y palabras genéricas. Es la parte que el
# emparejamiento compara con similitud de texto.
extraer_linea <- function(texto_norm, marca, quitar_genero = TRUE, diccionario = NULL) {
  x <- paste0(" ", aplicar_sinonimos(texto_norm), " ")
  # Se quitan la marca canónica y todas sus formas del diccionario
  # ("ahmed" y "ahmed al maghribi"), de la más larga a la más corta.
  for (m in unique(marca[!is.na(marca)])) {
    formas <- unique(c(m, if (!is.null(diccionario)) diccionario$forma[diccionario$marca == m]))
    formas <- formas[order(-nchar(formas))]
    i <- which(marca == m)
    for (f in formas) x[i] <- stri_replace_all_fixed(x[i], paste0(" ", f, " "), " ")
  }
  x <- stri_replace_all_regex(x, "\\b\\d+(\\.\\d+)?(ml|l|oz|g)\\b|\\bx\\d+\\b", " ")
  generico <- c("perfume", "colonia", "edp", "edt", "edc", "parfum", "extrait",
                "elixir", "unisex", "set", "ml", "natural", "eau", STOPWORDS)
  genero <- c("hombre", "mujer", "para")
  toks <- stri_split_regex(stri_trim_both(x), "\\s+", omit_empty = TRUE)
  vapply(toks, function(t) {
    sin_gen <- t[!t %in% c(generico, if (quitar_genero) genero)]
    # Si la línea queda vacía ("Versace Pour Homme", "Tommy Hilfiger Man"),
    # las palabras de género son el nombre del perfume y se conservan.
    if (length(sin_gen) == 0) sin_gen <- t[!t %in% generico]
    paste(sin_gen, collapse = " ")
  }, "")
}

# -----------------------------------------------------------------------------
# 5. Corrección de la consulta
# -----------------------------------------------------------------------------

# Vocabulario de referencia: tokens del corpus con su frecuencia de documento.
construir_vocabulario <- function(tokens) {
  tab <- table(unlist(lapply(tokens, unique)))
  setNames(as.integer(tab), names(tab))
}

# Palabras válidas del español que un consumidor usa al buscar perfumes pero
# que casi no aparecen en los nombres de los anuncios. Sin esta lista,
# "olor" se corregiría a "color" y "dulce" a "dolce".
PALABRAS_VALIDAS <- c(
  "olor", "olores", "aroma", "aromas", "nota", "notas", "dulce", "dulces",
  "fresco", "fresca", "floral", "florales", "amaderado", "amaderada", "citrico",
  "citrica", "frutal", "oriental", "intenso", "intensa", "suave", "barato",
  "barata", "economico", "economica", "regalo", "mejor", "grande", "pequeno",
  "tester", "precio", "oferta", "promocion", "descuento", "marca", "tamano",
  "fragancia", "locion", "caballero", "dama", "nina", "nino", "bebe", "rosa",
  "jazmin", "limon", "coco", "cafe", "chocolate", "cuero", "madera",
  "almizcle", "ambar", "sandalo", "lavanda", "menta", "canela", "vainilla")

# Formas de marca del diccionario que no se pueden buscar tal cual, porque
# alguna de sus palabras no está en los anuncios ("paco rabanne", "d y g",
# "billie elish"). En la consulta se cambian por la marca como la escriben
# los comercios ("rabanne", "dolce y gabbana", "billie eilish").
alias_consulta <- function(diccionario, vocabulario) {
  d <- diccionario[diccionario$forma != diccionario$marca, ]
  buscable <- vapply(stri_split_fixed(d$forma, " "), function(w) all(w %in% names(vocabulario)), logical(1))
  setNames(d$marca[!buscable], d$forma[!buscable])
}

# Corrige cada palabra de la consulta que no está en el vocabulario:
#   - primero cambia los alias de marca (alias_consulta) por la marca;
#   - no toca números ni tokens con dígitos ("100ml", "212", "x3");
#   - no toca palabras del vocabulario, de PALABRAS_VALIDAS ni de ninguna
#     forma de marca del diccionario ("paco" no se vuelve "paso");
#   - no toca palabras de menos de 4 letras (demasiado ambiguas);
#   - acepta distancia OSA <= 1 hasta 5 letras y <= 2 desde 6;
#   - si hay empate en distancia, gana la palabra más frecuente del corpus.
corregir_consulta <- function(consulta, vocabulario, marcas = character(), alias = character()) {
  q <- aplicar_sinonimos(normalizar_texto(consulta))
  cambios <- character()
  cambiar_alias <- function(q) {
    if (!length(alias) || !nzchar(q)) return(q)
    q <- paste0(" ", q, " ")
    for (f in names(alias)[order(-nchar(names(alias)))]) {
      fa <- paste0(" ", f, " "); ma <- paste0(" ", alias[[f]], " ")
      # Si la marca contiene el alias ("ahmed" en "ahmed al maghribi"), la
      # marca ya escrita completa se aparta antes de reemplazar.
      contiene <- stri_detect_fixed(ma, fa)
      q2 <- if (contiene) stri_replace_all_fixed(q, ma, " \u00a7 ") else q
      if (!stri_detect_fixed(q2, fa)) next
      q2 <- stri_replace_all_fixed(q2, fa, ma)
      q <- if (contiene) stri_replace_all_fixed(q2, " \u00a7 ", ma) else q2
      cambios[f] <<- alias[[f]]
    }
    stri_trim_both(q)
  }
  q <- cambiar_alias(q)
  toks <- stri_split_regex(q, "\\s+", omit_empty = TRUE)[[1]]
  if (!length(toks)) return(list(original = consulta, corregida = "", cambios = character()))
  palabras <- names(vocabulario)
  marcas_tok <- unique(unlist(stri_split_fixed(tolower(c(marcas, names(alias))), " ")))
  for (i in seq_along(toks)) {
    t <- toks[i]
    if (grepl("[0-9]", t) || nchar(t) < 4 || t %in% palabras ||
        t %in% marcas_tok || t %in% STOPWORDS || t %in% PALABRAS_VALIDAS) next
    max_d <- if (nchar(t) <= 5) 1 else 2
    d <- stringdist(t, palabras, method = "osa")
    ok <- which(d <= max_d)
    if (!length(ok)) next
    mejor <- ok[order(d[ok], -vocabulario[ok])][1]
    cambios[t] <- palabras[mejor]
    toks[i] <- palabras[mejor]
  }
  # Segunda pasada: un alias puede aparecer después de corregir ("paco rabane")
  list(original = consulta, corregida = cambiar_alias(paste(toks, collapse = " ")), cambios = cambios)
}

# -----------------------------------------------------------------------------
# 6. Representación vectorial (dispersa)
# -----------------------------------------------------------------------------

# Matriz documento-término dispersa (dgCMatrix) a partir de listas de tokens.
# min_df: el término debe aparecer en al menos min_df documentos.
# max_df: proporción máxima de documentos (quita "perfume", que está en casi todos).
matriz_dtm <- function(tokens, vocabulario = NULL, min_df = 1, max_df = 1) {
  if (is.null(vocabulario)) {
    df <- table(unlist(lapply(tokens, unique)))
    n <- length(tokens)
    vocabulario <- sort(names(df)[df >= min_df & df / n <= max_df])
  }
  i <- rep(seq_along(tokens), lengths(tokens))
  j <- match(unlist(tokens, use.names = FALSE), vocabulario)
  ok <- !is.na(j)
  sparseMatrix(i = i[ok], j = j[ok], x = 1,
               dims = c(length(tokens), length(vocabulario)),
               dimnames = list(NULL, vocabulario))
}

# TF-IDF con idf suavizado, log(1 + (n + 1) / (df + 1)), tf sublineal y filas
# con norma L2 = 1, de modo que el producto punto es el coseno.
ajustar_tfidf <- function(dtm) {
  n <- nrow(dtm)
  df <- diff(dtm@p)                      # documentos por término (columnas en CSC)
  list(idf = log(1 + (n + 1) / (df + 1)), vocabulario = colnames(dtm))
}

aplicar_tfidf <- function(dtm, modelo) {
  x <- dtm
  x@x <- 1 + log(x@x)
  x <- x %*% Diagonal(x = modelo$idf)
  normas <- sqrt(rowSums(x^2)); normas[normas == 0] <- 1
  x <- Diagonal(x = 1 / normas) %*% x
  x <- as(x, "CsparseMatrix"); colnames(x) <- modelo$vocabulario
  x
}

# BM25 (Okapi). Precalcula lo que no depende de la consulta.
ajustar_bm25 <- function(dtm, k1 = 1.2, b = 0.75) {
  n <- nrow(dtm)
  df <- diff(dtm@p)
  largo <- rowSums(dtm)
  list(idf = log(1 + (n - df + 0.5) / (df + 0.5)), largo = largo,
       largo_medio = mean(largo), k1 = k1, b = b, dtm = dtm,
       vocabulario = colnames(dtm))
}

puntaje_bm25 <- function(modelo, tokens_consulta) {
  j <- unique(match(tokens_consulta, modelo$vocabulario)); j <- j[!is.na(j)]
  if (!length(j)) return(rep(0, nrow(modelo$dtm)))
  tf <- as.matrix(modelo$dtm[, j, drop = FALSE])   # solo las columnas de la consulta
  k <- modelo$k1 * (1 - modelo$b + modelo$b * modelo$largo / modelo$largo_medio)
  s <- tf * (modelo$k1 + 1) / (tf + k)             # k se recicla por fila (anuncio)
  as.vector(s %*% modelo$idf[j])
}

# -----------------------------------------------------------------------------
# 7. Buscador
# -----------------------------------------------------------------------------

# Prepara la consulta exactamente como los documentos.
tokens_consulta <- function(consulta, estrategia) {
  q <- normalizar_texto(consulta)
  if (estrategia == "tfidf_char") ngramas_caracteres(aplicar_sinonimos(q))[[1]]
  else tokenizar(q)[[1]]
}

# Devuelve el puntaje de cada documento del índice para la consulta.
#   indice: lista creada por construir_indice() (reconstruir.R la guarda en .rds)
#   estrategia: "tfidf" (palabras, coseno) o "bm25"
puntuar <- function(indice, consulta, estrategia = c("tfidf", "bm25")) {
  estrategia <- match.arg(estrategia)
  tq <- tokens_consulta(consulta, estrategia)
  if (estrategia == "tfidf") {
    q <- aplicar_tfidf(matriz_dtm(list(tq), indice$tfidf$vocabulario), indice$tfidf)
    as.vector(indice$X_tfidf %*% t(q))
  } else {
    puntaje_bm25(indice$bm25, tq)
  }
}

# Cobertura de la consulta en cada documento: proporción del peso idf de los
# términos de la consulta que aparece en el documento. Un término que no está
# en el vocabulario recibe el idf máximo, porque es una palabra que ningún
# anuncio tiene ("bloqueador"). Sirve para decidir si un resultado es
# relevante y para avisar cuando ninguno lo es.
cobertura <- function(indice, consulta) {
  tq <- setdiff(unique(tokens_consulta(consulta, "bm25")), indice$frecuentes)
  if (!length(tq)) return(rep(0, nrow(indice$bm25$dtm)))
  j <- match(tq, indice$bm25$vocabulario)
  peso <- ifelse(is.na(j), max(indice$bm25$idf), indice$bm25$idf[j])
  dentro <- j[!is.na(j)]
  if (!length(dentro)) return(rep(0, nrow(indice$bm25$dtm)))
  presente <- indice$bm25$dtm[, dentro, drop = FALSE] > 0
  as.vector(presente %*% peso[!is.na(j)]) / sum(peso)
}

# Ranking: los k documentos con mayor puntaje (> 0), con desempate estable.
#   candidatos: vector lógico con los documentos permitidos por los filtros de
#     la aplicación (NULL = todos).
#   relevante: el documento cubre al menos cobertura_min del peso de la consulta.
buscar <- function(indice, consulta, estrategia = "tfidf", k = 10, candidatos = NULL,
                   cobertura_min = PARAMETROS_T4$cobertura_min) {
  s <- puntuar(indice, consulta, estrategia)
  if (!is.null(candidatos)) s[!candidatos] <- 0
  orden <- order(-s, seq_along(s))
  orden <- orden[s[orden] > 0][seq_len(min(k, sum(s > 0)))]
  cob <- cobertura(indice, consulta)[orden]
  data.frame(posicion = seq_along(orden), fila = orden,
             anuncio_id = indice$anuncio_id[orden], puntaje = s[orden],
             cobertura = cob, relevante = cob >= cobertura_min)
}

# Señala, entre los resultados relevantes, el de menor precio por unidad de
# contenido, por separado para cada unidad (no se comparan mL con g).
marcar_mas_barato <- function(precio, contenido_total, unidad, relevante) {
  ppu <- precio / contenido_total
  ok <- relevante & !is.na(ppu) & !is.na(unidad)
  mejor <- rep(FALSE, length(precio))
  for (u in unique(unidad[ok])) {
    i <- which(ok & unidad == u)
    mejor[i[which.min(ppu[i])]] <- TRUE
  }
  mejor
}

# Índice completo a partir de los documentos (texto normalizado por anuncio).
# Vocabulario: términos en al menos min_df documentos y en no más de max_df
# de ellos. Los muy frecuentes ("perfume") se guardan aparte: no puntúan y la
# cobertura de la consulta no los cuenta.
construir_indice <- function(anuncio_id, texto_norm, min_df = PARAMETROS_T4$min_df,
                             max_df = PARAMETROS_T4$max_df) {
  tok <- tokenizar(texto_norm)
  df <- table(unlist(lapply(tok, unique)))
  n <- length(tok)
  vocabulario <- sort(names(df)[df >= min_df & df / n <= max_df])
  dtm <- matriz_dtm(tok, vocabulario)
  tf <- ajustar_tfidf(dtm)
  list(anuncio_id = anuncio_id,
       tfidf = tf, X_tfidf = aplicar_tfidf(dtm, tf),
       bm25 = ajustar_bm25(dtm),
       frecuentes = names(df)[df / n > max_df],
       vocabulario_corrector = construir_vocabulario(tok),
       parametros = list(min_df = min_df, max_df = max_df),
       creado = Sys.time())
}

# -----------------------------------------------------------------------------
# 8. Métricas de evaluación del buscador
# -----------------------------------------------------------------------------

precision_k <- function(relevante, k = 5) sum(head(relevante, k)) / k

rr_k <- function(relevante, k = 5) {
  p <- which(head(relevante, k) == 1)
  if (length(p)) 1 / p[1] else 0
}

# -----------------------------------------------------------------------------
# 9. Emparejamiento automático entre comercios
# -----------------------------------------------------------------------------
#
# Entrada: una tabla con anuncio_id, comercio_id, marca, concentracion, genero,
# contenido, unidades y linea (todo extraído del texto; nunca EAN, SKU,
# producto_id ni el código del nombre de La Riviera).
#
# 1. Bloqueo por reglas: solo se comparan anuncios de comercios distintos con
#    la misma marca, el mismo contenido (tolerancia de 1 mL por redondeo de
#    onzas) y el mismo número de unidades. Si las dos concentraciones o los
#    dos géneros se conocen y difieren, el par se descarta.
# 2. Similitud textual: coseno entre los TF-IDF de trigramas de caracteres de
#    la línea (el nombre sin marca, tamaño ni concentración).
# 3. Para cada anuncio y cada otro comercio se conserva el candidato de mayor
#    puntaje (con empates; en un empate gana el que dice el mismo género), y el
#    par se propone si es el mejor en ambas direcciones y su puntaje supera el
#    umbral.

pares_candidatos <- function(at, tol_ml = 1) {
  at$fila <- seq_len(nrow(at))
  ok <- !is.na(at$marca) & !is.na(at$contenido_total)
  b <- at[ok, ]
  p <- merge(b, b, by = c("marca", "unidades"), suffixes = c("_a", "_b"))
  p <- p[p$comercio_id_a < p$comercio_id_b &
           abs(p$contenido_total_a - p$contenido_total_b) <= tol_ml, ]
  choca <- function(x, y) !is.na(x) & !is.na(y) & x != y
  p <- p[!choca(p$concentracion_a, p$concentracion_b) & !choca(p$genero_a, p$genero_b), ]
  p
}

similitud_lineas <- function(linea_a, linea_b, modelo_char) {
  A <- aplicar_tfidf(matriz_dtm(ngramas_caracteres(linea_a), modelo_char$vocabulario), modelo_char)
  B <- aplicar_tfidf(matriz_dtm(ngramas_caracteres(linea_b), modelo_char$vocabulario), modelo_char)
  rowSums(A * B)
}

# Modelo TF-IDF de trigramas de caracteres ajustado sobre las líneas del corpus.
ajustar_modelo_lineas <- function(lineas) {
  ajustar_tfidf(matriz_dtm(ngramas_caracteres(lineas)))
}

emparejar <- function(at, modelo_char = ajustar_modelo_lineas(at$linea),
                      umbral = PARAMETROS_T4$umbral_emparejamiento,
                      margen = PARAMETROS_T4$margen_empate) {
  p <- pares_candidatos(at)
  if (!nrow(p)) return(data.frame())
  p$puntaje <- similitud_lineas(p$linea_a, p$linea_b, modelo_char)
  # Mejor en ambas direcciones, por par de comercios. Un mismo comercio puede
  # publicar el mismo producto varias veces (Falabella, con varios vendedores),
  # así que se aceptan los empates: candidatos a menos de "margen" del mejor.
  # Desempate por género: si el anuncio dice su género, entre candidatos
  # empatados gana el que dice el mismo género sobre el que no lo dice ("9 PM
  # Femme" va con "9 P.M. Pour Femme", no con "9 P.M."). El umbral se sigue
  # aplicando al puntaje de texto, sin el desempate.
  mismo_genero <- !is.na(p$genero_a) & !is.na(p$genero_b) & p$genero_a == p$genero_b
  orden <- p$puntaje + 1.5 * margen * mismo_genero
  mejor_a <- ave(orden, p$anuncio_id_a, p$comercio_id_b, FUN = function(z) max(z, -Inf))
  mejor_b <- ave(orden, p$anuncio_id_b, p$comercio_id_a, FUN = function(z) max(z, -Inf))
  p$mutuo <- orden >= mejor_a - margen & orden >= mejor_b - margen
  p$propuesto <- p$mutuo & p$puntaje >= umbral
  p <- p[order(-p$puntaje), ]
  p[, c("anuncio_id_a", "comercio_id_a", "anuncio_id_b", "comercio_id_b",
        "marca", "contenido_total_a", "linea_a", "linea_b", "puntaje", "mutuo", "propuesto")]
}

# Código de barras normalizado a GTIN-14, solo para la referencia. Acepta
# EAN-13, UPC-A (12 dígitos) y los UPC a los que el sitio les quitó el cero
# inicial (11 dígitos en Farmatodo): se completan con ceros a 14 dígitos y se
# verifica el dígito de control. Lo que no pasa (registros sanitarios como
# "NSOC92672-19CO", códigos cortos o con el dígito de control errado) queda NA.
normalizar_gtin <- function(e) {
  e <- stri_trim_both(as.character(e))
  ok <- !is.na(e) & stri_detect_regex(e, "^[0-9]{8,14}$")
  g <- rep(NA_character_, length(e))
  g[ok] <- stri_pad_left(e[ok], 14, "0")
  control <- vapply(g, function(s) {
    if (is.na(s)) return(FALSE)
    x <- as.integer(strsplit(s, "", fixed = TRUE)[[1]])
    (10 - sum(x[1:13] * rep(c(3, 1), length.out = 13)) %% 10) %% 10 == x[14]
  }, logical(1), USE.NAMES = FALSE)
  g[!control] <- NA_character_
  g
}

# Estado de cada par propuesto. El método no usa la referencia; el estado se
# asigna después, para saber qué pares se pueden usar en la canasta:
#   - revisión manual de pares (pares_revisados.csv): manda sobre todo lo demás;
#   - revisión manual de grupos (grupos_revisados.csv): si los anuncios de un
#     grupo son la misma presentación, sus pares quedan validados;
#   - mismo producto del catálogo de comparables: validada; distinto: rechazada;
#   - mismo código de barras válido (normalizar_gtin): validada. Un código
#     distinto no rechaza el par, porque puede estar mal registrado: queda
#     como propuesta.
# grupos: data.frame con la columna grupo (anuncios separados por espacios) y
# mismo_producto (1 o 0); un grupo con 0 no valida ni rechaza ningún par,
# porque no dice cuál anuncio sobra.
estado_pares <- function(a, b, referencia, revisiones = NULL, grupos = NULL) {
  n <- length(a)
  estado <- rep("propuesta", n); fuente <- rep(NA_character_, n)
  pa <- referencia$producto_id[match(a, referencia$anuncio_id)]
  pb <- referencia$producto_id[match(b, referencia$anuncio_id)]
  ea <- normalizar_gtin(referencia$ean[match(a, referencia$anuncio_id)])
  eb <- normalizar_gtin(referencia$ean[match(b, referencia$anuncio_id)])
  i <- !is.na(ea) & !is.na(eb) & ea == eb
  estado[i] <- "validada"; fuente[i] <- "EAN"
  i <- !is.na(pa) & !is.na(pb)
  estado[i] <- ifelse(pa[i] == pb[i], "validada", "rechazada"); fuente[i] <- "catálogo de comparables"
  if (!is.null(grupos) && nrow(grupos) > 0) {
    for (gr in grupos$grupo[!is.na(grupos$mismo_producto) & grupos$mismo_producto == 1]) {
      ids <- as.numeric(strsplit(gr, " ", fixed = TRUE)[[1]])
      i <- a %in% ids & b %in% ids & estado != "rechazada"
      estado[i] <- "validada"; fuente[i] <- ifelse(is.na(fuente[i]), "revisión manual del grupo", fuente[i])
    }
  }
  if (!is.null(revisiones) && nrow(revisiones) > 0) {
    clave <- paste(pmin(a, b), pmax(a, b))
    cr <- paste(pmin(revisiones$anuncio_a, revisiones$anuncio_b), pmax(revisiones$anuncio_a, revisiones$anuncio_b))
    m <- match(clave, cr)
    i <- !is.na(m) & !is.na(revisiones$mismo_producto[m])
    estado[i] <- ifelse(revisiones$mismo_producto[m[i]] == 1, "validada", "rechazada")
    fuente[i] <- "revisión manual"
  }
  data.frame(estado = estado, fuente_estado = fuente)
}

# Grupos de anuncios que el emparejamiento considera el mismo producto
# (componentes conexas de los pares). Devuelve anuncio_id -> grupo.
grupos_emparejados <- function(a, b) {
  ids <- sort(unique(c(a, b)))
  padre <- seq_along(ids)
  raiz <- function(i) { while (padre[i] != i) i <- padre[i]; i }
  for (e in seq_along(a)) {
    x <- raiz(match(a[e], ids)); y <- raiz(match(b[e], ids))
    if (x != y) padre[max(x, y)] <- min(x, y)
  }
  data.frame(anuncio_id = ids, grupo = vapply(seq_along(ids), raiz, integer(1)))
}

# Precisión, exhaustividad y F1 contra una referencia de pares positivos.
# universo: pares cuya verdad se conoce (ambos en la referencia); los pares
# propuestos fuera del universo no cuentan (se revisan a mano).
evaluar_pares <- function(propuestos, positivos, universo) {
  k <- function(a, b) paste(pmin(a, b), pmax(a, b))
  prop <- k(propuestos$anuncio_id_a, propuestos$anuncio_id_b)
  pos <- k(positivos$a, positivos$b)
  en_universo <- prop %in% universo
  vp <- sum(prop[en_universo] %in% pos)
  fp <- sum(en_universo) - vp
  fn <- length(setdiff(pos, prop))
  pr <- if (vp + fp) vp / (vp + fp) else NA
  re <- if (length(pos)) vp / length(pos) else NA
  data.frame(vp = vp, fp = fp, fn = fn, precision = pr, recall = re,
             f1 = if (isTRUE(pr + re > 0)) 2 * pr * re / (pr + re) else NA)
}

# -----------------------------------------------------------------------------
# 10. Temas: LSA (TF-IDF reducido con SVD truncada) + K-means
# -----------------------------------------------------------------------------
#
# Los temas deben salir del tipo de producto, no de la marca ni del tamaño:
# se quitan la marca, los tamaños y los números, y solo se usan palabras que
# aparecen en al menos min_df anuncios (las líneas de un solo perfume no
# definen un tema). Se usa solo el nombre, porque la descripción existe en
# muy pocos anuncios de un solo comercio y separaría los grupos por comercio.

texto_temas <- function(texto_norm, marca, diccionario = NULL) {
  x <- paste0(" ", aplicar_sinonimos(texto_norm), " ")
  for (m in unique(marca[!is.na(marca)])) {
    formas <- unique(c(m, if (!is.null(diccionario)) diccionario$forma[diccionario$marca == m]))
    formas <- formas[order(-nchar(formas))]
    i <- which(marca == m)
    for (f in formas) x[i] <- stri_replace_all_fixed(x[i], paste0(" ", f, " "), " ")
  }
  x <- stri_replace_all_regex(x, "\\b\\d+(\\.\\d+)?(ml|l|oz|g)\\b|\\bx\\d+\\b|\\b\\d+\\b", " ")
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

normalizar_filas <- function(Z) {
  n <- sqrt(rowSums(Z^2)); n[n == 0] <- 1
  Z / n
}

# Ajusta el modelo de temas. Devuelve el tema de cada documento (NA si el
# documento no tiene ninguna palabra del vocabulario de temas), los términos
# más representativos de cada tema y lo necesario para asignar documentos
# nuevos sin reajustar (vocabulario, idf, vectores singulares y centros).
ajustar_temas <- function(textos, k = 10, dimensiones = 40, min_df = 15, semilla = 7) {
  tok <- tokenizar(textos)
  dtm <- matriz_dtm(tok, min_df = min_df, max_df = 0.5)
  tf <- ajustar_tfidf(dtm)
  X <- aplicar_tfidf(dtm, tf)
  vacio <- Matrix::rowSums(X) == 0
  set.seed(semilla)
  sv <- irlba::irlba(X[!vacio, ], nv = min(dimensiones, floor(ncol(X) / 3)))
  Z <- normalizar_filas(sv$u %*% diag(sv$d))
  set.seed(semilla)
  km <- kmeans(Z, centers = k, nstart = 10, iter.max = 100)
  tema <- rep(NA_integer_, length(textos)); tema[!vacio] <- km$cluster
  # términos: mayor TF-IDF medio dentro del grupo
  Xv <- X[!vacio, ]
  terminos <- lapply(seq_len(k), function(g) {
    cen <- Matrix::colMeans(Xv[km$cluster == g, , drop = FALSE])
    names(sort(cen, decreasing = TRUE))[1:8]
  })
  list(tema = tema, terminos = terminos, k = k,
       modelo = list(tfidf = tf, v = sv$v, d = sv$d, centros = km$centers),
       Z = Z, vacio = vacio)
}

# Asigna un documento nuevo al tema más cercano (para la actualización de la
# aplicación, sin volver a ajustar).
asignar_tema <- function(modelo, textos) {
  X <- aplicar_tfidf(matriz_dtm(tokenizar(textos), modelo$tfidf$vocabulario), modelo$tfidf)
  Z <- normalizar_filas(as.matrix(X %*% modelo$v))
  d <- apply(modelo$centros, 1, function(cn) rowSums((Z - matrix(cn, nrow(Z), length(cn), byrow = TRUE))^2))
  d <- matrix(d, nrow = nrow(Z))
  ifelse(Matrix::rowSums(X) == 0, NA_integer_, max.col(-d))
}

# Silueta media para varios k, sobre una muestra (la matriz de distancias de
# todos los documentos no hace falta para escoger k).
silueta_temas <- function(Z, ks, muestra = 1500, semilla = 1) {
  set.seed(semilla)
  m <- sample(nrow(Z), min(muestra, nrow(Z)))
  D <- dist(Z[m, ])
  vapply(ks, function(k) {
    set.seed(7)
    km <- kmeans(Z, centers = k, nstart = 10, iter.max = 100)
    mean(cluster::silhouette(km$cluster[m], D)[, 3])
  }, numeric(1))
}

# Análisis con el que se escoge k: la silueta media para varios k y los grupos
# que aparecen con k mayores y no se parecen a ningún tema del modelo
# (índice de Jaccard entre sus anuncios < 0.5). Se calcula al ajustar el
# modelo y se guarda con él en objetos/temas.rds: K-means con 12 o 15 grupos
# cambia con diferencias mínimas en los datos o en la máquina, y el informe
# debe mostrar el análisis con el que se escogió k, no uno recalculado.
analizar_k_temas <- function(textos, tema, ks = c(4, 6, 8, 10, 12, 15, 20), ks_mayores = c(12, 15),
                             k = PARAMETROS_T4$k_temas, dimensiones = PARAMETROS_T4$dimensiones_temas,
                             min_df = PARAMETROS_T4$min_df_temas) {
  base <- ajustar_temas(textos, k = k, dimensiones = dimensiones, min_df = min_df)
  sil <- silueta_temas(base$Z, ks)
  nuevos <- do.call(rbind, lapply(ks_mayores, function(kk) {
    mk <- ajustar_temas(textos, k = kk, dimensiones = dimensiones, min_df = min_df)
    jac <- vapply(seq_len(kk), function(g) {
      a <- which(mk$tema == g)
      max(vapply(seq_len(k), function(h) { b <- which(tema == h); length(intersect(a, b)) / length(union(a, b)) }, 1))
    }, 1)
    i <- which(jac < 0.5)
    data.frame(k = kk, anuncios = tabulate(mk$tema, kk)[i],
               terminos = vapply(mk$terminos[i], function(t) paste(t[1:5], collapse = ", "), ""),
               parecido = round(jac[i], 2))
  }))
  list(ks = ks, silueta = sil, nuevos = nuevos, creado = Sys.time())
}

# Nombre legible de un tema a partir de sus términos principales: las dos
# primeras palabras que tengan una etiqueta en ETIQUETAS_TEMA.
ETIQUETAS_TEMA <- c(
  hombre = "hombre", mujer = "mujer", unisex = "unisex", edp = "eau de parfum",
  edt = "eau de toilette", edc = "colonia", colonia = "colonia", parfum = "parfum",
  elixir = "elixir", extrait = "extractos", intense = "intensos", oud = "oud",
  amber = "ámbar", sport = "deportivos", fresh = "frescos", frescor = "frescos",
  sweet = "dulces", cherry = "frutales", coco = "dulces", rose = "florales",
  floral = "florales", blue = "azules", black = "black", love = "románticos",
  him = "para él y para ella", her = "para él y para ella", collection = "colecciones",
  blend = "colecciones", edition = "ediciones especiales", night = "nocturnos",
  absolu = "intensos", essence = "esencias", gold = "dorados", by = "colecciones")

nombrar_temas <- function(lista_terminos) {
  usados <- character()
  vapply(lista_terminos, function(terminos) {
    et <- unique(unname(ETIQUETAS_TEMA[terminos[terminos %in% names(ETIQUETAS_TEMA)]]))
    if (!length(et)) et <- head(terminos, 2)
    # dos etiquetas; si el par ya lo usa otro tema, se agrega la siguiente
    n <- min(2, length(et))
    clave <- paste(sort(et[seq_len(n)]), collapse = "|")
    while (clave %in% usados && n < length(et)) {
      n <- n + 1; clave <- paste(sort(et[seq_len(n)]), collapse = "|")
    }
    usados <<- c(usados, clave)
    nombre <- paste(et[seq_len(n)], collapse = ", ")
    paste0(toupper(substr(nombre, 1, 1)), substr(nombre, 2, nchar(nombre)))
  }, "")
}
