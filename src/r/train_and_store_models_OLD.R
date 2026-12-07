# ============================================================================
# PHASE 1: TRAIN THE MODELS ON THE FULL HISTORY AND STORE THEM IN THE DATABASE
# ============================================================================
#
#   * Uses every quote of the yahoo_finance schema (since PIPELINE_HISTORY_START,
#     default 2000-01-01) of every active equity.
#   * Two model sets (5 models x horizons 5 and 60 each), stored in
#     yahoo_finance.trained_models:
#       'backtest' : trained only up to (last year start - embargo). It is used
#                    to predict the last year out of sample, so that predicted
#                    vs real is an honest comparison.
#       'forecast' : trained on ALL the history, used for the next 60 sessions.
#   * Validation metrics of the 'backtest' set (last-year holdout, every 5th
#     session) are written to yahoo_finance.model_evaluation_metrics.
#   * TRUNCATE + INSERT of trained_models and model_evaluation_metrics run in
#     ONE transaction (rollback on any error).
#
# Next step: predict_from_stored_models.R
# Optional env var PIPELINE_MAX_INSTRUMENTS=N for a quick smoke test.
# ============================================================================

source("/home/fcqdevadmin/curso_ia/src/r/pipeline_common.R")
con <- db_connect()

n_train_per_inst <- 60L    # training rows sampled per instrument and model set
chunk_size       <- 250L
holdout_every    <- 5L     # validation as-of dates: every 5th session of the last year

