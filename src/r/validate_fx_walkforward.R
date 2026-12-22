#!/usr/bin/env Rscript

# ============================================================================
# AUDIT TRACE LAYER (2026-12): diagnostic-only, no model/hyperparameter changes.
# To disable informational prints: export PIPELINE_TRACE=0
# This logger deliberately does not alter random seeds, SQL, model fits or data.
# ============================================================================
.audit_trace_enabled <- !identical(Sys.getenv("PIPELINE_TRACE", "1"), "0")
.audit_trace_start <- Sys.time()
.audit_trace <- function(stage, detail="") {
  if (!isTRUE(.audit_trace_enabled)) return(invisible(NULL))
  message(sprintf("[AUDIT][%s][%s][%s] %s",format(Sys.time(),"%Y-%m-%d %H:%M:%S"),
                  basename(sys.frame(1)$ofile %||% .audit_trace_file),stage,detail))
  invisible(NULL)
}
# Do not require any extra packages just for tracing.
`%||%` <- function(x,y) if(is.null(x) || length(x)==0L || is.na(x[1L])) y else x
.audit_trace_file <- "validate_fx_walkforward.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))

# =============================================================================
# FX WALK-FORWARD VALIDATION - V5.0
# =============================================================================
#
# OBJETIVO
# --------
# Validar, fuera de muestra y sin fuga temporal, los modelos FX para varias
# divisas y horizontes. La V5 sustituye la validacion puntual XGB vs ZERO por:
#
#   divisas    : USD, GBP (configurable)
#   horizontes : H5, H60 (configurable)
#   modelos    : ZERO, OLS, RF, XGB, NN y ENSEMBLE
#
# El target es el log-retorno de currency_to_eur:
#
#   target_H = log(FX[t + H] / FX[t])
#
# donde currency_to_eur representa los EUR recibidos por una unidad de moneda
# local. Un retorno positivo implica apreciacion de la divisa frente al EUR.
#
# PRINCIPIOS
# ----------
# 1. No modifica las tablas existentes de modelos, predicciones, carteras o
#    Top Picks.
# 2. Conserva yahoo_finance.fx_walkforward_metrics como historico V4.
# 3. Crea dos tablas V5 nuevas:
#      - yahoo_finance.fx_walkforward_predictions
#      - yahoo_finance.fx_walkforward_model_metrics
# 4. Persiste cada prediccion OOS y su residuo. Estos residuos permitiran crear
#    posteriormente intervalos predictivos empiricos al 99 % y cinco escenarios
#    probabilisticos en fx_forecast_mode_v5.R.
# 5. Mantiene la regla antileakage:
#
#      target_date <= origin_date
#
# 6. El benchmark ZERO siempre predice log-retorno 0.
#
# NOTA SOBRE EL 99 %
# ------------------
# Esta validacion guarda los residuos necesarios para estimar cuantiles 0,5 % y
# 99,5 %. No afirma una precision del 99 %. Con pocas observaciones OOS, las
# colas son inestables; el script informa del numero de residuos disponibles.
#
# VARIABLES DE ENTORNO PRINCIPALES
# --------------------------------
# FX_WF_CURRENCIES       USD,GBP
# FX_WF_HORIZONS         5,60
# FX_WF_MODELS           zero,ols,rf,xgb,nn,ensemble
# FX_WF_HISTORY_START    2000-01-01
# FX_WF_FOLDS            250
# FX_WF_STEP_SESSIONS    10
# FX_WF_MIN_TRAIN_ROWS   2000
# FX_WF_RF_TREES         300
# FX_WF_XGB_ROUNDS       400
# FX_WF_NN_SIZE          6
# FX_WF_NN_MAXIT         300
# FX_WF_SEED             42
# FX_WF_WRITE_LEGACY     false
#
# EJECUCION
# ---------
# Rscript src/r/validate_fx_walkforward.R
#
# Ejemplo rapido de prueba:
# FX_WF_CURRENCIES=USD FX_WF_HORIZONS=5 FX_WF_FOLDS=12 \
# FX_WF_STEP_SESSIONS=20 Rscript src/r/validate_fx_walkforward.R
# =============================================================================

suppressPackageStartupMessages({
  library(DBI)
  library(RPostgres)
  library(data.table)
  library(randomForest)
  library(xgboost)
  library(nnet)
})

msg <- function(...) message(format(Sys.time(), "%H:%M:%S"), " ", ...)
stopf <- function(...) stop(sprintf(...), call. = FALSE)

# =============================================================================
# 1. PROYECTO, CREDENCIALES Y CONEXION
# =============================================================================

home_dir <- Sys.getenv("HOME")
if (!nzchar(home_dir)) stop("HOME environment variable is empty")

base_dir <- normalizePath(file.path(home_dir, "curso_ia"), mustWork = TRUE)
env_file <- file.path(base_dir, ".env.credentials")
if (!file.exists(env_file)) stop(".env.credentials not found: ", env_file)

