#!/usr/bin/env Rscript

# ============================================================
# H4 - EXPLORACION EXHAUSTIVA WINE
# R / RStudio
#
# Consume las particiones congeladas por Python.
# NO recalcula train / validation / test.
# ============================================================


# ============================================================
# 1. PAQUETES
# ============================================================

paquetes <- c(
  "dplyr",
  "ggplot2",
  "jsonlite"
)

faltantes <- paquetes[
  !sapply(paquetes, requireNamespace, quietly = TRUE)
]

if (length(faltantes) > 0) {
  stop(
    paste(
      "Faltan paquetes:",
      paste(faltantes, collapse = ", ")
    )
  )
}

suppressPackageStartupMessages({
  library(dplyr)
  library(ggplot2)
  library(jsonlite)
})


# ============================================================
# 2. RUTAS
# ============================================================

args <- commandArgs(trailingOnly = FALSE)

file_arg <- grep(
  "^--file=",
  args,
  value = TRUE
)

if (length(file_arg) > 0) {

  script_path <- normalizePath(
    sub("^--file=", "", file_arg[1])
  )

  ROOT <- normalizePath(
    file.path(
      dirname(script_path),
      "..",
      ".."
    )
  )

} else {

  ROOT <- normalizePath(getwd())

  if (basename(ROOT) != "curso_ia") {
    stop(
      "Ejecuta desde la raiz de curso_ia."
    )
  }
}


DIR_DATOS <- file.path(
  ROOT,
  "datos",
  "processed",
  "wine"
)

DIR_BASE <- file.path(
  ROOT,
  "salidas",
  "wine",
  "r"
)

DIR_CSV <- file.path(
  DIR_BASE,
  "csv"
)

DIR_GRAFICOS <- file.path(
  DIR_BASE,
  "graficos"
)

DIR_JSON <- file.path(
  DIR_BASE,
  "json"
)

DIR_LOGS <- file.path(
  DIR_BASE,
  "logs"
)

for (directorio in c(
  DIR_CSV,
  DIR_GRAFICOS,
  DIR_JSON,
  DIR_LOGS
)) {
  dir.create(
    directorio,
    recursive = TRUE,
    showWarnings = FALSE
  )
}


# ============================================================
# 3. CONFIGURACION
# ============================================================

VARIABLES <- c(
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
  "alcohol"
)

PARTICIONES <- c(
  "train",
  "validation",
  "test"
)

COLORES <- c(
  train = "#1565C0",
  validation = "#F9A825",
  test = "#2E7D32"
)

RUTA_LOG <- file.path(
  DIR_LOGS,
  "03_explorar_h4_wine_r.log"
)


# ============================================================
# 4. LOG
# ============================================================

con_log <- file(
  RUTA_LOG,
  open = "wt",
  encoding = "UTF-8"
)

sink(
  con_log,
  split = TRUE
)

sink(
  con_log,
  type = "message",
  append = TRUE
)

on.exit({

  sink(type = "message")
  sink()
  close(con_log)

}, add = TRUE)


titulo <- function(texto) {

  linea <- paste(
    rep("=", 72),
    collapse = ""
  )

  cat(
    "\n",
    linea,
    "\n",
    texto,
    "\n",
    linea,
    "\n",
    sep = ""
  )
}


guardar_grafico <- function(
  grafico,
  nombre,
  ancho = 10,
  alto = 6
) {

  ggsave(
    file.path(
      DIR_GRAFICOS,
      paste0(nombre, ".png")
    ),
    grafico,
    width = ancho,
    height = alto,
    dpi = 160
  )

  ggsave(
    file.path(
      DIR_GRAFICOS,
      paste0(nombre, ".pdf")
    ),
    grafico,
    width = ancho,
    height = alto
  )

  cat(
    "Generado:",
    nombre,
    "\n"
  )
}


# ============================================================
# 5. CARGA
# ============================================================

titulo(
  "H4 - EXPLORACION EXHAUSTIVA WINE - R"
)

train <- read.csv(
  file.path(
    DIR_DATOS,
    "wine_train.csv"
  ),
  check.names = FALSE
)

