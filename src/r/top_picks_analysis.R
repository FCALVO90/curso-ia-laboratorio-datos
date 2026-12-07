# ============================================================================
# TOP PICKS ANALYSIS: PROFITABLE, SAFER AND RISING ASSETS
# ============================================================================
# Reads:
#   yahoo_finance.predicted_models
#   yahoo_finance.model_evaluation_metrics
#   yahoo_finance.price_bar_daily
#   yahoo_finance.instrument_master
#
# Writes files only:
#   salidas/yfinance/r/top_picks/*.csv
#   salidas/yfinance/r/top_picks/*.png
#   salidas/yfinance/r/top_picks/top_picks_results.rds
#
# This script DOES NOT retrain models and DOES NOT modify permanent PostgreSQL
# data. Temporary PostgreSQL tables are used for efficient joins.
#
# DESIGN:
#   1. Use the unique operational prediction run.
#   2. Select the best AVAILABLE model independently for H5 and H60.
#   3. Combine balanced accuracy, MCC, AUC, Brier and Spearman.
#   4. Keep forecasts from all five base models for consensus analysis.
#   5. Use median forecast as a robust cross-model forecast.
#   6. Penalise disagreement/dispersion between models.
#   7. Require liquidity, price quality, acceptable risk and positive trend.
#   8. Reward H5/H60 directional agreement.
#   9. Produce auditable opportunity/confidence scores.
#  10. Export picks, survivors, funnel, metrics, charts and RDS.
#
# IMPORTANT:
#   - Rankings are exploratory research, NOT investment recommendations.
#   - Cross-currency expected returns do not include FX forecasts.
#   - Only DIRECT forecast anchors are used for ranking:
#         H5  -> step_sessions=5
#         H60 -> step_sessions=60
#   - Intermediate interpolated forecast rows are NOT used for ranking.
#
# ENVIRONMENT VARIABLES:
#   TOP_PICKS_MAIN_HORIZON=60
#   TOP_PICKS_TACTICAL_HORIZON=5
#   TOP_PICKS_COUNT=25
#   TOP_PICKS_MIN_AGREEMENT=4
#   TOP_PICKS_MIN_PROBABILITY=0.50
#   TOP_PICKS_MIN_PRICE=5
#   TOP_PICKS_MIN_ADV=1000000
#   TOP_PICKS_MIN_OBSERVATIONS=200
#   TOP_PICKS_MAX_ABS_LOG_RETURN=0.40
#   TOP_PICKS_MIN_VOLATILITY=0.05
#   TOP_PICKS_MAX_VOLATILITY=0.40
#   TOP_PICKS_MAX_DRAWDOWN=-0.35
#   TOP_PICKS_DPI=200
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + SHARED CODE
# ============================================================================
# Localizamos ~/curso_ia dinámicamente. No existen rutas ligadas a un usuario.
home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir <- normalizePath(file.path(home_dir,"curso_ia"),mustWork=TRUE)
common_script <- file.path(base_dir,"src","r","pipeline_common.R")
pva_script <- file.path(base_dir,"src","r","pred_vs_actual_plots.R")
cat("[SETUP] Project directory :",base_dir,"\n")
cat("[SETUP] Common pipeline   :",common_script,"\n")
cat("[SETUP] PVA functions     :",pva_script,"\n")
if(!file.exists(common_script)) stop("pipeline_common.R not found: ",common_script)
if(!file.exists(pva_script)) stop("pred_vs_actual_plots.R not found: ",pva_script)
source(common_script)
source(pva_script)

# ============================================================================
# PACKAGES
# ============================================================================
required_packages <- c("DBI","RPostgres","data.table","bit64","ggplot2","scales","viridis","patchwork")
missing_packages <- required_packages[!vapply(required_packages,requireNamespace,quietly=TRUE,FUN.VALUE=logical(1))]
if(length(missing_packages)) stop("Missing required R packages: ",paste(missing_packages,collapse=", "))

suppressPackageStartupMessages({
  library(ggplot2)
  library(scales)
  library(viridis)
  library(patchwork)
})

msg("Top-picks dependencies loaded successfully")

# ============================================================================
# DATABASE CONNECTION
# ============================================================================
# El cierre definitivo se realizará al final mediante finally/on.exit en la
# función principal. No imprimimos credenciales.
msg("Opening PostgreSQL connection for Top Picks...")
con <- db_connect()
if(is.null(con)||!DBI::dbIsValid(con)) stop("Top-picks PostgreSQL connection is not valid")
msg("Top-picks PostgreSQL connection established successfully")

# ============================================================================
# CONFIGURATION
# ============================================================================
horizons_cfg <- c(
  main=suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_MAIN_HORIZON","60"))),
  tactical=suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_TACTICAL_HORIZON","5")))
)

top_n_picks <- suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_COUNT","25")))
min_agree <- suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_MIN_AGREEMENT","4")))
min_prob <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MIN_PROBABILITY","0.50")))
pick_min_price <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MIN_PRICE","5")))
min_adv <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MIN_ADV","1000000")))
pick_min_obs <- suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_MIN_OBSERVATIONS","200")))
max_abs_lr <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MAX_ABS_LOG_RETURN","0.40")))
min_vol_ann <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MIN_VOLATILITY","0.05")))
max_vol_ann <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MAX_VOLATILITY","0.40")))
max_dd_1y <- suppressWarnings(as.numeric(Sys.getenv("TOP_PICKS_MAX_DRAWDOWN","-0.35")))
dpi_out <- suppressWarnings(as.integer(Sys.getenv("TOP_PICKS_DPI","200")))

# Filtro adicional por nombre. El universo común ya limita quote_type=EQUITY,
# pero esta expresión ayuda a retirar productos complejos con nombres evidentes.
exclude_names <- paste(
  "Acquisition","SPAC","Blank Check","Fondo","Fund",
  "\\bETF\\b","\\bETN\\b","Trust",
  sep="|"
)

# Validación estricta ANTES de efectuar el análisis.
if(any(is.na(horizons_cfg))||any(!horizons_cfg %in% horizons)) stop("Configured horizons must be available in pipeline_common.R: ",paste(horizons,collapse=", "))
if(length(unique(horizons_cfg))!=length(horizons_cfg)) stop("Main and tactical Top-Picks horizons must be different")
if(is.na(top_n_picks)||top_n_picks<1L) stop("TOP_PICKS_COUNT must be >= 1")
if(is.na(min_agree)||min_agree<1L||min_agree>length(base_models)) stop("TOP_PICKS_MIN_AGREEMENT must be between 1 and ",length(base_models))
if(is.na(min_prob)||!is.finite(min_prob)||min_prob<0||min_prob>1) stop("TOP_PICKS_MIN_PROBABILITY must be between 0 and 1")
if(is.na(pick_min_price)||!is.finite(pick_min_price)||pick_min_price<=0) stop("TOP_PICKS_MIN_PRICE must be > 0")
if(is.na(min_adv)||!is.finite(min_adv)||min_adv<0) stop("TOP_PICKS_MIN_ADV must be >= 0")
if(is.na(pick_min_obs)||pick_min_obs<60L) stop("TOP_PICKS_MIN_OBSERVATIONS must be >= 60")
if(is.na(max_abs_lr)||!is.finite(max_abs_lr)||max_abs_lr<=0) stop("TOP_PICKS_MAX_ABS_LOG_RETURN must be > 0")
if(is.na(min_vol_ann)||is.na(max_vol_ann)||!is.finite(min_vol_ann)||!is.finite(max_vol_ann)||min_vol_ann<0||max_vol_ann<=min_vol_ann) stop("Invalid volatility limits")
if(is.na(max_dd_1y)||!is.finite(max_dd_1y)||max_dd_1y>0||max_dd_1y< -1) stop("TOP_PICKS_MAX_DRAWDOWN must be between -1 and 0")
if(is.na(dpi_out)||dpi_out<72L) stop("TOP_PICKS_DPI must be >= 72")

out_dir <- file.path(base_dir,"salidas","yfinance","r","top_picks")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Unable to create Top-Picks output directory: ",out_dir)

msg("============================================================")
msg("TOP PICKS ANALYSIS")
msg("============================================================")
msg("Main horizon: H",horizons_cfg[["main"]])
msg("Tactical horizon: H",horizons_cfg[["tactical"]])
msg("Top picks requested: ",top_n_picks)
msg("Minimum model agreement: ",min_agree,"/",length(base_models))
msg("Minimum P(up): ",min_prob)
msg("Minimum price: ",pick_min_price)
msg("Liquidity floor: ",format(min_adv,big.mark=","))
msg("Minimum observations: ",pick_min_obs)
msg("Maximum absolute daily log-return: ",max_abs_lr)
msg("Volatility range: ",min_vol_ann," - ",max_vol_ann)
msg("Maximum accepted drawdown: ",max_dd_1y)
msg("Output DPI: ",dpi_out)
msg("Output directory: ",out_dir)

# ============================================================================
# HELPERS
# ============================================================================
safe_mean <- function(x){
  x <- as.numeric(x);x <- x[is.finite(x)]
  if(!length(x)) return(NA_real_)
  mean(x)
}

safe_median <- function(x){
  x <- as.numeric(x);x <- x[is.finite(x)]
  if(!length(x)) return(NA_real_)
  median(x)
}

safe_sd <- function(x){
  x <- as.numeric(x);x <- x[is.finite(x)]
  if(length(x)<2L) return(NA_real_)
  sd(x)
}

# Percentil [0,1]. Los ausentes reciben un valor neutral de 0.5.
percentile_score <- function(x,higher_is_better=TRUE){
  answer <- rep(.5,length(x))
  valid <- is.finite(x)
  n_valid <- sum(valid)
  if(n_valid<2L) return(answer)
  ranks <- frank(x[valid],ties.method="average")/n_valid
  if(!higher_is_better) ranks <- 1-ranks+1/n_valid
  answer[valid] <- ranks
  answer
}

clamp01 <- function(x){
  x <- as.numeric(x)
  x[!is.finite(x)] <- NA_real_
  pmin(pmax(x,0),1)
}

# Calidad histórica reescalada a [0,1].
model_quality_score <- function(balanced_accuracy,mcc,auc,brier,spearman){
  balanced_accuracy <- ifelse(is.finite(balanced_accuracy),balanced_accuracy,.5)
  mcc <- ifelse(is.finite(mcc),mcc,0)
  auc <- ifelse(is.finite(auc),auc,.5)
  brier <- ifelse(is.finite(brier),brier,.25)
  spearman <- ifelse(is.finite(spearman),spearman,0)

  balanced_component <- clamp01((balanced_accuracy-.5)/.15)
  mcc_component <- clamp01(mcc/.30)
  auc_component <- clamp01((auc-.5)/.20)
  brier_component <- clamp01((.30-brier)/.10)
  spearman_component <- clamp01(spearman/.30)

  result <- .30*balanced_component+.20*mcc_component+.20*auc_component+
            .10*brier_component+.20*spearman_component
  result[!is.finite(result)] <- 0
  clamp01(result)
}

