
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
.audit_trace_file <- "full_universe_predictions_enhanced_5models.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# LEGACY (superseded by train_and_store_models.R + predict_from_stored_models.R,
# which separate training/storage from prediction). Not called by the orchestrator.
# ============================================================================
# FULL UNIVERSE PREDICTIONS - 5 MODELS + ENSEMBLE (predicted_models + metrics)
# ============================================================================
#
# Models (per horizon 5 and 60 sessions):
#   glm (logistic), ols (log-return), rf (random forest), xgb, nn (nnet)
#   + ensemble (mean of the 5 model estimates)
#
# Design notes
#   * Memory bounded: prices are read and featurised in chunks of instruments;
#     only a per-instrument training sample and the as-of rows are kept.
#   * Targets are cumulative forward log-returns over h sessions.
#   * Training ends >= 90 calendar days before the test window (no overlap
#     between training targets and test period).
#   * Features are winsorised with training quantiles; NN uses training scaling.
#   * Nothing is written until everything is computed; then TRUNCATE + INSERT
#     of predicted_models and model_evaluation_metrics run in ONE transaction
#     (rollback on any error).
#   * Portfolio strategies are NOT built here: build_portfolio_simulations.R
#     derives portfolio_simulations from the stored predictions.
#   * Errors are NOT swallowed: any failure stops the script.
#
# Optional env var PIPELINE_MAX_INSTRUMENTS=N for a quick smoke test.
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

# ----------------------------------------------------------------------------
# 1. SETUP
# ----------------------------------------------------------------------------

base_dir <- "/home/fcqdevadmin/curso_ia"
env_file <- file.path(base_dir, ".env.credentials")
if (!file.exists(env_file)) stop("❌ .env.credentials not found at ", env_file)

env_vars <- readLines(env_file)
env_list <- as.list(setNames(sub("^[^=]*=", "", env_vars), sub("=.*", "", env_vars)))

con <- DBI::dbConnect(
  RPostgres::Postgres(),
  host = env_list[["PGHOST"]], port = as.integer(env_list[["PGPORT"]]),
  dbname = env_list[["PGDATABASE"]], user = env_list[["PGUSER"]],
  password = env_list[["PGPASSWORD"]]
)

set.seed(42)

run_id <- paste0(format(Sys.time(), "%Y%m%d%H%M%S"), "_enhanced_5models")

horizons          <- c(5L, 60L)
history_start     <- as.Date("2019-01-01")
min_obs           <- 300L      # min price rows per instrument
test_window_days  <- 270L      # backtest window length (calendar days)
embargo_days      <- 90L       # gap between train end and test start
n_train_per_inst  <- 80L       # training rows sampled per instrument
rf_sample         <- 100000L
nn_sample         <- 30000L
chunk_size        <- 1000L
min_price         <- 1         # drop sub-1 prices (penny/data-error noise)
max_instruments   <- as.integer(Sys.getenv("PIPELINE_MAX_INSTRUMENTS", "0"))

feature_cols <- c("momentum_5", "momentum_20", "momentum_60",
                  "volatility_20", "volatility_60", "rsi_14")
model_names  <- c("glm", "ols", "rf", "xgb", "nn", "ensemble")

on.exit_disconnect <- function() if (DBI::dbIsValid(con)) DBI::dbDisconnect(con)

# ----------------------------------------------------------------------------
# 2. HELPERS
# ----------------------------------------------------------------------------

roll_sd <- function(r, n) {
  m  <- frollmean(r, n)
  m2 <- frollmean(r * r, n)
  sqrt(pmax((m2 - m * m) * n / (n - 1), 0))
}

