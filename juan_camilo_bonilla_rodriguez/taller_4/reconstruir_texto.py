import argparse
import json
import os
import re
import tempfile
import time
from collections import Counter
from itertools import combinations
from pathlib import Path
import joblib
import numpy as np
import pandas as pd
from threadpoolctl import threadpool_limits
import db
import datos_texto
import texto
import revision
from codigo.config import ROOT,DB_PATH,ahora_iso

UMBRALES=[.10,.15,.20,.25,.30,.35,.40,.50,.60,.70,.80,.90]
UMBRAL=.30
CONSULTAS=[
 ('oximetro bioprotec inplasco','literal','Oxímetro Bioprotec Inplasco; cualquier comercio; otro oxímetro no es relevante.'),
 ('tensiom de muneca','abreviatura','Tensiómetro de muñeca; los equipos de brazo no son relevantes.'),
 ('tensiomtero digital','error','Tensiómetro digital o automático. Se excluyen aneroides manuales.'),
 ('tiras glucoquick 150','presentacion','Tiras Glucoquick: tres cajas de 50 o 150 tiras, sin medidor ni lancetas.'),
 ('termometro','general','Cualquier termómetro. Se excluyen tensiómetros y oxímetros.'),
 ('termometro infantil pato icom','especifica','Termómetro infantil con figura de pato, marca Icom. Otras figuras no son relevantes.'),
 ('prueba de embarazo','fuera','Ningún anuncio: las pruebas de embarazo están fuera de la categoría.'),
 ('glucoquick 50','ambigua','Tiras Glucoquick de 50 sin accesorios. Lancetas y kits, aun con 50 unidades, no son relevantes.')]


def referencias(c,ruta,carpeta):
    ref=db.tabla('''SELECT a.anuncio_id,a.producto_id,a.comparable,c.nombre AS comercio,a.titulo_original,
      a.descripcion_original,a.ean FROM anuncios a JOIN comercios c USING(comercio_id)
      WHERE c.nombre IN (?,?,?) ORDER BY a.anuncio_id''',db.COMERCIOS_NOMBRES,ruta)
    pares=[]
    for pid,g in ref.dropna(subset=['producto_id']).groupby('producto_id'):
        for a,b in combinations(g.to_dict('records'),2):
            if a['comercio']!=b['comercio']:pares.append(dict(anuncio_a=min(a['anuncio_id'],b['anuncio_id']),anuncio_b=max(a['anuncio_id'],b['anuncio_id']),positivo=1,origen='comparables',revision='referencia Taller 1'))
    eanes=[]
    for ean,g in ref.dropna(subset=['ean']).groupby('ean'):
        if len(str(ean)) not in (8,12,13,14):continue
        for a,b in combinations(g.to_dict('records'),2):
            if a['comercio']!=b['comercio']:eanes.append(dict(anuncio_a=min(a['anuncio_id'],b['anuncio_id']),anuncio_b=max(a['anuncio_id'],b['anuncio_id']),ean=str(ean),titulo_a=a['titulo_original'],titulo_b=b['titulo_original']))
    pd.DataFrame(eanes,columns=['anuncio_a','anuncio_b','ean','titulo_a','titulo_b']).to_csv(carpeta/'ean_para_revision.csv',index=False)
    pd.DataFrame(pares).drop_duplicates(['anuncio_a','anuncio_b']).to_csv(carpeta/'referencia_pares.csv',index=False)
    destino=carpeta/'referencia_atributos.csv'
    if not destino.exists():
        elegidos=list(ref.loc[ref.comparable==1,'anuncio_id'])
        for tienda,g in ref[ref.comparable==0].groupby('comercio'):
            elegidos.extend(g.sample(n=min(10,len(g)),random_state=texto.SEMILLA).anuncio_id.tolist())
        r=ref[ref.anuncio_id.isin(elegidos)][['anuncio_id','comercio','titulo_original','descripcion_original','comparable']].copy()
        for campo in ['marca_ref','contenido_ref','unidad_ref','n_unidades_ref','contenido_total_ref','variante_ref','observacion']:r[campo]=''
        r['revisado']=0
        r.to_csv(destino,index=False)
    return ref,pd.DataFrame(pares)


