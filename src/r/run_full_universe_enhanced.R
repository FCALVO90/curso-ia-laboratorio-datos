# ─────────────────────────────────────────────────────────────────────────────
# run_full_universe_enhanced.R
# MASTER ORCHESTRATOR - YAHOO FINANCE
# Pipeline completo: 5 modelos + predicciones + 10 estrategias + informes + TOP picks
# ─────────────────────────────────────────────────────────────────────────────
# FASES:
#   1. Entrenar 5 modelos con TODO el histórico -> trained_models + model_evaluation_metrics
#   2. Predecir con modelos almacenados -> predicted_models
#      - último año diario frente al valor real
#      - siguientes 60 sesiones
#   3. Construir portfolios -> 10 estrategias -> portfolio_simulations
#   4. Generar gráficos de estrategias
#   5. Informe comercial -> HTML + Word obligatorios; PDF opcional si existe LaTeX
#   6. TOP PICKS -> rentables + seguros + tendencia alcista
#
# EJECUCIÓN:
#   Rscript src/r/run_full_universe_enhanced.R
#   bash src/shell/ejecutar_yfinance_completo.sh
#
# IMPORTANTE:
#   - El proyecto se localiza dinámicamente en $HOME/curso_ia.
#   - Las credenciales se leen de $HOME/curso_ia/.env.credentials.
#   - No se imprime nunca PGPASSWORD.
#   - Un fallo se registra indicando claramente la fase que ha fallado.
# ─────────────────────────────────────────────────────────────────────────────

cat("\n╔════════════════════════════════════════════════════════════════╗\n")
cat("║     MASTER ORCHESTRATOR - YAHOO FINANCE FULL PIPELINE        ║\n")
cat("║              5 MODELOS + 10 ESTRATEGIAS                       ║\n")
cat("╚════════════════════════════════════════════════════════════════╝\n\n")
start_time <- Sys.time()

# ═════════════════════════════════════════════════════════════════════════════
# 1. CONFIGURACIÓN GENERAL
# ═════════════════════════════════════════════════════════════════════════════
cat("[SETUP] Inicializando configuración del pipeline...\n")
HOME_DIR <- Sys.getenv("HOME")
if (!nzchar(HOME_DIR)) stop("❌ ERROR: la variable de entorno HOME está vacía.")
BASE_CANDIDATE <- file.path(HOME_DIR, "curso_ia")
if (!dir.exists(BASE_CANDIDATE)) stop("❌ ERROR: no existe el proyecto: ", BASE_CANDIDATE)
BASE_DIR <- normalizePath(BASE_CANDIDATE, mustWork=TRUE)

config <- list(
  base_dir=BASE_DIR,
  script_dir=file.path(BASE_DIR,"src","r"),
  output_dir=file.path(BASE_DIR,"salidas","yfinance","r"),
  report_dir=file.path(BASE_DIR,"src","markdown_r"),
  log_dir=file.path(BASE_DIR,"salidas","yfinance","r","logs"),
  run_predictions=TRUE, run_simulations=TRUE, run_visualizations=TRUE,
  run_report=TRUE, run_top_picks=TRUE, skip_db_check=FALSE
)

# Creamos únicamente directorios de salida que ya forman parte de la arquitectura.
dir.create(config$output_dir,recursive=TRUE,showWarnings=FALSE)
dir.create(config$log_dir,recursive=TRUE,showWarnings=FALSE)
LOG_FILE <- file.path(config$log_dir,paste0("run_",format(Sys.time(),"%Y%m%d_%H%M%S"),".log"))

# Función común de logging: escribe simultáneamente en terminal y fichero.
log_msg <- function(msg,level="INFO"){
  x <- sprintf("[%s] %-7s %s",format(Sys.time(),"%Y-%m-%d %H:%M:%S"),level,msg)
  cat(x,"\n"); cat(x,"\n",file=LOG_FILE,append=TRUE)
}

# Estados: NA=no ejecutada, TRUE=correcta, FALSE=fallida.
phase_status <- list(training=NA,predictions=NA,simulations=NA,visualizations=NA,report=NA,top_picks=NA)

log_msg("════════════════════════ PIPELINE START ════════════════════════","START")
log_msg(paste("HOME.............:",HOME_DIR))
log_msg(paste("Proyecto.........:",config$base_dir))
log_msg(paste("Scripts R........:",config$script_dir))
log_msg(paste("Salidas..........:",config$output_dir))
log_msg(paste("Logs.............:",config$log_dir))
log_msg(paste("Log actual.......:",LOG_FILE))

