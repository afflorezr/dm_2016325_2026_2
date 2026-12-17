panel <- function(){
 shiny::tabPanel("Buscador",value="buscar",
 shiny::h2(class="section-title","Buscar y comparar"),
 shiny::fluidRow(
 shiny::column(5,shiny::textInput("consulta4","Producto o principio activo","aciclovir",width="100%")),
 shiny::column(3,shiny::selectInput("motor4","Estrategia",c("BM25","TF-IDF"))),
 shiny::column(2,shiny::selectInput("n4","Resultados",c(5,10,20),10)),
 shiny::column(2,shiny::checkboxInput("original4","Usar original",FALSE))),
 shiny::selectInput("tema4","Tema del anuncio",c("Todos",indice$g$info$tema),width="100%"),
 shiny::textOutput("aviso4"),
 DT::DTOutput("lista4"),
 shiny::h3(class="section-title","Equivalencias entre droguerías"),
 shiny::p("Selecciona una fila para comparar las presentaciones. Las propuestas requieren confirmación."),
 DT::DTOutput("equiv4"),shiny::uiOutput("agregar4"),
 shiny::h3(class="section-title","Composición del catálogo por tema"),
 DT::DTOutput("grupo4"))
}
tabla4 <- function(x){
 DT::datatable(x,rownames=FALSE,selection="single",escape=setdiff(names(x),"Enlace"),
 options=list(dom="t",ordering=FALSE,scrollX=TRUE,paging=FALSE)) |>
 DT::formatCurrency("COP",currency="$ ",digits=0,mark=".",dec.mark=",") |>
 DT::formatCurrency("COP por unidad",currency="$ ",digits=2,mark=".",dec.mark=",")
}
ofertas4 <- function(d){
 link <- ifelse(grepl("^https?://",d$url),paste0('<a target="_blank" rel="noopener" href="',htmltools::htmlEscape(d$url,attribute=TRUE),'">Abrir</a>'),"")
 data.frame(Comercio=d$comercio,Anuncio=d$producto_original,Laboratorio=ifelse(is.na(d$lab),"Sin dato",tools::toTitleCase(d$lab)),
 Contenido=ifelse(is.na(d$total),"Sin dato",paste(d$total,d$unidad)),COP=d$precio_cop,
 Fecha=substr(d$fecha_hora_consulta,1,10),`COP por unidad`=d$pum,check.names=FALSE,Enlace=link)
}
servidor4 <- function(input,output,session,con,filtros,revision_bd){
 obj <- shiny::reactive({revision_bd(); readRDS("indice.rds")})
 resultados <- shiny::reactive({
 shiny::req(input$motor4,input$n4,input$tema4)
 o <- obj(); d <- o$d; ids <- ids_busqueda_db(con,filtros())
 s <- buscar(o,input$consulta4,input$motor4,!isTRUE(input$original4))
 i <- which(d$observacion_id %in% ids$observacion_id & s>0 & (input$tema4=="Todos"|d$tema==input$tema4))
 i <- head(orden(s,i),as.integer(input$n4))
 list(i=i,s=s[i])
 })
 output$aviso4 <- shiny::renderText({
 if(!nzchar(trimws(input$consulta4))) return("Escribe una consulta.")
 o <- obj()
 q <- if(isTRUE(input$original4)) input$consulta4 else corregir(input$consulta4,o$m$v,o$protegidas)
 paste("Se buscó",q,"·",if(!length(resultados()$i)) "Sin resultados relevantes con estos filtros." else "Mínimo por unidad entre los resultados visibles. Verifica la variante antes de comparar.")
 })
 output$lista4 <- DT::renderDT({
 r <- resultados(); shiny::req(length(r$i)>0)
 d <- obj()$d[r$i,]
 tipo <- ifelse(d$unidad=="unidad",primero(normalizar(paste(d$producto_original,d$ficha_tecnica_original)),"tableta|capsula|ovulo|dosis|sobre|ampolla"),d$unidad)
 mejor <- !is.na(tipo) & is.finite(d$pum) & ave(d$pum,tipo,FUN=function(x) x==min(x,na.rm=TRUE))==1
 tabla4(data.frame(check.names=FALSE,Pos=seq_along(r$i),Puntaje=round(r$s,4),Comparación=ifelse(mejor,"Mínimo",""),ofertas4(d)))
 },server=FALSE)
 elegido <- shiny::reactive({i <- resultados()$i[input$lista4_rows_selected];shiny::req(length(i)==1,!is.na(i));i})
 output$equiv4 <- DT::renderDT({
 i <- elegido(); o <- obj(); p <- o$p
 b <- p[p$score>=umbral & (p$i==i|p$j==i),]
 shiny::validate(shiny::need(nrow(b)>0,"Sin equivalencias para esta presentación."))
 tabla4(data.frame(check.names=FALSE,Estado=b$estado,Similitud=b$score,ofertas4(o$d[ifelse(b$i==i,b$j,b$i),])))
 },server=FALSE)
 codigo <- shiny::reactive({
 d <- obj()$d[elegido(),]
 if(nzchar(d$producto_comun_id))return(d$producto_comun_id)
 codigo_canasta_db(con,d$id)
 })
 output$agregar4 <- shiny::renderUI({shiny::req(length(codigo())>0);shiny::actionButton("sumar4","Agregar a la canasta")})
 shiny::observeEvent(input$sumar4,{
 shiny::updateSelectizeInput(session,"productos_canasta",selected=unique(c(input$productos_canasta,codigo())))
 shiny::updateTabsetPanel(session,"vista",selected="canasta")
 })
 output$grupo4 <- DT::renderDT({
 d <- obj()$d
 a <- aggregate(precio_cop~tema+comercio,d,median)
 a$Anuncios <- aggregate(precio_cop~tema+comercio,d,length)$precio_cop
 names(a)[1:3] <- c("Tema","Comercio","Mediana COP")
 DT::datatable(a,rownames=FALSE,options=list(pageLength=8,scrollX=TRUE,language=list(search="Buscar tema o comercio",lengthMenu="Mostrar _MENU_ filas",info="_START_ a _END_ de _TOTAL_ filas",infoEmpty="Sin filas",zeroRecords="Sin coincidencias",infoFiltered="(de _MAX_ filas)",paginate=list(previous="Anterior",`next`="Siguiente")))) |>
 DT::formatCurrency("Mediana COP",currency="$ ",digits=2,mark=".",dec.mark=",")
 })
}
