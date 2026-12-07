# ============================================================================
# RENDER TOP PICKS REPORT
# ============================================================================
# READS:
#   salidas/yfinance/r/top_picks/top_picks_results.rds
#   src/markdown_r/top_picks_report.Rmd
#
# GENERATES:
#   HTML        -> obligatorio
#   Word (.docx)-> obligatorio
#   PDF         -> opcional; depende del entorno LaTeX
#
# IMPORTANT:
#   - NO recalcula modelos.
#   - NO recalcula predicciones.
#   - NO recalcula rankings.
#   - NO modifica PostgreSQL.
#   - Únicamente valida el resultado existente de Top Picks y genera informes.
# ============================================================================

# ============================================================================
# DYNAMIC PROJECT LOCATION + DEPENDENCIES
# ============================================================================
home_dir <- Sys.getenv("HOME")
if(!nzchar(home_dir)) stop("HOME environment variable is empty")
base_dir_candidate <- file.path(home_dir,"curso_ia")
if(!dir.exists(base_dir_candidate)) stop("Project directory not found: ",base_dir_candidate)
base_dir <- normalizePath(base_dir_candidate,mustWork=TRUE)

msg <- function(...) message(format(Sys.time(),"%H:%M:%S")," ",...)

if(!requireNamespace("rmarkdown",quietly=TRUE))
  stop("Required R package not installed: rmarkdown")

# No necesitamos library(rmarkdown): usamos rmarkdown::render explícitamente.
out_dir <- file.path(base_dir,"salidas","yfinance","r","top_picks")
template <- file.path(base_dir,"src","markdown_r","top_picks_report.Rmd")
results_file <- file.path(out_dir,"top_picks_results.rds")
stamp <- format(Sys.time(),"%Y%m%d_%H%M%S")

msg("============================================================")
msg("TOP PICKS REPORT RENDERER")
msg("============================================================")
msg("Project directory: ",base_dir)
msg("Template: ",template)
msg("Results: ",results_file)
msg("Output directory: ",out_dir)
msg("Render timestamp: ",stamp)

# ============================================================================
# FILE AND DIRECTORY VALIDATION
# ============================================================================
if(!dir.exists(out_dir)){
  msg("Creating output directory: ",out_dir)
  dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
}

if(!dir.exists(out_dir))
  stop("Unable to create output directory: ",out_dir)

if(!file.exists(template))
  stop("Report template not found: ",template)

if(!file.exists(results_file))
  stop("top_picks_results.rds not found: run src/r/top_picks_analysis.R first")

template_size <- file.info(template)$size
results_size <- file.info(results_file)$size

if(is.na(template_size)||template_size<=0)
  stop("Report template is empty: ",template)

if(is.na(results_size)||results_size<=0)
  stop("Top Picks RDS is empty: ",results_file)

msg("Input files validated")
msg("Template size: ",format(template_size,big.mark=",")," bytes")
msg("RDS size: ",format(results_size,big.mark=",")," bytes")

# ============================================================================
# RDS VALIDATION
# ============================================================================
# Leemos una única vez para validar. El Rmd puede leer el mismo RDS de manera
# independiente durante cada render.
msg("------------------------------------------------------------")
msg("VALIDATING TOP PICKS RESULT OBJECT")
msg("------------------------------------------------------------")

results <- tryCatch(
  readRDS(results_file),
  error=function(error){
    stop("Unable to read top_picks_results.rds: ",conditionMessage(error))
  }
)

if(!is.list(results))
  stop("top_picks_results.rds does not contain a list")

required_fields <- c(
  "run_id",
  "as_of",
  "generated_at",
  "parameters",
  "score_weights",
  "horizons",
  "selected_models",
  "picks",
  "survivors",
  "n_pass",
  "funnel",
  "calibration",
  "model_metrics",
  "plots",
  "csv_files",
  "csv_columns",
  "model_columns"
)

missing_fields <- setdiff(required_fields,names(results))

if(length(missing_fields))
  stop("RDS missing required fields: ",paste(missing_fields,collapse=", "))

# ============================================================================
# RUN / DATE VALIDATION
# ============================================================================
run_id <- as.character(results$run_id)[1]

if(is.na(run_id)||!nzchar(run_id))
  stop("RDS does not contain a valid run_id")

analysis_as_of <- as.Date(results$as_of)

if(is.na(analysis_as_of))
  stop("RDS does not contain a valid as_of date")

if(length(results$generated_at)!=1L||is.na(results$generated_at))
  stop("RDS does not contain a valid generated_at value")

msg("Run ID: ",run_id)
msg("Analysis as of: ",analysis_as_of)
msg("Analysis generated at: ",results$generated_at)

