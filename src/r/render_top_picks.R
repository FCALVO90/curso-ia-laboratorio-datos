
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
.audit_trace_file <- "render_top_picks.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
# ============================================================================
# RENDER TOP PICKS REPORT V2
# ============================================================================
# Reads the V2 analysis RDS and renders the V2 R Markdown template.
# Does not retrain models, recalculate predictions/rankings, or write PostgreSQL.
# ============================================================================
home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir <- normalizePath(file.path(home_dir,"curso_ia"),mustWork=TRUE)
msg <- function(...) message(format(Sys.time(),"%H:%M:%S")," ",...)
if(!requireNamespace("rmarkdown",quietly=TRUE)) stop("Required R package not installed: rmarkdown")
out_dir <- file.path(base_dir,"salidas","yfinance","r","top_picks")
template <- file.path(base_dir,"src","markdown_r","top_picks_report_v2.Rmd")
results_file <- file.path(out_dir,"top_picks_results.rds")
stamp <- format(Sys.time(),"%Y%m%d_%H%M%S")
msg("============================================================")
msg("TOP PICKS V2 REPORT RENDERER")
msg("============================================================")
msg("Template: ",template)
msg("Results : ",results_file)
if(!dir.exists(out_dir)) dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!file.exists(template)) stop("V2 report template not found: ",template)
if(!file.exists(results_file)) stop("top_picks_results.rds not found: run top_picks_analysis_v2.R first")
R <- readRDS(results_file)
if(!is.list(R)) stop("top_picks_results.rds does not contain a list")
required <- c("run_id","as_of","generated_at","parameters","score_weights","horizons","selected_models","picks","survivors","n_pass","funnel","calibration","model_metrics","plots","csv_files")
missing <- setdiff(required,names(R))
if(length(missing)) stop("V2 RDS missing required fields: ",paste(missing,collapse=", "))
run_id <- as.character(R$run_id)[1]
as_of <- as.Date(R$as_of)
if(is.na(run_id)||!nzchar(run_id)||is.na(as_of)) stop("Invalid run_id/as_of in V2 RDS")
# V2 validation: scores and budget-specific practical columns must exist in survivors.
budgets <- c(1000,5000,8000,13000,20000)
for(nm in names(R$survivors)){
  s <- R$survivors[[nm]]
  if(is.null(s)||!nrow(s)) next
  req <- c("opportunity_score","confidence_score","investment_price_eur",
           paste0("investable_",budgets),paste0("capital_efficiency_",budgets),
           paste0("practical_score_",budgets),paste0("practical_rank_",budgets))
  miss <- setdiff(req,names(s))
  if(length(miss)) stop("Survivor group '",nm,"' is missing V2 columns: ",paste(miss,collapse=", "))
}
msg("V2 RDS validated | run_id=",run_id," | as_of=",as_of)
formats <- list(
 html=list(format="html_document",extension=".html",mandatory=TRUE),
 word=list(format="word_document",extension=".docx",mandatory=TRUE),
 pdf=list(format="pdf_document",extension=".pdf",mandatory=FALSE)
)
render_status <- list()
for(format_name in names(formats)){
  cfg <- formats[[format_name]]
  output_filename <- paste0("informe_top_picks_v2_",stamp,cfg$extension)
  output_path <- file.path(out_dir,output_filename)
  msg("Rendering ",toupper(format_name)," -> ",output_filename)
  started <- Sys.time()
  render_status[[format_name]] <- tryCatch({
    rendered <- rmarkdown::render(input=template,output_format=cfg$format,output_file=output_filename,
      output_dir=out_dir,quiet=TRUE,envir=new.env(parent=globalenv()),intermediates_dir=tempdir(),clean=TRUE)
    actual <- if(file.exists(rendered)) rendered else output_path
    if(!file.exists(actual)||is.na(file.info(actual)$size)||file.info(actual)$size<=0) stop("Rendered output missing/empty")
    sec <- as.numeric(difftime(Sys.time(),started,units="secs"))
    msg("SUCCESS ",toupper(format_name)," | ",round(sec,1),"s | ",basename(actual))
    list(success=TRUE,mandatory=cfg$mandatory,file=actual,error=NA_character_)
  },error=function(e){
    msg(if(cfg$mandatory) "ERROR " else "WARNING ",toupper(format_name)," render failed: ",conditionMessage(e))
    list(success=FALSE,mandatory=cfg$mandatory,file=output_path,error=conditionMessage(e))
  })
}
success <- vapply(render_status,function(x)isTRUE(x$success),logical(1))
if(!all(success[c("html","word")])) stop("Top Picks V2 HTML/Word rendering incomplete")
msg("============================================================")
msg("TOP PICKS V2 REPORT GENERATION COMPLETED")
msg("============================================================")
msg("Run ID: ",run_id)
msg("Succeeded: ",paste(toupper(names(render_status)[success]),collapse=", "))
invisible(render_status)
