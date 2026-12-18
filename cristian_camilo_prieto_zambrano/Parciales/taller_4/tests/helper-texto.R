# =============================================================================
# tests/helper-texto.R — Taller 4. Carga el módulo de texto y define un corpus
# pequeño de ejemplo (no se usa la base de la entrega).
# =============================================================================
suppressMessages(source("../texto.R", chdir = TRUE))

corpus_ejemplo <- data.frame(
  id_anuncio = 1:6,
  id_comercio = c("a", "b", "a", "b", "c", "c"),
  nombre = c("Shampoo Pantene Restauración x 400 ml",
             "SHAMPOO PANTENE PRO-V RESTAURACION 400ML",
             "Shampoo Pantene Restauración 700 ml",
             "Acondicionador Sedal Rizos 300 ml",
             "Glucerna Liquido Vainilla X 237Ml",
             "Crema dental Colgate Triple Acción 75 ml"),
  marca = c("Pantene", "", "Pantene", "Sedal", "Glucerna", "Colgate"),
  stringsAsFactors = FALSE)

gazetteer_ejemplo <- construir_gazetteer(corpus_ejemplo$marca)

modelos_ejemplo <- function() {
  nom <- normalizar(corpus_ejemplo$nombre)
  atr <- extraer_atributos(corpus_ejemplo, gazetteer_ejemplo)
  list(ids = corpus_ejemplo$id_anuncio,
       bm25 = construir_bm25(paste(nom, nom), min_df = 1),
       char = construir_tfidf_char(paste(nom, ifelse(is.na(atr$marca), "", atr$marca)), min_df = 1),
       atributos = atr, gazetteer = gazetteer_ejemplo, vocab = vocabulario_corpus(nom))
}
