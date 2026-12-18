# =============================================================================
# mod_emparejamiento.R — Equivalentes de un anuncio y canasta ampliada (Taller 4)
# =============================================================================

SQL_EQUIVALENTES <- "
  SELECT x.comercio, v.nombre_original, x.puntaje, x.estado, v.precio,
         v.fecha_hora_consulta, v.url, a.contenido_total, a.unidad_norm
  FROM (SELECT comercio_b AS comercio, sku_b AS sku, puntaje, estado FROM emparejamientos_auto
        WHERE comercio_a = ? AND sku_a = ? AND estado != 'rechazada'
        UNION ALL
        SELECT comercio_a, sku_a, puntaje, estado FROM emparejamientos_auto
        WHERE comercio_b = ? AND sku_b = ? AND estado != 'rechazada') x
  JOIN v_ultimo_precio v ON v.comercio = x.comercio AND v.sku = x.sku
  LEFT JOIN atributos_texto a ON a.comercio = x.comercio AND a.sku = x.sku
  ORDER BY x.puntaje DESC"

# Grupos de anuncios equivalentes (componentes conectados) presentes en todos los comercios
grupos_canasta <- function(con, n_comercios = 3) {
  p <- as_tibble(dbGetQuery(con, "SELECT comercio_a, sku_a, comercio_b, sku_b, estado
                                  FROM emparejamientos_auto WHERE estado != 'rechazada'"))
  if (nrow(p) == 0) return(NULL)
  p <- p |> mutate(id_a = paste(comercio_a, sku_a, sep = "|"), id_b = paste(comercio_b, sku_b, sep = "|"))
  comp <- componentes(p)
  p$grupo <- comp$grupo[match(p$id_a, comp$id)]
  val <- p |> group_by(grupo) |> summarise(validado = all(estado == "validada"), .groups = "drop")
  precios <- as_tibble(dbGetQuery(con, "SELECT comercio, sku, nombre_original, precio FROM v_ultimo_precio")) |>
    mutate(id = paste(comercio, sku, sep = "|"))
  miembros <- comp |> inner_join(precios, by = "id")
  cob <- miembros |> group_by(grupo) |>
    summarise(n_com = n_distinct(comercio), nombre = nombre_original[1], .groups = "drop")
  grupos <- cob |> filter(n_com >= n_comercios) |> left_join(val, by = "grupo")
  list(grupos = grupos, miembros = miembros |> filter(grupo %in% grupos$grupo))
}

# Para cada grupo y comercio toma el anuncio más barato; solo hay total si el comercio cubre todos los grupos
calcular_canasta_auto <- function(miembros, grupos_sel) {
  m <- miembros |> filter(grupo %in% grupos_sel) |>
    group_by(grupo, comercio) |> slice_min(precio, n = 1, with_ties = FALSE) |> ungroup()
  por_comercio <- m |> group_by(comercio) |>
    summarise(cubiertos = n(), total = sum(precio), .groups = "drop") |>
    mutate(completa = cubiertos == length(grupos_sel), total = ifelse(completa, total, NA_real_))
  optimo <- m |> group_by(grupo) |> slice_min(precio, n = 1, with_ties = FALSE) |> ungroup()
  list(por_comercio = por_comercio, optimo = optimo, costo_optimo = sum(optimo$precio))
}

emparejamiento_ui <- function(id) {
  ns <- NS(id)
  nav_panel(
    title = "Equivalentes y canasta ampliada", icon = icon("link"),
    card(card_header("Equivalentes de un anuncio en los otros comercios"),
         card_body(selectizeInput(ns("anuncio"), "Anuncio:", choices = NULL, width = "100%",
                                  options = list(placeholder = "Escriba para buscar un anuncio...")),
                   DTOutput(ns("tabla_eq")))),
    card(card_header("Canasta ampliada (productos emparejados automáticamente)"),
         card_body(
           checkboxInput(ns("incluir_propuestas"), "Incluir también emparejamientos solo propuestos (sin validar)", FALSE),
           uiOutput(ns("aviso_grupos")),
           selectizeInput(ns("grupos_sel"), "Productos de la canasta:", choices = NULL, multiple = TRUE, width = "100%"),
           uiOutput(ns("costo_optimo")),
           layout_columns(col_widths = c(6, 6),
                          DTOutput(ns("tabla_comercios")), DTOutput(ns("tabla_optimo"))),
           div(class = "alert alert-warning small mt-3 mb-0",
               "Una unidad de cada producto. Los totales usan el último precio observado y no incluyen envío ni medios de pago. ",
               "Si un comercio tiene varios anuncios del mismo producto se usa el más barato.")))
  )
}

emparejamiento_server <- function(id, version_bd, db_path = DB_PATH_DEFAULT) {
  moduleServer(id, function(input, output, session) {

    anuncios <- reactive({
      version_bd()
      con <- abrir_conexion(db_path); on.exit(dbDisconnect(con), add = TRUE)
      as_tibble(dbGetQuery(con, "SELECT comercio, sku, nombre_original FROM v_ultimo_precio ORDER BY nombre_original")) |>
        mutate(id = paste(comercio, sku, sep = "|"), etiqueta = paste0(nombre_original, " — ", comercio))
    })
    observe({
      a <- anuncios()
      updateSelectizeInput(session, "anuncio", choices = setNames(a$id, a$etiqueta), server = TRUE)
    })

    output$tabla_eq <- renderDT({
      req(input$anuncio)
      c0 <- sub("\\|.*$", "", input$anuncio); s0 <- sub("^[^|]*\\|", "", input$anuncio)
      con <- abrir_conexion(db_path); on.exit(dbDisconnect(con), add = TRUE)
      df <- as_tibble(dbGetQuery(con, SQL_EQUIVALENTES, params = list(c0, s0, c0, s0)))
      shiny::validate(shiny::need(nrow(df) > 0, "Este anuncio no tiene equivalentes propuestos en otros comercios."))
      t <- df |> transmute(
        Comercio = comercio, Anuncio = nombre_original, Puntaje = round(puntaje, 3), Estado = estado,
        `Precio (COP)` = precio, Fecha = substr(fecha_hora_consulta, 1, 16),
        `Precio por unidad` = ifelse(is.na(contenido_total) | contenido_total <= 0, "N/D",
                                     paste0("$ ", format(round(precio / contenido_total, 2), big.mark = ".",
                                                         decimal.mark = ",", nsmall = 2), " / ", unidad_norm)),
        Enlace = sprintf('<a href="%s" target="_blank" rel="noopener">Ver</a>', url))
      datatable(t, escape = FALSE, rownames = FALSE, options = list(dom = "t", scrollX = TRUE)) |>
        formatCurrency("Precio (COP)", currency = "$ ", digits = 0, mark = ".", dec.mark = ",")
    })

    gr <- reactive({
      version_bd()
      con <- abrir_conexion(db_path); on.exit(dbDisconnect(con), add = TRUE)
      n_com <- dbGetQuery(con, "SELECT COUNT(DISTINCT comercio) AS n FROM observaciones")$n
      grupos_canasta(con, n_com)
    })
    disponibles <- reactive({
      g <- gr(); if (is.null(g)) return(tibble())
      if (isTRUE(input$incluir_propuestas)) g$grupos else g$grupos |> filter(validado)
    })
    observe({
      d <- disponibles()
      updateSelectizeInput(session, "grupos_sel", choices = if (nrow(d)) setNames(d$grupo, d$nombre) else character(0),
                           server = TRUE)
    })
    output$aviso_grupos <- renderUI({
      g <- gr(); if (is.null(g)) return(div(class = "alert alert-secondary", "Aún no hay emparejamientos."))
      n_val <- sum(g$grupos$validado, na.rm = TRUE)
      div(class = "small text-muted", sprintf("%d productos validados y %d propuestos presentes en todos los comercios.",
                                              n_val, nrow(g$grupos) - n_val))
    })

    res <- reactive({
      req(length(input$grupos_sel) > 0)
      calcular_canasta_auto(gr()$miembros, as.integer(input$grupos_sel))
    })
    output$costo_optimo <- renderUI({
      r <- res()
      div(class = "alert alert-success py-2", strong("Costo mínimo (cada producto donde es más barato): "), formato_cop(r$costo_optimo))
    })
    output$tabla_comercios <- renderDT({
      r <- res()
      datatable(r$por_comercio |> transmute(Comercio = comercio, `Productos cubiertos` = cubiertos,
                                            `Total (COP)` = total,
                                            Estado = ifelse(completa, "Canasta completa", "Incompleta")),
                rownames = FALSE, options = list(dom = "t")) |>
        formatCurrency("Total (COP)", currency = "$ ", digits = 0, mark = ".", dec.mark = ",")
    })
    output$tabla_optimo <- renderDT({
      r <- res()
      datatable(r$optimo |> transmute(Producto = nombre_original, `Dónde comprar` = comercio, `Precio (COP)` = precio),
                rownames = FALSE, options = list(dom = "t")) |>
        formatCurrency("Precio (COP)", currency = "$ ", digits = 0, mark = ".", dec.mark = ",")
    })
  })
}
