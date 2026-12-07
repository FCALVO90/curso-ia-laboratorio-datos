#!/usr/bin/env Rscript

# ============================================================
# H4 - PARTICIONES Y PIPELINE SIN FUGA - WINE
# Implementacion R / RStudio
#
# IMPORTANTE:
# - NO genera nuevas particiones.
# - Consume las particiones congeladas por Python.
# - Comprueba ausencia de fuga.
# - Ajusta el preprocesamiento SOLO con TRAIN.
# - Aplica ese preprocesamiento a validation y test.
# ============================================================


# ============================================================
# 1. PAQUETES
# ============================================================

paquetes <- c(
  "dplyr",
  "ggplot2",
  "recipes",
  "jsonlite"
)

faltantes <- paquetes[
  !sapply(
    paquetes,
    requireNamespace,
    quietly = TRUE
  )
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
  library(recipes)
  library(jsonlite)
})


# ============================================================
# 2. RUTAS
# ============================================================

archivo_actual <- commandArgs(
  trailingOnly = FALSE
)

argumento_file <- grep(
  "^--file=",
  archivo_actual,
  value = TRUE
)

if (length(argumento_file) > 0) {

  ruta_script <- normalizePath(
    sub(
      "^--file=",
      "",
      argumento_file[1]
    )
  )

  root <- normalizePath(
    file.path(
      dirname(ruta_script),
      "..",
      ".."
    )
  )

} else {

  # Facilita tambien la ejecucion desde RStudio
  root <- normalizePath(
    getwd()
  )

  if (basename(root) != "curso_ia") {
    stop(
      "Ejecuta el script desde la raiz de curso_ia."
    )
  }
}


dir_processed <- file.path(
  root,
  "datos",
  "processed",
  "wine"
)

salida_base <- file.path(
  root,
  "salidas",
  "wine",
  "r"
)

dir_csv <- file.path(
  salida_base,
  "csv"
)

dir_graficos <- file.path(
  salida_base,
  "graficos"
)

dir_json <- file.path(
  salida_base,
  "json"
)

dir_logs <- file.path(
  salida_base,
  "logs"
)

dir.create(
  dir_csv,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  dir_graficos,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  dir_json,
  recursive = TRUE,
  showWarnings = FALSE
)

dir.create(
  dir_logs,
  recursive = TRUE,
  showWarnings = FALSE
)


ruta_train <- file.path(
  dir_processed,
  "wine_train.csv"
)

ruta_validation <- file.path(
  dir_processed,
  "wine_validation.csv"
)

ruta_test <- file.path(
  dir_processed,
  "wine_test.csv"
)

ruta_log <- file.path(
  dir_logs,
  "02_preparar_particiones_pipeline_wine_r.log"
)


# ============================================================
# 3. LOG
# ============================================================

conexion_log <- file(
  ruta_log,
  open = "wt",
  encoding = "UTF-8"
)

sink(
  conexion_log,
  split = TRUE
)

sink(
  conexion_log,
  type = "message",
  append = TRUE
)

on.exit({

  sink(
    type = "message"
  )

  sink()

  close(
    conexion_log
  )

}, add = TRUE)


titulo <- function(texto) {

  cat(
    "\n",
    paste(rep("=", 72), collapse = ""),
    "\n",
    texto,
    "\n",
    paste(rep("=", 72), collapse = ""),
    "\n",
    sep = ""
  )
}


# ============================================================
# 4. INICIO
# ============================================================

titulo(
  "H4 - PARTICIONES Y PIPELINE SIN FUGA - WINE - R"
)

cat(
  "Proyecto:",
  root,
  "\n"
)

cat(
  "R:",
  R.version.string,
  "\n"
)

cat(
  "recipes:",
  as.character(
    packageVersion("recipes")
  ),
  "\n"
)


# ============================================================
# 5. CARGA DE PARTICIONES CONGELADAS
# ============================================================

