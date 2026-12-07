# ==============================================================================
# checks/checks_ipca.R — sanidade da série do IPCA (data/ipca.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")

#' @param tol_pp tolerância (pontos percentuais) do IPCA acumulado anual vs. referência do IBGE.
#' @return list(falhas = <chr>, avisos = <chr>)
checar_ipca <- function(caminho = "data/ipca.parquet", hoje = Sys.Date(), max_defasagem = 3,
                        ref_csv = "checks/referencia_ipca_anual.csv", tol_pp = 0.05) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()

  if (!setequal(unique(x$variavel), c("ipca_var_mensal", "ipca_indice"))) {
    falhas <- c(falhas, "Variáveis do IPCA inesperadas.")
  }
  falhas <- c(falhas, checar_lacunas_mensais(x, inicio_esperado = "2002-01-01"),
              checar_defasagem(x, max_meses = max_defasagem, hoje = hoje))

  v <- x |> filter(variavel == "ipca_var_mensal") |> arrange(data)
  i <- x |> filter(variavel == "ipca_indice") |> arrange(data)
  if (any(i$valor <= 0) || any((diff(i$valor) < 0) != (v$valor[-1] < 0))) falhas <- c(falhas, "Número-índice do IPCA não positivo ou incoerente com a variação mensal.")
  if (any(v$valor < -1.5 | v$valor > 6)) {
    ruim <- v[v$valor < -1.5 | v$valor > 6, ]
    falhas <- c(falhas, sprintf("IPCA mensal fora de [-1,5%%; 6%%] (ex.: %s = %.2f%%).", format(ruim$data[1], "%Y-%m"), ruim$valor[1]))
  }

  # IPCA acumulado de cada ano completo vs. referência (IBGE)
  if (file.exists(ref_csv)) {
    ref <- utils::read.csv(ref_csv)
    ac <- v |> mutate(ano = as.integer(format(data, "%Y"))) |> group_by(ano) |>
      summarise(n = n(), calc = (prod(1 + valor / 100) - 1) * 100, .groups = "drop") |>
      filter(n == 12) |> inner_join(ref, by = "ano") |> filter(abs(calc - ipca_acumulado_pct) > tol_pp)
    if (nrow(ac) > 0) {
      falhas <- c(falhas, sprintf("IPCA acumulado diverge do IBGE em %s.",
                                  paste(sprintf("%d (%.2f%% vs %.2f%%)", ac$ano, ac$calc, ac$ipca_acumulado_pct), collapse = "; ")))
    }
  }
  list(falhas = falhas, avisos = avisos)
}
