import pytest
from texto import normalizar, extraer_atributos, corregir_consulta, construir_representaciones, ranking, compatibles
from revision import triangulos


def test_normalizar():
    assert normalizar('<b>TERMÓMETRO</b> de 1,5 L') == 'termometro de 1.5 l'


@pytest.mark.parametrize('titulo,total,n', [('Pack x 3 de 200 g',600,3),('2 envases de 1,5 L',3000,2)])
def test_paquetes(titulo,total,n):
    a=extraer_atributos(titulo)
    assert (a['contenido_total'],a['n_unidades'])==(total,n)


def test_correccion():
    consulta,cambios=corregir_consulta('tensiomtero Omron 50',{'tensiometro','otro'})
    assert consulta=='tensiometro omron 50'
    assert cambios==[('tensiomtero','tensiometro')]


@pytest.mark.parametrize('estrategia',['palabras','caracteres'])
def test_orden(estrategia):
    v,m=construir_representaciones(['termometro digital infantil','termometro flexible','oximetro digital'])
    r=ranking('termometro digital infantil',estrategia,v,m,[1,2,3])
    assert r[0]['anuncio_id']==1
    assert not ranking('zzzzzz',estrategia,v,m,[1,2,3])


def test_presentaciones_distintas():
    def atributos(n):
        return extraer_atributos(f'Tiras Glucoquick {n} ml')
    assert compatibles(atributos(400),atributos(400))
    assert not compatibles(atributos(400),atributos(700))


def test_canasta_exige_tres_pares_confirmados():
    tiendas={1:'A',2:'B',3:'C'}
    assert not triangulos([(1,2),(2,3)],tiendas)
    assert triangulos([(1,2),(2,3),(1,3)],tiendas)==[(1,2,3)]
