# ============================================================
# ANALISIS EXPLORATORIO WINE QUALITY - R
# Contraste del analisis realizado previamente en Python
# ============================================================

options(stringsAsFactors = FALSE)

# ============================================================
# 1. RUTAS
# ============================================================

buscar_raiz <- function() {
  candidatos <- c(
    getwd(),
    normalizePath(file.path(getwd(), ".."), mustWork = FALSE),
    normalizePath(file.path(getwd(), "../.."), mustWork = FALSE)
  )

  for (ruta in candidatos) {
    if (
      file.exists(file.path(ruta, "README.md")) &&
      dir.exists(file.path(ruta, "datos")) &&
      dir.exists(file.path(ruta, "src"))
    ) {
      return(normalizePath(ruta))
    }
  }

  stop("No se ha podido localizar la raiz de curso_ia")
}

RAIZ <- buscar_raiz()

DATASET <- file.path(
  RAIZ,
  "datos",
  "processed",
  "wine",
  "winequality_procesado.csv"
)

SALIDA <- file.path(
  RAIZ,
  "salidas",
  "wine",
  "r"
)

CSV_DIR <- file.path(SALIDA, "csv")
GRAFICOS_DIR <- file.path(SALIDA, "graficos")
JSON_DIR <- file.path(SALIDA, "json")
LOG_DIR <- file.path(SALIDA, "logs")