validation <- read.csv(
  file.path(
    DIR_DATOS,
    "wine_validation.csv"
  ),
  check.names = FALSE
)

test <- read.csv(
  file.path(
    DIR_DATOS,
    "wine_test.csv"
  ),
  check.names = FALSE
)

train$particion <- "train"
validation$particion <- "validation"
test$particion <- "test"

completo <- bind_rows(
  train,
  validation,
  test
)

completo$particion <- factor(
  completo$particion,
  levels = PARTICIONES
)


cat(
  "TRAIN      :",
  nrow(train),
  "\n"
)

cat(
  "VALIDATION :",
  nrow(validation),
  "\n"
)

cat(
  "TEST       :",
  nrow(test),
  "\n"
)

cat(
  "TOTAL      :",
  nrow(completo),
  "\n"
)

if (nrow(completo) != 6497) {
  stop(
    "El total no coincide con 6497."
  )
}

if (
  length(unique(completo$wine_id))
  != 6497
) {
  stop(
    "Los wine_id no son unicos."
  )
}


# ============================================================
# 6. COMPROBACION ANTI-FUGA
# ============================================================

titulo(
  "1. VALIDACION ANTI-FUGA"
)

control_grupos <- completo %>%
  group_by(grupo_duplicado) %>%
  summarise(
    particiones = n_distinct(particion),
    .groups = "drop"
  )

grupos_con_fuga <- sum(
  control_grupos$particiones > 1
)

cat(
  "Grupos unicos:",
  nrow(control_grupos),
  "\n"
)

cat(
  "Grupos con fuga:",
  grupos_con_fuga,
  "\n"
)

if (grupos_con_fuga != 0) {
  stop(
    "Se ha detectado fuga entre particiones."
  )
}


# ============================================================
# 7. PERFIL GENERAL
# ============================================================

titulo(
  "2. PERFIL GENERAL"
)

resumen_general <- completo %>%
  group_by(particion) %>%
  summarise(
    filas = n(),
    porcentaje =
      round(
        n() / nrow(completo) * 100,
        4
      ),
    wine_id_unicos =
      n_distinct(wine_id),
    grupos_unicos =
      n_distinct(grupo_duplicado),
    quality_media =
      round(mean(quality), 4),
    quality_mediana =
      median(quality),
    quality_sd =
      round(sd(quality), 4),
    quality_min =
      min(quality),
    quality_max =
      max(quality),
    red =
      sum(tipo_vino == "red"),
    white =
      sum(tipo_vino == "white"),
    .groups = "drop"
  )

print(resumen_general)