read_env_file <- function(path) {
  lines <- trimws(readLines(path, warn = FALSE, encoding = "UTF-8"))
  lines <- lines[nzchar(lines) & !grepl("^#", lines)]
  lines <- sub("^export[[:space:]]+", "", lines)
  lines <- lines[grepl("=", lines, fixed = TRUE)]
  keys <- trimws(sub("=.*$", "", lines))
  vals <- trimws(sub("^[^=]*=", "", lines))
  vals <- sub('^"(.*)"$', "\\1", vals)
  vals <- sub("^'(.*)'$", "\\1", vals)
  as.list(setNames(vals, keys))
}

env <- read_env_file(env_file)
required_env <- c("PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD")
missing_env <- required_env[!required_env %in% names(env)]
if (length(missing_env)) {
  stop("Missing PostgreSQL credentials: ", paste(missing_env, collapse = ", "))
}

con <- dbConnect(
  RPostgres::Postgres(),
  host = env$PGHOST,
  port = as.integer(env$PGPORT),
  dbname = env$PGDATABASE,
  user = env$PGUSER,
  password = env$PGPASSWORD,
  connect_timeout = 15
)
on.exit(if (DBI::dbIsValid(con)) DBI::dbDisconnect(con), add = TRUE)

# =============================================================================
# 2. CONFIGURACION
# =============================================================================

parse_csv_chars <- function(value) {
  x <- unique(tolower(trimws(strsplit(value, ",", fixed = TRUE)[[1]])))
  x[nzchar(x)]
}

parse_csv_ints <- function(value) {
  raw <- trimws(strsplit(value, ",", fixed = TRUE)[[1]])
  x <- suppressWarnings(as.integer(raw))
  if (!length(x) || anyNA(x)) stop("Invalid integer list: ", value)
  unique(x)
}

parse_bool <- function(value, default = FALSE) {
  value <- tolower(trimws(value))
  if (!nzchar(value)) return(default)
  if (value %in% c("1", "true", "yes", "y", "si", "s")) return(TRUE)
  if (value %in% c("0", "false", "no", "n")) return(FALSE)
  stop("Invalid boolean value: ", value)
}

currencies <- toupper(parse_csv_chars(Sys.getenv("FX_WF_CURRENCIES", "USD,GBP")))
horizons <- sort(parse_csv_ints(Sys.getenv("FX_WF_HORIZONS", "5,60")))
requested_models <- parse_csv_chars(Sys.getenv(
  "FX_WF_MODELS", "zero,ols,rf,xgb,nn,ensemble"
))

allowed_models <- c("zero", "ols", "rf", "xgb", "nn", "ensemble")
unknown_models <- setdiff(requested_models, allowed_models)
if (length(unknown_models)) {
  stop("Unsupported FX_WF_MODELS: ", paste(unknown_models, collapse = ", "))
}
model_names <- allowed_models[allowed_models %in% requested_models]
if (!length(model_names)) stop("FX_WF_MODELS selected no models")
if (!"zero" %in% model_names) model_names <- c("zero", model_names)

history_start <- as.Date(Sys.getenv("FX_WF_HISTORY_START", "2000-01-01"))
n_folds <- suppressWarnings(as.integer(Sys.getenv("FX_WF_FOLDS", "250")))
step_sessions <- suppressWarnings(as.integer(Sys.getenv("FX_WF_STEP_SESSIONS", "10")))
min_train_rows <- suppressWarnings(as.integer(Sys.getenv("FX_WF_MIN_TRAIN_ROWS", "2000")))
rf_trees <- suppressWarnings(as.integer(Sys.getenv("FX_WF_RF_TREES", "300")))
xgb_rounds <- suppressWarnings(as.integer(Sys.getenv("FX_WF_XGB_ROUNDS", "400")))
nn_size <- suppressWarnings(as.integer(Sys.getenv("FX_WF_NN_SIZE", "6")))
nn_maxit <- suppressWarnings(as.integer(Sys.getenv("FX_WF_NN_MAXIT", "300")))
seed <- suppressWarnings(as.integer(Sys.getenv("FX_WF_SEED", "42")))
write_legacy <- parse_bool(Sys.getenv("FX_WF_WRITE_LEGACY", "false"))

if (!length(currencies) || any(!grepl("^[A-Z]{3}$", currencies)) || any(currencies == "EUR"))
  stop("FX_WF_CURRENCIES must contain non-EUR 3-letter currency codes")
