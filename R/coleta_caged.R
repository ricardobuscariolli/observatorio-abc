# ==============================================================================
# R/coleta_caged.R — Coletor do Caged (emprego formal): saldo, admissões e
# desligamentos, por município (7 do ABC), ABC agregado, Estado de SP e Brasil,
# por seção CNAE 2.0 e total.
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
#
# FONTE:   microdados do FTP do PDET/MTE — ftp://ftp.mtps.gov.br/pdet/microdados
# SAÍDA:   data/caged.parquet (formato longo padrão)
# CACHE:   data/interim/caged_por_arquivo.parquet (agregado por arquivo — pequeno,
#          versionado no git) e data/interim/caged_arquivos.parquet (registro dos
#          arquivos já processados). Os downloads brutos ficam em data-raw/ (fora
#          do git) e são apagados depois de agregados.
#
# DUAS SÉRIES (quebra de 2020):
#   * Caged antigo, jan/2007–dez/2019 — arquivos CAGEDEST (1 linha por movimento)
#     + arquivos de AJUSTES (declarações fora do prazo). 2002–2006 NÃO existem
#     como microdados no FTP (só ajustes) e por isso não estão na série.
#   * Novo Caged (eSocial), a partir de jan/2020 — arquivos CAGEDMOV (no prazo),
#     CAGEDFOR (fora do prazo) e CAGEDEXC (exclusões). Saldo do mês m =
#     MOV + FOR − EXC, agrupado pela competência da MOVIMENTAÇÃO (não da declaração).
#   As duas séries NÃO são diretamente comparáveis (o Novo Caged capta mais
#   vínculos). A coluna `fonte` identifica a série; use-a para marcar a quebra.
# ==============================================================================

suppressPackageStartupMessages({
  library(data.table)
  library(dplyr)
})
source("R/utils.R")

CAGED_FTP     <- "ftp://ftp.mtps.gov.br/pdet/microdados"
CAGED_INTERIM <- "data/interim/caged_por_arquivo.parquet"
CAGED_REGISTRO <- "data/interim/caged_arquivos.parquet"
CAGED_SAIDA   <- "data/caged.parquet"
CAGED_BRUTO   <- "data-raw/caged"

CAGED_FONTE_ANTIGO <- "MTE/PDET - Caged (antigo)"
CAGED_FONTE_NOVO   <- "MTE/PDET - Novo Caged"
CAGED_INICIO_ANTIGO <- "200701"
CAGED_FIM_ANTIGO    <- "201912"
CAGED_INICIO_NOVO   <- "202001"

SECOES_CNAE <- c(LETTERS[1:21], "ND")  # A–U + "ND" (não determinada)

# ---- Seção CNAE 2.0 a partir da divisão (2 primeiros dígitos) -----------------
secao_cnae20 <- function(div) {
  d <- suppressWarnings(as.integer(div))
  dplyr::case_when(
    d %in% 1:3   ~ "A", d %in% 5:9   ~ "B", d %in% 10:33 ~ "C", d == 35 ~ "D",
    d %in% 36:39 ~ "E", d %in% 41:43 ~ "F", d %in% 45:47 ~ "G", d %in% 49:53 ~ "H",
    d %in% 55:56 ~ "I", d %in% 58:63 ~ "J", d %in% 64:66 ~ "K", d == 68 ~ "L",
    d %in% 69:75 ~ "M", d %in% 77:82 ~ "N", d == 84 ~ "O", d == 85 ~ "P",
    d %in% 86:88 ~ "Q", d %in% 90:93 ~ "R", d %in% 94:96 ~ "S", d == 97 ~ "T",
    d == 99 ~ "U",
    .default = "ND"
  )
}

# ---- Leitura de arquivos ------------------------------------------------------

