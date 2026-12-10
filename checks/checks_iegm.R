# ==============================================================================
# checks/checks_iegm.R — sanidade do IEG-M (data/iegm.parquet e cache bruto)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("IEGM_CACHE")) source("R/coleta_iegm.R")

#' @param max_atraso anos entre hoje e o último exercício (ano-base) publicado
#' @return list(falhas = <chr>, avisos = <chr>)
checar_iegm <- function(caminho = "data/iegm.parquet", hoje = Sys.Date(), max_atraso = 3, min_municipios = 640) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()
  muni <- municipios_abc()
  x <- x |> mutate(ano = as.integer(format(data, "%Y")))

  # 1) Cobertura: 7 municípios + SP, 8 variáveis, anos contínuos de 2014 ao último
  if (!setequal(unique(x$cod_ibge), c(muni$cod_ibge, COD_SP))) falhas <- c(falhas, "Entidades diferentes de 7 municípios + SP.")
  if (!setequal(unique(x$variavel), unname(IEGM_VARS))) falhas <- c(falhas, "Conjunto de variáveis do IEG-M inesperado.")
  ult <- max(x$ano)
  esp <- tidyr::expand_grid(cod_ibge = c(muni$cod_ibge, COD_SP), variavel = unname(IEGM_VARS), ano = 2014:ult)
  falta <- anti_join(esp, x, by = c("cod_ibge", "variavel", "ano"))
  if (nrow(falta) > 0) falhas <- c(falhas, sprintf("%d combinações do IEG-M faltando (ex.: %s %s %d).", nrow(falta), falta$cod_ibge[1], falta$variavel[1], falta$ano[1]))
  if (min(x$ano) != 2014) falhas <- c(falhas, sprintf("Série começa em %d; esperado 2014.", min(x$ano)))
  if (as.integer(format(hoje, "%Y")) - ult > max_atraso) falhas <- c(falhas, sprintf("Último exercício do IEG-M é %d: a coleta pode ter parado.", ult))

  # 2) Escala: municípios só em 1..5 inteiros; média de SP em [1, 5]
  m <- x |> filter(cod_ibge != COD_SP)
  if (any(!m$valor %in% 1:5)) falhas <- c(falhas, "Faixa fora da escala 1-5 em município.")
  s <- x |> filter(cod_ibge == COD_SP)
  if (any(s$valor < 1 | s$valor > 5)) falhas <- c(falhas, "Média de SP fora de [1, 5].")

  # 3) Cache bruto: cobertura do estado (o painel traz 644 municípios; a capital é fiscalizada pelo TCM-SP)
  cache <- tryCatch(iegm_ler_cache(), error = function(e) NULL)
  if (is.null(cache)) {
    avisos <- c(avisos, "Sem cache do IEG-M para conferir a cobertura estadual.")
  } else {
    n <- cache[, .N, by = exercicio]
    if (any(n$N < min_municipios)) falhas <- c(falhas, sprintf("Exercícios com menos de %d municípios: %s.", min_municipios, paste(n$exercicio[n$N < min_municipios], collapse = ", ")))
    if (!all(muni$cod_ibge %in% cache$cod_ibge)) falhas <- c(falhas, "Município do ABC ausente do cache do IEG-M.")
    # distribuição por exercício muda com a metodologia: informar quando a faixa geral some ou aparece
    dist <- cache[, .N, by = .(exercicio, iegm)][order(exercicio, iegm)]
    sem_topo <- setdiff(2014:ult, unique(dist$exercicio[dist$iegm %in% c("A", "B+")]))
    if (length(sem_topo) > 0) avisos <- c(avisos, sprintf("Nenhum município SP com faixa geral A ou B+ em %s: a régua do índice muda entre exercícios (ver README).", paste(sem_topo, collapse = ", ")))
  }

  # 4) Saltos de 3 ou mais degraus numa dimensão em um ano (aviso)
  j <- m |> arrange(cod_ibge, variavel, ano) |> group_by(cod_ibge, variavel) |> mutate(d = valor - lag(valor)) |> ungroup() |> filter(abs(d) >= 3)
  if (nrow(j) > 0) avisos <- c(avisos, sprintf("%d saltos de 3+ degraus num ano em municípios do ABC (ex.: %s).", nrow(j),
    paste(utils::head(sprintf("%s %s %d (%+d)", j$cod_ibge, sub("iegm_", "", j$variavel), j$ano, as.integer(j$d)), 4), collapse = "; ")))

  list(falhas = falhas, avisos = avisos)
}
