# =============================================================================
# app.R - Comparador de precios de maquillaje (Taller 4, Minería de Datos, UNAL)
# Taller 2 ampliado con buscador, equivalentes entre comercios y temas.
# Interfaz en Shiny + bslib. No contiene SQL: todas las consultas están en db.R.
# Ejecutar desde la carpeta taller_4/:  shiny::runApp()
# =============================================================================
suppressPackageStartupMessages({
  library(shiny)
  library(bslib)
  library(highcharter)
  library(DT)
  library(promises)
  library(future)
})
source("db.R")
source("validacion.R")
source("scraper.R")
source("texto.R")
validate <- shiny::validate   # scraper.R carga jsonlite, cuyo validate() tapa el de shiny

plan(multisession, workers = 1)   # la actualización corre en otro proceso de R

# Esquema, índices y vistas del Taller 2 (idempotente)
local({ con <- db_con(); preparar_base(con); dbDisconnect(con) })

# Objetos precalculados del Taller 4 (objetos/busqueda.rds, generados por reconstruir_objetos.R).
# La app no reconstruye vocabularios, matrices ni modelos: solo los carga.
cargar_busqueda <- function(ruta = "objetos/busqueda.rds") if (file.exists(ruta)) readRDS(ruta) else NULL
BUSQUEDA <- cargar_busqueda()

# ---- Constantes de presentación ----------------------------------------------------
NOMBRES <- c(farmatodo = "Farmatodo", exito = "Éxito", cromantic = "Cromantic")
COLORES <- c(farmatodo = "#1565C0", exito = "#B7791F", cromantic = "#AD1457")   # el mismo en toda la app
MESES <- c("ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic")

lang <- getOption("highcharter.lang")
lang$thousandsSep <- "."; lang$decimalPoint <- ","
lang$months <- c("enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto",
                 "septiembre", "octubre", "noviembre", "diciembre")
lang$shortMonths <- MESES
lang$weekdays <- c("domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado")
lang$noData <- "No hay datos para mostrar"
options(highcharter.lang = lang)

