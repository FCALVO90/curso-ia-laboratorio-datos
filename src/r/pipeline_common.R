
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
.audit_trace_file <- "pipeline_common.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# SHARED CODE: TRAIN -> STORE -> PREDICT PIPELINE - V3.3 HYBRID
# ============================================================================
# Used by:
#   train_and_store_models.R
#   predict_from_stored_models.R
#   build_portfolio_simulations.R
#
# Feature modes:
#   PIPELINE_FEATURE_SET=legacy    -> 13 original features
#   PIPELINE_FEATURE_SET=enriched  -> 19 features for H5 and H60
#   PIPELINE_FEATURE_SET=hybrid    -> H5 legacy (13), H60 enriched (19)
#
# Enriched features:
#   market_return_5, market_return_20, market_return_60,
#   market_volatility_20, market_volatility_60, relative_strength_60
#
# IMPORTANT:
#   - All market features use only present/past information.
#   - Market context is calculated for the complete filtered currency universe,
#     not independently inside extraction chunks.
#   - instrument_id remains integer64 to avoid PostgreSQL BIGINT precision loss.
# ============================================================================

suppressPackageStartupMessages({
  library(DBI)
  library(RPostgres)
  library(data.table)
  library(randomForest)
  library(xgboost)
  library(nnet)
  library(bit64)
})