# ═════════════════════════════════════════════════════════════════════════════
# 2. CREDENCIALES POSTGRESQL
# ═════════════════════════════════════════════════════════════════════════════
ENV_FILE <- file.path(config$base_dir,".env.credentials")
log_msg(paste("Leyendo credenciales:",ENV_FILE))
if (!file.exists(ENV_FILE)) stop("❌ ERROR: no existe .env.credentials: ",ENV_FILE)

# Eliminamos líneas vacías/comentarios y aceptamos tanto KEY=VALUE como export KEY=VALUE.
env_vars <- trimws(readLines(ENV_FILE,warn=FALSE,encoding="UTF-8"))
env_vars <- env_vars[nzchar(env_vars) & !grepl("^\\s*#",env_vars)]
env_vars <- sub("^\\s*export\\s+","",env_vars)
env_vars <- env_vars[grepl("=",env_vars,fixed=TRUE)]
env_keys <- trimws(sub("=.*$","",env_vars)); env_values <- trimws(sub("^[^=]*=","",env_vars))
env_values <- sub('^"(.*)"$',"\\1",env_values); env_values <- sub("^'(.*)'$","\\1",env_values)
env_list <- as.list(stats::setNames(env_values,env_keys))

# Estas cinco variables son obligatorias para PostgreSQL.
required_env <- c("PGHOST","PGPORT","PGDATABASE","PGUSER","PGPASSWORD")
missing_env <- required_env[!required_env %in% names(env_list)]
present_env <- intersect(required_env,names(env_list))
empty_env <- present_env[vapply(env_list[present_env],function(x) is.null(x)||is.na(x)||!nzchar(trimws(as.character(x))),logical(1))]
invalid_env <- unique(c(missing_env,empty_env))
if(length(invalid_env)>0) stop("❌ ERROR: variables ausentes/vacías en .env.credentials: ",paste(invalid_env,collapse=", "))

config$db_host <- env_list[["PGHOST"]]; config$db_port <- suppressWarnings(as.integer(env_list[["PGPORT"]]))
config$db_name <- env_list[["PGDATABASE"]]; config$db_user <- env_list[["PGUSER"]]; config$db_pass <- env_list[["PGPASSWORD"]]
if(is.na(config$db_port)) stop("❌ ERROR: PGPORT no es numérico: ",env_list[["PGPORT"]])

log_msg("✓ Credenciales cargadas correctamente.","SUCCESS")
log_msg(paste("PostgreSQL.......:",paste0(config$db_host,":",config$db_port)))
log_msg(paste("Base de datos....:",config$db_name))
log_msg(paste("Usuario..........:",config$db_user))
log_msg("Password.........: [OCULTA]")

# ═════════════════════════════════════════════════════════════════════════════
# 3. FUNCIONES AUXILIARES
# ═════════════════════════════════════════════════════════════════════════════

# Comprueba que el fichero realmente existe antes de intentar source().
validate_script <- function(path){
  if(!file.exists(path)){log_msg(paste("✗ SCRIPT NO ENCONTRADO:",path),"ERROR");stop("No existe script: ",path)}
  log_msg(paste("✓ Script localizado:",basename(path)),"CHECK"); invisible(TRUE)
}

# Ejecutor común: valida script, mide tiempo, captura errores y devuelve TRUE/FALSE.
run_phase_script <- function(script,label){
  validate_script(script); t0 <- Sys.time()
  log_msg(paste("▶ INICIANDO:",label),"START")
  log_msg(paste("  Script:",script))
  result <- tryCatch({
    source(script,local=new.env(parent=globalenv()))
    elapsed <- as.numeric(difftime(Sys.time(),t0,units="mins"))
    log_msg(sprintf("✓ FINALIZADO: %s | %.2f minutos",label,elapsed),"SUCCESS"); TRUE
  },error=function(e){
    elapsed <- as.numeric(difftime(Sys.time(),t0,units="mins"))
    log_msg(sprintf("✗ ERROR EN: %s | %.2f minutos",label,elapsed),"ERROR")
    log_msg(paste("  Motivo:",conditionMessage(e)),"ERROR"); FALSE
  })
  gc(verbose=FALSE); result
}

