# =============================================================================
# mod_buscador.R — Pestaña "Buscador" (Taller 4)
# Usa texto.R (buscar, construir_objetos) y los filtros del panel lateral.
# =============================================================================

NOMBRES_ESTRATEGIA <- c(tfidf = "TF-IDF + coseno", bm25 = "BM25")
UMBRAL_RELEVANTE   <- 0.5   # "relevante" = puntaje >= 50 % del puntaje del primer resultado

buscador_ui <- function(id) {
  ns <- NS(id)
  nav_panel(
    title = "Buscador", icon = icon("magnifying-glass"),
    card(card_body(
      layout_columns(
        col_widths = c(6, 3, 3),
        div(
          textInput(ns("q"), "¿Qué busca?", placeholder = "Ej: suero pedialyte uva 500 ml", width = "100%"),
          checkboxInput(ns("sin_corregir"), "Buscar exactamente lo que escribí (sin corrección)", FALSE)
        ),
        radioButtons(ns("est"), "Estrategia",
                     choices = c("TF-IDF + coseno" = "tfidf", "BM25" = "bm25", "Ambas lado a lado" = "ambas")),
        radioButtons(ns("k"), "Número de resultados", choices = c(5, 10, 20), selected = 10, inline = TRUE)
      ),
      div(class = "small text-muted",
          "Los filtros del panel lateral (comercio, subcategoría, marca, precio, promoción) se aplican a la búsqueda. ",
          "Deje vacío el cuadro lateral «Buscar en nombre o descripción».")
    )),
    uiOutput(ns("aviso")),
    uiOutput(ns("resultados_ui"))
  )
}