# Estilo único utilizado por TODOS los gráficos T01-T19.
theme_top_picks <- function(){
  theme_minimal(base_size=12)+
    theme(
      plot.title=element_text(size=16,face="bold",color="#2C3E50"),
      plot.subtitle=element_text(size=11,color="#566573",margin=margin(b=8)),
      plot.caption=element_text(size=8.5,color="#566573"),
      plot.background=element_rect(fill="white",color=NA),
      panel.grid.minor=element_blank(),
      legend.position="bottom",
      strip.text=element_text(face="bold")
    )
}

# Registro de todos los PNG realmente generados.
plot_files <- list()

save_plot <- function(plot,id,title,width=13,height=8){
  filename <- paste0(id,".png")
  output_path <- file.path(out_dir,filename)
  ggsave(filename=output_path,plot=plot,width=width,height=height,dpi=dpi_out,bg="white")
  if(!file.exists(output_path)) stop("Plot file was not created: ",output_path)
  file_size <- file.info(output_path)$size
  if(is.na(file_size)||file_size<=0) stop("Generated plot is empty: ",output_path)
  plot_files[[id]] <<- list(file=filename,title=title)
  msg("Saved chart: ",filename," | size=",format(file_size,big.mark=",")," bytes")
  invisible(output_path)
}

# Devuelve un límite gráfico seguro aunque toda una métrica esté ausente.
safe_plot_upper <- function(x,minimum=1,multiplier=1.10){
  values <- as.numeric(x);values <- values[is.finite(values)]
  if(!length(values)) return(minimum)
  max(minimum,max(values)*multiplier)
}

# ============================================================================
# 1. IDENTIFY THE ACTIVE PREDICTION RUN
# ============================================================================
msg("------------------------------------------------------------")
msg("IDENTIFYING ACTIVE PREDICTION RUN")
msg("------------------------------------------------------------")

