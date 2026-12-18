# =============================================================================
# reconstruir.R · Reconstruye con un solo comando todos los objetos del Taller 4
# =============================================================================
#
# Desde la carpeta taller_4:
#   Rscript reconstruir.R
#
# Lee la base (comparador_precios.sqlite), no modifica ningún dato de los
# talleres anteriores y deja:
#   - en la base: documentos_texto, atributos_texto, marcas_diccionario,
#     emparejamientos_auto, grupos_auto, temas y temas_anuncios;
#   - en objetos/: indice_busqueda.rds (vocabulario, matrices dispersas y
#     parámetros de TF-IDF y BM25), modelo_lineas.rds (emparejamiento),
#     temas.rds (modelo de temas) y resumen.rds (tiempos y tamaños).
#
# Cuándo correrlo: después de cada actualización de la base (el botón de la
# aplicación lo llama al terminar) o cuando cambien las reglas de texto.R.
# Las revisiones a mano (revision/pares_revisados.csv y
# revision/grupos_revisados.csv) y los nombres de los temas
# (revision/nombres_temas.csv) se vuelven a aplicar cada vez, así que no se
# pierden.
#
# Los temas se ajustan una sola vez y se guardan en objetos/temas.rds, junto
# con el análisis con el que se escogió k (silueta y grupos con k mayores). Las
# reconstrucciones siguientes solo asignan cada anuncio al tema más cercano,
# para que los temas y sus nombres no cambien con cada actualización. Para
# volver a ajustarlos (revise después revision/nombres_temas.csv):
#   Rscript -e 'source("reconstruir.R"); reconstruir_objetos(reajustar_temas = TRUE)'
# =============================================================================

suppressPackageStartupMessages({
  source("db.R", encoding = "UTF-8")
  source("texto.R", encoding = "UTF-8")
})

# Revisión a mano de los pares (taller_4.qmd, «Revisión a mano de pares»): columnas anuncio_a, anuncio_b y
# mismo_producto (1 = mismo producto, 0 = distinto, vacío = sin revisar).
leer_revisiones_pares <- function(ruta = file.path("revision", "pares_revisados.csv")) {
  if (!file.exists(ruta)) return(NULL)
  r <- read.csv(ruta, encoding = "UTF-8")
  r[!is.na(r$mismo_producto), c("anuncio_a", "anuncio_b", "mismo_producto")]
}

# Revisión a mano de las presentaciones nuevas en los tres comercios: columnas
# grupo (anuncios separados por espacios) y mismo_producto (1, 0 o vacío).
leer_revisiones_grupos <- function(ruta = file.path("revision", "grupos_revisados.csv")) {
  if (!file.exists(ruta)) return(NULL)
  r <- read.csv(ruta, encoding = "UTF-8", colClasses = c(grupo = "character"))
  r[!is.na(r$mismo_producto), c("grupo", "mismo_producto")]
}

# Nombres de los temas revisados a mano: columnas tema_id, terminos y nombre.
# Un nombre solo se usa si los términos del tema siguen siendo los mismos; si
# el modelo se vuelve a ajustar y cambian, el tema recibe el nombre automático.
leer_nombres_temas <- function(ruta = file.path("revision", "nombres_temas.csv")) {
  if (!file.exists(ruta)) return(NULL)
  read.csv(ruta, encoding = "UTF-8")
}

