-- =============================================================================
-- migracion_t4.sql
-- Tablas del Taller 4. No modifica ni borra nada de los talleres anteriores:
-- el texto original sigue en observaciones; aquí van las versiones procesadas.
-- Las crea reconstruir.R (aplicar_migracion_t4) y se pueden recalcular.
-- =============================================================================

-- Documento de cada anuncio: el texto que se usó y su versión normalizada.
CREATE TABLE IF NOT EXISTS documentos_texto (
  anuncio_id         INTEGER PRIMARY KEY REFERENCES anuncios (anuncio_id),
  comercio_id        INTEGER NOT NULL REFERENCES comercios (comercio_id),
  id_ejecucion       TEXT    NOT NULL,     -- ejecución de la que salió el texto
  texto_documento    TEXT    NOT NULL,     -- nombre + marca del sitio + presentación + descripción
  texto_normalizado  TEXT    NOT NULL,
  tiene_descripcion  INTEGER NOT NULL CHECK (tiene_descripcion IN (0, 1)),
  n_tokens           INTEGER NOT NULL,
  subcategoria_sitio TEXT                  -- clasificación del comercio (solo para comparar temas)
);

-- Atributos extraídos con reglas (sección 4.2 del enunciado). No reemplaza
-- marca_std, contenido_ml, etc. de la tabla anuncios.
CREATE TABLE IF NOT EXISTS atributos_texto (
  anuncio_id       INTEGER PRIMARY KEY REFERENCES anuncios (anuncio_id),
  marca            TEXT,
  concentracion    TEXT,                   -- variante principal en perfumes
  genero           TEXT,
  contenido        REAL,                   -- contenido de un envase
  unidad           TEXT CHECK (unidad IN ('ml', 'g', 'unidad') OR unidad IS NULL),
  unidades         INTEGER NOT NULL DEFAULT 1,
  contenido_total  REAL,                   -- contenido * unidades
  linea            TEXT                    -- nombre sin marca, tamaño ni concentración
);

-- Diccionario de marcas (gazetteer) construido del corpus y unificado con
-- la distancia de Levenshtein.
CREATE TABLE IF NOT EXISTS marcas_diccionario (
  forma       TEXT PRIMARY KEY,            -- forma normalizada encontrada en el corpus
  marca       TEXT NOT NULL,               -- forma canónica
  frecuencia  INTEGER NOT NULL
);

-- Pares propuestos por el emparejamiento automático (sección 6).
CREATE TABLE IF NOT EXISTS emparejamientos_auto (
  anuncio_a   INTEGER NOT NULL REFERENCES anuncios (anuncio_id),
  anuncio_b   INTEGER NOT NULL REFERENCES anuncios (anuncio_id),
  puntaje     REAL    NOT NULL,
  metodo      TEXT    NOT NULL,
  estado      TEXT    NOT NULL DEFAULT 'propuesta'
              CHECK (estado IN ('propuesta', 'validada', 'rechazada')),
  fuente_estado TEXT,                      -- revisión manual (par o grupo), EAN o catálogo de comparables
  fecha       TEXT    NOT NULL,
  PRIMARY KEY (anuncio_a, anuncio_b),
  CHECK (anuncio_a < anuncio_b)
);

-- Temas encontrados con clustering (sección 7).
CREATE TABLE IF NOT EXISTS temas (
  tema_id     INTEGER PRIMARY KEY,
  nombre      TEXT    NOT NULL,
  terminos    TEXT    NOT NULL,            -- términos más representativos
  n_anuncios  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS temas_anuncios (
  anuncio_id  INTEGER PRIMARY KEY REFERENCES anuncios (anuncio_id),
  tema_id     INTEGER NOT NULL REFERENCES temas (tema_id)
);

CREATE INDEX IF NOT EXISTS idx_emp_b ON emparejamientos_auto (anuncio_b);
CREATE INDEX IF NOT EXISTS idx_temas_tema ON temas_anuncios (tema_id);

-- Productos que el emparejamiento encontró en varios comercios: componentes
-- conexas de los pares que no están rechazados. validado = 1 si el grupo
-- está unido solo por pares validados y cubre los tres comercios; esos
-- grupos se pueden agregar a la canasta del Taller 2.
CREATE TABLE IF NOT EXISTS grupos_auto (
  grupo_id     TEXT    NOT NULL,           -- 'AUTO-0001', ...
  anuncio_id   INTEGER NOT NULL REFERENCES anuncios (anuncio_id),
  comercio_id  INTEGER NOT NULL REFERENCES comercios (comercio_id),
  descripcion  TEXT    NOT NULL,           -- marca, línea, concentración y contenido extraídos
  n_comercios  INTEGER NOT NULL,
  validado     INTEGER NOT NULL CHECK (validado IN (0, 1)),
  PRIMARY KEY (grupo_id, anuncio_id)
);

-- Precios de los grupos validados, con la misma forma que v_comparables,
-- para que la canasta los use igual que a los comparables del catálogo.
DROP VIEW IF EXISTS v_canasta_auto;
CREATE VIEW v_canasta_auto AS
SELECT g.grupo_id AS producto_id, g.descripcion AS presentacion,
       p.id_ejecucion, p.comercio, p.precio,
       ROUND(p.precio / NULLIF(t.contenido_total, 0), 1) AS precio_por_ml
  FROM grupos_auto g
  JOIN v_precios p ON p.anuncio_id = g.anuncio_id
  JOIN atributos_texto t ON t.anuncio_id = g.anuncio_id
 WHERE g.validado = 1
   -- los grupos que contienen un comparable del catálogo ya están en la canasta
   AND g.grupo_id NOT IN (SELECT g2.grupo_id FROM grupos_auto g2
                            JOIN anuncios a2 ON a2.anuncio_id = g2.anuncio_id
                           WHERE a2.producto_id IS NOT NULL);