# Cabeçalho convertido para ASCII (os acentos vêm em codificação instável).
ler_cabecalho <- function(txt) {
  con <- file(txt, "rb")
  on.exit(close(con))
  h <- readLines(con, n = 1, warn = FALSE, encoding = "bytes")
  h <- iconv(h, from = "latin1", to = "ASCII", sub = "?")
  h <- sub("^[?]+(?=[A-Za-z])", "", h, perl = TRUE)  # remove BOM, se houver
  trimws(strsplit(h, ";", fixed = TRUE)[[1]])
}

# Extrai um .7z numa pasta temporária nova e devolve o caminho do .txt/.csv.
extrair_7z <- function(arquivo, pasta) {
  fs::dir_create(pasta)
  archive::archive_extract(arquivo, dir = pasta)
  f <- fs::dir_ls(pasta, type = "file", recurse = TRUE)
  if (length(f) != 1) stop("Esperava 1 arquivo dentro de ", arquivo, "; achei ", length(f))
  as.character(f)
}

# Novo Caged: colunas 1 competênciamov, 3 uf, 4 município, 5 seção, 7 saldomovimentação
ler_novo_caged <- function(txt) {
  cab <- ler_cabecalho(txt)
  ok <- grepl("^compet", cab[1], ignore.case = TRUE) && cab[3] == "uf" &&
    grepl("^munic", cab[4], ignore.case = TRUE) && grepl("^se.{1,4}o$", cab[5], ignore.case = TRUE) &&
    grepl("^saldo", cab[7], ignore.case = TRUE)
  if (!ok) stop("Layout inesperado no Novo Caged. Cabeçalho: ", paste(cab[1:8], collapse = " | "))
  dt <- fread_estrito(txt, select = c(1, 3, 4, 5, 7))
  setnames(dt, c("comp", "uf", "mun6", "secao", "saldo"))
  dt[, secao := fifelse(secao %in% LETTERS[1:21], secao, "ND")]
  dt
}

# Caged antigo (EST = arquivo mensal principal; AJU = ajustes fora do prazo).
# O layout varia um pouco entre os arquivos; as colunas são achadas pelo nome.
ler_caged_antigo <- function(txt, tipo) {
  cab <- ler_cabecalho(txt)
  i_comp <- grep(if (tipo == "EST") "^Compet.*Declarada" else "^Compet.*Movimenta", cab)[1]
  i_mun  <- grep("^Munic", cab)[1]
  i_uf   <- which(cab == "UF")[1]
  i_sal  <- which(cab == "Saldo Mov")[1]
  i_cla  <- which(cab == "CNAE 2.0 Classe")[1]
  i_sub  <- grep("^CNAE 2.0 Subclas", cab)[1]
  obrig  <- c(comp = i_comp, mun6 = i_mun, uf = i_uf, saldo = i_sal)
  if (anyNA(obrig)) stop("Layout inesperado no Caged antigo (", tipo, "). Cabeçalho: ",
                         paste(cab[1:25], collapse = " | "))
  idx <- c(obrig, classe = i_cla, subclasse = i_sub)
  idx <- idx[!is.na(idx)]
  ord <- order(idx)
  dt <- fread_estrito(txt, select = unname(idx[ord]))
  setnames(dt, names(idx)[ord])
  if (!"classe" %in% names(dt))    dt[, classe := NA_character_]
  if (!"subclasse" %in% names(dt)) dt[, subclasse := NA_character_]
  div_ok <- function(x, n) fifelse(grepl(paste0("^[0-9]{", n, "}$"), x) & substr(x, 1, 2) != "00",
                                   substr(x, 1, 2), NA_character_)
  dt[, secao := secao_cnae20(fcoalesce(div_ok(classe, 5), div_ok(subclasse, 7)))]
  dt[, c("classe", "subclasse") := NULL]
  dt
}

# ---- Agregação ---------------------------------------------------------------

