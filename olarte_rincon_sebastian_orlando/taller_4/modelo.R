source("triadas.R",encoding="UTF-8",local=TRUE)
corpus <- function(con){
 d <- DBI::dbGetQuery(con,"SELECT p.*,a.laboratorio_original,a.presentacion_original,a.contenido_original,a.descripcion_original,a.ficha_tecnica_original,a.concentracion_original,a.principio_activo_original,a.marca_original,a.ean FROM v_ultimo_precio p JOIN anuncios a USING(ejecucion_id,comercio_id,producto_comercio_id) WHERE p.incluido_categoria=1 ORDER BY p.comercio_id,p.producto_comercio_id")
 d$id <- paste(d$comercio_id,d$producto_comercio_id,sep=":")
 d[sapply(d,is.character)] <- lapply(d[sapply(d,is.character)],function(x) ifelse(is.na(x),"",x))
 stopifnot(!anyDuplicated(d$id))
 d
}
temas <- function(d){
 x <- normalizar(paste(d$producto_original,d$principio_activo_original))
 x <- gsub("\\b([a-z]|g|ml|gr|mg|x|tubo|caja|frasco|con|topica|topico|sante|mk|genfar|ag|para|dermica)\\b|[0-9%.]"," ",x)
 m <- vectorizar(x); sel <- m$df>=3
 v <- m$tf[,sel]; set.seed(432)
 # Proyección aleatoria a 32 dimensiones sin densificar el corpus.
 y <- as.matrix(v %*% matrix(rnorm(ncol(v)*32),ncol(v),32))
 y <- y/pmax(sqrt(rowSums(y*y)),1e-9)
 ks <- c(5,8,11,14,17,20)
 ind <- sample(nrow(y),min(700,nrow(y)))
 dd <- dist(y[ind,])
 fits <- lapply(ks,function(k) kmeans(y,k,nstart=20,iter.max=100))
 sil <- sapply(fits,function(f)mean(cluster::silhouette(as.integer(factor(f$cluster[ind])),dd)[,3]))
 cl <- fits[[which.max(sil)]]$cluster
 info <- do.call(rbind,lapply(split(seq_along(cl),cl),function(i){
 w <- Matrix::colMeans(v[i,,drop=FALSE])
 top <- m$v[sel][head(order(-w),6)]
 data.frame(tema=paste(unique(cl[i]),paste(top[1:2],collapse=" / ")),n=length(i),terminos=paste(top,collapse=", "),ejemplo=d$producto_original[i[which.max(as.numeric(v[i,,drop=FALSE]%*%w))]])
 }))
 list(info=info,tema=info$tema[cl],sil=data.frame(k=ks,silueta=sil))
}
construir <- function(con){
 d <- corpus(con); a <- atributos(d); d <- cbind(d,a)
 d$pum <- round(d$precio_cop/d$total,2)
 d$bruto <- with(d,paste(producto_original,presentacion_original,descripcion_original,ficha_tecnica_original))
 d$texto <- normalizar(with(d,paste(producto_original,presentacion_original,descripcion_original,principio_activo_original,laboratorio_original,ifelse(is.na(total),"",paste(total,unidad)))))
 m <- vectorizar(d$texto)
 g <- temas(d); d$tema <- g$tema
 p <- pares(d)
 p$izq <- d$id[p$i]; p$der <- d$id[p$j]
 p$metodo <- "Coseno TF-IDF y atributos"
 p$estado <- "propuesta"
 if(file.exists("pares_revisados.csv")){
 r <- read.csv("pares_revisados.csv",fileEncoding="UTF-8",colClasses="character")
 k <- match(paste(p$izq,p$der),paste(r$izq,r$der))
 ok <- r$origen[k] %in% "Revisión humana" & r$estado[k] %in% c("validada","rechazada") & d$producto_original[p$i]==r$A[k] & d$producto_original[p$j]==r$B[k]
 p$estado[which(ok)] <- r$estado[k[which(ok)]]
 }
 pp <- p[p$score>=umbral,]
 DBI::dbWithTransaction(con,{
 DBI::dbWriteTable(con,"canasta_auto",triadas(d,pp),overwrite=TRUE)
 DBI::dbWriteTable(con,"atributos_texto",data.frame(id=d$id,a,tema=d$tema,texto=d$texto),overwrite=TRUE)
 DBI::dbWriteTable(con,"emparejamientos_auto",pp,overwrite=TRUE)
 })
 list(d=d,m=m,g=g,p=p,protegidas=unique(unlist(tokens(normalizar(d$marca_original)))))
}
umbral <- 0.65
evaluar <- function(o){
 d <- o$d
 ix <- which(d$comparable==1|nzchar(d$ean))
 ij <- t(combn(ix,2)); i <- ij[,1];j <- ij[,2]
 igual <- function(x) nzchar(x[i])&x[i]==x[j]
 pos <- igual(d$producto_comun_id)|igual(d$ean)
 keep <- d$comercio_id[i]!=d$comercio_id[j]&((d$comparable[i]==1&d$comparable[j]==1)|(nzchar(d$ean[i])&nzchar(d$ean[j])))
 s <- o$p$score[match(paste(i,j),paste(o$p$i,o$p$j))];s[is.na(s)] <- -1
 do.call(rbind,lapply(c(.3,.4,.48,.55,.65,.75,.85,.95),function(t){
 tp <- sum(keep&pos&s>=t); fp <- sum(keep&!pos&s>=t); fn <- sum(keep&pos&s<t)
 data.frame(umbral=t,tp,fp,fn,precision=tp/(tp+fp),recall=tp/(tp+fn),F1=2*tp/(2*tp+fp+fn))
 }))
}
ranking_eval <- function(o){
 q <- read.csv("consultas.csv",fileEncoding="UTF-8")
 do.call(rbind,lapply(q$consulta,function(x)do.call(rbind,lapply(c("TF-IDF","BM25"),function(m){
 s <- buscar(o,x,m); i <- head(orden(s),5)
 data.frame(consulta=x,estrategia=m,posicion=1:5,id_anuncio=o$d$id[i],nombre=o$d$producto_original[i],puntaje=round(s[i],5))
 }))))
}
