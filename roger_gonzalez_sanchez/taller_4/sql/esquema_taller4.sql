-- Lo que el Taller 4 agrega a la base. No modifica ninguna tabla ni columna de
-- los talleres 1 y 2: el texto original se queda en observaciones y las
-- versiones procesadas van en tablas propias. db_inicializar() (db.R) ejecuta
-- este archivo después de sql/esquema_taller2.sql. Las tablas las llena
-- construir_objetos.R.

-- Corpus: un documento por anuncio (comercio + sku), con el texto procesado
CREATE TABLE IF NOT EXISTS corpus_texto (
  id_anuncio               TEXT PRIMARY KEY,
  comercio                 TEXT NOT NULL,
  sku_comercio             TEXT NOT NULL,
  nombre                   TEXT,
  presentacion             TEXT,
  descripcion_util         TEXT,
  principio_activo         TEXT,
  proveedor                TEXT,
  doc_busqueda             TEXT,
  doc_emparejamiento       TEXT,
  doc_temas                TEXT,
  texto_normalizado        TEXT,
  n_tokens                 INTEGER,
  n_caracteres             INTEGER,
  campos_usados            TEXT,
  sin_descripcion          INTEGER,
  descripcion_repetida     INTEGER,
  descripcion_igual_nombre INTEGER,
  texto_corto              INTEGER,
  tenia_html               INTEGER,
  tiene_emoji              INTEGER,
  palabras_ingles          INTEGER,
  posible_otro_idioma      INTEGER,
  repetido_en_comercio     INTEGER,
  mismo_nombre_en_comercio INTEGER,
  categoria_comercio       TEXT,
  n_observaciones          INTEGER,
  fecha_construccion       TEXT,
  UNIQUE (comercio, sku_comercio)
);

-- Atributos extraídos con reglas (sección 4.2). No reemplaza marca_estandarizada,
-- contenido_num ni unidad_medida del Taller 1.
CREATE TABLE IF NOT EXISTS atributos_texto (
  id_anuncio            TEXT PRIMARY KEY,
  comercio              TEXT NOT NULL,
  marca                 TEXT,
  clave_marca           TEXT,
  marca_fuente          TEXT,
  contenido_valor       REAL,
  contenido_unidad      TEXT CHECK (contenido_unidad IS NULL OR contenido_unidad IN ('mL', 'g', 'unidad')),
  n_unidades            INTEGER,
  tipo_unidad           TEXT,
  unidad_precio         TEXT,
  presentacion_extraida TEXT,
  concentracion         TEXT,
  principio_activo      TEXT,
  sabor                 TEXT,
  poblacion             TEXT,
  modificadores         TEXT,
  variante              TEXT,
  fecha_construccion    TEXT
);

-- Gazetteer de marcas y laboratorios, y variantes unificadas con Levenshtein
CREATE TABLE IF NOT EXISTS marcas_gazetteer (
  patron      TEXT NOT NULL,
  canonica    TEXT NOT NULL,
  tipo        TEXT NOT NULL,
  fuente      TEXT NOT NULL,
  clave_marca TEXT,
  n_anuncios  INTEGER
);

CREATE TABLE IF NOT EXISTS marcas_unificadas (
  forma          TEXT NOT NULL,
  clave_canonica TEXT NOT NULL,
  canonica       TEXT,
  regla          TEXT,
  distancia      REAL,
  similitud      REAL
);

-- Emparejamientos propuestos por el método (sección 6). estado: propuesta,
-- validada o rechazada. fuente_estado dice quién decidió el estado.
CREATE TABLE IF NOT EXISTS emparejamientos_auto (
  id_par         INTEGER PRIMARY KEY AUTOINCREMENT,
  id_anuncio_a   TEXT NOT NULL,
  id_anuncio_b   TEXT NOT NULL,
  comercio_a     TEXT NOT NULL,
  comercio_b     TEXT NOT NULL,
  puntaje        REAL,
  sim_char       REAL,
  sim_palabras   REAL,
  metodo         TEXT NOT NULL,
  umbral         REAL,
  estado         TEXT NOT NULL DEFAULT 'propuesta' CHECK (estado IN ('propuesta', 'validada', 'rechazada')),
  fuente_estado  TEXT,
  en_referencia  INTEGER,
  coincide_ean   INTEGER,
  fecha          TEXT,
  UNIQUE (id_anuncio_a, id_anuncio_b)
);

-- Pares de referencia SOLO para evaluar (comparables y EAN). El método no los lee.
CREATE TABLE IF NOT EXISTS referencia_emparejamiento (
  id_anuncio_a TEXT NOT NULL,
  id_anuncio_b TEXT NOT NULL,
  fuente       TEXT NOT NULL,
  en_uso       INTEGER NOT NULL DEFAULT 1,
  nota         TEXT
);

-- Temas (k-means esférico) y su asignación a cada anuncio
CREATE TABLE IF NOT EXISTS temas (
  id_tema        INTEGER PRIMARY KEY,
  nombre         TEXT NOT NULL,
  nombre_auto    TEXT,
  terminos       TEXT,
  ejemplos       TEXT,
  n_anuncios     INTEGER
);

CREATE TABLE IF NOT EXISTS temas_anuncios (
  id_anuncio    TEXT PRIMARY KEY,
  comercio      TEXT NOT NULL,
  sku_comercio  TEXT NOT NULL,
  id_tema       INTEGER NOT NULL,
  similitud     REAL
);

-- Anuncios excluidos de la categoría por el filtro de los talleres anteriores
CREATE TABLE IF NOT EXISTS corpus_excluidos (
  comercio     TEXT,
  id_ejecucion TEXT,
  decision     TEXT,
  motivo       TEXT,
  anuncios     INTEGER
);

CREATE INDEX IF NOT EXISTS ix_emp_a ON emparejamientos_auto (id_anuncio_a);
CREATE INDEX IF NOT EXISTS ix_emp_b ON emparejamientos_auto (id_anuncio_b);
CREATE INDEX IF NOT EXISTS ix_temas_anuncio ON temas_anuncios (comercio, sku_comercio);

-- Último precio de cada anuncio con sus atributos y su tema (buscador)
DROP VIEW IF EXISTS v_anuncios_texto;
CREATE VIEW v_anuncios_texto AS
SELECT c.id_anuncio, c.comercio, c.sku_comercio, u.producto_nombre_original AS nombre,
       u.marca_estandarizada, u.subcategoria_estandar, a.marca, a.presentacion_extraida,
       a.contenido_valor, a.contenido_unidad, a.n_unidades, a.tipo_unidad, a.unidad_precio,
       a.variante, u.precio_cop, u.precio_regular_cop, u.es_promocion, u.fecha_hora_consulta,
       u.id_ejecucion, u.url_producto, u.estado_disponibilidad, u.comparable, u.id_producto_comun,
       CASE WHEN a.contenido_valor > 0 THEN u.precio_cop / a.contenido_valor END AS precio_unitario_texto,
       t.id_tema, tm.nombre AS tema, c.categoria_comercio
FROM corpus_texto c
JOIN v_ultimo_precio u ON u.comercio = c.comercio AND u.sku_comercio = c.sku_comercio
LEFT JOIN atributos_texto a ON a.id_anuncio = c.id_anuncio
LEFT JOIN temas_anuncios t ON t.id_anuncio = c.id_anuncio
LEFT JOIN temas tm ON tm.id_tema = t.id_tema;
