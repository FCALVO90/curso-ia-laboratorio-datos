# ============================================================================
# PHASE 3: BUILD AND BACKTEST 10 PORTFOLIO STRATEGIES
# ============================================================================
# READS:
#   yahoo_finance.predicted_models
#   yahoo_finance.model_evaluation_metrics
#   yahoo_finance.price_bar_daily
#
# WRITES:
#   yahoo_finance.portfolio_simulations
#
# PURPOSE:
#   1. Seleccionar el mejor modelo disponible de H5 y H60.
#   2. Simular 10 estrategias para cada horizonte: 20 portfolios.
#   3. Permitir efectivo cuando no existan suficientes oportunidades válidas.
#   4. Calcular costes, rotación, drawdown y métricas de rendimiento.
#   5. Sustituir portfolio_simulations mediante una transacción atómica.
#
# IMPORTANT:
#   - Los activos pueden estar denominados en EUR, USD, GBP u otras monedas cubiertas.
#   - El backtest convierte el retorno realizado a PIPELINE_BASE_CURRENCY mediante FX as-of.
#   - predicted_return es la señal LOCAL producida por el modelo de activos.
#   - predicted_return_base incorpora el modo FX prospectivo configurado en V4.
#   - En PIPELINE_FX_FORECAST_MODE=zero, predicted_fx_return=0 y por tanto
#     predicted_return_base=predicted_return_local.
#   - actual_return_local, fx_return y actual_return_base se conservan en el JSON auditable.
#   - El forecast FX neutral NO significa ausencia de riesgo de divisa.
#   - No se usa un tipo FX posterior a as_of_date ni a realized_date.
#
# ENVIRONMENT VARIABLES:
#   PORTFOLIO_TOP_N=50
#   PORTFOLIO_MIN_POSITIONS=10
#   PORTFOLIO_BUDGET=100000
#   PORTFOLIO_COST_BPS=10
#   PORTFOLIO_MIN_PRICE=1
#   PORTFOLIO_VOL_WINDOW=60
#   PORTFOLIO_VOL_FLOOR=0.005
#   PORTFOLIO_MIN_EXPECTED_RETURN=0
#   PORTFOLIO_MIN_PROBABILITY=0.50
#   PORTFOLIO_MAX_PER_EXCHANGE=3
#   PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN=0.40
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + COMMON FUNCTIONS + DATABASE CONNECTION
# ============================================================================
# Localizamos el proyecto con $HOME para que funcione con cualquier usuario.
home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir <- normalizePath(file.path(home_dir,"curso_ia"),mustWork=TRUE)
common_script <- file.path(base_dir,"src","r","pipeline_common.R")
cat("[SETUP] Project directory :",base_dir,"\n")
cat("[SETUP] Common R script   :",common_script,"\n")
if(!file.exists(common_script)) stop("pipeline_common.R not found: ",common_script)
source(common_script)
if(!requireNamespace("jsonlite",quietly=TRUE)) stop("Required R package not installed: jsonlite")
if(!requireNamespace("bit64",quietly=TRUE)) stop("Required R package not installed: bit64")
msg("Common pipeline functions loaded successfully")
msg("Opening PostgreSQL connection...")
con <- db_connect()
if(!DBI::dbIsValid(con)) stop("PostgreSQL connection is not valid")
msg("PostgreSQL connection established successfully")

# ============================================================================
# CONFIGURATION
# ============================================================================
top_n <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_TOP_N","50")))
min_positions <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_MIN_POSITIONS","10")))
budget <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_BUDGET","100000")))
cost_bps <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_COST_BPS","10")))
portfolio_min_price <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_MIN_PRICE","1")))
vol_window <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_VOL_WINDOW","60")))
vol_floor <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_VOL_FLOOR","0.005")))
min_expected_return <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_MIN_EXPECTED_RETURN","0")))
min_probability <- suppressWarnings(as.numeric(Sys.getenv("PORTFOLIO_MIN_PROBABILITY","0.50")))
max_per_exchange <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_MAX_PER_EXCHANGE","3")))

# Umbral máximo admisible del retorno logarítmico realizado.
#
# No se utiliza para modificar o winsorizar retornos. Las observaciones que
# superen el control quedan excluidas completamente del backtest de portfolios.
max_abs_realized_log_return <- suppressWarnings(
  as.numeric(
    Sys.getenv(
      "PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN",
      "0.40"
    )
  )
)

# Validamos todo antes de leer predicciones o modificar tablas.
if(is.na(top_n)||top_n<1L) stop("PORTFOLIO_TOP_N must be >= 1")
if(is.na(min_positions)||min_positions<1L||min_positions>top_n) stop("PORTFOLIO_MIN_POSITIONS must be between 1 and PORTFOLIO_TOP_N")
if(is.na(budget)||!is.finite(budget)||budget<=0) stop("PORTFOLIO_BUDGET must be > 0")
if(is.na(cost_bps)||!is.finite(cost_bps)||cost_bps<0) stop("PORTFOLIO_COST_BPS must be >= 0")
if(is.na(portfolio_min_price)||!is.finite(portfolio_min_price)||portfolio_min_price<=0) stop("PORTFOLIO_MIN_PRICE must be > 0")
if(is.na(vol_window)||vol_window<2L) stop("PORTFOLIO_VOL_WINDOW must be >= 2")
if(is.na(vol_floor)||!is.finite(vol_floor)||vol_floor<=0) stop("PORTFOLIO_VOL_FLOOR must be > 0")
if(is.na(min_expected_return)||!is.finite(min_expected_return)) stop("PORTFOLIO_MIN_EXPECTED_RETURN must be numeric")
if(is.na(min_probability)||!is.finite(min_probability)||min_probability<0||min_probability>1) stop("PORTFOLIO_MIN_PROBABILITY must be between 0 and 1")
if(is.na(max_per_exchange)||max_per_exchange<1L) stop("PORTFOLIO_MAX_PER_EXCHANGE must be >= 1")

if(
  is.na(max_abs_realized_log_return) ||
  !is.finite(max_abs_realized_log_return) ||
  max_abs_realized_log_return<=0
){
  stop(
    "PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN must be a finite number > 0"
  )
}

msg("Portfolio configuration validated")
msg("Top N / minimum positions: ",top_n," / ",min_positions)
msg("Budget / transaction cost: ",format(budget,big.mark=",")," / ",cost_bps," bps")
msg("Minimum price / expected return: ",portfolio_min_price," / ",min_expected_return)
msg("Minimum probability: ",min_probability)
msg("Volatility window / floor: ",vol_window," / ",vol_floor)
msg("Maximum positions per exchange: ",max_per_exchange)

msg(
  "Maximum absolute realized log-return: ",
  max_abs_realized_log_return,
  " | simple-return range=",
  round((exp(-max_abs_realized_log_return)-1)*100,2),
  "% to +",
  round((exp(max_abs_realized_log_return)-1)*100,2),
  "%"
)

msg("FX backtest mode: ",if(isTRUE(fx_enabled)) "ENABLED" else "DISABLED")
msg("Portfolio reporting currency: ",base_currency)
if(isTRUE(fx_enabled)) validate_fx_table(con,unique(c(base_currency,currency_filters)),max_lag_days=10L)

