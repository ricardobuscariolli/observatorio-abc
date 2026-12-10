# ==============================================================================
# checks/checks_idhm.R — sanidade do IDHM (data/idhm.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("IDHM_CACHE")) source("R/coleta_idhm.R")

#' @return list(falhas = <chr>, avisos = <chr>)
checar_idhm <- function(caminho = "data/idhm.parquet") {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()
  muni <- municipios_abc()
  x <- x |> mutate(ano = as.integer(format(data, "%Y")))

  # 1) Cobertura: 7 municípios + SP + BR × 4 variáveis × {1991, 2000, 2010} (nenhum ano a menos)
  if (!setequal(unique(x$cod_ibge), c(muni$cod_ibge, COD_SP, COD_BR))) falhas <- c(falhas, "Entidades diferentes de 7 municípios + SP + BR.")
  if (!setequal(unique(x$variavel), unname(IDHM_SERIES))) falhas <- c(falhas, "Variáveis do IDHM inesperadas.")
  esp <- tidyr::expand_grid(cod_ibge = c(muni$cod_ibge, COD_SP, COD_BR), variavel = unname(IDHM_SERIES), ano = c(1991, 2000, 2010))
  falta <- anti_join(esp, x, by = c("cod_ibge", "variavel", "ano"))
  if (nrow(falta) > 0) falhas <- c(falhas, sprintf("%d valores do IDHM faltando (ex.: %s %s %d).", nrow(falta), falta$cod_ibge[1], falta$variavel[1], falta$ano[1]))
  if (any(x$valor < 0 | x$valor > 1)) falhas <- c(falhas, "IDHM fora de [0, 1].")
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = avisos))

  # 2) O IDHM geral é a média geométrica das 3 dimensões (tolerância: arredondamento de 3 casas)
  w <- x |> select(cod_ibge, ano, variavel, valor) |> tidyr::pivot_wider(names_from = variavel, values_from = valor)
  ger <- (w$idhm_educacao * w$idhm_longevidade * w$idhm_renda)^(1 / 3)
  if (any(abs(ger - w$idhm_geral) > 0.0025)) falhas <- c(falhas, sprintf("IDHM geral != média geométrica das dimensões em %d casos.", sum(abs(ger - w$idhm_geral) > 0.0025)))

  # 3) Evolução: o IDHM geral não deveria cair entre censos (aviso)
  q <- w |> arrange(cod_ibge, ano) |> group_by(cod_ibge) |> filter(idhm_geral < lag(idhm_geral)) |> ungroup()
  if (nrow(q) > 0) avisos <- c(avisos, sprintf("IDHM geral caiu entre censos em: %s.", paste(sprintf("%s (%d)", q$cod_ibge, q$ano), collapse = "; ")))
  # 4) Informar quando a fonte tiver ano novo (esta checagem só conhece 1991, 2000 e 2010)
  extra <- setdiff(unique(x$ano), c(1991, 2000, 2010))
  if (length(extra) > 0) avisos <- c(avisos, sprintf("A fonte passou a ter anos novos de IDHM (%s): atualize a checagem e o README.", paste(extra, collapse = ", ")))
  list(falhas = falhas, avisos = avisos)
}
