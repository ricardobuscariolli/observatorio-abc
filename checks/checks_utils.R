# ==============================================================================
# checks/checks_utils.R — checagens genéricas para qualquer tabela no formato
# longo padrão. Cada função devolve um vetor de mensagens (vazio = tudo certo).
#   * "falhas" derrubam o workflow (e o GitHub manda e-mail);
#   * "avisos" só aparecem no log (e como anotação amarela no GitHub Actions).
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

suppressPackageStartupMessages(library(dplyr))
if (!exists("COLUNAS_PADRAO")) source("R/utils.R")

#' Colunas, tipos, NAs, duplicatas, datas coerentes com a frequência.
#' @param datas_na_permitidas Date: meses de lacuna conhecida, onde `valor` pode ser NA.
checar_formato_longo <- function(x, datas_na_permitidas = as.Date(character())) {
  falhas <- character()
  if (!identical(names(x), COLUNAS_PADRAO)) {
    return(paste0("Colunas diferentes do padrão. Esperado: ",
                  paste(COLUNAS_PADRAO, collapse = ", "), ". Encontrado: ",
                  paste(names(x), collapse = ", ")))
  }
  if (nrow(x) == 0) return("Tabela vazia.")
  if (!inherits(x$data, "Date")) falhas <- c(falhas, "`data` não é Date.")
  if (!is.numeric(x$valor)) falhas <- c(falhas, "`valor` não é numérico.")

  for (col in setdiff(COLUNAS_PADRAO, "valor")) {
    n_na <- sum(is.na(x[[col]]))
    if (n_na > 0) falhas <- c(falhas, sprintf("Coluna `%s` tem %d NA.", col, n_na))
  }
  n_na_valor <- sum(is.na(x$valor) & !(x$data %in% datas_na_permitidas)); n_inf <- sum(is.infinite(x$valor))
  if (n_na_valor > 0) falhas <- c(falhas, sprintf("`valor` tem %d NA.", n_na_valor))
  if (n_inf > 0)      falhas <- c(falhas, sprintf("`valor` tem %d valores infinitos.", n_inf))

  n_dup <- sum(duplicated(x[c("cod_ibge", "data", "variavel")]))
  if (n_dup > 0) falhas <- c(falhas, sprintf("%d linhas duplicadas em (cod_ibge, data, variavel).", n_dup))

  freq_ok <- c("mensal", "bimestral", "trimestral", "quadrimestral", "semestral", "anual", "decenal")
  if (!all(x$frequencia %in% freq_ok)) {
    falhas <- c(falhas, paste0("`frequencia` fora de {", paste(freq_ok, collapse = ", "), "}."))
  }
  m <- x[x$frequencia == "mensal", ]
  if (nrow(m) > 0 && any(format(m$data, "%d") != "01")) {
    falhas <- c(falhas, "Há datas mensais que não são o 1º dia do mês.")
  }
  falhas
}

#' Meses faltando: toda combinação (cod_ibge, variavel) mensal precisa ter uma
#' sequência contínua, e todas as combinações precisam cobrir o mesmo intervalo.
#' @param inicio_esperado Date opcional: o primeiro mês da série tem de ser este.
checar_lacunas_mensais <- function(x, inicio_esperado = NULL) {
  falhas <- character()
  m <- x[x$frequencia == "mensal", ]
  if (nrow(m) == 0) return(falhas)
  meses <- function(d) as.integer(format(d, "%Y")) * 12L + as.integer(format(d, "%m"))
  por_serie <- m |>
    group_by(cod_ibge, variavel) |>
    summarise(inicio = min(data), fim = max(data), n = n(),
              esperado = meses(max(data)) - meses(min(data)) + 1L, .groups = "drop")
  com_lacuna <- por_serie |> filter(n != esperado)
  if (nrow(com_lacuna) > 0) {
    falhas <- c(falhas, sprintf("%d séries com meses faltando (ex.: %s / %s: %d de %d meses).",
                                nrow(com_lacuna), com_lacuna$cod_ibge[1], com_lacuna$variavel[1],
                                com_lacuna$n[1], com_lacuna$esperado[1]))
  }
  if (n_distinct(por_serie$inicio) > 1 || n_distinct(por_serie$fim) > 1) {
    falhas <- c(falhas, "Séries com início ou fim diferentes entre municípios/variáveis.")
  }
  if (!is.null(inicio_esperado) && min(por_serie$inicio) != as.Date(inicio_esperado)) {
    falhas <- c(falhas, sprintf("Série começa em %s; esperado %s.", min(por_serie$inicio), inicio_esperado))
  }
  falhas
}

#' Defasagem máxima aceitável do último período mensal (em meses).
checar_defasagem <- function(x, max_meses, hoje = Sys.Date()) {
  m <- x[x$frequencia == "mensal", ]
  if (nrow(m) == 0) return(character())
  meses <- function(d) as.integer(format(d, "%Y")) * 12L + as.integer(format(d, "%m"))
  atraso <- meses(hoje) - meses(max(m$data))
  if (atraso > max_meses) {
    return(sprintf("Último mês disponível é %s (%d meses atrás; limite %d). A coleta pode ter parado.",
                   format(max(m$data), "%Y-%m"), atraso, max_meses))
  }
  character()
}

#' Variações extremas: |Δ| > `limite` desvios-padrão da própria série de
#' primeiras diferenças. As séries são separadas por `fonte`, para que a quebra
#' metodológica (ex.: Caged 2019→2020) não seja confundida com um salto.
avisar_variacoes_extremas <- function(x, variaveis, limite = 5, max_exibir = 8) {
  d <- x |>
    filter(variavel %in% variaveis) |>
    arrange(cod_ibge, variavel, fonte, data) |>
    group_by(cod_ibge, variavel, fonte) |>
    mutate(delta = valor - lag(valor),
           z = (delta - mean(delta, na.rm = TRUE)) / sd(delta, na.rm = TRUE)) |>
    ungroup() |>
    filter(!is.na(z), abs(z) > limite) |>
    arrange(desc(abs(z)))
  if (nrow(d) == 0) return(character())
  ex <- utils::head(d, max_exibir)
  c(sprintf("%d variações extremas (|z|>%g). Maiores: %s", nrow(d), limite,
            paste(sprintf("%s %s %s (z=%.1f)", ex$cod_ibge, ex$variavel,
                          format(ex$data, "%Y-%m"), ex$z), collapse = "; ")))
}
