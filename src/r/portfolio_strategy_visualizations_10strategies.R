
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
.audit_trace_file <- "portfolio_strategy_visualizations_10strategies.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# PORTFOLIO + MODEL VISUALIZATIONS: 10 STRATEGIES
# ============================================================================
# READS:
#   yahoo_finance.portfolio_simulations
#   yahoo_finance.model_evaluation_metrics
#   yahoo_finance.predicted_models
#
# OUTPUT:
#   salidas/yfinance/r/graficos/
#
# GENERATES:
#   - Portfolio cumulative performance.
#   - Risk/return, Sharpe, Sortino and drawdown.
#   - Holdings, concentration and exchange allocation.
#   - Hit rate, turnover, invested weight and cash.
#   - Model accuracy, MCC, AUC, Brier, Spearman and error metrics.
#   - Predicted versus actual charts through pred_vs_actual_plots.R.
#
# ENVIRONMENT VARIABLES:
#   PORTFOLIO_PLOT_DPI=300
#   PORTFOLIO_MAIN_HORIZON=5
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + PACKAGES + DATABASE CONNECTION
# ============================================================================
# Localizamos el proyecto mediante $HOME para que funcione con cualquier usuario.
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

# Validamos los paquetes antes de abrir PostgreSQL.
required_packages <- c("ggplot2","tidyr","scales","viridis","jsonlite")
missing_packages <- required_packages[!vapply(required_packages,requireNamespace,quietly=TRUE,FUN.VALUE=logical(1))]
if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "))
suppressPackageStartupMessages({
  library(ggplot2)
  library(tidyr)
  library(scales)
  library(viridis)
  library(jsonlite)
})

# Conservamos la estructura actual del repositorio.
output_dir <- file.path(base_dir,"salidas","yfinance","r","graficos")
dir.create(output_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(output_dir)) stop("Unable to create visualization directory: ",output_dir)

msg("Common functions and visualization packages loaded successfully")
msg("Visualization output directory: ",output_dir)
msg("Opening PostgreSQL connection...")
con <- db_connect()
if(!DBI::dbIsValid(con)) stop("PostgreSQL connection is not valid")
msg("PostgreSQL connection established successfully")

# ============================================================================
# CONFIGURATION
# ============================================================================
plot_dpi <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_PLOT_DPI","300")))
main_horizon_requested <- suppressWarnings(as.integer(Sys.getenv("PORTFOLIO_MAIN_HORIZON","5")))
if(is.na(plot_dpi)||plot_dpi<72L) stop("PORTFOLIO_PLOT_DPI must be >= 72")
if(is.na(main_horizon_requested)||main_horizon_requested<1L) stop("PORTFOLIO_MAIN_HORIZON must be >= 1")
msg("Visualization configuration validated")
msg("Plot DPI: ",plot_dpi)
msg("Requested main horizon: H",main_horizon_requested)

# ============================================================================
# VISUAL STYLE AND HELPERS
# ============================================================================
theme_portfolio <- function(){
  theme_minimal(base_size=11)+
    theme(
      plot.title=element_text(size=17,face="bold",hjust=.5,color="#2C3E50"),
      plot.subtitle=element_text(size=11.5,hjust=.5,color="#34495E",margin=margin(b=10)),
      plot.caption=element_text(size=8.5,color="#566573"),
      plot.background=element_rect(fill="white",color=NA),
      panel.background=element_rect(fill="#F8F9FA",color=NA),
      panel.grid.minor=element_blank(),
      axis.title=element_text(size=11,face="bold"),
      axis.text=element_text(size=9),
      legend.position="bottom",
      legend.title=element_text(face="bold"),
      strip.text=element_text(size=10.5,face="bold",color="white"),
      strip.background=element_rect(fill="#3498DB",color=NA)
    )
}

# Guarda el gráfico y valida que el PNG se haya creado realmente.
save_plot <- function(plot,filename,width=14,height=9){
  path <- file.path(output_dir,filename)
  ggsave(filename=path,plot=plot,width=width,height=height,dpi=plot_dpi,bg="white")
  if(!file.exists(path)) stop("Plot file was not created: ",path)
  msg("Saved: ",path," | size=",format(file.info(path)$size,big.mark=",")," bytes")
  invisible(path)
}

safe_sd <- function(x){
  x <- as.numeric(x);x <- x[is.finite(x)]
  if(length(x)<2L) return(NA_real_)
  sd(x)
}

safe_sharpe <- function(returns,horizon){
  returns <- as.numeric(returns);returns <- returns[is.finite(returns)]
  standard_deviation <- safe_sd(returns)
  if(!length(returns)||!is.finite(standard_deviation)||standard_deviation<=0||!is.finite(horizon)||horizon<=0) return(NA_real_)
  mean(returns)/standard_deviation*sqrt(252/horizon)
}

safe_sortino <- function(returns,horizon){
  returns <- as.numeric(returns);returns <- returns[is.finite(returns)]
  downside <- returns[returns<0]
  downside_deviation <- safe_sd(downside)
  if(!length(returns)||!is.finite(downside_deviation)||downside_deviation<=0||!is.finite(horizon)||horizon<=0) return(NA_real_)
  mean(returns)/downside_deviation*sqrt(252/horizon)
}

format_metric <- function(value,accuracy=.001){
  ifelse(is.finite(value),round(value,abs(log10(accuracy))),NA_real_)
}

