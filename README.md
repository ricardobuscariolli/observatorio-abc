# Observatório de Economia do ABC

Pipeline de dados, dashboard e análises da economia dos 7 municípios do Grande ABC
(Santo André, São Bernardo do Campo, São Caetano do Sul, Diadema, Mauá, Ribeirão Pires e
Rio Grande da Serra). Projeto da UFABC em parceria com o Consórcio Intermunicipal Grande ABC.

**Responsável:** Ricardo (Economia, UFABC) · **Código do pipeline escrito com o Claude (Anthropic)** —
os scripts trazem o crédito no cabeçalho.

> Este README é a documentação para o próximo bolsista. O briefing completo do projeto
> (objetivos, decisões, cuidados) está em [`CLAUDE.md`](CLAUDE.md).

## Como rodar

Requisitos: R ≥ 4.5 e o pacote `renv`. Na raiz do repositório:

```r
renv::restore()          # instala as versões exatas dos pacotes (uma vez)
```

```powershell
Rscript run_all.R                # coleta incremental + checagens (rotina mensal)
Rscript run_all.R --so-checar    # só as checagens, sem baixar nada
Rscript run_all.R --legado       # + backfill do Caged antigo 2007–2019 (pesado; só 1x)
```

No Windows, se `Rscript` não for reconhecido, use o caminho completo
(`C:\Program Files\R\R-4.5.0\bin\Rscript.exe`) ou adicione a pasta `bin` do R ao PATH.

Git/GitHub (primeira vez): [`docs/git-passo-a-passo.md`](docs/git-passo-a-passo.md).

## Estrutura

```
R/                coleta_*.R (um por fonte) e utils.R (funções comuns)
checks/           checks_utils.R (genéricas) e checks_<fonte>.R
data/             dados limpos em parquet (versionados)
data/interim/     agregados intermediários (pequenos; permitem coleta incremental)
data-raw/         downloads brutos (fora do git, apagados após o uso)
analysis/         teste de antecipação, nowcast (scripts e relatórios)
site/             projeto Quarto do dashboard
.github/workflows atualizar-dados.yml (agenda mensal)
run_all.R         roda toda a coleta + checagens, em ordem
```

## Formato padrão dos dados (formato longo)

`cod_ibge` · `municipio` · `data` (1º dia do período) · `frequencia` (mensal/bimestral/trimestral/quadrimestral/semestral/anual/decenal) ·
`variavel` · `valor` · `unidade` · `fonte` · `data_coleta`

Entidades em `cod_ibge`: os 7 códigos IBGE de 7 dígitos, `"ABC"` (soma dos 7), `"SP"` (Estado de
São Paulo) e `"BR"` (Brasil).

## Checagens e alertas

Depois de cada coleta, `run_all.R` roda as checagens da fonte. **Falha** (workflow vermelho +
e-mail do GitHub; nada é commitado): colunas fora do padrão, NA/duplicatas, meses faltando,
entidades ou variáveis faltando, séries que não fecham (ex.: ABC ≠ soma dos 7), série parada
(último mês muito antigo). **Aviso** (só no log/anotação): variação extrema (|Δ| > 5 desvios-padrão).

---

## Fontes

### Caged — emprego formal (MTE/PDET)

- **Código:** `R/coleta_caged.R` · **Checagens:** `checks/checks_caged.R`
- **Saída:** `data/caged.parquet` · **Cache:** `data/interim/caged_por_arquivo.parquet`,
  `data/interim/caged_arquivos.parquet`
- **Onde baixa:** microdados no FTP do PDET, `ftp://ftp.mtps.gov.br/pdet/microdados/`
  (`NOVO CAGED/{ano}/{aaaamm}/`, `CAGED/{ano}/`, `CAGED_AJUSTES/`). Sem credencial.
- **Como:** `curl` (download) + `archive` (lê o `.7z`) + `data.table` (agrega). Cada arquivo é
  reduzido a (mês do movimento, UF, município*, seção CNAE) e o bruto é apagado.
  *Município só para os 7 do ABC; os demais ficam agregados por UF (ver "Ampliar o recorte").
- **Variáveis:** `caged_admissoes_*`, `caged_desligamentos_*`, `caged_saldo_*`, com sufixo
  `_total` ou `_secao_<A–U>` (seção CNAE 2.0; `_secao_ND` = não determinada). Unidade: vínculos.
- **Defasagem:** o FTP publica o mês `t` ~2 meses depois (em nov/2026 o último era set/2026).
  O workflow roda dia 5 de cada mês.
- **Como o saldo é calculado (Novo Caged):** para a competência do movimento *m*,
  `MOV + FOR − EXC` (no prazo + fora do prazo − exclusões). Como FOR e EXC revisam meses
  passados, **os últimos 3 meses são sempre recarregados** e os números de meses recentes
  mudam um pouco de uma rodada para outra. Em jan–mar/2020 não existem arquivos FOR/EXC (normal).
