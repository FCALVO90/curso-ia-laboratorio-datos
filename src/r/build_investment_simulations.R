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
.audit_trace_file <- "build_investment_simulations.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))

# =============================================================================
# build_investment_simulations.R
# =============================================================================
# OBJETIVO
#   Construir de forma reproducible y atomica:
#     1) yahoo_finance.investment_simulations
#     2) yahoo_finance.investment_simulation_summary
#
# FUENTES
#   - yahoo_finance.current_market_forecasts
#   - yahoo_finance.currency_normalization
#   - yahoo_finance.market_backtest_residuals
#   - yahoo_finance.fx_walkforward_predictions
#   - yahoo_finance.fx_rates
#
# LOGICA
#   - Presupuestos EUR: 1000, 5000, 8000, 13000 y 20000.
#   - MARKET: forecast central + 5 escenarios residuales OOS por horizonte.
#   - FX: escenario central ZERO + 5 escenarios OOS por moneda/horizonte.
#   - EUR: un unico escenario SIN_EFECTO_FX con probabilidad 1.
#   - GBp: precio dividido entre 100 y FX tratado como GBP.
#   - Compra de titulos enteros; el remanente permanece como cash EUR.
#   - Sustitucion incremental por run_id. No vacia ejecuciones anteriores.
#   - Reconstruccion total solo si INVESTMENT_REBUILD_ALL=true.
#
# EJECUCION NORMAL
#   cd ~/curso_ia
#   Rscript src/r/build_investment_simulations.R
#
# EJECUCION PARA UN RUN CONCRETO
#   INVESTMENT_RUN_ID=20261211205358_stored_models \
#   Rscript src/r/build_investment_simulations.R
#
# RECONSTRUCCION TOTAL DE LA TABLA
#   INVESTMENT_REBUILD_ALL=true \
#   Rscript src/r/build_investment_simulations.R
#
# CAMBIAR PRESUPUESTOS
#   INVESTMENT_BUDGETS=1000,5000,8000,13000,20000 \
#   Rscript src/r/build_investment_simulations.R
#
# CAMBIAR HORIZONTES
#   INVESTMENT_HORIZONS=5,60 \
#   Rscript src/r/build_investment_simulations.R
#
# NOTA METODOLOGICA
#   Las probabilidades de los cinco escenarios se estiman con frecuencias OOS.
#   Los escenarios se delimitan con q2.5%, q25%, q75% y q97.5%.
#   Los limites q0.5% y q99.5% se calculan y validan en las tablas de metricas,
#   pero el esquema actual de investment_simulations conserva los 25 escenarios
#   representativos MARKET x FX, no una simulacion Monte Carlo continua.
# =============================================================================

suppressPackageStartupMessages({
  library(DBI)
  library(data.table)
})

project_dir <- normalizePath(
  Sys.getenv("COURSE_IA_PROJECT", file.path(Sys.getenv("HOME"), "curso_ia")),
  mustWork=TRUE
)
source(file.path(project_dir, "src", "r", "pipeline_common.R"))

msg_local <- function(...) {
  cat(format(Sys.time(), "%H:%M:%S"), " ", paste0(..., collapse=""), "\n", sep="")
  flush.console()
}

parse_csv_numbers <- function(value, default) {
  value <- trimws(value)
  if(!nzchar(value)) return(default)
  out <- suppressWarnings(as.numeric(trimws(strsplit(value, ",", fixed=TRUE)[[1]])))
  out <- unique(out[is.finite(out) & out > 0])
  if(!length(out)) stop("No valid positive numeric values in: ", value)
  out
}

parse_bool <- function(value, default=FALSE) {
  value <- tolower(trimws(value))
  if(!nzchar(value)) return(default)
  if(value %in% c("1","true","t","yes","y","si","s")) return(TRUE)
  if(value %in% c("0","false","f","no","n")) return(FALSE)
  stop("Invalid boolean value: ", value)
}

