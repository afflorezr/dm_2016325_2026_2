# =============================================================================
# texto.R — Taller 4: procesamiento de texto, extracción de atributos,
# corrección de consultas, representaciones, buscador, emparejamiento y temas.
#
# Módulo único que llaman la aplicación (app.R), el script de precálculo
# (precalcular.R), el documento (taller_4.qmd) y las pruebas (tests/).
# Ninguna función de este archivo modifica los campos de los talleres
# anteriores: las versiones procesadas van a tablas propias.
#
# Dependencias: stringi, Matrix, cluster (silueta); irlba (LSA) opcional. La distancia
# de Levenshtein se calcula con utils::adist (R base).
# =============================================================================

library(stringi)
library(Matrix)

# -----------------------------------------------------------------------------
# 1. Limpieza y normalización
# -----------------------------------------------------------------------------

# Notas internas de edición que Locatel publicó dentro de 7 descripciones,
# p. ej. "[VALIDAR sabor: la ficha actual dice fresa]". Vienen del sitio (están
# en los JSON crudos), no son texto del producto: se quitan de la versión limpia.
PATRON_NOTAS_EDICION <- "\\[\\s*VALIDAR[^\\]]*\\]"

# Quita etiquetas HTML y decodifica entidades (&aacute; -> á, &nbsp; -> espacio).
limpiar_html <- function(x) {
  x <- ifelse(is.na(x), "", x)
  x <- stri_replace_all_regex(x, "(?i)<br\\s*/?>|</p>|</h\\d>|</li>", " ")
  x <- stri_replace_all_regex(x, "<[^>]*>", " ")
  ent <- c("&nbsp;" = " ", "&amp;" = "&", "&quot;" = "\"", "&#39;" = "'",
           "&lt;" = "<", "&gt;" = ">", "&aacute;" = "á", "&eacute;" = "é",
           "&iacute;" = "í", "&oacute;" = "ó", "&uacute;" = "ú", "&ntilde;" = "ñ",
           "&Aacute;" = "Á", "&Eacute;" = "É", "&Iacute;" = "Í", "&Oacute;" = "Ó",
           "&Uacute;" = "Ú", "&Ntilde;" = "Ñ", "&uuml;" = "ü", "&reg;" = " ",
           "&trade;" = " ", "&copy;" = " ", "&deg;" = "°")
  x <- stri_replace_all_fixed(x, names(ent), ent, vectorize_all = FALSE)
  x <- stri_replace_all_regex(x, "&#(\\d+);", " ")
  x <- stri_replace_all_regex(x, PATRON_NOTAS_EDICION, " ")
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

# Separa nombre y descripción de texto_original ("<nombre> | <descripción>").
separar_texto_original <- function(texto_original) {
  partes <- stri_split_fixed(ifelse(is.na(texto_original), "", texto_original),
                             " | ", n = 2, simplify = TRUE)
  if (ncol(partes) < 2) partes <- cbind(partes, "")
  list(nombre = partes[, 1], descripcion = ifelse(is.na(partes[, 2]), "", partes[, 2]))
}

# Normalización común a todo el módulo. Decisiones (justificadas en el .qmd):
#  - minúsculas y Unicode NFKD sin tildes: "Fórmula" y "FORMULA" son el mismo
#    término; en esta categoría ninguna tilde distingue productos;
#  - los números y las unidades se conservan y se estandarizan, porque definen
#    la presentación: "400Gr", "400 gr", "400 gramos" -> "400 g";
#    "1.000 ml" -> "1000 ml"; "1,5 L" -> "1.5 l"; "x3" -> "x 3";
#  - "10+" (Pediasure 10+) se conserva como "10plus" para no perder la línea;
#  - el resto de la puntuación se reemplaza por espacio.
normalizar <- function(x, html = TRUE) {
  x <- ifelse(is.na(x), "", x)
  if (html) x <- limpiar_html(x)
  x <- stri_trans_tolower(x)
  x <- stri_trans_general(x, "Latin-ASCII")
  x <- stri_replace_all_regex(x, "(\\d+)\\s*\\+(?=\\s*(?:[a-z]|$))", "$1plus")
  # Separador de miles en g/ml ("1.000 ml") y coma decimal ("1,5 l")
  x <- stri_replace_all_regex(x, "\\b([1-9]\\d{0,2})[.,](\\d{3})(?=\\s*(?:g|gr|grs|gramos|ml|mg)\\b)", "$1$2")
  x <- stri_replace_all_regex(x, "(\\d),(\\d)", "$1.$2")
  # Unidades pegadas o en otra forma -> forma estándar separada del número
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:gramos|gramo|grs|gr|g)\\b", "$1 g")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:mililitros|ml)\\b", "$1 ml")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:kilogramos|kg)\\b", "$1 kg")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:litros|litro|lts|lt|l)\\b", "$1 l")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:onzas|onza|oz)\\b", "$1 oz")
  x <- stri_replace_all_regex(x, "(\\d)\\s*(?:libras|lbs|lb)\\b", "$1 lb")
  x <- stri_replace_all_regex(x, "\\bx(\\d)", "x $1")
  x <- stri_replace_all_regex(x, "(\\d)x\\b", "$1 x")
  x <- stri_replace_all_regex(x, "[^a-z0-9.+ ]", " ")
  x <- stri_replace_all_regex(x, "(?<!\\d)\\.|\\.(?!\\d)", " ")   # punto que no es decimal
  stri_trim_both(stri_replace_all_regex(x, "\\s+", " "))
}

