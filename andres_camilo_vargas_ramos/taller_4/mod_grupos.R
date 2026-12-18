# =============================================================================
# mod_grupos.R — Pestaña "Temas" (agrupación de la categoría por texto)
# Usa la tabla grupos_texto generada por scripts/05_topicos.R
# =============================================================================

grupos_ui <- function(id) {
  ns <- NS(id)
  nav_panel(
    title = "Temas", icon = icon("layer-group"),
    layout_columns(
      col_widths = c(7, 5),
      card(full_screen = TRUE, card_header("Composición de cada tema por comercio (n.º de anuncios)"),
           card_body(highchartOutput(ns("graf_comp"), height = "380px"))),
      card(full_screen = TRUE, card_header("Precio típico (mediana, COP) por tema y comercio"),
           card_body(highchartOutput(ns("graf_precio"), height = "380px")))
    ),
    card(card_header("Anuncios por tema"),
         card_body(selectizeInput(ns("temas"), "Filtrar por tema:", choices = NULL, multiple = TRUE, width = "100%"),
                   DTOutput(ns("tabla"))))
  )
}

grupos_server <- function(id, version_bd, db_path = DB_PATH_DEFAULT) {
  moduleServer(id, function(input, output, session) {
    datos <- reactive({
      version_bd()
      con <- abrir_conexion(db_path); on.exit(dbDisconnect(con), add = TRUE)
      as_tibble(dbGetQuery(con, "SELECT g.etiqueta, g.comercio, v.nombre_original, v.precio, v.url
                                 FROM grupos_texto g JOIN v_ultimo_precio v ON v.comercio = g.comercio AND v.sku = g.sku"))
    })
    observe({
      updateSelectizeInput(session, "temas", choices = sort(unique(datos()$etiqueta)), server = TRUE)
    })

    output$graf_comp <- renderHighchart({
      d <- datos(); cats <- sort(unique(d$etiqueta))
      hc <- highchart() |> hc_chart(type = "bar") |>
        hc_xAxis(categories = cats) |> hc_yAxis(title = list(text = "Anuncios")) |>
        hc_plotOptions(bar = list(stacking = "normal"))
      for (com in names(COLORES_COMERCIO)) {
        n <- vapply(cats, function(e) sum(d$etiqueta == e & d$comercio == com), numeric(1))
        hc <- hc |> hc_add_series(name = com, data = unname(n), color = COLORES_COMERCIO[[com]])
      }
      hc
    })

    output$graf_precio <- renderHighchart({
      d <- datos(); cats <- sort(unique(d$etiqueta))
      hc <- highchart() |> hc_chart(type = "bar") |>
        hc_xAxis(categories = cats) |>
        hc_yAxis(title = list(text = "Mediana de precio (COP)"), labels = list(format = "$ {value:,.0f}")) |>
        hc_tooltip(valuePrefix = "$ ", valueDecimals = 0)
      for (com in names(COLORES_COMERCIO)) {
        m <- vapply(cats, function(e) {
          p <- d$precio[d$etiqueta == e & d$comercio == com]
          if (length(p)) median(p) else NA_real_
        }, numeric(1))
        hc <- hc |> hc_add_series(name = com, data = unname(m), color = COLORES_COMERCIO[[com]])
      }
      hc
    })

    output$tabla <- renderDT({
      d <- datos()
      if (length(input$temas)) d <- d |> filter(etiqueta %in% input$temas)
      t <- d |> transmute(Tema = etiqueta, Comercio = comercio, Anuncio = nombre_original, `Precio (COP)` = precio,
                          Enlace = sprintf('<a href="%s" target="_blank" rel="noopener">Ver</a>', url))
      datatable(t, escape = FALSE, rownames = FALSE, options = list(pageLength = 15, scrollX = TRUE)) |>
        formatCurrency("Precio (COP)", currency = "$ ", digits = 0, mark = ".", dec.mark = ",")
    })
  })
}
