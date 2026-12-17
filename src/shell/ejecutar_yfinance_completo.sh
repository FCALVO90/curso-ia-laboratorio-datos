#!/usr/bin/env bash
# =====================================================================
# EJECUCIÓN COMPLETA PIPELINE YAHOO FINANCE (5 modelos + 10 estrategias)
# =====================================================================
#
# Lanza el orquestador R, que ejecuta en secuencia:
#   1. Entrenamiento (5 modelos, todo el histórico) -> guarda los modelos en
#                                    trained_models + carga model_evaluation_metrics
#   2. Predicción con los modelos guardados -> TRUNCATE + recarga de predicted_models
#                                    (último año diario vs real + 60 sesiones siguientes)
#   3. Simulación de portfolios   -> lee predicted_models, elige los mejores instrumentos,
#                                    TRUNCATE + recarga de portfolio_simulations (10 estrategias)
#   4. Gráficos de estrategias    -> salidas/yfinance/r/graficos/ (incluye predicho vs real)
#   5. Informe comercial          -> salidas/yfinance/r/ (HTML + Word, PDF si LaTeX)
#   6. Top picks (rentables, seguros y al alza)
#                                 -> salidas/yfinance/r/top_picks/ (29 PNG + HTML/Word + CSV)
#
# Uso:
#   bash src/shell/ejecutar_yfinance_completo.sh
#   nohup bash src/shell/ejecutar_yfinance_completo.sh &   # en segundo plano
#
# Logs: salidas/logs/yfinance/v4_full/<RUN_TAG>/
# =====================================================================

set -euo pipefail

BASE="$HOME/curso_ia"
RUN_TAG="${PIPELINE_RUN_TAG:-$(date +%Y%m%d_%H%M%S)}"
LOG_DIR="$BASE/salidas/logs/yfinance/v4_full/$RUN_TAG"
LOG="$LOG_DIR/00_master_pipeline.log"

cd "$BASE"
mkdir -p "$LOG_DIR"

# Configuración V4 autosuficiente. El shell no depende del estado previo de la
# terminal y fuerza explícitamente el universo completo.
export PIPELINE_CURRENCIES="EUR,USD,GBP"
export PIPELINE_BASE_CURRENCY="EUR"
export PIPELINE_FX_ENABLED="true"
export PIPELINE_FX_FORECAST_MODE="zero"
export PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN="0.40"
export PIPELINE_RUN_TAG="$RUN_TAG"
export PIPELINE_RUN_LOG_DIR="$LOG_DIR"
unset PIPELINE_MAX_INSTRUMENTS

{
  echo "=============================================================================="
  echo "YAHOO FINANCE PIPELINE V4 - FULL UNIVERSE"
  echo "=============================================================================="
  echo "Inicio                         : $(date --iso-8601=seconds)"
  echo "Proyecto                       : $BASE"
  echo "Run tag                        : $RUN_TAG"
  echo "Log dir                        : $LOG_DIR"
  echo "Currencies                     : $PIPELINE_CURRENCIES"
  echo "Base currency                  : $PIPELINE_BASE_CURRENCY"
  echo "FX enabled                     : $PIPELINE_FX_ENABLED"
  echo "FX forecast mode               : $PIPELINE_FX_FORECAST_MODE"
  echo "Max abs realized log-return    : $PORTFOLIO_MAX_ABS_REALIZED_LOG_RETURN"
  echo "Max instruments                : ALL"
  echo "=============================================================================="
} | tee -a "$LOG"

# For first deployment use PIPELINE_PREFLIGHT_ONLY=1 bash src/shell/ejecutar_yfinance_completo.sh
# R master will parse all required children and exit before connecting to PostgreSQL.
echo "[TRACE] $(date --iso-8601=seconds) | R master start | preflight_only=${PIPELINE_PREFLIGHT_ONLY:-0}" | tee -a "$LOG"
Rscript src/r/run_full_universe_enhanced.R 2>&1 | tee -a "$LOG"
echo "[TRACE] $(date --iso-8601=seconds) | R master finished successfully" | tee -a "$LOG"

{
  echo "=============================================================================="
  echo "Fin                            : $(date --iso-8601=seconds)"
  echo "Estado                         : OK"
  echo "Log maestro                    : $LOG"
  echo "=============================================================================="
} | tee -a "$LOG"