# Lista de palabras vacías revisada a mano (no se usa la lista genérica a
# ciegas). Se CONSERVAN porque cambian el producto: "sin" (sin azúcar, sin
# lactosa, sin sabor), "con" (con proteína, con fibra), "para" (para diabetes),
# "bajo"/"alto" (bajo en proteína, alto en proteína) y "x" se trata aparte
# (separador de presentación, no aporta como término).
STOPWORDS <- c("de", "la", "el", "en", "y", "a", "los", "las", "del", "al", "un",
               "una", "unos", "unas", "por", "su", "sus", "tu", "tus", "que", "es",
               "se", "o", "lo", "le", "les", "como", "mas", "muy", "este", "esta",
               "estos", "estas", "ese", "esa", "son", "ser", "has", "ha", "te",
               "nos", "mi", "mis", "cada", "c", "u", "x", "e", "ya", "hasta",
               "desde", "entre", "sobre", "tambien", "pero", "si", "no", "porque",
               "cuando", "donde", "todo", "toda", "todos", "todas", "otro", "otra",
               "puede", "pueden", "tiene", "tienen", "sera", "fue", "hay")

tokenizar <- function(x_norm, quitar_stopwords = TRUE) {
  tk <- stri_split_regex(x_norm, "\\s+", omit_empty = TRUE)
  if (quitar_stopwords) tk <- lapply(tk, function(t) t[!t %in% STOPWORDS])
  tk
}

# -----------------------------------------------------------------------------
# 2. Extracción de atributos con reglas
# -----------------------------------------------------------------------------

# Fabricantes / laboratorios: el campo "marca" de algunos sitios trae el
# fabricante y no la línea comercial (Cruz Verde dice "Abbott" para Ensure,
# Glucerna y PediaSure). Se extraen en un campo aparte.
FABRICANTES <- c("abbott" = "Abbott", "nestle" = "Nestlé", "nutricia" = "Nutricia",
                 "fresenius" = "Fresenius Kabi", "boydorr" = "Boydorr",
                 "boydor" = "Boydorr", "kabi" = "Fresenius Kabi")

# Gazetteer de marcas construido a partir del corpus: (a) los valores del campo
# marca de los tres sitios, (b) las marcas del Taller 2 (MARCAS_STD de
# scraper.R) y (c) las palabras con las que empiezan los nombres. Las variantes
# de escritura se unifican con distancia de Levenshtein normalizada:
#     d(a, b) / max(|a|, |b|) <= UMBRAL_MARCA   (y |a|, |b| >= 4)
# Con 0.25 se unían marcas distintas (Prosure/ProSource, d = 2; Fortini/
# Fortisip, d = 2); con 0.15 solo se unen errores de una letra en marcas de
# 7+ letras ("Portisip" -> Fortisip).
# La forma canónica de cada grupo es la variante más frecuente.
UMBRAL_MARCA <- 0.15

# Términos que el campo marca a veces trae pero no son marcas de producto
NO_MARCA <- c("locatel", "", "na")

construir_gazetteer <- function(marcas_sitio, marcas_t2 = character()) {
  cand <- normalizar(c(marcas_sitio, marcas_t2), html = FALSE)
  # "nutricia casilan pro" / "portisip casilan" -> palabras sueltas candidatas
  cand <- unlist(stri_split_regex(cand, "\\s+", omit_empty = TRUE))
  cand <- cand[nchar(cand) >= 4 & !cand %in% NO_MARCA & !cand %in% names(FABRICANTES) &
               !cand %in% STOPWORDS & !stri_detect_regex(cand, "\\d") &
               !cand %in% c("pro", "drink", "kids", "plus", "advance", "senior")]
  if (length(cand) == 0)
    return(data.frame(variante = character(), marca = character(), frecuencia = integer(),
                      stringsAsFactors = FALSE))
  frec <- sort(table(cand), decreasing = TRUE)
  formas <- names(frec)
  canon <- setNames(formas, formas)
  if (length(formas) > 1) {
    d <- adist(formas)
    rel <- d / outer(nchar(formas), nchar(formas), pmax)
    for (i in seq_along(formas)) {          # formas ordenadas por frecuencia
      j <- which(rel[i, ] <= UMBRAL_MARCA & seq_along(formas) < i)
      if (length(j) > 0) canon[i] <- canon[formas[j[1]]]
    }
  }
  data.frame(variante = formas, marca = unname(canon), frecuencia = as.integer(frec),
             stringsAsFactors = FALSE)
}

# Nombre de presentación de cada marca canónica (para mostrar)
etiqueta_marca <- function(m) {
  esp <- c(pediasure = "PediaSure", prowhey = "ProWhey", ketocal = "KetoCal",
           prosource = "ProSource")
  ifelse(m %in% names(esp), esp[m], stri_trans_totitle(m))
}

# Busca la marca en los tokens del nombre: coincidencia exacta con una variante
# del gazetteer o, para tokens de 6+ letras, Levenshtein <= 1 ("prowey" ->
# prowhey, "pediasur" -> pediasure). Devuelve la marca canónica.
extraer_marca <- function(nombre_norm, gazetteer) {
  var <- gazetteer$variante; can <- gazetteer$marca
  vapply(tokenizar(nombre_norm, FALSE), function(tk) {
    tk <- tk[!stri_detect_regex(tk, "\\d")]
    i <- match(tk, var)
    if (any(!is.na(i))) return(can[i[!is.na(i)][1]])
    largos <- tk[nchar(tk) >= 6]
    if (length(largos) == 0) return(NA_character_)
    d <- adist(largos, var)
    k <- which(d <= 1, arr.ind = TRUE)
    if (nrow(k) == 0) NA_character_ else can[k[1, "col"]]
  }, character(1))
}

