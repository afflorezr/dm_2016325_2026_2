# Taller 4 — Minería de Datos (UNAL, 2026)

Comparador de precios de medicamentos y productos de cuidado digestivo (**Colsubsidio**, **Cruz Verde** y **Farmatodo**), ampliado con procesamiento de lenguaje natural y minería de texto sobre la base `comparador_precios.sqlite` del Taller 2.

## Enlace a la aplicación publicada

- **App Shiny publicada:** https://h6cf08-camilo-vargas.shinyapps.io/comparador-salud-digestiva/

## Funcionalidades agregadas (Taller 4)

1. **Procesamiento y extracción de atributos (`texto.R`):** normalización de texto (conservando números y unidades), diccionario (*gazetteer*) de marcas unificado por distancia de Levenshtein, extracción por reglas de contenido, unidad normalizada (`mL`, `g`, `unidad`), paquetes múltiples y variantes (sabores, modificadores y concentración). Los resultados se almacenan en la tabla `atributos_texto` sin modificar los datos originales del Taller 2.
2. **Buscador en lenguaje natural (`mod_buscador.R`):** corrección ortográfica por distancia de edición sobre el vocabulario del corpus (respetando marcas, números y palabras válidas) y dos estrategias de recuperación sobre matrices dispersas precalculadas: **TF-IDF con similitud coseno** y **BM25**. Permite comparar resultados, filtrar por los controles del Taller 2 y resalta la opción con menor precio por unidad de contenido.
3. **Emparejamiento automático entre comercios (`mod_emparejamiento.R`):** detección de productos equivalentes combinando similitud coseno sobre TF-IDF con reglas estrictas de marca, contenido, número de unidades y variante (sin usar EAN, INVIMA, SKU ni la tabla `correspondencia` como entrada). Los pares se guardan en `emparejamientos_auto` y permiten su validación y adición a la canasta del Taller 2.
4. **Agrupación temática (`mod_grupos.R`):** clustering con *K-means* sobre la matriz TF-IDF (`k = 10`, elegido por máximo coeficiente de silueta) guardado en `grupos_texto`, con comparación cruzada frente a las subcategorías de Colsubsidio y visualización por comercio y precio.

## Instrucciones de reproducción

### 1. Instalar dependencias

En R, restaure las versiones fijas registradas en `renv.lock`:

```r
renv::restore()