# Reduz os microdados a (competência do movimento, UF, município*, seção).
# *município só é mantido para os de `municipios_detalhe()`; os demais ficam NA.
agregar_microdados <- function(dt, comp_min, comp_max = "999999") {
  dt[, saldo := suppressWarnings(as.integer(saldo))]
  if (anyNA(dt$saldo)) stop("Saldo não numérico em ", sum(is.na(dt$saldo)), " linhas")
  dt <- dt[comp >= comp_min & comp <= comp_max]
  dt[, mun6 := fifelse(mun6 %in% municipios_detalhe(), mun6, NA_character_)]
  dt[, .(admissoes = sum(pmax(saldo, 0L)), desligamentos = sum(pmax(-saldo, 0L))),
     by = .(comp, uf, mun6, secao)]
}

# ---- Cache intermediário e registro ------------------------------------------

ler_interim <- function() {
  if (!file.exists(CAGED_INTERIM)) {
    return(tibble::tibble(sistema = character(), tipo = character(), arquivo = character(),
                          competencia_mov = as.Date(character()), uf = character(),
                          cod_mun6 = character(), secao = character(),
                          admissoes = numeric(), desligamentos = numeric()))
  }
  # mmap = FALSE: no Windows, o arquivo mapeado em memória não pode ser regravado.
  arrow::read_parquet(CAGED_INTERIM, mmap = FALSE)
}

ler_registro <- function() {
  if (!file.exists(CAGED_REGISTRO)) {
    return(tibble::tibble(arquivo = character(), sistema = character(), tipo = character(),
                          ym = character(), linhas = numeric(), data_coleta = as.Date(character())))
  }
  arrow::read_parquet(CAGED_REGISTRO, mmap = FALSE)
}

# Troca (ou insere) os dados de um arquivo no cache e no registro, e grava ambos.
registrar_arquivo <- function(agregado, arquivo, sistema, tipo, ym, linhas) {
  hoje <- Sys.Date()
  novo <- tibble::tibble(
    sistema = sistema, tipo = tipo, arquivo = arquivo,
    competencia_mov = ym_para_data(agregado$comp), uf = agregado$uf,
    cod_mun6 = agregado$mun6, secao = agregado$secao,
    admissoes = as.numeric(agregado$admissoes), desligamentos = as.numeric(agregado$desligamentos)
  )
  interim <- ler_interim() |> dplyr::filter(arquivo != !!arquivo) |> dplyr::bind_rows(novo)
  reg <- ler_registro() |> dplyr::filter(arquivo != !!arquivo) |>
    dplyr::bind_rows(tibble::tibble(arquivo = arquivo, sistema = sistema, tipo = tipo,
                                    ym = ym, linhas = linhas, data_coleta = hoje))
  salvar_parquet_silencioso(interim, CAGED_INTERIM)
  salvar_parquet_silencioso(reg, CAGED_REGISTRO)
  invisible(NULL)
}

# Arquivos de ajustes que não puderam ser lidos (corrompidos no FTP). Ficam num CSV
# versionado para que a perda seja visível (as checagens emitem aviso).
CAGED_IGNORADOS <- "data/interim/caged_arquivos_ignorados.csv"

registrar_ignorado <- function(nome, arquivo_ftp, motivo) {
  atual <- if (file.exists(CAGED_IGNORADOS)) utils::read.csv(CAGED_IGNORADOS, stringsAsFactors = FALSE) else
    data.frame(arquivo = character(), arquivo_ftp = character(), motivo = character(), data = character())
  atual <- atual[atual$arquivo != nome, ]
  atual <- rbind(atual, data.frame(arquivo = nome, arquivo_ftp = arquivo_ftp, motivo = motivo, data = as.character(Sys.Date())))
  fs::dir_create(fs::path_dir(CAGED_IGNORADOS))
  utils::write.csv(atual, CAGED_IGNORADOS, row.names = FALSE, fileEncoding = "UTF-8")
}

ler_ignorados <- function() {
  if (file.exists(CAGED_IGNORADOS)) utils::read.csv(CAGED_IGNORADOS, stringsAsFactors = FALSE, encoding = "UTF-8") else
    data.frame(arquivo = character())
}