write.csv(
  resumen_general,
  file.path(
    DIR_CSV,
    "11_resumen_general_particiones_h4_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 8. ESTADISTICOS DESCRIPTIVOS
# ============================================================

titulo(
  "3. ESTADISTICOS DESCRIPTIVOS"
)

estadisticos <- list()

indice <- 1

for (
  nombre_particion
  in PARTICIONES
) {

  datos <- completo[
    completo$particion ==
      nombre_particion,
  ]

  for (
    variable
    in c(VARIABLES, "quality")
  ) {

    x <- datos[[variable]]

    estadisticos[[indice]] <- data.frame(
      particion =
        nombre_particion,
      variable =
        variable,
      n =
        length(x),
      media =
        mean(x),
      mediana =
        median(x),
      sd =
        sd(x),
      min =
        min(x),
      q25 =
        as.numeric(
          quantile(x, 0.25)
        ),
      q75 =
        as.numeric(
          quantile(x, 0.75)
        ),
      max =
        max(x)
    )

    indice <- indice + 1
  }
}

estadisticos_df <- bind_rows(
  estadisticos
)

estadisticos_df$iqr <- (
  estadisticos_df$q75
  - estadisticos_df$q25
)

write.csv(
  estadisticos_df,
  file.path(
    DIR_CSV,
    "12_estadisticos_particiones_h4_r.csv"
  ),
  row.names = FALSE
)

print(
  head(
    estadisticos_df,
    15
  )
)


# ============================================================
# 9. DISTRIBUCION QUALITY
# ============================================================

titulo(
  "4. DISTRIBUCION QUALITY"
)

distribucion_quality <- completo %>%
  count(
    particion,
    tipo_vino,
    quality,
    name = "filas"
  ) %>%
  group_by(
    particion,
    tipo_vino
  ) %>%
  mutate(
    porcentaje =
      filas
      / sum(filas)
      * 100
  ) %>%
  ungroup()

write.csv(
  distribucion_quality,
  file.path(
    DIR_CSV,
    "13_distribucion_quality_h4_r.csv"
  ),
  row.names = FALSE
)

print(
  distribucion_quality
)


# ============================================================
# 10. CORRELACIONES
# ============================================================

titulo(
  "5. CORRELACIONES CON QUALITY"
)

correlaciones <- list()

indice <- 1

for (
  nombre_particion
  in PARTICIONES
) {

  datos <- completo[
    completo$particion ==
      nombre_particion,
  ]

  for (
    variable
    in VARIABLES
  ) {

    valor <- cor(
      datos[[variable]],
      datos$quality,
      use = "complete.obs"
    )

    correlaciones[[indice]] <- data.frame(
      particion =
        nombre_particion,
      variable =
        variable,
      correlacion_quality =
        valor,
      abs_correlacion_quality =
        abs(valor)
    )

    indice <- indice + 1
  }
}

correlaciones_df <- bind_rows(
  correlaciones
)

correlaciones_df <- correlaciones_df %>%
  arrange(
    particion,
    desc(
      abs_correlacion_quality
    )
  )

write.csv(
  correlaciones_df,
  file.path(
    DIR_CSV,
    "14_correlaciones_quality_h4_r.csv"
  ),
  row.names = FALSE
)

print(
  correlaciones_df
)


# ============================================================
# 11. CONTROL DE DERIVA
# ============================================================

titulo(
  "6. CONTROL DE DERIVA"
)

deriva <- list()

indice <- 1

for (
  variable
  in c(VARIABLES, "quality")
) {

  media_train <- mean(
    train[[variable]]
  )

  sd_train <- sd(
    train[[variable]]
  )

  for (
    nombre
    in c(
      "validation",
      "test"
    )
  ) {

    datos <- if (
      nombre == "validation"
    ) {
      validation
    } else {
      test
    }

    media_otro <- mean(
      datos[[variable]]
    )

    diferencia_std <- (
      media_otro - media_train
    ) / sd_train

    deriva[[indice]] <- data.frame(
      variable =
        variable,
      comparacion =
        paste0(
          nombre,
          "_vs_train"
        ),
      media_train =
        media_train,
      media_comparacion =
        media_otro,
      diferencia_std_train =
        diferencia_std,
      abs_diferencia_std_train =
        abs(diferencia_std)
    )

    indice <- indice + 1
  }
}

deriva_df <- bind_rows(
  deriva
) %>%
  arrange(
    desc(
      abs_diferencia_std_train
    )
  )

write.csv(
  deriva_df,
  file.path(
    DIR_CSV,
    "15_control_deriva_h4_r.csv"
  ),
  row.names = FALSE
)

print(
  deriva_df
)


# ============================================================
# 12. OUTLIERS IQR
# ============================================================

titulo(
  "7. OUTLIERS IQR"
)

outliers <- list()

indice <- 1

for (
  nombre_particion
  in PARTICIONES
) {

  datos <- completo[
    completo$particion ==
      nombre_particion,
  ]

  for (
    variable
    in VARIABLES
  ) {

    x <- datos[[variable]]

    q1 <- as.numeric(
      quantile(
        x,
        0.25
      )
    )

    q3 <- as.numeric(
      quantile(
        x,
        0.75
      )
    )

    iqr <- q3 - q1

    inferior <- q1 - 1.5 * iqr
    superior <- q3 + 1.5 * iqr

    n_outliers <- sum(
      x < inferior
      |
      x > superior
    )

    outliers[[indice]] <- data.frame(
      particion =
        nombre_particion,
      variable =
        variable,
      q1 =
        q1,
      q3 =
        q3,
      iqr =
        iqr,
      limite_inferior =
        inferior,
      limite_superior =
        superior,
      outliers =
        n_outliers,
      porcentaje_outliers =
        n_outliers
        / length(x)
        * 100
    )

    indice <- indice + 1
  }
}

outliers_df <- bind_rows(
  outliers
)

write.csv(
  outliers_df,
  file.path(
    DIR_CSV,
    "16_outliers_h4_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 13. GRAFICO 09 - QUALITY
# ============================================================

titulo(
  "8. GENERANDO GRAFICOS"
)

g09 <- ggplot(
  completo,
  aes(
    x = factor(quality),
    fill = particion
  )
) +
  geom_bar(
    position = "fill"
  ) +
  scale_y_continuous(
    labels = function(x) {
      paste0(
        round(x * 100),
        "%"
      )
    }
  ) +
  scale_fill_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Distribucion relativa de quality",
    x = "Quality",
    y = "Proporcion",
    fill = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g09,
  "09_distribucion_quality_particiones_h4_r"
)


# ============================================================
# 14. GRAFICO 10 - QUALITY POR TIPO
# ============================================================

g10 <- ggplot(
  distribucion_quality,
  aes(
    x = quality,
    y = porcentaje,
    color = particion,
    group = particion
  )
) +
  geom_line(
    linewidth = 1
  ) +
  geom_point(
    size = 2
  ) +
  facet_wrap(
    ~ tipo_vino
  ) +
  scale_color_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Quality por tipo de vino",
    x = "Quality",
    y = "Porcentaje",
    color = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g10,
  "10_quality_tipo_vino_particiones_h4_r"
)


# ============================================================
# 15. FORMATO LARGO
# ============================================================

datos_largos <- bind_rows(
  lapply(
    VARIABLES,
    function(variable) {

      data.frame(
        particion =
          completo$particion,
        tipo_vino =
          completo$tipo_vino,
        quality =
          completo$quality,
        variable =
          variable,
        valor =
          completo[[variable]]
      )
    }
  )
)


# ============================================================
# 16. GRAFICO 11 - HISTOGRAMAS
# ============================================================

g11 <- ggplot(
  datos_largos,
  aes(
    x = valor,
    fill = particion
  )
) +
  geom_histogram(
    bins = 30,
    alpha = 0.40,
    position = "identity"
  ) +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  scale_fill_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Histogramas por particion",
    x = NULL,
    y = "Frecuencia",
    fill = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g11,
  "11_histogramas_variables_particiones_h4_r",
  15,
  16
)


# ============================================================
# 17. GRAFICO 12 - DENSIDADES
# ============================================================

g12 <- ggplot(
  datos_largos,
  aes(
    x = valor,
    color = particion
  )
) +
  geom_density(
    linewidth = 0.8
  ) +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  scale_color_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Densidades por particion",
    x = NULL,
    y = "Densidad",
    color = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g12,
  "12_densidades_variables_particiones_h4_r",
  15,
  16
)


