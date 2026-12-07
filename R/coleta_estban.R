# ==============================================================================
# R/coleta_estban.R — ESTBAN (BCB): crédito e depósitos por município, mensal.
#
# Fonte: Estatística Bancária Mensal por Município (ESTBAN, Documento 4500),
#   https://www.bcb.gov.br/content/estatisticas/estatistica_bancaria_estban/municipio/AAAAMM_ESTBAN.*
#   Um arquivo nacional por mês (~1 MB, ZIP com CSV Latin-1, 2 linhas de título).
#   Sem API e sem credencial. Valores em R$ correntes (saldos no fim do mês).
#
# Saída (formato longo): data/estban.parquet
# Cache intermediário (pequeno; permite coleta incremental):
#   data/interim/estban_agregado.parquet  (1 linha por mês × entidade)
#
# Variáveis: estban_credito (verbete 160), estban_dep_vista (401),
#   estban_dep_poupanca (420), estban_dep_prazo (432), estban_depositos_total
#   (401+420+432), estban_agencias (AGEN_PROCESSADAS),
#   estban_agencias_esperadas (AGEN_ESPERADAS).
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages({ library(data.table); library(dplyr) })
source("R/utils.R")
source("R/coleta_ipca.R")   # deflação (precisa de data/ipca.parquet: o IPCA é coletado antes)

ESTBAN_BASE    <- "https://www.bcb.gov.br/content/estatisticas/estatistica_bancaria_estban/municipio/"
ESTBAN_CACHE   <- "data/interim/estban_agregado.parquet"
ESTBAN_SAIDA   <- "data/estban.parquet"
ESTBAN_BRUTO   <- "data-raw/estban"
ESTBAN_FONTE   <- "BCB - ESTBAN (estatistica bancaria por municipio)"
ESTBAN_INICIO  <- "200201"   # o BCB tem arquivos desde 1988; usamos 2002 como no briefing

# Variáveis monetárias (as demais, como agências, não são deflacionadas)
ESTBAN_MONETARIAS <- c("estban_credito", "estban_dep_vista", "estban_dep_poupanca", "estban_dep_prazo", "estban_depositos_total")

# Verbetes usados (o código é estável desde 2003; só o NOME da coluna muda entre layouts).
ESTBAN_VERBETES <- c(credito = "160", dep_vista = "401", dep_poupanca = "420",
                     dep_prazo = "432", ativo_total = "399")

#' Os 7 municípios: o ESTBAN usa um código PRÓPRIO do BCB (não é o do IBGE). Mapeado a
#' partir dos arquivos de 2003, 2010 e 2024 (idêntico nos três). O nome é validado todo mês.
estban_municipios <- function() {
  tibble::tibble(
    cod_ibge = c("3547809", "3548708", "3548807", "3513801", "3529401", "3543303", "3544103"),
    cod_bcb  = c("15019",   "10502",   "19307",   "21089",   "36603",   "12098",   "25195"),
    prefixo  = c("SANTOA",  "SAOBER",  "SAOCAE",  "DIADEM",  "MAU",     "RIBEIR",  "RIOGRA")
  )
}

# ---- Download ---------------------------------------------------------------

#' O nome do arquivo mudou ao longo dos anos; devolve a primeira URL que responde 200.
estban_url <- function(ref) {
  for (nm in c("_ESTBAN.csv.zip", "_ESTBAN.ZIP", "_ESTBAN.csv")) {
    url <- paste0(ESTBAN_BASE, ref, nm)
    st <- tryCatch({
      h <- curl::new_handle(nobody = TRUE, connecttimeout = 30, timeout = 60)
      curl::curl_fetch_memory(url, handle = h)$status_code
    }, error = function(e) NA_integer_)
    if (isTRUE(st == 200L)) return(url)
  }
  NA_character_   # não publicado (ainda)
}

