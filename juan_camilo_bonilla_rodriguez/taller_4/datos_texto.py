import json
from pathlib import Path
import pandas as pd
import db
from codigo.config import DB_PATH, ROOT

ESQUEMA='''
CREATE TABLE IF NOT EXISTS corpus_texto(
 anuncio_id INTEGER PRIMARY KEY REFERENCES anuncios, texto_plano TEXT NOT NULL,
 texto_normalizado TEXT NOT NULL, tokens INTEGER NOT NULL, grupo_id INTEGER, huella TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS atributos_texto(
 anuncio_id INTEGER PRIMARY KEY REFERENCES anuncios, marca TEXT, tipo TEXT,
 contenido REAL, unidad TEXT, n_unidades INTEGER, contenido_total REAL, variante TEXT,
 componentes TEXT, confianza_marca REAL, version TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS grupos_texto(
 grupo_id INTEGER PRIMARY KEY,nombre TEXT NOT NULL,terminos_json TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS emparejamientos_auto(
 anuncio_a INTEGER REFERENCES anuncios,anuncio_b INTEGER REFERENCES anuncios,
 puntaje REAL NOT NULL,metodo TEXT NOT NULL,estado TEXT NOT NULL CHECK(estado IN('propuesta','validada','rechazada')),
 motivo TEXT,PRIMARY KEY(anuncio_a,anuncio_b),CHECK(anuncio_a<anuncio_b));
CREATE TABLE IF NOT EXISTS ejecuciones_texto(
 version TEXT NOT NULL,huella TEXT PRIMARY KEY,fecha TEXT NOT NULL,anuncios INTEGER NOT NULL,
 umbral REAL NOT NULL,metadatos_json TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS grupos_auto_validos(
 grupo_id INTEGER NOT NULL,anuncio_id INTEGER PRIMARY KEY REFERENCES anuncios,nombre TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS idx_texto_grupo ON corpus_texto(grupo_id);
CREATE INDEX IF NOT EXISTS idx_auto_b ON emparejamientos_auto(anuncio_b,estado);
CREATE VIEW IF NOT EXISTS v_busqueda AS
 SELECT a.anuncio_id,c.nombre AS comercio,a.titulo_original,a.categoria_sitio,
 v.precio,v.fecha_hora,v.corrida_id,COALESCE(v.url,a.url) AS url,v.disponibilidad,
 a.marca_std,a.subcategoria_std,a.comparable,v.promocion,
 t.marca AS marca_extraida,t.tipo,t.contenido,t.unidad,t.n_unidades,t.contenido_total,
 t.variante,t.componentes,CASE WHEN t.contenido_total>0 THEN v.precio/t.contenido_total END AS precio_unitario,
 ct.grupo_id,g.nombre AS tema,ga.grupo_id AS grupo_auto
 FROM anuncios a JOIN comercios c USING(comercio_id)
 JOIN corpus_texto ct USING(anuncio_id) JOIN atributos_texto t USING(anuncio_id)
 LEFT JOIN v_ultimo_precio v USING(anuncio_id) LEFT JOIN grupos_texto g ON g.grupo_id=ct.grupo_id
 LEFT JOIN grupos_auto_validos ga USING(anuncio_id);
'''


def corpus(ruta=DB_PATH):
    return db.tabla('''SELECT a.anuncio_id,c.nombre AS comercio,a.titulo_original,
      COALESCE(a.descripcion_original,'') AS descripcion_original,
      COALESCE(a.presentacion_original,'') AS presentacion_original,
      COALESCE(a.ficha_original_json,'') AS ficha_original_json,
      COALESCE(a.marca_original,'') AS marca_original
      FROM anuncios a JOIN comercios c USING(comercio_id)
      WHERE c.nombre IN (?,?,?) ORDER BY a.anuncio_id''',db.COMERCIOS_NOMBRES,ruta)


def crear(ruta=DB_PATH):
    with db.conexion(ruta) as con:con.executescript(ESQUEMA)


def candidatos(f,ruta=DB_PATH):
    tiendas=f.get('comercios',db.COMERCIOS_NOMBRES)
    if not tiendas:return pd.DataFrame()
    filtros=['comercio IN ('+','.join('?' for _ in tiendas)+')'];params=list(tiendas)
    if not set(tiendas)<=set(db.COMERCIOS_NOMBRES):raise ValueError('Comercio desconocido')
    for clave,col in [('marca','marca_std'),('subcategoria','subcategoria_std'),('tema','grupo_id')]:
        if f.get(clave) is not None:filtros.append(col+'=?');params.append(f[clave])
    if f.get('corrida'):
        filtros.append('EXISTS (SELECT 1 FROM v_catalogo p WHERE p.anuncio_id=v_busqueda.anuncio_id AND p.corrida_id=?)')
        params.append(f['corrida'])
    if f.get('busqueda'):
        filtros.append("instr(lower(titulo_original || ' ' || (SELECT texto_plano FROM corpus_texto WHERE anuncio_id=v_busqueda.anuncio_id)), lower(?))>0")
        params.append(f['busqueda'])
    if f.get('promociones'):filtros.append('promocion=1')
    if f.get('comparables'):filtros.append('comparable=1')
    if f.get('desde'):filtros.append('substr(fecha_hora,1,10)>=?');params.append(str(f['desde']))
    if f.get('hasta'):filtros.append('substr(fecha_hora,1,10)<=?');params.append(str(f['hasta']))
    filtros.append('(precio IS NULL OR precio BETWEEN ? AND ?)');params.extend([float(f.get('minimo',0)),float(f.get('maximo',1e12))])
    return db.tabla('SELECT * FROM v_busqueda WHERE '+' AND '.join(filtros),params,ruta)


def equivalentes(anuncio_id,ruta=DB_PATH):
    return db.tabla('''SELECT v.*,e.puntaje,e.metodo,e.estado,e.motivo
      FROM emparejamientos_auto e JOIN v_busqueda v ON v.anuncio_id=CASE WHEN e.anuncio_a=? THEN e.anuncio_b ELSE e.anuncio_a END
      WHERE e.anuncio_a=? OR e.anuncio_b=? ORDER BY e.puntaje DESC''',[int(anuncio_id)]*3,ruta)


def temas(ruta=DB_PATH):
    return db.tabla('''SELECT grupo_id,tema,comercio,COUNT(*) AS anuncios,AVG(precio) AS precio_medio_cop,
      SUM(precio IS NULL) AS sin_precio FROM v_busqueda GROUP BY grupo_id,tema,comercio ORDER BY grupo_id,comercio''',ruta=ruta)
