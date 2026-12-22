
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
.audit_trace_file <- "run_full_universe_enhanced.R"
.audit_trace("START",paste("pid",Sys.getpid(),"cwd",getwd()))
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
#   5. TOP PICKS -> rentables + seguros + tendencia alcista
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
  log_dir=Sys.getenv(
    "PIPELINE_RUN_LOG_DIR",
    file.path(BASE_DIR,"salidas","logs","yfinance","v4_full",format(Sys.time(),"%Y%m%d_%H%M%S"))
  ),
  run_predictions=TRUE, run_simulations=TRUE, run_visualizations=TRUE,
  run_top_picks=TRUE, skip_db_check=FALSE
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
phase_status <- list(
  training=NA,
  fx_training=NA,
  predictions=NA,
  fx_walkforward=NA,
  simulations=NA,
  visualizations=NA,
  investment_simulations=NA,
  top_picks=NA
)

log_msg("════════════════════════ PIPELINE START ════════════════════════","START")
log_msg(paste("HOME.............:",HOME_DIR))
log_msg(paste("Proyecto.........:",config$base_dir))
log_msg(paste("Scripts R........:",config$script_dir))
log_msg(paste("Salidas..........:",config$output_dir))
log_msg(paste("Logs.............:",config$log_dir))
log_msg(paste("Log actual.......:",LOG_FILE))
log_msg(paste("Currencies.......:",Sys.getenv("PIPELINE_CURRENCIES","<NOT SET>")))
log_msg(paste("Base currency....:",Sys.getenv("PIPELINE_BASE_CURRENCY","<NOT SET>")))
log_msg(paste("FX enabled.......:",Sys.getenv("PIPELINE_FX_ENABLED","<NOT SET>")))
log_msg(paste("FX forecast mode.:",Sys.getenv("PIPELINE_FX_FORECAST_MODE","<NOT SET>")))
log_msg(paste("Realized quality.:",Sys.getenv("PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN","<NOT SET>")))
log_msg(paste("Max instruments..:",Sys.getenv("PIPELINE_MAX_INSTRUMENTS","ALL")))

required_v4_environment <- c(
  PIPELINE_CURRENCIES="EUR,USD,GBP",
  PIPELINE_BASE_CURRENCY="EUR",
  PIPELINE_FX_ENABLED="true",
  PIPELINE_FX_FORECAST_MODE="zero",
  PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN="0.40"
)

for(environment_name in names(required_v4_environment)){
  actual_value <- Sys.getenv(environment_name,"")
  expected_value <- required_v4_environment[[environment_name]]
  if(!identical(tolower(actual_value),tolower(expected_value))){
    stop(
      "Invalid V4 environment: ",environment_name,
      " | expected=",expected_value,
      " | actual=",if(nzchar(actual_value)) actual_value else "<EMPTY>"
    )
  }
}

if(nzchar(Sys.getenv("PIPELINE_MAX_INSTRUMENTS",""))){
  stop("PIPELINE_MAX_INSTRUMENTS must be unset for the full-universe parent run")
}

log_msg("✓ V4 environment validated | full universe | FX ZERO | base EUR | realized-quality 0.40","CHECK")

