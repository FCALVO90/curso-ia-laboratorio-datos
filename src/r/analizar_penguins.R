# ============================================================
# ANALISIS EXPLORATORIO PALMER PENGUINS - R
# Contraste del analisis realizado previamente en Python
# ============================================================

options(stringsAsFactors = FALSE)


# ============================================================
# 1. LOCALIZAR RAIZ DEL REPOSITORIO
# ============================================================

buscar_raiz <- function() {

  candidatos <- c(
    getwd(),
    normalizePath(
      file.path(getwd(), ".."),
      mustWork = FALSE
    ),
    normalizePath(
      file.path(getwd(), "../.."),
      mustWork = FALSE
    )
  )

  for (ruta in candidatos) {

    if (
      file.exists(
        file.path(ruta, "README.md")
      ) &&
      dir.exists(
        file.path(ruta, "datos")
      ) &&
      dir.exists(
        file.path(ruta, "src")
      )
    ) {
      return(
        normalizePath(ruta)
      )
    }
  }

  stop(
    "No se ha podido localizar la raiz de curso_ia"
  )
}


RAIZ <- buscar_raiz()

DATASET <- file.path(
  RAIZ,
  "datos",
  "processed",
  "penguins",
  "penguins_procesado.csv"
)

SALIDA <- file.path(
  RAIZ,
  "salidas",
  "penguins",
  "r"
)

CSV_DIR <- file.path(
  SALIDA,
  "csv"
)

GRAFICOS_DIR <- file.path(
  SALIDA,
  "graficos"
)

JSON_DIR <- file.path(
  SALIDA,
  "json"
)

LOG_DIR <- file.path(
  SALIDA,
  "logs"
)

dir.create(
  CSV_DIR,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  GRAFICOS_DIR,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  JSON_DIR,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  LOG_DIR,
  recursive = TRUE,
  showWarnings = FALSE
)

LOG_FILE <- file.path(
  LOG_DIR,
  "01_analizar_penguins_r.log"
)

if (file.exists(LOG_FILE)) {
  file.remove(LOG_FILE)
}


# ============================================================
# 2. LOG
# ============================================================

log_msg <- function(...) {

  texto <- paste(
    ...,
    collapse = " "
  )

  cat(
    texto,
    "\n"
  )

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
    paste(
      faltantes,
      collapse = ", "
    )
  )

  log_msg("")
  log_msg("Instalacion necesaria:")

  log_msg(
    sprintf(
      'install.packages(c("%s"))',
      paste(
        faltantes,
        collapse = '", "'
      )
    )
  )

  quit(status = 1)
}

library(ggplot2)


# ============================================================
# 4. FUNCION PARA GUARDAR PNG Y PDF
# ============================================================

guardar_grafico <- function(
  grafico,
  nombre,
  ancho = 10,
  alto = 6
) {

  fichero_png <- file.path(
    GRAFICOS_DIR,
    paste0(nombre, ".png")
  )

  fichero_pdf <- file.path(
    GRAFICOS_DIR,
    paste0(nombre, ".pdf")
  )

  ggsave(
    filename = fichero_png,
    plot = grafico,
    width = ancho,
    height = alto,
    dpi = 180
  )

  ggsave(
    filename = fichero_pdf,
    plot = grafico,
    width = ancho,
    height = alto,
    device = cairo_pdf
  )

  log_msg(
    "Grafico:",
    file.path(
      "salidas/penguins/r/graficos",
      basename(fichero_png)
    )
  )

  log_msg(
    "Grafico:",
    file.path(
      "salidas/penguins/r/graficos",
      basename(fichero_pdf)
    )
  )
}


# ============================================================
# 5. INICIO
# ============================================================

log_msg(
  paste(
    rep("=", 72),
    collapse = ""
  )
)

log_msg(
  "ANALISIS EXPLORATORIO PALMER PENGUINS - R"
)

log_msg(
  paste(
    rep("=", 72),
    collapse = ""
  )
)

log_msg(
  "Inicio:",
  format(
    Sys.time(),
    "%Y-%m-%dT%H:%M:%S"
  )
)

log_msg(
  "Repositorio:",
  RAIZ
)

log_msg(
  "Dataset:",
  DATASET
)

log_msg("")


# ============================================================
# 6. CARGA
# ============================================================

if (!file.exists(DATASET)) {

  log_msg(
    "ERROR: no existe el dataset procesado."
  )

  quit(status = 1)
}

penguins <- read.csv(
  DATASET,
  check.names = FALSE,
  na.strings = c(
    "",
    "NA",
    "NaN"
  )
)

