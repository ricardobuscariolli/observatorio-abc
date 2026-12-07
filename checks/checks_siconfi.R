# ==============================================================================
# checks/checks_siconfi.R — sanidade das contas públicas (data/siconfi.parquet)
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")
source("checks/checks_utils.R")
if (!exists("SICONFI_CACHE")) source("R/coleta_siconfi.R")

#' @param max_defasagem meses desde o último bimestre do RREO (início do período);
#' @param max_defasagem_mensal idem para a receita mensal (Anexo 03). É folgado porque quem entrega o
#'   RREO Simplificado publica esse anexo só por semestre;
#' @param max_defasagem_rgf idem para o RGF
#' @return list(falhas = <chr>, avisos = <chr>)
checar_siconfi <- function(caminho = "data/siconfi.parquet", hoje = Sys.Date(),
                           max_defasagem = 6, max_defasagem_mensal = 9, max_defasagem_rgf = 12) {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  x <- arrow::read_parquet(caminho, mmap = FALSE)
  falhas <- checar_formato_longo(x)
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = character()))
  avisos <- character()
  muni <- municipios_abc()
  nm <- function(z) as.integer(format(z, "%Y")) * 12L + as.integer(format(z, "%m"))
  x <- x |> filter(!grepl("_real$", variavel)) |> mutate(v = sub("^siconfi_", "", variavel), ano = as.integer(format(data, "%Y")))
  m <- x |> filter(cod_ibge != COD_ABC)

  # 1) Entidades e variáveis
  if (!setequal(unique(x$cod_ibge), c(muni$cod_ibge, COD_ABC))) falhas <- c(falhas, "Entidades diferentes de 7 municípios + ABC.")
  v_rgf <- c("pessoal_lrf_12m", "pessoal_lrf_pct_rcl", "rcl_pessoal_12m", "divida_consolidada", "divida_consolidada_liquida", "dcl_pct_rcl")
  v_esp <- c(names(SICONFI_MENSAL), SICONFI_BIM$variavel, paste0("despesa_funcao_", names(SICONFI_FUNCOES)), v_rgf)
  if (length(setdiff(v_esp, x$v)) > 0) falhas <- c(falhas, paste("Variáveis ausentes:", paste(setdiff(v_esp, x$v), collapse = ", ")))
  if (length(falhas) > 0) return(list(falhas = falhas, avisos = avisos))

  # 2) Continuidade e defasagem do RREO. Exceções (a origem nem sempre informa): viram aviso.
  opcionais <- c("transf_fundeb", "despesa_paga")
  series <- m |> filter(frequencia %in% c("mensal", "bimestral")) |>
    group_by(cod_ibge, v, frequencia) |>
    summarise(ini = min(data), fim = max(data), n = n(), .groups = "drop") |>
    mutate(passo = ifelse(frequencia == "mensal", 1L, 2L), esperado = (nm(fim) - nm(ini)) %/% passo + 1L,
           completa = n == esperado & ini == as.Date("2015-01-01"))
  todas <- tidyr::expand_grid(cod_ibge = muni$cod_ibge, v = setdiff(v_esp, v_rgf))
  ausentes <- anti_join(todas, series, by = c("cod_ibge", "v")) |> filter(!v %in% opcionais)
  if (nrow(ausentes) > 0) falhas <- c(falhas, sprintf("%d séries do RREO sem nenhum dado (ex.: %s / %s).", nrow(ausentes), ausentes$cod_ibge[1], ausentes$v[1]))
  ruins <- series |> filter(!completa, !v %in% opcionais)
  if (nrow(ruins) > 0) falhas <- c(falhas, sprintf("%d séries do RREO com períodos faltando (ex.: %s / %s: %d de %d).", nrow(ruins), ruins$cod_ibge[1], ruins$v[1], ruins$n[1], ruins$esperado[1]))
  opc <- series |> filter(!completa, v %in% opcionais)
  if (nrow(opc) > 0) avisos <- c(avisos, sprintf("Períodos não informados na origem: %s.", paste(unique(sprintf("%s (%s)", opc$v, opc$cod_ibge)), collapse = ", ")))

  fim <- m |> filter(v == "rcl") |> group_by(cod_ibge) |> summarise(fim = max(data))
  atraso <- nm(hoje) - nm(fim$fim)
  if (any(atraso > max_defasagem_mensal)) falhas <- c(falhas, sprintf("Receita mensal atrasada: %s.", paste(sprintf("%s até %s", fim$cod_ibge, format(fim$fim, "%Y-%m"))[atraso > max_defasagem_mensal], collapse = "; ")))
  fim_bim <- m |> filter(v == "receita_total") |> group_by(cod_ibge) |> summarise(fim = max(data))
  atraso_bim <- nm(hoje) - nm(fim_bim$fim)
  if (any(atraso_bim > max_defasagem)) falhas <- c(falhas, sprintf("RREO bimestral atrasado: %s.", paste(sprintf("%s até %s", fim_bim$cod_ibge, format(fim_bim$fim, "%Y-%m"))[atraso_bim > max_defasagem], collapse = "; ")))
  if (n_distinct(fim$fim) > 1) avisos <- c(avisos, sprintf("Receita mensal com fins diferentes; o ABC mensal para em %s (só soma quando os 7 informam): %s.", format(min(fim$fim), "%Y-%m"), paste(sprintf("%s até %s", fim$cod_ibge, format(fim$fim, "%Y-%m"))[fim$fim < max(fim$fim)], collapse = "; ")))
  fim_rgf <- m |> filter(v == "pessoal_lrf_12m") |> group_by(cod_ibge) |> summarise(fim = max(data))
  if (nrow(fim_rgf) < nrow(muni) || any(nm(hoje) - nm(fim_rgf$fim) > max_defasagem_rgf)) falhas <- c(falhas, "RGF ausente ou muito atrasado em algum município.")

  # 3) Valores essenciais positivos
  ess <- m |> filter(v %in% c("rcl", "receita_corrente_bruta", "iss", "iptu", "cota_icms", "cota_fpm"), valor <= 0)
  if (nrow(ess) > 0) falhas <- c(falhas, sprintf("%d valores essenciais <= 0 (ex.: %s %s %s).", nrow(ess), ess$cod_ibge[1], ess$v[1], format(ess$data[1], "%Y-%m")))
  anual <- m |> filter(frequencia == "bimestral") |> group_by(cod_ibge, v, ano) |> summarise(soma = sum(valor), n = n(), .groups = "drop") |> filter(n == 6)
  z <- anual |> filter(v %in% c("receita_total", "receita_corrente", "despesa_liquidada", "despesa_pessoal", "despesa_funcao_saude", "despesa_funcao_educacao"), soma <= 0)
  if (nrow(z) > 0) falhas <- c(falhas, sprintf("Totais anuais <= 0 (ex.: %s %s %d).", z$cod_ibge[1], z$v[1], z$ano[1]))

  # 4) Funções não podem somar mais que a despesa total (nem cobrir menos da metade)
  fu <- anual |> filter(grepl("^despesa_funcao_", v)) |> group_by(cod_ibge, ano) |> summarise(f = sum(soma), .groups = "drop") |>
    inner_join(anual |> filter(v == "despesa_liquidada") |> select(cod_ibge, ano, t = soma), by = c("cod_ibge", "ano")) |>
    filter(f > 1.001 * t | f < 0.5 * t)
  if (nrow(fu) > 0) falhas <- c(falhas, sprintf("Despesa por função incoerente com o total em %d casos (ex.: %s %d: %.0f%%).", nrow(fu), fu$cod_ibge[1], fu$ano[1], 100 * fu$f[1] / fu$t[1]))

  # 5) Soma dos 12 meses = total publicado no próprio relatório (cache)
  cache <- tryCatch(siconfi_ler_cache(), error = function(e) NULL)
  if (is.null(cache)) {
    avisos <- c(avisos, "Sem cache do Siconfi para comparar com os totais publicados.")
  } else {
    mapa <- bind_rows(lapply(names(SICONFI_MENSAL), function(v) data.frame(v = v, cod_conta = SICONFI_MENSAL[[v]])))
    tot <- as.data.frame(cache) |> filter(anexo == "RREO-Anexo 03", periodo == 6, grepl("^TOTAL", coluna)) |>
      inner_join(mapa, by = "cod_conta") |> select(cod_ibge, ano, v, total = valor)
    s <- m |> filter(frequencia == "mensal") |> group_by(cod_ibge, ano, v) |> summarise(soma = sum(valor), n = n(), .groups = "drop") |>
      filter(n == 12) |> inner_join(tot, by = c("cod_ibge", "ano", "v")) |> filter(abs(soma - total) > pmax(1, 1e-4 * abs(total)))
    if (nrow(s) > 0) falhas <- c(falhas, sprintf("Soma de 12 meses != total publicado em %d casos (ex.: %s %s %d).", nrow(s), s$cod_ibge[1], s$v[1], s$ano[1]))
  }

  # 6) Pessoal/RCL: faixa plausível e coerente com os valores em R$
  p <- m |> filter(v %in% c("pessoal_lrf_12m", "rcl_pessoal_12m", "pessoal_lrf_pct_rcl")) |>
    select(cod_ibge, data, v, valor) |> tidyr::pivot_wider(names_from = v, values_from = valor)
  fora <- p |> filter(pessoal_lrf_pct_rcl < 10 | pessoal_lrf_pct_rcl > 90)
  if (nrow(fora) > 0) falhas <- c(falhas, sprintf("Pessoal/RCL fora de 10%%-90%% (ex.: %s %s: %.1f%%).", fora$cod_ibge[1], format(fora$data[1], "%Y-%m"), fora$pessoal_lrf_pct_rcl[1]))
  inc <- p |> filter(abs(100 * pessoal_lrf_12m / rcl_pessoal_12m - pessoal_lrf_pct_rcl) > 0.5)
  if (nrow(inc) > 0) avisos <- c(avisos, sprintf("Em %d relatórios o percentual de pessoal publicado difere de DTP/RCL em mais de 0,5 p.p. (ex.: %s %s).", nrow(inc), inc$cod_ibge[1], format(inc$data[1], "%Y-%m")))

  # 7) ABC = soma dos 7
  soma <- m |> filter(frequencia %in% c("mensal", "bimestral")) |> group_by(data, v) |> summarise(s = sum(valor), n = n(), .groups = "drop") |> filter(n == 7)
  abc <- x |> filter(cod_ibge == COD_ABC) |> select(data, v, valor)
  cmp <- full_join(soma, abc, by = c("data", "v"))
  if (anyNA(cmp$s) || anyNA(cmp$valor) || any(abs(cmp$s - cmp$valor) > 1)) falhas <- c(falhas, "ABC != soma dos 7 (ou presente em períodos incompletos).")

  # 8) Avisos: fluxos negativos relevantes (acumulado que diminuiu = correção) e saltos anuais
  neg <- m |> filter(frequencia %in% c("mensal", "bimestral")) |> group_by(cod_ibge, v) |> mutate(tipico = mean(abs(valor))) |> ungroup() |>
    filter(valor < -0.5 * tipico) |> arrange(valor / tipico)
  if (nrow(neg) > 0) avisos <- c(avisos, sprintf("%d valores muito negativos (correções feitas pela prefeitura no acumulado). Maiores: %s.", nrow(neg),
    paste(utils::head(sprintf("%s %s %s", neg$cod_ibge, neg$v, format(neg$data, "%Y-%m")), 4), collapse = "; ")))
  sal <- anual |> filter(v %in% c("receita_total", "receita_corrente", "despesa_liquidada", "despesa_pessoal")) |>
    arrange(cod_ibge, v, ano) |> group_by(cod_ibge, v) |> mutate(r = soma / lag(soma)) |> ungroup() |> filter(r > 1.6 | r < 0.6)
  if (nrow(sal) > 0) avisos <- c(avisos, sprintf("Saltos anuais acima de 60%% ou quedas acima de 40%%: %s.", paste(sprintf("%s %s %d (x%.2f)", sal$cod_ibge, sal$v, sal$ano, sal$r), collapse = "; ")))

  list(falhas = falhas, avisos = avisos)
}
