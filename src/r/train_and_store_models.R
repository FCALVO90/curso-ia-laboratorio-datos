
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
.audit_trace_file <- "train_and_store_models.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# PHASE 1: TRAIN, EVALUATE AND STORE MODELS IN POSTGRESQL
# ============================================================================
# Creates two model bundles:
#   backtest -> trained before the last-year holdout for honest evaluation.
#   forecast -> trained with every currently known target for future forecasts.
#
# Stores:
#   yahoo_finance.trained_models
#   yahoo_finance.model_evaluation_metrics
#
# model_evaluation_metrics keeps previous experiments identified by run_id.
#
# ENVIRONMENT VARIABLES:
#   PIPELINE_MAX_INSTRUMENTS=N
#   PIPELINE_TRAIN_ROWS_PER_INSTRUMENT=240
#   PIPELINE_RECENT_SHARE=0.50
#   PIPELINE_HOLDOUT_EVERY_H5=5
#   PIPELINE_HOLDOUT_EVERY_H60=20
#   PIPELINE_WINSOR_LOW=0.001
#   PIPELINE_WINSOR_HIGH=0.999
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + COMMON FUNCTIONS + DATABASE CONNECTION
# ============================================================================
# El proyecto se localiza mediante $HOME para funcionar con cualquier usuario:
# /home/fcqdevadmin/curso_ia, /home/ces/curso_ia, etc.
home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir <- normalizePath(file.path(home_dir,"curso_ia"),mustWork=TRUE)
common_script <- file.path(base_dir,"src","r","pipeline_common.R")
cat("[SETUP] Project directory :",base_dir,"\n")
cat("[SETUP] Common R script   :",common_script,"\n")
if(!file.exists(common_script)) stop("pipeline_common.R not found: ",common_script)
.audit_trace("SOURCE",paste("loading",common_script))
source(common_script)
.audit_trace("SOURCE","common library loaded")
msg("Common pipeline functions loaded successfully")
msg("Opening PostgreSQL connection...")
con <- db_connect()
if(!DBI::dbIsValid(con)) stop("PostgreSQL connection is not valid")
msg("PostgreSQL connection established successfully")
# ============================================================================
# CONFIGURATION
# ============================================================================

n_train_per_inst <- as.integer(Sys.getenv("PIPELINE_TRAIN_ROWS_PER_INSTRUMENT", "240"))
recent_share <- as.numeric(Sys.getenv("PIPELINE_RECENT_SHARE", "0.50"))
chunk_size <- as.integer(Sys.getenv("PIPELINE_TRAIN_CHUNK_SIZE", "250"))
holdout_every_h5 <- as.integer(Sys.getenv("PIPELINE_HOLDOUT_EVERY_H5", "5"))
holdout_every_h60 <- as.integer(Sys.getenv("PIPELINE_HOLDOUT_EVERY_H60", "20"))
winsor_low <- as.numeric(Sys.getenv("PIPELINE_WINSOR_LOW", "0.001"))
winsor_high <- as.numeric(Sys.getenv("PIPELINE_WINSOR_HIGH", "0.999"))
stability_folds <- as.integer(Sys.getenv("PIPELINE_STABILITY_FOLDS", "6"))
stability_min_dates <- as.integer(Sys.getenv("PIPELINE_STABILITY_MIN_DATES", "3"))
# PIPELINE_MAX_INSTRUMENTS se procesa en load_universe() dentro de pipeline_common.R.
# Aquí solamente mostramos su valor para que quede registrado en los logs.
max_instruments_env <- trimws(Sys.getenv("PIPELINE_MAX_INSTRUMENTS",""))
if(nzchar(max_instruments_env)){
  max_instruments_trace <- suppressWarnings(as.integer(max_instruments_env))
  if(is.na(max_instruments_trace)||max_instruments_trace<0L) stop("PIPELINE_MAX_INSTRUMENTS must be >= 0")
  if(max_instruments_trace==0L) msg("PIPELINE_MAX_INSTRUMENTS=0: the complete universe will be requested")
  else msg("Maximum instruments requested through PIPELINE_MAX_INSTRUMENTS: ",max_instruments_trace)
}else msg("PIPELINE_MAX_INSTRUMENTS is not set: the complete universe will be requested")

if (is.na(n_train_per_inst) || n_train_per_inst < 20L)
  stop("PIPELINE_TRAIN_ROWS_PER_INSTRUMENT must be >= 20")
if (is.na(recent_share) || recent_share < 0 || recent_share > 1)
  stop("PIPELINE_RECENT_SHARE must be between 0 and 1")
if (is.na(chunk_size) || chunk_size < 1L)
  stop("PIPELINE_TRAIN_CHUNK_SIZE must be >= 1")
if (is.na(holdout_every_h5) || holdout_every_h5 < 1L)
  stop("PIPELINE_HOLDOUT_EVERY_H5 must be >= 1")
if (is.na(holdout_every_h60) || holdout_every_h60 < 1L)
  stop("PIPELINE_HOLDOUT_EVERY_H60 must be >= 1")
if (is.na(winsor_low) || is.na(winsor_high) || winsor_low < 0 ||
    winsor_high > 1 || winsor_low >= winsor_high)
  stop("Invalid winsor limits")
if (is.na(stability_folds) || stability_folds < 2L)
  stop("PIPELINE_STABILITY_FOLDS must be >= 2")
if (is.na(stability_min_dates) || stability_min_dates < 1L)
  stop("PIPELINE_STABILITY_MIN_DATES must be >= 1")

# ============================================================================
# SAMPLING AND TARGET FUNCTIONS
# ============================================================================

# Return evenly distributed positions from 1 to n.
even_positions <- function(n, amount) {
  if (n <= 0L || amount <= 0L) return(integer())
  if (amount >= n) return(seq_len(n))
  unique(pmax(1L, pmin(n, as.integer(round(seq(1, n, length.out = amount))))))
}

