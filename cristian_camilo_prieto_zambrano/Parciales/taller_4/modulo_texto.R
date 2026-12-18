# =============================================================================
# modulo_texto.R — Taller 4: interfaz del buscador en lenguaje natural, de los
# equivalentes entre comercios (emparejamiento) y de los temas.
#
# Usa texto.R (métodos) y db_texto.R (consultas). Los modelos se leen de
# modelos_texto.rds, precalculado con precalcular.R: la aplicación nunca
# reconstruye vocabulario, matrices ni modelos en una búsqueda.
# =============================================================================

ETIQUETA_ESTADO <- c(propuesta = "Propuesta", validada = "Validada", rechazada = "Rechazada")
COLOR_ESTADO <- c(propuesta = "#6B7280", validada = "#08502A", rechazada = "#9A3412")

cargar_modelos <- function(archivo = "modelos_texto.rds") {
  if (!file.exists(archivo)) stop("Falta ", archivo, ". Ejecute: Rscript precalcular.R")
  readRDS(archivo)
}

estado_html <- function(e) {
  sprintf("<span style='color:%s;font-weight:600'>%s</span>", COLOR_ESTADO[e], ETIQUETA_ESTADO[e])
}

# -----------------------------------------------------------------------------
# Buscador
# -----------------------------------------------------------------------------
buscador_ui <- function(id, temas) {
  ns <- NS(id)
  tagList(
    div(class = "etiqueta-seccion", "Buscador en lenguaje natural"),
    h2(class = "titular", style = "font-size:1.7rem", "Escriba lo que busca, como lo diría"),
    p(class = "bajada",
      "Se ordenan los anuncios de los tres comercios del más al menos parecido a su consulta. Tolera",
      "errores de digitación, abreviaturas y la presentación (\"ensure 850 g\"). Aplican también los",
      "filtros del panel lateral."),
    card(
      layout_columns(
        col_widths = breakpoints(sm = 12, lg = c(5, 3, 2, 2)),
        textInput(ns("consulta"), "Consulta", placeholder = "Ej.: formula para diabeticos liquida", width = "100%"),
        radioButtons(ns("estrategia"), "Estrategia",
                     choices = c("A · BM25" = "A", "B · n-gramas + atributos" = "B", "Ambas, lado a lado" = "AB"),
                     selected = "B"),
        selectInput(ns("k"), "Resultados", choices = c(5, 10, 20), selected = 10),
        selectizeInput(ns("temas"), "Tema", choices = setNames(temas$grupo, temas$nombre), multiple = TRUE,
                       options = list(placeholder = "Todos"))
      ),
      uiOutput(ns("aviso_consulta"))
    ),
    uiOutput(ns("resultados")),
    uiOutput(ns("equivalentes"))
  )
}

tabla_buscador <- function(d) {
  t <- data.frame(
    `#` = d$posicion,
    Puntaje = round(d$puntaje, 3),
    Comercio = insignia_html(d$id_comercio),
    Anuncio = sprintf("<b>%s</b>%s<br><span class='nota-filtros'>%s · %s</span>",
                      htmltools::htmlEscape(d$nombre),
                      ifelse(d$mas_barato, " <span class='badge' style='background:#D9480F'>menor precio por unidad</span>", ""),
                      htmltools::htmlEscape(ifelse(is.na(d$marca), "marca no identificada", etiqueta_marca(d$marca))),
                      presentacion_texto(d$contenido, d$unidad, d$n_unidades, d$es_combo)),
    Precio = d$precio,
    `Precio por unidad` = cop_unidad(d$precio_unitario, d$unidad_pu),
    pu = d$precio_unitario,
    Fecha = fecha_corta(d$fecha_hora_consulta),
    Enlace = sprintf('<a href="%s" target="_blank" rel="noopener">Ver</a>', d$url),
    check.names = FALSE)
  datatable(t, rownames = FALSE, escape = setdiff(seq_len(ncol(t)), c(3, 4, 9)), selection = "single",
            class = "hover row-border", colnames = c("Precio (COP)" = "Precio"),
            options = list(dom = "t", paging = FALSE, ordering = FALSE, scrollX = TRUE,
                           columnDefs = list(list(targets = 6, visible = FALSE)))) |>
    formatCurrency("Precio (COP)", currency = "$", mark = ".", dec.mark = ",", digits = 0) |>
    formatStyle("#", target = "row", backgroundColor = styleEqual(d$posicion[d$mas_barato], rep("#FFF3EC", sum(d$mas_barato))))
}

