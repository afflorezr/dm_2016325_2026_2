# app.R · Comparador de precios de perfumes
# Interfaz y servidor. Las consultas están en db.R. El botón de actualizar
# corre ejecutar_recoleccion() de scraper.R en segundo plano.
# Taller 4: buscador, equivalentes entre comercios y temas. Todo el
# procesamiento de texto está en texto.R; los objetos precalculados (índice,
# modelos) los crea reconstruir.R en objetos/ y aquí solo se leen.
#
# Para correrla: abrir este archivo en RStudio y presionar "Run App", o
#   shiny::runApp()

library(shiny)
library(bslib)
library(highcharter)
library(DT)
library(promises)
library(future)

source("db.R", encoding = "UTF-8")
source("texto.R", encoding = "UTF-8")

plan(multisession)   # la actualización corre en otra sesión de R

con <- abrir_conexion()
onStop(function() dbDisconnect(con))

# Mismo color para cada comercio en toda la aplicación. Cada gráfico toma el
# color por el nombre del comercio, nunca por el orden de las series.
COLORES <- COLORES_COMERCIO   # definido en db.R

# Separador de miles en los gráficos
options(highcharter.lang = list(thousandsSep = ".", decimalPoint = ","))

cop <- function(x) ifelse(is.na(x), "-", paste0("$", format(round(x), big.mark = ".", decimal.mark = ",", trim = TRUE)))
# Tabla HTML simple (para tablas pequeñas dentro de renderUI)
tabla_html <- function(x) {
  HTML(print(xtable::xtable(x), type = "html", include.rownames = FALSE, print.results = FALSE,
             sanitize.text.function = identity, html.table.attributes = 'class="table table-sm"',
             format.args = list(big.mark = ".", decimal.mark = ",")))
}
fecha_texto <- function(f) format(as.Date(f), "%d/%m/%Y")

# Textos de las tablas DT en español
DT_ES <- list(search = "Buscar:", lengthMenu = "Mostrar _MENU_ filas", info = "_START_ a _END_ de _TOTAL_",
              infoEmpty = "Sin filas", infoFiltered = "(de _MAX_ en total)", zeroRecords = "Ninguna fila cumple",
              thousands = ".", paginate = list(previous = "Anterior", `next` = "Siguiente"))

ejecuciones <- lista_ejecuciones(con)
opciones_ejecucion <- setNames(ejecuciones$id_ejecucion, fecha_texto(ejecuciones$fecha))
rango <- rango_precios(con)
comparables <- lista_comparables(con)
opciones_comparables <- setNames(comparables$producto_id, comparables$presentacion)

# Taller 4: objetos precalculados. No se reconstruyen en cada búsqueda.
cargar_objetos_texto <- function() {
  list(indice = readRDS(file.path("objetos", "indice_busqueda.rds")),
       atributos = atributos_anuncios(con),
       temas = lista_temas(con),
       canasta = lista_canasta(con))
}
objetos_inicio <- cargar_objetos_texto()
opciones_temas <- function(temas) c("Todos" = "Todos", setNames(as.character(temas$tema_id), temas$nombre))
# Canasta: comparables del catálogo y grupos validados del emparejamiento
opciones_canasta <- function(l) split(setNames(l$producto_id, l$presentacion), l$origen)
# Comparar abre en una presentación que tenga precios en la última ejecución
con_datos <- ahorro_por_presentacion(con, ejecuciones$id_ejecucion[1])$presentacion
comparable_inicial <- opciones_comparables[names(opciones_comparables) %in% con_datos][1]

# ---- Interfaz ----
filtros <- sidebar(
  width = 280,
  selectInput("ejecucion", "Ejecución (fecha de los datos)", choices = opciones_ejecucion),
  checkboxGroupInput("comercios", "Comercio", choices = names(COLORES), selected = names(COLORES)),
  selectInput("subcategoria", "Subcategoría", choices = c("Todas", lista_subcategorias(con), "Sin clasificar")),
  selectizeInput("marca", "Marca", choices = c("Todas", lista_marcas(con))),
  sliderInput("precio", "Precio (COP)", min = 0, max = ceiling(rango$maximo / 1e5) * 1e5,
              value = c(0, ceiling(rango$maximo / 1e5) * 1e5), step = 10000, pre = "$", sep = "."),
  checkboxInput("solo_promo", "Solo promociones", FALSE),
  checkboxInput("solo_comparables", "Solo comparables", FALSE),
  selectInput("tema", "Tema (agrupación por texto)", choices = opciones_temas(objetos_inicio$temas)),
  textInput("busqueda", "Filtrar por nombre o marca", placeholder = "Ej.: Versace Eros"),
  helpText("Letras, números y espacios; máximo 60 caracteres. Para buscar con sus propias palabras use la pestaña Buscar.")
)