# Mixed temporal sampling:
#   - historic observations distributed across the full history;
#   - recent observations taken from the end of each instrument.
temporal_sample <- function(d, rows_per_instrument, recent_fraction, selected_cols) {
  if (!nrow(d)) return(d[0, ..selected_cols])
  d <- d[order(instrument_id, price_date)]

  d[, {
    total <- min(.N, rows_per_instrument)
    recent_n <- min(.N, as.integer(round(total * recent_fraction)))
    historic_n <- max(0L, total - recent_n)
    recent_idx <- if (recent_n > 0L) tail(seq_len(.N), recent_n) else integer()
    available <- setdiff(seq_len(.N), recent_idx)
    positions <- even_positions(length(available), historic_n)
    historic_idx <- if (length(positions)) available[positions] else integer()
    .SD[sort(unique(c(historic_idx, recent_idx)))]
  }, by = instrument_id, .SDcols = selected_cols]
}

clean_non_finite <- function(x) {
  x[!is.finite(x)] <- NA_real_
  x
}

# Print target quantiles before modifying the training target.
trace_target_distribution <- function(dt, target_col, label) {
  if (!target_col %in% names(dt) || !nrow(dt)) {
    msg("Target trace skipped | ", label, " | ", target_col)
    return(invisible(NULL))
  }

  values <- clean_non_finite(as.numeric(dt[[target_col]]))
  values <- values[!is.na(values)]

  if (!length(values)) {
    msg("Target has no valid values | ", label, " | ", target_col)
    return(invisible(NULL))
  }

  probs <- c(0, .001, .01, .05, .50, .95, .99, .999, 1)
  q <- quantile(values, probs = probs, na.rm = TRUE, names = FALSE)

  msg("Target distribution | ", label, " | ", target_col, " | ",
      paste0(format(probs * 100, trim = TRUE), "%=", round(q, 6), collapse = " | "))
  invisible(q)
}

# Winsorization limits are estimated independently for each training dataset.
winsorize_training_target <- function(dt, target_col, low_prob, high_prob, label) {
  if (!target_col %in% names(dt) || !nrow(dt)) return(NULL)

  values <- clean_non_finite(as.numeric(dt[[target_col]]))
  valid <- values[!is.na(values)]

  if (!length(valid)) {
    msg("Winsorization skipped | ", label, " | ", target_col)
    return(NULL)
  }

  limits <- quantile(valid, c(low_prob, high_prob), na.rm = TRUE,
                     names = FALSE, type = 7)
  clipped_low <- sum(values < limits[1], na.rm = TRUE)
  clipped_high <- sum(values > limits[2], na.rm = TRUE)

  dt[, (target_col) := pmin(pmax(values, limits[1]), limits[2])]

  msg("Winsorized | ", label, " | ", target_col,
      " | lower=", round(limits[1], 6),
      " | upper=", round(limits[2], 6),
      " | clipped-low=", format(clipped_low, big.mark = ","),
      " | clipped-high=", format(clipped_high, big.mark = ","))

  list(target = target_col, lower = unname(limits[1]), upper = unname(limits[2]),
       low_probability = low_prob, high_probability = high_prob,
       clipped_low = clipped_low, clipped_high = clipped_high)
}

# ============================================================================
# SAFE REGRESSION METRICS
# ============================================================================

safe_mae <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (!any(ok)) return(NA_real_)
  mean(abs(predicted[ok] - actual[ok]))
}

safe_rmse <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (!any(ok)) return(NA_real_)
  sqrt(mean((predicted[ok] - actual[ok])^2))
}

safe_median_ae <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (!any(ok)) return(NA_real_)
  median(abs(predicted[ok] - actual[ok]))
}

safe_r2 <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (sum(ok) < 2L) return(NA_real_)

  y <- actual[ok]
  p <- predicted[ok]
  denominator <- sum((y - mean(y))^2)

  if (!is.finite(denominator) || denominator <= 0) return(NA_real_)
  result <- 1 - sum((y - p)^2) / denominator
  if (is.finite(result)) result else NA_real_
}

safe_explained_variance <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (sum(ok) < 2L) return(NA_real_)

  y <- actual[ok]
  residual <- y - predicted[ok]
  actual_variance <- var(y)

  if (!is.finite(actual_variance) || actual_variance <= 0) return(NA_real_)
  result <- 1 - var(residual) / actual_variance
  if (is.finite(result)) result else NA_real_
}

safe_pearson <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (sum(ok) < 3L) return(NA_real_)
  result <- suppressWarnings(cor(predicted[ok], actual[ok], method = "pearson"))
  if (is.finite(result)) result else NA_real_
}

safe_spearman <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual)
  if (sum(ok) < 3L) return(NA_real_)
  result <- suppressWarnings(cor(predicted[ok], actual[ok], method = "spearman"))
  if (is.finite(result)) result else NA_real_
}

safe_directional_accuracy <- function(predicted_lr, actual_lr) {
  ok <- is.finite(predicted_lr) & is.finite(actual_lr)
  if (!any(ok)) return(NA_real_)
  mean((predicted_lr[ok] > 0) == (actual_lr[ok] > 0))
}

safe_mae_price <- function(predicted, actual) safe_mae(predicted, actual)

safe_mape_price <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual) & actual > 0
  if (!any(ok)) return(NA_real_)
  mean(abs(predicted[ok] - actual[ok]) / actual[ok])
}

safe_median_ape_price <- function(predicted, actual) {
  ok <- is.finite(predicted) & is.finite(actual) & actual > 0
  if (!any(ok)) return(NA_real_)
  median(abs(predicted[ok] - actual[ok]) / actual[ok])
}

# ============================================================================
# SAFE CLASSIFICATION AND PROBABILITY METRICS
# ============================================================================

safe_f1 <- function(tp, fp, fn) {
  tp <- as.numeric(tp)
  fp <- as.numeric(fp)
  fn <- as.numeric(fn)
  denominator <- 2 * tp + fp + fn
  if (!is.finite(denominator) || denominator <= 0) return(NA_real_)
  2 * tp / denominator
}

safe_mcc <- function(tp, tn, fp, fn) {
  # Numeric conversion prevents integer overflow with large holdouts.
  tp <- as.numeric(tp)
  tn <- as.numeric(tn)
  fp <- as.numeric(fp)
  fn <- as.numeric(fn)

  denominator <- sqrt(
    (tp + fp) *
    (tp + fn) *
    (tn + fp) *
    (tn + fn)
  )

  if (!is.finite(denominator) || denominator <= 0) return(NA_real_)
  numerator <- (tp * tn) - (fp * fn)
  result <- numerator / denominator
  if (is.finite(result)) result else NA_real_
}