# ============================================================================
# HORIZON VALIDATION
# ============================================================================
if(is.null(results$horizons)||!length(results$horizons))
  stop("RDS does not contain configured horizons")

stored_horizons <- suppressWarnings(as.integer(results$horizons))

if(anyNA(stored_horizons)||any(stored_horizons<1L))
  stop("RDS contains invalid horizons")

if(anyDuplicated(stored_horizons))
  stop("RDS contains duplicated horizons")

msg("Horizons: ",paste0("H",stored_horizons,collapse=", "))

# ============================================================================
# PICKS / SURVIVORS VALIDATION
# ============================================================================
if(is.null(results$picks)||!is.list(results$picks)||!length(results$picks))
  stop("RDS does not contain Top Picks results")

if(length(results$picks)!=length(stored_horizons))
  stop("Number of pick groups does not match configured horizons")

if(is.null(results$survivors)||!is.list(results$survivors))
  stop("RDS does not contain survivor tables")

if(length(results$survivors)!=length(results$picks))
  stop("Survivor groups do not match pick groups")

if(is.null(names(results$picks))||any(!nzchar(names(results$picks))))
  stop("Top Picks groups must have names")

for(result_name in names(results$picks)){
  picks <- results$picks[[result_name]]
  survivors <- results$survivors[[result_name]]

  picks_n <- if(is.null(picks)) 0L else nrow(picks)
  survivors_n <- if(is.null(survivors)) 0L else nrow(survivors)

  horizon <- if(
    result_name %in% names(results$horizons)
  ){
    as.integer(results$horizons[[result_name]])
  }else{
    NA_integer_
  }

  msg(
    "Result group: ",result_name,
    " | H",ifelse(is.na(horizon),"?",
                  horizon),
    " | survivors=",survivors_n,
    " | picks=",picks_n
  )

  if(!is.null(picks)&&nrow(picks)){
    required_pick_columns <- c(
      "rank",
      "instrument_id",
      "symbol",
      "selected_model",
      "selected_return",
      "forecast_median",
      "probability_up",
      "agreement_positive",
      "opportunity_score",
      "confidence_score"
    )

    missing_pick_columns <- setdiff(
      required_pick_columns,
      names(picks)
    )

    if(length(missing_pick_columns))
      stop(
        "Picks group '",result_name,
        "' is missing columns: ",
        paste(missing_pick_columns,collapse=", ")
      )

    if(anyDuplicated(picks$rank))
      stop("Duplicated ranks detected in picks group: ",result_name)

    if(anyDuplicated(picks$instrument_id))
      stop("Duplicated instruments detected in picks group: ",result_name)

    if(any(!is.finite(picks$opportunity_score))||
       any(picks$opportunity_score<0|picks$opportunity_score>100))
      stop("Invalid opportunity scores in picks group: ",result_name)

    if(any(!is.finite(picks$confidence_score))||
       any(picks$confidence_score<0|picks$confidence_score>100))
      stop("Invalid confidence scores in picks group: ",result_name)
  }
}

# ============================================================================
# SELECTED MODELS VALIDATION
# ============================================================================
if(is.null(results$selected_models)||
   !is.data.frame(results$selected_models)||
   !nrow(results$selected_models))
  stop("RDS does not contain selected models")

required_model_columns <- c(
  "h",
  "selected_model"
)

missing_model_columns <- setdiff(
  required_model_columns,
  names(results$selected_models)
)

if(length(missing_model_columns))
  stop(
    "selected_models is missing columns: ",
    paste(missing_model_columns,collapse=", ")
  )

selected_horizons <- as.integer(results$selected_models$h)

if(anyDuplicated(selected_horizons))
  stop("selected_models contains duplicated horizons")

if(!all(stored_horizons %in% selected_horizons))
  stop("selected_models does not contain every configured horizon")

msg("Selected model by horizon:")
print(results$selected_models)

# ============================================================================
# FUNNEL / METRICS VALIDATION
# ============================================================================
if(is.null(results$funnel)||!is.data.frame(results$funnel)||!nrow(results$funnel))
  stop("RDS selection funnel is empty")

if(is.null(results$model_metrics)||
   !is.data.frame(results$model_metrics)||
   !nrow(results$model_metrics))
  stop("RDS model metrics are empty")

msg("Selection funnel rows: ",nrow(results$funnel))
msg("Model metric rows: ",nrow(results$model_metrics))
msg("Calibration rows: ",
    if(is.null(results$calibration)) 0L else nrow(results$calibration))