ui <- page_navbar(
  title = "Comparador de precios de perfumes",
  theme = bs_theme(version = 5, bootswatch = "zephyr"),
  sidebar = filtros,
  fillable = FALSE,   # la página se desplaza; los gráficos conservan su altura

  nav_panel("Resumen",
    textOutput("fecha_datos"),
    layout_columns(
      col_widths = c(4, 4, 4), fill = FALSE,
      value_box("Productos en la categoría", textOutput("v_productos"), textOutput("v_productos_detalle")),
      value_box("Última ejecución", textOutput("v_ultima"), textOutput("v_ultima_estado")),
      value_box("Productos en promoción", textOutput("v_promo"), "porcentaje de la ejecución elegida"),
      value_box("Precio mediano", textOutput("v_mediana"), textOutput("v_mediana_detalle")),
      value_box("Ahorro máximo entre comercios", textOutput("v_ahorro"), textOutput("v_ahorro_detalle")),
      value_box("Cambios de precio", textOutput("v_cambios"), "frente a la ejecución anterior")
    ),
    layout_columns(
      card(min_height = 460, card_header("Distribución de precios por comercio (COP)"), highchartOutput("g_distribucion", height = "400px")),
      card(min_height = 460, card_header("¿Qué comercio tiene el menor precio más veces?"), highchartOutput("g_mas_barato", height = "400px"))
    )
  ),

  nav_panel("Buscar",
    p("Escriba lo que busca con sus propias palabras. Los resultados respetan los filtros del panel lateral",
      "y muestran el precio de la ejecución elegida."),
    layout_columns(
      col_widths = c(6, 3, 3), fill = FALSE,
      textInput("consulta", "¿Qué perfume busca?", placeholder = "Ej.: versace eros parfum 100 ml", width = "100%"),
      radioButtons("estrategia", "Estrategia",
                   choices = c("TF-IDF + coseno" = "tfidf", "BM25" = "bm25", "Las dos, lado a lado" = "ambas")),
      selectInput("n_resultados", "Resultados", choices = c(5, 10, 20), selected = 10)
    ),
    div(actionButton("buscar", "Buscar", class = "btn-primary"), style = "margin-bottom: 1rem;"),
    uiOutput("consulta_corregida"),
    uiOutput("resultados_busqueda"),
    card(card_header("Equivalentes en otros comercios del resultado elegido"),
         p("Haga clic en una fila de los resultados para ver el mismo producto en los otros comercios."),
         uiOutput("equivalentes_busqueda"))
  ),

  nav_panel("Comparar",
    selectInput("producto", "Presentación comparable", choices = opciones_comparables,
                  selected = comparable_inicial, width = "400px"),
    layout_columns(
      card(min_height = 460, card_header("Evolución del precio (COP)"), highchartOutput("g_evolucion", height = "400px")),
      card(min_height = 460, card_header("Diferencia de precio entre comercios"), DTOutput("t_ahorro"))
    ),
    card(min_height = 760, card_header("Precio por mL de las presentaciones comparables (COP por mL)"),
         p("Cada fila es una presentación y cada punto el precio por mL en un comercio. Más a la izquierda es más barato."),
         highchartOutput("g_precio_ml", height = "650px"))
  ),

  nav_panel("Cambios de precio",
    layout_columns(
      col_widths = c(4, 4, 4),
      selectInput("ejec_a", "Ejecución anterior", choices = opciones_ejecucion,
                  selected = opciones_ejecucion[min(2, length(opciones_ejecucion))]),
      selectInput("ejec_b", "Ejecución reciente", choices = opciones_ejecucion,
                  selected = opciones_ejecucion[1]),
      sliderInput("umbral", "Resaltar variaciones mayores a (%)", min = 5, max = 100, value = 20, step = 5)
    ),
    p("Se aplican los filtros del panel lateral. Las filas en amarillo superan el umbral."),
    textOutput("resumen_cambios"),
    card(DTOutput("t_cambios", fill = FALSE))
  ),

  nav_panel("Canasta",
    p("Elija presentaciones comparables y la cantidad de cada una. Se usan los precios de la ejecución elegida en el panel lateral."),
    p("Además de las comparables del catálogo, se pueden agregar los productos que el emparejamiento automático",
      "encontró en los tres comercios con todos sus pares validados."),
    selectizeInput("canasta", "Presentaciones", choices = opciones_canasta(objetos_inicio$canasta), multiple = TRUE, width = "600px"),
    uiOutput("cantidades"),
    layout_columns(
      col_widths = c(6, 6),
      card(card_header("Costo de la canasta por comercio"), tableOutput("t_canasta")),
      card(card_header("Comprando cada producto donde es más barato"), uiOutput("canasta_minimo"))
    ),
    p(em("El resultado no incluye costos de envío, compras mínimas ni las condiciones de las promociones."))
  ),

  nav_panel("Productos",
    downloadButton("descargar", "Descargar CSV"),
    card(DTOutput("t_productos", fill = FALSE)),
    card(card_header("Equivalentes en otros comercios del producto elegido"),
         p("Haga clic en una fila de la tabla para ver el mismo producto en los otros comercios."),
         uiOutput("equivalentes_productos"))
  ),

  nav_panel("Temas",
    p("Grupos de anuncios con texto parecido, encontrados sin usar las categorías de los sitios",
      "(LSA sobre TF-IDF de los nombres y K-means). Se aplican la ejecución y los comercios del panel lateral;",
      "el tema también se puede usar como filtro en el panel."),
    layout_columns(
      card(min_height = 520, card_header("Anuncios de cada tema, por comercio"), highchartOutput("g_temas_composicion", height = "460px")),
      card(min_height = 520, card_header("Precio típico de cada tema (mediana del precio por mL, COP)"), highchartOutput("g_temas_precio", height = "460px"))
    ),
    card(card_header("Temas y sus términos más representativos"), DTOutput("t_temas"))
  ),

  nav_panel("Actualizar",
    radioButtons("modo", "Modo", choices = c("En línea" = "en_linea", "Sin conexión" = "sin_conexion"),
                 inline = TRUE),
    input_task_button("actualizar", "Actualizar precios", label_busy = "Actualizando..."),
    br(),
    uiOutput("mensaje_actualizacion"),
    tableOutput("t_resumen_actualizacion")
  )
)

