triadas <- function(d,p){
 p <- p[p$estado=="validada",]
 salida <- data.frame(id=character(),producto_comun_id=character(),producto_comun=character())
 vecinos <- function(k) unique(c(p$j[p$i==k],p$i[p$j==k]))
 for(i in which(d$comercio_id==1 & d$comparable==0)){
 v <- vecinos(i)
 for(j in v[d$comercio_id[v]==2]){
 for(k in intersect(v[d$comercio_id[v]==3],vecinos(j))){
 ix <- c(i,j,k)
 if(any(d$id[ix] %in% salida$id)|any(d$comparable[ix]==1))next
 salida <- rbind(salida,data.frame(id=d$id[ix],producto_comun_id=paste0("A",i),producto_comun=d$producto_original[i]))
 }
 }
 }
 salida
}
