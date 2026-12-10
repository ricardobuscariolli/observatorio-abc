# Observatório de Economia do ABC — briefing do repositório

Este arquivo é lido automaticamente pelo Claude Code ao iniciar nesta pasta. É uma cópia do briefing `00_briefing.md` do projeto "UFABC · Dados abertos e extensão" no claude.ai. Decisões novas que valham para todas as frentes devem ser registradas na seção "Registro de decisões" (no fim) — aqui e no projeto do claude.ai.

## 1. Contexto

- **Responsável:** Ricardo, professor de economia da UFABC (econometria de séries de tempo; finanças empíricas). Trabalha em **R** e **Stata**. **Não usa Python** — todo código deve ser em R (Stata só para estimações pontuais, se ele preferir).
- **Sistema:** Windows. Pasta do repositório: `C:\projetos\observatorio-abc`.
- **Git/GitHub:** iniciante. Conta GitHub: `ricardobuscariolli`. Explicar comandos git passo a passo quando necessário.
- **Parceiro institucional:** Consórcio Intermunicipal Grande ABC (gostou da ideia em nov/2026). Possível fonte de dados não públicos.
- **Restrição principal:** pouco tempo. Tudo deve ser automático, de baixa manutenção e de custo zero de infraestrutura.
- **Crédito:** Ricardo faz questão de dar crédito ao Claude no código e na documentação quando o código for escrito por ele.
- **Projeto irmão:** site de dashboards de finanças do Brasil (marca pessoal). Mesma stack técnica, mas **repositórios separados** (o observatório é institucional, UFABC + Consórcio).

## 2. Objetivos (frentes de trabalho)

1. **Pipeline de dados** automatizado (coleta, limpeza, checagem, armazenamento).
2. **Dashboard** público e completo da economia do ABC.
3. **Teste de antecipação:** o ABC antecipa o ciclo nacional? (com controle de composição setorial).
4. **Nowcast do PIB municipal** (desagregação temporal + validação contra IBGE), com método escolhido a partir da literatura e das práticas brasileiras.
5. **Painel fiscal e de contas públicas** dos 7 municípios.
6. **Proposta institucional** ao Consórcio (pedido de dados, governança, bolsistas, cronograma).

## 3. Escopo geográfico

Os 7 municípios do Consórcio (códigos IBGE de 7 dígitos — conferir na primeira coleta):

| Município | Cód. IBGE |
|---|---|
| Santo André | 3547809 |
| São Bernardo do Campo | 3548708 |
| São Caetano do Sul | 3548807 |
| Diadema | 3513801 |
| Mauá | 3529401 |
| Ribeirão Pires | 3543303 |
| Rio Grande da Serra | 3544103 |

Agregados de comparação: **ABC (soma dos 7)**, Estado de SP, RMSP sem a capital, Brasil. Para o teste de antecipação: grupo de controle de municípios/regiões com mix setorial industrial parecido (a definir na frente 3).

## 4. Arquitetura técnica (padrão)

- **Stack:** R (tidyverse, `arrow` para parquet, `renv` para versões de pacotes), Quarto para o site, GitHub Actions para rodar a coleta em agenda, GitHub Pages para hospedar. Site **estático** (sem servidor Shiny) para não ter custo nem manutenção; interatividade via `plotly`/`echarts4r`/`reactable` dentro do Quarto.
- **Estrutura do repositório:**

```
observatorio-abc/
  R/              # uma função/script por fonte: coleta_caged.R, coleta_estban.R ...
  checks/         # testes de sanidade dos dados
  data/           # dados limpos em parquet (versionados se pequenos)
  data-raw/       # cache de downloads brutos (fora do git)
  analysis/       # teste de antecipação, nowcast (scripts e relatórios)
  site/           # projeto Quarto do dashboard
  .github/workflows/
  run_all.R       # roda toda a coleta em ordem
  README.md       # documentação para o próximo bolsista
  CLAUDE.md       # este briefing
```

- **Formato padrão dos dados (formato longo):** `cod_ibge`, `municipio`, `data` (Date; 1º dia do período), `frequencia` (mensal/trimestral/anual), `variavel`, `valor`, `unidade`, `fonte`, `data_coleta`. Agregado ABC com `cod_ibge = "ABC"`.
- **Checagens obrigatórias antes de publicar:** número esperado de municípios e períodos; ausência de meses faltando; variação extrema (ex.: |var| > 5 desvios-padrão) gera aviso; colunas esperadas presentes. Falha → o workflow falha → GitHub manda e-mail.
- **Documentação:** cada fonte tem um bloco no README dizendo: onde baixa, como, defasagem, quebras conhecidas, o que fazer se quebrar.

## 5. Fontes priorizadas