- **Quebra de 2020 (importante):** até dez/2019 é o Caged antigo; de jan/2020 é o Novo Caged
  (eSocial, que capta mais vínculos). **Os níveis não são comparáveis.** A coluna `fonte` marca a
  quebra (`MTE/PDET - Caged (antigo)` × `MTE/PDET - Novo Caged`); nos gráficos, separe as séries
  ou marque a linha em jan/2020; em modelos, use dummy/estime por subperíodo ou trabalhe com
  variações dentro de cada série.
- **Série começa em jan/2007, não em 2002:** o FTP só tem microdados mensais do Caged antigo a
  partir de 2007 (2002–2006 só têm arquivos de ajustes). Os ajustes de 2007–2019 (declarações fora
  do prazo) estão incluídos. A seção CNAE 2.0 do legado vem da divisão da `CNAE 2.0 Classe`
  (ou da subclasse, nos ajustes).
- **Validação feita:** saldo de 2019 = **+644.079** (16.197.094 admissões, 15.553.015 desligamentos) e dez/2019 = −307.311,
  idênticos ao sumário executivo do MTE de jan/2020; saldo de jan/2019 só do arquivo principal = +34.313.
- **Backfill do legado (uma vez, na sua máquina):** `Rscript backfill_legado.R 2007` … `2019`, um ano por vez
  (~5–8 min cada). É retomável: se cair, repita o mesmo ano. Depois, `Rscript run_all.R`.
- **Leitura estrita (importante):** o `fread` padrão **para em silêncio** quando uma linha tem mais campos que o
  cabeçalho (ocorre em jun/2012: perdia 67 mil das 3,34 mi linhas, só com um aviso). `fread_estrito()` (R/utils.R)
  usa `fill = Inf` e **falha** se houver qualquer aviso ou se linhas lidas ≠ linhas do arquivo (erro `LEITURA_INCOMPLETA`).
- **Arquivos corrompidos na origem (FTP do MTE):** a descompressão falha no meio do fluxo LZMA (testado com `archive` e
  com o `tar` do Windows). Ficam em `data/interim/caged_arquivos_ignorados.csv`:
  - `AJU102010` (ajustes de out/2010): ignorado, **aviso** permanente.
  - `EST032011` (arquivo principal de **mar/2011**): só 55% das linhas extraem; o MD5 do download é idêntico em
    tentativas diferentes (corrompido no servidor). **Decisão (2026-12-06): mar/2011 fica como `NA`** em todas as
    séries (nunca interpolado), declarado em `checks/lacunas_conhecidas.csv`; as checagens aceitam NA só nesse mês e
    emitem um aviso permanente. Se algum dia o PDET republicar o arquivo: apagar a linha do CSV de lacunas e as linhas
    `EST032011` de `data/interim/caged_arquivos_ignorados.csv` e rodar `Rscript backfill_legado.R 2011`.
    A Base dos Dados exige projeto Google Cloud (BigQuery) e não foi testada.
  - `AJU042014` tem metade das linhas dos vizinhos, mas é assim na origem (a leitura estrita confirmou).
- **Se um arquivo falhar ao extrair:** o `archive` deixa o handle aberto e, no Windows, trava o caminho até o processo
  acabar; por isso cada tentativa usa outro nome de arquivo e outra pasta de extração.
- **Estoque de emprego:** o Caged não traz estoque. Para estoque, usar a RAIS (31/12) como âncora
  e somar o saldo acumulado — a fazer quando a RAIS entrar no pipeline.
- **Se quebrar:** (1) ver o log do workflow; (2) abrir o FTP e conferir se a estrutura de pastas e
  os nomes (`CAGEDMOVaaaamm.7z`) mudaram; (3) se o layout mudou, `ler_novo_caged()` para com a
  mensagem "Layout inesperado" mostrando o cabeçalho novo — ajustar as posições das colunas ali;
  (4) para refazer um mês: apagar as linhas dele de `data/interim/caged_arquivos.parquet` ou rodar
  `coletar_caged_novo(meses = "aaaamm")` no R.

### ESTBAN — crédito e depósitos por município (Banco Central)

- **Código:** `R/coleta_estban.R` · **Checagens:** `checks/checks_estban.R` · **Backfill:** `Rscript backfill_estban.R 2002 2008`
- **Saída:** `data/estban.parquet` · **Cache:** `data/interim/estban_agregado.parquet` (1 linha por mês × entidade)
- **Onde baixa:** `https://www.bcb.gov.br/content/estatisticas/estatistica_bancaria_estban/municipio/AAAAMM_ESTBAN.*`
  (um ZIP nacional por mês, ~1 MB, CSV Latin-1 com 2 linhas de título). Sem credencial. O **nome do arquivo varia**
  (`.csv.zip` em anos recentes, `.ZIP` nos antigos); `estban_url()` testa as variantes. Existem arquivos desde 1988; usamos 2002+.
- **Variáveis** (R$ correntes, saldo no fim do mês): `estban_credito` (verbete 160), `estban_dep_vista` (401),
  `estban_dep_poupanca` (420), `estban_dep_prazo` (432), `estban_depositos_total` (= vista + poupança + prazo),
  `estban_agencias` (processadas) e `estban_agencias_esperadas`. O verbete 399 (ativo total) fica só no cache: reflete
  contabilidade de matrizes (São Bernardo vai de R$ 31 bi em 2010 a R$ 528 bi em 2024) e não é atividade local.
