# ==============================================================================
# run_all.R — roda toda a coleta, na ordem, e depois as checagens de sanidade.
#
# Uso (a partir da raiz do repositório):
#   Rscript run_all.R                    # rotina normal (é o que o GitHub Actions roda)
#   Rscript run_all.R --legado           # + backfill do Caged antigo 2007–2019 (pesado, 1x)
#   Rscript run_all.R --so-checar        # não coleta; só roda as checagens
#   Rscript run_all.R --sem-legado       # aceita série começando em 2020 (só para testes)
#
# Se qualquer coleta ou checagem FALHAR, o script termina com status 1 — o que faz
# o workflow do GitHub falhar e o GitHub enviar e-mail. Avisos não derrubam nada.
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

if (!file.exists("run_all.R")) stop("Rode este script a partir da raiz do repositório (pasta com run_all.R).")

args <- commandArgs(trailingOnly = TRUE)
legado      <- "--legado" %in% args
so_checar   <- "--so-checar" %in% args
sem_legado  <- "--sem-legado" %in% args

source("R/utils.R")
source("R/coleta_caged.R")
source("checks/checks_caged.R")
source("R/coleta_ipca.R")
source("checks/checks_ipca.R")
source("R/coleta_estban.R")
source("checks/checks_estban.R")
source("R/coleta_comex.R")
source("checks/checks_comex.R")
source("R/coleta_siconfi.R")
source("checks/checks_siconfi.R")
source("R/coleta_pib.R")
source("checks/checks_pib.R")
source("R/coleta_iegm.R")
source("checks/checks_iegm.R")
source("R/coleta_idhm.R")
source("checks/checks_idhm.R")
source("checks/checks_malha.R")   # a malha é carga única manual (R/malha_municipal.R); aqui só se confere o arquivo
# Próximas fontes entram aqui: source("R/coleta_senatran.R"); source("checks/checks_senatran.R"); ...

# Cada fonte = nome + função de coleta + função de checagem.
fontes <- list(
  caged = list(
    coletar = function() coletar_caged(legado = legado),
    checar  = function() checar_caged(exigir_legado = !sem_legado)
  ),
  # O IPCA vem antes do ESTBAN: a versão deflacionada do ESTBAN depende de data/ipca.parquet.
  ipca = list(
    coletar = function() coletar_ipca(),
    checar  = function() checar_ipca()
  ),
  estban = list(
    coletar = function() coletar_estban_tudo(),
    checar  = function() checar_estban()
  ),
  comex = list(
    coletar = function() coletar_comex(),
    checar  = function() checar_comex()
  ),
  # Siconfi e PIB usam o IPCA (deflação), então ficam depois dele.
  siconfi = list(
    coletar = function() coletar_siconfi(),
    checar  = function() checar_siconfi()
  ),
  pib = list(
    coletar = function() coletar_pib(),
    checar  = function() checar_pib()
  ),
  iegm = list(
    coletar = function() coletar_iegm(),
    checar  = function() checar_iegm()
  ),
  idhm = list(
    coletar = function() coletar_idhm(),
    checar  = function() checar_idhm()
  ),
  # Malha: carga única manual. Aqui não coleta nada, só confere que o arquivo versionado está íntegro.
  malha = list(
    coletar = function() cli::cli_alert_info("Malha municipal: carga única manual (R/malha_municipal.R); nada a coletar."),
    checar  = function() checar_malha()
  )
)

no_github <- identical(Sys.getenv("GITHUB_ACTIONS"), "true")
todas_falhas <- character()
todos_avisos <- character()

for (nome in names(fontes)) {
  cli::cli_h1(nome)
  f <- fontes[[nome]]

  if (!so_checar) {
    res <- tryCatch({ f$coletar(); NULL }, error = function(e) conditionMessage(e))
    if (!is.null(res)) todas_falhas <- c(todas_falhas, sprintf("[%s] coleta: %s", nome, res))
  }

  chk <- tryCatch(f$checar(), error = function(e) list(falhas = paste("erro ao checar:", conditionMessage(e)), avisos = character()))
  if (length(chk$falhas) > 0) todas_falhas <- c(todas_falhas, sprintf("[%s] checagem: %s", nome, chk$falhas))
  if (length(chk$avisos) > 0) todos_avisos <- c(todos_avisos, sprintf("[%s] %s", nome, chk$avisos))
}

cli::cli_h1("Resumo")
for (a in todos_avisos) {
  cli::cli_alert_warning(a)
  if (no_github) cat("::warning::", a, "\n", sep = "")
}
if (length(todas_falhas) > 0) {
  for (m in todas_falhas) {
    cli::cli_alert_danger(m)
    if (no_github) cat("::error::", m, "\n", sep = "")
  }
  quit(status = 1)
}
cli::cli_alert_success("Tudo certo: coleta e checagens passaram ({length(todos_avisos)} aviso(s)).")