extraer_fabricante <- function(texto_norm) {
  vapply(tokenizar(texto_norm, FALSE), function(tk) {
    i <- match(tk, names(FABRICANTES))
    if (any(!is.na(i))) unname(FABRICANTES[i[!is.na(i)][1]]) else NA_character_
  }, character(1))
}

# Contenido y unidad, normalizados a g, mL o unidad. Se toman TODAS las
# menciones de cantidad del nombre: si hay más de una con distinta magnitud
# ("850 g + 400 g", "400 g + botella x 220 ml") el anuncio es un combo.
FACTOR_UNIDAD <- c(g = 1, mg = 0.001, kg = 1000, lb = 453.592, oz = 28.3495,
                   ml = 1, l = 1000)
UNIDAD_BASE <- c(g = "g", mg = "g", kg = "g", lb = "g", oz = "g", ml = "mL", l = "mL")

# Número de unidades del empaque. Reglas, en orden:
#  "pague 4 lleve 6" / "paga 4 lleva 6"            -> 6
#  "x 6 und", "x 8 botellas", "caja por 6 unidades",
#  "paca x4uni", "botella x 8", "x 2 latas"          -> 6, 8, 6, 4, 8, 2
#  "pack x 3"                                        -> 3
EMPAQUE <- "(?:und|unds|uni|unid|unidades|unidad|botellas?|frascos?|sobres?|latas?|tarros?|tetrapacks?|tetrapack|cajas?|bolsas?)"

extraer_n_unidades <- function(nombre_norm) {
  vapply(nombre_norm, function(x) {
    m <- stri_match_first_regex(x, "\\bpaga?u?e?\\s*(\\d+)\\s*lleva?e?\\s*(\\d+)")
    if (!is.na(m[1, 1])) return(as.integer(m[1, 3]))
    pats <- c(paste0("(?:\\bx|\\bpor)\\s*(\\d+)\\s*", EMPAQUE, "\\b"),
              paste0("\\b(?:pack|paca|caja|botella|botellas)\\s*(?:x|por|de)?\\s*(\\d+)\\b(?!\\s*(?:g|ml|kg|l|oz|lb)\\b)"),
              paste0("\\b(\\d+)\\s*", EMPAQUE, "\\s*(?:de|x|por)\\s*\\d"),
              # "Nutren Senior 740g X2": x N al final, después de la cantidad
              "\\d\\s(?:g|ml)\\s+x\\s*(\\d+)\\s*$")
    for (p in pats) {
      m <- stri_match_first_regex(x, p)
      if (!is.na(m[1, 2])) {
        n <- as.integer(m[1, 2])
        if (!is.na(n) && n >= 2 && n <= 48) return(n)
      }
    }
    1L
  }, integer(1), USE.NAMES = FALSE)
}

extraer_presentacion <- function(nombre_norm) {
  res <- lapply(nombre_norm, function(x) {
    m <- stri_match_all_regex(x, "(\\d+(?:\\.\\d+)?)\\s(g|mg|kg|lb|oz|ml|l)\\b")[[1]]
    if (is.na(m[1, 1])) return(list(contenido = NA_real_, unidad = NA_character_, combo = FALSE))
    # "Lata X 8 Onzas X 237 Ml": las onzas son la misma medida (onzas
    # líquidas) escrita en otra unidad; si hay mL, se ignoran las onzas.
    if (any(m[, 3] %in% c("ml", "l")) && any(m[, 3] == "oz")) m <- m[m[, 3] != "oz", , drop = FALSE]
    val <- as.numeric(m[, 2]) * FACTOR_UNIDAD[m[, 3]]
    uni <- unname(UNIDAD_BASE[m[, 3]])
    distintos <- unique(paste(round(val, 1), uni))
    combo <- length(distintos) > 1 ||
      stri_detect_regex(x, "\\+\\s*(?:\\d|botella|lata|tarro|frasco|sobre)") ||
      stri_detect_regex(x, "\\d\\s(?:g|ml)\\s*\\+")
    if (combo) {
      # combo: contenido total solo si todas las partes están en la misma unidad
      if (length(unique(uni)) == 1) {
        # "850 g + 400 g x 2 latas" se resuelve como 850 + 400
        list(contenido = sum(val), unidad = uni[1], combo = TRUE)
      } else list(contenido = NA_real_, unidad = NA_character_, combo = TRUE)
    } else list(contenido = val[1], unidad = uni[1], combo = FALSE)
  })
  data.frame(contenido = vapply(res, `[[`, numeric(1), "contenido"),
             unidad    = vapply(res, `[[`, character(1), "unidad"),
             es_combo  = vapply(res, `[[`, logical(1), "combo"),
             stringsAsFactors = FALSE)
}

