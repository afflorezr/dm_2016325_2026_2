# texto.R — Taller 4
# Módulo de procesamiento de lenguaje natural y minería de texto del comparador.
# Lo usan la aplicación (app.R), el script de reconstrucción (construir_objetos.R),
# el documento reproducible (taller_4.Rmd) y las pruebas (tests/). No se duplica
# código: todas las funciones de texto están aquí.
#
# Contenido:
#   1. Normalización y tokenización
#   2. Extracción de atributos con reglas (marca, contenido, unidades, variante)
#   3. Corrección ortográfica de la consulta (distancia de edición)
#   4. Representación vectorial dispersa (TF-IDF de palabras, BM25, n-gramas de caracteres)
#   5. Ranking (tres estrategias)
#   6. Emparejamiento de productos entre comercios
#   7. Agrupación por temas (k-means esférico sobre TF-IDF)
#   8. Construcción y guardado de los objetos precalculados
#
# Restricción: EAN, registro INVIMA, SKU, id_comparable y la correspondencia
# manual NO se usan como entrada de ningún método de este archivo. Además, el
# texto de las descripciones se limpia de códigos de barras y registros
# sanitarios antes de vectorizarlo (ver limpiar_identificadores()).

suppressPackageStartupMessages({
  library(Matrix)
  library(DBI)
})

# =============================================================================
# 1. Normalización y tokenización
# =============================================================================

# Palabras vacías del español revisadas a mano. Se CONSERVAN (no están en la
# lista) palabras que cambian el producto: "sin", "con", "para", "no"
# (no tejida, no estéril), "mas", "plus", "extra".
STOPWORDS_ES <- c(
  "a", "al", "ante", "cada", "como", "cual", "de", "del", "desde", "donde", "e",
  "el", "en", "entre", "es", "esta", "este", "esto", "hasta", "la", "las", "le",
  "lo", "los", "o", "otra", "otro", "pero", "por", "que", "se", "su", "sus",
  "tambien", "u", "un", "una", "uno", "unos", "unas", "y", "ya", "muy", "son",
  "ser", "the", "and", "of", "x", "ref"
)

# Palabras promocionales que no describen el producto. Se quitan para el
# emparejamiento y la agrupación, no para el buscador.
STOP_DOMINIO <- c("oferta", "precio", "especial", "pague", "lleve", "grt", "gratis",
                  "promo", "promocion", "nuevo", "nueva", "obsequio", "und", "unidad",
                  "caja", "paquete", "pte", "blister", "frasco", "botella", "bolsa",
                  "sobre", "rollo", "carrete", "tarjeta", "doy", "pack", "pote")

# Entidades HTML más frecuentes en las descripciones de VTEX. Las vocales con
# tilde se reducen a la letra base porque después se quitan las tildes.
decodificar_entidades <- function(x) {
  x <- gsub("&([aeiounAEIOUN])(acute|grave|uml|circ|tilde);", "\\1", x, perl = TRUE)
  x <- gsub("&nbsp;|&#160;", " ", x)
  x <- gsub("&amp;", "&", x, fixed = TRUE)
  x <- gsub("&quot;|&ldquo;|&rdquo;|&#34;", "\"", x)
  x <- gsub("&apos;|&#39;|&rsquo;|&lsquo;", "'", x)
  x <- gsub("&lt;", "<", x, fixed = TRUE)
  x <- gsub("&gt;", ">", x, fixed = TRUE)
  x <- gsub("&(reg|trade|copy|deg|ordm|ordf|bull|middot|hellip|ndash|mdash);", " ", x)
  # Entidades numéricas: &#233; -> é
  m <- gregexpr("&#([0-9]{2,5});", x)
  regmatches(x, m) <- lapply(regmatches(x, m), function(v) {
    if (length(v) == 0) return(v)
    vapply(as.integer(gsub("\\D", "", v)), function(cp) intToUtf8(cp), character(1))
  })
  gsub("&[a-zA-Z]+;", " ", x)
}

quitar_html <- function(x) {
  x <- gsub("<(br|/p|/li|/h[1-6]|/div|/tr)[^>]*>", " . ", x, ignore.case = TRUE, perl = TRUE)
  x <- gsub("<[^>]+>", " ", x, perl = TRUE)
  decodificar_entidades(x)
}

# Quita de un texto los identificadores que contienen la respuesta del
# emparejamiento: códigos de barras (EAN), registros sanitarios INVIMA,
# códigos de referencia de 8 o más dígitos. Se aplica antes de vectorizar.
limpiar_identificadores <- function(x) {
  x <- gsub("(?i)\\b(ean|c.digo de barras|cod\\.? barras|plu|sku)\\s*[:#.]?\\s*[0-9 ]{6,}", " ", x, perl = TRUE)
  x <- gsub("(?i)(registro sanitario|reg\\.? sanitario|invima|r\\.?s\\.?)\\s*(no\\.?)?\\s*[:#]?\\s*[A-Za-z0-9\\-]*[0-9][A-Za-z0-9\\-]*", " ", x, perl = TRUE)
  x <- gsub("\\b[0-9]{4}[A-Z]{1,3}-[0-9]{4,}[A-Za-z0-9\\-]*", " ", x, perl = TRUE)  # 2015M-0003534-R1
  gsub("\\b[0-9]{8,}\\b", " ", x, perl = TRUE)
}

# Unidades: sinónimos -> forma canónica. El orden importa (más largas primero).
UNIDADES_REGEX <- c(
  "mililitros?|ml|cc|c\\.c\\." = "ml",
  "litros?|lts?|l" = "l",
  "kilogramos?|kgs?" = "kg",
  "miligramos?|mgs?" = "mg",
  "gramos?|grs?|g" = "g",
  "milimetros?|mm" = "mm",
  "centimetros?|cms?" = "cm",
  "yardas?|yds?|yd" = "yd",
  "metros?|mts?|mt|m" = "m",
  "pulgadas?|pulg|in" = "pulg",
  "unidades|unidad|unds?|unid|und" = "und",
  "sobres?|sob" = "sobre",
  "tabletas?|tabs?" = "tableta"
)

# Normaliza un texto conservando números y unidades.
# Pasos: HTML -> Unicode NFKC -> minúsculas -> sin tildes -> sin emojis ->
# números (coma decimal, separador de miles) -> unidades canónicas pegadas al
# número ("1,5 L" -> "1.5l", "200 gr" -> "200g", "x 3" -> "x3") -> sin puntuación.
normalizar_texto <- function(x, html = TRUE) {
  x <- enc2utf8(as.character(x))
  x[is.na(x)] <- ""
  if (html) x <- quitar_html(x)
  # stringi trabaja en Unicode sin depender de la configuración regional (locale)
  x <- stringi::stri_trans_nfkc(x)
  x <- stringi::stri_trans_tolower(x)
  x <- stringi::stri_trans_general(x, "Latin-ASCII")
  x <- gsub("[^\\x01-\\x7F]", " ", x, perl = TRUE)          # emojis y símbolos restantes
  x <- gsub("(\\d)''", "\\1 pulg ", x, perl = TRUE)
  x <- gsub("(\\d)\\s*\"", "\\1 pulg ", x, perl = TRUE)      # 4" -> 4 pulg
  x <- gsub("(\\d),(\\d)", "\\1.\\2", x, perl = TRUE)        # 1,5 -> 1.5
  # 1.000 ml -> 1000 ml (solo con 3 cifras tras el punto y unidad de volumen/masa)
  x <- gsub("\\b(\\d{1,3})\\.(\\d{3})\\s*(ml|cc|g|gr|grs|mg)\\b", "\\1\\2 \\3", x, perl = TRUE)
  # Fracciones de pulgada: 1/2 -> 0.5
  x <- gsub("(?<![0-9.])1\\s*/\\s*2(?![0-9])", "0.5", x, perl = TRUE)
  x <- gsub("(?<![0-9.])3\\s*/\\s*4(?![0-9])", "0.75", x, perl = TRUE)
  x <- gsub("(?<![0-9.])1\\s*/\\s*4(?![0-9])", "0.25", x, perl = TRUE)
  # La marca 3M junto a Nexcare no es una longitud de 3 metros
  x <- gsub("\\b3\\s?m\\s+nexcare\\b", "tresm nexcare", x, perl = TRUE)
  x <- gsub("\\bnexcare\\s+3\\s?m\\b", "nexcare tresm", x, perl = TRUE)
  x <- gsub("\\b3m\\s+(?=(bolsa|parche|botiquin|curas|gasa|venda|micropore|transpore|tegaderm)\\b)", "tresm ", x, perl = TRUE)
  x <- gsub("(\\d)\\.(?!\\d)", "\\1 ", x, perl = TRUE)      # punto final tras número
  # Unidades canónicas pegadas al número
  for (i in seq_along(UNIDADES_REGEX)) {
    patron <- paste0("(\\d+(?:\\.\\d+)?)\\s*(?:", names(UNIDADES_REGEX)[i], ")(?![a-z])")
    x <- gsub(patron, paste0("\\1", UNIDADES_REGEX[[i]]), x, perl = TRUE)
  }
  # "cmx4.5m", "1x5yd": separa la x pegada entre una medida y la siguiente
  x <- gsub("([a-z])x(\\d)", "\\1 x\\2", x, perl = TRUE)
  x <- gsub("(\\d+(?:\\.\\d+)?)\\s*x\\s*(\\d+(?:\\.\\d+)?(?:m|yd))\\b", "\\1 x\\2", x, perl = TRUE)
  # Dimensiones sin unidad: "3 x 3", "2.5 x 450" -> "3x3", "2.5x450"
  x <- gsub("(?<![a-z0-9.])(\\d+(?:\\.\\d+)?)\\s*x\\s*(\\d+(?:\\.\\d+)?)(?![a-z0-9.])", "\\1x\\2", x, perl = TRUE)
  # Dimensiones: 7.5 x 7.5cm -> 7.5x7.5cm
  x <- gsub("(\\d+(?:\\.\\d+)?)\\s*x\\s*(\\d+(?:\\.\\d+)?)(cm|mm|pulg)\\b", "\\1x\\2\\3", x, perl = TRUE)
  # Cantidades: "x 10und", "10und", "x 10" -> "x10"
  x <- gsub("\\bx\\s*(\\d+)(und|sobre|tableta)\\b", "x\\1", x, perl = TRUE)
  x <- gsub("\\b(\\d+)(und)\\b", "x\\1", x, perl = TRUE)
  x <- gsub("(^|\\s)x\\s*(\\d+(?:\\.\\d+)?)(?=\\s|$)", "\\1x\\2", x, perl = TRUE)
  # "x 5m" -> "5m" (la x no aporta cuando el número ya tiene unidad)
  x <- gsub("(^|\\s)x\\s*(\\d+(?:\\.\\d+)?(ml|l|g|kg|mg|mm|cm|m|yd|pulg|sobre|tableta))\\b", "\\1\\2", x, perl = TRUE)
  x <- gsub("[^a-z0-9.%+ ]", " ", x, perl = TRUE)            # puntuación
  x <- gsub("(?<![0-9])\\.|\\.(?![0-9])", " ", x, perl = TRUE)
  x <- gsub("\\+", " plus ", x, perl = TRUE)
  trimws(gsub("\\s+", " ", x, perl = TRUE))
}

