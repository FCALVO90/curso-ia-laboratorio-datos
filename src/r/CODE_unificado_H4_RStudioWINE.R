# ================================================================
# H4 WINE - PIPELINE MAESTRO (R / RStudio)
# SOLO POSTGRESQL
#
# Funcionalidades:
# - Lectura de datos desde PostgreSQL
# - EDA y estadísticas descriptivas
# - Análisis de correlaciones
# - Detección de nulos y duplicados
# - Particiones reproducibles train/validation/test
# - Exportación de CSV
# - Generación de gráficos
# - Persistencia de resultados derivados en PostgreSQL
# - Creación de vistas BI para Grafana, Superset y Metabase
#
# NO UTILIZA MONGODB
# NO CONECTA CON MONGODB
# NO ESCRIBE EN MONGODB
#
# Paquetes:
# install.packages(c("DBI","RPostgres","ggplot2","jsonlite","digest"))
#
# Variables de entorno:
# PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD
# ================================================================


# ---------------- CONFIGURACIÓN ----------------

find_project_root <- function() {
  
  wd <- normalizePath(getwd(), winslash="/", mustWork=FALSE)
  
  if (basename(wd) == "r" && basename(dirname(wd)) == "src") {
    return(dirname(dirname(wd)))
  }
  
  if (dir.exists(file.path(wd, "src")) ||
      dir.exists(file.path(wd, "datos"))) {
    return(wd)
  }
  
  candidate <- normalizePath(
    file.path(wd, "..", ".."),
    winslash="/",
    mustWork=FALSE
  )
  
  if (dir.exists(file.path(candidate, "src")) ||
      dir.exists(file.path(candidate, "datos"))) {
    return(candidate)
  }
  
  wd
}


ROOT <- find_project_root()

OUT <- file.path(ROOT, "salidas", "h4_wine", "r")

CSV_DIR <- file.path(OUT, "csv")
FIG_DIR <- file.path(OUT, "graficos")

dir.create(CSV_DIR, recursive=TRUE, showWarnings=FALSE)
dir.create(FIG_DIR, recursive=TRUE, showWarnings=FALSE)


# ---------------- POSTGRESQL ----------------

PGHOST <- Sys.getenv("PGHOST", "localhost")
PGPORT <- as.integer(Sys.getenv("PGPORT", "5432"))
PGDATABASE <- Sys.getenv("PGDATABASE", "curso_ia")
PGUSER <- Sys.getenv("PGUSER", "curso_ia")
PGPASSWORD <- Sys.getenv("PGPASSWORD", "")

EXPECTED_ROWS <- 6497L


# ---------------- VARIABLES ----------------

NUMERIC <- c(
  "fixed_acidity",
  "volatile_acidity",
  "citric_acid",
  "residual_sugar",
  "chlorides",
  "free_sulfur_dioxide",
  "total_sulfur_dioxide",
  "density",
  "ph",
  "sulphates",
  "alcohol",
  "quality"
)

PREDICTORS <- setdiff(NUMERIC, "quality")


# ---------------- PAQUETES ----------------

needed <- c(
  "DBI",
  "RPostgres",
  "ggplot2",
  "jsonlite",
  "digest"
)

missing <- needed[
  !vapply(needed, requireNamespace, logical(1), quietly=TRUE)
]

if (length(missing)) {
  stop(
    "Instala los paquetes que faltan: ",
    paste(missing, collapse=", ")
  )
}


# ---------------- CONEXIÓN POSTGRESQL ----------------

pg_connect <- function() {
  
  args <- list(
    drv=RPostgres::Postgres(),
    host=PGHOST,
    port=PGPORT,
    dbname=PGDATABASE,
    user=PGUSER
  )
  
  if (nzchar(PGPASSWORD)) {
    args$password <- PGPASSWORD
  }
  
  do.call(DBI::dbConnect, args)
}


# ---------------- LECTURA DE POSTGRESQL ----------------

