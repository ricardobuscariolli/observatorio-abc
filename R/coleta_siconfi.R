# ==============================================================================
# R/coleta_siconfi.R — contas públicas dos 7 municípios (STN / Siconfi: RREO e RGF)
#
# Fonte: API de dados abertos do Tesouro, sem credencial:
#   https://apidatalake.tesouro.gov.br/ords/siconfi/tt/
#     extrato_entregas  -> o que cada ente entregou e quando (e se retificou)
#     rreo              -> Relatório Resumido de Execução Orçamentária (bimestral)
#     rgf               -> Relatório de Gestão Fiscal (quadrimestral/semestral), Poder Executivo
#
# Retomável: o cache (data/interim/siconfi/<município>_<ano>.parquet) guarda a data de cada
# entrega. Só se baixa o que ainda não está no cache ou foi RETIFICADO (data mudou).
#
# Armadilhas (ver README):
#   * municípios pequenos entregam o relatório "Simplificado": pedir só "RREO" devolve vazio
#     sem erro. O tipo vem do extrato de entregas.
#   * vários códigos de conta mudaram depois de 2015 (ex.: CotaParteDoICMS -> RREO3CotaParteDoICMS).
#   * a API não manda linhas com célula vazia.
#
# Saída: data/siconfi.parquet (formato longo)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({library(data.table); library(dplyr)})
source("R/utils.R")
if (!exists("IPCA_BASE")) source("R/coleta_ipca.R")

SICONFI_BASE    <- "https://apidatalake.tesouro.gov.br/ords/siconfi/tt"
SICONFI_SAIDA   <- "data/siconfi.parquet"
SICONFI_CACHE   <- "data/interim/siconfi"
SICONFI_FONTE   <- "STN - Siconfi (RREO/RGF)"
SICONFI_ANO_INI <- 2015L
SICONFI_ANEXOS  <- c("RREO-Anexo 01", "RREO-Anexo 02", "RREO-Anexo 03", "RGF-Anexo 01", "RGF-Anexo 02")

# ---- Acesso à API ------------------------------------------------------------------