# Convierte el JSON de las posiciones en una única data.table.
parse_positions <- function(simulation_rows){
  if(is.null(simulation_rows)||!nrow(simulation_rows)) return(data.table())
  parsed <- lapply(seq_len(nrow(simulation_rows)),function(index){
    json_text <- simulation_rows$positions[index]
    if(is.na(json_text)||!nzchar(json_text)) return(NULL)
    positions <- tryCatch(
      as.data.table(jsonlite::fromJSON(json_text)),
      error=function(error){
        msg("WARNING: invalid positions JSON | portfolio=",simulation_rows$portfolio_name[index]," | ",conditionMessage(error))
        NULL
      }
    )
    if(is.null(positions)||!nrow(positions)) return(NULL)
    positions[,`:=`(
      portfolio_name=simulation_rows$portfolio_name[index],
      strategy_name=simulation_rows$strategy_name[index],
      horizon_sessions=as.integer(simulation_rows$horizon_sessions[index]),
      rebalance_date=as.Date(simulation_rows$rebalance_date[index])
    )]
    positions
  })
  rbindlist(parsed,use.names=TRUE,fill=TRUE)
}

# ============================================================================
# LOAD LATEST COMPLETE RUN
# ============================================================================
msg("============================================================")
msg("PORTFOLIO AND MODEL VISUALIZATIONS")
msg("============================================================")