load_data <- function() {
  
  con <- pg_connect()
  
  on.exit(DBI::dbDisconnect(con), add=TRUE)
  
  cat("\nConectado a PostgreSQL.\n")
  
  cat("Base de datos:", PGDATABASE, "\n")
  
  cat("Esquema: wine\n")
  
  cat("Tabla: mediciones\n\n")
  
  df <- DBI::dbGetQuery(
    con,
    'SELECT * FROM "wine"."mediciones" ORDER BY wine_id'
  )
  
  names(df) <- tolower(
    gsub(" ", "_", trimws(names(df)))
  )
  
  required <- c("tipo_vino", NUMERIC, "wine_id")
  
  missing_cols <- setdiff(required, names(df))
  
  if (length(missing_cols)) {
    stop(
      "Faltan columnas en PostgreSQL: ",
      paste(missing_cols, collapse=", ")
    )
  }
  
  df$wine_id <- as.numeric(df$wine_id)
  
  df$tipo_vino <- tolower(
    trimws(as.character(df$tipo_vino))
  )
  
  for (v in NUMERIC) {
    df[[v]] <- suppressWarnings(
      as.numeric(df[[v]])
    )
  }
  
  df <- df[order(df$wine_id), , drop=FALSE]
  
  if (anyNA(df$wine_id) || anyDuplicated(df$wine_id)) {
    stop("wine_id contiene nulos o duplicados.")
  }
  
  df
}


# ---------------- PARTICIONES DETERMINISTAS ----------------

canonical_group <- function(row) {
  
  vals <- c(
    as.character(row[["tipo_vino"]]),
    
    vapply(
      PREDICTORS,
      function(v) {
        
        x <- as.numeric(row[[v]])
        
        if (is.na(x)) {
          "NA"
        } else {
          sprintf("%.10f", x)
        }
        
      },
      character(1)
    )
  )
  
  paste(vals, collapse="|")
}


hex_bucket <- function(h) {
  
  digits <- strsplit(
    substr(h, 1, 8),
    "",
    fixed=TRUE
  )[[1]]
  
  vals <- match(
    tolower(digits),
    c(as.character(0:9), letters[1:6])
  ) - 1
  
  as.integer(
    sum(vals * 16^(7:0)) %% 100
  )
}


make_partitions <- function(df) {
  
  canonical <- vapply(
    seq_len(nrow(df)),
    function(i) {
      canonical_group(df[i,,drop=FALSE])
    },
    character(1)
  )
  
  hashes <- vapply(
    canonical,
    function(x) {
      digest::digest(
        x,
        algo="md5",
        serialize=FALSE
      )
    },
    character(1)
  )
  
  buckets <- vapply(
    hashes,
    hex_bucket,
    integer(1)
  )
  
  part <- ifelse(
    buckets < 60,
    "train",
    ifelse(
      buckets < 80,
      "validation",
      "test"
    )
  )
  
  result <- data.frame(
    wine_id=df$wine_id,
    particion=part,
    grupo_hash=hashes,
    stringsAsFactors=FALSE
  )
  
  if (any(
    vapply(
      split(result$particion, result$grupo_hash),
      function(x) length(unique(x)) > 1,
      logical(1)
    )
  )) {
    stop("Un grupo aparece en más de una partición.")
  }
  
  result
}


# ---------------- EDA Y GRÁFICOS ----------------

