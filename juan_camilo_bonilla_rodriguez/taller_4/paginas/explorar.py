from pathlib import Path

import joblib
import pandas as pd
import plotly.express as px
import streamlit as st

import datos_texto
import texto
from codigo.config import ROOT, COLORES
from interfaz import cop


@st.cache_resource
def cargar_indice(ruta, version):
    return joblib.load(ruta)


COLUMNAS = {'posicion':'Puesto', 'puntaje':'Similitud', 'comercio':'Comercio', 'titulo_original':'Anuncio',
            'marca_extraida':'Marca', 'variante':'Variante', 'contenido_total':'Contenido total', 'unidad':'Unidad',
            'precio':'Precio (COP)', 'fecha_hora':'Fecha del precio', 'precio_unitario':'COP por unidad de contenido',
            'disponibilidad':'Disponibilidad', 'url':'Ver oferta'}


def resultados_estrategia(consulta, estrategia, indice, oferta, limite):
    filas = texto.ranking(consulta, estrategia, indice['vectorizadores'], indice['matrices'], indice['ids'],
                          limite=limite, permitidos=oferta.get('anuncio_id', []), minimo=indice['minimos'][estrategia])
    if not filas:
        st.info('Ningún anuncio es relevante para esta consulta con los filtros elegidos.')
        return
    resultados = pd.DataFrame(filas).merge(oferta, on='anuncio_id', validate='one_to_one')
    st.dataframe(resultados[list(COLUMNAS)].rename(columns=COLUMNAS), hide_index=True,
                 column_config={'Ver oferta':st.column_config.LinkColumn(display_text='Abrir')})
    for (tipo, unidad), grupo in resultados.query("disponibilidad == 'disponible'").dropna(subset=['precio_unitario']).groupby(['tipo','unidad']):
        ganadores = grupo[grupo.precio_unitario == grupo.precio_unitario.min()]
        ofertas = ' · '.join(ganadores.comercio + ' (' + ganadores.titulo_original + ')')
        st.caption(f'Menor precio entre los resultados de {tipo}: {cop(grupo.precio_unitario.min())} por {unidad}. {ofertas}')


def mostrar():
    st.subheader('Buscar un producto')
    archivo = ROOT / 'modelos' / 'indice.joblib'
    indice = cargar_indice(archivo, archivo.stat().st_mtime_ns)
    consulta = st.text_input('¿Qué producto busca?', placeholder='Tiras Glucoquick de 50 unidades', max_chars=120)
    izquierda, derecha = st.columns(2)
    estrategia = izquierda.radio('Comparar por', ['palabras', 'caracteres', 'ambas'], horizontal=True)
    limite = derecha.select_slider('Resultados', options=[5, 10, 20], value=10)
    if not consulta.strip():
        st.info('Escriba el nombre, la marca o la presentación.')
        return
    corregida, cambios = texto.corregir_consulta(consulta, indice['vocabulario'], indice['marcas'])
    if cambios:
        st.caption(f'Se buscó «{corregida}».')
        if st.checkbox('Usar la consulta original'):
            corregida = consulta
    oferta = datos_texto.candidatos(st.session_state['filtros'])
    st.caption('La ejecución lateral selecciona los anuncios observados en esa captura. El precio mostrado es el último registrado para cada anuncio.')
    if estrategia != 'ambas':
        resultados_estrategia(corregida, estrategia, indice, oferta, limite)
        return
    for columna, nombre in zip(st.columns(2), ['palabras', 'caracteres']):
        with columna:
            st.markdown(f'**{nombre.capitalize()}**')
            resultados_estrategia(corregida, nombre, indice, oferta, limite)


def equivalencias():
    st.subheader('Equivalencias entre comercios')
    catalogo = datos_texto.candidatos(st.session_state['filtros'])
    if catalogo.empty:
        st.info('No hay anuncios con estos filtros.')
        return
    nombres = catalogo.set_index('anuncio_id')
    elegido = st.selectbox('Anuncio de partida', nombres.index, format_func=lambda k: f'{nombres.loc[k,"comercio"]} · {nombres.loc[k,"titulo_original"]}')
    pares = datos_texto.equivalentes(elegido)
    if pares.empty:
        st.info('El método no encontró otra oferta con atributos compatibles y suficiente similitud.')
        return
    st.dataframe(pares[['comercio','titulo_original','estado','puntaje','precio','precio_unitario','unidad','fecha_hora','url']].rename(
        columns={'titulo_original':'Anuncio','precio':'Precio (COP)','precio_unitario':'COP por unidad de contenido','fecha_hora':'Fecha del precio'}),
        column_config={'url':st.column_config.LinkColumn(display_text='Abrir')},hide_index=True)
    st.caption('Las presentaciones con tres equivalencias confirmadas aparecen en Mi canasta.')


def temas():
    st.subheader('Temas del catálogo')
    datos = datos_texto.temas()
    figura = px.bar(datos, y='tema', x='anuncios', color='comercio', orientation='h',
                    hover_data={'precio_medio_cop':':,.0f','sin_precio':True}, color_discrete_map=COLORES,
                    labels={'tema':'Tema','anuncios':'Anuncios','comercio':'Comercio','precio_medio_cop':'Precio medio (COP)','sin_precio':'Sin precio'})
    st.plotly_chart(figura)
    st.caption('Cada anuncio cuenta una vez. Pase el cursor sobre un comercio para ver el precio medio de sus anuncios en el grupo.')
