# ============================================================
# PRACTICA H4 - WINE QUALITY
# RSTUDIO - CARGA Y ANALISIS EXPLORATORIO
# ============================================================


# ============================================================
# 00. CONFIGURACION
# ============================================================

library(ggplot2)
library(dplyr)
library(tidyr)
library(readr)


ROOT <- "/home/ces/curso_ia"

DATA_DIR <- file.path(
  ROOT, "datos", "raw", "wine"
)

FILE_RED <- file.path(
  DATA_DIR, "winequality-red.csv"
)

FILE_WHITE <- file.path(
  DATA_DIR, "winequality-white.csv"
)


OUTPUT_DIR <- file.path(
  ROOT, "salidas", "h4_wine", "r"
)

DIR_CSV <- file.path(OUTPUT_DIR, "csv")
DIR_GRAFICOS <- file.path(OUTPUT_DIR, "graficos")

dir.create(DIR_CSV, recursive = TRUE, showWarnings = FALSE)
dir.create(DIR_GRAFICOS, recursive = TRUE, showWarnings = FALSE)


SEMILLA <- 42

set.seed(SEMILLA)


cat("\n============================================\n")
cat("PRACTICA H4 - WINE QUALITY - R\n")
cat("============================================\n")

cat("Proyecto:", ROOT, "\n")
cat("Datos:", DATA_DIR, "\n")
cat("Resultados:", OUTPUT_DIR, "\n")


# ============================================================
# 01. COMPROBACION DE FICHEROS
# ============================================================

stopifnot(file.exists(FILE_RED))
stopifnot(file.exists(FILE_WHITE))

cat("\n[OK] CSV de vinos tintos localizado\n")
cat("[OK] CSV de vinos blancos localizado\n")


# ============================================================
# 02. CARGA DE DATOS
# ============================================================

df_red <- read.csv(
  FILE_RED,
  sep = ";"
)

df_white <- read.csv(
  FILE_WHITE,
  sep = ";"
)


df_red$tipo_vino <- "red"
df_white$tipo_vino <- "white"


# ============================================================
# 03. UNION DE DATASETS
# ============================================================

df <- bind_rows(
  df_red,
  df_white
)

df <- df %>%
  select(tipo_vino, everything())

df$tipo_vino <- factor(df$tipo_vino)


cat("\nRegistros tintos:", nrow(df_red), "\n")
cat("Registros blancos:", nrow(df_white), "\n")
cat("Total:", nrow(df), "\n")

cat("\nColumnas:\n")
print(names(df))


# ============================================================
# 04. AUDITORIA INICIAL
# ============================================================

cat("\n========== ESTRUCTURA ==========\n")

str(df)

cat("\n========== VALORES AUSENTES ==========\n")

print(colSums(is.na(df)))

cat("\n========== DUPLICADOS ==========\n")

total_duplicados <- sum(duplicated(df))

cat("Duplicados adicionales:", total_duplicados, "\n")


cat("\n========== CALIDAD ==========\n")

print(table(df$quality))


cat("\n========== TIPO DE VINO ==========\n")

print(table(df$tipo_vino))


# ============================================================
# 05. VALIDACIONES
# ============================================================

stopifnot(nrow(df_red) == 1599)
stopifnot(nrow(df_white) == 4898)
stopifnot(nrow(df) == 6497)

stopifnot(sum(is.na(df)) == 0)

cat("\n[OK] VALIDACIONES COMPLETADAS\n")


# ============================================================
# 06. VARIABLES NUMERICAS
# ============================================================

columnas_numericas <- names(
  df
)[sapply(df, is.numeric)]


# ============================================================
# 07. ESTADISTICA DESCRIPTIVA
# ============================================================

resumen_tipo <- df %>%
  group_by(tipo_vino) %>%
  summarise(
    across(
      all_of(columnas_numericas),
      list(
        media = mean,
        mediana = median,
        desviacion = sd,
        minimo = min,
        maximo = max
      )
    ),
    .groups = "drop"
  )

print(resumen_tipo)

write.csv(
  resumen_tipo,
  file.path(DIR_CSV, "07_resumen_por_tipo_vino.csv"),
  row.names = FALSE
)


# ============================================================
# 08. VISUALIZACIONES
# ============================================================

# Funcion para guardar los graficos

guardar_grafico <- function(grafico, nombre) {
  
  ggsave(
    filename = file.path(DIR_GRAFICOS, nombre),
    plot = grafico,
    width = 11,
    height = 7,
    dpi = 150
  )
  
  print(grafico)
}


# ------------------------------------------------------------
# 08.1 CALIDAD POR TIPO DE VINO
# ------------------------------------------------------------