build_eda <- function(df) {
  
  split_df <- split(df, df$tipo_vino)
  
  # RESUMEN ESTADÍSTICO
  
  resumen <- do.call(
    rbind,
    lapply(
      split_df,
      function(g) {
        
        out <- data.frame(
          tipo_vino=as.character(g$tipo_vino[1]),
          registros=nrow(g),
          stringsAsFactors=FALSE
        )
        
        for (v in NUMERIC) {
          
          z <- g[[v]]
          
          out[[paste0(v,"_count")]] <- sum(!is.na(z))
          
          out[[paste0(v,"_mean")]] <-
            if (all(is.na(z))) NA_real_ else mean(z, na.rm=TRUE)
          
          out[[paste0(v,"_std")]] <-
            if (sum(!is.na(z)) < 2) NA_real_ else sd(z, na.rm=TRUE)
          
          out[[paste0(v,"_min")]] <-
            if (all(is.na(z))) NA_real_ else min(z, na.rm=TRUE)
          
          out[[paste0(v,"_median")]] <-
            if (all(is.na(z))) NA_real_ else median(z, na.rm=TRUE)
          
          out[[paste0(v,"_max")]] <-
            if (all(is.na(z))) NA_real_ else max(z, na.rm=TRUE)
        }
        
        out
      }
    )
  )
  
  
  # DISTRIBUCIÓN DE CALIDAD
  
  calidad <- as.data.frame(
    table(
      tipo_vino=df$tipo_vino,
      quality=df$quality
    ),
    stringsAsFactors=FALSE
  )
  
  names(calidad)[3] <- "registros"
  
  calidad <- calidad[
    calidad$registros > 0,
    ,
    drop=FALSE
  ]
  
  
  # CORRELACIONES
  
  correlaciones <- do.call(
    rbind,
    lapply(
      split_df,
      function(g) {
        
        cm <- stats::cor(
          g[NUMERIC],
          use="pairwise.complete.obs"
        )
        
        z <- as.data.frame(
          as.table(cm),
          stringsAsFactors=FALSE
        )
        
        names(z) <- c(
          "variable_1",
          "variable_2",
          "correlacion"
        )
        
        z$tipo_vino <- as.character(g$tipo_vino[1])
        
        z[, c(
          "tipo_vino",
          "variable_1",
          "variable_2",
          "correlacion"
        )]
      }
    )
  )
  
  
  # NULOS
  
  nulos <- data.frame(
    variable=names(df),
    nulos=vapply(
      df,
      function(x) sum(is.na(x)),
      integer(1)
    )
  )
  
  
  # DUPLICADOS
  
  duplicados <- sum(
    duplicated(
      df[c("tipo_vino", PREDICTORS)]
    )
  )
  
  
  # EXPORTACIÓN CSV
  
  write.csv(
    resumen,
    file.path(CSV_DIR, "eda_resumen_tipo.csv"),
    row.names=FALSE
  )
  
  write.csv(
    calidad,
    file.path(CSV_DIR, "eda_calidad.csv"),
    row.names=FALSE
  )
  
  write.csv(
    correlaciones,
    file.path(CSV_DIR, "eda_correlaciones.csv"),
    row.names=FALSE
  )
  
  write.csv(
    nulos,
    file.path(CSV_DIR, "eda_nulos.csv"),
    row.names=FALSE
  )
  
  
  # GRÁFICOS POR TIPO DE VINO
  
  for (tipo in names(split_df)) {
    
    g <- split_df[[tipo]]
    
    # Distribución de calidad
    
    p1 <- ggplot2::ggplot(
      g,
      ggplot2::aes(x=factor(quality))
    ) +
      
      ggplot2::geom_bar() +
      
      ggplot2::labs(
        title=paste("Distribución de calidad -", tipo),
        x="Calidad",
        y="Registros"
      ) +
      
      ggplot2::theme_minimal()
    
    
    ggplot2::ggsave(
      file.path(
        FIG_DIR,
        paste0("calidad_", tipo, ".png")
      ),
      p1,
      width=8,
      height=5,
      dpi=140
    )
    
    
    # Correlación con quality
    
    cm <- stats::cor(
      g[NUMERIC],
      use="pairwise.complete.obs"
    )[,"quality"]
    
    cd <- data.frame(
      variable=names(cm)[names(cm)!="quality"],
      correlacion=as.numeric(
        cm[names(cm)!="quality"]
      )
    )
    
    p2 <- ggplot2::ggplot(
      cd,
      ggplot2::aes(
        x=reorder(variable, correlacion),
        y=correlacion
      )
    ) +
      
      ggplot2::geom_col() +
      
      ggplot2::coord_flip() +
      
      ggplot2::labs(
        title=paste("Correlación con quality -", tipo),
        x=NULL,
        y="Correlación"
      ) +
      
      ggplot2::theme_minimal()
    
    
    ggplot2::ggsave(
      file.path(
        FIG_DIR,
        paste0("correlacion_quality_", tipo, ".png")
      ),
      p2,
      width=8,
      height=5,
      dpi=140
    )
  }
  
  
  # ALCOHOL POR TIPO
  
  p3 <- ggplot2::ggplot(
    df,
    ggplot2::aes(
      x=tipo_vino,
      y=alcohol
    )
  ) +
    
    ggplot2::geom_boxplot() +
    
    ggplot2::labs(
      title="Alcohol por tipo de vino",
      x="Tipo de vino",
      y="Alcohol"
    ) +
    
    ggplot2::theme_minimal()
  
  
  ggplot2::ggsave(
    file.path(FIG_DIR, "alcohol_por_tipo.png"),
    p3,
    width=8,
    height=5,
    dpi=140
  )
  
  
  list(
    resumen=resumen,
    calidad=calidad,
    correlaciones=correlaciones,
    nulos=nulos,
    duplicados=duplicados
  )
}