# ============================================================================
# LOGGING + DYNAMIC PROJECT LOCATION
# ============================================================================
msg <- function(...) message(format(Sys.time(), "%H:%M:%S"), " ", ...)
home_dir <- Sys.getenv("HOME")
if (!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir_candidate <- file.path(home_dir, "curso_ia")
if (!dir.exists(base_dir_candidate)) stop("Project directory not found: ", base_dir_candidate)
base_dir <- normalizePath(base_dir_candidate, mustWork=TRUE)
msg("Shared pipeline loaded | project=", base_dir)

# ============================================================================
# POSTGRESQL CONNECTION
# ============================================================================
db_connect <- function(){
  env_file <- file.path(base_dir, ".env.credentials")
  msg("Reading PostgreSQL credentials: ", env_file)
  if (!file.exists(env_file)) stop(".env.credentials not found at ", env_file)

  lines <- trimws(readLines(env_file, warn=FALSE, encoding="UTF-8"))
  lines <- lines[nzchar(lines) & !grepl("^\\s*#", lines)]
  lines <- sub("^\\s*export\\s+", "", lines)
  lines <- lines[grepl("=", lines, fixed=TRUE)]
  if (!length(lines)) stop(".env.credentials contains no valid KEY=VALUE entries")

  keys <- trimws(sub("=.*$", "", lines))
  values <- trimws(sub("^[^=]*=", "", lines))
  values <- sub('^"(.*)"$', "\\1", values)
  values <- sub("^'(.*)'$", "\\1", values)
  env <- as.list(stats::setNames(values, keys))

  required <- c("PGHOST", "PGPORT", "PGDATABASE", "PGUSER", "PGPASSWORD")
  missing <- required[!required %in% names(env)]
  present <- intersect(required, names(env))
  empty <- present[vapply(env[present], function(x){
    is.null(x) || is.na(x) || !nzchar(trimws(as.character(x)))
  }, logical(1))]
  invalid <- unique(c(missing, empty))
  if (length(invalid)) stop("Missing or empty PostgreSQL credentials: ", paste(invalid, collapse=", "))

  port <- suppressWarnings(as.integer(env[["PGPORT"]]))
  if (is.na(port) || port < 1L || port > 65535L) stop("PGPORT must be an integer between 1 and 65535")

  msg("Connecting to PostgreSQL | host=", env[["PGHOST"]], " | port=", port,
      " | database=", env[["PGDATABASE"]], " | user=", env[["PGUSER"]],
      " | password=[HIDDEN]")

  connection <- DBI::dbConnect(
    RPostgres::Postgres(),
    host=env[["PGHOST"]], port=port, dbname=env[["PGDATABASE"]],
    user=env[["PGUSER"]], password=env[["PGPASSWORD"]], connect_timeout=10
  )
  if (!DBI::dbIsValid(connection)) stop("PostgreSQL connection was created but is not valid")
  DBI::dbExecute(connection, "SET application_name = 'curso_ia_yfinance_pipeline'")
  msg("PostgreSQL connection established successfully")
  connection
}

tbl <- function(name) DBI::Id(schema="yahoo_finance", table=name)

# ============================================================================
# PIPELINE CONFIGURATION
# ============================================================================
horizons <- c(5L, 60L)
legacy_feature_cols <- c(
  "momentum_5", "momentum_20", "momentum_60",
  "volatility_20", "volatility_60", "rsi_14",
  "return_1", "range_pct", "gap_pct",
  "distance_sma_20", "distance_sma_60", "drawdown_60",
  "relative_volume_20"
)
market_feature_cols <- c(
  "market_return_5", "market_return_20", "market_return_60",
  "market_volatility_20", "market_volatility_60", "relative_strength_60"
)
feature_set <- tolower(trimws(Sys.getenv("PIPELINE_FEATURE_SET", "legacy")))
if (!feature_set %in% c("legacy", "enriched", "hybrid"))
  stop("PIPELINE_FEATURE_SET must be 'legacy', 'enriched' or 'hybrid'")
enriched_feature_cols <- c(legacy_feature_cols, market_feature_cols)
feature_cols_by_horizon <- list(
  "5"=if(feature_set == "enriched") enriched_feature_cols else legacy_feature_cols,
  "60"=if(feature_set == "legacy") legacy_feature_cols else enriched_feature_cols
)
# Union required by extraction/sampling code. Models use feature_cols_by_horizon.
feature_cols <- unique(unlist(feature_cols_by_horizon, use.names=FALSE))

base_models <- c("glm", "ols", "rf", "xgb", "nn")
model_names <- c(base_models, "ensemble")

history_start <- as.Date(Sys.getenv("PIPELINE_HISTORY_START", "2000-01-01"))
min_obs <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_MIN_OBS", "300")))
min_price <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MIN_PRICE", "1")))
backtest_days <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_BACKTEST_DAYS", "365")))
embargo_days <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_EMBARGO_DAYS", "90")))
forecast_steps <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_FORECAST_STEPS", "60")))
max_instruments <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_MAX_INSTRUMENTS", "0")))
# Monedas del universo. PIPELINE_CURRENCIES tiene prioridad y admite una lista
# separada por comas. PIPELINE_CURRENCY se conserva como compatibilidad V3.x.
currencies_env <- trimws(Sys.getenv("PIPELINE_CURRENCIES", ""))
legacy_currency_env <- trimws(Sys.getenv("PIPELINE_CURRENCY", ""))
if (!nzchar(currencies_env) && nzchar(legacy_currency_env)) currencies_env <- legacy_currency_env
currency_filters <- unique(toupper(trimws(strsplit(currencies_env, ",", fixed=TRUE)[[1]])))
currency_filters <- currency_filters[nzchar(currency_filters)]
currency_filter <- if (length(currency_filters) == 1L) currency_filters[[1L]] else paste(currency_filters, collapse=",")
base_currency <- toupper(trimws(Sys.getenv("PIPELINE_BASE_CURRENCY", "EUR")))
fx_enabled <- tolower(trimws(Sys.getenv("PIPELINE_FX_ENABLED", "false"))) %in% c("1", "true", "yes", "y")
exclude_complex_products <- tolower(trimws(Sys.getenv("PIPELINE_EXCLUDE_COMPLEX_PRODUCTS", "false"))) %in% c("1", "true", "yes", "y")
market_quality_mode <- tolower(trimws(Sys.getenv("PIPELINE_MARKET_QUALITY_MODE", "legacy")))
if (!market_quality_mode %in% c("legacy", "diagnostic", "clean_v1")) stop("PIPELINE_MARKET_QUALITY_MODE must be legacy, diagnostic or clean_v1")
market_quality_window <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_MARKET_QUALITY_WINDOW", "60")))
market_quality_min_ohlc_rate <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MARKET_QUALITY_MIN_OHLC_RATE", "0.90")))
market_quality_min_volume_rate <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MARKET_QUALITY_MIN_VOLUME_RATE", "0.50")))
market_quality_min_change_rate <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MARKET_QUALITY_MIN_CHANGE_RATE", "0.50")))
market_quality_max_extreme_returns <- suppressWarnings(as.integer(Sys.getenv("PIPELINE_MARKET_QUALITY_MAX_EXTREME_RETURNS", "2")))
market_quality_extreme_log_return <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MARKET_QUALITY_EXTREME_LOG_RETURN", as.character(log(2)))))
market_quality_change_epsilon <- suppressWarnings(as.numeric(Sys.getenv("PIPELINE_MARKET_QUALITY_CHANGE_EPSILON", "1e-12")))
market_quality_config <- list(version="clean_v1", window=market_quality_window, min_ohlc_rate=market_quality_min_ohlc_rate, min_volume_rate=market_quality_min_volume_rate, min_change_rate=market_quality_min_change_rate, max_extreme_returns=market_quality_max_extreme_returns, extreme_log_return=market_quality_extreme_log_return, change_epsilon=market_quality_change_epsilon, history_lag=1L)

if (is.na(history_start)) stop("PIPELINE_HISTORY_START is not a valid date")
if (is.na(min_obs) || min_obs < 60L) stop("PIPELINE_MIN_OBS must be >= 60")
if (is.na(min_price) || !is.finite(min_price) || min_price <= 0) stop("PIPELINE_MIN_PRICE must be > 0")
if (is.na(backtest_days) || backtest_days < 30L) stop("PIPELINE_BACKTEST_DAYS must be >= 30")
if (is.na(embargo_days) || embargo_days < 0L) stop("PIPELINE_EMBARGO_DAYS must be >= 0")
if (is.na(forecast_steps) || forecast_steps < 1L) stop("PIPELINE_FORECAST_STEPS must be >= 1")
if (is.na(max_instruments) || max_instruments < 0L) stop("PIPELINE_MAX_INSTRUMENTS must be >= 0")
if (is.na(market_quality_window) || market_quality_window < 20L) stop("PIPELINE_MARKET_QUALITY_WINDOW must be >= 20")
for (quality_rate_name in c("market_quality_min_ohlc_rate", "market_quality_min_volume_rate", "market_quality_min_change_rate")) {
  quality_rate_value <- get(quality_rate_name)
  if (is.na(quality_rate_value) || !is.finite(quality_rate_value) || quality_rate_value < 0 || quality_rate_value > 1) stop(quality_rate_name, " must be between 0 and 1")
}
if (is.na(market_quality_max_extreme_returns) || market_quality_max_extreme_returns < 0L) stop("PIPELINE_MARKET_QUALITY_MAX_EXTREME_RETURNS must be >= 0")
if (is.na(market_quality_extreme_log_return) || !is.finite(market_quality_extreme_log_return) || market_quality_extreme_log_return <= 0) stop("PIPELINE_MARKET_QUALITY_EXTREME_LOG_RETURN must be > 0")
if (is.na(market_quality_change_epsilon) || !is.finite(market_quality_change_epsilon) || market_quality_change_epsilon < 0) stop("PIPELINE_MARKET_QUALITY_CHANGE_EPSILON must be >= 0")
if (length(currency_filters) && any(!grepl("^[A-Z]{3}$", currency_filters)))
  stop("PIPELINE_CURRENCIES must be empty or contain comma-separated 3-letter currency codes")
if (!grepl("^[A-Z]{3}$", base_currency))
  stop("PIPELINE_BASE_CURRENCY must be a 3-letter currency code")

msg("Pipeline architecture | horizons=", paste(horizons, collapse=", "),
    " | base_models=", paste(base_models, collapse=", "),
    " | ensemble=TRUE | feature_set=", feature_set,
    " | features=", length(feature_cols))
msg("Universe configuration | history_start=", history_start,
    " | currencies=", if (length(currency_filters)) paste(currency_filters, collapse=",") else "ALL",
    " | base_currency=", base_currency, " | fx_enabled=", fx_enabled,
    " | min_obs=", min_obs, " | min_price=", min_price,
    " | max_instruments=", if (max_instruments > 0L) max_instruments else "ALL",
    " | exclude_complex_products=", exclude_complex_products)
msg("Temporal configuration | backtest_days=", backtest_days,
    " | embargo_days=", embargo_days, " | forecast_steps=", forecast_steps)
msg("Market quality | mode=", market_quality_mode, " | window=", market_quality_window,
    " | min_OHLC=", market_quality_min_ohlc_rate, " | min_volume=", market_quality_min_volume_rate,
    " | min_change=", market_quality_min_change_rate, " | max_extreme_returns=", market_quality_max_extreme_returns,
    " | extreme_abs_log_return=", round(market_quality_extreme_log_return,6), " | history_lag=1")

# ============================================================================
# FEATURES AND FORWARD TARGETS
# ============================================================================
roll_sd <- function(r, n){
  m <- frollmean(r, n)
  m2 <- frollmean(r*r, n)
  sqrt(pmax((m2-m*m)*n/(n-1), 0))
}

add_features <- function(x){
  if (!nrow(x)) return(x)
  setorder(x, instrument_id, price_date)

  x[, log_price := log(adj_close)]
  x[, ret := c(NA_real_, diff(log_price)), by=instrument_id]
  x[, return_1 := ret]

  x[, range_pct := fifelse(valid_ohlc & is.finite(close) & close > 0, (high-low)/close, NA_real_)]
  x[, previous_adj_close := shift(adj_close), by=instrument_id]
  x[, gap_pct := fifelse(
    valid_ohlc & is.finite(open) & open > 0 &
      is.finite(previous_adj_close) & previous_adj_close > 0,
    log(open/previous_adj_close), NA_real_
  )]

  x[, sma_20 := frollmean(adj_close, 20), by=instrument_id]
  x[, sma_60 := frollmean(adj_close, 60), by=instrument_id]
  x[, distance_sma_20 := fifelse(is.finite(sma_20) & sma_20 > 0, adj_close/sma_20-1, NA_real_)]
  x[, distance_sma_60 := fifelse(is.finite(sma_60) & sma_60 > 0, adj_close/sma_60-1, NA_real_)]
  x[, rolling_high_60 := frollmax(adj_close, 60), by=instrument_id]
  x[, drawdown_60 := fifelse(is.finite(rolling_high_60) & rolling_high_60 > 0,
                             adj_close/rolling_high_60-1, NA_real_)]

  x[, volume_20 := frollmean(as.numeric(volume), 20), by=instrument_id]
  x[, relative_volume_20 := fifelse(
    is.finite(volume) & volume >= 0 & is.finite(volume_20) & volume_20 > 0,
    as.numeric(volume)/volume_20, NA_real_
  )]

  x[, momentum_5 := frollmean(ret, 5), by=instrument_id]
  x[, momentum_20 := frollmean(ret, 20), by=instrument_id]
  x[, momentum_60 := frollmean(ret, 60), by=instrument_id]
  x[, volatility_20 := roll_sd(ret, 20), by=instrument_id]
  x[, volatility_60 := roll_sd(ret, 60), by=instrument_id]

  x[, `:=`(up=pmax(ret, 0), dn=pmax(-ret, 0))]
  x[, `:=`(au=frollmean(up, 14), ad=frollmean(dn, 14)), by=instrument_id]
  x[, rsi_14 := fifelse(is.finite(au+ad) & (au+ad) > 0, 100*au/(au+ad), 50)]

  x[, c("previous_adj_close", "sma_20", "sma_60", "rolling_high_60",
        "volume_20", "up", "dn", "au", "ad") := NULL]

  for (h in horizons){
    x[, (paste0("fwd_lr_", h)) := shift(log_price, h, type="lead")-log_price, by=instrument_id]
    x[, (paste0("fwd_px_", h)) := shift(adj_close, h, type="lead"), by=instrument_id]
    x[, (paste0("fwd_date_", h)) := shift(price_date, h, type="lead"), by=instrument_id]
  }
  x
}

# ============================================================================
# MARKET DATA QUALITY - CLEAN V1
# ============================================================================
# Eligibility only. All rolling statistics use t-60 ... t-1; no future target,
# future price or realized return participates in this gate.
add_market_quality <- function(x){
  if (!nrow(x)) return(x)
  setorder(x, instrument_id, price_date)
  x[, quality_eligible := TRUE]
  x[, quality_reason := "LEGACY_NOT_EVALUATED"]
  if (market_quality_mode == "legacy") return(x)
  required <- c("instrument_id","price_date","adj_close","valid_ohlc","positive_volume","ret")
  missing <- setdiff(required,names(x)); if(length(missing)) stop("add_market_quality(): missing columns: ",paste(missing,collapse=", "))
  window <- as.integer(market_quality_window)
  x[, quality_history_count := seq_len(.N)-1L, by=instrument_id]
  x[, quality_ohlc_rate := frollmean(shift(as.numeric(valid_ohlc),1L),window,align="right",na.rm=FALSE), by=instrument_id]
  x[, quality_volume_rate := frollmean(shift(as.numeric(positive_volume),1L),window,align="right",na.rm=FALSE), by=instrument_id]
  x[, quality_price_changed__ := as.numeric(is.finite(ret) & abs(ret)>market_quality_change_epsilon)]
  x[, quality_change_rate := frollmean(shift(quality_price_changed__,1L),window,align="right",na.rm=FALSE), by=instrument_id]
  x[, quality_extreme_return__ := as.numeric(is.finite(ret) & abs(ret)>market_quality_extreme_log_return)]
  x[, quality_extreme_count := frollsum(shift(quality_extreme_return__,1L),window,align="right",na.rm=FALSE), by=instrument_id]
  x[, quality_eligible := quality_history_count>=window & is.finite(quality_ohlc_rate) & quality_ohlc_rate>=market_quality_min_ohlc_rate & is.finite(quality_volume_rate) & quality_volume_rate>=market_quality_min_volume_rate & is.finite(quality_change_rate) & quality_change_rate>=market_quality_min_change_rate & is.finite(quality_extreme_count) & quality_extreme_count<=market_quality_max_extreme_returns]
  x[, quality_reason := fcase(
    quality_history_count<window,"INSUFFICIENT_HISTORY",
    !is.finite(quality_ohlc_rate)|quality_ohlc_rate<market_quality_min_ohlc_rate,"LOW_OHLC_COVERAGE",
    !is.finite(quality_volume_rate)|quality_volume_rate<market_quality_min_volume_rate,"LOW_VOLUME_COVERAGE",
    !is.finite(quality_change_rate)|quality_change_rate<market_quality_min_change_rate,"STALE_PRICE_HISTORY",
    !is.finite(quality_extreme_count)|quality_extreme_count>market_quality_max_extreme_returns,"EXCESS_HISTORICAL_JUMPS",
    default="OK")]
  x[, c("quality_price_changed__","quality_extreme_return__") := NULL]
  x
}
summarize_market_quality <- function(x,label="market data"){
  if(market_quality_mode=="legacy" || !nrow(x)) return(invisible(NULL))
  eligible <- sum(x$quality_eligible %in% TRUE)
  msg("Quality diagnostic | ",label," | rows=",format(nrow(x),big.mark=",")," | eligible=",format(eligible,big.mark=",")," (",round(100*eligible/max(1L,nrow(x)),2),"%) | rejected=",format(nrow(x)-eligible,big.mark=","))
  reasons <- x[quality_reason!="OK",.N,by=quality_reason][order(-N)]
  if(nrow(reasons)) msg("Quality reasons | ",label," | ",paste0(reasons$quality_reason,"=",format(reasons$N,big.mark=","),collapse=" | "))
  invisible(reasons)
}
quality_gate <- function(x){
  if(market_quality_mode!="clean_v1") return(rep(TRUE,nrow(x)))
  if(!"quality_eligible" %in% names(x)) stop("quality_gate(): quality_eligible is missing")
  !is.na(x$quality_eligible) & x$quality_eligible
}

# ============================================================================
# MARKET CONTEXT CACHE AND ENRICHED FEATURES
# ============================================================================
.market_context_cache <- new.env(parent=emptyenv())

currency_sql_condition <- function(column_name){
  if (!length(currency_filters)) return("")
  quoted <- paste(sprintf("'%s'", currency_filters), collapse=",")
  sprintf("AND UPPER(TRIM(%s)) IN (%s)", column_name, quoted)
}

market_context_cache_key <- function(from){
  paste(format(as.Date(from), "%Y-%m-%d"), paste(currency_filters, collapse=","), base_currency, fx_enabled, exclude_complex_products, sep="|")
}

load_market_context <- function(con, from){
  from <- as.Date(from)
  if(is.na(from)) stop("load_market_context(): invalid start date")
  warmup_from <- from - 120L
  key <- market_context_cache_key(warmup_from)
  if(exists(key,envir=.market_context_cache,inherits=FALSE)){
    msg(
      "Using cached market context | from=",warmup_from,
      " | currencies=",if(length(currency_filters)) paste(currency_filters, collapse=",") else "ALL"
    )
    return(copy(get(key,envir=.market_context_cache,inherits=FALSE)))
  }
  currency_sql <- currency_sql_condition("im.currency_code")
  complex_sql <- if(isTRUE(exclude_complex_products)){
    "
      AND NOT (
           COALESCE(im.long_name,'') ILIKE '%ETP%'
        OR COALESCE(im.long_name,'') ILIKE '%ETN%'
        OR COALESCE(im.long_name,'') ILIKE '%leverag%'
        OR COALESCE(im.long_name,'') ILIKE '%tracker%'
        OR COALESCE(im.long_name,'') ILIKE '%certificate%'
        OR COALESCE(im.long_name,'') ILIKE '%warrant%'
        OR COALESCE(im.long_name,'') ~* '[0-9]+x[[:space:]]+(long|short)'
      )
    "
  }else{
    ""
  }
  query <- sprintf(
    "
    WITH eligible_instruments AS (
      SELECT pb2.instrument_id
      FROM yahoo_finance.price_bar_daily pb2
      WHERE pb2.price_date >= DATE '%s'
        AND pb2.adj_close > 0
        AND EXISTS (
          SELECT 1
          FROM yahoo_finance.instrument_master im
          WHERE im.instrument_id = pb2.instrument_id
            AND im.is_active = TRUE
            AND im.quote_type = 'EQUITY'
            %s
            %s
        )
      GROUP BY pb2.instrument_id
      HAVING COUNT(*) >= %d
         AND (
           ARRAY_AGG(
             pb2.adj_close
             ORDER BY pb2.price_date DESC
           )
         )[1] >= %f
    )
    SELECT
      pb.instrument_id,
      pb.price_date,
      pb.adj_close
    FROM yahoo_finance.price_bar_daily pb
    JOIN eligible_instruments ei
      ON ei.instrument_id = pb.instrument_id
    WHERE pb.price_date >= DATE '%s'
      AND pb.adj_close > 0
    ORDER BY
      pb.instrument_id,
      pb.price_date
    ",
    format(history_start,"%Y-%m-%d"),
    currency_sql,
    complex_sql,
    min_obs,
    min_price,
    format(warmup_from,"%Y-%m-%d")
  )
  msg(
    "Loading market context | from=",warmup_from,
    " | currencies=",if(length(currency_filters)) paste(currency_filters, collapse=",") else "ALL"
  )
  raw <- as.data.table(DBI::dbGetQuery(con,query))
  if(!nrow(raw))
    stop("Market context query returned no rows")
  raw[,`:=`(
    instrument_id=bit64::as.integer64(instrument_id),
    price_date=as.Date(price_date),
    adj_close=as.numeric(adj_close)
  )]
  raw <- raw[
    !is.na(instrument_id)&
    !is.na(price_date)&
    is.finite(adj_close)&
    adj_close>0
  ]
  duplicated_market_prices <- raw[
    ,.N,
    by=.(instrument_id,price_date)
  ][N>1L]
  if(nrow(duplicated_market_prices)){
    print(head(duplicated_market_prices,20))
    stop(
      "Duplicated instrument/date rows detected ",
      "while building market context"
    )
  }
  setorder(raw,instrument_id,price_date)
  raw[
    ,
    market_component_return:=
      c(NA_real_,diff(log(adj_close))),
    by=instrument_id
  ]
  coverage_by_date <- raw[
    is.finite(market_component_return),
    .N,
    by=price_date
  ]
  if(!nrow(coverage_by_date))
    stop("No finite instrument returns available for market context")
  maximum_cross_section <- max(
    coverage_by_date$N,
    na.rm=TRUE
  )
  min_coverage <- max(
    10L,
    as.integer(floor(maximum_cross_section*0.25))
  )
  context <- raw[
    is.finite(market_component_return),
    .(
      market_return_1=mean(
        market_component_return,
        na.rm=TRUE
      ),
      market_instruments=uniqueN(instrument_id)
    ),
    by=price_date
  ]
  context <- context[
    market_instruments>=min_coverage
  ]
  setorder(context,price_date)
  if(nrow(context)<60L){
    stop(
      "Insufficient market-context dates after coverage filtering: ",
      nrow(context),
      " | maximum cross-section=",
      maximum_cross_section,
      " | minimum coverage=",
      min_coverage
    )
  }
  context[
    ,
    market_return_5:=
      frollsum(
        market_return_1,
        5L,
        align="right"
      )
  ]
  context[
    ,
    market_return_20:=
      frollsum(
        market_return_1,
        20L,
        align="right"
      )
  ]
  context[
    ,
    market_return_60:=
      frollsum(
        market_return_1,
        60L,
        align="right"
      )
  ]
  context[
    ,
    market_volatility_20:=
      roll_sd(
        market_return_1,
        20L
      )
  ]
  context[
    ,
    market_volatility_60:=
      roll_sd(
        market_return_1,
        60L
      )
  ]
  keep <- c(
    "price_date",
    market_feature_cols[
      market_feature_cols!="relative_strength_60"
    ],
    "market_instruments"
  )
  context <- context[,..keep]
  finite_coverage <- vapply(
    setdiff(
      market_feature_cols,
      "relative_strength_60"
    ),
    function(column){
      mean(is.finite(context[[column]]))
    },
    numeric(1)
  )
  if(any(finite_coverage<=0)){
    stop(
      "Market context contains feature columns without finite values: ",
      paste(
        names(finite_coverage)[finite_coverage<=0],
        collapse=", "
      )
    )
  }
  assign(
    key,
    copy(context),
    envir=.market_context_cache
  )
  msg(
    "Market context ready | rows=",
    format(nrow(context),big.mark=","),
    " | dates=",min(context$price_date),
    " -> ",max(context$price_date),
    " | maximum_cross_section=",maximum_cross_section,
    " | minimum_cross_section=",min_coverage
  )
  context
}

add_market_features <- function(prices, context){
  if (!nrow(prices)) return(prices)
  if (feature_set == "legacy") return(prices)
  required <- c("price_date", setdiff(market_feature_cols, "relative_strength_60"))
  missing <- setdiff(required, names(context))
  if (length(missing)) stop("Market context is missing columns: ", paste(missing, collapse=", "))

  prices <- merge(prices, context[, ..required], by="price_date", all.x=TRUE, sort=FALSE)
  setorder(prices, instrument_id, price_date)
  prices[, relative_strength_60 := momentum_60-market_return_60]

  coverage <- vapply(market_feature_cols, function(column){
    mean(is.finite(prices[[column]]))
  }, numeric(1))
  msg("Enriched feature coverage | ",
      paste0(names(coverage), "=", sprintf("%.2f%%", 100*coverage), collapse=" | "))
  prices
}

# ============================================================================
# DATA EXTRACTION: PRICES
# ============================================================================
load_prices <- function(con, ids, from){
  if (!length(ids)) return(data.table())

  id_values <- unique(trimws(as.character(ids)))
  id_values <- id_values[nzchar(id_values) & grepl("^[0-9]+$", id_values)]
  if (!length(id_values)) return(data.table())

  from <- as.Date(from)
  if (is.na(from)) stop("load_prices(): invalid start date")

  id_text <- paste(id_values, collapse=",")
  msg("Loading prices | instruments=", format(length(id_values), big.mark=","), " | from=", from)

  query <- sprintf(
    "SELECT instrument_id,price_date,open,high,low,close,adj_close,
            volume,dividends,stock_splits,capital_gains
       FROM yahoo_finance.price_bar_daily
      WHERE instrument_id IN (%s)
        AND price_date>=DATE '%s'
        AND adj_close>0
      ORDER BY instrument_id,price_date",
    id_text, format(from, "%Y-%m-%d")
  )

  prices <- as.data.table(DBI::dbGetQuery(con, query))
  if (!nrow(prices)){ msg("WARNING: no price rows returned"); return(prices) }

  prices[, `:=`(
    instrument_id=bit64::as.integer64(instrument_id),
    price_date=as.Date(price_date)
  )]

  numeric_cols <- c("open", "high", "low", "close", "adj_close", "volume",
                    "dividends", "stock_splits", "capital_gains")
  missing_numeric <- setdiff(numeric_cols, names(prices))
  if (length(missing_numeric)) stop("Price query is missing columns: ", paste(missing_numeric, collapse=", "))
  for (column in numeric_cols) set(prices, j=column, value=as.numeric(prices[[column]]))

  prices <- prices[!is.na(instrument_id) & !is.na(price_date) & is.finite(adj_close) & adj_close > 0]
  duplicated_prices <- prices[, .N, by=.(instrument_id, price_date)][N > 1L]
  if (nrow(duplicated_prices)){
    print(head(duplicated_prices, 20))
    stop("Duplicate instrument/date price rows detected")
  }

  prices[, valid_ohlc :=
    is.finite(open) & open > 0 & is.finite(high) & high > 0 &
    is.finite(low) & low > 0 & is.finite(close) & close > 0 &
    high >= low & high >= pmax(open, close) & low <= pmin(open, close)]
  prices[, positive_volume := is.finite(volume) & volume > 0]

  msg("Price rows loaded: ", format(nrow(prices), big.mark=","),
      " | instruments=", uniqueN(prices$instrument_id),
      " | dates=", min(prices$price_date), " -> ", max(prices$price_date),
      " | valid_OHLC=", round(mean(prices$valid_ohlc)*100, 2), "%",
      " | positive_volume=", round(mean(prices$positive_volume)*100, 2), "%")

  prices <- add_features(prices)
  prices <- add_market_quality(prices)
  if (feature_set %in% c("enriched", "hybrid")){
    context <- load_market_context(con, from)
    prices <- add_market_features(prices, context)
  }
  prices
}

# ============================================================================
# DATA EXTRACTION: INVESTMENT UNIVERSE
# ============================================================================
load_universe <- function(con){
  optional_filters <- character()

  currency_condition <- currency_sql_condition("im.currency_code")
  if (nzchar(currency_condition)) optional_filters <- c(optional_filters, currency_condition)

  if (isTRUE(exclude_complex_products)){
    optional_filters <- c(optional_filters, "
      AND NOT (
           COALESCE(im.long_name,'') ILIKE '%ETP%'
        OR COALESCE(im.long_name,'') ILIKE '%ETN%'
        OR COALESCE(im.long_name,'') ILIKE '%leverag%'
        OR COALESCE(im.long_name,'') ILIKE '%tracker%'
        OR COALESCE(im.long_name,'') ILIKE '%certificate%'
        OR COALESCE(im.long_name,'') ILIKE '%warrant%'
        OR COALESCE(im.long_name,'') ~* '[0-9]+x[[:space:]]+(long|short)'
      )")
  }

  query <- sprintf(
    "SELECT pb.instrument_id,im.symbol,im.quote_type AS instrument_type,
            im.exchange_code,im.region_code,im.currency_code
       FROM yahoo_finance.price_bar_daily pb
       JOIN yahoo_finance.instrument_master im USING(instrument_id)
      WHERE im.is_active=TRUE
        AND im.currency_code IS NOT NULL
        AND BTRIM(im.currency_code) <> ''
        AND UPPER(BTRIM(im.currency_code)) ~ '^[A-Z]{3}$'
        AND im.quote_type='EQUITY'
        AND pb.price_date>=DATE '%s'
        AND pb.adj_close>0
        %s
      GROUP BY pb.instrument_id,im.symbol,im.quote_type,im.exchange_code,
               im.region_code,im.currency_code
      HAVING COUNT(*)>=%d
         AND (ARRAY_AGG(pb.adj_close ORDER BY pb.price_date DESC))[1]>=%f
      ORDER BY pb.instrument_id",
    format(history_start, "%Y-%m-%d"), paste(optional_filters, collapse="\n"),
    min_obs, min_price
  )

  msg("Loading investment universe...")
  msg("Universe filters | history_start=", history_start,
      " | min_obs=", min_obs, " | min_price=", min_price,
      " | currencies=", if (length(currency_filters)) paste(currency_filters, collapse=",") else "ALL",
      " | base_currency=", base_currency, " | fx_enabled=", fx_enabled,
      " | exclude_complex_products=", exclude_complex_products)

  universe <- as.data.table(DBI::dbGetQuery(con, query))
  if (!nrow(universe)){
    msg("WARNING: investment universe is empty after quality filters")
    return(universe)
  }

  universe[, `:=`(
    instrument_id=bit64::as.integer64(instrument_id),
    symbol=as.character(symbol), instrument_type=as.character(instrument_type),
    exchange_code=as.character(exchange_code), region_code=as.character(region_code),
    currency_code=as.character(currency_code)
  )]

  if (anyNA(universe$instrument_id)) stop("Universe contains missing instrument identifiers")
  if (anyNA(universe$symbol) || any(!nzchar(universe$symbol))) stop("Universe contains missing symbols")
  if (anyDuplicated(universe$instrument_id)) stop("Universe contains duplicated instrument identifiers")
  universe[, currency_code := toupper(trimws(currency_code))]
  if (anyNA(universe$currency_code) || any(!grepl("^[A-Z]{3}$", universe$currency_code)))
    stop("Universe contains missing or invalid currency codes")
  if (length(currency_filters) && any(!universe$currency_code %in% currency_filters))
    stop("Universe contains currencies outside PIPELINE_CURRENCIES")

  msg("Universe after quality filters: ", format(nrow(universe), big.mark=","), " instruments")
  msg("Instrument type distribution: ", paste(capture.output(print(universe[, .N, by=instrument_type][order(-N)])), collapse=" | "))
  msg("Currency distribution: ", paste(capture.output(print(universe[, .N, by=currency_code][order(-N)])), collapse=" | "))
  msg("Exchange distribution: ", paste(capture.output(print(universe[, .N, by=exchange_code][order(-N)])), collapse=" | "))

  if (max_instruments > 0L && nrow(universe) > max_instruments){
    set.seed(42)
    universe <- universe[sample.int(.N, max_instruments)]
    setorder(universe, instrument_id)
    msg("Universe limited by PIPELINE_MAX_INSTRUMENTS=", max_instruments,
        " | selected instruments=", nrow(universe))
  } else {
    msg("PIPELINE_MAX_INSTRUMENTS: ", if (max_instruments > 0L) max_instruments else "ALL")
  }
  universe
}

# ============================================================================
# FX LAYER V4.0 - SAFE EUR BASE CONVERSION
# ============================================================================
# Purpose:
#   Shared and auditable FX functions for training, prediction, portfolios and
#   reports. This layer does not alter model targets automatically. Callers must
#   opt in explicitly, which preserves the current V3.3 behaviour.
#
# Source table:
#   yahoo_finance.fx_rates
#
# Stored quotation:
#   currency_to_eur = EUR received for one unit of the local currency.
#
# Temporal safety:
#   Every lookup is an as-of backward join. A row dated t can only use an FX
#   observation dated t or earlier. A future FX observation is never selected.
#
# Exact total return for an investor whose base currency is EUR:
#   (1 + local_return) * (1 + fx_return) - 1
# ============================================================================

.fx_cache <- new.env(parent=emptyenv())

normalise_currency_codes <- function(codes){
  codes <- unique(toupper(trimws(as.character(codes))))
  codes <- codes[nzchar(codes) & !is.na(codes)]
  invalid <- codes[!grepl("^[A-Z]{3}$", codes)]
  if(length(invalid)) stop("Invalid currency codes: ", paste(invalid, collapse=", "))
  codes
}

validate_fx_table <- function(con, currencies=c("EUR", "USD", "GBP"), max_lag_days=10L){
  currencies <- normalise_currency_codes(currencies)
  non_eur <- setdiff(currencies, "EUR")
  max_lag_days <- as.integer(max_lag_days)
  if(is.na(max_lag_days) || max_lag_days < 0L) stop("max_lag_days must be >= 0")

  exists <- DBI::dbExistsTable(con, DBI::Id(schema="yahoo_finance", table="fx_rates"))
  if(!exists) stop("Missing table yahoo_finance.fx_rates")

  required <- c("fecha", "moneda", "eur_to_currency", "currency_to_eur")
  fields <- DBI::dbListFields(con, DBI::Id(schema="yahoo_finance", table="fx_rates"))
  missing <- setdiff(required, fields)
  if(length(missing)) stop("fx_rates is missing columns: ", paste(missing, collapse=", "))

  if(!length(non_eur)){
    msg("FX validation ready | requested currencies=EUR | EUR factor=1")
    return(invisible(data.table(currency_code="EUR", observations=Inf,
                                first_date=as.Date(NA), last_date=Sys.Date(), lag_days=0L)))
  }

  currency_sql <- paste(DBI::dbQuoteString(con, non_eur), collapse=",")
  query <- paste0(
    "SELECT UPPER(TRIM(moneda)) AS currency_code, COUNT(*) AS observations, ",
    "MIN(fecha) AS first_date, MAX(fecha) AS last_date ",
    "FROM yahoo_finance.fx_rates ",
    "WHERE UPPER(TRIM(moneda)) IN (", currency_sql, ") ",
    "AND currency_to_eur > 0 ",
    "GROUP BY UPPER(TRIM(moneda)) ORDER BY 1"
  )
  coverage <- as.data.table(DBI::dbGetQuery(con, query))
  found <- if(nrow(coverage)) coverage$currency_code else character()
  absent <- setdiff(non_eur, found)
  if(length(absent)) stop("No valid FX observations for: ", paste(absent, collapse=", "))

  coverage[, `:=`(first_date=as.Date(first_date), last_date=as.Date(last_date))]
  coverage[, lag_days := as.integer(Sys.Date()-last_date)]
  stale <- coverage[lag_days > max_lag_days]
  if(nrow(stale)){
    stop("Stale FX coverage: ", paste0(stale$currency_code, "=", stale$last_date,
         " (", stale$lag_days, " days)", collapse="; "))
  }

  msg("FX table validated | currencies=", paste(currencies, collapse=","),
      " | non_EUR=", nrow(coverage),
      " | latest=", max(coverage$last_date),
      " | max_lag_days=", max_lag_days)
  invisible(coverage)
}

load_fx_rates <- function(con, currencies, from, to=Sys.Date(), warmup_days=10L,
                          use_cache=TRUE){
  currencies <- normalise_currency_codes(currencies)
  non_eur <- setdiff(currencies, "EUR")
  from <- as.Date(from); to <- as.Date(to); warmup_days <- as.integer(warmup_days)
  if(is.na(from) || is.na(to) || from > to) stop("load_fx_rates(): invalid date range")
  if(is.na(warmup_days) || warmup_days < 0L) stop("warmup_days must be >= 0")

  key <- paste(paste(sort(currencies), collapse=","), from, to, warmup_days, sep="|")
  if(isTRUE(use_cache) && exists(key, envir=.fx_cache, inherits=FALSE)){
    msg("Using cached FX rates | currencies=", paste(currencies, collapse=","),
        " | dates=", from, " -> ", to)
    return(copy(get(key, envir=.fx_cache, inherits=FALSE)))
  }

  fx <- data.table()
  if(length(non_eur)){
    currency_sql <- paste(DBI::dbQuoteString(con, non_eur), collapse=",")
    from_sql <- as.character(DBI::dbQuoteString(con, format(from-warmup_days, "%Y-%m-%d")))
    to_sql <- as.character(DBI::dbQuoteString(con, format(to, "%Y-%m-%d")))
    query <- paste0(
      "SELECT fecha AS fx_date, UPPER(TRIM(moneda)) AS currency_code, ",
      "currency_to_eur AS fx_to_eur ",
      "FROM yahoo_finance.fx_rates ",
      "WHERE UPPER(TRIM(moneda)) IN (", currency_sql, ") ",
      "AND fecha BETWEEN DATE ", from_sql, " AND DATE ", to_sql, " ",
      "AND currency_to_eur > 0 ORDER BY moneda, fecha"
    )
    fx <- as.data.table(DBI::dbGetQuery(con, query))
  }

  if(nrow(fx)){
    fx[, `:=`(fx_date=as.Date(fx_date), currency_code=as.character(currency_code),
              fx_to_eur=as.numeric(fx_to_eur))]
    fx <- fx[!is.na(fx_date) & is.finite(fx_to_eur) & fx_to_eur > 0]
  }

  eur <- data.table(fx_date=sort(unique(c(from-warmup_days, from, to))),
                    currency_code="EUR", fx_to_eur=1.0)
  fx <- rbindlist(list(fx, eur), use.names=TRUE, fill=TRUE)
  setorder(fx, currency_code, fx_date)
  fx <- unique(fx, by=c("currency_code", "fx_date"), fromLast=TRUE)

  missing <- setdiff(non_eur, unique(fx$currency_code))
  if(length(missing)) stop("No FX rows loaded for: ", paste(missing, collapse=", "))

  msg("FX rates loaded | rows=", format(nrow(fx), big.mark=","),
      " | currencies=", paste(sort(unique(fx$currency_code)), collapse=","),
      " | dates=", min(fx$fx_date), " -> ", max(fx$fx_date))

  if(isTRUE(use_cache)) assign(key, copy(fx), envir=.fx_cache)
  fx
}

attach_fx_asof <- function(
  data,
  fx,
  date_col="price_date",
  currency_col="currency_code",
  max_gap_days=10L
){

  # ==========================================================================
  # FX AS-OF JOIN V4.1
  # ==========================================================================
  #
  # MONEDA BASE EUR
  # ----------------
  # EUR no necesita cotización contra sí misma:
  #
  #     1 EUR = 1 EUR
  #
  # Por tanto, para cualquier observación denominada en EUR:
  #
  #     fx_date     = fecha solicitada
  #     fx_to_eur   = 1
  #     fx_gap_days = 0
  #
  # OTRAS MONEDAS
  # -------------
  # Para USD, GBP y cualquier otra moneda se busca el último tipo disponible:
  #
  #     fx_date <= fecha solicitada
  #
  # Nunca se utiliza una cotización futura.
  # ==========================================================================

  x <- as.data.table(copy(data))
  rates <- as.data.table(copy(fx))

  if(!nrow(x)){
    return(x)
  }

  max_gap_days <- suppressWarnings(
    as.integer(max_gap_days)
  )

  if(is.na(max_gap_days) || max_gap_days < 0L){
    stop(
      "attach_fx_asof(): max_gap_days must be >= 0"
    )
  }


  # --------------------------------------------------------------------------
  # VALIDAR COLUMNAS DE ENTRADA
  # --------------------------------------------------------------------------

  required_x <- c(
    date_col,
    currency_col
  )

  missing_x <- setdiff(
    required_x,
    names(x)
  )

  if(length(missing_x)){
    stop(
      "attach_fx_asof(): missing data columns: ",
      paste(missing_x,collapse=", ")
    )
  }

  required_fx <- c(
    "fx_date",
    "currency_code",
    "fx_to_eur"
  )

  missing_fx <- setdiff(
    required_fx,
    names(rates)
  )

  if(length(missing_fx)){
    stop(
      "attach_fx_asof(): missing FX columns: ",
      paste(missing_fx,collapse=", ")
    )
  }


  # --------------------------------------------------------------------------
  # PREPARAR OBSERVACIONES
  # --------------------------------------------------------------------------

  x[,fx_lookup_date__:=as.Date(
    get(date_col)
  )]

  x[,fx_currency__:=toupper(
    trimws(
      as.character(
        get(currency_col)
      )
    )
  )]

  x[,fx_row_id__:=seq_len(.N)]

  invalid_rows <- x[
    is.na(fx_lookup_date__) |
    is.na(fx_currency__) |
    !grepl("^[A-Z]{3}$",fx_currency__)
  ]

  if(nrow(invalid_rows)){
    stop(
      "attach_fx_asof(): invalid date/currency rows=",
      nrow(invalid_rows)
    )
  }


  # --------------------------------------------------------------------------
  # PREPARAR TIPOS FX
  # --------------------------------------------------------------------------

  rates[,`:=`(
    fx_date=as.Date(fx_date),

    currency_code=toupper(
      trimws(
        as.character(currency_code)
      )
    ),

    fx_to_eur=as.numeric(fx_to_eur)
  )]

  rates <- rates[
    !is.na(fx_date) &
    !is.na(currency_code) &
    grepl("^[A-Z]{3}$",currency_code) &
    is.finite(fx_to_eur) &
    fx_to_eur>0
  ]

  if(!nrow(rates)){
    stop(
      "attach_fx_asof(): FX table contains no usable rates"
    )
  }

  duplicated_rates <- rates[
    ,
    .N,
    by=.(currency_code,fx_date)
  ][N>1L]

  if(nrow(duplicated_rates)){
    print(
      head(
        duplicated_rates,
        20
      )
    )

    stop(
      "attach_fx_asof(): duplicated currency/date FX rates"
    )
  }


  # --------------------------------------------------------------------------
  # SEPARAR MONEDA BASE Y MONEDAS EXTRANJERAS
  # --------------------------------------------------------------------------

  base_lookup <- x[
    fx_currency__=="EUR",
    .(
      fx_row_id__,

      currency_code=fx_currency__,

      lookup_date=fx_lookup_date__,

      # EUR siempre tiene factor uno en la fecha exacta solicitada.
      fx_date=fx_lookup_date__,

      fx_to_eur=1.0,

      fx_gap_days=0L
    )
  ]

  foreign_lookup <- x[
    fx_currency__!="EUR",
    .(
      fx_row_id__,

      currency_code=fx_currency__,

      lookup_date=fx_lookup_date__
    )
  ]


  # --------------------------------------------------------------------------
  # ROLLING JOIN PARA USD, GBP Y OTRAS MONEDAS
  # --------------------------------------------------------------------------

  foreign_joined <- data.table(
    fx_row_id__=integer(),
    currency_code=character(),
    lookup_date=as.Date(character()),
    fx_date=as.Date(character()),
    fx_to_eur=numeric(),
    fx_gap_days=integer()
  )

  if(nrow(foreign_lookup)){

    foreign_currencies <- sort(
      unique(
        foreign_lookup$currency_code
      )
    )

    foreign_rates <- rates[
      currency_code %in% foreign_currencies &
      currency_code!="EUR"
    ]

    missing_currencies <- setdiff(
      foreign_currencies,
      unique(foreign_rates$currency_code)
    )

    if(length(missing_currencies)){
      stop(
        "attach_fx_asof(): no FX rates available for: ",
        paste(missing_currencies,collapse=", ")
      )
    }

    setkey(
      foreign_rates,
      currency_code,
      fx_date
    )

    # Rolling join hacia atrás:
    #
    #   último fx_date <= lookup_date
    #
    # lookup_date se conserva explícitamente mediante i.lookup_date.
    foreign_joined <- foreign_rates[
      foreign_lookup,

      on=.(
        currency_code,
        fx_date=lookup_date
      ),

      roll=Inf,

      .(
        fx_row_id__=i.fx_row_id__,

        currency_code=i.currency_code,

        lookup_date=i.lookup_date,

        fx_date=x.fx_date,

        fx_to_eur=x.fx_to_eur
      )
    ]

    foreign_joined[,fx_gap_days:=as.integer(
      lookup_date-fx_date
    )]


    # ------------------------------------------------------------------------
    # PROHIBIR LOOK-AHEAD
    # ------------------------------------------------------------------------

    future_rows <- foreign_joined[
      !is.na(fx_date) &
      fx_date>lookup_date
    ]

    if(nrow(future_rows)){
      print(
        head(
          future_rows,
          20
        )
      )

      stop(
        "attach_fx_asof(): FX look-ahead detected in ",
        nrow(future_rows),
        " rows"
      )
    }


    # ------------------------------------------------------------------------
    # LIMITAR ANTIGÜEDAD DEL TIPO OBSERVADO
    # ------------------------------------------------------------------------

    foreign_joined[
      is.na(fx_date) |
      !is.finite(fx_to_eur) |
      fx_to_eur<=0 |
      is.na(fx_gap_days) |
      fx_gap_days<0L |
      fx_gap_days>max_gap_days,

      `:=`(
        fx_date=as.Date(NA),
        fx_to_eur=NA_real_,
        fx_gap_days=NA_integer_
      )
    ]
  }


  # --------------------------------------------------------------------------
  # COMBINAR EUR Y DIVISAS EXTRANJERAS
  # --------------------------------------------------------------------------

  joined <- rbindlist(
    list(
      base_lookup,
      foreign_joined
    ),
    use.names=TRUE,
    fill=TRUE
  )

  if(nrow(joined)!=nrow(x)){
    stop(
      "attach_fx_asof(): row count changed during FX join | input=",
      nrow(x),
      " | output=",
      nrow(joined)
    )
  }

  if(anyDuplicated(joined$fx_row_id__)){
    stop(
      "attach_fx_asof(): duplicated row identifiers after FX join"
    )
  }

  setorder(
    joined,
    fx_row_id__
  )


  # --------------------------------------------------------------------------
  # ADJUNTAR RESULTADO AL DATASET ORIGINAL
  # --------------------------------------------------------------------------

  x[
    joined,

    on=.(fx_row_id__),

    `:=`(
      fx_date=i.fx_date,
      fx_to_eur=i.fx_to_eur,
      fx_gap_days=i.fx_gap_days
    )
  ]

  setorder(
    x,
    fx_row_id__
  )


  # --------------------------------------------------------------------------
  # VALIDACIONES FINALES
  # --------------------------------------------------------------------------

  observation_dates <- as.Date(
    x[[date_col]]
  )

  missing_rates <- x[
    is.na(fx_date) |
    !is.finite(fx_to_eur) |
    fx_to_eur<=0 |
    is.na(fx_gap_days),
    .N
  ]

  if(missing_rates){
    missing_summary <- x[
      is.na(fx_date) |
      !is.finite(fx_to_eur) |
      fx_to_eur<=0 |
      is.na(fx_gap_days),

      .N,

      by=.(currency=fx_currency__)
    ][order(-N)]

    print(missing_summary)

    stop(
      "attach_fx_asof(): rows without safe backward FX rate=",
      missing_rates
    )
  }

  if(any(
    !is.na(x$fx_date) &
    x$fx_date>observation_dates
  )){
    stop(
      "attach_fx_asof(): final temporal validation detected future FX"
    )
  }


  # EUR debe mantener exactamente el factor 1, fecha solicitada y gap 0.
  eur_invalid <- x[
    fx_currency__=="EUR" &
    (
      abs(fx_to_eur-1)>1e-12 |
      fx_date!=fx_lookup_date__ |
      fx_gap_days!=0L
    )
  ]

  if(nrow(eur_invalid)){
    print(
      head(
        eur_invalid,
        20
      )
    )

    stop(
      "attach_fx_asof(): invalid base-currency conversion rows=",
      nrow(eur_invalid)
    )
  }


  # Las monedas extranjeras deben respetar max_gap_days.
  foreign_invalid <- x[
    fx_currency__!="EUR" &
    (
      fx_gap_days<0L |
      fx_gap_days>max_gap_days
    )
  ]

  if(nrow(foreign_invalid)){
    print(
      head(
        foreign_invalid,
        20
      )
    )

    stop(
      "attach_fx_asof(): invalid foreign FX gap rows=",
      nrow(foreign_invalid)
    )
  }


  max_foreign_gap <- x[
    fx_currency__!="EUR",
    suppressWarnings(
      max(
        fx_gap_days,
        na.rm=TRUE
      )
    )
  ]

  if(
    !length(max_foreign_gap) ||
    !is.finite(max_foreign_gap)
  ){
    max_foreign_gap <- 0L
  }


  # --------------------------------------------------------------------------
  # LIMPIAR COLUMNAS AUXILIARES
  # --------------------------------------------------------------------------

  x[,c(
    "fx_lookup_date__",
    "fx_currency__",
    "fx_row_id__"
  ):=NULL]


  msg(
    "FX as-of join complete | rows=",
    format(nrow(x),big.mark=","),
    " | base_currency_rows=",
    format(nrow(base_lookup),big.mark=","),
    " | foreign_currency_rows=",
    format(nrow(foreign_joined),big.mark=","),
    " | maximum_foreign_gap_days=",
    max_foreign_gap,
    " | future_rates_used=0"
  )

  x
}

add_eur_values <- function(data, local_price_cols, fx_col="fx_to_eur"){
  x <- as.data.table(copy(data))
  local_price_cols <- as.character(local_price_cols)
  missing <- setdiff(c(local_price_cols, fx_col), names(x))
  if(length(missing)) stop("add_eur_values(): missing columns: ", paste(missing, collapse=", "))
  fx_value <- as.numeric(x[[fx_col]])
  if(any(!is.finite(fx_value) | fx_value <= 0)) stop("add_eur_values(): invalid FX factors")
  for(column in local_price_cols){
    values <- as.numeric(x[[column]])
    set(x, j=paste0(column, "_eur"), value=values*fx_value)
  }
  x
}

calculate_fx_aware_return <- function(local_return, fx_start, fx_end){
  local_return <- as.numeric(local_return)
  fx_start <- as.numeric(fx_start); fx_end <- as.numeric(fx_end)
  valid <- is.finite(local_return) & is.finite(fx_start) & fx_start > 0 &
           is.finite(fx_end) & fx_end > 0
  fx_return <- rep(NA_real_, length(local_return))
  total_return_eur <- rep(NA_real_, length(local_return))
  fx_return[valid] <- fx_end[valid]/fx_start[valid]-1
  total_return_eur[valid] <- (1+local_return[valid])*(1+fx_return[valid])-1
  data.table(local_return=local_return, fx_return=fx_return,
             total_return_eur=total_return_eur)
}

validate_no_fx_lookahead <- function(data, observation_date_col="price_date",
                                     fx_date_col="fx_date"){
  x <- as.data.table(data)
  missing <- setdiff(c(observation_date_col, fx_date_col), names(x))
  if(length(missing)) stop("validate_no_fx_lookahead(): missing columns: ", paste(missing, collapse=", "))
  future <- x[!is.na(get(fx_date_col)) & as.Date(get(fx_date_col)) > as.Date(get(observation_date_col))]
  if(nrow(future)) stop("FX look-ahead detected in ", nrow(future), " rows")
  msg("FX temporal validation OK | rows=", format(nrow(x), big.mark=","),
      " | future_rates_used=0")
  invisible(TRUE)
}

# ============================================================================
# SCHEMA CREATION AND MIGRATIONS
# ============================================================================
ensure_schema <- function(con){

  # ==========================================================================
  # ENSURE SCHEMA V4
  # ==========================================================================
  #
  # Esta funcion soporta:
  #
  #   - una base nueva donde no existen tablas de modelos;
  #   - una base parcialmente inicializada;
  #   - una base existente que necesita columnas nuevas.
  #
  # Orden obligatorio:
  #
  #   1. CREATE SCHEMA
  #   2. CREATE TABLE IF NOT EXISTS
  #   3. ALTER TABLE / migraciones
  #   4. CREATE INDEX
  #   5. validacion de columnas
  #
  # Todo el bloque se ejecuta en una transaccion. Si falla cualquier sentencia,
  # PostgreSQL revierte las operaciones de esta llamada.
  # ==========================================================================

  if(is.null(con) || !DBI::dbIsValid(con)){
    stop("ensure_schema(): PostgreSQL connection is not valid")
  }

  msg("Checking yahoo_finance pipeline tables and migrations")

  DBI::dbWithTransaction(con, {

    # ========================================================================
    # 1. SCHEMA
    # ========================================================================

    DBI::dbExecute(
      con,
      "CREATE SCHEMA IF NOT EXISTS yahoo_finance"
    )


    # ========================================================================
    # 2. TRAINED MODELS
    #
    # Tabla operacional de bundles backtest y forecast.
    # Si ya existe, no se modifica ni se eliminan sus datos.
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE TABLE IF NOT EXISTS yahoo_finance.trained_models (
        model_set_id TEXT NOT NULL,
        purpose TEXT NOT NULL,
        horizon_sessions INTEGER NOT NULL,
        model_name TEXT NOT NULL,
        train_start DATE,
        train_end DATE,
        training_samples INTEGER,
        model_blob BYTEA NOT NULL,
        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

        PRIMARY KEY (
          model_set_id,
          purpose,
          horizon_sessions,
          model_name
        )
      )
    ")


    # ========================================================================
    # 3. MODEL EVALUATION METRICS
    #
    # Columnas producidas por calculate_metric_row() en:
    #
    #   train_and_store_models.R
    #
    # Las columnas adicionales se incluyen ya en CREATE TABLE para que una
    # instalacion nueva no dependa de ALTER TABLE posteriores.
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE TABLE IF NOT EXISTS yahoo_finance.model_evaluation_metrics (
        run_id TEXT NOT NULL,
        model_name TEXT NOT NULL,
        evaluation_name TEXT NOT NULL,
        horizon_sessions INTEGER NOT NULL,

        observations DOUBLE PRECISION,

        mae_return DOUBLE PRECISION,
        rmse_return DOUBLE PRECISION,
        directional_accuracy DOUBLE PRECISION,

        evaluation_start DATE,
        evaluation_end DATE,

        median_ae_return DOUBLE PRECISION,
        r2_return DOUBLE PRECISION,
        explained_variance_return DOUBLE PRECISION,
        pearson_return DOUBLE PRECISION,
        spearman_return DOUBLE PRECISION,

        mae_price DOUBLE PRECISION,
        mape_price DOUBLE PRECISION,
        median_ape_price DOUBLE PRECISION,

        balanced_accuracy DOUBLE PRECISION,
        precision_up DOUBLE PRECISION,
        recall_up DOUBLE PRECISION,
        specificity_down DOUBLE PRECISION,
        f1_up DOUBLE PRECISION,
        mcc DOUBLE PRECISION,
        roc_auc DOUBLE PRECISION,
        brier_score DOUBLE PRECISION,

        positive_class_rate DOUBLE PRECISION,
        predicted_positive_rate DOUBLE PRECISION,

        top_decile_return_mean DOUBLE PRECISION,
        top_decile_hit_rate DOUBLE PRECISION,
        information_coefficient DOUBLE PRECISION,
        coverage DOUBLE PRECISION,

        sampling_method TEXT,
        holdout_every INTEGER,
        train_rows_per_instrument INTEGER,
        winsor_low DOUBLE PRECISION,
        winsor_high DOUBLE PRECISION,

        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

        PRIMARY KEY (
          run_id,
          model_name,
          horizon_sessions,
          evaluation_name
        )
      )
    ")


    # ========================================================================
    # 4. PREDICTED MODELS
    #
    # Contiene:
    #
    #   - backtest out-of-sample;
    #   - forecast futuro;
    #   - anclas directas H5/H60;
    #   - pasos interpolados.
    #
    # prediction_id y generated_at los genera PostgreSQL. No forman parte del
    # vector prediction_columns escrito por predict_from_stored_models.R.
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE TABLE IF NOT EXISTS yahoo_finance.predicted_models (
        prediction_id BIGSERIAL PRIMARY KEY,

        run_id TEXT NOT NULL,
        instrument_id BIGINT NOT NULL,

        symbol TEXT NOT NULL,
        instrument_type TEXT,
        exchange_code TEXT,
        region_code TEXT,
        currency_code VARCHAR(3) NOT NULL,

        as_of_date DATE NOT NULL,
        horizon_sessions INTEGER NOT NULL,

        model_name TEXT NOT NULL,
        record_type TEXT NOT NULL,

        training_samples INTEGER,

        base_adj_close DOUBLE PRECISION NOT NULL,

        predicted_log_return DOUBLE PRECISION NOT NULL,
        predicted_return DOUBLE PRECISION NOT NULL,
        predicted_adj_close DOUBLE PRECISION NOT NULL,

        realized_date DATE,
        actual_return DOUBLE PRECISION,
        actual_adj_close DOUBLE PRECISION,

        predicted_probability DOUBLE PRECISION,

        step_sessions INTEGER NOT NULL DEFAULT 0,

        generated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

        CONSTRAINT predicted_models_record_type_chk
          CHECK (record_type IN ('backtest','forecast')),

        CONSTRAINT predicted_models_horizon_chk
          CHECK (horizon_sessions > 0),

        CONSTRAINT predicted_models_step_chk
          CHECK (step_sessions >= 0),

        CONSTRAINT predicted_models_currency_chk
          CHECK (currency_code ~ '^[A-Z]{3}$'),

        CONSTRAINT predicted_models_base_price_chk
          CHECK (base_adj_close > 0)
      )
    ")


    # ========================================================================
    # 5. PORTFOLIO SIMULATIONS
    #
    # Las 21 columnas escritas por build_portfolio_simulations.R se conservan
    # con sus nombres exactos.
    #
    # simulation_id y created_at son columnas gestionadas por PostgreSQL.
    # positions se guarda como JSONB para poder consultar posteriormente:
    #
    #   - retorno local previsto;
    #   - retorno FX previsto;
    #   - retorno previsto en EUR;
    #   - retorno local realizado;
    #   - FX realizado;
    #   - retorno realizado en EUR.
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE TABLE IF NOT EXISTS yahoo_finance.portfolio_simulations (
        simulation_id BIGSERIAL PRIMARY KEY,

        run_id TEXT NOT NULL,
        portfolio_name TEXT NOT NULL,
        strategy_name TEXT NOT NULL,
        risk_profile TEXT NOT NULL,

        budget DOUBLE PRECISION NOT NULL,
        currency_code VARCHAR(3) NOT NULL,
        horizon_sessions INTEGER NOT NULL,

        rebalance_date DATE NOT NULL,
        realized_date DATE,

        starting_value DOUBLE PRECISION NOT NULL,
        ending_value DOUBLE PRECISION NOT NULL,

        gross_return DOUBLE PRECISION,
        net_return DOUBLE PRECISION,
        cumulative_return DOUBLE PRECISION,
        drawdown DOUBLE PRECISION,

        invested_weight DOUBLE PRECISION,
        cash_weight DOUBLE PRECISION,

        positions_count INTEGER NOT NULL,
        turnover DOUBLE PRECISION,
        transaction_cost_bps DOUBLE PRECISION,

        positions JSONB NOT NULL,

        created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

        CONSTRAINT portfolio_simulations_horizon_chk
          CHECK (horizon_sessions > 0),

        CONSTRAINT portfolio_simulations_currency_chk
          CHECK (currency_code ~ '^[A-Z]{3}$'),

        CONSTRAINT portfolio_simulations_budget_chk
          CHECK (budget > 0),

        CONSTRAINT portfolio_simulations_values_chk
          CHECK (starting_value > 0 AND ending_value > 0),

        CONSTRAINT portfolio_simulations_positions_chk
          CHECK (positions_count > 0),

        CONSTRAINT portfolio_simulations_weights_chk
          CHECK (
            invested_weight >= 0
            AND invested_weight <= 1.0000001
            AND cash_weight >= 0
            AND cash_weight <= 1.0000001
          )
      )
    ")


    # ========================================================================
    # 6. MIGRACIONES PARA BASES YA EXISTENTES
    # ========================================================================

    DBI::dbExecute(con, "
      ALTER TABLE yahoo_finance.predicted_models
      ADD COLUMN IF NOT EXISTS step_sessions
        INTEGER NOT NULL DEFAULT 0
    ")

    DBI::dbExecute(con, "
      ALTER TABLE yahoo_finance.model_evaluation_metrics
        ADD COLUMN IF NOT EXISTS median_ae_return DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS r2_return DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS explained_variance_return DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS pearson_return DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS spearman_return DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS mae_price DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS mape_price DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS median_ape_price DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS balanced_accuracy DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS precision_up DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS recall_up DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS specificity_down DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS f1_up DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS mcc DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS roc_auc DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS brier_score DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS positive_class_rate DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS predicted_positive_rate DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS top_decile_return_mean DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS top_decile_hit_rate DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS information_coefficient DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS coverage DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS sampling_method TEXT,
        ADD COLUMN IF NOT EXISTS holdout_every INTEGER,
        ADD COLUMN IF NOT EXISTS train_rows_per_instrument INTEGER,
        ADD COLUMN IF NOT EXISTS winsor_low DOUBLE PRECISION,
        ADD COLUMN IF NOT EXISTS winsor_high DOUBLE PRECISION
    ")


    # ========================================================================
    # 7. INDICES DE METRICAS
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS
        model_evaluation_metrics_model_horizon_idx
      ON yahoo_finance.model_evaluation_metrics (
        model_name,
        horizon_sessions,
        evaluation_end DESC
      )
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS
        model_evaluation_metrics_run_idx
      ON yahoo_finance.model_evaluation_metrics (run_id)
    ")

    DBI::dbExecute(con, "
      CREATE UNIQUE INDEX IF NOT EXISTS
        model_evaluation_metrics_run_model_horizon_uq
      ON yahoo_finance.model_evaluation_metrics (
        run_id,
        model_name,
        horizon_sessions,
        evaluation_name
      )
    ")


    # ========================================================================
    # 8. INDICES ESTRUCTURALES DE PREDICCIONES
    #
    # predict_from_stored_models.R reconstruye los indices secundarios durante
    # cada carga. Los creamos aqui tambien para que una tabla vacia quede lista.
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS predicted_models_lookup
      ON yahoo_finance.predicted_models (
        record_type,
        model_name,
        horizon_sessions,
        as_of_date
      )
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS predicted_models_instrument_date_idx
      ON yahoo_finance.predicted_models (
        instrument_id,
        record_type,
        as_of_date DESC
      )
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS predicted_models_symbol_date_idx
      ON yahoo_finance.predicted_models (
        symbol,
        record_type,
        as_of_date DESC
      )
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS predicted_models_run_id_idx
      ON yahoo_finance.predicted_models (run_id)
    ")


    # ========================================================================
    # 9. INDICES DE PORTFOLIOS
    # ========================================================================

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS portfolio_simulations_run_idx
      ON yahoo_finance.portfolio_simulations (run_id)
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS portfolio_simulations_name_date_idx
      ON yahoo_finance.portfolio_simulations (
        portfolio_name,
        rebalance_date
      )
    ")

    DBI::dbExecute(con, "
      CREATE INDEX IF NOT EXISTS portfolio_simulations_strategy_idx
      ON yahoo_finance.portfolio_simulations (
        strategy_name,
        horizon_sessions,
        rebalance_date
      )
    ")


    # ========================================================================
    # 10. VALIDACION INTERNA DE COLUMNAS
    # ========================================================================

    required_tables <- c(
      "trained_models",
      "model_evaluation_metrics",
      "predicted_models",
      "portfolio_simulations"
    )

    existing_tables <- DBI::dbGetQuery(con, "
      SELECT table_name
      FROM information_schema.tables
      WHERE table_schema = 'yahoo_finance'
        AND table_type = 'BASE TABLE'
    ")$table_name

    missing_tables <- setdiff(
      required_tables,
      existing_tables
    )

    if(length(missing_tables)){
      stop(
        "ensure_schema(): missing tables after migration: ",
        paste(missing_tables,collapse=", ")
      )
    }


    required_prediction_columns <- c(
      "run_id",
      "instrument_id",
      "symbol",
      "instrument_type",
      "exchange_code",
      "region_code",
      "currency_code",
      "as_of_date",
      "horizon_sessions",
      "model_name",
      "record_type",
      "training_samples",
      "base_adj_close",
      "predicted_log_return",
      "predicted_return",
      "predicted_adj_close",
      "realized_date",
      "actual_return",
      "actual_adj_close",
      "predicted_probability",
      "step_sessions"
    )

    prediction_columns_db <- DBI::dbGetQuery(con, "
      SELECT column_name
      FROM information_schema.columns
      WHERE table_schema = 'yahoo_finance'
        AND table_name = 'predicted_models'
      ORDER BY ordinal_position
    ")$column_name

    missing_prediction_columns <- setdiff(
      required_prediction_columns,
      prediction_columns_db
    )

    if(length(missing_prediction_columns)){
      stop(
        "ensure_schema(): predicted_models is missing columns: ",
        paste(missing_prediction_columns,collapse=", ")
      )
    }


    required_simulation_columns <- c(
      "run_id",
      "portfolio_name",
      "strategy_name",
      "risk_profile",
      "budget",
      "currency_code",
      "horizon_sessions",
      "rebalance_date",
      "realized_date",
      "starting_value",
      "ending_value",
      "gross_return",
      "net_return",
      "cumulative_return",
      "drawdown",
      "invested_weight",
      "cash_weight",
      "positions_count",
      "turnover",
      "transaction_cost_bps",
      "positions"
    )

    simulation_columns_db <- DBI::dbGetQuery(con, "
      SELECT column_name
      FROM information_schema.columns
      WHERE table_schema = 'yahoo_finance'
        AND table_name = 'portfolio_simulations'
      ORDER BY ordinal_position
    ")$column_name

    missing_simulation_columns <- setdiff(
      required_simulation_columns,
      simulation_columns_db
    )

    if(length(missing_simulation_columns)){
      stop(
        "ensure_schema(): portfolio_simulations is missing columns: ",
        paste(missing_simulation_columns,collapse=", ")
      )
    }


    required_metric_columns <- c(
      "run_id",
      "model_name",
      "evaluation_name",
      "horizon_sessions",
      "observations",
      "mae_return",
      "rmse_return",
      "directional_accuracy",
      "evaluation_start",
      "evaluation_end",
      "median_ae_return",
      "r2_return",
      "explained_variance_return",
      "pearson_return",
      "spearman_return",
      "mae_price",
      "mape_price",
      "median_ape_price",
      "balanced_accuracy",
      "precision_up",
      "recall_up",
      "specificity_down",
      "f1_up",
      "mcc",
      "roc_auc",
      "brier_score",
      "positive_class_rate",
      "predicted_positive_rate",
      "top_decile_return_mean",
      "top_decile_hit_rate",
      "information_coefficient",
      "coverage",
      "sampling_method",
      "holdout_every",
      "train_rows_per_instrument",
      "winsor_low",
      "winsor_high"
    )

    metric_columns_db <- DBI::dbGetQuery(con, "
      SELECT column_name
      FROM information_schema.columns
      WHERE table_schema = 'yahoo_finance'
        AND table_name = 'model_evaluation_metrics'
      ORDER BY ordinal_position
    ")$column_name

    missing_metric_columns <- setdiff(
      required_metric_columns,
      metric_columns_db
    )

    if(length(missing_metric_columns)){
      stop(
        "ensure_schema(): model_evaluation_metrics is missing columns: ",
        paste(missing_metric_columns,collapse=", ")
      )
    }

    invisible(TRUE)
  })

  msg(
    "Schema and migrations ready",
    " | predicted_models=OK",
    " | model_evaluation_metrics=OK",
    " | portfolio_simulations=OK"
  )

  invisible(TRUE)
}

# ============================================================================
# SERIALIZATION / DESERIALIZATION
# ============================================================================
pack_model <- function(model, name){
  if (name %in% c("glm", "ols")) return(serialize(model, NULL))
  if (name == "xgb") return(xgb.save.raw(model))
  if (name == "rf"){
    model$votes <- NULL; model$predicted <- NULL; model$oob.times <- NULL
    model$err.rate <- NULL; model$y <- NULL
  }
  serialize(model, NULL)
}

unpack_model <- function(raw_model, name){
  if (name == "xgb") return(xgb.load.raw(raw_model))
  unserialize(raw_model)
}

# ============================================================================
# FEATURE CLIPPING
# ============================================================================
clip_features <- function(X, limits, cols=colnames(limits)){
  if (!nrow(X)) return(X)
  cols <- as.character(cols)
  if (!length(cols)) stop("clip_features(): empty feature architecture")
  if (is.null(limits) || !all(c("lower", "upper") %in% rownames(limits)))
    stop("Invalid feature clipping limits")
  for (feature in cols){
    if (!feature %in% names(X)) stop("Missing feature column: ", feature)
    if (!feature %in% colnames(limits)) stop("Missing clipping limits for feature: ", feature)
    lower <- as.numeric(limits["lower", feature])
    upper <- as.numeric(limits["upper", feature])
    if (!is.finite(lower) || !is.finite(upper) || lower >= upper)
      stop("Invalid clipping limits for feature: ", feature)
    values <- as.numeric(X[[feature]])
    set(X, j=feature, value=pmin(pmax(values, lower), upper))
  }
  X
}

# ============================================================================
# FIT MODELS - V3.3 HORIZON-SPECIFIC FEATURE ARCHITECTURE
# ============================================================================
fit_bundle <- function(train, rf_sample=100000L, nn_sample=30000L){
  if (!nrow(train)) stop("fit_bundle(): empty training dataset")
  required <- c("price_date", unique(unlist(feature_cols_by_horizon)), paste0("fwd_lr_", horizons))
  missing <- setdiff(required, names(train))
  if (length(missing)) stop("fit_bundle(): missing columns: ", paste(missing, collapse=", "))

  msg("============================================================")
  msg("FIT MODEL BUNDLE V3.3 HYBRID")
  msg("============================================================")
  msg("Training rows: ", format(nrow(train), big.mark=","))
  msg("Feature mode: ", feature_set,
      " | H5=", length(feature_cols_by_horizon[["5"]]),
      " | H60=", length(feature_cols_by_horizon[["60"]]))
  msg("Horizons: ", paste(horizons, collapse=", "))
  msg("Base models: ", paste(base_models, collapse=", "))

  prep <- list(
    lims=list(), mu=list(), sdv=list(), ret_scale=list(), thresholds=list(),
    xgb_diagnostics=list(), n_train=nrow(train),
    feature_cols=feature_cols,
    feature_cols_by_horizon=feature_cols_by_horizon,
    feature_set=feature_set, architecture_version="v3.3_hybrid", horizons=horizons,
    market_quality_mode=market_quality_mode, market_quality_config=market_quality_config
  )
  models <- list()

  for (horizon in horizons){
    hkey <- as.character(horizon)
    cols_h <- as.character(feature_cols_by_horizon[[hkey]])
    msg("------------------------------------------------------------")
    msg("TRAINING H", horizon, " | features=", length(cols_h),
        " | architecture=", if(length(cols_h)==length(legacy_feature_cols)) "legacy" else "enriched")
    msg("------------------------------------------------------------")

    limits_h <- sapply(cols_h, function(feature){
      values <- as.numeric(train[[feature]])
      values <- values[is.finite(values)]
      if (!length(values)) stop("Feature contains no finite training values: ", feature)
      z <- quantile(values, c(.005,.995), na.rm=TRUE, names=FALSE, type=7)
      if (any(!is.finite(z))) stop("Invalid clipping limits for feature: ", feature)
      if (z[1] >= z[2]){
        epsilon <- max(abs(z[1])*.001, .Machine$double.eps)
        z <- c(z[1]-epsilon,z[2]+epsilon)
        msg("WARNING: expanded constant clipping limits for feature ", feature)
      }
      z
    })
    rownames(limits_h) <- c("lower","upper")
    train_h <- clip_features(copy(train[, c("price_date", cols_h, paste0("fwd_lr_",horizon)), with=FALSE]), limits_h, cols_h)
    mu_h <- sapply(cols_h, function(feature) mean(train_h[[feature]],na.rm=TRUE))
    sdv_h <- sapply(cols_h, function(feature) sd(train_h[[feature]],na.rm=TRUE))
    mu_h[!is.finite(mu_h)] <- 0
    sdv_h[!is.finite(sdv_h)|sdv_h<=.Machine$double.eps] <- 1
    prep$lims[[hkey]] <- limits_h; prep$mu[[hkey]] <- mu_h; prep$sdv[[hkey]] <- sdv_h

    feature_matrix <- as.matrix(train_h[, ..cols_h])
    scaled_matrix <- sweep(sweep(feature_matrix,2,mu_h,"-"),2,sdv_h,"/")
    ylr <- pmin(pmax(as.numeric(train_h[[paste0("fwd_lr_",horizon)]]),-1),1)
    ydir <- as.integer(ylr>0)
    valid <- complete.cases(feature_matrix)&is.finite(ylr)&!is.na(ydir)
    valid_count <- sum(valid)
    if(valid_count<1000L) stop("Not enough valid training rows for horizon ",horizon)
    msg("Valid H",horizon," training rows: ",format(valid_count,big.mark=","))
    d <- data.frame(train_h[valid,..cols_h],y_lr=ylr[valid],y_dir=ydir[valid],check.names=FALSE)
    matrix_h <- feature_matrix[valid,,drop=FALSE]
    scaled_h <- scaled_matrix[valid,,drop=FALSE]
    dates_h <- as.Date(train_h$price_date[valid])

    ret_scale <- mean(abs(ylr[valid]),na.rm=TRUE)
    if(!is.finite(ret_scale)||ret_scale<=.Machine$double.eps) ret_scale <- .Machine$double.eps
    prep$ret_scale[[hkey]] <- ret_scale
    msg("Return scale H",horizon,": ",format(ret_scale,digits=8))

    fit_glm <- glm(y_dir~.,data=d[,c(cols_h,"y_dir")],family=binomial(),model=FALSE,y=FALSE)
    fit_ols <- lm(y_lr~.,data=d[,c(cols_h,"y_lr")],model=FALSE)
    coef_of <- function(model){
      coefficients <- coef(model); coefficients[is.na(coefficients)] <- 0
      expected <- c("(Intercept)",cols_h)
      coefficients[setdiff(expected,names(coefficients))] <- 0
      coefficients[expected]
    }
    coef_glm <- coef_of(fit_glm); coef_ols <- coef_of(fit_ols)
    rm(fit_glm,fit_ols); gc(FALSE); msg("GLM + OLS done")

    rf_n <- min(nrow(d),as.integer(rf_sample)); rf_index <- sample.int(nrow(d),rf_n)
    fit_rf <- randomForest(x=d[rf_index,cols_h,drop=FALSE],y=factor(d$y_dir[rf_index],levels=c(0,1)),ntree=100,nodesize=200,maxnodes=64)
    msg("Random Forest done | rows=",format(rf_n,big.mark=",")," | trees=100")

    cutoff <- as.Date(quantile(as.numeric(dates_h),.85,na.rm=TRUE,names=FALSE,type=7),origin="1970-01-01")
    idx_train <- dates_h<cutoff; idx_valid <- dates_h>=cutoff
    if(sum(idx_train)<1000L||sum(idx_valid)<500L) stop("Insufficient chronological XGBoost split for horizon ",horizon)
    params <- list(objective="binary:logistic",eval_metric="auc",max_depth=3,min_child_weight=10,eta=.03,subsample=.8,colsample_bytree=.8,gamma=.1,lambda=5,alpha=.1,nthread=2,seed=42)
    dtr <- xgb.DMatrix(matrix_h[idx_train,,drop=FALSE],label=d$y_dir[idx_train])
    dva <- xgb.DMatrix(matrix_h[idx_valid,,drop=FALSE],label=d$y_dir[idx_valid])
    msg("XGBoost chronological split | train=",format(sum(idx_train),big.mark=",")," | validation=",format(sum(idx_valid),big.mark=",")," | cutoff=",cutoff)
    tune <- xgb.train(params=params,data=dtr,evals=list(train=dtr,validation=dva),nrounds=1500L,early_stopping_rounds=75L,maximize=TRUE,verbose=0)
    elog <- attr(tune,"evaluation_log",exact=TRUE)
    vcol <- grep("validation.*auc",names(elog),ignore.case=TRUE,value=TRUE)[1]
    vals <- as.numeric(elog[[vcol]]); valid_auc <- which(is.finite(vals))
    best_row <- valid_auc[which.max(vals[valid_auc])]
    best_iter <- if("iter" %in% names(elog)) as.integer(elog$iter[best_row]) else best_row
    best_iter <- max(1L,best_iter); best_score <- vals[best_row]
    pvalid <- as.numeric(predict(tune,matrix_h[idx_valid,,drop=FALSE]))
    actual_clean <- d$y_dir[idx_valid]==1L; ok <- is.finite(pvalid)&!is.na(actual_clean)
    pvalid_clean <- pvalid[ok]; actual_clean <- actual_clean[ok]
    candidates <- unique(as.numeric(quantile(pvalid_clean,seq(.10,.90,by=.01),na.rm=TRUE,names=FALSE,type=7)))
    candidates <- candidates[is.finite(candidates)&candidates>=0&candidates<=1]
    threshold_score <- function(threshold){predicted<-pvalid_clean>=threshold;tpr<-if(any(actual_clean))mean(predicted[actual_clean])else NA_real_;tnr<-if(any(!actual_clean))mean(!predicted[!actual_clean])else NA_real_;if(is.finite(tpr)&&is.finite(tnr))mean(c(tpr,tnr))else -Inf}
    scores <- if(length(candidates))vapply(candidates,threshold_score,numeric(1))else numeric()
    best_threshold <- if(length(scores)&&any(is.finite(scores))) candidates[which.max(scores)] else .5
    prep$thresholds[[hkey]] <- best_threshold
    prep$xgb_diagnostics[[hkey]] <- list(selected_iteration=best_iter,internal_validation_auc=best_score,validation_cutoff=cutoff,decision_threshold=best_threshold)
    dfull <- xgb.DMatrix(matrix_h,label=d$y_dir)
    fit_xgb <- xgb.train(params=params,data=dfull,nrounds=best_iter,verbose=0)
    msg("XGBoost done | rounds=",best_iter," | validation_auc=",round(best_score,6)," | threshold=",round(best_threshold,6))

    nn_n <- min(nrow(d),as.integer(nn_sample)); nn_index <- sample.int(nrow(d),nn_n)
    fit_nn <- nnet(x=scaled_h[nn_index,,drop=FALSE],y=d$y_dir[nn_index],size=8,decay=.01,maxit=150,MaxNWts=5000,entropy=TRUE,trace=FALSE)
    msg("Neural network done | rows=",format(nn_n,big.mark=",")," | size=8 | decay=0.01 | entropy=TRUE")
    models[[hkey]] <- list(glm=coef_glm,ols=coef_ols,rf=fit_rf,xgb=fit_xgb,nn=fit_nn)
    msg("H",horizon," complete | models=",paste(names(models[[hkey]]),collapse=", "))
    rm(train_h,d,feature_matrix,scaled_matrix,matrix_h,scaled_h,fit_rf,fit_xgb,fit_nn,coef_glm,coef_ols,rf_index,nn_index,dtr,dva,dfull,tune,elog,pvalid); gc(FALSE)
  }

  msg("============================================================")
  msg("MODEL BUNDLE TRAINING COMPLETE | architecture=v3.3_hybrid")
  msg("============================================================")
  msg("Training rows: ",format(prep$n_train,big.mark=",")," | H5 features=",length(prep$feature_cols_by_horizon[["5"]])," | H60 features=",length(prep$feature_cols_by_horizon[["60"]]))
  list(prep=prep,models=models)
}

# ============================================================================
# SCORE FEATURE TABLE WITH STORED BUNDLE
# ============================================================================
score_bundle <- function(X,horizon,bundle){
  horizon <- as.integer(horizon); hkey <- as.character(horizon)
  if(!horizon %in% horizons) stop("score_bundle(): unsupported horizon ",horizon)
  if(!nrow(X)) return(data.table())
  prep <- bundle$prep; models <- bundle$models[[hkey]]
  if(is.null(prep)||is.null(models)) stop("score_bundle(): invalid model bundle")
  cols_h <- as.character(prep$feature_cols_by_horizon[[hkey]])
  if(!length(cols_h)) stop("score_bundle(): missing stored feature architecture for H",horizon)
  missing <- setdiff(cols_h,names(X)); if(length(missing)) stop("score_bundle(): missing features: ",paste(missing,collapse=", "))
  limits_h <- prep$lims[[hkey]]; mu_h <- prep$mu[[hkey]]; sdv_h <- prep$sdv[[hkey]]
  features <- clip_features(copy(X[,..cols_h]),limits_h,cols_h); M <- as.matrix(features)
  linear_prediction <- function(coefficients){required<-c("(Intercept)",cols_h);missing_coef<-setdiff(required,names(coefficients));if(length(missing_coef))stop("Stored linear model is missing coefficients: ",paste(missing_coef,collapse=", "));as.numeric(M%*%coefficients[cols_h]+coefficients[["(Intercept)"]])}
  SM <- sweep(sweep(M,2,mu_h,"-"),2,sdv_h,"/")
  probabilities <- list(glm=plogis(linear_prediction(models$glm)),rf=as.numeric(predict(models$rf,as.data.frame(features),type="prob")[,"1"]),xgb=as.numeric(predict(models$xgb,M)),nn=as.numeric(predict(models$nn,SM)))
  probabilities <- lapply(probabilities,function(z){z<-as.numeric(z);z[!is.finite(z)]<-NA_real_;pmin(pmax(z,0),1)})
  ret_scale <- as.numeric(prep$ret_scale[[hkey]]); threshold <- as.numeric(prep$thresholds[[hkey]])
  if(!is.finite(threshold)||threshold<0||threshold>1) threshold <- .5
  log_returns <- list(ols=linear_prediction(models$ols))
  for(name in names(probabilities)){centre<-if(name=="xgb")threshold else .5;log_returns[[name]]<-(probabilities[[name]]-centre)*2*ret_scale}
  probabilities$ensemble <- rowMeans(do.call(cbind,probabilities),na.rm=TRUE)
  log_returns$ensemble <- rowMeans(do.call(cbind,log_returns[base_models]),na.rm=TRUE)
  result <- as.data.table(c(setNames(probabilities,paste0("p_",names(probabilities))),setNames(log_returns,paste0("lr_",names(log_returns)))))
  required_output <- c(paste0("lr_",model_names),paste0("p_",setdiff(model_names,"ols")))
  missing_output <- setdiff(required_output,names(result));if(length(missing_output))stop("score_bundle(): missing output columns: ",paste(missing_output,collapse=", "))
  result
}

# ============================================================================
# LOAD STORED MODEL BUNDLE
# ============================================================================
load_bundle <- function(con, model_set_id, purpose){
  if (!purpose %in% c("backtest", "forecast")) stop("Invalid model purpose: ", purpose)
  msg("Loading stored model bundle | model_set_id=", model_set_id, " | purpose=", purpose)

  rows <- as.data.table(DBI::dbGetQuery(
    con,
    "SELECT horizon_sessions,model_name,training_samples,model_blob
       FROM yahoo_finance.trained_models
      WHERE model_set_id=$1 AND purpose=$2
      ORDER BY horizon_sessions,model_name",
    params=list(model_set_id, purpose)
  ))
  if (!nrow(rows)) stop("No stored models for ", model_set_id, " / ", purpose)

  prep_rows <- rows[horizon_sessions == 0L & model_name == "preprocessing"]
  if (nrow(prep_rows) != 1L) stop("Expected exactly one preprocessing row")
  prep <- unserialize(prep_rows$model_blob[[1]])

  required_prep <- c("lims", "mu", "sdv", "ret_scale", "thresholds",
                     "n_train", "feature_cols_by_horizon", "horizons")
  missing_prep <- setdiff(required_prep, names(prep))
  if (length(missing_prep)) stop("Stored preprocessing is missing fields: ", paste(missing_prep, collapse=", "))
  expected_architecture <- lapply(feature_cols_by_horizon, as.character)
  stored_architecture <- lapply(prep$feature_cols_by_horizon, as.character)
  if (!identical(stored_architecture, expected_architecture))
    stop("Stored horizon-specific feature architecture differs from pipeline_common.R")
  if (!identical(as.integer(prep$horizons), as.integer(horizons)))
    stop("Stored horizons differ from pipeline_common.R")
  if (!is.finite(prep$n_train) || prep$n_train < 1L)
    stop("Stored preprocessing contains an invalid training sample count")
  stored_quality_mode <- if(!is.null(prep$market_quality_mode)) as.character(prep$market_quality_mode) else "legacy"
  if(!identical(stored_quality_mode,market_quality_mode)) stop("Stored market quality mode differs from runtime | stored=",stored_quality_mode," | runtime=",market_quality_mode)
  if(market_quality_mode!="legacy"){
    if(is.null(prep$market_quality_config)) stop("Stored preprocessing is missing market_quality_config")
    if(!identical(prep$market_quality_config,market_quality_config)) stop("Stored market quality configuration differs from runtime")
  }

  msg("Stored preprocessing validated | purpose=", purpose,
      " | H5_features=", length(prep$feature_cols_by_horizon[["5"]]),
      " | H60_features=", length(prep$feature_cols_by_horizon[["60"]]),
      " | feature_set=", if (!is.null(prep$feature_set)) prep$feature_set else "unknown",
      " | market_quality_mode=", stored_quality_mode,
      " | horizons=", paste(prep$horizons, collapse=", "),
      " | training_samples=", format(prep$n_train, big.mark=","))

  models <- lapply(setNames(horizons, as.character(horizons)), function(horizon){
    loaded <- lapply(base_models, function(name){
      model_row <- rows[horizon_sessions == horizon & model_name == name]
      if (nrow(model_row) != 1L)
        stop("Expected exactly one model row for H", horizon, " / ", name,
             " but found ", nrow(model_row))
      unpack_model(model_row$model_blob[[1]], name)
    })
    setNames(loaded, base_models)
  })

  expected_rows <- 1L+length(horizons)*length(base_models)
  if (nrow(rows) != expected_rows)
    stop("Stored bundle contains unexpected row count | expected=", expected_rows,
         " | found=", nrow(rows), " | purpose=", purpose)

  msg("Loaded bundle successfully | model_set_id=", model_set_id,
      " | purpose=", purpose, " | model rows=", nrow(rows)-1L,
      " | training_samples=", format(prep$n_train, big.mark=","))
  list(prep=prep, models=models)
}

# =============================================================================
# V4 FX FORECAST MODE: REALIZED FX IN BACKTEST + ZERO FX IN FORECAST
# =============================================================================
source(file.path(base_dir, "src", "r", "fx_forecast_mode_v4.R"))

load_investment_simulation_summary <- function(
    con,
    run_id,
    instrument_ids = NULL,
    horizons = c(5L, 60L),
    budgets = c(1000, 5000, 8000, 13000, 20000)
) {
    stopifnot(
        DBI::dbIsValid(con),
        length(run_id) == 1L,
        !is.na(run_id),
        nzchar(run_id)
    )

    horizons <- unique(as.integer(horizons))
    budgets <- unique(as.numeric(budgets))

    if (!length(horizons) || anyNA(horizons))
        stop("horizons debe contener valores válidos.")

    if (!length(budgets) || anyNA(budgets))
        stop("budgets debe contener valores válidos.")

    horizon_sql <- paste(horizons, collapse = ",")
    budget_sql <- paste(
        format(budgets, scientific = FALSE, trim = TRUE),
        collapse = ","
    )

    instrument_sql <- ""

    if (!is.null(instrument_ids) && length(instrument_ids)) {
        instrument_ids <- unique(as.numeric(instrument_ids))

        if (anyNA(instrument_ids))
            stop("instrument_ids contiene valores no válidos.")

        instrument_sql <- paste0(
            "\n AND instrument_id IN (",
            paste(
                format(
                    instrument_ids,
                    scientific = FALSE,
                    trim = TRUE
                ),
                collapse = ","
            ),
            ")"
        )
    }

    sql <- paste0(
        "
        SELECT
            run_id,
            as_of_date,
            instrument_id,
            symbol,
            instrument_type,
            exchange_code,
            region_code,
            original_currency_code,
            fx_currency_code,
            price_unit_factor,
            horizon_sessions,
            return_model,
            probability_model,
            predicted_probability,
            budget_eur,
            eur_to_currency,
            currency_to_eur,
            entry_price_local,
            central_target_price_local,
            central_market_return,
            shares,
            invested_local,
            invested_eur,
            cash_local,
            cash_eur,
            expected_future_value_eur,
            expected_profit_loss_eur,
            expected_return_eur,
            probability_profit,
            probability_loss,
            probability_flat,
            expected_market_effect_eur,
            expected_fx_effect_eur,
            expected_interaction_effect_eur,
            minimum_future_value_eur,
            maximum_future_value_eur,
            most_probable_market_scenario,
            most_probable_fx_scenario,
            most_probable_joint_probability,
            calculated_at
        FROM yahoo_finance.investment_simulation_summary
        WHERE run_id = $1
          AND horizon_sessions IN (", horizon_sql, ")
          AND budget_eur IN (", budget_sql, ")",
        instrument_sql,
        "
        ORDER BY horizon_sessions, symbol, budget_eur"
    )

    out <- DBI::dbGetQuery(
        con,
        sql,
        params = list(as.character(run_id))
    )

    data.table::as.data.table(out)
}