# Lematización ligera (plurales del español). No se usa un stemmer agresivo
# porque recorta marcas y términos técnicos ("micropore" -> "micropor").
lematizar <- function(tok) {
  es_palabra <- grepl("^[a-z]+$", tok) & nchar(tok) > 4
  r <- tok
  i <- es_palabra & grepl("[^aeiou]es$", tok) & !grepl("(ees|ies)$", tok)
  r[i] <- sub("es$", "", tok[i])
  j <- es_palabra & !i & grepl("[aeiou]s$", tok)
  r[j] <- sub("s$", "", tok[j])
  r
}

# Devuelve una lista de vectores de tokens.
tokenizar <- function(x, quitar_stop = TRUE, lematizar_tokens = TRUE,
                      stop_extra = character(), ya_normalizado = FALSE) {
  if (!ya_normalizado) x <- normalizar_texto(x)
  toks <- strsplit(x, " ", fixed = TRUE)
  lapply(toks, function(t) {
    t <- t[nzchar(t)]
    if (quitar_stop) t <- t[!t %in% c(STOPWORDS_ES, stop_extra)]
    if (lematizar_tokens) t <- lematizar(t)
    t
  })
}

# n-gramas de palabras (bigramas unidos con "_")
agregar_bigramas <- function(toks) {
  lapply(toks, function(t) {
    if (length(t) < 2) return(t)
    c(t, paste(t[-length(t)], t[-1], sep = "_"))
  })
}

# n-gramas de caracteres (3 a 5) por palabra, con bordes "_".
ngramas_caracteres <- function(x, n = 3:5, ya_normalizado = FALSE) {
  if (!ya_normalizado) x <- normalizar_texto(x)
  lapply(strsplit(x, " ", fixed = TRUE), function(pal) {
    pal <- pal[nzchar(pal) & !pal %in% STOPWORDS_ES]
    out <- character()
    for (w in pal) {
      w2 <- paste0("_", w, "_")
      L <- nchar(w2)
      for (k in n) if (L >= k) out <- c(out, substring(w2, 1:(L - k + 1), k:L))
    }
    out
  })
}

# =============================================================================
# 2. Extracción de atributos con reglas
# =============================================================================

# Familias de marcas: líneas de producto del mismo fabricante que los comercios
# registran con nombres distintos (p. ej. Farmatodo registra "BSN Medical" para
# Leukoplast). Se usa SOLO para decidir si dos marcas son compatibles.
FAMILIAS_MARCA <- list(
  "3m"        = c("3m", "tresm", "nexcare", "transpore", "tegaderm", "steri strip"),
  "bsn"       = c("bsn medical", "bsn", "leukoplast", "leukopor", "leukomed", "leukotape", "fixomull", "gypsona", "hansaplast"),
  "alfa safe" = c("alfa safe", "alfasafe", "alfa trading", "fixosafe", "medic alfa"),
  "cureband"  = c("cureband", "cure band"),
  "convatec"  = c("convatec", "aquacel", "duoderm", "flexi dress"),
  "boehringer"= c("boehringer", "isodine"),
  "mp promedical" = c("mp promedical", "m p promedical", "promedical")
)

clave_marca <- function(x) gsub("[^a-z0-9]", "", normalizar_texto(x, html = FALSE))

# Une variantes de escritura de una marca con distancia de Levenshtein
# normalizada (distancia / longitud de la más larga) sobre la forma sin espacios.
# Umbral documentado: <= 0.15 y longitud mínima 5 (marcas cortas como "mk",
# "3m", "osa" solo se unen si son idénticas).
UMBRAL_MARCA <- 0.15

unificar_marcas <- function(marcas) {
  marcas <- marcas[!is.na(marcas) & nzchar(trimws(marcas))]
  tab <- sort(table(normalizar_texto(marcas, html = FALSE)), decreasing = TRUE)
  formas <- names(tab)
  claves <- gsub("[^a-z0-9]", "", formas)
  canon <- formas
  for (i in seq_along(formas)) {
    if (canon[i] != formas[i]) next
    for (j in seq_along(formas)) {
      if (j <= i || canon[j] != formas[j]) next
      L <- max(nchar(claves[i]), nchar(claves[j]))
      d <- utils::adist(claves[i], claves[j])[1, 1]
      if (claves[i] == claves[j] || (min(nchar(claves[i]), nchar(claves[j])) >= 5 && d / L <= UMBRAL_MARCA))
        canon[j] <- formas[i]
    }
  }
  data.frame(forma = formas, canonica = canon, frecuencia = as.integer(tab),
             stringsAsFactors = FALSE)
}

# Gazetteer: formas de marca del corpus (marca_original de los tres comercios y
# las líneas de producto de FAMILIAS_MARCA), unificadas con Levenshtein.
construir_gazetteer <- function(marcas_originales) {
  extra <- unlist(FAMILIAS_MARCA, use.names = FALSE)
  u <- unificar_marcas(c(marcas_originales, extra))
  u <- u[nchar(gsub(" ", "", u$forma)) >= 2, ]
  u$n_car <- nchar(u$forma)
  u[order(-u$n_car), ]
}

familia_marca <- function(m) {
  if (is.na(m)) return(NA_character_)
  k <- gsub(" ", "", m)
  for (f in names(FAMILIAS_MARCA)) if (k %in% gsub(" ", "", FAMILIAS_MARCA[[f]])) return(f)
  m
}

marcas_compatibles <- function(a, b) {
  if (is.na(a) || is.na(b)) return(TRUE)
  a == b || identical(familia_marca(a), familia_marca(b))
}

# Busca la marca en el texto normalizado (coincidencia de palabra completa; la
# forma más larga gana). Tolera una letra de diferencia en marcas de 7 o más
# letras ("leukplast"). Si no aparece en el texto, usa la marca que publica el
# sitio (marca_original) llevada a su forma canónica.
extraer_marca <- function(texto_norm, marca_original, gaz) {
  vapply(seq_along(texto_norm), function(i) {
    t <- paste0(" ", texto_norm[i], " ")
    t_sin <- gsub(" ", "", t)
    for (k in seq_len(nrow(gaz))) {
      f <- gaz$forma[k]
      if (grepl(paste0(" ", f, " "), t, fixed = TRUE)) return(gaz$canonica[k])
    }
    toks <- strsplit(trimws(t), " ", fixed = TRUE)[[1]]
    largas <- gaz[nchar(gsub(" ", "", gaz$forma)) >= 7 & !grepl(" ", gaz$forma), ]
    toks <- toks[nchar(toks) >= 7]
    if (length(toks) && nrow(largas)) {
      d <- utils::adist(toks, largas$forma)
      if (min(d) <= 1) return(largas$canonica[which(d == min(d), arr.ind = TRUE)[1, 2]])
    }
    mo <- normalizar_texto(marca_original[i], html = FALSE)
    if (is.na(marca_original[i]) || !nzchar(mo)) return(NA_character_)
    k <- match(mo, gaz$forma)
    if (!is.na(k)) gaz$canonica[k] else mo
  }, character(1))
}

num <- function(x) suppressWarnings(as.numeric(x))

primer <- function(t, patron, grupo = 1) {
  m <- regmatches(t, regexec(patron, t, perl = TRUE))[[1]]
  if (length(m) > grupo) m[grupo + 1] else NA_character_
}

