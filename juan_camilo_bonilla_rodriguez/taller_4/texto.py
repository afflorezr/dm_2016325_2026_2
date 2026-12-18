import hashlib
import html
import json
import re
import unicodedata
from collections import Counter
from pathlib import Path
import joblib
import numpy as np
import pandas as pd
from bs4 import BeautifulSoup
from rapidfuzz.distance import Levenshtein
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.metrics import silhouette_score
from sklearn.cluster import KMeans

VERSION='1.1'
SEMILLA=2026
STOPWORDS={'el','la','los','las','un','una','unos','unas','de','del','y','en','al','se','su','sus','es','son','por'}
MARCAS_BASE={'glucoquick':['glucoquick','glucoquic','gluco','reactucoquic','diabetrics'],
'mediclas':['mediclas'],'omron':['omron'],'one touch':['one touch','onetouch'],
'accu-chek':['accu chek','accu-chek'],'microlife':['microlife'], 'icom':['icom'],
'nti':['nti','new trade international'],'alfa':['alfa','alfasafe'],
'termocare':['termocare'],'oxicare':['oxicare'],'berri':['berri'],
'bioprotec':['bioprotec'],'inplasco':['inplasco'],'supreme':['supreme'],
'prosodent':['prosodent'],'starmed':['starmed'],'homelife':['homelife'],
'oxilife':['oxilife'],'yuwell':['yuwell'],'aomais':['aomais'],
'advocate':['advocate'],'vivachek':['vivachek'],'abbott':['abbott','freestyle','optium'],
'on call':['on call'],'glucocare':['glucocare'],'premier':['premier'],'unitest':['unitest']}
SINONIMOS={'tensiom':'tensiometro','tensiometros':'tensiometro','termometros':'termometro',
'oximetros':'oximetro','pulsioximetro':'oximetro','pulsoximetro':'oximetro',
'glucometros':'glucometro','glucometricas':'glucometria','reactiv':'reactivas',
'react':'reactivas','unds':'unidades','uds':'unidades','und':'unidades','uni':'unidades',
'esteril':'esteriles','pag':'pague','llev':'lleve','g30a':'g30','fexible':'flexible',
'glucometalla':'glucometria','inflarojo':'infrarrojo','inflarrojo':'infrarrojo'}
VARIANTES=['negro','blanco','azul','verde','pato','oso','leon','vaca','infantil','pediatrico','adulto','flexible','rigida','muneca','brazo','bluetooth','sin azucar','con fragancia','para bebe']
CONSULTAS_CALIBRACION=['protector solar','shampoo anticaspa','panales etapa 3','vitamina c 500 mg','crema dental','acetaminofen 500','toallas higienicas','alcohol antiseptico']


def texto_plano(texto):
    if texto is None or isinstance(texto,float) and np.isnan(texto):return ''
    if isinstance(texto,(dict,list)):return ' '.join(texto_plano(x) for x in (texto.values() if isinstance(texto,dict) else texto))
    s=str(texto)
    if s.strip().startswith(('{','[')):
        try:return texto_plano(json.loads(s))
        except (ValueError,TypeError):pass
    soup=BeautifulSoup(html.unescape(s),'html.parser')
    for n in soup(['script','style']):n.decompose()
    return re.sub(r'\s+',' ',soup.get_text(' ',strip=True)).strip()


def quitar_identificadores(s):
    s=re.sub(r'(?i)(?:ean|sku|invima|registro sanitario|codigo de barras|código de barras|referencia interna)\s*[:#]?\s*[a-z0-9./-]+',' ',s)
    s=re.sub(r'https?://\S+',' ',s)
    return re.sub(r'\b\d{8,14}\b',' ',s)


def normalizar(texto):
    s=unicodedata.normalize('NFKC',texto_plano(texto)).lower()
    s=''.join(c for c in unicodedata.normalize('NFD',s) if unicodedata.category(c)!='Mn')
    s=re.sub(r'(?<=\d)[.](?=\d{3}\b)','',s)
    s=re.sub(r'(?<=\d),(?=\d)', '.',s)
    s=re.sub(r'(?<=\d)(?=[a-z])|(?<=[a-z])(?=\d)', ' ',s)
    s=re.sub(r'[^a-z0-9.+]+',' ',s)
    s=re.sub(r'(?<!\d)[.]|[.](?!\d)',' ',s)
    return re.sub(r'\s+',' ',s).strip()


def tokens(texto,canonico=False):
    ts=re.findall(r'\d+(?:\.\d+)?|[a-z]+',normalizar(texto))
    if canonico:ts=[SINONIMOS.get(t,t) for t in ts]
    return [t for t in ts if t not in STOPWORDS]