# ============================================================
# 18. GRAFICO 13 - BOXPLOTS PARTICION
# ============================================================

g13 <- ggplot(
  datos_largos,
  aes(
    x = particion,
    y = valor,
    fill = particion
  )
) +
  geom_boxplot(
    outlier.shape = NA
  ) +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  scale_fill_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Boxplots por particion",
    x = "Particion",
    y = NULL
  ) +
  theme_minimal() +
  theme(
    legend.position = "none"
  )

guardar_grafico(
  g13,
  "13_boxplots_variables_particiones_h4_r",
  15,
  16
)


# ============================================================
# 19. GRAFICO 14 - BOXPLOTS QUALITY
# ============================================================

g14 <- ggplot(
  datos_largos,
  aes(
    x = factor(quality),
    y = valor
  )
) +
  geom_boxplot(
    outlier.shape = NA,
    fill = "#4472C4"
  ) +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  labs(
    title =
      "H4 - Variables por quality",
    x = "Quality",
    y = NULL
  ) +
  theme_minimal()

guardar_grafico(
  g14,
  "14_boxplots_variables_quality_h4_r",
  15,
  16
)


# ============================================================
# 20. GRAFICO 15 - RED / WHITE
# ============================================================

g15 <- ggplot(
  datos_largos,
  aes(
    x = tipo_vino,
    y = valor,
    fill = tipo_vino
  )
) +
  geom_boxplot(
    outlier.shape = NA
  ) +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  scale_fill_manual(
    values = c(
      red = "#B71C1C",
      white = "#D4AF37"
    )
  ) +
  labs(
    title =
      "H4 - Comparacion red / white",
    x = "Tipo de vino",
    y = NULL
  ) +
  theme_minimal() +
  theme(
    legend.position = "none"
  )