# ═════════════════════════════════════════════════════════════════════════════
# 4. VALIDACIÓN DE POSTGRESQL
# ═════════════════════════════════════════════════════════════════════════════
if(!config$skip_db_check){
  log_msg("════════ VALIDACIÓN POSTGRESQL ════════","PHASE"); con <- NULL
  tryCatch({
    if(!requireNamespace("DBI",quietly=TRUE)) stop("Falta el paquete R 'DBI'.")
    if(!requireNamespace("RPostgres",quietly=TRUE)) stop("Falta el paquete R 'RPostgres'.")
    log_msg("Intentando conexión PostgreSQL...")
    con <- DBI::dbConnect(RPostgres::Postgres(),host=config$db_host,port=config$db_port,dbname=config$db_name,user=config$db_user,password=config$db_pass,connect_timeout=10)
    log_msg("✓ Conexión PostgreSQL establecida.","SUCCESS")

    # De momento comprobamos las tablas fuente. Las tablas derivadas se revisarán
    # dentro de los scripts responsables de crearlas/recargarlas.
    tables <- DBI::dbGetQuery(con,"SELECT table_name FROM information_schema.tables WHERE table_schema='yahoo_finance' ORDER BY table_name")$table_name
    required_tables <- c("price_bar_daily","instrument_master")
    missing_tables <- setdiff(required_tables,tables)
    if(length(missing_tables)>0) stop("Faltan tablas fuente: ",paste(missing_tables,collapse=", "))
    log_msg("✓ Tablas fuente requeridas localizadas.","SUCCESS")

    row_count <- DBI::dbGetQuery(con,"SELECT COUNT(*) AS n FROM yahoo_finance.price_bar_daily")
    total_rows <- as.numeric(row_count$n[[1]])
    if(is.na(total_rows)||total_rows<=0) stop("yahoo_finance.price_bar_daily no contiene registros.")
    log_msg(paste("✓ price_bar_daily contiene",format(total_rows,big.mark=",",scientific=FALSE),"filas."),"SUCCESS")
  },error=function(e){
    log_msg(paste("✗ VALIDACIÓN POSTGRESQL FALLIDA:",conditionMessage(e)),"ERROR")
    stop("No se puede continuar sin una conexión/base de datos válida.")
  },finally={
    if(!is.null(con) && DBI::dbIsValid(con)){DBI::dbDisconnect(con);log_msg("✓ Conexión de validación PostgreSQL cerrada.","CHECK")}
  })
}else log_msg("⊘ Validación PostgreSQL desactivada por configuración.","WARNING")

# ═════════════════════════════════════════════════════════════════════════════
# FASE 1/6 - ENTRENAMIENTO DE LOS 5 MODELOS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 1/6 - TRAIN + STORE MODELS ════════","PHASE")
if(config$run_predictions){
  log_msg("Objetivo: entrenar 5 modelos con TODO el histórico.")
  log_msg("Destino esperado: trained_models + model_evaluation_metrics.")
  train_script <- file.path(config$script_dir,"train_and_store_models.R")
  phase_status$training <- run_phase_script(train_script,"Entrenamiento y almacenamiento de modelos")
}else{log_msg("⊘ Entrenamiento desactivado.","WARNING");phase_status$training <- NA}

# ═════════════════════════════════════════════════════════════════════════════
# FASE 2/6 - PREDICCIONES
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 2/6 - PREDICTIONS ════════","PHASE")
if(config$run_predictions && isTRUE(phase_status$training)){
  log_msg("Objetivo: cargar modelos almacenados y generar predicciones.")
  log_msg("Ventana histórica esperada: último año diario frente al valor real.")
  log_msg("Horizonte futuro esperado: siguientes 60 sesiones por instrumento.")
  log_msg("Destino esperado: TRUNCATE + recarga de predicted_models.")
  predict_script <- file.path(config$script_dir,"predict_from_stored_models.R")
  phase_status$predictions <- run_phase_script(predict_script,"Predicción desde modelos almacenados")
}else if(config$run_predictions){
  log_msg("⊘ PREDICCIONES OMITIDAS: el entrenamiento anterior no terminó correctamente.","ERROR")
  phase_status$predictions <- FALSE
}else phase_status$predictions <- NA

# ═════════════════════════════════════════════════════════════════════════════
# FASE 3/6 - SIMULACIÓN DE PORTFOLIOS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 3/6 - PORTFOLIO SIMULATIONS ════════","PHASE")
if(config$run_simulations && isTRUE(phase_status$predictions)){
  log_msg("Objetivo: construir portfolios utilizando predicted_models.")
  log_msg("Estrategias esperadas: 10.")
  log_msg("Destino esperado: TRUNCATE + recarga de portfolio_simulations.")
  sim_script <- file.path(config$script_dir,"build_portfolio_simulations.R")
  phase_status$simulations <- run_phase_script(sim_script,"Simulación de portfolios")
}else if(config$run_simulations){
  log_msg("⊘ SIMULACIONES OMITIDAS: no existen predicciones válidas de esta ejecución.","ERROR")
  phase_status$simulations <- FALSE
}else phase_status$simulations <- NA