def ficha_textual(s):
    if not s:return ''
    try:d=json.loads(s)
    except (ValueError,TypeError):return ''
    def limpiar(x):
        if isinstance(x,dict):
            return {k:limpiar(v) for k,v in x.items() if not re.search(r'(?i)sku|ean|invima|barras|images|currency|stock|purchas|categories|url|href|\bid\b',k)}
        if isinstance(x,list):return [limpiar(v) for v in x]
        return x
    return quitar_identificadores(texto_plano(limpiar(d.get('attributes', [])))) if isinstance(d,dict) else ''


def construir_marcas(corpus):
    total=' '.join(normalizar(r.get('titulo_original','')+' '+r.get('descripcion_original','')) for r in corpus)
    lista={k:[a for a in v if re.search(r'\b'+re.escape(normalizar(a))+r'\b',total)] for k,v in MARCAS_BASE.items()}
    for r in corpus:
        original=normalizar(r.get('marca_original',''))
        if original and original not in ['sin fabricante','sin marca']:
            lista.setdefault(original,[original])
    return {k:v for k,v in lista.items() if v}


def extraer_marca(texto,marcas):
    n=normalizar(texto)
    candidatos=[]
    for canon,aliases in marcas.items():
        for alias in aliases:
            a=normalizar(alias)
            if re.search(r'\b'+re.escape(a)+r'\b',n):candidatos.append((n.index(a),-len(a),canon,1.0))
    if candidatos:return min(candidatos)[2:]
    for palabra in n.split():
        if len(palabra)<5 or any(c.isdigit() for c in palabra):continue
        for canon,aliases in marcas.items():
            for alias in aliases:
                if ' ' in alias or len(alias)<5:continue
                sim=Levenshtein.normalized_similarity(palabra,alias)
                if sim>=.90:return canon,float(sim)
    return None,0.0


def extraer_atributos(texto,marcas=None,titulo=None):
    bruto=texto_plano(texto);s=normalizar(bruto);t=normalizar(titulo if titulo is not None else texto)
    marca,conf=extraer_marca(bruto,marcas or MARCAS_BASE)
    if re.search(r'lanceta',t) and not re.search(r'tiras?|glucometro',t):tipo='lancetas'
    elif re.search(r'tiras?|tirillas?|reactucoquic',t):tipo='tiras'
    elif re.search(r'glucometro|lector freestyle|advocate|vivachek',t):tipo='glucometro'
    elif re.search(r'tensiometro|presion arterial|presion sanguinea',t):tipo='tensiometro'
    elif re.search(r'oximetro|pulsioximetro|pulsoximetro',t):tipo='oximetro'
    elif 'termometro' in t:tipo='termometro'
    else:tipo=None
    tiene_tiras=bool(re.search(r'tiras?|tirillas?|reactucoquic',t))
    tiene_lancetas='lanceta' in t
    tiene_medidor=bool(re.search(r'glucometro|medidor',t)) and (bool(re.search(r'\+|kit|oferta|gratis',(titulo if titulo is not None else bruto).lower())) or tiene_lancetas)
    if tiene_tiras and (tiene_lancetas or tiene_medidor):tipo='kit'
    if 'kit' in t and (tipo in ('glucometro','tiras') or 'glucometria' in t):tipo='kit'
    cantidad=None;unidad=None;paquetes=1;componentes={}
    medidas=list(re.finditer(r'\b(\d+(?:\.\d+)?)\s*(ml|mililitros?|litros?|l|mg|kg|g|gramos?)\b',t))
    if medidas:
        m=medidas[0];cantidad=float(m[1]);u=m[2]
        factor,unidad=(1000,'mL') if u in ('l','litro','litros') else (1000,'g') if u=='kg' else (.001,'g') if u=='mg' else (1,'mL') if u.startswith(('ml','mililitro')) else (1,'g')
        cantidad*=factor
    pm=re.search(r'(?:pack|paquete|combo)\s*(?:x\s*)?(\d+)\b|\b(\d+)\s*(?:unidades|envases|frascos|cajas)\s*(?:de|x)\s*\d+',t)
    if pm:paquetes=int(next(g for g in pm.groups() if g))
    pago=re.search(r'(?:pague|pag)\s*\d+\s*(?:y\s*)?(?:lleve|llev)\s*(\d+)',t)
    if pago:paquetes=int(pago[1])
    multi=re.search(r'\bx\s*(\d+)\s*x\s*(\d+)',t)
    if multi:paquetes=int(multi[1]);cantidad=float(multi[2]);unidad='unidad'
    if cantidad is None and tipo in ('tiras','lancetas','kit'):
        m=re.search(r'\bx\s*(\d+)\b|\b(\d+)\s*(?:unidades?|unds?|uds|uni|tiras|lancetas|tabletas|tiras)\b',t)
        if not m and tipo in ('tiras','lancetas','kit'):
            m=re.search(r'\b(25|50|100|150|200)\b',t)
        if m:cantidad=float(next(g for g in m.groups() if g));unidad='unidad'
    if cantidad is None and tipo in ('termometro','oximetro','tensiometro','glucometro'):
        cantidad=1.;unidad='unidad'
    if tipo=='kit':
        if tiene_tiras:componentes['tiras']=cantidad
        lancetas=re.search(r'\blancetas\s*(?:x\s*)?(\d+)\b|\b(\d+)\s*lancetas\b',s)
        if tiene_lancetas or tiene_medidor and lancetas:
            componentes['lancetas']=int(next(g for g in lancetas.groups() if g)) if lancetas else None
        if tiene_medidor:componentes['glucometro']=1
        if 'mediclas' in t and not componentes:componentes['medidor']=1
        cantidad=1.;unidad='unidad';paquetes=1
    variantes=[]
    for p in VARIANTES:
        if re.search(r'\b'+p+r'\b',t):variantes.append(p)
    modelos=re.findall(r'\b(?:hem|mc|bp|hk|as|mt|bm|fs|ja|lt|gmdpx|yd|yt|runi)[ -]?\d+[a-z0-9 -]*',normalizar(titulo or texto))
    modelos=[re.match(r'[a-z]+\s*\d+\s*[a-z]*(?:\s*\d+)?',m)[0].replace(' ','') for m in modelos]
    if modelos:variantes.extend(sorted(set(modelos)))
    if marca=='glucoquick' and tipo in ('tiras','kit'):
        if re.search(r'\bg\s*30\s*a?\b',t):variantes.append('g30')
    if marca=='one touch':
        for p in ['ultra','select plus','delica']:
            if p in t:variantes.append(p)
    total=cantidad*paquetes if cantidad is not None else None
    return dict(marca=marca,tipo=tipo,contenido=cantidad,unidad=unidad,n_unidades=paquetes,
        contenido_total=total,variante=' | '.join(sorted(set(variantes))),
        componentes=json.dumps(componentes,sort_keys=True,ensure_ascii=False),confianza_marca=conf)