# Variante: sabor (diccionario con sinónimos unificados) y línea del producto
# (Advance, Base, DM, Net, Senior, Peptigro, 10+, Renal, ...). La forma
# (polvo / líquido) se deduce de la unidad (g / mL) y no se repite aquí.
SABORES <- c(
  "frutos del bosque" = "frutos rojos", "frutos rojos" = "frutos rojos",
  "mix frutas" = "frutas", "frutas tropicales" = "frutas", "frutos tropicales" = "frutas", "frutas" = "frutas",
  "vainilla caramelo" = "vainilla caramelo",
  "sin sabor" = "neutro", "neutro" = "neutro", "natural" = "neutro",
  "vainilla" = "vainilla", "fresa" = "fresa", "chocolate" = "chocolate",
  "capuchino" = "capuchino", "capuccino" = "capuchino", "cappuccino" = "capuchino",
  "cafe" = "cafe", "caramelo" = "caramelo", "durazno" = "durazno",
  "banano" = "banano", "frambuesa" = "frambuesa", "naranja" = "naranja",
  "mango" = "mango", "manzana" = "manzana", "coco" = "coco")

LINEAS <- c("advance" = "advance", "advanced" = "advance", "base" = "base",
            "plus" = "plus", "hp" = "hp", "dm" = "dm", "net" = "net",
            "senior" = "senior", "peptigro" = "peptigro", "10plus" = "10plus",
            "kids" = "kids", "junior" = "junior", "compact" = "compact",
            "renal" = "renal", "oncare" = "oncare", "kalori" = "kalori",
            "neumo" = "neumo", "clinical" = "clinical", "bariatric" = "bariatric",
            "night" = "night", "energy" = "energy", "twocal" = "twocal",
            "glytrol" = "glytrol", "nocarb" = "nocarb", "hn" = "hn",
            "1.5" = "1.5", "2.0" = "2.0", "trr" = "trr", "ap" = "ap", "bp" = "bp",
            "fibra" = "fibra", "max" = "max", "protein" = "protein")

extraer_sabor <- function(nombre_norm) {
  claves <- names(SABORES)[order(-nchar(names(SABORES)))]   # la más larga primero
  vapply(nombre_norm, function(x) {
    for (k in claves) if (stri_detect_regex(x, paste0("\\b", k, "\\b"))) return(unname(SABORES[k]))
    NA_character_
  }, character(1), USE.NAMES = FALSE)
}

extraer_linea <- function(nombre_norm) {
  vapply(tokenizar(nombre_norm, FALSE), function(tk) {
    l <- unique(unname(LINEAS[tk[tk %in% names(LINEAS)]]))
    if (length(l) == 0) NA_character_ else paste(sort(l), collapse = " ")
  }, character(1))
}

# Tabla completa de atributos para un data.frame de anuncios con columnas
# id_anuncio, nombre, marca (del sitio). Esta es la tabla atributos_texto.
extraer_atributos <- function(anuncios, gazetteer, descripcion = NULL) {
  nom <- normalizar(anuncios$nombre)
  pres <- extraer_presentacion(nom)
  pres$fuente <- ifelse(is.na(pres$contenido), NA_character_, "nombre")
  # Si el nombre no trae el contenido (y no es combo), se busca la primera
  # mención de cantidad en la descripción ("Pack x 6 und" -> "200 ml c/u").
  if (!is.null(descripcion)) {
    falta <- is.na(pres$contenido) & !pres$es_combo
    if (any(falta)) {
      d <- extraer_presentacion(stri_sub(normalizar(descripcion[falta]), 1, 400))
      usar <- !is.na(d$contenido) & !d$es_combo
      pres$contenido[falta][usar] <- d$contenido[usar]
      pres$unidad[falta][usar] <- d$unidad[usar]
      pres$fuente[falta][usar] <- "descripcion"
    }
  }
  # Un líquido publicado en gramos ("Ensure ... Liquido Botella x 220 gr") es
  # un error de digitación del sitio: se lee como mL.
  liquido <- stri_detect_regex(nom, "\\b(liquid[oa]|botellas?|tetrapacks?|drink|bebida)\\b") &
    !stri_detect_regex(nom, "\\b(polvo|lata|tarro)\\b")
  corrige_ml <- !pres$es_combo & !is.na(pres$unidad) & pres$unidad == "g" & liquido
  pres$unidad[corrige_ml] <- "mL"
  n_u  <- extraer_n_unidades(nom)
  marca <- extraer_marca(nom, gazetteer)
  # Si el nombre no trae marca reconocible, se usa el campo del sitio cuando
  # es una marca del gazetteer (no un fabricante)
  sitio <- normalizar(ifelse(is.na(anuncios$marca), "", anuncios$marca), html = FALSE)
  desde_sitio <- gazetteer$marca[match(sitio, gazetteer$variante)]
  marca <- ifelse(is.na(marca), desde_sitio, marca)
  fab <- extraer_fabricante(paste(nom, sitio))
  data.frame(
    id_anuncio      = anuncios$id_anuncio,
    nombre_norm     = nom,
    marca           = marca,
    fabricante      = fab,
    contenido       = pres$contenido,
    unidad          = pres$unidad,
    n_unidades      = ifelse(pres$es_combo, 1L, n_u),
    contenido_total = ifelse(pres$es_combo, pres$contenido, pres$contenido * n_u),
    es_combo        = as.integer(pres$es_combo),
    fuente_contenido = ifelse(corrige_ml, paste(pres$fuente, "(g leído como mL)"), pres$fuente),
    sabor           = extraer_sabor(nom),
    linea           = extraer_linea(nom),
    stringsAsFactors = FALSE)
}