salvar_parquet_silencioso <- function(df, caminho) {
  fs::dir_create(fs::path_dir(caminho))
  arrow::write_parquet(df, caminho, compression = "zstd")
}

# Baixa, extrai, lê, agrega e registra um arquivo .7z. Apaga o bruto no fim.
processar_7z <- function(url, nome, sistema, tipo, ym, leitor, comp_min, comp_max = "999999",
                         manter_bruto = FALSE) {
  pastas <- character()
  # Sobras de execuções anteriores que falharam (o Windows as travava naquela hora).
  unlink(Sys.glob(file.path(CAGED_BRUTO, paste0(nome, "*"))))
  brutos <- character()
  on.exit({ unlink(pastas, recursive = TRUE); if (!manter_bruto) unlink(brutos) }, add = TRUE)
  # Até 2 tentativas: se o .7z estiver corrompido, baixa de novo. Cada tentativa usa um
  # NOME DIFERENTE: após um erro de extração o `archive` deixa o arquivo aberto
  # (vazamento de handle) e, no Windows, o caminho fica travado até o processo acabar.
  dt <- NULL
  for (tent in 1:2) {
    cli::cli_alert_info("{nome}: baixando...")
    pasta <- tempfile(pattern = "caged_")  # pasta de extração nova a cada tentativa
    pastas <- c(pastas, pasta)
    bruto <- file.path(CAGED_BRUTO, sprintf("%s_t%d.7z", nome, tent))
    brutos <- c(brutos, bruto)
    baixar_arquivo(url, bruto)
    dt <- tryCatch(leitor(extrair_7z(bruto, pasta)), error = function(e) {
      # Leitura incompleta NÃO é arquivo corrompido: é perda de dados no nosso parser. Fatal.
      if (grepl("LEITURA_INCOMPLETA", conditionMessage(e))) stop(e)
      cli::cli_alert_warning("{nome}: erro ao extrair/ler (tentativa {tent}/2): {conditionMessage(e)}")
      NULL
    })
    if (is.null(dt)) invisible(gc())
    if (!is.null(dt)) break
  }
  if (is.null(dt)) stop(nome, ": arquivo ilegível após 2 downloads.")
  linhas <- nrow(dt)
  agregado <- agregar_microdados(dt, comp_min, comp_max)
  rm(dt); invisible(gc())
  registrar_arquivo(agregado, nome, sistema, tipo, ym, linhas)
  cli::cli_alert_success("{nome}: {formatC(linhas, format = 'd', big.mark = ',')} linhas lidas, {nrow(agregado)} grupos")
}

# ---- Novo Caged (2020+) --------------------------------------------------------

# Arquivos do Novo Caged existentes no FTP: tibble(ym, tipo). O MOV é obrigatório
# (mês sem MOV = publicação incompleta, ignorada). FOR e EXC são opcionais: nos
# primeiros meses de 2020 eles simplesmente ainda não existiam.
descobrir_arquivos_novo <- function() {
  anos <- 2020:as.integer(format(Sys.Date(), "%Y"))
  achados <- list()
  for (a in anos) {
    dirs <- tryCatch(listar_ftp(sprintf("%s/NOVO%%20CAGED/%d/", CAGED_FTP, a)),
                     error = function(e) character())
    dirs <- dirs[grepl("^[0-9]{6}$", dirs)]
    for (ym in dirs) {
      arqs <- listar_ftp(sprintf("%s/NOVO%%20CAGED/%d/%s/", CAGED_FTP, a, ym))
      tipos <- c("MOV", "FOR", "EXC")
      tipos <- tipos[sprintf("CAGED%s%s.7z", tipos, ym) %in% arqs]
      if ("MOV" %in% tipos) {
        achados[[ym]] <- tibble::tibble(ym = ym, tipo = tipos)
      } else {
        cli::cli_alert_warning("{ym}: sem arquivo MOV no FTP — mês ignorado nesta rodada.")
      }
    }
  }
  dplyr::bind_rows(achados)
}

