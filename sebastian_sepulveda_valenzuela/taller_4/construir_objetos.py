"""
construir_objetos.py
====================
Script reproducible del Taller 4 que reconstruye las tablas derivadas de NLP
en `comparador_precios.sqlite` y los índices sparse precalculados en `modelos/`.

Uso desde PowerShell (en `taller_4/`):
    .\\.venv\\Scripts\\python.exe construir_objetos.py

También expone `reconstruir()` para ser invocado desde `paginas/actualizar.py`
después de una actualización exitosa de precios.
"""

from pathlib import Path
from typing import Any, Dict

import texto

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = BASE_DIR / "comparador_precios.sqlite"
MODELOS_DIR = BASE_DIR / "modelos"


def reconstruir(
    db_path: Path = DB_PATH,
    modelos_dir: Path = MODELOS_DIR,
    generar_ref_si_falta: bool = True,
) -> Dict[str, Any]:
    """
    Reconstruye de forma idempotente:
      1. `documentos_texto` (Fase 1)
      2. `atributos_texto` (Fase 2)
      3. `referencia_atributos.csv` (solo si aún no existe, para nunca sobrescribir etiquetas del usuario)
      4. Índices sparse en `modelos/` (TF-IDF palabras, TF-IDF caracteres y BM25 manual, Fase 4)
    """
    db_path = Path(db_path)
    modelos_dir = Path(modelos_dir)

    res_docs = texto.construir_documentos_texto(db_path=db_path)
    res_atr = texto.construir_atributos_texto(db_path=db_path, umbral_marca=90.0)

    ruta_ref = db_path.parent / "referencia_atributos.csv"
    if generar_ref_si_falta and not ruta_ref.exists():
        texto.generar_referencia_atributos_csv(db_path=db_path, ruta_csv=ruta_ref)

    artefactos = texto.construir_indices_busqueda(
        db_path=db_path,
        modelos_dir=modelos_dir,
        min_df=2,
        max_df=0.90,
    )

    return {
        "documentos_texto": res_docs,
        "atributos_texto": {"total_procesados": res_atr["total_procesados"]},
        "estadisticas_indices": artefactos["estadisticas"],
        "modelos_dir": str(modelos_dir),
    }


if __name__ == "__main__":
    resumen = reconstruir()
    print("=== Reconstrucción de objetos NLP (Taller 4) ===")
    print("documentos_texto:", resumen["documentos_texto"])
    print("atributos_texto:", resumen["atributos_texto"])
    est = resumen["estadisticas_indices"]
    print(f"Documentos indexados (en_alcance=1): {est['n_documentos']}")
    for clave, m in est["matrices"].items():
        print(
            f"  - {m['nombre']}: {m['filas']} x {m['columnas']} | "
            f"nnz={m['nnz']:,} ({m['proporcion_no_nula_pct']:.4f} % no nulos)"
        )
    print(f"Modelos guardados en: {resumen['modelos_dir']}")
