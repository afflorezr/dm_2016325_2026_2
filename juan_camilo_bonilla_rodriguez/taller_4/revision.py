import argparse
import csv
import os
from itertools import combinations
from pathlib import Path

import pandas as pd

from codigo.config import ROOT


def triangulos(pares, tiendas):
    vecinos = {}
    for a, b in pares:
        vecinos.setdefault(a, set()).add(b)
        vecinos.setdefault(b, set()).add(a)
    grupos = set()
    for a, enlaces in vecinos.items():
        for b, c in combinations(enlaces, 2):
            if c in vecinos[b] and len({tiendas[a], tiendas[b], tiendas[c]}) == 3:
                grupos.add(tuple(sorted((a, b, c))))
    return sorted(grupos)


def preparar_listas(carpeta, resultados, pares, conocidos, catalogo):
    raiz = carpeta.parent
    pares_ruta = raiz / 'pares_revisados.csv'
    ean = pd.read_csv(carpeta / 'ean_para_revision.csv')
    claves = {(r.anuncio_a,r.anuncio_b) for r in ean.itertuples()}
    claves.update((r['anuncio_a'],r['anuncio_b']) for r in pares if (r['anuncio_a'],r['anuncio_b']) not in conocidos)
    if not pares_ruta.exists():
        nombres = catalogo.set_index('anuncio_id').titulo_original
        filas = [(a,b,nombres[a],nombres[b],'','',0) for a,b in sorted(claves)]
        pd.DataFrame(filas, columns=['anuncio_a','anuncio_b','titulo_a','titulo_b','equivalente','motivo','revisado']).to_csv(pares_ruta,index=False)
    ruta = raiz / 'evaluacion_consultas.csv'
    if not ruta.exists():
        filas = resultados[['consulta','estrategia','posicion','anuncio_id']].copy()
        filas['relevante'] = ''
        filas.to_csv(ruta,index=False)


def preguntar(etiqueta, opciones=None):
    while True:
        valor = input(etiqueta + ': ').strip()
        if opciones is None or valor in opciones:
            return valor


def revisar(tipo):
    archivos = {'consultas': ROOT/'evaluacion_consultas.csv', 'pares': ROOT/'pares_revisados.csv',
                'atributos': ROOT/'evaluacion'/'referencia_atributos.csv'}
    from datos_texto import corpus
    catalogo = corpus().set_index('anuncio_id')
    criterios = pd.read_csv(ROOT/'evaluacion'/'consultas.csv').set_index('consulta').criterio
    ruta = archivos[tipo]
    with ruta.open() as archivo:
        lector = csv.DictReader(archivo)
        campos = lector.fieldnames
        filas = list(lector)
    for r in filas:
        if r.get('revisado') == '1' or r.get('relevante') in ('0','1'):
            continue
        if tipo=='consultas':
            print(r['consulta'], criterios[r['consulta']], sep='\n')
        for campo in ('anuncio_id','anuncio_a','anuncio_b'):
            if campo in r:
                anuncio = catalogo.loc[int(r[campo])]
                print(anuncio.comercio, anuncio.titulo_original, anuncio.presentacion_original, anuncio.descripcion_original,
                      anuncio.marca_original, sep='\n')
        if tipo=='consultas':
            r['relevante'] = preguntar('¿Cumple el criterio? 1 sí, 0 no', {'0','1'})
        elif tipo=='pares':
            r['equivalente'] = preguntar('¿Misma presentación? 1 sí, 0 si difiere o falta evidencia', {'0','1'})
            r['motivo'] = preguntar('¿Qué texto sustenta su decisión?')
            r['revisado'] = '1'
        else:
            print('Deje vacío lo desconocido. Para varias variantes use « | » entre ellas.')
            for k in campos:
                if k.endswith('_ref'):
                    r[k] = preguntar(k)
            r['revisado'] = '1'
        temporal = ruta.with_suffix('.tmp')
        with temporal.open('w',newline='') as archivo:
            escritor = csv.DictWriter(archivo,fieldnames=campos)
            escritor.writeheader()
            escritor.writerows(filas)
        os.replace(temporal,ruta)


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('tipo',choices=['atributos','pares','consultas'])
    revisar(parser.parse_args().tipo)


def productos_sin_ambiguedad(pares, tiendas):
    vecinos = {}
    for a,b in pares:
        vecinos.setdefault(a,set()).add(b)
        vecinos.setdefault(b,set()).add(a)
    pendientes = set(vecinos)
    grupos = []
    while pendientes:
        componente = set()
        explorar = [pendientes.pop()]
        while explorar:
            a = explorar.pop()
            componente.add(a)
            nuevos = vecinos[a] & pendientes
            explorar.extend(nuevos)
            pendientes.difference_update(nuevos)
        comercios = {tiendas[a] for a in componente}
        if len(comercios)==len(componente) and all(b in vecinos[a] for a,b in combinations(componente,2)):
            grupos.append(sorted(componente))
    return grupos
