# =============================================================================
# db.R - Capa de acceso a datos (Taller 2, ampliada en el Taller 4)
# Todo el SQL de la aplicación vive aquí. La interfaz (app.R) no contiene SQL.
# Todos los valores que vienen del usuario se pasan como parámetros (?).
# =============================================================================

suppressPackageStartupMessages({
  library(DBI)
  library(RSQLite)
})

RUTA_DB <- "comparador_precios.sqlite"

# ---- Conexión ----------------------------------------------------------------
# Se abre una conexión por sesión de la aplicación y se cierra al terminar la sesión.
db_con <- function(ruta = RUTA_DB) {
  con <- dbConnect(SQLite(), ruta)
  dbExecute(con, "PRAGMA busy_timeout = 10000")   # espera si el scraper está escribiendo
  dbExecute(con, "PRAGMA foreign_keys = ON")
  con
}

consultar <- function(con, sql, params = list()) {
  if (length(params)) dbGetQuery(con, sql, params = unname(params)) else dbGetQuery(con, sql)
}

marcas_in <- function(x) paste(rep("?", length(x)), collapse = ",")

# ---- Esquema del Taller 2 (idempotente) -----------------------------------------
# Agrega a la base del Taller 1: descarte de observaciones, rechazos, controles,
# tipo de producto, unicidad, índices y vistas. Se puede ejecutar varias veces.
preparar_base <- function(con) {
  existe_col <- function(tabla, col) col %in% dbGetQuery(con, sprintf("PRAGMA table_info(%s)", tabla))$name

  # Tablas del Taller 1 que la estandarización crea (por si se parte de una base vacía, p. ej. en pruebas)
  dbExecute(con, "CREATE TABLE IF NOT EXISTS anuncios_std (anuncio_id INTEGER, ean_std TEXT, marca_std TEXT,
    subcategoria_std TEXT, nombre_std TEXT, linea_producto TEXT, contenido REAL, unidad TEXT,
    en_categoria INTEGER, motivo_exclusion TEXT, producto_comun_id TEXT, comparable INTEGER)")
  dbExecute(con, "CREATE TABLE IF NOT EXISTS productos (producto_comun_id TEXT, nombre_ref TEXT, marca_std TEXT,
    contenido REAL, unidad TEXT, regla TEXT, clave_correspondencia TEXT, n_comercios INTEGER)")
  dbExecute(con, "CREATE TABLE IF NOT EXISTS correcciones (fecha TEXT, registro TEXT, valor_anterior TEXT,
    valor_nuevo TEXT, motivo TEXT)")

  if (!existe_col("observaciones", "descartada"))
    dbExecute(con, "ALTER TABLE observaciones ADD COLUMN descartada INTEGER NOT NULL DEFAULT 0")
  if (!existe_col("observaciones", "motivo_descarte"))
    dbExecute(con, "ALTER TABLE observaciones ADD COLUMN motivo_descarte TEXT")
  if (!existe_col("anuncios_std", "tipo_producto"))
    dbExecute(con, "ALTER TABLE anuncios_std ADD COLUMN tipo_producto TEXT")
  if (!existe_col("productos", "activo"))
    dbExecute(con, "ALTER TABLE productos ADD COLUMN activo INTEGER NOT NULL DEFAULT 1")

  sentencias <- c(
    # ---- Taller 4 -------------------------------------------------------------------------
    # Atributos extraídos con reglas (texto.R). No sobrescriben los campos de los talleres anteriores.
    "CREATE TABLE IF NOT EXISTS atributos_texto (
       anuncio_id INTEGER PRIMARY KEY REFERENCES anuncios(anuncio_id),
       marca TEXT, marca_fuente TEXT, presentacion TEXT, contenido_unitario REAL, unidad TEXT,
       n_unidades REAL, contenido_total REAL, patron TEXT, variante TEXT,
       tiene_html INTEGER, tiene_emoji INTEGER, idioma TEXT, desc_util INTEGER,
       n_tokens INTEGER, categoria_comercio TEXT)",
    # Propuestas de emparejamiento entre comercios y su estado (propuesta, validada, rechazada)
    "CREATE TABLE IF NOT EXISTS emparejamientos_auto (
       par_id INTEGER PRIMARY KEY AUTOINCREMENT,
       anuncio_a INTEGER NOT NULL REFERENCES anuncios(anuncio_id),
       anuncio_b INTEGER NOT NULL REFERENCES anuncios(anuncio_id),
       comercio_a TEXT, comercio_b TEXT, puntaje REAL NOT NULL, sin_variante INTEGER,
       metodo TEXT NOT NULL,
       estado TEXT NOT NULL CHECK (estado IN ('propuesta', 'validada', 'rechazada')),
       fecha_estado TEXT,
       UNIQUE (anuncio_a, anuncio_b))",
    # Productos formados por pares validados (un anuncio por comercio); se usan en la canasta
    "CREATE TABLE IF NOT EXISTS grupos_producto (
       grupo_id TEXT NOT NULL, anuncio_id INTEGER NOT NULL REFERENCES anuncios(anuncio_id),
       comercio TEXT NOT NULL, nombre_grupo TEXT,
       PRIMARY KEY (grupo_id, comercio), UNIQUE (anuncio_id))",
    # Temas (clustering sobre LSA) y su asignación a cada anuncio
    "CREATE TABLE IF NOT EXISTS temas (
       tema_id INTEGER PRIMARY KEY, nombre TEXT, nombre_provisional TEXT, n_anuncios INTEGER,
       terminos TEXT, tipo_dominante TEXT)",
    "CREATE TABLE IF NOT EXISTS temas_anuncio (
       anuncio_id INTEGER PRIMARY KEY REFERENCES anuncios(anuncio_id), tema_id INTEGER NOT NULL)",
    # Cruce entre temas y la categoría que cada comercio asigna
    "CREATE TABLE IF NOT EXISTS temas_cruce (
       tema_id INTEGER NOT NULL, comercio TEXT NOT NULL, categoria_comercio TEXT, n INTEGER NOT NULL)",
    "CREATE INDEX IF NOT EXISTS ix_empar_a ON emparejamientos_auto(anuncio_a)",
    "CREATE INDEX IF NOT EXISTS ix_empar_b ON emparejamientos_auto(anuncio_b)",
    "CREATE INDEX IF NOT EXISTS ix_temas_anuncio ON temas_anuncio(tema_id)",
    # Observaciones que no superan la validación (no se insertan en 'observaciones')
    "CREATE TABLE IF NOT EXISTS rechazos (
       rechazo_id INTEGER PRIMARY KEY AUTOINCREMENT,
       ejecucion_id TEXT NOT NULL, comercio TEXT, sku_comercio TEXT, nombre_original TEXT,
       precio REAL, url TEXT, fecha_hora TEXT, regla TEXT NOT NULL, motivo TEXT NOT NULL,
       fecha_registro TEXT NOT NULL,
       UNIQUE (ejecucion_id, comercio, sku_comercio, regla))",
    # Controles por ejecución y comercio (p. ej. presencia de los ocho comparables)
    "CREATE TABLE IF NOT EXISTS controles (
       ejecucion_id TEXT NOT NULL, comercio TEXT NOT NULL, regla TEXT NOT NULL,
       cumple INTEGER NOT NULL, detalle TEXT, fecha_registro TEXT NOT NULL,
       PRIMARY KEY (ejecucion_id, comercio, regla))",
    # Unicidad: un anuncio se observa una sola vez por ejecución
    "CREATE UNIQUE INDEX IF NOT EXISTS ux_obs_ejecucion_anuncio ON observaciones(ejecucion_id, comercio, anuncio_id)",
    # Índices sobre las columnas que usan los filtros de la aplicación
    "CREATE INDEX IF NOT EXISTS ix_obs_ejecucion ON observaciones(ejecucion_id)",
    "CREATE INDEX IF NOT EXISTS ix_obs_comercio_ejec ON observaciones(comercio, ejecucion_id)",
    "CREATE INDEX IF NOT EXISTS ix_obs_anuncio ON observaciones(anuncio_id)",
    "CREATE INDEX IF NOT EXISTS ix_obs_precio ON observaciones(precio)",
    "CREATE INDEX IF NOT EXISTS ix_obs_promocion ON observaciones(en_promocion)",
    "CREATE INDEX IF NOT EXISTS ix_anuncios_comercio ON anuncios(comercio)",
    "CREATE INDEX IF NOT EXISTS idx_std_anuncio ON anuncios_std(anuncio_id)",
    "CREATE INDEX IF NOT EXISTS ix_std_comun ON anuncios_std(producto_comun_id)",
    "CREATE INDEX IF NOT EXISTS ix_std_tipo ON anuncios_std(tipo_producto)",
    "CREATE INDEX IF NOT EXISTS ix_std_marca ON anuncios_std(marca_std)",
    "CREATE INDEX IF NOT EXISTS ix_std_comparable ON anuncios_std(comparable)"
  )
  for (s in sentencias) dbExecute(con, s)

  # Tipo de producto a partir del nombre (subcategoría homogénea entre comercios)
  dbExecute(con, paste0("UPDATE anuncios_std SET tipo_producto = (
      SELECT ", sql_tipo_producto("LOWER(a.nombre_original)"), " FROM anuncios a
      WHERE a.anuncio_id = anuncios_std.anuncio_id)
    WHERE tipo_producto IS NULL"))

  crear_vistas(con)
  invisible(TRUE)
}

