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
.audit_trace_file <- "train_and_store_fx_models.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# TRAIN AND STORE FX MODELS - H5 / H60 - V4.1
# ============================================================================
# Fuente : yahoo_finance.fx_rates
# Destino: yahoo_finance.fx_trained_models
#          yahoo_finance.fx_model_evaluation_metrics
#
# Objetivo:
#   Predecir el retorno de cada divisa frente al EUR a 5 y 60 sesiones.
#   El target es el log-retorno de currency_to_eur:
#       log(FX[t+h] / FX[t])
#   Un valor positivo implica apreciacion de la divisa frente al EUR.
#
# Validacion temporal:
#   - Holdout final configurable, nunca aleatorio.
#   - Embargo igual al horizonte para impedir solapamiento del target.
#   - Entrenamiento backtest: solo datos anteriores al holdout y embargo.
#   - Entrenamiento forecast: todos los targets historicos conocidos.
#   - La comparacion incluye benchmark cero, OLS, Random Forest, XGBoost,
#     red neuronal y ensemble.
# ============================================================================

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

# ----------------------------------------------------------------------------
# PROYECTO Y CREDENCIALES
# ----------------------------------------------------------------------------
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
if (length(missing_env)) stop("Missing credentials: ", paste(missing_env, collapse = ", "))

con <- dbConnect(
  RPostgres::Postgres(), host = env$PGHOST, port = as.integer(env$PGPORT),
  dbname = env$PGDATABASE, user = env$PGUSER, password = env$PGPASSWORD,
  connect_timeout = 15
)
on.exit(if (dbIsValid(con)) dbDisconnect(con), add = TRUE)

# ----------------------------------------------------------------------------
# CONFIGURACION
# ----------------------------------------------------------------------------
horizons <- c(5L, 60L)
currencies <- unique(toupper(trimws(strsplit(
  Sys.getenv("FX_MODEL_CURRENCIES", "USD,GBP"), ",", fixed = TRUE
)[[1]])))
currencies <- currencies[nzchar(currencies) & currencies != "EUR"]
if (!length(currencies) || any(!grepl("^[A-Z]{3}$", currencies)))
  stop("FX_MODEL_CURRENCIES must contain non-EUR 3-letter currency codes")

history_start <- as.Date(Sys.getenv("FX_MODEL_HISTORY_START", "2000-01-01"))
holdout_days <- as.integer(Sys.getenv("FX_MODEL_HOLDOUT_DAYS", "365"))
min_train_rows <- as.integer(Sys.getenv("FX_MODEL_MIN_TRAIN_ROWS", "750"))
rf_trees <- as.integer(Sys.getenv("FX_MODEL_RF_TREES", "300"))
xgb_rounds <- as.integer(Sys.getenv("FX_MODEL_XGB_ROUNDS", "400"))
seed <- as.integer(Sys.getenv("FX_MODEL_SEED", "42"))

if (is.na(history_start)) stop("Invalid FX_MODEL_HISTORY_START")
if (is.na(holdout_days) || holdout_days < 180L) stop("FX_MODEL_HOLDOUT_DAYS must be >= 180")
if (is.na(min_train_rows) || min_train_rows < 500L) stop("FX_MODEL_MIN_TRAIN_ROWS must be >= 500")
if (is.na(rf_trees) || rf_trees < 100L) stop("FX_MODEL_RF_TREES must be >= 100")
if (is.na(xgb_rounds) || xgb_rounds < 100L) stop("FX_MODEL_XGB_ROUNDS must be >= 100")
set.seed(seed)

feature_cols <- c(
  "return_1", "momentum_5", "momentum_20", "momentum_60",
  "volatility_5", "volatility_20", "volatility_60",
  "distance_sma_5", "distance_sma_20", "distance_sma_60",
  "rsi_14", "drawdown_60", "day_of_week", "month"
)
model_names <- c("zero", "ols", "rf", "xgb", "nn", "ensemble")
run_id <- paste0("fx_", format(Sys.time(), "%Y%m%d_%H%M%S"))