presentacion_texto <- function(contenido, unidad, n_unidades, es_combo = 0) {
  base <- ifelse(is.na(contenido), "",
                 paste0(format(contenido, big.mark = ".", decimal.mark = ",",
                               trim = TRUE, scientific = FALSE), " ", unidad))
  ifelse(es_combo == 1, paste0("combo ", base),
         ifelse(!is.na(n_unidades) & n_unidades > 1, paste0(n_unidades, " x ", base), base))
}

# -----------------------------------------------------------------------------
# 3. Corrección de la consulta
# -----------------------------------------------------------------------------

# Tesauro corto del dominio (clase 22): sinónimos y abreviaturas que el
# consumidor escribe y el corpus no usa. Se aplica después de corregir.
TESAURO <- c("diabeticos" = "diabetes", "diabetico" = "diabetes", "diabetica" = "diabetes",
             "liquida" = "liquido", "liq" = "liquido", "lq" = "liquido",
             "malteada" = "bebida", "batido" = "bebida", "suplemento" = "complemento",
             "anciano" = "senior", "ancianos" = "senior", "adulto mayor" = "senior",
             "tercera edad" = "senior", "nino" = "ninos", "infantil" = "ninos",
             "pediatrico" = "ninos", "pediatrica" = "ninos", "rinon" = "renal",
             "rinones" = "renal", "proteinas" = "proteina", "lata" = "lata",
             "tarro" = "lata", "gr" = "g", "grs" = "g", "gramos" = "g",
             "capuccino" = "capuchino", "cappuccino" = "capuchino")

aplicar_tesauro <- function(q) {
  for (k in names(TESAURO)[order(-nchar(names(TESAURO)))])
    q <- stri_replace_all_regex(q, paste0("\\b", k, "\\b"), TESAURO[[k]])
  q
}

# Vocabulario del corpus con frecuencia documental, para corregir.
vocabulario_corpus <- function(docs_norm) {
  tk <- lapply(tokenizar(docs_norm, FALSE), unique)
  sort(table(unlist(tk)), decreasing = TRUE)
}

# Umbral de edición según la longitud de la palabra: las de 3 letras o menos
# no se corrigen (una edición las convierte en otra palabra: "sal" -> "sol"),
# 4-7 letras admiten 1 edición ("solr" -> "solar") y 8+ letras admiten 2.
max_ediciones <- function(n) ifelse(n <= 3, 0L, ifelse(n <= 7, 1L, 2L))

# Corrige cada palabra de la consulta frente al vocabulario. NO se corrigen:
#  - palabras que ya están en el vocabulario (son válidas en el corpus),
#  - números y tokens con dígitos (400, 10plus, 1.5),
#  - unidades (g, ml, l, kg),
#  - marcas del gazetteer (protegidas) y palabras cortas (<= 3 letras).
# Entre candidatos a igual distancia gana el más frecuente en el corpus.
corregir_consulta <- function(consulta, vocab, protegidas = character()) {
  q <- normalizar(consulta, html = FALSE)
  if (!nzchar(q)) return(list(original = consulta, corregida = "", cambios = character()))
  tk <- tokenizar(q, FALSE)[[1]]
  palabras <- names(vocab); frec <- as.integer(vocab)
  cambios <- character()
  nuevo <- vapply(tk, function(t) {
    if (t %in% palabras || t %in% protegidas || stri_detect_regex(t, "\\d") ||
        t %in% c("g", "ml", "l", "kg", "mg", "oz", "x") || t %in% names(TESAURO))
      return(t)
    k <- max_ediciones(nchar(t))
    if (k == 0) return(t)
    cand <- palabras[abs(nchar(palabras) - nchar(t)) <= k & !stri_detect_regex(palabras, "\\d")]
    if (length(cand) == 0) return(t)
    d <- drop(adist(t, cand))
    ok <- which(d <= k)
    if (length(ok) == 0) return(t)
    best <- ok[order(d[ok], -frec[match(cand[ok], palabras)])][1]
    cambios[t] <<- cand[best]
    cand[best]
  }, character(1), USE.NAMES = FALSE)
  corregida <- aplicar_tesauro(paste(nuevo, collapse = " "))
  list(original = consulta, corregida = corregida, cambios = cambios)
}

# -----------------------------------------------------------------------------
# 4. Representaciones vectoriales (matrices dispersas)
# -----------------------------------------------------------------------------

# Matriz documento-término de conteos a partir de listas de tokens.
dtm_conteos <- function(tokens, vocab = NULL) {
  if (is.null(vocab)) vocab <- sort(unique(unlist(tokens)))
  i <- rep(seq_along(tokens), lengths(tokens))
  j <- match(unlist(tokens), vocab)
  ok <- !is.na(j)
  sparseMatrix(i = i[ok], j = j[ok], x = 1, dims = c(length(tokens), length(vocab)),
               dimnames = list(NULL, vocab))
}

# --- Estrategia A: BM25 sobre palabras de nombre + descripción --------------
# Documento = nombre (dos veces, para que el nombre pese más que el texto
# publicitario) + descripción limpia. Filtro: términos en >= 2 documentos.
construir_bm25 <- function(docs_norm, min_df = 2, k1 = 1.2, b = 0.75) {
  tk <- tokenizar(docs_norm)
  X <- dtm_conteos(tk)
  df <- colSums(X > 0)
  X <- X[, df >= min_df, drop = FALSE]
  df <- df[df >= min_df]
  N <- nrow(X)
  list(X = X, vocab = colnames(X), idf = log((N - df + 0.5) / (df + 0.5) + 1),
       dl = rowSums(X), avgdl = mean(rowSums(X)), k1 = k1, b = b)
}

