# Criterio de relevancia y conjunto de 8 consultas (Fase 7 — Evaluación del buscador)

Este documento fija el **criterio de relevancia** y las **8 consultas de evaluación** *antes* de ejecutar los modelos del buscador y observar sus resultados.

## 1. Criterio de relevancia binaria (`relevante ∈ {1, 0}`)

Cada resultado en el top 5 de una estrategia (`tfidf`, `bm25`, `hibrida`) se evalúa manualmente frente a la intención real de compra del usuario en el catálogo de **Cuidado y limpieza del hogar**:

- **`1` (Relevante):** el anuncio corresponde al tipo de producto solicitado y cumple **todas** las restricciones explícitas presentes en la consulta:
  - Si la consulta especifica **marca** (ej. *Axion*, *Ariel*, *Fabuloso*), el producto debe ser de esa marca.
  - Si especifica **variante, formato o restricción negativa** (ej. *limón*, *lavanda*, *líquido*, *en polvo*, *sin cloro*), debe cumplirla (no basta mencionar la palabra en una frase contraria, como *"con cloro"* ante *"sin cloro"*).
  - Si especifica **presentación / volumen** (ej. *1 litro*, *1000 ml*), se acepta el tamaño exacto o una tolerancia cercana (±10 %, p. ej. 900–1100 mL); presentaciones de otro orden de magnitud (ej. 300 mL o 3800 mL) se marcan `0`.
  - Si la consulta es **general** (ej. *ambientadores*) o usa **sinónimos** (ej. *jabón en polvo* → detergente en polvo para ropa), es relevante cualquier producto genuino de esa categoría funcional.
  - Un producto **agotado** sí puede ser relevante (`1`) si corresponde exactamente al artículo buscado (la relevancia evalúa pertinencia semántica del buscador, no disponibilidad de inventario).
- **`0` (Irrelevante):** el producto es de otra categoría, incumple marca, variante/formato, restricción negativa o presentación solicitada, o la consulta corresponde a un producto **fuera de la categoría** (en cuyo caso *todo* resultado devuelto del catálogo de aseo es `0`; el comportamiento ideal es no devolver resultados por encima del umbral).

## 2. Las 8 consultas de evaluación (definidas a priori)

| # | Tipo requerido | Consulta exacta | Qué se espera como relevante (`1`) |
| :---: | :--- | :--- | :--- |
| 1 | Literal | `lavaplatos axion limon` | Lavaplatos / lavaloza marca Axion con aroma limón (cualquier tamaño o formato). |
| 2 | Sinónimo o abreviatura | `jabon en polvo` | Detergentes en polvo para lavado de ropa (debe activar el sinónimo *detergente polvo*). |
| 3 | Con errores de digitación | `detrgente liquido arial` | Detergente líquido marca Ariel (evalúa la corrección ortográfica `detrgente`→`detergente` y `arial`→`ariel`). |
| 4 | Con presentación | `suavizante 1 litro` | Suavizantes de ropa en presentación ~1 L (900–1100 mL); nota: los suavizantes puros están fuera de delimitación del T2 salvo detergentes con suavizante, lo que pondrá a prueba la cobertura del catálogo y la presentación `1000ml`. |
| 5 | General | `ambientadores` | Ambientadores / aromatizantes de hogar (aerosol, varitas, gel, eléctrico, repuesto). |
| 6 | Específica | `fabuloso lavanda 1000 ml` | Limpiador de pisos marca Fabuloso, fragancia lavanda, en presentación de 1000 mL / 1 L (±10 %). |
| 7 | Fuera de la categoría | `arroz diana 500 g` | Ningún producto de aseo del hogar es relevante (`0` para cualquier resultado devuelto; ideal: lista vacía). |
| 8 | Fallo esperado en alguna estrategia | `limpiador de pisos sin cloro` | Limpiadores de pisos que no contengan cloro (o que declaren explícitamente ser sin cloro); pone a prueba el manejo léxico de la negación (`sin cloro` vs. `con cloro`). |

## 3. Métricas a calcular tras el etiquetado manual

Con las marcas guardadas por el usuario en `evaluacion_consultas.csv` (sin invención ni autocompletado de etiquetas), se calcularán por consulta y por estrategia (`tfidf`, `bm25`, `hibrida`):
- **Precision@5:** proporción de resultados relevantes entre los 5 primeros (si una consulta fuera de categoría devuelve 0 resultados, se reporta por separado como rechazo correcto).
- **MRR@5 (Mean Reciprocal Rank):** recíproco de la posición del primer resultado relevante dentro del top 5 (`0` si no hay ninguno).
- **nDCG@5:** ganancia acumulada descontada normalizada respecto al ordenamiento ideal en el top 5.
