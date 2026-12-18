# =============================================================================
# preparar_revisiones.R · Muestras para las revisiones a mano del Taller 4
# =============================================================================
# Se corre una vez, después de reconstruir.R:
#   Rscript preparar_revisiones.R
#
# Escribe en revision/ las plantillas que se llenan a mano:
#   - referencia_atributos.csv: los anuncios comparables (con los atributos
#     del catálogo hecho a mano en el Taller 1) y una muestra aleatoria de 36
#     anuncios no comparables (12 por comercio), con las columnas de
#     referencia vacías.
#   - pares_revisados.csv: pares propuestos que no están en la referencia de
#     comparables, por estratos (puntaje alto, cerca del umbral y desacuerdo
#     con el EAN), con la columna mismo_producto vacía. Sirve para estimar la
#     precisión del método.
#   - grupos_revisados.csv: todas las presentaciones nuevas que el método
#     encontró en los tres comercios, con la columna mismo_producto vacía. Las
#     que se confirman a mano quedan validadas y se pueden agregar a la canasta.
#   - evaluacion_consultas.csv: los 5 primeros resultados de cada consulta y
#     estrategia (solo si ya existe revision/consultas.csv).
# Las muestras usan una semilla fija, así que se pueden repetir.
# Si un archivo ya existe no se sobrescribe, para no borrar lo revisado.
# =============================================================================

suppressPackageStartupMessages({
  source("db.R", encoding = "UTF-8")
  source("texto.R", encoding = "UTF-8")
})

dir.create("revision", showWarnings = FALSE)
con <- abrir_conexion()
cp <- corpus_anuncios(con)
at <- atributos_anuncios(con)
ref <- referencia_emparejamiento(con)
emp <- emparejamientos(con)
catalogo <- read.csv(file.path("datos", "catalogo_comparables.csv"))

escribir <- function(datos, ruta) {
  if (file.exists(ruta)) {
    message("Ya existe ", ruta, ": no se sobrescribe")
    return(invisible(FALSE))
  }
  write.csv(datos, ruta, row.names = FALSE, na = "", fileEncoding = "UTF-8")
  message("Escrito ", ruta, " (", nrow(datos), " filas)")
}

# 1. Referencia de atributos ------------------------------------------------------
comparables <- ref[!is.na(ref$producto_id), c("anuncio_id", "producto_id")]
cmp <- merge(comparables, catalogo, by = "producto_id")
cmp <- data.frame(
  anuncio_id = cmp$anuncio_id, origen = "catálogo de comparables (Taller 1)",
  marca = cmp$marca, contenido = cmp$contenido_ml, unidad = "ml", unidades = cmp$unidades,
  concentracion = cmp$concentracion, comentario = "")

set.seed(2026)
no_comp <- cp[!cp$anuncio_id %in% comparables$anuncio_id, ]
muestra <- do.call(rbind, lapply(split(no_comp, no_comp$comercio), function(d) d[sample(nrow(d), 12), ]))
muestra <- muestra[order(muestra$comercio, muestra$anuncio_id), ]
manual <- data.frame(
  anuncio_id = muestra$anuncio_id, origen = "revisión manual",
  marca = NA, contenido = NA, unidad = NA, unidades = NA, concentracion = NA, comentario = "")

referencia <- rbind(cmp, manual)
info <- cp[match(referencia$anuncio_id, cp$anuncio_id), c("comercio", "nombre_original", "marca_original", "presentacion_original")]
referencia <- cbind(referencia["anuncio_id"], info, referencia[-1])
escribir(referencia, file.path("revision", "referencia_atributos.csv"))

