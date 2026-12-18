#Paquetes

#install.packages(c("shiny", "bslib", "DT", "highcharter", "pointblank", "future",
                   #"promises", "testthat", "renv", "rsconnect"))

# server.R
# Lógica de la app. No contiene SQL: todo pasa por las funciones de db.R.

# Si la base falla, mostrar un mensaje entendible en vez del error técnico
consulta_segura <- function(expr) {
  res <- tryCatch(expr, error = function(e) {
    message("Error en consulta: ", conditionMessage(e))
    NULL
  })
  validate(need(!is.null(res), paste(
    "No fue posible consultar la base de datos. Intente de nuevo;",
    "si el problema sigue, revise que comparador_precios.sqlite esté en la carpeta de la app.")))
  res
}

modo_texto <- function(m) ifelse(is.na(m), "sin dato", unname(ETIQUETA_MODO[m]))

tabla_dt <- function(df, colores = NULL, monedas = NULL, filas = 10, escapar = TRUE, seleccion = "none", ...) {
  dt <- datatable(df, rownames = FALSE, escape = escapar, selection = seleccion,
                  options = list(language = DT_ESPANOL, pageLength = filas, scrollX = TRUE, ...))
  if (length(monedas) > 0) {
    dt <- formatCurrency(dt, monedas, currency = "$", mark = ".", dec.mark = ",", digits = 0)
  }
  if (!is.null(colores) && "Comercio" %in% names(df)) {
    dt <- formatStyle(dt, "Comercio", fontWeight = "bold",
                      backgroundColor = styleEqual(names(colores), unname(tono_claro(colores))))
  }
  dt
}

