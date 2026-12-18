# Criterio de relevancia y consultas de evaluación del buscador (§8)

Escrito **antes** de revisar los resultados de estas consultas. Fecha: 13/12/2026.

## Criterio de relevancia

Un anuncio es **relevante (1)** para una consulta si cumple las dos condiciones:

1. **Es el tipo de producto que pide la consulta** (champú, acondicionador, tratamiento o mascarilla, crema para
   peinar, gel o fijador, tinte, loción…). Si la consulta no nombra un tipo, vale cualquier producto capilar.
2. **Cumple TODOS los atributos que la consulta dice explícitamente**: marca, variante (beneficio, ingrediente,
   tipo de cabello o color) y presentación. La presentación debe ser la misma (por ejemplo 1000 mL; un kit que
   trae un producto de ese tamaño cuenta si ese producto es el pedido).

Además:
* Para una consulta general (nivel subcategoría) basta con la condición 1.
* Para una consulta de un producto que no pertenece a la categoría, **ningún** anuncio es relevante.
* Se juzga con el nombre del anuncio y, si hace falta, su página (enlace). No se usa el puntaje del buscador.
* En caso de duda (el anuncio no deja ver si cumple un atributo), se marca 0.

## Consultas

| # | Tipo de consulta (§8) | Consulta |
|---|---|---|
| 1 | Términos que aparecen literalmente en los anuncios | mascarilla capilar hair food |
| 2 | Sinónimo o abreviatura | trat capilar keratina |
| 3 | Con errores de digitación | shampu anticaida cebola |
| 4 | Incluye la presentación | acondicionador 1000 ml |
| 5 | General, nivel subcategoría | gel para el cabello |
| 6 | Específica: marca, variante y presentación | shampoo savital sabila 510 ml |
| 7 | Producto que no pertenece a la categoría | crema dental |
| 8 | Se espera que alguna estrategia dé resultados poco relevantes | sin sal |

## Quién anotó

Las columnas `relevante` de `evaluacion_consultas.csv`, `correcto` de `pares_revisados.csv` y las columnas `*_real`
de `referencia_atributos.csv` fueron **anotadas por Claude (IA) a pedido de la estudiante** el 17/12/2026, aplicando
este criterio al nombre de cada anuncio (y a su descripción guardada en la base cuando el nombre no bastaba). **No es
una revisión humana**; la estudiante lo declara en la sección de uso de IA. Notas de la anotación:
* Consulta 3: solo se marcó 1 el champú de cebolla cuya descripción dice "caída del cabello"; los demás de cebolla no
  dicen anticaída (dudoso → 0).
* Consulta 4: en el corpus no hay ningún acondicionador individual de 1000 mL; los combos traen acondicionador de
  490 mL, así que todo es 0.
* Consulta 7: fuera de la categoría, todo es 0.