- **Código do município:** o ESTBAN usa um código **do BCB**, não o do IBGE (ex.: Santo André = 15019). O mapeamento dos 7 está em
  `estban_municipios()` e o **nome é validado todo mês** (falha se o código passar a apontar para outro município).
- **Layout:** o nº de colunas muda (67 → 55) e o nome de várias vem composto (`VERBETE_401_X + VERBETE_402_Y ...`);
  usamos o **código do verbete** (estável desde 2003), não a posição. Layout irreconhecível = erro com a lista de colunas.
- **Defasagem:** o BCB publica ~3–4 meses depois (em 6/dez/2026 o último era ago/2026). Os últimos 3 meses do cache são refeitos a cada rodada.
- **Atenção ao interpretar:**
  - O crédito é registrado **onde está a agência/instituição**, não onde mora o tomador (matrizes, bancos de montadoras
    e financeiras inflam alguns municípios). Em São Bernardo, o crédito sobe de R$ 4 bi (2010) para R$ 28,7 bi (2024).
  - **Não-informação:** instituições que não reportam num mês ficam de fora da soma (vazio na origem). `estban_agencias` ÷
    `estban_agencias_esperadas` mede isso; a checagem avisa se >2% das agências do Brasil (ou >10% das do ABC) não reportaram.
    **jun/2023** teve 14% do Brasil sem reportar (queda artificial nos níveis).
  - **jul/2023: nenhum dado** (0 de 16.933 agências) → lacuna conhecida, `NA` em todas as séries (`checks/lacunas_conhecidas.csv`).
  - **Salto "contábil" do crédito do ABC (dez/2023 → dez/2025: R$ 44,9 bi → R$ 87,1 bi, com as agências do ABC caindo de 238 para 180).**
    Decomposição (arquivos de dez/2023, dez/2024 e dez/2025): **São Bernardo responde por R$ 40,5 bi dos R$ 42,2 bi de aumento**
    (27,9 → 68,4 bi); os outros 6 municípios somam +R$ 1,7 bi. Por instituição, **o Banco do Brasil explica R$ 40,5 bi** (22,9 → 63,4 bi no ABC);
    a Caixa soma +R$ 1,5 bi e os demais bancos ficam estáveis. No arquivo por agência, **uma única unidade do BB em São Bernardo**
    passa de R$ 18,3 bi para R$ 56,5 bi (66% de todo o crédito do ABC em 2025); as outras 12 agências do BB na cidade ficam estáveis
    e o número de agências do BB no ABC não muda (39 → 40). O BB inteiro cresce 21% no Brasil no mesmo período (R$ 1.033 → 1.250 bi),
    isto é, ~R$ 40 bi de um total de +R$ 217 bi aparecem numa única unidade. **Conclusão:** o padrão é de concentração/realocação
    contábil de carteira (uma unidade centralizada passou a registrar carteira no município), **não de atividade econômica local**;
    o dado não diz de que carteira se trata (o ESTBAN não identifica tomador). Há episódio parecido em 2015 (ABC: R$ 21 → 36 bi),
    não decomposto. **Uso:** para análise local, prefira depósitos (`estban_depositos_total`), ou o crédito *sem* São Bernardo, ou
    dados por instituição; evite ler `estban_credito` de São Bernardo/ABC como indicador de atividade.
    A checagem emite um **aviso** (`avisar_saltos_contabeis()`) quando o crédito de um município sobe >50% em 12 meses, ≥ R$ 1 bi,
    sem aumento de agências; é heurística (sinaliza para investigar).
  - Fechamento de agência é real, não erro (ex.: Rio Grande da Serra, jul/2018: de 4 para 3 agências, crédito de R$ 67 mi para R$ 16 mi).
- **Se quebrar:** (1) abrir a página do BCB e ver se o caminho/nomes mudaram (`estban_url()` devolve `NA` se nenhuma variante responde 200);
  (2) "layout inesperado" → ver o cabeçalho novo e ajustar `ESTBAN_VERBETES`; (3) "código BCB agora é X" → atualizar `estban_municipios()`;
  (4) refazer um mês: apagar a linha dele de `data/interim/estban_agregado.parquet` ou rodar `coletar_estban(anos = ano)`.

### IPCA e séries deflacionadas (IBGE, via SGS/BCB)

- **Código:** `R/coleta_ipca.R` · **Checagens:** `checks/checks_ipca.R` · **Saída:** `data/ipca.parquet`
- **Onde baixa:** API pública do SGS do BCB, série **433** (IPCA, variação mensal %):
  `https://api.bcb.gov.br/dados/serie/bcdata.sgs.433/dados?formato=json&dataInicial=01/01/2002`. Sem credencial.
  A série de número-índice (1737) **não responde mais**; o índice é **construído aqui** acumulando a variação (`ipca_indice`, dez/2001 = 100).
