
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
.audit_trace_file <- "predict_from_stored_models.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# PHASE 2: LOAD STORED MODELS AND GENERATE BACKTEST + FORECAST PREDICTIONS
# ============================================================================
# PURPOSE:
#   Carga los modelos creados por train_and_store_models.R y reconstruye
#   completamente yahoo_finance.predicted_models.
#
# MODEL BUNDLES:
#   backtest -> modelos entrenados antes del holdout. Se usan para predicciones
#               históricas out-of-sample comparables con precios reales.
#   forecast -> modelos entrenados con todos los targets conocidos. Se utilizan
#               para generar las predicciones futuras.
#
# FORECAST:
#   H5  -> predicción directa del modelo en sesión 5.
#   H60 -> predicción directa del modelo en sesión 60.
#   1..5  -> interpolación log-return entre 0 y H5.
#   6..60 -> interpolación log-return entre H5 y H60.
#   IMPORTANTE: los pasos intermedios NO son modelos independientes.
#
# DATABASE REPLACEMENT:
#   BEGIN -> TRUNCATE -> DROP índices secundarios -> COPY -> CREATE índices
#   -> COMMIT. Ante error se ejecuta ROLLBACK.
#
# ENVIRONMENT VARIABLES:
#   PIPELINE_CURRENCY=EUR
#   PIPELINE_MIN_OBS=750
#   PIPELINE_MIN_PRICE=1
#   PIPELINE_EXCLUDE_COMPLEX_PRODUCTS=true
#   PIPELINE_PREDICTION_CHUNK_SIZE=250
#   PIPELINE_DB_APPEND_BATCH_SIZE=250000
#   PIPELINE_MAINTENANCE_WORK_MEM=256MB
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + COMMON FUNCTIONS + DATABASE CONNECTION
# ============================================================================
# Utilizamos $HOME para que funcione con /home/fcqdevadmin, /home/ces, etc.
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
prediction_chunk_size <- as.integer(Sys.getenv("PIPELINE_PREDICTION_CHUNK_SIZE","250"))
append_batch_size <- as.integer(Sys.getenv("PIPELINE_DB_APPEND_BATCH_SIZE","250000"))
maintenance_work_mem <- Sys.getenv("PIPELINE_MAINTENANCE_WORK_MEM","256MB")
if(is.na(prediction_chunk_size)||prediction_chunk_size<1L) stop("PIPELINE_PREDICTION_CHUNK_SIZE must be >= 1")
if(is.na(append_batch_size)||append_batch_size<1000L) stop("PIPELINE_DB_APPEND_BATCH_SIZE must be >= 1000")
if(!grepl("^[0-9]+(kB|MB|GB)$",maintenance_work_mem)) stop("PIPELINE_MAINTENANCE_WORK_MEM must look like 256MB or 1GB")
msg("Prediction configuration validated")
msg("Prediction chunk size: ",prediction_chunk_size)
msg("Database COPY batch size: ",format(append_batch_size,big.mark=","))
msg("PostgreSQL maintenance_work_mem: ",maintenance_work_mem)

# ============================================================================
# EXPECTED predicted_models COLUMNS
# ============================================================================
# Solo se escriben explícitamente estas columnas. Los snapshots opcionales de
# PostgreSQL se mantienen NULL. prediction_id/generated_at los genera PostgreSQL.
prediction_columns <- c(
  "run_id","instrument_id","symbol","instrument_type","exchange_code","region_code",
  "currency_code","as_of_date","horizon_sessions","model_name","record_type",
  "training_samples","base_adj_close","predicted_log_return","predicted_return",
  "predicted_adj_close","realized_date","actual_return","actual_adj_close",
  "predicted_probability","step_sessions"
)

# ============================================================================
# SUPPORT FUNCTIONS
# ============================================================================

# Genera próximas sesiones de lunes a viernes. ATENCIÓN: todavía no modela
# festivos específicos de cada mercado, solamente elimina fines de semana.
next_sessions <- function(date,k){
  date <- as.Date(date); k <- as.integer(k)
  if(is.na(date)) stop("next_sessions(): invalid date")
  if(is.na(k)||k<1L) stop("next_sessions(): k must be >= 1")
  candidates <- date+seq_len(2L*k+20L)
  weekdays_only <- candidates[format(candidates,"%u") %in% as.character(1:5)]
  if(length(weekdays_only)<k) stop("Unable to generate ",k," future weekday sessions from ",date)
  head(weekdays_only,k)
}