# ---- Servidor ----
server <- function(input, output, session) {

  # sube en 1 al terminar una actualización, para invalidar la caché
  version <- reactiveVal(0)

  # filtros en una lista, como los espera db.R
  f <- reactive({
    req(input$ejecucion)
    list(ejecucion = input$ejecucion, comercios = input$comercios,
         subcategoria = input$subcategoria, marca = input$marca,
         precio_min = input$precio[1], precio_max = input$precio[2],
         solo_promo = input$solo_promo, solo_comparables = input$solo_comparables,
         busqueda = input$busqueda, tema = input$tema)
  })

  # Taller 4: objetos de texto (se recargan después de una actualización)
  objetos <- reactiveVal(objetos_inicio)

  productos <- reactive({
    precios_filtrados(con, f())
  }) |> bindCache(f(), version())

  observeEvent(input$busqueda, {
    if (nzchar(input$busqueda) && limpiar_busqueda(input$busqueda) == "") {
      showNotification("La búsqueda solo admite letras, números y espacios (máximo 60 caracteres).",
                       type = "warning")
    }
  })

  # ---- Resumen ---------------------------------------------------------------
  fecha_ejecucion <- reactive({
    e <- lista_ejecuciones(con)
    e[e$id_ejecucion == input$ejecucion, ]
  }) |> bindCache(input$ejecucion, version())

  output$fecha_datos <- renderText({
    paste("Datos de la ejecución del", fecha_texto(fecha_ejecucion()$fecha),
          "· Precios en pesos colombianos (COP) · La categoría es perfumes")
  })

  conteo <- reactive(productos_por_comercio(con, input$ejecucion)) |> bindCache(input$ejecucion, version())
  output$v_productos <- renderText(format(sum(conteo()$productos), big.mark = ".", decimal.mark = ","))
  output$v_productos_detalle <- renderText(
    paste0(conteo()$comercio, ": ", format(conteo()$productos, big.mark = ".", decimal.mark = ",", trim = TRUE), collapse = " · "))

  output$v_ultima <- renderText({
    version()
    fecha_texto(lista_ejecuciones(con)$fecha[1])
  })
  output$v_ultima_estado <- renderText({
    version()
    e <- estado_ejecucion(con, ultima_ejecucion(con))
    paste0(e$comercio, ": ", e$estado, collapse = " · ")
  })

  output$v_promo <- renderText(paste0(format(proporcion_promocion(con, input$ejecucion), decimal.mark = ","), " %")) |>
    bindCache(input$ejecucion, version())

  medianas <- reactive(mediana_por_subcategoria(con, input$ejecucion)) |> bindCache(input$ejecucion, version())
  output$v_mediana <- renderText({
    m <- medianas()
    if (input$subcategoria %in% m$subcategoria) cop(m$mediana[m$subcategoria == input$subcategoria])
    else cop(median(productos()$precio))
  })
  output$v_mediana_detalle <- renderText({
    paste0(sub("Perfume ", "", medianas()$subcategoria), ": ", cop(medianas()$mediana), collapse = " · ")
  })

  ahorro <- reactive(ahorro_por_presentacion(con, input$ejecucion)) |> bindCache(input$ejecucion, version())
  output$v_ahorro <- renderText(cop(ahorro()$ahorro[1]))
  output$v_ahorro_detalle <- renderText(paste("en", ahorro()$presentacion[1]))

  output$v_cambios <- renderText(numero_cambios(con, input$ejecucion)) |> bindCache(input$ejecucion, version())

  output$g_distribucion <- renderHighchart({
    d <- productos()
    shiny::validate(need(nrow(d) > 0, "Ningún producto cumple los filtros elegidos."))
    cajas <- data_to_boxplot(d, precio, comercio, add_outliers = FALSE, name = "Precio")
    # Retroalimentación del Taller 2: el color de cada caja se toma del nombre
    # del comercio, no del orden en que quedan las cajas.
    cajas$data[[1]] <- lapply(cajas$data[[1]], function(caja) {
      caja$color <- unname(COLORES[caja$name])
      caja$fillColor <- paste0(unname(COLORES[caja$name]), "33")
      caja
    })
    highchart() |>
      hc_xAxis(type = "category") |>
      hc_add_series_list(cajas) |>
      hc_yAxis(title = list(text = "Precio (COP)")) |>
      hc_tooltip(valuePrefix = "$") |>
      hc_legend(enabled = FALSE)
  })

  output$g_mas_barato <- renderHighchart({
    d <- veces_mas_barato(con, input$ejecucion)
    shiny::validate(need(nrow(d) > 0, "No hay presentaciones comparables en esta ejecución."))
    d$color <- COLORES[d$comercio]
    hchart(d, "column", hcaes(x = comercio, y = veces, color = color), name = "Presentaciones") |>
      hc_yAxis(title = list(text = "Presentaciones donde es el más barato")) |>
      hc_xAxis(title = list(text = NULL))
  }) |> bindCache(input$ejecucion, version())

  # ---- Comparar --------------------------------------------------------------
  # Las fechas van como categorías porque hay pocas ejecuciones. Si un comercio
  # no tuvo la presentación en una fecha, el punto queda vacío.
  output$g_evolucion <- renderHighchart({
    req(input$producto)
    d <- evolucion_precio(con, input$producto)
    shiny::validate(need(nrow(d) > 0, "No hay precios para esta presentación."))
    fechas <- sort(unique(d$fecha))
    g <- highchart() |>
      hc_xAxis(categories = as.list(fecha_texto(fechas)), title = list(text = "Fecha de la ejecución")) |>
      hc_yAxis(title = list(text = "Precio (COP)"), labels = list(format = "${value:,.0f}")) |>
      hc_tooltip(shared = TRUE, valuePrefix = "$", valueDecimals = 0)
    for (comercio in intersect(names(COLORES), d$comercio)) {
      x <- d[d$comercio == comercio, ]
      g <- g |> hc_add_series(name = comercio, type = "line", color = unname(COLORES[comercio]),
                              data = x$precio[match(fechas, x$fecha)], marker = list(radius = 6))
    }
    g
  }) |> bindCache(input$producto, version())

  output$t_ahorro <- renderDT({
    d <- ahorro()
    shiny::validate(need(nrow(d) > 0, "No hay presentaciones comparables en esta ejecución."))
    d <- d[, c("presentacion", "precio_min", "precio_max", "ahorro")]
    datatable(d, rownames = FALSE, options = list(pageLength = 8, dom = "tp", language = DT_ES),
              colnames = c("Presentación", "Precio más bajo", "Precio más alto", "Diferencia (COP)")) |>
      formatCurrency(2:4, currency = "$", mark = ".", dec.mark = ",", digits = 0)
  })

  # una fila por presentación, un punto por comercio, de menor a mayor precio por mL
  output$g_precio_ml <- renderHighchart({
    d <- precio_por_ml(con, input$ejecucion)
    d <- d[d$comercio %in% input$comercios, ]
    shiny::validate(need(nrow(d) > 0, "No hay presentaciones comparables para los comercios elegidos."))
    minimo <- tapply(d$precio_por_ml, d$presentacion, min)
    orden <- names(sort(minimo))
    g <- highchart() |>
      hc_chart(type = "scatter", inverted = TRUE) |>
      hc_xAxis(categories = orden, title = list(text = NULL), gridLineWidth = 1) |>
      hc_yAxis(title = list(text = "COP por mL"), labels = list(format = "${value:,.0f}")) |>
      hc_tooltip(pointFormat = "{series.name}: <b>${point.y:,.0f} por mL</b>")
    for (comercio in intersect(names(COLORES), d$comercio)) {
      x <- d[d$comercio == comercio, ]
      puntos <- data.frame(x = match(x$presentacion, orden) - 1, y = x$precio_por_ml)
      g <- g |> hc_add_series(name = comercio, color = unname(COLORES[comercio]),
                              data = list_parse2(puntos), marker = list(radius = 6, symbol = "circle"))
    }
    g
  })

  # ---- Cambios de precio -----------------------------------------------------
  cambios <- reactive({
    shiny::validate(need(input$ejec_a != input$ejec_b, "Elija dos ejecuciones distintas."))
    a <- min(input$ejec_a, input$ejec_b)
    b <- max(input$ejec_a, input$ejec_b)
    comparar_ejecuciones(con, a, b, input$umbral, f())
  }) |> bindCache(input$ejec_a, input$ejec_b, input$umbral, f(), version())

  output$resumen_cambios <- renderText({
    t <- table(factor(cambios()$situacion, levels = c("Subió", "Bajó", "Nuevo", "Dejó de observarse")))
    paste0(names(t), ": ", t, collapse = " · ")
  })

  output$t_cambios <- renderDT({
    d <- cambios()
    shiny::validate(need(nrow(d) > 0, "No hay cambios entre estas ejecuciones con los filtros elegidos."))
    d$grande <- as.integer(d$grande)
    datatable(d[, c("comercio", "nombre", "situacion", "precio_a", "precio_b", "cambio_cop", "cambio_pct", "grande")],
              rownames = FALSE, filter = "top",
              colnames = c("Comercio", "Producto", "Situación", "Precio antes", "Precio después",
                           "Cambio (COP)", "Cambio (%)", "grande"),
              options = list(pageLength = 15, language = DT_ES, columnDefs = list(list(visible = FALSE, targets = 7)))) |>
      formatCurrency(4:6, currency = "$", mark = ".", dec.mark = ",", digits = 0) |>
      formatCurrency("cambio_pct", currency = " %", before = FALSE, mark = ".", dec.mark = ",", digits = 1) |>
      formatStyle("grande", target = "row", backgroundColor = styleEqual(1, "#ffe08a"))
  })

  # ---- Canasta ---------------------------------------------------------------
  output$cantidades <- renderUI({
    req(input$canasta)
    todas <- unlist(unname(opciones_canasta(objetos()$canasta)))
    nombres <- names(todas)[match(input$canasta, todas)]
    campos <- lapply(seq_along(input$canasta), function(i) {
      id <- paste0("cant_", input$canasta[i])
      previa <- isolate(input[[id]])   # conserva la cantidad si ya se había escrito
      numericInput(id, nombres[i], value = if (is.null(previa)) 1 else previa, min = 1, max = 20)
    })
    do.call(layout_columns, c(list(col_widths = 3), campos))
  })

  canasta <- reactive({
    req(input$canasta)
    cantidades <- sapply(input$canasta, function(p) {
      x <- input[[paste0("cant_", p)]]
      if (is.null(x) || is.na(x) || x < 1) 1 else round(x)
    })
    names(cantidades) <- input$canasta
    precios <- precios_canasta(con, input$ejecucion, input$canasta)
    todas <- unlist(unname(opciones_canasta(objetos()$canasta)))
    nombres <- names(todas)[match(input$canasta, todas)]
    calcular_canasta(precios, cantidades, nombres)
  })

  output$t_canasta <- renderTable({
    d <- canasta()$por_comercio
    data.frame(Comercio = d$comercio,
               Total = ifelse(is.na(d$total), "No se puede calcular", cop(d$total)),
               `Productos que faltan` = d$faltan, check.names = FALSE)
  })

  output$canasta_minimo <- renderUI({
    r <- canasta()
    if (is.na(r$minimo)) return(p("Alguna presentación no tiene precio en esta ejecución."))
    tagList(
      h4(cop(r$minimo)),
      if (is.na(r$ahorro)) p("Ningún comercio tiene todos los productos, así que no hay con qué comparar.")
      else p("Ahorro frente a comprar todo en el comercio completo más barato:", strong(cop(r$ahorro)))
    )
  })

  # ---- Productos -------------------------------------------------------------
  output$t_productos <- renderDT({
    d <- productos()
    shiny::validate(need(nrow(d) > 0, "Ningún producto cumple los filtros elegidos."))
    d$enlace <- paste0('<a href="', d$url_producto, '" target="_blank">ver</a>')
    d$promocion <- ifelse(d$promocion == 1, "Sí", "No")
    d$presentacion <- ifelse(is.na(d$contenido_total), "", paste(d$contenido_total, d$unidad_norm))
    d <- d[, c("comercio", "nombre", "marca", "presentacion", "precio", "precio_por_ml",
               "promocion", "disponibilidad", "fecha_hora_consulta", "enlace")]
    datatable(d, rownames = FALSE, escape = -10,   # solo la columna del enlace lleva HTML
              selection = "single",
              colnames = c("Comercio", "Producto", "Marca", "Presentación", "Precio (COP)",
                           "Precio por mL (COP)", "Promoción", "Disponibilidad", "Consulta", "Anuncio"),
              options = list(pageLength = 15, language = DT_ES)) |>
      formatCurrency(5:6, currency = "$", mark = ".", dec.mark = ",", digits = 0)
  })

  output$descargar <- downloadHandler(
    filename = function() paste0("perfumes_", input$ejecucion, ".csv"),
    content = function(file) {
      writeBin(as.raw(c(0xEF, 0xBB, 0xBF)), file)   # marca UTF-8 para que Excel lea bien las tildes
      suppressWarnings(write.table(productos(), file, sep = ",", row.names = FALSE, qmethod = "double",
                                   append = TRUE, fileEncoding = "UTF-8"))
    }
  )

  # ---- Buscar (Taller 4) ---------------------------------------------------
  # La consulta se procesa como los documentos (texto.R) y se compara con el
  # índice precalculado. Solo se puntúan los anuncios que dejan pasar los
  # filtros del panel lateral.
  consulta_actual <- reactiveVal(NULL)
  observeEvent(input$buscar, consulta_actual(list(texto = input$consulta, corregir = TRUE)))
  observeEvent(input$buscar_original, consulta_actual(list(texto = consulta_actual()$texto, corregir = FALSE)))

  busqueda <- reactive({
    q <- consulta_actual()
    req(q)
    texto <- trimws(q$texto)
    if (!nzchar(texto) || !nzchar(normalizar_texto(texto))) return(list(estado = "vacia"))
    if (nchar(texto) > 100) return(list(estado = "larga"))
    idx <- objetos()$indice
    filtrados <- productos()
    inicio <- Sys.time()
    cc <- if (q$corregir) corregir_consulta(texto, idx$vocabulario_corrector, idx$marcas, idx$alias_marcas)
          else list(original = texto, corregida = texto, cambios = character())
    candidatos <- idx$anuncio_id %in% filtrados$anuncio_id
    estrategias <- if (input$estrategia == "ambas") c("tfidf", "bm25") else input$estrategia
    res <- lapply(setNames(estrategias, estrategias), function(e)
      buscar(idx, cc$corregida, e, k = as.integer(input$n_resultados), candidatos = candidatos))
    list(estado = "ok", q = q, cc = cc, res = res, filtrados = filtrados,
         ms = as.numeric(difftime(Sys.time(), inicio, units = "secs")) * 1000,
         sin_candidatos = !any(candidatos))
  })

  output$consulta_corregida <- renderUI({
    b <- busqueda()
    if (b$estado != "ok") return(NULL)
    tiempo <- span(class = "text-muted", sprintf(" · Tiempo de respuesta: %.0f ms", b$ms))
    if (length(b$cc$cambios) > 0) {
      p("Se buscó: ", strong(b$cc$corregida), " · ",
        actionLink("buscar_original", paste0("Buscar en cambio «", b$cc$original, "»")), tiempo)
    } else if (!b$q$corregir) {
      p("Se buscó el texto original, sin corrección: ", strong(b$cc$original), tiempo)
    } else {
      p("Se buscó: ", strong(b$cc$corregida), tiempo)
    }
  })

  # Resultados con precio, presentación extraída y precio por unidad. Entre
  # los relevantes se marca el de menor precio por unidad (por unidad, sin
  # mezclar mL con g).
  tabla_resultados <- function(r, filtrados) {
    at <- objetos()$atributos
    pr <- filtrados[match(r$anuncio_id, filtrados$anuncio_id), ]
    a <- at[match(r$anuncio_id, at$anuncio_id), ]
    d <- data.frame(anuncio_id = r$anuncio_id, posicion = r$posicion, puntaje = round(r$puntaje, 3),
                    relevante = r$relevante, comercio = pr$comercio, nombre = pr$nombre,
                    marca = ifelse(is.na(a$marca), "", tools::toTitleCase(a$marca)),
                    presentacion = describir_presentacion(transform(a, marca = NA, linea = NA)),
                    precio = pr$precio, fecha = fecha_texto(substr(pr$fecha_hora_consulta, 1, 10)),
                    precio_unidad = pr$precio / a$contenido_total, unidad = a$unidad,
                    url = pr$url_producto)
    d$mejor <- marcar_mas_barato(d$precio, a$contenido_total, d$unidad, d$relevante)
    d
  }

  tablas_busqueda <- reactive({
    b <- busqueda()
    if (b$estado != "ok") return(list())
    lapply(b$res, tabla_resultados, filtrados = b$filtrados)
  })

  nombre_estrategia <- c(tfidf = "TF-IDF + coseno", bm25 = "BM25")

  output$resultados_busqueda <- renderUI({
    b <- busqueda()
    if (b$estado == "vacia") return(div(class = "alert alert-warning", "Escriba qué perfume busca, por ejemplo «versace eros 100 ml»."))
    if (b$estado == "larga") return(div(class = "alert alert-warning", "La consulta es demasiado larga (máximo 100 caracteres)."))
    if (b$sin_candidatos) return(div(class = "alert alert-warning", "Ningún anuncio cumple los filtros del panel lateral. Quite algún filtro y busque de nuevo."))
    tablas <- tablas_busqueda()
    if (!any(vapply(tablas, function(d) any(d$relevante), logical(1)))) {
      return(div(class = "alert alert-warning",
                 paste0("Ningún anuncio es relevante para «", b$cc$original, "»: ninguno contiene al menos la mitad ",
                        "de lo que se buscó. Puede que el producto no sea un perfume o no se venda en estos comercios.")))
    }
    columnas <- lapply(names(tablas), function(e) div(h5(nombre_estrategia[[e]]), DTOutput(paste0("t_busqueda_", e))))
    tagList(
      p(class = "text-muted", "★ menor precio por mL entre los resultados relevantes. En gris, resultados poco relevantes",
        "(contienen menos de la mitad de lo que se buscó)."),
      if (length(columnas) == 2) layout_columns(col_widths = c(6, 6), columnas[[1]], columnas[[2]]) else columnas[[1]]
    )
  })

  dibujar_resultados <- function(d) {
    unidad_txt <- ifelse(is.na(d$unidad), "", paste0(" / ", ifelse(d$unidad == "ml", "mL", d$unidad)))
    x <- data.frame(
      `#` = d$posicion, Puntaje = d$puntaje, Comercio = d$comercio, Anuncio = d$nombre,
      Marca = d$marca, `Presentación` = d$presentacion,
      Precio = paste0(cop(d$precio), "<br><small>", d$fecha, "</small>"),
      `Precio por unidad` = ifelse(is.na(d$precio_unidad), "-",
                                   paste0(cop(d$precio_unidad), unidad_txt, ifelse(d$mejor, " ★", ""))),
      Enlace = paste0('<a href="', d$url, '" target="_blank">ver</a>'),
      relevante = as.integer(d$relevante), mejor = as.integer(d$mejor),
      check.names = FALSE)
    datatable(x, rownames = FALSE, escape = c(-7, -9), selection = "single",
              options = list(dom = "t", pageLength = 20, ordering = FALSE, language = DT_ES,
                             columnDefs = list(list(visible = FALSE, targets = c(9, 10))))) |>
      formatRound("Puntaje", digits = 3, mark = ".", dec.mark = ",") |>
      formatStyle("relevante", target = "row", color = styleEqual(0, "#9a9a9a")) |>
      formatStyle("mejor", target = "row", backgroundColor = styleEqual(1, "#e3f4ea"))
  }
  output$t_busqueda_tfidf <- renderDT(dibujar_resultados(tablas_busqueda()$tfidf))
  output$t_busqueda_bm25 <- renderDT(dibujar_resultados(tablas_busqueda()$bm25))

  # ---- Equivalentes (Taller 4) ---------------------------------------------
  elegido_busqueda <- reactiveVal(NULL)
  observeEvent(input$t_busqueda_tfidf_rows_selected,
               elegido_busqueda(tablas_busqueda()$tfidf$anuncio_id[input$t_busqueda_tfidf_rows_selected]))
  observeEvent(input$t_busqueda_bm25_rows_selected,
               elegido_busqueda(tablas_busqueda()$bm25$anuncio_id[input$t_busqueda_bm25_rows_selected]))

  ui_equivalentes <- function(id) {
    if (is.null(id) || length(id) == 0) return(p(class = "text-muted", "Ningún anuncio elegido."))
    eq <- equivalentes(con, id, input$ejecucion)
    propio <- objetos()$atributos[objetos()$atributos$anuncio_id == id, ]
    titulo <- p(strong("Anuncio elegido: "), describir_presentacion(propio))
    if (nrow(eq) == 0) return(tagList(titulo, p("El emparejamiento automático no propuso equivalentes de este anuncio en otros comercios.")))
    estado <- c(propuesta = "Propuesta", validada = "Validada", rechazada = "Rechazada")
    fuente <- ifelse(is.na(eq$fuente_estado), "", paste0(" (", eq$fuente_estado, ")"))
    x <- data.frame(Comercio = eq$comercio, Anuncio = htmltools::htmlEscape(eq$nombre),
                    Marca = ifelse(is.na(eq$marca), "", tools::toTitleCase(eq$marca)),
                    Puntaje = round(eq$puntaje, 3),
                    Precio = cop(eq$precio),
                    `Precio por mL` = ifelse(is.na(eq$precio) | is.na(eq$contenido_total), "-", cop(eq$precio / eq$contenido_total)),
                    Estado = paste0(estado[eq$estado], fuente),
                    Enlace = paste0('<a href="', eq$url_producto, '" target="_blank">ver</a>'), check.names = FALSE)
    tagList(titulo, tabla_html(x),
            p(class = "text-muted", "Un precio «-» indica que ese anuncio no se observó en la ejecución elegida."))
  }
  output$equivalentes_busqueda <- renderUI(ui_equivalentes(elegido_busqueda()))
  output$equivalentes_productos <- renderUI({
    i <- input$t_productos_rows_selected
    ui_equivalentes(if (length(i)) productos()$anuncio_id[i] else NULL)
  })

  # ---- Temas (Taller 4) ----------------------------------------------------
  temas_ejecucion <- reactive(resumen_temas(con, input$ejecucion)) |> bindCache(input$ejecucion, version())

  output$g_temas_composicion <- renderHighchart({
    d <- temas_ejecucion()
    d <- d[d$comercio %in% input$comercios, ]
    shiny::validate(need(nrow(d) > 0, "No hay anuncios con tema para los comercios elegidos."))
    orden <- names(sort(tapply(d$anuncios, d$tema, sum), decreasing = TRUE))
    g <- highchart() |>
      hc_chart(type = "bar") |>
      hc_xAxis(categories = orden) |>
      hc_yAxis(title = list(text = "Anuncios")) |>
      hc_plotOptions(series = list(stacking = "normal")) |>
      hc_tooltip(shared = TRUE)
    for (comercio in intersect(names(COLORES), d$comercio)) {
      x <- d[d$comercio == comercio, ]
      g <- g |> hc_add_series(name = comercio, color = unname(COLORES[comercio]),
                              data = x$anuncios[match(orden, x$tema)])
    }
    g
  })

  output$g_temas_precio <- renderHighchart({
    d <- temas_ejecucion()
    d <- d[d$comercio %in% input$comercios, ]
    shiny::validate(need(nrow(d) > 0, "No hay anuncios con tema para los comercios elegidos."))
    orden <- names(sort(tapply(d$anuncios, d$tema, sum), decreasing = TRUE))
    g <- highchart() |>
      hc_chart(type = "bar") |>
      hc_xAxis(categories = orden) |>
      hc_yAxis(title = list(text = "COP por mL (mediana)"),
               labels = list(format = "${value:,.0f}", style = list(textOverflow = "none"))) |>
      hc_tooltip(shared = TRUE, valuePrefix = "$", valueDecimals = 0)
    for (comercio in intersect(names(COLORES), d$comercio)) {
      x <- d[d$comercio == comercio, ]
      g <- g |> hc_add_series(name = comercio, color = unname(COLORES[comercio]),
                              data = round(x$precio_ml_mediano[match(orden, x$tema)]))
    }
    g
  })

  output$t_temas <- renderDT({
    t <- objetos()$temas
    datatable(t[, c("nombre", "terminos", "n_anuncios")], rownames = FALSE,
              colnames = c("Tema", "Términos más representativos", "Anuncios"),
              options = list(dom = "t", pageLength = 20, language = DT_ES)) |>
      formatRound("n_anuncios", digits = 0, mark = ".")
  })

  # ---- Actualizar ------------------------------------------------------------
  # Corre en otra sesión de R para no bloquear la aplicación.
  tarea <- ExtendedTask$new(function(modo, id) {
    future_promise({
      source("scraper.R", encoding = "UTF-8")
      source("procesamiento.R", encoding = "UTF-8")
      resumen <- ejecutar_recoleccion(modo = modo, id_ejecucion = id)
      if (any(resumen$estado != "fallida")) {
        con2 <- conectar_bd()
        procesar_base(con2)
        DBI::dbDisconnect(con2)
        # Taller 4: rehace documentos, atributos, índice, pares y temas
        source("reconstruir.R", encoding = "UTF-8")
        reconstruir_objetos(verboso = FALSE)
      }
      resumen
    }, seed = TRUE)
  }) |> bind_task_button("actualizar")

  # Sin conexión se reprocesa la última ejecución con datos; en línea el
  # scraper crea una ejecución nueva (id = NULL).
  observeEvent(input$actualizar, {
    id <- if (input$modo == "sin_conexion") ultima_ejecucion(con) else NULL
    tarea$invoke(input$modo, id)
  })

  # Al terminar bien se refresca la lista de ejecuciones. Si la tarea dio error
  # o no trajo datos de ningún comercio, la aplicación se queda donde estaba.
  observeEvent(tarea$status(), {
    req(tarea$status() == "success")
    req(any(tarea$result()$estado != "fallida"))
    version(version() + 1)
    objetos(cargar_objetos_texto())
    updateSelectInput(session, "tema", choices = opciones_temas(objetos()$temas))
    updateSelectizeInput(session, "canasta", choices = opciones_canasta(objetos()$canasta))
    e <- lista_ejecuciones(con)
    opciones <- setNames(e$id_ejecucion, fecha_texto(e$fecha))
    updateSelectInput(session, "ejecucion", choices = opciones, selected = opciones[1])
    updateSelectInput(session, "ejec_a", choices = opciones, selected = opciones[min(2, length(opciones))])
    updateSelectInput(session, "ejec_b", choices = opciones, selected = opciones[1])
  })

  output$mensaje_actualizacion <- renderUI({
    estado <- tarea$status()
    if (estado == "initial") return(NULL)
    if (estado == "running") return(div(class = "alert alert-info", "Actualizando..."))
    if (estado == "error") {
      error <- tryCatch(tarea$result(), error = function(e) conditionMessage(e))
      return(div(class = "alert alert-danger", "La actualización no terminó: ", error))
    }
    r <- tarea$result()
    if (all(r$estado == "fallida")) {
      div(class = "alert alert-warning",
          if (input$modo == "en_linea") p("No se pudo consultar ningún comercio. Es común en servidores en la nube,",
            "porque los sitios bloquean esas conexiones. Pruebe el modo sin conexión o ejecute la aplicación en su computador.")
          else p("No se pudo reprocesar ninguna copia de raw/."),
          if (nrow(r) > 0) tags$ul(lapply(paste0(r$comercio, ": ", r$detalle), tags$li)))
    } else {
      nuevas <- sum(r$observaciones_nuevas)
      div(class = "alert alert-success",
          if (nuevas > 0) paste0("Actualización terminada: se agregaron ", format(nuevas, big.mark = "."),
                                 " observaciones. Los indicadores, gráficos y tablas ya las usan.")
          else "Reproceso terminado. Las observaciones de esa ejecución ya estaban en la base, así que no se agregó ninguna.")
    }
  })

  output$t_resumen_actualizacion <- renderTable({
    req(tarea$status() == "success")
    r <- tarea$result()
    req(nrow(r) > 0)
    d <- resumen_actualizacion(con, r$id_ejecucion[1])
    names(d) <- c("Comercio", "Estado", "Recolectados", "Nuevos", "Cambios de precio", "No observados", "Detalle")
    d
  })
}

shinyApp(ui, server)