- **Variáveis** (`cod_ibge = "BR"`): `ipca_var_mensal` (% a.m.) e `ipca_indice`. Defasagem: ~1 mês (o IPCA de outubro sai em meados de novembro).
- **Validação:** o IPCA acumulado de cada ano de 2002 a 2024 bate com o divulgado pelo IBGE (diferença máxima 0,005 p.p., arredondamento);
  conferido na checagem contra `checks/referencia_ipca_anual.csv` (falha se > 0,05 p.p.).
- **Deflação:** `valor_real(t) = valor(t) × índice(dez/2025) ÷ índice(t)`, em **R$ de dez/2025** (`IPCA_BASE`, fixa: uma base móvel mudaria o histórico a cada rodada).
  O ESTBAN ganha as variáveis `*_real` (`estban_credito_real`, `estban_dep_vista_real`, `estban_dep_poupanca_real`, `estban_dep_prazo_real`,
  `estban_depositos_total_real`; unidade `R$ de 12/2025`). O saldo de fim de mês é deflacionado com o IPCA **do próprio mês** (aproximação).
  Para outra base, mude `IPCA_BASE` em `R/coleta_ipca.R` e rode de novo. Para deflacionar outra fonte: `deflacionar_longo(x, variaveis)`.
- **Ordem no `run_all.R`:** o IPCA roda **antes** do ESTBAN (a versão real precisa de `data/ipca.parquet`). Mês do ESTBAN sem IPCA = erro (não usamos índice emprestado).
- **Se quebrar:** (1) o SGS às vezes devolve uma página HTML com status 200 — o coletor trata como falha e tenta 4 vezes; (2) se o BCB retirar a série 433,
  procurar o IPCA no SIDRA (tabela 1737, `sidrar`); (3) o IBGE não revisa o IPCA, então não é preciso recarregar meses antigos.

### Comex Stat — exportações e importações por município (MDIC)

- **Código:** `R/coleta_comex.R` · **Checagens:** `checks/checks_comex.R` · **Backfill:** `Rscript backfill_comex.R 1997 2008`
- **Saída:** `data/comex.parquet` · **Cache:** `data/interim/comex/ano_AAAA.parquet` (um arquivo por ano)
- **Onde baixa:** API pública `https://api-comexstat.mdic.gov.br` (`POST /cities`, `POST /general`), sem credencial.
  Os arquivos em lote de `balanca.economia.gov.br` dão erro de SSL no Windows e não são usados.
- **Variáveis** (1997-01 em diante): `comex_{exportacoes,importacoes}_{fob,kg}_total`, `comex_saldo_fob_total` e
  `comex_{exportacoes,importacoes}_fob_secao_NN` (seção do Sistema Harmonizado, **01 a 22**; p.ex. 16 = máquinas e material
  elétrico, 17 = material de transporte, 22 = transações especiais, que não aparece em anos recentes). Unidades: US$ FOB e kg.
  **Não são deflacionadas pelo IPCA** (são em dólar). A seção do SH classifica o **produto**, não a atividade (não é a CNAE do Caged).
- **Entidades:** 7 municípios, ABC (soma), SP e BR. O município é o do **domicílio fiscal da empresa exportadora/importadora**,
  não necessariamente o local de produção (critério do MDIC). SP = "UF do município"; BR inclui não declarados, exterior etc.
- **Duas armadilhas da API (importantes):**
  1. **O intervalo de meses vale dentro de cada ano.** Pedir `1997-01` a `2026-11` devolve só jan–nov de *todos* os anos
     (os dezembros somem, sem erro). Por isso consultamos **um ano por vez** e conferimos o nº de meses antes de gravar.
  2. **Códigos próprios:** o id de município não é o do IBGE (Santo André = 3447809 na API, 3547809 no IBGE) e o de UF
     também não (São Paulo = 41). São procurados **por nome** a cada rodada.
- **Retomável:** um ano só é gravado depois de passar nas conferências (todos os meses; seções somam o total; total municipal
  igual ao nacional). Anos completos são pulados; arquivo incompleto/corrompido é descartado. O **ano corrente e o anterior são
  sempre refeitos** (o MDIC revisa). Se o MDIC anunciar revisão de anos antigos: `coletar_comex(refazer = TRUE)` (~8 min).
- **Defasagem:** ~1 mês (em 7/dez/2026 o último era nov/2026).
- **Validação:** o total municipal do Brasil coincide com o nacional (`/general`) em todos os meses (tolerância da checagem: 0,5%).
  Zero em BR/SP/ABC é falha. Zeros em município pequeno são verdadeiros (Rio Grande da Serra tem 37 meses sem exportar).
- **Se quebrar:** (1) erro 429/500: a API limita requisições — o coletor espera e tenta 5 vezes; repetir depois; (2) "município
  não encontrado": conferir nomes em `/tables/cities`; (3) "seção não reconhecida" ou "coluna ausente": a resposta mudou de formato;
  (4) para refazer um ano: apagar `data/interim/comex/ano_AAAA.parquet` e rodar o `run_all.R`.

### Siconfi — contas públicas dos municípios (Tesouro Nacional: RREO e RGF)

