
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
.audit_trace_file <- "pred_vs_actual_plots.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# PREDICTED VS REAL CHARTS
# ============================================================================
# Shared by:
#   portfolio_strategy_visualizations_10strategies.R
#   top_picks_analysis.R
#
# Reads:
#   yahoo_finance.predicted_models
#
# Provides:
#   load_pva()             -> instrument prices + backtest + forecast
#   pva_plot()             -> instrument-level chart
#   load_pva_market()      -> average predicted vs realised return
#   pva_market_plot()      -> market-wide chart
#   load_pva_scatter()     -> deterministic scatter sample
#   pva_scatter_plot()     -> predicted vs realised scatter
#
# IMPORTANT:
#   - Backtest predictions are plotted at their realised target date.
#   - Forecast paths contain interpolated steps between direct H5/H60 anchors.
#   - This file defines functions and does not open connections by itself.
# ============================================================================

suppressPackageStartupMessages({
  library(DBI)
  library(data.table)
  library(ggplot2)
  library(scales)
  library(bit64)
})

`%||%` <- function(a,b) if(is.null(a)) b else a

# ============================================================================
# VISUAL THEME
# ============================================================================
pva_theme <- function(){
  theme_minimal(base_size=11)+
    theme(
      plot.title=element_text(size=15,face="bold",color="#2C3E50"),
      plot.subtitle=element_text(size=10.5,color="#566573",margin=margin(b=8)),
      plot.background=element_rect(fill="white",color=NA),
      panel.grid.minor=element_blank(),
      legend.position="bottom",
      strip.text=element_text(face="bold")
    )
}

# ============================================================================
# SUPPORT FUNCTIONS
# ============================================================================
validate_pva_connection <- function(con){
  if(is.null(con)||!DBI::dbIsValid(con))
    stop("Predicted-vs-actual PostgreSQL connection is not valid")
  invisible(TRUE)
}

