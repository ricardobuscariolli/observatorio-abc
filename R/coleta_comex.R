# ==============================================================================
# R/coleta_comex.R — Comex Stat (MDIC): exportações e importações por município, mensal.
#
# Fonte: API pública do Comex Stat, https://api-comexstat.mdic.gov.br  (sem credencial).
#   POST /cities   (dados por município, com detalhamento)   POST /general   (total nacional)
#   GET  /tables/cities, /cities/filters/state, /cities/dates/updated  (tabelas e data de atualização)
# (Os arquivos em lote de balanca.economia.gov.br dão erro de SSL no Windows; a API não.)
#
# ARMADILHA 1 — o intervalo de MESES vale dentro de cada ano: pedir "1997-01" a "2026-11" devolve
#   só jan–nov de TODOS os anos (os dezembros somem sem erro). Por isso consultamos UM ANO por vez e
#   conferimos que todos os meses vieram.
# ARMADILHA 2 — códigos próprios do MDIC: o id de município NÃO é o do IBGE (Santo André é 3447809
#   na API e 3547809 no IBGE) e o de UF também não (São Paulo = 41). Procuramos POR NOME e validamos.
#
# Cache (retomável): data/interim/comex/ano_AAAA.parquet — um arquivo por ano, gravado só depois de o
#   ano passar nas conferências. Anos completos são pulados; o ano corrente e o anterior são sempre
#   refeitos (o MDIC revisa).
# Saída (formato longo): data/comex.parquet
#
# Variáveis (US$ FOB e kg líquido; entidades: 7 municípios, ABC, SP = UF do município, BR):
#   comex_{exportacoes,importacoes}_{fob,kg}_total · comex_saldo_fob_total
#   comex_{exportacoes,importacoes}_fob_secao_NN   (NN = seção do Sistema Harmonizado, 01–22)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({ library(data.table); library(dplyr) })
source("R/utils.R")

COMEX_BASE    <- "https://api-comexstat.mdic.gov.br"
COMEX_SAIDA   <- "data/comex.parquet"
COMEX_CACHE   <- "data/interim/comex"
COMEX_FONTE   <- "MDIC - Comex Stat (API)"
COMEX_ANO_INI <- 1997L        # a API tem dados municipais desde 1997
COMEX_FLUXOS  <- c(exportacoes = "export", importacoes = "import")
COMEX_SECOES  <- sprintf("%02d", 1:22)

# ---- Acesso à API ---------------------------------------------------------------------

