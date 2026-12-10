# ==============================================================================
# R/coleta_pib.R — PIB dos Municípios e população (IBGE)
#
# Fontes (oficiais, sem credencial):
#   * SIDRA, via pacote sidrar:
#       tabela 5938  PIB, valor adicionado por setor e impostos (anual, 2002+)
#       tabela 6579  população residente estimada (não existe em anos de censo/contagem)
#       tabelas 202 e 4709  população dos Censos 2010 e 2022
#   * Base de dados em TXT do PIB dos Municípios (ftp.ibge.gov.br/Pib_Municipios/):
#       é de onde vem o PIB PER CAPITA oficial (a tabela 5938 não o publica).
#
# Saída: data/pib.parquet (formato longo, anual)
# Cache: data/interim/pib_base_<edição>.parquet (resumo da base; só rebaixa em edição nova)
#        data/interim/pib_vintages.parquet     (histórico de revisões, para o nowcast)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({library(data.table); library(dplyr)})
source("R/utils.R")
if (!exists("IPCA_BASE")) source("R/coleta_ipca.R")

PIB_SAIDA    <- "data/pib.parquet"
PIB_INTERIM  <- "data/interim"
PIB_VINTAGES <- "data/interim/pib_vintages.parquet"
PIB_RAW      <- "data-raw/pib"
PIB_FTP      <- "https://ftp.ibge.gov.br/Pib_Municipios/"
PIB_FONTE    <- "IBGE - PIB dos Municípios (SIDRA 5938)"

# código da variável na tabela 5938 -> nome na nossa série
PIB_VARS <- c("37" = "pib_total", "498" = "pib_va_total", "513" = "pib_va_agropecuaria",
              "517" = "pib_va_industria", "6575" = "pib_va_servicos", "525" = "pib_va_admpublica",
              "543" = "pib_impostos")

# ---- SIDRA -------------------------------------------------------------------------

#' Consulta o SIDRA para os 7 municípios, SP e Brasil.
#' @return data.table(cod_ibge, ano, codvar, valor)
pib_sidra <- function(tabela, variaveis, periodos = "all", extra = "", tentativas = 4) {
  niveis <- c(paste0("n6/", paste(municipios_abc()$cod_ibge, collapse = ",")), "n3/35", "n1/1")
  rbindlist(lapply(niveis, function(nivel) {
    api <- sprintf("/t/%s/%s/v/%s/p/%s%s", tabela, nivel, variaveis, periodos, extra)
    for (i in seq_len(tentativas)) {
      d <- tryCatch(suppressMessages(sidrar::get_sidra(api = api)), error = function(e) {
        cli::cli_alert_warning("SIDRA {tabela}, tentativa {i}/{tentativas}: {conditionMessage(e)}"); NULL })
      if (!is.null(d) && nrow(d) > 0) break
      Sys.sleep(10 * i)
    }
    if (is.null(d) || nrow(d) == 0) stop("SIDRA não respondeu: ", api)
    col_ente <- grep("^(Município|Unidade da Federação|Brasil) \\(Código\\)$", names(d), value = TRUE)
    if (length(col_ente) != 1 || !all(c("Valor", "Ano", "Variável (Código)") %in% names(d))) {
      stop("SIDRA ", tabela, ": colunas inesperadas: ", paste(names(d), collapse = ", "))
    }
    cod <- as.character(d[[col_ente]])
    cod[cod == "35"] <- COD_SP; cod[cod == "1"] <- COD_BR
    data.table(cod_ibge = cod, ano = as.integer(d[["Ano"]]),
               codvar = as.character(d[["Variável (Código)"]]), valor = as.numeric(d[["Valor"]]))
  }))
}

# ---- Base TXT do IBGE (PIB per capita) ---------------------------------------------

pib_listar <- function(url) {
  h <- curl::new_handle(connecttimeout = 30, timeout = 120)
  txt <- rawToChar(curl::curl_fetch_memory(url, handle = h)$content)
  # a página mistura codificações: converter byte a byte antes de usar expressões regulares
  txt <- iconv(txt, "latin1", "UTF-8", sub = "?")
  x <- regmatches(txt, gregexpr('href="[^"?:]+"', txt))[[1]]
  gsub('^href="|"$', "", x)
}

#' Pasta da edição mais recente (ex.: "2022_2023/"): a de maior ano final.
pib_edicao_recente <- function() {
  p <- grep("^\\d{4}(_\\d{4})?/$", pib_listar(PIB_FTP), value = TRUE)
  if (length(p) == 0) stop("Não encontrei as pastas de edição em ", PIB_FTP)
  fim <- as.integer(sub(".*(\\d{4})/$", "\\1", p))
  sub("/$", "", p[which.max(fim)])
}