titulo(
  "1. CARGA DE PARTICIONES GENERADAS POR PYTHON"
)

archivos_necesarios <- c(
  ruta_train,
  ruta_validation,
  ruta_test
)

faltan_archivos <- archivos_necesarios[
  !file.exists(
    archivos_necesarios
  )
]

if (length(faltan_archivos) > 0) {

  stop(
    paste(
      "Faltan particiones:",
      paste(
        faltan_archivos,
        collapse = ", "
      )
    )
  )
}


train <- read.csv(
  ruta_train,
  check.names = FALSE,
  stringsAsFactors = FALSE
)

validation <- read.csv(
  ruta_validation,
  check.names = FALSE,
  stringsAsFactors = FALSE
)

test <- read.csv(
  ruta_test,
  check.names = FALSE,
  stringsAsFactors = FALSE
)


cat(
  "TRAIN      :",
  nrow(train),
  "filas\n"
)

cat(
  "VALIDATION :",
  nrow(validation),
  "filas\n"
)

cat(
  "TEST       :",
  nrow(test),
  "filas\n"
)

total_filas <- (
  nrow(train)
  + nrow(validation)
  + nrow(test)
)

cat(
  "TOTAL      :",
  total_filas,
  "filas\n"
)

if (total_filas != 6497) {
  stop(
    "El total de filas no es 6497."
  )
}


# ============================================================
# 6. COMPROBAR ESTRUCTURA
# ============================================================

titulo(
  "2. COMPROBACION DE ESTRUCTURA"
)

if (
  !identical(
    names(train),
    names(validation)
  )
) {

  stop(
    "TRAIN y VALIDATION tienen columnas distintas."
  )
}

if (
  !identical(
    names(train),
    names(test)
  )
) {

  stop(
    "TRAIN y TEST tienen columnas distintas."
  )
}


columnas_requeridas <- c(
  "wine_id",
  "grupo_duplicado",
  "tipo_vino",
  "quality"
)

faltan_columnas <- setdiff(
  columnas_requeridas,
  names(train)
)

if (length(faltan_columnas) > 0) {

  stop(
    paste(
      "Faltan columnas:",
      paste(
        faltan_columnas,
        collapse = ", "
      )
    )
  )
}


cat(
  "Columnas:",
  ncol(train),
  "\n"
)

cat(
  paste(
    names(train),
    collapse = "\n"
  ),
  "\n"
)


# ============================================================
# 7. VALIDACIONES DE wine_id
# ============================================================

titulo(
  "3. CONTROL DE wine_id"
)

ids_train <- unique(
  train$wine_id
)

ids_validation <- unique(
  validation$wine_id
)

ids_test <- unique(
  test$wine_id
)


ids_train_validation <- intersect(
  ids_train,
  ids_validation
)

ids_train_test <- intersect(
  ids_train,
  ids_test
)

ids_validation_test <- intersect(
  ids_validation,
  ids_test
)


cat(
  "TRAIN <-> VALIDATION:",
  length(ids_train_validation),
  "\n"
)

cat(
  "TRAIN <-> TEST:",
  length(ids_train_test),
  "\n"
)

cat(
  "VALIDATION <-> TEST:",
  length(ids_validation_test),
  "\n"
)


if (
  length(ids_train_validation) > 0 ||
  length(ids_train_test) > 0 ||
  length(ids_validation_test) > 0
) {

  stop(
    "FUGA: existen wine_id compartidos."
  )
}


todos_ids <- unique(
  c(
    ids_train,
    ids_validation,
    ids_test
  )
)

cat(
  "wine_id únicos recuperados:",
  length(todos_ids),
  "\n"
)

if (length(todos_ids) != 6497) {

  stop(
    "No se han recuperado exactamente 6497 wine_id."
  )
}


# ============================================================
# 8. VALIDACIONES DE GRUPOS DUPLICADOS
# ============================================================