p1 <- ggplot(
  df,
  aes(
    x = factor(quality),
    fill = tipo_vino
  )
) +
  geom_bar(position = "dodge") +
  labs(
    title = "Distribución de calidad por tipo de vino",
    x = "Calidad",
    y = "Número de registros",
    fill = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(
  p1,
  "08_01_calidad_por_tipo.png"
)


# ------------------------------------------------------------
# 08.2 PROPORCION DE CALIDAD
# ------------------------------------------------------------

tabla_calidad <- df %>%
  count(tipo_vino, quality) %>%
  group_by(tipo_vino) %>%
  mutate(porcentaje = n / sum(n) * 100) %>%
  ungroup()

write.csv(
  tabla_calidad,
  file.path(DIR_CSV, "08_porcentaje_calidad_tipo.csv"),
  row.names = FALSE
)


p2 <- ggplot(
  tabla_calidad,
  aes(
    x = factor(quality),
    y = porcentaje,
    fill = tipo_vino
  )
) +
  geom_col(position = "dodge") +
  labs(
    title = "Proporción de calidad por tipo de vino",
    x = "Calidad",
    y = "Porcentaje",
    fill = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(
  p2,
  "08_02_proporcion_calidad.png"
)


# ------------------------------------------------------------
# 08.3 ALCOHOL SEGUN CALIDAD
# ------------------------------------------------------------

p3 <- ggplot(
  df,
  aes(
    x = factor(quality),
    y = alcohol,
    fill = tipo_vino
  )
) +
  geom_boxplot() +
  labs(
    title = "Contenido de alcohol según calidad",
    x = "Calidad",
    y = "Alcohol (%)",
    fill = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(
  p3,
  "08_03_alcohol_calidad.png"
)


# ============================================================
# GRAFICO 04 - ACIDEZ VOLATIL SEGUN CALIDAD
# ============================================================

p4 <- ggplot(
  df,
  aes(
    x = factor(quality),
    y = volatile.acidity,
    fill = tipo_vino
  )
) +
  geom_boxplot(alpha = 0.75) +
  labs(
    title = "Acidez volátil según calidad del vino",
    subtitle = "Comparación entre vinos tintos y blancos",
    x = "Calidad",
    y = "Acidez volátil",
    fill = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(p4, "04_acidez_volatil_calidad.png")

# ------------------------------------------------------------
# 08.5 MATRIZ DE CORRELACIONES
# ------------------------------------------------------------

matriz_correlacion <- cor(
  df[, columnas_numericas],
  use = "complete.obs"
)

write.csv(
  matriz_correlacion,
  file.path(DIR_CSV, "08_matriz_correlaciones.csv")
)


datos_correlacion <- as.data.frame(
  as.table(matriz_correlacion)
)

p5 <- ggplot(
  datos_correlacion,
  aes(
    x = Var1,
    y = Var2,
    fill = Freq
  )
) +
  geom_tile() +
  geom_text(
    aes(label = round(Freq, 2)),
    size = 3
  ) +
  scale_fill_gradient2(
    low = "blue",
    mid = "white",
    high = "red",
    midpoint = 0
  ) +
  labs(
    title = "Matriz de correlaciones",
    x = "",
    y = "",
    fill = "Correlación"
  ) +
  theme_minimal() +
  theme(
    axis.text.x = element_text(
      angle = 45,
      hjust = 1
    )
  )

guardar_grafico(
  p5,
  "08_05_matriz_correlaciones.png"
)


# ------------------------------------------------------------
# 08.6 ALCOHOL Y CALIDAD
# ------------------------------------------------------------

p6 <- ggplot(
  df,
  aes(
    x = alcohol,
    y = quality,
    color = tipo_vino
  )
) +
  geom_jitter(
    alpha = 0.35,
    height = 0.12
  ) +
  labs(
    title = "Relación entre alcohol y calidad",
    x = "Alcohol (%)",
    y = "Calidad",
    color = "Tipo de vino"
  ) +
  theme_minimal()

guardar_grafico(
  p6,
  "08_06_alcohol_vs_calidad.png"
)


# ------------------------------------------------------------
# 08.7 DISTRIBUCIONES NUMERICAS
# ------------------------------------------------------------

df_largo <- df %>%
  pivot_longer(
    cols = all_of(columnas_numericas),
    names_to = "variable",
    values_to = "valor"
  )

p7 <- ggplot(
  df_largo,
  aes(x = valor)
) +
  geom_histogram(
    bins = 30,
    fill = "steelblue",
    color = "white"
  ) +
  facet_wrap(
    ~variable,
    scales = "free"
  ) +
  labs(
    title = "Distribución de variables fisicoquímicas",
    x = "Valor",
    y = "Frecuencia"
  ) +
  theme_minimal()

guardar_grafico(
  p7,
  "08_07_distribuciones.png"
)


# ------------------------------------------------------------
# 08.8 BOXPLOTS DE VARIABLES NUMERICAS
# ------------------------------------------------------------

p8 <- ggplot(
  df_largo,
  aes(
    x = variable,
    y = valor
  )
) +
  geom_boxplot() +
  facet_wrap(
    ~variable,
    scales = "free",
    ncol = 3
  ) +
  labs(
    title = "Detección visual de valores extremos",
    x = "",
    y = "Valor"
  ) +
  theme_minimal() +
  theme(
    axis.text.x = element_blank()
  )

guardar_grafico(
  p8,
  "08_08_boxplots_variables.png"
)


# ============================================================
# FIN DEL EDA EN R
# ============================================================

cat("\n============================================\n")
cat("EDA R COMPLETADO\n")
cat("============================================\n")

cat("CSV:", DIR_CSV, "\n")
cat("Gráficos:", DIR_GRAFICOS, "\n")