guardar_grafico(
  g15,
  "15_boxplots_variables_tipo_vino_h4_r",
  15,
  16
)


# ============================================================
# 21. GRAFICO 16 - MEDIAS POR QUALITY
# ============================================================

medias_quality <- datos_largos %>%
  group_by(
    particion,
    quality,
    variable
  ) %>%
  summarise(
    media = mean(valor),
    .groups = "drop"
  )

g16 <- ggplot(
  medias_quality,
  aes(
    x = quality,
    y = media,
    color = particion,
    group = particion
  )
) +
  geom_line() +
  geom_point() +
  facet_wrap(
    ~ variable,
    scales = "free",
    ncol = 3
  ) +
  scale_color_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Medias por quality y particion",
    x = "Quality",
    y = "Media",
    color = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g16,
  "16_medias_variables_quality_particiones_h4_r",
  15,
  16
)


# ============================================================
# 22. GRAFICO 17 - SCATTER QUALITY
# ============================================================

set.seed(42)

g17 <- ggplot(
  datos_largos,
  aes(
    x = valor,
    y = quality,
    color = particion
  )
) +
  geom_jitter(
    height = 0.08,
    width = 0,
    alpha = 0.12,
    size = 0.6
  ) +
  facet_wrap(
    ~ variable,
    scales = "free_x",
    ncol = 3
  ) +
  scale_color_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Predictores frente a quality",
    x = NULL,
    y = "Quality",
    color = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g17,
  "17_scatter_variables_quality_h4_r",
  15,
  16
)


# ============================================================
# 23. GRAFICO 18 - CORRELACIONES
# ============================================================

matriz_train <- cor(
  train[
    c(
      VARIABLES,
      "quality"
    )
  ]
)

cor_long <- as.data.frame(
  as.table(
    matriz_train
  )
)

names(cor_long) <- c(
  "variable_x",
  "variable_y",
  "correlacion"
)

g18 <- ggplot(
  cor_long,
  aes(
    x = variable_x,
    y = variable_y,
    fill = correlacion
  )
) +
  geom_tile() +
  scale_fill_gradient2(
    low = "#B71C1C",
    mid = "white",
    high = "#1565C0",
    midpoint = 0,
    limits = c(-1, 1)
  ) +
  labs(
    title =
      "H4 - Matriz de correlacion TRAIN",
    x = NULL,
    y = NULL,
    fill = "r"
  ) +
  theme_minimal() +
  theme(
    axis.text.x = element_text(
      angle = 90,
      hjust = 1
    )
  )

guardar_grafico(
  g18,
  "18_matriz_correlacion_train_h4_r",
  10,
  9
)


# ============================================================
# 24. GRAFICO 19 - RANKING CORRELACIONES
# ============================================================

ranking_train <- correlaciones_df %>%
  filter(
    particion == "train"
  ) %>%
  arrange(
    correlacion_quality
  )

g19 <- ggplot(
  ranking_train,
  aes(
    x = reorder(
      variable,
      correlacion_quality
    ),
    y = correlacion_quality,
    fill = correlacion_quality > 0
  )
) +
  geom_col() +
  coord_flip() +
  scale_fill_manual(
    values = c(
      "TRUE" = "#2E7D32",
      "FALSE" = "#C62828"
    ),
    guide = "none"
  ) +
  labs(
    title =
      "H4 - Correlacion con quality en TRAIN",
    x = NULL,
    y = "Correlacion"
  ) +
  theme_minimal()