budgets <- parse_csv_numbers(
  Sys.getenv("INVESTMENT_BUDGETS", "1000,5000,8000,13000,20000"),
  c(1000,5000,8000,13000,20000)
)
horizons <- as.integer(parse_csv_numbers(
  Sys.getenv("INVESTMENT_HORIZONS", "5,60"),
  c(5,60)
))
run_id_requested <- trimws(Sys.getenv("INVESTMENT_RUN_ID", ""))
rebuild_all <- parse_bool(Sys.getenv("INVESTMENT_REBUILD_ALL", "false"), FALSE)
flat_tolerance <- suppressWarnings(as.numeric(Sys.getenv("INVESTMENT_FLAT_TOLERANCE", "0.000001")))
if(!is.finite(flat_tolerance) || flat_tolerance < 0) flat_tolerance <- 0.000001

scenario_order <- c(
  "BAJA_SIGNIFICATIVA",
  "BAJA_MODERADA",
  "ESTABLE",
  "SUBIDA_MODERADA",
  "SUBIDA_SIGNIFICATIVA"
)

con <- db_connect()
on.exit({
  if(DBI::dbIsValid(con)) DBI::dbDisconnect(con)
}, add=TRUE)

msg_local("============================================================")
msg_local("BUILD INVESTMENT SIMULATIONS")
msg_local("============================================================")
msg_local("Budgets EUR       : ", paste(format(budgets, trim=TRUE), collapse=", "))
msg_local("Horizons          : ", paste(horizons, collapse=", "))
msg_local("Rebuild all       : ", rebuild_all)
msg_local("Requested run ID  : ", ifelse(nzchar(run_id_requested), run_id_requested, "LATEST"))

required_relations <- c(
  "current_market_forecasts",
  "currency_normalization",
  "market_backtest_residuals",
  "fx_walkforward_predictions",
  "fx_rates"
)
existing <- DBI::dbGetQuery(con, sprintf(
  "SELECT table_name FROM information_schema.tables WHERE table_schema='yahoo_finance' AND table_name IN (%s)\n   UNION\n   SELECT table_name FROM information_schema.views WHERE table_schema='yahoo_finance' AND table_name IN (%s)",
  paste(DBI::dbQuoteString(con, required_relations), collapse=","),
  paste(DBI::dbQuoteString(con, required_relations), collapse=",")
))$table_name
missing <- setdiff(required_relations, existing)
if(length(missing)) stop("Missing required PostgreSQL objects: ", paste(missing, collapse=", "))

# Determine the source forecast run.
run_filter_sql <- if(nzchar(run_id_requested)) {
  paste0("WHERE run_id = ", DBI::dbQuoteString(con, run_id_requested))
} else ""
run_row <- DBI::dbGetQuery(con, paste0(
  "SELECT run_id, MAX(as_of_date) AS as_of_date, COUNT(*) AS rows\n",
  "FROM yahoo_finance.current_market_forecasts\n",
  run_filter_sql, "\n",
  "GROUP BY run_id\n",
  "ORDER BY MAX(as_of_date) DESC, run_id DESC\n",
  "LIMIT 1"
))
if(!nrow(run_row)) stop("No current market forecast run found")
run_id <- as.character(run_row$run_id[1])
as_of_date <- as.Date(run_row$as_of_date[1])
msg_local("Selected run ID   : ", run_id)
msg_local("Forecast as-of    : ", as.character(as_of_date))
msg_local("Forecast rows     : ", format(run_row$rows[1], big.mark=","))

