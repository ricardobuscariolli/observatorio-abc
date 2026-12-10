# ==============================================================================
# R/coleta_iegm.R — IEG-M (Índice de Efetividade da Gestão Municipal), TCE-SP
#
# Fonte: painel público do IEG-M do TCE-SP (https://www.tce.sp.gov.br/iegm), que é um painel
# Pentaho. Ele carrega os dados de um endpoint de consulta (CDA) com o acesso anônimo que o
# próprio site do TCE divulga nos seus links:
#   https://painel.tce.sp.gov.br/pentaho/plugin/cda/api/doQuery?path=/public/ieg_m/iegm.cda
#   consultas usadas: exercicioDS (anos) e faixaTodosMunicipiosPeriodo (todos os municípios)
# ATENÇÃO: não é uma API documentada; pode mudar sem aviso. Por isso a leitura valida os nomes
# das colunas e as checagens são estritas.
#
# O TCE publica FAIXAS, não notas: A, B+, B, C+, C (índice geral e 7 dimensões). Na saída viram
# uma escala ORDINAL: C = 1, C+ = 2, B = 3, B+ = 4, A = 5. Não é nota numérica nem é linear.
#
# Saída: data/iegm.parquet (anual; data = 1º de janeiro do ANO-BASE/exercício)
# Cache: data/interim/iegm_bruto.parquet (todos os 644 municípios, letras originais)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({library(data.table); library(dplyr)})
source("R/utils.R")

IEGM_BASE   <- "https://painel.tce.sp.gov.br/pentaho/plugin/cda/api/doQuery?path=/public/ieg_m/iegm.cda&userid=anony&password=zero"
IEGM_SAIDA  <- "data/iegm.parquet"
IEGM_CACHE  <- "data/interim/iegm_bruto.parquet"
IEGM_FONTE  <- "TCE-SP - IEG-M (painel)"
IEGM_FAIXAS <- c("C" = 1L, "C+" = 2L, "B" = 3L, "B+" = 4L, "A" = 5L)

# coluna da consulta -> variável da série
IEGM_VARS <- c(iegm = "iegm_geral", iplanejamento = "iegm_planejamento", ifiscal = "iegm_fiscal",
               ieduc = "iegm_educacao", isaude = "iegm_saude", iamb = "iegm_ambiente",
               icidade = "iegm_cidades", igov = "iegm_governanca_ti")