add_features <- function(x) {
  x[, log_price := log(adj_close)]
  x[, ret := c(NA_real_, diff(log_price)), by = instrument_id]
  x[, momentum_5  := frollmean(ret, 5),  by = instrument_id]
  x[, momentum_20 := frollmean(ret, 20), by = instrument_id]
  x[, momentum_60 := frollmean(ret, 60), by = instrument_id]
  x[, volatility_20 := roll_sd(ret, 20), by = instrument_id]
  x[, volatility_60 := roll_sd(ret, 60), by = instrument_id]
  x[, `:=`(up = pmax(ret, 0), dn = pmax(-ret, 0))]
  x[, `:=`(au = frollmean(up, 14), ad = frollmean(dn, 14)), by = instrument_id]
  x[, rsi_14 := 100 * au / (au + ad)]
  x[, c("up", "dn", "au", "ad") := NULL]
  for (h in horizons) {
    x[, (paste0("fwd_lr_", h))   := shift(log_price, h, type = "lead") - log_price, by = instrument_id]
    x[, (paste0("fwd_px_", h))   := shift(adj_close, h, type = "lead"), by = instrument_id]
    x[, (paste0("fwd_date_", h)) := shift(price_date, h, type = "lead"), by = instrument_id]
  }
  x
}

# ----------------------------------------------------------------------------
# 3. PARAMETERS FROM DATA
# ----------------------------------------------------------------------------