# Sustituye Inf/-Inf por NA antes del COPY de PostgreSQL.
clean_numeric_columns <- function(dt){
  if(is.null(dt)||!nrow(dt)) return(dt)
  numeric_cols <- names(dt)[vapply(dt,is.numeric,logical(1))]
  for(column in numeric_cols){
    values <- dt[[column]]; values[!is.finite(values)] <- NA_real_
    set(dt,j=column,value=values)
  }
  dt
}

# Comprueba la existencia de las columnas necesarias y falla con diagnóstico.
require_columns <- function(dt,required,label){
  missing <- setdiff(required,names(dt))
  if(length(missing)) stop(label," is missing columns: ",paste(missing,collapse=", "))
  invisible(TRUE)
}

# Verifica predicted_models ANTES de realizar cualquier TRUNCATE.
validate_prediction_schema <- function(con){
  db_columns <- DBI::dbGetQuery(con,"
    SELECT column_name FROM information_schema.columns
    WHERE table_schema='yahoo_finance' AND table_name='predicted_models'
    ORDER BY ordinal_position")$column_name
  if(!length(db_columns)) stop("yahoo_finance.predicted_models does not exist")
  missing <- setdiff(prediction_columns,db_columns)
  if(length(missing)) stop("predicted_models is missing required columns: ",paste(missing,collapse=", "))
  msg("predicted_models schema validated | required columns=",length(prediction_columns))
  invisible(TRUE)
}

# COPY por lotes para evitar construir una única operación PostgreSQL gigantesca.
append_rows <- function(dt,label){
  if(is.null(dt)||!nrow(dt)){msg("  ",label," | no rows to append");return(0L)}
  dt <- clean_numeric_columns(dt)
  dt <- dt[,..prediction_columns]
  total <- nrow(dt); starts <- seq.int(1L,total,by=append_batch_size)
  for(batch_number in seq_along(starts)){
    first <- starts[batch_number]; last <- min(first+append_batch_size-1L,total)
    DBI::dbAppendTable(con,tbl("predicted_models"),dt[first:last],copy=TRUE)
    msg("    ",label," batch ",batch_number,"/",length(starts)," | rows ",format(first,big.mark=","),"-",format(last,big.mark=","))
  }
  total
}

# ============================================================================
# MAIN PREDICTION FUNCTION
# ============================================================================
run_prediction <- function(){
  set.seed(42); start_time <- Sys.time()

  # --------------------------------------------------------------------------
  # Validaciones iniciales. Todavía NO modificamos predicted_models.
  # --------------------------------------------------------------------------
  ensure_schema(con)
  validate_prediction_schema(con)
  msg("============================================================")
  msg("LOAD STORED MODELS AND GENERATE PREDICTIONS")
  msg("============================================================")
  msg("Prediction chunk size: ",prediction_chunk_size)
  msg("PostgreSQL COPY batch size: ",format(append_batch_size,big.mark=","))
  msg("Index maintenance memory: ",maintenance_work_mem)
  msg("Features expected by model: ",length(feature_cols))
  msg("Market quality mode: ",market_quality_mode)
  msg("Model names: ",paste(model_names,collapse=", "))
  msg("Horizons: ",paste(horizons,collapse=", "))

  # ==========================================================================
  # MODEL SET VALIDATION
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("VALIDATING STORED MODEL SET")
  msg("------------------------------------------------------------")
  model_set <- DBI::dbGetQuery(con,"
    SELECT model_set_id,MAX(created_at) AS created_at
    FROM yahoo_finance.trained_models
    GROUP BY model_set_id
    ORDER BY MAX(created_at) DESC
    LIMIT 1")
  if(!nrow(model_set)) stop("No stored models found. Run train_and_store_models.R first.")
  run_id <- as.character(model_set$model_set_id[1])
  msg("Operational model set: ",run_id)
  msg("Stored model timestamp: ",model_set$created_at[1])

  model_summary <- as.data.table(DBI::dbGetQuery(con,"
    SELECT purpose,horizon_sessions,model_name,training_samples,train_start,train_end
    FROM yahoo_finance.trained_models
    WHERE model_set_id=$1
    ORDER BY purpose,horizon_sessions,model_name",params=list(run_id)))

  # Cada purpose debe contener 1 preprocessing + modelo x horizonte.
  expected_models <- 2L*(1L+length(horizons)*length(base_models))
  if(nrow(model_summary)!=expected_models) stop("Incomplete operational model set. Expected ",expected_models," rows but found ",nrow(model_summary))
  expected_purposes <- c("backtest","forecast")
  if(!all(expected_purposes %in% model_summary$purpose)) stop("Stored model set does not contain both backtest and forecast bundles")

  # No basta con contar filas: comprobamos exactamente purpose/horizon/model.
  expected_model_layout <- rbindlist(lapply(expected_purposes,function(purpose){
    rbind(
      data.table(purpose=purpose,horizon_sessions=0L,model_name="preprocessing"),
      CJ(purpose=purpose,horizon_sessions=as.integer(horizons),model_name=as.character(base_models),unique=TRUE),
      use.names=TRUE
    )
  }),use.names=TRUE)
  actual_model_layout <- unique(model_summary[,.(purpose=as.character(purpose),horizon_sessions=as.integer(horizon_sessions),model_name=as.character(model_name))])
  duplicated_layout <- model_summary[,.N,by=.(purpose,horizon_sessions,model_name)][N>1L]
  if(nrow(duplicated_layout)){msg("Duplicated stored model rows detected:");print(duplicated_layout);stop("Stored model set contains duplicated purpose/horizon/model rows")}
  missing_layout <- fsetdiff(expected_model_layout,actual_model_layout)
  unexpected_layout <- fsetdiff(actual_model_layout,expected_model_layout)
  if(nrow(missing_layout)){msg("Missing stored model rows:");print(missing_layout);stop("Operational model set is missing required models")}
  if(nrow(unexpected_layout)){msg("Unexpected stored model rows:");print(unexpected_layout);stop("Operational model set contains unexpected models or horizons")}
  msg("Stored model composition validated | purposes=",paste(expected_purposes,collapse=", ")," | horizons=",paste(horizons,collapse=", ")," | models=",paste(base_models,collapse=", "))

  print(model_summary[,.(rows=.N,models=paste(model_name,collapse=", "),training_samples=max(training_samples,na.rm=TRUE),
                         train_start=min(train_start,na.rm=TRUE),train_end=max(train_end,na.rm=TRUE)),
                      by=.(purpose,horizon_sessions)])

  # ==========================================================================
  # LOAD MODEL BUNDLES
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("LOADING STORED MODEL BUNDLES")
  msg("------------------------------------------------------------")
  msg("Loading backtest model bundle...")
  bundle_bt <- load_bundle(con,run_id,"backtest")
  msg("✓ Backtest bundle loaded")
  msg("Loading forecast model bundle...")
  bundle_fc <- load_bundle(con,run_id,"forecast")
  msg("✓ Forecast bundle loaded")

  # El scoring debe utilizar exactamente las mismas features del entrenamiento.
  if(!identical(as.character(bundle_bt$prep$feature_cols),as.character(feature_cols))) stop("Backtest bundle feature architecture does not match pipeline_common.R")
  if(!identical(as.character(bundle_fc$prep$feature_cols),as.character(feature_cols))) stop("Forecast bundle feature architecture does not match pipeline_common.R")
  msg("Stored model feature architecture validated | features=",length(feature_cols))

  # ==========================================================================
  # MARKET DATES
  # ==========================================================================
  max_date <- as.Date(DBI::dbGetQuery(con,"SELECT MAX(price_date) AS d FROM yahoo_finance.price_bar_daily")$d)
  if(is.na(max_date)) stop("price_bar_daily does not contain a valid maximum date")
  bt_start <- max_date-backtest_days
  msg("------------------------------------------------------------")
  msg("PREDICTION WINDOWS")
  msg("------------------------------------------------------------")
  msg("Latest market date: ",max_date)
  msg("Backtest window: ",bt_start," -> ",max_date)
  msg("Backtest model training end: ",bundle_bt$prep$train_end)
  msg("Forecast model training end: ",bundle_fc$prep$train_end)

  # ==========================================================================
  # INVESTMENT UNIVERSE + METADATA
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("LOADING PREDICTION UNIVERSE")
  msg("------------------------------------------------------------")
  instruments <- load_universe(con)
  if(!nrow(instruments)) stop("Prediction universe is empty")

  # Conservamos el tipo real del activo. No etiquetamos todo artificialmente
  # como EQUITY porque el universo puede contener diferentes tipos.
  required_meta_cols <- c("instrument_id","symbol","instrument_type","exchange_code","region_code","currency_code")
  missing_meta_cols <- setdiff(required_meta_cols,names(instruments))
  if(length(missing_meta_cols)) stop("Prediction universe is missing metadata columns: ",paste(missing_meta_cols,collapse=", "))
  meta <- instruments[,.(instrument_id,symbol=as.character(symbol),instrument_type=as.character(instrument_type),
                         exchange_code=as.character(exchange_code),region_code=as.character(region_code),
                         currency_code=as.character(currency_code))]
  if(anyNA(meta$instrument_id)||anyNA(meta$symbol)||any(!nzchar(meta$symbol))) stop("Prediction universe contains missing instrument identifiers or symbols")
  setkey(meta,instrument_id)
  msg("Instrument metadata validated | rows=",format(nrow(meta),big.mark=",")," | types=",paste(sort(unique(meta$instrument_type)),collapse=", "))

  id_chunks <- split(instruments$instrument_id,ceiling(seq_len(nrow(instruments))/prediction_chunk_size))
  msg("Universe instruments: ",format(nrow(instruments),big.mark=","))
  msg("Prediction chunks: ",length(id_chunks))

  forward_cols <- paste0(rep(c("fwd_px_","fwd_date_"),each=length(horizons)),horizons)
  keep <- unique(c("instrument_id","price_date","adj_close",feature_cols,forward_cols))

  # ==========================================================================
  # WIDE -> LONG POSTGRESQL FORMAT
  # ==========================================================================
  long_rows <- function(wide,record_type,training_samples){
    if(is.null(wide)||!nrow(wide)) return(NULL)
    required <- c("instrument_id","symbol","instrument_type","exchange_code","region_code","currency_code",
                  "as_of_date","target_date","base","horizon","step")
    require_columns(wide,required,paste0(record_type," wide prediction table"))
    is_backtest <- identical(record_type,"backtest")

    output <- rbindlist(lapply(model_names,function(model){
      lr_col <- paste0("lr_",model); p_col <- paste0("p_",model)
      if(!lr_col %in% names(wide)) stop("Missing predicted log-return column: ",lr_col)
      predicted_lr <- as.numeric(wide[[lr_col]]); predicted_lr[!is.finite(predicted_lr)] <- NA_real_
      predicted_return <- suppressWarnings(expm1(predicted_lr)); predicted_return[!is.finite(predicted_return)] <- NA_real_

      # Las probabilidades solamente existen para modelos/horizontes que realmente
      # las producen. Las filas interpoladas permanecen correctamente como NA.
      probability <- if(model!="ols" && p_col %in% names(wide) && "has_p" %in% names(wide)){
        ifelse(wide$has_p,as.numeric(wide[[p_col]]),NA_real_)
      }else rep(NA_real_,nrow(wide))
      probability[!is.finite(probability)] <- NA_real_
      probability <- pmin(pmax(probability,0),1)

      data.table(
        run_id=run_id,
        instrument_id=bit64::as.integer64(wide$instrument_id),
        symbol=as.character(wide$symbol),
        instrument_type=as.character(wide$instrument_type),
        exchange_code=as.character(wide$exchange_code),
        region_code=as.character(wide$region_code),
        currency_code=as.character(wide$currency_code),
        as_of_date=as.Date(wide$as_of_date),
        horizon_sessions=as.integer(wide$horizon),
        model_name=model,
        record_type=record_type,
        training_samples=as.integer(training_samples),
        base_adj_close=as.numeric(wide$base),
        predicted_log_return=predicted_lr,
        predicted_return=predicted_return,
        predicted_adj_close=as.numeric(wide$base)*exp(predicted_lr),
        realized_date=as.Date(wide$target_date),
        actual_return=if(is_backtest) as.numeric(wide$actual_return) else NA_real_,
        actual_adj_close=if(is_backtest) as.numeric(wide$fwd_px) else NA_real_,
        predicted_probability=probability,
        step_sessions=as.integer(wide$step)
      )
    }),use.names=TRUE,fill=TRUE)
    clean_numeric_columns(output)
  }

  # ==========================================================================
  # BACKTEST PREDICTIONS
  # ==========================================================================
  backtest_chunk <- function(prices){
    if(!nrow(prices)) return(NULL)
    result <- rbindlist(lapply(horizons,function(horizon){
      price_col <- paste0("fwd_px_",horizon); date_col <- paste0("fwd_date_",horizon)
      selected <- prices[ok & price_date>=bt_start & price_date<=max_date &
                           is.finite(get(price_col)) & !is.na(get(date_col)) &
                           is.finite(adj_close) & adj_close>=min_price]
      if(!nrow(selected)) return(NULL)
      msg("  Backtest H",horizon," | scoring rows=",format(nrow(selected),big.mark=","))
      scores <- score_bundle(selected,horizon,bundle_bt)
      wide <- cbind(selected[,.(instrument_id,as_of_date=price_date,base=adj_close,
                                fwd_px=get(price_col),target_date=get(date_col))],scores)
      wide[,`:=`(horizon=as.integer(horizon),step=as.integer(horizon),has_p=TRUE,actual_return=fwd_px/base-1)]
      wide <- merge(wide,meta,by="instrument_id",all.x=TRUE,sort=FALSE)
      if(anyNA(wide$symbol)) stop("Missing metadata in backtest H",horizon," | rows=",sum(is.na(wide$symbol)))
      msg("  ✓ Backtest H",horizon," generated | rows=",format(nrow(wide),big.mark=","))
      wide
    }),use.names=TRUE,fill=TRUE)
    if(!nrow(result)) NULL else result
  }

  # ==========================================================================
  # FUTURE FORECAST
  # ==========================================================================
  forecast_chunk <- function(prices){
    if(!nrow(prices)) return(NULL)

    # Elegimos la observación válida más reciente disponible por instrumento.
    latest <- prices[ok & price_date>=max_date-10L][order(price_date),.SD[.N],by=instrument_id]
    if(!nrow(latest)) return(NULL)
    msg("  Forecast latest observations: ",format(nrow(latest),big.mark=","))
    msg("  Scoring direct H5 and H60 anchors...")

    # Anclas realmente modelizadas.
    score_h5 <- score_bundle(latest,5L,bundle_fc)
    score_h60 <- score_bundle(latest,60L,bundle_fc)
    msg("  ✓ Direct model anchors calculated")

    unique_dates <- sort(unique(latest$price_date))

    # Calendario futuro reutilizado para instrumentos con la misma fecha base.
    sessions <- t(vapply(unique_dates,function(date) as.numeric(next_sessions(date,forecast_steps)),numeric(forecast_steps)))
    date_index <- match(latest$price_date,unique_dates)
    instrument_count <- nrow(latest)
    lr_cols <- paste0("lr_",model_names)
    probability_cols <- paste0("p_",setdiff(model_names,"ols"))

    # Creamos los caminos H5/H60. Los pasos intermedios son interpolaciones
    # en espacio log-return, no predicciones independientes.
    path_results <- lapply(horizons,function(horizon){
      steps <- seq_len(horizon)
      msg("  Building forecast path H",horizon," | steps=",horizon," | instruments=",format(instrument_count,big.mark=","))

      log_return_matrices <- lapply(lr_cols,function(column){
        if(!column %in% names(score_h5)||!column %in% names(score_h60)) stop("Missing forecast score column: ",column)
        anchor_h5 <- as.numeric(score_h5[[column]])
        anchor_h60 <- as.numeric(score_h60[[column]])
        if(horizon==5L){
          # Sesiones 1..5: interpolación 0 -> ancla H5.
          outer(anchor_h5,steps/5)
        }else if(horizon==60L){
          # Sesiones 1..5: 0 -> H5. Sesiones 6..60: H5 -> H60.
          outer(anchor_h5,pmin(steps,5)/5)+outer(anchor_h60-anchor_h5,pmax(steps-5,0)/55)
        }else stop("Unsupported forecast horizon: H",horizon)
      })
      names(log_return_matrices) <- lr_cols

      # El orden coincide con as.vector(matrix): todos los instrumentos para
      # step 1, todos para step 2, etc.
      wide <- data.table(
        instrument_id=rep(latest$instrument_id,times=horizon),
        step=rep(steps,each=instrument_count),
        as_of_date=rep(latest$price_date,times=horizon),
        base=rep(latest$adj_close,times=horizon)
      )
      session_rows <- cbind(rep(date_index,times=horizon),wide$step)
      wide[,target_date:=as.Date(sessions[session_rows],origin="1970-01-01")]

      for(column in lr_cols){
        values <- as.vector(log_return_matrices[[column]])
        values[!is.finite(values)] <- NA_real_
        set(wide,j=column,value=values)
      }

      # Probabilidades solo en la predicción directa de cada horizonte.
      direct_scores <- if(horizon==5L) score_h5 else score_h60
      for(column in probability_cols){
        probability_values <- rep(NA_real_,nrow(wide))
        if(column %in% names(direct_scores)){
          direct_probability <- as.numeric(direct_scores[[column]])
          direct_rows <- wide$step==horizon
          probability_values[direct_rows] <- direct_probability
        }
        set(wide,j=column,value=probability_values)
      }

      wide[,`:=`(horizon=as.integer(horizon),has_p=step==horizon)]
      wide <- merge(wide,meta,by="instrument_id",all.x=TRUE,sort=FALSE)
      if(anyNA(wide$symbol)) stop("Missing metadata in forecast H",horizon," | rows=",sum(is.na(wide$symbol)))
      msg("  ✓ Forecast path H",horizon," generated | rows=",format(nrow(wide),big.mark=","))
      wide
    })

    result <- rbindlist(path_results,use.names=TRUE,fill=TRUE)
    if(!nrow(result)) NULL else result
  }

  # ==========================================================================
  # BEGIN ATOMIC REPLACEMENT
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("POSTGRESQL REPLACEMENT TRANSACTION")
  msg("------------------------------------------------------------")
  msg("✓ All model/universe/schema validations completed BEFORE TRUNCATE")
  msg("predicted_models will remain transaction-locked until COMMIT")
  total_backtest <- 0; total_forecast <- 0
  DBI::dbBegin(con)

  tryCatch({
    # Reemplazamos la generación anterior. Todo permanece dentro de la misma
    # transacción, por lo que cualquier fallo posterior provoca ROLLBACK.
    msg("TRUNCATE yahoo_finance.predicted_models")
    DBI::dbExecute(con,"TRUNCATE TABLE yahoo_finance.predicted_models RESTART IDENTITY")

    # Eliminamos únicamente índices secundarios gestionados por este programa.
    # Nunca se elimina predicted_models_pkey.
    msg("Dropping managed secondary indexes before COPY")
    secondary_indexes <- c(
      "predicted_models_lookup",
      "predicted_models_instrument_date_idx",
      "predicted_models_symbol_date_idx",
      "predicted_models_run_id_idx"
    )
    for(index_name in secondary_indexes){
      DBI::dbExecute(con,paste0("DROP INDEX IF EXISTS yahoo_finance.",index_name))
      msg("  index dropped/absent: ",index_name)
    }

    # ========================================================================
    # PREDICT CHUNK BY CHUNK
    # ========================================================================
    for(i in seq_along(id_chunks)){
      chunk_start <- Sys.time()
      msg("------------------------------------------------------------")
      msg("PREDICTION CHUNK ",i,"/",length(id_chunks))
      msg("------------------------------------------------------------")

      # ~400 días previos dan margen suficiente para construir las features
      # rolling necesarias antes del inicio del backtest.
      prices <- load_prices(con,id_chunks[[i]],bt_start-400L)
      if(!nrow(prices)){msg("  No rows loaded | chunk skipped");next}
      require_columns(prices,keep,paste0("price chunk ",i))

      # Una fila solo puede puntuarse si todas las features están disponibles y
      # existe un precio base finito que supera el filtro mínimo configurado.
      base_scoring_ok <- complete.cases(prices[,..feature_cols]) &
                         is.finite(prices$adj_close) & prices$adj_close>=min_price
      if(market_quality_mode!="legacy") summarize_market_quality(prices,paste0("prediction chunk ",i))
      set(prices,j="ok",value=base_scoring_ok & quality_gate(prices))
      msg("  Loaded price rows : ",format(nrow(prices),big.mark=","))
      msg("  Base scoring rows : ",format(sum(base_scoring_ok),big.mark=","))
      msg("  Valid scoring rows: ",format(sum(prices$ok),big.mark=","))
      if(market_quality_mode=="clean_v1") msg("  CLEAN V1 removed : ",format(sum(base_scoring_ok & !quality_gate(prices)),big.mark=","))

      # Generación ancha, conversión al esquema largo y posterior COPY.
      backtest_wide <- backtest_chunk(prices)
      forecast_wide <- forecast_chunk(prices)
      backtest_long <- long_rows(backtest_wide,"backtest",bundle_bt$prep$n_train)
      forecast_long <- long_rows(forecast_wide,"forecast",bundle_fc$prep$n_train)

      msg("  Backtest rows prepared: ",if(is.null(backtest_long)) 0 else format(nrow(backtest_long),big.mark=","))
      msg("  Forecast rows prepared: ",if(is.null(forecast_long)) 0 else format(nrow(forecast_long),big.mark=","))

      # Validación dura ANTES del COPY: log-return, return y precios deben ser
      # finitos; además los precios base/predichos deben ser > 0.
      for(candidate in list(backtest_long,forecast_long)){
        if(is.null(candidate)||!nrow(candidate)) next
        invalid_prediction <- !is.finite(candidate$base_adj_close) |
                              candidate$base_adj_close<=0 |
                              !is.finite(candidate$predicted_log_return) |
                              !is.finite(candidate$predicted_return) |
                              !is.finite(candidate$predicted_adj_close) |
                              candidate$predicted_adj_close<=0
        if(any(invalid_prediction)){
          msg("Invalid prediction sample for chunk ",i,":")
          print(head(candidate[invalid_prediction,.(
            instrument_id,symbol,record_type,model_name,horizon_sessions,
            step_sessions,base_adj_close,predicted_log_return,
            predicted_return,predicted_adj_close
          )],10))
          stop("Chunk ",i," contains ",sum(invalid_prediction)," invalid mandatory predictions")
        }
      }
      msg("  ✓ Mandatory prediction validation passed")

      written_backtest <- append_rows(backtest_long,paste0("chunk ",i," backtest"))
      written_forecast <- append_rows(forecast_long,paste0("chunk ",i," forecast"))
      total_backtest <- total_backtest+written_backtest
      total_forecast <- total_forecast+written_forecast
      elapsed <- as.numeric(difftime(Sys.time(),chunk_start,units="secs"))

      msg("  ✓ Chunk completed in ",round(elapsed,1)," seconds")
      msg("  Chunk backtest rows   : ",format(written_backtest,big.mark=","))
      msg("  Chunk forecast rows   : ",format(written_forecast,big.mark=","))
      msg("  Accumulated backtest  : ",format(total_backtest,big.mark=","))
      msg("  Accumulated forecast  : ",format(total_forecast,big.mark=","))
      msg("  Accumulated TOTAL     : ",format(total_backtest+total_forecast,big.mark=","))

      rm(prices,backtest_wide,forecast_wide,backtest_long,forecast_long)
      gc(FALSE)
    }

    # Nunca hacemos COMMIT de una generación sin alguno de los dos bloques.
    if(total_backtest<=0) stop("No backtest prediction rows were generated")
    if(total_forecast<=0) stop("No forecast prediction rows were generated")
    msg("✓ Prediction generation completed | backtest=",format(total_backtest,big.mark=","),
        " | forecast=",format(total_forecast,big.mark=","),
        " | total=",format(total_backtest+total_forecast,big.mark=","))

    # ========================================================================
    # INDEX REBUILD
    # ========================================================================
    msg("------------------------------------------------------------")
    msg("BUILDING PREDICTED_MODELS INDEXES")
    msg("------------------------------------------------------------")
    DBI::dbExecute(con,paste0("SET LOCAL maintenance_work_mem = '",maintenance_work_mem,"'"))
    index_start <- Sys.time()

    msg("Creating predicted_models_lookup...")
    DBI::dbExecute(con,"
      CREATE INDEX predicted_models_lookup
      ON yahoo_finance.predicted_models(record_type,model_name,horizon_sessions,as_of_date)")

    msg("Creating predicted_models_instrument_date_idx...")
    DBI::dbExecute(con,"
      CREATE INDEX predicted_models_instrument_date_idx
      ON yahoo_finance.predicted_models(instrument_id,record_type,as_of_date DESC)")

    msg("Creating predicted_models_symbol_date_idx...")
    DBI::dbExecute(con,"
      CREATE INDEX predicted_models_symbol_date_idx
      ON yahoo_finance.predicted_models(symbol,record_type,as_of_date DESC)")

    msg("Creating predicted_models_run_id_idx...")
    DBI::dbExecute(con,"
      CREATE INDEX predicted_models_run_id_idx
      ON yahoo_finance.predicted_models(run_id)")

    index_minutes <- as.numeric(difftime(Sys.time(),index_start,units="mins"))
    msg("✓ All indexes built in ",round(index_minutes,2)," minutes")

    # Solo llegamos aquí si TRUNCATE + predicción + COPY + índices han funcionado.
    DBI::dbCommit(con)
    msg("✓ Prediction transaction committed successfully")

  },error=function(error){
    try(DBI::dbRollback(con),silent=TRUE)
    msg("✗ Prediction transaction rolled back")
    stop("Prediction load failed and transaction was rolled back: ",conditionMessage(error),call.=FALSE)
  })

  # ==========================================================================
  # ANALYZE
  # ==========================================================================
  msg("------------------------------------------------------------")
  msg("POSTGRESQL ANALYZE")
  msg("------------------------------------------------------------")
  msg("Running ANALYZE on yahoo_finance.predicted_models...")
  analyze_start <- Sys.time()
  DBI::dbExecute(con,"ANALYZE yahoo_finance.predicted_models")
  analyze_minutes <- as.numeric(difftime(Sys.time(),analyze_start,units="mins"))
  msg("✓ ANALYZE completed in ",round(analyze_minutes,2)," minutes")

  # ==========================================================================
  # FINAL VALIDATION
  # ==========================================================================
  msg("============================================================")
  msg("PREDICTION TABLE SUMMARY")
  msg("============================================================")
  summary <- DBI::dbGetQuery(con,"
    SELECT record_type,horizon_sessions,COUNT(*) AS rows,
           COUNT(DISTINCT instrument_id) AS instruments,
           COUNT(DISTINCT model_name) AS models,
           MIN(as_of_date) AS from_date,MAX(as_of_date) AS to_date,
           MIN(realized_date) AS first_target,MAX(realized_date) AS last_target,
           MIN(step_sessions) AS first_step,MAX(step_sessions) AS last_step
    FROM yahoo_finance.predicted_models
    WHERE run_id=$1
    GROUP BY record_type,horizon_sessions
    ORDER BY record_type,horizon_sessions",params=list(run_id))
  print(summary)

  msg("------------------------------------------------------------")
  msg("PREDICTION INTEGRITY CHECK")
  msg("------------------------------------------------------------")
  validation <- DBI::dbGetQuery(con,"
    SELECT COUNT(*) AS total_rows,
           COUNT(*) FILTER(WHERE record_type='backtest') AS backtest_rows,
           COUNT(*) FILTER(WHERE record_type='forecast') AS forecast_rows,
           COUNT(*) FILTER(WHERE predicted_log_return IS NULL OR predicted_return IS NULL OR predicted_adj_close IS NULL) AS null_predictions,
           COUNT(*) FILTER(WHERE record_type='backtest' AND (actual_return IS NULL OR actual_adj_close IS NULL OR realized_date IS NULL)) AS invalid_backtest_actuals,
           COUNT(*) FILTER(WHERE record_type='forecast' AND (actual_return IS NOT NULL OR actual_adj_close IS NOT NULL)) AS invalid_forecast_actuals,
           COUNT(DISTINCT instrument_id) AS instruments,
           COUNT(DISTINCT model_name) AS models,
           COUNT(DISTINCT run_id) AS run_ids
    FROM yahoo_finance.predicted_models
    WHERE run_id=$1",params=list(run_id))
  print(validation)

  # Probabilidades: deben aparecer únicamente donde existe una predicción
  # directa del horizonte correspondiente.
  msg("------------------------------------------------------------")
  msg("DIRECT FORECAST ANCHORS")
  msg("------------------------------------------------------------")
  direct_summary <- DBI::dbGetQuery(con,"
    SELECT horizon_sessions,model_name,
           COUNT(*) FILTER(WHERE step_sessions=horizon_sessions) AS direct_rows,
           COUNT(*) FILTER(WHERE step_sessions=horizon_sessions AND predicted_probability IS NOT NULL) AS probability_rows
    FROM yahoo_finance.predicted_models
    WHERE run_id=$1 AND record_type='forecast'
    GROUP BY horizon_sessions,model_name
    ORDER BY horizon_sessions,model_name",params=list(run_id))
  print(direct_summary)

  # --------------------------------------------------------------------------
  # HARD INTEGRITY CHECKS
  # --------------------------------------------------------------------------
  if(validation$total_rows[1]<=0) stop("predicted_models is empty after load")
  if(validation$run_ids[1]!=1L) stop("Unexpected number of run IDs in predicted_models")
  if(validation$null_predictions[1]>0) stop("Mandatory NULL predictions detected: ",validation$null_predictions[1])
  if(validation$invalid_backtest_actuals[1]>0) stop("Invalid backtest actual values detected: ",validation$invalid_backtest_actuals[1])
  if(validation$invalid_forecast_actuals[1]>0) stop("Forecast rows unexpectedly contain actual values: ",validation$invalid_forecast_actuals[1])

  # Confirmaciones adicionales de la carga completa.
  if(validation$backtest_rows[1]<=0) stop("Final validation found zero backtest rows")
  if(validation$forecast_rows[1]<=0) stop("Final validation found zero forecast rows")
  msg("✓ Final integrity checks passed")
  msg("✓ Backtest actuals validated")
  msg("✓ Forecast actual fields validated")
  msg("✓ Single run_id validated")
  msg("✓ Mandatory prediction columns contain valid values")

  total_minutes <- as.numeric(difftime(Sys.time(),start_time,units="mins"))

  # ==========================================================================
  # COMPLETION
  # ==========================================================================
  msg("============================================================")
  msg("PREDICTION PIPELINE COMPLETED")
  msg("============================================================")
  msg("Run ID: ",run_id)
  msg("Universe instruments: ",format(nrow(instruments),big.mark=","))
  msg("Backtest rows written: ",format(total_backtest,big.mark=","))
  msg("Forecast rows written: ",format(total_forecast,big.mark=","))
  msg("Total rows written: ",format(total_backtest+total_forecast,big.mark=","))
  msg("Total execution time: ",round(total_minutes,2)," minutes")
  invisible(run_id)
}

# ============================================================================
# EXECUTION AND SAFE DISCONNECTION
# ============================================================================
# Cualquier error llega al orquestador. finally garantiza el cierre de la
# conexión incluso si falla una predicción, un COPY, un índice o la validación.
tryCatch(
  run_prediction(),
  error=function(error){
    msg("FATAL PREDICTION ERROR: ",conditionMessage(error))
    stop(error)
  },
  finally={
    if(DBI::dbIsValid(con)){
      DBI::dbDisconnect(con)
      msg("Database connection closed")
    }
  }
)