#' Consulta o endpoint e devolve data.table. Valida os nomes das colunas.
iegm_consulta <- function(id, parametros = "", colunas_esperadas = NULL, tentativas = 4) {
  url <- paste0(IEGM_BASE, "&dataAccessId=", id, parametros)
  for (i in seq_len(tentativas)) {
    res <- tryCatch({
      r <- curl::curl_fetch_memory(url, handle = curl::new_handle(connecttimeout = 30, timeout = 180))
      txt <- rawToChar(r$content); Encoding(txt) <- "UTF-8"
      if (r$status_code != 200 || !startsWith(trimws(txt), "{")) stop("resposta inesperada (status ", r$status_code, ")")
      jsonlite::fromJSON(txt, simplifyVector = FALSE)
    }, error = function(e) { cli::cli_alert_warning("IEG-M {id}, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
    if (!is.null(res)) break
    Sys.sleep(5 * i)
  }
  if (is.null(res)) stop("IEG-M: o painel do TCE-SP não respondeu (", id, ").")
  cols <- vapply(res$metadata, function(m) m$colName, "")
  if (!is.null(colunas_esperadas) && !identical(cols, colunas_esperadas)) {
    stop("IEG-M: colunas da consulta ", id, " mudaram. Esperado: ", paste(colunas_esperadas, collapse = ", "),
         ". Encontrado: ", paste(cols, collapse = ", "))
  }
  linhas <- lapply(res$resultset, function(l) lapply(l, function(v) if (is.null(v)) NA else v))
  d <- rbindlist(lapply(linhas, function(l) as.data.table(setNames(l, cols))), use.names = TRUE)
  if (length(linhas) == 0) d <- as.data.table(setNames(rep(list(NA), length(cols)), cols))[0]
  d
}

iegm_exercicios <- function() {
  e <- iegm_consulta("exercicioDS", colunas_esperadas = c("exercicio", "descricao"))
  if (nrow(e) == 0) stop("IEG-M: lista de exercícios vazia.")
  sort(as.integer(e$exercicio))
}

COLUNAS_FAIXA <- c("exercicio_ref", "ano_apuracao", "codigo_municipio", "nome", names(IEGM_VARS))

#' Todos os municípios de um exercício, com as letras originais.
iegm_baixar_exercicio <- function(ex) {
  d <- iegm_consulta("faixaTodosMunicipiosPeriodo", sprintf("&parampExercicio_mapa=%d&parampRegiao=-1", ex), COLUNAS_FAIXA)
  if (nrow(d) == 0) stop("IEG-M: exercício ", ex, " veio vazio.")
  d[, `:=`(exercicio_ref = as.integer(exercicio_ref), ano_apuracao = as.integer(ano_apuracao),
           codigo_municipio = as.character(codigo_municipio))]
  if (any(d$exercicio_ref != ex)) stop("IEG-M: a resposta do exercício ", ex, " traz outro exercício.")
  if (anyDuplicated(d$codigo_municipio)) stop("IEG-M: município repetido no exercício ", ex, ".")
  setnames(d, c("exercicio_ref", "codigo_municipio"), c("exercicio", "cod_ibge"))
  d[]
}

#' Atualiza o cache: baixa exercícios que faltam e REFAZ os `refazer_recentes` mais recentes
#' (o TCE pode revisar). Grava depois de cada exercício, então pode ser interrompido.
coletar_iegm_cache <- function(refazer_recentes = 2L) {
  ex <- iegm_exercicios()
  cache <- if (file.exists(IEGM_CACHE)) tryCatch(as.data.table(arrow::read_parquet(IEGM_CACHE, mmap = FALSE)), error = function(e) {
    cli::cli_alert_warning("Cache do IEG-M corrompido: descartado."); unlink(IEGM_CACHE); NULL }) else NULL
  tem <- if (is.null(cache)) integer() else unique(cache$exercicio)
  fazer <- union(setdiff(ex, tem), utils::tail(ex, refazer_recentes))
  cli::cli_alert_info("IEG-M: exercícios {min(ex)}–{max(ex)}; {length(tem)} no cache; {length(fazer)} a baixar.")
  for (k in seq_along(fazer)) {
    d <- iegm_baixar_exercicio(fazer[k])
    cache <- rbind(if (!is.null(cache)) cache[exercicio != fazer[k]], d, use.names = TRUE)
    dir.create(dirname(IEGM_CACHE), recursive = TRUE, showWarnings = FALSE)
    arrow::write_parquet(cache[order(exercicio, cod_ibge)], paste0(IEGM_CACHE, ".part"), compression = "zstd")
    file.rename(paste0(IEGM_CACHE, ".part"), IEGM_CACHE)
    cli::cli_alert_success("{fazer[k]} ({k}/{length(fazer)}): {nrow(d)} municípios")
    Sys.sleep(0.5)
  }
  invisible(cache)
}

iegm_ler_cache <- function() {
  if (!file.exists(IEGM_CACHE)) stop("Falta ", IEGM_CACHE, ": rode coletar_iegm_cache().")
  as.data.table(arrow::read_parquet(IEGM_CACHE, mmap = FALSE))
}

#' Letra -> escala ordinal 1..5. Letra desconhecida é erro (não vira NA em silêncio); vazio = não publicado.
iegm_ordinal <- function(letra) {
  l <- trimws(as.character(letra)); l[l %in% c("", "NA")] <- NA
  ruim <- setdiff(unique(l[!is.na(l)]), names(IEGM_FAIXAS))
  if (length(ruim) > 0) stop("IEG-M: faixa desconhecida: ", paste(ruim, collapse = ", "))
  unname(IEGM_FAIXAS[l])
}

montar_serie_iegm <- function(cache = iegm_ler_cache(), data_coleta = Sys.Date()) {
  muni <- municipios_abc()
  d <- melt(cache, id.vars = c("exercicio", "cod_ibge", "nome"), measure.vars = names(IEGM_VARS),
            variable.name = "dim", value.name = "letra")
  d[, valor := iegm_ordinal(letra)]
  d[, variavel := unname(IEGM_VARS[as.character(dim)])]
  d <- d[!is.na(valor)]

  mun <- d[cod_ibge %in% muni$cod_ibge, .(cod_ibge, exercicio, variavel, valor)]
  # SP: média da escala ordinal entre os municípios paulistas fiscalizados pelo TCE-SP (sem a capital).
  sp <- d[, .(valor = mean(valor)), by = .(exercicio, variavel)][, cod_ibge := COD_SP]
  r <- rbind(mun, sp, use.names = TRUE)
  nomes <- setNames(c(muni$municipio, "Estado de São Paulo (média dos municípios, sem a capital)"), c(muni$cod_ibge, COD_SP))
  r[, `:=`(municipio = unname(nomes[cod_ibge]), data = as.Date(sprintf("%d-01-01", exercicio)), frequencia = "anual",
           unidade = fifelse(cod_ibge == COD_SP, "escala ordinal 1-5 (média)", "escala ordinal 1-5 (C=1, C+=2, B=3, B+=4, A=5)"),
           fonte = IEGM_FONTE, data_coleta = data_coleta)]
  formato_longo(as.data.frame(r))
}

coletar_iegm <- function(...) {
  coletar_iegm_cache(...)
  salvar_parquet(montar_serie_iegm(), IEGM_SAIDA)
}