#' Requisição (GET ou POST JSON) com novas tentativas. Em erro a API pode devolver HTML ou JSON
#' com success = FALSE; ambos viram falha. Devolve o JSON já lido (lista).
comex_req <- function(caminho, corpo = NULL, tentativas = 5) {
  url <- paste0(COMEX_BASE, caminho)
  for (i in seq_len(tentativas)) {
    status <- NA_integer_
    res <- tryCatch({
      h <- curl::new_handle(connecttimeout = 30, timeout = 300)
      if (!is.null(corpo)) {
        curl::handle_setopt(h, post = TRUE, postfields = jsonlite::toJSON(corpo, auto_unbox = TRUE))
        curl::handle_setheaders(h, "Content-Type" = "application/json")
      }
      r <- curl::curl_fetch_memory(url, handle = h)
      status <- r$status_code
      txt <- rawToChar(r$content); Encoding(txt) <- "UTF-8"
      if (r$status_code != 200 || !grepl("^\\s*[\\[{]", txt)) stop("resposta inesperada (status ", r$status_code, "): ", substr(txt, 1, 100))
      j <- jsonlite::fromJSON(txt, simplifyVector = TRUE)
      if (is.list(j) && isFALSE(j$success)) stop("success = FALSE: ", j$message)
      j
    }, error = function(e) { cli::cli_alert_warning("Comex Stat {caminho}, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
    if (!is.null(res)) return(res)
    Sys.sleep(if (isTRUE(status == 429L)) 30 * i else 5 * i)   # 429 = limite de requisições
  }
  stop("Comex Stat: falha em ", caminho, " após ", tentativas, " tentativas.")
}

#' Consulta um ano (ou parte dele). `ep` = "/cities" ou "/general". data.table (vazio se sem dados).
comex_consulta <- function(ep, fluxo, ano, mes_fim, filtros = list(), detalhes = list(), pausa = 0.5) {
  corpo <- list(flow = fluxo, monthDetail = TRUE,
                period = list(from = sprintf("%d-01", ano), to = sprintf("%d-%02d", ano, mes_fim)),
                filters = filtros, details = detalhes, metrics = list("metricFOB", "metricKG"))
  Sys.sleep(pausa)
  j <- comex_req(paste0(ep, "?language=pt"), corpo)
  l <- j$data$list
  if (length(l) == 0) return(data.table())
  d <- as.data.table(l)
  d[, `:=`(fob = as.numeric(metricFOB), kg = as.numeric(metricKG),
           ym = as.Date(paste0(year, "-", monthNumber, "-01")))]
  d[, c("metricFOB", "metricKG", "year", "monthNumber") := NULL]
  d[]
}

#' Último mês disponível (data de atualização da API).
comex_ultimo_mes <- function() {
  j <- comex_req("/cities/dates/updated")$data
  d <- as.Date(sprintf("%s-%s-01", j$year, j$monthNumber))
  if (length(d) != 1 || is.na(d)) stop("Comex Stat: data de atualização ilegível em /cities/dates/updated.")
  d
}

#' Ids da API (municípios do ABC e UF de São Paulo), procurados POR NOME. Falha se não achar 1 e só 1.
comex_ids <- function() {
  tab <- comex_req("/tables/cities")$data
  nomes <- paste0(enc2utf8(municipios_abc()$municipio), " - SP")
  achou <- lapply(nomes, function(n) tab[enc2utf8(tab$text) == n, , drop = FALSE])
  qtd <- vapply(achou, nrow, integer(1))
  if (any(qtd != 1)) stop("Comex Stat: município do ABC não encontrado (ou duplicado) em /tables/cities: ",
                          paste(nomes[qtd != 1], collapse = "; "))
  mun <- data.table(cod_mun6 = municipios_abc()$cod_mun6, id_api = vapply(achou, function(x) x$id, character(1)), texto = nomes)
  uf <- comex_req("/cities/filters/state?language=pt")$data
  if (is.list(uf) && !is.data.frame(uf)) uf <- uf[[1]]
  sp <- uf[enc2utf8(uf$text) == enc2utf8("São Paulo"), , drop = FALSE]
  if (nrow(sp) != 1) stop("Comex Stat: UF 'São Paulo' não encontrada em /cities/filters/state.")
  list(mun = mun, id_sp = sp$id)
}

# ---- Um ano ---------------------------------------------------------------------------

#' Baixa um ano inteiro e devolve uma tabela com `tipo`:
#'   "secao" (entidade, secao romana), "total" (entidade) e "geral" (total nacional de /general).
comex_baixar_ano <- function(ano, mes_fim, ids) {
  f_mun <- list(list(filter = "city", values = as.list(ids$mun$id_api)))
  f_sp  <- list(list(filter = "state", values = list(ids$id_sp)))
  chave <- setNames(ids$mun$cod_mun6, ids$mun$texto)
  q <- function(ep, api, filtros = list(), detalhes = list()) comex_consulta(ep, api, ano, mes_fim, filtros, detalhes)

  partes <- list()
  for (fl in names(COMEX_FLUXOS)) {
    api <- COMEX_FLUXOS[[fl]]
    cm <- q("/cities", api, f_mun, list("city", "section"))
    ct <- q("/cities", api, f_mun, list("city"))
    for (d in list(cm, ct)) if (nrow(d) > 0) {
      if (!"noMunMinsgUf" %in% names(d)) stop("Comex Stat: coluna de nome do município ausente. Colunas: ", paste(names(d), collapse = ", "))
      estranhos <- setdiff(unique(d$noMunMinsgUf), ids$mun$texto)
      if (length(estranhos) > 0) stop("Comex Stat: municípios inesperados na resposta: ", paste(estranhos, collapse = "; "))
      d[, entidade := unname(chave[enc2utf8(noMunMinsgUf)])]
    }
    sec <- list(cm, q("/cities", api, f_sp, list("section"))[, entidade := COD_SP],
                    q("/cities", api, list(), list("section"))[, entidade := COD_BR])
    tot <- list(ct, q("/cities", api, f_sp)[, entidade := COD_SP], q("/cities", api)[, entidade := COD_BR])
    ger <- q("/general", api)
    s <- rbindlist(sec, fill = TRUE)
    partes <- c(partes, list(
      s[, .(tipo = "secao", entidade, fluxo = fl, ym, secao = coNcmSecrom, fob, kg)],
      rbindlist(tot, fill = TRUE)[, .(tipo = "total", entidade, fluxo = fl, ym, secao = NA_character_, fob, kg)],
      ger[, .(tipo = "geral", entidade = COD_BR, fluxo = fl, ym, secao = NA_character_, fob, kg)]))
  }
  rbindlist(partes, use.names = TRUE)
}

#' Conferências de um ano. Devolve vetor de problemas (vazio = ano completo e coerente).
#' Usadas antes de gravar e também para descartar cache incompleto ou corrompido.
comex_problemas_ano <- function(d, ano, mes_fim) {
  p <- character()
  meses <- seq(as.Date(sprintf("%d-01-01", ano)), by = "month", length.out = mes_fim)
  for (fl in names(COMEX_FLUXOS)) {
    br <- d[tipo == "total" & entidade == COD_BR & fluxo == fl]
    ge <- d[tipo == "geral" & fluxo == fl]
    if (!setequal(br$ym, meses) || nrow(br) != length(meses)) p <- c(p, sprintf("%s: total BR com %d de %d meses", fl, uniqueN(br$ym), length(meses)))
    if (!setequal(ge$ym, meses)) p <- c(p, sprintf("%s: /general com %d de %d meses", fl, uniqueN(ge$ym), length(meses)))
    m <- merge(br[, .(ym, a = fob)], ge[, .(ym, b = fob)], by = "ym")
    if (nrow(m) > 0 && any(abs(m$a - m$b) > 0.005 * m$b)) p <- c(p, sprintf("%s: total municipal difere do nacional (/general) em mais de 0,5%%", fl))
  }
  # soma das seções = total, por entidade × fluxo × mês
  s <- d[tipo == "secao", .(s = sum(fob)), by = .(entidade, fluxo, ym)]
  t <- d[tipo == "total", .(t = sum(fob)), by = .(entidade, fluxo, ym)]
  m <- merge(s, t, by = c("entidade", "fluxo", "ym"), all = TRUE)
  m[is.na(s), s := 0][is.na(t), t := 0]
  if (any(abs(m$s - m$t) > 1)) p <- c(p, sprintf("soma das seções difere do total em %d casos", sum(abs(m$s - m$t) > 1)))
  p
}

# ---- Cache ------------------------------------------------------------------------------

comex_arquivo_ano <- function(ano) file.path(COMEX_CACHE, sprintf("ano_%d.parquet", ano))

#' Lê o cache de um ano; NULL se não existe ou se está corrompido.
comex_ler_ano <- function(ano) {
  f <- comex_arquivo_ano(ano)
  if (!file.exists(f)) return(NULL)
  tryCatch(as.data.table(arrow::read_parquet(f, mmap = FALSE)), error = function(e) NULL)
}

#' TRUE se o cache do ano existe, é legível e passa nas conferências até `mes_fim`.
comex_ano_completo <- function(ano, mes_fim) {
  d <- comex_ler_ano(ano)
  !is.null(d) && nrow(d) > 0 && length(comex_problemas_ano(d, ano, mes_fim)) == 0
}

#' Apaga restos de gravação interrompida e arquivos de ano incompletos/corrompidos.
comex_limpar_cache <- function(ultimo) {
  sobras <- list.files(COMEX_CACHE, pattern = "\\.part$", full.names = TRUE)
  unlink(sobras)
  for (f in list.files(COMEX_CACHE, pattern = "^ano_\\d{4}\\.parquet$")) {
    ano <- as.integer(substr(f, 5, 8))
    d <- comex_ler_ano(ano)
    # o ano corrente pode estar "atrasado" (menos meses que o disponível): isso é refeito, não descartado
    mes_cache <- if (is.null(d) || nrow(d) == 0) 0L else as.integer(format(max(d$ym), "%m"))
    mes_esp <- if (ano < as.integer(format(ultimo, "%Y"))) 12L else mes_cache
    if (mes_cache == 0L || length(comex_problemas_ano(d, ano, mes_esp)) > 0) {
      cli::cli_alert_warning("Cache de {ano} incompleto ou corrompido: descartado.")
      unlink(comex_arquivo_ano(ano))
    }
  }
}

# ---- Coleta incremental --------------------------------------------------------------------

#' @param anos restringe aos anos informados (backfill em lotes). NULL = 1997 até hoje.
#' @param refazer_recentes quantos anos mais recentes refazer mesmo se completos (revisões do MDIC).
#' @param refazer TRUE = refaz tudo o que foi pedido.
coletar_comex_anos <- function(anos = NULL, refazer_recentes = 2L, refazer = FALSE) {
  ultimo <- comex_ultimo_mes()
  ano_ult <- as.integer(format(ultimo, "%Y"))
  todos <- COMEX_ANO_INI:ano_ult
  if (is.null(anos)) anos <- todos
  anos <- intersect(anos, todos)
  fs::dir_create(COMEX_CACHE)
  comex_limpar_cache(ultimo)
  mes_fim <- function(a) if (a < ano_ult) 12L else as.integer(format(ultimo, "%m"))
  pend <- anos[vapply(anos, function(a) refazer || a > ano_ult - refazer_recentes || !comex_ano_completo(a, mes_fim(a)), logical(1))]
  cli::cli_alert_info("Comex Stat: dados até {format(ultimo, '%Y-%m')}; {length(anos) - length(pend)} ano(s) já completos, {length(pend)} a baixar.")
  if (length(pend) == 0) return(invisible(ultimo))
  ids <- comex_ids()
  for (i in seq_along(pend)) {
    a <- pend[i]; t0 <- Sys.time()
    d <- comex_baixar_ano(a, mes_fim(a), ids)
    p <- comex_problemas_ano(d, a, mes_fim(a))
    if (length(p) > 0) stop("Comex Stat ", a, ": ano não passou nas conferências (nada gravado): ", paste(p, collapse = "; "))
    parte <- paste0(comex_arquivo_ano(a), ".part")
    arrow::write_parquet(d[order(tipo, fluxo, entidade, ym, secao)], parte, compression = "zstd")
    unlink(comex_arquivo_ano(a))
    if (!file.rename(parte, comex_arquivo_ano(a))) stop("Não foi possível gravar ", comex_arquivo_ano(a))
    cli::cli_alert_success("{a} ({i}/{length(pend)}): {mes_fim(a)} meses, {nrow(d)} linhas, {round(as.numeric(Sys.time() - t0, units = 'secs'))} s")
  }
  invisible(ultimo)
}

#' Junta todos os anos do cache. Falha se faltar algum ano (nunca preenchemos mês não coletado).
comex_ler_cache <- function() {
  anos <- as.integer(substr(list.files(COMEX_CACHE, pattern = "^ano_\\d{4}\\.parquet$"), 5, 8))
  if (length(anos) == 0) stop("Cache do Comex Stat vazio — rode a coleta antes.")
  falta <- setdiff(COMEX_ANO_INI:max(anos), anos)
  if (length(falta) > 0) stop("Comex Stat: faltam anos no cache: ", paste(falta, collapse = ", "), " (rode backfill_comex.R).")
  rbindlist(lapply(sort(anos), comex_ler_ano))
}

# ---- Série no formato longo ------------------------------------------------------------

montar_serie_comex <- function(cache = comex_ler_cache(), data_coleta = Sys.Date()) {
  mun <- municipios_abc()
  mm <- mun$cod_mun6
  meses <- sort(unique(cache[tipo == "total" & entidade == COD_BR, ym]))
  esp <- seq(min(meses), max(meses), by = "month")
  if (length(esp) != length(meses)) stop("Comex Stat: meses faltando no total do Brasil: ", paste(utils::head(format(esp[!esp %in% meses]), 6), collapse = ", "))

  s <- cache[tipo == "secao", .(entidade, fluxo, ym, sn = sprintf("%02d", as.integer(utils::as.roman(secao))), fob, kg)]
  if (any(!s$sn %in% COMEX_SECOES)) stop("Comex Stat: seção do SH não reconhecida (esperado I a XXII).")
  t <- cache[tipo == "total", .(entidade, fluxo, ym, fob, kg)]
  # ABC = soma dos 7
  s <- rbindlist(list(s, s[entidade %in% mm, .(fob = sum(fob), kg = sum(kg)), by = .(fluxo, ym, sn)][, entidade := COD_ABC]), use.names = TRUE)
  t <- rbindlist(list(t, t[entidade %in% mm, .(fob = sum(fob), kg = sum(kg)), by = .(fluxo, ym)][, entidade := COD_ABC]), use.names = TRUE)

  ents <- c(mm, COD_ABC, COD_SP, COD_BR)
  # Grade completa: nos meses coletados, município sem registro = 0 (não exportou/importou).
  gt <- CJ(entidade = ents, fluxo = names(COMEX_FLUXOS), ym = meses)
  t <- merge(gt, t, by = c("entidade", "fluxo", "ym"), all.x = TRUE); t[is.na(fob), fob := 0][is.na(kg), kg := 0]
  gs <- CJ(entidade = ents, fluxo = names(COMEX_FLUXOS), ym = meses, sn = COMEX_SECOES)
  s <- merge(gs, s, by = c("entidade", "fluxo", "ym", "sn"), all.x = TRUE); s[is.na(fob), fob := 0]

  v <- rbindlist(list(
    t[, .(entidade, ym, variavel = paste0("comex_", fluxo, "_fob_total"), valor = fob, unidade = "US$ FOB")],
    t[, .(entidade, ym, variavel = paste0("comex_", fluxo, "_kg_total"),  valor = kg,  unidade = "kg")],
    dcast(t, entidade + ym ~ fluxo, value.var = "fob")[, .(entidade, ym, variavel = "comex_saldo_fob_total", valor = exportacoes - importacoes, unidade = "US$ FOB")],
    s[, .(entidade, ym, variavel = paste0("comex_", fluxo, "_fob_secao_", sn), valor = fob, unidade = "US$ FOB")]
  ))

  nomes_ent <- c(setNames(mun$municipio, mun$cod_mun6),
                 setNames(c("ABC (soma dos 7 municípios)", "Estado de São Paulo", "Brasil"), c(COD_ABC, COD_SP, COD_BR)))
  cods_ent <- c(setNames(mun$cod_ibge, mun$cod_mun6), setNames(c(COD_ABC, COD_SP, COD_BR), c(COD_ABC, COD_SP, COD_BR)))
  out <- as.data.frame(v) |>
    dplyr::transmute(cod_ibge = unname(cods_ent[entidade]), municipio = unname(nomes_ent[entidade]), data = ym,
                     frequencia = "mensal", variavel = variavel, valor = valor, unidade = unidade,
                     fonte = COMEX_FONTE, data_coleta = data_coleta)
  formato_longo(out)
}

#' Função principal: coleta o que falta (e os anos recentes) e grava data/comex.parquet.
coletar_comex <- function(...) {
  coletar_comex_anos(...)
  salvar_parquet(montar_serie_comex(), COMEX_SAIDA)
}
