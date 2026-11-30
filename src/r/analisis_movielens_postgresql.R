options(stringsAsFactors = FALSE)

# ============================================================
# ANALISIS MOVIELENS DESDE POSTGRESQL - R
# ============================================================

RAIZ <- normalizePath(getwd())

CSV_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "csv"
)

JSON_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "json"
)

LOG_DIR <- file.path(
  RAIZ, "salidas", "movielens", "r", "logs"
)

dir.create(CSV_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(JSON_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create(LOG_DIR, recursive = TRUE, showWarnings = FALSE)

LOG_FILE <- file.path(
  LOG_DIR,
  "01_analisis_movielens_postgresql_r.log"
)

if (file.exists(LOG_FILE)) {
  file.remove(LOG_FILE)
}


# ============================================================
# LOG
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
# DEPENDENCIAS
# ============================================================

necesarios <- c(
  "DBI",
  "RPostgres",
  "jsonlite"
)

faltantes <- necesarios[
  !vapply(
    necesarios,
    requireNamespace,
    quietly = TRUE,
    FUN.VALUE = logical(1)
  )
]

if (length(faltantes) > 0) {

  log_msg(
    "ERROR: faltan paquetes:",
    paste(faltantes, collapse = ", ")
  )

  quit(status = 1)
}

library(DBI)


# ============================================================
# CONEXION
# ============================================================

conexion <- dbConnect(
  RPostgres::Postgres(),
  dbname = Sys.getenv(
    "PGDATABASE",
    "curso_ia"
  ),
  host = Sys.getenv(
    "PGHOST",
    "/var/run/postgresql"
  ),
  port = as.integer(
    Sys.getenv(
      "PGPORT",
      "5432"
    )
  )
)

on.exit(
  dbDisconnect(conexion),
  add = TRUE
)


# ============================================================
# CONSULTAS
# ============================================================

consultas <- list(

  `01_resumen_general` = "
    SELECT
      (SELECT COUNT(*) FROM movielens.movies)
        AS peliculas,
      (SELECT COUNT(*) FROM movielens.ratings)
        AS ratings,
      (SELECT COUNT(*) FROM movielens.tags)
        AS tags,
      (SELECT COUNT(*) FROM movielens.links)
        AS links,
      (SELECT COUNT(*) FROM movielens.genres)
        AS generos,
      (SELECT COUNT(*) FROM movielens.movie_genres)
        AS relaciones_genero,
      COUNT(DISTINCT user_id)
        AS usuarios,
      COUNT(DISTINCT movie_id)
        AS peliculas_valoradas,
      MIN(rating)
        AS rating_min,
      MAX(rating)
        AS rating_max,
      AVG(rating)
        AS rating_medio
    FROM movielens.ratings
  ",

  `02_distribucion_ratings` = "
    SELECT
      rating,
      COUNT(*) AS registros,
      ROUND(
        100.0 * COUNT(*) /
        SUM(COUNT(*)) OVER (),
        4
      ) AS porcentaje
    FROM movielens.ratings
    GROUP BY rating
    ORDER BY rating
  ",

  `03_top_peliculas_valoraciones` = "
    SELECT
      m.movie_id,
      m.title,
      COUNT(*) AS numero_ratings,
      ROUND(AVG(r.rating), 4)
        AS rating_medio
    FROM movielens.movies AS m
    JOIN movielens.ratings AS r
      ON r.movie_id = m.movie_id
    GROUP BY m.movie_id, m.title
    ORDER BY
      numero_ratings DESC,
      rating_medio DESC,
      m.movie_id
    LIMIT 30
  ",

  `04_mejores_peliculas_50_votos` = "
    SELECT
      m.movie_id,
      m.title,
      COUNT(*) AS numero_ratings,
      ROUND(AVG(r.rating), 4)
        AS rating_medio
    FROM movielens.movies AS m
    JOIN movielens.ratings AS r
      ON r.movie_id = m.movie_id
    GROUP BY m.movie_id, m.title
    HAVING COUNT(*) >= 50
    ORDER BY
      rating_medio DESC,
      numero_ratings DESC,
      m.movie_id
    LIMIT 30
  ",

  `05_usuarios_mas_activos` = "
    SELECT
      user_id,
      COUNT(*) AS numero_ratings,
      ROUND(AVG(rating), 4)
        AS rating_medio,
      MIN(to_timestamp(rating_timestamp))
        AS primera_actividad,
      MAX(to_timestamp(rating_timestamp))
        AS ultima_actividad
    FROM movielens.ratings
    GROUP BY user_id
    ORDER BY
      numero_ratings DESC,
      user_id
    LIMIT 30
  ",

  `06_generos` = "
    SELECT
      g.genre,
      COUNT(DISTINCT mg.movie_id)
        AS peliculas,
      COUNT(r.user_id)
        AS numero_ratings,
      ROUND(AVG(r.rating), 4)
        AS rating_medio
    FROM movielens.genres AS g
    JOIN movielens.movie_genres AS mg
      ON mg.genre_id = g.genre_id
    LEFT JOIN movielens.ratings AS r
      ON r.movie_id = mg.movie_id
    GROUP BY g.genre
    ORDER BY
      numero_ratings DESC,
      g.genre
  ",

  `07_actividad_mensual` = "
    SELECT
      date_trunc(
        'month',
        to_timestamp(rating_timestamp)
      ) AS mes,
      COUNT(*) AS numero_ratings,
      COUNT(DISTINCT user_id)
        AS usuarios_activos,
      ROUND(AVG(rating), 4)
        AS rating_medio
    FROM movielens.ratings
    GROUP BY 1
    ORDER BY 1
  ",

  `08_top_tags` = "
    SELECT
      lower(btrim(tag))
        AS tag_normalizado,
      COUNT(*) AS usos
    FROM movielens.tags
    GROUP BY lower(btrim(tag))
    ORDER BY
      usos DESC,
      tag_normalizado
    LIMIT 50
  ",

  `09_peliculas_mas_etiquetadas` = "
    SELECT
      m.movie_id,
      m.title,
      COUNT(t.tag_id)
        AS numero_tags,
      COUNT(
        DISTINCT lower(btrim(t.tag))
      ) AS tags_distintos
    FROM movielens.movies AS m
    JOIN movielens.tags AS t
      ON t.movie_id = m.movie_id
    GROUP BY
      m.movie_id,
      m.title
    ORDER BY
      numero_tags DESC,
      tags_distintos DESC,
      m.movie_id
    LIMIT 30
  ",

  `10_peliculas_sin_ratings` = "
    SELECT
      m.movie_id,
      m.title
    FROM movielens.movies AS m
    LEFT JOIN movielens.ratings AS r
      ON r.movie_id = m.movie_id
    WHERE r.movie_id IS NULL
    ORDER BY m.movie_id
  ",

  `11_ranking_ponderado` = "
    WITH global AS (
      SELECT AVG(rating) AS media_global
      FROM movielens.ratings
    ),
    peliculas AS (
      SELECT
        m.movie_id,
        m.title,
        COUNT(*) AS votos,
        AVG(r.rating) AS rating_medio
      FROM movielens.movies AS m
      JOIN movielens.ratings AS r
        ON r.movie_id = m.movie_id
      GROUP BY
        m.movie_id,
        m.title
    )
    SELECT
      p.movie_id,
      p.title,
      p.votos,
      ROUND(p.rating_medio, 4)
        AS rating_medio,
      ROUND(
        (
          p.votos::numeric /
          (p.votos + 20)
        ) * p.rating_medio
        +
        (
          20::numeric /
          (p.votos + 20)
        ) * g.media_global,
        4
      ) AS rating_ponderado
    FROM peliculas AS p
    CROSS JOIN global AS g
    WHERE p.votos >= 20
    ORDER BY
      rating_ponderado DESC,
      p.votos DESC,
      p.movie_id
    LIMIT 50
  ",

  `12_ratings_por_pelicula` = "
    SELECT
      m.movie_id,
      m.title,
      COUNT(r.user_id)
        AS numero_ratings,
      AVG(r.rating)
        AS rating_medio
    FROM movielens.movies AS m
    LEFT JOIN movielens.ratings AS r
      ON r.movie_id = m.movie_id
    GROUP BY
      m.movie_id,
      m.title
    ORDER BY
      numero_ratings DESC,
      m.movie_id
  "
)


# ============================================================
# EJECUCION
# ============================================================

log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "ANALISIS MOVIELENS DESDE POSTGRESQL - R"
)

log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg(
  "Inicio:",
  format(Sys.time(), "%Y-%m-%dT%H:%M:%S")
)

resultados <- list()

for (nombre in names(consultas)) {

  log_msg("")
  log_msg("Ejecutando:", nombre)

  resultado <- dbGetQuery(
    conexion,
    consultas[[nombre]]
  )

  resultados[[nombre]] <- resultado

  fichero <- file.path(
    CSV_DIR,
    paste0(nombre, "_r.csv")
  )

  write.csv(
    resultado,
    fichero,
    row.names = FALSE,
    na = ""
  )

  log_msg(
    "Filas:",
    nrow(resultado),
    "|",
    fichero
  )
}


# ============================================================
# VALIDACIONES
# ============================================================

resumen <- resultados$`01_resumen_general`

validaciones <- data.frame(
  comprobacion = c(
    "peliculas",
    "ratings",
    "tags",
    "links",
    "generos",
    "relaciones_genero",
    "usuarios",
    "peliculas_valoradas",
    "peliculas_sin_ratings",
    "suma_distribucion_ratings"
  ),

  esperado = c(
    9742,
    100836,
    3683,
    9742,
    20,
    22084,
    610,
    9724,
    18,
    100836
  ),

  obtenido = c(
    resumen$peliculas[1],
    resumen$ratings[1],
    resumen$tags[1],
    resumen$links[1],
    resumen$generos[1],
    resumen$relaciones_genero[1],
    resumen$usuarios[1],
    resumen$peliculas_valoradas[1],
    nrow(
      resultados$`10_peliculas_sin_ratings`
    ),
    sum(
      resultados$`02_distribucion_ratings`$registros
    )
  ),

  stringsAsFactors = FALSE
)

validaciones$valido <- (
  validaciones$esperado
  ==
  validaciones$obtenido
)

write.csv(
  validaciones,
  file.path(
    CSV_DIR,
    "13_validaciones_movielens_r.csv"
  ),
  row.names = FALSE
)

todo_valido <- all(
  validaciones$valido
)


# ============================================================
# CONTRASTE CON RESULTADO PYTHON
# ============================================================

python_resumen <- file.path(
  RAIZ,
  "salidas",
  "movielens",
  "python",
  "csv",
  "01_resumen_general.csv"
)

contraste <- data.frame()

if (file.exists(python_resumen)) {

  py <- read.csv(
    python_resumen,
    check.names = FALSE
  )

  metricas <- c(
    "peliculas",
    "ratings",
    "tags",
    "links",
    "generos",
    "relaciones_genero",
    "usuarios",
    "peliculas_valoradas",
    "rating_medio"
  )

  python_valores <- vapply(
    metricas,
    function(m) as.numeric(py[[m]][1]),
    numeric(1)
  )

  r_valores <- vapply(
    metricas,
    function(m) as.numeric(as.character(resumen[[m]][1])),
    numeric(1)
  )

  contraste <- data.frame(
    metrica = metricas,
    python = python_valores,
    r = r_valores,
    stringsAsFactors = FALSE
  )

  contraste$coincide <- mapply(
    function(a, b) {
      isTRUE(
        all.equal(
          a,
          b,
          tolerance = 1e-10
        )
      )
    },
    contraste$python,
    contraste$r
  )

  write.csv(
    contraste,
    file.path(
      CSV_DIR,
      "14_contraste_python_r.csv"
    ),
    row.names = FALSE
  )
}

# ============================================================
# JSON
# ============================================================

ranking <- resultados$`11_ranking_ponderado`

json_data <- list(
  dataset =
    "MovieLens ml-latest-small",

  lenguaje =
    "R",

  fuente =
    "PostgreSQL curso_ia",

  fecha_ejecucion =
    format(
      Sys.time(),
      "%Y-%m-%dT%H:%M:%S"
    ),

  peliculas =
    resumen$peliculas[1],

  ratings =
    resumen$ratings[1],

  tags =
    resumen$tags[1],

  links =
    resumen$links[1],

  generos =
    resumen$generos[1],

  relaciones_genero =
    resumen$relaciones_genero[1],

  usuarios =
    resumen$usuarios[1],

  peliculas_valoradas =
    resumen$peliculas_valoradas[1],

  rating_medio =
    resumen$rating_medio[1],

  peliculas_sin_ratings =
    nrow(
      resultados$`10_peliculas_sin_ratings`
    ),

  validacion_completa =
    todo_valido,

  mejor_ranking_ponderado = list(
    movie_id =
      ranking$movie_id[1],

    title =
      ranking$title[1],

    votos =
      ranking$votos[1],

    rating_medio =
      ranking$rating_medio[1],

    rating_ponderado =
      ranking$rating_ponderado[1]
  )
)

jsonlite::write_json(
  json_data,
  file.path(
    JSON_DIR,
    "01_resumen_analisis_movielens_r.json"
  ),
  pretty = TRUE,
  auto_unbox = TRUE
)


# ============================================================
# LOG FINAL
# ============================================================

log_msg("")
log_msg(
  paste(rep("=", 72), collapse = "")
)

log_msg("RESUMEN GENERAL")

log_msg(
  paste(rep("=", 72), collapse = "")
)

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


if (nrow(contraste) > 0) {

  log_msg("")
  log_msg("CONTRASTE PYTHON <-> R")

  captura <- capture.output(
    print(
      contraste,
      row.names = FALSE
    )
  )

  for (linea in captura) {
    log_msg(linea)
  }
}


log_msg("")
log_msg(
  "VALIDACION COMPLETA:",
  todo_valido
)

if (!todo_valido) {
  stop(
    "Alguna validacion R de MovieLens ha fallado."
  )
}


log_msg("")
log_msg("ANALISIS R COMPLETADO")

log_msg(
  "CSV:",
  CSV_DIR
)

log_msg(
  "JSON:",
  JSON_DIR
)

log_msg(
  "Fin:",
  format(Sys.time(), "%Y-%m-%dT%H:%M:%S")
)

log_msg(
  paste(rep("=", 72), collapse = "")
)