- **Código:** `R/coleta_siconfi.R` · **Checagens:** `checks/checks_siconfi.R` · **Backfill:** `Rscript backfill_siconfi.R 2015 2018`
- **Saída:** `data/siconfi.parquet` · **Cache:** `data/interim/siconfi/<município>_<ano>.parquet` (relatórios originais, anexos usados)
- **Onde baixa:** API pública `https://apidatalake.tesouro.gov.br/ords/siconfi/tt/` (`extrato_entregas`, `rreo`, `rgf`), sem credencial.
- **Cobertura:** 2015 em diante; 7 municípios e ABC (soma). **Não há SP nem Brasil** (exigiria baixar os ~5.570 municípios).
  Valores em R$ correntes; cada variável em R$ tem a versão `_real` (R$ de dez/2025, IPCA médio dos meses do período).
- **Variáveis** (prefixo `siconfi_`):

| Frequência | Origem | Variáveis | O que é |
|---|---|---|---|
| mensal | RREO, Anexo 03 | `receita_corrente_bruta`, `rcl`, `receita_tributaria_bruta`, `iptu`, `iss`, `itbi`, `irrf`, `transf_correntes_bruta`, `cota_fpm`, `cota_icms`, `cota_ipva`, `transf_fundeb` | receita do mês, **bruta** (sem abater a dedução do FUNDEB) |
| bimestral | RREO, Anexo 01 | `receita_total`, `receita_corrente`, `receita_capital`, `receita_tributaria`, `receita_transf_correntes`, `despesa_empenhada`, `despesa_liquidada`, `despesa_paga`, `despesa_pessoal`, `despesa_juros`, `despesa_investimentos`, `despesa_amortizacao` | fluxo do bimestre, exceto intraorçamentárias; receita já **líquida** de deduções |
| bimestral | RREO, Anexo 02 | `despesa_funcao_{administracao, assistencia_social, educacao, habitacao, previdencia, saneamento, saude, seguranca, transporte, urbanismo}` | despesa liquidada por função (10 funções; não somam o total) |
| quadrimestral ou semestral | RGF do Executivo | `pessoal_lrf_12m`, `rcl_pessoal_12m`, `pessoal_lrf_pct_rcl`, `divida_consolidada`, `divida_consolidada_liquida`, `dcl_pct_rcl` | indicadores da LRF; percentuais são os publicados pela prefeitura |

- **Como ler:**
  - O fluxo bimestral é a **diferença do acumulado no ano**. Valor negativo = a prefeitura corrigiu para baixo o acumulado.
  - Há forte sazonalidade: IPTU concentrado no começo do ano, empenhos em janeiro, liquidação em dezembro.
  - `despesa_pessoal` (orçamentária, bimestral) **não** é `pessoal_lrf_12m` (conceito da LRF, soma de 12 meses).
  - `receita_corrente_bruta` (mensal) e `receita_corrente` (bimestral) diferem pelas deduções.
  - `pessoal_lrf_pct_rcl` do Executivo se compara ao limite de 54% da RCL (LRF), não a 60%.
  - O ISS e a cota do ICMS são candidatos a indicador de atividade, mas refletem também mudança de alíquota, fiscalização e
    regra de repasse (a cota do ICMS de um ano usa o valor adicionado de anos anteriores).
- **Armadilhas da fonte:**
  - Município que entrega o **RREO Simplificado** (Rio Grande da Serra em parte dos anos): pedir o tipo "RREO" devolve vazio, sem erro.
    O coletor tira o tipo do extrato de entregas.
  - No Simplificado, a **receita mensal (Anexo 03) sai só por semestre**. Como o ABC só é somado quando os 7 informam, o
    **ABC mensal pode ficar até um semestre atrás** dos demais municípios. Não imputamos.
  - Códigos de conta mudaram depois de 2015 (os dois estão mapeados em `SICONFI_MENSAL`).
  - A API omite células vazias: no RREO bimestral, linha ausente em relatório que tem a coluna = zero.
- **Dados não informados na origem** (ficam sem linha; só aviso): `transf_fundeb` de Diadema em 2015–2017; `despesa_paga` de
  Diadema e São Caetano em alguns bimestres de 2016.
- **Retomável e revisões:** a cada rodada o coletor consulta o extrato de entregas de todos os anos e baixa só o que é novo ou
  foi **retificado** (mudou a data da entrega). Pode ser interrompido a qualquer momento. Primeira carga: ~725 relatórios, ~25 min;
  rodadas seguintes: ~1 min.
- **Defasagem:** o RREO sai até 30 dias após o bimestre; o RGF, após o quadrimestre/semestre.
- **Validação:** soma dos 12 meses = total publicado no relatório; despesa por função ≤ total; pessoal/RCL coerente; ABC = soma dos 7.
- **Não coletado:** balanço anual (DCA/Finbra, 2013+), matriz de saldos contábeis (MSC), RGF do Legislativo e demais anexos
  (previdência, restos a pagar, resultado primário). Bons candidatos para a frente 5.
- **Se quebrar:** (1) a API cai ou limita: o coletor tenta 5 vezes; repetir depois; (2) "série com períodos faltando" depois de um
  ano novo: o Tesouro provavelmente mudou um código de conta — comparar `cod_conta` no cache e acrescentar ao mapa;
  (3) para refazer um município-ano: apagar o arquivo dele em `data/interim/siconfi/` e rodar o `run_all.R`.