# ═════════════════════════════════════════════════════════════════════════════
# FASE 4/6 - VISUALIZACIONES
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 4/6 - VISUALIZATIONS ════════","PHASE")
if(config$run_visualizations && isTRUE(phase_status$simulations)){
  log_msg("Objetivo: generar gráficos de las estrategias de portfolio.")
  log_msg("Incluye visualizaciones de predicción frente a valores reales.")
  viz_script <- file.path(config$script_dir,"portfolio_strategy_visualizations_10strategies.R")
  phase_status$visualizations <- run_phase_script(viz_script,"Visualizaciones de estrategias")
}else if(config$run_visualizations){
  log_msg("⊘ VISUALIZACIONES OMITIDAS: las simulaciones no terminaron correctamente.","ERROR")
  phase_status$visualizations <- FALSE
}else phase_status$visualizations <- NA

# ═════════════════════════════════════════════════════════════════════════════
# FASE 5/6 - INFORME COMERCIAL
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 5/6 - COMMERCIAL REPORT ════════","PHASE")
if(config$run_report && isTRUE(phase_status$visualizations)){
  report_template <- file.path(config$report_dir,"portfolio_commercial_report_complete_methodology.Rmd")
  log_msg(paste("Template:",report_template))
  log_msg("Formatos obligatorios: HTML + Word.")
  log_msg("Formato opcional: PDF, dependiente de LaTeX.")

  if(!file.exists(report_template)){log_msg("✗ Template Rmd no encontrado.","ERROR");phase_status$report <- FALSE
  }else if(!requireNamespace("rmarkdown",quietly=TRUE)){log_msg("✗ Falta el paquete R 'rmarkdown'.","ERROR");phase_status$report <- FALSE
  }else{
    report_start <- Sys.time(); stamp <- format(Sys.time(),"%Y%m%d_%H%M%S"); base_name <- paste0("portfolio_report_",stamp)
    formats <- list(html=list(fmt="html_document",ext="html",mandatory=TRUE),word=list(fmt="word_document",ext="docx",mandatory=TRUE),pdf=list(fmt="pdf_document",ext="pdf",mandatory=FALSE))
    succeeded <- character(0); failed <- character(0)

    for(nm in names(formats)){
      f <- formats[[nm]]; t0 <- Sys.time(); output_name <- paste0(base_name,".",f$ext)
      log_msg(paste("▶ Generando",toupper(nm),"->",output_name))
      ok <- tryCatch({
        rmarkdown::render(input=report_template,output_format=f$fmt,output_file=output_name,output_dir=config$output_dir,quiet=TRUE,envir=new.env(parent=globalenv()))
        log_msg(sprintf("✓ %s generado | %.1f segundos",toupper(nm),as.numeric(difftime(Sys.time(),t0,units="secs"))),"SUCCESS"); TRUE
      },error=function(e){
        level <- if(isTRUE(f$mandatory)) "ERROR" else "WARNING"
        log_msg(sprintf("✗ %s falló | %.1f segundos",toupper(nm),as.numeric(difftime(Sys.time(),t0,units="secs"))),level)
        log_msg(paste("  Motivo:",conditionMessage(e)),level); FALSE
      })
      if(ok) succeeded <- c(succeeded,nm) else failed <- c(failed,nm)
    }

    # HTML y WORD determinan el éxito de esta fase. PDF no bloquea el pipeline.
    phase_status$report <- all(c("html","word") %in% succeeded)
    log_msg(paste("Informes correctos:",if(length(succeeded)) paste(succeeded,collapse=", ") else "ninguno"))
    if(length(failed)) log_msg(paste("Informes fallidos:",paste(failed,collapse=", ")),"WARNING")
    log_msg(sprintf("Tiempo total informes: %.2f minutos",as.numeric(difftime(Sys.time(),report_start,units="mins"))))
    if(isTRUE(phase_status$report)) log_msg("✓ INFORME OK: HTML + Word generados correctamente.","SUCCESS") else log_msg("✗ INFORME KO: falta HTML y/o Word.","ERROR")
  }
}else if(config$run_report){
  log_msg("⊘ INFORME OMITIDO: las visualizaciones no terminaron correctamente.","ERROR")
  phase_status$report <- FALSE
}else phase_status$report <- NA