dir.create(CSV_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(GRAFICOS_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(JSON_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(LOG_DIR, recursive = TRUE, showWarnings = FALSE)

LOG_FILE <- file.path(
  LOG_DIR,
  "01_analizar_wine_r.log"
)

if (file.exists(LOG_FILE)) {
  file.remove(LOG_FILE)
}


# ============================================================
# 2. FUNCION LOG
# ============================================================

log_msg <- function(...) {

  texto <- paste(..., collapse = " ")

  cat(texto, "\n")

  cat(
    texto,
    "\n",
    file = LOG_FILE,
    append = TRUE
  )
}


# ============================================================
# 3. DEPENDENCIAS
# ============================================================

paquetes <- c(
  "ggplot2",
  "jsonlite"
)

faltantes <- paquetes[
  !vapply(
    paquetes,
    requireNamespace,
    quietly = TRUE,
    FUN.VALUE = logical(1)
  )
]

if (length(faltantes) > 0) {

  log_msg(
    "ERROR: faltan paquetes R:",
    paste(faltantes, collapse = ", ")
  )

  log_msg("")
  log_msg("Instalalos con:")
  log_msg(
    sprintf(
      'install.packages(c("%s"))',
      paste(faltantes, collapse = '", "')
    )
  )

  quit(status = 1)
}

library(ggplot2)


# ============================================================
# 4. FUNCION GUARDAR GRAFICO
# ============================================================

guardar_grafico <- function(
  grafico,
  nombre,
  ancho = 10,
  alto = 6
) {

  png_file <- file.path(
    GRAFICOS_DIR,
    paste0(nombre, ".png")
  )

  pdf_file <- file.path(
    GRAFICOS_DIR,
    paste0(nombre, ".pdf")
  )

  ggsave(
    filename = png_file,
    plot = grafico,
    width = ancho,
    height = alto,
    dpi = 180
  )

  ggsave(
    filename = pdf_file,
    plot = grafico,
    width = ancho,
    height = alto,
    device = cairo_pdf
  )

  log_msg(
    "Grafico:",
    file.path(
      "salidas/wine/r/graficos",
      basename(png_file)
    )
  )

  log_msg(
    "Grafico:",
    file.path(
      "salidas/wine/r/graficos",
      basename(pdf_file)
    )
  )
}


# ============================================================
# 5. CARGA
# ============================================================

log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "ANALISIS EXPLORATORIO WINE QUALITY - R"
)

log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "Inicio:",
  format(Sys.time(), "%Y-%m-%dT%H:%M:%S")
)

log_msg("Repositorio:", RAIZ)
log_msg("Dataset:", DATASET)
log_msg("")


if (!file.exists(DATASET)) {

  log_msg(
    "ERROR: no existe el dataset procesado."
  )

  quit(status = 1)
}


wine <- read.csv(
  DATASET,
  check.names = FALSE
)


# ============================================================
# 6. VALIDACION BASICA
# ============================================================

columnas_obligatorias <- c(
  "tipo_vino",
  "fixed acidity",
  "volatile acidity",
  "citric acid",
  "residual sugar",
  "chlorides",
  "free sulfur dioxide",
  "total sulfur dioxide",
  "density",
  "pH",
  "sulphates",
  "alcohol",
  "quality"
)

faltan_columnas <- setdiff(
  columnas_obligatorias,
  names(wine)
)

if (length(faltan_columnas) > 0) {

  log_msg(
    "ERROR: faltan columnas:",
    paste(faltan_columnas, collapse = ", ")
  )

  quit(status = 1)
}


log_msg(
  "Dimensiones:",
  nrow(wine),
  "x",
  ncol(wine)
)

log_msg(
  "Nulos:",
  sum(is.na(wine))
)

log_msg(
  "Duplicados completos:",
  sum(duplicated(wine))
)

log_msg("")


# ============================================================
# 7. DESCRIPTIVOS
# ============================================================

variables_numericas <- names(
  wine[
    vapply(
      wine,
      is.numeric,
      logical(1)
    )
  ]
)

descriptivos_lista <- list()
contador <- 1L

for (
  tipo in sort(unique(wine$tipo_vino))
) {

  grupo <- wine[
    wine$tipo_vino == tipo,
    ,
    drop = FALSE
  ]

  for (
    variable in variables_numericas
  ) {

    x <- grupo[[variable]]

    descriptivos_lista[[contador]] <- data.frame(
      tipo_vino = tipo,
      variable = variable,
      n = sum(!is.na(x)),
      media = mean(x, na.rm = TRUE),
      mediana = median(x, na.rm = TRUE),
      desv_std = sd(x, na.rm = TRUE),
      minimo = min(x, na.rm = TRUE),
      q1 = as.numeric(
        quantile(
          x,
          0.25,
          na.rm = TRUE
        )
      ),
      q3 = as.numeric(
        quantile(
          x,
          0.75,
          na.rm = TRUE
        )
      ),
      maximo = max(x, na.rm = TRUE),
      stringsAsFactors = FALSE
    )

    contador <- contador + 1L
  }
}

descriptivos <- do.call(
  rbind,
  descriptivos_lista
)

write.csv(
  descriptivos,
  file.path(
    CSV_DIR,
    "01_descriptivos_por_tipo_vino_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 8. DISTRIBUCION QUALITY
# ============================================================

distribucion <- as.data.frame(
  table(
    wine$tipo_vino,
    wine$quality
  ),
  stringsAsFactors = FALSE
)

names(distribucion) <- c(
  "tipo_vino",
  "quality",
  "registros"
)

distribucion$quality <- as.integer(
  as.character(distribucion$quality)
)

distribucion <- distribucion[
  distribucion$registros > 0,
]

distribucion$porcentaje_tipo <- ave(
  distribucion$registros,
  distribucion$tipo_vino,
  FUN = function(x) {
    round(
      x / sum(x) * 100,
      2
    )
  }
)

write.csv(
  distribucion,
  file.path(
    CSV_DIR,
    "02_distribucion_quality_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 9. CORRELACIONES CON QUALITY
# ============================================================

variables_predictoras <- setdiff(
  variables_numericas,
  "quality"
)

corr_lista <- list()
contador <- 1L

for (
  tipo in sort(unique(wine$tipo_vino))
) {

  grupo <- wine[
    wine$tipo_vino == tipo,
    ,
    drop = FALSE
  ]

  for (
    variable in variables_predictoras
  ) {

    valor <- cor(
      grupo[[variable]],
      grupo$quality,
      use = "complete.obs",
      method = "pearson"
    )

    corr_lista[[contador]] <- data.frame(
      tipo_vino = tipo,
      variable = variable,
      correlacion_quality = valor,
      correlacion_absoluta = abs(valor),
      stringsAsFactors = FALSE
    )

    contador <- contador + 1L
  }
}

correlaciones <- do.call(
  rbind,
  corr_lista
)

correlaciones <- correlaciones[
  order(
    correlaciones$tipo_vino,
    -correlaciones$correlacion_absoluta
  ),
]

write.csv(
  correlaciones,
  file.path(
    CSV_DIR,
    "03_correlaciones_quality_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 10. MATRIZ CORRELACION
# ============================================================

matriz_cor <- cor(
  wine[
    variables_numericas
  ],
  use = "complete.obs"
)

write.csv(
  matriz_cor,
  file.path(
    CSV_DIR,
    "04_correlacion_variables_r.csv"
  ),
  row.names = TRUE
)


# ============================================================
# 11. MEDIAS POR QUALITY
# ============================================================

medias <- aggregate(
  wine[
    variables_predictoras
  ],
  by = list(
    tipo_vino = wine$tipo_vino,
    quality = wine$quality
  ),
  FUN = mean,
  na.rm = TRUE
)

write.csv(
  medias,
  file.path(
    CSV_DIR,
    "05_medias_por_quality_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 12. RESUMEN
# ============================================================

resumen_lista <- list()

tipos <- sort(
  unique(wine$tipo_vino)
)

for (
  i in seq_along(tipos)
) {

  tipo <- tipos[i]

  grupo <- wine[
    wine$tipo_vino == tipo,
    ,
    drop = FALSE
  ]

  corr_tipo <- correlaciones[
    correlaciones$tipo_vino == tipo,
    ,
    drop = FALSE
  ]

  corr_tipo <- corr_tipo[
    order(
      -corr_tipo$correlacion_absoluta
    ),
  ]

  mejor <- corr_tipo[1, ]

  resumen_lista[[i]] <- data.frame(
    tipo_vino = tipo,
    registros = nrow(grupo),
    quality_media = mean(
      grupo$quality
    ),
    quality_mediana = median(
      grupo$quality
    ),
    alcohol_medio = mean(
      grupo$alcohol
    ),
    variable_mayor_relacion_quality =
      mejor$variable,
    correlacion =
      mejor$correlacion_quality,
    stringsAsFactors = FALSE
  )
}

resumen <- do.call(
  rbind,
  resumen_lista
)

write.csv(
  resumen,
  file.path(
    CSV_DIR,
    "06_resumen_eda_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 13. GRAFICO QUALITY
# ============================================================

g1 <- ggplot(
  wine,
  aes(
    x = factor(quality),
    fill = tipo_vino
  )
) +
  geom_bar(
    position = "dodge"
  ) +
  labs(
    title =
      "Distribucion de calidad por tipo de vino",
    x = "Quality",
    y = "Numero de registros",
    fill = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(
  g1,
  "01_distribucion_quality_r"
)


# ============================================================
# 14. ALCOHOL VS QUALITY
# ============================================================

g2 <- ggplot(
  wine,
  aes(
    x = alcohol,
    y = quality,
    color = tipo_vino
  )
) +
  geom_jitter(
    width = 0,
    height = 0.1,
    alpha = 0.20,
    size = 1.2
  ) +
  labs(
    title =
      "Relacion entre alcohol y calidad",
    x = "Alcohol",
    y = "Quality",
    color = "Tipo vino"
  ) +
  theme_minimal()

guardar_grafico(
  g2,
  "02_alcohol_vs_quality_r"
)


# ============================================================
# 15. BOXPLOT
# ============================================================

g3 <- ggplot(
  wine,
  aes(
    x = factor(quality),
    y = alcohol,
    fill = tipo_vino
  )
) +
  geom_boxplot(
    outlier.alpha = 0.35
  ) +
  facet_wrap(
    ~ tipo_vino
  ) +
  labs(
    title =
      "Distribucion de alcohol segun calidad",
    x = "Quality",
    y = "Alcohol",
    fill = "Tipo vino"
  ) +
  theme_minimal()

guardar_grafico(
  g3,
  "03_boxplot_alcohol_quality_r",
  12,
  6
)


# ============================================================
# 16. CORRELACIONES CON QUALITY
# ============================================================

g4 <- ggplot(
  correlaciones,
  aes(
    x = correlacion_quality,
    y = reorder(
      variable,
      correlacion_quality
    ),
    fill = correlacion_quality > 0
  )
) +
  geom_col() +
  facet_wrap(
    ~ tipo_vino,
    scales = "free_y"
  ) +
  geom_vline(
    xintercept = 0,
    linewidth = 0.5
  ) +
  labs(
    title =
      "Correlaciones de variables con quality",
    x = "Correlacion de Pearson",
    y = NULL
  ) +
  guides(
    fill = "none"
  ) +
  theme_minimal()

guardar_grafico(
  g4,
  "04_correlaciones_quality_r",
  13,
  7
)


# ============================================================
# 17. ACIDEZ VOLATIL
# ============================================================

acidez_quality <- aggregate(
  wine$`volatile acidity`,
  by = list(
    tipo_vino = wine$tipo_vino,
    quality = wine$quality
  ),
  FUN = mean
)

names(acidez_quality)[3] <-
  "volatile_acidity_media"

g5 <- ggplot(
  acidez_quality,
  aes(
    x = quality,
    y = volatile_acidity_media,
    color = tipo_vino
  )
) +
  geom_line(
    linewidth = 1
  ) +
  geom_point(
    size = 2
  ) +
  labs(
    title =
      "Acidez volatil media por nivel de calidad",
    x = "Quality",
    y = "Acidez volatil media",
    color = "Tipo vino"
  ) +
  theme_minimal()

guardar_grafico(
  g5,
  "05_acidez_volatil_quality_r"
)


# ============================================================
# 18. DENSIDAD VS QUALITY
# ============================================================

densidad_quality <- aggregate(
  wine$density,
  by = list(
    tipo_vino = wine$tipo_vino,
    quality = wine$quality
  ),
  FUN = mean
)

names(densidad_quality)[3] <-
  "density_media"

g6 <- ggplot(
  densidad_quality,
  aes(
    x = quality,
    y = density_media,
    color = tipo_vino
  )
) +
  geom_line(
    linewidth = 1
  ) +
  geom_point(
    size = 2
  ) +
  labs(
    title =
      "Densidad media por nivel de calidad",
    x = "Quality",
    y = "Densidad media",
    color = "Tipo vino"
  ) +
  theme_minimal()

guardar_grafico(
  g6,
  "06_densidad_quality_r"
)


# ============================================================
# 19. PANEL EDA
# ============================================================

# Construimos panel con base R para evitar depender
# de paquetes adicionales como patchwork/gridExtra.

panel_png <- file.path(
  GRAFICOS_DIR,
  "07_panel_eda_wine_r.png"
)

panel_pdf <- file.path(
  GRAFICOS_DIR,
  "07_panel_eda_wine_r.pdf"
)

crear_panel <- function(dispositivo) {

  par(
    mfrow = c(2, 2),
    mar = c(5, 4, 4, 2)
  )

  tabla_quality <- table(
    wine$quality,
    wine$tipo_vino
  )

  barplot(
    t(tabla_quality),
    beside = TRUE,
    col = c("firebrick3", "steelblue3"),
    main = "Distribucion de quality",
    xlab = "Quality",
    ylab = "Registros",
    legend.text = colnames(tabla_quality)
  )

  hist(
    wine$alcohol[
      wine$tipo_vino == "red"
    ],
    breaks = 30,
    col = rgb(1, 0, 0, 0.35),
    border = NA,
    main = "Distribucion de alcohol",
    xlab = "Alcohol"
  )

  hist(
    wine$alcohol[
      wine$tipo_vino == "white"
    ],
    breaks = 30,
    col = rgb(0, 0, 1, 0.30),
    border = NA,
    add = TRUE
  )

  legend(
    "topright",
    c("red", "white"),
    fill = c(
      rgb(1, 0, 0, 0.35),
      rgb(0, 0, 1, 0.30)
    )
  )

  plot(
    acidez_quality$quality[
      acidez_quality$tipo_vino == "red"
    ],
    acidez_quality$volatile_acidity_media[
      acidez_quality$tipo_vino == "red"
    ],
    type = "b",
    col = "firebrick3",
    pch = 19,
    xlab = "Quality",
    ylab = "Acidez volatil media",
    main = "Acidez volatil / quality"
  )

  lines(
    acidez_quality$quality[
      acidez_quality$tipo_vino == "white"
    ],
    acidez_quality$volatile_acidity_media[
      acidez_quality$tipo_vino == "white"
    ],
    type = "b",
    col = "steelblue3",
    pch = 19
  )

  corr_global <- cor(
    wine[
      variables_numericas
    ],
    use = "complete.obs"
  )[, "quality"]

  corr_global <- corr_global[
    names(corr_global) != "quality"
  ]

  corr_global <- sort(
    corr_global
  )

  barplot(
    corr_global,
    horiz = TRUE,
    las = 1,
    col = ifelse(
      corr_global < 0,
      "firebrick3",
      "steelblue3"
    ),
    main = "Correlacion global con quality",
    xlab = "Correlacion"
  )

  abline(
    v = 0,
    lwd = 1
  )
}


png(
  panel_png,
  width = 2200,
  height = 1700,
  res = 180
)

crear_panel("png")
dev.off()


cairo_pdf(
  panel_pdf,
  width = 12,
  height = 9
)

crear_panel("pdf")
dev.off()

log_msg(
  "Grafico:",
  "salidas/wine/r/graficos/07_panel_eda_wine_r.png"
)

log_msg(
  "Grafico:",
  "salidas/wine/r/graficos/07_panel_eda_wine_r.pdf"
)


# ============================================================
# 20. JSON
# ============================================================

corr_global <- cor(
  wine[
    variables_numericas
  ],
  use = "complete.obs"
)[, "quality"]

corr_global <- corr_global[
  names(corr_global) != "quality"
]

corr_ordenada <- corr_global[
  order(
    abs(corr_global),
    decreasing = TRUE
  )
]

resumen_json <- list(

  dataset = "Wine Quality",

  lenguaje = "R",

  fecha_ejecucion =
    format(
      Sys.time(),
      "%Y-%m-%dT%H:%M:%S"
    ),

  filas = nrow(wine),

  columnas = ncol(wine),

  nulos = sum(
    is.na(wine)
  ),

  duplicados_conservados =
    sum(
      duplicated(wine)
    ),

  tipos_vino =
    sort(
      unique(
        wine$tipo_vino
      )
    ),

  quality = list(
    minimo = min(wine$quality),
    maximo = max(wine$quality),
    media = mean(wine$quality),
    mediana = median(wine$quality)
  ),

  correlaciones_quality_globales =
    as.list(
      corr_ordenada
    )
)

jsonlite::write_json(
  resumen_json,
  file.path(
    JSON_DIR,
    "01_resumen_eda_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


# ============================================================
# 21. LOG HALLAZGOS
# ============================================================

log_msg("")
log_msg("RESUMEN POR TIPO")
log_msg("")

captura <- capture.output(
  print(
    resumen,
    row.names = FALSE
  )
)

for (linea in captura) {
  log_msg(linea)
}

log_msg("")
log_msg("TOP CORRELACIONES CON QUALITY")


for (tipo in tipos) {

  log_msg("")
  log_msg(toupper(tipo))

  tmp <- correlaciones[
    correlaciones$tipo_vino == tipo,
    c(
      "variable",
      "correlacion_quality"
    ),
    drop = FALSE
  ]

  tmp <- tmp[
    order(
      -abs(
        tmp$correlacion_quality
      )
    ),
    ,
    drop = FALSE
  ]

  tmp <- head(
    tmp,
    5
  )

  captura <- capture.output(
    print(
      tmp,
      row.names = FALSE
    )
  )

  for (linea in captura) {
    log_msg(linea)
  }
}


# ============================================================
# 22. VALIDACION CONTRA RESULTADOS ESPERADOS
# ============================================================

top_red <- correlaciones[
  correlaciones$tipo_vino == "red",
]

top_red <- top_red[
  order(
    -top_red$correlacion_absoluta
  ),
]

top_white <- correlaciones[
  correlaciones$tipo_vino == "white",
]

top_white <- top_white[
  order(
    -top_white$correlacion_absoluta
  ),
]

validaciones <- data.frame(

  comprobacion = c(
    "filas",
    "columnas",
    "nulos",
    "duplicados",
    "top_correlacion_red",
    "top_correlacion_white",
    "mediana_quality"
  ),

  resultado = c(
    as.character(nrow(wine)),
    as.character(ncol(wine)),
    as.character(sum(is.na(wine))),
    as.character(sum(duplicated(wine))),
    top_red$variable[1],
    top_white$variable[1],
    as.character(median(wine$quality))
  ),

  stringsAsFactors = FALSE
)

write.csv(
  validaciones,
  file.path(
    CSV_DIR,
    "07_validaciones_eda_r.csv"
  ),
  row.names = FALSE
)


log_msg("")
log_msg("VALIDACIONES")

captura <- capture.output(
  print(
    validaciones,
    row.names = FALSE
  )
)

for (linea in captura) {
  log_msg(linea)
}


# ============================================================
# FINAL
# ============================================================

log_msg("")
log_msg("ANALISIS R COMPLETADO")

log_msg(
  "CSV:",
  "salidas/wine/r/csv"
)

log_msg(
  "Graficos:",
  "salidas/wine/r/graficos"
)

log_msg(
  "JSON:",
  "salidas/wine/r/json"
)

log_msg(
  "Fin:",
  format(
    Sys.time(),
    "%Y-%m-%dT%H:%M:%S"
  )
)

log_msg(
  paste(rep("=", 72), collapse = "")
)