| Fonte | Conteúdo | Freq. | Defasagem aprox. | Acesso em R |
|---|---|---|---|---|
| Novo Caged (MTE/PDET) | emprego formal por município e setor | mensal | ~1 mês | microdados PDET ou `basedosdados` |
| RAIS | estoque de emprego e salários | anual | ~1 ano+ | `basedosdados` |
| ESTBAN (BCB) | crédito e depósitos por município | mensal | 2–3 meses | arquivos mensais BCB |
| Comex Stat | exportações/importações por município | mensal | ~1 mês | API Comex Stat |
| Siconfi/Finbra (STN) | receitas, despesas, RREO, RGF | bimestral/anual | 1–2 meses | API Siconfi |
| TCE-SP (Audesp, dados abertos) | despesas, empenhos, fornecedores | mensal/anual | variável | downloads TCE-SP |
| Repasses de ICMS (Sefaz-SP) e índice de participação | proxy de atividade / valor adicionado | mensal / anual | curta / ~1 ano | Sefaz-SP |
| PIB dos Municípios (IBGE) | PIB e VA setorial | anual | ~2 anos | `sidrar` |
| Frota de veículos (Senatran) | frota por município | mensal | curta | downloads Senatran |
| Siope / Siops | gasto em educação e saúde | anual/bimestral | variável | downloads |
| Dados do Consórcio (a negociar) | ISS/IPTU mensal, energia por município (Enel), NF-e (Sefaz) | mensal | — | planilhas/convênio |

## 6. Cuidados conhecidos

- **Quebra do Caged em 2020** (migração para o eSocial/Novo Caged): compatibilizar ou marcar a quebra nos gráficos e nos testes.
- **Revisões do IBGE** no PIB municipal e mudanças de CNAE: guardar vintages quando relevante (importante para o nowcast).
- **Sensibilidade política:** os prefeitos são os donos do Consórcio. Começar pelo econômico e fiscal agregado; indicadores de contratos/fornecedores só com recorte combinado antes com o Consórcio.
- **Concorrência local:** verificar o que observatórios já existentes na região publicam (ex.: o observatório de conjuntura da USCS) e diferenciar pelo nowcast, pelo teste de antecipação e pelos dados exclusivos.
- **Não usar OneDrive** para esta pasta (conflita com git e renv).

## 7. Ordem e dependências

1. Em paralelo, logo de início: **Frente 6** (proposta ao Consórcio — pedir dados demora) e **Frente 1** (pipeline).
2. **Frente 3** (teste de antecipação) pode começar assim que o Caged estiver no pipeline.
3. **Frente 2** (dashboard) depois que 3–4 fontes estiverem no pipeline.
4. **Frente 5** (fiscal) em seguida, aproveitando o pipeline.
5. **Frente 4** (nowcast) por último: depende do pipeline completo.

## 8. Registro de decisões

