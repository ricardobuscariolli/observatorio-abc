# ==============================================================================
# R/coleta_idhm.R — IDHM (Índice de Desenvolvimento Humano Municipal), Atlas do Desenvolvimento
# Humano no Brasil (PNUD, Ipea, Fundação João Pinheiro), base Censo.
#
# Fonte: API OData pública do Ipeadata (Ipea), sem credencial, que redistribui o Atlas:
#   https://www.ipeadata.gov.br/api/odata4/ValoresSerie(SERCODIGO='ADH_IDHM')
#   séries: ADH_IDHM (geral), ADH_IDHM_E (educação), ADH_IDHM_L (longevidade), ADH_IDHM_R (renda)
# Usamos o Ipeadata porque o site do próprio Atlas (atlasbrasil.org.br) está com o certificado SSL
# vencido, e não desligamos a verificação de certificado num pipeline automático.
#
# Anos: 1991, 2000 e 2010 (Censos). Decenal.
# Saída: data/idhm.parquet · Cache: data/interim/idhm_ipeadata.parquet (só 7 municípios, SP e Brasil)
# Só baixa de novo se a data de atualização (SERATUALIZACAO) da série mudar.
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({library(data.table); library(dplyr)})
source("R/utils.R")

IDHM_BASE   <- "https://www.ipeadata.gov.br/api/odata4"
IDHM_SAIDA  <- "data/idhm.parquet"
IDHM_CACHE  <- "data/interim/idhm_ipeadata.parquet"
IDHM_FONTE  <- "Atlas do Desenvolvimento Humano (PNUD/Ipea/FJP) via Ipeadata"
IDHM_SERIES <- c(ADH_IDHM = "idhm_geral", ADH_IDHM_E = "idhm_educacao", ADH_IDHM_L = "idhm_longevidade", ADH_IDHM_R = "idhm_renda")

idhm_get <- function(caminho, tentativas = 4) {
  for (i in seq_len(tentativas)) {
    res <- tryCatch({
      r <- curl::curl_fetch_memory(paste0(IDHM_BASE, "/", caminho), handle = curl::new_handle(connecttimeout = 30, timeout = 180))
      txt <- rawToChar(r$content); Encoding(txt) <- "UTF-8"
      if (r$status_code != 200 || !startsWith(trimws(txt), "{")) stop("resposta inesperada (status ", r$status_code, ")")
      jsonlite::fromJSON(txt)
    }, error = function(e) { cli::cli_alert_warning("Ipeadata {caminho}, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
    if (!is.null(res)) return(res)
    Sys.sleep(5 * i)
  }
  stop("O Ipeadata não respondeu: ", caminho)
}

#' Data de atualização de cada série, na fonte (pequeno: uma chamada por série).
idhm_atualizacao <- function() {
  vapply(names(IDHM_SERIES), function(s) {
    m <- idhm_get(sprintf("Metadados('%s')", s))
    a <- if (!is.null(m$value)) m$value$SERATUALIZACAO else m$SERATUALIZACAO   # a resposta por chave vem em `value`
    if (length(a) != 1 || is.na(a)) stop("Ipeadata: série ", s, " sem data de atualização (mudou o formato?).")
    as.character(a)
  }, "")
}

#' Baixa as séries inteiras e guarda só os 7 municípios, SP (estado) e Brasil.
idhm_baixar <- function() {
  muni <- municipios_abc()$cod_ibge
  rbindlist(lapply(names(IDHM_SERIES), function(s) {
    d <- as.data.table(idhm_get(sprintf("ValoresSerie(SERCODIGO='%s')", s))$value)
    need <- c("VALDATA", "VALVALOR", "NIVNOME", "TERCODIGO")
    if (!all(need %in% names(d))) stop("Ipeadata: colunas inesperadas em ", s, ": ", paste(names(d), collapse = ", "))
    d[, TERCODIGO := as.character(TERCODIGO)]
    est <- d[NIVNOME == "Estados" & TERCODIGO == "35"][, TERCODIGO := COD_SP]
    bra <- d[NIVNOME == "Brasil"][, TERCODIGO := COD_BR]
    mun <- d[NIVNOME == "Municípios" & TERCODIGO %in% muni]
    r <- rbind(mun, est, bra)
    data.table(cod_ibge = r$TERCODIGO, ano = as.integer(substr(r$VALDATA, 1, 4)), variavel = unname(IDHM_SERIES[s]), valor = r$VALVALOR)
  }))
}

#' Atualiza o cache só se a fonte mudou (ou se o cache não existe/está corrompido).
coletar_idhm_cache <- function() {
  atual <- idhm_atualizacao()
  cache <- if (file.exists(IDHM_CACHE)) tryCatch(as.data.table(arrow::read_parquet(IDHM_CACHE, mmap = FALSE)), error = function(e) {
    cli::cli_alert_warning("Cache do IDHM corrompido: descartado."); unlink(IDHM_CACHE); NULL }) else NULL
  # "impressão digital" da fonte: série + data de atualização de cada uma
  digital <- sort(paste(names(atual), atual))
  if (!is.null(cache) && identical(sort(unique(cache$fonte_digital)), digital)) {
    cli::cli_alert_info("IDHM: fonte não mudou desde a última coleta (atualização {paste(unique(substr(atual, 1, 10)), collapse = ', ')}); usando o cache.")
    return(invisible(cache))
  }
  d <- idhm_baixar()
  d[, fonte_digital := paste(names(atual)[match(variavel, unname(IDHM_SERIES))], atual[match(variavel, unname(IDHM_SERIES))])]
  dir.create(dirname(IDHM_CACHE), recursive = TRUE, showWarnings = FALSE)
  arrow::write_parquet(d, paste0(IDHM_CACHE, ".part"), compression = "zstd"); file.rename(paste0(IDHM_CACHE, ".part"), IDHM_CACHE)
  cli::cli_alert_success("IDHM baixado do Ipeadata ({nrow(d)} valores).")
  invisible(d)
}

idhm_ler_cache <- function() {
  if (!file.exists(IDHM_CACHE)) stop("Falta ", IDHM_CACHE, ": rode coletar_idhm_cache().")
  as.data.table(arrow::read_parquet(IDHM_CACHE, mmap = FALSE))
}

montar_serie_idhm <- function(cache = idhm_ler_cache(), data_coleta = Sys.Date()) {
  muni <- municipios_abc()
  d <- cache[, .(cod_ibge, ano, variavel, valor)]
  nomes <- setNames(c(muni$municipio, "Estado de São Paulo", "Brasil"), c(muni$cod_ibge, COD_SP, COD_BR))
  d[, `:=`(municipio = unname(nomes[cod_ibge]), data = as.Date(sprintf("%d-01-01", ano)), frequencia = "decenal",
           unidade = "índice (0 a 1)", fonte = IDHM_FONTE, data_coleta = data_coleta)]
  formato_longo(as.data.frame(d))
}

coletar_idhm <- function() {
  coletar_idhm_cache()
  salvar_parquet(montar_serie_idhm(), IDHM_SAIDA)
}