# ============================================================================
# CSV VALIDATION
# ============================================================================
# El análisis almacena nombres de CSV en el RDS. Comprobamos cuáles existen,
# pero dejamos que el informe decida cómo presentar tablas vacías.
stored_csv <- as.character(results$csv_files)
stored_csv <- stored_csv[!is.na(stored_csv)&nzchar(stored_csv)]

if(length(stored_csv)){
  csv_paths <- file.path(out_dir,basename(stored_csv))
  existing_csv <- csv_paths[file.exists(csv_paths)]
  missing_csv <- csv_paths[!file.exists(csv_paths)]

  msg("CSV files referenced by RDS: ",length(csv_paths))
  msg("CSV files found: ",length(existing_csv))

  if(length(missing_csv)){
    msg(
      "WARNING: CSV files referenced by RDS but not found: ",
      paste(basename(missing_csv),collapse=", ")
    )
  }
}else{
  msg("WARNING: RDS contains no CSV file inventory")
}

# ============================================================================
# PLOT VALIDATION
# ============================================================================
# El RDS conserva únicamente los gráficos generados en esa ejecución. No
# exigimos T01-T19 completos porque algunos gráficos pueden omitirse cuando no
# existen datos suficientes.
if(is.null(results$plots))
  stop("RDS does not contain plot metadata")

stored_plot_count <- length(results$plots)
existing_plot_count <- 0L
missing_plots <- character()

if(stored_plot_count){
  for(plot_id in names(results$plots)){
    plot_info <- results$plots[[plot_id]]

    if(is.null(plot_info$file)||!nzchar(as.character(plot_info$file)[1])){
      missing_plots <- c(missing_plots,paste0(plot_id," [missing filename]"))
      next
    }

    plot_path <- file.path(
      out_dir,
      basename(as.character(plot_info$file)[1])
    )

    if(file.exists(plot_path)&&
       is.finite(file.info(plot_path)$size)&&
       file.info(plot_path)$size>0){
      existing_plot_count <- existing_plot_count+1L
    }else{
      missing_plots <- c(
        missing_plots,
        basename(plot_path)
      )
    }
  }
}

msg("Plots registered in RDS: ",stored_plot_count)
msg("Registered plot files found: ",existing_plot_count)

if(length(missing_plots)){
  msg(
    "WARNING: registered plots not found/empty: ",
    paste(missing_plots,collapse=", ")
  )
}

# Guardamos los datos necesarios antes de liberar el RDS de validación.
validated_run_id <- run_id
validated_as_of <- analysis_as_of
validated_plot_count <- stored_plot_count
validated_pick_counts <- vapply(
  results$picks,
  function(x) if(is.null(x)) 0L else nrow(x),
  integer(1)
)

rm(results)
gc(FALSE)

msg("Top Picks RDS validation completed successfully")

# ============================================================================
# OUTPUT FORMATS
# ============================================================================
# HTML y Word son obligatorios. PDF es opcional porque necesita una instalación
# funcional de LaTeX/XeLaTeX.
formats <- list(
  html=list(
    format="html_document",
    extension=".html",
    mandatory=TRUE
  ),
  word=list(
    format="word_document",
    extension=".docx",
    mandatory=TRUE
  ),
  pdf=list(
    format="pdf_document",
    extension=".pdf",
    mandatory=FALSE
  )
)

render_status <- list()

# ============================================================================
# RENDER REPORT
# ============================================================================
msg("------------------------------------------------------------")
msg("STARTING REPORT RENDERING")
msg("------------------------------------------------------------")

