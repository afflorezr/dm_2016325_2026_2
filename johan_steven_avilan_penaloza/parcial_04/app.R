# app.R — Comparador de precios (Taller 2, ampliado en el Taller 4)
# Interfaz. No contiene SQL: todas las consultas están en db.R y las funciones
# de texto (buscador, emparejamiento, temas) en texto.R.
# Taller 4: pestañas Buscador, Equivalentes y Temas; la canasta incluye los
# productos emparejados automáticamente y validados en los tres comercios.

library(shiny)
library(bslib)
library(DT)
library(highcharter)
library(DBI)
library(promises)
library(future)

source("db.R")
source("texto.R")

# Las actualizaciones corren en un proceso aparte para no bloquear la app.
plan(multisession, workers = 2)

# Tarea en segundo plano: reutiliza el scraper del Taller 1 (scraper.R); no se
# copia dentro de la aplicación. modo: "online" consulta los sitios;
# "offline" reprocesa las copias crudas de raw/.
crear_tarea <- function(modo) {
  ExtendedTask$new(function() {
    future_promise({
      source("scraper.R")
      ejecutar_recoleccion(".", modo = modo)
    })
  })
}

con <- abrir_db()
onStop(function() cerrar_db(con))

opc  <- opciones_filtros(con)
comp <- lista_comparables(con)
# Objetos de texto precalculados (objetos_texto.rds): no se reconstruyen en cada
# búsqueda; solo si la base tiene anuncios nuevos (ver cargar_objetos_texto).
OBJ_TEXTO <- cargar_objetos_texto(con)
prod_canasta <- lista_productos_canasta(con)
nombres_comp <- setNames(prod_canasta$producto, as.character(prod_canasta$id_comparable))
opciones_canasta <- function(pc) {
  g <- ifelse(pc$origen == "comparable", "Comparables (Taller 1)",
              "Emparejamiento automático (validado en los 3 comercios)")
  lapply(split(setNames(pc$id_comparable, pc$producto), g), as.list)
}
temas_lista <- lista_temas(con)
unidades     <- unidades_comparables(con)
fechas_cmp   <- fechas_canasta(con)
fechas       <- opc$fechas

# ---- Utilidades de presentación ----------------------------------------

fmt_n   <- function(x) format(x, big.mark = ".", decimal.mark = ",", scientific = FALSE, trim = TRUE)
fmt_cop <- function(x) ifelse(is.na(x), "—", paste0("$", fmt_n(round(x))))
esc     <- function(x) ifelse(is.na(x), "", htmltools::htmlEscape(as.character(x)))
enlace_html <- function(url) {
  ifelse(is.na(url) | !nzchar(url), "",
         sprintf('<a href="%s" target="_blank" rel="noopener noreferrer">ver anuncio</a>',
                 htmltools::htmlEscape(url, attribute = TRUE)))
}
idioma_dt <- list(search = "Buscar:", lengthMenu = "Mostrar _MENU_ filas",
                  info = "Mostrando _START_ a _END_ de _TOTAL_ filas",
                  infoEmpty = "Sin filas", zeroRecords = "Sin resultados",
                  emptyTable = "Sin datos",
                  paginate = list(previous = "Anterior", `next` = "Siguiente"))

# ---- Identidad visual -----------------------------------------------------
# Paleta de baja saturación: conserva la distinción entre comercios, pero
# evita colores demasiado intensos en filtros, gráficos y tablas.

mezclar_blanco <- function(hex, proporcion = 0.30) {
  rgb <- grDevices::col2rgb(hex)
  rgb_suave <- rgb + (255 - rgb) * proporcion
  grDevices::rgb(rgb_suave[1, ] / 255, rgb_suave[2, ] / 255,
                 rgb_suave[3, ] / 255)
}

# Suaviza los colores definidos en db.R sin cambiar los nombres.
COLORES_COMERCIO <- vapply(
  COLORES_COMERCIO, mezclar_blanco, character(1), proporcion = 0.22
)

chip_comercio <- function(x) {
  col <- unname(COLORES_COMERCIO[as.character(x)])
  ifelse(is.na(col), esc(x),
         sprintf('<span class="punto-comercio" style="background:%s"></span>%s', col, esc(x)))
}

