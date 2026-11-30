options(stringsAsFactors = FALSE)

RAIZ <- normalizePath(getwd())

CSV_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "csv"
)

GRAFICOS_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "graficos"
)

JSON_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "json"
)

LOG_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "logs"
)

dir.create(GRAFICOS_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(JSON_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(LOG_DIR, recursive = TRUE, showWarnings = FALSE)

LOG_FILE <- file.path(
  LOG_DIR,
  "02_graficar_movielens_r.log"
)

if (file.exists(LOG_FILE)) {
  invisible(file.remove(LOG_FILE))
}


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


if (!requireNamespace("ggplot2", quietly = TRUE)) {
  stop("Falta el paquete ggplot2")
}

if (!requireNamespace("jsonlite", quietly = TRUE)) {
  stop("Falta el paquete jsonlite")
}

library(ggplot2)


leer <- function(nombre) {

  fichero <- file.path(
    CSV_DIR,
    paste0(nombre, "_r.csv")
  )

  if (!file.exists(fichero)) {
    stop(
      paste(
        "No existe:",
        fichero
      )
    )
  }

  read.csv(
    fichero,
    check.names = FALSE,
    na.strings = c("", "NA")
  )
}


guardar <- function(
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
    png_file,
    plot = grafico,
    width = ancho,
    height = alto,
    dpi = 180
  )

  ggsave(
    pdf_file,
    plot = grafico,
    width = ancho,
    height = alto,
    device = cairo_pdf
  )

  log_msg(
    "PNG:",
    basename(png_file)
  )

  log_msg(
    "PDF:",
    basename(pdf_file)
  )
}


acortar <- function(x, n = 45) {

  ifelse(
    nchar(x) <= n,
    x,
    paste0(
      substr(x, 1, n - 3),
      "..."
    )
  )
}


log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "GRAFICOS MOVIELENS - R"
)

log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "Inicio:",
  format(
    Sys.time(),
    "%Y-%m-%dT%H:%M:%S"
  )
)


# ============================================================
# DATOS
# ============================================================

ratings <- leer(
  "02_distribucion_ratings"
)

top <- leer(
  "03_top_peliculas_valoraciones"
)

mejores <- leer(
  "04_mejores_peliculas_50_votos"
)

usuarios <- leer(
  "05_usuarios_mas_activos"
)

generos <- leer(
  "06_generos"
)

actividad <- leer(
  "07_actividad_mensual"
)

tags <- leer(
  "08_top_tags"
)

peliculas <- leer(
  "12_ratings_por_pelicula"
)


# ============================================================
# 01 DISTRIBUCION RATINGS
# ============================================================

g1 <- ggplot(
  ratings,
  aes(
    x = factor(rating),
    y = registros
  )
) +
  geom_col(
    fill = "steelblue3"
  ) +
  geom_text(
    aes(
      label = registros
    ),
    vjust = -0.3,
    size = 3
  ) +
  labs(
    title = "Distribucion de ratings",
    x = "Rating",
    y = "Numero de valoraciones"
  ) +
  theme_minimal()

guardar(
  g1,
  "01_distribucion_ratings_r"
)


# ============================================================
# 02 TOP PELICULAS POR VALORACIONES
# ============================================================

top15 <- head(
  top,
  15
)

top15$titulo_corto <- acortar(
  top15$title
)

top15$titulo_corto <- reorder(
  top15$titulo_corto,
  top15$numero_ratings
)

g2 <- ggplot(
  top15,
  aes(
    x = numero_ratings,
    y = titulo_corto
  )
) +
  geom_col(
    fill = "darkorange2"
  ) +
  labs(
    title =
      "Peliculas con mayor numero de valoraciones",
    x = "Numero de ratings",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g2,
  "02_top_peliculas_r",
  12,
  8
)


# ============================================================
# 03 MEJORES CON 50 VOTOS
# ============================================================

mejores15 <- head(
  mejores,
  15
)

mejores15$titulo_corto <- acortar(
  mejores15$title
)