cop <- function(x) ifelse(is.na(x), "—", paste0("$ ", formatC(round(x), format = "d", big.mark = ".", decimal.mark = ","), " COP"))
num <- function(x, d = 0) ifelse(is.na(x), "—", formatC(x, format = "f", digits = d, big.mark = ".", decimal.mark = ","))
fecha <- function(iso, hora = TRUE) {
  if (length(iso) == 0 || is.na(iso)) return("—")
  t <- as.POSIXct(substr(iso, 1, 19), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC")
  out <- sprintf("%d %s %s", as.integer(format(t, "%d")), MESES[as.integer(format(t, "%m"))], format(t, "%Y"))
  if (hora) paste(out, format(t, "%H:%M")) else out
}
ms <- function(iso) as.numeric(as.POSIXct(substr(iso, 1, 19), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC")) * 1000
nombre_comercio <- function(x) unname(ifelse(x %in% names(NOMBRES), NOMBRES[x], x))
etiqueta_ejecucion <- function(ej) {
  if (nrow(ej) == 0) return(character(0))
  setNames(ej$ejecucion_id, vapply(seq_len(nrow(ej)), function(i)
    sprintf("%s · %s · %s", ej$ejecucion_id[i], fecha(ej$inicio[i], FALSE), ej$comercios[i]), ""))
}
sin_datos <- function(d, msg = "No hay datos para los filtros seleccionados. Amplíe el rango de precio o seleccione más comercios.")
  validate(need(!is.null(d) && nrow(d) > 0, msg))
seguro <- function(expr) tryCatch(expr, error = function(e) {
  message("Error de consulta: ", conditionMessage(e))
  validate(need(FALSE, "No fue posible consultar la base de datos en este momento. Intente de nuevo."))
})
dt_es <- list(url = NULL, search = "Buscar:", lengthMenu = "Mostrar _MENU_ filas",
              info = "Filas _START_ a _END_ de _TOTAL_", infoEmpty = "Sin filas",
              zeroRecords = "Ninguna fila coincide con la búsqueda", emptyTable = "No hay datos",
              paginate = list(previous = "Anterior", `next` = "Siguiente"), infoFiltered = "(de _MAX_ en total)")
tabla_dt <- function(d, ...) datatable(d, rownames = FALSE, fillContainer = FALSE, height = "auto", options = list(language = dt_es, pageLength = 10,
                                                                           scrollX = TRUE, ...))
enlace <- function(url) ifelse(is.na(url), "", sprintf('<a href="%s" target="_blank" rel="noopener">Ver anuncio</a>',
                                                       htmltools::htmlEscape(url, attribute = TRUE)))

# Versión de los datos (compartida por todas las sesiones): cambia al terminar una actualización
# y forma parte de la clave de la caché, de modo que la caché se invalida.
version_datos <- reactiveVal(0)
precio_tope <- reactiveVal(1e6)   # máximo del rango de precio (lo fija el servidor)

txt_na <- function(x) ifelse(is.na(x) | !nzchar(as.character(x)), "—", htmltools::htmlEscape(as.character(x)))

# Tabla de resultados del buscador: posición, puntaje, precio, precio por unidad y enlace.
# El anuncio más barato por unidad entre los resultados relevantes se marca en la columna "Más barato"
# (una opción por unidad; nunca se comparan mL con g ni con unidades).
formatear_resultados <- function(con, b, r, ejec = "ultima") {
  res <- r$resultados
  if (!nrow(res)) return(NULL)
  docs <- b$idx$docs[res$fila, , drop = FALSE]
  ids <- docs$anuncio_id
  pr <- detalle_precios(con, ids, ejec)
  m <- match(ids, pr$anuncio_id)
  precio <- pr$precio[m]; fecha_p <- pr$fecha_consulta[m]; disp <- pr$disponibilidad[m]; url <- pr$url[m]
  cont <- docs$contenido_total; uni <- docs$unidad
  pu <- ifelse(!is.na(precio) & !is.na(cont) & cont > 0 & !is.na(uni), precio / cont, NA_real_)
  rel <- es_relevante(res$puntaje)
  mas <- rep("", nrow(docs))
  destacados <- list()
  for (u in c("mL", "g", "unidad")) {
    i <- which(rel & !is.na(pu) & uni == u)
    if (length(i)) {
      j <- i[which.min(pu[i])]
      mas[j] <- paste0("★ más barato por ", u)
      destacados[[u]] <- data.frame(unidad = u, nombre = docs$nombre[j], comercio = nombre_comercio(docs$comercio[j]),
                                    precio = precio[j], precio_unitario = pu[j], stringsAsFactors = FALSE)
    }
  }
  tabla <- data.frame(
    `Posición` = seq_len(nrow(docs)),
    `Puntaje` = round(res$puntaje, 2),
    `Comercio` = nombre_comercio(docs$comercio),
    `Nombre original` = htmltools::htmlEscape(docs$nombre),
    `Marca` = txt_na(docs$marca),
    `Presentación` = txt_na(docs$presentacion),
    `Último precio` = cop(precio),
    `Fecha del precio` = ifelse(is.na(fecha_p), "—", vapply(fecha_p, fecha, "", hora = FALSE)),
    `Precio por unidad` = ifelse(is.na(pu), "—", paste0("$ ", num(pu, 1), " por ", ifelse(uni == "unidad", "unidad", uni))),
    `Disponibilidad` = ifelse(is.na(disp), "sin datos", ifelse(disp == "disponible", "disponible", "agotado")),
    `Más barato` = mas,
    `Enlace` = enlace(url),
    check.names = FALSE, stringsAsFactors = FALSE)
  attr(tabla, "destacados") <- if (length(destacados)) do.call(rbind, destacados) else NULL
  tabla
}

# ---- Interfaz ------------------------------------------------------------------------
tarjeta_grafico <- function(titulo, salida, ...) card(full_screen = TRUE, card_header(titulo), ..., salida)

ui <- page_navbar(
  title = "Comparador de precios · Maquillaje",
  theme = bs_theme(version = 5, primary = "#4A148C"),
  fillable = FALSE,
  header = tags$head(tags$style(HTML(".datatables.html-widget { height: auto !important; flex: 0 0 auto !important; }"))),
  sidebar = sidebar(
    width = 300, title = "Filtros",
    checkboxGroupInput("comercios", "Comercio", choices = setNames(names(NOMBRES), NOMBRES),
                       selected = names(NOMBRES)),
    selectizeInput("tipo", "Subcategoría", choices = NULL, multiple = TRUE,
                   options = list(placeholder = "Todas")),
    selectizeInput("marca", "Marca", choices = NULL, multiple = TRUE,
                   options = list(placeholder = "Todas")),
    selectizeInput("tema", "Tema (grupo de productos similares)", choices = NULL, multiple = TRUE,
                   options = list(placeholder = "Todos")),
    sliderInput("precio", "Rango de precio (COP)", min = 0, max = 1e6, value = c(0, 1e6), step = 1000,
                pre = "$", sep = "."),
    selectInput("ejecucion", "Ejecución", choices = c("Última de cada comercio" = "ultima")),
    checkboxInput("solo_promo", "Solo productos en promoción"),
    checkboxInput("solo_comp", "Solo productos comparables"),
    textInput("texto", "Buscar en el nombre o el texto del anuncio", placeholder = "p. ej. vinyl ink"),
    uiOutput("aviso_busqueda"),
    helpText("Los filtros aplican a Resumen, Productos y Precio por unidad.")
  ),

  nav_panel("Resumen",
    uiOutput("fecha_datos"),
    uiOutput("indicadores"),
    layout_columns(col_widths = c(7, 5),
      tarjeta_grafico("Evolución del precio de un producto comparable", highchartOutput("g_evolucion", height = 340),
                      selectInput("prod_evol", NULL, choices = NULL, width = "100%")),
      tarjeta_grafico("Mediana del precio por subcategoría", DTOutput("t_mediana_tipo", height = "auto"))
    ),
    layout_columns(col_widths = c(6, 6),
      tarjeta_grafico("Distribución de precios de la categoría por comercio", highchartOutput("g_distribucion", height = 360)),
      tarjeta_grafico("¿Qué comercio tiene el precio más bajo en los productos comparables?",
                      highchartOutput("g_mas_barato", height = 360))
    )
  ),

  nav_panel("Productos",
    div(card(card_header(class = "d-flex justify-content-between align-items-center",
                         "Productos filtrados", downloadButton("descargar", "Descargar CSV", class = "btn-sm")),
             DTOutput("t_productos", height = "auto")))
  ),

  nav_panel("Precio por unidad",
    card(card_header("Precio por unidad de contenido de los productos comparables"),
         radioButtons("unidad", "Unidad de comparación (no se mezclan unidades)", choices = c("mL", "g"),
                      inline = TRUE),
         highchartOutput("g_unitario", height = 380),
         p(class = "text-muted small",
           "Los anuncios sin contenido publicado (p. ej. varios de Cromantic) no tienen precio por unidad: el dato ausente no se completa.")),
    card(card_header("Comparación por producto (COP por unidad de contenido)"), DTOutput("t_unitario", height = "auto"))
  ),

  nav_panel("Buscador",
    layout_columns(col_widths = c(4, 8),
      card(card_header("¿Qué busca?"),
        textInput("consulta", "Escriba con sus propias palabras", placeholder = "p. ej. pestañina essence"),
        radioButtons("n_resultados", "Número de resultados", choices = c("5" = 5, "10" = 10, "20" = 20),
                     selected = 10, inline = TRUE),
        selectInput("estrategia", "Estrategia de recuperación",
                    choices = setNames(names(ESTRATEGIAS), unname(ESTRATEGIAS)), selected = "hibrida"),
        selectInput("estrategia2", "Ver también otra estrategia (tabla adicional)",
                    choices = c("Ninguna" = "", setNames(names(ESTRATEGIAS), unname(ESTRATEGIAS))), selected = ""),
        checkboxInput("sin_correccion", "Buscar el texto original, sin corregir la ortografía", FALSE),
        helpText("Usa los filtros del panel lateral. El precio de cada anuncio es su último precio observado, con su fecha; si elige una ejecución en el panel lateral, muestra los anuncios observados en esa ejecución y su precio en ella.")
      ),
      card(card_header("Resultados"),
        uiOutput("aviso_consulta"),
        uiOutput("cajas_busqueda"),
        uiOutput("titulo_busq_1"),
        DTOutput("t_busq_1", height = "auto"),
        conditionalPanel("input.estrategia2 != ''",
          uiOutput("titulo_busq_2"),
          DTOutput("t_busq_2", height = "auto"))
      )
    )
  ),

  nav_panel("Equivalentes",
    layout_columns(col_widths = c(4, 8),
      card(card_header("Anuncio"),
        selectizeInput("anuncio_eq", "Busque un anuncio por su nombre", choices = NULL,
                       options = list(placeholder = "Escriba parte del nombre")),
        uiOutput("ficha_anuncio"),
        helpText("Las propuestas salen del método de emparejamiento (similitud del texto y reglas de marca, presentación y variante). El estado indica si la revisión manual ya las validó o rechazó.")
      ),
      card(card_header("Equivalentes propuestos en los otros comercios"),
        uiOutput("aviso_equivalentes"),
        DTOutput("t_equivalentes", height = "auto")
      )
    )
  ),

  nav_panel("Temas",
    uiOutput("aviso_temas"),
    layout_columns(col_widths = c(6, 6),
      tarjeta_grafico("Composición de cada tema por comercio", highchartOutput("g_temas_comercio", height = "420px")),
      tarjeta_grafico("Precio típico por tema (mediana, COP)", highchartOutput("g_temas_precio", height = "420px"))),
    card(card_header("Temas: tamaño, composición y precio típico"), DTOutput("t_temas", height = "auto")),
    card(card_header("Cruce con la categoría que asigna cada comercio"),
      helpText("Cada fila cuenta los anuncios de un tema que un comercio ubica en esa subcategoría."),
      DTOutput("t_cruce", height = "auto"))
  ),

  nav_panel("Cambios de precio",
    card(
      layout_columns(col_widths = c(4, 4, 4),
        selectInput("ej_anterior", "Ejecución anterior", choices = NULL),
        selectInput("ej_reciente", "Ejecución reciente", choices = NULL),
        sliderInput("umbral", "Resaltar variaciones de al menos (%)", min = 1, max = 100, value = 10, post = " %")
      ),
      uiOutput("info_cambios")
    ),
    uiOutput("cajas_cambios"),
    div(navset_card_tab(
      nav_panel("Subieron o bajaron", DTOutput("t_cambios", height = "auto")),
      nav_panel("Productos nuevos", DTOutput("t_nuevos", height = "auto")),
      nav_panel("Dejaron de observarse", DTOutput("t_no_obs", height = "auto"))
    ))
  ),

  nav_panel("Canasta",
    layout_columns(col_widths = c(4, 8),
      card(card_header("Arme su canasta"),
           selectInput("ej_canasta", "Precios de la ejecución", choices = NULL),
           selectizeInput("canasta_prod", "Productos comparables", choices = NULL, multiple = TRUE,
                          options = list(placeholder = "Elija uno o varios")),
           uiOutput("cantidades")),
      div(
        uiOutput("cajas_canasta"),
        card(card_header("Costo en cada comercio"), DTOutput("t_canasta_comercio", height = "auto")),
        card(card_header("Comprando cada producto donde es más barato"), DTOutput("t_canasta_minima", height = "auto")),
        div(class = "alert alert-warning",
            "El resultado no incluye costos de envío, montos mínimos de compra ni las condiciones de las promociones. ",
            "Solo usa precios de anuncios no agotados en la ejecución elegida.")
      )
    )
  ),

  nav_panel("Actualizar precios",
    layout_columns(col_widths = c(4, 8),
      card(card_header("Actualización"),
           radioButtons("modo", "Modo", choices = c("En línea (consulta los sitios)" = "online",
                                                   "Sin conexión (reprocesa raw/)" = "offline")),
           conditionalPanel("input.modo == 'offline'",
                            selectInput("ej_raw", "Copias crudas de la ejecución", choices = NULL)),
           input_task_button("actualizar", "Actualizar precios", label_busy = "Actualizando..."),
           p(class = "text-muted small mt-2",
             "La actualización corre en segundo plano: puede seguir usando la aplicación. ",
             "En línea tarda alrededor de 20 minutos (pausas entre peticiones para no sobrecargar los sitios).")),
      card(card_header("Resultado de la última actualización"), uiOutput("resultado_act"), DTOutput("t_resultado_act", height = "auto"))
    )
  ),

  nav_panel("Ejecuciones y calidad", div(
    navset_card_tab(
      nav_panel("Ejecuciones", DTOutput("t_ejecuciones", height = "auto")),
      nav_panel("Comparables por ejecución", DTOutput("t_controles", height = "auto")),
      nav_panel("Rechazos de validación", DTOutput("t_rechazos", height = "auto")),
      nav_panel("Correcciones", DTOutput("t_correcciones", height = "auto"))
    )
  ))
)

# ---- Servidor ------------------------------------------------------------------------
server <- function(input, output, session) {
  con <- db_con()
  session$onSessionEnded(function() dbDisconnect(con))

  # Opciones de los filtros (se recalculan cuando cambian los datos)
  observe({
    version_datos()
    op <- opciones_filtros(con)
    updateSelectizeInput(session, "tipo", choices = op$tipos, selected = isolate(input$tipo))
    updateSelectizeInput(session, "marca", choices = op$marcas, selected = isolate(input$marca), server = TRUE)
    pmax <- ceiling(op$precio_max / 10000) * 10000
    updateSliderInput(session, "precio", max = pmax, value = c(0, pmax))
    precio_tope(pmax)
    ej <- lista_ejecuciones(con)
    et <- etiqueta_ejecucion(ej)
    updateSelectInput(session, "ejecucion", choices = c("Última de cada comercio" = "ultima", et))
    updateSelectInput(session, "ej_reciente", choices = et, selected = ej$ejecucion_id[1])
    updateSelectInput(session, "ej_anterior", choices = et, selected = ej$ejecucion_id[min(2, nrow(ej))])
    completas <- ej$ejecucion_id[ej$n_comercios == length(NOMBRES)]
    updateSelectInput(session, "ej_canasta", choices = et, selected = completas[1])
    comp <- lista_comparables(con)
    ch <- setNames(comp$producto_comun_id, paste(comp$producto_comun_id, "·", comp$nombre_ref))
    updateSelectInput(session, "prod_evol", choices = ch)
    updateSelectizeInput(session, "canasta_prod", choices = ch, selected = isolate(input$canasta_prod))
    updateRadioButtons(session, "unidad", choices = unidades_comparables(con), inline = TRUE,
                       selected = isolate(input$unidad))
    updateSelectInput(session, "ej_raw", choices = ejecuciones_raw())
  })

  # Búsqueda validada (longitud y caracteres) antes de llegar a una consulta
  busqueda <- reactive(validar_busqueda(input$texto)) |> debounce(400)
  output$aviso_busqueda <- renderUI({
    b <- busqueda()
    if (!b$ok) div(class = "text-danger small mb-2", b$mensaje)
  })

  filtros <- reactive(list(
    comercios = input$comercios, tipo = input$tipo, marca = input$marca,
    pmin = input$precio[1], pmax = input$precio[2], ejecucion = input$ejecucion,
    solo_promo = input$solo_promo, solo_comp = input$solo_comp, texto = busqueda()$texto,
    tema = input$tema
  ))

  # Consultas con caché (clave: filtros + versión de los datos)
  q_por_comercio <- reactive(seguro(ind_por_comercio(con, filtros()))) |> bindCache(filtros(), version_datos())
  q_resumen      <- reactive(seguro(ind_resumen(con, filtros())))      |> bindCache(filtros(), version_datos())
  q_ahorro       <- reactive(seguro(ind_ahorro_maximo(con, filtros()))) |> bindCache(filtros(), version_datos())
  q_mediana_tipo <- reactive(seguro(ind_mediana_tipo(con, filtros()))) |> bindCache(filtros(), version_datos())
  q_ultima       <- reactive(seguro(ind_ultima_ejecucion(con)))         |> bindCache(version_datos())
  q_cambios_ult  <- reactive(seguro(ind_cambios_ultima(con)))           |> bindCache(version_datos())
  q_productos    <- reactive(seguro(tabla_productos(con, filtros())))   |> bindCache(filtros(), version_datos())
  q_distribucion <- reactive(seguro(distribucion_precios(con, filtros()))) |> bindCache(filtros(), version_datos())
  q_mas_barato   <- reactive(seguro(comercio_mas_barato(con, filtros()))) |> bindCache(filtros(), version_datos())
  q_unitario     <- reactive(seguro(precio_unitario_comparables(con, filtros(), input$unidad))) |>
    bindCache(filtros(), input$unidad, version_datos())
  q_evolucion    <- reactive(seguro(evolucion_precio(con, input$prod_evol, input$comercios))) |>
    bindCache(input$prod_evol, input$comercios, version_datos())

  periodo <- function(r) sprintf("%s a %s", fecha(r$desde), fecha(r$hasta))
  texto_ejecucion <- reactive(if (identical(input$ejecucion, "ultima")) "última ejecución válida de cada comercio"
                              else paste("ejecución", input$ejecucion))

  output$fecha_datos <- renderUI({
    u <- q_ultima()
    div(class = "alert alert-light py-2 mb-3",
        strong("Fecha de los datos: "), sprintf("última ejecución %s (%s), estado: %s. ", u$ejecucion_id,
                                                 fecha(u$inicio), u$detalle),
        "Los precios están en pesos colombianos (COP) y corresponden al momento de la captura.")
  })

  # ---- Indicadores ----
  output$indicadores <- renderUI({
    pc <- q_por_comercio(); r <- q_resumen(); a <- q_ahorro(); u <- q_ultima(); cb <- q_cambios_ult()
    sin_datos(pc)
    detalle <- paste(sprintf("%s: %s", nombre_comercio(pc$comercio), num(pc$productos)), collapse = " · ")
    layout_column_wrap(width = 1/3, fill = FALSE,
      value_box("Productos en la selección", num(sum(pc$productos)),
                p(detalle), p(class = "small", sprintf("%s observaciones · %s", num(r$observaciones), texto_ejecucion())),
                theme = "primary"),
      value_box("Última ejecución", fecha(u$inicio, FALSE),
                p(sprintf("%s · %d de %d comercios completos", u$ejecucion_id, u$completas, u$comercios)),
                p(class = "small", u$detalle), theme = "secondary"),
      value_box("Productos en promoción", paste0(num(r$pct_promocion, 1), " %"),
                p("Proporción de productos con precio que están en promoción"),
                p(class = "small", periodo(r)), theme = "info"),
      value_box("Mediana del precio", cop(r$mediana),
                p(if (length(input$tipo)) paste("Subcategoría:", paste(input$tipo, collapse = ", "))
                  else "Todas las subcategorías (ver tabla por subcategoría)"),
                p(class = "small", periodo(r)), theme = "light"),
      value_box("Ahorro máximo entre comercios", cop(a$ahorro),
                p(if (nrow(a)) sprintf("Producto %s: de %s a %s", a$producto_comun_id, cop(a$precio_max), cop(a$precio_min))
                  else "Sin productos comparables en la selección"),
                p(class = "small", paste("Mismo producto comparable,", texto_ejecucion())), theme = "success"),
      value_box("Cambios de precio en la última ejecución", num(cb$cambios),
                p(sprintf("%s suben · %s bajan", num(cb$suben), num(cb$bajan))),
                p(class = "small", "Mismo anuncio frente a la ejecución anterior de cada comercio (",
                  nombre_comercio(strsplit(cb$comercios %||% "", ",")[[1]]) |> paste(collapse = ", "), ")"),
                theme = "warning")
    )
  })

  output$t_mediana_tipo <- renderDT({
    d <- q_mediana_tipo(); sin_datos(d)
    names(d) <- c("Subcategoría", "Mediana (COP)", "Productos")
    tabla_dt(d, dom = "t", pageLength = 15) |> formatCurrency(2, "$ ", digits = 0, mark = ".") |>
      formatRound(3, digits = 0, mark = ".")
  })

  # ---- Gráfico 1: evolución del precio ----
  output$g_evolucion <- renderHighchart({
    d <- q_evolucion()
    sin_datos(d, "No hay precios de este producto para los comercios seleccionados.")
    h <- highchart() |> hc_xAxis(type = "datetime", title = list(text = "Fecha de consulta")) |>
      hc_yAxis(title = list(text = "Precio (COP)"), labels = list(format = "${value:,.0f}")) |>
      hc_tooltip(pointFormat = "<b>{series.name}</b>: ${point.y:,.0f} COP<br/>Ejecución {point.ej}") |>
      hc_exporting(enabled = TRUE)
    for (cm in unique(d$comercio)) {
      x <- d[d$comercio == cm, ]
      h <- h |> hc_add_series(type = "line", name = nombre_comercio(cm), color = unname(COLORES[cm]),
                              data = lapply(seq_len(nrow(x)), function(i)
                                list(x = ms(x$fecha_consulta[i]), y = x$precio[i], ej = x$ejecucion_id[i])),
                              marker = list(enabled = TRUE, radius = 5))
    }
    h
  })

  # ---- Gráfico 2: precio por unidad ----
  output$g_unitario <- renderHighchart({
    d <- q_unitario()
    sin_datos(d, "No hay productos comparables con precio por unidad para esta unidad y estos filtros.")
    prods <- sort(unique(d$producto_comun_id))
    h <- highchart() |> hc_chart(type = "column") |> hc_xAxis(categories = prods, title = list(text = "Producto comparable")) |>
      hc_yAxis(title = list(text = sprintf("COP por %s", input$unidad))) |>
      hc_tooltip(shared = TRUE, valueDecimals = 1, valueSuffix = sprintf(" COP/%s", input$unidad)) |>
      hc_exporting(enabled = TRUE)
    for (cm in names(NOMBRES)) {
      if (!cm %in% d$comercio) next
      v <- vapply(prods, function(p) { i <- d$comercio == cm & d$producto_comun_id == p
                                       if (any(i)) d$precio_unitario[i][1] else NA_real_ }, numeric(1))
      h <- h |> hc_add_series(name = nombre_comercio(cm), color = unname(COLORES[cm]), data = unname(v))
    }
    h
  })

  output$t_unitario <- renderDT({
    d <- q_unitario(); sin_datos(d, "No hay productos comparables con precio por unidad para esta unidad.")
    ancho <- reshape(d[, c("producto_comun_id", "comercio", "precio_unitario")], idvar = "producto_comun_id",
                     timevar = "comercio", direction = "wide")
    names(ancho) <- sub("precio_unitario\\.", "", names(ancho))
    cms <- intersect(names(NOMBRES), names(ancho))
    ancho$mas_barato <- apply(ancho[, cms, drop = FALSE], 1, function(r)
      paste(nombre_comercio(cms[!is.na(r) & r == min(r, na.rm = TRUE)]), collapse = ", "))
    ancho <- ancho[, c("producto_comun_id", cms, "mas_barato")]
    names(ancho) <- c("Producto", sprintf("%s (COP/%s)", nombre_comercio(cms), input$unidad), "Más barato por unidad")
    tabla_dt(ancho, dom = "t") |> formatRound(seq_along(cms) + 1, digits = 1, mark = ".", dec.mark = ",")
  })

  # ---- Gráfico 3: distribución ----
  output$g_distribucion <- renderHighchart({
    d <- q_distribucion(); sin_datos(d)
    h <- highchart() |> hc_chart(type = "boxplot") |>
      hc_xAxis(categories = nombre_comercio(d$comercio), title = list(text = "Comercio")) |>
      hc_yAxis(type = "logarithmic", title = list(text = "Precio (COP, escala logarítmica)")) |>
      hc_tooltip(headerFormat = "<b>{point.key}</b><br/>",
                 pointFormat = paste0("Máximo: ${point.high:,.0f}<br/>Q3: ${point.q3:,.0f}<br/>",
                                      "Mediana: ${point.median:,.0f}<br/>Q1: ${point.q1:,.0f}<br/>",
                                      "Mínimo: ${point.low:,.0f}<br/>Productos: {point.n}")) |>
      hc_legend(enabled = FALSE) |> hc_exporting(enabled = TRUE)
    for (i in seq_len(nrow(d))) {
      h <- h |> hc_add_series(name = nombre_comercio(d$comercio[i]), color = unname(COLORES[d$comercio[i]]),
                              fillColor = paste0(COLORES[d$comercio[i]], "33"),
                              data = list(list(x = i - 1, low = d$minimo[i], q1 = d$q1[i], median = d$mediana[i],
                                               q3 = d$q3[i], high = d$maximo[i], n = d$n[i])))
    }
    h
  })

  # ---- Gráfico 4 (libre): comercio más barato ----
  output$g_mas_barato <- renderHighchart({
    d <- q_mas_barato()
    sin_datos(d, "Se necesitan productos comparables en al menos dos comercios.")
    highchart() |> hc_chart(type = "column") |>
      hc_xAxis(categories = nombre_comercio(d$comercio)) |>
      hc_yAxis(title = list(text = "Productos comparables con el precio más bajo"), allowDecimals = FALSE) |>
      hc_add_series(name = "Veces con el precio más bajo", colorByPoint = TRUE,
                    colors = unname(COLORES[d$comercio]),
                    data = lapply(seq_len(nrow(d)), function(i)
                      list(y = d$veces_mas_barato[i], sobre = d$sobrecosto_promedio_pct[i], tot = d$productos[i]))) |>
      hc_tooltip(pointFormat = paste0("Precio más bajo en <b>{point.y}</b> de {point.tot} productos<br/>",
                                      "Sobrecosto promedio frente al más barato: {point.sobre:.2f} %")) |>
      hc_subtitle(text = "Los empates cuentan para todos los comercios empatados") |>
      hc_legend(enabled = FALSE) |> hc_exporting(enabled = TRUE)
  })

  # ---- Tabla de productos ----
  output$t_productos <- renderDT({
    d <- q_productos(); sin_datos(d)
    d$comercio <- nombre_comercio(d$comercio)
    d$fecha_consulta <- vapply(d$fecha_consulta, fecha, "")
    d$url <- enlace(d$url)
    names(d) <- c("Comercio", "Nombre", "Marca", "Subcategoría", "Presentación", "Precio (COP)",
                  "Precio unitario (COP)", "Unidad", "Promoción", "Disponibilidad", "Fecha de consulta", "Enlace")
    datatable(d, rownames = FALSE, fillContainer = FALSE, height = "auto", escape = setdiff(names(d), "Enlace"),
              options = list(language = dt_es, pageLength = 15, scrollX = TRUE, autoWidth = TRUE,
                             columnDefs = list(list(width = "280px", targets = 1)))) |>
      formatCurrency("Precio (COP)", "$ ", digits = 0, mark = ".") |>
      formatRound("Precio unitario (COP)", digits = 1, mark = ".", dec.mark = ",") |>
      formatStyle("Comercio", color = "white", fontWeight = "bold",
                  backgroundColor = styleEqual(unname(NOMBRES), unname(COLORES)))
  })

  output$descargar <- downloadHandler(
    filename = function() sprintf("productos_filtrados_%s.csv", format(Sys.Date(), "%Y%m%d")),
    content = function(file) utils::write.csv(q_productos(), file, row.names = FALSE, fileEncoding = "UTF-8")
  )

  # ---- Cambios de precio ----
  cambios <- reactive({
    req(input$ej_anterior, input$ej_reciente)
    validate(need(input$ej_anterior != input$ej_reciente, "Elija dos ejecuciones distintas."))
    seguro(cambios_entre(con, input$ej_anterior, input$ej_reciente, input$umbral))
  }) |> bindCache(input$ej_anterior, input$ej_reciente, input$umbral, version_datos())

  output$info_cambios <- renderUI({
    req(input$ej_anterior, input$ej_reciente)
    p(class = "text-muted small mb-0",
      "Se compara el mismo anuncio en el mismo comercio, solo en los comercios con datos válidos en ambas ejecuciones. ",
      "Precios en COP.")
  })

  output$cajas_cambios <- renderUI({
    cb <- cambios()
    layout_column_wrap(width = 1/4, fill = FALSE,
      value_box("Subieron", num(sum(cb$cambios$diferencia_cop > 0)), theme = "danger"),
      value_box("Bajaron", num(sum(cb$cambios$diferencia_cop < 0)), theme = "success"),
      value_box("Productos nuevos", num(nrow(cb$nuevos)), theme = "info"),
      value_box("Dejaron de observarse", num(nrow(cb$no_observados)), theme = "secondary"))
  })

  output$t_cambios <- renderDT({
    d <- cambios()$cambios
    sin_datos(d, "No hay cambios de precio entre estas ejecuciones para los comercios que tienen en común.")
    d$comercio <- nombre_comercio(d$comercio); d$url <- enlace(d$url)
    d$variacion_grande <- ifelse(d$variacion_grande == 1, "Sí", "No")
    names(d) <- c("Comercio", "SKU", "Nombre", "Precio anterior", "Precio reciente", "Diferencia (COP)",
                  "Diferencia (%)", sprintf("Variación ≥ %d %%", input$umbral), "Enlace")
    datatable(d, rownames = FALSE, fillContainer = FALSE, height = "auto", escape = setdiff(names(d), "Enlace"),
              options = list(language = dt_es, pageLength = 15, scrollX = TRUE)) |>
      formatCurrency(4:6, "$ ", digits = 0, mark = ".") |>
      formatRound(7, digits = 2, mark = ".", dec.mark = ",") |>
      formatStyle(8, target = "row", backgroundColor = styleEqual("Sí", "#FFF3CD"))
  })
  output$t_nuevos <- renderDT({
    d <- cambios()$nuevos; sin_datos(d, "No hay productos nuevos entre estas ejecuciones.")
    d$comercio <- nombre_comercio(d$comercio); d$url <- enlace(d$url)
    names(d) <- c("Comercio", "SKU", "Nombre", "Precio (COP)", "Enlace")
    datatable(d, rownames = FALSE, fillContainer = FALSE, height = "auto", escape = 1:4, options = list(language = dt_es, scrollX = TRUE)) |>
      formatCurrency(4, "$ ", digits = 0, mark = ".")
  })
  output$t_no_obs <- renderDT({
    d <- cambios()$no_observados; sin_datos(d, "Todos los productos de la ejecución anterior se volvieron a observar.")
    d$comercio <- nombre_comercio(d$comercio); d$url <- enlace(d$url)
    names(d) <- c("Comercio", "SKU", "Nombre", "Último precio observado (COP)", "Enlace")
    datatable(d, rownames = FALSE, fillContainer = FALSE, height = "auto", escape = 1:4, options = list(language = dt_es, scrollX = TRUE)) |>
      formatCurrency(4, "$ ", digits = 0, mark = ".")
  })

  # ---- Canasta ----
  output$cantidades <- renderUI({
    req(input$canasta_prod)
    lapply(input$canasta_prod, function(p)
      numericInput(paste0("cant_", p), sprintf("Cantidad de %s", p), value = isolate(input[[paste0("cant_", p)]]) %||% 1,
                   min = 1, max = 20, step = 1))
  })

  items <- reactive({
    req(input$canasta_prod)
    cant <- vapply(input$canasta_prod, function(p) as.numeric(input[[paste0("cant_", p)]] %||% 1), numeric(1))
    validate(need(all(!is.na(cant) & cant >= 1 & cant <= 20 & cant == round(cant)),
                  "Cada cantidad debe ser un número entero entre 1 y 20."))
    data.frame(producto_comun_id = input$canasta_prod, cantidad = cant)
  })

  canasta <- reactive({
    req(input$ej_canasta)
    it <- items()
    pc <- seguro(canasta_por_comercio(con, it, input$ej_canasta))
    mn <- seguro(canasta_minima(con, it, input$ej_canasta))
    list(por_comercio = pc, minima = mn, ahorro = ahorro_canasta(pc, mn))
  }) |> bindCache(items(), input$ej_canasta, version_datos())

  output$cajas_canasta <- renderUI({
    validate(need(length(input$canasta_prod) > 0, "Elija al menos un producto comparable para calcular la canasta."))
    a <- canasta()$ahorro
    layout_column_wrap(width = 1/3, fill = FALSE,
      value_box("Costo mínimo (cada producto donde es más barato)", cop(a$costo_minimo), theme = "success"),
      value_box("Mejor compra en un solo comercio",
                if (is.na(a$mejor_unico)) "No disponible" else cop(a$mejor_unico),
                p(if (is.na(a$comercio_unico)) "Ningún comercio tiene todos los productos" else nombre_comercio(a$comercio_unico)),
                theme = "primary"),
      value_box("Ahorro frente a un solo comercio", cop(a$ahorro), theme = "warning"))
  })

  output$t_canasta_comercio <- renderDT({
    d <- canasta()$por_comercio; sin_datos(d, "La ejecución elegida no tiene precios.")
    d$total_txt <- ifelse(is.na(d$total), paste("Incompleta: falta", d$faltantes), cop(d$total))
    d <- data.frame(Comercio = nombre_comercio(d$comercio),
                    `Productos disponibles` = sprintf("%d de %d", d$productos_disponibles, d$productos_pedidos),
                    `Costo de la canasta` = d$total_txt, check.names = FALSE)
    tabla_dt(d, dom = "t")
  })

  output$t_canasta_minima <- renderDT({
    d <- canasta()$minima; sin_datos(d)
    d$donde_comprar <- ifelse(is.na(d$donde_comprar), "No disponible en ningún comercio",
                              vapply(strsplit(d$donde_comprar, ", "), function(x) paste(nombre_comercio(x), collapse = ", "), ""))
    names(d) <- c("Producto", "Cantidad", "Precio más bajo (COP)", "Subtotal (COP)", "Dónde comprarlo")
    tabla_dt(d, dom = "t") |> formatCurrency(3:4, "$ ", digits = 0, mark = ".")
  })

  # ---- Taller 4: opciones nuevas de los filtros ----
  observe({
    version_datos()
    tm <- seguro(lista_temas(con))
    updateSelectizeInput(session, "tema", choices = setNames(as.character(tm$tema_id), tm$nombre),
                         selected = isolate(input$tema))
    ac <- seguro(anuncios_categoria(con))
    updateSelectizeInput(session, "anuncio_eq",
      choices = setNames(as.character(ac$anuncio_id), paste0(ac$nombre_original, " · ", nombre_comercio(ac$comercio))),
      selected = isolate(input$anuncio_eq), server = TRUE)
  })

  # ---- Taller 4: buscador ----
  objetos_busqueda <- reactive({ version_datos(); BUSQUEDA })

  # Anuncios que cumplen los filtros del panel. El rango de precio solo filtra si está restringido.
  ids_filtrados <- reactive({
    f <- filtros()
    usa_precio <- input$precio[1] > 0 || input$precio[2] < precio_tope()
    if (!usa_precio) { f$pmin <- NULL; f$pmax <- NULL }
    seguro(ids_permitidos(con, f, usa_precio = usa_precio))
  })

  permitidos_vec <- reactive({
    b <- objetos_busqueda()
    req(b)
    b$idx$docs$anuncio_id %in% ids_filtrados()
  })

  busqueda_res <- reactive({
    q <- trimws(input$consulta %||% "")
    if (!nzchar(q)) return(list(vacia = TRUE))
    b <- objetos_busqueda()
    if (is.null(b)) return(list(error = TRUE))
    pm <- permitidos_vec()
    k <- as.integer(input$n_resultados %||% 10)
    corr <- !isTRUE(input$sin_correccion)
    t0 <- proc.time()[["elapsed"]]
    r1 <- buscar(q, b$idx, b$gaz, input$estrategia, k = k, permitidos = pm, corregir = corr)
    r2 <- if (nzchar(input$estrategia2 %||% "")) buscar(q, b$idx, b$gaz, input$estrategia2, k = k,
                                                       permitidos = pm, corregir = corr) else NULL
    list(q = q, r1 = r1, r2 = r2, ms = round((proc.time()[["elapsed"]] - t0) * 1000))
  }) |> debounce(300)

  output$aviso_consulta <- renderUI({
    s <- busqueda_res()
    if (isTRUE(s$error)) return(div(class = "alert alert-danger",
      "Falta el archivo objetos/busqueda.rds. Ejecute Rscript reconstruir_objetos.R en la carpeta del proyecto."))
    if (isTRUE(s$vacia)) return(div(class = "text-muted",
      "Escriba lo que busca. Puede usar sus propias palabras: el buscador corrige errores de digitación y le muestra la consulta corregida."))
    cam <- s$r1$cambios
    tagList(
      p(class = "mb-1", "Se buscó: ", strong(s$r1$corregida)),
      if (!isTRUE(input$sin_correccion) && nrow(cam) > 0)
        p(class = "small text-muted mb-1", "Corregido desde su texto: ", paste0(cam$original, " → ", cam$corregido, collapse = "; ")),
      p(class = "small text-muted", sprintf("Tiempo de respuesta: %d ms", s$ms)),
      if (!nrow(s$r1$resultados)) div(class = "alert alert-info",
        "Ningún anuncio coincide con la consulta con los filtros elegidos. Pruebe otras palabras, otra estrategia o amplíe los filtros del panel lateral.")
    )
  })

  output$cajas_busqueda <- renderUI({
    s <- busqueda_res(); req(!is.null(s$r1))
    d <- attr(formatear_resultados(con, objetos_busqueda(), s$r1, input$ejecucion), "destacados")
    if (is.null(d)) return(NULL)
    tagList(lapply(seq_len(nrow(d)), function(i) {
      etiq <- if (d$unidad[i] == "unidad") "unidad" else d$unidad[i]
      p(strong("Opción más económica por ", etiq, " (entre los resultados relevantes): "),
        d$nombre[i], " · ", d$comercio[i], " · ", cop(d$precio[i]), " (", paste0("$ ", num(d$precio_unitario[i], 1), " por ", etiq), ")")
    }))
  })

  output$titulo_busq_1 <- renderUI({ s <- busqueda_res(); req(!is.null(s$r1)); h5(unname(ESTRATEGIAS[input$estrategia])) })
  output$titulo_busq_2 <- renderUI({ s <- busqueda_res(); req(!is.null(s$r2)); h5(unname(ESTRATEGIAS[input$estrategia2])) })

  tabla_busqueda <- function(r) {
    tab <- formatear_resultados(con, objetos_busqueda(), r, input$ejecucion)
    if (is.null(tab)) return(datatable(data.frame(Mensaje = "Sin resultados", check.names = FALSE),
                                       rownames = FALSE, options = list(dom = "t")))
    datatable(tab, rownames = FALSE, escape = FALSE,
              options = list(language = dt_es, pageLength = 20, scrollX = TRUE, dom = "t"))
  }
  output$t_busq_1 <- renderDT({ s <- busqueda_res(); req(!is.null(s$r1)); tabla_busqueda(s$r1) }, server = FALSE)
  output$t_busq_2 <- renderDT({ s <- busqueda_res(); req(!is.null(s$r2)); tabla_busqueda(s$r2) }, server = FALSE)

  # ---- Taller 4: equivalentes entre comercios ----
  output$ficha_anuncio <- renderUI({
    id <- input$anuncio_eq
    req(nzchar(id %||% ""))
    info <- seguro(info_anuncios(con, as.integer(id)))
    req(nrow(info) > 0)
    pr <- seguro(detalle_precios(con, as.integer(id)))
    g <- seguro(grupo_de_anuncio(con, as.integer(id)))
    precio <- if (nrow(pr)) pr$precio[1] else NA_real_
    tagList(
      p(strong(info$nombre_original[1])),
      p(nombre_comercio(info$comercio[1]), " · Marca: ", txt_na(info$marca[1]), " · Presentación: ", txt_na(info$presentacion[1])),
      p("Último precio observado: ", cop(precio), if (nrow(pr)) paste(" (", fecha(pr$fecha_consulta[1], FALSE), ")") else ""),
      if (nrow(g) > 0) div(class = if (g$tiendas[1] == 3) "alert alert-success small" else "alert alert-warning small",
        if (g$tiendas[1] == 3) sprintf("Forma parte del producto %s, validado en las tres tiendas: puede agregarse a la canasta.", g$grupo_id[1])
        else sprintf("Forma parte del producto %s, validado en %d comercios: la canasta solo acepta productos de las tres tiendas.", g$grupo_id[1], g$tiendas[1]))
    )
  })

  output$aviso_equivalentes <- renderUI({
    id <- input$anuncio_eq
    if (!nzchar(id %||% "")) return(div(class = "text-muted", "Elija un anuncio para ver sus equivalentes en los otros comercios."))
    eq <- seguro(equivalentes_de(con, as.integer(id)))
    if (!nrow(eq)) return(div(class = "alert alert-info", "Este anuncio no tiene equivalentes propuestos en otros comercios con el umbral del método."))
    n_sin <- sum(eq$estado == "propuesta")
    div(class = "small text-muted mb-2", sprintf("%d propuestas; %d sin revisar. El umbral del método y su justificación están en el informe (taller_4.html).", nrow(eq), n_sin))
  })

  output$t_equivalentes <- renderDT({
    id <- input$anuncio_eq
    req(nzchar(id %||% ""))
    eq <- seguro(equivalentes_de(con, as.integer(id)))
    if (!nrow(eq)) return(datatable(data.frame(Mensaje = "Sin equivalentes propuestos", check.names = FALSE), rownames = FALSE, options = list(dom = "t")))
    info <- seguro(info_anuncios(con, eq$anuncio_id)); pr <- seguro(detalle_precios(con, eq$anuncio_id, input$ejecucion))
    m <- match(eq$anuncio_id, info$anuncio_id); mp <- match(eq$anuncio_id, pr$anuncio_id)
    contenido <- info$contenido_total[m]; unidad <- info$unidad[m]; precio <- pr$precio[mp]
    pu <- ifelse(!is.na(precio) & !is.na(contenido) & contenido > 0 & !is.na(unidad), precio / contenido, NA_real_)
    tab <- data.frame(
      `Comercio` = nombre_comercio(info$comercio[m]),
      `Nombre original` = htmltools::htmlEscape(info$nombre_original[m]),
      `Marca` = txt_na(info$marca[m]),
      `Presentación` = txt_na(info$presentacion[m]),
      `Puntaje` = round(eq$puntaje, 2),
      `Estado` = unname(c(propuesta = "Propuesta (sin revisar)", validada = "Validada", rechazada = "Rechazada")[eq$estado]),
      `Último precio` = cop(precio),
      `Fecha del precio` = ifelse(is.na(pr$fecha_consulta[mp]), "—", vapply(pr$fecha_consulta[mp], fecha, "", hora = FALSE)),
      `Precio por unidad` = ifelse(is.na(pu), "—", paste0("$ ", num(pu, 1), " por ", ifelse(unidad == "unidad", "unidad", unidad))),
      `Disponibilidad` = ifelse(is.na(pr$disponibilidad[mp]), "sin datos", ifelse(pr$disponibilidad[mp] == "disponible", "disponible", "agotado")),
      `Enlace` = enlace(pr$url[mp]),
      check.names = FALSE, stringsAsFactors = FALSE)
    tab[["Mejor propuesta de su comercio"]] <- local({
      puntaje_vigente <- ifelse(eq$estado == "rechazada", -Inf, eq$puntaje)
      ifelse(eq$estado != "rechazada" & puntaje_vigente == ave(puntaje_vigente, info$comercio[m], FUN = max), "sí", "")
    })
    datatable(tab, rownames = FALSE, escape = FALSE,
              options = list(language = dt_es, pageLength = 10, scrollX = TRUE, dom = "t"))
  }, server = FALSE)

  # ---- Taller 4: temas ----
  temas_datos <- reactive({
    version_datos()
    f <- filtros()
    list(comp = seguro(temas_composicion(con, f)), precios = seguro(temas_precios(con, f)))
  }) |> bindCache(filtros(), version_datos())

  output$aviso_temas <- renderUI({
    div(class = "small text-muted mb-2",
        "Temas obtenidos con K-means sobre LSA de las palabras del nombre de cada anuncio (sin marca, presentación ni números).")
  })

  output$g_temas_comercio <- renderHighchart({
    d <- temas_datos()$comp
    sin_datos(d, "Ningún tema tiene anuncios con los filtros elegidos.")
    temas <- unique(d[, c("tema_id", "tema")]); temas <- temas[order(temas$tema_id), ]
    coms <- sort(unique(d$comercio))
    mat <- matrix(0, nrow(temas), length(coms))
    mat[cbind(match(d$tema_id, temas$tema_id), match(d$comercio, coms))] <- d$anuncios
    hc <- highchart() |> hc_chart(type = "column") |>
      hc_plotOptions(column = list(stacking = "percent")) |>
      hc_xAxis(categories = temas$tema) |>
      hc_yAxis(title = list(text = "Proporción de anuncios del tema")) |> hc_tooltip(shared = TRUE)
    for (j in seq_along(coms)) hc <- hc_add_series(hc, name = nombre_comercio(coms[j]), data = mat[, j],
                                                  color = unname(COLORES[coms[j]]))
    hc
  })

  output$g_temas_precio <- renderHighchart({
    p <- temas_datos()$precios
    sin_datos(p, "No hay precios observados para los temas con los filtros elegidos.")
    med <- stats::aggregate(precio ~ tema_id + tema + comercio, data = p, FUN = stats::median)
    temas <- unique(med[, c("tema_id", "tema")]); temas <- temas[order(temas$tema_id), ]
    coms <- sort(unique(med$comercio))
    mat <- matrix(NA_real_, nrow(temas), length(coms))
    mat[cbind(match(med$tema_id, temas$tema_id), match(med$comercio, coms))] <- med$precio
    hc <- highchart() |> hc_chart(type = "column") |> hc_xAxis(categories = temas$tema) |>
      hc_yAxis(title = list(text = "Precio mediano (COP)")) |> hc_tooltip(shared = TRUE)
    for (j in seq_along(coms)) hc <- hc_add_series(hc, name = nombre_comercio(coms[j]), data = mat[, j],
                                                  color = unname(COLORES[coms[j]]))
    hc
  })

  output$t_temas <- renderDT({
    d <- temas_datos()$comp; sin_datos(d, "Ningún tema tiene anuncios con los filtros elegidos.")
    p <- temas_datos()$precios
    coms <- sort(unique(d$comercio))
    temas <- unique(d[, c("tema_id", "tema")]); temas <- temas[order(temas$tema_id), ]
    fila <- lapply(temas$tema_id, function(t) {
      dt <- d[d$tema_id == t, , drop = FALSE]; tot <- sum(dt$anuncios)
      pct <- vapply(coms, function(cm) {
        n <- sum(dt$anuncios[dt$comercio == cm])
        if (n == 0) "" else sprintf("%s %s %%", nombre_comercio(cm), num(100 * n / tot, 0))
      }, "")
      pt <- p[p$tema_id == t, , drop = FALSE]
      med <- vapply(coms, function(cm) {
        x <- pt$precio[pt$comercio == cm]
        if (!length(x)) "" else sprintf("%s %s", nombre_comercio(cm), cop(stats::median(x)))
      }, "")
      data.frame(Tema = temas$tema[temas$tema_id == t], Anuncios = tot,
                 `Composición por comercio` = paste(pct[nzchar(pct)], collapse = " · "),
                 `Precio mediano del anuncio por comercio` = paste(med[nzchar(med)], collapse = " · "),
                 check.names = FALSE, stringsAsFactors = FALSE)
    })
    datatable(do.call(rbind, fila), rownames = FALSE,
              options = list(language = dt_es, pageLength = 15, scrollX = TRUE))
  }, server = FALSE)

  output$t_cruce <- renderDT({
    d <- seguro(temas_cruce_db(con)); sin_datos(d, "Todavía no hay cruce de temas. Ejecute reconstruir_objetos.R.")
    d <- data.frame(`Tema` = d$tema, `Comercio` = nombre_comercio(d$comercio),
                    `Subcategoría del comercio` = d$categoria_comercio, `Anuncios` = d$n, check.names = FALSE)
    datatable(d, rownames = FALSE, filter = "top",
              options = list(language = dt_es, pageLength = 15, scrollX = TRUE))
  }, server = FALSE)

  # ---- Actualización (en segundo plano, reutiliza scraper.R) ----
  tarea <- ExtendedTask$new(function(modo, ejecucion) {
    future_promise({
      source("db.R", local = TRUE)
      source("validacion.R", local = TRUE)
      source("scraper.R", local = TRUE)
      res <- ejecutar_scraping(modo = modo, ejecucion_id = if (is.na(ejecucion)) NULL else ejecucion)
      # Taller 4: reconstruye índices, emparejamientos y temas con los anuncios nuevos
      attr(res, "reconstruccion") <- tryCatch({ source("reconstruir_objetos.R", local = new.env()); "ok" },
                                              error = function(e) conditionMessage(e))
      res
    }, globals = list(modo = modo, ejecucion = ejecucion), seed = TRUE)
  }) |> bind_task_button("actualizar")

  observeEvent(input$actualizar, {
    ej <- if (input$modo == "offline") input$ej_raw else NA_character_
    if (input$modo == "offline" && (is.null(ej) || !nzchar(ej))) {
      showNotification("No hay copias crudas en raw/ para reprocesar.", type = "error"); return()
    }
    tarea$invoke(input$modo, ej)
  })

  observeEvent(tarea$status(), {
    if (tarea$status() == "success") {
      version_datos(isolate(version_datos()) + 1)      # refresca indicadores, gráficos y tablas (invalida la caché)
      rec_obj <- attr(tarea$result(), "reconstruccion")
      if (identical(rec_obj, "ok")) {
        BUSQUEDA <<- cargar_busqueda()   # índices nuevos
      } else {
        showNotification(paste("Los precios se guardaron, pero los índices del buscador no se reconstruyeron:", rec_obj),
                         type = "warning", duration = NULL)
      }
      showNotification("Actualización terminada. Los indicadores, gráficos y tablas ya usan los datos nuevos.",
                       type = "message", duration = 8)
    } else if (tarea$status() == "error") {
      showNotification("La actualización no pudo completarse. Vea el detalle en la pestaña Actualizar precios.",
                       type = "error", duration = 8)
    }
  })

  output$resultado_act <- renderUI({
    st <- tarea$status()
    if (st == "initial") return(p(class = "text-muted", "Aún no se ha ejecutado una actualización en esta sesión."))
    if (st == "running") return(p("Actualizando precios en segundo plano..."))
    if (st == "error") {
      msg <- tryCatch({ tarea$result(); "" }, error = function(e) conditionMessage(e))
      return(div(class = "alert alert-danger", "La actualización falló: ", msg))
    }
    r <- tarea$result()
    fallidos <- r$comercio[r$estado == "fallida"]
    aviso <- if (length(fallidos) == nrow(r) && r$modo[1] == "online") {
      div(class = "alert alert-danger",
          strong("No fue posible consultar ningún comercio. "),
          "Es probable que el servidor no tenga acceso a los sitios (los comercios suelen bloquear las plataformas de ",
          "alojamiento). Use el modo ", strong("Sin conexión"), " para reprocesar las copias crudas de raw/.")
    } else if (length(fallidos)) {
      div(class = "alert alert-warning", "Algunos comercios fallaron: ", paste(nombre_comercio(fallidos), collapse = ", "),
          ". Los demás se guardaron normalmente. El motivo aparece en la tabla.")
    } else div(class = "alert alert-success", "Actualización terminada sin fallas.")
    tagList(p(sprintf("Ejecución %s (%s). Productos nuevos, cambios y no observados se cuentan frente a la ejecución válida anterior de cada comercio.",
                      r$ejecucion[1], if (r$modo[1] == "online") "en línea" else "sin conexión: reprocesa raw/")),
            aviso)
  })

  output$t_resultado_act <- renderDT({
    req(tarea$status() == "success")
    r <- tarea$result()
    res <- resumen_ejecucion(con, r$ejecucion[1])
    res <- merge(r[, c("comercio", "recolectados", "insertados")], res[, setdiff(names(res), "recolectados")],
                 by = "comercio", all.x = TRUE)
    tb <- data.frame(Comercio = nombre_comercio(res$comercio), Estado = res$estado,
                     `Productos recolectados` = res$recolectados, `Observaciones nuevas` = res$insertados,
                     `Productos nuevos` = res$productos_nuevos, `Cambios de precio` = res$cambios_precio,
                     `No observados` = res$no_observados, Rechazados = res$rechazados,
                     Motivo = ifelse(nchar(res$motivo) > 160, paste0(substr(res$motivo, 1, 157), "..."), res$motivo),
                     check.names = FALSE)
    tabla_dt(tb, dom = "t", autoWidth = TRUE, columnDefs = list(list(width = "320px", targets = 8)))
  })

  # ---- Ejecuciones y calidad ----
  output$t_ejecuciones <- renderDT({ version_datos(); d <- seguro(estado_ejecuciones(con)); sin_datos(d)
    d$comercio <- nombre_comercio(d$comercio); tabla_dt(d) })
  output$t_controles <- renderDT({ version_datos(); d <- seguro(tabla_controles(con)); sin_datos(d)
    d$comercio <- nombre_comercio(d$comercio); tabla_dt(d) })
  output$t_rechazos <- renderDT({ version_datos(); d <- seguro(resumen_rechazos(con))
    sin_datos(d, "Ninguna observación ha sido rechazada por las reglas de validación."); tabla_dt(d) })
  output$t_correcciones <- renderDT({ version_datos(); d <- seguro(tabla_correcciones(con)); sin_datos(d)
    tabla_dt(d, pageLength = 20) })
}

shinyApp(ui, server)