for(format_name in names(formats)){
  cfg <- formats[[format_name]]

  # rmarkdown::render recibe el nombre del fichero y output_dir por separado.
  output_filename <- paste0(
    "informe_top_picks_",
    stamp,
    cfg$extension
  )

  output_path <- file.path(
    out_dir,
    output_filename
  )

  msg(
    "Rendering ",toupper(format_name),
    " -> ",output_filename,
    " | mandatory=",cfg$mandatory
  )

  render_start <- Sys.time()

  status <- tryCatch({

    rendered <- rmarkdown::render(
      input=template,
      output_format=cfg$format,
      output_file=output_filename,
      output_dir=out_dir,
      quiet=TRUE,
      envir=new.env(parent=globalenv()),
      intermediates_dir=tempdir(),
      clean=TRUE
    )

    elapsed <- as.numeric(
      difftime(
        Sys.time(),
        render_start,
        units="secs"
      )
    )

    # Comprobamos primero la ruta que devolvió rmarkdown y, como respaldo,
    # nuestra ruta esperada.
    rendered_path <- normalizePath(
      rendered,
      mustWork=FALSE
    )

    actual_path <- if(file.exists(rendered_path)){
      rendered_path
    }else{
      output_path
    }

    if(!file.exists(actual_path))
      stop(
        "rmarkdown::render returned success but output file does not exist: ",
        output_filename
      )

    file_size <- file.info(actual_path)$size

    if(is.na(file_size)||file_size<=0)
      stop(
        "Rendered output is empty: ",
        actual_path
      )

    size_mb <- file_size/1024^2

    msg(
      "SUCCESS ",toupper(format_name),
      " | ",round(elapsed,1),"s",
      " | ",round(size_mb,2)," MB",
      " | ",basename(actual_path)
    )

    list(
      success=TRUE,
      mandatory=isTRUE(cfg$mandatory),
      format=format_name,
      file=actual_path,
      rendered=rendered,
      seconds=elapsed,
      size_mb=size_mb,
      error=NA_character_
    )

  },error=function(error){

    elapsed <- as.numeric(
      difftime(
        Sys.time(),
        render_start,
        units="secs"
      )
    )

    level <- if(isTRUE(cfg$mandatory)) "ERROR" else "WARNING"

    msg(
      level," ",toupper(format_name),
      " render failed after ",
      round(elapsed,1),"s"
    )

    msg(
      "Reason: ",
      conditionMessage(error)
    )

    list(
      success=FALSE,
      mandatory=isTRUE(cfg$mandatory),
      format=format_name,
      file=output_path,
      rendered=NA_character_,
      seconds=elapsed,
      size_mb=NA_real_,
      error=conditionMessage(error)
    )
  })

  render_status[[format_name]] <- status
}

# ============================================================================
# FINAL RENDER VALIDATION
# ============================================================================
success <- vapply(
  render_status,
  function(x) isTRUE(x$success),
  logical(1)
)

successful_formats <- names(render_status)[success]
failed_formats <- names(render_status)[!success]

msg("============================================================")
msg("TOP PICKS REPORT RENDER SUMMARY")
msg("============================================================")

if(length(successful_formats))
  msg(
    "Succeeded: ",
    paste(toupper(successful_formats),collapse=", ")
  )

if(length(failed_formats))
  msg(
    "Failed: ",
    paste(toupper(failed_formats),collapse=", ")
  )

for(format_name in names(render_status)){
  status <- render_status[[format_name]]

  if(isTRUE(status$success)){
    msg(
      "  ",toupper(format_name),
      " | ",round(status$size_mb,2)," MB",
      " | ",round(status$seconds,1),"s",
      " | ",basename(status$file)
    )
  }else{
    msg(
      "  ",toupper(format_name),
      " | ",if(isTRUE(status$mandatory)) "FAILED [MANDATORY]" else "FAILED [OPTIONAL]",
      " | ",status$error
    )
  }
}

# HTML y Word son los dos productos comerciales obligatorios.
core_formats <- c("html","word")
core_ok <- all(core_formats %in% successful_formats)

if(!core_ok){
  missing_core <- setdiff(
    core_formats,
    successful_formats
  )

  stop(
    "Top Picks report rendering incomplete. Required formats failed: ",
    paste(toupper(missing_core),collapse=", ")
  )
}

if(!"pdf" %in% successful_formats){
  msg(
    "NOTE: PDF was not generated. ",
    "HTML and Word are valid core outputs."
  )
}

# ============================================================================
# FINAL OUTPUT INVENTORY
# ============================================================================
generated_reports <- vapply(
  render_status[success],
  function(status) as.character(status$file),
  character(1)
)

invalid_reports <- generated_reports[
  !file.exists(generated_reports)|
  is.na(file.info(generated_reports)$size)|
  file.info(generated_reports)$size<=0
]

if(length(invalid_reports))
  stop(
    "One or more supposedly successful reports are missing/empty: ",
    paste(invalid_reports,collapse=", ")
  )

msg("------------------------------------------------------------")
msg("FINAL REPORT INVENTORY")
msg("------------------------------------------------------------")

for(report_file in generated_reports){
  msg(
    "  ",basename(report_file),
    " | ",round(file.info(report_file)$size/1024^2,2),
    " MB"
  )
}

msg("============================================================")
msg("TOP PICKS REPORT GENERATION COMPLETED")
msg("============================================================")
msg("Run ID: ",validated_run_id)
msg("Analysis as-of: ",validated_as_of)
msg("Pick groups: ",length(validated_pick_counts))
msg(
  "Picks by group: ",
  paste(
    paste0(
      names(validated_pick_counts),
      "=",
      validated_pick_counts
    ),
    collapse=" | "
  )
)
msg("Plots registered in analysis: ",validated_plot_count)
msg("Reports generated: ",length(generated_reports))
msg("Output directory: ",out_dir)
msg("Timestamp: ",stamp)

invisible(render_status)