#' Lê um TXT de largura fixa da base. Usa ano, código do município e o bloco numérico que vem depois
#' dos três indicadores Sim/Não: VA agro, indústria, serviços, adm. pública, VA total, impostos,
#' PIB (mil R$) e PIB per capita (R$). Em anos sem abertura setorial (2022 e 2023) o bloco traz só
#' PIB e per capita: os setores ficam NA. Qualquer outra quantidade de números é erro.
pib_ler_txt <- function(arquivo) {
  l <- iconv(readLines(arquivo, warn = FALSE, encoding = "latin1"), "latin1", "UTF-8")
  l <- l[nzchar(trimws(l))]
  flags <- regexpr("(Sim|Não) +(Sim|Não) +(Sim|Não)", l)
  cod <- regexpr("\\b[0-9]{7}\\b", l, perl = TRUE)
  if (any(flags < 0) || any(cod < 0)) stop("Base do PIB: linhas fora do layout esperado em ", basename(arquivo))
  resto <- substring(l, flags + attr(flags, "match.length"))
  pref <- regexpr("^[ 0-9.-]*", resto)                       # só o prefixo numérico (rápido; evita .*$)
  nums <- strsplit(trimws(substr(resto, 1L, attr(pref, "match.length"))), " +")
  n <- lengths(nums)
  if (!all(n %in% c(2L, 8L))) stop(sprintf("Base do PIB: %d linhas com quantidade inesperada de valores em %s.", sum(!n %in% c(2L, 8L)), basename(arquivo)))
  m <- matrix(NA_real_, length(l), 8)
  m[n == 8, ] <- matrix(as.numeric(unlist(nums[n == 8])), ncol = 8, byrow = TRUE)
  if (any(n == 2)) m[n == 2, 7:8] <- matrix(as.numeric(unlist(nums[n == 2])), ncol = 2, byrow = TRUE)
  if (anyNA(m[, 7:8])) stop("Base do PIB: PIB ou per capita ilegível em ", basename(arquivo))
  colnames(m) <- c("agro", "ind", "serv", "adm", "va", "imp", "pib", "per_capita")
  cbind(data.table(ano = as.integer(substr(l, 1, 4)), cod = regmatches(l, cod)), as.data.table(m))
}

#' Resumo da base (7 municípios, SP e BR): PIB, VA por setor e população implícita (PIB / per capita).
pib_resumir_base <- function(d) {
  d[, pop := pib * 1000 / per_capita]
  # atenção: o argumento NÃO pode se chamar `cod` (colide com a coluna `cod` do data.table)
  somar <- function(s, entidade) s[, .(cod_ibge = entidade, pib = sum(pib), agro = sum(agro), ind = sum(ind), serv = sum(serv),
                                       adm = sum(adm), va = sum(va), imp = sum(imp), pop = sum(pop)), by = ano]
  abc <- municipios_abc()$cod_ibge
  r <- rbindlist(c(lapply(abc, function(k) somar(d[cod == k], k)),
                   list(somar(d[startsWith(cod, "35")], COD_SP), somar(d, COD_BR))), use.names = TRUE)
  if (anyDuplicated(r[, .(cod_ibge, ano)])) stop("Resumo da base do PIB com linhas duplicadas.")
  r[order(cod_ibge, ano)]
}

#' Extrai um zip com a ferramenta do sistema (o utils::unzip do R quebra com o nome acentuado
#' do arquivo dentro do zip). Windows: tar.exe; Linux (GitHub Actions): unzip.
pib_extrair <- function(zip, destino) {
  st <- if (.Platform$OS.type == "windows") {
    system2(file.path(Sys.getenv("SystemRoot"), "System32", "tar.exe"),
            c("-xf", shQuote(normalizePath(zip)), "-C", shQuote(normalizePath(destino))), stdout = FALSE, stderr = FALSE)
  } else {
    system2("unzip", c("-o", "-q", shQuote(zip), "-d", shQuote(destino)), stdout = FALSE, stderr = FALSE)
  }
  identical(as.integer(st), 0L) && length(list.files(destino, pattern = "\\.txt$")) > 0
}

