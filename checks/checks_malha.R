# ==============================================================================
# checks/checks_malha.R — sanidade do GeoJSON da malha (data/malha_abc.geojson)
# Usa só jsonlite (o sf não está disponível no GitHub Actions).
#
# Código escrito pelo Claude (Anthropic) a pedido de Ricardo (UFABC).
# ==============================================================================

source("R/utils.R")

#' @return list(falhas = <chr>, avisos = <chr>)
checar_malha <- function(caminho = "data/malha_abc.geojson") {
  if (!file.exists(caminho)) return(list(falhas = paste("Arquivo não encontrado:", caminho), avisos = character()))
  falhas <- character(); avisos <- character()
  g <- tryCatch(jsonlite::fromJSON(caminho, simplifyVector = FALSE), error = function(e) NULL)
  if (is.null(g) || !identical(g$type, "FeatureCollection")) return(list(falhas = "GeoJSON ilegível ou não é FeatureCollection.", avisos = avisos))
  f <- g$features
  p <- do.call(rbind, lapply(f, function(x) data.frame(cod_ibge = x$properties$cod_ibge, municipio = x$properties$municipio,
                                                        area_km2 = x$properties$area_km2, ano_malha = x$properties$ano_malha,
                                                        tipo = x$geometry$type, stringsAsFactors = FALSE)))
  esperado <- c(municipios_abc()$cod_ibge, "ABC")
  if (!setequal(p$cod_ibge, esperado) || anyDuplicated(p$cod_ibge)) falhas <- c(falhas, "A malha não tem exatamente os 7 municípios + ABC.")
  if (!all(p$tipo %in% c("Polygon", "MultiPolygon"))) falhas <- c(falhas, "Há feições que não são polígonos.")
  if (any(is.na(p$area_km2) | p$area_km2 <= 0)) falhas <- c(falhas, "Área ausente ou não positiva.")
  # coordenadas: todas dentro da região do ABC (lon, lat em WGS84)
  xy <- unlist(lapply(f, function(x) unlist(x$geometry$coordinates)))
  lon <- xy[seq(1, length(xy), by = 2)]; lat <- xy[seq(2, length(xy), by = 2)]
  if (any(lon < -47.2 | lon > -46.0 | lat < -24.2 | lat > -23.4)) falhas <- c(falhas, "Coordenadas fora da região do ABC (ordem lon/lat ou CRS errado?).")
  s <- sum(p$area_km2[p$cod_ibge != "ABC"]); a <- p$area_km2[p$cod_ibge == "ABC"]
  if (length(a) == 1 && abs(a - s) > 0.05 * s) falhas <- c(falhas, "Área do ABC difere da soma dos 7 em mais de 5%.")
  if (length(unique(p$ano_malha)) != 1) falhas <- c(falhas, "Anos de malha diferentes entre feições.")
  list(falhas = falhas, avisos = avisos)
}