# Expresión SQL que clasifica el tipo de producto. El orden importa
# (p. ej. "polvo compacto" antes que "base", "rubor ... labios" antes que "labios").
sql_tipo_producto <- function(campo) {
  sprintf("CASE
    WHEN %1$s LIKE '%%pesta%%' OR %1$s LIKE '%%mascara%%' THEN 'pesta\u00f1ina'
    WHEN %1$s LIKE '%%corrector%%' THEN 'corrector'
    WHEN %1$s LIKE '%%rubor%%' OR %1$s LIKE '%%colorete%%' OR %1$s LIKE '%%blush%%' THEN 'rubor'
    WHEN %1$s LIKE '%%sombra%%' OR %1$s LIKE '%%paleta%%' THEN 'sombra'
    WHEN %1$s LIKE '%%labial%%' OR %1$s LIKE '%%labio%%' OR %1$s LIKE '%%tinta%%'
      OR %1$s LIKE '%%brillo%%' OR %1$s LIKE '%%gloss%%' OR %1$s LIKE '%%lip%%' THEN 'labios'
    WHEN %1$s LIKE '%%polvo%%' THEN 'polvo'
    WHEN %1$s LIKE '%%base%%' THEN 'base'
    WHEN %1$s LIKE '%%delineador%%' THEN 'delineador'
    ELSE 'otro' END", campo)
}

crear_vistas <- function(con) {
  for (v in c("vw_comp", "vw_obs_ult", "v_comparables", "v_cambios_precio", "v_ultimo_precio",
              "v_observaciones", "v_ejecuciones_validas", "v_ultima_obs_anuncio", "v_precio_anuncio",
              "v_grupos_comparables"))
    dbExecute(con, sprintf("DROP VIEW IF EXISTS %s", v))

  vistas <- c(
    # Ejecuciones válidas por comercio: con registros y sin descartar
    "CREATE VIEW v_ejecuciones_validas AS
     SELECT ejecucion_id, comercio, inicio, fin, modo, n_registros, estado,
            ROW_NUMBER() OVER (PARTITION BY comercio ORDER BY ejecucion_id DESC) AS orden
     FROM ejecuciones
     WHERE estado IN ('completa', 'parcial') AND n_registros > 0",

    # Observaciones válidas (no descartadas) con los campos estandarizados
    "CREATE VIEW v_observaciones AS
     SELECT o.obs_id, o.ejecucion_id, o.comercio, o.anuncio_id, o.fecha_hora AS fecha_consulta,
            o.precio, o.precio_lista, COALESCE(o.en_promocion, 0) AS en_promocion,
            CASE o.disponible WHEN 1 THEN 'disponible' WHEN 0 THEN 'agotado' ELSE 'sin dato del sitio' END
              AS disponibilidad,
            COALESCE(o.url, a.url) AS url, a.sku_comercio, a.nombre_original, a.texto_original,
            COALESCE(s.marca_std, UPPER(a.marca_original)) AS marca,
            COALESCE(s.tipo_producto, 'otro') AS tipo_producto,
            s.contenido AS contenido_total,
            CASE s.unidad WHEN 'und' THEN 'unidad' ELSE s.unidad END AS unidad,
            CASE WHEN s.contenido IS NOT NULL
                 THEN printf('%g %s', s.contenido, CASE s.unidad WHEN 'und' THEN 'unidad' ELSE s.unidad END)
            END AS presentacion,
            CASE WHEN s.contenido > 0 AND o.precio > 0 THEN o.precio * 1.0 / s.contenido END AS precio_unitario,
            COALESCE(s.en_categoria, 1) AS en_categoria,
            CASE WHEN s.comparable = 1 AND p.activo = 1 THEN 1 ELSE 0 END AS comparable,
            CASE WHEN s.comparable = 1 AND p.activo = 1 THEN s.producto_comun_id END AS producto_comun_id,
            ta.tema_id, tm.nombre AS tema
     FROM observaciones o
     JOIN anuncios a ON a.anuncio_id = o.anuncio_id
     LEFT JOIN anuncios_std s ON s.anuncio_id = o.anuncio_id
     LEFT JOIN productos p ON p.producto_comun_id = s.producto_comun_id
     LEFT JOIN temas_anuncio ta ON ta.anuncio_id = o.anuncio_id
     LEFT JOIN temas tm ON tm.tema_id = ta.tema_id
     WHERE o.descartada = 0",

    # Último precio: observaciones de la ejecución válida más reciente de CADA comercio
    "CREATE VIEW v_ultimo_precio AS
     SELECT v.* FROM v_observaciones v
     JOIN v_ejecuciones_validas e ON e.ejecucion_id = v.ejecucion_id AND e.comercio = v.comercio
     WHERE e.orden = 1",

    # Cambios de precio: mismo anuncio, mismo comercio, entre la ejecución válida más reciente
    # del comercio y la anterior
    "CREATE VIEW v_cambios_precio AS
     SELECT n.comercio, n.anuncio_id, n.nombre_original, n.tipo_producto, n.marca,
            a.ejecucion_id AS ejecucion_anterior, n.ejecucion_id AS ejecucion_reciente,
            a.precio AS precio_anterior, n.precio AS precio_reciente,
            n.precio - a.precio AS diferencia_cop,
            ROUND(100.0 * (n.precio - a.precio) / a.precio, 2) AS diferencia_pct, n.url
     FROM v_observaciones n
     JOIN v_ejecuciones_validas en ON en.ejecucion_id = n.ejecucion_id AND en.comercio = n.comercio AND en.orden = 1
     JOIN v_ejecuciones_validas ea ON ea.comercio = n.comercio AND ea.orden = 2
     JOIN v_observaciones a ON a.ejecucion_id = ea.ejecucion_id AND a.comercio = n.comercio
                           AND a.anuncio_id = n.anuncio_id
     WHERE n.precio IS NOT NULL AND a.precio IS NOT NULL AND n.precio <> a.precio",

    # Último anuncio: la observación válida más reciente de cada anuncio (Taller 4: búsqueda y
    # equivalentes). A diferencia de v_ultimo_precio, no depende de la ejecución más reciente del comercio.
    "CREATE VIEW v_ultima_obs_anuncio AS
     SELECT * FROM (SELECT v.*, ROW_NUMBER() OVER (PARTITION BY v.anuncio_id
                                                   ORDER BY v.fecha_consulta DESC, v.ejecucion_id DESC) AS rn
                    FROM v_observaciones v)
     WHERE rn = 1",

    # Último precio observado de cada anuncio: la observación válida más reciente que trae precio.
    # Un anuncio agotado puede no tener precio en su última observación; su precio anterior sigue
    # siendo el último observado (con su fecha). La disponibilidad actual está en v_ultima_obs_anuncio.
    "CREATE VIEW v_precio_anuncio AS
     SELECT * FROM (SELECT v.*, ROW_NUMBER() OVER (PARTITION BY v.anuncio_id
                                                   ORDER BY v.fecha_consulta DESC, v.ejecucion_id DESC) AS rn
                    FROM v_observaciones v WHERE v.precio IS NOT NULL)
     WHERE rn = 1",

    # Grupos de productos validados (Taller 4): precios de cada anuncio del grupo en cada ejecución válida
    "CREATE VIEW v_grupos_comparables AS
     SELECT g.grupo_id AS producto_comun_id, e.ejecucion_id, e.comercio, an.anuncio_id,
            o.fecha_hora AS fecha_consulta, o.precio,
            CASE WHEN o.obs_id IS NULL THEN 'no observado'
                 WHEN o.disponible = 1 THEN 'disponible'
                 WHEN o.disponible = 0 THEN 'agotado'
                 ELSE 'sin dato del sitio' END AS disponibilidad,
            COALESCE(o.url, an.url) AS url
     FROM grupos_producto g
     JOIN anuncios an ON an.anuncio_id = g.anuncio_id AND an.comercio = g.comercio
     JOIN v_ejecuciones_validas e ON e.comercio = an.comercio
     LEFT JOIN observaciones o ON o.anuncio_id = an.anuncio_id AND o.ejecucion_id = e.ejecucion_id
                              AND o.descartada = 0",

    # Productos comparables en cada ejecución válida de cada comercio, con su disponibilidad:
    # 'disponible', 'agotado' (según el sitio), 'sin dato del sitio' o 'no observado' en esa ejecución
    "CREATE VIEW v_comparables AS
     SELECT p.producto_comun_id, p.nombre_ref AS producto, e.ejecucion_id, e.comercio,
            an.anuncio_id, an.nombre_original, o.fecha_hora AS fecha_consulta, o.precio,
            COALESCE(o.en_promocion, 0) AS en_promocion,
            CASE WHEN o.obs_id IS NULL THEN 'no observado'
                 WHEN o.disponible = 1 THEN 'disponible'
                 WHEN o.disponible = 0 THEN 'agotado'
                 ELSE 'sin dato del sitio' END AS disponibilidad,
            s.contenido AS contenido_total,
            CASE s.unidad WHEN 'und' THEN 'unidad' ELSE s.unidad END AS unidad,
            CASE WHEN s.contenido > 0 AND o.precio > 0 THEN o.precio * 1.0 / s.contenido END AS precio_unitario,
            COALESCE(o.url, an.url) AS url
     FROM productos p
     JOIN anuncios_std s ON s.producto_comun_id = p.producto_comun_id AND s.comparable = 1
     JOIN anuncios an ON an.anuncio_id = s.anuncio_id
     JOIN v_ejecuciones_validas e ON e.comercio = an.comercio
     LEFT JOIN observaciones o ON o.anuncio_id = an.anuncio_id AND o.ejecucion_id = e.ejecucion_id
                              AND o.descartada = 0
     WHERE p.activo = 1"
  )
  for (v in vistas) dbExecute(con, v)
}

# ---- Correcciones ------------------------------------------------------------
registrar_correccion <- function(con, registro, anterior, nuevo, motivo, fecha = format(Sys.Date())) {
  dbExecute(con, "INSERT INTO correcciones (fecha, registro, valor_anterior, valor_nuevo, motivo) VALUES (?,?,?,?,?)",
            params = list(fecha, registro, as.character(anterior), as.character(nuevo), motivo))
}

# ---- Estandarización de anuncios nuevos ----------------------------------------
# Los anuncios que llegan en una ejecución nueva reciben su fila en anuncios_std con la
# misma regla del Taller 1: el producto comparable se asigna por coincidencia de EAN.
estandarizar_anuncios_nuevos <- function(con) {
  nuevos <- dbGetQuery(con, "SELECT a.anuncio_id, a.ean, a.marca_original, a.nombre_original
                             FROM anuncios a LEFT JOIN anuncios_std s ON s.anuncio_id = a.anuncio_id
                             WHERE s.anuncio_id IS NULL")
  if (nrow(nuevos) == 0) return(invisible(0L))
  cont <- extraer_contenido(nuevos$nombre_original)
  ean_std <- sub("^0+", "", nuevos$ean)
  dbWithTransaction(con, {
    dbExecute(con, "INSERT INTO anuncios_std (anuncio_id, ean_std, marca_std, nombre_std, contenido, unidad,
                      en_categoria, producto_comun_id, comparable)
                    VALUES (?, ?, UPPER(TRIM(?)), LOWER(?), ?, ?, 1,
                      (SELECT producto_comun_id FROM productos WHERE regla = 'EAN' AND activo = 1
                         AND LTRIM(clave_correspondencia, '0') = ?),
                      CASE WHEN EXISTS (SELECT 1 FROM productos WHERE regla = 'EAN' AND activo = 1
                         AND LTRIM(clave_correspondencia, '0') = ?) THEN 1 ELSE 0 END)",
              params = list(nuevos$anuncio_id, ean_std, nuevos$marca_original, nuevos$nombre_original,
                            cont$contenido_total, cont$unidad, ean_std, ean_std))
    dbExecute(con, paste0("UPDATE anuncios_std SET tipo_producto = (SELECT ",
                          sql_tipo_producto("LOWER(a.nombre_original)"),
                          " FROM anuncios a WHERE a.anuncio_id = anuncios_std.anuncio_id) WHERE tipo_producto IS NULL"))
  })
  invisible(nrow(nuevos))
}

# ---- Filtros del panel lateral ---------------------------------------------------
# f: lista con comercios, tipo, marca, pmin, pmax, ejecucion ("ultima" o un id),
#    solo_promo, solo_comp, texto (ya validado con validar_busqueda()).
filtro_sql <- function(f, fuente_ultima = "v_ultimo_precio") {
  par <- list()
  if (is.null(f$ejecucion) || identical(f$ejecucion, "ultima")) {
    fuente <- fuente_ultima
  } else {
    fuente <- "(SELECT * FROM v_observaciones WHERE ejecucion_id = ?)"
    par <- list(f$ejecucion)
  }
  w <- "en_categoria = 1"
  if (length(f$comercios)) {
    w <- paste(w, sprintf("AND comercio IN (%s)", marcas_in(f$comercios))); par <- c(par, as.list(f$comercios))
  } else {
    w <- paste(w, "AND 0")                        # sin comercios seleccionados: sin datos
  }
  if (length(f$tipo) && !identical(f$tipo, "")) {
    w <- paste(w, sprintf("AND tipo_producto IN (%s)", marcas_in(f$tipo))); par <- c(par, as.list(f$tipo))
  }
  if (length(f$marca) && !identical(f$marca, "")) {
    w <- paste(w, sprintf("AND marca IN (%s)", marcas_in(f$marca))); par <- c(par, as.list(f$marca))
  }
  if (!is.null(f$pmin) && !is.null(f$pmax)) {
    w <- paste(w, "AND precio BETWEEN ? AND ?"); par <- c(par, list(f$pmin, f$pmax))
  }
  if (length(f$tema) && !identical(f$tema, "")) {
    w <- paste(w, sprintf("AND tema_id IN (%s)", marcas_in(f$tema)))
    par <- c(par, as.list(as.integer(f$tema)))
  }
  if (isTRUE(f$solo_promo)) w <- paste(w, "AND en_promocion = 1")
  if (isTRUE(f$solo_comp))  w <- paste(w, "AND comparable = 1")
  if (!is.null(f$texto) && nzchar(f$texto)) {
    patron <- paste0("%", escapar_like(tolower(f$texto)), "%")
    w <- paste(w, "AND (LOWER(nombre_original) LIKE ? ESCAPE '\\' OR LOWER(texto_original) LIKE ? ESCAPE '\\')")
    par <- c(par, list(patron, patron))
  }
  list(fuente = fuente, where = w, params = par)
}

escapar_like <- function(x) gsub("([%_\\\\])", "\\\\\\1", x)

# ---- Opciones de los filtros -----------------------------------------------------
opciones_filtros <- function(con) {
  list(
    comercios = consultar(con, "SELECT comercio, nombre FROM comercios ORDER BY comercio"),
    tipos  = consultar(con, "SELECT DISTINCT tipo_producto FROM v_ultimo_precio WHERE en_categoria = 1
                             ORDER BY 1")$tipo_producto,
    marcas = consultar(con, "SELECT marca FROM v_ultimo_precio WHERE en_categoria = 1 AND marca IS NOT NULL
                             GROUP BY marca ORDER BY marca")$marca,
    precio_max = consultar(con, "SELECT COALESCE(MAX(precio), 0) AS p FROM v_observaciones
                                 WHERE en_categoria = 1")$p
  )
}

# Ejecuciones con datos válidos, con los comercios que incluye cada una
lista_ejecuciones <- function(con) {
  consultar(con, "SELECT ejecucion_id, MIN(inicio) AS inicio,
                    GROUP_CONCAT(comercio || ' (' || estado || ')', ', ') AS comercios,
                    COUNT(*) AS n_comercios
                  FROM (SELECT * FROM v_ejecuciones_validas ORDER BY comercio)
                  GROUP BY ejecucion_id ORDER BY ejecucion_id DESC")
}

# Estado de las ejecuciones, incluidas las fallidas y descartadas
estado_ejecuciones <- function(con) {
  consultar(con, "SELECT ejecucion_id, comercio, inicio, fin, modo, n_registros, estado, notas
                  FROM ejecuciones ORDER BY ejecucion_id DESC, comercio")
}

# ---- Indicadores (todos calculados en SQL) ---------------------------------------------
ind_por_comercio <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("SELECT comercio, COUNT(DISTINCT anuncio_id) AS productos, COUNT(*) AS observaciones,
                            MIN(fecha_consulta) AS desde, MAX(fecha_consulta) AS hasta
                          FROM %s WHERE %s GROUP BY comercio ORDER BY comercio", s$fuente, s$where), s$params)
}

ind_ultima_ejecucion <- function(con) {
  consultar(con, "SELECT ejecucion_id, MIN(inicio) AS inicio, MAX(fin) AS fin,
                    SUM(estado = 'completa') AS completas, COUNT(*) AS comercios,
                    GROUP_CONCAT(comercio || ': ' || estado, ' · ') AS detalle
                  FROM ejecuciones WHERE ejecucion_id = (SELECT MAX(ejecucion_id) FROM ejecuciones)
                  GROUP BY ejecucion_id")
}

ind_resumen <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("WITH t AS (SELECT * FROM %s WHERE %s),
      ord AS (SELECT precio, ROW_NUMBER() OVER (ORDER BY precio) AS rn, COUNT(*) OVER () AS n
              FROM t WHERE precio IS NOT NULL)
    SELECT (SELECT COUNT(*) FROM t) AS observaciones,
           (SELECT ROUND(100.0 * AVG(en_promocion), 1) FROM t WHERE precio IS NOT NULL) AS pct_promocion,
           (SELECT AVG(precio) FROM ord WHERE rn IN ((n + 1) / 2, (n + 2) / 2)) AS mediana,
           (SELECT MIN(fecha_consulta) FROM t) AS desde,
           (SELECT MAX(fecha_consulta) FROM t) AS hasta", s$fuente, s$where), s$params)
}

# Mediana del precio por tipo de producto (subcategoría)
ind_mediana_tipo <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("WITH ord AS (SELECT tipo_producto, precio,
        ROW_NUMBER() OVER (PARTITION BY tipo_producto ORDER BY precio) AS rn,
        COUNT(*) OVER (PARTITION BY tipo_producto) AS n
      FROM %s WHERE %s AND precio IS NOT NULL)
    SELECT tipo_producto, AVG(precio) AS mediana, MAX(n) AS n FROM ord
    WHERE rn IN ((n + 1) / 2, (n + 2) / 2) GROUP BY tipo_producto ORDER BY mediana DESC",
    s$fuente, s$where), s$params)
}

# Ahorro máximo entre comercios para un mismo producto comparable
ind_ahorro_maximo <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("SELECT producto_comun_id, MAX(precio) - MIN(precio) AS ahorro,
                            MIN(precio) AS precio_min, MAX(precio) AS precio_max
                          FROM %s WHERE %s AND comparable = 1 AND precio IS NOT NULL
                          GROUP BY producto_comun_id HAVING COUNT(DISTINCT comercio) > 1
                          ORDER BY ahorro DESC LIMIT 1", s$fuente, s$where), s$params)
}

ind_cambios_ultima <- function(con) {
  consultar(con, "SELECT COUNT(*) AS cambios, SUM(diferencia_cop > 0) AS suben, SUM(diferencia_cop < 0) AS bajan,
                    GROUP_CONCAT(DISTINCT comercio) AS comercios
                  FROM v_cambios_precio")
}

# ---- Tabla de productos -----------------------------------------------------------
tabla_productos <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("SELECT comercio, nombre_original AS nombre, marca, tipo_producto, presentacion,
                            precio, precio_unitario, unidad,
                            CASE en_promocion WHEN 1 THEN 'Sí' ELSE 'No' END AS promocion,
                            disponibilidad, fecha_consulta, url
                          FROM %s WHERE %s ORDER BY comercio, nombre_original", s$fuente, s$where), s$params)
}

# ---- Gráficos ------------------------------------------------------------------------
lista_comparables <- function(con) {
  consultar(con, "SELECT producto_comun_id, nombre_ref FROM productos WHERE activo = 1
                  UNION ALL
                  SELECT grupo_id AS producto_comun_id, MAX(nombre_grupo) AS nombre_ref FROM grupos_producto
                  GROUP BY grupo_id HAVING COUNT(DISTINCT comercio) = (SELECT COUNT(*) FROM comercios)
                  ORDER BY 1")
}

evolucion_precio <- function(con, producto_comun_id, comercios) {
  if (!length(comercios)) return(data.frame())
  consultar(con, sprintf("SELECT comercio, ejecucion_id, fecha_consulta, precio FROM v_comparables
                          WHERE producto_comun_id = ? AND precio IS NOT NULL AND comercio IN (%s)
                          ORDER BY fecha_consulta", marcas_in(comercios)),
            c(list(producto_comun_id), as.list(comercios)))
}

# Precio por unidad de contenido de los comparables, para UNA unidad (no se mezclan unidades)
precio_unitario_comparables <- function(con, f, unidad) {
  s <- filtro_sql(modifyList(f, list(solo_comp = TRUE)))
  consultar(con, sprintf("SELECT producto_comun_id, comercio, MIN(precio) AS precio,
                            MIN(precio_unitario) AS precio_unitario, MAX(contenido_total) AS contenido
                          FROM %s WHERE %s AND unidad = ? AND precio_unitario IS NOT NULL
                          GROUP BY producto_comun_id, comercio ORDER BY producto_comun_id, comercio",
                         s$fuente, s$where), c(s$params, list(unidad)))
}

unidades_comparables <- function(con) {
  consultar(con, "SELECT DISTINCT unidad FROM v_comparables WHERE unidad IS NOT NULL ORDER BY 1")$unidad
}

# Estadísticos de caja (mínimo, cuartiles, máximo) por comercio, calculados en SQL
distribucion_precios <- function(con, f) {
  s <- filtro_sql(f)
  consultar(con, sprintf("WITH t AS (SELECT comercio, precio,
        ROW_NUMBER() OVER (PARTITION BY comercio ORDER BY precio) AS rn,
        COUNT(*) OVER (PARTITION BY comercio) AS n
      FROM %s WHERE %s AND precio IS NOT NULL)
    SELECT comercio, MAX(n) AS n, MIN(precio) AS minimo,
      MIN(CASE WHEN rn = 1 + CAST(0.25 * (n - 1) AS INTEGER) THEN precio END) AS q1,
      MIN(CASE WHEN rn = 1 + CAST(0.50 * (n - 1) AS INTEGER) THEN precio END) AS mediana,
      MIN(CASE WHEN rn = 1 + CAST(0.75 * (n - 1) AS INTEGER) THEN precio END) AS q3,
      MAX(precio) AS maximo
    FROM t GROUP BY comercio ORDER BY comercio", s$fuente, s$where), s$params)
}

# Gráfico libre: ¿en qué comercio está más barato cada producto comparable? (los empates cuentan para todos)
comercio_mas_barato <- function(con, f) {
  s <- filtro_sql(modifyList(f, list(solo_comp = TRUE)))
  consultar(con, sprintf("WITH t AS (SELECT producto_comun_id, comercio, MIN(precio) AS precio
        FROM %s WHERE %s AND precio IS NOT NULL GROUP BY producto_comun_id, comercio),
      m AS (SELECT producto_comun_id, MIN(precio) AS minimo, COUNT(*) AS n FROM t
            GROUP BY producto_comun_id HAVING COUNT(*) > 1)
    SELECT t.comercio, SUM(t.precio = m.minimo) AS veces_mas_barato,
           ROUND(AVG(100.0 * (t.precio - m.minimo) / m.minimo), 2) AS sobrecosto_promedio_pct,
           COUNT(*) AS productos
    FROM t JOIN m USING (producto_comun_id) GROUP BY t.comercio ORDER BY t.comercio",
    s$fuente, s$where), s$params)
}

# ---- Cambios de precio entre dos ejecuciones -----------------------------------------
# Compara el MISMO anuncio en el MISMO comercio. Solo se consideran los comercios que tienen
# datos válidos en ambas ejecuciones.
cambios_entre <- function(con, ej_anterior, ej_reciente, umbral_pct = 10) {
  comunes <- "comercio IN (SELECT comercio FROM v_ejecuciones_validas WHERE ejecucion_id = ?
                           INTERSECT SELECT comercio FROM v_ejecuciones_validas WHERE ejecucion_id = ?)"
  cambios <- consultar(con, sprintf("SELECT n.comercio, n.sku_comercio AS sku, n.nombre_original AS nombre,
        a.precio AS precio_anterior,
        n.precio AS precio_reciente, n.precio - a.precio AS diferencia_cop,
        ROUND(100.0 * (n.precio - a.precio) / a.precio, 2) AS diferencia_pct,
        CASE WHEN ABS(100.0 * (n.precio - a.precio) / a.precio) >= ? THEN 1 ELSE 0 END AS variacion_grande,
        n.url
      FROM v_observaciones n JOIN v_observaciones a
        ON a.anuncio_id = n.anuncio_id AND a.comercio = n.comercio AND a.ejecucion_id = ?
      WHERE n.ejecucion_id = ? AND n.precio IS NOT NULL AND a.precio IS NOT NULL AND n.precio <> a.precio
        AND n.%s
      ORDER BY ABS(diferencia_pct) DESC", comunes),
    list(umbral_pct, ej_anterior, ej_reciente, ej_anterior, ej_reciente))
  nuevos <- consultar(con, sprintf("SELECT n.comercio, n.sku_comercio AS sku, n.nombre_original AS nombre, n.precio, n.url
      FROM v_observaciones n WHERE n.ejecucion_id = ? AND n.%s
        AND NOT EXISTS (SELECT 1 FROM v_observaciones a WHERE a.ejecucion_id = ?
                        AND a.anuncio_id = n.anuncio_id)
      ORDER BY n.comercio, n.nombre_original", comunes),
    list(ej_reciente, ej_anterior, ej_reciente, ej_anterior))
  no_observados <- consultar(con, sprintf("SELECT a.comercio, a.sku_comercio AS sku, a.nombre_original AS nombre,
        a.precio AS ultimo_precio, a.url
      FROM v_observaciones a WHERE a.ejecucion_id = ? AND a.%s
        AND NOT EXISTS (SELECT 1 FROM v_observaciones n WHERE n.ejecucion_id = ?
                        AND n.anuncio_id = a.anuncio_id)
      ORDER BY a.comercio, a.nombre_original", comunes),
    list(ej_anterior, ej_anterior, ej_reciente, ej_reciente))
  list(cambios = cambios, nuevos = nuevos, no_observados = no_observados)
}

# Resumen por comercio de una ejecución recién terminada (para el botón de actualización)
resumen_ejecucion <- function(con, ejecucion_id) {
  consultar(con, "SELECT e.comercio, e.estado, e.modo, e.n_registros AS recolectados,
      (SELECT COUNT(*) FROM anuncios a WHERE a.comercio = e.comercio AND a.primera_ejecucion = e.ejecucion_id)
        AS productos_nuevos,
      (SELECT COUNT(*) FROM v_observaciones n
         JOIN v_observaciones a ON a.anuncio_id = n.anuncio_id AND a.comercio = n.comercio
         WHERE n.ejecucion_id = e.ejecucion_id AND n.comercio = e.comercio
           AND a.ejecucion_id = (SELECT MAX(x.ejecucion_id) FROM v_ejecuciones_validas x
                                 WHERE x.comercio = e.comercio AND x.ejecucion_id < e.ejecucion_id)
           AND n.precio <> a.precio) AS cambios_precio,
      (SELECT COUNT(*) FROM v_observaciones a
         WHERE a.comercio = e.comercio
           AND a.ejecucion_id = (SELECT MAX(x.ejecucion_id) FROM v_ejecuciones_validas x
                                 WHERE x.comercio = e.comercio AND x.ejecucion_id < e.ejecucion_id)
           AND NOT EXISTS (SELECT 1 FROM observaciones n WHERE n.ejecucion_id = e.ejecucion_id
                           AND n.anuncio_id = a.anuncio_id)) AS no_observados,
      (SELECT COUNT(*) FROM rechazos r WHERE r.ejecucion_id = e.ejecucion_id AND r.comercio = e.comercio)
        AS rechazados,
      e.notas AS motivo
    FROM ejecuciones e WHERE e.ejecucion_id = ? ORDER BY e.comercio", list(ejecucion_id))
}

# ---- Canasta ---------------------------------------------------------------------------
# items: data.frame(producto_comun_id, cantidad). Se usan precios de UNA ejecución y solo
# anuncios no agotados. El total por comercio solo se calcula si el comercio tiene todos los productos.
items_sql <- function(items) {
  list(sql = paste(rep("SELECT ? AS producto_comun_id, ? AS cantidad", nrow(items)), collapse = " UNION ALL "),
       params = as.list(as.vector(rbind(as.character(items$producto_comun_id), as.numeric(items$cantidad)))))
}

precios_canasta_sql <- "SELECT comercio, producto_comun_id, MIN(precio) AS precio FROM (
    SELECT comercio, producto_comun_id, ejecucion_id, precio, disponibilidad FROM v_comparables
    UNION ALL
    SELECT comercio, producto_comun_id, ejecucion_id, precio, disponibilidad FROM v_grupos_comparables)
  WHERE ejecucion_id = ? AND precio IS NOT NULL AND disponibilidad <> 'agotado'
  GROUP BY comercio, producto_comun_id"

canasta_por_comercio <- function(con, items, ejecucion_id) {
  it <- items_sql(items)
  consultar(con, sprintf("WITH c AS (%s), p AS (%s),
      cm AS (SELECT DISTINCT comercio FROM v_ejecuciones_validas WHERE ejecucion_id = ?)
    SELECT cm.comercio, COUNT(p.precio) AS productos_disponibles, COUNT(*) AS productos_pedidos,
      CASE WHEN COUNT(p.precio) = COUNT(*) THEN SUM(p.precio * c.cantidad) END AS total,
      GROUP_CONCAT(CASE WHEN p.precio IS NULL THEN c.producto_comun_id END, ', ') AS faltantes
    FROM cm CROSS JOIN c
    LEFT JOIN p ON p.comercio = cm.comercio AND p.producto_comun_id = c.producto_comun_id
    GROUP BY cm.comercio ORDER BY cm.comercio", it$sql, precios_canasta_sql),
    c(it$params, list(ejecucion_id, ejecucion_id)))
}

# Costo mínimo comprando cada producto donde es más barato (los empates se listan juntos)
canasta_minima <- function(con, items, ejecucion_id) {
  it <- items_sql(items)
  consultar(con, sprintf("WITH c AS (%s), p AS (%s),
      m AS (SELECT producto_comun_id, MIN(precio) AS precio FROM p GROUP BY producto_comun_id)
    SELECT c.producto_comun_id, c.cantidad, m.precio AS precio_minimo,
      m.precio * c.cantidad AS subtotal,
      (SELECT GROUP_CONCAT(p.comercio, ', ') FROM p WHERE p.producto_comun_id = c.producto_comun_id
         AND p.precio = m.precio) AS donde_comprar
    FROM c LEFT JOIN m ON m.producto_comun_id = c.producto_comun_id
    ORDER BY c.producto_comun_id", it$sql, precios_canasta_sql),
    c(it$params, list(ejecucion_id)))
}

# Ahorro frente a comprar todo en el comercio completo más barato (NA si ninguno tiene todo
# o si algún producto no está en ningún comercio)
ahorro_canasta <- function(por_comercio, minima) {
  if (any(is.na(minima$precio_minimo))) return(list(costo_minimo = NA_real_, mejor_unico = NA_real_,
                                                    comercio_unico = NA_character_, ahorro = NA_real_))
  costo_min <- sum(minima$subtotal)
  completos <- por_comercio[!is.na(por_comercio$total), ]
  if (nrow(completos) == 0) return(list(costo_minimo = costo_min, mejor_unico = NA_real_,
                                        comercio_unico = NA_character_, ahorro = NA_real_))
  mejor <- completos[which.min(completos$total), ]
  list(costo_minimo = costo_min, mejor_unico = mejor$total, comercio_unico = mejor$comercio,
       ahorro = mejor$total - costo_min)
}

# ---- Calidad de los datos -----------------------------------------------------------------
tabla_controles <- function(con) {
  consultar(con, "SELECT ejecucion_id, comercio, regla, CASE cumple WHEN 1 THEN 'Sí' ELSE 'No' END AS cumple,
                    detalle FROM controles ORDER BY ejecucion_id DESC, comercio")
}

resumen_rechazos <- function(con) {
  consultar(con, "SELECT ejecucion_id, comercio, regla, motivo, COUNT(*) AS rechazadas FROM rechazos
                  GROUP BY ejecucion_id, comercio, regla, motivo ORDER BY ejecucion_id DESC, comercio")
}

tabla_correcciones <- function(con) {
  consultar(con, "SELECT fecha, registro, valor_anterior, valor_nuevo, motivo FROM correcciones ORDER BY fecha, rowid")
}

# Ejecuciones con copias crudas disponibles para el modo sin conexión
ejecuciones_raw <- function(dir_raw = "raw") {
  d <- unique(unlist(lapply(list.dirs(dir_raw, recursive = FALSE),
                            function(x) list.dirs(x, full.names = FALSE, recursive = FALSE))))
  sort(d, decreasing = TRUE)
}

# ============================================================================================
# Taller 4: consultas del buscador, de los equivalentes entre comercios y de los temas
# ============================================================================================

# Temas de la categoría (nombre y tamaño), en orden de número de tema
lista_temas <- function(con) {
  consultar(con, "SELECT tema_id, nombre, n_anuncios FROM temas ORDER BY tema_id")
}

# Anuncios de la categoría con nombre y comercio (para el selector de equivalentes)
anuncios_categoria <- function(con) {
  consultar(con, "SELECT a.anuncio_id, a.comercio, a.nombre_original
                  FROM anuncios a JOIN anuncios_std s USING (anuncio_id)
                  WHERE s.en_categoria = 1 AND a.anuncio_id IN (SELECT anuncio_id FROM observaciones WHERE descartada = 0)
                  ORDER BY a.nombre_original")
}

# Anuncios que cumplen los filtros del panel lateral (sin ejecución: el buscador usa el último precio
# de cada anuncio). usa_precio = TRUE restringe por el último precio observado.
ids_permitidos <- function(con, f, usa_precio = FALSE) {
  s <- filtro_sql(f, fuente_ultima = if (usa_precio) "v_precio_anuncio" else "v_ultima_obs_anuncio")
  consultar(con, sprintf("SELECT DISTINCT anuncio_id FROM %s WHERE %s", s$fuente, s$where), s$params)$anuncio_id
}

# Último precio observado (con su fecha y URL) y disponibilidad de la última observación
detalle_precios_ultimo <- function(con, ids) {
  if (!length(ids)) return(data.frame(anuncio_id = integer(0), comercio = character(0), precio = numeric(0),
                                      fecha_consulta = character(0), url = character(0),
                                      disponibilidad = character(0), stringsAsFactors = FALSE))
  # Se parte de la última observación de cada anuncio (para su disponibilidad actual) y se une
  # el último precio observado; un anuncio agotado sin precio reciente conserva su último precio.
  consultar(con, sprintf("SELECT u.anuncio_id, u.comercio, p.precio, p.fecha_consulta,
                            COALESCE(p.url, u.url) AS url, u.disponibilidad
                          FROM v_ultima_obs_anuncio u LEFT JOIN v_precio_anuncio p USING (anuncio_id)
                          WHERE u.anuncio_id IN (%s)", marcas_in(ids)), as.list(ids))
}

# Precio y disponibilidad de los anuncios en una ejecución concreta (filtro de ejecución del panel)
detalle_precios <- function(con, ids, ejecucion = "ultima") {
  if (is.null(ejecucion) || identical(ejecucion, "ultima") || !nzchar(ejecucion))
    return(detalle_precios_ultimo(con, ids))
  if (!length(ids)) return(detalle_precios_ultimo(con, integer(0)))
  consultar(con, sprintf("SELECT o.anuncio_id, o.comercio, o.precio, o.fecha_hora AS fecha_consulta,
                            COALESCE(o.url, a.url) AS url,
                            CASE WHEN o.disponible = 1 THEN 'disponible' WHEN o.disponible = 0 THEN 'agotado'
                                 ELSE 'sin dato del sitio' END AS disponibilidad
                          FROM observaciones o JOIN anuncios a ON a.anuncio_id = o.anuncio_id
                          WHERE o.descartada = 0 AND o.ejecucion_id = ? AND o.anuncio_id IN (%s)", marcas_in(ids)),
            c(list(ejecucion), as.list(ids)))
}

# Atributos extraídos (texto.R) de cada anuncio
info_anuncios <- function(con, ids) {
  if (!length(ids)) return(data.frame())
  consultar(con, sprintf("SELECT a.anuncio_id, a.comercio, a.nombre_original, t.marca, t.presentacion,
                            t.contenido_total, t.unidad, t.variante
                          FROM anuncios a LEFT JOIN atributos_texto t USING (anuncio_id)
                          WHERE a.anuncio_id IN (%s)", marcas_in(ids)), as.list(ids))
}

# Propuestas de emparejamiento de un anuncio con los anuncios de otras tiendas
equivalentes_de <- function(con, anuncio_id) {
  consultar(con, "SELECT e.par_id, e.puntaje, e.sin_variante, e.metodo, e.estado, e.fecha_estado,
                    CASE WHEN e.anuncio_a = ? THEN e.anuncio_b ELSE e.anuncio_a END AS anuncio_id
                  FROM emparejamientos_auto e WHERE e.anuncio_a = ? OR e.anuncio_b = ?",
            list(anuncio_id, anuncio_id, anuncio_id))
}

# Grupo validado al que pertenece un anuncio (si existe)
grupo_de_anuncio <- function(con, anuncio_id) {
  consultar(con, "SELECT g.grupo_id, g.nombre_grupo,
                    (SELECT COUNT(DISTINCT comercio) FROM grupos_producto WHERE grupo_id = g.grupo_id) AS tiendas
                  FROM grupos_producto g WHERE g.anuncio_id = ?", list(anuncio_id))
}

# Número de anuncios por tema y comercio (última observación de cada anuncio, con los filtros del panel)
temas_composicion <- function(con, f) {
  f$ejecucion <- "ultima"; f$pmin <- NULL; f$pmax <- NULL
  s <- filtro_sql(f, fuente_ultima = "v_ultima_obs_anuncio")
  consultar(con, sprintf("SELECT tema_id, tema, comercio, COUNT(*) AS anuncios
                          FROM %s WHERE %s AND tema_id IS NOT NULL GROUP BY tema_id, tema, comercio
                          ORDER BY tema_id, comercio", s$fuente, s$where), s$params)
}

# Precios observados por tema y comercio (para la mediana de cada tema)
temas_precios <- function(con, f) {
  f$ejecucion <- "ultima"; f$pmin <- NULL; f$pmax <- NULL
  s <- filtro_sql(f, fuente_ultima = "v_precio_anuncio")
  consultar(con, sprintf("SELECT tema_id, tema, comercio, precio FROM %s WHERE %s AND tema_id IS NOT NULL",
                         s$fuente, s$where), s$params)
}

# Cruce entre temas y la categoría que cada comercio asigna
temas_cruce_db <- function(con) {
  consultar(con, "SELECT c.tema_id, t.nombre AS tema, c.comercio, c.categoria_comercio, c.n
                  FROM temas_cruce c JOIN temas t USING (tema_id)
                  ORDER BY c.tema_id, c.comercio, c.n DESC")
}