puntaje_bm25 <- function(modelo, consulta_norm) {
  q <- unique(tokenizar(consulta_norm)[[1]])
  j <- match(q, modelo$vocab); j <- j[!is.na(j)]
  s <- numeric(nrow(modelo$X))
  if (length(j) == 0) return(s)
  norm_l <- modelo$k1 * (1 - modelo$b + modelo$b * modelo$dl / modelo$avgdl)
  for (jj in j) {
    f <- modelo$X[, jj]
    s <- s + modelo$idf[jj] * f * (modelo$k1 + 1) / (f + norm_l)
  }
  s
}

# --- Estrategia B: TF-IDF de n-gramas de caracteres (3 a 5) -----------------
# Sobre nombre + marca. n-gramas por palabra con bordes ("char_wb"): tolera
# errores y formas de escribir ("prowey", "400gr"). TF sublineal, IDF suave,
# filas con norma L2 (coseno = producto punto).
ngramas_caracteres <- function(x_norm, n = 3:5) {
  lapply(tokenizar(x_norm, FALSE), function(ws) {
    unlist(lapply(paste0(" ", ws, " "), function(w) {
      L <- nchar(w)
      unlist(lapply(n[n <= L], function(k) substring(w, 1:(L - k + 1), k:L)))
    }))
  })
}

normalizar_filas <- function(M) {
  nr <- sqrt(rowSums(M^2)); nr[nr == 0] <- 1
  Diagonal(x = 1 / nr) %*% M
}

construir_tfidf_char <- function(docs_norm, n = 3:5, min_df = 2) {
  ng <- ngramas_caracteres(docs_norm, n)
  X <- dtm_conteos(ng)
  X@x <- 1 + log(X@x)
  df <- colSums(X > 0)
  keep <- df >= min_df
  X <- X[, keep, drop = FALSE]
  N <- nrow(X)
  idf <- log((1 + N) / (1 + df[keep])) + 1
  M <- normalizar_filas(X %*% Diagonal(x = idf))
  list(M = as(M, "CsparseMatrix"), vocab = colnames(X), idf = idf, n = n)
}

vector_tfidf_char <- function(modelo, texto_norm) {
  X <- dtm_conteos(ngramas_caracteres(texto_norm, modelo$n), modelo$vocab)
  X@x <- 1 + log(X@x)
  normalizar_filas(X %*% Diagonal(x = modelo$idf))
}

coseno_char <- function(modelo, texto_norm) {
  as.numeric(modelo$M %*% t(vector_tfidf_char(modelo, texto_norm)))
}

# Bono por atributos (parte híbrida de la estrategia B): si la consulta trae
# una marca o una presentación reconocible, suben los anuncios que coinciden.
PESO_MARCA <- 0.15
PESO_CONTENIDO <- 0.15

bono_atributos <- function(consulta_norm, atributos, gazetteer) {
  bono <- numeric(nrow(atributos))
  m <- extraer_marca(consulta_norm, gazetteer)
  if (!is.na(m)) bono <- bono + PESO_MARCA * (!is.na(atributos$marca) & atributos$marca == m)
  p <- extraer_presentacion(consulta_norm)
  if (!is.na(p$contenido))
    bono <- bono + PESO_CONTENIDO * (!is.na(atributos$contenido) &
                                       abs(atributos$contenido - p$contenido) < 0.5 &
                                       atributos$unidad == p$unidad)
  bono
}

# -----------------------------------------------------------------------------
# 5. Buscador
# -----------------------------------------------------------------------------
ESTRATEGIAS <- c("A" = "A · BM25 (nombre + descripción)",
                 "B" = "B · n-gramas de caracteres + atributos")

# Umbral mínimo de relevancia: por debajo, el anuncio no se muestra. En BM25
# se exige que al menos un término de la consulta aparezca; en B se exige un
# coseno mínimo (fijado revisando consultas sin relación con la categoría).
UMBRAL_BM25 <- 0
UMBRAL_CHAR <- 0.20

# modelos: lista con bm25, char, atributos (en el mismo orden de filas),
# gazetteer y vocab. Devuelve índices de fila y puntajes ordenados.
buscar <- function(consulta, modelos, estrategia = c("A", "B"), k = 10,
                   corregir = TRUE, candidatos = NULL) {
  estrategia <- match.arg(estrategia)
  corr <- if (corregir) corregir_consulta(consulta, modelos$vocab, modelos$gazetteer$variante)
          else list(original = consulta, corregida = normalizar(consulta, html = FALSE), cambios = character())
  q <- corr$corregida
  vacio <- list(consulta = corr, filas = integer(), puntaje = numeric())
  if (!nzchar(q)) return(vacio)
  # Si la consulta tiene palabras (no solo números) y ninguna existe en el
  # vocabulario del corpus, nada es relevante: los números por sí solos
  # ("400") coincidirían con cualquier presentación ("champu anticaspa 400").
  palabras <- tokenizar(q)[[1]]
  palabras <- palabras[!stri_detect_regex(palabras, "\\d") & !palabras %in% c("g", "ml", "l", "kg")]
  if (length(palabras) > 0 && !any(palabras %in% names(modelos$vocab))) return(vacio)
  if (estrategia == "A") {
    s <- puntaje_bm25(modelos$bm25, q); umbral <- UMBRAL_BM25
  } else {
    s <- coseno_char(modelos$char, q)
    s <- ifelse(s > UMBRAL_CHAR, s + bono_atributos(q, modelos$atributos, modelos$gazetteer), s)
    umbral <- UMBRAL_CHAR
  }
  if (!is.null(candidatos)) s[!seq_along(s) %in% candidatos] <- -Inf
  o <- order(-s)
  o <- o[s[o] > umbral][seq_len(min(k, sum(s > umbral)))]
  list(consulta = corr, filas = o, puntaje = s[o])
}