# Contenido de un anuncio a partir del texto normalizado (nombre y presentación).
# Devuelve contenido por unidad, unidad normalizada (mL, g, m, unidad), número de
# unidades del paquete y contenido total = contenido por unidad x unidades.
# Prioridad: "lleve N" > volumen > masa > longitud (m, yd) > conteo.
extraer_contenido_uno <- function(t) {
  vacio <- list(contenido_valor = NA_real_, unidad = NA_character_,
                n_unidades = NA_real_, contenido_total = NA_real_, explicito = FALSE)
  if (is.na(t) || !nzchar(t)) return(vacio)
  # Paquetes múltiples: "pack x3", "x3 de 200g", "2 unidades de 400g", "pte x2"
  n <- NA_real_
  n_txt <- primer(t, "\\b(?:pack|pte|paquete|kit|set|combo|display)\\s*(?:x|de)?\\s*x?(\\d+)\\b")
  if (is.na(n_txt)) n_txt <- primer(t, "\\bx(\\d+)\\s+(?:de\\s+)?\\d+(?:\\.\\d+)?(?:ml|l|g|kg|m|yd)\\b")
  if (is.na(n_txt)) n_txt <- primer(t, "\\b\\d+(?:\\.\\d+)?(?:ml|l|g|kg|m|yd)\\b.*?\\bx(\\d+)\\b")
  if (!is.na(n_txt)) n <- num(n_txt)
  lleve <- primer(t, "\\blleve\\s*(\\d+(?:\\.\\d+)?)\\s*(ml|g|m|yd)?")
  lleve_u <- primer(t, "\\blleve\\s*(\\d+(?:\\.\\d+)?)\\s*(ml|g|m|yd)?", 2)

  med <- function(valor, unidad, factor = 1) {
    nn <- if (is.na(n) || n < 1) 1 else n
    list(contenido_valor = valor * factor, unidad = unidad, n_unidades = nn,
         contenido_total = round(valor * factor * nn, 2), explicito = TRUE)
  }
  grt <- regmatches(t, regexec("\\b(\\d+(?:\\.\\d+)?)(g|ml)\\s+(?:grt|gratis|plus)\\s+(\\d+(?:\\.\\d+)?)(g|ml)?\\b", t, perl = TRUE))[[1]]
  if (length(grt)) return(med(num(grt[2]) + num(grt[4]), c(g = "g", ml = "mL")[[grt[3]]]))
  if (!is.na(lleve) && !is.na(lleve_u) && nzchar(lleve_u)) {
    u <- c(ml = "mL", g = "g", m = "m", yd = "m")[[lleve_u]]
    return(med(num(lleve), u, if (lleve_u == "yd") 0.9144 else 1))
  }
  v <- primer(t, "\\b(\\d+(?:\\.\\d+)?)(ml|l)\\b"); vu <- primer(t, "\\b(\\d+(?:\\.\\d+)?)(ml|l)\\b", 2)
  if (!is.na(v)) return(med(num(v), "mL", if (vu == "l") 1000 else 1))
  g <- primer(t, "\\b(\\d+(?:\\.\\d+)?)(g|kg)\\b"); gu <- primer(t, "\\b(\\d+(?:\\.\\d+)?)(g|kg)\\b", 2)
  if (!is.na(g)) return(med(num(g), "g", if (gu == "kg") 1000 else 1))
  # Longitud: el número con unidad m o yd (no mm ni cm). Si hay varias, la mayor.
  ms <- regmatches(t, gregexpr("\\b(\\d+(?:\\.\\d+)?)(m|yd)\\b", t, perl = TRUE))[[1]]
  if (length(ms)) {
    val <- num(sub("(m|yd)$", "", ms)); f <- ifelse(grepl("yd$", ms), 0.9144, 1)
    k <- which.max(val * f)
    return(med(round(val[k] * f[k], 2), "m"))
  }
  # Cintas descritas como ancho x largo: "2.5x450" (cm) o "24x5" (mm x m)
  dd <- primer(t, "\\b(\\d+(?:\\.\\d+)?x\\d+(?:\\.\\d+)?)(?:cm)?\\b")
  if (!is.na(dd)) {
    dn <- num(strsplit(dd, "x", fixed = TRUE)[[1]])
    if (dn[2] >= 50 && dn[1] <= 15) return(med(dn[2] / 100, "m"))
    if (!grepl(paste0(dd, "(cm|mm|pulg)"), t) && dn[1] >= 10 && dn[2] <= 10 &&
        grepl("cinta|micropor|transpore|esparadrapo", t)) return(med(dn[2], "m"))
  }
  # Conteo: x10, 12sobre, 30tableta, lleve 12
  cnt <- primer(t, "\\bx(\\d+)\\b")
  if (is.na(cnt)) cnt <- primer(t, "\\b(\\d+)(?:sobre|tableta)\\b")
  if (is.na(cnt) && !is.na(lleve)) cnt <- lleve
  if (!is.na(cnt) && num(cnt) > 0) {
    c <- num(cnt)
    return(list(contenido_valor = 1, unidad = "unidad", n_unidades = c,
                contenido_total = c, explicito = c > 1))
  }
  list(contenido_valor = 1, unidad = "unidad", n_unidades = 1, contenido_total = 1,
       explicito = FALSE)
}

extraer_contenido <- function(texto_norm) {
  r <- lapply(texto_norm, extraer_contenido_uno)
  data.frame(contenido_valor = vapply(r, `[[`, numeric(1), "contenido_valor"),
             unidad          = vapply(r, `[[`, character(1), "unidad"),
             n_unidades      = vapply(r, `[[`, numeric(1), "n_unidades"),
             contenido_total = vapply(r, `[[`, numeric(1), "contenido_total"),
             contenido_explicito = vapply(r, `[[`, logical(1), "explicito"),
             stringsAsFactors = FALSE)
}

COLORES <- c(piel = "piel", beige = "piel", carne = "piel", blanco = "blanco",
             blanca = "blanco", transparente = "transparente", azul = "azul",
             rojo = "rojo", roja = "rojo", negro = "negro", negra = "negro",
             rosado = "rosado", rosa = "rosado", amarillo = "amarillo", verde = "verde",
             incoloro = "incoloro", surtido = "surtido", surtida = "surtido")
TALLAS <- c(xl = "xl", pequeno = "pequeno", pequena = "pequeno", mediano = "mediano",
            mediana = "mediano", grande = "grande", adulto = "adulto", adultos = "adulto",
            junior = "infantil", nino = "infantil", ninos = "infantil", nina = "infantil",
            ninas = "infantil", kids = "infantil", infantil = "infantil", infantiles = "infantil")

# Líneas o versiones del producto dentro de una marca (curas estándar frente a
# premium, aqua pro, kids, transpiel...). Dos anuncios con líneas distintas no
# son la misma presentación.
LINEAS <- c(premium = "premium", standard = "standard", estandar = "standard", standar = "standard",
            aqua = "aqua", agua = "aqua", kids = "kids", sensitive = "sensitive",
            transpiel = "transpiel", elastica = "elastica", elasticas = "elastica",
            plastica = "plastica", plasticas = "plastica", ultraflexible = "ultraflexible",
            eco = "eco", duo = "duo", tela = "tela", antiadherente = "antiadherente",
            cohesiva = "cohesiva", autoadherente = "cohesiva", laminado = "laminado",
            yeso = "yeso", tubular = "tubular", kinesiologica = "kinesiologica")

# Variante: ancho o dimensiones, concentración, color, talla o etapa, y si la
# gasa es tejida o no tejida. Devuelve los componentes por separado y una cadena.
extraer_variante_uno <- function(t) {
  toks <- strsplit(t, " ", fixed = TRUE)[[1]]
  conc <- primer(t, "\\b(\\d+(?:\\.\\d+)?)\\s*%")
  dims <- primer(t, "\\b(\\d+(?:\\.\\d+)?x\\d+(?:\\.\\d+)?)(?:cm|mm|pulg)?\\b")
  # Ancho de cintas y vendas: número en mm, cm o pulgadas (o sin unidad delante
  # de "x <largo>yd/m"), convertido a mm.
  ancho <- NA_real_
  a_mm <- primer(t, "\\b(\\d+(?:\\.\\d+)?)mm\\b"); a_cm <- primer(t, "\\b(\\d+(?:\\.\\d+)?)cm\\b")
  a_in <- primer(t, "\\b(\\d+(?:\\.\\d+)?)\\s*pulg\\b")
  a_sin <- primer(t, "\\b(\\d+(?:\\.\\d+)?)\\s*(?:x)?\\s*\\d+(?:\\.\\d+)?(?:yd)\\b")
  if (!is.na(a_mm)) ancho <- num(a_mm) else if (!is.na(a_cm)) ancho <- num(a_cm) * 10 else
    if (!is.na(a_in)) ancho <- num(a_in) * 25.4 else if (!is.na(a_sin)) ancho <- num(a_sin) * 25.4
  if (!is.na(dims)) {
    dn <- num(strsplit(dims, "x", fixed = TRUE)[[1]])
    u_d <- primer(t, "\\b\\d+(?:\\.\\d+)?x\\d+(?:\\.\\d+)?(cm|mm|pulg)?\\b")
    if (is.na(u_d) || !nzchar(u_d)) u_d <- ""
    if (u_d %in% c("", "cm") && dn[2] >= 50 && dn[1] <= 15) {
      ancho <- dn[1] * 10; dims <- NA_character_            # cinta: ancho (cm) x largo (cm)
    } else if (u_d == "" && dn[1] >= 10 && dn[2] <= 10) {
      ancho <- dn[1]; dims <- NA_character_                 # cinta: ancho (mm) x largo (m)
    } else {
      f <- switch(u_d, mm = 0.1, pulg = 2.54, cm = 1, if (all(dn <= 6)) 2.54 else 1)
      dims <- paste(round(dn * f * 2) / 2, collapse = "x")  # cm, redondeado a 0,5
      ancho <- NA_real_                                     # con dimensiones AxB el ancho no aplica
    }
  }
  col <- unique(unname(COLORES[toks[toks %in% names(COLORES)]]))
  tal <- unique(unname(TALLAS[toks[toks %in% names(TALLAS)]]))
  lin <- toks[toks %in% names(LINEAS)]
  linea <- if (length(lin)) paste(sort(unique(unname(LINEAS[lin]))), collapse = "/") else NA_character_
  tejido <- if (grepl("\\bno tejid", t)) "no tejida" else if (grepl("\\btejid", t)) "tejida" else NA_character_
  esteril <- if (grepl("\\bno esteril", t)) "no esteril" else if (grepl("\\besteril", t)) "esteril" else NA_character_
  list(concentracion = if (is.na(conc)) NA_character_ else paste0(conc, "%"),
       dimensiones = dims, ancho_mm = round(ancho, 1),
       color = if (length(col)) paste(sort(col), collapse = "/") else NA_character_,
       talla = if (length(tal)) paste(sort(tal), collapse = "/") else NA_character_,
       tejido = tejido, esteril = esteril, linea = linea)
}

extraer_variante <- function(texto_norm) {
  r <- lapply(texto_norm, extraer_variante_uno)
  d <- data.frame(
    concentracion = vapply(r, `[[`, character(1), "concentracion"),
    dimensiones   = vapply(r, `[[`, character(1), "dimensiones"),
    ancho_mm      = vapply(r, `[[`, numeric(1), "ancho_mm"),
    color         = vapply(r, `[[`, character(1), "color"),
    talla         = vapply(r, `[[`, character(1), "talla"),
    tejido        = vapply(r, `[[`, character(1), "tejido"),
    esteril       = vapply(r, `[[`, character(1), "esteril"),
    linea         = vapply(r, `[[`, character(1), "linea"),
    stringsAsFactors = FALSE)
  partes <- cbind(d$concentracion, d$dimensiones,
                  ifelse(is.na(d$ancho_mm), NA, paste0(d$ancho_mm, " mm")),
                  d$color, d$talla, d$tejido, d$linea)
  d$variante <- apply(partes, 1, function(p) {
    p <- p[!is.na(p)]
    if (length(p)) paste(p, collapse = "; ") else NA_character_
  })
  d
}