get_pva_run_id <- function(con){
  validate_pva_connection(con)
  runs <- as.data.table(DBI::dbGetQuery(con,"
    SELECT run_id,COUNT(*) AS rows
    FROM yahoo_finance.predicted_models
    GROUP BY run_id
    ORDER BY COUNT(*) DESC"))
  if(!nrow(runs)) stop("predicted_models is empty; run predict_from_stored_models.R first")
  if(nrow(runs)!=1L) stop("predicted_models contains multiple run IDs: ",paste(runs$run_id,collapse=", "))
  run_id <- as.character(runs$run_id[1])
  if(is.na(run_id)||!nzchar(run_id)) stop("predicted_models contains an invalid run_id")
  run_id
}

prepare_pva_ids <- function(ids){
  if(is.null(ids)||!length(ids)) return(character())
  values <- unique(trimws(as.character(ids)))
  values[nzchar(values)&grepl("^[0-9]+$",values)]
}

require_pva_columns <- function(data,required,label){
  missing <- setdiff(required,names(data))
  if(length(missing)) stop(label," is missing columns: ",paste(missing,collapse=", "))
  invisible(TRUE)
}

clean_pva_numeric <- function(data){
  if(is.null(data)||!nrow(data)) return(data)
  numeric_columns <- names(data)[vapply(data,is.numeric,logical(1))]
  for(column in numeric_columns){
    values <- as.numeric(data[[column]])
    values[!is.finite(values)] <- NA_real_
    set(data,j=column,value=values)
  }
  data
}

empty_pva_backtest <- function(){
  data.table(
    instrument_id=bit64::integer64(),symbol=character(),exchange_code=character(),
    date=as.Date(character()),predicted=numeric(),actual=numeric()
  )
}

empty_pva_forecast <- function(){
  data.table(
    instrument_id=bit64::integer64(),symbol=character(),exchange_code=character(),
    model_name=character(),step=integer(),as_of_date=as.Date(character()),
    date=as.Date(character()),predicted=numeric(),base=numeric()
  )
}

# ============================================================================
# LOAD INSTRUMENT-LEVEL BACKTEST + FORECAST
# ============================================================================
load_pva <- function(con,ids,h,model="ensemble"){
  validate_pva_connection(con)
  horizon <- suppressWarnings(as.integer(h))
  if(is.na(horizon)||!horizon %in% c(5L,60L)) stop("load_pva(): horizon must be 5 or 60")

  ids_text <- prepare_pva_ids(ids)
  if(!length(ids_text)){
    message(format(Sys.time(),"%H:%M:%S")," WARNING: load_pva() received no valid instrument IDs")
    return(list(bt=empty_pva_backtest(),fc=empty_pva_forecast()))
  }

  valid_models <- c("glm","ols","rf","xgb","nn","ensemble")
  model <- as.character(model)[1]
  if(is.na(model)||!model %in% valid_models) stop("load_pva(): unsupported model: ",model)

  run_id <- get_pva_run_id(con)
  id_sql <- paste(ids_text,collapse=",")
  message(format(Sys.time(),"%H:%M:%S")," Loading predicted-vs-real data | run=",run_id,
          " | instruments=",length(ids_text)," | horizon=H",horizon," | backtest_model=",model)

  backtest_query <- sprintf(
    "SELECT instrument_id,symbol,exchange_code,realized_date AS date,
            predicted_adj_close AS predicted,actual_adj_close AS actual
       FROM yahoo_finance.predicted_models
      WHERE run_id=$1 AND record_type='backtest' AND model_name=$2
        AND horizon_sessions=$3 AND instrument_id IN (%s)
      ORDER BY instrument_id,realized_date",id_sql)
  bt <- as.data.table(DBI::dbGetQuery(con,backtest_query,params=list(run_id,model,horizon)))

  forecast_query <- sprintf(
    "SELECT instrument_id,symbol,exchange_code,model_name,step_sessions AS step,
            as_of_date,realized_date AS date,predicted_adj_close AS predicted,
            base_adj_close AS base
       FROM yahoo_finance.predicted_models
      WHERE run_id=$1 AND record_type='forecast' AND horizon_sessions=$2
        AND instrument_id IN (%s)
      ORDER BY instrument_id,model_name,step_sessions",id_sql)
  fc <- as.data.table(DBI::dbGetQuery(con,forecast_query,params=list(run_id,horizon)))

  if(!nrow(bt)){
    message(format(Sys.time(),"%H:%M:%S")," WARNING: no PVA backtest rows found")
    bt <- empty_pva_backtest()
  }else{
    require_pva_columns(bt,c("instrument_id","symbol","exchange_code","date","predicted","actual"),"PVA backtest")
    bt[,`:=`(
      instrument_id=bit64::as.integer64(instrument_id),symbol=as.character(symbol),
      exchange_code=as.character(exchange_code),date=as.Date(date),
      predicted=as.numeric(predicted),actual=as.numeric(actual)
    )]
    bt <- clean_pva_numeric(bt)
    bt <- bt[!is.na(instrument_id)&!is.na(date)]
  }

  if(!nrow(fc)){
    message(format(Sys.time(),"%H:%M:%S")," WARNING: no PVA forecast rows found")
    fc <- empty_pva_forecast()
  }else{
    require_pva_columns(fc,c("instrument_id","symbol","exchange_code","model_name","step","as_of_date","date","predicted","base"),"PVA forecast")
    fc[,`:=`(
      instrument_id=bit64::as.integer64(instrument_id),symbol=as.character(symbol),
      exchange_code=as.character(exchange_code),model_name=as.character(model_name),
      step=as.integer(step),as_of_date=as.Date(as_of_date),date=as.Date(date),
      predicted=as.numeric(predicted),base=as.numeric(base)
    )]
    fc <- clean_pva_numeric(fc)
    fc <- fc[!is.na(instrument_id)&!is.na(as_of_date)&!is.na(date)&is.finite(step)&step>=1L&step<=horizon]
  }

  duplicated_bt <- bt[,.N,by=.(instrument_id,date)][N>1L]
  if(nrow(duplicated_bt)){print(head(duplicated_bt,20));stop("Duplicated PVA backtest instrument/date rows detected")}
  duplicated_fc <- fc[,.N,by=.(instrument_id,model_name,step)][N>1L]
  if(nrow(duplicated_fc)){print(head(duplicated_fc,20));stop("Duplicated PVA forecast instrument/model/step rows detected")}

  message(format(Sys.time(),"%H:%M:%S")," PVA loaded | backtest_rows=",format(nrow(bt),big.mark=","),
          " | forecast_rows=",format(nrow(fc),big.mark=","),
          " | backtest_instruments=",if(nrow(bt)) uniqueN(bt$instrument_id) else 0L,
          " | forecast_instruments=",if(nrow(fc)) uniqueN(fc$instrument_id) else 0L)
  list(bt=bt,fc=fc,run_id=run_id,horizon=horizon,backtest_model=model)
}

# ============================================================================
# INSTRUMENT-LEVEL PLOT
# ============================================================================
pva_plot <- function(d,h,labels=NULL,ncol=3,title=NULL,subtitle=NULL){
  if(is.null(d)||is.null(d$bt)||is.null(d$fc)) stop("pva_plot(): invalid PVA data object")
  horizon <- suppressWarnings(as.integer(h))
  if(is.na(horizon)||!horizon %in% c(5L,60L)) stop("pva_plot(): horizon must be 5 or 60")

  bt <- copy(d$bt); fc <- copy(d$fc)
  if(!nrow(bt)&&!nrow(fc)) stop("pva_plot(): backtest and forecast datasets are empty")
  if(is.na(ncol)||ncol<1L) ncol <- 3L

  # Robust label creation. External labels have priority. symbol/exchange_code
  # are only used when those columns are really present in the input table.
  add_label <- function(data){
    if(!nrow(data)){
      data[,label:=character()]
      return(data)
    }
    if(!"instrument_id" %in% names(data)) stop("pva_plot(): instrument_id is required to build labels")

    instrument_key <- as.character(data$instrument_id)
    fallback <- instrument_key

    if(all(c("symbol","exchange_code") %in% names(data))){
      symbol_value <- as.character(data$symbol)
      exchange_value <- as.character(data$exchange_code)
      invalid_symbol <- is.na(symbol_value)|!nzchar(symbol_value)
      symbol_value[invalid_symbol] <- instrument_key[invalid_symbol]
      exchange_value[is.na(exchange_value)|!nzchar(exchange_value)] <- "UNKNOWN"
      fallback <- paste0(symbol_value," (",exchange_value,")")
    }

    if(is.null(labels)){
      data[,label:=fallback]
    }else{
      external <- as.character(labels[instrument_key])
      missing_external <- is.na(external)|!nzchar(external)
      external[missing_external] <- fallback[missing_external]
      data[,label:=external]
    }
    data
  }

  bt <- add_label(bt); fc <- add_label(fc)
  supplied_levels <- if(is.null(labels)) character() else unname(as.character(labels))
  data_levels <- unique(c(as.character(bt$label),as.character(fc$label)))
  label_levels <- unique(c(supplied_levels,data_levels))
  label_levels <- label_levels[!is.na(label_levels)&nzchar(label_levels)]
  bt[,label:=factor(label,levels=label_levels)]
  fc[,label:=factor(label,levels=label_levels)]

  bt <- bt[!is.na(label)&!is.na(date)]
  fc <- fc[!is.na(label)&!is.na(date)&!is.na(as_of_date)]
  actual_data <- bt[is.finite(actual)]
  predicted_backtest <- bt[is.finite(predicted)]
  forecast_data <- fc[is.finite(predicted)&is.finite(base)]

  if(nrow(forecast_data)){
    # base_adj_close is expected to be constant per instrument/as-of. Select the
    # latest valid as-of date explicitly and take its first finite base value.
    last <- forecast_data[!is.na(as_of_date)&is.finite(base),{
      latest_as_of <- max(as_of_date)
      base_candidates <- base[as_of_date==latest_as_of&is.finite(base)]
      list(as_of=latest_as_of,base=if(length(base_candidates)) base_candidates[1] else NA_real_)
    },by=label]
    last <- last[!is.na(as_of)&is.finite(base)]
  }else{
    last <- data.table(label=factor(character(),levels=label_levels),as_of=as.Date(character()),base=numeric())
  }

  forecast_models <- if(nrow(forecast_data)) sort(unique(forecast_data$model_name)) else character()
  anchor_parts <- lapply(forecast_models,function(model_name){
    last[,.(label,date=as_of,predicted=base,model_name=model_name)]
  })
  anchors <- if(length(anchor_parts)) rbindlist(anchor_parts,use.names=TRUE,fill=TRUE) else
    data.table(label=factor(character(),levels=label_levels),date=as.Date(character()),predicted=numeric(),model_name=character())

  forecast_complete <- rbindlist(
    list(anchors,forecast_data[,.(label,date,predicted,model_name)]),
    use.names=TRUE,fill=TRUE
  )
  if(nrow(forecast_complete)) setorder(forecast_complete,label,model_name,date)
  forecast_individual <- forecast_complete[model_name!="ensemble"]
  forecast_ensemble <- forecast_complete[model_name=="ensemble"]

  forecast_label <- sprintf("Forecast: next %d sessions (ensemble)",horizon)
  prediction_label <- sprintf("Predicted %d sessions ahead (backtest)",horizon)
  plot <- ggplot()

  if(nrow(forecast_individual)) plot <- plot+geom_line(
    data=forecast_individual,aes(date,predicted,group=interaction(label,model_name)),
    color="#7DCEA0",linewidth=.35,alpha=.8,na.rm=TRUE)
  if(nrow(forecast_ensemble)) plot <- plot+geom_line(
    data=forecast_ensemble,aes(date,predicted,color=forecast_label,group=label),linewidth=.9,na.rm=TRUE)
  if(nrow(predicted_backtest)) plot <- plot+geom_line(
    data=predicted_backtest,aes(date,predicted,color=prediction_label,group=label),linewidth=.55,na.rm=TRUE)
  if(nrow(actual_data)) plot <- plot+geom_line(
    data=actual_data,aes(date,actual,color="Real price",group=label),linewidth=.7,na.rm=TRUE)
  if(nrow(last)) plot <- plot+geom_vline(
    data=last,aes(xintercept=as_of),linetype="dashed",color="grey50",linewidth=.3)

  color_values <- setNames(c("#2E86C1","#E67E22","#1E8449"),c("Real price",prediction_label,forecast_label))
  plot+
    facet_wrap(~label,scales="free_y",ncol=as.integer(ncol),drop=TRUE)+
    scale_color_manual(name=NULL,values=color_values,breaks=c("Real price",prediction_label,forecast_label),drop=TRUE)+
    labs(
      title=title %||% sprintf("Predicted vs real price: last year + next %d sessions (%d-session model)",horizon,horizon),
      subtitle=subtitle %||% "Predictions are positioned at their target date. Dashed line = latest observed session; thin green = individual models; thick green = ensemble.",
      x=NULL,y="Adjusted close"
    )+pva_theme()
}

# ============================================================================
# MARKET-WIDE PREDICTED VS ACTUAL
# ============================================================================
load_pva_market <- function(con,h){
  validate_pva_connection(con)
  horizon <- suppressWarnings(as.integer(h))
  if(is.na(horizon)||!horizon %in% c(5L,60L)) stop("load_pva_market(): horizon must be 5 or 60")
  run_id <- get_pva_run_id(con)
  market <- as.data.table(DBI::dbGetQuery(con,
    "SELECT model_name,as_of_date,AVG(predicted_return) AS predicted,
            AVG(actual_return) AS actual,COUNT(*) AS n
       FROM yahoo_finance.predicted_models
      WHERE run_id=$1 AND record_type='backtest' AND horizon_sessions=$2
        AND predicted_return IS NOT NULL AND actual_return IS NOT NULL
      GROUP BY model_name,as_of_date ORDER BY model_name,as_of_date",
    params=list(run_id,horizon)))

  if(!nrow(market)){
    message(format(Sys.time(),"%H:%M:%S")," WARNING: no market PVA rows for H",horizon)
    return(data.table(model_name=character(),as_of_date=as.Date(character()),predicted=numeric(),actual=numeric(),n=integer()))
  }
  market[,`:=`(
    model_name=as.character(model_name),as_of_date=as.Date(as_of_date),
    predicted=as.numeric(predicted),actual=as.numeric(actual),n=as.integer(n)
  )]
  market <- clean_pva_numeric(market)
  market <- market[!is.na(as_of_date)&is.finite(predicted)&is.finite(actual)&is.finite(n)&n>0]
  message(format(Sys.time(),"%H:%M:%S")," Market PVA loaded | H",horizon,
          " | rows=",format(nrow(market),big.mark=",")," | models=",uniqueN(market$model_name))
  market
}

pva_market_plot <- function(x_list){
  if(is.null(x_list)||!length(x_list)) stop("pva_market_plot(): input list is empty")
  parts <- lapply(names(x_list),function(horizon_name){
    data <- x_list[[horizon_name]]
    if(is.null(data)||!nrow(data)) return(NULL)
    data <- copy(data); data[,horizon:=paste0("Horizon: ",horizon_name," sessions")]; data
  })
  parts <- Filter(function(data) !is.null(data)&&nrow(data)>0L,parts)
  if(!length(parts)) stop("pva_market_plot(): no market data available")
  market <- rbindlist(parts,use.names=TRUE,fill=TRUE)
  require_pva_columns(market,c("model_name","as_of_date","predicted","actual","horizon"),"Market PVA data")
  models_to_show <- intersect(c("ensemble","xgb","ols"),unique(market$model_name))
  market <- market[model_name %in% models_to_show]
  if(!nrow(market)) stop("pva_market_plot(): none of ensemble/xgb/ols are available")
  actual_market <- unique(market[,.(horizon,as_of_date,actual)],by=c("horizon","as_of_date"))

  ggplot()+
    geom_line(data=actual_market,aes(as_of_date,actual,color="Real (average of the universe)",group=horizon),linewidth=.9,na.rm=TRUE)+
    geom_line(data=market,aes(as_of_date,predicted,color=model_name,group=interaction(horizon,model_name)),linewidth=.6,na.rm=TRUE)+
    geom_hline(yintercept=0,linetype="dashed",color="grey60")+
    facet_wrap(~horizon,ncol=1,scales="free_y")+
    scale_y_continuous(labels=percent_format(accuracy=.1))+
    scale_color_manual(name=NULL,values=c(
      "Real (average of the universe)"="#2E86C1",ensemble="#E67E22",xgb="#8E44AD",ols="#27AE60"),drop=TRUE)+
    labs(
      title="Market-wide fit: average predicted vs average realised return",
      subtitle="Every available instrument-session in the backtest window; return from prediction date to target date.",
      x="Prediction date",y="Average return over the horizon"
    )+pva_theme()
}

# ============================================================================
# PREDICTED VS ACTUAL SCATTER
# ============================================================================
load_pva_scatter <- function(con,h){
  validate_pva_connection(con)
  horizon <- suppressWarnings(as.integer(h))
  if(is.na(horizon)||!horizon %in% c(5L,60L)) stop("load_pva_scatter(): horizon must be 5 or 60")
  run_id <- get_pva_run_id(con)
  scatter <- as.data.table(DBI::dbGetQuery(con,
    "SELECT predicted_return AS predicted,actual_return AS actual
       FROM yahoo_finance.predicted_models
      WHERE run_id=$1 AND record_type='backtest' AND model_name='ensemble'
        AND horizon_sessions=$2 AND MOD(instrument_id,20)=0
        AND predicted_return IS NOT NULL AND actual_return IS NOT NULL",
    params=list(run_id,horizon)))

  if(!nrow(scatter)){
    message(format(Sys.time(),"%H:%M:%S")," WARNING: no scatter rows for H",horizon)
    return(data.table(predicted=numeric(),actual=numeric(),horizon=character()))
  }
  scatter[,`:=`(
    predicted=as.numeric(predicted),actual=as.numeric(actual),
    horizon=paste0("Horizon: ",horizon," sessions")
  )]
  scatter <- scatter[is.finite(predicted)&is.finite(actual)]
  message(format(Sys.time(),"%H:%M:%S")," Scatter PVA loaded | H",horizon,
          " | rows=",format(nrow(scatter),big.mark=","))
  scatter
}

pva_scatter_plot <- function(x){
  if(is.null(x)||!nrow(x)) stop("pva_scatter_plot(): input data is empty")
  scatter <- copy(x)
  require_pva_columns(scatter,c("predicted","actual","horizon"),"Scatter PVA data")
  scatter <- scatter[is.finite(predicted)&is.finite(actual)&!is.na(horizon)]
  if(!nrow(scatter)) stop("pva_scatter_plot(): no finite predicted/actual rows")

  limits <- scatter[,{
    valid_actual <- actual[is.finite(actual)]
    if(length(valid_actual)<2L) list(lo=NA_real_,hi=NA_real_) else {
      quantiles <- quantile(valid_actual,c(.01,.99),na.rm=TRUE,names=FALSE,type=7)
      list(lo=as.numeric(quantiles[1]),hi=as.numeric(quantiles[2]))
    }
  },by=horizon]
  scatter <- merge(scatter,limits,by="horizon",all.x=TRUE,sort=FALSE)
  scatter <- scatter[is.finite(lo)&is.finite(hi)&actual>=lo&actual<=hi]
  if(!nrow(scatter)) stop("pva_scatter_plot(): no rows remain after percentile filtering")

  stats <- scatter[,{
    valid <- is.finite(predicted)&is.finite(actual)
    predicted_valid <- predicted[valid]
    actual_valid <- actual[valid]
    correlation <- if(
      length(predicted_valid)>=3L&&
      length(unique(predicted_valid))>1L&&
      length(unique(actual_valid))>1L
    ) suppressWarnings(cor(predicted_valid,actual_valid)) else NA_real_
    directional <- if(length(predicted_valid)) mean((predicted_valid>0)==(actual_valid>0)) else NA_real_
    list(r=correlation,dir=directional,n=length(predicted_valid))
  },by=horizon]

  stats[,label:=paste0(
    "corr = ",ifelse(is.finite(r),sprintf("%.3f",r),"NA"),
    " | direction hit rate = ",ifelse(is.finite(dir),sprintf("%.1f%%",100*dir),"NA"),
    " | n = ",format(n,big.mark=","))]

  ggplot(scatter,aes(predicted,actual))+
    geom_bin2d(bins=70)+
    scale_fill_viridis_c(trans="log10",name="Observations")+
    geom_hline(yintercept=0,color="grey50")+
    geom_vline(xintercept=0,color="grey50")+
    geom_abline(slope=1,intercept=0,linetype="dashed",color="red")+
    geom_smooth(method="lm",formula=y~x,se=FALSE,color="white",linewidth=.8)+
    geom_text(
      data=stats,aes(x=-Inf,y=Inf,label=label),hjust=-.05,vjust=1.5,
      inherit.aes=FALSE,color="black",size=3.5
    )+
    facet_wrap(~horizon,scales="free")+
    scale_x_continuous(labels=percent_format(accuracy=1))+
    scale_y_continuous(labels=percent_format(accuracy=1))+
    labs(
      title="Predicted vs realised return, sampled instrument-sessions of the backtest window",
      subtitle="Red dashed = perfect fit; white = fitted line; deterministic 1-in-20 instrument sample; realised-return percentiles 1-99 shown.",
      x="Predicted return",y="Realised return"
    )+pva_theme()+theme(legend.position="right")
}
