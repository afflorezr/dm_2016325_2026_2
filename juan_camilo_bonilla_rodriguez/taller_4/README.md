# Buscar y comparar equipos de salud en Colombia

**Aplicación publicada:** https://dm201632520262-m7dqjgt6thi9pf33y46dsj.streamlit.app/

El catálogo reúne 140 anuncios de Habib, Farmaprime y Farmaweb. Se pueden buscar termómetros, tensiómetros, glucómetros, tiras reactivas, lancetas y oxímetros por el nombre con que uno los conoce, consultar el historial de precios o calcular el costo de una canasta.

## Ejecutar la aplicación

Desde esta carpeta, con Python 3.14, ejecute los siguientes comandos. Para Windows, la activación del entorno es `.venv\Scripts\activate`.

```bash
python -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python -m streamlit run app.py
```

La base y los índices de texto están incluidos. La primera búsqueda funciona sin conexión. En **Datos y actualización** se puede consultar los comercios o reprocesar las capturas guardadas en `raw/`. Al terminar, la aplicación comprueba si cambió el texto del catálogo y reconstruye el índice cuando hace falta. Un cambio de precio se refleja directamente desde SQLite. En Community Cloud, una actualización local del servidor puede perderse si la instancia se reinicia.

## Reproducir el análisis

```bash
python reconstruir_texto.py
python -m pytest -q
python scraper.py --verificar
python -m nbconvert --execute --to notebook --inplace taller_4.ipynb
python -m nbconvert --to html taller_4.ipynb
```

El primer comando reconstruye los atributos, los índices TF-IDF, los grupos y los pares propuestos a partir de SQLite. El último par regenera el informe y su versión para navegador. Las pruebas trabajan con ejemplos y bases temporales.

- `app.py`, `interfaz.py` y `paginas/` contienen la navegación, los filtros y las páginas de consulta.
- `db.py` y `datos_texto.py` reúnen las consultas de precios, canastas y texto. El historial, los anuncios originales y las tablas de análisis están en `comparador_precios.sqlite`.
- `scraper.py`, `validacion.py`, `auditoria.py`, `codigo/`, `datos/` y `raw/` permiten actualizar y auditar las capturas.
- `texto.py` contiene las funciones que comparten el buscador y el informe. En `modelos/` se guardan el índice y los resultados de la reconstrucción.
- `evaluacion/` contiene los criterios de relevancia, la muestra de atributos y la referencia histórica. Las decisiones sobre el buscador y las equivalencias se registran en `evaluacion_consultas.csv` y `pares_revisados.csv`.

### Revisión de los anuncios

```bash
python revision.py consultas
python revision.py pares
python revision.py atributos
```

Cada comando muestra el anuncio original y guarda cada respuesta antes de pasar a la siguiente. Al reabrirlo continúa por la primera fila sin revisar. Para los atributos, use la marca comercial, el contenido de un envase, su unidad (g, mL o unidad), el número de envases y el contenido total. Una caja de 50 tiras tiene contenido 50 y un envase; una promoción de tres cajas tiene contenido total 150. En equipos individuales use una unidad. En kits registre un kit como unidad. Conserve vacíos los atributos desconocidos. Después de completar la revisión vuelva a generar los índices y el informe.

## Qué se encuentra en el catálogo

1. El 17 de noviembre de 2026, el oxímetro Bioprotec Inplasco costaba 86 700 COP en Farmaweb, 91 400 en Habib y 91 700 en Farmaprime. La diferencia máxima era de 5 000 COP antes del envío. La búsqueda «oximetro bioprotec inplasco» permite ver las tres ofertas.
2. El buscador falla cuando la consulta no dice qué tipo de artículo se busca. Escribir «glucoquick 50» también devuelve lancetas y kits, y con la estrategia de caracteres el primer resultado es incluso un tensiómetro de la misma marca. Las dos estrategias empatan en las consultas de evaluación (Precision@5 de 0,60 y MRR@5 de 0,79), pero fallan en consultas distintas: palabras no encuentra la caja de 50 tiras, y caracteres no encuentra la promoción de 3 cajas cuando se escribe «tiras glucoquick 150».
3. El grupo de oxímetros de pulso contiene ocho anuncios, repartidos entre los tres comercios. Los tres anuncios Bioprotec aparecen juntos aunque Farmaprime publique el suyo en la sección general de ortopedia. La página **Temas del catálogo** permite explorar el reparto y los precios.

4. El emparejamiento automático, con umbral 0,30, recupera los 24 pares del Taller 1 (recall 1,0, F1 0,957) y agrega 17 productos validados en al menos dos comercios, 2 de ellos en los tres: el oxímetro Bioprotec Inplasco y el termómetro Digital Kids Supreme. Los errores que quedan son tensiómetros Microlife con modelos distintos (BPA2, BP A2 Basic y BP 3AQ1-1P).
5. La canasta ampliada cambia el comercio más barato. Con las 8 presentaciones del Taller 1, Habib es el más económico (734 700 COP). Al agregar los dos productos nuevos, Habib no tiene total porque ambos están agotados en su tienda, y Farmaweb pasa a ser el más barato (859 100 COP frente a 861 400 en Farmaprime). La página **Mi canasta** permite comprobarlo con la ejecución del 17 de noviembre.

Los precios corresponden a la última captura disponible del 17 de noviembre, ejecución `2026-11-17T065026871905`. Las canastas usan la fecha elegida y requieren existencias de todas las presentaciones.