#' Baixa e devolve o caminho do CSV (extrai o zip, se for zip: o BCB às vezes serve CSV com nome .zip).
estban_baixar <- function(ref, url) {
  fs::dir_create(ESTBAN_BRUTO)
  arq <- file.path(ESTBAN_BRUTO, basename(url))
  baixar_arquivo(url, arq)
  zip <- identical(rawToChar(readBin(arq, "raw", 2)), "PK")
  if (!zip) return(arq)
  pasta <- file.path(ESTBAN_BRUTO, paste0("x_", ref))
  unlink(pasta, recursive = TRUE); fs::dir_create(pasta)
  arqs <- utils::unzip(arq, exdir = pasta)
  if (length(arqs) != 1) stop("ESTBAN ", ref, ": o zip deveria ter 1 arquivo, tem ", length(arqs))
  arqs
}

# ---- Leitura e agregação ----------------------------------------------------------

#' Lê um CSV mensal do ESTBAN de forma estrita e devolve o agregado do mês:
#' 1 linha por entidade (7 municípios, "SP", "BR").
estban_ler_agregar <- function(csv, ref) {
  # Linhas não vazias do arquivo = 2 de título + 1 de cabeçalho + dados
  lin <- readLines(csv, warn = FALSE, encoding = "latin1")
  esperado <- sum(nzchar(trimws(lin))) - 3L
  rm(lin)
  avisos <- character()
  dt <- withCallingHandlers(
    data.table::fread(csv, sep = ";", skip = 2, colClasses = "character", encoding = "Latin-1",
                      showProgress = FALSE, fill = TRUE, strip.white = TRUE),
    warning = function(w) { avisos <<- c(avisos, conditionMessage(w)); invokeRestart("muffleWarning") })
  if (length(avisos) > 0) stop("LEITURA_INCOMPLETA: aviso do fread em ", basename(csv), ": ", substr(avisos[1], 1, 250))
  if (nrow(dt) != esperado) stop(sprintf("LEITURA_INCOMPLETA: fread leu %d linhas mas %s tem %d.", nrow(dt), basename(csv), esperado))

  # Nomes: tira '#', espaços e quebras; colunas compostas ("VERBETE_401_X + VERBETE_402_Y") valem pelo 1º código.
  nm <- sub("^#", "", trimws(gsub("[[:space:]]+", " ", names(dt))))
  setnames(dt, nm)
  achar <- function(padrao) { i <- grep(padrao, nm); if (length(i) != 1) stop("ESTBAN ", ref, ": layout inesperado (coluna '", padrao, "' encontrada ", length(i), "x). Colunas: ", paste(substr(nm, 1, 40), collapse = " | ")); i }
  col <- c(uf = achar("^UF$"), cod = achar("^CODMUN$"), mun = achar("^MUNICIPIO$"), data = achar("^DATA_BASE$"),
           esp = achar("^AGEN_ESPERADAS$"), proc = achar("^AGEN_PROCESSADAS$"),
           vapply(ESTBAN_VERBETES, function(v) achar(paste0("^VERBETE_", v, "_")), integer(1)))
  d <- dt[, ..col]
  setnames(d, c("uf", "cod", "mun", "data", "esp", "proc", names(ESTBAN_VERBETES)))

  if (!all(d$data == ref)) stop("ESTBAN ", ref, ": DATA_BASE do arquivo difere do mês pedido: ", paste(unique(d$data), collapse = ","))
  num <- c("esp", "proc", names(ESTBAN_VERBETES))
  for (v in num) {
    ruim <- !grepl("^-?[0-9]+$", d[[v]])
    # Vazio só é aceito quando a instituição NÃO reportou (AGEN_PROCESSADAS = 0): vira NA e
    # fica de fora da soma (a diferença esperadas × processadas mede a não-informação).
    if (any(ruim & !(d[[v]] == "" & d$proc == "0"))) {
      i <- which(ruim & !(d[[v]] == "" & d$proc == "0"))[1]
      stop("ESTBAN ", ref, ": valor inválido na coluna ", v, ": '", d[[v]][i], "' (", d$mun[i], ")")
    }
    set(d, j = v, value = suppressWarnings(as.numeric(d[[v]])))
  }
  d[, dep_total := rowSums(cbind(dep_vista, dep_poupanca, dep_prazo), na.rm = TRUE)]

  soma <- function(x) x[, lapply(.SD, sum, na.rm = TRUE), .SDcols = c("credito", "dep_vista", "dep_poupanca", "dep_prazo",
                                                       "dep_total", "ativo_total", "proc", "esp")]
  mu <- estban_municipios()
  # valida os códigos BCB dos 7 municípios (UF = SP e nome compatível)
  det <- lapply(seq_len(nrow(mu)), function(i) {
    x <- d[cod == mu$cod_bcb[i] & uf == "SP"]
    if (nrow(x) > 0) {
      nome <- gsub("[^A-Z]", "", toupper(x$mun[1]))
      if (!startsWith(nome, mu$prefixo[i])) stop(sprintf("ESTBAN %s: código BCB %s agora é '%s' (esperado %s). Mapeamento mudou?", ref, mu$cod_bcb[i], x$mun[1], mu$prefixo[i]))
    }
    cbind(entidade = substr(mu$cod_ibge[i], 1, 6), soma(x), n_linhas = nrow(x))
  })
  out <- rbindlist(c(det, list(cbind(entidade = COD_SP, soma(d[uf == "SP"]), n_linhas = sum(d$uf == "SP")),
                               cbind(entidade = COD_BR, soma(d), n_linhas = nrow(d)))))
  out[, ref := ym_para_data(ref)]
  out[]
}