tema_app <- bs_theme(
  version = 5,
  preset = "flatly",
  primary = "#5F8195",
  secondary = "#A98270",
  success = "#718B7D",
  info = "#7896A5",
  warning = "#B18D68",
  danger = "#B27C72",
  bg = "#F6F8F9",
  fg = "#35434B",
  base_font = font_collection("Segoe UI", "system-ui", "Roboto", "Helvetica Neue", "Arial", "sans-serif"),
  "font-size-base" = "0.94rem"
) |>
  bs_add_rules("
    :root {
      --app-bg: #f6f8f9;
      --app-surface: #ffffff;
      --app-ink: #35434b;
      --app-muted: #687780;
      --app-border: #e1e7ea;
      --app-accent: #5f8195;
      --app-warm: #b58c78;
      --app-blue-soft: #edf3f6;
      --app-warm-soft: #f5eeea;
    }

    body {
      background: var(--app-bg);
      color: var(--app-ink);
      font-variant-numeric: tabular-nums;
    }

    /* Barra superior clara, con texto azul grisáceo */
    .navbar {
      background: #e8eff3;
      border-bottom: 1px solid #d9e3e8;
      box-shadow: 0 2px 8px rgba(48, 68, 80, .045);
    }

    .navbar-brand {
      color: #3f6073 !important;
      font-weight: 650;
      letter-spacing: -.015em;
    }

    .navbar .navbar-text {
      color: #607581 !important;
      opacity: 1 !important;
      font-weight: 500;
      font-size: .78rem;
      text-shadow: none;
    }

    .navbar .navbar-text span { color: inherit !important; }

    .navbar .nav-link {
      color: #526d7c !important;
      font-weight: 550;
      border-radius: 7px;
      margin: 0 2px;
    }

    .navbar .nav-link:hover {
      color: #36576b !important;
      background: rgba(95, 129, 149, .09);
    }

    .navbar .nav-link.active {
      color: #36576b !important;
      background: #dce7ed;
      box-shadow: inset 0 -2px 0 #7896a5;
    }

    .container-fluid { max-width: 1680px; }

    .sidebar {
      background: #f0f4f6;
      border-right: 1px solid #e1e8ec;
    }

    .sidebar h2, .sidebar h3, .sidebar h4 {
      color: #4e7185;
      font-weight: 650;
    }

    .form-label, .control-label {
      color: #566873;
      font-weight: 550;
      font-size: .88rem;
    }

    .form-control, .form-select, .selectize-input {
      border-color: #d9e2e7;
      border-radius: 7px;
      box-shadow: none;
      background-color: #fff;
    }

    .form-control:focus, .form-select:focus, .selectize-input.focus {
      border-color: #91adbd;
      box-shadow: 0 0 0 .15rem rgba(95, 129, 149, .13);
    }

    .card {
      background: var(--app-surface);
      border: 1px solid var(--app-border);
      border-radius: 11px;
      box-shadow: 0 2px 8px rgba(48, 68, 80, .035);
      overflow: hidden;
    }

    .card-header {
      background: #f0f4f6;
      color: #4e6d7f;
      font-weight: 650;
      border-bottom: 1px solid #e4eaed;
      padding: 13px 16px;
    }

    .card-body { padding: 16px; }

    .card-footer {
      background: #faf7f5;
      border-top: 1px solid #eee7e2;
      color: var(--app-muted);
      font-size: .78rem;
      padding: 10px 16px;
    }

    .bslib-value-box {
      background: #fff !important;
      color: #35434b !important;
      border: 1px solid #e1e7ea;
      border-top: 2px solid #91aab8;
      border-radius: 11px;
      box-shadow: 0 2px 7px rgba(48, 68, 80, .03);
    }

    .bslib-value-box .value-box-title {
      color: #687780 !important;
      font-size: .78rem;
      font-weight: 550;
    }

    .bslib-value-box .value-box-value {
      color: #4e7185 !important;
      font-weight: 650;
      letter-spacing: -.02em;
    }

    .bslib-value-box .value-box-showcase,
    .bslib-value-box .value-box-showcase * {
      color: #b58c78 !important;
    }

    .btn-primary {
      background: #5f8195;
      border-color: #5f8195;
      color: #fff;
    }

    .btn-primary:hover, .btn-primary:focus {
      background: #4f7185;
      border-color: #4f7185;
    }

    .btn-outline-primary {
      color: #52758a;
      border-color: #a9bdc8;
    }

    .btn-outline-primary:hover {
      color: #fff;
      background: #5f8195;
      border-color: #5f8195;
    }

    .text-muted, .small { color: var(--app-muted) !important; }

    table.dataTable {
      border-collapse: separate !important;
      border-spacing: 0;
    }

    table.dataTable thead th {
      background: #edf3f6;
      color: #4e6d7f;
      font-weight: 600;
      border-bottom: 1px solid #dce5e9 !important;
    }

    table.dataTable tbody tr:hover { background: #f5f8f9; }

    .dataTables_wrapper {
      color: #5d6d75;
      font-size: .86rem;
    }

    .page-intro { padding: 8px 2px 16px; }

    .page-intro h2 {
      color: #4e7185;
      font-size: 1.35rem;
      font-weight: 650;
      letter-spacing: -.02em;
      margin-bottom: 5px;
    }

    .page-intro p {
      color: var(--app-muted);
      margin-bottom: 0;
    }

    .section-heading {
      color: #52758a;
      font-size: 1rem;
      font-weight: 650;
      margin: 20px 0 11px;
    }

    .punto-comercio {
      display: inline-block;
      width: .68em;
      height: .68em;
      border-radius: 50%;
      margin-right: .45em;
      vertical-align: .02em;
    }

    .irs--shiny .irs-bar,
    .irs--shiny .irs-from,
    .irs--shiny .irs-to,
    .irs--shiny .irs-single {
      background: #5f8195;
      border-color: #5f8195;
    }

    .irs--shiny .irs-handle { border-color: #5f8195; }

    @media (max-width: 768px) {
      .card-body { padding: 12px; }
      .page-intro h2 { font-size: 1.18rem; }
    }
  ")

# Gráficos: fondo transparente, tipografía de la página, formato numérico y fechas en español
hcopts <- getOption("highcharter.lang")
hcopts$thousandsSep <- "."
hcopts$decimalPoint <- ","
hcopts$months      <- c("enero", "febrero", "marzo", "abril", "mayo", "junio", "julio",
                        "agosto", "septiembre", "octubre", "noviembre", "diciembre")
hcopts$shortMonths <- c("ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic")
hcopts$weekdays    <- c("domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado")
options(highcharter.lang = hcopts)
options(highcharter.theme = hc_theme_smpl(
  chart = list(backgroundColor = "transparent", style = list(fontFamily = "inherit"))))

caja <- function(titulo, id, tema = "primary") {
  value_box(title = titulo, value = textOutput(id), theme = tema,
            p(textOutput(paste0(id, "_nota"), inline = TRUE), class = "small mb-0"))
}

# ---- Interfaz ------------------------------------------------------------

ui <- page_navbar(
  title = "Comparador de precios de primeros auxilios y curación",
  theme = tema_app,
  lang  = "es",
  fillable = FALSE,
  
  nav_panel(
    "Resumen",
    layout_sidebar(
      fillable = FALSE,
      sidebar = sidebar(
        title = "Filtros", width = 320,
        checkboxGroupInput("comercio", "Comercio",
                           choiceNames = lapply(opc$comercios, function(x) HTML(chip_comercio(x))),
                           choiceValues = opc$comercios, selected = opc$comercios),
        selectizeInput("subcategoria", "Subcategoría", choices = opc$subcategorias,
                       multiple = TRUE, options = list(placeholder = "Todas")),
        selectizeInput("marca", "Marca", choices = opc$marcas, multiple = TRUE,
                       options = list(placeholder = "Todas")),
        sliderInput("precio", "Rango de precio (COP)", min = 0, max = opc$precio_max,
                    value = c(0, opc$precio_max), step = 1000, pre = "$", sep = "."),
        selectInput("captura", "Captura (ejecución)",
                    choices = c("Última de cada comercio" = "ultima",
                                setNames(fechas, fechas))),
        checkboxInput("solo_promo", "Solo promociones", FALSE),
        checkboxInput("solo_comparables", "Solo productos comparables", FALSE),
        textInput("busqueda", "Buscar por palabras en el nombre del anuncio",
                  placeholder = "ej. micropore 24 mm")
      ),
      
      layout_column_wrap(
        width = "240px",
        caja("Productos listados (unidad: productos)", "i1"),
        caja("Última ejecución", "i2", tema = "light"),
        caja("Productos en promoción (%)", "i3"),
        caja("Mediana del precio (COP)", "i4"),
        caja("Ahorro máximo entre comercios (COP)", "i5"),
        caja("Cambios de precio, última ejecución (productos)", "i6")
      ),
      
      layout_column_wrap(
        width = 1/2,
        card(full_screen = TRUE,
             card_header("Evolución del precio de un producto comparable"),
             selectInput("comparable", NULL, choices = setNames(comp$id_comparable, comp$producto), width = "100%"),
             highchartOutput("g_evolucion", height = "300px"),
             card_footer(textOutput("pie_g1"))),
        card(full_screen = TRUE,
             card_header("Precio por unidad de contenido (sin mezclar unidades)"),
             radioButtons("unidad", "Unidad de contenido", choices = unidades, inline = TRUE),
             highchartOutput("g_unitario", height = "300px"),
             card_footer(textOutput("pie_g2"))),
        card(full_screen = TRUE,
             card_header("Distribución de precios de la categoría por comercio"),
             highchartOutput("g_distribucion", height = "340px"),
             card_footer(textOutput("pie_g3"))),
        card(full_screen = TRUE,
             card_header("¿En qué comercio es más probable encontrar el producto disponible?"),
             highchartOutput("g_disponibilidad", height = "340px"),
             card_footer(textOutput("pie_g4")))
      ),
      
      card(
        full_screen = TRUE,
        card_header("Productos filtrados"),
        downloadButton("descargar", "Descargar CSV (filtros actuales)"),
        DTOutput("tabla"),
        card_footer(textOutput("pie_tabla"))
      )
    )
  ),
  
  nav_panel(
    "Buscador",
    layout_sidebar(
      fillable = FALSE,
      sidebar = sidebar(
        title = "Buscar en lenguaje natural", width = 340,
        textInput("q", "¿Qué producto busca?", placeholder = "ej. alcohol antiséptico 700 ml"),
        actionButton("q_buscar", "Buscar", class = "btn-primary w-100"),
        radioButtons("q_estrategia", "Estrategia de ranking",
                     choices = c(ESTRATEGIAS, "TF-IDF y BM25 lado a lado" = "lado",
                                 "Las tres lado a lado" = "tres"),
                     selected = "tfidf"),
        radioButtons("q_n", "Número de resultados", choices = c(5, 10, 20), selected = 10, inline = TRUE),
        checkboxInput("q_corregir", "Corregir errores de digitación", TRUE),
        checkboxInput("q_filtros", "Aplicar los filtros del panel lateral de Resumen", TRUE),
        uiOutput("q_filtros_activos"),
        selectizeInput("q_tema", "Tema (agrupación automática por texto)",
                       choices = setNames(temas_lista$id_tema, temas_lista$nombre), multiple = TRUE,
                       options = list(placeholder = "Todos")),
        p(class = "small text-muted",
          "El ranking se calcula con una representación numérica del texto (TF-IDF, BM25 o ",
          "n-gramas de caracteres), precalculada a partir de la base. El precio es el último ",
          "observado en una ejecución completa; el precio por unidad usa el contenido extraído del texto.")
      ),
      uiOutput("q_mensaje"),
      uiOutput("q_resultados"),
      card(
        card_header("Equivalentes del anuncio seleccionado en los otros comercios"),
        p(class = "small text-muted mb-1", "Seleccione una fila de los resultados para ver sus equivalentes propuestos."),
        uiOutput("q_equiv_titulo"),
        DTOutput("q_equivalentes")
      )
    )
  ),

  nav_panel(
    "Equivalentes",
    layout_sidebar(
      fillable = FALSE,
      sidebar = sidebar(
        title = "Emparejamiento automático", width = 340,
        selectizeInput("eq_anuncio", "Anuncio", choices = NULL,
                       options = list(placeholder = "Escriba parte del nombre")),
        p(class = "small text-muted",
          "Los equivalentes se proponen combinando la similitud coseno sobre n-gramas de caracteres ",
          "de los nombres con reglas sobre los atributos extraídos (marca, contenido, unidades y variante). ",
          "No se usan EAN, registro INVIMA, SKU ni la correspondencia manual."),
        actionButton("eq_validar", "Validar par seleccionado", class = "btn-success w-100 mb-2"),
        actionButton("eq_rechazar", "Rechazar par seleccionado", class = "btn-outline-danger w-100"),
        checkboxGroupInput("eq_estados", "Mostrar en la tabla general",
                           choices = c("propuesta", "validada", "rechazada"),
                           selected = c("propuesta", "validada", "rechazada"))
      ),
      uiOutput("eq_cajas"),
      card(card_header("Equivalentes del anuncio elegido"),
           uiOutput("eq_titulo"), DTOutput("eq_tabla")),
      card(full_screen = TRUE,
           card_header("Todos los pares propuestos entre comercios"),
           DTOutput("eq_todos"),
           card_footer("Puntaje: similitud coseno (0 a 1). Estado: propuesta (sin revisar), validada o rechazada ",
                       "(revisión manual o, solo para evaluar, coincidencia con los comparables o el EAN). ",
                       "Los productos con pares validados en los tres comercios se pueden agregar a la canasta."))
    )
  ),

  nav_panel(
    "Temas",
    layout_column_wrap(
      width = 1/2,
      card(full_screen = TRUE,
           card_header("Composición de cada tema por comercio (número de anuncios)"),
           highchartOutput("g_temas", height = "460px"),
           card_footer("Temas obtenidos con k-means esférico sobre TF-IDF de los nombres, sin usar las categorías de los sitios.")),
      card(full_screen = TRUE,
           card_header("Precio típico por tema y comercio (mediana, COP)"),
           highchartOutput("g_temas_precio", height = "460px"),
           card_footer("Mediana del último precio observado. Los temas mezclan presentaciones: compare dentro de un tema."))
    ),
    card(full_screen = TRUE,
         card_header("Temas frente a las subcategorías de cada comercio"),
         layout_column_wrap(
           width = 1/2,
           selectInput("tm_comercio", "Comercio", choices = c("Los tres (subcategoría común del Taller 2)" = "todos", opc$comercios)),
           checkboxInput("tm_pct", "Mostrar porcentaje por fila (tema)", FALSE)),
         DTOutput("tm_cruce")),
    card(card_header("Términos más representativos y ejemplos de cada tema"), DTOutput("tm_terminos"))
  ),

  nav_panel(
    "Cambios de precio",
    layout_sidebar(
      fillable = FALSE,
      sidebar = sidebar(
        title = "Comparar capturas", width = 300,
        selectInput("fecha_ant", "Captura anterior", choices = fechas,
                    selected = if (length(fechas) >= 2) fechas[2] else fechas[1]),
        selectInput("fecha_act", "Captura actual", choices = fechas, selected = fechas[1]),
        numericInput("umbral", "Umbral de variación grande (%)", value = 10, min = 0, max = 100, step = 1),
        checkboxGroupInput("cambios_comercio", "Comercio",
                           choiceNames = lapply(opc$comercios, function(x) HTML(chip_comercio(x))),
                           choiceValues = opc$comercios, selected = opc$comercios),
        selectInput("tipo", "Mostrar",
                    choices = c("Todos", "subió", "bajó", "nuevo", "no observado", "sin comparación", "igual"))
      ),
      uiOutput("cambios_cajas"),
      card(card_header("Cambios por producto (mismo anuncio, mismo comercio)"),
           DTOutput("tabla_cambios"),
           card_footer("Precios en COP. Solo se comparan los comercios con ejecución completa en ambas capturas. Una variación mayor al umbral se resalta: verde si bajó, rojo si subió. Parte de los cambios puede deberse a campañas temporales de descuento."))
    )
  ),
  
  nav_panel(
    "Canasta",
    layout_sidebar(
      fillable = FALSE,
      sidebar = sidebar(
        title = "Arme su canasta", width = 340,
        selectizeInput("canasta_prod", "Productos (comparables y emparejados automáticamente)",
                       choices = opciones_canasta(prod_canasta),
                       multiple = TRUE, options = list(placeholder = "Elija uno o más")),
        uiOutput("cantidades"),
        selectInput("canasta_fecha", "Captura (precios de una misma ejecución)",
                    choices = fechas_cmp, selected = fechas_cmp[1]),
        checkboxInput("solo_disp", "Contar solo productos disponibles", TRUE)
      ),
      uiOutput("canasta_cajas"),
      card(card_header("Costo de la canasta por comercio"),
           DTOutput("tabla_canasta")),
      card(card_header("Comprando cada producto donde es más barato"),
           DTOutput("tabla_minimo")),
      p(class = "text-muted small",
        "El resultado no incluye envío, mínimos de compra ni las condiciones de las promociones. ",
        "Un comercio solo muestra total si tiene todos los productos elegidos.")
    )
  ),
  
  nav_panel(
    "Actualización",
    layout_column_wrap(
      width = 1/2,
      card(
        card_header("Actualizar precios"),
        p("Consulta de nuevo los sitios de los comercios con el scraper del Taller 1. ",
          "Puede tardar varios minutos y la aplicación sigue disponible mientras tanto. ",
          "Cada comercio se valida e inserta por separado: si uno falla, los demás continúan."),
        input_task_button("actualizar", "Actualizar precios (en línea)",
                          label_busy = "Actualizando..."),
        uiOutput("estado_tarea")
      ),
      card(
        card_header("Modo sin conexión"),
        p("Reprocesa las copias crudas guardadas en raw/ sin consultar ningún sitio. ",
          "No duplica observaciones: insertar dos veces la misma ejecución no cambia la base."),
        input_task_button("reprocesar", "Reprocesar copias de raw/ (sin conexión)",
                          label_busy = "Reprocesando...")
      )
    ),
    card(
      card_header("Resumen de la última actualización de esta sesión"),
      DTOutput("tabla_resumen")
    ),
    card(
      card_header("Historial de ejecuciones"),
      DTOutput("tabla_historial"),
      card_footer("Cada ejecución se rastrea hasta sus copias crudas (columna ruta_raw). ",
                  "En shinyapps.io los cambios a la base no se conservan al reiniciar la aplicación, ",
                  "y los comercios suelen bloquear los servidores de despliegue: la actualización en línea ",
                  "funciona al ejecutar la aplicación localmente; en el servidor use el modo sin conexión.")
    )
  ),
  
  nav_spacer(),
  nav_item(span(class = "navbar-text small", textOutput("fecha_datos", inline = TRUE)))
)

# ---- Servidor ------------------------------------------------------------

server <- function(input, output, session) {
  
  version <- reactiveVal(0L)   # se incrementa al terminar una actualización (invalida la caché)
  
  filtros <- reactive({
    validate(need(length(input$comercio) > 0, "Seleccione al menos un comercio."))
    rango <- input$precio
    activo <- !is.null(rango) && !identical(as.numeric(rango), c(0, opc$precio_max))
    list(comercios = input$comercio, subcategorias = input$subcategoria,
         marcas = input$marca,
         precio_min = if (activo) rango[1], precio_max = if (activo) rango[2],
         solo_promo = input$solo_promo, solo_comparables = input$solo_comparables,
         busqueda = busqueda(), fecha = input$captura)
  })
  busqueda <- debounce(reactive(input$busqueda), 500)
  
  datos <- reactive(precios_filtrados(con, filtros())) |>
    bindCache(filtros(), version())
  ind <- reactive(indicadores(con, filtros())) |>
    bindCache(filtros(), version())
  
  nota_periodo <- function(i) {
    if (is.na(i$fecha_max)) return("sin datos")
    if (identical(i$fecha_min, i$fecha_max)) paste("captura del", i$fecha_max)
    else paste("capturas del", i$fecha_min, "al", i$fecha_max)
  }
  
  output$fecha_datos <- renderText({
    paste0("Precios al momento de la captura. Última ejecución: ", ind()$ultima_fecha)
  })
  
  # --- Indicadores ---
  output$i1      <- renderText(fmt_n(ind()$productos))
  output$i1_nota <- renderText(paste0("productos, ", nota_periodo(ind())))
  output$i2      <- renderText(ind()$ultima_fecha)
  output$i2_nota <- renderText(if (ind()$ultima_completa) "completa en todos los comercios"
                               else "parcial en al menos un comercio")
  output$i3      <- renderText({
    i <- ind(); if (i$productos == 0) "—" else paste0(round(100 * i$promos / i$productos, 1), " %")
  })
  output$i3_nota <- renderText(paste0("de ", fmt_n(ind()$productos), " productos, ", nota_periodo(ind())))
  output$i4      <- renderText(fmt_cop(ind()$mediana))
  output$i4_nota <- renderText(paste0("de ", fmt_n(ind()$con_precio), " productos con precio, ", nota_periodo(ind())))
  output$i5      <- renderText(fmt_cop(ind()$ahorro_max))
  output$i5_nota <- renderText(paste0(ind()$ahorro_producto, ", captura del ", ind()$ahorro_fecha))
  output$i6      <- renderText(fmt_n(ind()$cambios))
  output$i6_nota <- renderText("subió o bajó frente a la ejecución anterior")
  
  # --- Pies de gráfico con unidad y fecha ---
  for (id in c("pie_g1", "pie_g2", "pie_g3", "pie_g4", "pie_tabla")) {
    local({
      i <- id
      output[[i]] <- renderText(paste0("Precios en COP. Fuente: scraping de los sitios de los comercios. ",
                                       "Se usa la última ejecución completa de cada comercio. Última ejecución: ",
                                       ind()$ultima_fecha, "."))
    })
  }
  
  # --- Gráfico 1: evolución ---
  output$g_evolucion <- renderHighchart({
    req(input$comparable)
    d <- serie_precio(con, input$comparable)
    validate(need(nrow(d) > 0, "Este producto no tiene precios registrados."))
    d$fecha <- as.Date(d$fecha)
    hc <- highchart() |>
      hc_xAxis(type = "datetime") |>
      hc_yAxis(title = list(text = "Precio (COP)")) |>
      hc_tooltip(shared = TRUE, valueDecimals = 0, valuePrefix = "$")
    for (cm in intersect(names(COLORES_COMERCIO), unique(d$comercio))) {
      hc <- hc_add_series(hc, data = d[d$comercio == cm, ], type = "line",
                          hcaes(x = fecha, y = precio), name = cm,
                          color = COLORES_COMERCIO[[cm]], marker = list(enabled = TRUE))
    }
    hc
  }) |> bindCache(input$comparable, version())
  
  # --- Gráfico 2: precio por unidad ---
  output$g_unitario <- renderHighchart({
    req(input$unidad)
    d <- precio_unitario_comparables(con, input$unidad)
    validate(need(nrow(d) > 0, "No hay productos comparables con esa unidad."))
    prods <- unique(d$producto)
    hc <- highchart() |>
      hc_chart(type = "bar") |>
      hc_xAxis(categories = substr(prods, 1, 48)) |>
      hc_yAxis(title = list(text = paste0("COP por ", input$unidad))) |>
      hc_tooltip(valueDecimals = 2, valuePrefix = "$")
    for (cm in intersect(names(COLORES_COMERCIO), unique(d$comercio))) {
      dd <- d[d$comercio == cm, ]
      hc <- hc_add_series(hc, name = cm, color = COLORES_COMERCIO[[cm]],
                          data = dd$precio_unitario[match(prods, dd$producto)])
    }
    hc
  }) |> bindCache(input$unidad, version())
  
  # --- Gráfico 3: distribución ---
  output$g_distribucion <- renderHighchart({
    d <- distribucion_precios(con, filtros())
    validate(need(nrow(d) > 0, "Ningún producto cumple los filtros elegidos."))
    niveles <- levels(factor(d$comercio))
    hcboxplot(x = d$precio, var = d$comercio, name = "Precio (COP)", colorByPoint = TRUE) |>
      hc_colors(unname(COLORES_COMERCIO[niveles])) |>
      hc_yAxis(type = "logarithmic", title = list(text = "Precio (COP, escala logarítmica)")) |>
      hc_tooltip(valueDecimals = 0, valuePrefix = "$")
  }) |> bindCache(filtros(), version())
  
  # --- Gráfico 4: disponibilidad ---
  output$g_disponibilidad <- renderHighchart({
    d <- disponibilidad_por_comercio(con)
    validate(need(nrow(d) > 0, "Sin datos de disponibilidad."))
    cms <- intersect(names(COLORES_COMERCIO), unique(d$comercio))
    hc <- highchart() |>
      hc_chart(type = "column") |>
      hc_xAxis(categories = cms) |>
      hc_yAxis(title = list(text = "Número de productos")) |>
      hc_plotOptions(column = list(stacking = "normal")) |>
      hc_tooltip(shared = TRUE)
    cols <- c("disponible" = "#9bb5a6", "agotado" = "#c9a19b", "no observado" = "#d5dad7")
    for (est in names(cols)) {
      vals <- vapply(cms, function(cm) {
        v <- d$n[d$comercio == cm & d$disponibilidad == est]
        if (length(v) == 0) 0 else v
      }, numeric(1))
      hc <- hc_add_series(hc, name = est, color = cols[[est]], data = unname(vals))
    }
    hc
  }) |> bindCache(version())
  
  # --- Tabla y descarga ---
  output$tabla <- renderDT({
    d <- datos()
    validate(need(nrow(d) > 0,
                  "Ningún producto cumple los filtros elegidos. Pruebe ampliar el rango de precio o quitar filtros."))
    t <- data.frame(
      Comercio = chip_comercio(d$comercio), Producto = esc(d$nombre), Marca = esc(d$marca),
      Presentación = esc(d$presentacion), `Precio (COP)` = d$precio,
      `Precio unitario (COP)` = d$precio_unitario, `Unidad` = esc(d$unidad_unitaria),
      `Promoción` = ifelse(d$es_promocion == 1, "Sí", "No"),
      Disponibilidad = esc(d$disponibilidad),
      `Fecha de consulta` = substr(d$fecha_hora_consulta, 1, 10),
      Enlace = enlace_html(d$url), check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, escape = FALSE,
              options = list(pageLength = 15, scrollX = TRUE, language = idioma_dt)) |>
      formatCurrency(c("Precio (COP)", "Precio unitario (COP)"), currency = "$",
                     digits = 0, mark = ".", dec.mark = ",")
  })
  
  output$descargar <- downloadHandler(
    filename = function() paste0("precios_filtrados_", Sys.Date(), ".csv"),
    content  = function(file) utils::write.csv(datos(), file, row.names = FALSE, fileEncoding = "UTF-8")
  )
  
  # --- Actualización de precios (tareas en segundo plano) ---
  tarea_online  <- crear_tarea("online")  |> bind_task_button("actualizar")
  tarea_offline <- crear_tarea("offline") |> bind_task_button("reprocesar")
  ultimo_resumen <- reactiveVal(NULL)
  
  ocupado <- function() {
    any(c(tarea_online$status(), tarea_offline$status()) == "running")
  }
  
  # Las listas de fechas se leen al iniciar; tras actualizar hay que refrescarlas.
  refrescar_fechas <- function() {
    f  <- fechas_captura(con)
    fc <- fechas_comparables(con)
    updateSelectInput(session, "captura",
                      choices = c("Última de cada comercio" = "ultima", setNames(f, f)),
                      selected = isolate(input$captura))
    updateSelectInput(session, "fecha_act", choices = f, selected = f[1])
    updateSelectInput(session, "fecha_ant", choices = f,
                      selected = if (length(f) >= 2) f[2] else f[1])
    fc <- fechas_canasta(con)
    updateSelectInput(session, "canasta_fecha", choices = fc, selected = fc[1])
  }
  
  terminar <- function(res, modo) {
    ultimo_resumen(res)
    if (is.null(res) || nrow(res) == 0) {
      showNotification("No había nada que procesar.", type = "warning")
    } else if (modo == "online" && all(res$estado == "fallida")) {
      showNotification(
        paste("No se pudo actualizar desde este entorno: los comercios suelen bloquear",
              "los servidores de despliegue o no hay navegador automatizado.",
              "Use el modo sin conexión o ejecute la aplicación localmente."),
        type = "error", duration = NULL)
    } else {
      showNotification(sprintf("Actualización terminada: %s observaciones nuevas.",
                               sum(res$observaciones_nuevas)), type = "message")
    }
    version(version() + 1L)    # invalida la caché: indicadores, gráficos y tablas se recalculan
    refrescar_fechas()
    refrescar_texto()
  }
  
  fallo <- function(tarea) {
    msg <- tryCatch({ tarea$result(); "" }, error = function(e) conditionMessage(e))
    showNotification(paste("La actualización falló:", msg), type = "error", duration = NULL)
  }
  
  observeEvent(input$actualizar, {
    if (ocupado()) {
      showNotification("Ya hay una actualización en curso.", type = "warning")
      update_task_button("actualizar", state = "ready")
    } else tarea_online$invoke()
  })
  observeEvent(input$reprocesar, {
    if (ocupado()) {
      showNotification("Ya hay una actualización en curso.", type = "warning")
      update_task_button("reprocesar", state = "ready")
    } else tarea_offline$invoke()
  })
  
  observeEvent(tarea_online$status(), {
    est <- tarea_online$status()
    if (est == "success") terminar(tarea_online$result(), "online")
    if (est == "error")   fallo(tarea_online)
  })
  observeEvent(tarea_offline$status(), {
    est <- tarea_offline$status()
    if (est == "success") terminar(tarea_offline$result(), "offline")
    if (est == "error")   fallo(tarea_offline)
  })
  
  output$estado_tarea <- renderUI({
    if (ocupado()) p(class = "text-warning mt-2",
                     "Actualización en curso. Puede tardar varios minutos...")
  })
  
  output$tabla_resumen <- renderDT({
    r <- ultimo_resumen()
    validate(need(!is.null(r) && nrow(r) > 0,
                  "Aún no se ha ejecutado ninguna actualización en esta sesión."))
    t <- data.frame(Comercio = r$comercio, Estado = r$estado,
                    `Productos recolectados` = r$recolectados, Rechazados = r$rechazados,
                    `Productos nuevos` = r$productos_nuevos,
                    `Observaciones nuevas` = r$observaciones_nuevas,
                    `Cambios de precio` = r$cambios_precio,
                    `No observados` = r$no_observados, Motivo = r$mensaje,
                    check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, options = list(dom = "t", scrollX = TRUE, language = idioma_dt))
  })
  
  output$tabla_historial <- renderDT({
    version()
    h <- historial_ejecuciones(con)
    names(h) <- c("Ejecución", "Comercio", "Inicio", "Estado", "Registros", "Productos",
                  "Total del sitio", "Rechazadas", "Modo", "Motivo", "Copia cruda")
    datatable(h, rownames = FALSE, options = list(pageLength = 10, scrollX = TRUE, language = idioma_dt))
  })
  
  # --- Cambios de precio ---
  cambios <- reactive({
    validate(
      need(length(fechas_captura(con)) >= 2, "Se necesitan al menos dos capturas para comparar."),
      need(length(input$cambios_comercio) > 0, "Seleccione al menos un comercio."),
      need(input$fecha_ant != input$fecha_act, "Elija dos capturas distintas."))
    cambios_entre(con, input$fecha_ant, input$fecha_act, input$cambios_comercio)
  }) |> bindCache(input$fecha_ant, input$fecha_act, input$cambios_comercio, version())
  
  output$cambios_cajas <- renderUI({
    d <- cambios()
    n <- function(t) sum(d$tipo == t, na.rm = TRUE)
    grande <- sum(abs(d$cambio_pct) >= (input$umbral %||% 10), na.rm = TRUE)
    layout_column_wrap(
      width = "170px",
      value_box("Subieron", n("subió")), value_box("Bajaron", n("bajó")),
      value_box("Nuevos", n("nuevo")), value_box("Dejaron de observarse", n("no observado")),
      value_box(paste0("Variación ≥ ", input$umbral %||% 10, " %"), grande))
  })
  
  output$tabla_cambios <- renderDT({
    d <- cambios()
    if (input$tipo != "Todos") d <- d[d$tipo == input$tipo, ]
    validate(need(nrow(d) > 0, "No hay productos con ese tipo de cambio entre las capturas elegidas."))
    u <- input$umbral %||% 10
    t <- data.frame(
      Comercio = chip_comercio(d$comercio), Producto = esc(d$nombre), Marca = esc(d$marca),
      `Precio anterior (COP)` = d$precio_anterior, `Precio actual (COP)` = d$precio_actual,
      `Cambio (COP)` = d$cambio_cop, `Cambio (%)` = d$cambio_pct, Tipo = esc(d$tipo),
      Enlace = enlace_html(d$url), check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, escape = FALSE,
              options = list(pageLength = 15, scrollX = TRUE, language = idioma_dt)) |>
      formatCurrency(c("Precio anterior (COP)", "Precio actual (COP)", "Cambio (COP)"),
                     currency = "$", digits = 0, mark = ".", dec.mark = ",") |>
      formatRound("Cambio (%)", digits = 1, mark = ".", dec.mark = ",") |>
      formatStyle("Cambio (%)",
                  backgroundColor = styleInterval(c(-u, u), c("#e6efe9", "transparent", "#f3e7e5")))
  })
  
  # ===========================================================================
  # Taller 4: buscador, equivalentes y temas
  # ===========================================================================
  obj_texto <- reactiveVal(OBJ_TEXTO)

  # Tras una actualización: si hay anuncios nuevos se reconstruyen los objetos
  # de texto (modo rápido: conserva el número de temas) y se refrescan las listas.
  refrescar_texto <- function() {
    o <- tryCatch(cargar_objetos_texto(con), error = function(e) {
      showNotification(paste("No se pudieron reconstruir los objetos de texto:", conditionMessage(e)),
                       type = "error"); NULL })
    if (is.null(o)) return(invisible())
    obj_texto(o)
    pc <- lista_productos_canasta(con)
    nombres_comp <<- setNames(pc$producto, as.character(pc$id_comparable))
    updateSelectizeInput(session, "canasta_prod", choices = opciones_canasta(pc),
                         selected = isolate(input$canasta_prod))
    tl <- lista_temas(con)
    updateSelectizeInput(session, "q_tema", choices = setNames(tl$id_tema, tl$nombre))
    actualizar_lista_anuncios()
  }

  # Filtros del panel lateral de Resumen (sin la validación que exige un comercio)
  filtros_busqueda <- reactive({
    rango <- input$precio
    activo <- !is.null(rango) && !identical(as.numeric(rango), c(0, opc$precio_max))
    list(comercios = input$comercio, subcategorias = input$subcategoria, marcas = input$marca,
         precio_min = if (activo) rango[1], precio_max = if (activo) rango[2],
         solo_promo = input$solo_promo, solo_comparables = input$solo_comparables)
  })

  output$q_filtros_activos <- renderUI({
    if (!isTRUE(input$q_filtros)) return(NULL)
    f <- filtros_busqueda()
    partes <- c(
      if (length(f$comercios) < length(opc$comercios)) paste("Comercio:", paste(f$comercios, collapse = ", ")),
      if (length(f$subcategorias)) paste("Subcategoría:", paste(f$subcategorias, collapse = ", ")),
      if (length(f$marcas)) paste("Marca:", paste(f$marcas, collapse = ", ")),
      if (!is.null(f$precio_min)) sprintf("Precio: %s a %s", fmt_cop(f$precio_min), fmt_cop(f$precio_max)),
      if (isTRUE(f$solo_promo)) "Solo promociones",
      if (isTRUE(f$solo_comparables)) "Solo comparables")
    p(class = "small text-muted",
      if (length(partes)) paste("Filtros activos:", paste(partes, collapse = " · "))
      else "Sin filtros activos en Resumen (se busca en toda la categoría).")
  })

  # Buscar el texto original (sin corrección) después de ver la corrección
  forzar_original <- reactiveVal(FALSE)
  observeEvent(input$q, forzar_original(FALSE), ignoreInit = TRUE)
  observeEvent(input$q_original, forzar_original(TRUE))

  q_texto <- debounce(reactive(limpiar_busqueda(input$q, max_car = 80L)), 600)

  busqueda_texto <- reactive({
    input$q_buscar
    q <- q_texto()
    o <- obj_texto()
    estr <- switch(input$q_estrategia, lado = c("tfidf", "bm25"), tres = unname(ESTRATEGIAS),
                   input$q_estrategia)
    ids <- NULL
    if (isTRUE(input$q_filtros)) {
      f <- filtros_busqueda()
      ids <- if (length(f$comercios) == 0) integer() else ids_filtrados(con, f)
    }
    if (length(input$q_tema)) {
      it <- o$docs$id_anuncio[o$docs$id_tema %in% as.integer(input$q_tema)]
      ids <- if (is.null(ids)) it else intersect(ids, it)
    }
    corregir <- isTRUE(input$q_corregir) && !forzar_original()
    t0 <- Sys.time()
    res <- lapply(estr, function(e) buscar(o, q, e, n = as.integer(input$q_n),
                                           corregir = corregir, ids_permitidos = ids))
    names(res) <- estr
    list(res = res, ms = round(1000 * as.numeric(difftime(Sys.time(), t0, units = "secs"))),
         q = q, corregir = corregir)
  })

  output$q_mensaje <- renderUI({
    b <- busqueda_texto()
    if (!nzchar(b$q)) {
      return(div(class = "alert alert-info",
                 "Escriba lo que busca con sus propias palabras, por ejemplo «alcohol 700 ml», ",
                 "«curitas para niños» o «micropore 24 mm». Se toleran tildes faltantes y errores de digitación."))
    }
    r1 <- b$res[[1]]
    corr <- r1$consulta
    cambio <- length(corr$cambios) > 0
    tagList(
      div(class = "mb-2",
          strong("Se buscó: "), span(corr$corregida),
          if (cambio) tagList(
            span(class = "text-muted small", sprintf(" (corregido: %s)",
                 paste(sprintf("%s → %s", names(corr$cambios), corr$cambios), collapse = ", "))),
            " ", actionLink("q_original", paste0("Buscar el texto original «", b$q, "»"))),
          if (!b$corregir && isTRUE(input$q_corregir)) span(class = "text-muted small", " (sin corrección, a pedido)"),
          span(class = "text-muted small", sprintf(" · tiempo de respuesta: %d ms", b$ms))),
      if (all(vapply(b$res, function(r) r$motivo == "sin_relevantes", logical(1))))
        div(class = "alert alert-warning",
            "Ningún anuncio es relevante para esta consulta con los filtros elegidos. ",
            "La categoría es «primeros auxilios y curación»: pruebe con otras palabras o quite filtros.")
    )
  })

  tabla_busqueda <- function(r) {
    if (r$motivo != "ok") return(NULL)
    p <- precios_texto(con, r$resultados$id_anuncio)
    d <- merge(r$resultados, p, by = "id_anuncio", all.x = TRUE)
    d <- d[order(d$posicion), ]
    # El menor precio por unidad se marca dentro de cada unidad (sin mezclar mL, g, m y unidades)
    marcar_mas_barato(d)
  }

  render_tabla_busqueda <- function(estr) {
    renderDT({
      b <- busqueda_texto()
      req(nzchar(b$q), estr %in% names(b$res))
      d <- tabla_busqueda(b$res[[estr]])
      validate(need(!is.null(d) && nrow(d) > 0, "Sin anuncios relevantes para esta estrategia."))
      t <- data.frame(
        `#` = d$posicion, Puntaje = d$puntaje, Comercio = chip_comercio(d$comercio),
        Anuncio = esc(d$nombre), Marca = esc(d$marca), `Presentación` = esc(d$presentacion),
        `Precio (COP)` = d$precio, Fecha = esc(d$fecha),
        `Precio por unidad` = d$precio_unitario,
        Unidad = ifelse(is.na(d$unidad), "", paste("COP por", esc(d$unidad))),
        `Menor precio por unidad` = ifelse(d$mas_barato, paste0("★ más barato por ", esc(d$unidad)), ""),
        Enlace = enlace_html(d$url), check.names = FALSE, stringsAsFactors = FALSE)
      datatable(t, rownames = FALSE, escape = FALSE, selection = "single",
                options = list(dom = "t", pageLength = 20, scrollX = TRUE, ordering = FALSE,
                               language = idioma_dt)) |>
        formatCurrency(c("Precio (COP)", "Precio por unidad"), currency = "$", digits = 0,
                       mark = ".", dec.mark = ",") |>
        formatRound("Puntaje", digits = 3, dec.mark = ",") |>
        formatStyle("Menor precio por unidad", fontWeight = "bold", color = "#4f7a5f")
    })
  }
  for (e in unname(ESTRATEGIAS)) local({ ee <- e; output[[paste0("q_tabla_", ee)]] <- render_tabla_busqueda(ee) })

  output$q_resultados <- renderUI({
    b <- busqueda_texto()
    req(nzchar(b$q))
    nombres <- setNames(names(ESTRATEGIAS), ESTRATEGIAS)
    tarjetas <- lapply(names(b$res), function(e)
      card(full_screen = TRUE, card_header(nombres[[e]]), DTOutput(paste0("q_tabla_", e))))
    if (length(tarjetas) == 1) tarjetas[[1]]
    else do.call(layout_column_wrap, c(list(width = 1 / length(tarjetas)), tarjetas))
  })

  # Anuncio seleccionado en cualquiera de las tablas de resultados
  anuncio_sel <- reactiveVal(NULL)
  for (e in unname(ESTRATEGIAS)) local({
    ee <- e
    observeEvent(input[[paste0("q_tabla_", ee, "_rows_selected")]], {
      i <- input[[paste0("q_tabla_", ee, "_rows_selected")]]
      r <- busqueda_texto()$res[[ee]]
      if (length(i) && !is.null(r) && r$motivo == "ok") anuncio_sel(r$resultados$id_anuncio[i])
    })
  })

  tabla_equivalentes <- function(id) {
    e <- equivalentes(con, id)
    if (!nrow(e)) return(NULL)
    p <- precios_texto(con, e$id_equivalente)
    d <- merge(e, p, by.x = "id_equivalente", by.y = "id_anuncio")
    d[order(-d$puntaje), ]
  }

  dt_equivalentes <- function(d, seleccion = "none") {
    t <- data.frame(Comercio = chip_comercio(d$comercio), Anuncio = esc(d$nombre),
                    `Presentación` = esc(d$presentacion), Puntaje = d$puntaje,
                    `Precio (COP)` = d$precio, Fecha = esc(d$fecha), `Precio por unidad` = d$precio_unitario,
                    Unidad = ifelse(is.na(d$unidad), "", paste("COP por", esc(d$unidad))),
                    Estado = esc(d$estado), Enlace = enlace_html(d$url),
                    check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, escape = FALSE, selection = seleccion,
              options = list(dom = "t", scrollX = TRUE, language = idioma_dt)) |>
      formatCurrency(c("Precio (COP)", "Precio por unidad"), currency = "$", digits = 0,
                     mark = ".", dec.mark = ",") |>
      formatRound("Puntaje", digits = 3, dec.mark = ",")
  }

  titulo_anuncio <- function(id) {
    p <- precios_texto(con, id)
    if (!nrow(p)) return(NULL)
    p(HTML(chip_comercio(p$comercio)), strong(p$nombre), " · ", esc(p$presentacion), " · ",
      fmt_cop(p$precio), if (!is.na(p$precio_unitario)) sprintf(" (%s por %s)", fmt_cop(p$precio_unitario), p$unidad))
  }

  output$q_equiv_titulo <- renderUI({ req(anuncio_sel()); titulo_anuncio(anuncio_sel()) })
  output$q_equivalentes <- renderDT({
    req(anuncio_sel()); version_pares()
    d <- tabla_equivalentes(anuncio_sel())
    validate(need(!is.null(d), "No se propusieron equivalentes para este anuncio en los otros comercios."))
    dt_equivalentes(d)
  })

  # --- Pestaña Equivalentes ---
  version_pares <- reactiveVal(0L)
  actualizar_lista_anuncios <- function() {
    d <- isolate(obj_texto())$docs
    updateSelectizeInput(session, "eq_anuncio", server = TRUE,
                         choices = setNames(d$id_anuncio, paste0(d$comercio, ": ", d$nombre_original)),
                         selected = isolate(input$eq_anuncio) %||% character())
  }
  actualizar_lista_anuncios()
  observeEvent(anuncio_sel(), updateSelectizeInput(session, "eq_anuncio", server = TRUE,
    choices = setNames(obj_texto()$docs$id_anuncio,
                       paste0(obj_texto()$docs$comercio, ": ", obj_texto()$docs$nombre_original)),
    selected = anuncio_sel()))

  output$eq_cajas <- renderUI({
    version_pares(); version()
    r <- resumen_emparejamientos(con)
    n <- function(e) { v <- r$n[r$estado == e]; if (length(v)) v else 0 }
    pa <- DBI::dbGetQuery(con, "SELECT n_comercios, COUNT(DISTINCT id_producto_auto) AS n
                                FROM productos_auto GROUP BY n_comercios")
    n3 <- sum(pa$n[pa$n_comercios == 3]); n2 <- sum(pa$n[pa$n_comercios >= 2])
    layout_column_wrap(
      width = "200px",
      value_box("Pares propuestos (sin revisar)", n("propuesta")),
      value_box("Pares validados", n("validada")),
      value_box("Pares rechazados", n("rechazada")),
      value_box("Productos validados en 3 comercios", n3),
      value_box("Productos validados en 2 o más comercios", n2))
  })

  eq_datos <- reactive({
    req(input$eq_anuncio); version_pares()
    tabla_equivalentes(as.integer(input$eq_anuncio))
  })
  output$eq_titulo <- renderUI({ req(input$eq_anuncio); titulo_anuncio(as.integer(input$eq_anuncio)) })
  output$eq_tabla <- renderDT({
    d <- eq_datos()
    validate(need(!is.null(d), "No se propusieron equivalentes para este anuncio en los otros comercios."))
    dt_equivalentes(d, seleccion = "single")
  })

  cambiar_estado <- function(estado) {
    i <- input$eq_tabla_rows_selected
    d <- eq_datos()
    if (!length(i) || is.null(d)) {
      showNotification("Seleccione primero un par en la tabla de equivalentes.", type = "warning")
      return()
    }
    actualizar_estado_par(con, d$id_par[i], estado)
    version_pares(version_pares() + 1L)
    showNotification(sprintf("Par marcado como %s. Ejecute construir_objetos.R para recalcular los productos de la canasta.", estado),
                     type = "message")
  }
  observeEvent(input$eq_validar, cambiar_estado("validada"))
  observeEvent(input$eq_rechazar, cambiar_estado("rechazada"))

  output$eq_todos <- renderDT({
    version_pares(); version()
    validate(need(length(input$eq_estados) > 0, "Elija al menos un estado."))
    d <- tabla_emparejamientos(con, input$eq_estados)
    validate(need(nrow(d) > 0, "No hay pares con esos estados."))
    t <- data.frame(Puntaje = d$puntaje, Estado = esc(d$estado),
                    `Comercio A` = chip_comercio(d$comercio_a), `Anuncio A` = esc(d$nombre_a),
                    `Precio A` = d$precio_a,
                    `Comercio B` = chip_comercio(d$comercio_b), `Anuncio B` = esc(d$nombre_b),
                    `Precio B` = d$precio_b, `Presentación` = esc(d$presentacion_a),
                    `Unitario A` = d$unitario_a, `Unitario B` = d$unitario_b,
                    check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, escape = FALSE,
              options = list(pageLength = 10, scrollX = TRUE, language = idioma_dt)) |>
      formatCurrency(c("Precio A", "Precio B", "Unitario A", "Unitario B"), currency = "$",
                     digits = 0, mark = ".", dec.mark = ",") |>
      formatRound("Puntaje", digits = 3, dec.mark = ",")
  })

  # --- Pestaña Temas ---
  temas_datos <- reactive({ version(); composicion_temas(con) })

  output$g_temas <- renderHighchart({
    d <- temas_datos()
    validate(need(nrow(d) > 0, "No hay temas calculados. Ejecute construir_objetos.R."))
    tab <- table(d$tema, d$comercio)
    orden <- names(sort(rowSums(tab), decreasing = TRUE))
    hc <- highchart() |>
      hc_chart(type = "bar") |>
      hc_xAxis(categories = orden) |>
      hc_yAxis(title = list(text = "Número de anuncios")) |>
      hc_plotOptions(series = list(stacking = "normal")) |>
      hc_tooltip(shared = TRUE)
    for (cm in intersect(names(COLORES_COMERCIO), colnames(tab)))
      hc <- hc_add_series(hc, name = cm, color = COLORES_COMERCIO[[cm]], data = as.numeric(tab[orden, cm]))
    hc
  })

  output$g_temas_precio <- renderHighchart({
    d <- temas_datos()
    d <- d[!is.na(d$precio), ]
    validate(need(nrow(d) > 0, "Sin precios."))
    med <- tapply(d$precio, list(d$tema, d$comercio), stats::median)
    orden <- names(sort(apply(med, 1, stats::median, na.rm = TRUE), decreasing = TRUE))
    hc <- highchart() |>
      hc_chart(type = "bar") |>
      hc_xAxis(categories = orden) |>
      hc_yAxis(title = list(text = "Mediana del precio (COP)")) |>
      hc_tooltip(shared = TRUE, valueDecimals = 0, valuePrefix = "$")
    for (cm in intersect(names(COLORES_COMERCIO), colnames(med)))
      hc <- hc_add_series(hc, name = cm, color = COLORES_COMERCIO[[cm]], data = unname(round(med[orden, cm])))
    hc
  })

  output$tm_cruce <- renderDT({
    version()
    if (input$tm_comercio == "todos") {
      d <- cruce_temas(con, "subcategoria")
      d <- stats::aggregate(n ~ tema + subcategoria, d, sum)
    } else d <- cruce_temas(con, "subcategoria_origen", input$tm_comercio)
    validate(need(nrow(d) > 0, "Sin datos."))
    d$subcategoria[is.na(d$subcategoria)] <- "(sin subcategoría)"
    tab <- stats::xtabs(n ~ tema + subcategoria, d)
    m <- as.data.frame.matrix(tab)
    if (isTRUE(input$tm_pct)) m <- round(100 * m / rowSums(m), 1)
    m <- cbind(Tema = rownames(m), m, Total = rowSums(as.data.frame.matrix(tab)))
    datatable(m, rownames = FALSE, options = list(pageLength = 20, scrollX = TRUE, dom = "tp",
                                                   language = idioma_dt))
  })

  output$tm_terminos <- renderDT({
    o <- obj_texto()
    ej <- vapply(o$temas$id_tema, function(h) {
      x <- o$docs$nombre_original[o$docs$id_tema == h]
      paste(esc(head(x, 3)), collapse = "<br>")
    }, character(1))
    t <- data.frame(Tema = esc(o$temas$nombre), Anuncios = o$temas$n,
                    `Cohesión` = o$temas$cohesion, `Términos principales` = esc(o$temas$terminos),
                    Ejemplos = ej, check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, escape = FALSE,
              options = list(pageLength = 20, dom = "tp", scrollX = TRUE, language = idioma_dt))
  })

  # --- Canasta ---
  output$cantidades <- renderUI({
    ids <- input$canasta_prod
    if (length(ids) == 0) return(NULL)
    tagList(lapply(ids, function(id) {
      numericInput(paste0("cant_", id), paste("Cantidad:", nombres_comp[[id]]),
                   value = isolate(input[[paste0("cant_", id)]]) %||% 1, min = 1, max = 99, step = 1)
    }))
  })
  
  canasta <- reactive({
    version()    # se recalcula tras una actualización
    ids <- input$canasta_prod
    validate(need(length(ids) > 0, "Elija al menos un producto para armar la canasta."))
    cant <- vapply(ids, function(id) {
      v <- suppressWarnings(as.numeric(input[[paste0("cant_", id)]]))
      if (length(v) == 0 || is.na(v) || v < 1) 1 else min(floor(v), 99)
    }, numeric(1))
    names(cant) <- ids
    pr <- precios_canasta(con, ids, input$canasta_fecha, isTRUE(input$solo_disp))
    calcular_canasta(pr, cant, nombres = nombres_comp)
  })
  
  output$canasta_cajas <- renderUI({
    r <- canasta()
    layout_column_wrap(
      width = "240px",
      value_box("Costo mínimo (cada producto donde es más barato)",
                if (is.na(r$minimo)) "No disponible" else fmt_cop(r$minimo),
                p(if (is.na(r$minimo)) "Algún producto no tiene precio disponible en ningún comercio" else "COP", class = "small mb-0")),
      value_box("Mejor comercio único (canasta completa)",
                if (is.na(r$mejor_unico)) "Ninguno" else fmt_cop(r$mejor_unico),
                p(if (is.na(r$mejor_unico)) "Ningún comercio tiene todos los productos" else "COP", class = "small mb-0")),
      value_box("Ahorro frente a comprar todo en un solo comercio",
                if (is.na(r$ahorro)) "—" else fmt_cop(r$ahorro),
                p(if (is.na(r$ahorro_pct)) "" else paste0(r$ahorro_pct, " %"), class = "small mb-0")))
  })
  
  output$tabla_canasta <- renderDT({
    r <- canasta()$por_comercio
    t <- data.frame(Comercio = r$comercio,
                    `Costo de la canasta (COP)` = r$total,
                    Estado = ifelse(r$completo, "Canasta completa", paste("Falta:", r$faltan)),
                    check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, options = list(dom = "t", language = idioma_dt)) |>
      formatCurrency("Costo de la canasta (COP)", currency = "$", digits = 0, mark = ".", dec.mark = ",")
  })
  
  output$tabla_minimo <- renderDT({
    d <- canasta()$detalle
    t <- data.frame(Producto = d$producto, Cantidad = d$cantidad,
                    `Comercio más barato` = ifelse(is.na(d$comercio), "Sin precio disponible", d$comercio),
                    `Precio unitario (COP)` = d$precio, `Subtotal (COP)` = d$subtotal,
                    check.names = FALSE, stringsAsFactors = FALSE)
    datatable(t, rownames = FALSE, options = list(dom = "t", language = idioma_dt)) |>
      formatCurrency(c("Precio unitario (COP)", "Subtotal (COP)"), currency = "$",
                     digits = 0, mark = ".", dec.mark = ",")
  })
}

shinyApp(ui, server)
