# ==============================================================================
# R/coleta_ipca.R — IPCA (IBGE, via SGS/BCB) e deflação de séries monetárias.
#
# Fonte: API do Sistema Gerenciador de Séries Temporais (SGS) do Banco Central,
#   série 433 = IPCA, variação mensal (%), https://api.bcb.gov.br/dados/serie/bcdata.sgs.433/dados
#   JSON público, sem credencial. (A série de número-índice, 1737, não responde mais: o índice é
#   construído aqui acumulando a variação mensal.)
#
# Saída: data/ipca.parquet (formato longo; cod_ibge = "BR")
#   ipca_var_mensal  (% ao mês)
#   ipca_indice      (número-índice, dez/2001 = 100, construído a partir da variação mensal)
#
# Deflação: valor_real(t) = valor(t) × índice(IPCA_BASE) / índice(t), em R$ de IPCA_BASE.
#   Base FIXA (dez/2025) de propósito: uma base que andasse com o último mês mudaria o histórico
#   inteiro a cada rodada. Para outra base, mude IPCA_BASE e rode de novo.
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages(library(dplyr))
source("R/utils.R")

IPCA_SAIDA  <- "data/ipca.parquet"
IPCA_FONTE  <- "BCB/SGS 433 (IBGE) - IPCA"
IPCA_INICIO <- "01/01/2002"
IPCA_BASE   <- as.Date("2025-12-01")   # deflação em R$ de dez/2025

#' Baixa a variação mensal do IPCA (SGS 433), com novas tentativas.
baixar_ipca_sgs <- function(inicio = IPCA_INICIO, tentativas = 4) {
  url <- sprintf("https://api.bcb.gov.br/dados/serie/bcdata.sgs.433/dados?formato=json&dataInicial=%s", inicio)
  for (i in seq_len(tentativas)) {
    res <- tryCatch({
      h <- curl::new_handle(connecttimeout = 30, timeout = 120)
      r <- curl::curl_fetch_memory(url, handle = h)
      txt <- rawToChar(r$content)
      # Em erro o BCB devolve uma página HTML com status 200: tratar como falha.
      if (r$status_code != 200 || !startsWith(trimws(txt), "[")) stop("resposta inesperada (status ", r$status_code, "): ", substr(txt, 1, 80))
      jsonlite::fromJSON(txt)
    }, error = function(e) { cli::cli_alert_warning("SGS 433, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
    if (!is.null(res)) return(res)
    Sys.sleep(5 * i)
  }
  stop("Não foi possível baixar o IPCA (SGS 433) após ", tentativas, " tentativas.")
}

#' Monta a série longa (variação mensal e número-índice dez/2001 = 100).
montar_serie_ipca <- function(bruto = baixar_ipca_sgs(), data_coleta = Sys.Date()) {
  d <- bruto |> mutate(data = as.Date(data, format = "%d/%m/%Y"), v = suppressWarnings(as.numeric(valor))) |> arrange(data)
  if (anyNA(d$data) || anyNA(d$v)) stop("IPCA: datas ou valores não numéricos na resposta do SGS.")
  if (anyDuplicated(d$data)) stop("IPCA: datas duplicadas na resposta do SGS.")
  esp <- seq(min(d$data), max(d$data), by = "month")
  if (length(esp) != nrow(d)) stop("IPCA: meses faltando na resposta do SGS: ", paste(format(setdiff(esp, d$data)), collapse = ", "))
  d$indice <- 100 * cumprod(1 + d$v / 100)

  mk <- function(variavel, valor, unidade) tibble::tibble(
    cod_ibge = "BR", municipio = "Brasil", data = d$data, frequencia = "mensal",
    variavel = variavel, valor = valor, unidade = unidade, fonte = IPCA_FONTE, data_coleta = data_coleta)
  formato_longo(bind_rows(mk("ipca_var_mensal", d$v, "% ao mês"),
                          mk("ipca_indice", d$indice, "índice (dez/2001 = 100)")))
}

coletar_ipca <- function() salvar_parquet(montar_serie_ipca(), IPCA_SAIDA)

# ---- Deflação ----------------------------------------------------------------------

ler_ipca_indice <- function(caminho = IPCA_SAIDA) {
  if (!file.exists(caminho)) stop("Falta ", caminho, ": rode a coleta do IPCA antes (coletar_ipca()).")
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  x[x$variavel == "ipca_indice", c("data", "valor")] |> dplyr::rename(indice = valor)
}

#' Acrescenta a versão deflacionada de cada variável monetária: `<variavel>_real`, em R$ de `base`.
#' Datas sem IPCA => erro (não deflacionamos com índice emprestado). Valor NA continua NA.
#' @param x tabela no formato longo; @param variaveis nomes das variáveis monetárias nominais.
deflacionar_longo <- function(x, variaveis, ipca = ler_ipca_indice(), base = IPCA_BASE) {
  i_base <- ipca$indice[ipca$data == base]
  if (length(i_base) != 1) stop("IPCA sem o mês-base ", format(base, "%Y-%m"), ".")
  m <- x[x$variavel %in% variaveis, ]
  sem <- setdiff(as.character(unique(m$data)), as.character(ipca$data))
  if (length(sem) > 0) stop("IPCA não cobre os meses: ", paste(utils::head(sem, 5), collapse = ", "), " (rode coletar_ipca()).")
  m$valor <- m$valor * i_base / ipca$indice[match(m$data, ipca$data)]
  m$variavel <- paste0(m$variavel, "_real")
  m$unidade <- sprintf("R$ de %s", format(base, "%m/%Y"))
  rbind(x, m)
}
