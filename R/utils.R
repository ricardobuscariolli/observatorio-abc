# ==============================================================================
# R/utils.R — funções compartilhadas por todos os coletores
# Observatório de Economia do ABC (UFABC · Consórcio Intermunicipal Grande ABC)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

# ---- Municípios do Consórcio -------------------------------------------------

#' Os 7 municípios do ABC (código IBGE de 7 dígitos + prefixo de 6 dígitos).
#' Muitas fontes (Caged, RAIS, ESTBAN) usam o código de 6 dígitos, que é o
#' código de 7 dígitos sem o dígito verificador.
municipios_abc <- function() {
  tibble::tibble(
    cod_ibge  = c("3547809", "3548708", "3548807", "3513801",
                  "3529401", "3543303", "3544103"),
    municipio = c("Santo André", "São Bernardo do Campo", "São Caetano do Sul",
                  "Diadema", "Mauá", "Ribeirão Pires", "Rio Grande da Serra")
  ) |>
    dplyr::mutate(cod_mun6 = substr(cod_ibge, 1, 6))
}

#' Municípios com detalhe próprio nas tabelas intermediárias (por enquanto, só o
#' ABC). Para a frente 3 (grupo de controle) basta ampliar este vetor — ver README.
municipios_detalhe <- function() municipios_abc()$cod_mun6

# Identificadores das entidades agregadas (valores da coluna `cod_ibge`)
COD_ABC <- "ABC"
COD_SP  <- "SP"
COD_BR  <- "BR"

# ---- Formato longo padrão ----------------------------------------------------

COLUNAS_PADRAO <- c("cod_ibge", "municipio", "data", "frequencia",
                    "variavel", "valor", "unidade", "fonte", "data_coleta")

#' Garante o formato longo padrão do briefing (colunas, ordem e tipos).
formato_longo <- function(df) {
  faltam <- setdiff(COLUNAS_PADRAO, names(df))
  if (length(faltam) > 0) {
    stop("formato_longo(): faltam colunas: ", paste(faltam, collapse = ", "))
  }
  df |>
    dplyr::transmute(
      cod_ibge     = as.character(cod_ibge),
      municipio    = as.character(municipio),
      data         = as.Date(data),
      frequencia   = as.character(frequencia),
      variavel     = as.character(variavel),
      valor        = as.numeric(valor),
      unidade      = as.character(unidade),
      fonte        = as.character(fonte),
      data_coleta  = as.Date(data_coleta)
    ) |>
    dplyr::arrange(cod_ibge, variavel, data)
}

salvar_parquet <- function(df, caminho) {
  fs::dir_create(fs::path_dir(caminho))
  arrow::write_parquet(df, caminho, compression = "zstd")
  cli::cli_alert_success("Gravado {.file {caminho}} ({formatC(nrow(df), format = 'd', big.mark = ',')} linhas)")
  invisible(caminho)
}

# ---- Downloads ---------------------------------------------------------------

#' Lista o conteúdo de um diretório FTP (a URL deve terminar com "/").
listar_ftp <- function(url, tentativas = 3) {
  for (i in seq_len(tentativas)) {
    res <- tryCatch({
      h <- curl::new_handle(dirlistonly = TRUE, connecttimeout = 30, timeout = 120)
      r <- curl::curl_fetch_memory(url, handle = h)
      txt <- iconv(rawToChar(r$content), from = "latin1", to = "UTF-8", sub = "?")
      x <- trimws(strsplit(txt, "\r?\n")[[1]])
      x[nzchar(x)]
    }, error = function(e) {
      cli::cli_alert_warning("Falha ao listar {url} (tentativa {i}): {conditionMessage(e)}")
      NULL
    })
    if (!is.null(res)) return(res)
    Sys.sleep(5 * i)
  }
  stop("Não foi possível listar o diretório FTP: ", url)
}

#' Baixa um arquivo (FTP/HTTP) com novas tentativas. Falha de verdade se não conseguir.
baixar_arquivo <- function(url, destino, tentativas = 4) {
  fs::dir_create(fs::path_dir(destino))
  for (i in seq_len(tentativas)) {
    # Baixa para um arquivo .part e só renomeia no fim: um download interrompido
    # nunca deixa um arquivo truncado com o nome final.
    parcial <- paste0(destino, ".part")
    ok <- tryCatch({
      h <- curl::new_handle(connecttimeout = 30, timeout = 1800)
      curl::curl_download(url, parcial, quiet = TRUE, handle = h)
      file.exists(parcial) && file.size(parcial) > 0 && file.rename(parcial, destino)
    }, error = function(e) {
      cli::cli_alert_warning("Falha no download (tentativa {i}/{tentativas}): {conditionMessage(e)}")
      FALSE
    })
    if (isTRUE(ok)) return(invisible(destino))
    if (file.exists(parcial)) file.remove(parcial)
    Sys.sleep(5 * i)
  }
  stop("Download falhou após ", tentativas, " tentativas: ", url)
}

# ---- Leitura estrita de arquivos delimitados ------------------------------------

#' Conta as linhas de um arquivo de texto (rápido, em blocos; não carrega tudo na memória).
contar_linhas <- function(arquivo, bloco = 64e6) {
  con <- file(arquivo, "rb"); on.exit(close(con))
  n <- 0; ultimo <- as.raw(10)
  repeat {
    b <- readBin(con, "raw", bloco)
    if (!length(b)) break
    n <- n + sum(b == as.raw(10)); ultimo <- b[length(b)]
  }
  n + (ultimo != as.raw(10))
}

#' fread que NUNCA descarta linhas em silêncio. Motivo: com a configuração padrão, uma
#' linha com mais campos que o cabeçalho (acontece no Caged antigo, ex. jun/2012) faz o
#' `fread` PARAR CEDO com apenas um aviso, perdendo o resto do arquivo. Aqui usamos
#' fill = Inf e falhamos se houver QUALQUER aviso ou se nº de linhas lidas != nº de
#' linhas do arquivo (menos o cabeçalho). O erro começa com "LEITURA_INCOMPLETA".
fread_estrito <- function(arquivo, select) {
  esperado <- contar_linhas(arquivo) - 1
  avisos <- character()
  dt <- withCallingHandlers(
    data.table::fread(arquivo, sep = ";", select = select, colClasses = "character",
                      showProgress = FALSE, encoding = "Latin-1", fill = Inf),
    warning = function(w) { avisos <<- c(avisos, conditionMessage(w)); invokeRestart("muffleWarning") })
  if (length(avisos) > 0) stop("LEITURA_INCOMPLETA: aviso do fread em ", basename(arquivo), ": ", substr(avisos[1], 1, 250))
  if (nrow(dt) != esperado) {
    stop(sprintf("LEITURA_INCOMPLETA: fread leu %d linhas mas %s tem %d.", nrow(dt), basename(arquivo), esperado))
  }
  dt
}

# ---- Datas -------------------------------------------------------------------

#' Meses declarados como lacuna conhecida (sem dado na origem) para uma fonte.
#' Esses meses ficam como NA no parquet; as checagens os aceitam, com aviso.
ler_lacunas_conhecidas <- function(fonte, arquivo = "checks/lacunas_conhecidas.csv") {
  if (!file.exists(arquivo)) return(as.Date(character()))
  l <- utils::read.csv(arquivo, stringsAsFactors = FALSE, encoding = "UTF-8")
  as.Date(l$data[l$fonte == fonte])
}

#' "202609" -> Date 2026-09-01
ym_para_data <- function(ym) as.Date(sprintf("%s01", ym), format = "%Y%m%d")