# Texto de presentación legible: "600 g (3 x 200 g)", "10 unidad".
formatear_presentacion <- function(valor, unidad, n, total) {
  f <- function(x) format(x, big.mark = ".", decimal.mark = ",", trim = TRUE, drop0trailing = TRUE)
  ifelse(is.na(total), NA_character_,
         ifelse(unidad != "unidad" & !is.na(n) & n > 1,
                paste0(f(total), " ", unidad, " (", f(n), " x ", f(valor), " ", unidad, ")"),
                paste0(f(total), " ", unidad)))
}

# Extrae todos los atributos de un data.frame con nombre_original,
# presentacion_texto_origen y marca_original.
extraer_atributos <- function(d, gaz) {
  texto <- normalizar_texto(paste(d$nombre_original,
                                  ifelse(is.na(d$presentacion_texto_origen), "", d$presentacion_texto_origen)))
  nombre_n <- normalizar_texto(d$nombre_original)
  pres_n <- normalizar_texto(ifelse(is.na(d$presentacion_texto_origen), "", d$presentacion_texto_origen))
  marca <- extraer_marca(nombre_n, d$marca_original, gaz)
  marca[marca %in% "tresm"] <- "3m"
  # Contenido: primero el nombre; si el nombre no trae medida explícita, la presentación.
  c1 <- extraer_contenido(nombre_n)
  c2 <- extraer_contenido(pres_n)
  usar2 <- !c1$contenido_explicito & c2$contenido_explicito
  cont <- c1; cont[usar2, ] <- c2[usar2, ]
  var <- extraer_variante(texto)
  out <- data.frame(id_anuncio = d$id_anuncio, marca = marca,
                    familia_marca = vapply(marca, familia_marca, character(1)),
                    cont, var, stringsAsFactors = FALSE, row.names = NULL)
  out$presentacion <- formatear_presentacion(out$contenido_valor, out$unidad,
                                             out$n_unidades, out$contenido_total)
  out
}

# =============================================================================
# 3. Corrección ortográfica de la consulta
# =============================================================================

# Sinónimos y abreviaturas de la categoría (consulta -> términos del corpus).
# Los usa la estrategia híbrida para expandir la consulta.
SINONIMOS <- list(
  curita = c("cura", "curita"), cura = c("cura", "curita"), bandita = c("cura", "curita"),
  esparadrapo = c("esparadrapo", "cinta"), cinta = c("cinta", "esparadrapo"),
  microporo = c("micropore", "microporosa", "microporo", "microporoso"),
  micropore = c("micropore", "microporosa", "microporo", "microporoso"),
  microporosa = c("micropore", "microporosa", "microporo", "microporoso"),
  peroxido = c("peroxido", "agua", "oxigenada"), oxigenada = c("agua", "oxigenada", "peroxido"),
  yodo = c("yodo", "isodine", "iodopovidona", "yodopovidona", "povidona"),
  isodine = c("isodine", "yodopovidona", "povidona", "yodo"),
  vendaje = c("venda"), venda = c("venda", "vendaje"), bota = c("bota"),
  botiquin = c("botiquin", "kit"), kit = c("kit", "botiquin"),
  aposito = c("aposito", "parche"), parche = c("parche", "aposito"),
  gasa = c("gasa", "compresa"), compresa = c("compresa", "gasa"),
  hielo = c("hielo", "frio", "compresa"), termica = c("frio", "calor"),
  und = c("und"), tab = c("tableta"), sob = c("sobre"),
  merthiolate = c("merthiolate", "timerosal"), mertiolate = c("merthiolate")
)

# Corrige cada palabra de la consulta frente al vocabulario del corpus con la
# distancia de Levenshtein. No corrige: números o palabras con dígitos, palabras
# del vocabulario, marcas del gazetteer, palabras de 3 letras o menos, ni
# sinónimos conocidos. Distancia máxima: 1 (4 a 6 letras), 2 (7 o más). Entre
# candidatos a la misma distancia gana el más frecuente en el corpus.
corregir_consulta <- function(consulta, vocab_freq, marcas = character()) {
  q <- normalizar_texto(consulta, html = FALSE)
  if (!nzchar(q)) return(list(original = consulta, normalizada = q, corregida = q, cambios = character()))
  toks <- strsplit(q, " ", fixed = TRUE)[[1]]
  vocab <- names(vocab_freq)
  marcas_tok <- unique(unlist(strsplit(marcas, " ", fixed = TRUE)))
  cambios <- character()
  for (i in seq_along(toks)) {
    w <- toks[i]
    if (grepl("[0-9]", w) || nchar(w) <= 3 || w %in% vocab || w %in% marcas_tok ||
        w %in% STOPWORDS_ES || w %in% names(SINONIMOS) || lematizar(w) %in% vocab) next
    maxd <- if (nchar(w) >= 7) 2 else 1
    cand <- vocab[abs(nchar(vocab) - nchar(w)) <= maxd & !grepl("[0-9_]", vocab)]
    if (!length(cand)) next
    d <- utils::adist(w, cand)[1, ]
    ok <- which(d <= maxd)
    if (!length(ok)) next
    best <- ok[d[ok] == min(d[ok])]
    elegido <- cand[best][which.max(vocab_freq[cand[best]])]
    cambios <- c(cambios, setNames(elegido, w))
    toks[i] <- elegido
  }
  list(original = consulta, normalizada = q, corregida = paste(toks, collapse = " "),
       cambios = cambios)
}

# =============================================================================
# 4. Representación vectorial (matrices dispersas)
# =============================================================================

# Matriz documento-término dispersa (conteos) a partir de listas de tokens.
matriz_conteos <- function(toks, vocab = NULL) {
  if (is.null(vocab)) vocab <- sort(unique(unlist(toks)), method = "radix")
  i <- rep(seq_along(toks), lengths(toks))
  j <- match(unlist(toks), vocab)
  ok <- !is.na(j)
  Matrix::sparseMatrix(i = i[ok], j = j[ok], x = 1,
                       dims = c(length(toks), length(vocab)),
                       dimnames = list(NULL, vocab))
}

# Filtra el vocabulario por frecuencia de documento: mínimo min_df documentos
# y como máximo una proporción max_df de los documentos.
filtrar_vocabulario <- function(X, min_df = 1, max_df = 0.5) {
  df <- Matrix::colSums(X > 0)
  keep <- df >= min_df & df <= max_df * nrow(X)
  X[, keep, drop = FALSE]
}

normalizar_filas_l2 <- function(X) {
  n <- sqrt(Matrix::rowSums(X^2)); n[n == 0] <- 1
  Matrix::Diagonal(x = 1 / n) %*% X
}

# TF-IDF con tf sublineal (1 + log tf) e idf suavizado; filas normalizadas L2.
ajustar_tfidf <- function(X) {
  N <- nrow(X)
  df <- Matrix::colSums(X > 0)
  idf <- log((1 + N) / (1 + df)) + 1
  list(vocab = colnames(X), idf = idf)
}

aplicar_tfidf <- function(X, modelo) {
  X <- methods::as(X, "CsparseMatrix")
  X@x <- 1 + log(X@x)
  M <- normalizar_filas_l2(X %*% Matrix::Diagonal(x = modelo$idf))
  colnames(M) <- modelo$vocab
  M
}

# BM25 (Robertson y Sparck Jones): se guardan tf, longitudes e idf.
ajustar_bm25 <- function(X, k1 = 1.2, b = 0.75) {
  N <- nrow(X); df <- Matrix::colSums(X > 0)
  dl <- Matrix::rowSums(X)
  list(vocab = colnames(X), idf = log(1 + (N - df + 0.5) / (df + 0.5)),
       X = methods::as(X, "CsparseMatrix"), dl = dl, avgdl = mean(dl), k1 = k1, b = b)
}

puntaje_bm25 <- function(modelo, q_idx) {
  if (!length(q_idx)) return(rep(0, nrow(modelo$X)))
  X <- modelo$X[, q_idx, drop = FALSE]
  norm <- modelo$k1 * (1 - modelo$b + modelo$b * modelo$dl / modelo$avgdl)
  X <- methods::as(X, "TsparseMatrix")
  w <- X@x * (modelo$k1 + 1) / (X@x + norm[X@i + 1]) * modelo$idf[q_idx][X@j + 1]
  s <- numeric(nrow(modelo$X))
  agg <- tapply(w, X@i + 1, sum)
  s[as.integer(names(agg))] <- agg
  s
}

# Texto de cada documento para el buscador: nombre (dos veces, para darle más
# peso que a la descripción), presentación y los primeros 60 tokens de la
# descripción sin HTML ni identificadores.
texto_documento <- function(d, max_desc = 60) {
  desc <- limpiar_identificadores(quitar_html(ifelse(is.na(d$descripcion_original), "", d$descripcion_original)))
  desc_n <- normalizar_texto(desc, html = FALSE)
  desc_n <- vapply(strsplit(desc_n, " ", fixed = TRUE), function(t) paste(head(t, max_desc), collapse = " "), character(1))
  nom_n <- normalizar_texto(d$nombre_original)
  pres_n <- normalizar_texto(ifelse(is.na(d$presentacion_texto_origen), "", d$presentacion_texto_origen))
  # La descripción de La Rebaja repite el nombre: no se duplica.
  desc_n[desc_n == nom_n] <- ""
  list(busqueda = trimws(paste(nom_n, nom_n, pres_n, desc_n)),
       nombre = trimws(paste(nom_n, pres_n)))
}

# =============================================================================
# 5. Ranking: tres estrategias
# =============================================================================
#   "tfidf"   TF-IDF de palabras (unigramas + bigramas) con similitud coseno.
#   "bm25"    BM25 sobre los mismos tokens.
#   "hibrida" TF-IDF de n-gramas de caracteres (3-5) con coseno + expansión por
#             sinónimos + bonificación por coincidencia de atributos extraídos
#             (marca y contenido/unidad de la consulta).

ESTRATEGIAS <- c("TF-IDF de palabras (coseno)" = "tfidf",
                 "BM25" = "bm25",
                 "Híbrida: n-gramas de caracteres + atributos" = "hibrida")