# PRE-FLIGHT: verify that all known R children can be parsed before any DB writes.
# This is a syntax/dependency gate, not a guarantee of runtime compatibility.
required_r_children <- c(
  "pipeline_common.R", "train_and_store_models.R",
  "predict_from_stored_models.R", "build_portfolio_simulations.R",
  "portfolio_strategy_visualizations_10strategies.R",
  "pred_vs_actual_plots.R", "top_picks_analysis.R", "render_top_picks.R",
  "render_reports.R", "train_and_store_fx_models.R"
)
preflight_started <- Sys.time()
log_msg(sprintf("[PREFLIGHT] Starting syntax inspection of %d R children",length(required_r_children)),"CHECK")
for (child_index in seq_along(required_r_children)) {
  child <- required_r_children[[child_index]]
  log_msg(sprintf("[PREFLIGHT] %02d/%02d | checking %s",child_index,length(required_r_children),child),"CHECK")
  child_path <- file.path(config$script_dir, child)
  if (!file.exists(child_path)) stop("[PREFLIGHT] Missing R child: ", child_path)
  child_size <- file.info(child_path)$size
  log_msg(sprintf("[PREFLIGHT] File exists | bytes=%s | path=%s",child_size,child_path),"CHECK")
  child_started <- Sys.time()
  tryCatch(parse(file=child_path, keep.source=FALSE),
           error=function(e) stop("[PREFLIGHT] R syntax error in ",child,": ",conditionMessage(e)))
  log_msg(sprintf("[PREFLIGHT] OK | %s | %.3fs",child,as.numeric(difftime(Sys.time(),child_started,units="secs"))),"CHECK")
}
log_msg(sprintf("[PREFLIGHT] All %d children parsed in %.2fs",length(required_r_children),as.numeric(difftime(Sys.time(),preflight_started,units="secs"))),"CHECK")
# Opt-in dry-run for first restoration; stops before connecting or changing PostgreSQL.
if (identical(Sys.getenv("PIPELINE_PREFLIGHT_ONLY","0"),"1")) {
  log_msg("[PREFLIGHT] Completed. No database changes made.","CHECK")
  quit(save="no",status=0L)
}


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
# Ejecutor común:
# - valida que el script exista
# - ejecuta cada fase en un proceso R independiente
# - evita compartir conexiones/objetos externos entre fases
# - conserva stdout/stderr en la consola del orquestador
# - mide tiempo y devuelve TRUE/FALSE según el exit status
run_phase_script <- function(script, label) {

  validate_script(script)
  t0 <- Sys.time()

  log_msg(paste("▶ INICIANDO:", label), "START")
  log_msg(paste("  Script:", script))

  result <- tryCatch({

    rscript_bin <- file.path(R.home("bin"), "Rscript")

    status <- system2(
      command = rscript_bin,
      args = script,
      stdout = "",
      stderr = ""
    )

    elapsed <- as.numeric(
      difftime(Sys.time(), t0, units = "mins")
    )

    if (is.null(status) || identical(as.integer(status), 0L)) {

      log_msg(
        sprintf(
          "✓ FINALIZADO: %s | %.2f minutos",
          label,
          elapsed
        ),
        "SUCCESS"
      )

      TRUE

    } else {

      log_msg(
        sprintf(
          "✗ ERROR EN: %s | %.2f minutos | exit_status=%s",
          label,
          elapsed,
          as.character(status)
        ),
        "ERROR"
      )

      FALSE
    }

  }, error = function(e) {

    elapsed <- as.numeric(
      difftime(Sys.time(), t0, units = "mins")
    )

    log_msg(
      sprintf(
        "✗ ERROR EN: %s | %.2f minutos",
        label,
        elapsed
      ),
      "ERROR"
    )

    log_msg(
      paste("  Motivo:", conditionMessage(e)),
      "ERROR"
    )

    FALSE
  })

  gc(verbose = FALSE)

  result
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
# FASE 1/5 - ENTRENAMIENTO DE LOS 5 MODELOS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 1/5 - TRAIN + STORE MODELS ════════","PHASE")
if(config$run_predictions){
  log_msg("Objetivo: entrenar 5 modelos con TODO el histórico.")
  log_msg("Destino esperado: trained_models + model_evaluation_metrics.")
  train_script <- file.path(config$script_dir,"train_and_store_models.R")
  phase_status$training <- run_phase_script(train_script,"Entrenamiento y almacenamiento de modelos")
}else{log_msg("⊘ Entrenamiento desactivado.","WARNING");phase_status$training <- NA}

# ============================================================================
# FASE 1B - ENTRENAMIENTO Y ALMACENAMIENTO DE MODELOS FX
# ============================================================================
log_msg("════════ FASE 1B - TRAIN + STORE FX MODELS ════════","PHASE")

if(
  config$run_predictions &&
  isTRUE(phase_status$training)
){
  log_msg("Objetivo: entrenar y almacenar los modelos de divisa a partir de fx_rates.")
  log_msg("Destinos esperados: fx_trained_models + fx_model_evaluation_metrics.")

  fx_train_script <- file.path(
    config$script_dir,
    "train_and_store_fx_models.R"
  )

  phase_status$fx_training <- run_phase_script(
    fx_train_script,
    "Entrenamiento y almacenamiento de modelos FX"
  )

}else if(config$run_predictions){

  log_msg(
    "⊘ ENTRENAMIENTO FX OMITIDO: el entrenamiento MARKET anterior no terminó correctamente.",
    "ERROR"
  )

  phase_status$fx_training <- FALSE

}else{

  phase_status$fx_training <- NA
}
# ═════════════════════════════════════════════════════════════════════════════
# FASE 2/5 - PREDICCIONES
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 2/5 - PREDICTIONS ════════","PHASE")
if(config$run_predictions && isTRUE(phase_status$training)){
  log_msg("Objetivo: cargar modelos almacenados y generar predicciones.")
  log_msg("Ventana histórica esperada: último año diario frente al valor real.")
  log_msg("Horizonte futuro esperado: siguientes 60 sesiones por instrumento.")
  log_msg("Destino esperado: TRUNCATE + recarga de predicted_models.")
  predict_script <- file.path(config$script_dir,"predict_from_stored_models.R")
  phase_status$predictions <- run_phase_script(predict_script,"Predicción desde modelos almacenados")
}else if(config$run_predictions){
  log_msg(
  "⊘ PREDICCIONES OMITIDAS: MARKET o FX training no terminaron correctamente.",
  "ERROR"
)
  phase_status$predictions <- FALSE
}else phase_status$predictions <- NA

# ============================================================================
# FASE 2B - VALIDACION WALK-FORWARD FX
# ============================================================================
log_msg("════════ FASE 2B - FX WALK-FORWARD VALIDATION ════════","PHASE")

if(
  config$run_predictions &&
  isTRUE(phase_status$fx_training) &&
  isTRUE(phase_status$predictions)
){

  log_msg("Objetivo: validar fuera de muestra los modelos FX.")
  log_msg("Destinos esperados: fx_walkforward_predictions + fx_walkforward_model_metrics.")

  fx_walkforward_script <- file.path(
    config$script_dir,
    "validate_fx_walkforward.R"
  )

Sys.setenv(
  FX_WF_CURRENCIES="USD,GBP",
  FX_WF_HORIZONS="5,60",
  FX_WF_MODELS="zero,ols,rf,xgb,nn,ensemble",
  FX_WF_FOLDS="250",
  FX_WF_STEP_SESSIONS="5",
  FX_WF_MIN_TRAIN_ROWS="2000",
  FX_WF_RF_TREES="100",
  FX_WF_XGB_ROUNDS="150",
  FX_WF_NN_SIZE="6",
  FX_WF_NN_MAXIT="100",
  FX_WF_SEED="42",
  FX_WF_WRITE_LEGACY="false"
)

  phase_status$fx_walkforward <- run_phase_script(
    fx_walkforward_script,
    "Validacion walk-forward FX"
  )

}else if(config$run_predictions){

  log_msg(
    "⊘ FX WALK-FORWARD OMITIDO: FX training o predictions no terminaron correctamente.",
    "ERROR"
  )

  phase_status$fx_walkforward <- FALSE

}else{

  phase_status$fx_walkforward <- NA
}

# ═════════════════════════════════════════════════════════════════════════════
# FASE 3/5 - SIMULACIÓN DE PORTFOLIOS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 3/5 - PORTFOLIO SIMULATIONS ════════","PHASE")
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
# FASE 4/5 - VISUALIZACIONES
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 4/5 - VISUALIZATIONS ════════","PHASE")
if(config$run_visualizations && isTRUE(phase_status$simulations)){
  log_msg("Objetivo: generar gráficos de las estrategias de portfolio.")
  log_msg("Incluye visualizaciones de predicción frente a valores reales.")
  viz_script <- file.path(config$script_dir,"portfolio_strategy_visualizations_10strategies.R")
  phase_status$visualizations <- run_phase_script(viz_script,"Visualizaciones de estrategias")
}else if(config$run_visualizations){
  log_msg("⊘ VISUALIZACIONES OMITIDAS: las simulaciones no terminaron correctamente.","ERROR")
  phase_status$visualizations <- FALSE
}else phase_status$visualizations <- NA

# ============================================================================
# INVESTMENT SIMULATIONS
# MARKET + FX -> investment_simulations -> investment_simulation_summary
# Debe completarse antes de TOP PICKS.
# ============================================================================
log_msg("════════ INVESTMENT SIMULATIONS ════════","PHASE")

if(
  config$run_top_picks &&
  isTRUE(phase_status$predictions) &&
  isTRUE(phase_status$fx_walkforward)
){

  investment_script <- file.path(
    config$script_dir,
    "build_investment_simulations.R"
  )

  validate_script(investment_script)

  # Obtenemos exclusivamente el run_id más reciente de forecasts.
  # Este mismo run_id se transmite al constructor de simulaciones.
  con_investment <- NULL

  current_investment_run_id <- tryCatch({

    con_investment <- DBI::dbConnect(
      RPostgres::Postgres(),
      host=config$db_host,
      port=config$db_port,
      dbname=config$db_name,
      user=config$db_user,
      password=config$db_pass,
      connect_timeout=10
    )

    run_info <- DBI::dbGetQuery(
      con_investment,
      "
      SELECT
          run_id,
          MAX(as_of_date) AS as_of_date,
          COUNT(*) AS forecast_rows,
          COUNT(DISTINCT instrument_id) AS instruments
      FROM yahoo_finance.current_market_forecasts
      GROUP BY run_id
      ORDER BY
          MAX(as_of_date) DESC,
          run_id DESC
      LIMIT 1
      "
    )

    if(!nrow(run_info))
      stop("current_market_forecasts does not contain a forecast run")

    selected_run_id <- as.character(run_info$run_id[[1]])

    if(!nzchar(selected_run_id))
      stop("Forecast run_id is empty")

    log_msg(
      paste(
        "Investment run seleccionado:",
        selected_run_id,
        "| as_of=",
        as.character(run_info$as_of_date[[1]]),
        "| forecasts=",
        format(
          as.numeric(run_info$forecast_rows[[1]]),
          big.mark=",",
          scientific=FALSE
        ),
        "| instruments=",
        format(
          as.numeric(run_info$instruments[[1]]),
          big.mark=",",
          scientific=FALSE
        )
      ),
      "CHECK"
    )

    selected_run_id

  }, finally={

    if(
      !is.null(con_investment) &&
      DBI::dbIsValid(con_investment)
    ){
      DBI::dbDisconnect(con_investment)
    }

  })

  # build_investment_simulations.R ya soporta esta variable.
  Sys.setenv(
    INVESTMENT_RUN_ID=current_investment_run_id
  )

  phase_status$investment_simulations <- run_phase_script(
    investment_script,
    paste0(
      "Simulaciones de inversión | run_id=",
      current_investment_run_id
    )
  )

}else if(config$run_top_picks){

  log_msg(
    "⊘ INVESTMENT SIMULATIONS OMITIDAS: predictions o FX walk-forward no terminaron correctamente.",
    "ERROR"
  )

  phase_status$investment_simulations <- FALSE

}else{

  phase_status$investment_simulations <- NA
}

# ═════════════════════════════════════════════════════════════════════════════
# FASE 5/5 - TOP PICKS
# ═════════════════════════════════════════════════════════════════════════════
log_msg("════════ FASE 5/5 - TOP PICKS ════════","PHASE")
if(
  config$run_top_picks &&
  isTRUE(phase_status$predictions) &&
  isTRUE(phase_status$investment_simulations)
){
  log_msg("Objetivo: localizar activos rentables, seguros y con tendencia alcista.")
  log_msg("Salidas esperadas: PNG + HTML + Word + CSV.")
  tp_analysis <- file.path(config$script_dir,"top_picks_analysis.R")
  tp_render <- file.path(config$script_dir,"render_top_picks.R")
  tp_start <- Sys.time()

  phase_status$top_picks <- tryCatch({
    validate_script(tp_analysis)
    validate_script(tp_render)

    log_msg("▶ Ejecutando selección y análisis TOP PICKS...")
    source(tp_analysis,local=new.env(parent=globalenv()))
    log_msg("✓ Análisis TOP PICKS terminado.","SUCCESS")

    log_msg("▶ Generando gráficos/informes TOP PICKS...")
    source(tp_render,local=new.env(parent=globalenv()))

    log_msg(
      sprintf(
        "✓ TOP PICKS terminado | %.2f minutos | %s",
        as.numeric(difftime(Sys.time(),tp_start,units="mins")),
        file.path(config$output_dir,"top_picks")
      ),
      "SUCCESS"
    )

    TRUE

  },error=function(e){

    log_msg(
      paste("✗ TOP PICKS FALLÓ:",conditionMessage(e)),
      "ERROR"
    )

    FALSE
  })

  gc(verbose=FALSE)

}else if(config$run_top_picks){

  log_msg(
    "⊘ TOP PICKS OMITIDO: predictions o investment simulations no terminaron correctamente.",
    "ERROR"
  )

  phase_status$top_picks <- FALSE

}else{

  phase_status$top_picks <- NA
}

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