mejores15$titulo_corto <- reorder(
  mejores15$titulo_corto,
  mejores15$rating_medio
)

g3 <- ggplot(
  mejores15,
  aes(
    x = rating_medio,
    y = titulo_corto
  )
) +
  geom_col(
    fill = "seagreen3"
  ) +
  coord_cartesian(
    xlim = c(3.5, 5)
  ) +
  labs(
    title =
      "Mejores peliculas con al menos 50 votos",
    x = "Rating medio",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g3,
  "03_mejores_50_votos_r",
  12,
  8
)


# ============================================================
# 04 USUARIOS ACTIVOS
# ============================================================

usuarios15 <- head(
  usuarios,
  15
)

usuarios15$usuario <- paste(
  "Usuario",
  usuarios15$user_id
)

usuarios15$usuario <- reorder(
  usuarios15$usuario,
  usuarios15$numero_ratings
)

g4 <- ggplot(
  usuarios15,
  aes(
    x = numero_ratings,
    y = usuario
  )
) +
  geom_col(
    fill = "mediumpurple3"
  ) +
  labs(
    title = "Usuarios mas activos",
    x = "Numero de ratings",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g4,
  "04_usuarios_activos_r"
)


# ============================================================
# 05 GENEROS POPULARES
# ============================================================

generos_validos <- generos[
  generos$genre != "(no genres listed)",
]

generos_validos$genre <- reorder(
  generos_validos$genre,
  generos_validos$numero_ratings
)

g5 <- ggplot(
  generos_validos,
  aes(
    x = numero_ratings,
    y = genre
  )
) +
  geom_col(
    fill = "skyblue3"
  ) +
  labs(
    title = "Popularidad de los generos",
    x = "Numero de ratings",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g5,
  "05_generos_populares_r",
  11,
  8
)


# ============================================================
# 06 RATING POR GENERO
# ============================================================

generos_rating <- generos[
  generos$genre != "(no genres listed)",
]

generos_rating$genre <- reorder(
  generos_rating$genre,
  generos_rating$rating_medio
)

g6 <- ggplot(
  generos_rating,
  aes(
    x = rating_medio,
    y = genre
  )
) +
  geom_col(
    fill = "firebrick3"
  ) +
  coord_cartesian(
    xlim = c(0, 5)
  ) +
  labs(
    title = "Rating medio por genero",
    x = "Rating medio",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g6,
  "06_rating_genero_r",
  11,
  8
)


# ============================================================
# 07 ACTIVIDAD TEMPORAL
# ============================================================

# PostgreSQL puede exportar offsets +01/+02.
# Extraemos YYYY-MM-DD, suficiente para agregacion mensual.

actividad$fecha_mes <- as.Date(
  substr(
    actividad$mes,
    1,
    10
  )
)

g7 <- ggplot(
  actividad,
  aes(
    x = fecha_mes,
    y = numero_ratings
  )
) +
  geom_line(
    colour = "steelblue4",
    linewidth = 0.7
  ) +
  labs(
    title =
      "Evolucion mensual de la actividad",
    x = "Mes",
    y = "Numero de ratings"
  ) +
  theme_minimal()

guardar(
  g7,
  "07_actividad_temporal_r",
  13,
  6
)


# ============================================================
# 08 TOP TAGS
# ============================================================

tags20 <- head(
  tags,
  20
)

tags20$tag_normalizado <- reorder(
  tags20$tag_normalizado,
  tags20$usos
)

g8 <- ggplot(
  tags20,
  aes(
    x = usos,
    y = tag_normalizado
  )
) +
  geom_col(
    fill = "olivedrab3"
  ) +
  labs(
    title = "Tags mas utilizados",
    x = "Usos",
    y = NULL
  ) +
  theme_minimal()

guardar(
  g8,
  "08_top_tags_r",
  11,
  8
)


# ============================================================
# 09 POPULARIDAD VS RATING
# ============================================================

dispersion <- peliculas[
  peliculas$numero_ratings > 0 &
  !is.na(peliculas$rating_medio),
]

