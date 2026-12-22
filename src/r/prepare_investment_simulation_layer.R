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
.audit_trace_file <- "prepare_investment_simulation_layer.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))

# =============================================================================
# PREPARE INVESTMENT SIMULATION LAYER
# =============================================================================
#
# Objetivo:
#   Preparar de forma idempotente la capa PostgreSQL necesaria antes de
#   ejecutar build_investment_simulations.R.
#
# Crea o actualiza:
#   - yahoo_finance.currency_normalization
#   - yahoo_finance.current_market_forecasts
#   - yahoo_finance.market_backtest_actual_quality
#   - yahoo_finance.market_backtest_residuals
#
# NO crea escenarios MARKET ni FX.
# build_investment_simulations.R los calcula dinámicamente utilizando:
#   - market_backtest_residuals
#   - fx_walkforward_predictions
#   - fx_rates
#
# Modelos operativos:
#   Retorno:
#     H5  -> OLS
#     H60 -> OLS
#
#   Probabilidad:
#     H5  -> XGB
#     H60 -> GLM
#
# Calidad MARKET:
#   Los datos originales NO se borran ni modifican.
#   Solo se excluyen de la calibración residual observaciones con:
#     - precio ausente;
#     - precio <= 0;
#     - retorno <= -95%;
#     - retorno > +1000%;
#     - H5  con retorno > +200%;
#     - H60 con retorno > +500%.
#
# Ejecución:
#
#   cd ~/curso_ia
#   Rscript src/r/prepare_investment_simulation_layer.R
#
# Validación de sintaxis:
#
#   Rscript -e "parse(file='src/r/prepare_investment_simulation_layer.R');
#               cat('[OK] prepare_investment_simulation_layer.R SYNTAX\n')"
#
# =============================================================================

options(stringsAsFactors=FALSE)

home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)){
  stop("HOME environment variable is empty")
}

project_dir <- normalizePath(
  file.path(home_dir,"curso_ia"),
  mustWork=TRUE
)

source(
  file.path(
    project_dir,
    "src",
    "r",
    "pipeline_common.R"
  )
)

msg_local <- function(...){
  cat(
    format(Sys.time(),"%H:%M:%S"),
    " ",
    paste0(...,collapse=""),
    "\n",
    sep=""
  )
}

msg_local("============================================================")
msg_local("PREPARE INVESTMENT SIMULATION LAYER")
msg_local("============================================================")

con <- db_connect()

on.exit({
  if(!is.null(con) && DBI::dbIsValid(con)){
    DBI::dbDisconnect(con)
    msg_local("PostgreSQL connection closed")
  }
},add=TRUE)

if(!DBI::dbIsValid(con)){
  stop("PostgreSQL connection is not valid")
}

# =============================================================================
# 1. VALIDATE SOURCE TABLES
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("VALIDATING SOURCE TABLES")
msg_local("------------------------------------------------------------")

required_sources <- c(
  "instrument_master",
  "predicted_models"
)

existing_sources <- DBI::dbGetQuery(
  con,
  sprintf(
    "
    SELECT table_name
    FROM information_schema.tables
    WHERE table_schema='yahoo_finance'
      AND table_name IN (%s)
    ",
    paste(
      DBI::dbQuoteString(con,required_sources),
      collapse=","
    )
  )
)$table_name

missing_sources <- setdiff(
  required_sources,
  existing_sources
)

if(length(missing_sources)){
  stop(
    "Missing source PostgreSQL tables: ",
    paste(missing_sources,collapse=", ")
  )
}

msg_local(
  "Source tables OK: ",
  paste(required_sources,collapse=", ")
)

# =============================================================================
# 2. CURRENCY NORMALIZATION
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("CREATING currency_normalization")
msg_local("------------------------------------------------------------")

DBI::dbExecute(
  con,
  "
  CREATE OR REPLACE VIEW yahoo_finance.currency_normalization AS
  SELECT
      instrument_id,
      symbol,
      exchange_code,
      currency_code AS source_currency,

      CASE
          WHEN currency_code='GBp' THEN 'GBP'
          ELSE currency_code
      END AS normalized_currency,

      CASE
          WHEN currency_code='GBp'
              THEN 0.01::double precision
          ELSE 1.0::double precision
      END AS price_factor,

      financial_currency_code,
      is_active

  FROM yahoo_finance.instrument_master
  "
)