#' Baixa a base da edição mais recente (se ainda não resumida) e devolve o resumo.
pib_base <- function(edicao = pib_edicao_recente()) {
  cache <- file.path(PIB_INTERIM, sprintf("pib_base_%s.parquet", edicao))
  if (file.exists(cache)) {
    d <- tryCatch(as.data.table(arrow::read_parquet(cache, mmap = FALSE)), error = function(e) NULL)
    if (!is.null(d)) { cli::cli_alert_info("Base do PIB (edição {edicao}) já está no cache."); return(d) }
    unlink(cache)
  }
  url_base <- paste0(PIB_FTP, edicao, "/base/")
  zips <- grep("_txt\\.zip$", pib_listar(url_base), value = TRUE)
  if (length(zips) == 0) stop("Não encontrei os arquivos *_txt.zip em ", url_base)
  d <- rbindlist(lapply(zips, function(z) {
    destino <- file.path(PIB_RAW, edicao, z)
    baixar <- function() { cli::cli_alert("Baixando {z}"); baixar_arquivo(paste0(url_base, z), destino) }
    tmp <- tempfile("pib"); dir.create(tmp); on.exit(unlink(tmp, recursive = TRUE))
    if (!file.exists(destino)) baixar()
    if (!pib_extrair(destino, tmp)) {                      # arquivo guardado corrompido: baixa de novo
      unlink(destino); baixar()
      if (!pib_extrair(destino, tmp)) stop("Não consegui extrair ", destino)
    }
    txt <- list.files(tmp, pattern = "\\.txt$", full.names = TRUE)
    if (length(txt) != 1) stop("Esperava 1 arquivo .txt dentro de ", z)
    pib_ler_txt(txt)
  }))
  if (nrow(d[, .N, by = .(ano, cod)][N > 1]) > 0) stop("Base do PIB: município repetido no mesmo ano.")
  r <- pib_resumir_base(d)
  dir.create(PIB_INTERIM, recursive = TRUE, showWarnings = FALSE)
  arrow::write_parquet(r, paste0(cache, ".part"), compression = "zstd")
  file.rename(paste0(cache, ".part"), cache)
  unlink(setdiff(list.files(PIB_INTERIM, pattern = "^pib_base_.*\\.parquet$", full.names = TRUE), cache))
  r
}

pib_ler_base <- function() {
  a <- list.files(PIB_INTERIM, pattern = "^pib_base_.*\\.parquet$", full.names = TRUE)
  if (length(a) != 1) stop("Cache da base do PIB ausente ou duplicado em ", PIB_INTERIM)
  as.data.table(arrow::read_parquet(a, mmap = FALSE))
}

# ---- Vintages ----------------------------------------------------------------------

#' Acrescenta ao histórico só o que é novo ou mudou desde a última coleta.
pib_guardar_vintage <- function(atual, data_coleta, arquivo = PIB_VINTAGES) {
  novo <- atual[, .(cod_ibge, ano, variavel, valor)]
  hist <- if (file.exists(arquivo)) as.data.table(arrow::read_parquet(arquivo, mmap = FALSE)) else NULL
  if (!is.null(hist)) {
    ult <- hist[order(coletado_em), .(anterior = last(valor)), by = .(cod_ibge, ano, variavel)]
    novo <- merge(novo, ult, by = c("cod_ibge", "ano", "variavel"), all.x = TRUE)
    novo <- novo[is.na(anterior) | abs(valor - anterior) > 0.5][, anterior := NULL]
  }
  if (nrow(novo) == 0) return(invisible(0L))
  novo[, coletado_em := data_coleta]
  dir.create(dirname(arquivo), recursive = TRUE, showWarnings = FALSE)
  arrow::write_parquet(rbind(hist, novo, use.names = TRUE), arquivo, compression = "zstd")
  cli::cli_alert_info("Vintages do PIB: {nrow(novo)} valor(es) novo(s) ou revisado(s) registrados.")
  invisible(nrow(novo))
}

# ---- Montagem ----------------------------------------------------------------------

#' Deflator anual: índice do IPCA de IPCA_BASE / média do índice no ano.
pib_deflator <- function(ipca = ler_ipca_indice(), base = IPCA_BASE) {
  i <- as.data.table(ipca)[, .(indice = mean(indice), n = .N), by = .(ano = year(data))][n == 12]
  i[, .(ano, fator = ipca$indice[ipca$data == base] / indice)]
}