def corregir_consulta(consulta,vocabulario,marcas=None):
    vocab=set(vocabulario);protegidas=set()
    for k,aliases in (marcas or MARCAS_BASE).items():
        for a in [k,*aliases]:protegidas.update(tokens(a))
    salida=[];cambios=[]
    for t in tokens(consulta):
        nuevo=t
        if t not in SINONIMOS and t not in vocab and t not in protegidas and not any(c.isdigit() for c in t) and len(t)>=4:
            limite=1 if len(t)<7 else 2
            opciones=[(Levenshtein.distance(t,v),v) for v in vocab if abs(len(v)-len(t))<=limite and v.isalpha() and v not in protegidas]
            if opciones:
                distancia,candidato=min(opciones)
                if distancia<=limite and (len(opciones)==1 or sum(d==distancia for d,v in opciones)==1):nuevo=candidato
        if nuevo!=t:cambios.append((t,nuevo))
        salida.append(nuevo)
    return ' '.join(salida),cambios


def construir_representaciones(documentos):
    representaciones={
      'palabras':TfidfVectorizer(ngram_range=(1,2),token_pattern=r'(?u)\b\w[\w.]*\b',max_features=12000,min_df=1,sublinear_tf=True,dtype=np.float32),
      'caracteres':TfidfVectorizer(analyzer='char_wb',ngram_range=(3,5),max_features=20000,min_df=2,sublinear_tf=True,dtype=np.float32)}
    matrices={k:v.fit_transform(documentos).tocsr() for k,v in representaciones.items()}
    return representaciones,matrices


def puntajes(consulta,estrategia,vectorizadores,matrices):
    q=' '.join(tokens(quitar_identificadores(consulta),canonico=True))
    vector=vectorizadores[estrategia].transform([q])
    resultado=(matrices[estrategia]@vector.T).tocoo()
    salida=np.zeros(matrices[estrategia].shape[0],dtype=np.float32)
    salida[resultado.row]=resultado.data
    return salida


def sin_numeros(consulta):
    return ' '.join(t for t in tokens(consulta) if len(t)>1 and not any(c.isdigit() for c in t))


def calibrar_minimos(vectorizadores,matrices,consultas=CONSULTAS_CALIBRACION):
    return {e:round(float(np.ceil(max(puntajes(sin_numeros(q),e,vectorizadores,matrices).max() for q in consultas)*100))/100+.01,2) for e in vectorizadores}