latest_run <- DBI::dbGetQuery(con,"
  SELECT run_id
  FROM yahoo_finance.portfolio_simulations
  GROUP BY run_id
  ORDER BY run_id DESC
  LIMIT 1")
if(!nrow(latest_run)) stop("No portfolio simulations found. Run build_portfolio_simulations.R first.")

run_id <- as.character(latest_run$run_id[1])
msg("Latest portfolio run: ",run_id)

simulations <- as.data.table(DBI::dbGetQuery(con,"
  SELECT *
  FROM yahoo_finance.portfolio_simulations
  WHERE run_id=$1
  ORDER BY horizon_sessions,portfolio_name,rebalance_date",
  params=list(run_id)))
if(!nrow(simulations)) stop("No simulation rows found for run ",run_id)

# Validamos la estructura antes de calcular o dibujar cualquier métrica.
required_simulation_columns <- c(
  "run_id","portfolio_name","strategy_name","risk_profile","horizon_sessions",
  "rebalance_date","realized_date","net_return","cumulative_return","drawdown",
  "invested_weight","cash_weight","positions_count","turnover",
  "transaction_cost_bps","positions"
)
missing_simulation_columns <- setdiff(required_simulation_columns,names(simulations))
if(length(missing_simulation_columns)) stop("portfolio_simulations is missing columns: ",paste(missing_simulation_columns,collapse=", "))

simulations[,`:=`(
  run_id=as.character(run_id),
  portfolio_name=as.character(portfolio_name),
  strategy_name=as.character(strategy_name),
  risk_profile=as.character(risk_profile),
  horizon_sessions=as.integer(horizon_sessions),
  rebalance_date=as.Date(rebalance_date),
  realized_date=as.Date(realized_date),
  positions_count=as.integer(positions_count)
)]

numeric_columns <- c(
  "starting_value","ending_value","gross_return","net_return",
  "cumulative_return","drawdown","invested_weight","cash_weight",
  "turnover","transaction_cost_bps"
)
for(column in intersect(numeric_columns,names(simulations))) set(simulations,j=column,value=as.numeric(simulations[[column]]))

if(anyNA(simulations$portfolio_name)||any(!nzchar(simulations$portfolio_name))) stop("Simulation rows contain missing portfolio names")
if(anyNA(simulations$strategy_name)||any(!nzchar(simulations$strategy_name))) stop("Simulation rows contain missing strategy names")
if(anyNA(simulations$horizon_sessions)||any(simulations$horizon_sessions<=0)) stop("Simulation rows contain invalid horizons")
if(anyNA(simulations$rebalance_date)) stop("Simulation rows contain invalid rebalance dates")

duplicate_simulation_rows <- simulations[,.N,by=.(portfolio_name,rebalance_date,horizon_sessions)][N>1L]
if(nrow(duplicate_simulation_rows)){
  print(head(duplicate_simulation_rows,20))
  stop("Duplicated portfolio/date/horizon simulation rows detected")
}

horizons_available <- sort(unique(simulations$horizon_sessions))
if(!length(horizons_available)) stop("No simulation horizons are available")
main_horizon <- if(main_horizon_requested %in% horizons_available) main_horizon_requested else horizons_available[1]
if(main_horizon!=main_horizon_requested) msg("WARNING: requested horizon unavailable; using H",main_horizon)
main_simulations <- simulations[horizon_sessions==main_horizon]
if(!nrow(main_simulations)) stop("No simulations found for main horizon H",main_horizon)

strategy_count <- uniqueN(simulations$strategy_name)
portfolio_count <- uniqueN(simulations$portfolio_name)
msg("Simulation rows: ",format(nrow(simulations),big.mark=","))
msg("Portfolios: ",portfolio_count)
msg("Strategies: ",strategy_count)
msg("Horizons: ",paste(horizons_available,collapse=", "))
msg("Main visualization horizon: H",main_horizon)
if(strategy_count!=10L) msg("WARNING: expected 10 strategies but found ",strategy_count)
if(portfolio_count!=10L*length(horizons_available)) msg("WARNING: expected ",10L*length(horizons_available)," portfolios but found ",portfolio_count)

# Recuperamos las posiciones del último rebalanceo de cada portfolio.
latest_rows <- simulations[order(rebalance_date),.SD[.N],by=.(portfolio_name,strategy_name,horizon_sessions)]
holdings <- parse_positions(latest_rows)
if(nrow(holdings)){
  if("weight" %in% names(holdings)) holdings[,weight:=as.numeric(weight)]
  if("instrument_id" %in% names(holdings)) holdings[,instrument_id:=as.character(instrument_id)]
  if("symbol" %in% names(holdings)) holdings[,symbol:=as.character(symbol)]
  if("exchange_code" %in% names(holdings)) holdings[,exchange_code:=as.character(exchange_code)]
  if("source_model" %in% names(holdings)) holdings[,source_model:=as.character(source_model)]
}
msg("Latest portfolio rows: ",nrow(latest_rows))
msg("Latest holdings parsed: ",format(nrow(holdings),big.mark=","))

# ============================================================================
# PORTFOLIO SUMMARY
# ============================================================================
# Evitamos NaN, Inf y divisiones entre cero si una serie no tiene datos válidos.
summary_all <- simulations[order(rebalance_date),{
  horizon <- as.integer(horizon_sessions[1])
  returns <- net_return[is.finite(net_return)]
  valid_drawdown <- drawdown[is.finite(drawdown)]
  valid_turnover <- turnover[is.finite(turnover)]
  valid_invested <- invested_weight[is.finite(invested_weight)]
  valid_cash <- cash_weight[is.finite(cash_weight)]
  valid_positions <- positions_count[is.finite(positions_count)]
  final_values <- cumulative_return[is.finite(cumulative_return)]
  cost_rows <- is.finite(turnover)&is.finite(transaction_cost_bps)
  final_return <- if(length(final_values)) tail(final_values,1L) else NA_real_
  return_sd <- safe_sd(returns)

  list(
    periods=.N,
    first_date=min(rebalance_date,na.rm=TRUE),
    last_date=max(rebalance_date,na.rm=TRUE),
    total_return=final_return,
    avg_return=if(length(returns)) mean(returns) else NA_real_,
    median_return=if(length(returns)) median(returns) else NA_real_,
    volatility=return_sd,
    annualised_return=if(length(returns)&&all(1+returns>0)) prod(1+returns)^(252/(horizon*length(returns)))-1 else NA_real_,
    annualised_volatility=if(is.finite(return_sd)) return_sd*sqrt(252/horizon) else NA_real_,
    sharpe=safe_sharpe(returns,horizon),
    sortino=safe_sortino(returns,horizon),
    hit_rate=if(length(returns)) mean(returns>0) else NA_real_,
    max_drawdown=if(length(valid_drawdown)) min(valid_drawdown) else NA_real_,
    avg_turnover=if(length(valid_turnover)) mean(valid_turnover) else NA_real_,
    avg_invested=if(length(valid_invested)) mean(valid_invested) else NA_real_,
    avg_cash=if(length(valid_cash)) mean(valid_cash) else NA_real_,
    avg_positions=if(length(valid_positions)) mean(valid_positions) else NA_real_,
    total_estimated_cost=if(any(cost_rows)) sum(turnover[cost_rows]*transaction_cost_bps[cost_rows]/1e4) else NA_real_
  )
},by=.(portfolio_name,strategy_name,risk_profile,horizon_sessions)]

if(!nrow(summary_all)) stop("Portfolio summary is empty")
summary_main <- summary_all[horizon_sessions==main_horizon]
if(!nrow(summary_main)) stop("No portfolio summary rows found for main horizon H",main_horizon)
msg("Portfolio summary calculated | rows=",nrow(summary_all))
msg("Main-horizon summary rows: ",nrow(summary_main))

# ============================================================================
# LOAD EXTENDED MODEL METRICS
# ============================================================================
model_metrics <- as.data.table(DBI::dbGetQuery(con,"
  SELECT model_name,horizon_sessions,observations,
         mae_return,rmse_return,median_ae_return,r2_return,
         directional_accuracy,balanced_accuracy,precision_up,recall_up,
         specificity_down,f1_up,mcc,roc_auc,brier_score,
         spearman_return,top_decile_return_mean,top_decile_hit_rate
  FROM yahoo_finance.model_evaluation_metrics
  WHERE run_id=$1
  ORDER BY horizon_sessions,model_name",
  params=list(run_id)))

if(!nrow(model_metrics)){
  msg("WARNING: no extended model metrics found for run ",run_id)
}else{
  model_metrics[,horizon_sessions:=as.integer(horizon_sessions)]
  metric_numeric_columns <- setdiff(names(model_metrics),c("model_name","horizon_sessions"))
  for(column in metric_numeric_columns) set(model_metrics,j=column,value=as.numeric(model_metrics[[column]]))
  msg("Model metric rows: ",nrow(model_metrics))
}

# Identificamos qué modelos figuran realmente en las posiciones simuladas.
selected_models <- data.table()
if(nrow(holdings)&&"source_model" %in% names(holdings)){
  selected_models <- holdings[!is.na(source_model)&nzchar(source_model),
    .(source_model=names(sort(table(source_model),decreasing=TRUE))[1]),
    by=horizon_sessions]
}

# Ya se han cargado todos los datos para P01-P15.
if(DBI::dbIsValid(con)){
  DBI::dbDisconnect(con)
  msg("Database connection closed after loading visualization data")
}

# ============================================================================
# P01: CUMULATIVE RETURN
# ============================================================================
msg("[01/18] Cumulative return by strategy")
p01 <- ggplot(simulations,aes(rebalance_date,cumulative_return,color=strategy_name))+
  geom_line(linewidth=.9)+
  geom_point(size=1.2,alpha=.7)+
  geom_hline(yintercept=0,linetype="dashed",color="grey45")+
  facet_wrap(~paste0("Horizon: ",horizon_sessions," sessions"),scales="free_x")+
  scale_color_viridis_d(name="Strategy")+
  scale_y_continuous(labels=percent_format(accuracy=.1))+
  labs(
    title="Cumulative Net Return by Portfolio Strategy",
    subtitle="Non-overlapping rebalances after transaction costs",
    x="Rebalance date",y="Cumulative return",
    caption=paste("Model run:",run_id)
  )+
  theme_portfolio()+
  guides(color=guide_legend(nrow=2))
save_plot(p01,"P01_portfolio_returns_by_strategy.png")

# ============================================================================
# P02: ANNUALISED RISK/RETURN
# ============================================================================
msg("[02/18] Annualised risk-return profile")
valid_risk_return <- summary_all[is.finite(annualised_volatility)&is.finite(annualised_return)]
if(nrow(valid_risk_return)){
  p02 <- ggplot(valid_risk_return,aes(annualised_volatility,annualised_return,color=strategy_name,size=avg_positions))+
    geom_hline(yintercept=0,linetype="dashed",color="grey55")+
    geom_point(alpha=.85)+
    geom_text(aes(label=strategy_name),vjust=-1.2,size=2.8,show.legend=FALSE,check_overlap=TRUE)+
    facet_wrap(~paste0("H",horizon_sessions))+
    scale_color_viridis_d(guide="none")+
    scale_x_continuous(labels=percent_format(accuracy=1))+
    scale_y_continuous(labels=percent_format(accuracy=1))+
    scale_size_continuous(range=c(3,9),name="Avg. positions")+
    labs(
      title="Annualised Risk-Return Profile",
      subtitle="Portfolio return and volatility based on non-overlapping periods",
      x="Annualised volatility",y="Annualised return"
    )+
    theme_portfolio()
  save_plot(p02,"P02_risk_return_profile.png")
}else msg("WARNING: P02 skipped because no valid annualised risk/return rows were available")

# ============================================================================
# P03: HOLDINGS
# ============================================================================
msg("[03/18] Average holdings per strategy")
valid_holdings_summary <- summary_all[is.finite(avg_positions)]
if(nrow(valid_holdings_summary)){
  positions_max <- max(valid_holdings_summary$avg_positions,na.rm=TRUE)
  p03 <- ggplot(valid_holdings_summary,aes(reorder(portfolio_name,avg_positions),avg_positions,fill=strategy_name))+
    geom_col(alpha=.85)+
    geom_text(aes(label=round(avg_positions,1)),hjust=-.1,size=3)+
    facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
    scale_fill_viridis_d(guide="none")+
    coord_flip()+
    expand_limits(y=max(1,positions_max*1.12))+
    labs(
      title="Average Number of Holdings",
      subtitle="Smaller portfolios may reflect stricter opportunity filters",
      x="Portfolio",y="Average positions"
    )+
    theme_portfolio()
  save_plot(p03,"P03_holdings_distribution.png",13,10)
}else msg("WARNING: P03 skipped because average holding counts were unavailable")

# ============================================================================
# P04: TOP HOLDINGS
# ============================================================================
msg("[04/18] Latest top holdings")
if(nrow(holdings)&&all(c("weight","symbol","portfolio_name") %in% names(holdings))){
  top_holdings <- holdings[
    horizon_sessions==main_horizon&is.finite(weight)&weight>0
  ][order(portfolio_name,-weight),head(.SD,10L),by=portfolio_name]

  if(nrow(top_holdings)){
    top_holdings[,holding_label:=paste(symbol,portfolio_name,sep="___")]
    p04 <- ggplot(top_holdings,aes(reorder(holding_label,weight),weight,fill=portfolio_name))+
      geom_col(alpha=.85,show.legend=FALSE)+
      facet_wrap(~portfolio_name,scales="free",ncol=2)+
      scale_x_discrete(labels=function(x) sub("___.*$","",x))+
      scale_y_continuous(labels=percent_format(accuracy=.1))+
      scale_fill_viridis_d()+
      coord_flip()+
      labs(
        title="Top 10 Holdings by Portfolio",
        subtitle=paste0("Latest rebalance, H",main_horizon),
        x="Symbol",y="Portfolio weight"
      )+
      theme_portfolio()+
      theme(axis.text.y=element_text(size=7.5))
    save_plot(p04,"P04_top_holdings_by_strategy.png",17,15)
  }else msg("WARNING: P04 skipped because no positive position weights were available")
}else msg("WARNING: P04 skipped because no position weights were available")

# ============================================================================
# P05: HIT RATE
# ============================================================================
msg("[05/18] Portfolio hit rate")
hit_rate_data <- summary_all[is.finite(hit_rate)]
if(nrow(hit_rate_data)){
  p05 <- ggplot(hit_rate_data,aes(reorder(portfolio_name,hit_rate),hit_rate,fill=total_return))+
    geom_col(alpha=.9)+
    geom_hline(yintercept=.5,linetype="dashed",color="#C0392B")+
    geom_text(aes(label=percent(hit_rate,accuracy=.1)),hjust=-.08,size=3)+
    facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
    scale_fill_gradient2(
      low="#E74C3C",mid="#F4D03F",high="#27AE60",midpoint=0,
      labels=percent_format(accuracy=.1),name="Total return"
    )+
    scale_y_continuous(limits=c(0,1.08),labels=percent_format(accuracy=1))+
    coord_flip()+
    labs(
      title="Share of Profitable Portfolio Periods",
      subtitle="Dashed line marks a 50% hit rate",
      x="Portfolio",y="Hit rate"
    )+
    theme_portfolio()
  save_plot(p05,"P05_hit_rate_by_strategy.png",14,11)
}else msg("WARNING: P05 skipped because hit-rate values were unavailable")

# ============================================================================
# P06: CONCENTRATION
# ============================================================================
msg("[06/18] Portfolio concentration")
if(nrow(holdings)&&"weight" %in% names(holdings)){
  valid_concentration <- holdings[is.finite(weight)&weight>=0]
  concentration <- valid_concentration[,{
    ordered_weights <- sort(weight,decreasing=TRUE)
    list(
      top_5=sum(head(ordered_weights,5L),na.rm=TRUE),
      top_10=sum(head(ordered_weights,10L),na.rm=TRUE)
    )
  },by=.(portfolio_name,horizon_sessions)]

  if(nrow(concentration)){
    concentration_long <- melt(
      concentration,
      id.vars=c("portfolio_name","horizon_sessions"),
      variable.name="metric",value.name="weight"
    )
    p06 <- ggplot(concentration_long,aes(reorder(portfolio_name,weight),weight,fill=metric))+
      geom_col(position="dodge",alpha=.9)+
      facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
      scale_fill_manual(
        values=c(top_5="#3498DB",top_10="#E67E22"),
        labels=c("Top 5","Top 10"),name="Concentration"
      )+
      scale_y_continuous(labels=percent_format(accuracy=1))+
      coord_flip()+
      labs(
        title="Portfolio Concentration",
        subtitle="Weight allocated to the 5 and 10 largest positions",
        x="Portfolio",y="Cumulative weight"
      )+
      theme_portfolio()
    save_plot(p06,"P06_concentration_analysis.png",14,11)
  }else msg("WARNING: P06 skipped because no valid weights were available")
}else msg("WARNING: P06 skipped because holdings or weights were unavailable")

# ============================================================================
# P07: EXCHANGE ALLOCATION
# ============================================================================
msg("[07/18] Exchange allocation")
if(nrow(holdings)&&all(c("weight","exchange_code") %in% names(holdings))){
  holdings[is.na(exchange_code)|!nzchar(exchange_code),exchange_code:="UNKNOWN"]
  exchange_allocation <- holdings[
    horizon_sessions==main_horizon&is.finite(weight)&weight>=0,
    .(weight=sum(weight,na.rm=TRUE)),
    by=.(portfolio_name,exchange_code)
  ]

  if(nrow(exchange_allocation)){
    p07 <- ggplot(exchange_allocation,aes(portfolio_name,weight,fill=exchange_code))+
      geom_col(alpha=.9)+
      scale_fill_viridis_d(name="Exchange")+
      scale_y_continuous(labels=percent_format(accuracy=1))+
      labs(
        title="Exchange Allocation by Portfolio",
        subtitle=paste0("Latest rebalance, H",main_horizon,"; weights by exchange, portfolio performance reported in ",unique(simulations$currency_code)[1]," with realised FX"),
        x="Portfolio",y="Invested weight"
      )+
      theme_portfolio()+
      theme(axis.text.x=element_text(angle=45,hjust=1))
    save_plot(p07,"P07_exchange_allocation.png",15,9)
  }else msg("WARNING: P07 skipped because no exchange-allocation rows were available")
}else msg("WARNING: P07 skipped because exchange metadata was unavailable")

# ============================================================================
# P08: STRATEGY COMPARISON MATRIX
# ============================================================================
msg("[08/18] Strategy comparison matrix")
comparison_matrix <- summary_all[, .(
  portfolio=portfolio_name,
  horizon=paste0("H",horizon_sessions),
  total_return,annualised_return,annualised_volatility,sharpe,sortino,
  hit_rate,max_drawdown,avg_turnover,avg_invested
)]

comparison_long <- melt(
  comparison_matrix,
  id.vars=c("portfolio","horizon"),
  variable.name="metric",value.name="raw"
)

comparison_long[,z:={
  valid <- is.finite(raw)
  result <- rep(0,.N)
  if(sum(valid)>1L&&is.finite(sd(raw[valid]))&&sd(raw[valid])>0) result[valid] <- as.numeric(scale(raw[valid]))
  result
},by=.(horizon,metric)]

# En estas métricas, valores menores representan una mejor situación.
comparison_long[metric %in% c("annualised_volatility","avg_turnover"),z:=-z]

p08 <- ggplot(comparison_long,aes(metric,paste(portfolio,horizon),fill=z))+
  geom_tile(color="white",linewidth=.8)+
  geom_text(aes(label=ifelse(is.finite(raw),round(raw,3),"NA")),size=2.7)+
  scale_fill_gradient2(
    low="#E74C3C",mid="#F7DC6F",high="#27AE60",midpoint=0,
    name="Relative\nquality"
  )+
  labs(
    title="Portfolio Strategy Comparison Matrix",
    subtitle="Text shows raw values; colour is standardised within each horizon",
    x="Metric",y="Portfolio"
  )+
  theme_portfolio()+
  theme(axis.text.x=element_text(angle=45,hjust=1))
save_plot(p08,"P08_strategy_comparison_matrix.png",14,13)

# ============================================================================
# P09: DRAWDOWN
# ============================================================================
msg("[09/18] Drawdown evolution")
drawdown_data <- simulations[is.finite(drawdown)]
if(nrow(drawdown_data)){
  p09 <- ggplot(drawdown_data,aes(rebalance_date,drawdown,color=strategy_name))+
    geom_line(linewidth=.85)+
    facet_wrap(~paste0("H",horizon_sessions),scales="free_x")+
    scale_color_viridis_d(name="Strategy")+
    scale_y_continuous(labels=percent_format(accuracy=1))+
    labs(
      title="Portfolio Drawdown Through Time",
      subtitle="Values closer to zero indicate smaller losses from previous peaks",
      x="Rebalance date",y="Drawdown"
    )+
    theme_portfolio()+
    guides(color=guide_legend(nrow=2))
  save_plot(p09,"P09_portfolio_drawdown.png")
}else msg("WARNING: P09 skipped because no finite drawdown values were available")

# ============================================================================
# P10: TURNOVER AND COSTS
# ============================================================================
msg("[10/18] Turnover and transaction costs")
turnover_data <- melt(
  summary_all[, .(
    portfolio_name,horizon_sessions,
    average_turnover=avg_turnover,
    estimated_total_cost=total_estimated_cost
  )],
  id.vars=c("portfolio_name","horizon_sessions"),
  variable.name="metric",value.name="value"
)
turnover_data <- turnover_data[is.finite(value)]

if(nrow(turnover_data)){
  p10 <- ggplot(turnover_data,aes(reorder(portfolio_name,value),value,fill=metric))+
    geom_col(position="dodge",alpha=.9)+
    facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
    scale_fill_manual(
      values=c(average_turnover="#3498DB",estimated_total_cost="#E74C3C"),
      labels=c("Average turnover","Estimated cumulative cost"),name="Measure"
    )+
    coord_flip()+
    labs(
      title="Portfolio Turnover and Estimated Transaction Costs",
      subtitle="Costs are derived from turnover and the configured basis points",
      x="Portfolio",y="Value"
    )+
    theme_portfolio()
  save_plot(p10,"P10_turnover_and_costs.png",14,11)
}else msg("WARNING: P10 skipped because no turnover or cost values were available")

# ============================================================================
# P11: INVESTED WEIGHT AND CASH
# ============================================================================
msg("[11/18] Invested capital and cash")
capital_allocation <- melt(
  summary_all[,.(portfolio_name,horizon_sessions,invested=avg_invested,cash=avg_cash)],
  id.vars=c("portfolio_name","horizon_sessions"),
  variable.name="allocation",value.name="weight"
)
capital_allocation <- capital_allocation[is.finite(weight)]

if(nrow(capital_allocation)){
  p11 <- ggplot(capital_allocation,aes(portfolio_name,weight,fill=allocation))+
    geom_col(position="stack",alpha=.9)+
    facet_wrap(~paste0("H",horizon_sessions),scales="free_x")+
    scale_fill_manual(
      values=c(invested="#2980B9",cash="#BDC3C7"),
      labels=c("Invested","Cash"),name="Allocation"
    )+
    scale_y_continuous(limits=c(0,1),labels=percent_format(accuracy=1))+
    labs(
      title="Average Invested Weight and Cash",
      subtitle="Cash increases when minimum signal requirements are not met",
      x="Portfolio",y="Average capital allocation"
    )+
    theme_portfolio()+
    theme(axis.text.x=element_text(angle=45,hjust=1))
  save_plot(p11,"P11_invested_vs_cash.png",15,9)
}else msg("WARNING: P11 skipped because capital-allocation values were unavailable")

# ============================================================================
# P12: ACCURACY AND BALANCED ACCURACY
# ============================================================================
msg("[12/18] Model directional accuracy")
if(nrow(model_metrics)){
  accuracy_data <- melt(
    model_metrics[!grepl("^baseline",model_name),.(
      model_name,horizon_sessions,directional_accuracy,balanced_accuracy
    )],
    id.vars=c("model_name","horizon_sessions"),
    variable.name="metric",value.name="value"
  )
  accuracy_data <- accuracy_data[is.finite(value)]
  accuracy_values <- accuracy_data$value[is.finite(accuracy_data$value)]
  accuracy_upper_limit <- if(length(accuracy_values)) max(.65,max(accuracy_values)*1.08) else .65

  if(nrow(accuracy_data)){
    p12 <- ggplot(accuracy_data,aes(model_name,value,fill=metric))+
      geom_col(position="dodge",alpha=.9)+
      geom_hline(yintercept=.5,linetype="dashed",color="#C0392B")+
      facet_wrap(~paste0("H",horizon_sessions))+
      scale_fill_manual(
        values=c(directional_accuracy="#3498DB",balanced_accuracy="#27AE60"),
        labels=c("Directional accuracy","Balanced accuracy"),name="Metric"
      )+
      scale_y_continuous(
        limits=c(0,accuracy_upper_limit),
        labels=percent_format(accuracy=.1)
      )+
      labs(
        title="Model Directional Accuracy by Horizon",
        subtitle="Balanced accuracy prevents class imbalance from inflating results",
        x="Model",y="Accuracy"
      )+
      theme_portfolio()+
      theme(axis.text.x=element_text(angle=35,hjust=1))
    save_plot(p12,"P12_model_directional_accuracy.png",13,8)
  }else msg("WARNING: P12 skipped because no finite accuracy metrics were available")
}else msg("WARNING: P12 skipped because model metrics were unavailable")

# ============================================================================
# P13: MCC, AUC AND SPEARMAN
# ============================================================================
msg("[13/18] Model quality metrics")
if(nrow(model_metrics)){
  quality_data <- melt(
    model_metrics[!grepl("^baseline",model_name),.(
      model_name,horizon_sessions,MCC=mcc,
      `ROC-AUC edge`=roc_auc-.5,
      Spearman=spearman_return
    )],
    id.vars=c("model_name","horizon_sessions"),
    variable.name="metric",value.name="value"
  )
  quality_data <- quality_data[is.finite(value)]

  if(nrow(quality_data)){
    p13 <- ggplot(quality_data,aes(model_name,value,fill=metric))+
      geom_col(position="dodge",alpha=.9)+
      geom_hline(yintercept=0,linetype="dashed",color="grey45")+
      facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
      scale_fill_viridis_d(name="Metric")+
      labs(
        title="MCC, ROC-AUC Edge and Spearman Ranking Quality",
        subtitle="AUC is shown as AUC minus 0.5 so zero represents random ranking",
        x="Model",y="Metric value"
      )+
      theme_portfolio()+
      theme(axis.text.x=element_text(angle=35,hjust=1))
    save_plot(p13,"P13_model_mcc_auc_spearman.png",14,8)
  }else msg("WARNING: P13 skipped because no finite quality metrics were available")
}else msg("WARNING: P13 skipped because model metrics were unavailable")

# ============================================================================
# P14: ERROR METRICS
# ============================================================================
msg("[14/18] Model error metrics")
if(nrow(model_metrics)){
  error_data <- model_metrics[!grepl("^baseline",model_name),.(
    model_name,horizon_sessions,
    MAE=mae_return,
    `Median AE`=median_ae_return,
    RMSE=rmse_return
  )]
  error_long <- melt(
    error_data,
    id.vars=c("model_name","horizon_sessions"),
    variable.name="metric",value.name="value"
  )
  error_long <- error_long[is.finite(value)]

  if(nrow(error_long)){
    p14 <- ggplot(error_long,aes(model_name,value,fill=metric))+
      geom_col(position="dodge",alpha=.9)+
      facet_wrap(~paste0("H",horizon_sessions),scales="free_y")+
      scale_fill_viridis_d(name="Error")+
      labs(
        title="Return Prediction Errors by Model",
        subtitle="Lower values are better; RMSE is especially sensitive to outliers",
        x="Model",y="Return error"
      )+
      theme_portfolio()+
      theme(axis.text.x=element_text(angle=35,hjust=1))
    save_plot(p14,"P14_model_error_metrics.png",14,8)
  }else msg("WARNING: P14 skipped because no finite model-error metrics were available")
}else msg("WARNING: P14 skipped because model metrics were unavailable")

# ============================================================================
# P15: TOP-DECILE SIGNAL QUALITY
# ============================================================================
msg("[15/18] Top-decile signal quality")
if(nrow(model_metrics)){
  top_decile_data <- model_metrics[
    !grepl("^baseline",model_name)&
    is.finite(top_decile_return_mean)&
    is.finite(top_decile_hit_rate),
    .(model_name,horizon_sessions,top_decile_return_mean,top_decile_hit_rate)
  ]

  if(nrow(top_decile_data)){
    p15 <- ggplot(top_decile_data,aes(
      top_decile_hit_rate,top_decile_return_mean,
      color=model_name,label=model_name
    ))+
      geom_vline(xintercept=.5,linetype="dashed",color="grey50")+
      geom_hline(yintercept=0,linetype="dashed",color="grey50")+
      geom_point(size=4,alpha=.9)+
      geom_text(vjust=-1,size=3,check_overlap=TRUE)+
      facet_wrap(~paste0("H",horizon_sessions),scales="free")+
      scale_color_viridis_d(guide="none")+
      scale_x_continuous(labels=percent_format(accuracy=1))+
      scale_y_continuous(labels=percent_format(accuracy=.1))+
      labs(
        title="Quality of the Strongest 10% of Model Signals",
        subtitle="Mean realised return and hit rate of the top prediction decile",
        x="Top-decile hit rate",y="Top-decile mean realised return"
      )+
      theme_portfolio()
    save_plot(p15,"P15_top_decile_signal_quality.png",13,8)
  }else msg("WARNING: P15 skipped because top-decile metrics were unavailable")
}else msg("WARNING: P15 skipped because model metrics were unavailable")

# ============================================================================
# P16-P18: PREDICTED VS ACTUAL
# ============================================================================
msg("[16/18] Predicted versus actual charts")
pva_script <- file.path(base_dir,"src","r","pred_vs_actual_plots.R")

if(!file.exists(pva_script)){
  msg("WARNING: pred_vs_actual_plots.R not found; P16-P18 skipped")
}else{
  msg("Loading predicted-vs-actual functions: ",pva_script)
  source(pva_script)
  required_pva_functions <- c(
    "load_pva","pva_plot","load_pva_market","pva_market_plot",
    "load_pva_scatter","pva_scatter_plot"
  )
  missing_pva_functions <- required_pva_functions[
    !vapply(required_pva_functions,exists,logical(1),mode="function")
  ]

  if(length(missing_pva_functions)){
    msg("WARNING: P16-P18 skipped; missing functions: ",paste(missing_pva_functions,collapse=", "))
  }else{
    pva_con <- NULL

    tryCatch({
      pva_con <- db_connect()
      if(!DBI::dbIsValid(pva_con)) stop("Predicted-vs-actual database connection is invalid")
      msg("Predicted-vs-actual PostgreSQL connection established")

      # P16: elegimos el mejor portfolio entre los que tienen retorno finito.
      valid_best <- summary_main[is.finite(total_return)][order(-total_return)]
      if(!nrow(valid_best)){
        msg("WARNING: no portfolio with finite total return; P16 skipped")
        best_portfolio <- NA_character_
        best_holdings <- data.table()
      }else if(!nrow(holdings)||!"weight" %in% names(holdings)){
        msg("WARNING: no holdings with weights; P16 skipped")
        best_portfolio <- valid_best$portfolio_name[1]
        best_holdings <- data.table()
      }else{
        best_portfolio <- valid_best$portfolio_name[1]
        best_holdings <- holdings[
          portfolio_name==best_portfolio&
          horizon_sessions==main_horizon&
          is.finite(weight)&weight>0
        ][order(-weight)]
        best_holdings <- head(best_holdings,12L)
        msg("P16 portfolio selected: ",best_portfolio," | holdings=",nrow(best_holdings))
      }

      if(nrow(best_holdings)){
        instrument_ids_pva <- suppressWarnings(as.numeric(best_holdings$instrument_id))
        valid_ids <- is.finite(instrument_ids_pva)
        instrument_ids_pva <- instrument_ids_pva[valid_ids]
        best_holdings <- best_holdings[valid_ids]

        if(length(instrument_ids_pva)){
          pva <- load_pva(pva_con,instrument_ids_pva,main_horizon)

          if(!is.null(pva$bt)&&nrow(pva$bt)){
            labels <- setNames(
              paste0(best_holdings$symbol," (",best_holdings$exchange_code,")"),
              as.character(best_holdings$instrument_id)
            )
            labels <- labels[as.character(unique(pva$bt$instrument_id))]

            save_plot(
              pva_plot(
                pva,main_horizon,labels=labels,ncol=3,
                subtitle=paste0(
                  "Largest holdings of ",best_portfolio,
                  ": realised price, model prediction and future forecast"
                )
              ),
              "P16_predicted_vs_real_top_holdings.png",16,12
            )
          }else msg("WARNING: P16 skipped because load_pva returned no backtest rows")
        }else msg("WARNING: P16 skipped because no valid numeric instrument IDs were available")
      }else msg("WARNING: P16 skipped because no valid holdings were available")

      # P17: comparación agregada del mercado para todos los horizontes.
      msg("[17/18] Market predicted versus actual")
      market_data <- lapply(
        setNames(horizons_available,horizons_available),
        function(horizon) load_pva_market(pva_con,horizon)
      )
      market_rows <- sum(vapply(market_data,function(x) if(is.null(x)) 0L else nrow(x),integer(1)))

      if(market_rows>0L){
        save_plot(
          pva_market_plot(market_data),
          "P17_market_predicted_vs_real.png",14,9
        )
      }else msg("WARNING: P17 skipped because no market comparison rows were available")

      # P18: dispersión predicha frente a real para todos los horizontes.
      msg("[18/18] Predicted versus actual scatter")
      scatter_parts <- lapply(
        horizons_available,
        function(horizon) load_pva_scatter(pva_con,horizon)
      )
      scatter_parts <- Filter(function(x) !is.null(x)&&nrow(x)>0L,scatter_parts)
      scatter_data <- if(length(scatter_parts)) rbindlist(scatter_parts,use.names=TRUE,fill=TRUE) else data.table()

      if(nrow(scatter_data)){
        save_plot(
          pva_scatter_plot(scatter_data),
          "P18_predicted_vs_real_scatter.png",14,7
        )
      }else msg("WARNING: P18 skipped because no scatter rows were available")

    },error=function(error){
      msg("WARNING: predicted-vs-actual charts failed: ",conditionMessage(error))
    },finally={
      if(!is.null(pva_con)&&DBI::dbIsValid(pva_con)){
        DBI::dbDisconnect(pva_con)
        msg("Predicted-vs-actual database connection closed")
      }
    })
  }
}

# ============================================================================
# FINAL SUMMARY
# ============================================================================
msg("============================================================")
msg("PORTFOLIO VISUALIZATIONS COMPLETED")
msg("============================================================")
msg("Run ID: ",run_id)
msg("Main horizon: H",main_horizon)
msg("Output directory: ",output_dir)

# Mostramos los PNG que realmente existen después de esta ejecución.
generated_png <- list.files(
  output_dir,
  pattern="^P[0-9]+_.*\\.png$",
  full.names=FALSE
)
msg("PNG files generated/found: ",length(generated_png))
if(length(generated_png)){
  for(file_name in sort(generated_png)) msg("  - ",file_name)
}else msg("WARNING: no PNG files were found in ",output_dir)

if(nrow(selected_models)){
  msg("Models found in latest portfolio positions:")
  print(selected_models)
}else msg("WARNING: no source models were found in the latest position JSON")

msg("Portfolio summary:")
print(summary_all[
  order(horizon_sessions,-total_return),
  .(
    portfolio_name,
    horizon_sessions,
    periods,
    total_return=round(total_return,4),
    annualised_return=round(annualised_return,4),
    annualised_volatility=round(annualised_volatility,4),
    sharpe=round(sharpe,3),
    sortino=round(sortino,3),
    max_drawdown=round(max_drawdown,4),
    hit_rate=round(hit_rate,3),
    avg_turnover=round(avg_turnover,3),
    avg_invested=round(avg_invested,3),
    avg_cash=round(avg_cash,3),
    avg_positions=round(avg_positions,2)
  )
])

msg("Visualization script finished successfully")