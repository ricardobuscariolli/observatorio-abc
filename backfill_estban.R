# backfill_estban.R — coleta o ESTBAN em lotes retomáveis (cache gravado a cada mês).
# Uso:  Rscript backfill_estban.R 2002 2008     (do ano inicial ao final, inclusive)
# Se for interrompido, rode de novo o mesmo comando: meses já no cache são pulados.
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
a <- as.integer(commandArgs(trailingOnly = TRUE))
if (length(a) != 2 || anyNA(a) || a[1] > a[2]) stop("Uso: Rscript backfill_estban.R <ano_inicial> <ano_final>")
source("R/coleta_estban.R")
coletar_estban(anos = a[1]:a[2], recarregar_ultimos = 0)
cache <- estban_ler_cache()
cli::cli_alert_info("Cache: {length(unique(cache$ref))} meses ({format(min(cache$ref))} a {format(max(cache$ref))})")