currency_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      source_currency,
      normalized_currency,
      price_factor,
      COUNT(*) AS instruments

  FROM yahoo_finance.currency_normalization

  WHERE is_active

  GROUP BY
      source_currency,
      normalized_currency,
      price_factor

  ORDER BY instruments DESC
  "
)

if(!nrow(currency_check)){
  stop("currency_normalization is empty")
}

gbp_check <- currency_check[
  !is.na(currency_check$source_currency) &
  currency_check$source_currency=="GBp",
  ,
  drop=FALSE
]

if(nrow(gbp_check)){
  if(
    anyNA(gbp_check$normalized_currency) ||
    anyNA(gbp_check$price_factor) ||
    any(gbp_check$normalized_currency!="GBP") ||
    any(abs(gbp_check$price_factor-0.01)>1e-12)
  ){
    stop("GBp normalization validation failed")
  }
}

msg_local(
  "currency_normalization OK | groups=",
  nrow(currency_check)
)

# =============================================================================
# 3. CURRENT MARKET FORECASTS
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("CREATING current_market_forecasts")
msg_local("------------------------------------------------------------")

DBI::dbExecute(
  con,
  "
  CREATE OR REPLACE VIEW yahoo_finance.current_market_forecasts AS

  -- -------------------------------------------------------------------------
  -- 1. Seleccionamos el run de forecast más reciente.
  --    La fecha global identifica el lote, pero NO se utiliza para obligar
  --    a todos los instrumentos a compartir exactamente el mismo as_of_date.
  -- -------------------------------------------------------------------------
  WITH latest_batch AS (
      SELECT
          run_id,
          MAX(as_of_date) AS max_as_of_date,
          MAX(generated_at) AS generated_at
      FROM yahoo_finance.predicted_models
      WHERE record_type='forecast'
      GROUP BY run_id
  ),

  latest_run AS (
      SELECT run_id
      FROM latest_batch
      ORDER BY
          max_as_of_date DESC,
          generated_at DESC,
          run_id DESC
      LIMIT 1
  ),

  -- -------------------------------------------------------------------------
  -- 2. Anchors directos H5/H60 pertenecientes exclusivamente al run activo.
  -- -------------------------------------------------------------------------
  direct_forecasts AS (
      SELECT p.*
      FROM yahoo_finance.predicted_models p
      JOIN latest_run l
        ON l.run_id=p.run_id
      WHERE p.record_type='forecast'
        AND p.horizon_sessions IN (5,60)
        AND p.step_sessions=p.horizon_sessions
  ),

  -- -------------------------------------------------------------------------
  -- 3. Para cada instrumento/horizonte/modelo conservamos su último anchor
  --    disponible. Esto permite que un instrumento termine el 10/12 aunque
  --    el máximo global del run sea 11/12.
  -- -------------------------------------------------------------------------
  latest_direct AS (
      SELECT *
      FROM (
          SELECT
              p.*,
              ROW_NUMBER() OVER (
                  PARTITION BY
                      p.run_id,
                      p.instrument_id,
                      p.horizon_sessions,
                      p.model_name
                  ORDER BY
                      p.as_of_date DESC,
                      p.generated_at DESC
              ) AS rn
          FROM direct_forecasts p
      ) x
      WHERE rn=1
  ),

  -- -------------------------------------------------------------------------
  -- 4. Forecast puntual de retorno.
  --    Mantener OLS como modelo de magnitud actualmente validado.
  -- -------------------------------------------------------------------------
  return_forecast AS (
      SELECT
          p.run_id,
          p.instrument_id,
          p.symbol,
          p.instrument_type,
          p.exchange_code,
          p.region_code,
          p.currency_code,
          p.as_of_date,
          p.horizon_sessions,
          p.step_sessions,
          p.base_adj_close,
          p.predicted_return,
          p.predicted_log_return,
          p.predicted_adj_close,
          p.model_name AS return_model,
          p.generated_at
      FROM latest_direct p
      WHERE p.model_name='ols'
  ),

  -- -------------------------------------------------------------------------
  -- 5. Modelo probabilístico:
  --       H5  -> XGB
  --       H60 -> GLM
  -- -------------------------------------------------------------------------
  probability_forecast AS (
      SELECT
          p.run_id,
          p.instrument_id,
          p.as_of_date,
          p.horizon_sessions,
          p.step_sessions,
          p.predicted_probability,
          p.model_name AS probability_model
      FROM latest_direct p
      WHERE
          (p.horizon_sessions=5  AND p.model_name='xgb')
          OR
          (p.horizon_sessions=60 AND p.model_name='glm')
  )

  -- -------------------------------------------------------------------------
  -- 6. Unimos retorno y probabilidad para el MISMO instrumento, horizonte
  --    y fecha efectiva del último anchor disponible.
  -- -------------------------------------------------------------------------
  SELECT
      r.run_id,
      r.instrument_id,
      r.symbol,
      r.instrument_type,
      r.exchange_code,
      r.region_code,
      r.currency_code,
      r.as_of_date,
      r.horizon_sessions,
      r.step_sessions,
      r.return_model,
      q.probability_model,
      r.base_adj_close,
      r.predicted_return,
      r.predicted_log_return,
      r.predicted_adj_close,
      q.predicted_probability,
      r.generated_at
  FROM return_forecast r
  LEFT JOIN probability_forecast q
    ON q.run_id=r.run_id
   AND q.instrument_id=r.instrument_id
   AND q.as_of_date=r.as_of_date
   AND q.horizon_sessions=r.horizon_sessions
   AND q.step_sessions=r.step_sessions
  "
)