if (!length(horizons) || any(horizons < 1L)) stop("FX_WF_HORIZONS must contain positive integers")
if (is.na(history_start)) stop("FX_WF_HISTORY_START is invalid")
if (is.na(n_folds) || n_folds < 3L) stop("FX_WF_FOLDS must be >= 3")
if (is.na(step_sessions) || step_sessions < 1L) stop("FX_WF_STEP_SESSIONS must be >= 1")
if (is.na(min_train_rows) || min_train_rows < 500L) stop("FX_WF_MIN_TRAIN_ROWS must be >= 500")
if (is.na(rf_trees) || rf_trees < 100L) stop("FX_WF_RF_TREES must be >= 100")
if (is.na(xgb_rounds) || xgb_rounds < 100L) stop("FX_WF_XGB_ROUNDS must be >= 100")
if (is.na(nn_size) || nn_size < 1L) stop("FX_WF_NN_SIZE must be >= 1")
if (is.na(nn_maxit) || nn_maxit < 50L) stop("FX_WF_NN_MAXIT must be >= 50")
if (is.na(seed)) stop("FX_WF_SEED is invalid")

set.seed(seed)

feature_cols <- c(
  "return_1", "momentum_5", "momentum_20", "momentum_60",
  "volatility_5", "volatility_20", "volatility_60",
  "distance_sma_5", "distance_sma_20", "distance_sma_60",
  "rsi_14", "drawdown_60", "day_of_week", "month"
)

run_id <- paste0("fx_wf_v5_", format(Sys.time(), "%Y%m%d_%H%M%S"))
out_dir <- file.path(base_dir, "salidas", "yfinance", "r", "fx")
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

msg("============================================================================")
msg("FX WALK-FORWARD VALIDATION V5.0")
msg("============================================================================")
msg("Run ID          : ", run_id)
msg("Currencies      : ", paste(currencies, collapse = ", "))
msg("Horizons        : ", paste0("H", horizons, collapse = ", "))
msg("Models          : ", paste(toupper(model_names), collapse = ", "))
msg("History start   : ", history_start)
msg("Requested folds : ", n_folds, " per currency/horizon")
msg("Origin step     : ", step_sessions, " FX observations")
msg("Minimum train   : ", format(min_train_rows, big.mark = ","))
msg("RF trees        : ", rf_trees)
msg("XGB rounds      : ", xgb_rounds)
msg("NN size/maxit   : ", nn_size, "/", nn_maxit)
msg("Benchmark       : ZERO")
msg("Legacy write    : ", write_legacy)
msg("============================================================================")

if (n_folds < 200L) {
  msg("[WARNING] Fewer than 200 requested folds: empirical 0.5%/99.5% tails will be unstable")
}
if (step_sessions < max(horizons)) {
  msg("[INFO] Origin spacing is smaller than the largest horizon; OOS targets may overlap")
  msg("[INFO] Overlap is permitted for residual collection but observations are not independent")
}

# =============================================================================
# 3. TABLAS V5
# =============================================================================