# -----------------------------------------------------------------------------
# 6. Emparejamiento entre comercios
# -----------------------------------------------------------------------------
# Reglas duras (misma presentación): misma marca, misma unidad y contenido
# total, mismo número de unidades, mismo estado de combo, sabor compatible
# (igual, o desconocido en alguno) y línea compatible (igual, o ausente en
# alguno: "Glucerna SR" vs "Glucerna" se acepta; "Ensure Advance" vs "Ensure
# Base" no). Entre los candidatos que pasan las reglas, la similitud es el
# coseno de TF-IDF de n-gramas de caracteres del nombre. Para cada anuncio se
# propone el mejor candidato de cada otro comercio si supera el umbral.
compatible <- function(a, b) is.na(a) | is.na(b) | a == b

# Línea compatible: una es subconjunto de la otra ("bp" y "bp renal": el
# segundo anuncio solo agrega una palabra descriptiva).
linea_compatible <- function(a, b) {
  mapply(function(x, y) {
    if (is.na(x) || is.na(y)) return(TRUE)
    sx <- strsplit(x, " ")[[1]]; sy <- strsplit(y, " ")[[1]]
    all(sx %in% sy) || all(sy %in% sx)
  }, a, b, USE.NAMES = FALSE)
}

pares_candidatos <- function(atr, comercio, M) {
  n <- nrow(atr)
  S <- as.matrix(tcrossprod(M))                    # 259 x 259: denso pequeño
  res <- list()
  for (i in seq_len(n - 1)) {
    j <- (i + 1):n
    j <- j[comercio[j] != comercio[i]]
    if (length(j) == 0) next
    ok <- !is.na(atr$marca[i]) & !is.na(atr$marca[j]) & atr$marca[j] == atr$marca[i] &
      !is.na(atr$contenido_total[i]) & !is.na(atr$contenido_total[j]) &
      atr$unidad[j] == atr$unidad[i] &
      abs(atr$contenido_total[j] - atr$contenido_total[i]) < 0.5 &
      (atr$n_unidades[j] == atr$n_unidades[i] | (atr$es_combo[i] == 1 & atr$es_combo[j] == 1)) &
      atr$es_combo[j] == atr$es_combo[i] &
      compatible(atr$sabor[i], atr$sabor[j]) & linea_compatible(rep(atr$linea[i], length(j)), atr$linea[j])
    ok[is.na(ok)] <- FALSE
    if (any(ok)) res[[length(res) + 1]] <- data.frame(i = i, j = j[ok], puntaje = S[i, j[ok]])
  }
  if (length(res) == 0) return(data.frame(i = integer(), j = integer(), puntaje = numeric()))
  do.call(rbind, res)
}

# Se queda con el mejor par por (anuncio, comercio del otro anuncio) en ambos
# sentidos y aplica el umbral.
emparejar <- function(atr, comercio, ids, M, umbral) {
  p <- pares_candidatos(atr, comercio, M)
  if (nrow(p) == 0) return(data.frame(id_anuncio_a = integer(), id_anuncio_b = integer(), puntaje = numeric()))
  dob <- rbind(p, data.frame(i = p$j, j = p$i, puntaje = p$puntaje))
  dob$com_j <- comercio[dob$j]
  dob <- dob[order(dob$i, dob$com_j, -dob$puntaje), ]
  mejor <- dob[!duplicated(dob[, c("i", "com_j")]), ]
  mejor <- mejor[mejor$puntaje >= umbral, ]
  # par no dirigido, sin duplicar (a,b) y (b,a)
  a <- pmin(mejor$i, mejor$j); b <- pmax(mejor$i, mejor$j)
  out <- unique(data.frame(i = a, j = b, puntaje = round(mejor$puntaje, 6)))
  data.frame(id_anuncio_a = ids[out$i], id_anuncio_b = ids[out$j], puntaje = out$puntaje)
}

# Precisión, exhaustividad y F1 de un conjunto de pares frente a la referencia.
# Solo se evalúan pares donde ambos anuncios están en la referencia (si un
# anuncio no está en la referencia no se sabe si el par es correcto).
evaluar_pares <- function(propuestos, referencia, ids_en_referencia) {
  clave <- function(a, b) paste(pmin(a, b), pmax(a, b))
  ref <- unique(clave(referencia$id_anuncio_a, referencia$id_anuncio_b))
  pr <- propuestos[propuestos$id_anuncio_a %in% ids_en_referencia &
                   propuestos$id_anuncio_b %in% ids_en_referencia, ]
  pro <- unique(clave(pr$id_anuncio_a, pr$id_anuncio_b))
  tp <- sum(pro %in% ref)
  precision <- if (length(pro) == 0) NA else tp / length(pro)
  recall <- tp / length(ref)
  f1 <- if (is.na(precision) || precision + recall == 0) 0 else 2 * precision * recall / (precision + recall)
  c(propuestos = length(pro), aciertos = tp, referencia = length(ref),
    precision = precision, recall = recall, f1 = f1)
}