safe_auc <- function(probability, actual_up) {
  # Numeric counts prevent positives * negatives integer overflow.
  ok <- is.finite(probability) & !is.na(actual_up)
  probability <- as.numeric(probability[ok])
  actual_up <- as.logical(actual_up[ok])

  if (!length(probability)) return(NA_real_)

  positives <- as.numeric(sum(actual_up))
  negatives <- as.numeric(sum(!actual_up))

  if (positives <= 0 || negatives <= 0) return(NA_real_)

  ranks <- rank(probability, ties.method = "average")
  numerator <- sum(ranks[actual_up]) - positives * (positives + 1) / 2
  denominator <- positives * negatives

  if (!is.finite(numerator) || !is.finite(denominator) || denominator <= 0)
    return(NA_real_)

  result <- numerator / denominator
  if (is.finite(result)) result else NA_real_
}

safe_brier <- function(probability, actual_up) {
  ok <- is.finite(probability) & !is.na(actual_up)
  if (!any(ok)) return(NA_real_)

  probability <- as.numeric(probability[ok])
  actual_numeric <- as.numeric(actual_up[ok])
  probability <- pmin(pmax(probability, 0), 1)
  result <- mean((probability - actual_numeric)^2)

  if (is.finite(result)) result else NA_real_
}

safe_top_decile <- function(predicted_return, actual_return) {
  ok <- is.finite(predicted_return) & is.finite(actual_return)
  predicted_return <- predicted_return[ok]
  actual_return <- actual_return[ok]

  if (length(predicted_return) < 10L)
    return(list(mean_return = NA_real_, hit_rate = NA_real_))

  cutoff <- quantile(predicted_return, .90, na.rm = TRUE, names = FALSE)
  selected <- predicted_return >= cutoff

  if (!any(selected))
    return(list(mean_return = NA_real_, hit_rate = NA_real_))

  list(
    mean_return = mean(actual_return[selected]),
    hit_rate = mean(actual_return[selected] > 0)
  )
}

# ============================================================================
# TEMPORAL STABILITY FOLDS
# ============================================================================
# These folds do NOT retrain the model. They split the untouched holdout into
# contiguous date blocks to measure whether out-of-sample quality is stable
# through time. This is deliberately separated from true walk-forward retraining.
make_stability_folds <- function(dates, n_folds, min_dates) {
  dates <- sort(unique(as.Date(dates[!is.na(dates)])))
  if (!length(dates)) return(data.table())
  n_folds <- min(as.integer(n_folds), floor(length(dates) / max(1L, as.integer(min_dates))))
  if (!is.finite(n_folds) || n_folds < 2L) return(data.table())
  groups <- cut(seq_along(dates), breaks = n_folds, labels = FALSE)
  rbindlist(lapply(split(dates, groups), function(x) {
    data.table(fold_start = min(x), fold_end = max(x), dates = list(x))
  }), use.names = TRUE, fill = TRUE)[, fold_id := seq_len(.N)][]
}

# ============================================================================
# BUILD A COMPLETE METRIC ROW
# ============================================================================

calculate_metric_row <- function(model_set_id, model_name, horizon,
                                 predicted_lr, predicted_return,
                                 predicted_probability, base_price,
                                 actual_price, actual_lr, actual_return,
                                 evaluation_start, evaluation_end,
                                 holdout_every_value) {
  ok <- is.finite(predicted_lr) & is.finite(predicted_return) &
        is.finite(base_price) & base_price > 0 &
        is.finite(actual_price) & actual_price > 0 &
        is.finite(actual_lr) & is.finite(actual_return)

  total_rows <- length(actual_return)
  valid_rows <- sum(ok)
  if (!valid_rows) stop("No valid metric rows for ", model_name, " / H", horizon)

  plr <- as.numeric(predicted_lr[ok])
  pr <- as.numeric(predicted_return[ok])
  pp <- as.numeric(predicted_probability[ok])
  bp <- as.numeric(base_price[ok])
  ap <- as.numeric(actual_price[ok])
  alr <- as.numeric(actual_lr[ok])
  ar <- as.numeric(actual_return[ok])

  predicted_price <- bp * (1 + pr)
  predicted_up <- plr > 0
  actual_up <- alr > 0

  # Convert counts to numeric from the beginning to prevent overflow.
  tp <- as.numeric(sum(predicted_up & actual_up))
  tn <- as.numeric(sum(!predicted_up & !actual_up))
  fp <- as.numeric(sum(predicted_up & !actual_up))
  fn <- as.numeric(sum(!predicted_up & actual_up))

  precision_up <- if ((tp + fp) > 0) tp / (tp + fp) else NA_real_
  recall_up <- if ((tp + fn) > 0) tp / (tp + fn) else NA_real_
  specificity_down <- if ((tn + fp) > 0) tn / (tn + fp) else NA_real_

  balanced_accuracy <- if (is.finite(recall_up) && is.finite(specificity_down)) {
    mean(c(recall_up, specificity_down))
  } else {
    NA_real_
  }

  probability_available <- is.finite(pp)
  top <- safe_top_decile(pr, ar)
  spearman <- safe_spearman(pr, ar)

  data.table(
    run_id = model_set_id,
    model_name = model_name,
    evaluation_name = "holdout_last_year",
    horizon_sessions = as.integer(horizon),
    observations = as.numeric(valid_rows),
    mae_return = safe_mae(pr, ar),
    rmse_return = safe_rmse(pr, ar),
    directional_accuracy = mean(predicted_up == actual_up),
    evaluation_start = evaluation_start,
    evaluation_end = evaluation_end,
    median_ae_return = safe_median_ae(pr, ar),
    r2_return = safe_r2(pr, ar),
    explained_variance_return = safe_explained_variance(pr, ar),
    pearson_return = safe_pearson(pr, ar),
    spearman_return = spearman,
    mae_price = safe_mae_price(predicted_price, ap),
    mape_price = safe_mape_price(predicted_price, ap),
    median_ape_price = safe_median_ape_price(predicted_price, ap),
    balanced_accuracy = balanced_accuracy,
    precision_up = precision_up,
    recall_up = recall_up,
    specificity_down = specificity_down,
    f1_up = safe_f1(tp, fp, fn),
    mcc = safe_mcc(tp, tn, fp, fn),
    roc_auc = if (any(probability_available))
      safe_auc(pp[probability_available], actual_up[probability_available]) else NA_real_,
    brier_score = if (any(probability_available))
      safe_brier(pp[probability_available], actual_up[probability_available]) else NA_real_,
    positive_class_rate = mean(actual_up),
    predicted_positive_rate = mean(predicted_up),
    top_decile_return_mean = top$mean_return,
    top_decile_hit_rate = top$hit_rate,
    information_coefficient = spearman,
    coverage = valid_rows / max(1L, total_rows),
    sampling_method = "temporal_mixed",
    holdout_every = as.integer(holdout_every_value),
    train_rows_per_instrument = as.integer(n_train_per_inst),
    winsor_low = winsor_low,
    winsor_high = winsor_high
  )
}