# 2. Pares para revisar --------------------------------------------------------------
clave <- function(a, b) paste(pmin(a, b), pmax(a, b))
en_catalogo <- function(a) a %in% comparables$anuncio_id
fuera <- emp[!(en_catalogo(emp$anuncio_a) & en_catalogo(emp$anuncio_b)), ]
ea <- ref$ean[match(fuera$anuncio_a, ref$anuncio_id)]
eb <- ref$ean[match(fuera$anuncio_b, ref$anuncio_id)]
ean_valido <- function(e) !is.na(e) & grepl("^[0-9]{12,14}$", e)
fuera$desacuerdo_ean <- ean_valido(ea) & ean_valido(eb) & ea != eb
umbral <- PARAMETROS_T4$umbral_emparejamiento

set.seed(2026)
tomar <- function(d, n) d[sample(nrow(d), min(n, nrow(d))), ]
alto <- tomar(fuera[!fuera$desacuerdo_ean & fuera$puntaje >= 0.95 & is.na(fuera$fuente_estado), ], 12)
cerca <- tomar(fuera[!fuera$desacuerdo_ean & fuera$puntaje < umbral + 0.1 & is.na(fuera$fuente_estado), ], 12)
ean_no <- tomar(fuera[fuera$desacuerdo_ean, ], 10)
alto$estrato <- "puntaje alto"
cerca$estrato <- "cerca del umbral"
ean_no$estrato <- "el método empareja, el EAN no"

# Pares con el mismo EAN que el método no propuso (el otro desacuerdo).
e <- ref[ean_valido(ref$ean), ]
mismos <- merge(e, e, by = "ean")
mismos <- mismos[mismos$comercio_id.x < mismos$comercio_id.y, ]
no_prop <- mismos[!clave(mismos$anuncio_id.x, mismos$anuncio_id.y) %in% clave(emp$anuncio_a, emp$anuncio_b), ]
no_prop <- no_prop[!(en_catalogo(no_prop$anuncio_id.x) & en_catalogo(no_prop$anuncio_id.y)), ]
no_prop <- tomar(no_prop, 6)
no_prop <- data.frame(anuncio_a = pmin(no_prop$anuncio_id.x, no_prop$anuncio_id.y),
                      anuncio_b = pmax(no_prop$anuncio_id.x, no_prop$anuncio_id.y),
                      puntaje = NA, estrato = rep("el EAN empareja, el método no", nrow(no_prop)))

pares <- rbind(alto[, c("anuncio_a", "anuncio_b", "puntaje", "estrato")],
               cerca[, c("anuncio_a", "anuncio_b", "puntaje", "estrato")],
               ean_no[, c("anuncio_a", "anuncio_b", "puntaje", "estrato")],
               no_prop)
ia <- match(pares$anuncio_a, cp$anuncio_id); ib <- match(pares$anuncio_b, cp$anuncio_id)
pares <- data.frame(
  anuncio_a = pares$anuncio_a, comercio_a = cp$comercio[ia], nombre_a = cp$nombre_original[ia],
  anuncio_b = pares$anuncio_b, comercio_b = cp$comercio[ib], nombre_b = cp$nombre_original[ib],
  puntaje = round(pares$puntaje, 3), estrato = pares$estrato,
  mismo_producto = NA, comentario = "")
escribir(pares, file.path("revision", "pares_revisados.csv"))
dbDisconnect(con)

# 3. Consultas del buscador (sección 8) -------------------------------------------------
# revision/consultas.csv tiene las 8 consultas (columnas: id, tipo, consulta),
# escritas ANTES de ver resultados, y revision/criterio_relevancia.md el
# criterio. Para cada consulta y estrategia se guardan los 5 primeros
# resultados tal como los muestra la aplicación con los filtros por defecto
# (última ejecución, los tres comercios, sin otros filtros) y con la
# corrección de la consulta activada. La columna relevante queda vacía para
# marcarla a mano (0 o 1).
filtros_por_defecto <- function(con) {
  r <- rango_precios(con)
  list(ejecucion = ultima_ejecucion(con), comercios = lista_comercios(con),
       subcategoria = "Todas", marca = "Todas", precio_min = 0,
       precio_max = ceiling(r$maximo / 1e5) * 1e5, solo_promo = FALSE,
       solo_comparables = FALSE, busqueda = "", tema = "Todos")
}

