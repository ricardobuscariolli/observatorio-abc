# ==============================================================================
# checks/checks_estban.R — sanidade da série do ESTBAN (data/estban.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")

#' @return list(falhas = <chr>, avisos = <chr>)
checar_estban <- function(caminho = "data/estban.parquet", hoje = Sys.Date(), max_defasagem = 5) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x_all <- arrow::read_parquet(caminho, mmap = FALSE)
  lac <- ler_lacunas_conhecidas("estban")

  falhas <- checar_formato_longo(x_all, datas_na_permitidas = lac)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()

  # Lacunas conhecidas: nesses meses TODAS as séries são NA (e só elas); aviso permanente.
  na_datas <- unique(x_all$data[is.na(x_all$valor)])
  if (!setequal(as.character(na_datas), as.character(lac[lac %in% x_all$data]))) {
    falhas <- c(falhas, sprintf("NA fora das lacunas conhecidas ou lacuna sem NA (NA em: %s).", paste(format(na_datas), collapse = ", ")))
  }
  if (length(na_datas) > 0) {
    avisos <- c(avisos, sprintf("Lacuna conhecida (NA, não interpolado): %s. Ver checks/lacunas_conhecidas.csv.", paste(format(na_datas, "%Y-%m"), collapse = ", ")))
  }
  x <- x_all |> filter(!is.na(valor))

  # 1) Entidades e variáveis esperadas
  esperadas <- c(municipios_abc()$cod_ibge, COD_ABC, COD_SP, COD_BR)
  if (!setequal(unique(x$cod_ibge), esperadas)) {
    falhas <- c(falhas, sprintf("Entidades inesperadas. Faltam: [%s]; sobram: [%s].",
                                paste(setdiff(esperadas, x$cod_ibge), collapse = ","),
                                paste(setdiff(x$cod_ibge, esperadas), collapse = ",")))
  }
  var_esp <- c("estban_credito", "estban_dep_vista", "estban_dep_poupanca", "estban_dep_prazo",
               "estban_depositos_total", "estban_agencias", "estban_agencias_esperadas")
  if (!setequal(unique(x$variavel), var_esp)) {
    falhas <- c(falhas, sprintf("Conjunto de variáveis inesperado: [%s].", paste(unique(x$variavel), collapse = ", ")))
  }

  # 2) Meses faltando, início em jan/2002 e defasagem
  falhas <- c(falhas,
              checar_lacunas_mensais(x_all, inicio_esperado = "2002-01-01"),
              checar_defasagem(x, max_meses = max_defasagem, hoje = hoje))

  # 3) Coerência interna
  w <- x |> select(cod_ibge, data, variavel, valor) |> tidyr::pivot_wider(names_from = variavel, values_from = valor)

  neg <- w |> filter(estban_credito < 0 | estban_dep_vista < 0 | estban_dep_poupanca < 0 | estban_dep_prazo < 0)
  if (nrow(neg) > 0) falhas <- c(falhas, sprintf("%d linhas com crédito/depósito negativo (ex.: %s em %s).", nrow(neg), neg$cod_ibge[1], format(neg$data[1], "%Y-%m")))

  if (any(abs(w$estban_depositos_total - (w$estban_dep_vista + w$estban_dep_poupanca + w$estban_dep_prazo)) > 1)) {
    falhas <- c(falhas, "estban_depositos_total != vista + poupança + prazo em algumas linhas.")
  }

  abc7 <- w |> filter(cod_ibge %in% municipios_abc()$cod_ibge) |>
    group_by(data) |> summarise(cr = sum(estban_credito), dp = sum(estban_depositos_total), .groups = "drop") |>
    inner_join(w |> filter(cod_ibge == COD_ABC) |> select(data, cr_abc = estban_credito, dp_abc = estban_depositos_total), by = "data")
  if (any(abs(abc7$cr - abc7$cr_abc) > 1 | abs(abc7$dp - abc7$dp_abc) > 1)) falhas <- c(falhas, "ABC não é a soma dos 7 municípios.")

  h <- w |> filter(cod_ibge %in% c(COD_ABC, COD_SP, COD_BR)) |> select(cod_ibge, data, estban_credito, estban_depositos_total)
  hc <- h |> select(cod_ibge, data, v = estban_credito) |> tidyr::pivot_wider(names_from = cod_ibge, values_from = v)
  hd <- h |> select(cod_ibge, data, v = estban_depositos_total) |> tidyr::pivot_wider(names_from = cod_ibge, values_from = v)
  if (any(hc$BR < hc$SP | hc$SP < hc$ABC) || any(hd$BR < hd$SP | hd$SP < hd$ABC)) falhas <- c(falhas, "Hierarquia BR ≥ SP ≥ ABC violada (crédito ou depósitos).")

  if (any(w$estban_agencias > w$estban_agencias_esperadas)) falhas <- c(falhas, "Agências processadas > esperadas em algumas linhas.")

  # Município do ABC sem nenhum crédito/depósito num mês = linha ausente na origem (sem agência?)
  zero <- w |> filter(cod_ibge %in% municipios_abc()$cod_ibge, estban_credito == 0 | estban_depositos_total == 0)
  if (nrow(zero) > 0) avisos <- c(avisos, sprintf("%d município-meses do ABC com crédito ou depósitos iguais a zero (ex.: %s em %s).", nrow(zero), zero$cod_ibge[1], format(zero$data[1], "%Y-%m")))

  # 4) Não-informação: agências que não reportaram (valores delas ficam de fora da soma)
  nr <- w |> filter(cod_ibge == COD_BR) |> mutate(taxa = 1 - estban_agencias / estban_agencias_esperadas) |> filter(taxa > 0.02)
  if (nrow(nr) > 0) {
    avisos <- c(avisos, sprintf("%d mês(es) com >2%% das agências do Brasil sem reportar (pior: %s, %.1f%%). Quedas nacionais nesses meses podem ser não-informação, não economia.",
                                nrow(nr), format(nr$data[which.max(nr$taxa)], "%Y-%m"), 100 * max(nr$taxa)))
  }

  # ... e o mesmo para o ABC: instituições do ABC sem reportar distorcem o nível local
  nr_abc <- w |> filter(cod_ibge == COD_ABC) |> mutate(taxa = 1 - estban_agencias / estban_agencias_esperadas) |> filter(taxa > 0.10)
  if (nrow(nr_abc) > 0) {
    avisos <- c(avisos, sprintf("ABC: %d mês(es) com >10%% das agências sem reportar (%s).", nrow(nr_abc),
                                paste(format(nr_abc$data, "%Y-%m"), collapse = ", ")))
  }

  # 5) Variações extremas (aviso)
  avisos <- c(avisos, avisar_variacoes_extremas(x_all,variaveis = c("estban_credito", "estban_depositos_total")))

  list(falhas = falhas, avisos = avisos)
}