# Los booleanos exportados por pandas pueden llegar como texto.
# Se convierten explicitamente para mantener el significado logico.
for (columna in c(
  "biometria_completa",
  "sex_informado",
  "registro_completo"
)) {
  penguins[[columna]] <- tolower(
    as.character(penguins[[columna]])
  ) == "true"
}

penguins$n_biometricas_disponibles <- as.integer(
  penguins$n_biometricas_disponibles
)

columnas_obligatorias <- c(
  "species",
  "island",
  "bill_length_mm",
  "bill_depth_mm",
  "flipper_length_mm",
  "body_mass_g",
  "sex",
  "year",
  "n_biometricas_disponibles",
  "biometria_completa",
  "sex_informado",
  "registro_completo"
)

columnas_faltantes <- setdiff(
  columnas_obligatorias,
  names(penguins)
)

if (length(columnas_faltantes) > 0) {

  log_msg(
    "ERROR: faltan columnas:",
    paste(
      columnas_faltantes,
      collapse = ", "
    )
  )

  quit(status = 1)
}

variables_biometricas <- c(
  "bill_length_mm",
  "bill_depth_mm",
  "flipper_length_mm",
  "body_mass_g"
)

log_msg(
  "Dimensiones:",
  nrow(penguins),
  "x",
  ncol(penguins)
)

log_msg(
  "Nulos:",
  sum(is.na(penguins))
)

log_msg(
  "Duplicados completos:",
  sum(duplicated(penguins))
)

log_msg("")


# ============================================================
# 7. DESCRIPTIVOS POR ESPECIE
# ============================================================

descriptivos_lista <- list()
contador <- 1L

especies <- sort(
  unique(
    penguins$species
  )
)