vector_consulta_palabras <- function(q_norm, vocab) {
  toks <- agregar_bigramas(tokenizar(q_norm, ya_normalizado = TRUE))
  matriz_conteos(toks, vocab)
}

expandir_sinonimos <- function(q_norm) {
  toks <- strsplit(q_norm, " ", fixed = TRUE)[[1]]
  extra <- unlist(lapply(lematizar(toks), function(t) SINONIMOS[[t]]))
  extra2 <- unlist(lapply(toks, function(t) SINONIMOS[[t]]))
  # Los términos originales se repiten para pesar más que los sinónimos.
  paste(c(toks, toks, setdiff(unique(c(extra, extra2)), toks)), collapse = " ")
}

# Puntajes de todas las estrategias pedidas para una consulta ya corregida.
puntuar <- function(obj, q_norm, estrategia) {
  if (estrategia == "tfidf") {
    qv <- vector_consulta_palabras(q_norm, obj$tfidf$vocab)
    if (sum(qv) == 0) return(rep(0, nrow(obj$M_tfidf)))
    qv <- aplicar_tfidf(qv, obj$tfidf)
    return(as.numeric(obj$M_tfidf %*% Matrix::t(qv)))
  }
  if (estrategia == "bm25") {
    toks <- agregar_bigramas(tokenizar(q_norm, ya_normalizado = TRUE))[[1]]
    idx <- unique(stats::na.omit(match(toks, obj$bm25$vocab)))
    return(puntaje_bm25(obj$bm25, idx))
  }
  if (estrategia == "hibrida") {
    qx <- expandir_sinonimos(q_norm)
    qv <- matriz_conteos(ngramas_caracteres(qx, ya_normalizado = TRUE), obj$chars$vocab)
    if (sum(qv) == 0) return(rep(0, nrow(obj$M_chars)))
    qv <- aplicar_tfidf(qv, obj$chars)
    s <- as.numeric(obj$M_chars %*% Matrix::t(qv))
    # Bonificación por atributos: contenido y unidad, y marca, si la consulta los trae.
    qa <- extraer_contenido_uno(q_norm)
    at <- obj$docs
    bono <- numeric(length(s))
    if (isTRUE(qa$explicito)) {
      igual <- !is.na(at$contenido_total) & at$unidad == qa$unidad &
        abs(at$contenido_total - qa$contenido_total) <= 0.03 * qa$contenido_total
      bono <- bono + 0.15 * igual
    }
    qtok <- strsplit(q_norm, " ", fixed = TRUE)[[1]]
    marca_q <- unique(obj$gaz$canonica[obj$gaz$forma %in% c(qtok, q_norm)])
    if (length(marca_q)) bono <- bono + 0.10 * (!is.na(at$marca) & at$marca %in% marca_q)
    return(0.75 * s + bono * (s > 0))
  }
  stop("Estrategia desconocida: ", estrategia)
}

# Umbral de relevancia mínima para mostrar un resultado (por estrategia). Un
# documento por debajo no se considera relevante. Se eligieron revisando las
# consultas de evaluación (ver taller_4.Rmd).
UMBRAL_RELEVANCIA <- c(tfidf = 0.12, bm25 = 2.0, hibrida = 0.12)

comparte_palabra <- function(obj, q_norm) {
  toks <- tokenizar(expandir_sinonimos(q_norm), ya_normalizado = TRUE)[[1]]
  idx <- unique(stats::na.omit(match(toks, obj$bm25$vocab)))
  if (!length(idx)) return(rep(FALSE, nrow(obj$bm25$X)))
  Matrix::rowSums(obj$bm25$X[, idx, drop = FALSE]) > 0
}

# Busca y devuelve el ranking (posición, id_anuncio, puntaje) de los documentos
# relevantes. ids_permitidos: anuncios que pasan los filtros del panel lateral.
buscar <- function(obj, consulta, estrategia = "tfidf", n = 10,
                   corregir = TRUE, ids_permitidos = NULL) {
  corr <- if (corregir) corregir_consulta(consulta, obj$vocab_freq, obj$gaz$forma) else
    list(original = consulta, normalizada = normalizar_texto(consulta, html = FALSE),
         corregida = normalizar_texto(consulta, html = FALSE), cambios = character())
  vacio <- data.frame(posicion = integer(), id_anuncio = integer(), puntaje = numeric())
  if (!nzchar(corr$corregida)) return(list(resultados = vacio, consulta = corr, motivo = "vacia"))
  s <- puntuar(obj, corr$corregida, estrategia)
  ok <- s >= UMBRAL_RELEVANCIA[[estrategia]]
  # En la híbrida, los n-gramas de caracteres dan puntajes bajos pero no nulos
  # a casi cualquier texto: se exige además compartir una palabra (lematizada o
  # sinónimo) con la consulta, o una similitud de caracteres alta.
  if (estrategia == "hibrida") ok <- ok & (comparte_palabra(obj, corr$corregida) | s >= 0.30)
  if (!is.null(ids_permitidos)) ok <- ok & obj$docs$id_anuncio %in% ids_permitidos
  if (!any(ok)) return(list(resultados = vacio, consulta = corr, motivo = "sin_relevantes"))
  idx <- which(ok)
  idx <- head(idx[order(-s[idx], obj$docs$id_anuncio[idx])], n)
  list(resultados = data.frame(posicion = seq_along(idx), id_anuncio = obj$docs$id_anuncio[idx],
                               puntaje = round(s[idx], 4)),
       consulta = corr, motivo = "ok")
}

# Señala, dentro de cada unidad, el resultado con menor precio por unidad (sin
# mezclar mL con g, m o unidades).
marcar_mas_barato <- function(res) {
  res$mas_barato <- FALSE
  if (!nrow(res)) return(res)
  for (u in unique(stats::na.omit(res$unidad))) {
    i <- which(res$unidad == u & !is.na(res$precio_unitario))
    if (length(i)) res$mas_barato[i[which.min(res$precio_unitario[i])]] <- TRUE
  }
  res
}

# =============================================================================
# 6. Emparejamiento de productos entre comercios
# =============================================================================

# Reglas sobre atributos: la misma presentación exige marca compatible, mismo
# contenido total y unidad (tolerancia 3 %, para 5 yd = 4,57 m frente a 4,5 m),
# mismo número de unidades y variante compatible. Un atributo ausente en uno de
# los dos anuncios no rechaza el par (los nombres cortos omiten datos).
TOLERANCIA_CONTENIDO <- 0.03

atributos_compatibles <- function(a, b) {
  motivo <- character()
  if (!marcas_compatibles(a$marca, b$marca)) motivo <- c(motivo, "marca")
  if (isTRUE(a$contenido_explicito) && isTRUE(b$contenido_explicito)) {
    if (a$unidad != b$unidad) motivo <- c(motivo, "unidad")
    else if (abs(a$contenido_total - b$contenido_total) >
             TOLERANCIA_CONTENIDO * max(a$contenido_total, b$contenido_total)) motivo <- c(motivo, "contenido")
    else if (a$unidad != "unidad" && !is.na(a$n_unidades) && !is.na(b$n_unidades) &&
             a$n_unidades != b$n_unidades) motivo <- c(motivo, "unidades")
  }
  dif <- function(x, y) !is.na(x) && !is.na(y) && x != y
  if (dif(a$concentracion, b$concentracion)) motivo <- c(motivo, "concentracion")
  if (dif(a$dimensiones, b$dimensiones)) motivo <- c(motivo, "dimensiones")
  if (!is.na(a$ancho_mm) && !is.na(b$ancho_mm) &&
      abs(a$ancho_mm - b$ancho_mm) > 0.1 * max(a$ancho_mm, b$ancho_mm)) motivo <- c(motivo, "ancho")
  col_a <- setdiff(strsplit(a$color %||% NA_character_, "/")[[1]], "surtido")
  col_b <- setdiff(strsplit(b$color %||% NA_character_, "/")[[1]], "surtido")
  if (length(col_a) && length(col_b) && !all(is.na(col_a)) && !all(is.na(col_b)) &&
      !length(intersect(col_a, col_b))) motivo <- c(motivo, "color")
  if (dif(a$talla, b$talla)) motivo <- c(motivo, "talla")
  if (dif(a$tejido, b$tejido)) motivo <- c(motivo, "tejido")
  if (dif(a$esteril, b$esteril)) motivo <- c(motivo, "esteril")
  la <- strsplit(a$linea %||% NA_character_, "/")[[1]]; lb <- strsplit(b$linea %||% NA_character_, "/")[[1]]
  if (!all(is.na(la)) && !all(is.na(lb)) && !length(intersect(la, lb))) motivo <- c(motivo, "linea")
  list(ok = length(motivo) == 0, motivo = paste(motivo, collapse = ","))
}

if (!exists("%||%")) `%||%` <- function(a, b) if (is.null(a)) b else a

# Similitud textual de los nombres: coseno sobre TF-IDF de n-gramas de
# caracteres (robusta a abreviaturas, mayúsculas y unidades pegadas).
matriz_nombres <- function(nombres_norm, modelo = NULL, max_df = 0.5) {
  toks <- ngramas_caracteres(gsub(paste0("\\b(", paste(STOP_DOMINIO, collapse = "|"), ")\\b"), " ", nombres_norm),
                             ya_normalizado = TRUE)
  X <- matriz_conteos(toks, modelo$vocab)
  if (is.null(modelo)) { X <- filtrar_vocabulario(X, min_df = 1, max_df = max_df); modelo <- ajustar_tfidf(X) }
  list(M = aplicar_tfidf(X, modelo), modelo = modelo)
}

UMBRAL_EMPAREJAMIENTO <- 0.40