# ============================================================================
# MAIN TRAINING FUNCTION
# ============================================================================

run_training <- function() {
  set.seed(42)
  start_time <- Sys.time()
  model_set_id <- paste0(format(start_time, "%Y%m%d%H%M%S"), "_stored_models")
  ensure_schema(con)

  msg("============================================================")
  msg("TRAIN AND STORE MODELS")
  msg("============================================================")
  msg("Model set: ", model_set_id)
  msg("Rows/instrument: ", n_train_per_inst)
  msg("Recent share: ", round(recent_share * 100, 2), "%")
  msg("Chunk size: ", chunk_size)
  msg("Holdout H5/H60: every ", holdout_every_h5, "/", holdout_every_h60, " sessions")
  msg("Winsor limits: ", winsor_low, "/", winsor_high)
  msg("Market quality mode: ", market_quality_mode)

  # --------------------------------------------------------------------------
  # Determine holdout and training boundaries.
  # --------------------------------------------------------------------------

  max_date <- as.Date(DBI::dbGetQuery(
    con, "SELECT MAX(price_date) AS d FROM yahoo_finance.price_bar_daily"
  )$d)

  if (is.na(max_date)) stop("price_bar_daily has no maximum date")

  bt_start <- max_date - backtest_days
  bt_train_end <- bt_start - embargo_days

  msg("Latest database date: ", max_date)
  msg("Backtest training end: ", bt_train_end)
  msg("Holdout evaluation: ", bt_start, " -> ", max_date)

  # --------------------------------------------------------------------------
  # Representative market calendar and holdout dates.
  # --------------------------------------------------------------------------

  calendar_sql <- sprintf(
    "SELECT price_date, COUNT(*) AS n
     FROM yahoo_finance.price_bar_daily
     WHERE price_date BETWEEN DATE '%s' AND DATE '%s'
     GROUP BY price_date ORDER BY price_date",
    bt_start, max_date
  )

  cal <- as.data.table(DBI::dbGetQuery(con, calendar_sql))
  cal[, price_date := as.Date(price_date)]

  if (!nrow(cal)) stop("No holdout calendar rows")

  cal <- cal[n >= .5 * max(n)]
  if (!nrow(cal)) stop("No representative market dates")

  holdout_dates <- list(
    "5" = cal$price_date[seq(1L, nrow(cal), by = holdout_every_h5)],
    "60" = cal$price_date[seq(1L, nrow(cal), by = holdout_every_h60)]
  )

  all_hold_dates <- sort(unique(c(holdout_dates[["5"]], holdout_dates[["60"]])))

  msg("Representative market dates: ", format(nrow(cal), big.mark = ","))
  msg("Holdout dates H5: ", length(holdout_dates[["5"]]))
  msg("Holdout dates H60: ", length(holdout_dates[["60"]]))

  # --------------------------------------------------------------------------
  # Load instrument universe and split it into extraction chunks.
  # --------------------------------------------------------------------------

  instruments <- load_universe(con)
  if (!nrow(instruments)) stop("Empty instrument universe")

  chunks <- split(
    instruments$instrument_id,
    ceiling(seq_len(nrow(instruments)) / chunk_size)
  )

  msg("Instruments: ", format(nrow(instruments), big.mark = ","))
  msg("Extraction chunks: ", length(chunks))

  forward_cols <- paste0(
    rep(c("fwd_lr_", "fwd_px_", "fwd_date_"), each = length(horizons)),
    horizons
  )

  keep_hold <- unique(c(
    "instrument_id", "price_date", "adj_close", feature_cols, forward_cols
  ))

  target_cols <- paste0("fwd_lr_", horizons)
  training_cols <- unique(c("price_date", feature_cols, target_cols))
  tr_bt <- vector("list", length(chunks))
  tr_fc <- vector("list", length(chunks))
  hold <- vector("list", length(chunks))

  # --------------------------------------------------------------------------
  # Extract prices, create features, filter targets and sample each instrument.
  # --------------------------------------------------------------------------

  msg("------------------------------------------------------------")
  msg("EXTRACTING AND SAMPLING TRAINING DATA")
  msg("------------------------------------------------------------")

  for (i in seq_along(chunks)) {
    chunk_start <- Sys.time()
    x <- load_prices(con, chunks[[i]], history_start)

    if (!nrow(x)) {
      msg("  chunk ", i, "/", length(chunks), " | no data")
      tr_bt[[i]] <- data.table()
      tr_fc[[i]] <- data.table()
      hold[[i]] <- data.table()
      next
    }

    base_feature_valid <- complete.cases(x[, ..feature_cols]) &
                          is.finite(x$adj_close) & x$adj_close >= min_price
    if(market_quality_mode!="legacy") summarize_market_quality(x,paste0("training chunk ",i))
    valid_base <- base_feature_valid & quality_gate(x)
    if(market_quality_mode=="clean_v1") msg("  CLEAN V1 gate | base-valid=",format(sum(base_feature_valid),big.mark=",")," | retained=",format(sum(valid_base),big.mark=",")," | removed=",format(sum(base_feature_valid & !quality_gate(x)),big.mark=","))

    has_5 <- is.finite(x$fwd_lr_5) & !is.na(x$fwd_date_5)
    has_60 <- is.finite(x$fwd_lr_60) & !is.na(x$fwd_date_60)
    has_targets <- has_5 & has_60

    # Backtest targets may not cross the beginning of the evaluation window.
    # Backtest rows and their future targets must finish ESTRICTAMENTE antes del
	# comienzo del holdout. El uso de "<" evita que un target del entrenamiento
	# utilice el precio correspondiente al primer día de evaluación.
	bt_candidates <- x[valid_base & has_targets & price_date<=bt_train_end & fwd_date_5<bt_start & fwd_date_60<bt_start]

    # Forecast training uses every observation whose two targets are known.
    fc_candidates <- x[valid_base & has_targets]

    tr_bt[[i]] <- temporal_sample(
      bt_candidates, n_train_per_inst, recent_share, training_cols
    )

    tr_fc[[i]] <- temporal_sample(
      fc_candidates, n_train_per_inst, recent_share, training_cols
    )

    hold[[i]] <- x[
      valid_base & price_date %in% all_hold_dates,
      ..keep_hold
    ]

    elapsed <- as.numeric(difftime(Sys.time(), chunk_start, units = "secs"))

    msg(sprintf(
      paste0("  chunk %d/%d | raw=%s | BT candidates=%s | BT sample=%s",
             " | FC candidates=%s | FC sample=%s | holdout=%s | %.1fs"),
      i, length(chunks),
      format(nrow(x), big.mark = ","),
      format(nrow(bt_candidates), big.mark = ","),
      format(nrow(tr_bt[[i]]), big.mark = ","),
      format(nrow(fc_candidates), big.mark = ","),
      format(nrow(tr_fc[[i]]), big.mark = ","),
      format(nrow(hold[[i]]), big.mark = ","),
      elapsed
    ))

    rm(x, bt_candidates, fc_candidates, base_feature_valid, valid_base, has_5, has_60, has_targets)
    gc(FALSE)
  }

  # --------------------------------------------------------------------------
  # Consolidate chunks and validate data volumes.
  # --------------------------------------------------------------------------

  tr_bt <- rbindlist(tr_bt, use.names = TRUE, fill = TRUE)
  tr_fc <- rbindlist(tr_fc, use.names = TRUE, fill = TRUE)
  hold <- rbindlist(hold, use.names = TRUE, fill = TRUE)

  msg("------------------------------------------------------------")
  msg("CONSOLIDATED DATASETS")
  msg("------------------------------------------------------------")
  msg("Backtest training rows: ", format(nrow(tr_bt), big.mark = ","))
  msg("Forecast training rows: ", format(nrow(tr_fc), big.mark = ","))
  msg("Holdout rows loaded: ", format(nrow(hold), big.mark = ","))

  if (nrow(tr_bt) < 10000L) stop("Insufficient backtest training data")
  if (nrow(tr_fc) < 10000L) stop("Insufficient forecast training data")
  if (!nrow(hold)) stop("Holdout dataset is empty")

  bt_effective_start <- min(tr_bt$price_date, na.rm = TRUE)
  bt_effective_end <- max(tr_bt$price_date, na.rm = TRUE)
  fc_effective_start <- min(tr_fc$price_date, na.rm = TRUE)
  fc_effective_end <- max(tr_fc$price_date, na.rm = TRUE)

  msg("Backtest sample dates: ", bt_effective_start, " -> ", bt_effective_end)
  msg("Forecast sample dates: ", fc_effective_start, " -> ", fc_effective_end)

  # tr_bt[, price_date := NULL]
  # tr_fc[, price_date := NULL]

  # --------------------------------------------------------------------------
  # Inspect and winsorize training targets only.
  # --------------------------------------------------------------------------

  msg("------------------------------------------------------------")
  msg("TARGET DIAGNOSTICS")
  msg("------------------------------------------------------------")

  for (target in target_cols) {
    trace_target_distribution(tr_bt, target, "backtest")
    trace_target_distribution(tr_fc, target, "forecast")
  }

  msg("------------------------------------------------------------")
  msg("TRAINING-ONLY TARGET WINSORIZATION")
  msg("------------------------------------------------------------")

  limits_bt <- list()
  limits_fc <- list()

  for (target in target_cols) {
    limits_bt[[target]] <- winsorize_training_target(
      tr_bt, target, winsor_low, winsor_high, "backtest"
    )
    limits_fc[[target]] <- winsorize_training_target(
      tr_fc, target, winsor_low, winsor_high, "forecast"
    )
  }

  # --------------------------------------------------------------------------
  # Train backtest and forecast model bundles.
  # --------------------------------------------------------------------------

  msg("------------------------------------------------------------")
  msg("TRAINING BACKTEST MODELS")
  msg("------------------------------------------------------------")

  stage_start <- Sys.time()
  bundle_bt <- fit_bundle(tr_bt)
  msg("Backtest training time: ",
      round(as.numeric(difftime(Sys.time(), stage_start, units = "mins")), 3),
      " minutes")

  rm(tr_bt)
  gc(FALSE)

  msg("------------------------------------------------------------")
  msg("TRAINING FORECAST MODELS")
  msg("------------------------------------------------------------")

  stage_start <- Sys.time()
  bundle_fc <- fit_bundle(tr_fc)
  msg("Forecast training time: ",
      round(as.numeric(difftime(Sys.time(), stage_start, units = "mins")), 3),
      " minutes")

  rm(tr_fc)
  gc(FALSE)

  # Store experiment configuration with preprocessing metadata.
  bundle_bt$prep$winsor_limits <- limits_bt
  bundle_fc$prep$winsor_limits <- limits_fc

  for (bundle_name in c("bundle_bt", "bundle_fc")) {
    bundle <- get(bundle_name)
    bundle$prep$sampling_method <- "temporal_mixed"
    bundle$prep$rows_per_instrument <- n_train_per_inst
    bundle$prep$recent_share <- recent_share
    bundle$prep$holdout_every_h5 <- holdout_every_h5
    bundle$prep$holdout_every_h60 <- holdout_every_h60
    assign(bundle_name, bundle)
  }

  # ==========================================================================
  # OUT-OF-SAMPLE METRICS
  # ==========================================================================

  msg("------------------------------------------------------------")
  msg("OUT-OF-SAMPLE MODEL EVALUATION")
  msg("------------------------------------------------------------")

  metric_rows <- list()
  metric_counter <- 0L
  fold_rows <- list()
  fold_counter <- 0L

  for (h in horizons) {
    h_dates <- holdout_dates[[as.character(h)]]
    px_col <- paste0("fwd_px_", h)
    # Cada horizonte debe tener una frecuencia configurada expresamente; evitamos
	# tratar automáticamente cualquier horizonte desconocido como si fuera H60.
	hold_every <- switch(as.character(h),"5"=holdout_every_h5,"60"=holdout_every_h60,stop("Unsupported holdout horizon: H",h))
	    # Fallamos con un mensaje claro si no existen fechas para este horizonte.
    if(is.null(h_dates)||!length(h_dates)) stop("No holdout dates configured for horizon H",h)
    msg("Preparing H",h," evaluation | holdout dates=",length(h_dates)," | sampling every ",hold_every," representative sessions")
	
    evaluation <- hold[
      price_date %in% h_dates &
      is.finite(get(px_col)) &
      is.finite(adj_close) &
      adj_close > 0
    ]

    if (!nrow(evaluation)) stop("No holdout observations for H", h)

    msg("Evaluating H", h,
        " | dates=", length(h_dates),
        " | observations=", format(nrow(evaluation), big.mark = ","))

    scores <- score_bundle(evaluation, h, bundle_bt)
    base_price <- as.numeric(evaluation$adj_close)
    actual_price <- as.numeric(evaluation[[px_col]])
    actual_return <- actual_price / base_price - 1
    actual_lr <- suppressWarnings(log1p(actual_return))

    invalid <- !is.finite(base_price) | base_price <= 0 |
               !is.finite(actual_price) | actual_price <= 0 |
               !is.finite(actual_return) | actual_return <= -1 |
               !is.finite(actual_lr)

    actual_price[invalid] <- NA_real_
    actual_return[invalid] <- NA_real_
    actual_lr[invalid] <- NA_real_

    # Evaluamos uno por uno todos los modelos disponibles para este horizonte.
    for(model in model_names){
      lr_col <- paste0("lr_",model); p_col <- paste0("p_",model)
      if(!lr_col %in% names(scores)){msg("WARNING: missing score column ",lr_col," | model skipped");next}

      # Recuperamos el log-return predicho y lo convertimos a rentabilidad simple.
      predicted_lr <- as.numeric(scores[[lr_col]]); predicted_lr[!is.finite(predicted_lr)] <- NA_real_
      predicted_return <- suppressWarnings(expm1(predicted_lr)); predicted_return[!is.finite(predicted_return)] <- NA_real_

      # Algunos modelos pueden no proporcionar probabilidad; en ese caso se guarda NA.
      probability <- if(p_col %in% names(scores)) as.numeric(scores[[p_col]]) else rep(NA_real_,nrow(evaluation))
      probability[!is.finite(probability)] <- NA_real_

      # Creamos y guardamos la fila completa de métricas del modelo actual.
      metric_counter <- metric_counter+1L
      metric_rows[[metric_counter]] <- calculate_metric_row(
        model_set_id=model_set_id,model_name=model,horizon=h,
        predicted_lr=predicted_lr,predicted_return=predicted_return,
        predicted_probability=probability,base_price=base_price,
        actual_price=actual_price,actual_lr=actual_lr,actual_return=actual_return,
        evaluation_start=bt_start,evaluation_end=max_date,
        holdout_every_value=hold_every
      )

      # Traza resumida para comparar el modelo inmediatamente durante la ejecución.
      current <- metric_rows[[metric_counter]]
      msg("  ",model,
          " | rows=",format(current$observations,big.mark=","),
          " | coverage=",round(current$coverage,4),
          " | dir=",round(current$directional_accuracy,4),
          " | balanced=",round(current$balanced_accuracy,4),
          " | MCC=",round(current$mcc,4),
          " | AUC=",round(current$roc_auc,4),
          " | Spearman=",round(current$spearman_return,4),
          " | MAE=",round(current$mae_return,6))
    }

    # Baseline creado UNA SOLA VEZ por horizonte, después de evaluar los modelos.
    # Epsilon mantiene la dirección siempre alcista sin fingir un log-return de 1.
    baseline_positive_epsilon <- .Machine$double.eps
    metric_counter <- metric_counter+1L
    metric_rows[[metric_counter]] <- calculate_metric_row(
      model_set_id=model_set_id,model_name="baseline_zero_return_always_up",horizon=h,
      predicted_lr=rep(baseline_positive_epsilon,nrow(evaluation)),
      predicted_return=rep(0,nrow(evaluation)),
      predicted_probability=rep(1,nrow(evaluation)),
      base_price=base_price,actual_price=actual_price,actual_lr=actual_lr,
      actual_return=actual_return,evaluation_start=bt_start,evaluation_end=max_date,
      holdout_every_value=hold_every
    )

    # Mostramos también el baseline para compararlo con los modelos reales.
    current_baseline <- metric_rows[[metric_counter]]
    msg("  baseline_zero_return_always_up",
        " | rows=",format(current_baseline$observations,big.mark=","),
        " | coverage=",round(current_baseline$coverage,4),
        " | dir=",round(current_baseline$directional_accuracy,4),
        " | balanced=",round(current_baseline$balanced_accuracy,4),
        " | MCC=",round(current_baseline$mcc,4),
        " | AUC=",round(current_baseline$roc_auc,4),
        " | Spearman=",round(current_baseline$spearman_return,4),
        " | MAE=",round(current_baseline$mae_return,6))

    # ------------------------------------------------------------------------
    # TEMPORAL STABILITY: CONTIGUOUS FOLDS WITHIN THE UNTOUCHED HOLDOUT
    # ------------------------------------------------------------------------
    fold_definition <- make_stability_folds(evaluation$price_date, stability_folds, stability_min_dates)
    if(nrow(fold_definition)){
      msg("  H",h," temporal stability folds: ",nrow(fold_definition))
      for(fi in seq_len(nrow(fold_definition))){
        fold_dates <- fold_definition$dates[[fi]]
        idx <- evaluation$price_date %in% fold_dates
        if(!any(idx)) next
        for(model in model_names){
          lr_col <- paste0("lr_",model); p_col <- paste0("p_",model)
          if(!lr_col %in% names(scores)) next
          fold_lr <- as.numeric(scores[[lr_col]][idx]); fold_lr[!is.finite(fold_lr)] <- NA_real_
          fold_return <- suppressWarnings(expm1(fold_lr)); fold_return[!is.finite(fold_return)] <- NA_real_
          fold_probability <- if(p_col %in% names(scores)) as.numeric(scores[[p_col]][idx]) else rep(NA_real_,sum(idx))
          fold_probability[!is.finite(fold_probability)] <- NA_real_
          fold_metric <- calculate_metric_row(
            model_set_id=model_set_id,model_name=model,horizon=h,
            predicted_lr=fold_lr,predicted_return=fold_return,
            predicted_probability=fold_probability,base_price=base_price[idx],
            actual_price=actual_price[idx],actual_lr=actual_lr[idx],actual_return=actual_return[idx],
            evaluation_start=min(fold_dates),evaluation_end=max(fold_dates),
            holdout_every_value=hold_every
          )
          fold_counter <- fold_counter+1L
          fold_rows[[fold_counter]] <- fold_metric[, .(
            run_id,fold_id=as.integer(fi),model_name,horizon_sessions,
            fold_start=as.Date(min(fold_dates)),fold_end=as.Date(max(fold_dates)),observations,
            directional_accuracy,balanced_accuracy,mcc,roc_auc,brier_score,spearman_return,
            mae_return,rmse_return,r2_return,top_decile_return_mean,top_decile_hit_rate,
            positive_class_rate,predicted_positive_rate,coverage
          )]
        }
        baseline_lr <- rep(.Machine$double.eps,sum(idx))
        baseline_metric <- calculate_metric_row(
          model_set_id=model_set_id,model_name="baseline_zero_return_always_up",horizon=h,
          predicted_lr=baseline_lr,predicted_return=rep(0,sum(idx)),
          predicted_probability=rep(1,sum(idx)),base_price=base_price[idx],
          actual_price=actual_price[idx],actual_lr=actual_lr[idx],actual_return=actual_return[idx],
          evaluation_start=min(fold_dates),evaluation_end=max(fold_dates),
          holdout_every_value=hold_every
        )
        fold_counter <- fold_counter+1L
        fold_rows[[fold_counter]] <- baseline_metric[, .(
          run_id,fold_id=as.integer(fi),model_name,horizon_sessions,
          fold_start=as.Date(min(fold_dates)),fold_end=as.Date(max(fold_dates)),observations,
          directional_accuracy,balanced_accuracy,mcc,roc_auc,brier_score,spearman_return,
          mae_return,rmse_return,r2_return,top_decile_return_mean,top_decile_hit_rate,
          positive_class_rate,predicted_positive_rate,coverage
        )]
      }
    }else msg("  WARNING: insufficient dates to build temporal stability folds for H",h)

    # Liberamos objetos temporales del horizonte antes de pasar al siguiente.
    rm(evaluation,scores,base_price,actual_price,actual_return,actual_lr,invalid)
    gc(FALSE)
  }

  metrics <- rbindlist(metric_rows, use.names = TRUE, fill = TRUE)
  fold_metrics <- rbindlist(fold_rows, use.names = TRUE, fill = TRUE)
  if(!nrow(fold_metrics)) stop("No temporal stability fold metrics were produced")

  baseline_folds <- fold_metrics[model_name=="baseline_zero_return_always_up",
    .(horizon_sessions,fold_id,baseline_balanced=balanced_accuracy)]
  fold_metrics <- merge(fold_metrics,baseline_folds,by=c("horizon_sessions","fold_id"),all.x=TRUE,sort=FALSE)
  fold_metrics[,beats_baseline_balanced:=is.finite(balanced_accuracy)&is.finite(baseline_balanced)&balanced_accuracy>baseline_balanced]

  stability_summary <- fold_metrics[model_name!="baseline_zero_return_always_up", .(
    folds=.N,
    balanced_mean=mean(balanced_accuracy,na.rm=TRUE),
    balanced_sd=sd(balanced_accuracy,na.rm=TRUE),
    balanced_worst=min(balanced_accuracy,na.rm=TRUE),
    mcc_mean=mean(mcc,na.rm=TRUE),
    auc_mean=mean(roc_auc,na.rm=TRUE),
    spearman_mean=mean(spearman_return,na.rm=TRUE),
    spearman_sd=sd(spearman_return,na.rm=TRUE),
    top10_return_mean=mean(top_decile_return_mean,na.rm=TRUE),
    top10_hit_mean=mean(top_decile_hit_rate,na.rm=TRUE),
    pct_folds_above_baseline=mean(beats_baseline_balanced,na.rm=TRUE)
  ),by=.(horizon_sessions,model_name)]
  msg("============================================================")
  msg("TEMPORAL STABILITY SUMMARY (FIXED BACKTEST BUNDLE)")
  msg("============================================================")
  print(stability_summary[order(horizon_sessions,-balanced_mean)])

  msg("============================================================")
  msg("EXTENDED MODEL METRICS")
  msg("============================================================")

  print(metrics[
    order(horizon_sessions, -balanced_accuracy),
    .(
      model_name, horizon_sessions, observations,
      mae = round(mae_return, 6),
      median_ae = round(median_ae_return, 6),
      rmse = round(rmse_return, 6),
      r2 = round(r2_return, 6),
      dir_acc = round(directional_accuracy, 6),
      balanced_acc = round(balanced_accuracy, 6),
      precision_up = round(precision_up, 6),
      recall_up = round(recall_up, 6),
      f1_up = round(f1_up, 6),
      mcc = round(mcc, 6),
      auc = round(roc_auc, 6),
      brier = round(brier_score, 6),
      spearman = round(spearman_return, 6),
      top10_return = round(top_decile_return_mean, 6),
      top10_hit = round(top_decile_hit_rate, 6)
    )
  ])

  # ==========================================================================
  # SERIALIZE MODEL BUNDLES
  # ==========================================================================

  rows_of <- function(bundle, purpose, train_start, train_end) {
    prep <- c(bundle$prep, list(
      model_set_id = model_set_id,
      purpose = purpose,
      train_start = train_start,
      train_end = train_end,
      max_date_at_training = max_date
    ))

    preprocessing <- data.table(
      model_set_id = model_set_id,
      purpose = purpose,
      horizon_sessions = 0L,
      model_name = "preprocessing",
      train_start = train_start,
      train_end = train_end,
      training_samples = bundle$prep$n_train,
      model_blob = blob::blob(serialize(prep, NULL))
    )

    models <- rbindlist(
      lapply(horizons, function(h) {
        rbindlist(
          lapply(base_models, function(name) {
            data.table(
              model_set_id = model_set_id,
              purpose = purpose,
              horizon_sessions = h,
              model_name = name,
              train_start = train_start,
              train_end = train_end,
              training_samples = bundle$prep$n_train,
              model_blob = blob::blob(
                pack_model(bundle$models[[as.character(h)]][[name]], name)
              )
            )
          }),
          use.names = TRUE,
          fill = TRUE
        )
      }),
      use.names = TRUE,
      fill = TRUE
    )

    rbind(preprocessing, models, use.names = TRUE, fill = TRUE)
  }

  stored <- rbind(
    rows_of(bundle_bt, "backtest", bt_effective_start, bt_effective_end),
    rows_of(bundle_fc, "forecast", fc_effective_start, fc_effective_end),
    use.names = TRUE,
    fill = TRUE
  )

  # ==========================================================================
  # ATOMIC DATABASE WRITE
  # ==========================================================================

  msg("------------------------------------------------------------")
  msg("DATABASE TRANSACTION")
  msg("------------------------------------------------------------")
  msg("Models to store: ", nrow(stored))
  msg("Metrics to store: ", nrow(metrics))
  msg("Temporal stability fold rows to store: ",nrow(fold_metrics))
  msg("Previous metric experiments will be preserved")

  DBI::dbExecute(con, "
    CREATE TABLE IF NOT EXISTS yahoo_finance.model_evaluation_folds (
      run_id text NOT NULL, fold_id integer NOT NULL, model_name text NOT NULL,
      horizon_sessions integer NOT NULL, fold_start date NOT NULL, fold_end date NOT NULL,
      observations double precision, directional_accuracy double precision,
      balanced_accuracy double precision, mcc double precision, roc_auc double precision,
      brier_score double precision, spearman_return double precision, mae_return double precision,
      rmse_return double precision, r2_return double precision,
      top_decile_return_mean double precision, top_decile_hit_rate double precision,
      positive_class_rate double precision, predicted_positive_rate double precision,
      coverage double precision, baseline_balanced double precision,
      beats_baseline_balanced boolean, created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY(run_id,fold_id,model_name,horizon_sessions)
    )")
  DBI::dbExecute(con,"CREATE INDEX IF NOT EXISTS model_evaluation_folds_run_idx ON yahoo_finance.model_evaluation_folds(run_id,horizon_sessions,model_name)")

  DBI::dbBegin(con)

  tryCatch({
    # trained_models contains only the latest operational bundle.
    DBI::dbExecute(con, "TRUNCATE TABLE yahoo_finance.trained_models")

    # Protect against retrying exactly the same run_id.
    DBI::dbExecute(
      con,
      "DELETE FROM yahoo_finance.model_evaluation_metrics WHERE run_id = $1",
      params = list(model_set_id)
    )

    msg("Appending trained models with PostgreSQL COPY")
    DBI::dbAppendTable(con, tbl("trained_models"), stored, copy = TRUE)

    msg("Appending extended evaluation metrics with PostgreSQL COPY")
    DBI::dbAppendTable(con, tbl("model_evaluation_metrics"), metrics, copy = TRUE)

    DBI::dbExecute(con,"DELETE FROM yahoo_finance.model_evaluation_folds WHERE run_id=$1",params=list(model_set_id))
    msg("Appending temporal stability fold metrics with PostgreSQL COPY")
    DBI::dbAppendTable(con,tbl("model_evaluation_folds"),fold_metrics,copy=TRUE)

    DBI::dbCommit(con)
    msg("Database transaction committed successfully")
  }, error = function(e) {
    try(DBI::dbRollback(con), silent = TRUE)
    stop("Database write failed and rolled back: ",
         conditionMessage(e), call. = FALSE)
  })

  # ==========================================================================
  # FINAL DATABASE VALIDATION
  # ==========================================================================

  msg("============================================================")
  msg("STORED MODEL SUMMARY")
  msg("============================================================")

  print(DBI::dbGetQuery(con, "
    SELECT purpose, horizon_sessions, COUNT(*) AS models,
           pg_size_pretty(SUM(octet_length(model_blob))::bigint) AS size
    FROM yahoo_finance.trained_models
    GROUP BY purpose, horizon_sessions
    ORDER BY purpose, horizon_sessions
  "))

  msg("============================================================")
  msg("STORED METRIC SUMMARY")
  msg("============================================================")

  print(DBI::dbGetQuery(
    con,
    "
    SELECT run_id, horizon_sessions, COUNT(*) AS models,
           ROUND(MAX(directional_accuracy)::numeric, 6) AS best_directional,
           ROUND(MAX(balanced_accuracy)::numeric, 6) AS best_balanced,
           ROUND(MAX(mcc)::numeric, 6) AS best_mcc,
           ROUND(MAX(roc_auc)::numeric, 6) AS best_auc,
           ROUND(MIN(brier_score)::numeric, 6) AS best_brier,
           ROUND(MAX(spearman_return)::numeric, 6) AS best_spearman,
           ROUND(MAX(top_decile_return_mean)::numeric, 6) AS best_top10_return,
           ROUND(MIN(mae_return)::numeric, 6) AS best_mae,
           ROUND(MAX(r2_return)::numeric, 6) AS best_r2
    FROM yahoo_finance.model_evaluation_metrics
    WHERE run_id = $1
    GROUP BY run_id, horizon_sessions
    ORDER BY horizon_sessions
    ",
    params = list(model_set_id)
  ))

  total_minutes <- as.numeric(difftime(Sys.time(), start_time, units = "mins"))

  msg("============================================================")
  msg("TRAINING COMPLETED")
  msg("============================================================")
  msg("Model set: ", model_set_id)
  msg("Instruments: ", format(nrow(instruments), big.mark = ","))
  msg("Backtest dates: ", bt_effective_start, " -> ", bt_effective_end)
  msg("Forecast dates: ", fc_effective_start, " -> ", fc_effective_end)
  msg("Models stored: ", nrow(stored))
  msg("Metrics stored: ", nrow(metrics))
  msg("Temporal stability fold rows stored: ",nrow(fold_metrics))
  msg("Total execution time: ", round(total_minutes, 2), " minutes")

  invisible(model_set_id)
}

# ============================================================================
# EXECUTION AND SAFE DISCONNECTION
# ============================================================================

tryCatch(
  run_training(),
  error = function(e) {
    msg("FATAL TRAINING ERROR: ", conditionMessage(e))
    stop(e)
  },
  finally = {
    if (DBI::dbIsValid(con)) {
      DBI::dbDisconnect(con)
      msg("Database connection closed")
    }
  }
)