buscador_server <- function(id, filtrados, version_bd, db_path = DB_PATH_DEFAULT,
                            ruta_idx = "objetos/indice_texto.rds") {
  moduleServer(id, function(input, output, session) {
    ns <- session$ns

    # Objetos precalculados: se cargan una vez; si no existen, se construyen.
    idx <- reactiveVal({
      if (!file.exists(ruta_idx)) construir_objetos(db_path) else readRDS(ruta_idx)
    })

    # Tras una actualización de la base (botón del Taller 2) se reconstruyen.
    observeEvent(version_bd(), {
      if (version_bd() > 1L) {
        tryCatch(idx(construir_objetos(db_path)),
                 error = function(e) showNotification(
                   paste("No se pudieron actualizar los índices:", conditionMessage(e)), type = "error"))
      }
    }, ignoreInit = TRUE)

    atributos <- reactive({
      version_bd()
      con <- abrir_conexion(db_path); on.exit(dbDisconnect(con), add = TRUE)
      as_tibble(dbGetQuery(con, "SELECT comercio, sku, marca_producto,
                                        contenido_total AS cont, unidad_norm AS un
                                 FROM atributos_texto")) |>
        mutate(id = paste(comercio, sku, sep = "|")) |> select(-comercio, -sku)
    })

    estrategias <- reactive(if (identical(input$est, "ambas")) c("tfidf", "bm25") else input$est)

    # Ejecuta una estrategia y devuelve lista(estado, mensaje, consulta, tabla)
    calcular <- function(est) {
      r <- buscar(idx(), input$q, est, k = idx()$N, corregir = !isTRUE(input$sin_corregir))
      if (r$estado != "ok") return(r)
      base <- filtrados() |>
        arrange(desc(fecha_hora_consulta)) |>
        distinct(comercio, sku, .keep_all = TRUE) |>
        mutate(id = paste(comercio, sku, sep = "|"))
      tab <- r$resultados |>
        inner_join(base, by = "id") |>
        left_join(atributos(), by = "id") |>
        mutate(precio_unit = ifelse(!is.na(cont) & cont > 0, precio / cont, NA_real_),
               relevante   = puntaje >= UMBRAL_RELEVANTE * max(puntaje)) |>
        slice_head(n = as.integer(input$k)) |>
        mutate(pos = row_number())
      if (nrow(tab) == 0) {
        r$estado <- "sin_filtros"
        r$mensaje <- "Hay coincidencias, pero ninguna cumple los filtros del panel lateral."
        return(r)
      }
      # Mejor precio por unidad, sin mezclar unidades, solo entre los relevantes
      mejores <- tab |> filter(relevante, !is.na(precio_unit)) |>
        group_by(un) |> slice_min(precio_unit, n = 1, with_ties = FALSE) |> ungroup()
      tab$mejor <- paste(tab$comercio, tab$sku) %in% paste(mejores$comercio, mejores$sku)
      r$tabla <- tab; r$mejores <- mejores
      r
    }

    output$aviso <- renderUI({
      req(nzchar(trimws(input$q %||% "")))
      r <- buscar(idx(), input$q, "tfidf", k = 1, corregir = !isTRUE(input$sin_corregir))
      if (!is.null(r$consulta) && length(r$consulta$cambios) > 0)
        div(class = "alert alert-info py-2",
            strong("Se buscó: "), r$consulta$corregida,
            span(class = "text-muted", paste0("  (usted escribió: «", input$q, "»)")),
            " — marque «Buscar exactamente lo que escribí» para desactivar la corrección.")
    })

    output$resultados_ui <- renderUI({
      if (!nzchar(trimws(input$q %||% "")))
        return(div(class = "alert alert-secondary", "Escriba qué producto busca."))
      ests <- estrategias()
      tarjetas <- lapply(ests, function(e) {
        card(card_header(NOMBRES_ESTRATEGIA[[e]]),
             uiOutput(ns(paste0("info_", e))), DTOutput(ns(paste0("tab_", e))))
      })
      do.call(layout_columns, c(list(col_widths = rep(12 / length(ests), length(ests))), tarjetas))
    })

    for (e in c("tfidf", "bm25")) local({
      e <- e
      res <- reactive({ req(nzchar(trimws(input$q %||% ""))); calcular(e) })

      output[[paste0("info_", e)]] <- renderUI({
        r <- res()
        if (r$estado != "ok") return(div(class = "alert alert-warning py-2", r$mensaje))
        if (nrow(r$mejores) == 0)
          return(div(class = "small text-muted", "Sin precio por unidad disponible entre los resultados relevantes."))
        div(class = "alert alert-success py-2",
            strong("Menor precio por unidad entre los resultados relevantes: "),
            tags$ul(lapply(seq_len(nrow(r$mejores)), function(i) {
              m <- r$mejores[i, ]
              tags$li(sprintf("%s — %s / %s en %s (%s)", m$comercio,
                              format(round(m$precio_unit, 2), big.mark = ".", decimal.mark = ",", nsmall = 2),
                              m$un, m$comercio, substr(m$nombre_original, 1, 50)))
            })),
            span(class = "small", "No se mezclan mL, g y unidades."))
      })

      output[[paste0("tab_", e)]] <- renderDT({
        r <- res(); req(r$estado == "ok")
        t <- r$tabla |>
          transmute(
            `#` = pos, Puntaje = round(puntaje, 3), Comercio = comercio, Anuncio = nombre_original,
            Marca = coalesce(marca_producto, marca),
            Presentación = ifelse(is.na(cont), "N/D", paste(format(cont, trim = TRUE, drop0trailing = TRUE), un)),
            `Precio (COP)` = precio, Fecha = substr(fecha_hora_consulta, 1, 16),
            `Precio por unidad` = ifelse(is.na(precio_unit), "N/D",
                                         paste0("$ ", format(round(precio_unit, 2), big.mark = ".", decimal.mark = ",", nsmall = 2), " / ", un)),
            `★` = ifelse(mejor, "★ mejor", ""),
            Enlace = sprintf('<a href="%s" target="_blank" rel="noopener">Ver</a>', url))
        datatable(t, escape = FALSE, rownames = FALSE, options = list(dom = "t", pageLength = 20, scrollX = TRUE)) |>
          formatCurrency("Precio (COP)", currency = "$ ", digits = 0, mark = ".", dec.mark = ",")
      })
    })
  })
}