buscador_server <- function(id, pool, filtros, modelos, version_datos) {
  moduleServer(id, function(input, output, session) {
    ns <- session$ns
    usar_original <- reactiveVal(FALSE)
    consulta <- debounce(reactive(input$consulta), 400)
    observeEvent(consulta(), usar_original(FALSE))
    observeEvent(input$buscar_original, usar_original(TRUE))

    precios <- reactive(seguro(precios_anuncios(pool, filtros()))) |> bindCache(filtros(), version_datos())
    atributos <- reactive(leer_atributos(pool)) |> bindCache(version_datos())

    # Candidatos: anuncios que pasan los filtros del panel (y el tema)
    candidatos <- reactive({
      m <- modelos(); ids <- precios()$id_anuncio
      if (length(input$temas) > 0) {
        a <- atributos(); ids <- intersect(ids, a$id_anuncio[a$tema %in% as.integer(input$temas)])
      }
      which(m$ids %in% ids)
    })

    resultado <- reactive({
      q <- consulta() %||% ""
      shiny::validate(need(nchar(trimws(q)) > 0, "Escriba una consulta para buscar."))
      shiny::validate(need(nchar(q) <= 80, "La consulta admite máximo 80 caracteres."))
      m <- modelos()
      est <- if (input$estrategia == "AB") c("A", "B") else input$estrategia
      t0 <- Sys.time()
      r <- lapply(est, function(e) buscar(q, m, e, k = as.integer(input$k), corregir = !usar_original(),
                                         candidatos = candidatos()))
      names(r) <- est
      list(r = r, ms = as.numeric(difftime(Sys.time(), t0, units = "secs")) * 1000)
    })

    output$aviso_consulta <- renderUI({
      res <- tryCatch(resultado(), error = function(e) NULL)
      if (is.null(res)) return(NULL)
      c1 <- res$r[[1]]$consulta
      partes <- list(span(class = "nota-filtros", sprintf("Respuesta en %.0f ms.", res$ms)))
      if (!usar_original() && length(c1$cambios) + 0 > 0 ||
          (!usar_original() && !identical(normalizar(c1$original, html = FALSE), c1$corregida))) {
        partes <- c(list(div(icon("spell-check"), " Se buscó: ", strong(c1$corregida), " · ",
                             actionLink(ns("buscar_original"), sprintf("buscar \"%s\" tal como lo escribió", c1$original)))),
                    partes)
      }
      if (usar_original()) partes <- c(list(div(icon("circle-info"), " Se buscó el texto original, sin corrección.")), partes)
      div(class = "mt-2", partes)
    })

    resultados_df <- reactive({
      res <- resultado(); m <- modelos()
      lapply(res$r, function(x) tabla_resultados(m$ids[x$filas], x$puntaje, precios(), atributos()))
    })

    output$resultados <- renderUI({
      dd <- resultados_df()
      bloques <- lapply(names(dd), function(e) {
        d <- dd[[e]]
        cuerpo <- if (nrow(d) == 0)
          mensaje_vacio("Ningún anuncio es relevante para esta consulta. Revise la ortografía o pruebe términos más generales.")
        else DTOutput(ns(paste0("tabla_", e)), fill = FALSE)
        card(card_header(div(ESTRATEGIAS[[e]], span(class = "sub",
               if (nrow(d) > 0) "Toque una fila para ver sus equivalentes en los otros comercios. Resaltada: menor precio por unidad (por cada unidad, sin mezclarlas)." else ""))),
             cuerpo)
      })
      if (length(bloques) == 2) layout_columns(col_widths = breakpoints(sm = 12, xxl = c(6, 6)), !!!bloques)
      else bloques[[1]]
    })
    output$tabla_A <- renderDT({ d <- resultados_df()$A; req(nrow(d) > 0); tabla_buscador(d) })
    output$tabla_B <- renderDT({ d <- resultados_df()$B; req(nrow(d) > 0); tabla_buscador(d) })

    seleccionado <- reactive({
      dd <- resultados_df()
      for (e in names(dd)) {
        s <- input[[paste0("tabla_", e, "_rows_selected")]]
        if (length(s) == 1 && nrow(dd[[e]]) >= s) return(dd[[e]]$id_anuncio[s])
      }
      NULL
    })

    output$equivalentes <- renderUI({
      id_sel <- seleccionado()
      if (is.null(id_sel)) return(NULL)
      eq <- equivalentes(pool, id_sel)
      a <- atributos(); p <- precios_anuncios(pool, list(corrida = "vigente"))
      base <- tabla_resultados(c(id_sel, eq$id_anuncio), c(1, eq$puntaje), p, a)
      origen <- base[base$id_anuncio == id_sel, ]
      eqd <- merge(base[base$id_anuncio != id_sel, ], eq[, c("id_anuncio", "estado")], by = "id_anuncio")
      card(class = "mt-3",
        card_header(div("Equivalentes en otros comercios",
          span(class = "sub", sprintf("Propuestos por el emparejamiento automático para: %s (%s)",
                                      origen$nombre[1] %||% "", COMERCIOS[origen$id_comercio[1]] %||% "")))),
        if (nrow(eqd) == 0) mensaje_vacio("El método no propone equivalentes de este anuncio en los otros comercios.", "link-slash")
        else {
          t <- data.frame(Comercio = insignia_html(eqd$id_comercio),
                          Anuncio = htmltools::htmlEscape(eqd$nombre),
                          Puntaje = round(eqd$puntaje, 3),
                          Estado = estado_html(eqd$estado),
                          Precio = cop(eqd$precio),
                          `Precio por unidad` = cop_unidad(eqd$precio_unitario, eqd$unidad_pu),
                          Enlace = sprintf('<a href="%s" target="_blank" rel="noopener">Ver</a>', eqd$url),
                          check.names = FALSE)
          tagList(
            HTML(paste0("<table class='table table-sm'><thead><tr>",
                        paste0("<th>", names(t), "</th>", collapse = ""), "</tr></thead><tbody>",
                        paste(apply(t, 1, function(r) paste0("<tr>", paste0("<td>", r, "</td>", collapse = ""), "</tr>")), collapse = ""),
                        "</tbody></table>")),
            div(class = "nota-filtros", "Precio del anuncio seleccionado: ", strong(cop(origen$precio[1])), " · ",
                cop_unidad(origen$precio_unitario[1], origen$unidad_pu[1]),
                ". Los productos con equivalentes validados en los tres comercios están en la Canasta."))
        })
    })
  })
}