- 2026-11-24 — Stack: R + Quarto + GitHub Actions + GitHub Pages; site estático; repositório separado do site de dashboards financeiros.
- 2026-11-24 — Repositório local em `C:\projetos\observatorio-abc` (fora do OneDrive).
- 2026-11-24 — Nowcast sem a metodologia do colega; método definido a partir da literatura.
- 2026-12-04 — Caged: usamos a **série revisada** do Novo Caged — todas as declarações (no prazo, MOV; fora do prazo, FOR; menos exclusões, EXC), cada registro atribuído à **competência do movimento** (`competênciamov`), não à da declaração. Os últimos 3 meses são recarregados a cada rodada, então valores recentes mudam. **Os números de primeira divulgação do MTE não são comparáveis** com a nossa série (ex.: saldo de 2020 divulgado em jan/2021 = +142.690; série revisada = ≈ −189 mil, com fluxos brutos batendo a ~0,01% com a série revisada do MTE). Checagem anual contra números oficiais em `checks/referencia_caged_oficial.csv` (admissões e desligamentos a 1%; saldo a 1%, com 2% para 2020 por decisão do Ricardo).
- 2026-12-06 — Caged antigo: backfill 2007–2019 concluído, exceto **mar/2011** (arquivo principal `CAGEDEST_032011.7z` corrompido no FTP do MTE; mês faltando, checagem falha até resolver) e o ajuste de out/2010 (ignorado, aviso). Leitura de microdados sempre estrita (`fread_estrito`). Saldo de 2019 da nossa série = 644.079, igual ao oficial.
- 2026-12-06 — Caged mar/2011: arquivo corrompido na origem (re-download com MD5 idêntico). Decisão do Ricardo: **NA marcado, sem interpolar**, declarado em `checks/lacunas_conhecidas.csv` (checagem vira aviso permanente). Referências oficiais anuais do legado: só 2017–2019 obtidas (2017/2018 são vintage inicial, tolerâncias folgadas); 2007–2016 não obtidas de fonte confiável.
- 2026-12-06 — ESTBAN: download direto dos CSV mensais do BCB (sem API/credencial), série 2002-01+ em R$ correntes; código de município é do BCB (mapeado e validado por nome); `ativo_total` (verbete 399) não publicado (artefato de matrizes); jul/2023 sem dados na origem = lacuna conhecida (NA); jun/2023 tem 14% das agências sem reportar (só aviso). Crédito é registrado onde está a instituição, não o tomador.
- 2026-12-07 — ESTBAN: o salto do crédito do ABC (dez/2023→dez/2025, +R$ 42 bi) é ~96% de São Bernardo e ~96% do Banco do Brasil, concentrado em UMA unidade do BB (R$ 18→56 bi) — padrão de realocação contábil, não atividade local. Aviso automático em `avisar_saltos_contabeis()`; não usar `estban_credito` de SBC/ABC como proxy de atividade sem ressalva.
- 2026-12-07 — IPCA: SGS 433 (variação mensal), índice construído (dez/2001=100); séries monetárias ganham versão `_real` em **R$ de dez/2025** (base fixa), deflacionadas pelo IPCA do próprio mês. IPCA roda antes do ESTBAN no `run_all.R`.
- 2026-12-07 — Comex Stat: API do MDIC, série 1997+ em US$ FOB/kg por seção do SH (01–22), cache de um arquivo por ano (ano corrente e anterior sempre refeitos). Consultar SEMPRE um ano por vez (o intervalo de meses vale dentro de cada ano e os dezembros somem); ids de município/UF são próprios do MDIC (buscar por nome). Sem deflação (dólar).
- 2026-12-07 — Workflow "Atualizar dados": primeira execução manual na nuvem passou (8 min 49 s) e commitou os dados.
- 2026-12-07 — Siconfi: API do Tesouro, RREO (Anexos 01–03) e RGF do Executivo (Anexos 01–02), 2015+, só 7 municípios + ABC (sem SP/BR). Atualização guiada pelo extrato de entregas (baixa só novo/retificado). Fluxos bimestrais = diferença do acumulado; ABC só quando os 7 informam (RREO Simplificado publica a receita mensal só por semestre). Formato longo passa a aceitar frequências bimestral, quadrimestral e semestral.
- 2026-12-09 — PIB dos Municípios: SIDRA (sidrar, tabelas 5938/6579/202/4709) + base TXT do IBGE só para o PIB per capita oficial. 2002–2023, mas **setores e impostos só até 2021**: o IBGE publicou 2022–2023 apenas com PIB e per capita; PIB de 2024 e 2025 só em 2027 (Nota técnica 01/2026), ainda sem abertura setorial. Vintages guardadas em `data/interim/pib_vintages.parquet` (a série será revista em 2027). `max_atraso` da checagem = 4 anos até essa divulgação.
- 2026-12-09 — IEG-M (TCE-SP): lido do endpoint CDA do painel público do TCE (acesso anônimo divulgado pelo próprio site; não é API documentada). O TCE publica faixas (A, B+, B, C+, C) → escala ordinal 1–5, sem ABC agregado; SP = média da escala sem a capital (TCM-SP). Ano-base 2014–2024. A régua muda entre edições (B+ some em 2021–2023): preferir comparação ABC × SP no mesmo ano.
- 2026-12-09 — Saneamento (SNIS/SINISA): **não incorporado** — sem acesso automatizável confiável (SNIS só em aplicativo web interativo; SINISA tem uma única edição, ref. 2023, com arquivos retificados sob nomes que mudam). Opções documentadas no README ("Fontes avaliadas e NÃO incorporadas"); decidir com o Ricardo entre carga única manual ou esperar a 2ª edição.
- 2026-12-09 — IDHM: lido do Ipeadata (API OData; redistribui o Atlas PNUD/Ipea/FJP), 1991/2000/2010, frequência `decenal` (nova no formato longo). O site do Atlas tem certificado SSL vencido (não desligamos a verificação) e o do PNUD deu 403. **Não confirmado** que 2010 seja o IDHM municipal mais recente; o README manda conferir antes de afirmar em publicação.
- 2026-12-09 — Malha municipal: GeoJSON (WGS84, simplificado, malha IBGE 2024 via geobr) em `data/malha_abc.geojson`, gerado por carga única manual (`R/malha_municipal.R`). `geobr` e `sf` ficam fora do `renv.lock` (`ignored.packages`) porque o runner do GitHub Actions não tem GDAL; o `run_all.R` só confere o arquivo com `jsonlite`.
- 2026-12-04 — Caged: série começa em jan/2007 (2002–2006 não existem como microdados no FTP do PDET); 2007–2019 = Caged antigo, 2020+ = Novo Caged; a coluna `fonte` marca a quebra.