titulo(
  "4. CONTROL DE GRUPOS DUPLICADOS"
)

grupos_train <- unique(
  train$grupo_duplicado
)

grupos_validation <- unique(
  validation$grupo_duplicado
)

grupos_test <- unique(
  test$grupo_duplicado
)


grupos_train_validation <- intersect(
  grupos_train,
  grupos_validation
)

grupos_train_test <- intersect(
  grupos_train,
  grupos_test
)

grupos_validation_test <- intersect(
  grupos_validation,
  grupos_test
)


cat(
  "TRAIN <-> VALIDATION:",
  length(grupos_train_validation),
  "grupos compartidos\n"
)

cat(
  "TRAIN <-> TEST:",
  length(grupos_train_test),
  "grupos compartidos\n"
)

cat(
  "VALIDATION <-> TEST:",
  length(grupos_validation_test),
  "grupos compartidos\n"
)


if (
  length(grupos_train_validation) > 0 ||
  length(grupos_train_test) > 0 ||
  length(grupos_validation_test) > 0
) {

  stop(
    "FUGA: existen grupos duplicados compartidos."
  )
}


cat(
  "\nOK: no existen grupos duplicados ",
  "compartidos entre particiones.\n",
  sep = ""
)


# ============================================================
# 9. RESUMEN DE LAS PARTICIONES
# ============================================================

titulo(
  "5. RESUMEN DE PARTICIONES"
)


crear_resumen <- function(
  nombre,
  df
) {

  data.frame(
    particion = nombre,

    filas = nrow(df),

    porcentaje = round(
      nrow(df)
      / total_filas
      * 100,
      4
    ),

    grupos_unicos = length(
      unique(
        df$grupo_duplicado
      )
    ),

    quality_media = round(
      mean(
        df$quality
      ),
      4
    ),

    quality_min = min(
      df$quality
    ),

    quality_max = max(
      df$quality
    ),

    red = sum(
      df$tipo_vino == "red"
    ),

    white = sum(
      df$tipo_vino == "white"
    )
  )
}


resumen_particiones <- bind_rows(
  crear_resumen(
    "train",
    train
  ),

  crear_resumen(
    "validation",
    validation
  ),

  crear_resumen(
    "test",
    test
  )
)


print(
  resumen_particiones
)


# ============================================================
# 10. DISTRIBUCION tipo_vino x quality
# ============================================================

titulo(
  "6. DISTRIBUCION TIPO DE VINO Y QUALITY"
)


mostrar_distribucion <- function(
  nombre,
  df
) {

  cat(
    "\n---",
    toupper(nombre),
    "---\n"
  )

  print(
    table(
      df$tipo_vino,
      df$quality
    )
  )
}


mostrar_distribucion(
  "train",
  train
)

mostrar_distribucion(
  "validation",
  validation
)

mostrar_distribucion(
  "test",
  test
)


cat(
  "\nQUALITY = 9\n"
)

cat(
  "TRAIN      :",
  sum(
    train$quality == 9
  ),
  "\n"
)

cat(
  "VALIDATION :",
  sum(
    validation$quality == 9
  ),
  "\n"
)

cat(
  "TEST       :",
  sum(
    test$quality == 9
  ),
  "\n"
)


# ============================================================
# 11. PREPARACION DEL PIPELINE R
# ============================================================

titulo(
  "7. RECIPE SIN FUGA"
)


columnas_excluir <- c(
  "wine_id",
  "grupo_duplicado"
)


train_modelo <- train %>%
  select(
    -all_of(
      columnas_excluir
    )
  )


validation_modelo <- validation %>%
  select(
    -all_of(
      columnas_excluir
    )
  )


test_modelo <- test %>%
  select(
    -all_of(
      columnas_excluir
    )
  )


train_modelo$tipo_vino <- factor(
  train_modelo$tipo_vino
)