estban_ler_cache <- function() {
  if (!file.exists(ESTBAN_CACHE)) return(data.table())
  as.data.table(arrow::read_parquet(ESTBAN_CACHE, mmap = FALSE))
}

# ---- Coleta incremental --------------------------------------------------------------

#' @param recarregar_ultimos meses mais recentes do cache refeitos (o BCB pode revisar).
#' @param anos restringe a coleta a estes anos (backfill em lotes). NULL = tudo.
#' @param max_meses para depois de N meses baixados (teste).
coletar_estban <- function(recarregar_ultimos = 3, anos = NULL, max_meses = Inf, hoje = Sys.Date()) {
  cache <- estban_ler_cache()
  inicio <- ym_para_data(ESTBAN_INICIO)
  fim <- seq(as.Date(format(hoje, "%Y-%m-01")), by = "-1 month", length.out = 2)[2]   # mês anterior ao atual
  alvo <- seq(inicio, fim, by = "month")
  if (!is.null(anos)) alvo <- alvo[as.integer(format(alvo, "%Y")) %in% anos]
  feitos <- if (nrow(cache)) sort(unique(cache$ref)) else as.Date(character())
  recarregar <- utils::tail(feitos, recarregar_ultimos)
  pendentes <- sort(union(setdiff(as.character(alvo), as.character(feitos)), as.character(intersect(alvo, recarregar))))
  pendentes <- as.Date(pendentes)
  cli::cli_alert_info("ESTBAN: {length(feitos)} meses no cache; {length(pendentes)} a coletar.")

  nao_pub <- 0L; baixados <- 0L; ultimo_publicado <- if (length(feitos)) max(feitos) else NA
  for (m in pendentes) {
    if (baixados >= max_meses) break
    m <- as.Date(m, origin = "1970-01-01"); ym <- format(m, "%Y%m")
    url <- estban_url(ym)
    if (is.na(url)) {
      # Mês ainda não publicado: normal para os mais recentes. Para depois de 2 seguidos.
      cli::cli_alert_warning("{ym}: não publicado no site do BCB.")
      nao_pub <- nao_pub + 1L; if (nao_pub >= 2L) break
      next
    }
    nao_pub <- 0L
    cli::cli_alert_info("{ym}: baixando...")
    csv <- estban_baixar(ym, url)
    ag <- estban_ler_agregar(csv, ym)
    cli::cli_alert_success("{ym}: {format(ag$n_linhas[ag$entidade == COD_BR], big.mark = ',')} linhas de instituição×município")
    cache <- rbindlist(list(if (nrow(cache)) cache[!(cache$ref %in% m)], ag), use.names = TRUE)
    setorder(cache, ref, entidade)
    arrow::write_parquet(cache, ESTBAN_CACHE, compression = "zstd")   # grava a cada mês: retomável
    unlink(ESTBAN_BRUTO, recursive = TRUE)
    baixados <- baixados + 1L
  }
  invisible(cache)
}