function(input, output, session) {

#Datos que cambian con cada actualización

  actualizado <- reactiveVal(0)
#revisa cada 15 s si la base cambió (por ejemplo, una actualización de otra sesión)
  firma <- reactivePoll(15000, session,
                        checkFunc = function() db_firma(con),
                        valueFunc = function() db_firma(con))
  version_datos <- reactive(paste(firma(), actualizado()))

  opciones <- reactive({
    version_datos()
    list(
      comercios = db_comercios(con),
      subcategorias = db_subcategorias(con),
      marcas = db_marcas(con),
      ejecuciones = db_ejecuciones_con_datos(con),
      comparables = db_lista_comparables(con),
      precios = db_rango_precios(con),
      fechas = db_rango_fechas(con),
      ultima = db_ultima_ejecucion(con),
      ultima_con_datos = db_ultima_ejecucion_con_datos(con),
      temas = db_temas(con)
    )
  })

  # Taller 4: índice del buscador precalculado. Se vuelve a leer solo si el
  # archivo cambia (por ejemplo, después de una actualización con anuncios nuevos).
  indice <- reactivePoll(10000, session,
                         checkFunc = function() if (file.exists(RUTA_INDICE)) as.character(file.mtime(RUTA_INDICE)) else "",
                         valueFunc = function() cargar_indice(RUTA_INDICE))
  version_pares <- reactiveVal(0)

  # Último precio de cada anuncio con sus atributos extraídos y su tema
  anuncios <- reactive({
    version_datos()
    indice()
    consulta_segura(db_anuncios_texto(con))
  })

  colores <- reactive(asignar_colores(opciones()$comercios))

#Llenar los selectores con lo que hay en la base
  observeEvent(opciones(), {
    op <- opciones()
    ej <- op$ejecuciones
    lista_ej <- setNames(ej$id_ejecucion, etiqueta_ejecucion(ej$id_ejecucion, ej$fecha_inicio, ej$estado))
    lista_comp <- setNames(op$comparables$id_comparable, op$comparables$nombre)

    updateSelectizeInput(session, "f_comercio", choices = op$comercios,
                         selected = isolate(input$f_comercio))
    updateSelectizeInput(session, "f_subcategoria", choices = op$subcategorias,
                         selected = isolate(input$f_subcategoria))
    updateSelectizeInput(session, "f_marca", choices = op$marcas, server = TRUE,
                         selected = isolate(input$f_marca))
    updateSelectInput(session, "f_ejecucion", choices = lista_ej, selected = lista_ej[1])
    updateSelectInput(session, "c_reciente", choices = lista_ej, selected = lista_ej[1])
    updateSelectInput(session, "c_anterior", choices = lista_ej,
                      selected = if (length(lista_ej) > 1) lista_ej[2] else lista_ej[1])
    updateSelectInput(session, "k_ejecucion", choices = lista_ej, selected = lista_ej[1])
    actual <- isolate(input$g_comparable)
    updateSelectInput(session, "g_comparable", choices = lista_comp,
                      selected = if (isTRUE(actual %in% lista_comp)) actual else lista_comp[1])
    temas <- op$temas
    updateSelectizeInput(session, "f_tema", choices = setNames(temas$id_tema, paste0(temas$id_tema, ". ", temas$nombre)),
                         selected = isolate(input$f_tema))
    updateSelectInput(session, "t_comercio", choices = op$comercios, selected = isolate(input$t_comercio))

    if (!is.na(op$precios$maximo)) {
      tope <- ceiling(op$precios$maximo / 1000) * 1000
      updateSliderInput(session, "f_precio", min = 0, max = tope, value = c(0, tope))
    }
    if (!is.na(op$fechas$desde)) {
      updateDateRangeInput(session, "f_fechas", start = op$fechas$desde, end = op$fechas$hasta,
                           min = op$fechas$desde, max = op$fechas$hasta)
    }
  })

  observeEvent(input$f_limpiar, {
    updateSelectizeInput(session, "f_comercio", selected = character(0))
    updateSelectizeInput(session, "f_subcategoria", selected = character(0))
    updateSelectizeInput(session, "f_marca", selected = character(0))
    updateCheckboxInput(session, "f_promo", value = FALSE)
    updateCheckboxInput(session, "f_comparables", value = FALSE)
    updateSelectizeInput(session, "f_tema", selected = character(0))
    updateTextInput(session, "f_texto", value = "")
    tope <- ceiling(opciones()$precios$maximo / 1000) * 1000
    if (!is.na(tope)) updateSliderInput(session, "f_precio", value = c(0, tope))
  })

#Filtros

  texto_busqueda <- debounce(reactive(input$f_texto), 600)
  busqueda <- reactive(validar_busqueda(texto_busqueda()))

  output$aviso_busqueda <- renderUI({
    if (is.null(busqueda())) {
      div(class = "text-danger small mb-2",
          sprintf("La búsqueda no se aplicó: use hasta %d caracteres (letras, números, espacios y . , + & %% ' -).",
                  LARGO_MAXIMO_BUSQUEDA))
    }
  })

  comercios_elegidos <- reactive(solo_permitidos(input$f_comercio, opciones()$comercios))

  filtros <- reactive({
    op <- opciones()
    precio <- suppressWarnings(as.numeric(input$f_precio))
    f <- list(
      comercios = comercios_elegidos(),
      subcategorias = solo_permitidos(input$f_subcategoria, op$subcategorias),
      marcas = solo_permitidos(input$f_marca, op$marcas),
      precio_min = if (length(precio) == 2 && !anyNA(precio)) precio[1] else NULL,
      precio_max = if (length(precio) == 2 && !anyNA(precio)) precio[2] else NULL,
      solo_promocion = isTRUE(input$f_promo),
      solo_comparables = isTRUE(input$f_comparables),
      temas = solo_permitidos(input$f_tema, op$temas$id_tema),
      texto = if (is.null(busqueda())) "" else busqueda()
    )
    if (identical(input$f_periodo, "fechas")) {
      fechas <- input$f_fechas
      req(length(fechas) == 2, !anyNA(fechas))
      validate(need(fechas[1] <= fechas[2], "La fecha inicial debe ser anterior a la final."))
      f$fecha_desde <- fechas[1]
      f$fecha_hasta <- fechas[2]
    } else {
      id <- input$f_ejecucion
      req(length(id) == 1, id %in% op$ejecuciones$id_ejecucion)
      f$id_ejecucion <- id
    }
    f
  })

# Ejecución de referencia para lo que necesita una sola ejecución
  ejecucion_ref <- reactive({
    f <- filtros()
    if (!is.null(f$id_ejecucion)) return(f$id_ejecucion)
    consulta_segura(db_ejecucion_en_rango(con, f$fecha_desde, f$fecha_hasta))
  })

  texto_ejecucion <- function(id) {
    ej <- opciones()$ejecuciones
    fila <- ej[ej$id_ejecucion == id, ]
    if (nrow(fila) == 0) return("sin ejecución en el periodo")
    etiqueta_ejecucion(fila$id_ejecucion, fila$fecha_inicio)
  }

  etiqueta_periodo <- reactive({
    f <- filtros()
    if (!is.null(f$id_ejecucion)) return(texto_ejecucion(f$id_ejecucion))
    paste("Del", format(as.Date(f$fecha_desde), "%d/%m/%Y"),
          "al", format(as.Date(f$fecha_hasta), "%d/%m/%Y"))
  })
  etiqueta_ref <- reactive(texto_ejecucion(ejecucion_ref()))

#Consultas con caché

  ind <- reactive({
    f <- filtros()
    consulta_segura(db_indicadores(con, f))
  }) |> bindCache(filtros(), version_datos())

  mediana <- reactive({
    f <- filtros()
    consulta_segura(db_mediana(con, f))
  }) |> bindCache(filtros(), version_datos())

  por_comercio <- reactive({
    f <- filtros()
    consulta_segura(db_por_comercio(con, f))
  }) |> bindCache(filtros(), version_datos())

  mediana_sub <- reactive({
    f <- filtros()
    consulta_segura(db_mediana_subcategoria(con, f))
  }) |> bindCache(filtros(), version_datos())

  productos <- reactive({
    f <- filtros()
    consulta_segura(db_productos(con, f))
  }) |> bindCache(filtros(), version_datos())

  ahorro <- reactive({
    id <- ejecucion_ref()
    com <- comercios_elegidos()
    if (is.na(id)) return(data.frame())
    consulta_segura(db_ahorro_maximo(con, id, com))
  }) |> bindCache(ejecucion_ref(), comercios_elegidos(), version_datos())

  cambios_ref <- reactive({
    id <- ejecucion_ref()
    com <- comercios_elegidos()
    if (is.na(id)) return(data.frame(cambios = NA, subidas = NA, bajadas = NA))
    consulta_segura(db_cambios_en_ejecucion(con, id, com))
  }) |> bindCache(ejecucion_ref(), comercios_elegidos(), version_datos())

  disponibilidad <- reactive({
    id <- ejecucion_ref()
    com <- comercios_elegidos()
    if (is.na(id)) return(data.frame(estado = character(0), n = integer(0)))
    consulta_segura(db_disponibilidad(con, id, com))
  }) |> bindCache(ejecucion_ref(), comercios_elegidos(), version_datos())

#Resumen
  
  output$fecha_datos <- renderText({
    u <- opciones()$ultima_con_datos
    if (nrow(u) == 0) return("Sin datos todavía")
    paste0("Datos al ", fecha_corta(u$fecha_inicio), " (", u$id_ejecucion, ")")
  })

  output$aviso_sin_datos <- renderUI({
    if (nrow(opciones()$ejecuciones) == 0) {
      return(div(class = "alert alert-info",
                 "La base todavía no tiene observaciones. Cargue los datos del Taller 1",
                 "o use la página 'Actualizar datos'."))
    }
    if (ind()$observaciones == 0) {
      div(class = "alert alert-warning",
          "No hay productos que cumplan los filtros elegidos. Pruebe quitando alguno.")
    }
  })

  output$ind_productos <- renderText(numero(ind()$productos))
  output$ind_productos_nota <- renderText(paste("en el periodo ·", etiqueta_periodo()))

  output$ind_observaciones <- renderText(numero(ind()$observaciones))
  output$ind_observaciones_nota <- renderText(paste("precios registrados ·", etiqueta_periodo()))

  output$ind_ultima <- renderText({
    u <- opciones()$ultima
    if (nrow(u) == 0) "Ninguna" else fecha_corta(u$fecha_inicio)
  })
  output$ind_ultima_nota <- renderText({
    u <- opciones()$ultima
    if (nrow(u) == 0) return("")
    paste0(u$id_ejecucion, " · ", u$estado, " · ", modo_texto(u$modo),
           " · ", numero(u$n_observaciones), " observaciones")
  })

  output$ind_promo <- renderText(porcentaje(ind()$pct_promocion))
  output$ind_promo_nota <- renderText(paste("de las observaciones ·", etiqueta_periodo()))

  output$ind_mediana <- renderText(cop(mediana()))
  output$ind_mediana_nota <- renderText(paste("COP ·", etiqueta_periodo()))

  output$ind_ahorro <- renderText({
    a <- ahorro()
    if (nrow(a) == 0) "sin dato" else cop(a$ahorro)
  })
  output$ind_ahorro_nota <- renderText({
    a <- ahorro()
    if (nrow(a) == 0) return(paste("se necesitan comparables en 2 comercios ·", etiqueta_ref()))
    paste0(a$comparable, ": de ", cop(a$precio_max), " a ", cop(a$precio_min), " · ", etiqueta_ref())
  })

  output$ind_cambios <- renderText(numero(cambios_ref()$cambios))
  output$ind_cambios_nota <- renderText({
    cc <- cambios_ref()
    paste0("productos (", numero(cc$subidas), " suben, ", numero(cc$bajadas),
           " bajan) frente a su precio anterior · ", etiqueta_ref())
  })

  output$ind_disponibilidad <- renderText({
    d <- disponibilidad()
    numero(sum(d$n[d$estado == "agotado"]))
  })
  output$ind_disponibilidad_nota <- renderText({
    d <- disponibilidad()
    paste0("productos según el sitio; ", numero(sum(d$n[d$estado == "no_observado"])),
           " no observados (no implica agotado); ", numero(sum(d$n[d$estado == "sin_dato"])),
           " sin dato del sitio · ", etiqueta_ref())
  })

  output$tabla_por_comercio <- renderDT({
    d <- por_comercio()
    validate(need(nrow(d) > 0, "No hay datos para los filtros elegidos."))
    tabla_dt(data.frame(Comercio = d$comercio, Productos = d$productos,
                        Observaciones = d$observaciones,
                        `Precio mínimo (COP)` = d$precio_min,
                        `Precio máximo (COP)` = d$precio_max, check.names = FALSE),
             colores = colores(), monedas = c("Precio mínimo (COP)", "Precio máximo (COP)"),
             dom = "t")
  })

  output$tabla_mediana_sub <- renderDT({
    d <- mediana_sub()
    validate(need(nrow(d) > 0, "No hay datos para los filtros elegidos."))
    tabla_dt(data.frame(`Subcategoría` = d$subcategoria, `Mediana (COP)` = d$mediana,
                        Observaciones = d$observaciones, check.names = FALSE),
             monedas = "Mediana (COP)", filas = 8)
  })

#Gráficos

  # Solo ofrecer las unidades que existen en la ejecución elegida
  observeEvent(ejecucion_ref(), {
    id <- ejecucion_ref()
    if (is.na(id)) return()
    unidades <- db_unidades_comparables(con, id)
    if (length(unidades) > 0) {
      actual <- isolate(input$g_unidad)
      updateRadioButtons(session, "g_unidad", choices = setNames(unidades, paste("por", ETIQUETA_POR[unidades])),
                         selected = if (actual %in% unidades) actual else unidades[1], inline = TRUE)
    }
  })

  output$g_evolucion <- renderHighchart({
    comps <- opciones()$comparables
    validate(need(nrow(comps) > 0, "No hay productos comparables cargados en la base."))
    id <- input$g_comparable
    validate(need(length(id) == 1 && id %in% comps$id_comparable, "Elija un producto comparable."))
    com <- comercios_elegidos()
    d <- consulta_segura(db_evolucion_comparable(con, id, com))
    validate(need(nrow(d) > 0, "Este producto no tiene precios para los comercios elegidos."))
    grafico_evolucion(d, comps$nombre[comps$id_comparable == id], colores(),
                      "Precio en COP en cada ejecución. Una serie por comercio.")
  }) |> bindCache(input$g_comparable, comercios_elegidos(), version_datos())

  output$g_unitario <- renderHighchart({
    id <- ejecucion_ref()
    validate(need(!is.na(id), "No hay una ejecución con datos en el periodo elegido."))
    unidad <- input$g_unidad
    validate(need(unidad %in% names(ETIQUETA_POR), "Elija una unidad."))
    com <- comercios_elegidos()
    d <- consulta_segura(db_precio_unitario(con, id, unidad, com))
    validate(need(nrow(d) > 0, paste("No hay productos comparables medidos en", unidad, "en esta ejecución.")))
    grafico_precio_unitario(d, unidad, colores(),
                            paste("Solo productos medidos en", unidad, "(no se mezclan unidades) ·", etiqueta_ref()))
  }) |> bindCache(ejecucion_ref(), input$g_unidad, comercios_elegidos(), version_datos())

  output$g_distribucion <- renderHighchart({
    f <- filtros()
    d <- consulta_segura(db_precios_para_distribucion(con, f))
    validate(need(nrow(d) > 0, "No hay precios para los filtros elegidos."))
    grafico_distribucion(d, colores(), paste("Precios en COP ·", etiqueta_periodo()))
  }) |> bindCache(filtros(), version_datos())

  output$g_mas_barato <- renderHighchart({
    id <- ejecucion_ref()
    validate(need(!is.na(id), "No hay una ejecución con datos en el periodo elegido."))
    com <- comercios_elegidos()
    d <- consulta_segura(db_veces_mas_barato(con, id, com))
    validate(need(nrow(d) > 0, "No hay comparables con precio en al menos dos comercios en esta ejecución."))
    todos <- if (length(com) > 0) com else opciones()$comercios
    d <- merge(data.frame(comercio = todos), d, all.x = TRUE)
    d$veces[is.na(d$veces)] <- 0
    d <- d[order(-d$veces), ]
    grafico_mas_barato(d, nrow(opciones()$comparables), colores(),
                       paste("Empates cuentan para todos los comercios empatados ·", etiqueta_ref()))
  }) |> bindCache(ejecucion_ref(), comercios_elegidos(), version_datos())

#Tabla de productos

  output$titulo_tabla <- renderText({
    paste0("Productos filtrados: ", numero(nrow(productos())), " filas · ", etiqueta_periodo())
  })

  output$tabla_productos <- renderDT({
    d <- productos()
    validate(need(nrow(d) > 0, "No hay productos para los filtros elegidos. Pruebe quitando algún filtro."))
    tabla <- data.frame(
      Comercio = d$comercio,
      Nombre = d$nombre,
      Marca = d$marca,
      `Presentación` = ifelse(is.na(d$contenido_num), "sin dato",
                              paste(numero(d$contenido_num), d$unidad_medida)),
      `Precio (COP)` = d$precio,
      `Precio unitario (COP)` = round(d$precio_unitario, 1),
      `Por` = ifelse(is.na(d$unidad_medida), "", unname(ETIQUETA_POR[d$unidad_medida])),
      `Promoción` = ifelse(is.na(d$es_promocion), "Sin dato", ifelse(d$es_promocion == 1, "Sí", "No")),
      Disponibilidad = unname(ETIQUETA_ESTADO[d$estado_disponibilidad]),
      `Fecha de consulta` = fecha_corta(d$fecha_hora_consulta),
      Anuncio = enlace(d$url_producto),
      check.names = FALSE
    )
    tabla_dt(tabla, colores = colores(), monedas = "Precio (COP)", filas = 15,
             escapar = setdiff(names(tabla), "Anuncio")) |>
      formatRound("Precio unitario (COP)", digits = 1, mark = ".", dec.mark = ",")
  })

  output$descargar_csv <- downloadHandler(
    filename = function() paste0("productos_filtrados_", format(Sys.Date(), "%Y%m%d"), ".csv"),
    content = function(archivo) {
      utils::write.csv(productos(), archivo, row.names = FALSE, na = "", fileEncoding = "UTF-8")
    }
  )

#Buscador (Taller 4)

  output$aviso_indice <- renderUI({
    if (is.null(indice())) {
      div(class = "alert alert-warning",
          "El buscador no está disponible: no se encontraron los objetos precalculados (objetos/indice_texto.rds).")
    }
  })

  consulta_b <- debounce(reactive(input$b_consulta), 500)

  observeEvent(input$b_original, updateCheckboxInput(session, "b_sin_corregir", value = TRUE))

  preparada <- reactive({
    idx <- indice()
    req(!is.null(idx))
    q <- validar_busqueda(consulta_b())
    if (is.null(q)) return(list(estado = "invalida"))
    if (!nzchar(q)) return(list(estado = "vacia"))
    p <- preparar_consulta(q, idx, corregir = !isTRUE(input$b_sin_corregir))
    if (isTRUE(p$vacia)) return(list(estado = "sin_terminos", prep = p))
    list(estado = "ok", prep = p)
  })

  estrategias_elegidas <- reactive({
    e <- intersect(input$b_estrategias, unname(ESTRATEGIAS))
    validate(need(length(e) >= 1, "Elija al menos una estrategia."),
             need(length(e) <= 2, "Elija como máximo dos estrategias para verlas lado a lado."))
    e
  })

  # Los filtros del panel lateral se aplican sobre el último precio de cada anuncio
  permitidos_b <- reactive({
    a <- anuncios()
    op <- opciones()
    ok <- rep(TRUE, nrow(a))
    com <- comercios_elegidos()
    if (length(com) > 0) ok <- ok & a$comercio %in% com
    sub <- solo_permitidos(input$f_subcategoria, op$subcategorias)
    if (length(sub) > 0) ok <- ok & a$subcategoria_estandar %in% sub
    mar <- solo_permitidos(input$f_marca, op$marcas)
    if (length(mar) > 0) ok <- ok & a$marca_estandarizada %in% mar
    precio <- suppressWarnings(as.numeric(input$f_precio))
    if (length(precio) == 2 && !anyNA(precio)) ok <- ok & a$precio_cop >= precio[1] & a$precio_cop <= precio[2]
    if (isTRUE(input$f_promo)) ok <- ok & a$es_promocion %in% 1
    if (isTRUE(input$f_comparables)) ok <- ok & a$comparable %in% 1
    tem <- solo_permitidos(input$f_tema, op$temas$id_tema)
    if (length(tem) > 0) ok <- ok & as.character(a$id_tema) %in% tem
    ok[is.na(ok)] <- FALSE
    a$id_anuncio[ok]
  })

  resultados_busqueda <- function(estrategia) {
    pq <- preparada()
    req(pq$estado == "ok")
    n <- suppressWarnings(as.integer(input$b_n))
    if (is.na(n) || !(n %in% c(5L, 10L, 20L))) n <- 10L
    t0 <- Sys.time()
    r <- buscar(pq$prep, indice(), estrategia, n = n, permitidos = permitidos_b())
    segundos <- as.numeric(difftime(Sys.time(), t0, units = "secs"))
    d <- merge(r, anuncios(), by = "id_anuncio", all.x = TRUE, sort = FALSE)
    list(d = d[order(d$posicion), , drop = FALSE], segundos = segundos)
  }

  tabla_busqueda <- function(d) {
    relevante <- d$puntaje >= 0.5 * max(d$puntaje)
    barato <- marcar_mas_barato(d$precio_unitario_texto, d$unidad_precio, relevante)
    por <- ifelse(is.na(d$unidad_precio), "", paste("por", d$unidad_precio))
    tabla <- data.frame(
      `#` = d$posicion, Puntaje = round(d$puntaje, 3), Comercio = d$comercio, Anuncio = d$nombre,
      Marca = ifelse(is.na(d$marca), "sin dato", d$marca),
      `Presentación` = ifelse(is.na(d$presentacion_extraida), "sin dato", d$presentacion_extraida),
      `Precio (COP)` = d$precio_cop, `Fecha del precio` = fecha_corta(d$fecha_hora_consulta),
      `Precio por unidad (COP)` = round(d$precio_unitario_texto, 1), Unidad = por,
      `Menor precio por unidad` = ifelse(barato, paste("\u2605 más barato", por), ""),
      Enlace = enlace(d$url_producto), check.names = FALSE)
    tabla_dt(tabla, colores = colores(), monedas = "Precio (COP)", filas = 20, seleccion = "single",
             escapar = setdiff(names(tabla), "Enlace"), dom = "t", ordering = FALSE) |>
      formatRound("Precio por unidad (COP)", digits = 1, mark = ".", dec.mark = ",") |>
      formatStyle("Menor precio por unidad", fontWeight = "bold", color = "#9A6700")
  }

  output$b_aviso <- renderUI({
    if (is.null(indice())) return(NULL)
    pq <- preparada()
    switch(pq$estado,
           vacia = div(class = "alert alert-info small mb-2",
                       "Escriba lo que busca, por ejemplo «jarabe para la tos» o «loratadina 10 mg x 10»."),
           invalida = div(class = "alert alert-danger small mb-2", sprintf(
             "La consulta no es válida: use hasta %d caracteres (letras, números, espacios y . , + & %% ' / -).",
             LARGO_MAXIMO_BUSQUEDA)),
           sin_terminos = div(class = "alert alert-warning small mb-2",
                              "La consulta solo tiene palabras vacías (de, la, el...). Agregue el producto que busca."),
           ok = {
             p <- pq$prep
             div(class = "small mb-2", strong("Se buscó: "), code(p$corregida),
                 if (p$hubo_correccion) {
                   tagList(" · se corrigió ",
                           paste0("«", p$cambios$original, "» \u2192 «", p$cambios$corregida, "»", collapse = ", "),
                           " · ", actionLink("b_original", "Buscar el texto original"))
                 } else if (isTRUE(input$b_sin_corregir)) " (texto original, sin corrección)")
           })
  })

  output$b_resultados <- renderUI({
    req(!is.null(indice()))
    pq <- preparada()
    req(pq$estado == "ok")
    e <- estrategias_elegidas()
    etiquetas <- names(ESTRATEGIAS)[match(e, ESTRATEGIAS)]
    tarjetas <- lapply(seq_along(e), function(i) {
      card(full_screen = TRUE, card_header(etiquetas[i]),
           uiOutput(paste0("b_info_", i)), DTOutput(paste0("b_tabla_", i)))
    })
    do.call(layout_columns, c(list(col_widths = if (length(e) == 2) c(6, 6) else 12), tarjetas))
  })

  lapply(1:2, function(i) {
    res_i <- reactive({
      e <- estrategias_elegidas()
      req(length(e) >= i)
      resultados_busqueda(e[i])
    })
    output[[paste0("b_info_", i)]] <- renderUI({
      r <- res_i()
      if (nrow(r$d) == 0) {
        return(div(class = "alert alert-warning small",
                   "Ningún anuncio es relevante para esta consulta con los filtros elegidos.",
                   "Revise la ortografía, use el nombre del producto o quite algún filtro."))
      }
      p(class = "small text-muted mb-1", sprintf("%d resultados · tiempo de respuesta: %.3f s", nrow(r$d), r$segundos))
    })
    output[[paste0("b_tabla_", i)]] <- renderDT({
      r <- res_i()
      req(nrow(r$d) > 0)
      tabla_busqueda(r$d)
    })
    observeEvent(input[[paste0("b_tabla_", i, "_rows_selected")]], {
      fila <- input[[paste0("b_tabla_", i, "_rows_selected")]]
      r <- res_i()
      if (length(fila) == 1 && fila <= nrow(r$d)) {
        updateSelectizeInput(session, "e_anuncio", choices = lista_anuncios(),
                             selected = r$d$id_anuncio[fila], server = TRUE)
        nav_select("pagina", "equivalentes")
      }
    })
  })

#Equivalentes (Taller 4)

  lista_anuncios <- reactive({
    a <- anuncios()
    req(nrow(a) > 0)
    setNames(a$id_anuncio, paste0(a$comercio, " · ", a$nombre,
                                  ifelse(is.na(a$presentacion_extraida), "", paste0(" (", a$presentacion_extraida, ")"))))
  })

  observeEvent(lista_anuncios(), {
    updateSelectizeInput(session, "e_anuncio", choices = lista_anuncios(),
                         selected = isolate(input$e_anuncio), server = TRUE)
  })

  equivalentes <- reactive({
    version_pares()
    id <- input$e_anuncio
    req(length(id) == 1, nzchar(id))
    eq <- consulta_segura(db_equivalentes(con, id))
    if (nrow(eq) == 0) return(eq)
    d <- merge(eq, anuncios(), by.x = "id_equivalente", by.y = "id_anuncio", all.x = TRUE, sort = FALSE)
    d[order(-d$puntaje), , drop = FALSE]
  })

  output$e_metodo <- renderUI({
    version_pares()
    m <- tryCatch(db_metodo_emparejamiento(con), error = function(e) data.frame())
    if (nrow(m) == 0) return(p(class = "small text-muted", "Todavía no hay emparejamientos calculados."))
    div(class = "small text-muted",
        p(strong("Método: "), m$metodo[1], "."),
        p(strong("Umbral de similitud: "), m$umbral[1], ". Antes del texto se exige la misma marca, contenido,",
          "número de unidades, principio activo, concentración, sabor, población y variante (noche, día, forte...)."),
        p("El EAN, el registro INVIMA, el SKU y la correspondencia manual no entran al método;",
          "la columna EAN solo sirve para evaluarlo."))
  })

  output$e_ficha <- renderUI({
    id <- input$e_anuncio
    req(length(id) == 1, nzchar(id))
    a <- anuncios()
    f <- a[a$id_anuncio == id, ]
    req(nrow(f) == 1)
    card(
      card_header(paste(f$comercio, "·", f$nombre)),
      layout_column_wrap(
        width = "220px", fill = FALSE,
        value_box(title = "Último precio observado", value = cop(f$precio_cop),
                  p(class = "small mb-0", fecha_corta(f$fecha_hora_consulta))),
        value_box(title = "Precio por unidad de contenido",
                  value = if (is.na(f$precio_unitario_texto)) "sin dato" else cop(f$precio_unitario_texto),
                  p(class = "small mb-0", if (is.na(f$unidad_precio)) "" else paste("por", f$unidad_precio))),
        value_box(title = "Marca y presentación extraídas", value = if (is.na(f$marca)) "sin dato" else f$marca,
                  p(class = "small mb-0", paste(c(f$presentacion_extraida, f$variante)[!is.na(c(f$presentacion_extraida, f$variante))],
                                                collapse = " · "))),
        value_box(title = "Tema", value = if (is.na(f$tema)) "sin tema" else f$tema, theme = "secondary")
      ),
      p(class = "mb-0", HTML(enlace(f$url_producto, "Ver el anuncio en el sitio")))
    )
  })

  output$e_tabla <- renderDT({
    d <- equivalentes()
    validate(need(nrow(d) > 0, paste(
      "El método no propone equivalentes para este anuncio: en los otros comercios no hay un anuncio con la",
      "misma marca, contenido, unidades y variante, o el parecido del texto quedó por debajo del umbral.")))
    tabla <- data.frame(
      Comercio = d$comercio, Anuncio = d$nombre, Puntaje = round(d$puntaje, 3),
      Estado = d$estado, `Decidió` = unname(ETIQUETA_FUENTE_ESTADO[d$fuente_estado]),
      `Precio (COP)` = d$precio_cop, `Fecha del precio` = fecha_corta(d$fecha_hora_consulta),
      `Precio por unidad (COP)` = round(d$precio_unitario_texto, 1),
      Unidad = ifelse(is.na(d$unidad_precio), "", paste("por", d$unidad_precio)),
      `EAN (solo evaluación)` = ifelse(is.na(d$coincide_ean), "sin dato", ifelse(d$coincide_ean == 1, "coincide", "distinto")),
      Enlace = enlace(d$url_producto), id_par = d$id_par, check.names = FALSE)
    tabla_dt(tabla, colores = colores(), monedas = "Precio (COP)", seleccion = "single", dom = "t",
             escapar = setdiff(names(tabla), "Enlace"),
             columnDefs = list(list(visible = FALSE, targets = ncol(tabla) - 1))) |>
      formatRound("Precio por unidad (COP)", digits = 1, mark = ".", dec.mark = ",") |>
      formatStyle("Estado", fontWeight = "bold",
                  color = styleEqual(c("validada", "rechazada", "propuesta"), c("#1E7B34", "#B42318", "#555555")))
  })

  cambiar_estado <- function(estado) {
    d <- equivalentes()
    fila <- input$e_tabla_rows_selected
    if (length(fila) != 1 || fila > nrow(d)) {
      showNotification("Primero seleccione un equivalente en la tabla.", type = "warning")
      return(invisible(FALSE))
    }
    ok <- tryCatch({
      db_actualizar_estado_par(con, d$id_par[fila], estado, "app")
      TRUE
    }, error = function(e) {
      showNotification(paste("No se pudo guardar el cambio:", conditionMessage(e)), type = "error")
      FALSE
    })
    if (ok) {
      version_pares(version_pares() + 1)
      showNotification(paste("Emparejamiento marcado como", estado), type = "message")
    }
  }
  observeEvent(input$e_validar, cambiar_estado("validada"))
  observeEvent(input$e_rechazar, cambiar_estado("rechazada"))
  observeEvent(input$e_propuesta, cambiar_estado("propuesta"))

  output$e_grupos <- renderUI({
    g <- grupos_canasta()
    p(class = "small mb-2", strong(length(unique(g$id_grupo))),
      "productos nuevos tienen emparejamientos validados en los tres comercios y ya se pueden agregar a la Canasta.")
  })

  output$e_cobertura <- renderDT({
    version_pares()
    d <- consulta_segura(db_resumen_emparejamientos(con))
    validate(need(nrow(d) > 0, "Todavía no hay emparejamientos calculados."))
    tabla_dt(data.frame(`Comercio A` = d$comercio_a, `Comercio B` = d$comercio_b, Estado = d$estado,
                        Pares = d$pares, check.names = FALSE), dom = "t", ordering = FALSE)
  })

#Temas (Taller 4)

  output$t_grafico <- renderHighchart({
    a <- anuncios()
    t <- opciones()$temas
    validate(need(nrow(t) > 0 && any(!is.na(a$id_tema)), "Todavía no hay temas calculados."))
    grafico_temas(a, t, colores())
  })

  output$t_tabla <- renderDT({
    a <- anuncios()
    t <- opciones()$temas
    validate(need(nrow(t) > 0, "Todavía no hay temas calculados."))
    por_com <- vapply(t$id_tema, function(k) {
      x <- table(a$comercio[a$id_tema %in% k])
      paste(names(x), x, sep = ": ", collapse = " · ")
    }, character(1))
    mediana <- vapply(t$id_tema, function(k) stats::median(a$precio_cop[a$id_tema %in% k], na.rm = TRUE), numeric(1))
    tabla_dt(data.frame(Tema = t$id_tema, Nombre = t$nombre, `Términos más representativos` = t$terminos,
                        Anuncios = t$n_anuncios, `Por comercio` = por_com, `Precio mediano (COP)` = mediana,
                        Ejemplos = gsub(" || ", " · ", t$ejemplos, fixed = TRUE), check.names = FALSE),
             monedas = "Precio mediano (COP)", filas = 20)
  })

  output$t_cruce <- renderDT({
    a <- anuncios()
    com <- input$t_comercio
    req(length(com) == 1, com %in% a$comercio)
    d <- a[a$comercio == com & !is.na(a$id_tema), ]
    validate(need(nrow(d) > 0, "No hay anuncios con tema en este comercio."))
    x <- as.data.frame.matrix(table(d$categoria_comercio, paste0("T", d$id_tema)))
    x <- x[, order(as.integer(sub("T", "", names(x)))), drop = FALSE]
    tabla <- data.frame(`Subcategoría del comercio` = rownames(x), x, Total = rowSums(x),
                        check.names = FALSE, stringsAsFactors = FALSE)
    tabla_dt(tabla, filas = 25)
  })

#Cambios de precio

  par_ejecuciones <- reactive({
    ids <- opciones()$ejecuciones$id_ejecucion
    ej <- opciones()$ejecuciones
    a <- input$c_anterior
    b <- input$c_reciente
    req(length(a) == 1, length(b) == 1)
    validate(need(length(ids) >= 2, "Se necesitan al menos dos ejecuciones con datos para comparar."))
    validate(need(a %in% ids && b %in% ids, "Elija dos ejecuciones de la lista."))
    validate(need(a != b, "Elija dos ejecuciones distintas."))
    # siempre de la más antigua a la más reciente
    if (ej$fecha_inicio[ej$id_ejecucion == a] > ej$fecha_inicio[ej$id_ejecucion == b]) c(b, a) else c(a, b)
  })

  comparacion <- reactive({
    p <- par_ejecuciones()
    consulta_segura(db_comparar_ejecuciones(con, p[1], p[2]))
  }) |> bindCache(par_ejecuciones(), version_datos())

  nota_comparacion <- reactive({
    p <- par_ejecuciones()
    paste("productos · de", p[1], "a", p[2])
  })
  contar_tipo <- function(tipo) numero(sum(comparacion()$tipo == tipo))

  output$c_suben <- renderText(contar_tipo("sube"))
  output$c_suben_nota <- renderText(nota_comparacion())
  output$c_bajan <- renderText(contar_tipo("baja"))
  output$c_bajan_nota <- renderText(nota_comparacion())
  output$c_nuevos <- renderText(contar_tipo("nuevo"))
  output$c_nuevos_nota <- renderText(nota_comparacion())
  output$c_no_obs <- renderText(contar_tipo("no_observado"))
  output$c_no_obs_nota <- renderText(nota_comparacion())

  output$tabla_cambios <- renderDT({
    d <- comparacion()
    d <- d[d$tipo %in% input$c_tipos, ]
    validate(need(nrow(d) > 0, "No hay productos de los tipos elegidos entre estas dos ejecuciones."))
    umbral <- input$c_umbral
    tabla <- data.frame(
      Comercio = d$comercio,
      Producto = d$nombre,
      Cambio = unname(ETIQUETA_TIPO[d$tipo]),
      `Precio anterior (COP)` = d$precio_anterior,
      `Precio reciente (COP)` = d$precio_reciente,
      `Diferencia (COP)` = d$diferencia,
      `Variación (%)` = d$variacion_pct,
      Anuncio = enlace(d$url),
      grande = as.integer(!is.na(d$variacion_pct) & abs(d$variacion_pct) >= umbral),
      check.names = FALSE
    )
    tabla_dt(tabla, colores = colores(), filas = 15,
             monedas = c("Precio anterior (COP)", "Precio reciente (COP)", "Diferencia (COP)"),
             escapar = setdiff(names(tabla), "Anuncio"),
             order = list(list(6, "desc")),
             columnDefs = list(list(visible = FALSE, targets = ncol(tabla) - 1))) |>
      formatStyle(setdiff(names(tabla), c("Comercio", "grande")), valueColumns = "grande",
                  backgroundColor = styleEqual(1, "#FFE69C")) |>
      formatStyle("Variación (%)", valueColumns = "grande", fontWeight = styleEqual(1, "bold")) |>
      formatRound("Variación (%)", digits = 1, mark = ".", dec.mark = ",")
  })

#Canasta

  # Taller 4: productos con emparejamientos validados en los tres comercios
  grupos_canasta <- reactive({
    version_pares()
    version_datos()
    vacio <- data.frame(id_grupo = character(0), nombre = character(0), id_anuncio = character(0),
                        comercio = character(0), sku_comercio = character(0))
    pv <- tryCatch(db_pares_validados(con), error = function(e) data.frame())
    g <- grupos_validados(pv, opciones()$comercios)
    if (nrow(g) == 0) return(vacio)
    a <- anuncios()
    i <- match(g$id_anuncio, a$id_anuncio)
    g$sku_comercio <- a$sku_comercio[i]
    g <- g[!is.na(g$sku_comercio), ]
    if (nrow(g) == 0) return(vacio)
    i <- match(g$id_anuncio, a$id_anuncio)
    primero <- tapply(a$nombre[i], g$id_grupo, function(z) z[1])
    g$nombre <- paste("Emparejado:", unname(primero[g$id_grupo]))
    # los 8 comparables ya están en la lista; no se repiten
    es_comp <- tapply(!is.na(a$id_producto_comun[i]), g$id_grupo, all)
    g[!(g$id_grupo %in% names(es_comp)[es_comp]), c("id_grupo", "nombre", "id_anuncio", "comercio", "sku_comercio")]
  })

  productos_canasta <- reactive({
    comps <- opciones()$comparables
    g <- grupos_canasta()
    rbind(data.frame(id = comps$id_comparable, nombre = comps$nombre, stringsAsFactors = FALSE),
          unique(data.frame(id = g$id_grupo, nombre = g$nombre, stringsAsFactors = FALSE)))
  })

  observeEvent(productos_canasta(), {
    pc <- productos_canasta()
    updateSelectizeInput(session, "k_productos", choices = setNames(pc$id, pc$nombre),
                         selected = isolate(input$k_productos))
  })

  output$k_cantidades <- renderUI({
    pc <- productos_canasta()
    ids <- solo_permitidos(input$k_productos, pc$id)
    if (length(ids) == 0) {
      return(p(class = "text-muted small", "Elija productos para indicar la cantidad de cada uno."))
    }
    lapply(ids, function(id) {
      control <- paste0("k_cant_", id)
      anterior <- isolate(input[[control]])
      numericInput(control, paste("Cantidad:", pc$nombre[pc$id == id][1]),
                   value = if (is.null(anterior)) 1 else anterior, min = 1, max = 50, step = 1)
    })
  })

  canasta <- reactive({
    pc <- productos_canasta()
    ids <- solo_permitidos(input$k_productos, pc$id)
    validate(need(length(ids) > 0, "Elija al menos un producto comparable o emparejado para armar la canasta."))
    cantidades <- lapply(ids, function(id) input[[paste0("k_cant_", id)]])
    req(!any(vapply(cantidades, is.null, logical(1))))
    cantidades <- suppressWarnings(as.numeric(unlist(cantidades)))
    validate(need(all(!is.na(cantidades) & cantidades >= 1 & cantidades <= 50 &
                        cantidades == round(cantidades)),
                  "Las cantidades deben ser números enteros entre 1 y 50."))
    ej <- input$k_ejecucion
    validate(need(length(ej) == 1 && ej %in% opciones()$ejecuciones$id_ejecucion,
                  "Elija una ejecución."))
    ids_comp <- ids[ids %in% opciones()$comparables$id_comparable]
    ids_emp <- setdiff(ids, ids_comp)
    g <- grupos_canasta()
    precios <- rbind(
      if (length(ids_comp) > 0) consulta_segura(db_precios_canasta(con, ej, ids_comp)),
      if (length(ids_emp) > 0) consulta_segura(db_precios_canasta_emparejados(con, ej, g[g$id_grupo %in% ids_emp, ]))
    )
    validate(need(!is.null(precios) && nrow(precios) > 0, "No hay precios de estos productos en la ejecución elegida."))
    calcular_canasta(precios, data.frame(id_comparable = ids, cantidad = cantidades))
  })

  nota_canasta <- reactive(texto_ejecucion(input$k_ejecucion))

  output$k_minimo <- renderText({
    k <- canasta()
    if (is.na(k$costo_minimo)) "No se puede calcular" else cop(k$costo_minimo)
  })
  output$k_minimo_nota <- renderText({
    k <- canasta()
    if (is.na(k$costo_minimo)) return("algún producto no está disponible en ningún comercio")
    paste("comprando cada producto donde es más barato ·", nota_canasta())
  })

  output$k_mejor <- renderText({
    k <- canasta()
    if (is.na(k$mejor_comercio)) "Ningún comercio tiene todo" else k$mejor_comercio
  })
  output$k_mejor_nota <- renderText({
    k <- canasta()
    if (is.na(k$mejor_comercio)) return("revise la tabla para ver qué falta en cada uno")
    paste("total", cop(k$mejor_total), "·", nota_canasta())
  })

  output$k_ahorro <- renderText({
    k <- canasta()
    if (is.na(k$ahorro)) "sin dato" else cop(k$ahorro)
  })
  output$k_ahorro_nota <- renderText({
    k <- canasta()
    if (is.na(k$ahorro)) return("se necesita al menos un comercio con todos los productos")
    paste("frente a comprar todo en", k$mejor_comercio)
  })

  output$k_tabla_comercios <- renderDT({
    k <- canasta()$por_comercio
    tabla_dt(data.frame(
      Comercio = k$comercio,
      `Total (COP)` = ifelse(k$completa, cop(k$total), "No se calcula: faltan productos"),
      `Le faltan` = ifelse(k$completa, "", k$faltan),
      `Paga de más frente a combinar (COP)` = ifelse(k$completa, cop(k$ahorro_vs_minimo), ""),
      check.names = FALSE), colores = colores(), dom = "t", ordering = FALSE)
  })

  output$k_tabla_detalle <- renderDT({
    k <- canasta()$detalle
    tabla_dt(data.frame(
      Producto = k$comparable, Cantidad = k$cantidad,
      `Precio más bajo (COP)` = k$precio_min,
      `Dónde (empates con /)` = k$donde,
      `Subtotal (COP)` = k$subtotal, check.names = FALSE),
      monedas = c("Precio más bajo (COP)", "Subtotal (COP)"), dom = "t")
  })

#Actualización en segundo plano

  tarea <- ExtendedTask$new(function(sin_conexion, ruta_bd) {
    future_promise({
      if (!file.exists("scraper.R")) stop("No se encontró scraper.R en la carpeta de la aplicación.")
      source("scraper.R")
      source("db.R")
      source("validacion.R")
      source("actualizacion.R")
      r <- ejecutar_actualizacion(ruta_bd, sin_conexion = sin_conexion)
      # Taller 4: si entraron anuncios nuevos, se reconstruyen corpus, atributos,
      # índice, emparejamientos y temas (se conservan los estados revisados a mano).
      if (sum(r$comercios$nuevos, na.rm = TRUE) > 0) {
        r$texto <- tryCatch({
          source("texto.R")
          source("construir_objetos.R")
          construir_objetos(ruta_bd, completo = FALSE)
          "Se reconstruyeron los objetos de texto (buscador, emparejamientos y temas) con los anuncios nuevos."
        }, error = function(e) paste("No se reconstruyeron los objetos de texto:", conditionMessage(e)))
      } else {
        r$texto <- "No entraron anuncios nuevos: los objetos de texto no cambian (los precios se leen de la base)."
      }
      r
    }, seed = TRUE, globals = list(sin_conexion = sin_conexion, ruta_bd = ruta_bd))
  }) |> bind_task_button("actualizar")

  observeEvent(input$actualizar, {
    if (isTRUE(estado_global$actualizando)) {
      showNotification("Ya hay una actualización en curso. Espere a que termine.", type = "warning")
      return()
    }
    estado_global$actualizando <- TRUE
    estado_global$sesion <- session$token
    tarea$invoke(isTRUE(input$modo_sin_conexion), RUTA_BD)
  })

  session$onSessionEnded(function() {
    if (identical(estado_global$sesion, session$token)) estado_global$actualizando <- FALSE
  })

  observeEvent(tarea$status(), {
    st <- tarea$status()
    if (st %in% c("success", "error")) estado_global$actualizando <- FALSE
    if (st == "success") {
      actualizado(actualizado() + 1)   # invalida la caché y refresca todo
      r <- tarea$result()
      showNotification(sprintf("Actualización terminada: %s, estado %s.", r$id_ejecucion, r$estado),
                       type = if (r$estado == "COMPLETA") "message" else "warning", duration = 8)
    }
  })

  output$aviso_servidor <- renderUI({
    if (EN_SERVIDOR) {
      div(class = "alert alert-info small mt-3",
          "Está usando la versión publicada. Los comercios suelen bloquear las peticiones",
          "que vienen de estos servidores, por eso el modo sin conexión viene activado.",
          "Además, la plataforma no conserva los cambios en la base cuando reinicia la app.")
    }
  })

  output$estado_actualizacion <- renderUI({
    st <- tarea$status()
    if (st == "running") {
      return(div(class = "alert alert-secondary small mt-3",
                 "Consultando los comercios... puede seguir usando las otras páginas."))
    }
    if (st == "error") {
      motivo <- tryCatch({ tarea$result(); "" }, error = function(e) conditionMessage(e))
      return(div(class = "alert alert-danger small mt-3",
                 strong("La actualización no se completó. "), motivo))
    }
    if (st != "success") return(NULL)
    r <- tarea$result()
    fallo_red <- r$modo == "online" && all(r$comercios$estado == "FALLIDA")
    nuevas <- sum(r$comercios$insertadas)
    con_problema <- r$comercios[r$comercios$estado != "COMPLETA", ]
    tagList(
      div(class = paste("alert small mt-3", if (r$estado == "COMPLETA") "alert-success" else "alert-warning"),
          sprintf("Ejecución %s (%s): %s. Entraron %d observaciones nuevas a la base.",
                  r$id_ejecucion, modo_texto(r$modo), r$estado, nuevas),
          if (r$modo == "offline" && nuevas == 0) {
            p(class = "mb-0 mt-1", "Las copias de raw/ ya estaban en la base; no se duplicó nada.")
          }),
      if (nrow(con_problema) > 0) {
        div(class = "small mb-3",
            strong("Comercios con problemas:"),
            tags$ul(lapply(seq_len(nrow(con_problema)), function(i)
              tags$li(paste0(con_problema$comercio[i], " (", con_problema$estado[i], "): ",
                             con_problema$motivo[i])))))
      },
      if (length(r$notas) > 0) {
        div(class = "small text-muted mb-2", strong("Notas del marcado de comparables: "),
            paste(r$notas, collapse = " | "))
      },
      if (!is.null(r$texto)) div(class = "small text-muted mb-2", strong("Texto: "), r$texto),
      if (fallo_red) {
        div(class = "alert alert-danger small",
            strong("No fue posible obtener datos de ningún comercio desde este equipo o servidor. "),
            "Es común que los comercios bloqueen las plataformas de alojamiento.",
            "Active el modo sin conexión para reprocesar las copias de raw/.")
      }
    )
  })

  output$tabla_resumen_actualizacion <- renderDT({
    st <- tarea$status()
    validate(need(st == "success", switch(st,
      running = "Actualizando... el resumen aparecerá aquí al terminar.",
      error = "La última actualización no se completó; vea el mensaje a la izquierda.",
      "Todavía no se ha corrido una actualización en esta sesión.")))
    r <- tarea$result()$comercios
    tabla_dt(data.frame(
      Comercio = r$comercio, Estado = r$estado,
      Motivo = ifelse(is.na(r$motivo), "", r$motivo),
      `Productos recolectados` = r$recolectadas, `Válidos` = r$validas,
      Rechazados = r$rechazadas, `Insertados` = r$insertadas,
      `Productos nuevos` = r$nuevos, `Cambios de precio` = r$cambios_precio,
      `No observados` = r$no_observados,
      check.names = FALSE), colores = colores(), dom = "t")
  })

  output$tabla_ejecuciones <- renderDT({
    version_datos()
    d <- consulta_segura(db_historial_ejecuciones(con))
    validate(need(nrow(d) > 0, "No hay ejecuciones registradas."))
    tabla_dt(data.frame(`Ejecución` = d$id_ejecucion, Inicio = fecha_corta(d$fecha_inicio),
                        Modo = modo_texto(d$modo), Estado = d$estado,
                        `Comercios intentados` = d$comercios_intentados,
                        `Comercios con datos` = d$n_comercios,
                        Observaciones = d$n_observaciones, check.names = FALSE))
  })

  output$tabla_ejecuciones_comercio <- renderDT({
    version_datos()
    d <- consulta_segura(db_detalle_ejecuciones(con))
    validate(need(nrow(d) > 0, "No hay ejecuciones registradas."))
    tabla_dt(data.frame(`Ejecución` = d$id_ejecucion, Comercio = d$comercio,
                        Inicio = fecha_corta(d$fecha_inicio), Estado = d$estado,
                        Modo = modo_texto(d$modo), Registros = d$registros_obtenidos,
                        Rechazadas = d$n_rechazadas, Insertadas = d$n_insertadas,
                        Nuevos = d$n_nuevos, `Cambios de precio` = d$n_cambios,
                        `No observados` = d$n_no_observados, Detalle = d$detalle,
                        check.names = FALSE), colores = colores())
  })

  output$tabla_rechazos <- renderDT({
    version_datos()
    d <- consulta_segura(db_rechazos(con))
    validate(need(nrow(d) > 0, "No hay observaciones rechazadas."))
    tabla_dt(data.frame(`Ejecución` = d$id_ejecucion, Comercio = d$comercio, SKU = d$sku_comercio,
                        Nombre = d$producto_nombre_original, `Precio (COP)` = d$precio_cop,
                        `Fecha de consulta` = fecha_corta(d$fecha_hora_consulta),
                        Motivo = d$motivo, check.names = FALSE),
             colores = colores(), monedas = "Precio (COP)")
  })

  output$tabla_correcciones <- renderDT({
    version_datos()
    d <- consulta_segura(db_correcciones(con))
    validate(need(nrow(d) > 0, "No hay correcciones registradas."))
    tabla_dt(data.frame(Fecha = d$fecha, Tabla = d$tabla, Registro = d$id_registro, Campo = d$campo,
                        `Valor anterior` = d$valor_anterior, `Valor nuevo` = d$valor_nuevo,
                        Motivo = d$motivo, check.names = FALSE))
  })
}
