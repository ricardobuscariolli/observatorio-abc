# ==============================================================================
# checks/checks_pib.R — sanidade do PIB municipal e população (data/pib.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("PIB_SAIDA")) source("R/coleta_pib.R")

#' @param max_atraso anos entre hoje e o último PIB publicado. Está em 4 porque o IBGE adiou o PIB
#'   municipal de 2024 para 2027 (Nota técnica 01/2026). Depois dessa divulgação, pode voltar a 3.
#' @return list(falhas = <chr>, avisos = <chr>)
checar_pib <- function(caminho = "data/pib.parquet", hoje = Sys.Date(), max_atraso = 4) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()
  muni <- municipios_abc()
  ent <- c(muni$cod_ibge, COD_ABC, COD_SP, COD_BR)
  x <- x |> mutate(ano = as.integer(format(data, "%Y")))

  # 1) Cobertura: todas as entidades x anos 2002..último, para as variáveis do PIB
  v_pib <- c(unname(PIB_VARS), "pib_per_capita", "pib_populacao_implicita")
  if (!setequal(unique(x$cod_ibge), ent)) falhas <- c(falhas, "Entidades diferentes das esperadas (7 municípios, ABC, SP, BR).")
  ult <- max(x$ano[x$variavel == "pib_total"])
  # setores e impostos: podem terminar antes do PIB (2022-2023 saíram sem abertura), mas não antes de 2021
  v_total <- c("pib_total", "pib_per_capita", "pib_populacao_implicita")
  v_setor <- setdiff(v_pib, v_total)
  ult_setor <- suppressWarnings(max(x$ano[x$variavel == "pib_va_total"]))
  if (ult_setor < 2021) falhas <- c(falhas, sprintf("Valor adicionado por setor termina em %s (esperado ao menos 2021).", ult_setor))
  if (ult_setor < ult) avisos <- c(avisos, sprintf("Valor adicionado por setor e impostos só até %d; PIB até %d (o IBGE não publicou a abertura).", ult_setor, ult))
  esperado <- bind_rows(tidyr::expand_grid(cod_ibge = ent, variavel = v_total, ano = 2002:ult),
                        tidyr::expand_grid(cod_ibge = ent, variavel = v_setor, ano = 2002:max(ult_setor, 2002)))
  falta <- anti_join(esperado, x, by = c("cod_ibge", "variavel", "ano"))
  if (nrow(falta) > 0) falhas <- c(falhas, sprintf("%d combinações do PIB faltando (ex.: %s %s %d).", nrow(falta), falta$cod_ibge[1], falta$variavel[1], falta$ano[1]))
  if (as.integer(format(hoje, "%Y")) - ult > max_atraso) falhas <- c(falhas, sprintf("Último PIB é de %d: a coleta pode ter parado.", ult))
  ult_pop <- max(x$ano[x$variavel == "pop_estimada"])
  if (as.integer(format(hoje, "%Y")) - ult_pop > 2) falhas <- c(falhas, sprintf("Última estimativa de população é de %d.", ult_pop))
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = avisos))

  # 2) Identidades contábeis (valores publicados em mil reais: tolerância de arredondamento)
  w <- x |> filter(variavel %in% unname(PIB_VARS)) |> select(cod_ibge, ano, variavel, valor) |>
    tidyr::pivot_wider(names_from = variavel, values_from = valor)
  tol <- function(total) pmax(5000, 1e-6 * total)
  r1 <- w |> filter(abs(pib_va_agropecuaria + pib_va_industria + pib_va_servicos + pib_va_admpublica - pib_va_total) > tol(pib_va_total))
  if (nrow(r1) > 0) falhas <- c(falhas, sprintf("Soma dos setores != VA total em %d casos (ex.: %s %d).", nrow(r1), r1$cod_ibge[1], r1$ano[1]))
  r2 <- w |> filter(abs(pib_va_total + pib_impostos - pib_total) > tol(pib_total))
  if (nrow(r2) > 0) falhas <- c(falhas, sprintf("VA + impostos != PIB em %d casos (ex.: %s %d).", nrow(r2), r2$cod_ibge[1], r2$ano[1]))
  if (any(w$pib_total <= 0) || any(w$pib_va_industria < 0, na.rm = TRUE))falhas <- c(falhas, "PIB não positivo ou VA industrial negativo.")

  # 3) ABC = soma dos 7
  s <- x |> filter(cod_ibge %in% muni$cod_ibge, variavel %in% c(unname(PIB_VARS), "pib_populacao_implicita", "pop_estimada", "pop_censo")) |>
    group_by(ano, variavel) |> summarise(s = sum(valor), .groups = "drop")
  m <- inner_join(s, x |> filter(cod_ibge == COD_ABC) |> select(ano, variavel, valor), by = c("ano", "variavel"))
  if (nrow(m) != nrow(s) || any(abs(m$s - m$valor) > 1)) falhas <- c(falhas, "ABC != soma dos 7.")

  # 4) SIDRA x base TXT (origens independentes): PIB igual
  base <- tryCatch(pib_ler_base(), error = function(e) NULL)
  if (is.null(base)) {
    avisos <- c(avisos, "Sem o resumo da base TXT para comparar com o SIDRA.")
  } else {
    cmp <- inner_join(x |> filter(variavel == "pib_total", cod_ibge != COD_ABC) |> select(cod_ibge, ano, valor),
                      as.data.frame(base)[, c("cod_ibge", "ano", "pib")], by = c("cod_ibge", "ano"))
    dif <- cmp |> filter(abs(valor - pib * 1000) > 1e-4 * valor)
    if (nrow(cmp) < 9 * (ult - 2001)) falhas <- c(falhas, "Base TXT e SIDRA cobrem anos diferentes (edição nova só em um deles?).")
    if (nrow(dif) > 0) falhas <- c(falhas, sprintf("PIB do SIDRA difere da base TXT em %d casos (ex.: %s %d).", nrow(dif), dif$cod_ibge[1], dif$ano[1]))
  }

  # 5) População: implícita x estimada/censo (faixa larga: o IBGE revisa as séries depois dos censos)
  p <- inner_join(x |> filter(variavel == "pib_populacao_implicita") |> select(cod_ibge, ano, impl = valor),
                  x |> filter(variavel %in% c("pop_estimada", "pop_censo")) |> select(cod_ibge, ano, variavel, valor),
                  by = c("cod_ibge", "ano")) |> mutate(dif = impl / valor - 1)
  if (any(abs(p$dif) > 0.25)) falhas <- c(falhas, "População implícita no per capita difere em mais de 25% da publicada.")
  g <- p |> filter(abs(dif) > 0.02, cod_ibge %in% c(muni$cod_ibge, COD_ABC))
  if (nrow(g) > 0) avisos <- c(avisos, sprintf("População usada no per capita difere em mais de 2%% da estimada/censo em %d casos (anos %s).", nrow(g), paste(range(g$ano), collapse = "-")))

  # 6) Saltos anuais grandes no PIB (aviso)
  j <- w |> arrange(cod_ibge, ano) |> group_by(cod_ibge) |> mutate(r = pib_total / lag(pib_total)) |> ungroup() |> filter(r > 1.3 | r < 0.8)
  if (nrow(j) > 0) avisos <- c(avisos, sprintf("PIB nominal variou mais de +30%%/-20%% em um ano em %d casos: %s.", nrow(j),
    paste(utils::head(sprintf("%s %d (x%.2f)", j$cod_ibge, j$ano, j$r), 6), collapse = "; ")))

  list(falhas = falhas, avisos = avisos)
}