montar_serie_pib <- function(base = pib_base(), data_coleta = Sys.Date()) {
  muni <- municipios_abc()
  s <- pib_sidra("5938", paste(names(PIB_VARS), collapse = ","))
  s[, variavel := unname(PIB_VARS[codvar])]
  if (anyNA(s$variavel)) stop("SIDRA 5938: variável inesperada.")

  # O sidrar devolve NA onde o SIDRA publica "-" (zero). Só viramos zero se a base TXT confirmar.
  col_base <- c(pib_total = "pib", pib_va_total = "va", pib_va_agropecuaria = "agro", pib_va_industria = "ind",
                pib_va_servicos = "serv", pib_va_admpublica = "adm", pib_impostos = "imp")
  bl <- melt(base[, c("cod_ibge", "ano", col_base), with = FALSE], id.vars = c("cod_ibge", "ano"), variable.name = "col", value.name = "na_base")
  bl[, variavel := names(col_base)[match(col, col_base)]]
  s <- merge(s, bl[, .(cod_ibge, ano, variavel, na_base)], by = c("cod_ibge", "ano", "variavel"), all.x = TRUE)
  s[is.na(valor) & !is.na(na_base) & abs(na_base) < 1, valor := 0]
  # Anos sem abertura setorial (NA na base e "..." no SIDRA): não publicado, não vira linha.
  sem_setor <- base[is.na(va), unique(ano)]
  s <- s[!(is.na(valor) & variavel != "pib_total" & ano %in% sem_setor)]
  if (anyNA(s$valor)) { r <- s[is.na(valor)][1]; stop("PIB sem valor: ", r$cod_ibge, " ", r$ano, " ", r$variavel) }
  s[, valor := valor * 1000]                                   # mil reais -> reais
  s <- s[, .(cod_ibge, ano, variavel, valor)]

  pop_impl <- base[, .(cod_ibge, ano, variavel = "pib_populacao_implicita", valor = round(pop))]
  abc <- function(d) d[cod_ibge %in% muni$cod_ibge, .(cod_ibge = COD_ABC, valor = sum(valor), n = .N), by = .(ano, variavel)][n == 7][, n := NULL]
  s <- rbind(s, abc(s), use.names = TRUE)
  pop_impl <- rbind(pop_impl, abc(pop_impl), use.names = TRUE)

  # per capita: o oficial do IBGE para municípios; ABC, SP e BR = soma do PIB / soma da população implícita
  pc <- merge(s[variavel == "pib_total", .(cod_ibge, ano, pib = valor)], pop_impl[, .(cod_ibge, ano, pop = valor)], by = c("cod_ibge", "ano"))
  pc <- pc[, .(cod_ibge, ano, variavel = "pib_per_capita", valor = pib / pop)]

  est <- pib_sidra("6579", "9324")[!is.na(valor), .(cod_ibge, ano, variavel = "pop_estimada", valor)]
  c10 <- pib_sidra("202", "93", "2010", "/c2/0/c1/0")
  c22 <- pib_sidra("4709", "93", "2022")
  censo <- rbind(c10, c22)[!is.na(valor), .(cod_ibge, ano, variavel = "pop_censo", valor)]
  pop <- rbind(est, censo)
  pop <- rbind(pop, abc(pop), use.names = TRUE)

  d <- rbind(s, pc, pop_impl, pop, use.names = TRUE)
  pib_guardar_vintage(d[variavel %in% c(PIB_VARS, "pib_per_capita")], data_coleta)

  d[, unidade := fcase(startsWith(variavel, "pop_") | variavel == "pib_populacao_implicita", "pessoas",
                       variavel == "pib_per_capita", "R$ por habitante", default = "R$")]
  reais <- merge(d[unidade != "pessoas"], pib_deflator(), by = "ano")
  if (nrow(reais) != nrow(d[unidade != "pessoas"])) stop("IPCA não cobre todos os anos do PIB.")
  reais[, `:=`(valor = valor * fator, variavel = paste0(variavel, "_real"),
               unidade = sub("^R\\$", sprintf("R$ de %s", format(IPCA_BASE, "%m/%Y")), unidade), fator = NULL)]
  d <- rbind(d, reais, use.names = TRUE)

  nomes <- setNames(c(muni$municipio, "Grande ABC (7 municípios)", "Estado de São Paulo", "Brasil"),
                    c(muni$cod_ibge, COD_ABC, COD_SP, COD_BR))
  d[, `:=`(municipio = unname(nomes[cod_ibge]), data = as.Date(sprintf("%d-01-01", ano)), frequencia = "anual",
           fonte = fifelse(variavel == "pop_estimada", "IBGE - Estimativas de população (SIDRA 6579)",
                   fifelse(variavel == "pop_censo", "IBGE - Censo Demográfico (SIDRA)",
                   fifelse(startsWith(variavel, "pib_per_capita") | variavel == "pib_populacao_implicita",
                           "IBGE - PIB dos Municípios (base de dados)", PIB_FONTE))),
           data_coleta = data_coleta)]
  formato_longo(as.data.frame(d))
}

coletar_pib <- function() salvar_parquet(montar_serie_pib(), PIB_SAIDA)