run_training <- function() {
  set.seed(42)
  model_set_id <- paste0(format(Sys.time(), "%Y%m%d%H%M%S"), "_stored_models")
  ensure_schema(con)

  max_date    <- as.Date(DBI::dbGetQuery(con, "SELECT MAX(price_date) AS d FROM yahoo_finance.price_bar_daily")$d)
  bt_start    <- max_date - backtest_days
  bt_train_end <- bt_start - embargo_days
  msg("Model set: ", model_set_id)
  msg("Latest price date: ", max_date)
  msg("'backtest' models train: ", history_start, " -> ", bt_train_end, " | validated on ", bt_start, " -> ", max_date)
  msg("'forecast' models train: ", history_start, " -> ", max_date, " (all history)")

  cal <- as.data.table(DBI::dbGetQuery(con, sprintf(
    "SELECT price_date, COUNT(*) AS n FROM yahoo_finance.price_bar_daily
     WHERE price_date BETWEEN DATE '%s' AND DATE '%s' GROUP BY 1 ORDER BY 1", bt_start, max_date)))
  cal[, price_date := as.Date(price_date)]
  cal <- cal[n >= 0.5 * max(n)]
  holdout_dates <- cal$price_date[seq(1, nrow(cal), by = holdout_every)]

  instruments <- load_universe(con)
  msg("Instruments: ", nrow(instruments))

  id_chunks <- split(instruments$instrument_id, ceiling(seq_len(nrow(instruments)) / chunk_size))
  keep_hold <- c("instrument_id", "price_date", "adj_close", feature_cols,
                 paste0(rep(c("fwd_lr_", "fwd_px_", "fwd_date_"), each = length(horizons)), horizons))
  tcols <- c(feature_cols, "fwd_lr_5", "fwd_lr_60")
  tr_bt <- list(); tr_fc <- list(); hold <- list()

  for (i in seq_along(id_chunks)) {
    x <- load_prices(con, id_chunks[[i]], history_start)
    ok <- complete.cases(x[, ..feature_cols]) & x$adj_close >= min_price
    has_fwd <- !is.na(x$fwd_lr_5) & !is.na(x$fwd_lr_60)

    a <- x[ok & has_fwd & price_date <= bt_train_end & fwd_date_60 <= bt_start]
    b <- x[ok & has_fwd]
    pick <- function(d) if (nrow(d)) d[, .SD[sample.int(.N, min(.N, n_train_per_inst))],
                                       by = instrument_id, .SDcols = tcols]
    tr_bt[[i]] <- pick(a); tr_fc[[i]] <- pick(b)
    hold[[i]]  <- x[ok & price_date %in% holdout_dates, ..keep_hold]
    msg(sprintf("  chunk %d/%d (backtest-set rows %s | forecast-set rows %s | holdout %s)", i, length(id_chunks),
                format(nrow(a), big.mark = ","), format(nrow(b), big.mark = ","), nrow(hold[[i]])))
    rm(x, a, b, ok, has_fwd); gc(FALSE)
  }
  tr_bt <- rbindlist(tr_bt); tr_fc <- rbindlist(tr_fc); hold <- rbindlist(hold)
  msg("Training samples | backtest set: ", format(nrow(tr_bt), big.mark = ","),
      " | forecast set: ", format(nrow(tr_fc), big.mark = ","), " | holdout rows: ", format(nrow(hold), big.mark = ","))
  if (nrow(tr_bt) < 10000 || nrow(tr_fc) < 10000 || nrow(hold) == 0) stop("Not enough data to train/evaluate")

  msg("Training 'backtest' models"); bundle_bt <- fit_bundle(tr_bt)
  msg("Training 'forecast' models"); bundle_fc <- fit_bundle(tr_fc)

  # --------------------------------------------------------------------------
  # Validation metrics of the 'backtest' models on the last-year holdout
  # --------------------------------------------------------------------------
  metrics <- rbindlist(lapply(horizons, function(h) {
    b <- hold[!is.na(get(paste0("fwd_px_", h)))]
    sc <- score_bundle(b, h, bundle_bt)
    act_ret <- b[[paste0("fwd_px_", h)]] / b$adj_close - 1
    act_lr  <- log1p(act_ret)
    rbindlist(lapply(c(model_names, "baseline_always_up"), function(mn) {
      pr <- if (mn == "baseline_always_up") rep(0, nrow(b)) else expm1(sc[[paste0("lr_", mn)]])
      da <- if (mn == "baseline_always_up") mean(act_lr > 0) else mean((sc[[paste0("lr_", mn)]] > 0) == (act_lr > 0))
      data.table(run_id = model_set_id, model_name = mn, evaluation_name = "holdout_last_year",
                 horizon_sessions = h, observations = nrow(b), mae_return = mean(abs(pr - act_ret)),
                 rmse_return = sqrt(mean((pr - act_ret)^2)), directional_accuracy = da,
                 evaluation_start = bt_start, evaluation_end = max_date)
    }))
  }))
  print(metrics[, .(model_name, horizon_sessions, observations, mae = round(mae_return, 4),
                    rmse = round(rmse_return, 4), dir_acc = round(directional_accuracy, 4))])

  # --------------------------------------------------------------------------
  # Store models + metrics in ONE transaction
  # --------------------------------------------------------------------------
  rows_of <- function(bundle, purpose, tr_start, tr_end) {
    prep <- c(bundle$prep, list(model_set_id = model_set_id, purpose = purpose, train_start = tr_start,
                                train_end = tr_end, max_date_at_training = max_date))
    rbindlist(c(
      list(data.table(model_set_id = model_set_id, purpose = purpose, horizon_sessions = 0L,
                      model_name = "preprocessing", train_start = tr_start, train_end = tr_end,
                      training_samples = bundle$prep$n_train, model_blob = blob::blob(serialize(prep, NULL)))),
      lapply(horizons, function(h) rbindlist(lapply(base_models, function(n)
        data.table(model_set_id = model_set_id, purpose = purpose, horizon_sessions = h, model_name = n,
                   train_start = tr_start, train_end = tr_end, training_samples = bundle$prep$n_train,
                   model_blob = blob::blob(pack_model(bundle$models[[as.character(h)]][[n]], n))))))))
  }
  stored <- rbind(rows_of(bundle_bt, "backtest", history_start, bt_train_end),
                  rows_of(bundle_fc, "forecast", history_start, max_date))

  msg("Writing trained_models + model_evaluation_metrics (single transaction)")
  DBI::dbBegin(con)
  tryCatch({
    DBI::dbExecute(con, "TRUNCATE TABLE yahoo_finance.trained_models")
    DBI::dbExecute(con, "TRUNCATE TABLE yahoo_finance.model_evaluation_metrics")
    DBI::dbAppendTable(con, tbl("trained_models"), stored)
    DBI::dbAppendTable(con, tbl("model_evaluation_metrics"), metrics)
    DBI::dbCommit(con)
  }, error = function(e) {
    DBI::dbRollback(con)
    stop("DB write failed, rolled back: ", conditionMessage(e), call. = FALSE)
  })

  print(DBI::dbGetQuery(con, "
    SELECT purpose, horizon_sessions, COUNT(*) AS models, pg_size_pretty(SUM(octet_length(model_blob))) AS size
    FROM yahoo_finance.trained_models GROUP BY 1, 2 ORDER BY 1, 2"))
  msg("DONE | model_set_id = ", model_set_id, " | instruments = ", nrow(instruments))
  invisible(model_set_id)
}

tryCatch(run_training(), finally = if (DBI::dbIsValid(con)) DBI::dbDisconnect(con))