# ---------------- PERSISTENCIA POSTGRESQL ----------------

persist_postgres <- function(parts, eda) {
  
  con <- pg_connect()
  
  on.exit(DBI::dbDisconnect(con), add=TRUE)
  
  cat("\nPersistiendo resultados en PostgreSQL...\n")
  
  DBI::dbExecute(
    con,
    "CREATE SCHEMA IF NOT EXISTS wine"
  )
  
  
  # ELIMINAR VISTAS ANTERIORES
  
  view_names <- c(
    "vw_h4_kpis",
    "vw_h4_calidad_tipo",
    "vw_h4_particiones",
    "vw_h4_correlaciones",
    "vw_h4_eda_resumen",
    "vw_h4_nulos"
  )
  
  for (v in view_names) {
    
    DBI::dbExecute(
      con,
      paste(
        "DROP VIEW IF EXISTS wine.",
        v,
        "CASCADE"
      )
    )
  }
  
  
  # TABLAS DERIVADAS
  
  tables <- list(
    
    particiones_h4=parts,
    
    h4_eda_resumen_tipo=eda$resumen,
    
    h4_eda_calidad=eda$calidad,
    
    h4_eda_correlaciones=eda$correlaciones,
    
    h4_eda_nulos=eda$nulos
  )
  
  
  for (nm in names(tables)) {
    
    DBI::dbWriteTable(
      con,
      DBI::Id(
        schema="wine",
        table=nm
      ),
      tables[[nm]],
      overwrite=TRUE,
      row.names=FALSE
    )
    
    cat("[OK] Tabla creada:", nm, "\n")
  }
  
  
  # VISTAS BI
  
  sql <- c(
    
    "
    CREATE VIEW wine.vw_h4_kpis AS
    SELECT
        COUNT(*)::bigint AS registros,
        ROUND(AVG(quality)::numeric,4) AS calidad_media,
        ROUND(AVG(alcohol)::numeric,4) AS alcohol_medio,
        ROUND(AVG(density)::numeric,6) AS densidad_media,
        COUNT(*) FILTER (WHERE quality>=7)::bigint AS vinos_calidad_alta,
        COUNT(*) FILTER (WHERE tipo_vino='red')::bigint AS tintos,
        COUNT(*) FILTER (WHERE tipo_vino='white')::bigint AS blancos
    FROM wine.mediciones
    ",
    
    "
    CREATE VIEW wine.vw_h4_calidad_tipo AS
    SELECT
        tipo_vino,
        quality AS calidad,
        COUNT(*)::bigint AS registros,
        ROUND(AVG(alcohol)::numeric,4) AS alcohol_medio
    FROM wine.mediciones
    GROUP BY tipo_vino,quality
    ",
    
    "
    CREATE VIEW wine.vw_h4_particiones AS
    SELECT
        p.particion,
        m.tipo_vino,
        COUNT(*)::bigint AS registros,
        ROUND(AVG(m.quality)::numeric,4) AS calidad_media,
        ROUND(AVG(m.alcohol)::numeric,4) AS alcohol_medio
    FROM wine.mediciones m
    JOIN wine.particiones_h4 p USING(wine_id)
    GROUP BY p.particion,m.tipo_vino
    ",
    
    "
    CREATE VIEW wine.vw_h4_correlaciones AS
    SELECT *
    FROM wine.h4_eda_correlaciones
    ",
    
    "
    CREATE VIEW wine.vw_h4_eda_resumen AS
    SELECT *
    FROM wine.h4_eda_resumen_tipo
    ",
    
    "
    CREATE VIEW wine.vw_h4_nulos AS
    SELECT *
    FROM wine.h4_eda_nulos
    "
  )
  
  
  for (q in sql) {
    DBI::dbExecute(con, q)
  }
  
  cat("\n[OK] Vistas BI creadas en PostgreSQL.\n")
}