#' Coleta o Novo Caged de forma incremental.
#' @param recarregar_ultimos quantos dos meses mais recentes são rebaixados sempre
#'   (o MTE pode republicar arquivos).
#' @param meses vetor "AAAAMM" para forçar meses específicos (útil em testes).
#' @param anos opcional: restringe a coleta a esses anos (para rodar em lotes).
#' @param max_meses opcional: processa no máximo N meses pendentes (lotes curtos).
coletar_caged_novo <- function(recarregar_ultimos = 3, meses = NULL, anos = NULL,
                               max_meses = NULL, manter_bruto = FALSE) {
  cli::cli_h2("Novo Caged (2020+)")
  arquivos <- descobrir_arquivos_novo()
  if (nrow(arquivos) == 0) stop("Nenhum mês do Novo Caged encontrado no FTP.")
  disponiveis <- sort(unique(arquivos$ym))
  if (is.null(meses)) {
    reg <- ler_registro()
    # mês pendente = existe algum arquivo no FTP que ainda não foi registrado
    pendentes <- arquivos |>
      dplyr::filter(!paste0(tipo, ym) %in% reg$arquivo) |> dplyr::pull(ym) |> unique()
    meses <- union(pendentes, utils::tail(disponiveis, recarregar_ultimos))
  }
  meses <- sort(intersect(meses, disponiveis))
  if (!is.null(anos)) meses <- meses[substr(meses, 1, 4) %in% as.character(anos)]
  if (!is.null(max_meses)) meses <- utils::head(meses, max_meses)
  cli::cli_alert_info("Último mês no FTP: {max(disponiveis)}. A processar: {length(meses)} mês(es).")
  for (k in seq_along(meses)) {
    ym <- meses[k]
    cli::cli_h3("Mês {ym} ({k}/{length(meses)})")
    for (tipo in arquivos$tipo[arquivos$ym == ym]) {
      nome <- paste0(tipo, ym)
      url  <- sprintf("%s/NOVO%%20CAGED/%s/%s/CAGED%s%s.7z", CAGED_FTP, substr(ym, 1, 4), ym, tipo, ym)
      processar_7z(url, nome, "novo", tipo, ym, ler_novo_caged, CAGED_INICIO_NOVO,
                   manter_bruto = manter_bruto)
    }
  }
  invisible(meses)
}

# ---- Caged antigo (2007–2019): backfill único ----------------------------------

