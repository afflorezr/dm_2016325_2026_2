# Taller 4: un comparador que entiende el texto de los anuncios

Lucio Alfonso Muñoz Adarme

Amplía la aplicación del Taller 2 (precios de nutrición deportiva en Éxito, Farmatodo y Locatel) con un buscador, un emparejamiento automático de productos entre comercios y una agrupación de la categoría por temas

- **Aplicación publicada:** https://taller4-lucio-munoz.streamlit.app
- **Lenguaje:** Python, con Streamlit para la aplicación. El documento principal es `taller_4.qmd` (Quarto) y su versión renderizada `taller_4.html`
- **Datos:** la base del Taller 2, sin nuevas descargas

## Ejecutar localmente

Se necesita Python 3.13 o 3.14. Desde la carpeta `taller_4/`:

```
pip install -r requirements.txt
streamlit run app.py
```

La aplicación abre en `http://localhost:8501`

## Reconstruir los objetos

```
python construir.py
```

Lee los anuncios de la base, extrae sus atributos, arma las representaciones del buscador, ajusta los temas y propone los emparejamientos. Deja las tablas `atributos_texto`, `temas`, `emparejamientos_auto` y `grupos_auto` en la base, y `objetos/buscador.joblib` y `objetos/temas.joblib`. El botón de actualizar precios de la aplicación llama a la misma función después de guardar los precios nuevos

## Reproducir el documento

```
pip install -r requirements_documento.txt
python construir.py
python evaluar.py
quarto render taller_4.qmd
```

`evaluar.py` calcula todas las tablas y figuras con las marcas de la revisión a mano (`revision/`).

## Pruebas

```
pytest tests/
```

Son 19 pruebas con datos pequeños: las 8 del Taller 2 y 11 nuevas.

## Estructura

```
app.py                      navegación entre páginas
paginas/                    las 6 páginas del Taller 2 y 3 nuevas: buscar, equivalentes y temas
comun.py                    formato, filtros del panel lateral y carga de los objetos precalculados
db.py                       consultas SQL con parámetros
texto.py                    normalización, atributos, corrección, vectorización, ranking,
                            emparejamiento y temas
construir.py                reconstruye tablas y objetos con un solo comando
evaluar.py                  tablas y figuras del documento
taller_4.qmd / .html        documento reproducible
evaluacion_consultas.csv    marcas de relevancia por consulta, estrategia y posición
consultas_prueba.csv        las 10 consultas de prueba
revision/                   marcas de relevancia, pares y atributos revisados a mano
objetos/                    objetos precalculados (joblib)
resultados/                 tablas (csv) y figuras (png) del documento
comparador_precios.sqlite   base del Taller 2 con las tablas nuevas
scraper.py, validacion.py   extracción, limpieza y validación (Taller 2)
corregir_taller1.py         correcciones de la base del Taller 1 (Taller 2)
raw/                        respuestas originales comprimidas (Taller 2)
diccionario_datos.md        tablas, vistas y archivos de revisión
tests/                      pruebas con pytest
requirements.txt            dependencias con versiones fijas
requirements_documento.txt  lo que además necesita el documento
```

## Qué cambia frente al Taller 2

Se conservan todas las páginas. Cambios:

- **Buscar (nueva):** búsqueda con las palabras del usuario, corrección ortográfica ("Se buscó: ..."), estrategia BM25, híbrida o las dos lado a lado, 5, 10 o 20 resultados, filtros del panel lateral y menor precio por unidad de contenido. Al marcar un resultado se ven sus equivalentes en los otros comercios.
- **Equivalentes entre comercios (nueva):** pares propuestos, validados y rechazados con su puntaje y sus precios.
- **Temas de la categoría (nueva):** composición de cada tema por comercio y su precio típico.
- **Canasta:** además de los comparables, incluye los productos con emparejamientos validados en los tres comercios.
- **Actualizar precios:** al terminar, los anuncios nuevos entran al buscador y al emparejamiento.

## Decisiones principales

- **Texto:** se vectoriza solo el nombre. Agregar la descripción empeoró la búsqueda de productos conocidos
- **Atributos:** marca, contenido, unidad, unidades, sabor y cafeína, leídos del nombre y de la marca del sitio. No se usan EAN, SKU ni los campos de los talleres anteriores
- **Buscador:** BM25 sobre palabras y bigramas, y una híbrida que pesa 60 % el coseno de TF-IDF de caracteres y 40 % la coincidencia de atributos
- **Emparejamiento:** coseno de TF-IDF de caracteres, umbral de 0,30 y reglas de marca, presentación, sabor y línea
- **Temas:** NMF con 13 temas

## Hallazgos

Se pueden verificar en la aplicación con la base del repositorio.

1. **Los productos que se pueden comparar pasan de 11 a 61.** Sin usar códigos de barras, el emparejamiento propone 102 pares, que son 61 productos en dos comercios o más y 14 en los tres. Los tres que se agregan en todos los comercios son la Crea Stack de frutos rojos de 600 g, el gel Going de guayaba de 33 g y la Whey Hardcore de Funat de 908 g. No hay más porque solo 5 de las 69 marcas se venden en los tres comercios (Benet, Funat, Going, Healthy Sports y Nutramerican). (Equivalentes entre comercios; Canasta.)

2. **Con más productos, Locatel le gana por poco a Farmatodo.** El Taller 2 concluía, con 10 productos, que Farmatodo era más barato en más casos (6 contra 3). Con los pares de noviembre, Locatel es más barato en 23, Farmatodo en 19 y en 6 cuestan igual. La diferencia mediana es de 1,2 %, así que casi siempre da igual. La excepción más grande es el gel Going de granada: $5.530 en Locatel y $7.650 en Farmatodo. (Equivalentes entre comercios, tabla de todos los emparejamientos.)

3. **El código de barras también se equivoca.** El gel Going de guayaba de Éxito está registrado con el código del gel de fresa y banano, y la caja de 12 barras Fit Bar de Éxito comparte código con la barra suelta de Farmatodo. El texto distingue los dos casos. (Buscar "gel going guayaba" y marcar el primer resultado.)

4. **La presentación es donde más ayuda la estrategia híbrida.** "whey protein vainilla 2 lb" encuentra las de 908 g, que BM25 no ve porque el nombre no dice "2 lb". (Buscar, las dos estrategias lado a lado.)

5. **Cada comercio ordena distinto.** Éxito pone todo en una sola categoría. Farmatodo tiene cuatro de sus cinco anuncios de la creatina Crea Stack en "Proteínas deportivas", y Locatel reparte las bebidas hidratantes en tres subcategorías. Ninguno separa las proteínas veganas, los ganadores de peso ni los preentrenos, que sí aparecen como temas. (Temas de la categoría.)

## Despliegue

La aplicación está en Streamlit Community Cloud (`lucio_alfonso_munoz_adarme/taller_4/app.py`). La plataforma no conserva los cambios de la base al reiniciarse, así que la versión publicada siempre vuelve a la base del repositorio. Los comercios suelen bloquear la actualización en línea desde ese servidor; para eso está el modo sin conexión.
