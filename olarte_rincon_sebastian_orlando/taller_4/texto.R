invisible(loadNamespace("Matrix"))
plano <- function(x){
 x[is.na(x)] <- ""
 for(i in which(grepl("^\\s*[\\[{]",x))) if(jsonlite::validate(x[i])) x[i] <- paste(unlist(jsonlite::fromJSON(x[i])),collapse=" ")
 x <- gsub("<[^>]*>|&[a-z]+;"," ",x)
 gsub("(?i)\\b(?:invima|ean|sku|registro sanitario)\\b\\s*:?\\s*[a-z0-9.-]*|\\b[0-9]{4}\\s*[a-z]+[-0-9a-z]+|\\b[0-9]{7,}\\b"," ",x,perl=TRUE)
}
limpio <- function(x) stringi::stri_trans_general(tolower(plano(x)),"NFKC; Latin-ASCII")
normalizar <- function(x){
 x <- gsub("(?<=[1-9])\\.(?=\\d{3}\\b)","",limpio(x),perl=TRUE)
 x <- gsub("(?<=\\d),(?=\\d)",".",x,perl=TRUE)
 x <- gsub("(?<=\\d)(?=[a-z%])|(?<=[a-z])(?=\\d)"," ",x,perl=TRUE)
 x <- gsub("[^a-z0-9%.]+|\\.(?![0-9])"," ",x,perl=TRUE)
 dic <- c("gramos?|grs?"="g","mililitros?|mls|cc"="ml","crm|crem|cre"="crema","ung"="unguento","tabs?|tabletas?"="tableta","loc"="locion","sol"="solucion","tub"="tubo","fco"="frasco")
 for(k in names(dic)) x <- gsub(paste0("\\b(",k,")\\b"),dic[k],x)
 trimws(gsub(" +"," ",x))
}
primero <- function(x,pat) stringi::stri_extract_first_regex(x,pat)
cantidad <- function(x){
 x <- normalizar(x)
 x <- gsub("([0-9]+)\\.0+\\b","\\1",x)
 n <- primero(x,"(?:pack|caja|paquete) x \\d+\\b(?! (?:g|ml|mg|l|kg)\\b)|\\b\\d+ (?=frascos|unds?|unidades|tableta|capsula|sobres|ovulos|tubos|dosis|cap\\b|ampollas)|(?<![.])\\b\\d+ (?=frasco x )|\\bx \\d+$")
 n <- as.numeric(primero(n,"\\d+")); n[is.na(n)|n==0] <- 1
 a <- primero(x,"\\b\\d+(?:\\.\\d+)? (?:kg|ml|g|l)\\b")
 u <- sub(".* ","",a)
 v <- as.numeric(sub(" .*","",a))
 v[u %in% c("kg","l")] <- 1000*v[u %in% c("kg","l")]
 u[u %in% "kg"] <- "g"; u[u %in% c("ml","l")] <- "mL"
 sel <- (is.na(a)|grepl("\\b(tableta|cap|capsulas|ovulos|dosis)\\b",x))&(n>1|grepl("tableta|capsula|unidad",x))
 u[sel] <- "unidad"; v[sel] <- 1
 total <- v*n
 dos <- stringi::stri_match_first_regex(x,"(\\d+) ml (\\d+) ml")
 mix <- !is.na(dos[,1]) & n==2
 total[mix] <- as.numeric(dos[mix,2])+as.numeric(dos[mix,3])
 data.frame(total,unidad=u,paquete=n)
}
laboratorios <- function(x){
 x <- trimws(gsub("\\b(laboratorios?|colombia|pharmaceutical|s a s|sas|s a|ltda|de)\\b","",normalizar(x)))
 x <- gsub(" +"," ",x)
 x[x=="franco colombiano"] <- "lafrancol"
 x[x==""] <- NA
 d <- sort(table(x),decreasing=TRUE); gaz <- names(d[d>=2])
 for(z in setdiff(na.omit(unique(x)),gaz)) if(nchar(z)>=7 && length(gaz)){
 dis <- as.numeric(adist(z,gaz))/pmax(nchar(z),nchar(gaz))
 if(min(dis)<=0.12) x[which(x==z)] <- gaz[which.min(dis)]
 }
 x
}
atributos <- function(d){
 s <- normalizar(paste(d$producto_original,d$presentacion_original,d$contenido_original))
 med <- primero(normalizar(d$ficha_tecnica_original),"\\bx \\d+(?:\\.\\d+)? (?:g|ml|dosis|cap|tableta|capsulas?|ovulos?|sobres?)\\b")
 a <- cantidad(paste(s,med))
 lab <- laboratorios(d$laboratorio_original)
 conc <- primero(normalizar(paste(d$producto_original,d$descripcion_original,d$concentracion_original)),"\\b\\d+(?:\\.\\d+)? (?:%|mcg\\b|mg\\b)")
 forma <- primero(s,"\\b(crema|unguento|gel|locion|solucion|tableta|capsulas?|polvo|spray|champu|shampoo|ovulos?|suspension|emulsion|talco|pomada|jabon|laca)\\b")
 data.frame(lab,a,conc,forma)
}
tokens <- function(x) strsplit(trimws(gsub("\\b(el|en|la|del|los|las|de|por|un|una)\\b"," ",x))," +")
vectorizar <- function(x){
 l <- tokens(x); t <- unlist(l); voc <- sort(unique(t[nzchar(t)]))
 j <- match(t,voc); ok <- !is.na(j)
 m <- Matrix::sparseMatrix(i=rep(seq_along(l),lengths(l))[ok],j=j[ok],x=1,dims=c(length(x),length(voc)),dimnames=list(NULL,voc))
 df <- Matrix::colSums(m>0); n <- nrow(m)
 idf <- log((1+n)/(1+df))+1
 tf <- m %*% Matrix::Diagonal(x=idf)
 tf <- Matrix::Diagonal(x=1/pmax(1e-12,sqrt(Matrix::rowSums(tf^2)))) %*% tf
 len <- Matrix::rowSums(m); b <- m
 b@x <- b@x*2.5/(b@x+1.5*(0.25+0.75*len[b@i+1]/mean(len)))
 list(v=voc,idf=idf,tf=tf,b=b %*% Matrix::Diagonal(x=log(1+(n-df+.5)/(df+.5))),df=df)
}
corregir <- function(q,v,protegidas=character()){
 w <- tokens(normalizar(q))[[1]]
 paste(vapply(w,function(z){
 if(z %in% c(v,protegidas,"antimicoticos")||grepl("[0-9%]",z)||nchar(z)<5) return(z)
 dst <- adist(z,v); j <- which.min(dst)
 if(dst[j]<=ifelse(nchar(z)>=8,2,1) && sum(dst==dst[j])==1) v[j] else z
 },""),collapse=" ")
}
buscar <- function(obj,q,metodo="TF-IDF",corregir_q=TRUE){
 m <- obj$m
 z <- if(corregir_q) corregir(q,m$v,obj$protegidas) else normalizar(q)
 z <- gsub("\\bantimicoticos\\b","clotrimazol terbinafina ketoconazol miconazol bifonazol",z)
 a <- tabulate(match(tokens(z)[[1]],m$v),length(m$v))
 w <- a*m$idf
 as.numeric(if(metodo=="BM25") m$b %*% a else m$tf %*% (w/max(1e-12,sqrt(sum(w^2)))))
}
orden <- function(s,idx=seq_along(s)) idx[order(-s[idx],idx)]

