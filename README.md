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

`cod_ibge` · `municipio` · `data` (1º dia do período) · `frequencia` (mensal/trimestral/anual) ·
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

### Ampliar o recorte para outros municípios (frente 3 — grupo de controle)

Por padrão só os 7 municípios do ABC têm detalhe. Para incluir outros (ex.: municípios de
controle ou a RMSP sem a capital), acrescente os códigos de 6 dígitos em `municipios_detalhe()`
(`R/utils.R`) e refaça a coleta. Cuidado com o tamanho: cada município a mais acrescenta ~22 seções
× todos os meses ao parquet.

### (próximas fontes: ESTBAN, Comex Stat, Siconfi, PIB dos Municípios, Senatran, ICMS)

---

## Créditos

Código e documentação do pipeline escritos pelo **Claude (Anthropic)**, em colaboração com
Ricardo (UFABC).