# ---- Série no formato longo ------------------------------------------------------------

montar_serie_estban <- function(cache = estban_ler_cache(), data_coleta = Sys.Date()) {
  if (nrow(cache) == 0) stop("Cache do ESTBAN vazio — rode a coleta antes.")
  mun <- municipios_abc()
  abc <- cache[entidade %in% mun$cod_mun6, lapply(.SD, sum), by = ref,
               .SDcols = c("credito", "dep_vista", "dep_poupanca", "dep_prazo", "dep_total", "ativo_total", "proc", "esp")]
  abc[, entidade := COD_ABC]
  tudo <- rbindlist(list(cache[, names(abc), with = FALSE], abc), use.names = TRUE)
  # `ativo_total` (verbete 399) fica só no cache: reflete a contabilidade de matrizes bancárias
  # (ex.: São Bernardo vai de R$ 31 bi em 2010 a R$ 528 bi em 2024) e não é atividade local.
  tudo[, ativo_total := NULL]

  longo <- melt(tudo, id.vars = c("entidade", "ref"), variable.name = "medida", value.name = "valor")
  nomes_var <- c(credito = "estban_credito", dep_vista = "estban_dep_vista", dep_poupanca = "estban_dep_poupanca",
                 dep_prazo = "estban_dep_prazo", dep_total = "estban_depositos_total",
                 proc = "estban_agencias", esp = "estban_agencias_esperadas")
  longo[, variavel := nomes_var[as.character(medida)]]
  longo[, unidade := fifelse(medida %in% c("proc", "esp"), "agências", "R$ correntes")]

  nomes_ent <- c(setNames(mun$municipio, mun$cod_mun6),
                 setNames(c("ABC (soma dos 7 municípios)", "Estado de São Paulo", "Brasil"), c(COD_ABC, COD_SP, COD_BR)))
  cods_ent <- c(setNames(mun$cod_ibge, mun$cod_mun6), setNames(c(COD_ABC, COD_SP, COD_BR), c(COD_ABC, COD_SP, COD_BR)))
  # Lacunas conhecidas (checks/lacunas_conhecidas.csv): meses sem informação na origem viram NA
  # em todas as séries (nunca zero nem interpolação).
  longo[ref %in% ler_lacunas_conhecidas("estban"), valor := NA_real_]

  out <- as.data.frame(longo) |>
    dplyr::transmute(cod_ibge = unname(cods_ent[entidade]), municipio = unname(nomes_ent[entidade]),
                     data = ref, frequencia = "mensal", variavel = variavel, valor = valor,
                     unidade = unidade, fonte = ESTBAN_FONTE, data_coleta = data_coleta)
  out <- formato_longo(out)
  # Versão deflacionada (R$ de dez/2025, IPCA) das variáveis monetárias: sufixo `_real`.
  deflacionar_longo(out, ESTBAN_MONETARIAS) |> arrange(cod_ibge, variavel, data)
}

#' Função principal: coleta (incremental) e grava data/estban.parquet.
coletar_estban_tudo <- function(...) {
  coletar_estban(...)
  salvar_parquet(montar_serie_estban(), ESTBAN_SAIDA)
}