#' Baixa e agrega o Caged antigo (2007–2019). É PESADO (~470 MB por mês
#' descompactado) e só precisa rodar uma vez, na sua máquina. É retomável:
#' arquivos já registrados são pulados.
#' @param max_arquivos processa no máximo N arquivos pendentes e retorna (lotes curtos).
coletar_caged_antigo <- function(anos = 2007:2019, max_arquivos = Inf, manter_bruto = FALSE) {
  cli::cli_h2("Caged antigo (2007–2019)")
  reg <- ler_registro()
  feitos <- 0
  for (a in anos) {
    if (feitos >= max_arquivos) break
    est_ftp <- listar_ftp(sprintf("%s/CAGED/%d/", CAGED_FTP, a))
    aju_dir <- if (a <= 2009) "2002a2009" else as.character(a)
    aju_ftp <- listar_ftp(sprintf("%s/CAGED_AJUSTES/%s/", CAGED_FTP, aju_dir))

    # Ajustes de 2007–2009 vêm num arquivo anual; de 2010 em diante, mensal.
    if (a <= 2009) {
      alvos_aju <- list(list(arq = sprintf("CAGEDEST_AJUSTES_%d.7z", a), nome = sprintf("AJU%d", a),
                             ym = as.character(a)))
    } else {
      alvos_aju <- lapply(1:12, function(m) list(
        arq = sprintf("CAGEDEST_AJUSTES_%02d%d.7z", m, a), nome = sprintf("AJU%02d%d", m, a),
        ym = sprintf("%d%02d", a, m)))
    }

    for (m in 1:12) {
      ym <- sprintf("%d%02d", a, m)
      arq <- sprintf("CAGEDEST_%02d%d.7z", m, a)
      nome <- sprintf("EST%02d%d", m, a)
      if (!(nome %in% reg$arquivo) && !(nome %in% ler_ignorados()$arquivo) && feitos < max_arquivos) {
        if (!(arq %in% est_ftp)) stop("Arquivo principal ausente no FTP: ", arq)
        feitos <- feitos + 1
        # Arquivo PRINCIPAL ilegível: o backfill segue (para listar todos os problemas de uma vez),
        # mas o mês fica faltando e as checagens FALHAM até alguém resolver.
        tryCatch(
          processar_7z(sprintf("%s/CAGED/%d/%s", CAGED_FTP, a, arq), nome, "antigo", "EST", ym,
                       function(f) ler_caged_antigo(f, "EST"),
                       CAGED_INICIO_ANTIGO, CAGED_FIM_ANTIGO, manter_bruto),
          error = function(e) {
            if (!grepl("ilegível", conditionMessage(e))) stop(e)
            cli::cli_alert_danger("{nome}: ARQUIVO PRINCIPAL ilegível — mês {ym} FICA FALTANDO (checagem vai falhar).")
            registrar_ignorado(nome, arq, "PRINCIPAL ilegivel (descompressao falha) - mes faltando")
          })
      }
    }
    for (al in alvos_aju) {
      reg <- ler_registro()
      if (al$nome %in% reg$arquivo || al$nome %in% ler_ignorados()$arquivo || feitos >= max_arquivos) next
      if (!(al$arq %in% aju_ftp)) {
        cli::cli_alert_warning("Ajuste ausente no FTP: {al$arq} — pulado.")
        next
      }
      feitos <- feitos + 1
      # Arquivo de AJUSTES ilegível na origem (corrompido no FTP do MTE) é registrado
      # como ignorado, com aviso; já um arquivo principal ilegível é erro fatal.
      tryCatch(
        processar_7z(sprintf("%s/CAGED_AJUSTES/%s/%s", CAGED_FTP, aju_dir, al$arq), al$nome, "antigo",
                     "AJU", al$ym, function(f) ler_caged_antigo(f, "AJU"),
                     CAGED_INICIO_ANTIGO, CAGED_FIM_ANTIGO, manter_bruto),
        error = function(e) {
          if (!grepl("ilegível", conditionMessage(e))) stop(e)
          cli::cli_alert_danger("{al$nome}: corrompido na origem — IGNORADO e registrado em {CAGED_IGNORADOS}.")
          registrar_ignorado(al$nome, al$arq, "arquivo de ajustes corrompido na origem (descompressão falha)")
        })
    }
    reg <- ler_registro()
  }
  invisible(NULL)
}

# ---- Montagem da série no formato longo padrão ---------------------------------