compatible <- function(x,y) is.na(x)|is.na(y)|x==y
pares <- function(d){
 # Solo texto del nombre y atributos derivados. Las claves se usan para enlazar salidas.
 nom <- normalizar(d$producto_original)
 raiz <- primero(gsub("\\b(unguento|topico|crema|gel|locion|solucion|tableta|caja|en|de|con|para|el|la)\\b"," ",nom),"[a-z]{3,}")
 marca <- ifelse(raiz %in% c("caladryl","funide","virex","caladerm"),raiz,d$lab)
 marca[grepl("\\bag\\b|amer gen",normalizar(paste(d$producto_original,d$descripcion_original)))] <- "ag"
 variante <- primero(nom,"\\b(nf|max|forte|plus|labial|infantil|pediatrico)\\b")
 clave <- paste(raiz,marca,variante,d$total,d$unidad,d$paquete)
 grupos <- split(which(!is.na(marca)&!is.na(raiz)&!is.na(d$total)),clave[!is.na(marca)&!is.na(raiz)&!is.na(d$total)])
 p <- do.call(rbind,lapply(grupos,function(i) if(length(i)>1)t(combn(i,2))))
 if(is.null(p)) return(data.frame(i=integer(),j=integer(),score=numeric()))
 i <- p[,1]; j <- p[,2]
 ok <- d$comercio_id[i]!=d$comercio_id[j]&compatible(d$conc[i],d$conc[j])&compatible(d$forma[i],d$forma[j])
 i <- i[ok]; j <- j[ok]
 texto <- gsub("\\b(caja|tubo|frasco|topica|topico|x|con|dermica|dermatic)\\b"," ",nom)
 v <- vectorizar(paste(texto,raiz,marca,d$total,d$unidad))$tf
 s <- Matrix::rowSums(v[i,,drop=FALSE]*v[j,,drop=FALSE])
 data.frame(i,j,score=round(s,6))
}