validation_modelo$tipo_vino <- factor(
  validation_modelo$tipo_vino,
  levels = levels(
    train_modelo$tipo_vino
  )
)

test_modelo$tipo_vino <- factor(
  test_modelo$tipo_vino,
  levels = levels(
    train_modelo$tipo_vino
  )
)


# La receta se define usando TRAIN.

receta_wine <- recipe(
  quality ~ .,
  data = train_modelo
) %>%

  step_normalize(
    all_numeric_predictors()
  ) %>%

  step_dummy(
    all_nominal_predictors(),
    one_hot = TRUE
  )


# CRITICO:
# prep() aprende medias/desviaciones/categorias
# UNICAMENTE de TRAIN.

receta_preparada <- prep(
  receta_wine,
  training = train_modelo,
  retain = TRUE
)


cat(
  "Recipe preparada EXCLUSIVAMENTE con TRAIN.\n"
)


# ============================================================
# 12. TRANSFORMAR TRAIN / VALIDATION / TEST
# ============================================================

titulo(
  "8. APLICACION DEL PIPELINE"
)


train_transformado <- bake(
  receta_preparada,
  new_data = train_modelo
)


validation_transformado <- bake(
  receta_preparada,
  new_data = validation_modelo
)


test_transformado <- bake(
  receta_preparada,
  new_data = test_modelo
)


cat(
  "TRAIN transformado      :",
  nrow(train_transformado),
  "x",
  ncol(train_transformado),
  "\n"
)

cat(
  "VALIDATION transformado :",
  nrow(validation_transformado),
  "x",
  ncol(validation_transformado),
  "\n"
)

cat(
  "TEST transformado       :",
  nrow(test_transformado),
  "x",
  ncol(test_transformado),
  "\n"
)


if (
  ncol(train_transformado)
  != ncol(validation_transformado)
  ||
  ncol(train_transformado)
  != ncol(test_transformado)
) {

  stop(
    "Las transformaciones tienen distinta dimensionalidad."
  )
}


# ============================================================
# 13. PARAMETROS APRENDIDOS SOLO EN TRAIN
# ============================================================

titulo(
  "9. PARAMETROS APRENDIDOS EN TRAIN"
)


columnas_numericas <- train_modelo %>%
  select(
    where(is.numeric),
    -quality
  ) %>%
  names()


control_scaler_r <- data.frame(

  variable = columnas_numericas,

  media_train_r = sapply(
    train_modelo[
      columnas_numericas
    ],
    mean
  ),

  desviacion_train_r = sapply(
    train_modelo[
      columnas_numericas
    ],
    sd
  ),

  row.names = NULL
)


print(
  control_scaler_r
)


# ============================================================
# 14. EVIDENCIAS CSV
# ============================================================

titulo(
  "10. GUARDANDO EVIDENCIAS R"
)


write.csv(
  resumen_particiones,
  file.path(
    dir_csv,
    "08_resumen_particiones_h4_r.csv"
  ),
  row.names = FALSE
)


write.csv(
  control_scaler_r,
  file.path(
    dir_csv,
    "09_parametros_scaler_train_h4_r.csv"
  ),
  row.names = FALSE
)


validaciones <- data.frame(

  validacion = c(
    "wine_id_train_validation",
    "wine_id_train_test",
    "wine_id_validation_test",
    "grupos_train_validation",
    "grupos_train_test",
    "grupos_validation_test",
    "wine_id_totales",
    "quality9_train",
    "quality9_validation",
    "quality9_test"
  ),

  resultado = c(
    length(
      ids_train_validation
    ),

    length(
      ids_train_test
    ),

    length(
      ids_validation_test
    ),

    length(
      grupos_train_validation
    ),

    length(
      grupos_train_test
    ),

    length(
      grupos_validation_test
    ),

    length(
      todos_ids
    ),

    sum(
      train$quality == 9
    ),

    sum(
      validation$quality == 9
    ),

    sum(
      test$quality == 9
    )
  ),

  esperado = c(
    0,
    0,
    0,
    0,
    0,
    0,
    6497,
    3,
    1,
    1
  )
)


