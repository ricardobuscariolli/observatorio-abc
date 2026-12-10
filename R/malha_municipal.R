# ==============================================================================
# R/malha_municipal.R — malha municipal oficial do IBGE (7 municípios do ABC + contorno do ABC)
#
# CARGA ÚNICA, MANUAL (não roda no run_all.R nem no GitHub Actions):
#   Rscript R/malha_municipal.R            # usa o ano de malha padrão (MALHA_ANO)
#   Rscript R/malha_municipal.R 2022       # outro ano de referência da malha
#
# Por quê manual: o pacote geobr depende do sf, que precisa de bibliotecas de sistema (GDAL)
# ausentes no runner do GitHub Actions. Por isso geobr e sf ficam FORA do renv.lock
# (renv::settings$ignored.packages) e o GeoJSON gerado é versionado em data/.
# A malha só muda quando o IBGE republica (Censo ou novo ano de referência).
#
# Fonte: geobr (Ipea) -> malhas municipais do IBGE, versão simplificada (simplified = TRUE).
# Saída: data/malha_abc.geojson (WGS84/EPSG:4326, padrão GeoJSON), com as propriedades
#   cod_ibge, municipio, area_km2, ano_malha; mais uma feição "ABC" (união dos 7).
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

MALHA_ANO   <- 2024L
MALHA_SAIDA <- "data/malha_abc.geojson"

gerar_malha <- function(ano = MALHA_ANO, saida = MALHA_SAIDA) {
  for (p in c("geobr", "sf")) if (!requireNamespace(p, quietly = TRUE)) stop("Instale o pacote '", p, "': renv::install('", p, "')")
  suppressPackageStartupMessages(library(sf))
  source("R/utils.R")
  muni <- municipios_abc()

  m <- geobr::read_municipality(year = ano, code_muni = as.numeric(muni$cod_ibge), simplified = TRUE, showProgress = FALSE)
  if (nrow(m) != 7 || !setequal(as.character(m$code_muni), muni$cod_ibge)) stop("A malha não trouxe exatamente os 7 municípios do ABC.")
  m <- st_make_valid(m)
  area_km2 <- as.numeric(st_area(st_transform(m, 31983))) / 1e6          # SIRGAS 2000 / UTM 23S
  g <- st_transform(m, 4326)

  abc <- st_union(st_transform(g, 31983)) |> st_make_valid() |> st_transform(4326)
  feicoes <- rbind(
    st_sf(cod_ibge = as.character(g$code_muni), municipio = muni$municipio[match(as.character(g$code_muni), muni$cod_ibge)],
          area_km2 = round(area_km2, 2), ano_malha = ano, geometry = st_geometry(g)),
    st_sf(cod_ibge = "ABC", municipio = "Grande ABC (7 municípios)", area_km2 = round(sum(area_km2), 2), ano_malha = ano, geometry = abc)
  )

  # --- validações (param o script se algo estiver errado)
  if (any(!st_is_valid(feicoes))) stop("Há geometrias inválidas.")
  if (any(!st_geometry_type(feicoes) %in% c("POLYGON", "MULTIPOLYGON"))) stop("Há feições que não são polígonos.")
  bb <- st_bbox(feicoes)
  if (bb["xmin"] < -47.2 || bb["xmax"] > -46.0 || bb["ymin"] < -24.2 || bb["ymax"] > -23.4) stop("Caixa geográfica fora da região do ABC: ", paste(round(bb, 3), collapse = ", "))
  if (sum(area_km2) < 700 || sum(area_km2) > 950) stop("Área total do ABC implausível: ", round(sum(area_km2)), " km2.")
  if (abs(as.numeric(st_area(st_transform(abc, 31983))) / 1e6 - sum(area_km2)) > 0.05 * sum(area_km2)) stop("União do ABC difere da soma dos municípios em mais de 5%.")

  dir.create(dirname(saida), recursive = TRUE, showWarnings = FALSE)
  unlink(saida)
  st_write(feicoes, saida, driver = "GeoJSON", layer_options = c("COORDINATE_PRECISION=5", "RFC7946=YES"), quiet = TRUE)
  cat(sprintf("Gravado %s: %d feições, %.0f KB, malha IBGE %d, área do ABC %.0f km2.\n", saida, nrow(feicoes), file.size(saida) / 1024, ano, sum(area_km2)))
  invisible(feicoes)
}

if (sys.nframe() == 0) {                          # chamado via Rscript
  a <- commandArgs(trailingOnly = TRUE)
  gerar_malha(if (length(a) >= 1) as.integer(a[1]) else MALHA_ANO)
}