# -----------------------------------------------------------------------------
# Temas
# -----------------------------------------------------------------------------
temas_ui <- function(id) {
  ns <- NS(id)
  tagList(
    div(class = "etiqueta-seccion", "Agrupación por temas"),
    h2(class = "titular", style = "font-size:1.7rem", "La categoría según el texto de los anuncios"),
    p(class = "bajada",
      "Grupos encontrados sin usar las categorías de los sitios (LSA + K-means sobre el texto, sin marcas",
      "ni presentaciones). Las barras muestran cuántos anuncios aporta cada comercio a cada tema; el punto, la mediana",
      "del precio por unidad."),
    layout_columns(
      col_widths = breakpoints(sm = 12, xxl = c(7, 5)),
      card(encabezado_tarjeta("Composición por comercio", "Anuncios de la categoría en cada tema."),
           highchartOutput(ns("g_temas"), height = "430px")),
      card(encabezado_tarjeta("Precio típico", "Mediana del precio por unidad en la ejecución vigente, por unidad."),
           DTOutput(ns("tabla_precios"), fill = FALSE))
    ),
    card(class = "mt-3", encabezado_tarjeta("Temas frente a las subcategorías de los comercios",
                                            "Cuántos anuncios de cada subcategoría del sitio caen en cada tema."),
         selectInput(ns("comercio_cruce"), NULL, choices = setNames(names(COMERCIOS), COMERCIOS)),
         DTOutput(ns("tabla_cruce"), fill = FALSE))
  )
}