### PIB dos Municípios e população (IBGE)

- **Código:** `R/coleta_pib.R` · **Checagens:** `checks/checks_pib.R`
- **Saída:** `data/pib.parquet` (anual) · **Cache:** `data/interim/pib_base_<edição>.parquet` (resumo da base do IBGE) e
  `data/interim/pib_vintages.parquet` (histórico de revisões) · **Download bruto:** `data-raw/pib/` (fora do git)
- **Onde baixa:**
  - SIDRA, via `sidrar`: tabela 5938 (PIB, valor adicionado, impostos), 6579 (população estimada), 202 e 4709 (Censos 2010 e 2022).
  - Base TXT do PIB dos Municípios em `ftp.ibge.gov.br/Pib_Municipios/<edição>/base/`. É a única fonte do **PIB per capita
    oficial** (o SIDRA não o publica). A edição mais recente é descoberta sozinha (pasta de maior ano final).
- **Entidades:** 7 municípios, ABC, Estado de SP e Brasil. ABC, SP e Brasil per capita = soma do PIB / soma da população usada pelo IBGE.
- **Variáveis** (R$ correntes; cada uma tem a versão `_real`, em R$ de dez/2025 pelo IPCA médio do ano):

| Variável | Anos | Observação |
|---|---|---|
| `pib_total`, `pib_per_capita`, `pib_populacao_implicita` | 2002–2023 | per capita oficial; a população implícita é PIB / per capita |
| `pib_va_total`, `pib_va_agropecuaria`, `pib_va_industria`, `pib_va_servicos`, `pib_va_admpublica`, `pib_impostos` | **2002–2021** | `servicos` exclui administração pública, defesa, educação e saúde públicas |
| `pop_estimada` | 2001–2026, **sem 2007, 2010, 2022, 2023** | estimativa do IBGE (anos de censo/contagem não têm) |
| `pop_censo` | 2010 e 2022 | Censo Demográfico |

- **Atenção — lacuna setorial (decisão do IBGE):** o PIB de **2022 e 2023 saiu só com o total e o per capita**, sem valor adicionado
  por setor nem impostos, por causa da reformulação do Sistema de Contas Nacionais. A Nota técnica 01/2026 (3/6/2026) adia o PIB
  municipal de **2024 para 2027**, junto com 2025 e a série desde 2002 — e **também sem a abertura setorial**, que só volta com a
  nova série (ano-base 2021). Na série, esses anos simplesmente não têm linha (não é zero nem NA).
- **Como ler:** valores nominais (IBGE publica a preços correntes). O `_real` usa IPCA, **não** o deflator implícito do PIB, então
  não é crescimento em volume. O PIB do município inclui impostos líquidos de subsídios; o VA, não. O PIB per capita de São Caetano do
  Sul é muito alto por causa do peso da indústria e dos serviços numa população pequena, e o município é domicílio de empresas de
  fora (o PIB é alocado pelo local da produção, não pela residência dos donos).
- **Revisões (vintages):** o IBGE **revisa a série inteira** a cada divulgação (a próxima, em 2027, será "definitiva"). Toda vez que
  um valor novo ou revisado aparece, o coletor acrescenta uma linha em `pib_vintages.parquet` (`cod_ibge, ano, variavel, valor,
  coletado_em`). Use esse arquivo para o nowcast e para avaliar o tamanho das revisões.
- **Retomável:** o resumo da base só é refeito se o cache sumir/corromper ou se aparecer pasta de edição nova (~2 min); a rodada
  normal leva segundos. Não há backfill por ano: o SIDRA devolve a série toda numa consulta.
- **Defasagem:** ~2 anos e 11 meses (PIB de 2023 saiu em dez/2025). A checagem aceita até 4 anos de atraso por causa do adiamento de
  2024; depois da divulgação de 2027, reduza `max_atraso` para 3 em `checar_pib()`.
- **Validação:** PIB do SIDRA = PIB da base TXT (origens independentes; inclui SP e Brasil = soma dos municípios); setores somam o VA;
  VA + impostos = PIB; ABC = soma dos 7; população implícita coerente com a estimada.
- **Se quebrar:** (1) "linhas fora do layout" na base TXT: o IBGE mudou o formato — conferir o PDF de layout dentro do zip e ajustar
  `pib_ler_txt()`; (2) pasta nova sem `*_txt.zip`: ver `https://ftp.ibge.gov.br/Pib_Municipios/`; (3) o `sidrar` falhar: o SIDRA fica
  fora do ar de vez em quando — repetir depois; (4) refazer o resumo da base: apagar `data/interim/pib_base_*.parquet`.

### IEG-M — Índice de Efetividade da Gestão Municipal (TCE-SP)