forecast_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      run_id,
      MAX(as_of_date) AS as_of_date,
      COUNT(*) AS rows,
      COUNT(DISTINCT instrument_id) AS instruments,
      COUNT(DISTINCT horizon_sessions) AS horizons

  FROM yahoo_finance.current_market_forecasts

  GROUP BY run_id

  ORDER BY
      MAX(as_of_date) DESC,
      run_id DESC
  "
)

if(!nrow(forecast_check)){
  stop("current_market_forecasts is empty")
}

if(as.integer(forecast_check$horizons[1])!=2L){
  stop(
    "Expected H5 and H60 in current_market_forecasts, found horizons=",
    forecast_check$horizons[1]
  )
}

msg_local(
  "current_market_forecasts OK | run=",
  forecast_check$run_id[1],
  " | as_of=",
  as.character(forecast_check$as_of_date[1]),
  " | rows=",
  format(forecast_check$rows[1],big.mark=","),
  " | instruments=",
  format(forecast_check$instruments[1],big.mark=",")
)

# =============================================================================
# 4. MARKET BACKTEST QUALITY
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("CREATING market_backtest_actual_quality")
msg_local("------------------------------------------------------------")

DBI::dbExecute(
  con,
  "
  CREATE OR REPLACE VIEW yahoo_finance.market_backtest_actual_quality AS

  WITH actual_unique AS (

      SELECT DISTINCT
          p.instrument_id,
          p.symbol,
          p.instrument_type,
          p.exchange_code,
          p.region_code,
          p.currency_code,
          p.as_of_date,
          p.realized_date,
          p.horizon_sessions,
          p.base_adj_close,
          p.actual_adj_close,
          p.actual_return

      FROM yahoo_finance.predicted_models p

      WHERE p.record_type='backtest'
        AND p.actual_return IS NOT NULL

  )

  SELECT
      a.*,

      CASE
          WHEN base_adj_close IS NULL
            OR actual_adj_close IS NULL
              THEN 'MISSING_PRICE'

          WHEN base_adj_close<=0
            OR actual_adj_close<=0
              THEN 'NON_POSITIVE_PRICE'

          WHEN actual_return<=-0.95
              THEN 'EXTREME_DROP_OR_SCALE_CHANGE'

          WHEN actual_return>10
              THEN 'EXTREME_RETURN_GT_1000PCT'

          WHEN horizon_sessions=5
           AND actual_return>2
              THEN 'EXTREME_H5_GT_200PCT'

          WHEN horizon_sessions=60
           AND actual_return>5
              THEN 'EXTREME_H60_GT_500PCT'

          ELSE 'VALID_FOR_ROBUST_CALIBRATION'
      END AS quality_status,

      (
          base_adj_close IS NOT NULL
          AND actual_adj_close IS NOT NULL
          AND base_adj_close>0
          AND actual_adj_close>0
          AND actual_return>-0.95
          AND actual_return<=10
          AND NOT (
              horizon_sessions=5
              AND actual_return>2
          )
          AND NOT (
              horizon_sessions=60
              AND actual_return>5
          )
      ) AS valid_for_calibration

  FROM actual_unique a
  "
)

