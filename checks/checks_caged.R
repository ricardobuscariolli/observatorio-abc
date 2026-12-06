# ==============================================================================
# checks/checks_caged.R — sanidade da série do Caged (data/caged.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("SECOES_CNAE")) source("R/coleta_caged.R")  # constantes (seções, rótulos de fonte)

#' Compara os totais ANUAIS do Brasil com números oficiais do MTE
#' (checks/referencia_caged_oficial.csv: ano, admissoes, desligamentos,
#' tolerancia_saldo_pct, fonte, consultado_em). Só compara anos completos (12 meses).
#' Falha se admissões ou desligamentos diferirem > 1% ou o saldo > tolerância (padrão 1%).
#' Linhas com `vintage_inicial = TRUE` (números de primeira divulgação): o saldo só AVISA.
#' Admissões e desligamentos são comparados à parte porque o saldo é a diferença de
#' dois números enormes e amplifica qualquer revisão. ATENÇÃO: o MTE revisa a série
#' (declarações fora do prazo); a referência deve ser a mais recente da tabela PDET.
checar_caged_oficial <- function(x, ref_csv = "checks/referencia_caged_oficial.csv", tol_fluxo_pct = 1) {
  if (!file.exists(ref_csv)) return(list(falhas = character(), avisos = paste("Sem arquivo de referência oficial:", ref_csv)))
  ref <- utils::read.csv(ref_csv, stringsAsFactors = FALSE, encoding = "UTF-8")
  if (nrow(ref) == 0) return(list(falhas = character(), avisos = "Tabela de referência oficial do Caged está vazia."))
  anual <- x |>
    filter(cod_ibge == COD_BR, variavel %in% paste0("caged_", c("admissoes", "desligamentos", "saldo"), "_total")) |>
    mutate(ano = as.integer(format(data, "%Y")), medida = sub("^caged_([a-z]+)_total$", "\\1", variavel)) |>
    group_by(ano, medida) |> summarise(valor = sum(valor), n = n(), .groups = "drop") |>
    filter(n == 12) |> select(-n) |> tidyr::pivot_wider(names_from = medida, values_from = valor)
  falhas <- character(); avisos <- character()
  for (i in seq_len(nrow(ref))) {
    r <- ref[i, ]
    o <- anual[anual$ano == r$ano, ]
    if (nrow(o) == 0) { avisos <- c(avisos, sprintf("Ano %d da referência oficial não está completo nos dados; não comparado.", r$ano)); next }
    saldo_ref <- r$admissoes - r$desligamentos
    tol_s <- if (is.na(r$tolerancia_saldo_pct)) 1 else r$tolerancia_saldo_pct
    d_adm <- abs(o$admissoes - r$admissoes) / r$admissoes * 100
    d_des <- abs(o$desligamentos - r$desligamentos) / r$desligamentos * 100
    d_sal <- abs(o$saldo - saldo_ref) / abs(saldo_ref) * 100
    if (d_adm > tol_fluxo_pct) falhas <- c(falhas, sprintf("Caged %d: admissões %s vs oficial %s (dif. %.2f%% > %g%%).", r$ano, format(o$admissoes, big.mark = ","), format(r$admissoes, big.mark = ","), d_adm, tol_fluxo_pct))
    if (d_des > tol_fluxo_pct) falhas <- c(falhas, sprintf("Caged %d: desligamentos %s vs oficial %s (dif. %.2f%% > %g%%).", r$ano, format(o$desligamentos, big.mark = ","), format(r$desligamentos, big.mark = ","), d_des, tol_fluxo_pct))
    if (d_sal > tol_s) {
      msg <- sprintf("Caged %d: saldo %s vs oficial %s (dif. %.2f%% > %g%%).", r$ano, format(o$saldo, big.mark = ","), format(saldo_ref, big.mark = ","), d_sal, tol_s)
      vint <- isTRUE(as.logical(r$vintage_inicial))
      # Referência de primeira divulgação: o MTE revisa o saldo depois; só avisa.
      if (vint) avisos <- c(avisos, paste(msg, "[referência de vintage inicial: só aviso]")) else falhas <- c(falhas, msg)
    }
  }
  list(falhas = falhas, avisos = avisos)
}