reconstruir_objetos <- function(ruta_bd = RUTA_BD, carpeta = "objetos", verboso = TRUE,
                                reajustar_temas = FALSE) {
  aviso <- function(...) if (verboso) message(format(Sys.time(), "%H:%M:%S "), ...)
  t_inicio <- Sys.time()
  dir.create(carpeta, showWarnings = FALSE)
  con <- abrir_conexion(ruta_bd)
  on.exit(dbDisconnect(con))
  aplicar_migracion_t4(con)
  hoy <- format(Sys.time(), "%Y-%m-%dT%H:%M:%S-05:00", tz = "America/Bogota")
  tiempos <- list()
  marca_t <- function(nombre, t0) tiempos[[nombre]] <<- as.numeric(difftime(Sys.time(), t0, units = "secs"))

  # 1. Corpus y documentos ------------------------------------------------------
  t0 <- Sys.time()
  cp <- corpus_anuncios(con)
  js <- campos_json(cp$texto_original)
  cp$descripcion <- js[, "descripcion"]
  cp$clasificacion <- ifelse(is.na(js[, "clasificacion"]), cp$subcategoria_original, js[, "clasificacion"])
  cp$documento <- construir_documento(cp$nombre_original, cp$marca_original,
                                      cp$presentacion_original, cp$descripcion)
  cp$normalizado <- normalizar_texto(cp$documento)
  documentos <- data.frame(
    anuncio_id = cp$anuncio_id, comercio_id = cp$comercio_id, id_ejecucion = cp$id_ejecucion,
    texto_documento = cp$documento, texto_normalizado = cp$normalizado,
    tiene_descripcion = as.integer(!is.na(cp$descripcion)),
    n_tokens = lengths(tokenizar(cp$normalizado)), subcategoria_sitio = cp$clasificacion)
  guardar_tabla(con, "documentos_texto", documentos)
  marca_t("documentos", t0)
  aviso("Documentos: ", nrow(cp))

  # 2. Diccionario de marcas -------------------------------------------------------
  t0 <- Sys.time()
  alias <- local({ e <- new.env(); sys.source("procesamiento.R", envir = e); e$ALIAS_MARCAS })
  dic <- construir_diccionario_marcas(cp$marca_original, cp$nombre_original, alias)
  guardar_tabla(con, "marcas_diccionario", dic)
  marca_t("marcas", t0)
  aviso("Diccionario: ", nrow(dic), " formas, ", length(unique(dic$marca)), " marcas")

  # 3. Atributos (nombre + presentación del sitio) -----------------------------------
  t0 <- Sys.time()
  nombre_norm <- normalizar_texto(cp$nombre_original)
  con_presentacion <- normalizar_texto(construir_documento(cp$nombre_original, NA, cp$presentacion_original, NA))
  at <- extraer_atributos(con_presentacion, dic, cp$marca_original)
  at$linea <- extraer_linea(nombre_norm, at$marca, diccionario = dic)
  atributos <- cbind(anuncio_id = cp$anuncio_id, at)
  guardar_tabla(con, "atributos_texto", atributos)
  marca_t("atributos", t0)
  aviso("Atributos: marca en ", round(100 * mean(!is.na(at$marca))), " %, contenido en ",
        round(100 * mean(!is.na(at$contenido))), " %")

  # 4. Índice del buscador ------------------------------------------------------------
  t0 <- Sys.time()
  indice <- construir_indice(cp$anuncio_id, cp$normalizado)
  indice$marcas <- unique(c(dic$marca, dic$forma))
  indice$alias_marcas <- alias_consulta(dic, indice$vocabulario_corrector)
  saveRDS(indice, file.path(carpeta, "indice_busqueda.rds"))
  marca_t("indice", t0)
  aviso("Índice: ", length(indice$tfidf$vocabulario), " términos")

  # 5. Emparejamiento --------------------------------------------------------------------
  t0 <- Sys.time()
  entrada <- cbind(cp[, c("anuncio_id", "comercio_id")], at)
  modelo_lineas <- ajustar_modelo_lineas(entrada$linea)
  pares <- emparejar(entrada, modelo_lineas)
  prop <- pares[pares$propuesto, ]
  revisiones <- leer_revisiones_pares()
  ref <- referencia_emparejamiento(con)
  a <- pmin(prop$anuncio_id_a, prop$anuncio_id_b); b <- pmax(prop$anuncio_id_a, prop$anuncio_id_b)
  est <- estado_pares(a, b, ref, revisiones, leer_revisiones_grupos())
  emp <- data.frame(anuncio_a = a, anuncio_b = b, puntaje = round(prop$puntaje, 4),
                    metodo = "coseno trigramas de la línea + reglas de marca, contenido, unidades, concentración y género",
                    estado = est$estado, fuente_estado = est$fuente_estado, fecha = hoy)
  guardar_tabla(con, "emparejamientos_auto", emp)
  saveRDS(modelo_lineas, file.path(carpeta, "modelo_lineas.rds"))

  # Grupos: todos los pares no rechazados; validado si el grupo se forma solo
  # con pares validados y cubre los tres comercios.
  ok <- emp[emp$estado != "rechazada", ]
  g <- grupos_emparejados(ok$anuncio_a, ok$anuncio_b)
  val <- emp[emp$estado == "validada", ]
  gv <- if (nrow(val)) grupos_emparejados(val$anuncio_a, val$anuncio_b) else data.frame(anuncio_id = integer(), grupo = integer())
  g$comercio_id <- cp$comercio_id[match(g$anuncio_id, cp$anuncio_id)]
  g$n_comercios <- ave(g$comercio_id, g$grupo, FUN = function(z) length(unique(z)))
  gv$comercio_id <- cp$comercio_id[match(gv$anuncio_id, cp$anuncio_id)]
  gv$n_val <- ave(gv$comercio_id, gv$grupo, FUN = function(z) length(unique(z)))
  g$validado <- as.integer(g$anuncio_id %in% gv$anuncio_id[gv$n_val == 3] & g$n_comercios == 3)
  # el grupo está validado si todos sus anuncios están en un grupo validado de 3 comercios
  g$validado <- ave(g$validado, g$grupo, FUN = min)
  ia <- match(g$anuncio_id, atributos$anuncio_id)
  g$descripcion <- describir_presentacion(atributos[ia, ])
  # la descripción del grupo es la de su anuncio más frecuente en texto
  g$descripcion <- ave(g$descripcion, g$grupo, FUN = function(z) names(sort(table(z), decreasing = TRUE))[1])
  g$grupo_id <- sprintf("AUTO-%04d", match(g$grupo, sort(unique(g$grupo))))
  guardar_tabla(con, "grupos_auto", g[, c("grupo_id", "anuncio_id", "comercio_id", "descripcion", "n_comercios", "validado")])
  marca_t("emparejamiento", t0)
  aviso("Emparejamiento: ", nrow(emp), " pares propuestos (",
        sum(emp$estado == "validada"), " validados, ", sum(emp$estado == "rechazada"), " rechazados)")

  # 6. Temas -------------------------------------------------------------------------------
  t0 <- Sys.time()
  tt <- texto_temas(nombre_norm, at$marca, dic)
  ruta_temas <- file.path(carpeta, "temas.rds")
  if (!reajustar_temas && file.exists(ruta_temas)) {
    guardado <- readRDS(ruta_temas)
    tema <- asignar_tema(guardado$modelo, tt)
    aviso("Temas: se asignan con el modelo guardado")
  } else {
    ajuste <- ajustar_temas(tt, k = PARAMETROS_T4$k_temas, dimensiones = PARAMETROS_T4$dimensiones_temas,
                            min_df = PARAMETROS_T4$min_df_temas)
    tema <- ajuste$tema
    # El análisis para escoger k se guarda con el modelo (ver analizar_k_temas).
    guardado <- list(modelo = ajuste$modelo, terminos = ajuste$terminos,
                     seleccion_k = analizar_k_temas(tt, tema))
    aviso("Temas: modelo ajustado de nuevo, con el análisis de k")
  }
  k <- length(guardado$terminos)
  terminos_txt <- vapply(guardado$terminos, paste, "", collapse = ", ")
  # Nombre automático (de mayor a menor tamaño, para que los grandes tomen las
  # etiquetas simples), reemplazado por el nombre revisado a mano si existe.
  orden <- order(-tabulate(tema, k))
  nombres <- character(k)
  nombres[orden] <- nombrar_temas(guardado$terminos[orden])
  manual <- leer_nombres_temas()
  if (!is.null(manual)) {
    m <- match(terminos_txt, manual$terminos)
    nombres[!is.na(m)] <- manual$nombre[m[!is.na(m)]]
    if (any(is.na(m))) aviso("Temas sin nombre revisado (se usa el automático): ", sum(is.na(m)))
  }
  guardado$nombres <- nombres
  tabla_temas <- data.frame(tema_id = seq_len(k), nombre = nombres, terminos = terminos_txt,
                            n_anuncios = tabulate(tema, k))
  tabla_temas <- rbind(tabla_temas, data.frame(tema_id = 0L, nombre = "Sin tema",
                       terminos = "(nombre sin palabras frecuentes)", n_anuncios = sum(is.na(tema))))
  guardar_tabla(con, "temas", tabla_temas)
  guardar_tabla(con, "temas_anuncios", data.frame(anuncio_id = cp$anuncio_id,
                                                  tema_id = ifelse(is.na(tema), 0L, tema)))
  saveRDS(guardado, ruta_temas)
  marca_t("temas", t0)
  aviso("Temas: ", k, " grupos")

  resumen <- list(fecha = hoy, anuncios = nrow(cp), tiempos = tiempos,
                  total = as.numeric(difftime(Sys.time(), t_inicio, units = "secs")),
                  tamanos_mb = sapply(list.files(carpeta, full.names = TRUE), file.size) / 1e6)
  saveRDS(resumen, file.path(carpeta, "resumen.rds"))
  aviso("Listo en ", round(resumen$total, 1), " s")
  invisible(resumen)
}

if (sys.nframe() == 0) {
  reconstruir_objetos()
}
