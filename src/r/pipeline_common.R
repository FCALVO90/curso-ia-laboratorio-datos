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
currency_filter <- toupper(trimws(Sys.getenv("PIPELINE_CURRENCY", "")))
exclude_complex_products <- tolower(trimws(Sys.getenv("PIPELINE_EXCLUDE_COMPLEX_PRODUCTS", "false"))) %in% c("1", "true", "yes", "y")

if (is.na(history_start)) stop("PIPELINE_HISTORY_START is not a valid date")
if (is.na(min_obs) || min_obs < 60L) stop("PIPELINE_MIN_OBS must be >= 60")
if (is.na(min_price) || !is.finite(min_price) || min_price <= 0) stop("PIPELINE_MIN_PRICE must be > 0")
if (is.na(backtest_days) || backtest_days < 30L) stop("PIPELINE_BACKTEST_DAYS must be >= 30")
if (is.na(embargo_days) || embargo_days < 0L) stop("PIPELINE_EMBARGO_DAYS must be >= 0")
if (is.na(forecast_steps) || forecast_steps < 1L) stop("PIPELINE_FORECAST_STEPS must be >= 1")
if (is.na(max_instruments) || max_instruments < 0L) stop("PIPELINE_MAX_INSTRUMENTS must be >= 0")
if (nzchar(currency_filter) && !grepl("^[A-Z]{3}$", currency_filter))
  stop("PIPELINE_CURRENCY must be empty or a 3-letter currency code")

msg("Pipeline architecture | horizons=", paste(horizons, collapse=", "),
    " | base_models=", paste(base_models, collapse=", "),
    " | ensemble=TRUE | feature_set=", feature_set,
    " | features=", length(feature_cols))
msg("Universe configuration | history_start=", history_start,
    " | currency=", if (nzchar(currency_filter)) currency_filter else "ALL",
    " | min_obs=", min_obs, " | min_price=", min_price,
    " | max_instruments=", if (max_instruments > 0L) max_instruments else "ALL",
    " | exclude_complex_products=", exclude_complex_products)
msg("Temporal configuration | backtest_days=", backtest_days,
    " | embargo_days=", embargo_days, " | forecast_steps=", forecast_steps)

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
# MARKET CONTEXT CACHE AND ENRICHED FEATURES
# ============================================================================
.market_context_cache <- new.env(parent=emptyenv())

market_context_cache_key <- function(from){
  paste(format(as.Date(from), "%Y-%m-%d"), currency_filter, exclude_complex_products, sep="|")
}

load_market_context <- function(con, from){
  from <- as.Date(from)
  if(is.na(from)) stop("load_market_context(): invalid start date")
  warmup_from <- from - 120L
  key <- market_context_cache_key(warmup_from)
  if(exists(key,envir=.market_context_cache,inherits=FALSE)){
    msg(
      "Using cached market context | from=",warmup_from,
      " | currency=",if(nzchar(currency_filter)) currency_filter else "ALL"
    )
    return(copy(get(key,envir=.market_context_cache,inherits=FALSE)))
  }
  currency_sql <- if(nzchar(currency_filter)){
    sprintf(
      "AND UPPER(TRIM(im.currency_code))='%s'",
      currency_filter
    )
  }else{
    ""
  }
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
    " | currency=",if(nzchar(currency_filter)) currency_filter else "ALL"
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

  if (nzchar(currency_filter)){
    optional_filters <- c(optional_filters,
      sprintf("AND UPPER(TRIM(im.currency_code))='%s'", currency_filter))
  }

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
      " | currency=", if (nzchar(currency_filter)) currency_filter else "ALL",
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
# SCHEMA CREATION AND MIGRATIONS
# ============================================================================
ensure_schema <- function(con){
  msg("Checking yahoo_finance pipeline tables and migrations")
  DBI::dbExecute(con, "CREATE SCHEMA IF NOT EXISTS yahoo_finance")
  DBI::dbExecute(con, "
    CREATE TABLE IF NOT EXISTS yahoo_finance.trained_models(
      model_set_id text NOT NULL,purpose text NOT NULL,
      horizon_sessions integer NOT NULL,model_name text NOT NULL,
      train_start date,train_end date,training_samples integer,
      model_blob bytea NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY(model_set_id,purpose,horizon_sessions,model_name)
    )")
  DBI::dbExecute(con, "
    ALTER TABLE yahoo_finance.predicted_models
    ADD COLUMN IF NOT EXISTS step_sessions integer NOT NULL DEFAULT 0")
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
      ADD COLUMN IF NOT EXISTS winsor_high DOUBLE PRECISION")
  DBI::dbExecute(con, "CREATE INDEX IF NOT EXISTS model_evaluation_metrics_model_horizon_idx ON yahoo_finance.model_evaluation_metrics(model_name,horizon_sessions,evaluation_end DESC)")
  DBI::dbExecute(con, "CREATE INDEX IF NOT EXISTS model_evaluation_metrics_run_idx ON yahoo_finance.model_evaluation_metrics(run_id)")
  DBI::dbExecute(con, "CREATE UNIQUE INDEX IF NOT EXISTS model_evaluation_metrics_run_model_horizon_uq ON yahoo_finance.model_evaluation_metrics(run_id,model_name,horizon_sessions,evaluation_name)")
  msg("Schema and migrations ready")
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
    feature_set=feature_set, architecture_version="v3.3_hybrid", horizons=horizons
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

  msg("Stored preprocessing validated | purpose=", purpose,
      " | H5_features=", length(prep$feature_cols_by_horizon[["5"]]),
      " | H60_features=", length(prep$feature_cols_by_horizon[["60"]]),
      " | feature_set=", if (!is.null(prep$feature_set)) prep$feature_set else "unknown",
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