g9 <- ggplot(
  dispersion,
  aes(
    x = numero_ratings,
    y = rating_medio
  )
) +
  geom_point(
    alpha = 0.25,
    size = 1.2,
    colour = "steelblue4"
  ) +
  coord_cartesian(
    ylim = c(0, 5.2)
  ) +
  labs(
    title =
      "Popularidad frente a rating medio",
    x = "Numero de ratings",
    y = "Rating medio"
  ) +
  theme_minimal()

guardar(
  g9,
  "09_popularidad_rating_r"
)


# ============================================================
# 10 PANEL EDA
# Base R, evitando dependencias adicionales.
# ============================================================

panel_png <- file.path(
  GRAFICOS_DIR,
  "10_panel_eda_movielens_r.png"
)

panel_pdf <- file.path(
  GRAFICOS_DIR,
  "10_panel_eda_movielens_r.pdf"
)

crear_panel <- function() {

  par(
    mfrow = c(2, 2),
    mar = c(5, 4, 4, 2)
  )

  barplot(
    ratings$registros,
    names.arg = ratings$rating,
    col = "steelblue3",
    main = "Distribucion de ratings",
    xlab = "Rating",
    ylab = "Registros"
  )

  top10 <- head(
    top,
    10
  )

  nombres <- acortar(
    top10$title,
    24
  )

  barplot(
    rev(top10$numero_ratings),
    names.arg = rev(nombres),
    horiz = TRUE,
    las = 1,
    col = "darkorange2",
    main = "Peliculas mas valoradas",
    xlab = "Ratings",
    cex.names = 0.68
  )

  plot(
    actividad$fecha_mes,
    actividad$numero_ratings,
    type = "l",
    col = "seagreen4",
    xlab = "Mes",
    ylab = "Ratings",
    main = "Actividad mensual"
  )

  plot(
    dispersion$numero_ratings,
    dispersion$rating_medio,
    pch = 19,
    cex = 0.45,
    col = rgb(
      0.8,
      0.1,
      0.1,
      0.25
    ),
    xlab = "Numero de ratings",
    ylab = "Rating medio",
    main = "Popularidad vs rating"
  )
}


png(
  panel_png,
  width = 2300,
  height = 1700,
  res = 180
)

crear_panel()
dev.off()


cairo_pdf(
  panel_pdf,
  width = 13,
  height = 9
)

crear_panel()
dev.off()


log_msg(
  "PNG:",
  basename(panel_png)
)

log_msg(
  "PDF:",
  basename(panel_pdf)
)


# ============================================================
# VALIDACION
# ============================================================

pngs <- list.files(
  GRAFICOS_DIR,
  pattern = "\\.png$",
  full.names = TRUE
)

pdfs <- list.files(
  GRAFICOS_DIR,
  pattern = "\\.pdf$",
  full.names = TRUE
)

resumen_graficos <- list(
  fecha_ejecucion =
    format(
      Sys.time(),
      "%Y-%m-%dT%H:%M:%S"
    ),

  png =
    length(pngs),

  pdf =
    length(pdfs),

  total =
    length(pngs) + length(pdfs),

  archivos_png =
    basename(pngs),

  archivos_pdf =
    basename(pdfs)
)

jsonlite::write_json(
  resumen_graficos,
  file.path(
    JSON_DIR,
    "02_resumen_graficos_movielens_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


log_msg("")
log_msg("RESULTADO")
log_msg("PNG:", length(pngs))
log_msg("PDF:", length(pdfs))
log_msg(
  "TOTAL:",
  length(pngs) + length(pdfs)
)


if (length(pngs) != 10) {
  stop(
    paste(
      "Se esperaban 10 PNG, hay",
      length(pngs)
    )
  )
}

if (length(pdfs) != 10) {
  stop(
    paste(
      "Se esperaban 10 PDF, hay",
      length(pdfs)
    )
  )
}


log_msg("")
log_msg(
  "VALIDACION GRAFICOS R: TRUE"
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