#' @param exigir_legado TRUE (padrão): a série precisa começar em jan/2007 (Caged
#'   antigo incluído). Use FALSE apenas em testes locais sem o backfill.
#' @return list(falhas = <chr>, avisos = <chr>)
checar_caged <- function(caminho = "data/caged.parquet", hoje = Sys.Date(), exigir_legado = TRUE) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x_all <- arrow::read_parquet(caminho, mmap = FALSE)

  falhas <- checar_formato_longo(x_all, datas_na_permitidas = ler_lacunas_conhecidas("caged"))
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))  # sem formato, o resto não faz sentido
  avisos <- character()

  # Lacunas conhecidas: nesses meses TODAS as séries devem ser NA (e só elas); aviso permanente.
  lac <- ler_lacunas_conhecidas("caged")
  na_datas <- unique(x_all$data[is.na(x_all$valor)])
  if (!setequal(as.character(na_datas), as.character(lac[lac %in% x_all$data]))) {
    falhas <- c(falhas, sprintf("NA fora das lacunas conhecidas ou lacuna sem NA (NA em: %s).", paste(format(na_datas), collapse = ", ")))
  }
  parcial <- x_all |> filter(data %in% lac) |> group_by(data) |> summarise(n_ok = sum(!is.na(valor)), .groups = "drop") |> filter(n_ok > 0)
  if (nrow(parcial) > 0) falhas <- c(falhas, "Mês de lacuna conhecida com valores preenchidos em parte das séries.")
  if (length(na_datas) > 0) {
    avisos <- c(avisos, sprintf("Lacuna conhecida (NA, não interpolado): %s. Ver checks/lacunas_conhecidas.csv.",
                                paste(format(na_datas, "%Y-%m"), collapse = ", ")))
  }
  x <- x_all |> filter(!is.na(valor))   # demais checagens sobre os dados existentes

  # 1) Entidades esperadas (7 municípios + ABC + SP + BR)
  esperadas <- c(municipios_abc()$cod_ibge, COD_ABC, COD_SP, COD_BR)
  if (!setequal(unique(x$cod_ibge), esperadas)) {
    falhas <- c(falhas, sprintf("Entidades inesperadas. Faltam: [%s]; sobram: [%s].",
                                paste(setdiff(esperadas, x$cod_ibge), collapse = ","),
                                paste(setdiff(x$cod_ibge, esperadas), collapse = ",")))
  }

  # 2) Variáveis esperadas: 3 medidas × (21 seções + ND + total)
  sufixos <- c("total", paste0("secao_", SECOES_CNAE))
  var_esp <- as.vector(outer(c("admissoes", "desligamentos", "saldo"), sufixos,
                             function(m, s) paste0("caged_", m, "_", s)))
  if (!setequal(unique(x$variavel), var_esp)) {
    falhas <- c(falhas, sprintf("Conjunto de variáveis inesperado (%d encontradas, %d esperadas).",
                                n_distinct(x$variavel), length(var_esp)))
  }

  # 3) Meses faltando / período esperado / defasagem
  falhas <- c(falhas,
              checar_lacunas_mensais(x_all, inicio_esperado = if (exigir_legado) "2007-01-01" else "2020-01-01"),
              checar_defasagem(x, max_meses = 4, hoje = hoje))

  # 4) Coerência interna
  w <- x |>
    mutate(medida = sub("^caged_([a-z]+)_.*$", "\\1", variavel),
           nivel  = sub("^caged_[a-z]+_", "", variavel)) |>
    select(cod_ibge, data, medida, nivel, valor, fonte)

  neg <- w |> filter(medida %in% c("admissoes", "desligamentos"), valor < 0)
  if (nrow(neg) > 0) falhas <- c(falhas, sprintf("%d valores negativos em admissões/desligamentos.", nrow(neg)))

  wide <- w |> filter(nivel == "total") |>
    tidyr::pivot_wider(names_from = medida, values_from = valor)
  if (any(abs(wide$saldo - (wide$admissoes - wide$desligamentos)) > 1e-6)) {
    falhas <- c(falhas, "saldo != admissões − desligamentos em algumas linhas.")
  }

  # soma das seções = total
  soma_sec <- w |> filter(nivel != "total") |>
    group_by(cod_ibge, data, medida) |> summarise(soma = sum(valor), .groups = "drop") |>
    inner_join(w |> filter(nivel == "total") |> select(cod_ibge, data, medida, total = valor),
               by = c("cod_ibge", "data", "medida"))
  if (any(abs(soma_sec$soma - soma_sec$total) > 1e-6)) {
    falhas <- c(falhas, "A soma das seções CNAE não bate com o total em algumas linhas.")
  }

  # ABC = soma dos 7 municípios; BR >= SP >= ABC
  abc_ok <- wide |> filter(cod_ibge %in% municipios_abc()$cod_ibge) |>
    group_by(data) |> summarise(adm = sum(admissoes), des = sum(desligamentos), .groups = "drop") |>
    inner_join(wide |> filter(cod_ibge == COD_ABC) |> select(data, adm_abc = admissoes, des_abc = desligamentos),
               by = "data")
  if (any(abs(abc_ok$adm - abc_ok$adm_abc) > 1e-6 | abs(abc_ok$des - abc_ok$des_abc) > 1e-6)) {
    falhas <- c(falhas, "ABC não é a soma dos 7 municípios.")
  }
  hier <- wide |> select(cod_ibge, data, admissoes) |>
    filter(cod_ibge %in% c(COD_ABC, COD_SP, COD_BR)) |>
    tidyr::pivot_wider(names_from = cod_ibge, values_from = admissoes)
  if (any(hier$BR < hier$SP | hier$SP < hier$ABC)) falhas <- c(falhas, "Hierarquia BR ≥ SP ≥ ABC violada.")

  # nenhum município/agregado pode ter zero admissões no mês (indica erro de código/recorte)
  zero <- wide |> filter(admissoes == 0)
  if (nrow(zero) > 0) {
    falhas <- c(falhas, sprintf("%d meses com zero admissões (ex.: %s em %s).", nrow(zero),
                                zero$cod_ibge[1], format(zero$data[1], "%Y-%m")))
  }

  # `fonte` coerente com a quebra de 2020
  fonte_errada <- x |> filter((data < as.Date("2020-01-01")) != (fonte == CAGED_FONTE_ANTIGO))
  if (nrow(fonte_errada) > 0) falhas <- c(falhas, "Coluna `fonte` inconsistente com a quebra de jan/2020.")

  # 5) Variações extremas (aviso, não falha)
  avisos <- c(avisos, avisar_variacoes_extremas(x_all, variaveis = "caged_saldo_total"))

  # 5b) Arquivos de ajustes ignorados por estarem corrompidos na origem (aviso permanente)
  ign <- ler_ignorados()
  if (nrow(ign) > 0) {
    prin <- ign$arquivo[grepl("^EST", ign$arquivo)]
    aju  <- setdiff(ign$arquivo, prin)
    # principal ilegível só é aceito se o mês estiver declarado como lacuna conhecida
    prin_data <- as.Date(sub("^EST(\\d{2})(\\d{4})$", "\\2-\\1-01", prin))
    prin_novo <- prin[!(prin_data %in% lac)]
    if (length(prin_novo) > 0) {
      falhas <- c(falhas, sprintf("Arquivo(s) PRINCIPAL(is) do Caged antigo ilegível(is) fora das lacunas conhecidas: %s. Resolver (ver README) ou declarar em checks/lacunas_conhecidas.csv.",
                                  paste(prin_novo, collapse = ", ")))
    }
    if (length(aju) > 0) {
      avisos <- c(avisos, sprintf("%d arquivo(s) de ajustes do Caged antigo ignorado(s) (corrompidos no FTP do MTE): %s. Os saldos dos meses afetados podem diferir um pouco do oficial.",
                                  length(aju), paste(aju, collapse = ", ")))
    }
  }

  # 6) Totais anuais do Brasil vs. números oficiais do MTE
  of <- checar_caged_oficial(x)
  falhas <- c(falhas, of$falhas); avisos <- c(avisos, of$avisos)

  list(falhas = falhas, avisos = avisos)
}