msg("============================================================")
msg("FX MODEL TRAINING H5/H60")
msg("============================================================")
msg("Run ID          : ", run_id)
msg("Currencies      : ", paste(currencies, collapse = ","))
msg("History start   : ", history_start)
msg("Holdout days    : ", holdout_days)
msg("Features        : ", length(feature_cols))
msg("Models          : ", paste(model_names, collapse = ","))

# ----------------------------------------------------------------------------
# TABLAS DESTINO
# ----------------------------------------------------------------------------
dbExecute(con, "CREATE SCHEMA IF NOT EXISTS yahoo_finance")
dbExecute(con, "
CREATE TABLE IF NOT EXISTS yahoo_finance.fx_trained_models (
  model_set_id TEXT NOT NULL,
  currency_code VARCHAR(3) NOT NULL,
  horizon_sessions INTEGER NOT NULL,
  purpose TEXT NOT NULL,
  model_name TEXT NOT NULL,
  train_start DATE,
  train_end DATE,
  training_samples INTEGER NOT NULL,
  feature_names TEXT NOT NULL,
  model_blob BYTEA NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY(model_set_id,currency_code,horizon_sessions,purpose,model_name)
)")
dbExecute(con, "
CREATE TABLE IF NOT EXISTS yahoo_finance.fx_model_evaluation_metrics (
  model_set_id TEXT NOT NULL,
  currency_code VARCHAR(3) NOT NULL,
  horizon_sessions INTEGER NOT NULL,
  model_name TEXT NOT NULL,
  evaluation_start DATE,
  evaluation_end DATE,
  observations INTEGER NOT NULL,
  mae DOUBLE PRECISION,
  rmse DOUBLE PRECISION,
  directional_accuracy DOUBLE PRECISION,
  pearson DOUBLE PRECISION,
  spearman DOUBLE PRECISION,
  mean_actual_return DOUBLE PRECISION,
  mean_predicted_return DOUBLE PRECISION,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY(model_set_id,currency_code,horizon_sessions,model_name)
)")

# ----------------------------------------------------------------------------
# FUNCIONES DE DATOS Y FEATURES
# ----------------------------------------------------------------------------
roll_sd <- function(x, n) {
  m <- frollmean(x, n, align = "right")
  m2 <- frollmean(x * x, n, align = "right")
  sqrt(pmax((m2 - m * m) * n / (n - 1), 0))
}

load_fx <- function(currency) {
  sql <- "
    SELECT fecha, currency_to_eur
    FROM yahoo_finance.fx_rates
    WHERE UPPER(TRIM(moneda))=$1
      AND fecha >= $2
      AND currency_to_eur > 0
    ORDER BY fecha"
  x <- as.data.table(dbGetQuery(con, sql, params = list(currency, history_start)))
  if (!nrow(x)) stop("No FX data for ", currency)
  x[, `:=`(fecha = as.Date(fecha), currency_to_eur = as.numeric(currency_to_eur))]
  x <- x[!is.na(fecha) & is.finite(currency_to_eur) & currency_to_eur > 0]
  if (anyDuplicated(x$fecha)) stop("Duplicated FX dates for ", currency)
  setorder(x, fecha)
  x
}

add_fx_features <- function(x) {
  x <- copy(x)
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
  x[, rsi_14 := fifelse(avg_up + avg_down > 0, 100 * avg_up / (avg_up + avg_down), 50)]
  x[, day_of_week := as.integer(format(fecha, "%u"))]
  x[, month := as.integer(format(fecha, "%m"))]
  for (h in horizons) x[, (paste0("target_", h)) := shift(log_fx, h, type = "lead") - log_fx]
  x[, c("sma_5", "sma_20", "sma_60", "rolling_high_60", "up", "down", "avg_up", "avg_down") := NULL]
  x
}

# ----------------------------------------------------------------------------
# MODELOS, PREDICCION Y METRICAS
# ----------------------------------------------------------------------------
fit_models <- function(train, target_col) {
  X <- as.data.frame(train[, ..feature_cols])
  y <- as.numeric(train[[target_col]])
  mu <- vapply(X, mean, numeric(1), na.rm = TRUE)
  sdv <- vapply(X, sd, numeric(1), na.rm = TRUE)
  sdv[!is.finite(sdv) | sdv <= .Machine$double.eps] <- 1
  Xs <- as.data.frame(scale(X, center = mu, scale = sdv))

  ols_data <- cbind(X, target = y)
  ols <- lm(target ~ ., data = ols_data, model = FALSE, x = FALSE, y = FALSE)
  rf <- randomForest(x = X, y = y, ntree = rf_trees, nodesize = 20)
  dtrain <- xgb.DMatrix(as.matrix(X), label = y)
  xgb <- xgb.train(
    params = list(objective = "reg:squarederror", eval_metric = "rmse",
                  max_depth = 3, min_child_weight = 10, eta = 0.03,
                  subsample = 0.8, colsample_bytree = 0.8,
                  lambda = 5, alpha = 0.1, nthread = 2, seed = seed),
    data = dtrain, nrounds = xgb_rounds, verbose = 0
  )
  nn <- nnet(x = as.matrix(Xs), y = y, size = 6, decay = 0.01,
             maxit = 300, linout = TRUE, trace = FALSE, MaxNWts = 5000)

  list(
    preprocessing = list(features = feature_cols, mu = mu, sdv = sdv),
    zero = 0,
    ols = ols,
    rf = rf,
    xgb = xgb,
    nn = nn
  )
}

predict_models <- function(models, newdata) {
  X <- as.data.frame(newdata[, ..feature_cols])
  Xs <- as.data.frame(scale(X, center = models$preprocessing$mu,
                            scale = models$preprocessing$sdv))
  p <- data.table(
    zero = rep(0, nrow(X)),
    ols = as.numeric(predict(models$ols, newdata = X)),
    rf = as.numeric(predict(models$rf, newdata = X)),
    xgb = as.numeric(predict(models$xgb, as.matrix(X))),
    nn = as.numeric(predict(models$nn, as.matrix(Xs)))
  )
  p[, ensemble := rowMeans(.SD, na.rm = TRUE), .SDcols = c("ols", "rf", "xgb", "nn")]
  p
}

metrics_row <- function(actual, predicted) {
  ok <- is.finite(actual) & is.finite(predicted)
  actual <- actual[ok]; predicted <- predicted[ok]
  if (!length(actual)) return(list(observations = 0L, mae = NA, rmse = NA,
                                   directional_accuracy = NA, pearson = NA,
                                   spearman = NA, mean_actual_return = NA,
                                   mean_predicted_return = NA))
  list(
    observations = length(actual),
    mae = mean(abs(predicted - actual)),
    rmse = sqrt(mean((predicted - actual)^2)),
    directional_accuracy = mean((predicted > 0) == (actual > 0)),
    pearson = if (length(actual) >= 3) suppressWarnings(cor(predicted, actual, method = "pearson")) else NA_real_,
    spearman = if (length(actual) >= 3) suppressWarnings(cor(predicted, actual, method = "spearman")) else NA_real_,
    mean_actual_return = mean(expm1(actual)),
    mean_predicted_return = mean(expm1(predicted))
  )
}

store_model <- function(currency, horizon, purpose, model_name, object, train) {

  # Serializamos el objeto R completo para almacenarlo en PostgreSQL BYTEA.
  # IMPORTANTE:
  # serialize() devuelve un vector raw (muchos bytes). RPostgres interpreta
  # cada elemento de params como un parámetro SQL escalar, por lo que el
  # vector raw debe envolverse en una lista para representar un único BYTEA.
  blob <- serialize(object, NULL)

  msg(
    "[STORE] ", currency,
    " | H", horizon,
    " | purpose=", purpose,
    " | model=", model_name,
    " | train_rows=", format(nrow(train), big.mark = ","),
    " | blob=", format(length(blob), big.mark = ","), " bytes"
  )

  DBI::dbExecute(
    con,
    "
      INSERT INTO yahoo_finance.fx_trained_models
        (model_set_id,currency_code,horizon_sessions,purpose,model_name,
         train_start,train_end,training_samples,feature_names,model_blob)
      VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
    ",
    params = list(
      run_id,
      currency,
      as.integer(horizon),
      purpose,
      model_name,
      min(train$fecha),
      max(train$fecha),
      as.integer(nrow(train)),
      paste(feature_cols, collapse = ","),
      list(blob)
    )
  )
}

#  ----------------------------------------------------------------------------
# ENTRENAMIENTO POR DIVISA Y HORIZONTE
# ----------------------------------------------------------------------------
all_metrics <- list()

tryCatch({
  dbBegin(con)

  for (currency in currencies) {
    msg("------------------------------------------------------------")
    msg("CURRENCY: ", currency)
    msg("------------------------------------------------------------")

    data <- add_fx_features(load_fx(currency))
    latest_date <- max(data$fecha)
    holdout_start <- latest_date - holdout_days

    for (h in horizons) {
      target_col <- paste0("target_", h)
      usable <- data[complete.cases(data[, c(feature_cols, target_col), with = FALSE])]
      if (!nrow(usable)) stop("No usable observations for ", currency, " H", h)

      # Embargo de h sesiones aproximado por observaciones: las filas de train
      # deben tener fecha objetivo estrictamente anterior al holdout.
      usable[, target_date := shift(fecha, h, type = "lead")]
      backtest_train <- usable[!is.na(target_date) & target_date < holdout_start]
      holdout <- usable[fecha >= holdout_start]
      forecast_train <- usable[!is.na(get(target_col))]

      if (nrow(backtest_train) < min_train_rows)
        stopf("Insufficient backtest rows for %s H%d: %d", currency, h, nrow(backtest_train))
      if (nrow(holdout) < 60L)
        stopf("Insufficient holdout rows for %s H%d: %d", currency, h, nrow(holdout))

      msg("H", h, " | train=", nrow(backtest_train),
          " | holdout=", nrow(holdout),
          " | holdout dates=", min(holdout$fecha), " -> ", max(holdout$fecha))

      backtest_models <- fit_models(backtest_train, target_col)
      pred <- predict_models(backtest_models, holdout)
      actual <- as.numeric(holdout[[target_col]])

      for (model_name in model_names) {
        m <- metrics_row(actual, pred[[model_name]])
        all_metrics[[length(all_metrics) + 1L]] <- data.table(
          model_set_id = run_id, currency_code = currency,
          horizon_sessions = h, model_name = model_name,
          evaluation_start = min(holdout$fecha), evaluation_end = max(holdout$fecha),
          observations = m$observations, mae = m$mae, rmse = m$rmse,
          directional_accuracy = m$directional_accuracy,
          pearson = m$pearson, spearman = m$spearman,
          mean_actual_return = m$mean_actual_return,
          mean_predicted_return = m$mean_predicted_return
        )
      }

      # Almacenamos cada componente y el preprocesado para backtest.
      store_model(currency, h, "backtest", "preprocessing", backtest_models$preprocessing, backtest_train)
      for (name in c("zero", "ols", "rf", "xgb", "nn"))
        store_model(currency, h, "backtest", name, backtest_models[[name]], backtest_train)

      # Bundle final para pronosticos futuros, entrenado con todo lo conocido.
      forecast_models <- fit_models(forecast_train, target_col)
      store_model(currency, h, "forecast", "preprocessing", forecast_models$preprocessing, forecast_train)
      for (name in c("zero", "ols", "rf", "xgb", "nn"))
        store_model(currency, h, "forecast", name, forecast_models[[name]], forecast_train)

      best <- rbindlist(all_metrics)[currency_code == currency & horizon_sessions == h][order(rmse)][1]
      msg("H", h, " best RMSE: ", best$model_name,
          " | RMSE=", round(best$rmse, 6),
          " | direction=", round(100 * best$directional_accuracy, 2), "%")

      rm(backtest_models, forecast_models, pred); gc(FALSE)
    }
  }

  metrics <- rbindlist(all_metrics, use.names = TRUE, fill = TRUE)
  dbAppendTable(con, Id(schema = "yahoo_finance", table = "fx_model_evaluation_metrics"),
                metrics, copy = TRUE)
  dbCommit(con)

  msg("============================================================")
  msg("[OK] FX MODEL TRAINING COMPLETE")
  msg("Model set : ", run_id)
  msg("Metrics   : ", nrow(metrics))
  msg("============================================================")
  print(metrics[order(currency_code, horizon_sessions, rmse)])

}, error = function(e) {
  if (dbIsValid(con)) try(dbRollback(con), silent = TRUE)
  msg("[ERROR] ", conditionMessage(e))
  stop(e)
})
