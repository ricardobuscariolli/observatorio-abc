# backfill_comex.R — coleta o Comex Stat em lotes retomáveis (um arquivo de cache por ano).
# Uso:  Rscript backfill_comex.R 1997 2006     (do ano inicial ao final, inclusive)
# Se for interrompido, rode de novo o mesmo comando: anos completos são pulados; o que ficou
# pela metade é descartado e refeito.
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
a <- as.integer(commandArgs(trailingOnly = TRUE))
if (length(a) != 2 || anyNA(a) || a[1] > a[2]) stop("Uso: Rscript backfill_comex.R <ano_inicial> <ano_final>")
source("R/coleta_comex.R")
coletar_comex_anos(anos = a[1]:a[2], refazer_recentes = 0L)
n <- length(list.files(COMEX_CACHE, pattern = "^ano_\\d{4}\\.parquet$"))
cli::cli_alert_info("Cache: {n} ano(s) completos.")