# Propone pares entre comercios. Para cada par de comercios calcula el coseno
# de todos los pares de anuncios, descarta los que violan las reglas de
# atributos y conserva los pares que son mutuamente el mejor candidato
# (relación uno a uno) con puntaje >= umbral.
emparejar <- function(docs, M, umbral = UMBRAL_EMPAREJAMIENTO, todos = FALSE) {
  comercios <- sort(unique(docs$comercio))
  out <- list()
  for (a in seq_along(comercios)) for (b in seq_along(comercios)) {
    if (b <= a) next
    ia <- which(docs$comercio == comercios[a]); ib <- which(docs$comercio == comercios[b])
    S <- as.matrix(M[ia, , drop = FALSE] %*% Matrix::t(M[ib, , drop = FALSE]))  # |A| x |B| (pequeña)
    S[S < 0.2] <- 0
    nz <- which(S > 0, arr.ind = TRUE)
    if (!nrow(nz)) next
    compat <- vapply(seq_len(nrow(nz)), function(k) {
      atributos_compatibles(docs[ia[nz[k, 1]], ], docs[ib[nz[k, 2]], ])$ok
    }, logical(1))
    S2 <- S; S2[nz[!compat, , drop = FALSE]] <- 0
    mejor_b <- apply(S2, 1, which.max); mejor_a <- apply(S2, 2, which.max)
    cand <- data.frame(i = ia[nz[, 1]], j = ib[nz[, 2]], puntaje = S[nz],
                       compatible = compat,
                       mutuo = mejor_b[nz[, 1]] == nz[, 2] & mejor_a[nz[, 2]] == nz[, 1] & S2[nz] > 0)
    out[[length(out) + 1]] <- cand
  }
  cand <- do.call(rbind, out)
  if (is.null(cand)) cand <- data.frame(i = integer(), j = integer(), puntaje = numeric(),
                                        compatible = logical(), mutuo = logical())
  cand$id_anuncio_a <- docs$id_anuncio[cand$i]; cand$id_anuncio_b <- docs$id_anuncio[cand$j]
  cand$comercio_a <- docs$comercio[cand$i]; cand$comercio_b <- docs$comercio[cand$j]
  cand$propuesto <- cand$compatible & cand$mutuo & cand$puntaje >= umbral
  cand$puntaje <- round(cand$puntaje, 4)
  if (todos) cand else cand[cand$propuesto, ]
}

# Productos emparejados: componentes conexas del grafo de pares aceptados. Un
# producto se conserva solo si tiene a lo sumo un anuncio por comercio.
agrupar_pares <- function(pares) {
  if (!nrow(pares)) return(data.frame(id_anuncio = integer(), grupo = integer()))
  ids <- unique(c(pares$id_anuncio_a, pares$id_anuncio_b))
  padre <- setNames(ids, ids)
  raiz <- function(x) { while (padre[[as.character(x)]] != x) x <- padre[[as.character(x)]]; x }
  for (k in seq_len(nrow(pares))) {
    ra <- raiz(pares$id_anuncio_a[k]); rb <- raiz(pares$id_anuncio_b[k])
    if (ra != rb) padre[[as.character(max(ra, rb))]] <- min(ra, rb)
  }
  g <- vapply(ids, raiz, numeric(1))
  data.frame(id_anuncio = ids, grupo = as.integer(factor(g)))
}

# Evalúa pares propuestos contra pares de referencia (no ordenados).
clave_par <- function(a, b) paste(pmin(a, b), pmax(a, b), sep = "-")

evaluar_pares <- function(propuestos, referencia, universo = NULL) {
  kp <- clave_par(propuestos$id_anuncio_a, propuestos$id_anuncio_b)
  if (!is.null(universo)) kp <- kp[universo]
  kr <- clave_par(referencia$id_anuncio_a, referencia$id_anuncio_b)
  tp <- sum(kp %in% kr); fp <- sum(!kp %in% kr); fn <- sum(!kr %in% kp)
  p <- if (tp + fp > 0) tp / (tp + fp) else NA_real_
  r <- if (tp + fn > 0) tp / (tp + fn) else NA_real_
  data.frame(vp = tp, fp = fp, fn = fn, precision = p, recall = r,
             f1 = if (!is.na(p) && !is.na(r) && p + r > 0) 2 * p * r / (p + r) else NA_real_)
}

# =============================================================================
# 7. Agrupación por temas: k-means esférico sobre TF-IDF (disperso)
# =============================================================================

# k-means con similitud coseno: las filas de M están normalizadas L2 y los
# centroides también. Mantiene M dispersa; solo los k centroides son densos.
kmeans_esferico <- function(M, k, iter = 50, semilla = 2026, reinicios = 5) {
  mejor <- NULL
  set.seed(semilla)
  for (r in seq_len(reinicios)) {
    # Inicialización k-means++ con distancia coseno
    n <- nrow(M); cent_idx <- sample.int(n, 1)
    for (h in 2:k) {
      S <- as.matrix(M %*% Matrix::t(M[cent_idx, , drop = FALSE]))
      d <- pmax(0, 1 - apply(S, 1, max))
      cent_idx <- c(cent_idx, sample.int(n, 1, prob = d^2 + 1e-12))
    }
    C <- as.matrix(M[cent_idx, , drop = FALSE])
    asig <- rep(0L, n)
    for (it in seq_len(iter)) {
      S <- as.matrix(M %*% t(C))
      nueva <- max.col(S, ties.method = "first")
      if (all(nueva == asig)) break
      asig <- nueva
      for (h in seq_len(k)) {
        idx <- which(asig == h)
        if (!length(idx)) { C[h, ] <- as.matrix(M[sample.int(n, 1), , drop = FALSE]); next }
        v <- Matrix::colSums(M[idx, , drop = FALSE]); C[h, ] <- v / sqrt(sum(v^2))
      }
    }
    obj <- sum(S[cbind(seq_len(n), asig)])
    if (is.null(mejor) || obj > mejor$objetivo)
      mejor <- list(cluster = asig, centros = C, objetivo = obj, k = k)
  }
  colnames(mejor$centros) <- colnames(M)
  mejor
}

# Silueta media con distancia coseno (n pequeño: la matriz n x n de similitudes
# de documentos se calcula una vez; no se densifica la matriz documento-término).
silueta_coseno <- function(S, cluster) {
  D <- 1 - S
  ks <- sort(unique(cluster))
  s <- numeric(length(cluster))
  for (i in seq_along(cluster)) {
    propio <- cluster == cluster[i]; propio[i] <- FALSE
    if (!any(propio)) { s[i] <- 0; next }
    a <- mean(D[i, propio])
    b <- min(vapply(setdiff(ks, cluster[i]), function(h) mean(D[i, cluster == h]), numeric(1)))
    s[i] <- (b - a) / max(a, b)
  }
  s
}

terminos_principales <- function(centros, n = 8) {
  apply(centros, 1, function(v) paste(names(sort(v, decreasing = TRUE))[seq_len(n)], collapse = ", "))
}

# Nombre de un grupo a partir de sus términos principales, con un diccionario
# de términos clave de la categoría (revisado a mano en taller_4.Rmd). Si
# ningún término clave aparece, el nombre son los tres primeros términos.
NOMBRES_TEMA <- c(
  "cura|curita" = "Curitas y curas adhesivas",
  "micropore|microporo|microporosa|microporoso|transpore" = "Cintas microporosas",
  "esparadrapo" = "Esparadrapos",
  "yeso" = "Vendas de yeso",
  "flexible" = "Vendas flexibles",
  "algodon" = "Algodón",
  "venda|elastica|cohesiva" = "Vendas elásticas",
  "gasa" = "Gasas",
  "aposito|duoderm|aquacel|tegaderm|espuma" = "Apósitos para heridas",
  "alcohol" = "Alcohol, jabones y toallas antisépticas",
  "agua|oxigenada" = "Agua oxigenada",
  "clorhexidina|jabon|yodo|isodine|antiseptico|solucion" = "Soluciones antisépticas",
  "botiquin" = "Botiquines y kits",
  "parche" = "Parches",
  "compresa|frio|calor|gel|tubo" = "Geles, compresas frío/calor y cremas",
  "fixomull|cinta" = "Cintas de fijación"
)

# Palabras que no se usan para agrupar por temas: marcas (agruparían por
# fabricante, no por tipo de producto), colores (son variantes) y palabras
# promocionales. Se conservan las marcas que en el habla funcionan como nombre
# del producto (curitas, micropore, isodine...).
MARCAS_GENERICAS <- c("curitas", "micropore", "transpore", "isodine", "menticol", "merthiolate",
                      "fixomull", "tegaderm", "duoderm", "aquacel", "gypsona", "leukotape", "dioxogen",
                      "microdacyn", "sulfaplata", "aseptidina", "iodoplus", "bactroderm", "fitostimoline",
                      "metaclor")
stop_temas <- function(gaz) {
  marcas_tok <- setdiff(unique(unlist(strsplit(gaz$forma, " ", fixed = TRUE))), MARCAS_GENERICAS)
  unique(c(STOP_DOMINIO, marcas_tok, names(COLORES), "color", "para", "no", "con", "sin"))
}

# Nombre de cada grupo: el primer término principal que aparece en el
# diccionario NOMBRES_TEMA; si el nombre ya se usó, se agrega el término entre
# paréntesis. Un grupo con cohesión baja (similitud media al centroide < 0,35)
# se marca como mixto.
nombrar_grupos <- function(terminos, cohesion = NULL) {
  usados <- character()
  out <- character(length(terminos))
  for (h in seq_along(terminos)) {
    tt <- strsplit(terminos[h], ", ", fixed = TRUE)[[1]][1:3]
    nom <- NA_character_
    for (w in tt) {
      for (p in names(NOMBRES_TEMA)) if (grepl(paste0("^(", p, ")$"), w)) { nom <- NOMBRES_TEMA[[p]]; break }
      if (!is.na(nom)) break
    }
    if (is.na(nom)) nom <- paste(tt, collapse = " / ")
    if (nom %in% usados) nom <- paste0(nom, " (", tt[1], if (tt[1] != tt[2]) paste0(", ", tt[2]), ")")
    if (!is.null(cohesion) && !is.na(cohesion[h]) && cohesion[h] < 0.35) nom <- paste0(nom, " - grupo mixto")
    usados <- c(usados, nom)
    out[h] <- nom
  }
  out
}

# Asigna documentos nuevos al tema más cercano sin reajustar k-means (se usa
# cuando la aplicación recibe anuncios nuevos; el reajuste completo se hace con
# construir_objetos.R).
asignar_tema <- function(obj, textos_nombre) {
  toks <- tokenizar(textos_nombre, ya_normalizado = TRUE, stop_extra = stop_temas(obj$gaz))
  toks <- lapply(toks, function(t) t[!grepl("[0-9]", t)])
  M <- aplicar_tfidf(matriz_conteos(toks, obj$temas_modelo$vocab), obj$temas_modelo)
  max.col(as.matrix(M %*% t(obj$temas_centros)), ties.method = "first")
}