for (especie in especies) {

  grupo <- penguins[
    penguins$species == especie,
    ,
    drop = FALSE
  ]

  for (variable in variables_biometricas) {

    x <- grupo[[variable]]
    x_valido <- x[!is.na(x)]

    descriptivos_lista[[contador]] <- data.frame(

      species = especie,

      variable = variable,

      n = length(x_valido),

      media = mean(
        x_valido
      ),

      mediana = median(
        x_valido
      ),

      desv_std = sd(
        x_valido
      ),

      minimo = min(
        x_valido
      ),

      q1 = as.numeric(
        quantile(
          x_valido,
          0.25
        )
      ),

      q3 = as.numeric(
        quantile(
          x_valido,
          0.75
        )
      ),

      maximo = max(
        x_valido
      ),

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
    "01_descriptivos_por_especie_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 8. DISTRIBUCION POR ESPECIE Y SEXO
# ============================================================

sex_presentacion <- ifelse(
  is.na(penguins$sex),
  "no_informado",
  penguins$sex
)

distribucion_sex <- as.data.frame(
  table(
    species = penguins$species,
    sex = sex_presentacion
  ),
  stringsAsFactors = FALSE
)

names(distribucion_sex)[3] <- "registros"

distribucion_sex <- distribucion_sex[
  distribucion_sex$registros > 0,
  ,
  drop = FALSE
]

write.csv(
  distribucion_sex,
  file.path(
    CSV_DIR,
    "02_distribucion_especie_sex_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 9. RESUMEN POR ESPECIE
# ============================================================

resumen_lista <- list()

for (i in seq_along(especies)) {

  especie <- especies[i]

  grupo <- penguins[
    penguins$species == especie,
    ,
    drop = FALSE
  ]

  resumen_lista[[i]] <- data.frame(

    species = especie,

    registros = nrow(grupo),

    sex_no_informado = sum(
      is.na(grupo$sex)
    ),

    masa_media_g = mean(
      grupo$body_mass_g,
      na.rm = TRUE
    ),

    aleta_media_mm = mean(
      grupo$flipper_length_mm,
      na.rm = TRUE
    ),

    pico_largo_medio_mm = mean(
      grupo$bill_length_mm,
      na.rm = TRUE
    ),

    pico_profundo_medio_mm = mean(
      grupo$bill_depth_mm,
      na.rm = TRUE
    ),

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
    "03_resumen_por_especie_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 10. MATRIZ DE CORRELACION
# ============================================================

matriz_correlacion <- cor(
  penguins[
    variables_biometricas
  ],
  use = "complete.obs",
  method = "pearson"
)

write.csv(
  matriz_correlacion,
  file.path(
    CSV_DIR,
    "04_correlacion_biometricas_r.csv"
  ),
  row.names = TRUE
)


# ============================================================
# 11. REGISTROS POR ANIO Y ESPECIE
# ============================================================

registros_anio <- as.data.frame(
  table(
    year = penguins$year,
    species = penguins$species
  ),
  stringsAsFactors = FALSE
)

names(registros_anio)[3] <- "registros"

registros_anio <- registros_anio[
  registros_anio$registros > 0,
  ,
  drop = FALSE
]

write.csv(
  registros_anio,
  file.path(
    CSV_DIR,
    "05_registros_por_anio_especie_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 12. CALIDAD POR ESPECIE
# ============================================================

calidad_lista <- list()

for (i in seq_along(especies)) {

  especie <- especies[i]

  grupo <- penguins[
    penguins$species == especie,
    ,
    drop = FALSE
  ]

  calidad_lista[[i]] <- data.frame(

    species = especie,

    registros = nrow(grupo),

    registros_completos = sum(
      grupo$registro_completo,
      na.rm = TRUE
    ),

    sin_biometria = sum(
      grupo$n_biometricas_disponibles == 0,
      na.rm = TRUE
    ),

    sex_no_informado = sum(
      is.na(grupo$sex)
    ),

    stringsAsFactors = FALSE
  )
}

calidad_especies <- do.call(
  rbind,
  calidad_lista
)

write.csv(
  calidad_especies,
  file.path(
    CSV_DIR,
    "06_calidad_por_especie_r.csv"
  ),
  row.names = FALSE
)


# ============================================================
# 13. VALIDACIONES
# ============================================================

correlacion_aleta_masa <- cor(
  penguins$flipper_length_mm,
  penguins$body_mass_g,
  use = "complete.obs"
)

validaciones <- data.frame(

  comprobacion = c(
    "filas",
    "columnas",
    "nulos",
    "duplicados",
    "registros_completos",
    "registros_sin_biometria",
    "registros_adelie",
    "registros_chinstrap",
    "registros_gentoo",
    "correlacion_aleta_masa"
  ),

  resultado = c(
    as.character(
      nrow(penguins)
    ),

    as.character(
      ncol(penguins)
    ),

    as.character(
      sum(is.na(penguins))
    ),

    as.character(
      sum(duplicated(penguins))
    ),

    as.character(
      sum(
        penguins$registro_completo,
        na.rm = TRUE
      )
    ),

    as.character(
      sum(
        penguins$n_biometricas_disponibles == 0,
        na.rm = TRUE
      )
    ),

    as.character(
      sum(
        penguins$species == "Adelie",
        na.rm = TRUE
      )
    ),

    as.character(
      sum(
        penguins$species == "Chinstrap",
        na.rm = TRUE
      )
    ),

    as.character(
      sum(
        penguins$species == "Gentoo",
        na.rm = TRUE
      )
    ),

    sprintf(
      "%.15f",
      correlacion_aleta_masa
    )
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


# ============================================================
# 14. GRAFICO 1: REGISTROS POR ESPECIE
# ============================================================

g1 <- ggplot(
  penguins,
  aes(
    x = species,
    fill = species
  )
) +
  geom_bar() +
  labs(
    title = "Registros por especie",
    x = "Especie",
    y = "Registros"
  ) +
  guides(
    fill = "none"
  ) +
  theme_minimal()

guardar_grafico(
  g1,
  "01_registros_por_especie_r"
)


# ============================================================
# 15. GRAFICO 2: MASA CORPORAL
# ============================================================

g2 <- ggplot(
  penguins,
  aes(
    x = species,
    y = body_mass_g,
    fill = species
  )
) +
  geom_boxplot(
    na.rm = TRUE,
    outlier.alpha = 0.50
  ) +
  labs(
    title = "Masa corporal por especie",
    x = "Especie",
    y = "Masa corporal (g)"
  ) +
  guides(
    fill = "none"
  ) +
  theme_minimal()

guardar_grafico(
  g2,
  "02_masa_corporal_por_especie_r"
)


# ============================================================
# 16. GRAFICO 3: ALETA FRENTE A MASA
# ============================================================

g3 <- ggplot(
  penguins,
  aes(
    x = flipper_length_mm,
    y = body_mass_g,
    color = species
  )
) +
  geom_point(
    alpha = 0.70,
    size = 2,
    na.rm = TRUE
  ) +
  geom_smooth(
    method = "lm",
    se = FALSE,
    linewidth = 0.8,
    na.rm = TRUE
  ) +
  labs(
    title =
      "Longitud de aleta frente a masa corporal",
    subtitle = paste0(
      "Correlacion global de Pearson: ",
      round(
        correlacion_aleta_masa,
        4
      )
    ),
    x = "Longitud de aleta (mm)",
    y = "Masa corporal (g)",
    color = "Especie"
  ) +
  theme_minimal()

guardar_grafico(
  g3,
  "03_aleta_vs_masa_r"
)


# ============================================================
# 17. GRAFICO 4: MORFOLOGIA DEL PICO
# ============================================================

g4 <- ggplot(
  penguins,
  aes(
    x = bill_length_mm,
    y = bill_depth_mm,
    color = species
  )
) +
  geom_point(
    alpha = 0.70,
    size = 2,
    na.rm = TRUE
  ) +
  labs(
    title =
      "Morfologia del pico por especie",
    x = "Longitud del pico (mm)",
    y = "Profundidad del pico (mm)",
    color = "Especie"
  ) +
  theme_minimal()

guardar_grafico(
  g4,
  "04_morfologia_pico_r"
)


# ============================================================
# 18. GRAFICO 5: CORRELACIONES BIOMETRICAS
# ============================================================

correlacion_larga <- expand.grid(
  variable_x = colnames(
    matriz_correlacion
  ),
  variable_y = rownames(
    matriz_correlacion
  ),
  stringsAsFactors = FALSE
)

correlacion_larga$correlacion <- as.vector(
  matriz_correlacion
)

g5 <- ggplot(
  correlacion_larga,
  aes(
    x = variable_x,
    y = variable_y,
    fill = correlacion
  )
) +
  geom_tile() +
  geom_text(
    aes(
      label = sprintf(
        "%.2f",
        correlacion
      )
    ),
    size = 4
  ) +
  scale_fill_gradient2(
    low = "blue",
    mid = "white",
    high = "red",
    midpoint = 0,
    limits = c(-1, 1)
  ) +
  labs(
    title =
      "Correlacion entre variables biometricas",
    x = NULL,
    y = NULL,
    fill = "Correlacion"
  ) +
  theme_minimal() +
  theme(
    axis.text.x = element_text(
      angle = 45,
      hjust = 1
    )
  )

guardar_grafico(
  g5,
  "05_matriz_correlacion_r",
  9,
  7
)


# ============================================================
# 19. GRAFICO 6: VALORES AUSENTES
# ============================================================

columnas_calidad <- c(
  "species",
  "island",
  variables_biometricas,
  "sex",
  "year"
)

nulos_variables <- data.frame(

  variable = columnas_calidad,

  nulos = vapply(
    penguins[
      columnas_calidad
    ],
    function(x) {
      sum(is.na(x))
    },
    numeric(1)
  ),

  stringsAsFactors = FALSE
)

g6 <- ggplot(
  nulos_variables,
  aes(
    x = reorder(
      variable,
      nulos
    ),
    y = nulos
  )
) +
  geom_col(
    fill = "firebrick3"
  ) +
  coord_flip() +
  labs(
    title =
      "Valores ausentes por variable",
    x = "Variable",
    y = "Nulos"
  ) +
  theme_minimal()

guardar_grafico(
  g6,
  "06_valores_ausentes_r",
  9,
  6
)


# ============================================================
# 20. GRAFICO 7: PANEL EDA
# Se utiliza base R para no añadir patchwork/gridExtra.
# ============================================================

panel_png <- file.path(
  GRAFICOS_DIR,
  "07_panel_eda_penguins_r.png"
)

panel_pdf <- file.path(
  GRAFICOS_DIR,
  "07_panel_eda_penguins_r.pdf"
)

colores_especies <- c(
  Adelie = "steelblue3",
  Chinstrap = "darkorange2",
  Gentoo = "seagreen3"
)

crear_panel <- function() {

  par(
    mfrow = c(2, 2),
    mar = c(5, 4, 4, 2)
  )

  conteos <- table(
    penguins$species
  )

  barplot(
    conteos,
    col = colores_especies[
      names(conteos)
    ],
    main = "Registros por especie",
    xlab = "Especie",
    ylab = "Registros"
  )

  colores_filas <- colores_especies[
    penguins$species
  ]

  plot(
    penguins$flipper_length_mm,
    penguins$body_mass_g,
    col = colores_filas,
    pch = 19,
    cex = 0.70,
    xlab = "Longitud de aleta (mm)",
    ylab = "Masa corporal (g)",
    main = "Aleta frente a masa"
  )

  legend(
    "topleft",
    legend = names(
      colores_especies
    ),
    col = colores_especies,
    pch = 19,
    cex = 0.8
  )

  plot(
    penguins$bill_length_mm,
    penguins$bill_depth_mm,
    col = colores_filas,
    pch = 19,
    cex = 0.70,
    xlab = "Longitud del pico (mm)",
    ylab = "Profundidad del pico (mm)",
    main = "Morfologia del pico"
  )

  barplot(
    nulos_variables$nulos,
    names.arg =
      nulos_variables$variable,
    horiz = TRUE,
    las = 1,
    col = "firebrick3",
    main = "Nulos por variable",
    xlab = "Nulos",
    cex.names = 0.65
  )
}

png(
  filename = panel_png,
  width = 2200,
  height = 1700,
  res = 180
)

crear_panel()
dev.off()

cairo_pdf(
  filename = panel_pdf,
  width = 12,
  height = 9
)

crear_panel()
dev.off()

log_msg(
  "Grafico:",
  "salidas/penguins/r/graficos/07_panel_eda_penguins_r.png"
)

log_msg(
  "Grafico:",
  "salidas/penguins/r/graficos/07_panel_eda_penguins_r.pdf"
)


# ============================================================
# 21. MAYOR CORRELACION SIN DIAGONAL
# ============================================================

matriz_auxiliar <- abs(
  matriz_correlacion
)

diag(
  matriz_auxiliar
) <- NA

posicion_maxima <- which(
  matriz_auxiliar
  ==
  max(
    matriz_auxiliar,
    na.rm = TRUE
  ),
  arr.ind = TRUE
)[1, ]

variable_1 <- rownames(
  matriz_auxiliar
)[
  posicion_maxima[1]
]

variable_2 <- colnames(
  matriz_auxiliar
)[
  posicion_maxima[2]
]

valor_mayor_correlacion <- (
  matriz_correlacion[
    posicion_maxima[1],
    posicion_maxima[2]
  ]
)


# ============================================================
# 22. JSON
# ============================================================

conteo_especies <- table(
  penguins$species
)

especies_json <- as.list(
  as.integer(
    conteo_especies
  )
)

names(especies_json) <- names(
  conteo_especies
)

resumen_json <- list(

  dataset =
    "Palmer Penguins",

  lenguaje =
    "R",

  fecha_ejecucion =
    format(
      Sys.time(),
      "%Y-%m-%dT%H:%M:%S"
    ),

  filas =
    nrow(penguins),

  columnas =
    ncol(penguins),

  nulos =
    sum(
      is.na(penguins)
    ),

  duplicados =
    sum(
      duplicated(penguins)
    ),

  especies =
    especies_json,

  registros_completos =
    sum(
      penguins$registro_completo,
      na.rm = TRUE
    ),

  registros_sin_biometria =
    sum(
      penguins$n_biometricas_disponibles == 0,
      na.rm = TRUE
    ),

  mayor_correlacion_biometrica = list(

    variable_1 =
      variable_1,

    variable_2 =
      variable_2,

    correlacion =
      as.numeric(
        valor_mayor_correlacion
      )
  )
)

jsonlite::write_json(
  resumen_json,
  file.path(
    JSON_DIR,
    "01_resumen_eda_penguins_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


# ============================================================
# 23. LOG DE RESULTADOS
# ============================================================

log_msg("")
log_msg("RESUMEN POR ESPECIE")
log_msg("")

captura_resumen <- capture.output(
  print(
    resumen,
    row.names = FALSE
  )
)

for (linea in captura_resumen) {
  log_msg(linea)
}

log_msg("")

log_msg(
  "Mayor correlacion biometrica:",
  variable_1,
  "<->",
  variable_2,
  sprintf(
    "%.6f",
    valor_mayor_correlacion
  )
)

log_msg("")
log_msg("VALIDACIONES")
log_msg("")

captura_validaciones <- capture.output(
  print(
    validaciones,
    row.names = FALSE
  )
)

for (linea in captura_validaciones) {
  log_msg(linea)
}


# ============================================================
# 24. FINAL
# ============================================================

log_msg("")
log_msg("ANALISIS R COMPLETADO")

log_msg(
  "CSV:",
  "salidas/penguins/r/csv"
)

log_msg(
  "Graficos:",
  "salidas/penguins/r/graficos"
)

log_msg(
  "JSON:",
  "salidas/penguins/r/json"
)

log_msg(
  "Fin:",
  format(
    Sys.time(),
    "%Y-%m-%dT%H:%M:%S"
  )
)

log_msg(
  paste(
    rep("=", 72),
    collapse = ""
  )
)
