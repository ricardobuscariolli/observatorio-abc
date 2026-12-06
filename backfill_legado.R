# backfill_legado.R — coleta o Caged ANTIGO (2007–2019), UM ANO por vez (retomável).
# Uso:  Rscript backfill_legado.R 2014
# Arquivos já registrados (ou na lista de ignorados) são pulados: se o comando for
# interrompido, rode de novo com o mesmo ano e ele continua de onde parou.
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
ano <- as.integer(commandArgs(trailingOnly = TRUE)[1])
if (is.na(ano) || !ano %in% 2007:2019) stop("Informe um ano entre 2007 e 2019: Rscript backfill_legado.R 2014")
source("R/coleta_caged.R")
coletar_caged_antigo(anos = ano)

# Situação do ano
reg <- ler_registro(); ign <- ler_ignorados()
f <- reg$arquivo[reg$sistema == "antigo" & substr(reg$ym, 1, 4) == ano]
est <- sum(grepl("^EST", f)); aju <- sum(grepl("^AJU", f))
n_aju <- if (ano <= 2009) 1 else 12
cli::cli_alert_info("{ano}: principais {est}/12, ajustes {aju}/{n_aju}; ignorados no ano: {sum(grepl(ano, ign$arquivo))}")
# Total geral
g <- reg$arquivo[reg$sistema == "antigo"]
cli::cli_alert_info("Legado total: principais {sum(grepl('^EST', g))}/156 (+ ignorados {sum(grepl('^EST', ign$arquivo))}); ajustes {sum(grepl('^AJU', g))}/123 (+ ignorados {sum(grepl('^AJU', ign$arquivo))})")