create_v5_tables <- function(con) {
  dbExecute(con, "CREATE SCHEMA IF NOT EXISTS yahoo_finance")

  dbExecute(con, "
    CREATE TABLE IF NOT EXISTS yahoo_finance.fx_walkforward_predictions (
      run_id TEXT NOT NULL,
      fold INTEGER NOT NULL,
      currency_code VARCHAR(3) NOT NULL,
      horizon_sessions INTEGER NOT NULL,
      model_name TEXT NOT NULL,
      origin_date DATE NOT NULL,
      target_date DATE NOT NULL,
      train_start DATE,
      train_end_target DATE,
      training_rows INTEGER NOT NULL,
      fx_at_origin DOUBLE PRECISION NOT NULL,
      actual_log_return DOUBLE PRECISION NOT NULL,
      actual_return DOUBLE PRECISION NOT NULL,
      predicted_log_return DOUBLE PRECISION NOT NULL,
      predicted_return DOUBLE PRECISION NOT NULL,
      residual DOUBLE PRECISION NOT NULL,
      absolute_error DOUBLE PRECISION NOT NULL,
      squared_error DOUBLE PRECISION NOT NULL,
      direction_correct BOOLEAN NOT NULL,
      beats_zero BOOLEAN NOT NULL,
      target_overlap_possible BOOLEAN NOT NULL DEFAULT FALSE,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      PRIMARY KEY(run_id,currency_code,horizon_sessions,fold,model_name)
    )")

  dbExecute(con, "
    CREATE INDEX IF NOT EXISTS idx_fx_wf_predictions_lookup
    ON yahoo_finance.fx_walkforward_predictions
      (currency_code,horizon_sessions,model_name,origin_date)")

  dbExecute(con, "
    CREATE INDEX IF NOT EXISTS idx_fx_wf_predictions_residual
    ON yahoo_finance.fx_walkforward_predictions
      (currency_code,horizon_sessions,model_name,residual)")

  dbExecute(con, "
    CREATE TABLE IF NOT EXISTS yahoo_finance.fx_walkforward_model_metrics (
      run_id TEXT NOT NULL,
      currency_code VARCHAR(3) NOT NULL,
      horizon_sessions INTEGER NOT NULL,
      model_name TEXT NOT NULL,
      folds INTEGER NOT NULL,
      first_origin DATE,
      last_origin DATE,
      mae DOUBLE PRECISION,
      rmse DOUBLE PRECISION,
      zero_mae DOUBLE PRECISION,
      zero_rmse DOUBLE PRECISION,
      mae_improvement_vs_zero DOUBLE PRECISION,
      rmse_improvement_vs_zero DOUBLE PRECISION,
      directional_accuracy DOUBLE PRECISION,
      pearson DOUBLE PRECISION,
      spearman DOUBLE PRECISION,
      win_rate_vs_zero DOUBLE PRECISION,
      mean_actual_return DOUBLE PRECISION,
      mean_predicted_return DOUBLE PRECISION,
      residual_mean DOUBLE PRECISION,
      residual_sd DOUBLE PRECISION,
      residual_q005 DOUBLE PRECISION,
      residual_q025 DOUBLE PRECISION,
      residual_q250 DOUBLE PRECISION,
      residual_q500 DOUBLE PRECISION,
      residual_q750 DOUBLE PRECISION,
      residual_q975 DOUBLE PRECISION,
      residual_q995 DOUBLE PRECISION,
      empirical_99_available BOOLEAN NOT NULL DEFAULT FALSE,
      target_overlap_possible BOOLEAN NOT NULL DEFAULT FALSE,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      PRIMARY KEY(run_id,currency_code,horizon_sessions,model_name)
    )")

  dbExecute(con, "
    CREATE INDEX IF NOT EXISTS idx_fx_wf_model_metrics_selection
    ON yahoo_finance.fx_walkforward_model_metrics
      (currency_code,horizon_sessions,rmse_improvement_vs_zero,directional_accuracy)")
}

create_v5_tables(con)

# =============================================================================
# 4. FEATURES Y CARGA DE DATOS
# =============================================================================

roll_sd <- function(x, n) {
  m <- frollmean(x, n, align = "right")
  m2 <- frollmean(x * x, n, align = "right")
  sqrt(pmax((m2 - m * m) * n / (n - 1), 0))
}

load_fx <- function(currency) {
  sql <- "
    SELECT fecha, currency_to_eur
    FROM yahoo_finance.fx_rates
    WHERE UPPER(TRIM(moneda)) = $1
      AND fecha >= $2
      AND currency_to_eur > 0
    ORDER BY fecha"

  x <- as.data.table(dbGetQuery(con, sql, params = list(currency, history_start)))
  if (!nrow(x)) stop("No FX observations found for ", currency)

  x[, `:=`(
    fecha = as.Date(fecha),
    currency_to_eur = as.numeric(currency_to_eur)
  )]
  x <- x[!is.na(fecha) & is.finite(currency_to_eur) & currency_to_eur > 0]
  if (anyDuplicated(x$fecha)) stop("Duplicated FX dates detected for ", currency)
  setorder(x, fecha)
  x
}

add_fx_features <- function(x, horizon) {
  x <- copy(x)
  setorder(x, fecha)

  x[, log_fx := log(currency_to_eur)]
  x[, return_1 := c(NA_real_, diff(log_fx))]
  x[, momentum_5 := frollsum(return_1, 5, align = "right")]
  x[, momentum_20 := frollsum(return_1, 20, align = "right")]
  x[, momentum_60 := frollsum(return_1, 60, align = "right")]
  x[, volatility_5 := roll_sd(return_1, 5)]
  x[, volatility_20 := roll_sd(return_1, 20)]
  x[, volatility_60 := roll_sd(return_1, 60)]
  x[, sma_5 := frollmean(currency_to_eur, 5, align = "right")]
  x[, sma_20 := frollmean(currency_to_eur, 20, align = "right")]
  x[, sma_60 := frollmean(currency_to_eur, 60, align = "right")]
  x[, distance_sma_5 := currency_to_eur / sma_5 - 1]
  x[, distance_sma_20 := currency_to_eur / sma_20 - 1]
  x[, distance_sma_60 := currency_to_eur / sma_60 - 1]
  x[, rolling_high_60 := frollmax(currency_to_eur, 60, align = "right")]
  x[, drawdown_60 := currency_to_eur / rolling_high_60 - 1]
  x[, `:=`(up = pmax(return_1, 0), down = pmax(-return_1, 0))]
  x[, `:=`(avg_up = frollmean(up, 14), avg_down = frollmean(down, 14))]
  x[, rsi_14 := fifelse(avg_up + avg_down > 0,
                        100 * avg_up / (avg_up + avg_down), 50)]
  x[, day_of_week := as.integer(format(fecha, "%u"))]
  x[, month := as.integer(format(fecha, "%m"))]
  x[, target := shift(log_fx, horizon, type = "lead") - log_fx]
  x[, target_date := shift(fecha, horizon, type = "lead")]
  x[, c("sma_5", "sma_20", "sma_60", "rolling_high_60",
        "up", "down", "avg_up", "avg_down") := NULL]
  x
}

# =============================================================================
# 5. ENTRENAMIENTO Y PREDICCION DE MODELOS
# =============================================================================

fit_predict_models <- function(train, test, fold_seed) {
  X_train_df <- as.data.frame(train[, ..feature_cols])
  X_test_df <- as.data.frame(test[, ..feature_cols])
  y_train <- as.numeric(train$target)

  mu <- vapply(X_train_df, mean, numeric(1), na.rm = TRUE)
  sdv <- vapply(X_train_df, sd, numeric(1), na.rm = TRUE)
  sdv[!is.finite(sdv) | sdv <= .Machine$double.eps] <- 1

  X_train_scaled <- as.data.frame(scale(X_train_df, center = mu, scale = sdv))
  X_test_scaled <- as.data.frame(scale(X_test_df, center = mu, scale = sdv))

  predictions <- list(zero = 0)

  if ("ols" %in% model_names || "ensemble" %in% model_names) {
    ols_data <- cbind(X_train_df, target = y_train)
    model_ols <- lm(target ~ ., data = ols_data, model = FALSE, x = FALSE, y = FALSE)
    predictions$ols <- as.numeric(predict(model_ols, newdata = X_test_df))
  }

  if ("rf" %in% model_names || "ensemble" %in% model_names) {
    set.seed(fold_seed + 101L)
    model_rf <- randomForest(
      x = X_train_df, y = y_train,
      ntree = rf_trees, nodesize = 20
    )
    predictions$rf <- as.numeric(predict(model_rf, newdata = X_test_df))
  }

  if ("xgb" %in% model_names || "ensemble" %in% model_names) {
    set.seed(fold_seed + 202L)
    dtrain <- xgb.DMatrix(as.matrix(X_train_df), label = y_train)
    model_xgb <- xgb.train(
      params = list(
        objective = "reg:squarederror", eval_metric = "rmse",
        max_depth = 3, min_child_weight = 10, eta = 0.03,
        subsample = 0.8, colsample_bytree = 0.8,
        lambda = 5, alpha = 0.1, nthread = 2,
        seed = fold_seed + 202L
      ),
      data = dtrain, nrounds = xgb_rounds, verbose = 0
    )
    predictions$xgb <- as.numeric(predict(model_xgb, as.matrix(X_test_df)))
  }

  if ("nn" %in% model_names || "ensemble" %in% model_names) {
    set.seed(fold_seed + 303L)
    model_nn <- nnet(
      x = as.matrix(X_train_scaled), y = y_train,
      size = nn_size, decay = 0.01, maxit = nn_maxit,
      linout = TRUE, trace = FALSE, MaxNWts = 5000
    )
    predictions$nn <- as.numeric(predict(model_nn, as.matrix(X_test_scaled)))
  }

  if ("ensemble" %in% model_names) {
    base_values <- unlist(predictions[c("ols", "rf", "xgb", "nn")], use.names = FALSE)
    base_values <- base_values[is.finite(base_values)]
    predictions$ensemble <- if (length(base_values)) mean(base_values) else NA_real_
  }

  result <- unlist(predictions[model_names], use.names = TRUE)
  result <- as.numeric(result)
  names(result) <- model_names
  result
}

# =============================================================================
# 6. METRICAS
# =============================================================================

safe_cor <- function(a, b, method = "pearson") {
  ok <- is.finite(a) & is.finite(b)
  if (sum(ok) < 3L) return(NA_real_)
  suppressWarnings(cor(a[ok], b[ok], method = method))
}

safe_quantile <- function(x, probability) {
  x <- x[is.finite(x)]
  if (!length(x)) return(NA_real_)
  as.numeric(quantile(x, probs = probability, names = FALSE, type = 8, na.rm = TRUE))
}

calculate_metrics_row <- function(data_model, zero_errors) {
  actual <- data_model$actual_log_return
  predicted <- data_model$predicted_log_return
  residual <- data_model$residual
  model_abs_error <- abs(predicted - actual)
  zero_abs_error <- abs(zero_errors)

  mae <- mean(model_abs_error)
  rmse <- sqrt(mean((predicted - actual)^2))
  zero_mae <- mean(zero_abs_error)
  zero_rmse <- sqrt(mean(zero_errors^2))

  data.table(
    run_id = run_id,
    currency_code = data_model$currency_code[1],
    horizon_sessions = data_model$horizon_sessions[1],
    model_name = data_model$model_name[1],
    folds = nrow(data_model),
    first_origin = min(data_model$origin_date),
    last_origin = max(data_model$origin_date),
    mae = mae,
    rmse = rmse,
    zero_mae = zero_mae,
    zero_rmse = zero_rmse,
    mae_improvement_vs_zero = if (is.finite(zero_mae) && zero_mae > 0) 1 - mae / zero_mae else NA_real_,
    rmse_improvement_vs_zero = if (is.finite(zero_rmse) && zero_rmse > 0) 1 - rmse / zero_rmse else NA_real_,
    directional_accuracy = mean((predicted > 0) == (actual > 0)),
    pearson = safe_cor(actual, predicted, "pearson"),
    spearman = safe_cor(actual, predicted, "spearman"),
    win_rate_vs_zero = mean(model_abs_error < zero_abs_error),
    mean_actual_return = mean(expm1(actual)),
    mean_predicted_return = mean(expm1(predicted)),
    residual_mean = mean(residual),
    residual_sd = if (length(residual) >= 2L) sd(residual) else NA_real_,
    residual_q005 = safe_quantile(residual, 0.005),
    residual_q025 = safe_quantile(residual, 0.025),
    residual_q250 = safe_quantile(residual, 0.250),
    residual_q500 = safe_quantile(residual, 0.500),
    residual_q750 = safe_quantile(residual, 0.750),
    residual_q975 = safe_quantile(residual, 0.975),
    residual_q995 = safe_quantile(residual, 0.995),
    empirical_99_available = nrow(data_model) >= 200L,
    target_overlap_possible = any(data_model$target_overlap_possible)
  )
}

# =============================================================================
# 7. WALK-FORWARD MULTIDIVISA / MULTIHORIZONTE
# =============================================================================

all_predictions <- list()

for (currency_index in seq_along(currencies)) {
  currency <- currencies[currency_index]

  msg("")
  msg("============================================================================")
  msg("[CURRENCY ", currency_index, "/", length(currencies), "] ", currency)
  msg("============================================================================")

  fx <- load_fx(currency)
  msg("[OK] FX rows      : ", format(nrow(fx), big.mark = ","))
  msg("[INFO] Period      : ", min(fx$fecha), " -> ", max(fx$fecha))
  msg("[INFO] Current FX  : ", format(tail(fx$currency_to_eur, 1), digits = 10))

  for (horizon_index in seq_along(horizons)) {
    horizon <- horizons[horizon_index]

    msg("")
    msg("----------------------------------------------------------------------------")
    msg("[HORIZON ", horizon_index, "/", length(horizons), "] ", currency, " H", horizon)
    msg("----------------------------------------------------------------------------")

    data <- add_fx_features(fx, horizon)
    required_cols <- c("fecha", "currency_to_eur", "target", "target_date", feature_cols)
    missing_cols <- setdiff(required_cols, names(data))
    if (length(missing_cols)) {
      stop("Missing columns after feature engineering: ", paste(missing_cols, collapse = ", "))
    }

    usable <- data[complete.cases(data[, ..required_cols])]
    if (nrow(usable) < min_train_rows + horizon + 3L) {
      stopf("Insufficient usable observations for %s H%d: %d", currency, horizon, nrow(usable))
    }

    last_origin_index <- nrow(usable) - horizon
    candidate_indices <- seq(
      from = last_origin_index,
      to = min_train_rows,
      by = -step_sessions
    )
    candidate_indices <- sort(candidate_indices, decreasing = FALSE)
    if (length(candidate_indices) > n_folds) {
      candidate_indices <- tail(candidate_indices, n_folds)
    }
    if (length(candidate_indices) < 3L) {
      stopf("Could not construct at least 3 folds for %s H%d", currency, horizon)
    }

    origins <- usable$fecha[candidate_indices]
    overlap_possible <- step_sessions < horizon

    msg("[OK] Usable rows  : ", format(nrow(usable), big.mark = ","))
    msg("[OK] Folds        : ", length(origins))
    msg("[INFO] Origins    : ", min(origins), " -> ", max(origins))
    msg("[INFO] Overlap    : ", overlap_possible)

    combo_predictions <- vector("list", length(origins))

    for (fold in seq_along(origins)) {
      origin_date <- origins[fold]
      train <- usable[target_date <= origin_date]
      test <- usable[fecha == origin_date]

      if (nrow(train) < min_train_rows) {
        msg("[SKIP] ", currency, " H", horizon, " fold=", fold,
            " insufficient train rows=", nrow(train))
        next
      }
      if (nrow(test) != 1L) {
        msg("[SKIP] ", currency, " H", horizon, " fold=", fold,
            " expected one test row, found=", nrow(test))
        next
      }
      if (is.na(test$target_date) || test$target_date <= origin_date) {
        stop("Invalid temporal target in ", currency, " H", horizon, " fold ", fold)
      }

      fold_seed <- seed + currency_index * 100000L + horizon * 1000L + fold
      predicted <- tryCatch(
        fit_predict_models(train, test, fold_seed),
        error = function(e) {
          msg("[ERROR] Model fit failed | ", currency, " H", horizon,
              " fold=", fold, " | ", conditionMessage(e))
          NULL
        }
      )
      if (is.null(predicted)) next

      actual <- as.numeric(test$target)
      zero_error <- -actual

      fold_rows <- rbindlist(lapply(names(predicted), function(model_name) {
        pred <- as.numeric(predicted[[model_name]])
        if (!is.finite(pred)) return(NULL)
        error <- pred - actual
        data.table(
          run_id = run_id,
          fold = as.integer(fold),
          currency_code = currency,
          horizon_sessions = as.integer(horizon),
          model_name = model_name,
          origin_date = as.Date(origin_date),
          target_date = as.Date(test$target_date),
          train_start = as.Date(min(train$fecha)),
          train_end_target = as.Date(max(train$target_date)),
          training_rows = as.integer(nrow(train)),
          fx_at_origin = as.numeric(test$currency_to_eur),
          actual_log_return = actual,
          actual_return = expm1(actual),
          predicted_log_return = pred,
          predicted_return = expm1(pred),
          residual = actual - pred,
          absolute_error = abs(error),
          squared_error = error^2,
          direction_correct = (pred > 0) == (actual > 0),
          beats_zero = abs(error) < abs(zero_error),
          target_overlap_possible = overlap_possible
        )
      }), use.names = TRUE, fill = TRUE)

      combo_predictions[[fold]] <- fold_rows

      if (fold == 1L || fold %% 10L == 0L || fold == length(origins)) {
        msg("[PROGRESS] ", currency, " H", horizon,
            " | fold ", fold, "/", length(origins),
            " | origin=", origin_date,
            " | train=", format(nrow(train), big.mark = ","),
            " | actual=", sprintf("%+.3f%%", 100 * expm1(actual)))
      }

      rm(train, test, predicted, fold_rows)
      if (fold %% 10L == 0L) gc(FALSE)
    }

    combo_predictions <- rbindlist(combo_predictions, use.names = TRUE, fill = TRUE)
    if (!nrow(combo_predictions)) {
      stop("No successful predictions for ", currency, " H", horizon)
    }

    successful_by_model <- combo_predictions[, .N, by = model_name][order(model_name)]
    msg("[OK] Successful OOS predictions:")
    print(successful_by_model)

    combo_file <- file.path(
      out_dir,
      paste0("fx_walkforward_v5_", currency, "_H", horizon, "_", run_id, ".csv")
    )
    fwrite(combo_predictions, combo_file)
    msg("[OK] CSV          : ", combo_file)

    all_predictions[[length(all_predictions) + 1L]] <- combo_predictions
    rm(data, usable, combo_predictions)
    gc(FALSE)
  }
}

predictions <- rbindlist(all_predictions, use.names = TRUE, fill = TRUE)
if (!nrow(predictions)) stop("Walk-forward generated no predictions")

# Comprobaciones de consistencia antes de persistir.
key_cols <- c("run_id", "currency_code", "horizon_sessions", "fold", "model_name")
duplicates <- predictions[, .N, by = key_cols][N > 1L]
if (nrow(duplicates)) {
  print(head(duplicates, 20))
  stop("Duplicated walk-forward prediction keys detected")
}

if (any(!is.finite(predictions$actual_log_return)) ||
    any(!is.finite(predictions$predicted_log_return)) ||
    any(!is.finite(predictions$residual))) {
  stop("Non-finite values detected in final walk-forward predictions")
}

# =============================================================================
# 8. METRICAS AGREGADAS POR MODELO
# =============================================================================

msg("")
msg("[METRICS] Calculando metricas agregadas V5...")

metrics <- rbindlist(
  lapply(split(predictions, by = c("currency_code", "horizon_sessions", "model_name"), keep.by = TRUE),
         function(data_model) {
           zero_rows <- predictions[
             currency_code == data_model$currency_code[1] &
             horizon_sessions == data_model$horizon_sessions[1] &
             model_name == "zero"
           ][order(fold)]
           data_model <- data_model[order(fold)]
           if (nrow(zero_rows) != nrow(data_model) ||
               !identical(zero_rows$fold, data_model$fold)) {
             stop("ZERO/model fold mismatch for ", data_model$currency_code[1],
                  " H", data_model$horizon_sessions[1], " ", data_model$model_name[1])
           }
           calculate_metrics_row(data_model, zero_rows$predicted_log_return - zero_rows$actual_log_return)
         }),
  use.names = TRUE,
  fill = TRUE
)

setorder(metrics, currency_code, horizon_sessions, rmse, model_name)

msg("============================================================================")
msg("WALK-FORWARD V5 SUMMARY")
msg("============================================================================")
print(metrics[, .(
  currency_code,
  horizon_sessions,
  model_name,
  folds,
  mae,
  rmse,
  mae_improvement_vs_zero,
  rmse_improvement_vs_zero,
  directional_accuracy,
  win_rate_vs_zero,
  empirical_99_available
)])
msg("============================================================================")

# =============================================================================
# 9. PERSISTENCIA TRANSACCIONAL
# =============================================================================

msg("")
msg("[STORE] Guardando predicciones y metricas V5 en PostgreSQL...")

tryCatch({
  dbBegin(con)

  dbAppendTable(
    con,
    Id(schema = "yahoo_finance", table = "fx_walkforward_predictions"),
    as.data.frame(predictions),
    copy = TRUE
  )

  dbAppendTable(
    con,
    Id(schema = "yahoo_finance", table = "fx_walkforward_model_metrics"),
    as.data.frame(metrics),
    copy = TRUE
  )

  # Compatibilidad opcional con la tabla V4. Solo escribe una fila XGB por
  # combinacion y genera un run_id derivado para respetar su PK historica.
  if (isTRUE(write_legacy)) {
    legacy_xgb <- metrics[model_name == "xgb"]
    if (nrow(legacy_xgb)) {
      legacy_rows <- legacy_xgb[, .(
        run_id = paste0(run_id, "_", currency_code, "_H", horizon_sessions),
        currency_code,
        horizon_sessions,
        folds,
        first_origin,
        last_origin,
        xgb_mae = mae,
        zero_mae,
        mae_improvement = mae_improvement_vs_zero,
        xgb_rmse = rmse,
        zero_rmse,
        rmse_improvement = rmse_improvement_vs_zero,
        xgb_directional_accuracy = directional_accuracy,
        xgb_pearson = pearson,
        xgb_spearman = spearman,
        xgb_win_rate_vs_zero = win_rate_vs_zero
      )]
      dbAppendTable(
        con,
        Id(schema = "yahoo_finance", table = "fx_walkforward_metrics"),
        as.data.frame(legacy_rows),
        copy = TRUE
      )
    }
  }

  dbCommit(con)
}, error = function(e) {
  if (dbIsValid(con)) try(dbRollback(con), silent = TRUE)
  stop("PostgreSQL persistence failed: ", conditionMessage(e))
})

# =============================================================================
# 10. SALIDAS CSV Y VALIDACION FINAL
# =============================================================================

predictions_file <- file.path(out_dir, paste0("fx_walkforward_v5_predictions_", run_id, ".csv"))
metrics_file <- file.path(out_dir, paste0("fx_walkforward_v5_metrics_", run_id, ".csv"))
fwrite(predictions, predictions_file)
fwrite(metrics, metrics_file)

stored_counts <- as.data.table(dbGetQuery(
  con,
  "SELECT
     (SELECT COUNT(*) FROM yahoo_finance.fx_walkforward_predictions WHERE run_id=$1) AS predictions,
     (SELECT COUNT(*) FROM yahoo_finance.fx_walkforward_model_metrics WHERE run_id=$1) AS metrics",
  params = list(run_id)
))

expected_predictions <- nrow(predictions)
expected_metrics <- nrow(metrics)
if (stored_counts$predictions[1] != expected_predictions ||
    stored_counts$metrics[1] != expected_metrics) {
  stop("PostgreSQL row-count validation failed")
}

msg("")
msg("============================================================================")
msg("[OK] FX WALK-FORWARD VALIDATION V5 COMPLETE")
msg("============================================================================")
msg("Run ID       : ", run_id)
msg("Predictions  : ", format(expected_predictions, big.mark = ","))
msg("Metrics      : ", format(expected_metrics, big.mark = ","))
msg("PostgreSQL   : yahoo_finance.fx_walkforward_predictions")
msg("PostgreSQL   : yahoo_finance.fx_walkforward_model_metrics")
msg("CSV          : ", predictions_file)
msg("CSV          : ", metrics_file)
msg("Legacy V4    : ", if (write_legacy) "written" else "preserved without changes")
msg("============================================================================")

best_validated <- metrics[
  model_name != "zero" &
  is.finite(rmse_improvement_vs_zero) &
  rmse_improvement_vs_zero > 0 &
  is.finite(mae_improvement_vs_zero) &
  mae_improvement_vs_zero > 0
][order(currency_code, horizon_sessions, rmse)][, .SD[1], by = .(currency_code, horizon_sessions)]

if (nrow(best_validated)) {
  msg("[INFO] Candidate models beating ZERO in MAE and RMSE:")
  print(best_validated[, .(
    currency_code,
    horizon_sessions,
    model_name,
    folds,
    mae_improvement_vs_zero,
    rmse_improvement_vs_zero,
    directional_accuracy,
    win_rate_vs_zero,
    empirical_99_available
  )])
} else {
  msg("[WARNING] No non-ZERO model beat ZERO simultaneously in MAE and RMSE")
  msg("[WARNING] fx_forecast_mode_v5.R should retain ZERO fallback")
}