quality_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      horizon_sessions,
      quality_status,
      COUNT(*) AS observations

  FROM yahoo_finance.market_backtest_actual_quality

  GROUP BY
      horizon_sessions,
      quality_status

  ORDER BY
      horizon_sessions,
      observations DESC
  "
)

if(!nrow(quality_check)){
  stop("market_backtest_actual_quality is empty")
}

valid_quality <- sum(
  quality_check$observations[
    quality_check$quality_status=="VALID_FOR_ROBUST_CALIBRATION"
  ],
  na.rm=TRUE
)

if(!is.finite(valid_quality) || valid_quality<=0){
  stop("No valid MARKET observations remain after quality filtering")
}

msg_local(
  "market_backtest_actual_quality OK | valid observations=",
  format(valid_quality,big.mark=",")
)

# =============================================================================
# 5. MARKET BACKTEST RESIDUALS
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("CREATING market_backtest_residuals")
msg_local("------------------------------------------------------------")

# CREATE OR REPLACE VIEW is sufficient because the definitive column structure
# is now stable. We avoid dropping the object unnecessarily.

DBI::dbExecute(
  con,
  "
  CREATE OR REPLACE VIEW yahoo_finance.market_backtest_residuals AS

  SELECT
      p.prediction_id,
      p.run_id,
      p.instrument_id,
      p.symbol,
      p.instrument_type,
      p.exchange_code,
      p.region_code,
      p.currency_code,
      p.as_of_date,
      p.realized_date,
      p.horizon_sessions,
      p.model_name,
      p.base_adj_close,
      p.predicted_return,
      p.actual_return,
      p.predicted_adj_close,
      p.actual_adj_close,
      p.predicted_probability,
      p.actual_return-p.predicted_return AS residual

  FROM yahoo_finance.predicted_models p

  JOIN yahoo_finance.market_backtest_actual_quality q
    ON q.instrument_id=p.instrument_id
   AND q.as_of_date=p.as_of_date
   AND q.realized_date=p.realized_date
   AND q.horizon_sessions=p.horizon_sessions

  WHERE p.record_type='backtest'
    AND q.valid_for_calibration
    AND (
         (
             p.horizon_sessions=5
             AND p.model_name IN ('ols','xgb')
         )
         OR
         (
             p.horizon_sessions=60
             AND p.model_name IN ('ols','glm')
         )
    )
  "
)

residual_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      horizon_sessions,
      model_name,
      COUNT(*) AS observations,
      AVG(residual) AS residual_mean,
      STDDEV_SAMP(residual) AS residual_sd

  FROM yahoo_finance.market_backtest_residuals

  GROUP BY
      horizon_sessions,
      model_name

  ORDER BY
      horizon_sessions,
      model_name
  "
)

if(!nrow(residual_check)){
  stop("market_backtest_residuals is empty")
}

required_keys <- c(
  "5:ols",
  "5:xgb",
  "60:ols",
  "60:glm"
)

available_keys <- paste(
  residual_check$horizon_sessions,
  residual_check$model_name,
  sep=":"
)

missing_keys <- setdiff(
  required_keys,
  available_keys
)

if(length(missing_keys)){
  stop(
    "Missing MARKET residual model/horizon combinations: ",
    paste(missing_keys,collapse=", ")
  )
}

msg_local("MARKET residual coverage:")

for(i in seq_len(nrow(residual_check))){
  msg_local(
    "  H",
    residual_check$horizon_sessions[i],
    " | ",
    toupper(residual_check$model_name[i]),
    " | observations=",
    format(
      residual_check$observations[i],
      big.mark=","
    ),
    " | mean=",
    format(
      residual_check$residual_mean[i],
      digits=6
    ),
    " | sd=",
    format(
      residual_check$residual_sd[i],
      digits=6
    )
  )
}