validaciones$ok <- (
  validaciones$resultado
  == validaciones$esperado
)


write.csv(
  validaciones,
  file.path(
    dir_csv,
    "10_validaciones_anti_fuga_h4_r.csv"
  ),
  row.names = FALSE
)


print(
  validaciones
)


if (!all(validaciones$ok)) {

  stop(
    "Alguna validación de H4 R ha fallado."
  )
}


# ============================================================
# 15. GRAFICO
# ============================================================

titulo(
  "11. GRAFICO DE PARTICIONES"
)


grafico <- ggplot(
  resumen_particiones,
  aes(
    x = particion,
    y = filas
  )
) +

  geom_col(
    fill = "steelblue"
  ) +

  geom_text(
    aes(
      label = paste0(
        filas,
        "\n",
        round(
          porcentaje,
          2
        ),
        "%"
      )
    ),
    vjust = -0.4
  ) +

  labs(
    title =
      "H4 - Distribución de las particiones Wine - R",
    x = "Partición",
    y = "Número de registros"
  ) +

  theme_minimal()


ggsave(
  file.path(
    dir_graficos,
    "08_particiones_h4_r.png"
  ),
  grafico,
  width = 8,
  height = 5,
  dpi = 150
)


ggsave(
  file.path(
    dir_graficos,
    "08_particiones_h4_r.pdf"
  ),
  grafico,
  width = 8,
  height = 5
)


# ============================================================
# 16. MANIFIESTO JSON
# ============================================================

titulo(
  "12. MANIFIESTO R"
)


manifiesto <- list(

  hito = "H4",

  lenguaje = "R",

  dataset = "Wine Quality",

  fecha_ejecucion = format(
    Sys.time(),
    "%Y-%m-%dT%H:%M:%S"
  ),

  origen_particiones =
    "Particiones congeladas generadas por Python",

  filas_totales =
    total_filas,

  objetivo =
    "quality",

  estrategia =
    "regresion",

  anti_fuga = list(

    wine_id_compartidos =
      0,

    grupos_duplicados_compartidos =
      0
  ),

  pipeline = list(

    ajuste =
      "solo_train",

    normalizacion =
      "step_normalize",

    categoricas =
      "step_dummy"
  ),

  particiones =
    split(
      resumen_particiones,
      seq_len(
        nrow(
          resumen_particiones
        )
      )
    )
)


write_json(
  manifiesto,
  file.path(
    dir_json,
    "02_manifiesto_h4_pipeline_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


# ============================================================
# 17. RESULTADO FINAL
# ============================================================

titulo(
  "H4 R/RSTUDIO COMPLETADO"
)


cat(
  sprintf(
    "TRAIN       %5d (%.2f %%)\n",
    nrow(train),
    nrow(train)
      / total_filas
      * 100
  )
)

cat(
  sprintf(
    "VALIDATION  %5d (%.2f %%)\n",
    nrow(validation),
    nrow(validation)
      / total_filas
      * 100
  )
)

cat(
  sprintf(
    "TEST        %5d (%.2f %%)\n",
    nrow(test),
    nrow(test)
      / total_filas
      * 100
  )
)


cat(
  "\nGrupos duplicados compartidos: 0\n"
)

cat(
  "wine_id solapados: 0\n"
)

cat(
  "Quality 9: 3 / 1 / 1\n"
)

cat(
  "Recipe: PREP SOLO SOBRE TRAIN\n"
)

cat(
  "\nLas particiones Python han sido ",
  "validadas independientemente desde R.\n",
  sep = ""
)

cat(
  "\nSiguiente fase: ",
  "registrar el split H4 en PostgreSQL.\n",
  sep = ""
)
