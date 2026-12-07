# ==============================================================================
# checks/checks_comex.R — sanidade da série do Comex Stat (data/comex.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("COMEX_CACHE")) source("R/coleta_comex.R")

#' @return list(falhas = <chr>, avisos = <chr>)
checar_comex <- function(caminho = "data/comex.parquet", hoje = Sys.Date(), max_defasagem = 3) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()

  # 1) Entidades e variáveis
  esperadas <- c(municipios_abc()$cod_ibge, COD_ABC, COD_SP, COD_BR)
  if (!setequal(unique(x$cod_ibge), esperadas)) falhas <- c(falhas, "Entidades diferentes das esperadas (7 municípios, ABC, SP, BR).")
  fl <- c("exportacoes", "importacoes")
  var_esp <- c(as.vector(outer(fl, c("_fob_total", "_kg_total"), function(a, b) paste0("comex_", a, b))),
               "comex_saldo_fob_total",
               as.vector(outer(fl, COMEX_SECOES, function(a, s) paste0("comex_", a, "_fob_secao_", s))))
  if (!setequal(unique(x$variavel), var_esp)) falhas <- c(falhas, sprintf("Conjunto de variáveis inesperado (%d; esperadas %d).", n_distinct(x$variavel), length(var_esp)))

  # 2) Meses faltando, início e defasagem
  falhas <- c(falhas, checar_lacunas_mensais(x, inicio_esperado = "1997-01-01"),
              checar_defasagem(x, max_meses = max_defasagem, hoje = hoje))
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = avisos))

  # 3) Coerência interna
  if (any(x$valor[x$variavel != "comex_saldo_fob_total"] < 0)) falhas <- c(falhas, "Valores negativos em exportações/importações.")

  tot <- x |> filter(variavel %in% c("comex_exportacoes_fob_total", "comex_importacoes_fob_total", "comex_saldo_fob_total")) |>
    select(cod_ibge, data, variavel, valor) |> tidyr::pivot_wider(names_from = variavel, values_from = valor)
  if (any(abs(tot$comex_saldo_fob_total - (tot$comex_exportacoes_fob_total - tot$comex_importacoes_fob_total)) > 1)) {
    falhas <- c(falhas, "saldo != exportações − importações.")
  }

  # Zero no total de BR, SP ou ABC é erro de coleta (foi assim que os dezembros sumiriam: ver README)
  z <- tot |> filter(cod_ibge %in% c(COD_BR, COD_SP, COD_ABC), comex_exportacoes_fob_total == 0 | comex_importacoes_fob_total == 0)
  if (nrow(z) > 0) falhas <- c(falhas, sprintf("%d meses com comércio zero em BR/SP/ABC (ex.: %s em %s).", nrow(z), z$cod_ibge[1], format(z$data[1], "%Y-%m")))

  # soma das seções = total
  s <- x |> filter(grepl("_fob_secao_", variavel)) |>
    mutate(fluxo = sub("^comex_([a-z]+)_fob_secao_.*", "\\1", variavel)) |>
    group_by(cod_ibge, data, fluxo) |> summarise(soma = sum(valor), .groups = "drop") |>
    inner_join(x |> filter(grepl("^comex_[a-z]+_fob_total$", variavel), variavel != "comex_saldo_fob_total") |>
                 mutate(fluxo = sub("^comex_([a-z]+)_fob_total", "\\1", variavel)) |> select(cod_ibge, data, fluxo, total = valor),
               by = c("cod_ibge", "data", "fluxo"))
  if (any(abs(s$soma - s$total) > 1)) falhas <- c(falhas, sprintf("Soma das seções != total em %d casos.", sum(abs(s$soma - s$total) > 1)))

  # ABC = soma dos 7; BR >= SP >= ABC
  for (v in c("comex_exportacoes_fob_total", "comex_importacoes_fob_total")) {
    y <- x[x$variavel == v, c("cod_ibge", "data", "valor")] |> tidyr::pivot_wider(names_from = cod_ibge, values_from = valor)
    soma7 <- rowSums(y[, municipios_abc()$cod_ibge])
    if (any(abs(soma7 - y$ABC) > 1)) falhas <- c(falhas, sprintf("%s: ABC != soma dos 7.", v))
    if (any(y$BR < y$SP - 1 | y$SP < y$ABC - 1)) falhas <- c(falhas, sprintf("%s: hierarquia BR ≥ SP ≥ ABC violada.", v))
  }

  # 4) Total municipal do Brasil × total nacional do MDIC (/general), guardado no cache
  ref <- tryCatch(comex_ler_cache()[tipo == "geral", .(data = ym, fluxo, geral = fob)], error = function(e) NULL)
  if (is.null(ref)) {
    avisos <- c(avisos, "Sem cache do Comex Stat para comparar com o total nacional.")
  } else {
    br <- x |> filter(cod_ibge == COD_BR, variavel %in% c("comex_exportacoes_fob_total", "comex_importacoes_fob_total")) |>
      transmute(data, fluxo = sub("^comex_([a-z]+)_fob_total", "\\1", variavel), valor)
    m <- inner_join(br, as.data.frame(ref), by = c("data", "fluxo")) |> filter(abs(valor - geral) > 0.005 * geral)
    if (nrow(m) > 0) falhas <- c(falhas, sprintf("Total BR difere do total nacional do MDIC em mais de 0,5%% em %d casos (ex.: %s %s).", nrow(m), m$fluxo[1], format(m$data[1], "%Y-%m")))
    if (nrow(br) != nrow(inner_join(br, as.data.frame(ref), by = c("data", "fluxo")))) falhas <- c(falhas, "Há meses do Brasil sem total nacional de referência.")
  }

  # 5) Variações extremas (aviso) só nos agregados: municípios pequenos são muito voláteis
  avisos <- c(avisos, avisar_variacoes_extremas(x[x$cod_ibge %in% c(COD_ABC, COD_SP, COD_BR), ],
                                                variaveis = c("comex_exportacoes_fob_total", "comex_importacoes_fob_total")))
  list(falhas = falhas, avisos = avisos)
}