#' GET com novas tentativas e paginação. Respeita ~1 requisição por segundo.
siconfi_get <- function(consulta, tentativas = 5, pausa = 0.6) {
  paginas <- list(); offset <- 0L
  repeat {
    url <- paste0(SICONFI_BASE, "/", consulta, if (offset > 0) paste0("&offset=", offset) else "")
    res <- NULL
    for (i in seq_len(tentativas)) {
      Sys.sleep(pausa)
      res <- tryCatch({
        r <- curl::curl_fetch_memory(url, handle = curl::new_handle(connecttimeout = 30, timeout = 180))
        txt <- rawToChar(r$content); Encoding(txt) <- "UTF-8"
        if (r$status_code != 200 || !startsWith(trimws(txt), "{")) stop("resposta inesperada (status ", r$status_code, ")")
        jsonlite::fromJSON(txt)
      }, error = function(e) { cli::cli_alert_warning("Siconfi, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
      if (!is.null(res)) break
      Sys.sleep(10 * i)
    }
    if (is.null(res)) stop("Siconfi não respondeu após ", tentativas, " tentativas: ", url)
    if (is.null(res$items)) stop("Siconfi: resposta sem `items` (mudou o formato?): ", url)
    if (NROW(res$items) > 0) paginas[[length(paginas) + 1L]] <- as.data.table(res$items)
    if (!isTRUE(res$hasMore)) break
    offset <- offset + as.integer(res$limit)
  }
  rbindlist(paginas, fill = TRUE)
}

#' Entregas do Poder Executivo (RREO e RGF) de um ente num ano: uma linha por relatório,
#' com a data da versão mais recente.
siconfi_entregas <- function(cod, ano) {
  e <- siconfi_get(sprintf("extrato_entregas?id_ente=%s&an_referencia=%d", cod, ano))
  vazio <- data.table(relatorio = character(), periodicidade = character(), periodo = integer(),
                      simplificado = logical(), data_status = character())
  if (nrow(e) == 0) return(vazio)
  e <- e[grepl("^Prefeitura", instituicao)]
  e[, relatorio := fcase(grepl("^Relatório Resumido de Execução", entregavel), "RREO",
                         grepl("^Relatório de Gestão Fiscal", entregavel), "RGF")]
  e <- e[!is.na(relatorio)]
  if (nrow(e) == 0) return(vazio)
  e[, simplificado := grepl("Simplificado", entregavel)]
  setorder(e, data_status)
  e[, .(simplificado = last(simplificado), data_status = last(data_status)),
    by = .(relatorio, periodicidade, periodo = as.integer(periodo))]
}

#' Um relatório (apenas os anexos usados).
siconfi_relatorio <- function(cod, ano, relatorio, periodicidade, periodo, simplificado) {
  tipo <- utils::URLencode(if (simplificado) paste(relatorio, "Simplificado") else relatorio)
  consulta <- if (relatorio == "RREO") {
    sprintf("rreo?an_exercicio=%d&nr_periodo=%d&co_tipo_demonstrativo=%s&id_ente=%s", ano, periodo, tipo, cod)
  } else {
    sprintf("rgf?an_exercicio=%d&in_periodicidade=%s&nr_periodo=%d&co_tipo_demonstrativo=%s&co_poder=E&id_ente=%s",
            ano, periodicidade, periodo, tipo, cod)
  }
  d <- siconfi_get(consulta)
  if (nrow(d) == 0) return(d)
  faltam <- setdiff(c("anexo", "cod_conta", "conta", "coluna", "valor"), names(d))
  if (length(faltam) > 0) stop("Siconfi: coluna(s) ausente(s) na resposta: ", paste(faltam, collapse = ", "))
  if (!"rotulo" %in% names(d)) d[, rotulo := NA_character_]
  d[anexo %in% SICONFI_ANEXOS,
    .(anexo, rotulo = as.character(rotulo), cod_conta, conta, coluna, valor = as.numeric(valor))]
}

# ---- Cache e coleta ----------------------------------------------------------------

siconfi_arquivo <- function(cod, ano) file.path(SICONFI_CACHE, sprintf("%s_%d.parquet", cod, ano))

#' Lê um arquivo do cache; se estiver corrompido, apaga e devolve NULL.
siconfi_ler_arquivo <- function(arq) {
  if (!file.exists(arq)) return(NULL)
  d <- tryCatch(as.data.table(arrow::read_parquet(arq, mmap = FALSE)), error = function(e) NULL)
  if (is.null(d) || !all(c("relatorio", "periodo", "data_status", "anexo", "valor") %in% names(d))) {
    cli::cli_alert_warning("Cache corrompido, descartado: {basename(arq)}")
    unlink(arq); return(NULL)
  }
  d
}

siconfi_gravar_arquivo <- function(d, arq) {
  dir.create(dirname(arq), recursive = TRUE, showWarnings = FALSE)
  parcial <- paste0(arq, ".part")
  arrow::write_parquet(d, parcial, compression = "zstd")
  if (!file.rename(parcial, arq)) stop("Não consegui gravar ", arq)
}

#' Atualiza o cache. Grava depois de CADA relatório, então pode ser interrompido a qualquer hora.
coletar_siconfi_cache <- function(anos = SICONFI_ANO_INI:as.integer(format(Sys.Date(), "%Y"))) {
  unlink(list.files(SICONFI_CACHE, pattern = "\\.part$", full.names = TRUE))
  muni <- municipios_abc()
  sem_conteudo <- character()
  for (a in as.integer(anos)) {
    t0 <- Sys.time(); n_novos <- 0L; n_ok <- 0L
    for (cod in muni$cod_ibge) {
      ent <- siconfi_entregas(cod, a)
      if (nrow(ent) == 0) next
      arq <- siconfi_arquivo(cod, a)
      cache <- siconfi_ler_arquivo(arq)
      for (i in seq_len(nrow(ent))) {
        r <- ent[i]
        ja <- !is.null(cache) && nrow(cache[relatorio == r$relatorio & periodicidade == r$periodicidade &
                                              periodo == r$periodo & data_status == r$data_status]) > 0
        if (ja) { n_ok <- n_ok + 1L; next }
        d <- siconfi_relatorio(cod, a, r$relatorio, r$periodicidade, r$periodo, r$simplificado)
        if (nrow(d) == 0) {
          sem_conteudo <- c(sem_conteudo, sprintf("%s %d %s %s%d", cod, a, r$relatorio, r$periodicidade, r$periodo))
          next
        }
        d <- cbind(data.table(cod_ibge = cod, ano = a, relatorio = r$relatorio, periodicidade = r$periodicidade,
                              periodo = r$periodo, data_status = r$data_status), d)
        if (!is.null(cache)) {
          cache <- cache[!(relatorio == r$relatorio & periodicidade == r$periodicidade & periodo == r$periodo)]
        }
        cache <- rbindlist(list(cache, d), use.names = TRUE, fill = TRUE)
        siconfi_gravar_arquivo(cache, arq)
        n_novos <- n_novos + 1L
      }
      cli::cli_alert("{a} {muni$municipio[muni$cod_ibge == cod]}: ok")
    }
    seg <- round(as.numeric(difftime(Sys.time(), t0, units = "secs")))
    cli::cli_alert_success("{a}: {n_novos} relatório(s) baixado(s), {n_ok} já no cache, {seg} s")
  }
  if (length(sem_conteudo) > 0) {
    cli::cli_alert_warning("{length(sem_conteudo)} relatório(s) constam como entregues mas vieram vazios (serão tentados de novo): {utils::head(sem_conteudo, 5)}")
  }
  invisible(sem_conteudo)
}

siconfi_ler_cache <- function() {
  arqs <- list.files(SICONFI_CACHE, pattern = "^\\d{7}_\\d{4}\\.parquet$", full.names = TRUE)
  if (length(arqs) == 0) stop("Cache do Siconfi vazio: rode coletar_siconfi_cache().")
  rbindlist(lapply(arqs, function(a) as.data.table(arrow::read_parquet(a, mmap = FALSE))), use.names = TRUE, fill = TRUE)
}

# ---- Montagem das séries -----------------------------------------------------------

# Anexo 03 (mensal, receita BRUTA; deduções do FUNDEB não abatidas nas linhas)
SICONFI_MENSAL <- list(
  receita_corrente_bruta   = "ReceitasCorrentesLiquidasExcetoTransferenciasEFUNDEB",
  rcl                      = c("RREO3ReceitaCorrenteLiquida", "ReceitaCorrenteLiquida"),
  receita_tributaria_bruta = "ReceitaTributariaLiquidaExcetoTransferenciasEFUNDEB",
  iptu                     = "IPTULiquidoExcetoTransferenciasEFUNDEB",
  iss                      = "ISSLiquidoExcetoTransferenciasEFUNDEB",
  itbi                     = "ITBILiquidoExcetoTransferenciasEFUNDEB",
  irrf                     = "IRRFLiquidoExcetoTransferenciasEFUNDEB",
  transf_correntes_bruta   = "RREO3TransferenciasCorrentes",
  cota_fpm                 = c("RREO3CotaParteDoFPM", "CotaParteDoFPM"),
  cota_icms                = c("RREO3CotaParteDoICMS", "CotaParteDoICMS"),
  cota_ipva                = c("RREO3CotaParteDoIPVA", "CotaParteDoIPVA"),
  transf_fundeb            = c("RREO3TransferenciasDoFUNDEB", "TransferenciasDoFUNDEB")
)

# Anexo 01 (fluxo por bimestre = diferença do acumulado no ano)
SICONFI_COL <- c(receita = "^Até o Bimestre \\(c\\)", empenhada = "^DESPESAS EMPENHADAS ATÉ O BIMESTRE",
                 liquidada = "^DESPESAS LIQUIDADAS ATÉ O BIMESTRE", paga = "^DESPESAS PAGAS ATÉ O BIMESTRE")
SICONFI_BIM <- data.table(
  variavel = c("receita_total", "receita_corrente", "receita_capital", "receita_tributaria", "receita_transf_correntes",
               "despesa_empenhada", "despesa_liquidada", "despesa_paga",
               "despesa_pessoal", "despesa_juros", "despesa_investimentos", "despesa_amortizacao"),
  cod_conta = c("ReceitasExcetoIntraOrcamentarias", "ReceitasCorrentes", "ReceitasDeCapital", "ReceitaTributaria",
                "TransferenciasCorrentes", rep("DespesasExcetoIntraOrcamentarias", 3), "PessoalEEncargosSociais",
                "JurosEEncargosDaDivida", "Investimentos", "AmortizacaoDaDivida"),
  coluna = c(rep("receita", 5), "empenhada", "liquidada", "paga", rep("liquidada", 4))
)

# Anexo 02 (despesa liquidada por função, exceto intraorçamentárias)
SICONFI_FUNCOES <- c(administracao = "Administração", assistencia_social = "Assistência Social",
                     educacao = "Educação", habitacao = "Habitação", previdencia = "Previdência Social",
                     saneamento = "Saneamento", saude = "Saúde", seguranca = "Segurança Pública",
                     transporte = "Transporte", urbanismo = "Urbanismo")

siconfi_mes <- function(ano, mes) as.Date(sprintf("%d-%02d-01", ano, mes))

#' Mensal: o mês m do ano A vem do relatório mais recente do próprio ano A que o contém.
siconfi_mensal <- function(x) {
  d <- x[anexo == "RREO-Anexo 03" & grepl("^<MR", coluna)]
  d[, k := suppressWarnings(as.integer(sub("^<MR-?([0-9]*)>$", "\\1", coluna)))]
  d[is.na(k), k := 0L]
  d[, mes := 2L * periodo - k]
  ultimos <- d[, .(ult = max(periodo)), by = .(cod_ibge, ano)]
  d <- d[ultimos, on = .(cod_ibge, ano)][periodo == ult & mes >= 1L]
  mapa <- rbindlist(lapply(names(SICONFI_MENSAL), function(v) data.table(variavel = v, cod_conta = SICONFI_MENSAL[[v]])))
  d <- merge(d, mapa, by = "cod_conta")
  if (nrow(d[, .N, by = .(cod_ibge, ano, mes, variavel)][N > 1]) > 0) stop("Siconfi mensal: conta duplicada no Anexo 03.")
  # Grade: todo município x mês coberto por um relatório x variável; célula ausente fica NA.
  grade <- ultimos[, .(mes = seq_len(2L * ult)), by = .(cod_ibge, ano)]
  grade <- grade[, .(variavel = names(SICONFI_MENSAL)), by = .(cod_ibge, ano, mes)]
  r <- merge(grade, d[, .(cod_ibge, ano, mes, variavel, valor)], by = c("cod_ibge", "ano", "mes", "variavel"), all.x = TRUE)
  r[, .(cod_ibge, data = siconfi_mes(ano, mes), frequencia = "mensal", variavel, valor, unidade = "R$", meses = 1L)]
}

#' Valor acumulado no ano de cada item, por relatório do RREO.
#' Linha ausente num relatório que tem a coluna = zero (a API omite células vazias).
siconfi_acumulados <- function(x) {
  rel <- unique(x[relatorio == "RREO", .(cod_ibge, ano, periodo)])
  a1 <- x[anexo == "RREO-Anexo 01"]
  a2 <- x[anexo == "RREO-Anexo 02" & cod_conta == "RREO2TotalDespesas"]

  pegar <- function(base, coluna_re, filtro, variavel) {
    com_coluna <- unique(base[grepl(coluna_re, coluna), .(cod_ibge, ano, periodo)])
    v <- base[filtro & grepl(coluna_re, base$coluna), .(cod_ibge, ano, periodo, valor)]
    if (nrow(v[, .N, by = .(cod_ibge, ano, periodo)][N > 1]) > 0) stop("Siconfi: linha duplicada para ", variavel, ".")
    r <- merge(com_coluna, v, by = c("cod_ibge", "ano", "periodo"), all.x = TRUE)
    r[is.na(valor), valor := 0]
    r <- merge(rel, r, by = c("cod_ibge", "ano", "periodo"), all.x = TRUE)   # sem a coluna = NA
    r[, variavel := variavel][]
  }

  b1 <- lapply(seq_len(nrow(SICONFI_BIM)), function(i) {
    s <- SICONFI_BIM[i]
    pegar(a1, SICONFI_COL[[s$coluna]], a1$cod_conta == s$cod_conta, s$variavel)
  })
  b2 <- lapply(names(SICONFI_FUNCOES), function(f) {
    pegar(a2, SICONFI_COL[["liquidada"]], a2$conta == SICONFI_FUNCOES[[f]], paste0("despesa_funcao_", f))
  })
  rbindlist(c(b1, b2))
}

siconfi_bimestral <- function(x) {
  a <- siconfi_acumulados(x)
  ant <- a[, .(cod_ibge, ano, periodo = periodo + 1L, variavel, anterior = valor)]
  a <- merge(a, ant, by = c("cod_ibge", "ano", "periodo", "variavel"), all.x = TRUE)
  a[periodo == 1L, anterior := 0]
  a[, .(cod_ibge, data = siconfi_mes(ano, 2L * periodo - 1L), frequencia = "bimestral", variavel,
        valor = valor - anterior, unidade = "R$", meses = 2L)]
}

#' RGF do Executivo: despesa com pessoal e RCL (12 meses) e dívida (saldo no fim do período).
siconfi_rgf <- function(x) {
  d <- x[relatorio == "RGF"]
  chaves <- c("cod_ibge", "ano", "periodicidade", "periodo")
  rel <- unique(d[, ..chaves])
  um <- function(sel, nome) {
    v <- sel[, c(chaves, "valor"), with = FALSE]
    if (nrow(v[, .N, by = chaves][N > 1]) > 0) stop("Siconfi RGF: linha duplicada para ", nome, ".")
    r <- merge(rel, v, by = chaves, all.x = TRUE)
    r[, variavel := nome][]
  }
  a1 <- d[anexo == "RGF-Anexo 01"]; a2 <- d[anexo == "RGF-Anexo 02"]
  # no Anexo 02, a coluna do próprio período é "Até o <n>º Quadrimestre/Semestre"
  a2 <- a2[startsWith(coluna, paste0("Até o ", periodo, "º"))]

  dtp  <- um(a1[cod_conta == "DespesaComPessoalTotal" & coluna == "Valor"], "pessoal_lrf_12m")
  pct  <- um(a1[cod_conta == "DespesaComPessoalTotal" & startsWith(coluna, "% sobre a RCL")], "pessoal_lrf_pct_rcl")
  # RCL do limite de pessoal: a "ajustada" quando existe; senão a do limite legal
  aj   <- um(a1[cod_conta == "ReceitaCorrenteLiquidaAjustada" & coluna == "Valor"], "rcl_pessoal_12m")
  leg  <- um(a1[cod_conta == "ReceitaCorrenteLiquidaLimiteLegal" & coluna == "Valor"], "leg")
  aj[leg, on = chaves, valor := fcoalesce(valor, i.valor)]
  dc   <- um(a2[cod_conta == "DividaConsolidada"], "divida_consolidada")
  dcl  <- um(a2[cod_conta == "DividaConsolidadaLiquida"], "divida_consolidada_liquida")
  dclp <- um(a2[cod_conta == "PercentualDaDCLSobreARCL"], "dcl_pct_rcl")

  r <- rbindlist(list(dtp, pct, aj, dc, dcl, dclp))
  r[, tam := fifelse(periodicidade == "S", 6L, 4L)]
  r[, .(cod_ibge, data = siconfi_mes(ano, (periodo - 1L) * tam + 1L),
        frequencia = fifelse(periodicidade == "S", "semestral", "quadrimestral"), variavel, valor,
        unidade = fifelse(grepl("_pct_", variavel), "%", "R$"),
        # janela de meses usada na deflação (terminando no fim do período): 12 p/ somas de 12 meses, 1 p/ saldos
        meses = fifelse(grepl("_12m$", variavel), 12L, 1L), tam)]
}

#' Deflaciona pelo IPCA médio dos meses a que o valor se refere, em R$ de IPCA_BASE.
#' `fim` = último mês da janela; `meses` = tamanho da janela. Sem IPCA para a janela toda => NA.
siconfi_deflacionar <- function(d, ipca = ler_ipca_indice(), base = IPCA_BASE) {
  i_base <- ipca$indice[ipca$data == base]
  if (length(i_base) != 1) stop("IPCA sem o mês-base ", format(base, "%Y-%m"), ".")
  num_mes <- function(z) as.integer(format(z, "%Y")) * 12L + as.integer(format(z, "%m")) - 1L
  idx <- setNames(ipca$indice, num_mes(ipca$data))
  m <- d[unidade == "R$"]
  chave <- unique(m[, .(fim, meses)])
  chave[, indice := mapply(function(f, n) mean(idx[as.character(seq(num_mes(f) - n + 1L, num_mes(f)))]), fim, meses)]
  m <- merge(m, chave, by = c("fim", "meses"))
  m[, `:=`(valor = valor * i_base / indice, variavel = paste0(variavel, "_real"),
           unidade = sprintf("R$ de %s", format(base, "%m/%Y")))]
  if (anyNA(m$indice)) stop("IPCA não cobre todos os períodos do Siconfi (rode coletar_ipca()).")
  m[, indice := NULL]
  rbind(d, m, use.names = TRUE)
}

montar_serie_siconfi <- function(cache = siconfi_ler_cache(), data_coleta = Sys.Date(), ipca = ler_ipca_indice()) {
  muni <- municipios_abc()
  somar_meses <- function(z, n) { v <- as.integer(format(z, "%Y")) * 12L + as.integer(format(z, "%m")) - 1L + n
    as.Date(sprintf("%d-%02d-01", v %/% 12L, v %% 12L + 1L)) }

  mens <- siconfi_mensal(cache); bim <- siconfi_bimestral(cache)
  mens[, fim := data]; bim[, fim := somar_meses(data, 1L)]
  d <- rbind(mens, bim)

  # ABC: soma dos 7, só quando os 7 informaram (soma parcial seria enganosa)
  abc <- d[, .(n = sum(!is.na(valor)), valor = sum(valor)), by = .(data, fim, frequencia, variavel, unidade, meses)]
  abc <- abc[n == nrow(muni)][, `:=`(cod_ibge = COD_ABC, n = NULL)]
  d <- rbind(d, abc, use.names = TRUE)

  # RGF não tem agregado ABC (periodicidades diferentes entre municípios)
  rgf <- siconfi_rgf(cache)
  rgf[, fim := somar_meses(data, tam - 1L)][, tam := NULL]
  d <- rbind(d, rgf, use.names = TRUE)

  d <- d[!is.na(valor)]
  d <- siconfi_deflacionar(d, ipca)
  nomes <- setNames(c(muni$municipio, "Grande ABC (7 municípios)"), c(muni$cod_ibge, COD_ABC))
  d[, `:=`(variavel = paste0("siconfi_", variavel), municipio = unname(nomes[cod_ibge]),
           fonte = SICONFI_FONTE, data_coleta = data_coleta)]
  formato_longo(as.data.frame(d))
}

coletar_siconfi <- function(...) {
  coletar_siconfi_cache(...)
  salvar_parquet(montar_serie_siconfi(), SICONFI_SAIDA)
}