# ---------------- EJECUCIÓN PRINCIPAL ----------------

cat("\n")
cat("============================================================\n")
cat("H4 WINE - PIPELINE COMPLETO R\n")
cat("SOLO POSTGRESQL\n")
cat("============================================================\n")

cat("Proyecto:", ROOT, "\n")

cat("Base de datos:", PGDATABASE, "\n")

cat("Servidor:", PGHOST, "\n")


# 01. LECTURA

cat("\n01. LECTURA DE DATOS\n")

df <- load_data()

cat("Filas leídas:", nrow(df), "\n")


if (nrow(df) != EXPECTED_ROWS) {
  
  stop(
    "Se esperaban ",
    EXPECTED_ROWS,
    " filas; se han leído ",
    nrow(df),
    "."
  )
}


if (anyNA(df$tipo_vino)) {
  stop("tipo_vino contiene nulos.")
}


# 02. PARTICIONES

cat("\n02. GENERACIÓN DE PARTICIONES\n")

parts <- make_partitions(df)

cat("\nDistribución de particiones:\n")

print(table(parts$particion))


# 03. EDA

cat("\n03. ANÁLISIS EXPLORATORIO DE DATOS\n")

eda <- build_eda(df)

cat("Duplicados:", eda$duplicados, "\n")


# 04. EXPORTACIÓN DE PARTICIONES

cat("\n04. EXPORTACIÓN DE PARTICIONES CSV\n")

write.csv(
  parts,
  file.path(CSV_DIR, "particiones_wine.csv"),
  row.names=FALSE
)

full <- merge(
  df,
  parts,
  by="wine_id",
  all.x=TRUE,
  sort=FALSE
)


for (p in c("train", "validation", "test")) {
  
  write.csv(
    full[full$particion==p,,drop=FALSE],
    file.path(
      CSV_DIR,
      paste0("wine_", p, ".csv")
    ),
    row.names=FALSE
  )
  
  cat(
    "[OK] Exportada partición:",
    p,
    "\n"
  )
}


# 05. POSTGRESQL

cat("\n05. PERSISTENCIA POSTGRESQL\n")

persist_postgres(parts, eda)


# 06. INFORME FINAL

report <- list(
  
  filas=nrow(df),
  
  duplicados_predictores=eda$duplicados,
  
  particiones=as.list(
    table(parts$particion)
  ),
  
  fuente_lectura="PostgreSQL",
  
  destino_persistencia="PostgreSQL",
  
  directorio_resultados=OUT
)


jsonlite::write_json(
  report,
  file.path(OUT, "informe_h4.json"),
  pretty=TRUE,
  auto_unbox=TRUE
)


# 07. RESUMEN

cat("\n")
cat("============================================================\n")
cat("H4 WINE - PROCESO FINALIZADO\n")
cat("============================================================\n")
print(report)
cat("\nResultados CSV:", CSV_DIR, "\n")
cat("Gráficos:", FIG_DIR, "\n")
cat("\n[OK] EDA completado.\n")
cat("[OK] Particiones generadas.\n")
cat("[OK] CSV exportados.\n")
cat("[OK] Gráficos generados.\n")
cat("[OK] Tablas derivadas guardadas en PostgreSQL.\n")
cat("[OK] Vistas BI creadas en PostgreSQL.\n")
cat("\nPIPELINE FINALIZADO CORRECTAMENTE.\n")
