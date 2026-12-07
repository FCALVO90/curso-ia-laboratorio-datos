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
# Logs: salidas/yfinance/r/logs/
# =====================================================================

set -euo pipefail

BASE="$HOME/curso_ia"
LOG_DIR="$BASE/salidas/yfinance/r/logs"

cd "$BASE"
mkdir -p "$LOG_DIR"

LOG="$LOG_DIR/shell_$(date +%Y%m%d_%H%M%S).log"

echo "Inicio: $(date)" | tee -a "$LOG"
Rscript src/r/run_full_universe_enhanced.R 2>&1 | tee -a "$LOG"
echo "Fin: $(date)" | tee -a "$LOG"