- **Código:** `R/coleta_iegm.R` · **Checagens:** `checks/checks_iegm.R`
- **Saída:** `data/iegm.parquet` (anual) · **Cache:** `data/interim/iegm_bruto.parquet` (todos os 644 municípios, letras originais)
- **Onde baixa:** o painel público `https://www.tce.sp.gov.br/iegm` é um painel Pentaho que busca os dados em
  `painel.tce.sp.gov.br/pentaho/plugin/cda/api/doQuery` (consultas `exercicioDS` e `faixaTodosMunicipiosPeriodo`), com o acesso
  anônimo que o próprio site do TCE-SP divulga nos links. **Não é uma API documentada**: se o TCE reformular o painel (já o
  reformulou antes), o coletor para com a mensagem "colunas da consulta mudaram".
- **O que é:** o TCE publica **faixas**, não notas: A, B+, B, C+ e C. Convertemos para uma **escala ordinal** (C = 1, C+ = 2,
  B = 3, B+ = 4, A = 5). Não é uma medida linear: a distância entre faixas não é igual, e **não se tira média de verdade de
  letras**. Para SP, a série é a média dessa escala entre os municípios, só como referência de nível.
- **Variáveis:** `iegm_geral` e as 7 dimensões `iegm_planejamento`, `iegm_fiscal`, `iegm_educacao`, `iegm_saude`, `iegm_ambiente`,
  `iegm_cidades`, `iegm_governanca_ti`. Entidades: 7 municípios e SP (**sem a capital**, que é fiscalizada pelo TCM-SP; o painel
  traz 644 municípios). **Não há ABC agregado** (não faz sentido somar faixas).
- **Datas:** `data` = 1º de janeiro do **ano-base** (exercício). O "IEG-M 2025" do TCE corresponde ao ano-base 2024.
  Cobertura: ano-base 2014 a 2024 (11 edições).
- **Cuidado — a régua muda:** a distribuição das faixas muda muito de uma edição para outra (ex.: 198 municípios em B+ com ano-base
  2014; nenhum em 2021, 2022 e 2023). Isso reflete mudanças de questionário e de critérios do TCE, não só desempenho. **Comparações
  entre anos distantes são frágeis**; prefira posição relativa (ABC × SP no mesmo ano) a variação ao longo do tempo.
  A checagem avisa quando some o topo da escala.
- **Retomável:** cada exercício é gravado no cache assim que baixado. A cada rodada baixa o que falta e refaz os **2 mais
  recentes** (o TCE pode revisar). Uma coleta completa leva ~20 s.
- **Defasagem:** ~2 anos (em dez/2026 o último é o ano-base 2024; o ano-base 2025 teve prazo de preenchimento em 31/03/2026 e
  ainda não foi divulgado). A checagem aceita até 3 anos.
- **Validação:** 7 municípios + SP × 8 variáveis × todos os anos; escala só 1–5; ≥ 640 municípios por exercício; saltos de 3+ degraus
  viram aviso.
- **Se quebrar:** (1) "colunas da consulta mudaram" ou "não respondeu": abrir o painel e ver se o endereço/consultas mudaram, e ajustar
  `IEGM_BASE`/`COLUNAS_FAIXA`; (2) "faixa desconhecida": o TCE criou uma faixa nova — acrescentar em `IEGM_FAIXAS`;
  (3) refazer tudo: apagar `data/interim/iegm_bruto.parquet`.

### Ampliar o recorte para outros municípios (frente 3 — grupo de controle)

Por padrão só os 7 municípios do ABC têm detalhe. Para incluir outros (ex.: municípios de
controle ou a RMSP sem a capital), acrescente os códigos de 6 dígitos em `municipios_detalhe()`
(`R/utils.R`) e refaça a coleta. Cuidado com o tamanho: cada município a mais acrescenta ~22 seções
× todos os meses ao parquet.

### IDHM — Índice de Desenvolvimento Humano Municipal (Atlas do Desenvolvimento Humano)

- **Código:** `R/coleta_idhm.R` · **Checagens:** `checks/checks_idhm.R`
- **Saída:** `data/idhm.parquet` (frequência `decenal`) · **Cache:** `data/interim/idhm_ipeadata.parquet`
- **Onde baixa:** API OData pública do **Ipeadata** (`ipeadata.gov.br/api/odata4`, séries `ADH_IDHM`, `ADH_IDHM_E`, `ADH_IDHM_L`,
  `ADH_IDHM_R`), sem credencial. É a redistribuição, pelo Ipea, do Atlas do Desenvolvimento Humano (PNUD, Ipea e Fundação João
  Pinheiro). **Não usamos o site do Atlas** (`atlasbrasil.org.br`) porque o certificado SSL dele está vencido (dez/2026) e não
  desligamos a verificação de certificado num pipeline automático.
- **Variáveis:** `idhm_geral`, `idhm_educacao`, `idhm_longevidade`, `idhm_renda` (índice de 0 a 1) para os 7 municípios, SP e Brasil.
  **Anos: 1991, 2000 e 2010** (Censos; 1991 veio junto na fonte). Sem agregado ABC (o IDHM não é aditivo).
- **Ler com cuidado:** o IDHM geral é a **média geométrica** das 3 dimensões (a checagem confere isso). Os valores dependem da
  metodologia do Atlas 2013 (limites fixos e base Censo): são comparáveis entre 1991, 2000 e 2010, mas não são "fotografia atual".