resultados_consultas <- function(con, consultas, k = 5) {
  idx <- readRDS(file.path("objetos", "indice_busqueda.rds"))
  visibles <- precios_filtrados(con, filtros_por_defecto(con))
  candidatos <- idx$anuncio_id %in% visibles$anuncio_id
  do.call(rbind, lapply(seq_len(nrow(consultas)), function(i) {
    cc <- corregir_consulta(consultas$consulta[i], idx$vocabulario_corrector, idx$marcas, idx$alias_marcas)
    do.call(rbind, lapply(c("tfidf", "bm25"), function(e) {
      r <- buscar(idx, cc$corregida, e, k = k, candidatos = candidatos)
      if (nrow(r) == 0) return(NULL)
      data.frame(consulta = consultas$consulta[i], estrategia = e, posicion = r$posicion,
                 anuncio_id = r$anuncio_id, puntaje = round(r$puntaje, 4),
                 relevante_segun_cobertura = as.integer(r$relevante))
    }))
  }))
}

ruta_consultas <- file.path("revision", "consultas.csv")
if (file.exists(ruta_consultas)) {
  con <- abrir_conexion()
  consultas <- read.csv(ruta_consultas, encoding = "UTF-8")
  res <- resultados_consultas(con, consultas)
  cp <- corpus_anuncios(con)
  res$comercio <- cp$comercio[match(res$anuncio_id, cp$anuncio_id)]
  res$nombre <- cp$nombre_original[match(res$anuncio_id, cp$anuncio_id)]
  res$relevante <- NA
  escribir(res[, c("consulta", "estrategia", "posicion", "anuncio_id", "relevante",
                   "comercio", "nombre", "puntaje", "relevante_segun_cobertura")],
           file.path("revision", "evaluacion_consultas.csv"))
  dbDisconnect(con)
}

# 4. Presentaciones nuevas en los tres comercios ---------------------------------------
# Un grupo (componente de pares propuestos) que cubre los tres comercios y no
# contiene ningún comparable del catálogo. La revisión dice si TODOS sus
# anuncios son la misma presentación (1) o no (0). La clave del grupo son sus
# anuncios ordenados, que no cambian aunque cambie la numeración AUTO-xxxx.
con <- abrir_conexion()
g <- dbGetQuery(con, "
  SELECT g.grupo_id, g.anuncio_id, c.nombre AS comercio, g.descripcion, a.producto_id, a.url_producto
    FROM grupos_auto g JOIN anuncios a USING (anuncio_id) JOIN comercios c ON c.comercio_id = a.comercio_id
   WHERE g.n_comercios = 3")
g <- g[!g$grupo_id %in% g$grupo_id[!is.na(g$producto_id)], ]
cp <- corpus_anuncios(con)
g$nombre <- cp$nombre_original[match(g$anuncio_id, cp$anuncio_id)]
juntar <- function(x) paste(x, collapse = " | ")
grupos <- do.call(rbind, lapply(split(g, g$grupo_id), function(d) {
  d <- d[order(d$comercio, d$anuncio_id), ]
  por <- function(com, campo) juntar(d[[campo]][d$comercio == com])
  data.frame(grupo = paste(sort(d$anuncio_id), collapse = " "), presentacion = d$descripcion[1],
             la_riviera = por("La Riviera", "nombre"), falabella = por("Falabella", "nombre"),
             farmatodo = por("Farmatodo", "nombre"),
             enlace_la_riviera = por("La Riviera", "url_producto"), enlace_falabella = por("Falabella", "url_producto"),
             enlace_farmatodo = por("Farmatodo", "url_producto"), mismo_producto = NA, comentario = "")
}))
grupos <- grupos[order(grupos$presentacion), ]
escribir(grupos, file.path("revision", "grupos_revisados.csv"))
dbDisconnect(con)
