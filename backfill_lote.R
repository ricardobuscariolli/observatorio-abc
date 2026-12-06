# backfill_lote.R — coleta o Novo Caged em LOTES curtos (retomável).
# Uso:  Rscript backfill_lote.R [N]     # processa os próximos N meses pendentes (padrão 4)
# Meses já registrados são pulados; repita o comando até aparecer "0 mês(es)".
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
n <- as.integer(commandArgs(trailingOnly = TRUE)[1])
if (is.na(n)) n <- 4L
source("R/coleta_caged.R")
# recarregar_ultimos = 0: no backfill só importa o que falta
coletar_caged_novo(recarregar_ultimos = 0, max_meses = n)