- **É o dado mais recente?** **Em 2010 (Censo) é o último IDHM municipal que a fonte disponibiliza** (atualização do Ipeadata em
  8/mar/2023). **Não consegui confirmar** se há algo mais novo: o site do PNUD recusou o acesso automatizado (HTTP 403) e o do
  Atlas está com certificado vencido. Uma busca indicou que o PNUD divulga também um IDHM mais recente (2024, com a PNAD Contínua),
  provavelmente só nacional/estadual, e eu não localizei IDHM municipal calculado com o Censo 2022. **Conferir no Atlas/PNUD antes
  de afirmar numa publicação que o de 2010 é o oficial mais recente.**
- **Atualização:** a coleta consulta a data de atualização de cada série e só baixa de novo se ela mudar (os ~2,4 MB de cada série
  só vêm quando há novidade). Se a fonte ganhar um ano novo, a checagem avisa que ela só conhece 1991, 2000 e 2010.
- **Se quebrar:** (1) "o Ipeadata não respondeu": repetir depois; (2) "colunas inesperadas": o Ipea mudou o formato — ver
  `https://www.ipeadata.gov.br/api/odata4/Metadados('ADH_IDHM')`; (3) refazer: apagar `data/interim/idhm_ipeadata.parquet`.

### Malha municipal oficial do IBGE (geobr)

- **Código:** `R/malha_municipal.R` (carga única, **manual**) · **Checagem:** `checks/checks_malha.R` · **Saída:** `data/malha_abc.geojson`
- **O que é:** os 7 municípios + uma feição `ABC` (união dos 7), em **WGS84** (padrão GeoJSON, RFC 7946), versão simplificada
  (~35 KB). Propriedades: `cod_ibge`, `municipio`, `area_km2` (calculada em SIRGAS 2000 / UTM 23S) e `ano_malha`.
- **Como gerar:** `Rscript R/malha_municipal.R` (ano de malha padrão 2024) ou `Rscript R/malha_municipal.R 2022`. Os dados vêm do
  pacote `geobr` (Ipea), que redistribui as malhas do IBGE. Só precisa refazer quando o IBGE publicar malha nova.
- **Por que fora do `run_all.R` e do `renv.lock`:** o `geobr` depende do `sf`, que precisa de bibliotecas de sistema (GDAL) que o
  runner do GitHub Actions não tem; incluí-los no `renv.lock` poderia quebrar a coleta mensal. Eles estão em
  `renv::settings$ignored.packages` (`renv/settings.json`). Para gerar de novo: `renv::install(c("sf", "geobr"))`.
  O `run_all.R` só confere que o arquivo versionado está íntegro (8 feições, coordenadas dentro do ABC, áreas coerentes) — usando
  apenas `jsonlite`.
- **Observações:** (1) o `geobr` 2.x usa o DuckDB e grava extensões em `~/.duckdb` (fora do projeto); (2) a simplificação do
  `geobr` pode deixar pequenas frestas entre municípios vizinhos — serve para mapas, **não para medir áreas** (por isso o
  `area_km2` vem da malha, com a ressalva de que difere em décimos de km² dos valores oficiais publicados pelo IBGE);
  (3) a área do ABC é de ~829 km².

### Fontes avaliadas e NÃO incorporadas (por enquanto)

**Saneamento (SNIS / SINISA)** — avaliado em 9/dez/2026; não há acesso automatizável confiável:

- **SNIS (1995–2022):** os dados antigos só saem pelo aplicativo "Série Histórica" (`app4.cidades.gov.br/serieHistorica`), uma
  interface web em várias etapas, com sessão e limite de exportação de ~1 milhão de células. Não há arquivo nem API estável.
- **SINISA (sucessor do SNIS):** só existe **uma edição**, a primeira coleta ("SINISA 2024", **ano de referência 2023**), em
  planilhas XLSX no portal do Ministério das Cidades. O download funciona (por `GET`), mas os nomes dos arquivos mudam a cada
  retificação (ex.: `..._Retificacao3.xlsx`, `..._RetificacaoV2_Joinville.xlsx`, `SINISA_ESGOTO_Planilhas_2023_v2.zip`), então
  uma rotina mensal quebraria sem aviso. Além disso, o Ministério alerta que SINISA e SNIS **não são totalmente comparáveis**
  (mudou a metodologia de coleta).
- **Alternativas:** (a) baixar à mão as planilhas do SINISA 2023 (Água e Esgoto, "Base Municipal") e carregar como carga única,
  documentando a edição; (b) Base dos Dados (`br_mdr_snis`), que exige conta Google/BigQuery (não é "sem credencial"); (c) esperar
  o SINISA publicar uma segunda edição com endereço estável. Indicadores de interesse: IN055 (atendimento total de água),
  IN056 (atendimento com coleta de esgoto), IN046/IN049 (tratamento de esgoto e perdas na distribuição — **confirmar os códigos
  no glossário oficial**: as fontes divergem sobre qual é qual).

### (próximas fontes: Senatran, ICMS)

---

## Créditos

Código e documentação do pipeline escritos pelo **Claude (Anthropic)**, em colaboração com
Ricardo (UFABC).