def reconstruir(ruta=DB_PATH,modelos=None,carpeta=None):
    ruta=Path(ruta);modelos=Path(modelos or ROOT/'modelos');carpeta=Path(carpeta or ROOT/'evaluacion')
    modelos.mkdir(exist_ok=True,parents=True);carpeta.mkdir(exist_ok=True,parents=True)
    inicio=time.perf_counter();db.migrar(ruta);datos_texto.crear(ruta)
    d=datos_texto.corpus(ruta).fillna('');corpus=d.to_dict('records')
    pd.DataFrame(CONSULTAS,columns=['consulta','tipo','criterio']).to_csv(carpeta/'consultas.csv',index=False)
    marcas=texto.construir_marcas(corpus)
    documentos=[];atributos=[];planos=[];vocabularios={k:set() for k in ['original','plano','sin_identificadores','normalizado','sin_stopwords','canonico']}
    estadisticas=[]
    for r in corpus:
        titulo=r['titulo_original'];descripcion=texto.texto_plano(r['descripcion_original'])
        ficha=texto.ficha_textual(r['ficha_original_json'])
        base=' '.join([titulo,r['presentacion_original'],descripcion,ficha,r['marca_original']])
        plano=texto.quitar_identificadores(texto.texto_plano(base))
        documentos.append(' '.join(texto.tokens(' '.join([texto.quitar_identificadores(titulo)]*3+[plano]),canonico=True)))
        atributos.append(texto.extraer_atributos(plano,marcas,titulo=titulo));planos.append(plano)
        for paso,s in [('original',base),('plano',texto.texto_plano(base)),('sin_identificadores',plano),('normalizado',texto.normalizar(plano)),('sin_stopwords',' '.join(texto.tokens(plano))),('canonico',' '.join(texto.tokens(plano,True)))]:
            vocabularios[paso].update(s.split())
        estadisticas.append(dict(anuncio_id=r['anuncio_id'],comercio=r['comercio'],sin_descripcion=not bool(descripcion.strip()),
          tokens=len(texto.tokens(plano)),texto_corto=len(texto.tokens(plano))<5,
          html=bool(re.search(r'<[^>]+>',r['descripcion_original'])),json=bool(r['ficha_original_json']),
          emoji=bool(re.search('[\U0001F300-\U0001FAFF]',base)),
          indicios_ingles=bool(re.search(r'\b(?:upper|blood|system|fast|care|plus)\b',base,re.I))))
    vectorizadores,matrices=texto.construir_representaciones(documentos)
    with threadpool_limits(limits=2):modelo,grupos,terminos,evaluados=texto.agrupar(matrices['palabras'],vectorizadores['palabras'])
    propuestos=texto.proponer_pares(corpus,atributos,matrices['caracteres'],umbral=min(UMBRALES))
    referencia,positivos=referencias(d,ruta,carpeta)
    conocidos={(int(r.anuncio_a),int(r.anuncio_b)) for r in positivos.itertuples()}
    revisados_path=carpeta.parent/'pares_revisados.csv'
    revisados=pd.read_csv(revisados_path,keep_default_na=False) if revisados_path.exists() else pd.DataFrame()
    juicios={tuple(sorted((int(r.anuncio_a),int(r.anuncio_b)))):r for r in revisados.itertuples() if int(r.revisado)==1} if not revisados.empty else {}
    referencia_pares={p:1 for p in conocidos}
    referencia_pares.update({p:int(r.equivalente) for p,r in juicios.items()})
    metricas=[]
    for umbral in UMBRALES:
        pred={(r['anuncio_a'],r['anuncio_b']) for r in propuestos if r['puntaje']>=umbral}
        tp=sum(p in pred and y==1 for p,y in referencia_pares.items());fn=sum(p not in pred and y==1 for p,y in referencia_pares.items());fp=sum(p in pred and y==0 for p,y in referencia_pares.items())
        precision=tp/(tp+fp) if tp+fp else 0.;recall=tp/(tp+fn) if tp+fn else 0.
        metricas.append(dict(umbral=umbral,verdaderos_positivos=tp,falsos_positivos=fp,falsos_negativos=fn,precision=precision,recall=recall,f1=2*precision*recall/(precision+recall) if precision+recall else 0.,propuestas=len(pred),sin_etiqueta=sum(p not in referencia_pares for p in pred)))
    pares=[]
    for r in propuestos:
        if r['puntaje']<UMBRAL:continue
        par=(r['anuncio_a'],r['anuncio_b']);j=juicios.get(par)
        if par in conocidos:r.update(estado='validada',motivo='Coincide con la correspondencia manual del Taller 1')
        else:r.update(estado='validada' if j and int(j.equivalente)==1 else 'rechazada' if j else 'propuesta',motivo=j.motivo if j else 'Requiere revisión de identidad')
        pares.append(r)
    firma=texto.huella(corpus)
    nombres={k:' / '.join(terminos[k][:3]) for k in terminos}
    archivo_nombres=carpeta/'nombres_grupos.json'
    if archivo_nombres.exists():
        guardados=json.loads(archivo_nombres.read_text())
        if guardados.get('huella')==firma and guardados.get('k')==len(terminos):nombres.update({int(k):v for k,v in guardados['nombres'].items()})
    with db.conexion(ruta) as con:
        for tabla in ['corpus_texto','atributos_texto','grupos_texto','emparejamientos_auto','grupos_auto_validos']:con.execute('DELETE FROM '+tabla)
        for i,r in enumerate(corpus):
            con.execute('INSERT INTO corpus_texto VALUES(?,?,?,?,?,?)',(r['anuncio_id'],planos[i],documentos[i],len(texto.tokens(planos[i])),int(grupos[i]),firma))
            a=atributos[i]
            con.execute('INSERT INTO atributos_texto VALUES(?,?,?,?,?,?,?,?,?,?,?)',(r['anuncio_id'],*[a[k] for k in ['marca','tipo','contenido','unidad','n_unidades','contenido_total','variante','componentes','confianza_marca']],texto.VERSION))
        for k,ts in terminos.items():con.execute('INSERT INTO grupos_texto VALUES(?,?,?)',(k,nombres[k],json.dumps(ts)))
        for r in pares:con.execute('INSERT INTO emparejamientos_auto VALUES(?,?,?,?,?,?)',tuple(r[k] for k in ['anuncio_a','anuncio_b','puntaje','metodo','estado','motivo']))
        tiendas=dict(zip(d.anuncio_id,d.comercio))
        titulos=dict(zip(d.anuncio_id,d.titulo_original))
        validados=[(r['anuncio_a'],r['anuncio_b']) for r in pares if r['estado']=='validada']
        grupos_confirmados=[g for g in revision.productos_sin_ambiguedad(validados,tiendas) if len(g)==3]
        usados=Counter(a for grupo in grupos_confirmados for a in grupo)
        for grupo in grupos_confirmados:
            if all(usados[a]==1 for a in grupo) and not all(p in conocidos for p in combinations(grupo,2)):
                con.executemany('INSERT INTO grupos_auto_validos VALUES(?,?,?)',[(min(grupo),a,titulos[min(grupo)]) for a in grupo])
        con.commit()
    archivo_tmp=modelos/'indice.tmp'
    minimos=texto.calibrar_minimos(vectorizadores,matrices)
    objeto=dict(vectorizadores=vectorizadores,matrices=matrices,ids=d.anuncio_id.astype(int).tolist(),marcas=marcas,minimos=minimos,
      vocabulario=sorted(set(t for doc in documentos for t in doc.split())),huella=firma,version=texto.VERSION,umbral=UMBRAL)
    joblib.dump(objeto,archivo_tmp,compress=3);os.replace(archivo_tmp,modelos/'indice.joblib')
    medidas=[]
    for nombre,m in matrices.items():
        medidas.append(dict(estrategia=nombre,documentos=m.shape[0],dimension=m.shape[1],no_ceros=m.nnz,densidad=m.nnz/(m.shape[0]*m.shape[1]),bytes=m.data.nbytes+m.indices.nbytes+m.indptr.nbytes))
    pd.DataFrame(estadisticas).to_csv(modelos/'corpus_resumen.csv',index=False)
    pd.DataFrame([dict(paso=k,vocabulario=len(v)) for k,v in vocabularios.items()]).to_csv(modelos/'vocabulario_pasos.csv',index=False)
    pd.DataFrame(medidas).to_csv(modelos/'representaciones.csv',index=False)
    pd.DataFrame(evaluados).to_csv(modelos/'seleccion_grupos.csv',index=False)
    pd.DataFrame(metricas).to_csv(modelos/'metricas_emparejamiento.csv',index=False)
    pd.DataFrame(pares,columns=['anuncio_a','anuncio_b','puntaje','metodo','estado','motivo']).to_csv(modelos/'propuestas.csv',index=False)
    tablas=datos_texto.temas(ruta)
    tablas.to_csv(modelos/'grupos_resumen.csv',index=False)
    top=[]
    for q,tipo,criterio in CONSULTAS:
        corregida,cambios=texto.corregir_consulta(q,objeto['vocabulario'],marcas)
        for estrategia in vectorizadores:
            t0=time.perf_counter();resultado=texto.ranking(corregida,estrategia,vectorizadores,matrices,objeto['ids'],limite=5,minimo=minimos[estrategia])
            milis=(time.perf_counter()-t0)*1000
            for r in resultado:top.append(dict(consulta=q,estrategia=estrategia,posicion=r['posicion'],anuncio_id=r['anuncio_id'],puntaje=r['puntaje'],consulta_corregida=corregida,milisegundos=milis))
    pd.DataFrame(top).to_csv(modelos/'resultados_evaluacion.csv',index=False)
    revision.preparar_listas(carpeta,pd.DataFrame(top),pares,conocidos,d)
    resumen=dict(huella=firma,anuncios=len(d),version=texto.VERSION,umbral=UMBRAL,grupos=len(terminos),minimos=minimos,segundos=time.perf_counter()-inicio,fecha=ahora_iso())
    with db.conexion(ruta) as con:
        con.execute('INSERT OR REPLACE INTO ejecuciones_texto VALUES(?,?,?,?,?,?)',(texto.VERSION,firma,resumen['fecha'],len(d),UMBRAL,json.dumps(resumen)));con.commit()
    (modelos/'resumen.json').write_text(json.dumps(resumen,indent=2))
    (modelos/'marcas.json').write_text(json.dumps(marcas,ensure_ascii=False,indent=2))
    return resumen

def actualizar_indice():
    registro=ROOT/'modelos'/'resumen.json'
    firma=texto.huella(datos_texto.corpus().fillna('').to_dict('records'))
    if not registro.exists() or json.loads(registro.read_text())['huella']!=firma:
        reconstruir()


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--db',default=str(DB_PATH));args=parser.parse_args()
    print(json.dumps(reconstruir(args.db),ensure_ascii=False,indent=2))