# =============================================================================
# 8. Construcción de los objetos precalculados
# =============================================================================

RUTA_OBJETOS <- "objetos_texto.rds"

# Índices del buscador a partir de los textos ya normalizados:
#   TF-IDF de palabras (unigramas + bigramas; se descartan los términos que
#   aparecen en más del 50 % de los documentos), BM25 sobre la misma matriz,
#   TF-IDF de n-gramas de caracteres (mínimo 2 documentos) y el vocabulario con
#   frecuencias para la corrección ortográfica.
indexar_corpus <- function(textos_norm, min_df_chars = 2) {
  toks <- agregar_bigramas(tokenizar(textos_norm, ya_normalizado = TRUE))
  Xw <- filtrar_vocabulario(matriz_conteos(toks), min_df = 1, max_df = 0.5)
  tfidf <- ajustar_tfidf(Xw)
  Xc <- filtrar_vocabulario(matriz_conteos(ngramas_caracteres(textos_norm, ya_normalizado = TRUE)),
                            min_df = min_df_chars, max_df = 0.5)
  chars <- ajustar_tfidf(Xc)
  palabras <- unlist(strsplit(paste(textos_norm), " ", fixed = TRUE))
  palabras <- palabras[grepl("^[a-z]{2,}$", palabras) & !palabras %in% STOPWORDS_ES]
  vf <- sort(table(palabras), decreasing = TRUE)
  list(tfidf = tfidf, M_tfidf = aplicar_tfidf(Xw, tfidf), bm25 = ajustar_bm25(Xw),
       chars = chars, M_chars = aplicar_tfidf(Xc, chars), X_palabras = Xw,
       vocab_freq = setNames(as.integer(vf), names(vf)))
}