run_check <- as.data.table(DBI::dbGetQuery(con,"
  SELECT run_id,COUNT(*) AS rows,
         MIN(as_of_date) AS first_date,
         MAX(as_of_date) AS last_date
  FROM yahoo_finance.predicted_models
  GROUP BY run_id
  ORDER BY COUNT(*) DESC"))

if(!nrow(run_check)) stop("predicted_models is empty: run predictions first")
if(nrow(run_check)!=1L) stop("predicted_models contains several runs: ",paste(run_check$run_id,collapse=", "))

run_id <- as.character(run_check$run_id[1])
if(is.na(run_id)||!nzchar(run_id)) stop("Active predicted_models run_id is invalid")

msg("Prediction run: ",run_id)
msg("Prediction rows: ",format(run_check$rows[1],big.mark=","))
msg("Prediction dates: ",run_check$first_date[1]," -> ",run_check$last_date[1])

# ============================================================================
# 2. LOAD MODEL METRICS + AVAILABLE FORECAST MODELS
# ============================================================================
msg("------------------------------------------------------------")
msg("LOADING MODEL QUALITY METRICS")
msg("------------------------------------------------------------")

# Estas métricas son globales por modelo/horizonte. No dependemos de una
# columna instrument_id que podría no existir en model_evaluation_metrics.
model_metrics <- as.data.table(DBI::dbGetQuery(
  con,
  "SELECT model_name,horizon_sessions AS h,observations,
          mae_return,rmse_return,median_ae_return,r2_return,
          directional_accuracy,balanced_accuracy,
          precision_up,recall_up,specificity_down,f1_up,
          mcc,roc_auc,brier_score,spearman_return,
          top_decile_return_mean,top_decile_hit_rate
   FROM yahoo_finance.model_evaluation_metrics
   WHERE run_id=$1
   ORDER BY horizon_sessions,model_name",
  params=list(run_id)
))

if(!nrow(model_metrics)) stop("No model_evaluation_metrics found for run ",run_id)

model_metrics[,`:=`(
  model_name=as.character(model_name),
  h=as.integer(h)
)]

metric_numeric_columns <- setdiff(names(model_metrics),c("model_name","h"))
for(column in metric_numeric_columns) set(model_metrics,j=column,value=as.numeric(model_metrics[[column]]))

model_metrics[,quality_score:=model_quality_score(
  balanced_accuracy,mcc,roc_auc,brier_score,spearman_return
)]

msg("Model metric rows: ",nrow(model_metrics))
msg("Metric horizons: ",paste(sort(unique(model_metrics$h)),collapse=", "))
msg("Metric models: ",paste(sort(unique(model_metrics$model_name)),collapse=", "))

# Modelos realmente disponibles en las predicciones DIRECTAS futuras.
available_forecast_models <- as.data.table(DBI::dbGetQuery(
  con,
  "SELECT horizon_sessions AS h,model_name,COUNT(*) AS rows,
          COUNT(DISTINCT instrument_id) AS instruments
   FROM yahoo_finance.predicted_models
   WHERE run_id=$1
     AND record_type='forecast'
     AND step_sessions=horizon_sessions
     AND horizon_sessions IN (5,60)
   GROUP BY horizon_sessions,model_name
   ORDER BY horizon_sessions,model_name",
  params=list(run_id)
))

if(!nrow(available_forecast_models)) stop("No direct forecast models are available in predicted_models")
available_forecast_models[,`:=`(h=as.integer(h),model_name=as.character(model_name))]

msg("Direct forecast model availability:")
print(available_forecast_models)

# ============================================================================
# 3. SELECT BEST AVAILABLE PROBABILISTIC MODEL PER HORIZON
# ============================================================================
# OLS participa después en consenso de RETORNO, pero no puede ser selected_model
# porque no genera una probabilidad direccional.
eligible_metrics <- model_metrics[
  model_name %in% c(base_models,"ensemble")&
  model_name!="ols"
]

selected_models <- rbindlist(lapply(as.integer(horizons_cfg),function(horizon_value){
  available <- available_forecast_models[h==horizon_value,as.character(model_name)]
  probabilistic_available <- intersect(available,setdiff(c(base_models,"ensemble"),"ols"))

  if(!length(probabilistic_available))
    stop("No probabilistic direct forecast model available for H",horizon_value)

  candidates <- eligible_metrics[
    h==horizon_value&
    model_name %in% probabilistic_available&
    is.finite(quality_score)
  ]

  if(nrow(candidates)){
    best <- candidates[
      order(-quality_score,-balanced_accuracy,-spearman_return,model_name)
    ][1]

    msg("H",horizon_value,
        " selected=",best$model_name,
        " | quality=",round(best$quality_score,6),
        " | source=extended_metrics")

    return(data.table(
      h=as.integer(horizon_value),
      selected_model=as.character(best$model_name),
      model_quality=as.numeric(best$quality_score),
      balanced_accuracy=as.numeric(best$balanced_accuracy),
      mcc=as.numeric(best$mcc),
      roc_auc=as.numeric(best$roc_auc),
      brier_score=as.numeric(best$brier_score),
      spearman_return=as.numeric(best$spearman_return),
      selection_source="extended_metrics"
    ))
  }

  # Fallback seguro: ensemble si realmente existe; en caso contrario usamos el
  # primer modelo probabilístico disponible y hacemos explícito el fallback.
  fallback <- if("ensemble" %in% probabilistic_available) "ensemble" else sort(probabilistic_available)[1]
  fallback_metric <- model_metrics[h==horizon_value&model_name==fallback][1]

  msg("WARNING: no usable extended metric ranking for H",horizon_value,
      " | fallback=",fallback)

  data.table(
    h=as.integer(horizon_value),
    selected_model=fallback,
    model_quality=if(nrow(fallback_metric)) as.numeric(fallback_metric$quality_score) else .5,
    balanced_accuracy=if(nrow(fallback_metric)) as.numeric(fallback_metric$balanced_accuracy) else NA_real_,
    mcc=if(nrow(fallback_metric)) as.numeric(fallback_metric$mcc) else NA_real_,
    roc_auc=if(nrow(fallback_metric)) as.numeric(fallback_metric$roc_auc) else NA_real_,
    brier_score=if(nrow(fallback_metric)) as.numeric(fallback_metric$brier_score) else NA_real_,
    spearman_return=if(nrow(fallback_metric)) as.numeric(fallback_metric$spearman_return) else NA_real_,
    selection_source="fallback"
  )
}),use.names=TRUE,fill=TRUE)

if(nrow(selected_models)!=length(unique(horizons_cfg))) stop("Expected one selected model per configured horizon")
if(anyDuplicated(selected_models$h)) stop("Duplicate selected model horizon detected")
if(!all(as.integer(horizons_cfg) %in% selected_models$h)) stop("No selected model available for every configured horizon")

msg("Selected models:")
print(selected_models)

# ============================================================================
# 4. LOAD DIRECT FORECAST ANCHORS ONLY
# ============================================================================
msg("------------------------------------------------------------")
msg("LOADING DIRECT H5 / H60 FORECAST ANCHORS")
msg("------------------------------------------------------------")

forecasts <- as.data.table(DBI::dbGetQuery(
  con,
  "SELECT instrument_id,symbol,exchange_code,region_code,currency_code,
          horizon_sessions AS h,as_of_date,base_adj_close,
          model_name,predicted_return,predicted_probability,run_id,
          step_sessions
   FROM yahoo_finance.predicted_models
   WHERE run_id=$1
     AND record_type='forecast'
     AND step_sessions=horizon_sessions
     AND horizon_sessions IN (5,60)",
  params=list(run_id)
))

if(!nrow(forecasts)) stop("No direct forecast rows found")

# BIGINT se conserva como integer64. No lo convertimos a double.
forecasts[,`:=`(
  instrument_id=bit64::as.integer64(instrument_id),
  symbol=as.character(symbol),
  exchange_code=as.character(exchange_code),
  region_code=as.character(region_code),
  currency_code=as.character(currency_code),
  h=as.integer(h),
  as_of_date=as.Date(as_of_date),
  base_adj_close=as.numeric(base_adj_close),
  model_name=as.character(model_name),
  predicted_return=as.numeric(predicted_return),
  predicted_probability=as.numeric(predicted_probability),
  run_id=as.character(run_id),
  step_sessions=as.integer(step_sessions)
)]

if(uniqueN(forecasts$run_id)!=1L||unique(forecasts$run_id)!=run_id)
  stop("Forecast rows contain an unexpected run_id")

if(anyNA(forecasts$instrument_id)) stop("Direct forecasts contain missing instrument IDs")
if(anyNA(forecasts$as_of_date)) stop("Direct forecasts contain missing as_of_date values")
if(any(!is.finite(forecasts$base_adj_close)|forecasts$base_adj_close<=0))
  stop("Direct forecasts contain invalid base prices")
if(any(forecasts$step_sessions!=forecasts$h))
  stop("Non-direct forecast rows unexpectedly entered Top Picks")

# Una sola fila directa por instrumento/horizonte/modelo.
forecast_duplicates <- forecasts[
  ,.N,
  by=.(instrument_id,h,model_name)
][N>1L]

if(nrow(forecast_duplicates)){
  msg("Duplicated direct forecast rows:")
  print(head(forecast_duplicates,20))
  stop("Duplicated instrument/horizon/model direct forecasts detected")
}

# El anchor operativo de cada instrumento/horizonte debe provenir de una única
# fecha as_of dentro de la generación.
forecast_date_check <- forecasts[
  ,.(dates=uniqueN(as_of_date),first_date=min(as_of_date),last_date=max(as_of_date)),
  by=.(instrument_id,h)
][dates!=1L]

if(nrow(forecast_date_check)){
  print(head(forecast_date_check,20))
  stop("Some instrument/horizon forecasts contain several as_of dates")
}

as_of <- max(forecasts$as_of_date,na.rm=TRUE)
if(!is.finite(as.numeric(as_of))) stop("Unable to determine Top-Picks as-of date")

msg("Direct forecast rows: ",format(nrow(forecasts),big.mark=","))
msg("Forecast instruments: ",format(uniqueN(forecasts$instrument_id),big.mark=","))
msg("Forecast as-of date: ",as_of)
msg("Direct rows by horizon/model:")
print(forecasts[,.(
  rows=.N,
  instruments=uniqueN(instrument_id),
  probability_rows=sum(is.finite(predicted_probability))
),by=.(h,model_name)][order(h,model_name)])

# ============================================================================
# 5. BUILD MODEL-BY-MODEL FORECAST MATRIX
# ============================================================================
# Una columna de predicted_return para cada uno de los cinco modelos base y el
# ensemble. Esto permite mediana, media, dispersión y consenso.
forecast_wide <- dcast(
  forecasts[model_name %in% model_names],
  instrument_id+symbol+exchange_code+region_code+currency_code+
    h+as_of_date+base_adj_close~model_name,
  value.var="predicted_return"
)

if(!nrow(forecast_wide)) stop("Forecast pivot produced no rows")

missing_model_columns <- setdiff(model_names,names(forecast_wide))
if(length(missing_model_columns))
  stop("Missing forecast model columns: ",paste(missing_model_columns,collapse=", "))

# Cinco modelos base deben estar presentes para poder aplicar min_agree y medir
# realmente el consenso anunciado por el análisis.
missing_base_models <- setdiff(base_models,names(forecast_wide))
if(length(missing_base_models))
  stop("Missing base-model forecast columns: ",paste(missing_base_models,collapse=", "))

wide_duplicates <- forecast_wide[,.N,by=.(instrument_id,h)][N>1L]
if(nrow(wide_duplicates)){
  print(head(wide_duplicates,20))
  stop("Forecast wide table contains duplicate instrument/horizon rows")
}

# ============================================================================
# 6. PROBABILITIES FOR ENSEMBLE + SELECTED MODEL
# ============================================================================
# Probabilidad del ensemble. OLS no tiene probabilidad y nunca se selecciona
# como modelo probabilístico principal.
ensemble_probability <- forecasts[
  model_name=="ensemble",
  .(
    instrument_id,
    h,
    ensemble_probability=predicted_probability
  )
]

if(anyDuplicated(ensemble_probability,by=c("instrument_id","h")))
  stop("Duplicate ensemble probabilities detected")

forecast_wide <- merge(
  forecast_wide,
  ensemble_probability,
  by=c("instrument_id","h"),
  all.x=TRUE,
  sort=FALSE
)

# Extraemos la probabilidad del modelo REALMENTE seleccionado en cada horizonte.
selected_probability_source <- merge(
  forecasts[
    model_name!="ols",
    .(
      instrument_id,
      h,
      model_name,
      selected_probability=predicted_probability
    )
  ],
  selected_models[,.(h,model_name=selected_model)],
  by=c("h","model_name"),
  all=FALSE,
  sort=FALSE
)

selected_probability <- selected_probability_source[
  ,.(selected_probability=safe_mean(selected_probability)),
  by=.(instrument_id,h)
]

forecast_wide <- merge(
  forecast_wide,
  selected_probability,
  by=c("instrument_id","h"),
  all.x=TRUE,
  sort=FALSE
)

# ============================================================================
# 7. ATTACH MODEL QUALITY + SELECTED-MODEL RETURN
# ============================================================================
forecast_wide <- merge(
  forecast_wide,
  selected_models,
  by="h",
  all.x=TRUE,
  sort=FALSE
)

if(anyNA(forecast_wide$selected_model))
  stop("Forecast rows exist without a selected model")

# Recuperamos el return de la columna cuyo nombre coincide con selected_model.
forecast_wide[,selected_return:=vapply(seq_len(.N),function(index){
  model <- selected_model[index]
  value <- .SD[[model]][index]
  value <- as.numeric(value)
  if(is.finite(value)) value else NA_real_
},numeric(1)),.SDcols=model_names]

# ============================================================================
# 8. CONSENSUS + ROBUST FORECAST STATISTICS
# ============================================================================
# Acuerdo positivo entre los CINCO modelos base.
base_matrix <- as.matrix(forecast_wide[,..base_models])
storage.mode(base_matrix) <- "double"

forecast_wide[,agreement_positive:=rowSums(is.finite(base_matrix)&base_matrix>0)]
forecast_wide[,base_models_available:=rowSums(is.finite(base_matrix))]

# Mediana, media y dispersión ignorando ausentes caso a caso.
forecast_wide[,forecast_median:=apply(base_matrix,1,function(values){
  values <- values[is.finite(values)]
  if(!length(values)) NA_real_ else median(values)
})]

forecast_wide[,forecast_mean:=apply(base_matrix,1,function(values){
  values <- values[is.finite(values)]
  if(!length(values)) NA_real_ else mean(values)
})]

forecast_wide[,forecast_dispersion:=apply(base_matrix,1,function(values){
  values <- values[is.finite(values)]
  if(length(values)<2L) NA_real_ else sd(values)
})]

# Preferimos la probabilidad del modelo seleccionado y usamos ensemble como
# fallback únicamente cuando aquella no esté disponible.
forecast_wide[,probability_up:=fifelse(
  is.finite(selected_probability),
  selected_probability,
  ensemble_probability
)]
forecast_wide[,probability_up:=clamp01(probability_up)]

# Consistencia 1 = modelos muy próximos; 0 = alta dispersión relativa.
forecast_wide[,forecast_consistency:=1-clamp01(
  forecast_dispersion/pmax(abs(forecast_median),.01)
)]

msg("Forecast rows after pivot: ",format(nrow(forecast_wide),big.mark=","))
msg("Five-base-model coverage: ",
    round(mean(forecast_wide$base_models_available==length(base_models))*100,2),"%")
msg("Selected-model probability coverage: ",
    round(mean(is.finite(forecast_wide$selected_probability))*100,2),"%")
msg("Final probability coverage after ensemble fallback: ",
    round(mean(is.finite(forecast_wide$probability_up))*100,2),"%")
msg("Median forecast coverage: ",
    round(mean(is.finite(forecast_wide$forecast_median))*100,2),"%")

# ============================================================================
# END PART 1
# ============================================================================

# ============================================================================
# PART 2: PRICE HISTORY, RISK, FILTERING, SCORING AND CSV EXPORTS
# ============================================================================

# ============================================================================
# 9. PRICE HISTORY: RISK, TREND AND LIQUIDITY
# ============================================================================
msg("------------------------------------------------------------")
msg("CALCULATING PRICE-BASED RISK / TREND / LIQUIDITY")
msg("------------------------------------------------------------")

# Cargamos precios únicamente para los instrumentos presentes en las
# predicciones directas. instrument_id se conserva como integer64.
pick_ids <- unique(forecast_wide[,.(instrument_id)])
if(!nrow(pick_ids)) stop("No forecast instrument IDs are available")

DBI::dbWriteTable(
  con,
  "tmp_pick_ids",
  as.data.frame(pick_ids),
  temporary=TRUE,
  overwrite=TRUE
)

msg("Temporary instrument table created | instruments=",format(nrow(pick_ids),big.mark=","))

prices <- as.data.table(DBI::dbGetQuery(
  con,
  sprintf(
    "SELECT p.instrument_id,p.price_date,p.adj_close,p.volume
       FROM yahoo_finance.price_bar_daily p
       JOIN tmp_pick_ids t USING(instrument_id)
      WHERE p.price_date>=DATE '%s'-420
        AND p.price_date<=DATE '%s'
        AND p.adj_close>0
      ORDER BY p.instrument_id,p.price_date",
    format(as_of,"%Y-%m-%d"),
    format(as_of,"%Y-%m-%d")
  )
))

if(!nrow(prices)) stop("No price history found for forecast instruments")

prices[,`:=`(
  instrument_id=bit64::as.integer64(instrument_id),
  price_date=as.Date(price_date),
  adj_close=as.numeric(adj_close),
  volume=as.numeric(volume)
)]

prices <- prices[
  !is.na(instrument_id)&
  !is.na(price_date)&
  is.finite(adj_close)&
  adj_close>0
]

price_duplicates <- prices[,.N,by=.(instrument_id,price_date)][N>1L]
if(nrow(price_duplicates)){
  msg("Duplicated historical price rows:")
  print(head(price_duplicates,20))
  stop("Duplicate instrument/date rows detected in historical prices")
}

setorder(prices,instrument_id,price_date)
prices[,log_return:=c(NA_real_,diff(log(adj_close))),by=instrument_id]

msg("Price rows loaded: ",format(nrow(prices),big.mark=","))
msg("Price-history instruments: ",format(uniqueN(prices$instrument_id),big.mark=","))
msg("Price-history range: ",min(prices$price_date)," -> ",max(prices$price_date))

# ============================================================================
# 10. CALCULATE RISK, TREND AND LIQUIDITY PER INSTRUMENT
# ============================================================================
# Todas las métricas utilizan información conocida hasta as_of. Ningún precio
# posterior entra en la selección de oportunidades futuras.
market_metrics <- prices[,{
  observations <- .N
  close <- as.numeric(adj_close)
  returns <- as.numeric(log_return)
  traded_value <- close*as.numeric(volume)

  last_252 <- tail(close,min(252L,observations))
  recent_log_returns <- tail(returns,min(120L,observations))
  recent_log_returns <- recent_log_returns[is.finite(recent_log_returns)]
  recent_60_returns <- tail(returns,min(60L,observations))
  recent_60_returns <- recent_60_returns[is.finite(recent_60_returns)]
  recent_traded_value <- tail(traded_value,min(60L,observations))
  recent_traded_value <- recent_traded_value[is.finite(recent_traded_value)&recent_traded_value>=0]

  list(
    n_obs=as.integer(observations),
    last_price=close[observations],
    last_date=price_date[observations],
    volatility_annual=if(length(recent_60_returns)>=2L) sd(recent_60_returns)*sqrt(252) else NA_real_,
    max_abs_log_return=if(length(recent_log_returns)) max(abs(recent_log_returns)) else NA_real_,
    return_20=if(observations>20L) close[observations]/close[observations-20L]-1 else NA_real_,
    return_60=if(observations>60L) close[observations]/close[observations-60L]-1 else NA_real_,
    return_120=if(observations>120L) close[observations]/close[observations-120L]-1 else NA_real_,
    sma_50=if(observations>=50L) mean(tail(close,50L)) else NA_real_,
    sma_200=if(observations>=200L) mean(tail(close,200L)) else NA_real_,
    max_drawdown_1y=if(length(last_252)) min(last_252/cummax(last_252)-1) else NA_real_,
    average_daily_value=if(length(recent_traded_value)) mean(recent_traded_value) else NA_real_
  )
},by=instrument_id]

if(!nrow(market_metrics)) stop("No market metrics were generated")

msg("Price metric rows generated: ",format(nrow(market_metrics),big.mark=","))
msg("Volatility coverage: ",round(mean(is.finite(market_metrics$volatility_annual))*100,2),"%")
msg("Drawdown coverage: ",round(mean(is.finite(market_metrics$max_drawdown_1y))*100,2),"%")
msg("Liquidity coverage: ",round(mean(is.finite(market_metrics$average_daily_value))*100,2),"%")
msg("SMA50 coverage: ",round(mean(is.finite(market_metrics$sma_50))*100,2),"%")
msg("SMA200 coverage: ",round(mean(is.finite(market_metrics$sma_200))*100,2),"%")

# ============================================================================
# 11. LOAD INSTRUMENT NAMES
# ============================================================================
instrument_names <- as.data.table(DBI::dbGetQuery(
  con,
  "SELECT instrument_id,long_name
     FROM yahoo_finance.instrument_master"
))

if(!nrow(instrument_names)) stop("instrument_master contains no instrument names")

instrument_names[,`:=`(
  instrument_id=bit64::as.integer64(instrument_id),
  long_name=as.character(long_name)
)]

if(anyDuplicated(instrument_names$instrument_id)){
  duplicated_names <- instrument_names[,.N,by=instrument_id][N>1L]
  print(head(duplicated_names,20))
  stop("instrument_master contains duplicated instrument IDs")
}

msg("Instrument names loaded: ",format(nrow(instrument_names),big.mark=","))

# ============================================================================
# 12. CROSS-HORIZON AGREEMENT
# ============================================================================
msg("------------------------------------------------------------")
msg("CALCULATING CROSS-HORIZON AGREEMENT")
msg("------------------------------------------------------------")

horizon_agreement <- dcast(
  forecast_wide[,.(instrument_id,h,selected_return)],
  instrument_id~h,
  value.var="selected_return"
)

main_column <- as.character(horizons_cfg[["main"]])
tactical_column <- as.character(horizons_cfg[["tactical"]])

if(all(c(main_column,tactical_column) %in% names(horizon_agreement))){
  horizon_agreement[,cross_horizon_agreement:=fifelse(
    is.finite(get(main_column))&is.finite(get(tactical_column)),
    as.numeric(sign(get(main_column))==sign(get(tactical_column))),
    NA_real_
  )]
}else{
  msg("WARNING: cannot calculate cross-horizon agreement; missing horizon columns")
  horizon_agreement[,cross_horizon_agreement:=NA_real_]
}

horizon_agreement <- horizon_agreement[,.(instrument_id,cross_horizon_agreement)]

msg("Cross-horizon agreement coverage: ",
    round(mean(is.finite(horizon_agreement$cross_horizon_agreement))*100,2),"%")
msg("Positive cross-horizon agreement: ",
    round(mean(horizon_agreement$cross_horizon_agreement==1,na.rm=TRUE)*100,2),"%")

# ============================================================================
# 13. BACKTEST CALIBRATION OF SELECTED MODELS
# ============================================================================
msg("------------------------------------------------------------")
msg("LOADING BACKTEST EVIDENCE")
msg("------------------------------------------------------------")

DBI::dbWriteTable(
  con,
  "tmp_selected_pick_models",
  as.data.frame(selected_models[,.(horizon_sessions=h,model_name=selected_model)]),
  temporary=TRUE,
  overwrite=TRUE
)

backtest_sample <- as.data.table(DBI::dbGetQuery(
  con,
  "SELECT p.horizon_sessions AS h,p.model_name,
          p.predicted_return,p.predicted_probability,p.actual_return
     FROM yahoo_finance.predicted_models p
     JOIN tmp_selected_pick_models m
       ON m.horizon_sessions=p.horizon_sessions
      AND m.model_name=p.model_name
    WHERE p.run_id=$1
      AND p.record_type='backtest'
      AND MOD(p.instrument_id,5)=0
      AND p.predicted_return IS NOT NULL
      AND p.actual_return IS NOT NULL",
  params=list(run_id)
))

calibration <- data.table()

if(nrow(backtest_sample)){
  backtest_sample[,`:=`(
    h=as.integer(h),
    model_name=as.character(model_name),
    predicted_return=as.numeric(predicted_return),
    predicted_probability=as.numeric(predicted_probability),
    actual_return=as.numeric(actual_return)
  )]

  backtest_sample <- backtest_sample[
    is.finite(predicted_return)&is.finite(actual_return)
  ]

  if(nrow(backtest_sample)){
    # Los deciles se calculan independientemente por horizonte y modelo.
    backtest_sample[,prediction_decile:=pmin(
      10L,
      pmax(1L,ceiling(frank(predicted_return,ties.method="average")*10/.N))
    ),by=.(h,model_name)]

    calibration <- backtest_sample[,.(								  
      observations=.N,
      mean_prediction=safe_mean(predicted_return),
      mean_actual=safe_mean(actual_return),
      median_actual=safe_median(actual_return),
      hit_rate=safe_mean(as.numeric(actual_return>0)),
      mean_probability=safe_mean(predicted_probability)
    ),by=.(h,model_name,prediction_decile)]

    setorder(calibration,h,model_name,prediction_decile)
  }
}

msg("Backtest evidence loaded: ",format(nrow(backtest_sample),big.mark=","))
msg("Calibration rows generated: ",nrow(calibration))

# ============================================================================
# 14. FILTER AND RANK ASSETS
# ============================================================================
select_picks <- function(horizon_value){
  horizon_value <- as.integer(horizon_value)

  msg("------------------------------------------------------------")
  msg("SELECTING PICKS FOR H",horizon_value)
  msg("------------------------------------------------------------")

  data <- merge(
    forecast_wide[h==horizon_value],
    market_metrics,
    by="instrument_id",
    all.x=TRUE,
    sort=FALSE
  )

  data <- merge(
    data,
    instrument_names,
    by="instrument_id",
    all.x=TRUE,
    sort=FALSE
  )

  data <- merge(
    data,
    horizon_agreement,
    by="instrument_id",
    all.x=TRUE,
    sort=FALSE
  )

  if(!nrow(data)){
    msg("WARNING: no forecast rows are available for H",horizon_value)
    return(list(
      all=data.table(),
      picks=data.table(),
      survivors=data.table(),
      n_pass=0L,
      funnel=data.table()
    ))
  }

  msg("Initial H",horizon_value," universe: ",format(nrow(data),big.mark=","))

  # --------------------------------------------------------------------------
  # FILTER 1: POSITIVE FORECAST + PROBABILITY
  # --------------------------------------------------------------------------
  # Exigimos que tanto el modelo seleccionado como la mediana de los cinco
  # modelos base sean positivos.
  data[,filter_forecast:=
    is.finite(selected_return)&selected_return>0&
    is.finite(forecast_median)&forecast_median>0&
    is.finite(probability_up)&probability_up>=min_prob
  ]

  # --------------------------------------------------------------------------
  # FILTER 2: COMPLETE MODEL CONSENSUS DATA
  # --------------------------------------------------------------------------
  data[,filter_consensus:=
    is.finite(agreement_positive)&
    agreement_positive>=min_agree&
    base_models_available==length(base_models)
  ]

  # --------------------------------------------------------------------------
  # FILTER 3: LIQUID, OPERATING AND CLEAN ASSET
  # --------------------------------------------------------------------------
  data[,filter_quality:=
    is.finite(last_price)&last_price>=pick_min_price&
    is.finite(average_daily_value)&average_daily_value>=min_adv&
    is.finite(n_obs)&n_obs>=pick_min_obs&
    is.finite(max_abs_log_return)&max_abs_log_return<=max_abs_lr&
    !is.na(long_name)&nzchar(long_name)&
    !grepl(exclude_names,long_name,ignore.case=TRUE)&
    !grepl("^CFI.*\\.SN$",symbol)
  ]

  # --------------------------------------------------------------------------
  # FILTER 4: VOLATILITY + DRAWDOWN SAFETY
  # --------------------------------------------------------------------------
  data[,filter_safety:=
    is.finite(volatility_annual)&
    volatility_annual>=min_vol_ann&
    volatility_annual<=max_vol_ann&
    is.finite(max_drawdown_1y)&
    max_drawdown_1y>=max_dd_1y
  ]

  # --------------------------------------------------------------------------
  # FILTER 5: POSITIVE TREND
  # --------------------------------------------------------------------------
  data[,filter_uptrend:=
    is.finite(last_price)&
    is.finite(sma_50)&
    last_price>sma_50&
    is.finite(return_60)&
    return_60>0&
    (is.na(sma_200)|sma_50>sma_200)
  ]

  # --------------------------------------------------------------------------
  # SELECTION FUNNEL
  # --------------------------------------------------------------------------
  stage_consensus_name <- paste0(
    "Consensus: at least ",min_agree,"/",length(base_models)," models positive"
  )

  stages <- list(
    "Universe with forecast"=rep(TRUE,nrow(data)),
    "Positive model forecast and probability"=data$filter_forecast,
    stage_consensus_name=data$filter_consensus,
    "Operating company, price, liquidity, history and clean data"=data$filter_quality,
    "Volatility and drawdown safety limits"=data$filter_safety,
    "Positive trend: price>SMA50, return60>0 and SMA50>SMA200"=data$filter_uptrend
  )
  names(stages)[3] <- stage_consensus_name

  keep <- rep(TRUE,nrow(data))
  funnel_rows <- vector("list",length(stages))
  names(funnel_rows) <- names(stages)

  for(stage_name in names(stages)){
    stage_test <- as.logical(stages[[stage_name]])
    stage_test[is.na(stage_test)] <- FALSE
    keep <- keep&stage_test

    funnel_rows[[stage_name]] <- data.table(
      h=horizon_value,
      stage=stage_name,
      instruments=as.integer(sum(keep))
    )

    msg("  ",stage_name,": ",format(sum(keep),big.mark=","))
  }

  data[,passed:=keep]
  survivors <- data[passed==TRUE]

  msg("Assets passing every filter for H",horizon_value,": ",
      format(nrow(survivors),big.mark=","))

  if(!nrow(survivors)){
    msg("WARNING: no assets passed every filter for H",horizon_value)

    return(list(
      all=data,
      picks=data.table(),
      survivors=data.table(),
      n_pass=0L,
      funnel=rbindlist(funnel_rows,use.names=TRUE,fill=TRUE)
    ))
  }

  # --------------------------------------------------------------------------
  # RISK-ADJUSTED EXPECTED RETURN
  # --------------------------------------------------------------------------
  # Convertimos la volatilidad anual a la escala aproximada del horizonte.
  survivors[,risk_adjusted_return:=
    forecast_median/
    pmax(volatility_annual*sqrt(horizon_value/252),.001)
  ]

  # --------------------------------------------------------------------------
  # SCORE COMPONENTS [0,1]
  # --------------------------------------------------------------------------
  survivors[,`:=`(
    component_return=percentile_score(risk_adjusted_return),
    component_probability=percentile_score(probability_up),
    component_agreement=clamp01(agreement_positive/length(base_models)),
    component_momentum=percentile_score(return_60),
    component_drawdown=percentile_score(max_drawdown_1y),
    component_model_quality=clamp01(model_quality),
    component_consistency=clamp01(forecast_consistency),
    component_cross_horizon=fifelse(
      is.finite(cross_horizon_agreement),
      cross_horizon_agreement,
      .5
    ),
    component_liquidity=percentile_score(log1p(average_daily_value))
  )]

  # --------------------------------------------------------------------------
  # OPPORTUNITY SCORE: 0-100
  # --------------------------------------------------------------------------
  # 22% retorno ajustado al riesgo
  # 13% probabilidad
  # 10% consenso
  # 10% momentum
  # 10% drawdown
  # 15% calidad histórica del modelo
  #  8% consistencia entre forecasts
  #  7% acuerdo H5/H60
  #  5% liquidez
  survivors[,opportunity_score:=100*(
    .22*component_return+
    .13*component_probability+
    .10*component_agreement+
    .10*component_momentum+
    .10*component_drawdown+
    .15*component_model_quality+
    .08*component_consistency+
    .07*component_cross_horizon+
    .05*component_liquidity
  )]

  # Confidence mide la solidez de la evidencia, no la rentabilidad potencial.
  survivors[,confidence_score:=100*(
    .40*component_model_quality+
    .20*component_probability+
    .15*component_agreement+
    .15*component_consistency+
    .10*component_cross_horizon
  )]

  survivors[,`:=`(
    opportunity_score=pmin(pmax(opportunity_score,0),100),
    confidence_score=pmin(pmax(confidence_score,0),100)
  )]

  invalid_scores <- !is.finite(survivors$opportunity_score)|
                    survivors$opportunity_score<0|
                    survivors$opportunity_score>100|
                    !is.finite(survivors$confidence_score)|
                    survivors$confidence_score<0|
                    survivors$confidence_score>100

  if(any(invalid_scores)){
    print(head(survivors[invalid_scores],20))
    stop("Invalid Top-Picks scores detected for H",horizon_value)
  }

  setorder(
    survivors,
    -opportunity_score,
    -confidence_score,
    -risk_adjusted_return,
    symbol
  )

  survivors[,rank:=seq_len(.N)]
  picks <- head(copy(survivors),top_n_picks)

  if(anyDuplicated(survivors$rank)) stop("Duplicated survivor ranks for H",horizon_value)
  if(anyDuplicated(picks$instrument_id)) stop("Duplicated instruments in Top Picks H",horizon_value)
  if(nrow(picks)>top_n_picks) stop("Top-Picks count exceeds configured limit")

  msg("Survivors H",horizon_value,": ",format(nrow(survivors),big.mark=","))
  msg("Top picks H",horizon_value,": ",nrow(picks))
  msg("Selected model H",horizon_value,": ",unique(picks$selected_model))
  msg("Best opportunity score: ",round(max(picks$opportunity_score),2))
  msg("Lowest selected opportunity score: ",round(min(picks$opportunity_score),2))

  list(
    all=data,
    picks=picks,
    survivors=survivors,
    n_pass=nrow(survivors),
    funnel=rbindlist(funnel_rows,use.names=TRUE,fill=TRUE)
  )
}

# ============================================================================
# 15. RUN BOTH HORIZONS
# ============================================================================
msg("============================================================")
msg("RUNNING TOP-PICKS SELECTION")
msg("============================================================")

results <- lapply(horizons_cfg,select_picks)

selection_funnel <- rbindlist(
  lapply(results,`[[`,"funnel"),
  use.names=TRUE,
  fill=TRUE
)

if(!nrow(selection_funnel)) stop("Top-Picks selection funnel is empty")

for(result_name in names(results)){
  msg(
    result_name,
    " | H",horizons_cfg[[result_name]],
    " | survivors=",results[[result_name]]$n_pass,
    " | picks=",nrow(results[[result_name]]$picks)
  )
}

# ============================================================================
# 16. EXPORT CSV FILES
# ============================================================================
msg("------------------------------------------------------------")
msg("EXPORTING CSV FILES")
msg("------------------------------------------------------------")

csv_columns <- c(
  "rank","instrument_id","symbol","long_name","exchange_code","region_code",
  "currency_code","h","as_of_date","last_price","selected_model",
  "selection_source","selected_return","forecast_median","forecast_mean",
  "forecast_dispersion","probability_up","agreement_positive",
  "base_models_available","model_quality","balanced_accuracy","mcc","roc_auc",
  "brier_score","spearman_return","volatility_annual","max_drawdown_1y",
  "return_20","return_60","return_120","average_daily_value",
  "risk_adjusted_return","forecast_consistency","cross_horizon_agreement",
  "opportunity_score","confidence_score",base_models,"ensemble"
)

csv_files <- character()

# Exportamos universo completo, supervivientes y picks para cada horizonte,
# incluso cuando una tabla esté vacía. Esto deja evidencia clara de la ejecución.
for(result_name in names(results)){
  horizon_value <- as.integer(horizons_cfg[[result_name]])
  all_data <- copy(results[[result_name]]$all)
  survivors <- copy(results[[result_name]]$survivors)
  picks <- copy(results[[result_name]]$picks)

  all_file <- file.path(out_dir,sprintf("full_universe_h%d.csv",horizon_value))
  survivor_file <- file.path(out_dir,sprintf("all_survivors_h%d.csv",horizon_value))
  pick_file <- file.path(out_dir,sprintf("top_picks_h%d.csv",horizon_value))

  all_columns <- intersect(csv_columns,names(all_data))
  survivor_columns <- intersect(csv_columns,names(survivors))
  pick_columns <- intersect(csv_columns,names(picks))

  # fwrite conserva integer64 correctamente en texto.
  if(length(all_columns)){
    fwrite(all_data[,..all_columns],all_file)
  }else{
    fwrite(data.table(status="No universe rows produced"),all_file)
  }

  if(length(survivor_columns)){
    fwrite(survivors[,..survivor_columns],survivor_file)
  }else{
    fwrite(data.table(status="No assets passed every mandatory filter"),survivor_file)
  }

  if(length(pick_columns)){
    fwrite(picks[,..pick_columns],pick_file)
  }else{
    fwrite(data.table(status="No Top Picks available for this horizon"),pick_file)
  }

  csv_files <- c(csv_files,all_file,survivor_file,pick_file)

  msg("Saved: ",all_file," | rows=",nrow(all_data))
  msg("Saved: ",survivor_file," | rows=",nrow(survivors))
  msg("Saved: ",pick_file," | rows=",nrow(picks))
}

# Exportaciones transversales.
funnel_file <- file.path(out_dir,"selection_funnel.csv")
metrics_file <- file.path(out_dir,"model_quality_metrics.csv")
selected_models_file <- file.path(out_dir,"selected_models_by_horizon.csv")
calibration_file <- file.path(out_dir,"backtest_calibration.csv")

fwrite(selection_funnel,funnel_file)
fwrite(model_metrics,metrics_file)
fwrite(selected_models,selected_models_file)

if(nrow(calibration)){
  fwrite(calibration,calibration_file)
}else{
  fwrite(data.table(status="No valid backtest calibration rows"),calibration_file)
}

csv_files <- c(
  csv_files,
  funnel_file,
  metrics_file,
  selected_models_file,
  calibration_file
)

# Validamos que todos los CSV esperados existan y tengan contenido.
missing_csv <- csv_files[!file.exists(csv_files)]
if(length(missing_csv)) stop("CSV files were not created: ",paste(missing_csv,collapse=", "))

empty_csv <- csv_files[file.info(csv_files)$size<=0|is.na(file.info(csv_files)$size)]
if(length(empty_csv)) stop("Empty CSV files detected: ",paste(empty_csv,collapse=", "))

msg("CSV export completed | files=",length(csv_files))
for(csv_file in csv_files){
  msg("  CSV: ",basename(csv_file),
      " | size=",format(file.info(csv_file)$size,big.mark=",")," bytes")
}

# ============================================================================
# END PART 2
# ============================================================================

# ============================================================================
# PART 3: CHARTS T01-T19, RDS, FINAL VALIDATION AND SAFE DISCONNECTION
# ============================================================================
# Esta parte se ejecuta dentro de tryCatch para garantizar el cierre de la
# conexión PostgreSQL aunque falle un gráfico, la escritura del RDS o una
# validación final.
analysis_completed <- FALSE

tryCatch({

# ============================================================================
# 17. CHART T01: SELECTION FUNNEL
# ============================================================================
msg("------------------------------------------------------------")
msg("GENERATING TOP-PICKS CHARTS")
msg("------------------------------------------------------------")
msg("[T01/19] Selection funnel")

funnel_plot_data <- copy(selection_funnel)
stage_order <- unique(funnel_plot_data$stage)

funnel_plot_data[,`:=`(
  stage=factor(stage,levels=rev(stage_order)),
  horizon_label=paste0("Horizon: ",h," sessions")
)]

if(nrow(funnel_plot_data)){
  save_plot(
    ggplot(funnel_plot_data,aes(stage,instruments,fill=horizon_label))+
      geom_col(position="dodge",alpha=.9)+
      geom_text(
        aes(label=comma(instruments)),
        position=position_dodge(.9),
        hjust=-.1,
        size=3.1
      )+
      coord_flip()+
      scale_y_continuous(
        labels=comma,
        expand=expansion(mult=c(0,.18))
      )+
      scale_fill_viridis_d(name=NULL)+
      labs(
        title="Top-Picks Selection Funnel",
        subtitle="Assets surviving each forecast, consensus, quality, risk and trend filter",
        x=NULL,
        y="Instruments"
      )+
      theme_top_picks(),
    "T01_selection_funnel",
    "Selection funnel",
    14,
    7
  )
}else msg("WARNING: T01 skipped because the selection funnel is empty")

# ============================================================================
# 18. CHART T02: DIRECTIONAL AND BALANCED ACCURACY
# ============================================================================
msg("[T02/19] Model directional accuracy")

metrics_accuracy <- melt(
  model_metrics[
    !grepl("^baseline",model_name),
    .(
      model_name,
      h,
      directional_accuracy,
      balanced_accuracy
    )
  ],
  id.vars=c("model_name","h"),
  variable.name="metric",
  value.name="value"
)

metrics_accuracy <- metrics_accuracy[is.finite(value)]

if(nrow(metrics_accuracy)){
  accuracy_upper <- safe_plot_upper(
    metrics_accuracy$value,
    minimum=.68,
    multiplier=1.08
  )

  save_plot(
    ggplot(
      metrics_accuracy,
      aes(reorder(model_name,value),value,fill=metric)
    )+
      geom_col(position="dodge",alpha=.9)+
      geom_hline(yintercept=.5,linetype="dashed",color="red")+
      facet_wrap(~paste0("Horizon: ",h," sessions"))+
      coord_flip()+
      scale_fill_manual(
        values=c(
          directional_accuracy="#2E86C1",
          balanced_accuracy="#27AE60"
        ),
        labels=c(
          "Directional accuracy",
          "Balanced accuracy"
        ),
        name=NULL
      )+
      scale_y_continuous(
        limits=c(0,accuracy_upper),
        labels=percent_format(accuracy=.1)
      )+
      labs(
        title="Model Directional Accuracy",
        subtitle="Balanced accuracy controls for unequal class frequencies",
        x=NULL,
        y="Accuracy"
      )+
      theme_top_picks(),
    "T02_model_accuracy",
    "Model directional and balanced accuracy",
    13,
    7
  )
}else msg("WARNING: T02 skipped because no finite accuracy metrics exist")

# ============================================================================
# 19. CHART T03: MCC, AUC EDGE AND SPEARMAN
# ============================================================================
msg("[T03/19] MCC, ROC-AUC edge and Spearman")

metrics_quality <- melt(
  model_metrics[
    model_name %in% c(base_models,"ensemble"),
    .(
      model_name,
      h,
      MCC=mcc,
      `ROC-AUC edge`=roc_auc-.5,
      Spearman=spearman_return
    )
  ],
  id.vars=c("model_name","h"),
  variable.name="metric",
  value.name="value"
)

metrics_quality <- metrics_quality[is.finite(value)]

if(nrow(metrics_quality)){
  save_plot(
    ggplot(metrics_quality,aes(model_name,value,fill=metric))+
      geom_col(position="dodge",alpha=.9)+
      geom_hline(yintercept=0,linetype="dashed",color="grey45")+
      facet_wrap(
        ~paste0("Horizon: ",h," sessions"),
        scales="free_y"
      )+
      scale_fill_viridis_d(name=NULL)+
      labs(
        title="MCC, ROC-AUC Edge and Spearman",
        subtitle="AUC is shown as AUC minus 0.5; zero represents random ranking",
        x="Model",
        y="Quality metric"
      )+
      theme_top_picks()+
      theme(axis.text.x=element_text(angle=35,hjust=1)),
    "T03_model_quality",
    "MCC, AUC and Spearman",
    14,
    7
  )
}else msg("WARNING: T03 skipped because no finite model-quality metrics exist")

# ============================================================================
# 20. CHARTS T04-T05: BACKTEST CALIBRATION
# ============================================================================
msg("[T04-T05/19] Backtest calibration")

if(nrow(calibration)){
  calibration_return <- melt(
    calibration,
    id.vars=c("h","model_name","prediction_decile"),
    measure.vars=c("mean_actual","median_actual"),
    variable.name="metric",
    value.name="actual_return"
  )

  calibration_return <- calibration_return[is.finite(actual_return)]

  if(nrow(calibration_return)){
    save_plot(
      ggplot(
        calibration_return,
        aes(factor(prediction_decile),actual_return,fill=metric)
      )+
        geom_col(position="dodge",alpha=.9)+
        geom_hline(yintercept=0)+
        facet_wrap(
          ~paste0("Horizon: ",h," | ",model_name),
          scales="free_y"
        )+
        scale_y_continuous(labels=percent_format(accuracy=.1))+
        scale_fill_manual(
          values=c(
            mean_actual="#27AE60",
            median_actual="#8E44AD"
          ),
          labels=c("Mean","Median"),
          name="Realised return"
        )+
        labs(
          title="Realised Return by Prediction Decile",
          subtitle="Decile 10 contains the most bullish predictions",
          x="Prediction decile",
          y="Realised return"
        )+
        theme_top_picks(),
      "T04_backtest_calibration",
      "Backtest calibration by prediction decile",
      13,
      7
    )
  }else msg("WARNING: T04 skipped because calibration returns are unavailable")

  calibration_hit <- calibration[is.finite(hit_rate)]

  if(nrow(calibration_hit)){
    hit_upper <- min(
      1.08,
      safe_plot_upper(
        calibration_hit$hit_rate,
        minimum=.85,
        multiplier=1.12
      )
    )

    save_plot(
      ggplot(
        calibration_hit,
        aes(factor(prediction_decile),hit_rate)
      )+
        geom_col(fill="#2E86C1",alpha=.9)+
        geom_hline(
          yintercept=.5,
          linetype="dashed",
          color="red"
        )+
        geom_text(
          aes(label=percent(hit_rate,accuracy=.1)),
          vjust=-.35,
          size=3
        )+
        facet_wrap(
          ~paste0("Horizon: ",h," | ",model_name)
        )+
        scale_y_continuous(
          limits=c(0,hit_upper),
          labels=percent_format(accuracy=1)
        )+
        labs(
          title="Hit Rate by Prediction Decile",
          subtitle="Share of observations with a positive realised return",
          x="Prediction decile",
          y="Hit rate"
        )+
        theme_top_picks(),
      "T05_backtest_hit_rate",
      "Backtest hit rate by decile",
      13,
      7
    )
  }else msg("WARNING: T05 skipped because calibration hit rates are unavailable")
}else msg("WARNING: T04-T05 skipped because no calibration rows exist")

# ============================================================================
# 21. CHART T06: EXPECTED-RETURN DISTRIBUTION
# ============================================================================
msg("[T06/19] Expected-return distribution")

all_universes <- rbindlist(
  lapply(results,`[[`,"all"),
  use.names=TRUE,
  fill=TRUE
)

if(nrow(all_universes)){
  all_universes[,`:=`(
    horizon_label=paste0("Horizon: ",h," sessions"),
    selection_group=fifelse(
      passed %in% TRUE,
      "Selected",
      "Rest of universe"
    )
  )]

  distribution_data <- all_universes[is.finite(selected_return)]

  if(nrow(distribution_data)){
    save_plot(
      ggplot(
        distribution_data,
        aes(selected_return,fill=selection_group)
      )+
        geom_histogram(
          bins=80,
          alpha=.8,
          position="identity"
        )+
        geom_vline(
          xintercept=0,
          linetype="dashed"
        )+
        facet_wrap(
          ~horizon_label,
          scales="free"
        )+
        scale_x_continuous(
          labels=percent_format(accuracy=1)
        )+
        scale_fill_manual(
          values=c(
            "Rest of universe"="#AAB7B8",
            "Selected"="#27AE60"
          ),
          name=NULL
        )+
        labs(
          title="Distribution of Selected-Model Forecasts",
          subtitle="Full direct-forecast universe compared with assets passing every filter",
          x="Selected-model expected return",
          y="Instruments"
        )+
        theme_top_picks(),
      "T06_expected_return_distribution",
      "Expected-return distribution",
      13,
      7
    )
  }else msg("WARNING: T06 skipped because no finite forecasts are available")
}else msg("WARNING: T06 skipped because the combined universe is empty")

# ============================================================================
# 22. PER-HORIZON CHARTS T07-T17
# ============================================================================
for(result_name in names(results)){
  result <- results[[result_name]]
  horizon_value <- as.integer(horizons_cfg[[result_name]])
  tag <- paste0("h",horizon_value)

  if(!nrow(result$picks)){
    msg("No picks for H",horizon_value,"; detailed charts T07-T17 skipped")
    next
  }

  picks <- copy(result$picks)

  picks[,label:=paste0(
    fifelse(is.na(symbol)|!nzchar(symbol),as.character(instrument_id),symbol),
    " (",
    fifelse(is.na(exchange_code)|!nzchar(exchange_code),"UNKNOWN",exchange_code),
    ")"
  )]

  # Ordenamos factores según el ranking final.
  setorder(picks,rank)
  picks[,label:=factor(label,levels=rev(unique(label)))]

  msg("------------------------------------------------------------")
  msg("DETAILED CHARTS FOR H",horizon_value," | picks=",nrow(picks))
  msg("------------------------------------------------------------")

  # --------------------------------------------------------------------------
  # T07: RISK VS EXPECTED RETURN
  # --------------------------------------------------------------------------
  msg("[T07/19] Risk versus expected return | H",horizon_value)

  scatter_universe <- result$all[
    agreement_positive>=min_agree&
    is.finite(selected_return)&
    selected_return>0&
    is.finite(volatility_annual)&
    volatility_annual<1.5
  ]

  if(nrow(scatter_universe)){
    scatter_universe[,is_pick:=instrument_id %in% picks$instrument_id]
    labelled <- scatter_universe[is_pick==TRUE][order(-selected_return)]
    labelled <- head(labelled,15L)

    save_plot(
      ggplot(
        scatter_universe,
        aes(volatility_annual,selected_return)
      )+
        geom_point(
          data=scatter_universe[is_pick==FALSE],
          color="#AAB7B8",
          alpha=.3,
          size=1
        )+
        geom_point(
          data=scatter_universe[is_pick==TRUE],
          aes(color=probability_up),
          size=3.2
        )+
        geom_text(
          data=labelled,
          aes(label=symbol),
          vjust=-.9,
          size=3,
          check_overlap=TRUE
        )+
        scale_color_viridis_c(
          name="P(up)",
          labels=percent_format(accuracy=1)
        )+
        scale_x_continuous(
          labels=percent_format(accuracy=1)
        )+
        scale_y_continuous(
          labels=percent_format(accuracy=1)
        )+
        labs(
          title=paste0("Risk vs. Expected Return: H",horizon_value),
          subtitle="Coloured assets are the final selected opportunities",
          x="Annualised volatility",
          y="Selected-model expected return"
        )+
        theme_top_picks()+
        theme(legend.position="right"),
      paste0("T07_risk_return_",tag),
      paste0("Risk and expected return, H",horizon_value),
      12,
      8
    )
  }else msg("WARNING: T07 skipped for H",horizon_value," because scatter data is empty")

  # --------------------------------------------------------------------------
  # T08: ROBUST EXPECTED RETURN
  # --------------------------------------------------------------------------
  msg("[T08/19] Robust expected return | H",horizon_value)

  expected_return_data <- picks[is.finite(forecast_median)]

  if(nrow(expected_return_data)){
    save_plot(
      ggplot(
        expected_return_data,
        aes(label,forecast_median,fill=probability_up)
      )+
        geom_col(alpha=.92)+
        geom_text(
          aes(label=percent(forecast_median,accuracy=.1)),
          hjust=-.1,
          size=3.1
        )+
        coord_flip()+
        scale_fill_viridis_c(
          name="P(up)",
          labels=percent_format(accuracy=1),
          na.value="grey70"
        )+
        scale_y_continuous(
          labels=percent_format(accuracy=1),
          expand=expansion(mult=c(0,.18))
        )+
        labs(
          title=paste0("Top Picks: Robust Expected Return, H",horizon_value),
          subtitle=paste0(
            "Median of five base models | as of ",format(as_of),
            " | selected model: ",paste(unique(picks$selected_model),collapse=", ")
          ),
          x=NULL,
          y="Median expected return"
        )+
        theme_top_picks()+
        theme(legend.position="right"),
      paste0("T08_top_expected_return_",tag),
      paste0("Robust expected return, H",horizon_value),
      12,
      9
    )
  }else msg("WARNING: T08 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T09: OPPORTUNITY-SCORE BREAKDOWN
  # --------------------------------------------------------------------------
  msg("[T09/19] Opportunity-score breakdown | H",horizon_value)

  score_components <- melt(
    picks[, .(
      label,
      `Risk-adjusted return`=.22*component_return,
      Probability=.13*component_probability,
      `Model agreement`=.10*component_agreement,
      Momentum=.10*component_momentum,
      `Low drawdown`=.10*component_drawdown,
      `Model quality`=.15*component_model_quality,
      Consistency=.08*component_consistency,
      `Cross-horizon`=.07*component_cross_horizon,
      Liquidity=.05*component_liquidity
    )],
    id.vars="label",
    variable.name="component",
    value.name="points"
  )

  score_components <- score_components[is.finite(points)]

  if(nrow(score_components)){
    save_plot(
      ggplot(
        score_components,
        aes(label,points*100,fill=component)
      )+
        geom_col(alpha=.92)+
        coord_flip()+
        scale_fill_viridis_d(name=NULL)+
        labs(
          title=paste0("Opportunity Score Breakdown: H",horizon_value),
          subtitle="Contribution of every auditable criterion to the 0-100 score",
          x=NULL,
          y="Score points"
        )+
        theme_top_picks()+
        guides(fill=guide_legend(nrow=3)),
      paste0("T09_score_breakdown_",tag),
      paste0("Score breakdown, H",horizon_value),
      13,
      10
    )
  }else msg("WARNING: T09 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T10: MODEL-BY-MODEL FORECASTS
  # --------------------------------------------------------------------------
  msg("[T10/19] Model agreement | H",horizon_value)

  forecast_heatmap <- melt(
    picks[,c("label",base_models,"ensemble"),with=FALSE],
    id.vars="label",
    variable.name="model",
    value.name="forecast"
  )

  forecast_heatmap <- forecast_heatmap[is.finite(forecast)]

  if(nrow(forecast_heatmap)){
    save_plot(
      ggplot(
        forecast_heatmap,
        aes(model,label,fill=forecast)
      )+
        geom_tile(color="white")+
        geom_text(
          aes(label=percent(forecast,accuracy=.1)),
          size=2.8
        )+
        scale_fill_gradient2(
          low="#E74C3C",
          mid="white",
          high="#27AE60",
          midpoint=0,
          labels=percent_format(accuracy=1),
          name="Predicted\nreturn"
        )+
        labs(
          title=paste0("Model-by-Model Forecasts: H",horizon_value),
          subtitle="Green indicates a positive direct forecast",
          x="Model",
          y=NULL
        )+
        theme_top_picks()+
        theme(legend.position="right"),
      paste0("T10_model_agreement_",tag),
      paste0("Model agreement, H",horizon_value),
      12,
      9
    )
  }else msg("WARNING: T10 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T11: SAFETY PROFILE
  # --------------------------------------------------------------------------
  msg("[T11/19] Safety profile | H",horizon_value)

  safety_data <- picks[
    is.finite(max_drawdown_1y)&
    is.finite(volatility_annual)&
    is.finite(forecast_median)&
    is.finite(confidence_score)
  ]

  if(nrow(safety_data)){
    save_plot(
      ggplot(
        safety_data,
        aes(
          max_drawdown_1y,
          volatility_annual,
          size=abs(forecast_median),
          color=confidence_score
        )
      )+
        geom_point(alpha=.88)+
        geom_text(
          aes(label=symbol),
          vjust=-1,
          size=3,
          check_overlap=TRUE,
          show.legend=FALSE
        )+
        scale_color_viridis_c(name="Confidence")+
        scale_size_continuous(
          name="Expected\nreturn",
          labels=percent_format(accuracy=1),
          range=c(3,10)
        )+
        scale_x_continuous(
          labels=percent_format(accuracy=1)
        )+
        scale_y_continuous(
          labels=percent_format(accuracy=1)
        )+
        labs(
          title=paste0("Safety Profile of Picks: H",horizon_value),
          subtitle="Drawdown versus volatility; colour reflects confidence",
          x="Maximum one-year drawdown",
          y="Annualised 60-session volatility"
        )+
        theme_top_picks()+
        theme(legend.position="right"),
      paste0("T11_safety_profile_",tag),
      paste0("Safety profile, H",horizon_value),
      12,
      8
    )
  }else msg("WARNING: T11 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T12: HISTORICAL MOMENTUM
  # --------------------------------------------------------------------------
  msg("[T12/19] Historical momentum | H",horizon_value)

  momentum_data <- melt(
    picks[, .(
      label,
      `20 sessions`=return_20,
      `60 sessions`=return_60,
      `120 sessions`=return_120
    )],
    id.vars="label",
    variable.name="window",
    value.name="past_return"
  )

  momentum_data <- momentum_data[is.finite(past_return)]

  if(nrow(momentum_data)){
    save_plot(
      ggplot(
        momentum_data,
        aes(label,past_return,fill=window)
      )+
        geom_col(position="dodge",alpha=.92)+
        coord_flip()+
        scale_fill_viridis_d(name="Look-back")+
        scale_y_continuous(
          labels=percent_format(accuracy=1)
        )+
        labs(
          title=paste0("Historical Momentum: H",horizon_value),
          subtitle="Past 20, 60 and 120-session returns",
          x=NULL,
          y="Past return"
        )+
        theme_top_picks(),
      paste0("T12_momentum_",tag),
      paste0("Momentum, H",horizon_value),
      12,
      9
    )
  }else msg("WARNING: T12 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T13: EXCHANGE MIX
  # --------------------------------------------------------------------------
  msg("[T13/19] Exchange mix | H",horizon_value)

  exchange_source <- copy(picks)
  exchange_source[
    is.na(exchange_code)|!nzchar(exchange_code),
    exchange_code:="UNKNOWN"
  ]

  exchange_mix <- exchange_source[, .(
    instruments=.N,
    average_score=safe_mean(opportunity_score)
  ),by=exchange_code][order(-instruments)]

  if(nrow(exchange_mix)){
    save_plot(
      ggplot(
        exchange_mix,
        aes(
          reorder(exchange_code,instruments),
          instruments,
          fill=average_score
        )
      )+
        geom_col(alpha=.92)+
        geom_text(
          aes(label=instruments),
          hjust=-.2
        )+
        coord_flip()+
        scale_fill_viridis_c(
          name="Avg. score",
          na.value="grey70"
        )+
        scale_y_continuous(
          expand=expansion(mult=c(0,.15))
        )+
        labs(
          title=paste0("Selected Assets by Exchange: H",horizon_value),
          x="Exchange",
          y="Number of picks"
        )+
        theme_top_picks(),
      paste0("T13_exchange_mix_",tag),
      paste0("Exchange mix, H",horizon_value),
      10,
      6
    )
  }else msg("WARNING: T13 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # PREPARE SELECTED PRICE DATA FOR T14-T16
  # --------------------------------------------------------------------------
  selected_prices <- prices[
    instrument_id %in% picks$instrument_id&
    price_date>=as_of-365
  ]

  selected_prices <- merge(
    selected_prices,
    picks[, .(
      instrument_id,
      pick_label=as.character(label),
      rank
    )],
    by="instrument_id",
    all=FALSE,
    sort=FALSE
  )

  if(nrow(selected_prices)){
    setorder(selected_prices,instrument_id,price_date)
    selected_prices[,sma_50:=frollmean(
      adj_close,
      50L,
      align="right"
    ),by=instrument_id]
  }

  # --------------------------------------------------------------------------
  # T14: PRICE + SMA50
  # --------------------------------------------------------------------------
  msg("[T14/19] Price and SMA50 | H",horizon_value)

  top_12_ids <- head(picks$instrument_id,12L)
  small_multiples <- selected_prices[
    instrument_id %in% top_12_ids
  ]

  if(nrow(small_multiples)){
    label_order <- unique(
      small_multiples[order(rank),pick_label]
    )

    small_multiples[,pick_label:=factor(
      pick_label,
      levels=label_order
    )]

    save_plot(
      ggplot(
        small_multiples,
        aes(price_date,adj_close)
      )+
        geom_line(
          color="#2E86C1",
          linewidth=.7
        )+
        geom_line(
          aes(y=sma_50),
          color="#E67E22",
          linewidth=.6,
          na.rm=TRUE
        )+
        facet_wrap(
          ~pick_label,
          scales="free_y",
          ncol=3
        )+
        labs(
          title=paste0("Price and SMA50: H",horizon_value),
          subtitle="Blue: adjusted close | Orange: 50-session moving average",
          x=NULL,
          y="Adjusted close"
        )+
        theme_top_picks(),
      paste0("T14_price_small_multiples_",tag),
      paste0("Price paths, H",horizon_value),
      14,
      11
    )
  }else msg("WARNING: T14 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T15: NORMALISED PERFORMANCE
  # --------------------------------------------------------------------------
  msg("[T15/19] Normalised performance | H",horizon_value)

  top_10_ids <- head(picks$instrument_id,10L)
  normalised <- copy(
    selected_prices[instrument_id %in% top_10_ids]
  )

  if(nrow(normalised)){
    normalised[,base_100:={
      first_valid <- adj_close[which(is.finite(adj_close)&adj_close>0)[1]]
      if(length(first_valid)&&is.finite(first_valid)&&first_valid>0)
        adj_close/first_valid*100
      else
        rep(NA_real_,.N)
    },by=instrument_id]

    normalised <- normalised[is.finite(base_100)]

    if(nrow(normalised)){
      save_plot(
        ggplot(
          normalised,
          aes(price_date,base_100,color=pick_label)
        )+
          geom_line(linewidth=.8)+
          geom_hline(
            yintercept=100,
            linetype="dashed",
            color="grey50"
          )+
          scale_color_viridis_d(name=NULL)+
          labs(
            title=paste0("Normalised Performance: Top 10 H",horizon_value),
            subtitle="Each series starts at 100",
            x=NULL,
            y="Index, base 100"
          )+
          theme_top_picks()+
          guides(color=guide_legend(nrow=3)),
        paste0("T15_normalised_performance_",tag),
        paste0("Normalised performance, H",horizon_value),
        13,
        8
      )
    }else msg("WARNING: T15 skipped because normalisation produced no rows")
  }else msg("WARNING: T15 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T16: CORRELATION
  # --------------------------------------------------------------------------
  msg("[T16/19] Correlation matrix | H",horizon_value)

  if(nrow(selected_prices)){
    correlation_data <- dcast(
      selected_prices[, .(
        price_date,
        log_return,
        pick_label
      )],
      price_date~pick_label,
      value.var="log_return"
    )

    if(ncol(correlation_data)>2L){
      correlation_matrix <- suppressWarnings(cor(
        as.matrix(correlation_data[,-1]),
        use="pairwise.complete.obs"
      ))

      if(length(correlation_matrix)){
        correlation_long <- as.data.table(
          as.table(correlation_matrix)
        )

        setnames(
          correlation_long,
          c("asset_a","asset_b","correlation")
        )

        correlation_long <- correlation_long[
          is.finite(correlation)
        ]

        if(nrow(correlation_long)){
          save_plot(
            ggplot(
              correlation_long,
              aes(asset_a,asset_b,fill=correlation)
            )+
              geom_tile(color="white")+
              scale_fill_gradient2(
                low="#2E86C1",
                mid="white",
                high="#C0392B",
                midpoint=0,
                limits=c(-1,1),
                name="Correlation"
              )+
              labs(
                title=paste0("Correlation Between Picks: H",horizon_value),
                subtitle="Daily log returns",
                x=NULL,
                y=NULL
              )+
              theme_top_picks()+
              theme(
                axis.text.x=element_text(
                  angle=60,
                  hjust=1
                ),
                legend.position="right"
              ),
            paste0("T16_correlation_",tag),
            paste0("Correlation, H",horizon_value),
            11,
            10
          )
        }else msg("WARNING: T16 skipped because correlations are not finite")
      }
    }else msg("WARNING: T16 skipped because fewer than two assets have price data")
  }else msg("WARNING: T16 skipped for H",horizon_value)

  # --------------------------------------------------------------------------
  # T17: PREDICTED VS REAL
  # --------------------------------------------------------------------------
  msg("[T17/19] Predicted versus realised | H",horizon_value)

  top_12 <- head(copy(picks),12L)

  if(nrow(top_12)){
    predicted_actual <- load_pva(
      con,
      top_12$instrument_id,
      horizon_value
    )

    if(
      (!is.null(predicted_actual$bt)&&nrow(predicted_actual$bt))||
      (!is.null(predicted_actual$fc)&&nrow(predicted_actual$fc))
    ){
      labels <- setNames(
        as.character(top_12$label),
        as.character(top_12$instrument_id)
      )

      save_plot(
        pva_plot(
          predicted_actual,
          horizon_value,
          labels=labels,
          ncol=3,
          subtitle=paste0(
            "Backtest predicted vs realised price and current direct-anchor forecast path | H",
            horizon_value
          )
        ),
        paste0("T17_pred_vs_real_",tag),
        paste0("Predicted versus realised, H",horizon_value),
        14,
        12
      )
    }else msg("WARNING: T17 skipped because PVA returned no data")
  }else msg("WARNING: T17 skipped because no picks are available")
}

# ============================================================================
# 23. T18: MARKET-WIDE PREDICTED VS REAL
# ============================================================================
msg("------------------------------------------------------------")
msg("MARKET-WIDE PREDICTED VS REALISED")
msg("------------------------------------------------------------")
msg("[T18/19] Market-wide predicted versus realised return")

market_pva <- lapply(
  setNames(
    as.integer(horizons_cfg),
    as.character(horizons_cfg)
  ),
  function(horizon_value){
    load_pva_market(con,horizon_value)
  }
)

market_rows <- sum(vapply(
  market_pva,
  function(data) if(is.null(data)) 0L else nrow(data),
  integer(1)
))

if(market_rows>0L){
  save_plot(
    pva_market_plot(market_pva),
    "T18_market_pred_vs_real",
    "Market-wide predicted versus realised return",
    13,
    9
  )
}else msg("WARNING: T18 skipped because no market-wide PVA rows exist")

# ============================================================================
# 24. T19: PREDICTED VS REAL SCATTER
# ============================================================================
msg("[T19/19] Predicted versus realised return scatter")

scatter_parts <- lapply(
  as.integer(horizons_cfg),
  function(horizon_value){
    load_pva_scatter(con,horizon_value)
  }
)

scatter_parts <- Filter(
  function(data) !is.null(data)&&nrow(data)>0L,
  scatter_parts
)

scatter_pva <- if(length(scatter_parts)){
  rbindlist(
    scatter_parts,
    use.names=TRUE,
    fill=TRUE
  )
}else{
  data.table()
}

if(nrow(scatter_pva)){
  save_plot(
    pva_scatter_plot(scatter_pva),
    "T19_pred_vs_real_scatter",
    "Predicted versus realised return scatter",
    13,
    7
  )
}else msg("WARNING: T19 skipped because no scatter rows exist")

# ============================================================================
# 25. VALIDATE FINAL TOP-PICKS TABLES
# ============================================================================
msg("------------------------------------------------------------")
msg("VALIDATING FINAL TOP-PICKS RESULTS")
msg("------------------------------------------------------------")

for(result_name in names(results)){
  horizon_value <- as.integer(horizons_cfg[[result_name]])
  picks <- results[[result_name]]$picks
  survivors <- results[[result_name]]$survivors

  if(nrow(picks)>top_n_picks)
    stop("H",horizon_value," contains more picks than TOP_PICKS_COUNT")

  if(nrow(picks)){
    if(anyDuplicated(picks$instrument_id))
      stop("Duplicated instruments in final H",horizon_value," picks")

    if(anyDuplicated(picks$rank))
      stop("Duplicated ranks in final H",horizon_value," picks")

    expected_ranks <- seq_len(nrow(picks))

    if(!identical(as.integer(picks$rank),as.integer(expected_ranks)))
      stop("Non-consecutive final ranks in H",horizon_value)

    if(any(!is.finite(picks$opportunity_score))||
       any(picks$opportunity_score<0|picks$opportunity_score>100))
      stop("Invalid opportunity scores in H",horizon_value)

    if(any(!is.finite(picks$confidence_score))||
       any(picks$confidence_score<0|picks$confidence_score>100))
      stop("Invalid confidence scores in H",horizon_value)

    if(any(picks$base_models_available!=length(base_models)))
      stop("Final H",horizon_value," picks do not contain five base-model forecasts")

    if(any(picks$agreement_positive<min_agree))
      stop("Final H",horizon_value," picks violate minimum model agreement")

    if(any(!is.finite(picks$probability_up)|picks$probability_up<min_prob))
      stop("Final H",horizon_value," picks violate minimum probability")
  }

  msg(
    "H",horizon_value,
    " validation OK | survivors=",nrow(survivors),
    " | picks=",nrow(picks)
  )
}

if(nrow(selected_models)!=length(unique(horizons_cfg)))
  stop("Final result does not contain one selected model per horizon")

# ============================================================================
# 26. SAVE RDS FOR HTML / WORD / PDF REPORTING
# ============================================================================
msg("------------------------------------------------------------")
msg("SAVING TOP-PICKS RDS")
msg("------------------------------------------------------------")

result_object <- list(
  run_id=run_id,
  as_of=as_of,
  generated_at=Sys.time(),

  parameters=list(
    top_n=top_n_picks,
    min_agreement=min_agree,
    min_probability=min_prob,
    min_price=pick_min_price,
    min_average_daily_value=min_adv,
    min_observations=pick_min_obs,
    max_absolute_log_return=max_abs_lr,
    min_annual_volatility=min_vol_ann,
    max_annual_volatility=max_vol_ann,
    max_drawdown_1y=max_dd_1y,
    dpi=dpi_out
  ),

  score_weights=list(
    risk_adjusted_return=.22,
    probability=.13,
    model_agreement=.10,
    momentum=.10,
    low_drawdown=.10,
    model_quality=.15,
    forecast_consistency=.08,
    cross_horizon_agreement=.07,
    liquidity=.05
  ),

  horizons=horizons_cfg,
  selected_models=selected_models,
  picks=lapply(results,`[[`,"picks"),
  survivors=lapply(results,`[[`,"survivors"),
  n_pass=vapply(
    results,
    function(result) as.integer(result$n_pass),
    integer(1)
  ),
  funnel=selection_funnel,
  calibration=calibration,
  model_metrics=model_metrics,
  plots=plot_files,
  csv_files=basename(csv_files),
  csv_columns=csv_columns,
  model_columns=c(base_models,"ensemble")
)

rds_path <- file.path(
  out_dir,
  "top_picks_results.rds"
)

saveRDS(
  result_object,
  rds_path,
  compress=TRUE
)

if(!file.exists(rds_path))
  stop("Top-Picks RDS was not created: ",rds_path)

rds_size <- file.info(rds_path)$size

if(is.na(rds_size)||rds_size<=0)
  stop("Top-Picks RDS is empty: ",rds_path)

# Comprobamos que el RDS pueda volver a leerse.
rds_check <- readRDS(rds_path)

if(is.null(rds_check$run_id)||rds_check$run_id!=run_id)
  stop("Top-Picks RDS verification failed: run_id mismatch")

if(is.null(rds_check$picks)||length(rds_check$picks)!=length(results))
  stop("Top-Picks RDS verification failed: picks structure mismatch")

rm(rds_check)
gc(FALSE)

msg("RDS saved and verified: ",rds_path)
msg("RDS size: ",format(rds_size,big.mark=",")," bytes")

# ============================================================================
# 27. FINAL FILE VALIDATION
# ============================================================================
msg("------------------------------------------------------------")
msg("VALIDATING OUTPUT FILES")
msg("------------------------------------------------------------")

generated_png <- list.files(
  out_dir,
  pattern="^T[0-9]+_.*\\.png$",
  full.names=TRUE
)

if(length(generated_png)){
  invalid_png <- generated_png[
    is.na(file.info(generated_png)$size)|
    file.info(generated_png)$size<=0
  ]

  if(length(invalid_png))
    stop("Empty PNG files detected: ",paste(basename(invalid_png),collapse=", "))
}

all_output_files <- c(
  csv_files,
  generated_png,
  rds_path
)

missing_outputs <- all_output_files[
  !file.exists(all_output_files)
]

if(length(missing_outputs))
  stop("Expected output files are missing: ",
       paste(missing_outputs,collapse=", "))

msg("Output file validation completed")
msg("CSV files: ",length(csv_files))
msg("PNG files: ",length(generated_png))
msg("RDS files: 1")

if(length(generated_png)){
  msg("Generated PNG inventory:")
  for(file_path in sort(generated_png)){
    msg(
      "  PNG: ",basename(file_path),
      " | size=",format(file.info(file_path)$size,big.mark=",")," bytes"
    )
  }
}

# ============================================================================
# 28. FINAL SUMMARY
# ============================================================================
msg("============================================================")
msg("TOP PICKS ANALYSIS COMPLETED")
msg("============================================================")
msg("Run ID: ",run_id)
msg("As-of date: ",as_of)
msg("Output directory: ",out_dir)
msg("Charts generated during this run: ",length(plot_files))
msg("PNG files found: ",length(generated_png))
msg("CSV files generated: ",length(csv_files))
msg("RDS: ",rds_path)

for(result_name in names(results)){
  horizon_value <- as.integer(horizons_cfg[[result_name]])
  picks <- results[[result_name]]$picks
  selected_model <- selected_models[
    h==horizon_value,
    selected_model
  ]

  msg(
    result_name,
    " | H",horizon_value,
    " | model=",paste(selected_model,collapse=", "),
    " | survivors=",results[[result_name]]$n_pass,
    " | picks=",nrow(picks)
  )

  if(nrow(picks)){
    print(
      head(
        picks[, .(
          rank,
          symbol,
          exchange_code,
          selected_model,
          selected_return=round(selected_return,4),
          forecast_median=round(forecast_median,4),
          probability_up=round(probability_up,4),
          agreement=paste0(
            agreement_positive,
            "/",
            length(base_models)
          ),
          volatility=round(volatility_annual,4),
          max_drawdown=round(max_drawdown_1y,4),
          opportunity_score=round(opportunity_score,2),
          confidence_score=round(confidence_score,2)
        )],
        10L
      )
    )
  }
}

msg("============================================================")
msg("TOP PICKS FILE GENERATION FINISHED SUCCESSFULLY")
msg("============================================================")

analysis_completed <- TRUE

}, error=function(error){
  msg("FATAL TOP-PICKS ERROR: ",conditionMessage(error))
  stop(error)

}, finally={
  # Este cierre se ejecuta tanto en éxito como en error.
  if(exists("con",inherits=FALSE)&&
     !is.null(con)&&
     DBI::dbIsValid(con)){
    DBI::dbDisconnect(con)
    msg("PostgreSQL connection closed")
  }
})

# Esta comprobación solo se alcanza cuando no se ha propagado ningún error.
if(!isTRUE(analysis_completed))
  stop("Top-Picks analysis did not complete successfully")

msg("Top-Picks script completed with final status: OK")