temas_server <- function(id, pool, version_datos) {
  moduleServer(id, function(input, output, session) {
    datos <- reactive({
      a <- leer_atributos(pool)
      p <- precios_anuncios(pool, list(corrida = "vigente"))
      d <- merge(a, p[, c("id_anuncio", "id_comercio", "precio", "subcategoria")], by = "id_anuncio")
      pu <- precio_por_unidad(d$precio, d$contenido_total, d$unidad, d$n_unidades)
      d$precio_unitario <- pu$valor; d$unidad_pu <- pu$unidad
      sub <- dbGetQuery(pool, "SELECT id_anuncio, subcategoria AS subcategoria_sitio FROM anuncios WHERE excluido = 0")
      merge(d, sub, by = "id_anuncio")
    }) |> bindCache(version_datos())

    output$g_temas <- renderHighchart({
      d <- datos()
      tb <- as.data.frame(table(tema = d$nombre_tema, comercio = d$id_comercio))
      temas <- names(sort(tapply(tb$Freq, tb$tema, sum), decreasing = TRUE))
      h <- highchart() |> hc_chart(type = "bar") |>
        hc_xAxis(categories = temas, labels = list(style = list(width = "220px"))) |>
        hc_yAxis(title = list(text = "Anuncios")) |>
        hc_plotOptions(series = list(stacking = "normal")) |>
        hc_legend(reversed = TRUE)
      for (cm in names(COMERCIOS)) {
        v <- tb$Freq[tb$comercio == cm][match(temas, tb$tema[tb$comercio == cm])]
        h <- h |> hc_add_series(name = COMERCIOS[[cm]], data = as.integer(v), color = COLOR_COMERCIO[[cm]])
      }
      h
    })

    output$tabla_precios <- renderDT({
      d <- datos(); d <- d[!is.na(d$precio_unitario) & d$unidad_pu %in% c("g", "mL"), ]
      ag <- aggregate(precio_unitario ~ nombre_tema + unidad_pu, d, function(x) c(med = median(x), n = length(x)))
      t <- data.frame(Tema = ag$nombre_tema, Unidad = ag$unidad_pu,
                      `Mediana (COP por unidad)` = cop_unidad(ag$precio_unitario[, "med"], ag$unidad_pu),
                      Anuncios = ag$precio_unitario[, "n"], check.names = FALSE)
      datatable(t[order(t$Tema, t$Unidad), ], rownames = FALSE, selection = "none",
                options = list(dom = "t", paging = FALSE, ordering = FALSE))
    })

    output$tabla_cruce <- renderDT({
      d <- datos(); d <- d[d$id_comercio == input$comercio_cruce, ]
      tb <- as.data.frame.matrix(table(d$subcategoria_sitio, d$nombre_tema))
      tb <- cbind(`Subcategoría del sitio` = rownames(tb), tb)
      datatable(tb, rownames = FALSE, selection = "none",
                options = list(dom = "t", paging = FALSE, ordering = FALSE, scrollX = TRUE))
    })
  })
}
