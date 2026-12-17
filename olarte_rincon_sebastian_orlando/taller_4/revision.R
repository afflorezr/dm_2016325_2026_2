library(shiny)
o <- readRDS("indice.rds")
d <- o$d
archivos <- c("evaluacion_consultas.csv","pares_revisados.csv","referencia_atributos.csv")
leer4 <- function(f)read.csv(f,fileEncoding="UTF-8",colClasses="character",na.strings=character())
datos <- lapply(archivos,leer4)
protocolo <- leer4("consultas.csv")
for(i in 1:3) if(is.null(datos[[i]]$origen)) datos[[i]]$origen <- "Revisión asistida por IA"
campos <- list("relevante",c("estado","motivo"),c("lab","total","unidad","paquete","conc","forma"))
indices <- do.call(rbind,lapply(1:3,function(i)data.frame(tipo=i,fila=seq_len(nrow(datos[[i]])))))
app <- shinyApp(fluidPage(
 tags$style("body{max-width:900px;margin:30px auto;background:#f5f8f9;color:#133441} section{background:white;padding:16px;margin:12px 0;border-radius:12px} .btn-primary{background:#12675e}"),
 h2("Revisión final del comparador"),textOutput("avance"),uiOutput("caso"),
 actionButton("prev","Anterior"),actionButton("ok","Confirmar esta revisión y avanzar",class="btn-primary"),actionButton("next1","Omitir"),
 p("Se guarda cada confirmación en el CSV correspondiente. Al finalizar, ejecuta finalizar.R.")),
 function(input,output,session){
 faltan <- which(unlist(lapply(datos,function(x)x$origen!="Revisión humana")))
 pos <- reactiveVal(if(length(faltan))faltan[1] else 1L)
 output$avance <- renderText(paste("Registro",pos(),"de",nrow(indices),"·",sum(unlist(lapply(datos,function(x)x$origen=="Revisión humana"))),"confirmados"))
 ficha <- function(id){
 z <- d[match(id,d$id),]
 tags$section(h4(z$producto_original),p(z$comercio,"·",z$laboratorio_original),p(z$presentacion_original,z$contenido_original,z$concentracion_original),p(z$descripcion_original),p(z$ficha_tecnica_original))
 }
 output$caso <- renderUI({
 k <- indices$tipo[pos()]; x <- datos[[k]][indices$fila[pos()],]
 tagList(switch(k,
 tagList(h3(x$consulta),p(protocolo$criterio[protocolo$consulta==x$consulta]),p(x$estrategia,"· Posición",x$posicion),ficha(x$id_anuncio)),
 tagList(h3("¿Es la misma presentación?"),ficha(x$izq),ficha(x$der)),
 tagList(h3("Atributos de referencia"),ficha(x$id))),
 lapply(campos[[k]],function(n)switch(n,relevante=radioButtons(n,"Relevante",c("Sí"="1","No"="0"),x[[n]],inline=TRUE),
 estado=radioButtons(n,"Decisión",c("validada","rechazada"),x[[n]],inline=TRUE),
 textInput(n,n,x[[n]]))))
 })
 observeEvent(input$prev,pos(max(1,pos()-1)))
 observeEvent(input$next1,pos(min(nrow(indices),pos()+1)))
 observeEvent(input$ok,{
 k <- indices$tipo[pos()]; j <- indices$fila[pos()]
 for(n in campos[[k]]) datos[[k]][j,n] <<- input[[n]]
 datos[[k]]$origen[j] <<- "Revisión humana"
 write.csv(datos[[k]],archivos[k],row.names=FALSE,na="",fileEncoding="UTF-8")
 if(pos()<nrow(indices))pos(pos()+1) else showNotification("Último caso guardado. Comprueba el total de confirmaciones.")
 })
})
if(interactive()) runApp(app,host="127.0.0.1",launch.browser=TRUE)