# ============================================================================
# EXPECTED DATABASE OUTPUT COLUMNS
# ============================================================================
simulation_columns <- c(
  "run_id","portfolio_name","strategy_name","risk_profile","budget",
  "currency_code","horizon_sessions","rebalance_date","realized_date",
  "starting_value","ending_value","gross_return","net_return",
  "cumulative_return","drawdown","invested_weight","cash_weight",
  "positions_count","turnover","transaction_cost_bps","positions"
)

# ============================================================================
# SUPPORT FUNCTIONS
# ============================================================================

# Comprueba las columnas necesarias y detiene el proceso con un mensaje claro.
require_columns <- function(data,required,label){
  missing <- setdiff(required,names(data))
  if(length(missing)) stop(label," is missing columns: ",paste(missing,collapse=", "))
  invisible(TRUE)
}

# Comprueba la tabla destino antes de realizar el TRUNCATE.
validate_simulation_schema <- function(connection){
  columns <- DBI::dbGetQuery(connection,"
    SELECT column_name FROM information_schema.columns
    WHERE table_schema='yahoo_finance' AND table_name='portfolio_simulations'
    ORDER BY ordinal_position")$column_name
  if(!length(columns)) stop("yahoo_finance.portfolio_simulations does not exist")
  missing <- setdiff(simulation_columns,columns)
  if(length(missing)) stop("portfolio_simulations is missing required columns: ",paste(missing,collapse=", "))
  msg("portfolio_simulations schema validated | required columns=",length(simulation_columns))
  invisible(TRUE)
}

# Desviación estándar móvil segura y coherente con la fórmula muestral.
roll_sd_local <- function(returns,window){
  mean_roll <- frollmean(returns,window)
  square_mean <- frollmean(returns*returns,window)
  sqrt(pmax((square_mean-mean_roll^2)*window/(window-1),0))
}

# Convierte puntuaciones en pesos no negativos cuya suma es exactamente uno.
normalise_weights <- function(weights){
  weights <- as.numeric(weights)
  if(!length(weights)) return(numeric())
  weights[!is.finite(weights)|weights<0] <- 0
  total <- sum(weights)
  if(!is.finite(total)||total<=0) return(rep(1/length(weights),length(weights)))
  weights/total
}

# Devuelve las mejores filas según una columna de puntuación.
select_top <- function(data,score,n=top_n){
  if(is.null(data)||!nrow(data)||!score %in% names(data)) return(data.table())
  selected <- data[is.finite(get(score))]
  if(!nrow(selected)) return(data.table())
  selected <- selected[order(-get(score))]
  selected[seq_len(min(as.integer(n),.N))]
}

# Filtro común de señales positivas y evaluables.
positive_candidates <- function(data){
  data[is.finite(r)&r>min_expected_return&is.finite(vol)&vol>0&is.finite(actual_return)]
}

# Filtro adicional para estrategias que necesitan probabilidad direccional.
probability_candidates <- function(data){
  positive_candidates(data)[is.finite(p)&p>=min_probability]
}

# Adjunta pesos normalizados a la selección de una estrategia.
set_strategy_weights <- function(selected,raw_weights=NULL){
  if(is.null(selected)||!nrow(selected)) return(data.table())
  selected <- copy(selected)
  if(is.null(raw_weights)) raw_weights <- rep(1,nrow(selected))
  if(length(raw_weights)!=nrow(selected)) stop("Raw strategy weights length does not match selected rows")
  selected[,w_raw:=normalise_weights(raw_weights)]
  selected
}

# Rotación basada en el cambio absoluto de pesos de los activos. Se conserva
# esta definición para que los costes sean comparables con ejecuciones previas.
calculate_turnover <- function(current_weights,previous_weights){
  if(!length(current_weights)) return(0)
  if(is.null(previous_weights)||!length(previous_weights)) return(sum(abs(current_weights)))
  ids <- union(names(current_weights),names(previous_weights))
  current <- setNames(rep(0,length(ids)),ids)
  previous <- setNames(rep(0,length(ids)),ids)
  current[names(current_weights)] <- current_weights
  previous[names(previous_weights)] <- previous_weights
  result <- sum(abs(current-previous))
  if(is.finite(result)) result else stop("Non-finite portfolio turnover")
}

# Calcula las métricas agregadas de cada portfolio a partir de periodos no
# solapados. No modifica las simulaciones que se guardarán en PostgreSQL.
calculate_portfolio_summary <- function(simulations){
  if(is.null(simulations)||!nrow(simulations)) return(data.table())
  simulations <- copy(simulations)
  setorder(simulations,portfolio_name,rebalance_date)
  simulations[,{
    periods_per_year <- 252/unique(horizon_sessions)[1]
    returns <- net_return[is.finite(net_return)]
    downside <- returns[returns<0]
    return_sd <- if(length(returns)>1L) sd(returns) else NA_real_
    downside_sd <- if(length(downside)>1L) sd(downside) else NA_real_
    list(
      strategy_name=strategy_name[1],risk_profile=risk_profile[1],
      horizon_sessions=horizon_sessions[1],periods=.N,
      first_date=min(rebalance_date),last_date=max(rebalance_date),
      final_return=cumulative_return[.N],
      mean_net_return=if(length(returns)) mean(returns) else NA_real_,
      median_net_return=if(length(returns)) median(returns) else NA_real_,
      annualised_return=if(length(returns)&&all(1+returns>0)) prod(1+returns)^(periods_per_year/length(returns))-1 else NA_real_,
      annualised_volatility=if(is.finite(return_sd)) return_sd*sqrt(periods_per_year) else NA_real_,
      sharpe=if(is.finite(return_sd)&&return_sd>0) mean(returns)/return_sd*sqrt(periods_per_year) else NA_real_,
      sortino=if(is.finite(downside_sd)&&downside_sd>0) mean(returns)/downside_sd*sqrt(periods_per_year) else NA_real_,
      max_drawdown=if(any(is.finite(drawdown))) min(drawdown,na.rm=TRUE) else NA_real_,
      hit_rate=if(length(returns)) mean(returns>0) else NA_real_,
      average_turnover=mean(turnover,na.rm=TRUE),
      average_invested_weight=mean(invested_weight,na.rm=TRUE),
      average_positions=mean(positions_count,na.rm=TRUE),
      total_cost=sum(transaction_cost_bps/1e4*turnover,na.rm=TRUE)
    )
  },by=portfolio_name]
}

# ============================================================================
# STRATEGY DEFINITIONS
# ============================================================================
# Cada estrategia recibe la misma tabla candidata y devuelve filas con w_raw.
strategies <- list(
  equal_weight=list(profile="Neutral",benchmark=TRUE,select=function(data){
    selected <- select_top(data[is.finite(actual_return)],"r")
    set_strategy_weights(selected)
  }),
  momentum=list(profile="Aggressive",benchmark=FALSE,select=function(data){
    selected <- select_top(positive_candidates(data),"r")
    set_strategy_weights(selected,pmax(selected$r,0))
  }),
  inverse_volatility=list(profile="Conservative",benchmark=FALSE,select=function(data){
    selected <- select_top(positive_candidates(data),"r")
    set_strategy_weights(selected,1/pmax(selected$vol,vol_floor))
  }),
  sharpe_weighted=list(profile="Balanced",benchmark=FALSE,select=function(data){
    selected <- select_top(positive_candidates(data),"sh")
    set_strategy_weights(selected,pmax(selected$sh,0))
  }),
  probability_weighted=list(profile="Balanced",benchmark=FALSE,select=function(data){
    selected <- select_top(probability_candidates(data),"p")
    set_strategy_weights(selected,pmax(selected$p-min_probability,0))
  }),
  low_volatility=list(profile="Conservative",benchmark=FALSE,select=function(data){
    selected <- probability_candidates(data)[order(vol)]
    if(nrow(selected)) selected <- selected[seq_len(min(top_n,.N))]
    set_strategy_weights(selected,1/pmax(selected$vol,vol_floor))
  }),
  high_conviction=list(profile="Moderate",benchmark=FALSE,select=function(data){
    selected <- select_top(probability_candidates(data),"p")
    set_strategy_weights(selected)
  }),
  best_return=list(profile="Aggressive",benchmark=FALSE,select=function(data){
    selected <- select_top(positive_candidates(data),"r",min(20L,top_n))
    set_strategy_weights(selected)
  }),
  best_risk_return=list(profile="Balanced",benchmark=FALSE,select=function(data){
    selected <- select_top(positive_candidates(data),"sh")
    set_strategy_weights(selected)
  }),
  exchange_diversified=list(profile="Moderate",benchmark=FALSE,select=function(data){
    candidates <- positive_candidates(data)[order(-r)]
    if(!nrow(candidates)) return(data.table())
    candidates[is.na(exchange_code)|!nzchar(exchange_code),exchange_code:="UNKNOWN"]
    selected <- candidates[,head(.SD,max_per_exchange),by=exchange_code]
    selected <- select_top(selected,"r")
    set_strategy_weights(selected)
  })
)
if(length(strategies)!=10L) stop("Exactly 10 portfolio strategies are required")
msg("Strategy definitions validated | strategies=",length(strategies))

# ============================================================================
# MAIN SIMULATION
# ============================================================================
run_simulations <- function(){
  start_time <- Sys.time()
  ensure_schema(con)
  validate_simulation_schema(con)

  msg("============================================================")
  msg("PORTFOLIO SIMULATIONS: 10 STRATEGIES x 2 HORIZONS")
  msg("============================================================")
  msg("Top positions: ",top_n)
  msg("Minimum positions: ",min_positions)
  msg("Budget: ",format(budget,big.mark=","))
  msg("Transaction cost: ",cost_bps," bps")
  msg("Portfolio base currency: ",base_currency)
  msg("FX enabled: ",fx_enabled)
  msg("Minimum expected return: ",min_expected_return)
  msg("Minimum probability: ",min_probability)
  msg("Volatility window / floor: ",vol_window," / ",vol_floor)

  # ==========================================================================
  # 1. IDENTIFY THE SINGLE ACTIVE PREDICTION RUN
  # ==========================================================================
  run_check <- DBI::dbGetQuery(con,"
    SELECT run_id,COUNT(*) AS rows
    FROM yahoo_finance.predicted_models
    GROUP BY run_id ORDER BY COUNT(*) DESC")
  if(!nrow(run_check)) stop("predicted_models is empty: run predictions first")
  if(nrow(run_check)!=1L) stop("predicted_models contains several run_ids: ",paste(run_check$run_id,collapse=", "))
  run_id <- as.character(run_check$run_id[1])
  msg("Active prediction run: ",run_id)
  msg("Prediction rows: ",format(run_check$rows[1],big.mark=","))

  # ==========================================================================
  # 2. SELECT THE BEST AVAILABLE MODEL INDEPENDENTLY FOR H5 AND H60
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("SELECTING MODELS BY HORIZON")
  msg("------------------------------------------------------------")

  # La puntuación combina balance de clases, MCC, AUC y correlación de ranking.
  # Se excluyen baseline y OLS porque estas estrategias usan probabilidades.
  model_metrics <- as.data.table(DBI::dbGetQuery(con,"
    SELECT model_name,horizon_sessions,directional_accuracy,balanced_accuracy,
           mcc,roc_auc,brier_score,spearman_return,top_decile_return_mean,
           top_decile_hit_rate,
           COALESCE(balanced_accuracy,directional_accuracy,0.5)
           +COALESCE(mcc,0)
           +COALESCE(roc_auc-0.5,0)
           +COALESCE(spearman_return,0) AS selection_score
    FROM yahoo_finance.model_evaluation_metrics
    WHERE run_id=$1
      AND model_name NOT IN ('baseline_zero_return_always_up','ols')
      AND horizon_sessions IN (5,60)
    ORDER BY horizon_sessions,selection_score DESC",params=list(run_id)))

  available_models <- as.data.table(DBI::dbGetQuery(con,"
    SELECT DISTINCT horizon_sessions,model_name
    FROM yahoo_finance.predicted_models
    WHERE run_id=$1 AND record_type='backtest'
      AND horizon_sessions IN (5,60)",params=list(run_id)))
  if(!nrow(available_models)) stop("No backtest models are available in predicted_models")

  selected_models <- rbindlist(lapply(as.integer(horizons),function(h){
    available_h <- available_models[horizon_sessions==h,as.character(model_name)]
    if(!length(available_h)) stop("No available backtest models for H",h)
    candidates <- model_metrics[horizon_sessions==h&model_name %in% available_h]
    if(nrow(candidates)){
      best <- candidates[order(-selection_score,model_name)][1]
      msg("H",h," selected model=",best$model_name," | score=",round(best$selection_score,6))
      return(data.table(horizon=as.integer(h),model_name=as.character(best$model_name),selection_score=as.numeric(best$selection_score),selection_source="extended_metrics"))
    }
    fallback <- if("ensemble" %in% available_h) "ensemble" else available_h[1]
    msg("WARNING: no extended metrics for H",h," | fallback=",fallback)
    data.table(horizon=as.integer(h),model_name=as.character(fallback),selection_score=NA_real_,selection_source="fallback")
  }),use.names=TRUE)

  if(nrow(selected_models)!=length(horizons)||anyDuplicated(selected_models$horizon)) stop("Model selection did not produce exactly one model per horizon")
  print(selected_models)

  DBI::dbWriteTable(con,"tmp_selected_models",as.data.frame(selected_models[,.(horizon_sessions=horizon,model_name)]),temporary=TRUE,overwrite=TRUE)
  msg("Temporary selected-model table created")

  # ==========================================================================
  # 3. BUILD NON-OVERLAPPING REBALANCE DATES
  # ==========================================================================
  calendar <- as.data.table(DBI::dbGetQuery(con,"
    SELECT p.horizon_sessions AS horizon,p.as_of_date,COUNT(*) AS n
    FROM yahoo_finance.predicted_models p
    JOIN tmp_selected_models m
      ON m.horizon_sessions=p.horizon_sessions AND m.model_name=p.model_name
    WHERE p.run_id=$1 AND p.record_type='backtest'
    GROUP BY p.horizon_sessions,p.as_of_date
    ORDER BY p.horizon_sessions,p.as_of_date",params=list(run_id)))
  if(!nrow(calendar)) stop("No backtest calendar found for selected models")
  calendar[,`:=`(horizon=as.integer(horizon),as_of_date=as.Date(as_of_date))]

  rebalance_dates <- rbindlist(lapply(split(calendar,by="horizon"),function(data){
    data <- data[n>=.5*max(n)]
    if(!nrow(data)) return(NULL)
    step <- as.integer(data$horizon[1])
    data[seq(1L,.N,by=step),.(horizon,as_of_date)]
  }),use.names=TRUE)
  if(!nrow(rebalance_dates)) stop("No representative rebalance dates found")
  if(anyDuplicated(rebalance_dates,by=c("horizon","as_of_date"))) stop("Duplicated rebalance dates detected")

  DBI::dbWriteTable(con,"tmp_sim_dates",as.data.frame(rebalance_dates),temporary=TRUE,overwrite=TRUE)
  msg("Rebalance dates:")
  print(rebalance_dates[,.(dates=.N,first_date=min(as_of_date),last_date=max(as_of_date)),by=horizon])

  # ==========================================================================
  # 4. LOAD SELECTED BACKTEST PREDICTIONS
  # ==========================================================================
  backtest <- as.data.table(DBI::dbGetQuery(con,"
    SELECT p.run_id,p.instrument_id,p.symbol,p.exchange_code,p.currency_code,
           p.horizon_sessions AS horizon,p.as_of_date,
           p.realized_date AS fwd_date,
           p.base_adj_close AS base,
           p.actual_adj_close AS actual_price,
           p.predicted_return,p.predicted_probability,
           p.actual_return AS actual_return_local,p.model_name
    FROM yahoo_finance.predicted_models p
    JOIN tmp_selected_models m
      ON m.horizon_sessions=p.horizon_sessions AND m.model_name=p.model_name
    JOIN tmp_sim_dates d
      ON d.horizon=p.horizon_sessions AND d.as_of_date=p.as_of_date
    WHERE p.run_id=$1 AND p.record_type='backtest'",params=list(run_id)))
  if(!nrow(backtest)) stop("No backtest predictions for selected models")

  # instrument_id se conserva como integer64. Convertirlo a numeric podría
  # perder precisión si PostgreSQL utiliza BIGINT con identificadores grandes.
  backtest[,`:=`(
    instrument_id=bit64::as.integer64(instrument_id),
    symbol=as.character(symbol),exchange_code=as.character(exchange_code),
    currency_code=toupper(trimws(as.character(currency_code))),
    horizon=as.integer(horizon),as_of_date=as.Date(as_of_date),
    fwd_date=as.Date(fwd_date),
    base=as.numeric(base),
    actual_price=as.numeric(actual_price),
    predicted_return=as.numeric(predicted_return),
    predicted_probability=as.numeric(predicted_probability),
    actual_return_local=as.numeric(actual_return_local),model_name=as.character(model_name)
  )]

  duplicated_predictions <- backtest[,.N,by=.(instrument_id,horizon,as_of_date,model_name)][N>1L]
  if(nrow(duplicated_predictions)){print(head(duplicated_predictions,20));stop("Duplicated selected backtest predictions detected")}
  # ========================================================================
  # FX AS-OF PARA EL BACKTEST
  # ========================================================================
  # El modelo produce una señal en moneda local. Para evaluar el resultado desde
  # la perspectiva del inversor usamos el factor moneda -> moneda base en la
  # fecha de entrada y en la fecha realizada. En esta V4.0 NO se inventa una
  # prediccion FX: la seleccion sigue usando predicted_return local.
  if(any(!grepl("^[A-Z]{3}$",backtest$currency_code))) stop("Invalid currency_code in selected backtest rows")
  # ========================================================================
  # IDENTIFICADOR EXTERNO PARA LOS DOS JOINS FX
  # ========================================================================
  #
  # attach_fx_asof() crea y elimina internamente fx_row_id__.
  #
  # Por eso el portfolio utiliza un nombre diferente, portfolio_fx_id, que
  # permanece disponible después de la función y permite unir con seguridad:
  #
  #   - el FX en as_of_date;
  #   - el FX en fwd_date.
  #
  # Este identificador solo existe durante la preparación del backtest y se
  # elimina una vez adjuntados fx_start y fx_end.
  # ========================================================================

  backtest[,portfolio_fx_id:=seq_len(.N)]
  if(isTRUE(fx_enabled)){
    fx_currencies <- sort(unique(c(base_currency,backtest$currency_code)))
    validate_fx_table(con,fx_currencies,max_lag_days=10L)
    fx_rates <- load_fx_rates(
      con,fx_currencies,
      from=min(backtest$as_of_date,na.rm=TRUE),
      to=max(backtest$fwd_date,na.rm=TRUE),
      warmup_days=10L,use_cache=TRUE
    )
    fx_start <- attach_fx_asof(
      backtest[,.(portfolio_fx_id,price_date=as_of_date,currency_code)],
      fx_rates,date_col="price_date",currency_col="currency_code",max_gap_days=10L
    )[,.(portfolio_fx_id,fx_start_date=fx_date,fx_start=fx_to_eur,fx_start_gap_days=fx_gap_days)]
    fx_end <- attach_fx_asof(
      backtest[,.(portfolio_fx_id,price_date=fwd_date,currency_code)],
      fx_rates,date_col="price_date",currency_col="currency_code",max_gap_days=10L
    )[,.(portfolio_fx_id,fx_end_date=fx_date,fx_end=fx_to_eur,fx_end_gap_days=fx_gap_days)]
    backtest[fx_start,on="portfolio_fx_id",`:=`(
      fx_start_date=i.fx_start_date,fx_start=i.fx_start,fx_start_gap_days=i.fx_start_gap_days
    )]
    backtest[fx_end,on="portfolio_fx_id",`:=`(
      fx_end_date=i.fx_end_date,fx_end=i.fx_end,fx_end_gap_days=i.fx_end_gap_days
    )]
    if(any(backtest$fx_start_date>backtest$as_of_date,na.rm=TRUE)) stop("FX look-ahead detected at portfolio entry")
    if(any(backtest$fx_end_date>backtest$fwd_date,na.rm=TRUE)) stop("FX look-ahead detected at portfolio realization")
    fx_result <- calculate_fx_aware_return(backtest$actual_return_local,backtest$fx_start,backtest$fx_end)
    backtest[,`:=`(
      fx_return=fx_result$fx_return,
      actual_return_base=fx_result$total_return_eur
    )]
  }else{
    backtest[,`:=`(
      fx_start_date=as_of_date,fx_end_date=fwd_date,
      fx_start=1,fx_end=1,fx_start_gap_days=0L,fx_end_gap_days=0L,
      fx_return=0,actual_return_base=actual_return_local
    )]
  }
  # ========================================================================
  # FX V4 - FORECAST EN MONEDA BASE
  # ========================================================================
  #
  # predicted_return procede del modelo de activos y esta expresado en la
  # moneda local del instrumento.
  #
  # apply_fx_forecast_mode() aplica la politica prospectiva comun definida
  # por PIPELINE_FX_FORECAST_MODE.
  #
  # Despues del walk-forward FX:
  #
  #   mode = zero
  #
  # Por tanto:
  #
  #   predicted_fx_return   = 0
  #   predicted_return_base = predicted_return_local
  #
  # Conservamos los nombres por separado para que las salidas sean auditables
  # y para poder sustituir ZERO por un modelo FX real en el futuro sin cambiar
  # nuevamente la arquitectura de portfolios.
  # ========================================================================

  backtest[,predicted_return_local:=as.numeric(predicted_return)]

  backtest <- apply_fx_forecast_mode(
    backtest,
    local_return_col="predicted_return_local",
    currency_col="currency_code"
  )

  required_fx_forecast_cols <- c(
    "predicted_return_local",
    "predicted_fx_return",
    "predicted_return_base",
    "fx_forecast_available",
    "fx_exposure_present",
    "base_currency",
    "fx_forecast_mode"
  )

  missing_fx_forecast_cols <- setdiff(
    required_fx_forecast_cols,
    names(backtest)
  )

  if(length(missing_fx_forecast_cols)){
    stop(
      "FX forecast mode did not create required columns: ",
      paste(missing_fx_forecast_cols,collapse=", ")
    )
  }

  # En mode=zero ambas rentabilidades deben coincidir exactamente salvo
  # tolerancia numerica.
  if(identical(fx_forecast_mode,"zero")){
    difference <- abs(
      backtest$predicted_return_base -
      backtest$predicted_return_local
    )

    if(any(is.finite(difference) & difference > 1e-12)){
      stop(
        "FX ZERO invariant failed: predicted_return_base differs from ",
        "predicted_return_local"
      )
    }
  }

  backtest[,actual_return:=actual_return_base]
  backtest[,portfolio_fx_id:=NULL]

  # ========================================================================
  # FILTRO DE CALIDAD DEL RETORNO REALIZADO
  # ========================================================================
  #
  # Algunas fuentes pueden contener discontinuidades en adj_close por cambios
  # de escala, ajustes corporativos defectuosos o valores históricos inválidos.
  #
  # No recortamos ni sustituimos esas rentabilidades: rechazamos la observación
  # completa antes de construir las carteras.
  #
  # El criterio principal usa retorno logarítmico:
  #
  #   realized_log_return = log1p(actual_return_local)
  #
  # y exige:
  #
  #   abs(realized_log_return) <= max_abs_realized_log_return
  #
  # También se validan explícitamente los precios inicial y final.
  # ========================================================================

  quality_rows_before <- nrow(backtest)

  backtest[,realized_log_return_quality__:=fifelse(
    is.finite(actual_return_local) &
    actual_return_local>-1,
    log1p(actual_return_local),
    NA_real_
  )]

  backtest[,realized_quality_reason__:=fcase(
    !is.finite(base) | base<=0,
      "invalid_base_price",

    !is.finite(actual_price) | actual_price<=0,
      "invalid_actual_price",

    !is.finite(actual_return_local) | actual_return_local<=-1,
      "invalid_local_return",

    !is.finite(actual_return_base),
      "invalid_base_return",

    !is.finite(realized_log_return_quality__),
      "invalid_log_return",

    abs(realized_log_return_quality__)>max_abs_realized_log_return,
      "extreme_realized_log_return",

    default="OK"
  )]

  quality_summary <- backtest[
    ,
    .(
      rows_before=.N,

      rows_excluded=sum(
        realized_quality_reason__!="OK"
      ),

      instruments_before=uniqueN(instrument_id),

      instruments_affected=uniqueN(
        instrument_id[
          realized_quality_reason__!="OK"
        ]
      ),

      minimum_local_return=if(
        any(is.finite(actual_return_local))
      ){
        min(actual_return_local,na.rm=TRUE)
      }else{
        NA_real_
      },

      maximum_local_return=if(
        any(is.finite(actual_return_local))
      ){
        max(actual_return_local,na.rm=TRUE)
      }else{
        NA_real_
      }
    ),
    by=horizon
  ][order(horizon)]

  quality_summary[
    ,
    `:=`(
      rows_retained=rows_before-rows_excluded,

      excluded_pct=100*rows_excluded/rows_before
    )
  ]

  msg("------------------------------------------------------------")
  msg("REALIZED-RETURN QUALITY FILTER")
  msg("------------------------------------------------------------")

  msg(
    "Maximum absolute realized log-return: ",
    max_abs_realized_log_return,
    " | accepted simple-return range=",
    round((exp(-max_abs_realized_log_return)-1)*100,2),
    "% to +",
    round((exp(max_abs_realized_log_return)-1)*100,2),
    "%"
  )

  print(quality_summary)

  quality_reasons <- backtest[
    realized_quality_reason__!="OK",
    .(
      rows=.N,
      instruments=uniqueN(instrument_id)
    ),
    by=.(horizon,reason=realized_quality_reason__)
  ][order(horizon,-rows)]

  if(nrow(quality_reasons)){
    msg("Excluded rows by horizon and reason:")
    print(quality_reasons)
  }else{
    msg("No realized-return observations were excluded")
  }

  backtest <- backtest[
    realized_quality_reason__=="OK"
  ]

  backtest[
    ,
    c(
      "realized_log_return_quality__",
      "realized_quality_reason__"
    ):=NULL
  ]

  quality_rows_after <- nrow(backtest)

  if(!quality_rows_after){
    stop(
      "Realized-return quality filter removed every backtest row"
    )
  }

  if(quality_rows_after>=quality_rows_before){
    msg(
      "Realized-return quality filter retained all rows: ",
      format(quality_rows_after,big.mark=",")
    )
  }else{
    msg(
      "Realized-return quality filter complete",
      " | before=",format(quality_rows_before,big.mark=","),
      " | excluded=",format(
        quality_rows_before-quality_rows_after,
        big.mark=","
      ),
      " | retained=",format(quality_rows_after,big.mark=","),
      " | retained_pct=",
      round(100*quality_rows_after/quality_rows_before,4),
      "%"
    )
  }

  remaining_horizons <- sort(
    unique(
      backtest$horizon
    )
  )

  missing_quality_horizons <- setdiff(
    as.integer(horizons),
    remaining_horizons
  )

  if(length(missing_quality_horizons)){
    stop(
      "Realized-return quality filter removed every row for horizons: ",
      paste(missing_quality_horizons,collapse=", ")
    )
  }

  invalid_retained_quality <- backtest[
    !is.finite(base) |
    base<=0 |
    !is.finite(actual_price) |
    actual_price<=0 |
    !is.finite(actual_return_local) |
    actual_return_local<=-1 |
    !is.finite(actual_return_base) |
    abs(log1p(actual_return_local)) >
      max_abs_realized_log_return,
    .N
  ]

  if(invalid_retained_quality){
    stop(
      "Invalid realized-return observations remain after quality filter: ",
      invalid_retained_quality
    )
  }

  fx_coverage <- mean(is.finite(backtest$actual_return_base))
  forecast_base_coverage <- mean(is.finite(backtest$predicted_return_base))

  msg(
    "FX-aware realized-return coverage: ",
    round(100*fx_coverage,2),
    "%"
  )

  msg(
    "FX-aware forecast coverage: ",
    round(100*forecast_base_coverage,2),
    "%"
  )

  msg(
    "Portfolio selection signal: predicted_return_base",
    " | mode=",fx_forecast_mode,
    " | base_currency=",base_currency
  )

  msg(
    "Portfolio realized return: ",
    if(isTRUE(fx_enabled))
      paste0("FX-adjusted to ",base_currency)
    else
      "local return / legacy mode"
  )
  if(!is.finite(fx_coverage)||fx_coverage<=0) stop("FX-aware realized-return coverage is zero")
  msg("Selected backtest rows: ",format(nrow(backtest),big.mark=","))
  print(backtest[,.(rows=.N,instruments=uniqueN(instrument_id),model=paste(unique(model_name),collapse=", "),first_date=min(as_of_date),last_date=max(as_of_date)),by=horizon])

  # ==========================================================================
  # 5. CALCULATE HISTORICAL VOLATILITY AT EACH REBALANCE DATE
  # ==========================================================================
  as_of_dates <- sort(unique(backtest$as_of_date))
  instrument_ids <- unique(backtest$instrument_id)
  DBI::dbWriteTable(con,"tmp_sim_ids",data.frame(instrument_id=instrument_ids),temporary=TRUE,overwrite=TRUE)
  msg("Calculating ",vol_window,"-session historical volatility")

  prices <- as.data.table(DBI::dbGetQuery(con,sprintf(
    "SELECT p.instrument_id,p.price_date,p.adj_close
     FROM yahoo_finance.price_bar_daily p
     JOIN tmp_sim_ids t USING(instrument_id)
     WHERE p.price_date BETWEEN DATE '%s' AND DATE '%s'
       AND p.adj_close>0
     ORDER BY p.instrument_id,p.price_date",
    min(as_of_dates)-max(150L,vol_window*3L),max(as_of_dates))))
  if(!nrow(prices)) stop("No historical prices loaded for volatility calculation")

  prices[,`:=`(
    instrument_id=bit64::as.integer64(instrument_id),
    price_date=as.Date(price_date),adj_close=as.numeric(adj_close)
  )]
  prices[,log_return:=c(NA_real_,diff(log(adj_close))),by=instrument_id]
  prices[,volatility:=roll_sd_local(log_return,vol_window),by=instrument_id]
  volatility <- prices[price_date %in% as_of_dates,.(instrument_id,as_of_date=price_date,volatility)]
  rm(prices);gc(FALSE)

  backtest <- merge(backtest,volatility,by=c("instrument_id","as_of_date"),all.x=TRUE,sort=FALSE)
  volatility_coverage <- mean(is.finite(backtest$volatility))
  msg("Volatility coverage: ",format(sum(is.finite(backtest$volatility)),big.mark=","),"/",format(nrow(backtest),big.mark=",")," = ",round(volatility_coverage*100,2),"%")
  if(!is.finite(volatility_coverage)||volatility_coverage<=0) stop("Volatility coverage is zero")

  # ==========================================================================
  # 6. SIMULATE ALL STRATEGIES AND HORIZONS
  # ==========================================================================
  simulation_groups <- list()
  skipped_periods <- list()

  msg("------------------------------------------------------------")
  msg("RUNNING PORTFOLIO BACKTESTS")
  msg("------------------------------------------------------------")

  for(h in sort(unique(backtest$horizon))){
    horizon_data <- backtest[
      horizon==h&
      is.finite(volatility)&
      is.finite(predicted_return_local)&
      is.finite(predicted_return_base)&
      is.finite(actual_return)&
      is.finite(base)&
      base>=portfolio_min_price&
      !is.na(fwd_date)
    ]
    dates <- sort(unique(horizon_data$as_of_date))
    selected_model <- selected_models[horizon==h]$model_name[1]
    msg("H",h," | model=",selected_model," | rows=",format(nrow(horizon_data),big.mark=",")," | rebalance dates=",length(dates))
    if(!nrow(horizon_data)||!length(dates)){msg("WARNING: H",h," contains no valid simulation rows");next}

    for(strategy_name in names(strategies)){
      strategy <- strategies[[strategy_name]]
      previous_weights <- NULL
      equity <- 1
      peak <- 1
      rows <- list()
      skipped <- 0L
      msg("  Strategy: ",strategy_name," | profile=",strategy$profile)

      for(rebalance_date in dates){
        candidates <- horizon_data[as_of_date==rebalance_date,.(
          instrument_id,
          symbol,
          exchange_code,
          currency_code,

          # Senal que utilizan las 10 estrategias.
          r=predicted_return_base,

          # Desglose prospectivo auditable.
          predicted_return_local,
          predicted_fx_return,
          predicted_return_base,
          fx_forecast_available,
          fx_exposure_present,
          base_currency,
          fx_forecast_mode,

          p=predicted_probability,
          vol=pmax(volatility,vol_floor),

          # Resultado realizado para backtest.
          actual_return,
          actual_return_local,
          actual_return_base,
          fx_return,
          fx_start,
          fx_end,
          fx_start_date,
          fx_end_date,
          fwd_date,
          model_name
        )]

        # Sharpe aproximado de seleccion calculado con la rentabilidad prevista
        # en moneda base. En mode=zero coincide numericamente con la local.
        candidates[,sh:=r/vol]
        candidates <- candidates[is.finite(r)&is.finite(vol)&vol>0&is.finite(actual_return)&!is.na(fwd_date)]
        if(!nrow(candidates)){skipped <- skipped+1L;next}

        selected <- strategy$select(candidates)
        if(is.null(selected)||!nrow(selected)){skipped <- skipped+1L;next}

        # Benchmark siempre invertido al 100 %. Las estrategias activas retienen
        # efectivo si encuentran menos oportunidades que top_n/min_positions.
        invested_fraction <- if(isTRUE(strategy$benchmark)) 1 else min(1,nrow(selected)/top_n)
        if(nrow(selected)<min_positions&&!isTRUE(strategy$benchmark)) invested_fraction <- min(invested_fraction,nrow(selected)/min_positions)
        selected[,weight:=normalise_weights(w_raw)*invested_fraction]
        selected <- selected[is.finite(weight)&weight>0]
        if(!nrow(selected)){skipped <- skipped+1L;next}

        invested_weight <- sum(selected$weight)
        if(!is.finite(invested_weight)||invested_weight<=0||invested_weight>1+1e-10) stop("Invalid invested weight | strategy=",strategy_name," | H=",h," | date=",rebalance_date)
        cash_weight <- max(0,1-invested_weight)
        weights <- setNames(selected$weight,as.character(selected$instrument_id))
        turnover <- calculate_turnover(weights,previous_weights)

        gross_return <- sum(selected$weight*selected$actual_return)
        transaction_cost <- turnover*cost_bps/1e4
        net_return <- gross_return-transaction_cost
        if(!is.finite(gross_return)||!is.finite(net_return)||net_return<=-1) stop("Invalid portfolio return | strategy=",strategy_name," | H=",h," | date=",rebalance_date)

        starting_value <- budget*equity
        equity <- equity*(1+net_return)
        if(!is.finite(equity)||equity<=0) stop("Invalid equity value | strategy=",strategy_name," | H=",h," | date=",rebalance_date)
        peak <- max(peak,equity)
        drawdown <- equity/peak-1

        positions_json <- selected[,.(

          instrument_id=as.character(instrument_id),
          symbol,
          exchange_code,
          currency_code,

          portfolio_base_currency=base_currency,
          source_model=model_name,

          weight=round(weight,8),

          # ---------------------------------------------------------------
          # FORECAST
          # ---------------------------------------------------------------

          predicted_return_local=round(predicted_return_local,8),

          predicted_fx_return=round(predicted_fx_return,8),

          predicted_return_base=round(predicted_return_base,8),

          fx_forecast_available=as.logical(fx_forecast_available),

          fx_exposure_present=as.logical(fx_exposure_present),

          fx_forecast_mode=as.character(fx_forecast_mode),

          # Compatibilidad conceptual: expected_return_base es exactamente
          # la senal que ha utilizado el portfolio para seleccionar.
          expected_return_base=round(r,8),

          volatility=round(vol,8),

          probability_up=ifelse(
            is.finite(p),
            round(p,6),
            NA_real_
          ),

          # ---------------------------------------------------------------
          # REALIZADO / BACKTEST
          # ---------------------------------------------------------------

          actual_return_local=round(actual_return_local,8),

          actual_fx_return=round(fx_return,8),

          actual_return_base=round(actual_return_base,8),

          fx_start=round(fx_start,10),
          fx_end=round(fx_end,10),

          fx_start_date=as.character(fx_start_date),
          fx_end_date=as.character(fx_end_date)
        )]

        rows[[length(rows)+1L]] <- data.table(
          run_id=run_id,portfolio_name=paste0(strategy_name,"_h",h),
          strategy_name=strategy_name,risk_profile=strategy$profile,budget=budget,
          currency_code=base_currency,horizon_sessions=as.integer(h),
          rebalance_date=as.Date(rebalance_date),realized_date=max(selected$fwd_date,na.rm=TRUE),
          starting_value=starting_value,ending_value=budget*equity,
          gross_return=gross_return,net_return=net_return,cumulative_return=equity-1,
          drawdown=drawdown,invested_weight=invested_weight,cash_weight=cash_weight,
          positions_count=as.integer(nrow(selected)),turnover=turnover,
          transaction_cost_bps=cost_bps,
          positions=as.character(jsonlite::toJSON(positions_json,dataframe="rows",digits=8,auto_unbox=TRUE,na="null"))
        )
        previous_weights <- weights
      }

      result <- rbindlist(rows,use.names=TRUE,fill=TRUE)
      simulation_groups[[paste(strategy_name,h,sep="_")]] <- result
      skipped_periods[[paste(strategy_name,h,sep="_")]] <- skipped

      if(nrow(result)){
        msg("    periods=",nrow(result),
            " | final=",round(result$cumulative_return[nrow(result)]*100,2),"%",
            " | max DD=",round(min(result$drawdown)*100,2),"%",
            " | avg invested=",round(mean(result$invested_weight)*100,2),"%",
            " | skipped=",skipped)
      }else msg("    WARNING: no simulation rows | skipped=",skipped)
    }
  }

  simulations <- rbindlist(simulation_groups,use.names=TRUE,fill=TRUE)
  if(!nrow(simulations)) stop("No portfolio simulation rows were produced")
  require_columns(simulations,simulation_columns,"Generated simulations")
  simulations <- simulations[,..simulation_columns]
  setorder(simulations,portfolio_name,rebalance_date)

  # Validamos numéricos y relaciones contables antes de tocar PostgreSQL.
  invalid_simulations <- !is.finite(simulations$starting_value)|
    !is.finite(simulations$ending_value)|simulations$starting_value<=0|
    simulations$ending_value<=0|!is.finite(simulations$gross_return)|
    !is.finite(simulations$net_return)|!is.finite(simulations$cumulative_return)|
    !is.finite(simulations$drawdown)|!is.finite(simulations$invested_weight)|
    simulations$invested_weight<0|simulations$invested_weight>1+1e-10|
    !is.finite(simulations$cash_weight)|simulations$cash_weight<0|
    simulations$cash_weight>1+1e-10|simulations$positions_count<1L|
    !is.finite(simulations$turnover)|simulations$turnover<0
  if(any(invalid_simulations)){print(head(simulations[invalid_simulations],20));stop("Invalid portfolio simulation rows detected: ",sum(invalid_simulations))}

  # PostgreSQL CHECK constraints use exact numeric comparisons. R floating-point
  # sums can produce 1.0000000000000002. Normalize only within a tiny tolerance.
  # This correction is applied BEFORE the database transaction and COPY.
  weight_epsilon <- 1e-10
  near_boundary <- is.finite(simulations$invested_weight) &
    simulations$invested_weight > 1 & simulations$invested_weight <= 1+weight_epsilon
  near_zero <- is.finite(simulations$invested_weight) &
    simulations$invested_weight < 0 & simulations$invested_weight >= -weight_epsilon
  message(sprintf("[FIX][%s] Portfolio invested_weight rounding: above_one=%d below_zero=%d",
                  format(Sys.time(),"%Y-%m-%d %H:%M:%S"),sum(near_boundary),sum(near_zero)))
  simulations$invested_weight[near_boundary] <- 1
  simulations$invested_weight[near_zero] <- 0
  # Keep the accounting identity invested + cash = 1, without changing returns.
  simulations$cash_weight <- 1-simulations$invested_weight
  if(any(!is.finite(simulations$invested_weight) |
         simulations$invested_weight < 0 | simulations$invested_weight > 1 |
         !is.finite(simulations$cash_weight) |
         simulations$cash_weight < 0 | simulations$cash_weight > 1)) {
    stop("[FIX] Invalid weights remain after floating-point normalization")
  }
  message(sprintf("[FIX][%s] Weights normalized before COPY | rows=%d | invested_range=[%.16f,%.16f]",
                  format(Sys.time(),"%Y-%m-%d %H:%M:%S"),nrow(simulations),
                  min(simulations$invested_weight),max(simulations$invested_weight)))

  weight_difference <- abs(simulations$invested_weight+simulations$cash_weight-1)
  if(any(!is.finite(weight_difference)|weight_difference>1e-8)) stop("Invested weight plus cash weight does not equal one")
  msg("Simulation integrity validated | rows=",format(nrow(simulations),big.mark=",")," | portfolios=",uniqueN(simulations$portfolio_name))

  # ==========================================================================
  # 7. CALCULATE PORTFOLIO SUMMARY
  # ==========================================================================
  portfolio_summary <- calculate_portfolio_summary(simulations)
  msg("============================================================")
  msg("PORTFOLIO PERFORMANCE SUMMARY")
  msg("============================================================")
  print(portfolio_summary[order(-final_return),.(
    portfolio_name,horizon_sessions,periods,
    final_return=round(final_return,6),
    annualised_return=round(annualised_return,6),
    annualised_volatility=round(annualised_volatility,6),
    sharpe=round(sharpe,4),sortino=round(sortino,4),
    max_drawdown=round(max_drawdown,6),hit_rate=round(hit_rate,4),
    avg_turnover=round(average_turnover,4),
    avg_invested=round(average_invested_weight,4),
    avg_positions=round(average_positions,2)
  )])

  # Detectamos estrategias que hayan producido caminos idénticos.
  duplicate_paths <- simulations[,.(path_signature=paste(round(net_return,10),collapse="|")),by=portfolio_name][duplicated(path_signature)|duplicated(path_signature,fromLast=TRUE)]
  if(nrow(duplicate_paths)){
    msg("WARNING: portfolios with identical net-return paths:")
    print(duplicate_paths[,.(portfolios=paste(portfolio_name,collapse=", ")),by=path_signature][,path_signature:=NULL])
  }else msg("No identical portfolio return paths detected")

  # ==========================================================================
  # 8. ATOMIC DATABASE REPLACEMENT
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("WRITING PORTFOLIO_SIMULATIONS")
  msg("------------------------------------------------------------")
  msg("Simulation rows: ",format(nrow(simulations),big.mark=","))
  msg("Portfolios: ",uniqueN(simulations$portfolio_name))
  msg("Strategies: ",uniqueN(simulations$strategy_name))
  msg("Horizons: ",paste(sort(unique(simulations$horizon_sessions)),collapse=", "))

  DBI::dbBegin(con)
  tryCatch({
    msg("TRUNCATE yahoo_finance.portfolio_simulations")
    DBI::dbExecute(con,"TRUNCATE TABLE yahoo_finance.portfolio_simulations")
    msg("Appending portfolio simulations with PostgreSQL COPY")
    DBI::dbAppendTable(con,DBI::Id(schema="yahoo_finance",table="portfolio_simulations"),simulations,copy=TRUE)
    DBI::dbCommit(con)
    msg("Portfolio simulation transaction committed successfully")
  },error=function(error){
    try(DBI::dbRollback(con),silent=TRUE)
    msg("Portfolio simulation transaction rolled back")
    stop("Portfolio write failed and rolled back: ",conditionMessage(error),call.=FALSE)
  })

  msg("Running ANALYZE on yahoo_finance.portfolio_simulations")
  DBI::dbExecute(con,"ANALYZE yahoo_finance.portfolio_simulations")
  msg("ANALYZE completed")

  # ==========================================================================
  # 9. FINAL DATABASE VALIDATION
  # ==========================================================================
  validation <- DBI::dbGetQuery(con,"
    SELECT COUNT(*) AS rows,
           COUNT(DISTINCT portfolio_name) AS portfolios,
           COUNT(DISTINCT strategy_name) AS strategies,
           COUNT(DISTINCT horizon_sessions) AS horizons,
           COUNT(DISTINCT run_id) AS run_ids,
           COUNT(*) FILTER(WHERE currency_code<>$2) AS invalid_currencies,
           COUNT(*) FILTER(WHERE ending_value<=0 OR positions_count<=0) AS invalid_rows,
           MIN(rebalance_date) AS first_date,MAX(rebalance_date) AS last_date
    FROM yahoo_finance.portfolio_simulations
    WHERE run_id=$1",params=list(run_id,base_currency))
  print(validation)

  if(validation$rows[1]<=0) stop("portfolio_simulations is empty after load")
  if(validation$run_ids[1]!=1L) stop("Unexpected number of run IDs in portfolio_simulations")
  if(validation$invalid_currencies[1]>0) stop("Portfolio rows with currency_code different from base currency detected: ",base_currency)
  if(validation$invalid_rows[1]>0) stop("Invalid rows detected in stored portfolio simulations")
  if(validation$strategies[1]!=length(strategies)) stop("Expected ",length(strategies)," strategies but stored ",validation$strategies[1])
  # ========================================================================
  # VALIDACIÓN DE COBERTURA DE ESTRATEGIAS
  # ========================================================================
  #
  # Una estrategia puede no generar periodos cuando ningún activo cumple sus
  # filtros. Esto es un resultado válido y no debe provocar que la ejecución
  # falle después de haber guardado correctamente los portfolios existentes.
  #
  # Exigimos:
  #
  #   - al menos un portfolio por horizonte;
  #   - todos los horizontes configurados representados;
  #   - ningún portfolio fuera del catálogo estrategia x horizonte;
  #   - todas las filas almacenadas válidas;
  #   - información explícita sobre portfolios ausentes.
  # ========================================================================

  expected_catalog <- data.table::CJ(
    strategy_name=names(strategies),
    horizon_sessions=as.integer(horizons),
    unique=TRUE
  )

  stored_catalog <- as.data.table(
    DBI::dbGetQuery(
      con,
      "
      SELECT DISTINCT
        strategy_name,
        horizon_sessions,
        portfolio_name
      FROM yahoo_finance.portfolio_simulations
      WHERE run_id=$1
      ORDER BY horizon_sessions,strategy_name
      ",
      params=list(run_id)
    )
  )

  stored_catalog[,`:=`(
    strategy_name=as.character(strategy_name),
    horizon_sessions=as.integer(horizon_sessions),
    portfolio_name=as.character(portfolio_name)
  )]

  unexpected_catalog <- stored_catalog[
    !expected_catalog,
    on=.(strategy_name,horizon_sessions)
  ]

  if(nrow(unexpected_catalog)){
    print(unexpected_catalog)
    stop(
      "Unexpected strategy/horizon combinations stored: ",
      nrow(unexpected_catalog)
    )
  }

  missing_catalog <- expected_catalog[
    !stored_catalog,
    on=.(strategy_name,horizon_sessions)
  ]

  coverage_by_horizon <- stored_catalog[
    ,
    .(
      portfolios=uniqueN(portfolio_name),
      strategies=uniqueN(strategy_name)
    ),
    by=horizon_sessions
  ][order(horizon_sessions)]

  msg("Portfolio coverage by horizon:")
  print(coverage_by_horizon)

  if(validation$horizons[1]!=length(horizons)){
    stop(
      "Expected ",
      length(horizons),
      " represented horizons but stored ",
      validation$horizons[1]
    )
  }

  missing_horizons <- setdiff(
    as.integer(horizons),
    coverage_by_horizon$horizon_sessions
  )

  if(length(missing_horizons)){
    stop(
      "No stored portfolios for horizons: ",
      paste(missing_horizons,collapse=", ")
    )
  }

  if(any(coverage_by_horizon$portfolios<1L)){
    stop("At least one horizon has zero stored portfolios")
  }

  expected_portfolios <- nrow(expected_catalog)
  stored_portfolios <- as.integer(validation$portfolios[1])

  if(stored_portfolios>expected_portfolios){
    stop(
      "Stored portfolios exceed expected catalog | expected<=",
      expected_portfolios,
      " | stored=",
      stored_portfolios
    )
  }

  if(nrow(missing_catalog)){
    msg(
      "WARNING: strategy/horizon combinations without simulation rows: ",
      nrow(missing_catalog)
    )

    print(
      missing_catalog[
        order(
          horizon_sessions,
          strategy_name
        )
      ]
    )
  }else{
    msg("All strategy/horizon combinations produced simulation rows")
  }

  msg(
    "Portfolio catalog validation OK",
    " | expected combinations=",expected_portfolios,
    " | stored portfolios=",stored_portfolios,
    " | empty combinations=",nrow(missing_catalog)
  )

  total_minutes <- as.numeric(difftime(Sys.time(),start_time,units="mins"))

  msg("============================================================")
  msg("PORTFOLIO SIMULATIONS COMPLETED")
  msg("============================================================")
  msg("Run ID: ",run_id)
  msg("Selected H5 model: ",selected_models[horizon==5L]$model_name)
  msg("Selected H60 model: ",selected_models[horizon==60L]$model_name)
  msg("Rows stored: ",format(validation$rows[1],big.mark=","))
  msg("Strategies stored: ",validation$strategies[1])
  msg("Portfolios stored: ",validation$portfolios[1])
  msg("Horizons stored: ",validation$horizons[1])
  msg("Execution time: ",round(total_minutes,2)," minutes")
  invisible(run_id)
}

# ============================================================================
# EXECUTION AND SAFE DISCONNECTION
# ============================================================================
tryCatch(
  run_simulations(),
  error=function(error){
    msg("FATAL PORTFOLIO ERROR: ",conditionMessage(error))
    stop(error)
  },
  finally={
    if(!is.null(con)&&DBI::dbIsValid(con)){
      DBI::dbDisconnect(con)
      msg("Database connection closed")
    }
  }
)