corpus_anuncios <- function(con) {
  DBI::dbGetQuery(con, "
    SELECT a.id_anuncio, c.nombre AS comercio, a.nombre_original, a.descripcion_original,
           a.presentacion_texto_origen, a.marca_original, a.subcategoria_origen,
           a.subcategoria, a.url, a.incluido
    FROM anuncios a JOIN comercios c ON c.id_comercio = a.id_comercio
    ORDER BY a.id_anuncio")
}

# Construye todo a partir de la base y lo guarda en tablas propias de la base y
# en objetos_texto.rds. No modifica ninguna columna existente. Devuelve el
# objeto (lista) que usa la aplicación.
construir_objetos_texto <- function(con, ruta_rds = RUTA_OBJETOS, revisiones = "revisiones",
                                    k_temas = NULL, verbose = TRUE, rapido = FALSE) {
  # rapido = TRUE (la usa la aplicación tras una actualización): conserva el k
  # de la última construcción y no recalcula la curva de silueta.
  previo <- if (rapido && file.exists(ruta_rds)) readRDS(ruta_rds) else NULL
  t0 <- Sys.time()
  msg <- function(...) if (verbose) message(...)
  todos <- corpus_anuncios(con)
  d <- todos[todos$incluido == 1, ]
  msg("Corpus: ", nrow(d), " anuncios incluidos (", sum(todos$incluido == 0), " excluidos)")

  # Textos procesados (tabla corpus_texto)
  tx <- texto_documento(d)
  d$texto_busqueda <- tx$busqueda
  d$texto_nombre <- tx$nombre

  # Atributos (tabla atributos_texto)
  gaz <- construir_gazetteer(todos$marca_original)
  at <- extraer_atributos(d, gaz)
  docs <- cbind(d[, c("id_anuncio", "comercio", "nombre_original", "subcategoria_origen",
                      "subcategoria", "url")], at[, -1])

  # Representaciones del buscador
  ind <- indexar_corpus(d$texto_busqueda)

  # Emparejamiento
  mn <- matriz_nombres(d$texto_nombre)
  cand <- emparejar(docs, mn$M, todos = TRUE)
  pares <- cand[cand$propuesto, ]
  pares$metodo <- sprintf("coseno n-gramas de caracteres + reglas de atributos (umbral %.2f)", UMBRAL_EMPAREJAMIENTO)
  pares$estado <- "propuesta"
  # Estado: validada o rechazada según la revisión manual (pares_revisados.csv)
  # y, para La Rebaja y Locatel, según el EAN (solo como referencia de
  # evaluación, nunca como entrada del método).
  rev_path <- file.path(revisiones, "pares_revisados.csv")
  if (file.exists(rev_path)) {
    rv <- utils::read.csv(rev_path, stringsAsFactors = FALSE, fileEncoding = "UTF-8")
    k_rv <- clave_par(rv$id_anuncio_a, rv$id_anuncio_b)
    k_p <- clave_par(pares$id_anuncio_a, pares$id_anuncio_b)
    m <- match(k_p, k_rv)
    pares$estado[!is.na(m)] <- ifelse(rv$correcto[m[!is.na(m)]] == 1, "validada", "rechazada")
  }
  ref <- pares_referencia(con)
  k_ref <- clave_par(ref$id_anuncio_a, ref$id_anuncio_b)
  k_p <- clave_par(pares$id_anuncio_a, pares$id_anuncio_b)
  eva <- ean_por_anuncio(con)
  ea <- eva$ean[match(pares$id_anuncio_a, eva$id_anuncio)]
  eb <- eva$ean[match(pares$id_anuncio_b, eva$id_anuncio)]
  pares$estado[pares$estado == "propuesta" & k_p %in% k_ref] <- "validada"
  pares$estado[pares$estado == "propuesta" & !is.na(ea) & !is.na(eb) & ea != eb &
                 !k_p %in% k_ref] <- "rechazada"

  # Productos emparejados (para la canasta): solo pares validados
  val <- pares[pares$estado == "validada", ]
  grp <- agrupar_pares(val)
  grp$comercio <- docs$comercio[match(grp$id_anuncio, docs$id_anuncio)]
  ok_g <- tapply(grp$comercio, grp$grupo, function(x) !any(duplicated(x)))
  grp <- grp[grp$grupo %in% as.integer(names(ok_g)[ok_g]), ]

  # Temas: TF-IDF de palabras del nombre (sin descripción, que solo existe en
  # dos comercios y sesgaría los grupos hacia el comercio).
  toks_n <- tokenizar(d$texto_nombre, ya_normalizado = TRUE, stop_extra = stop_temas(gaz))
  toks_n <- lapply(toks_n, function(t) t[!grepl("[0-9]", t)])
  Xn <- filtrar_vocabulario(matriz_conteos(toks_n), min_df = 2, max_df = 0.3)
  tf_n <- ajustar_tfidf(Xn)
  M_n <- aplicar_tfidf(Xn, tf_n)
  S_docs <- as.matrix(Matrix::tcrossprod(M_n))
  ks <- 6:20
  if (!is.null(previo)) { ks <- previo$silueta$k; k_temas <- previo$k_temas }
  sil <- if (!is.null(previo)) previo$silueta$silueta else vapply(ks, function(k) mean(silueta_coseno(S_docs, kmeans_esferico(M_n, k, reinicios = 10)$cluster)), numeric(1))
  # k: el de mayor silueta entre 8 y 16 (más de 16 grupos no sirve como filtro
  # en la aplicación y fragmenta subcategorías claras; menos de 8 mezcla tipos de producto).
  if (is.null(k_temas)) { rango <- ks >= 8 & ks <= 16; k_temas <- ks[rango][which.max(sil[rango])] }
  km <- kmeans_esferico(M_n, k_temas, reinicios = 10)
  term <- terminos_principales(km$centros)
  cohesion <- vapply(seq_len(k_temas), function(h) {
    i <- which(km$cluster == h); if (!length(i)) return(NA_real_)
    mean(as.numeric(M_n[i, , drop = FALSE] %*% km$centros[h, ]))
  }, numeric(1))
  temas <- data.frame(id_tema = seq_len(k_temas), nombre = nombrar_grupos(term, cohesion),
                      terminos = term, n = as.integer(table(factor(km$cluster, levels = seq_len(k_temas)))),
                      cohesion = round(cohesion, 3), stringsAsFactors = FALSE)
  docs$id_tema <- km$cluster
  docs$tema <- temas$nombre[km$cluster]

  # ---- Guardar en la base (tablas propias; no se tocan las existentes) ----
  guardar_tablas_texto(con, d, docs, pares, grp, temas, cand)

  obj <- list(
    creado = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z"),
    n_docs = nrow(d), ids = d$id_anuncio,
    docs = docs, gaz = gaz, vocab_freq = ind$vocab_freq,
    tfidf = ind$tfidf, M_tfidf = ind$M_tfidf, bm25 = ind$bm25,
    chars = ind$chars, M_chars = ind$M_chars,
    nombres = mn$modelo, M_nombres = mn$M,
    temas = temas, silueta = data.frame(k = ks, silueta = sil), k_temas = k_temas,
    temas_modelo = tf_n, temas_centros = km$centros, M_temas = M_n,
    firma = firma_corpus(con)
  )
  saveRDS(obj, ruta_rds, compress = "xz")
  msg(sprintf("Objetos guardados en %s (%.1f s)", ruta_rds, as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  invisible(obj)
}

# Firma del corpus: si cambia (anuncios nuevos tras una actualización), los
# objetos deben reconstruirse.
firma_corpus <- function(con) {
  r <- DBI::dbGetQuery(con, "SELECT COUNT(*) AS n, MAX(id_anuncio) AS m FROM anuncios WHERE incluido = 1")
  paste(r$n, r$m, sep = ":")
}

# Carga los objetos; si no existen o la base tiene anuncios nuevos, los reconstruye.
cargar_objetos_texto <- function(con, ruta_rds = RUTA_OBJETOS) {
  if (file.exists(ruta_rds)) {
    obj <- readRDS(ruta_rds)
    if (identical(obj$firma, firma_corpus(con))) return(obj)
  }
  construir_objetos_texto(con, ruta_rds, verbose = FALSE)
}

ean_por_anuncio <- function(con) {
  DBI::dbGetQuery(con, "SELECT id_anuncio, NULLIF(TRIM(ean), '') AS ean FROM anuncios WHERE incluido = 1")
}

# Pares de referencia (SOLO para evaluar): los 8 comparables en los 3 comercios
# (24 pares) y los anuncios de comercios distintos que comparten EAN.
pares_referencia <- function(con) {
  comp <- DBI::dbGetQuery(con, "
    SELECT a.id_anuncio, a.id_comparable AS clave, c.nombre AS comercio
    FROM anuncios a JOIN comercios c USING (id_comercio)
    WHERE a.id_comparable IS NOT NULL AND a.incluido = 1")
  comp$clave <- paste0("C", comp$clave)
  ean <- DBI::dbGetQuery(con, "
    SELECT a.id_anuncio, TRIM(a.ean) AS clave, c.nombre AS comercio
    FROM anuncios a JOIN comercios c USING (id_comercio)
    WHERE a.incluido = 1 AND a.ean IS NOT NULL AND LENGTH(TRIM(a.ean)) >= 8")
  pares_de <- function(t, fuente) {
    out <- list()
    for (k in unique(t$clave)) {
      g <- t[t$clave == k, ]
      if (length(unique(g$comercio)) < 2) next
      cmb <- utils::combn(nrow(g), 2)
      for (h in seq_len(ncol(cmb))) {
        x <- g[cmb[1, h], ]; y <- g[cmb[2, h], ]
        if (x$comercio != y$comercio)
          out[[length(out) + 1]] <- data.frame(id_anuncio_a = x$id_anuncio, id_anuncio_b = y$id_anuncio,
                                               fuente = fuente, clave = k)
      }
    }
    do.call(rbind, out)
  }
  r <- rbind(pares_de(comp, "comparables"), pares_de(ean, "EAN"))
  r <- r[!duplicated(clave_par(r$id_anuncio_a, r$id_anuncio_b)), ]
  rownames(r) <- NULL
  r
}

guardar_tablas_texto <- function(con, d, docs, pares, grp, temas, cand) {
  DBI::dbWithTransaction(con, {
    for (t in c("corpus_texto", "atributos_texto", "emparejamientos_auto", "candidatos_emparejamiento",
                "productos_auto", "temas", "temas_anuncio"))
      DBI::dbExecute(con, paste("DROP TABLE IF EXISTS", t))
    DBI::dbExecute(con, "CREATE TABLE corpus_texto (
      id_anuncio INTEGER PRIMARY KEY REFERENCES anuncios(id_anuncio),
      texto_busqueda TEXT, texto_nombre TEXT, n_tokens INTEGER)")
    DBI::dbAppendTable(con, "corpus_texto", data.frame(
      id_anuncio = d$id_anuncio, texto_busqueda = d$texto_busqueda, texto_nombre = d$texto_nombre,
      n_tokens = lengths(strsplit(d$texto_nombre, " ", fixed = TRUE))))

    DBI::dbExecute(con, "CREATE TABLE atributos_texto (
      id_anuncio INTEGER PRIMARY KEY REFERENCES anuncios(id_anuncio),
      marca TEXT, familia_marca TEXT, contenido_valor REAL, unidad TEXT, n_unidades REAL,
      contenido_total REAL, contenido_explicito INTEGER, concentracion TEXT, dimensiones TEXT,
      ancho_mm REAL, color TEXT, talla TEXT, tejido TEXT, esteril TEXT, linea TEXT, variante TEXT,
      presentacion TEXT)")
    cols <- c("id_anuncio", "marca", "familia_marca", "contenido_valor", "unidad", "n_unidades",
              "contenido_total", "contenido_explicito", "concentracion", "dimensiones", "ancho_mm",
              "color", "talla", "tejido", "esteril", "linea", "variante", "presentacion")
    a <- docs[, cols]; a$contenido_explicito <- as.integer(a$contenido_explicito)
    DBI::dbAppendTable(con, "atributos_texto", a)

    DBI::dbExecute(con, "CREATE TABLE emparejamientos_auto (
      id_par INTEGER PRIMARY KEY AUTOINCREMENT,
      id_anuncio_a INTEGER REFERENCES anuncios(id_anuncio),
      id_anuncio_b INTEGER REFERENCES anuncios(id_anuncio),
      puntaje REAL, metodo TEXT,
      estado TEXT CHECK (estado IN ('propuesta', 'validada', 'rechazada')),
      fecha TEXT, UNIQUE (id_anuncio_a, id_anuncio_b))")
    if (nrow(pares)) DBI::dbAppendTable(con, "emparejamientos_auto", data.frame(
      id_anuncio_a = pares$id_anuncio_a, id_anuncio_b = pares$id_anuncio_b,
      puntaje = pares$puntaje, metodo = pares$metodo, estado = pares$estado,
      fecha = format(Sys.time(), "%Y-%m-%dT%H:%M:%S")))

    # Candidatos con puntaje >= 0.30 (para la curva precisión-exhaustividad y la revisión)
    cc <- cand[cand$puntaje >= 0.30, ]
    DBI::dbExecute(con, "CREATE TABLE candidatos_emparejamiento (
      id_anuncio_a INTEGER, id_anuncio_b INTEGER, puntaje REAL,
      compatible INTEGER, mutuo INTEGER)")
    if (nrow(cc)) DBI::dbAppendTable(con, "candidatos_emparejamiento", data.frame(
      id_anuncio_a = cc$id_anuncio_a, id_anuncio_b = cc$id_anuncio_b, puntaje = cc$puntaje,
      compatible = as.integer(cc$compatible), mutuo = as.integer(cc$mutuo)))

    DBI::dbExecute(con, "CREATE TABLE productos_auto (
      id_producto_auto INTEGER, id_anuncio INTEGER PRIMARY KEY REFERENCES anuncios(id_anuncio),
      n_comercios INTEGER)")
    if (nrow(grp)) {
      nc <- tapply(grp$comercio, grp$grupo, function(x) length(unique(x)))
      DBI::dbAppendTable(con, "productos_auto", data.frame(
        id_producto_auto = grp$grupo, id_anuncio = grp$id_anuncio,
        n_comercios = as.integer(nc[as.character(grp$grupo)])))
    }

    DBI::dbExecute(con, "CREATE TABLE temas (id_tema INTEGER PRIMARY KEY, nombre TEXT, terminos TEXT, n INTEGER, cohesion REAL)")
    DBI::dbAppendTable(con, "temas", temas)
    DBI::dbExecute(con, "CREATE TABLE temas_anuncio (
      id_anuncio INTEGER PRIMARY KEY REFERENCES anuncios(id_anuncio), id_tema INTEGER REFERENCES temas(id_tema))")
    DBI::dbAppendTable(con, "temas_anuncio", data.frame(id_anuncio = docs$id_anuncio, id_tema = docs$id_tema))
    crear_vistas_texto(con)
  })
}

# Vistas de las nuevas funcionalidades.
crear_vistas_texto <- function(con) {
  DBI::dbExecute(con, "DROP VIEW IF EXISTS v_ultimo_precio_texto")
  DBI::dbExecute(con, "
    CREATE VIEW v_ultimo_precio_texto AS
    SELECT a.id_anuncio, c.nombre AS comercio, a.nombre_original AS nombre, a.url,
           a.subcategoria, t.marca, t.presentacion, t.contenido_total, t.unidad,
           o.precio, SUBSTR(o.fecha_hora_consulta, 1, 10) AS fecha, o.disponible,
           CASE WHEN o.precio IS NOT NULL AND t.contenido_total > 0
                THEN ROUND(o.precio * 1.0 / t.contenido_total, 2) END AS precio_unitario
    FROM anuncios a
    JOIN comercios c ON c.id_comercio = a.id_comercio
    LEFT JOIN atributos_texto t ON t.id_anuncio = a.id_anuncio
    LEFT JOIN observaciones o ON o.id_observacion = (
      SELECT o2.id_observacion FROM observaciones o2
      JOIN ejecuciones e ON e.id_ejecucion = o2.id_ejecucion AND e.estado = 'completa'
      WHERE o2.id_anuncio = a.id_anuncio AND o2.precio IS NOT NULL
      ORDER BY o2.fecha_hora_consulta DESC LIMIT 1)
    WHERE a.incluido = 1")
  # Canasta ampliada: los 8 comparables (id 1-8) y los productos emparejados
  # automáticamente con pares validados en los tres comercios (id 1000 + grupo).
  DBI::dbExecute(con, "DROP VIEW IF EXISTS v_canasta")
  DBI::dbExecute(con, "
    CREATE VIEW v_canasta AS
    SELECT fecha, id_comparable, producto, comercio, precio, disponible, 'comparable' AS origen
    FROM v_comparables
    UNION ALL
    SELECT SUBSTR(o.fecha_hora_consulta, 1, 10) AS fecha,
           1000 + p.id_producto_auto AS id_comparable,
           (SELECT 'Auto: ' || a2.nombre_original FROM productos_auto p2
              JOIN anuncios a2 ON a2.id_anuncio = p2.id_anuncio
             WHERE p2.id_producto_auto = p.id_producto_auto
             ORDER BY a2.id_comercio LIMIT 1) AS producto,
           c.nombre AS comercio, o.precio, o.disponible, 'emparejamiento automático' AS origen
    FROM productos_auto p
    JOIN anuncios a ON a.id_anuncio = p.id_anuncio
    JOIN comercios c ON c.id_comercio = a.id_comercio
    JOIN observaciones o ON o.id_anuncio = a.id_anuncio
    WHERE p.n_comercios = 3 AND o.precio IS NOT NULL
      AND p.id_producto_auto NOT IN (
            SELECT p3.id_producto_auto FROM productos_auto p3
            JOIN anuncios a3 ON a3.id_anuncio = p3.id_anuncio
            WHERE a3.id_comparable IS NOT NULL)
      AND o.id_ejecucion IN (SELECT id_ejecucion FROM ejecuciones WHERE estado = 'completa')
      AND o.id_observacion IN (SELECT MAX(id_observacion) FROM observaciones
                               GROUP BY id_anuncio, SUBSTR(fecha_hora_consulta, 1, 10))")
  invisible(TRUE)
}