run_pipeline <- function() {

  max_date   <- as.Date(DBI::dbGetQuery(con, "SELECT MAX(price_date) AS d FROM yahoo_finance.price_bar_daily")$d)
  test_end   <- max_date - 100L          # >= 60 sessions left to realise returns
  test_start <- test_end - test_window_days
  train_end  <- test_start - embargo_days

  msg("Run ID: ", run_id)
  msg("Latest price date: ", max_date)
  msg("Train: ", history_start, " → ", train_end, " | Test: ", test_start, " → ", test_end)

  cal <- as.data.table(DBI::dbGetQuery(con, sprintf(
    "SELECT price_date, COUNT(*) AS n FROM yahoo_finance.price_bar_daily
     WHERE price_date BETWEEN DATE '%s' AND DATE '%s' GROUP BY 1 ORDER BY 1",
    test_start, test_end)))
  cal[, price_date := as.Date(price_date)]
  cal <- cal[n >= 0.5 * max(n)]

  rebalance <- lapply(horizons, function(h) cal$price_date[seq(1, nrow(cal), by = max(h, 21L))])
  names(rebalance) <- as.character(horizons)
  as_of_dates <- sort(unique(do.call(c, rebalance)))
  msg("Rebalance dates h5: ", length(rebalance[["5"]]), " | h60: ", length(rebalance[["60"]]))

  # --------------------------------------------------------------------------
  # 4. UNIVERSE
  # --------------------------------------------------------------------------
  instruments <- as.data.table(DBI::dbGetQuery(con, sprintf("
    SELECT pb.instrument_id, im.symbol, im.exchange_code, im.region_code, im.currency_code
    FROM yahoo_finance.price_bar_daily pb
    JOIN yahoo_finance.instrument_master im USING (instrument_id)
    WHERE im.is_active = TRUE AND im.quote_type = 'EQUITY'
      AND pb.price_date >= DATE '%s' AND pb.adj_close > 0
    GROUP BY pb.instrument_id, im.symbol, im.exchange_code, im.region_code, im.currency_code
    HAVING COUNT(*) >= %d", history_start, min_obs)))
  instruments[, instrument_id := as.numeric(instrument_id)]
  if (max_instruments > 0) instruments <- instruments[sample.int(.N, min(.N, max_instruments))]
  msg("Instruments: ", nrow(instruments))

  # --------------------------------------------------------------------------
  # 5. CHUNKED LOAD + FEATURES
  # --------------------------------------------------------------------------
  id_chunks <- split(instruments$instrument_id, ceiling(seq_len(nrow(instruments)) / chunk_size))
  keep_test <- c("instrument_id", "price_date", "adj_close", feature_cols,
                 paste0(rep(c("fwd_lr_", "fwd_px_", "fwd_date_"), each = length(horizons)), horizons))
  train_parts <- list(); test_parts <- list(); fc_parts <- list()

  for (i in seq_along(id_chunks)) {
    ids <- format(id_chunks[[i]], scientific = FALSE, trim = TRUE)
    x <- as.data.table(DBI::dbGetQuery(con, sprintf("
      SELECT instrument_id, price_date, adj_close FROM yahoo_finance.price_bar_daily
      WHERE instrument_id IN (%s) AND price_date >= DATE '%s' AND adj_close > 0
      ORDER BY instrument_id, price_date", paste(ids, collapse = ","), history_start)))
    x[, `:=`(instrument_id = as.numeric(instrument_id), price_date = as.Date(price_date))]
    x <- add_features(x)

    ok <- complete.cases(x[, ..feature_cols]) & x$adj_close >= min_price
    tr <- x[ok & price_date <= train_end & !is.na(fwd_lr_60) & !is.na(fwd_lr_5)]
    if (nrow(tr) > 0)
      train_parts[[i]] <- tr[, .SD[sample.int(.N, min(.N, n_train_per_inst))], by = instrument_id,
                              .SDcols = c(feature_cols, "fwd_lr_5", "fwd_lr_60")]
    test_parts[[i]] <- x[ok & price_date %in% as_of_dates, ..keep_test]
    fc_parts[[i]]   <- x[ok & price_date >= max_date - 7L][, .SD[.N], by = instrument_id][, ..keep_test]
    msg(sprintf("  chunk %d/%d  (train %s | test %s | forecast %s)", i, length(id_chunks),
                format(nrow(tr), big.mark = ","), nrow(test_parts[[i]]), nrow(fc_parts[[i]])))
    rm(x, tr, ok); gc(FALSE)
  }

  train <- rbindlist(train_parts); test <- rbindlist(test_parts); fc <- rbindlist(fc_parts)
  rm(train_parts, test_parts, fc_parts); gc(FALSE)
  msg("Training sample: ", format(nrow(train), big.mark = ","), " | test rows: ",
      format(nrow(test), big.mark = ","), " | forecast rows: ", nrow(fc))
  if (nrow(train) < 10000 || nrow(test) == 0) stop("Not enough data to train/evaluate")

  # Winsorise features with training quantiles; keep scaling for the NN
  lims <- sapply(feature_cols, function(f) quantile(train[[f]], c(0.005, 0.995)))
  clip <- function(X) {
    X <- copy(X)
    for (f in feature_cols) set(X, j = f, value = pmin(pmax(X[[f]], lims[1, f]), lims[2, f]))
    X
  }
  train <- clip(train); test <- clip(test); fc <- clip(fc)
  mu <- sapply(feature_cols, function(f) mean(train[[f]]))
  sdv <- sapply(feature_cols, function(f) sd(train[[f]]))
  scale_mat <- function(X) sweep(sweep(as.matrix(X[, ..feature_cols]), 2, mu), 2, sdv, "/")

  # --------------------------------------------------------------------------
  # 6. TRAIN 5 MODELS PER HORIZON
  # --------------------------------------------------------------------------
  models <- list(); ret_scale <- list()
  for (h in horizons) {
    msg("Training models for horizon ", h)
    y_lr <- pmin(pmax(train[[paste0("fwd_lr_", h)]], -1), 1)
    d <- data.frame(train[, ..feature_cols], y_lr = y_lr, y_dir = as.integer(y_lr > 0))
    ret_scale[[as.character(h)]] <- mean(abs(y_lr))

    fit_glm <- glm(y_dir ~ ., data = d[, c(feature_cols, "y_dir")], family = binomial(), model = FALSE, y = FALSE)
    fit_ols <- lm(y_lr ~ ., data = d[, c(feature_cols, "y_lr")], model = FALSE)
    msg("  glm + ols done")

    idx_rf <- sample.int(nrow(d), min(nrow(d), rf_sample))
    fit_rf <- randomForest(x = d[idx_rf, feature_cols], y = factor(d$y_dir[idx_rf], levels = c(0, 1)),
                           ntree = 100, nodesize = 200, maxnodes = 64)
    msg("  random forest done")

    dtrain <- xgb.DMatrix(as.matrix(d[, feature_cols]), label = d$y_dir)
    fit_xgb <- xgb.train(params = list(objective = "binary:logistic", max_depth = 4, eta = 0.1,
                                       subsample = 0.8, nthread = 2),
                         data = dtrain, nrounds = 100, verbose = 0)
    msg("  xgboost done")

    idx_nn <- sample.int(nrow(d), min(nrow(d), nn_sample))
    fit_nn <- nnet(x = scale_mat(train[idx_nn]), y = d$y_dir[idx_nn], size = 8, decay = 0.01,
                   maxit = 150, MaxNWts = 5000, trace = FALSE)
    msg("  neural net done")

    models[[as.character(h)]] <- list(glm = fit_glm, ols = fit_ols, rf = fit_rf, xgb = fit_xgb, nn = fit_nn)
    rm(d, dtrain); gc(FALSE)
  }

  # --------------------------------------------------------------------------
  # 7. SCORING
  # --------------------------------------------------------------------------
  score <- function(X, h) {
    m <- models[[as.character(h)]]; s <- ret_scale[[as.character(h)]]
    Xf <- X[, ..feature_cols]
    p <- list(
      glm = as.numeric(predict(m$glm, Xf, type = "response")),
      rf  = as.numeric(predict(m$rf, as.data.frame(Xf), type = "prob")[, "1"]),
      xgb = as.numeric(predict(m$xgb, as.matrix(Xf))),
      nn  = as.numeric(predict(m$nn, scale_mat(X)))
    )
    lr <- list(ols = as.numeric(predict(m$ols, Xf)))
    for (n in names(p)) lr[[n]] <- (2 * p[[n]] - 1) * s
    p$ensemble  <- Reduce(`+`, p) / length(p)
    lr$ensemble <- Reduce(`+`, lr[c("glm", "ols", "rf", "xgb", "nn")]) / 5
    out <- as.data.table(c(setNames(p, paste0("p_", names(p))), setNames(lr, paste0("lr_", names(lr)))))
    out
  }

  meta <- instruments[, .(instrument_id, symbol, exchange_code, region_code, currency_code)]

  build_wide <- function(X, h, backtest) {
    X <- X[if (backtest) !is.na(get(paste0("fwd_px_", h))) else TRUE]
    if (backtest) X <- X[!is.na(get(paste0("fwd_date_", h)))]
    w <- cbind(X[, .(instrument_id, as_of_date = price_date, base = adj_close, vol = volatility_60)],
               score(X, h))
    w[, horizon := h]
    if (backtest) {
      w[, `:=`(fwd_px = X[[paste0("fwd_px_", h)]], fwd_date = X[[paste0("fwd_date_", h)]])]
      w[, `:=`(actual_return = fwd_px / base - 1, actual_lr = log(fwd_px / base))]
    }
    merge(w, meta, by = "instrument_id")
  }

  msg("Scoring backtest and forecast rows")
  bt <- rbindlist(lapply(horizons, function(h) {
    w <- build_wide(test, h, TRUE)
    w[as_of_date %in% rebalance[[as.character(h)]]]
  }))
  fcw <- rbindlist(lapply(horizons, function(h) build_wide(fc, h = h, backtest = FALSE)))
  msg("Backtest rows: ", format(nrow(bt), big.mark = ","), " | forecast rows: ", nrow(fcw))

  # --------------------------------------------------------------------------
  # 8. EVALUATION METRICS
  # --------------------------------------------------------------------------
  metrics <- rbindlist(lapply(horizons, function(h) {
    b <- bt[horizon == h]
    rbindlist(lapply(c(model_names, "baseline_always_up"), function(mn) {
      pr <- if (mn == "baseline_always_up") rep(0, nrow(b)) else expm1(b[[paste0("lr_", mn)]])
      da <- if (mn == "baseline_always_up") mean(b$actual_lr > 0) else mean((b[[paste0("lr_", mn)]] > 0) == (b$actual_lr > 0))
      data.table(run_id = run_id, model_name = mn, instrument_id = NA_real_,
                 evaluation_name = "backtest_test_window", horizon_sessions = h,
                 observations = nrow(b), mae_return = mean(abs(pr - b$actual_return)),
                 rmse_return = sqrt(mean((pr - b$actual_return)^2)), directional_accuracy = da,
                 evaluation_start = test_start, evaluation_end = test_end)
    }))
  }))
  print(metrics[, .(model_name, horizon_sessions, observations, mae = round(mae_return, 4),
                    rmse = round(rmse_return, 4), dir_acc = round(directional_accuracy, 4))])

  # --------------------------------------------------------------------------
  # 9. WRITE predicted_models + model_evaluation_metrics IN ONE TRANSACTION
  #    (portfolio_simulations is built later by build_portfolio_simulations.R)
  # --------------------------------------------------------------------------
  to_long <- function(w, record_type) {
    is_bt <- record_type == "backtest"
    rbindlist(lapply(model_names, function(mn) {
      plr <- w[[paste0("lr_", mn)]]; pr <- expm1(plr)
      data.table(
        run_id = run_id, instrument_id = bit64::as.integer64(w$instrument_id), symbol = w$symbol,
        instrument_type = "EQUITY", exchange_code = w$exchange_code, region_code = w$region_code,
        currency_code = w$currency_code, as_of_date = w$as_of_date, horizon_sessions = w$horizon,
        model_name = mn, record_type = record_type, training_samples = nrow(train),
        base_adj_close = w$base, predicted_log_return = plr, predicted_return = pr,
        predicted_adj_close = w$base * (1 + pr),
        realized_date = if (is_bt) w$fwd_date else as.Date(NA),
        actual_return = if (is_bt) w$actual_return else NA_real_,
        actual_adj_close = if (is_bt) w$fwd_px else NA_real_,
        predicted_probability = if (mn == "ols") NA_real_ else w[[paste0("p_", mn)]])
    }))
  }
  tbl <- function(n) DBI::Id(schema = "yahoo_finance", table = n)
  append_chunks <- function(dt, name, size = 200000L) {
    for (s in seq(1L, nrow(dt), by = size))
      DBI::dbAppendTable(con, tbl(name), dt[s:min(s + size - 1L, nrow(dt))])
  }

  msg("Writing to PostgreSQL (single transaction)")
  DBI::dbBegin(con)
  tryCatch({
    for (t in c("predicted_models", "model_evaluation_metrics"))
      DBI::dbExecute(con, paste("TRUNCATE TABLE yahoo_finance.", t, sep = ""))
    for (h in horizons) append_chunks(to_long(bt[horizon == h], "backtest"), "predicted_models")
    append_chunks(to_long(fcw, "forecast"), "predicted_models")
    metrics[, instrument_id := NULL]
    append_chunks(metrics, "model_evaluation_metrics")
    DBI::dbCommit(con)
  }, error = function(e) {
    DBI::dbRollback(con)
    stop("DB write failed, rolled back: ", conditionMessage(e), call. = FALSE)
  })

  counts <- DBI::dbGetQuery(con, "
    SELECT 'predicted_models' t, COUNT(*) n FROM yahoo_finance.predicted_models UNION ALL
    SELECT 'model_evaluation_metrics', COUNT(*) FROM yahoo_finance.model_evaluation_metrics")
  print(counts)
  if (any(counts$n == 0)) stop("A target table is empty after load")

  msg("DONE | run_id = ", run_id, " | instruments = ", nrow(instruments))
  invisible(run_id)
}

tryCatch(run_pipeline(), finally = on.exit_disconnect())