# -----------------------------------------------------------------------------
# 7. Temas: LSA (SVD truncada) + K-means
# -----------------------------------------------------------------------------
# Representación para temas: TF-IDF de palabras de nombre + descripción SIN
# marcas, fabricantes, sabores ni unidades. Con las marcas, cualquier método
# agrupa por marca (Ensure, Glucerna...) y no por la función del producto.
tokens_tema <- function(docs_norm, gazetteer) {
  quitar <- c(gazetteer$variante, names(FABRICANTES), names(SABORES),
              unlist(stri_split_fixed(names(SABORES), " ")),
              "g", "ml", "l", "kg", "oz", "lb", "sabor", "x", "oferta", "promo",
              "und", "unidades", "botella", "botellas", "lata", "latas", "tarro",
              "frasco", "caja", "paca", "pague", "lleve", "precio", "especial")
  lapply(tokenizar(docs_norm), function(t) t[!t %in% quitar & !stri_detect_regex(t, "\\d") & nchar(t) >= 3])
}

# Plantillas de cada sitio: términos que aparecen en más del 10 % de los
# anuncios de un comercio y en menos del 2 % de los anuncios de los demás
# ("cruz verde considera formato presentacion", "bienestar confianza rutina").
# Si se dejan, los grupos separan comercios y no productos.
terminos_plantilla <- function(tokens, comercio, alto = 0.10, bajo = 0.02) {
  X <- dtm_conteos(lapply(tokens, unique)) > 0
  out <- character()
  for (cm in unique(comercio)) {
    dentro <- colMeans(X[comercio == cm, , drop = FALSE])
    fuera  <- colMeans(X[comercio != cm, , drop = FALSE])
    out <- c(out, colnames(X)[dentro > alto & fuera < bajo])
  }
  unique(out)
}

quitar_terminos <- function(tokens, terminos) lapply(tokens, function(t) t[!t %in% terminos])

tfidf_palabras <- function(tokens, min_df = 3, max_df = 0.5) {
  X <- dtm_conteos(tokens)
  N <- nrow(X); df <- colSums(X > 0)
  keep <- df >= min_df & df / N <= max_df
  X <- X[, keep, drop = FALSE]
  X@x <- 1 + log(X@x)
  idf <- log((1 + N) / (1 + df[keep])) + 1
  M <- normalizar_filas(X %*% Diagonal(x = idf))
  colnames(M) <- colnames(X)
  M
}

ajustar_temas <- function(X, k, dims = 30, semilla = 2016325) {
  set.seed(semilla)
  dims <- min(dims, ncol(X) - 1, nrow(X) - 1)
  # SVD truncada con irlba (sobre la matriz dispersa). Si irlba no está
  # instalado se usa svd() de R base: la matriz de temas es pequeña
  # (~259 x 480, < 1 MB en denso), así que el costo es despreciable.
  sv <- if (requireNamespace("irlba", quietly = TRUE)) irlba::irlba(X, nv = dims) else {
    s0 <- svd(as.matrix(X), nu = dims, nv = dims)
    list(u = s0$u, d = s0$d[seq_len(dims)], v = s0$v)
  }
  Z <- sv$u %*% diag(sv$d)
  Z <- Z / pmax(sqrt(rowSums(Z^2)), 1e-12)          # coseno en el espacio LSA
  km <- kmeans(Z, centers = k, nstart = 25, iter.max = 100)
  list(grupo = km$cluster, Z = Z, svd = sv, varianza = sum(sv$d^2) / sum(X^2))
}

silueta_media <- function(Z, grupo) {
  mean(cluster::silhouette(grupo, dist(Z))[, "sil_width"])
}

terminos_por_grupo <- function(X, grupo, n = 8) {
  lapply(sort(unique(grupo)), function(g) {
    w <- colMeans(X[grupo == g, , drop = FALSE])
    names(sort(w, decreasing = TRUE))[seq_len(min(n, sum(w > 0)))]
  })
}

# Grupos de anuncios conectados por pares (componentes conexas). Un grupo es
# un "producto" si tiene exactamente un anuncio por comercio. Devuelve un
# data.frame id_anuncio, grupo.
componentes_pares <- function(a, b) {
  nodos <- unique(c(a, b))
  padre <- setNames(nodos, nodos)
  raiz <- function(x) { while (padre[[x]] != x) x <- padre[[x]]; x }
  for (k in seq_along(a)) {
    ra <- raiz(as.character(a[k])); rb <- raiz(as.character(b[k]))
    if (ra != rb) padre[[rb]] <- ra
  }
  r <- vapply(names(padre), raiz, character(1))
  data.frame(id_anuncio = as.integer(names(padre)), grupo = as.integer(factor(r)))
}

resumir_grupos <- function(pares, comercio_de) {
  if (nrow(pares) == 0) return(data.frame(id_anuncio = integer(), grupo = integer(), n_comercios = integer(), valido = logical()))
  g <- componentes_pares(pares$id_anuncio_a, pares$id_anuncio_b)
  g$id_comercio <- comercio_de[as.character(g$id_anuncio)]
  n_com <- tapply(g$id_comercio, g$grupo, function(x) length(unique(x)))
  n_an  <- tapply(g$id_anuncio, g$grupo, length)
  g$n_comercios <- as.integer(n_com[as.character(g$grupo)])
  g$valido <- g$n_comercios == n_an[as.character(g$grupo)]   # un anuncio por comercio
  g
}