def ranking(consulta,estrategia,vectorizadores,matrices,ids,limite=10,permitidos=None,minimo=.08):
    texto_consulta=sin_numeros(consulta)
    if not texto_consulta:return []
    scores=puntajes(consulta,estrategia,vectorizadores,matrices)
    apoyo=puntajes(texto_consulta,estrategia,vectorizadores,matrices)
    permitidos=set(ids) if permitidos is None else set(permitidos)
    orden=sorted(((int(a),float(s)) for a,s,b in zip(ids,scores,apoyo) if int(a) in permitidos and b>=minimo),key=lambda x:(-x[1],x[0]))
    return [dict(anuncio_id=a,puntaje=s,posicion=i+1) for i,(a,s) in enumerate(orden[:limite])]


def componentes_compatibles(a,b):
    ca=json.loads(a or '{}');cb=json.loads(b or '{}')
    if set(ca)!=set(cb):return False
    return all(ca[k] is None or cb[k] is None or ca[k]==cb[k] for k in ca)


def variantes_compatibles(a,b):
    va=set(a.split(' | '))-{''};vb=set(b.split(' | '))-{''}
    if {v for v in va if v in VARIANTES}!={v for v in vb if v in VARIANTES}:return False
    ma=va-set(VARIANTES);mb=vb-set(VARIANTES)
    return not ma or not mb or ma==mb


def compatibles(a,b):
    for campo in ['marca','tipo','unidad']:
        if not a.get(campo) or a.get(campo)!=b.get(campo):return False
    for campo in ['contenido','contenido_total','n_unidades']:
        if a.get(campo) is None or b.get(campo) is None or a[campo]!=b[campo]:return False
    if a.get('tipo')=='kit' and not json.loads(a.get('componentes') or '{}'):return False
    return componentes_compatibles(a.get('componentes'),b.get('componentes')) and variantes_compatibles(a.get('variante',''),b.get('variante',''))


def proponer_pares(corpus,atributos,matriz,umbral=.20):
    salida=[]
    for i,a in enumerate(corpus):
        ai=atributos[i]
        for j in range(i+1,len(corpus)):
            b=corpus[j]
            if a['comercio']==b['comercio'] or not compatibles(ai,atributos[j]):continue
            sim=float(matriz[i].multiply(matriz[j]).sum())
            if sim>=umbral:salida.append(dict(anuncio_a=int(a['anuncio_id']),anuncio_b=int(b['anuncio_id']),puntaje=sim,metodo='TF-IDF caracteres + atributos',estado='propuesta'))
    return salida


def agrupar(matriz,vectorizador,ks=range(3,16),fraccion_minima=.05):
    tamano_minimo=int(np.ceil(fraccion_minima*matriz.shape[0]))
    evaluados=[];modelos={}
    for k in ks:
        if k>=matriz.shape[0]:continue
        modelo=KMeans(n_clusters=k,random_state=SEMILLA,n_init=20,max_iter=300)
        grupos=modelo.fit_predict(matriz)
        menor=int(np.bincount(grupos).min())
        evaluados.append(dict(k=k,silueta=float(silhouette_score(matriz,grupos,metric='cosine')),inercia=float(modelo.inertia_),
            grupo_menor=menor,cumple_tamano=menor>=tamano_minimo))
        modelos[k]=(modelo,grupos)
    validos=[e for e in evaluados if e['cumple_tamano']] or evaluados
    elegido=max(validos,key=lambda e:e['silueta'])['k']
    for e in evaluados:e['elegido']=e['k']==elegido
    modelo,grupos=modelos[elegido]
    vocab=vectorizador.get_feature_names_out()
    terminos={i:[str(vocab[j]) for j in centro.argsort()[-10:][::-1]] for i,centro in enumerate(modelo.cluster_centers_)}
    return modelo,grupos,terminos,evaluados


def huella(corpus):
    campos=[{k:r.get(k) for k in ('anuncio_id','comercio','titulo_original','descripcion_original','presentacion_original','ficha_original_json','marca_original')} for r in corpus]
    return hashlib.sha256((VERSION+json.dumps(campos,sort_keys=True,ensure_ascii=False,default=str)).encode()).hexdigest()


def metricas_busqueda(tabla):
    registros=[]
    for (consulta,estrategia),g in tabla.groupby(['consulta','estrategia']):
        relevantes=g[g.relevante==1]
        rr=0. if relevantes.empty else 1./float(relevantes.posicion.min())
        registros.append(dict(consulta=consulta,estrategia=estrategia,precision_5=float(g.relevante.sum())/5,mrr_5=rr))
    return pd.DataFrame(registros)