# Create/validate destination table.
DBI::dbExecute(con, "CREATE SCHEMA IF NOT EXISTS yahoo_finance")
DBI::dbExecute(con, "
CREATE TABLE IF NOT EXISTS yahoo_finance.investment_simulations (
  simulation_id bigserial PRIMARY KEY,
  run_id text NOT NULL,
  as_of_date date NOT NULL,
  instrument_id bigint NOT NULL,
  symbol text NOT NULL,
  instrument_type text,
  exchange_code text,
  region_code text,
  original_currency_code text NOT NULL,
  fx_currency_code text NOT NULL,
  price_unit_factor double precision NOT NULL,
  horizon_sessions integer NOT NULL,
  return_model text NOT NULL,
  probability_model text,
  predicted_probability double precision,
  budget_eur double precision NOT NULL,
  eur_to_currency double precision NOT NULL,
  currency_to_eur double precision NOT NULL,
  entry_price_local double precision NOT NULL,
  central_target_price_local double precision NOT NULL,
  central_market_return double precision NOT NULL,
  shares bigint NOT NULL,
  invested_local double precision NOT NULL,
  cash_local double precision NOT NULL,
  cash_eur double precision NOT NULL,
  market_scenario text NOT NULL,
  market_probability double precision NOT NULL,
  market_residual double precision NOT NULL,
  market_scenario_return double precision NOT NULL,
  fx_scenario text NOT NULL,
  fx_probability double precision NOT NULL,
  fx_return double precision NOT NULL,
  joint_probability double precision NOT NULL,
  scenario_price_local double precision NOT NULL,
  future_position_local double precision NOT NULL,
  scenario_currency_to_eur double precision NOT NULL,
  future_value_eur double precision NOT NULL,
  market_effect_eur double precision NOT NULL,
  fx_effect_eur double precision NOT NULL,
  interaction_effect_eur double precision NOT NULL,
  profit_loss_eur double precision NOT NULL,
  calculated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT investment_simulations_budget_chk CHECK (budget_eur > 0),
  CONSTRAINT investment_simulations_shares_chk CHECK (shares >= 0),
  CONSTRAINT investment_simulations_probability_chk CHECK (
    market_probability >= 0 AND market_probability <= 1 AND
    fx_probability >= 0 AND fx_probability <= 1 AND
    joint_probability >= 0 AND joint_probability <= 1
  ),
  CONSTRAINT investment_simulations_fx_chk CHECK (
    eur_to_currency > 0 AND currency_to_eur > 0 AND
    scenario_currency_to_eur > 0
  ),
  CONSTRAINT investment_simulations_price_chk CHECK (
    entry_price_local > 0 AND scenario_price_local >= 0
  )
)")

# Market scenarios from OOS residuals. OLS is the return model used by current_market_forecasts.
market_horizons_sql <- paste(horizons, collapse=",")
market_scenarios <- as.data.table(DBI::dbGetQuery(con, paste0("
WITH base AS (
  SELECT horizon_sessions, model_name, residual
  FROM yahoo_finance.market_backtest_residuals
  WHERE model_name='ols'
    AND horizon_sessions IN (", market_horizons_sql, ")
    AND residual IS NOT NULL
), bounds AS (
  SELECT
    horizon_sessions,
    model_name,
    percentile_cont(0.025) WITHIN GROUP (ORDER BY residual) AS q025,
    percentile_cont(0.25)  WITHIN GROUP (ORDER BY residual) AS q250,
    percentile_cont(0.75)  WITHIN GROUP (ORDER BY residual) AS q750,
    percentile_cont(0.975) WITHIN GROUP (ORDER BY residual) AS q975
  FROM base
  GROUP BY horizon_sessions, model_name
), classified AS (
  SELECT
    b.horizon_sessions,
    b.model_name,
    CASE
      WHEN b.residual < x.q025 THEN 'BAJA_SIGNIFICATIVA'
      WHEN b.residual < x.q250 THEN 'BAJA_MODERADA'
      WHEN b.residual <= x.q750 THEN 'ESTABLE'
      WHEN b.residual <= x.q975 THEN 'SUBIDA_MODERADA'
      ELSE 'SUBIDA_SIGNIFICATIVA'
    END AS scenario_name,
    b.residual
  FROM base b
  JOIN bounds x USING (horizon_sessions, model_name)
)
SELECT
  horizon_sessions,
  model_name,
  scenario_name,
  COUNT(*)::bigint AS observations,
  COUNT(*)::double precision /
    SUM(COUNT(*)) OVER (PARTITION BY horizon_sessions, model_name) AS scenario_probability,
  AVG(residual)::double precision AS representative_residual
FROM classified
GROUP BY horizon_sessions, model_name, scenario_name
ORDER BY horizon_sessions, model_name, scenario_name
")))
if(!nrow(market_scenarios)) stop("No MARKET residual scenarios were produced")
market_scenarios[, scenario_name:=factor(scenario_name, levels=scenario_order)]
setorder(market_scenarios, horizon_sessions, model_name, scenario_name)
market_scenarios[, scenario_name:=as.character(scenario_name)]

market_check <- market_scenarios[, .(p=sum(scenario_probability)), by=.(horizon_sessions,model_name)]
if(any(abs(market_check$p-1) > 1e-8)) stop("MARKET scenario probabilities do not sum to 1")
msg_local("MARKET scenarios  : ", nrow(market_scenarios), " rows")

# Latest FX walk-forward run with ZERO predictions for every requested currency/horizon.
forecast_currencies <- DBI::dbGetQuery(con, paste0(
  "SELECT DISTINCT CASE WHEN n.normalized_currency='GBp' THEN 'GBP' ELSE n.normalized_currency END AS currency_code\n",
  "FROM yahoo_finance.current_market_forecasts f\n",
  "JOIN yahoo_finance.currency_normalization n USING (instrument_id)\n",
  "WHERE f.run_id=", DBI::dbQuoteString(con, run_id), "\n",
  "  AND f.horizon_sessions IN (", market_horizons_sql, ")\n",
  "  AND COALESCE(n.normalized_currency,'') NOT IN ('','EUR')"
))$currency_code
forecast_currencies <- unique(forecast_currencies[nzchar(forecast_currencies)])

fx_scenarios <- data.table(
  currency_code="EUR",
  horizon_sessions=horizons,
  model_name="zero",
  scenario_name="SIN_EFECTO_FX",
  observations=NA_integer_,
  scenario_probability=1,
  representative_fx_return=0
)

if(length(forecast_currencies)) {
  quoted_currencies <- paste(DBI::dbQuoteString(con, forecast_currencies), collapse=",")
  fx_run <- DBI::dbGetQuery(con, paste0("
SELECT run_id, MAX(created_at) AS created_at
FROM yahoo_finance.fx_walkforward_predictions
WHERE model_name='zero'
  AND currency_code IN (", quoted_currencies, ")
  AND horizon_sessions IN (", market_horizons_sql, ")
GROUP BY run_id
ORDER BY MAX(created_at) DESC
LIMIT 1
"))
  if(!nrow(fx_run)) stop("No FX ZERO walk-forward run found for required currencies")
  fx_run_id <- as.character(fx_run$run_id[1])
  msg_local("FX walk-forward   : ", fx_run_id)

  fx_extra <- as.data.table(DBI::dbGetQuery(con, paste0("
WITH base AS (
  SELECT currency_code, horizon_sessions, model_name, actual_return AS fx_return
  FROM yahoo_finance.fx_walkforward_predictions
  WHERE run_id=", DBI::dbQuoteString(con, fx_run_id), "
    AND model_name='zero'
    AND currency_code IN (", quoted_currencies, ")
    AND horizon_sessions IN (", market_horizons_sql, ")
    AND actual_return IS NOT NULL
), bounds AS (
  SELECT
    currency_code,
    horizon_sessions,
    model_name,
    percentile_cont(0.025) WITHIN GROUP (ORDER BY fx_return) AS q025,
    percentile_cont(0.25)  WITHIN GROUP (ORDER BY fx_return) AS q250,
    percentile_cont(0.75)  WITHIN GROUP (ORDER BY fx_return) AS q750,
    percentile_cont(0.975) WITHIN GROUP (ORDER BY fx_return) AS q975
  FROM base
  GROUP BY currency_code, horizon_sessions, model_name
), classified AS (
  SELECT
    b.currency_code,
    b.horizon_sessions,
    b.model_name,
    CASE
      WHEN b.fx_return < x.q025 THEN 'BAJA_SIGNIFICATIVA'
      WHEN b.fx_return < x.q250 THEN 'BAJA_MODERADA'
      WHEN b.fx_return <= x.q750 THEN 'ESTABLE'
      WHEN b.fx_return <= x.q975 THEN 'SUBIDA_MODERADA'
      ELSE 'SUBIDA_SIGNIFICATIVA'
    END AS scenario_name,
    b.fx_return
  FROM base b
  JOIN bounds x USING (currency_code,horizon_sessions,model_name)
)
SELECT
  currency_code,
  horizon_sessions,
  model_name,
  scenario_name,
  COUNT(*)::bigint AS observations,
  COUNT(*)::double precision /
    SUM(COUNT(*)) OVER (PARTITION BY currency_code,horizon_sessions,model_name) AS scenario_probability,
  AVG(fx_return)::double precision AS representative_fx_return
FROM classified
GROUP BY currency_code,horizon_sessions,model_name,scenario_name
ORDER BY currency_code,horizon_sessions,scenario_name
")))
  if(!nrow(fx_extra)) stop("No non-EUR FX scenarios were produced")
  fx_scenarios <- rbindlist(list(fx_scenarios, fx_extra), fill=TRUE)
}

fx_check <- fx_scenarios[, .(p=sum(scenario_probability)), by=.(currency_code,horizon_sessions)]
if(any(abs(fx_check$p-1) > 1e-8)) stop("FX scenario probabilities do not sum to 1")
msg_local("FX scenarios      : ", nrow(fx_scenarios), " rows")

# Forecasts plus normalized price units and current FX.
forecast_sql <- paste0("
WITH latest_fx AS (
  SELECT DISTINCT ON (moneda)
    moneda,
    fecha,
    eur_to_currency::double precision AS eur_to_currency,
    currency_to_eur::double precision AS currency_to_eur
  FROM yahoo_finance.fx_rates
  WHERE fecha <= ", DBI::dbQuoteString(con, as.character(as_of_date)), "
  ORDER BY moneda, fecha DESC
)
SELECT
  f.run_id,
  f.instrument_id,
  f.symbol,
  f.instrument_type,
  f.exchange_code,
  f.region_code,
  n.source_currency AS original_currency_code,
  n.normalized_currency AS fx_currency_code,
  n.price_factor::double precision AS price_unit_factor,
  f.as_of_date,
  f.horizon_sessions,
  f.return_model,
  f.probability_model,
  f.predicted_probability,
  (f.base_adj_close*n.price_factor)::double precision AS entry_price_local,
  (f.predicted_adj_close*n.price_factor)::double precision AS central_target_price_local,
  f.predicted_return::double precision AS central_market_return,
  CASE WHEN n.normalized_currency='EUR' THEN 1.0 ELSE x.eur_to_currency END AS eur_to_currency,
  CASE WHEN n.normalized_currency='EUR' THEN 1.0 ELSE x.currency_to_eur END AS currency_to_eur
FROM yahoo_finance.current_market_forecasts f
JOIN yahoo_finance.currency_normalization n USING (instrument_id)
LEFT JOIN latest_fx x ON x.moneda=n.normalized_currency
WHERE f.run_id=", DBI::dbQuoteString(con, run_id), "
  AND f.horizon_sessions IN (", market_horizons_sql, ")
  AND n.normalized_currency IN ('EUR','USD','GBP')
")
forecasts <- as.data.table(DBI::dbGetQuery(con, forecast_sql))
if(!nrow(forecasts)) stop("No normalized forecasts found for selected run")

invalid_forecast <-
  !is.finite(forecasts$entry_price_local) | forecasts$entry_price_local <= 0 |
  !is.finite(forecasts$central_target_price_local) | forecasts$central_target_price_local <= 0 |
  !is.finite(forecasts$central_market_return) |
  !is.finite(forecasts$eur_to_currency) | forecasts$eur_to_currency <= 0 |
  !is.finite(forecasts$currency_to_eur) | forecasts$currency_to_eur <= 0
if(any(invalid_forecast)) {
  msg_local("[WARNING] Excluding invalid forecast rows: ", sum(invalid_forecast))
  forecasts <- forecasts[!invalid_forecast]
}
if(!nrow(forecasts)) stop("All forecasts were excluded by validation")
msg_local("Valid forecasts    : ", format(nrow(forecasts), big.mark=","))

# Cross forecasts x budgets x five MARKET scenarios x five FX scenarios.
base <- forecasts[rep(seq_len(.N), each=length(budgets))]
base[, budget_eur:=rep(budgets, times=nrow(forecasts))]

base <- merge(
  base,
  market_scenarios[, .(
    horizon_sessions,
    market_model=model_name,
    market_scenario=scenario_name,
    market_probability=scenario_probability,
    market_residual=representative_residual
  )],
  by="horizon_sessions",
  allow.cartesian=TRUE
)
base <- merge(
  base,
  fx_scenarios[, .(
    fx_currency_code=currency_code,
    horizon_sessions,
    fx_scenario=scenario_name,
    fx_probability=scenario_probability,
    fx_return=representative_fx_return
  )],
  by=c("fx_currency_code","horizon_sessions"),
  allow.cartesian=TRUE
)
if(!nrow(base)) stop("Scenario merge produced zero rows")

base[, shares:=floor((budget_eur*eur_to_currency)/entry_price_local)]
base[, invested_local:=as.numeric(shares)*entry_price_local]
base[, cash_local:=budget_eur*eur_to_currency-invested_local]
base[, cash_eur:=cash_local*currency_to_eur]
base[, market_scenario_return:=pmax(-0.999999, central_market_return+market_residual)]
base[, joint_probability:=market_probability*fx_probability]
base[, scenario_price_local:=entry_price_local*(1+market_scenario_return)]
base[, future_position_local:=as.numeric(shares)*scenario_price_local]
base[, scenario_currency_to_eur:=currency_to_eur*(1+fx_return)]
base[, scenario_currency_to_eur:=pmax(scenario_currency_to_eur, .Machine$double.eps)]
base[, invested_eur:=invested_local*currency_to_eur]
base[, future_value_eur:=future_position_local*scenario_currency_to_eur+cash_eur]
base[, market_effect_eur:=invested_eur*market_scenario_return]
base[, fx_effect_eur:=invested_eur*fx_return]
base[, interaction_effect_eur:=invested_eur*market_scenario_return*fx_return]
base[, profit_loss_eur:=market_effect_eur+fx_effect_eur+interaction_effect_eur]
base[, calculated_at:=Sys.time()]

# Destination column order. simulation_id is generated by PostgreSQL.
out <- base[, .(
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
  shares=as.numeric(shares),
  invested_local,
  cash_local,
  cash_eur,
  market_scenario,
  market_probability,
  market_residual,
  market_scenario_return,
  fx_scenario,
  fx_probability,
  fx_return,
  joint_probability,
  scenario_price_local,
  future_position_local,
  scenario_currency_to_eur,
  future_value_eur,
  market_effect_eur,
  fx_effect_eur,
  interaction_effect_eur,
  profit_loss_eur,
  calculated_at
)]

# Validations before writing.
if(any(!is.finite(out$joint_probability)) || any(out$joint_probability < 0))
  stop("Invalid joint probabilities")
if(any(!is.finite(out$future_value_eur)) || any(out$future_value_eur < 0))
  stop("Invalid future values")
if(any(out$shares < 0 | out$shares != floor(out$shares)))
  stop("Invalid integer share counts")

prob_check <- out[, .(probability_sum=sum(joint_probability)), by=.(run_id,instrument_id,symbol,horizon_sessions,budget_eur)]
if(any(abs(prob_check$probability_sum-1) > 1e-6))
  stop("Joint probabilities do not sum to 1 for every combination")

entry_error <- out[, max(abs(budget_eur-(invested_local*currency_to_eur+cash_eur)), na.rm=TRUE)]
if(!is.finite(entry_error) || entry_error > 1e-6)
  stop("Entry accounting identity failed. Max error EUR=", entry_error)

attrib_error <- out[, max(abs(profit_loss_eur-market_effect_eur-fx_effect_eur-interaction_effect_eur), na.rm=TRUE)]
if(!is.finite(attrib_error) || attrib_error > 1e-6)
  stop("P/L attribution identity failed. Max error EUR=", attrib_error)

msg_local("Prepared rows      : ", format(nrow(out), big.mark=","))
msg_local("Combinations      : ", format(nrow(prob_check), big.mark=","))
msg_local("Entry max error   : ", format(entry_error, scientific=TRUE))
msg_local("Attrib max error  : ", format(attrib_error, scientific=TRUE))

# Atomic replacement for this run, or complete rebuild only when explicitly requested.
DBI::dbBegin(con)
write_ok <- FALSE
tryCatch({
  if(rebuild_all) {
    msg_local("[WRITE] TRUNCATE investment_simulations")
    DBI::dbExecute(con, "TRUNCATE TABLE yahoo_finance.investment_simulations RESTART IDENTITY")
  } else {
    msg_local("[WRITE] Replacing run_id=", run_id)
    DBI::dbExecute(
      con,
      "DELETE FROM yahoo_finance.investment_simulations WHERE run_id=$1",
      params=list(run_id)
    )
  }
  DBI::dbAppendTable(
    con,
    DBI::Id(schema="yahoo_finance",table="investment_simulations"),
    as.data.frame(out),
    copy=TRUE
  )
  DBI::dbCommit(con)
  write_ok <- TRUE
}, error=function(e) {
  if(DBI::dbIsValid(con)) DBI::dbRollback(con)
  stop(e)
})
if(!write_ok) stop("Investment simulation write did not complete")

DBI::dbExecute(con, "CREATE INDEX IF NOT EXISTS investment_simulations_run_idx ON yahoo_finance.investment_simulations(run_id)")
DBI::dbExecute(con, "CREATE INDEX IF NOT EXISTS investment_simulations_lookup_idx ON yahoo_finance.investment_simulations(run_id,instrument_id,horizon_sessions,budget_eur)")
DBI::dbExecute(con, "CREATE INDEX IF NOT EXISTS investment_simulations_scenario_idx ON yahoo_finance.investment_simulations(run_id,horizon_sessions,market_scenario,fx_scenario)")
DBI::dbExecute(con, "ANALYZE yahoo_finance.investment_simulations")

# Summary view consumed by analysis and reports.
summary_sql <- sprintf("
CREATE OR REPLACE VIEW yahoo_finance.investment_simulation_summary AS
WITH aggregated AS (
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
    invested_local*currency_to_eur AS invested_eur,
    cash_local,
    cash_eur,
    SUM(future_value_eur*joint_probability) AS expected_future_value_eur,
    SUM(profit_loss_eur*joint_probability) AS expected_profit_loss_eur,
    SUM(profit_loss_eur*joint_probability)/NULLIF(budget_eur,0) AS expected_return_eur,
    SUM(joint_probability) FILTER (WHERE profit_loss_eur > %1$.12f) AS probability_profit,
    SUM(joint_probability) FILTER (WHERE profit_loss_eur < -%1$.12f) AS probability_loss,
    SUM(joint_probability) FILTER (WHERE ABS(profit_loss_eur) <= %1$.12f) AS probability_flat,
    SUM(market_effect_eur*joint_probability) AS expected_market_effect_eur,
    SUM(fx_effect_eur*joint_probability) AS expected_fx_effect_eur,
    SUM(interaction_effect_eur*joint_probability) AS expected_interaction_effect_eur,
    MIN(future_value_eur) AS minimum_future_value_eur,
    MAX(future_value_eur) AS maximum_future_value_eur,
    MAX(calculated_at) AS calculated_at
  FROM yahoo_finance.investment_simulations
  GROUP BY
    run_id,as_of_date,instrument_id,symbol,instrument_type,exchange_code,region_code,
    original_currency_code,fx_currency_code,price_unit_factor,horizon_sessions,
    return_model,probability_model,predicted_probability,budget_eur,eur_to_currency,
    currency_to_eur,entry_price_local,central_target_price_local,central_market_return,
    shares,invested_local,cash_local,cash_eur
), most_probable AS (
  SELECT DISTINCT ON (run_id,instrument_id,horizon_sessions,budget_eur)
    run_id,
    instrument_id,
    horizon_sessions,
    budget_eur,
    market_scenario AS most_probable_market_scenario,
    fx_scenario AS most_probable_fx_scenario,
    joint_probability AS most_probable_joint_probability
  FROM yahoo_finance.investment_simulations
  ORDER BY run_id,instrument_id,horizon_sessions,budget_eur,joint_probability DESC,market_scenario,fx_scenario
)
SELECT
  a.run_id,a.as_of_date,a.instrument_id,a.symbol,a.instrument_type,a.exchange_code,
  a.region_code,a.original_currency_code,a.fx_currency_code,a.price_unit_factor,
  a.horizon_sessions,a.return_model,a.probability_model,a.predicted_probability,
  a.budget_eur,a.eur_to_currency,a.currency_to_eur,a.entry_price_local,
  a.central_target_price_local,a.central_market_return,a.shares,a.invested_local,
  a.invested_eur,a.cash_local,a.cash_eur,a.expected_future_value_eur,
  a.expected_profit_loss_eur,a.expected_return_eur,
  COALESCE(a.probability_profit,0) AS probability_profit,
  COALESCE(a.probability_loss,0) AS probability_loss,
  COALESCE(a.probability_flat,0) AS probability_flat,
  a.expected_market_effect_eur,a.expected_fx_effect_eur,
  a.expected_interaction_effect_eur,a.minimum_future_value_eur,
  a.maximum_future_value_eur,m.most_probable_market_scenario,
  m.most_probable_fx_scenario,m.most_probable_joint_probability,a.calculated_at
FROM aggregated a
JOIN most_probable m USING (run_id,instrument_id,horizon_sessions,budget_eur)
", flat_tolerance)
DBI::dbExecute(con, summary_sql)

# Post-load validations.
validation <- DBI::dbGetQuery(con, "
WITH x AS (
  SELECT run_id,instrument_id,symbol,horizon_sessions,budget_eur,
         SUM(joint_probability) AS probability_sum
  FROM yahoo_finance.investment_simulations
  WHERE run_id=$1
  GROUP BY run_id,instrument_id,symbol,horizon_sessions,budget_eur
)
SELECT
  COUNT(*) AS combinations,
  MIN(probability_sum) AS min_probability_sum,
  AVG(probability_sum) AS avg_probability_sum,
  MAX(probability_sum) AS max_probability_sum,
  COUNT(*) FILTER (WHERE ABS(probability_sum-1.0)>0.000001) AS probability_errors
FROM x
", params=list(run_id))
summary_count <- DBI::dbGetQuery(con, "
SELECT COUNT(*) AS rows, COUNT(DISTINCT instrument_id) AS instruments
FROM yahoo_finance.investment_simulation_summary
WHERE run_id=$1
", params=list(run_id))

print(validation)
print(summary_count)
if(validation$probability_errors[1] != 0) stop("Post-load probability validation failed")
if(summary_count$rows[1] <= 0) stop("investment_simulation_summary is empty")

msg_local("============================================================")
msg_local("[OK] INVESTMENT SIMULATIONS COMPLETE")
msg_local("============================================================")
msg_local("Run ID             : ", run_id)
msg_local("Detailed rows      : ", format(nrow(out), big.mark=","))
msg_local("Summary rows       : ", format(summary_count$rows[1], big.mark=","))
msg_local("Instruments        : ", format(summary_count$instruments[1], big.mark=","))
msg_local("Destination        : yahoo_finance.investment_simulations")
msg_local("Summary view       : yahoo_finance.investment_simulation_summary")