# =============================================================================
# 6. VALIDATE FX INPUTS
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("VALIDATING FX INPUTS")
msg_local("------------------------------------------------------------")

fx_required <- c(
  "fx_walkforward_predictions",
  "fx_rates"
)

fx_existing <- DBI::dbGetQuery(
  con,
  sprintf(
    "
    SELECT table_name
    FROM information_schema.tables
    WHERE table_schema='yahoo_finance'
      AND table_name IN (%s)
    ",
    paste(
      DBI::dbQuoteString(con,fx_required),
      collapse=","
    )
  )
)$table_name

fx_missing <- setdiff(
  fx_required,
  fx_existing
)

if(length(fx_missing)){
  stop(
    "Missing FX source tables required for investment simulations: ",
    paste(fx_missing,collapse=", ")
  )
}

fx_wf_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      currency_code,
      horizon_sessions,
      COUNT(*) AS observations

  FROM yahoo_finance.fx_walkforward_predictions

  WHERE model_name='zero'

  GROUP BY
      currency_code,
      horizon_sessions

  ORDER BY
      currency_code,
      horizon_sessions
  "
)

if(!nrow(fx_wf_check)){
  stop("No ZERO FX walk-forward predictions are available")
}

fx_rates_check <- DBI::dbGetQuery(
  con,
  "
  SELECT
      COUNT(*) AS rows,
      COUNT(DISTINCT moneda) AS currencies,
      MIN(fecha) AS first_date,
      MAX(fecha) AS last_date

  FROM yahoo_finance.fx_rates
  "
)

if(!nrow(fx_rates_check) || fx_rates_check$rows[1]<=0){
  stop("fx_rates is empty")
}

msg_local(
  "FX ZERO walk-forward combinations: ",
  nrow(fx_wf_check)
)

msg_local(
  "FX rates rows: ",
  format(fx_rates_check$rows[1],big.mark=","),
  " | currencies=",
  fx_rates_check$currencies[1],
  " | period=",
  as.character(fx_rates_check$first_date[1]),
  " -> ",
  as.character(fx_rates_check$last_date[1])
)

# =============================================================================
# 7. FINAL READINESS CHECK
# =============================================================================

msg_local("------------------------------------------------------------")
msg_local("FINAL INVESTMENT-LAYER READINESS CHECK")
msg_local("------------------------------------------------------------")

downstream_required <- c(
  "current_market_forecasts",
  "currency_normalization",
  "market_backtest_residuals",
  "fx_walkforward_predictions",
  "fx_rates"
)

downstream_existing <- DBI::dbGetQuery(
  con,
  sprintf(
    "
    SELECT table_name
    FROM information_schema.tables
    WHERE table_schema='yahoo_finance'
      AND table_name IN (%s)

    UNION

    SELECT table_name
    FROM information_schema.views
    WHERE table_schema='yahoo_finance'
      AND table_name IN (%s)
    ",
    paste(
      DBI::dbQuoteString(con,downstream_required),
      collapse=","
    ),
    paste(
      DBI::dbQuoteString(con,downstream_required),
      collapse=","
    )
  )
)$table_name

downstream_missing <- setdiff(
  downstream_required,
  downstream_existing
)

if(length(downstream_missing)){
  stop(
    "Investment simulation layer is incomplete: ",
    paste(downstream_missing,collapse=", ")
  )
}

msg_local("============================================================")
msg_local("INVESTMENT SIMULATION LAYER READY")
msg_local("============================================================")

msg_local(
  "Forecast run        : ",
  forecast_check$run_id[1]
)

msg_local(
  "Forecast as-of      : ",
  as.character(forecast_check$as_of_date[1])
)

msg_local(
  "Forecast rows       : ",
  format(forecast_check$rows[1],big.mark=",")
)

msg_local(
  "Forecast instruments: ",
  format(forecast_check$instruments[1],big.mark=",")
)

msg_local(
  "MARKET residual sets: ",
  nrow(residual_check)
)

msg_local(
  "FX ZERO sets        : ",
  nrow(fx_wf_check)
)

msg_local(
  "Next stage          : src/r/build_investment_simulations.R"
)

msg_local("============================================================")