# ═════════════════════════════════════════════════════════════════════════════
# FASE 6/6 - TOP PICKS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 6/6 - TOP PICKS ════════","PHASE")
if(config$run_top_picks && isTRUE(phase_status$predictions)){
  log_msg("Objetivo: localizar activos rentables, seguros y con tendencia alcista.")
  log_msg("Salidas esperadas: PNG + HTML + Word + CSV.")
  tp_analysis <- file.path(config$script_dir,"top_picks_analysis.R")
  tp_render <- file.path(config$script_dir,"render_top_picks.R")
  tp_start <- Sys.time()

  phase_status$top_picks <- tryCatch({
    validate_script(tp_analysis); validate_script(tp_render)
    log_msg("▶ Ejecutando selección y análisis TOP PICKS...")
    source(tp_analysis,local=new.env(parent=globalenv()))
    log_msg("✓ Análisis TOP PICKS terminado.","SUCCESS")
    log_msg("▶ Generando gráficos/informes TOP PICKS...")
    source(tp_render,local=new.env(parent=globalenv()))
    log_msg(sprintf("✓ TOP PICKS terminado | %.2f minutos | %s",as.numeric(difftime(Sys.time(),tp_start,units="mins")),file.path(config$output_dir,"top_picks")),"SUCCESS")
    TRUE
  },error=function(e){
    log_msg(paste("✗ TOP PICKS FALLÓ:",conditionMessage(e)),"ERROR"); FALSE
  })
  gc(verbose=FALSE)
}else if(config$run_top_picks){
  log_msg("⊘ TOP PICKS OMITIDO: las predicciones no terminaron correctamente.","ERROR")
  phase_status$top_picks <- FALSE
}else phase_status$top_picks <- NA

# ═════════════════════════════════════════════════════════════════════════════
# RESUMEN FINAL
# ═════════════════════════════════════════════════════════════════════════════
total_minutes <- as.numeric(difftime(Sys.time(),start_time,units="mins"))
log_msg("════════════════════ RESUMEN FINAL ════════════════════","SUMMARY")

# Imprimimos todas las fases de forma compacta y legible.
for(nm in names(phase_status)){
  value <- phase_status[[nm]]
  symbol <- if(isTRUE(value)) "✓ OK" else if(isFALSE(value)) "✗ KO" else "⊘ NO EJECUTADA"
  log_msg(sprintf("%-16s : %s",toupper(nm),symbol),if(isFALSE(value)) "ERROR" else "SUMMARY")
}

log_msg(sprintf("Tiempo total......: %.2f minutos",total_minutes),"SUMMARY")
log_msg(paste("Directorio salida.:",config$output_dir),"SUMMARY")
log_msg(paste("Log...............:",LOG_FILE),"SUMMARY")

# Listamos algunos resultados reales, incluyendo subdirectorios.
generated_files <- list.files(config$output_dir,recursive=TRUE,full.names=FALSE)
if(length(generated_files)>0){
  log_msg(paste("Ficheros encontrados en salidas:",length(generated_files)),"SUMMARY")
  for(f in head(generated_files,20)) log_msg(paste("  •",f),"FILE")
  if(length(generated_files)>20) log_msg(paste("  ... y",length(generated_files)-20,"ficheros más."),"FILE")
}else log_msg("⚠ No se encontraron ficheros en el directorio de salida.","WARNING")

# Solo evaluamos las fases realmente ejecutadas.
executed <- unlist(phase_status); executed <- executed[!is.na(executed)]
all_ok <- length(executed)>0 && all(executed)

if(all_ok){
  log_msg("╔════════════════════════════════════════════════════════════╗","SUCCESS")
  log_msg("║ ✓ PIPELINE COMPLETADO CORRECTAMENTE                       ║","SUCCESS")
  log_msg("╚════════════════════════════════════════════════════════════╝","SUCCESS")
  cat("\n✓ Pipeline Yahoo Finance COMPLETADO correctamente.\n")
}else{
  failed <- names(phase_status)[vapply(phase_status,isFALSE,logical(1))]
  log_msg(paste("✗ PIPELINE FINALIZADO CON ERRORES | Fases KO:",paste(failed,collapse=", ")),"ERROR")
  cat("\n✗ Pipeline finalizado con errores. Revisa el log.\n")
}

cat("  Tiempo total :",sprintf("%.2f",total_minutes),"minutos\n")
cat("  Salidas      :",config$output_dir,"\n")
cat("  Log          :",LOG_FILE,"\n\n")

# Fundamental para el .sh: si falla alguna fase, R devuelve código != 0.
# Gracias a 'set -euo pipefail', ejecutar_yfinance_completo.sh también quedará en error.
if(!all_ok && !interactive()) quit(status=1)