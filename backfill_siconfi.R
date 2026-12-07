# backfill_siconfi.R — coleta o Siconfi (RREO e RGF) em lotes retomáveis.
# Uso:  Rscript backfill_siconfi.R 2015 2018     (do ano inicial ao final, inclusive)
# Se for interrompido, rode de novo o mesmo comando: o que já está no cache é pulado.
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
a <- as.integer(commandArgs(trailingOnly = TRUE))
if (length(a) != 2 || anyNA(a) || a[1] > a[2]) stop("Uso: Rscript backfill_siconfi.R <ano_inicial> <ano_final>")
source("R/coleta_siconfi.R")
coletar_siconfi_cache(anos = a[1]:a[2])
cli::cli_alert_info("Cache: {length(list.files(SICONFI_CACHE, pattern = 'parquet$'))} arquivo(s) município-ano.")