guardar_grafico(
  g19,
  "19_ranking_correlaciones_quality_train_h4_r"
)


# ============================================================
# 25. GRAFICO 20 - DERIVA
# ============================================================

g20 <- ggplot(
  deriva_df,
  aes(
    x = reorder(
      variable,
      abs_diferencia_std_train
    ),
    y = diferencia_std_train,
    fill = comparacion
  )
) +
  geom_col(
    position = "dodge"
  ) +
  coord_flip() +
  geom_hline(
    yintercept = c(
      -0.1,
      0.1
    ),
    linetype = "dashed",
    color = "red"
  ) +
  labs(
    title =
      "H4 - Control de deriva",
    x = NULL,
    y =
      "Diferencia en desviaciones estandar TRAIN",
    fill = "Comparacion"
  ) +
  theme_minimal()

guardar_grafico(
  g20,
  "20_control_deriva_particiones_h4_r",
  11,
  8
)


# ============================================================
# 26. GRAFICO 21 - OUTLIERS
# ============================================================

g21 <- ggplot(
  outliers_df,
  aes(
    x = reorder(
      variable,
      porcentaje_outliers
    ),
    y = porcentaje_outliers,
    fill = particion
  )
) +
  geom_col(
    position = "dodge"
  ) +
  coord_flip() +
  scale_fill_manual(
    values = COLORES
  ) +
  labs(
    title =
      "H4 - Outliers IQR por particion",
    x = NULL,
    y = "% outliers",
    fill = "Particion"
  ) +
  theme_minimal()

guardar_grafico(
  g21,
  "21_outliers_iqr_particiones_h4_r",
  11,
  8
)


# ============================================================
# 27. GRAFICO 22 - PANEL EJECUTIVO
# ============================================================

# Panel compacto en una sola figura:
# tamaño, quality, correlaciones y deriva.

png(
  file.path(
    DIR_GRAFICOS,
    "22_panel_ejecutivo_h4_wine_r.png"
  ),
  width = 1800,
  height = 1200,
  res = 150
)

par(
  mfrow = c(2, 2),
  mar = c(5, 5, 4, 2)
)

barplot(
  resumen_general$filas,
  names.arg =
    resumen_general$particion,
  col =
    COLORES[
      as.character(
        resumen_general$particion
      )
    ],
  main =
    "Filas por particion",
  ylab =
    "Filas"
)

tabla_quality <- table(
  completo$quality,
  completo$particion
)

matplot(
  as.numeric(
    rownames(tabla_quality)
  ),
  prop.table(
    tabla_quality,
    2
  ) * 100,
  type = "b",
  pch = 19,
  lty = 1,
  col = COLORES,
  xlab = "Quality",
  ylab = "%",
  main =
    "Distribucion de quality"
)

legend(
  "topright",
  legend = PARTICIONES,
  col = COLORES,
  lty = 1,
  pch = 19,
  cex = 0.8
)

top_cor <- ranking_train %>%
  arrange(
    desc(
      abs_correlacion_quality
    )
  ) %>%
  slice_head(
    n = 6
  ) %>%
  arrange(
    correlacion_quality
  )

barplot(
  top_cor$correlacion_quality,
  names.arg =
    top_cor$variable,
  horiz = TRUE,
  las = 1,
  col = ifelse(
    top_cor$correlacion_quality > 0,
    "#2E7D32",
    "#C62828"
  ),
  main =
    "Correlaciones con quality",
  xlab = "r"
)

top_deriva <- deriva_df %>%
  arrange(
    desc(
      abs_diferencia_std_train
    )
  ) %>%
  slice_head(
    n = 8
  ) %>%
  arrange(
    abs_diferencia_std_train
  )

barplot(
  top_deriva$abs_diferencia_std_train,
  names.arg =
    paste(
      top_deriva$variable,
      top_deriva$comparacion,
      sep = " | "
    ),
  horiz = TRUE,
  las = 1,
  col = "#6A1B9A",
  main =
    "Mayores diferencias",
  xlab =
    "Desviaciones estandar TRAIN"
)

