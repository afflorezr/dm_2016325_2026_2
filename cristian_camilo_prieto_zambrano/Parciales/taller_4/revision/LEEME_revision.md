# Revisión manual — Taller 4

Todas las marcas de esta revisión las hizo el estudiante. Los archivos finales son CSV:

| Archivo | Qué contiene |
|---|---|
| `../evaluacion_consultas.csv` | 8 consultas × 2 estrategias × 5 primeros resultados, con `relevante` (0/1). La consulta fuera de la categoría no devuelve resultados. |
| `../pares_revisados.csv` | 36 pares propuestos fuera de los comparables (`origen = muestra`: 8 con EAN que no coincide, 14 cerca del umbral, 14 de puntaje alto) más los pares de los grupos revisados (`origen = grupos`), con `estado` validada/rechazada y el motivo. Un par de la muestra (Nepro BP) quedó sin estado porque uno de los anuncios no tiene URL en la base. |
| `grupos_revision.csv` | 16 grupos nuevos de un anuncio por comercio, validados o rechazados. Los validados entran a la canasta. |
| `revision_atributos.csv` | Atributos extraídos de 30 comparables y de 30 anuncios no comparables escogidos al azar (semilla 2016325), marcados 1/0 por atributo. |
| `correcciones_aceptadas.txt` | Marcas que el estudiante corrigió después de que el asistente le señalara inconsistencias con el criterio escrito. |

## Criterio de relevancia (escrito antes de revisar los resultados)

Un anuncio es relevante (1) si un consumidor que escribió esa consulta lo aceptaría como respuesta:

- Debe ser del tipo o la función que pide la consulta (diabetes, adulto mayor, pediátrico, renal, etc.).
- Si la consulta nombra una marca, el anuncio debe ser de esa marca. Si nombra una línea o variante (Advance, DM, etc.), debe coincidir.
- Si nombra un sabor, debe coincidir.
- Si trae un tamaño (850 g, 400 g), debe tener ese tamaño. Un paquete o combo que lo contiene cuenta como relevante.
- En las consultas generales ("formula pediatrica", "nutricion renal") basta con la función.

En cualquier otro caso es 0.

## Criterio para pares y grupos

**Validada** si los anuncios son exactamente la misma presentación: misma marca, línea, sabor, tamaño y número de unidades. Si no, **rechazada**, con el motivo.