#' Junta tudo: saldo líquido = (MOV + FOR + EST + AJU) − EXC, por competência do
#' movimento. Gera as entidades: 7 municípios, ABC (soma), SP (UF 35) e BR.
montar_serie_caged <- function(interim = ler_interim(), data_coleta = Sys.Date()) {
  dt <- as.data.table(interim)
  if (nrow(dt) == 0) stop("Cache do Caged vazio — rode a coleta antes.")
  dt[, sinal := fifelse(tipo == "EXC", -1, 1)]
  base <- dt[, .(adm = sum(sinal * admissoes), des = sum(sinal * desligamentos)),
             by = .(competencia_mov, uf, cod_mun6, secao)]

  # Meses de referência = meses com arquivo principal (MOV ou EST).
  meses <- sort(unique(dt[tipo %in% c("MOV", "EST"), competencia_mov]))
  base <- base[competencia_mov %in% meses]

  soma <- function(d, ...) d[, .(adm = sum(adm), des = sum(des)), by = .(competencia_mov, secao)]
  ent <- rbindlist(list(
    base[!is.na(cod_mun6), .(adm = sum(adm), des = sum(des)),
         by = .(entidade = cod_mun6, competencia_mov, secao)],
    soma(base[!is.na(cod_mun6)])[, entidade := COD_ABC],
    soma(base[uf == "35"])[, entidade := COD_SP],
    soma(base)[, entidade := COD_BR]
  ), use.names = TRUE)

  # Grade completa entidade × mês × seção; ausência de movimento = 0.
  ents <- c(municipios_detalhe(), COD_ABC, COD_SP, COD_BR)
  grade <- CJ(entidade = ents, competencia_mov = meses, secao = SECOES_CNAE)
  ent <- merge(grade, ent, by = c("entidade", "competencia_mov", "secao"), all.x = TRUE)
  ent[is.na(adm), adm := 0][is.na(des), des := 0]

  tot <- ent[, .(adm = sum(adm), des = sum(des)), by = .(entidade, competencia_mov)][, secao := "TOTAL"]
  ent <- rbindlist(list(ent, tot), use.names = TRUE)
  ent[, saldo := adm - des]

  longo <- melt(ent, id.vars = c("entidade", "competencia_mov", "secao"),
                measure.vars = c("adm", "des", "saldo"), variable.name = "medida", value.name = "valor")
  nomes_med <- c(adm = "admissoes", des = "desligamentos", saldo = "saldo")
  longo[, variavel := paste0("caged_", nomes_med[as.character(medida)],
                             fifelse(secao == "TOTAL", "_total", paste0("_secao_", secao)))]

  mun <- municipios_abc()
  nomes_ent <- c(setNames(mun$municipio, mun$cod_mun6),
                 setNames(c("ABC (soma dos 7 municípios)", "Estado de São Paulo", "Brasil"),
                          c(COD_ABC, COD_SP, COD_BR)))
  cods_ent <- c(setNames(mun$cod_ibge, mun$cod_mun6),
                setNames(c(COD_ABC, COD_SP, COD_BR), c(COD_ABC, COD_SP, COD_BR)))

  # Lacunas conhecidas (checks/lacunas_conhecidas.csv): meses sem dado na origem entram
  # como NA em todas as séries — nunca interpolados nem preenchidos com zero.
  lac <- ler_lacunas_conhecidas("caged")
  lac <- setdiff(as.character(lac), as.character(meses))
  if (length(lac) > 0) {
    na_rows <- CJ(entidade = ents, competencia_mov = as.Date(lac), variavel = unique(longo$variavel))
    na_rows[, valor := NA_real_]
    longo <- rbindlist(list(longo[, .(entidade, competencia_mov, variavel, valor)], na_rows), use.names = TRUE)
  }

  out <- as.data.frame(longo) |>
    dplyr::transmute(
      cod_ibge    = unname(cods_ent[entidade]),
      municipio   = unname(nomes_ent[entidade]),
      data        = competencia_mov,
      frequencia  = "mensal",
      variavel    = variavel,
      valor       = valor,
      unidade     = "vínculos",
      fonte       = dplyr::if_else(competencia_mov >= as.Date("2020-01-01"),
                                   CAGED_FONTE_NOVO, CAGED_FONTE_ANTIGO),
      data_coleta = data_coleta
    )
  formato_longo(out)
}

# ---- Função principal ----------------------------------------------------------

#' @param legado se TRUE, também roda o backfill do Caged antigo (pesado; uma vez só).
coletar_caged <- function(legado = FALSE, ...) {
  coletar_caged_novo(...)
  if (legado) coletar_caged_antigo()
  serie <- montar_serie_caged()
  salvar_parquet(serie, CAGED_SAIDA)
  invisible(serie)
}