dev.off()


pdf(
  file.path(
    DIR_GRAFICOS,
    "22_panel_ejecutivo_h4_wine_r.pdf"
  ),
  width = 12,
  height = 8
)

par(
  mfrow = c(2, 2),
  mar = c(5, 5, 4, 2)
)

barplot(
  resumen_general$filas,
  names.arg =
    resumen_general$particion,
  col =
    COLORES[
      as.character(
        resumen_general$particion
      )
    ],
  main =
    "Filas por particion",
  ylab =
    "Filas"
)

matplot(
  as.numeric(
    rownames(tabla_quality)
  ),
  prop.table(
    tabla_quality,
    2
  ) * 100,
  type = "b",
  pch = 19,
  lty = 1,
  col = COLORES,
  xlab = "Quality",
  ylab = "%",
  main =
    "Distribucion de quality"
)

legend(
  "topright",
  legend = PARTICIONES,
  col = COLORES,
  lty = 1,
  pch = 19,
  cex = 0.8
)

barplot(
  top_cor$correlacion_quality,
  names.arg =
    top_cor$variable,
  horiz = TRUE,
  las = 1,
  col = ifelse(
    top_cor$correlacion_quality > 0,
    "#2E7D32",
    "#C62828"
  ),
  main =
    "Correlaciones con quality",
  xlab =
    "r"
)

barplot(
  top_deriva$abs_diferencia_std_train,
  names.arg =
    paste(
      top_deriva$variable,
      top_deriva$comparacion,
      sep = " | "
    ),
  horiz = TRUE,
  las = 1,
  col = "#6A1B9A",
  main =
    "Mayores diferencias",
  xlab =
    "Desviaciones estandar TRAIN"
)

dev.off()


# ============================================================
# 28. MANIFIESTO JSON
# ============================================================

top_correlacion <- ranking_train %>%
  arrange(
    desc(
      abs_correlacion_quality
    )
  ) %>%
  slice_head(
    n = 1
  )

max_deriva <- deriva_df %>%
  arrange(
    desc(
      abs_diferencia_std_train
    )
  ) %>%
  slice_head(
    n = 1
  )


manifiesto <- list(
  hito =
    "H4",
  dataset =
    "Wine Quality",
  lenguaje =
    "R",
  filas =
    nrow(completo),
  grupos_unicos =
    nrow(control_grupos),
  grupos_con_fuga =
    grupos_con_fuga,
  top_correlacion = list(
    variable =
      top_correlacion$variable[[1]],
    correlacion =
      top_correlacion$
        correlacion_quality[[1]]
  ),
  mayor_deriva = list(
    variable =
      max_deriva$variable[[1]],
    comparacion =
      max_deriva$comparacion[[1]],
    desviaciones_train =
      max_deriva$
        abs_diferencia_std_train[[1]]
  ),
  fecha =
    format(
      Sys.time(),
      "%Y-%m-%dT%H:%M:%S"
    ),
  estado =
    "OK"
)

write_json(
  manifiesto,
  file.path(
    DIR_JSON,
    "03_resumen_eda_h4_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


# ============================================================
# 29. FINAL
# ============================================================

titulo(
  "H4 EDA R/RSTUDIO COMPLETADO"
)

cat(
  "Filas:",
  nrow(completo),
  "\n"
)

cat(
  "Grupos:",
  nrow(control_grupos),
  "\n"
)

cat(
  "Fugas:",
  grupos_con_fuga,
  "\n"
)

cat(
  "Mayor correlacion TRAIN:",
  top_correlacion$variable[[1]],
  "=",
  round(
    top_correlacion$
      correlacion_quality[[1]],
    6
  ),
  "\n"
)

cat(
  "Mayor deriva:",
  max_deriva$variable[[1]],
  "|",
  max_deriva$comparacion[[1]],
  "=",
  round(
    max_deriva$
      abs_diferencia_std_train[[1]],
    6
  ),
  "SD\n"
)

cat(
  "Graficos: 14 x PNG/PDF\n"
)
