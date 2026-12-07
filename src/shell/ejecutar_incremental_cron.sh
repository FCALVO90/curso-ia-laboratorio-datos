#!/usr/bin/env bash

# ==============================================================================
# LANZADOR CRON PARA LA CARGA INCREMENTAL DE YAHOO FINANCE
# ==============================================================================
#
# Este script:
#   1. Configura rutas absolutas.
#   2. Evita dos ejecuciones simultáneas mediante flock.
#   3. Comprueba que existen Python y el incremental.
#   4. Ejecuta el incremental con el mes correspondiente a la fecha actual.
#   5. Guarda stdout y stderr en un archivo de log.
#   6. Registra fecha de inicio, fecha de fin y código de salida.
#
# No instala paquetes, no borra datos y no recrea tablas.
# ==============================================================================

set -u

# ------------------------------------------------------------------------------
# CONFIGURACIÓN DE RUTAS
# ------------------------------------------------------------------------------

PROJECT_DIR="/home/ces/curso_ia"
PYTHON_BIN="/home/ces/anaconda3/bin/python"
PYTHON_SCRIPT="${PROJECT_DIR}/src/python/IncrementalLOAD____HistorYfinanceMARKETS.py"

LOG_FILE="${PROJECT_DIR}/h6_yfinance_incremental_cron.log"
LOCK_FILE="/tmp/curso_ia_yfinance_incremental.lock"

# ------------------------------------------------------------------------------
# PARÁMETROS CONTROLADOS
# ------------------------------------------------------------------------------
#
# Empezamos con un solo worker para reducir la presión contra Yahoo Finance.
# La carga incremental queda restringida a los cinco instrumentos anómalos.
#
# El incremental debe omitir instrumentos sin carga inicial.
# ------------------------------------------------------------------------------

export YF_INCREMENTAL_LIMIT=0
export YF_INCREMENTAL_SYMBOLS=AMFN,GRML,ABVX,GPUS,ASST
export YF_INCREMENTAL_WORKERS=1
export YF_INCREMENTAL_BATCH_SIZE=5
export YF_INCREMENTAL_RETRIES=1
export YF_INCREMENTAL_PAUSE=10

# Cron tiene un entorno más reducido que la terminal interactiva.
export PATH="/home/ces/anaconda3/bin:/usr/local/bin:/usr/bin:/bin"

# ------------------------------------------------------------------------------
# FUNCIONES DE LOG
# ------------------------------------------------------------------------------

log() {
    printf '[%s] [%s] %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S %Z')" \
        "$1" \
        "$2" >> "$LOG_FILE"
}

# ------------------------------------------------------------------------------
# COMPROBACIONES PREVIAS
# ------------------------------------------------------------------------------

log "INICIO" "Arranca el lanzador incremental"

if [[ ! -x "$PYTHON_BIN" ]]; then
    log "ERROR" "Python no existe o no es ejecutable: $PYTHON_BIN"
    exit 1
fi

if [[ ! -f "$PYTHON_SCRIPT" ]]; then
    log "ERROR" "No existe el script incremental: $PYTHON_SCRIPT"
    exit 1
fi

if [[ ! -d "$PROJECT_DIR" ]]; then
    log "ERROR" "No existe el proyecto: $PROJECT_DIR"
    exit 1
fi

# ------------------------------------------------------------------------------
# BLOQUEO CONTRA EJECUCIONES SOLAPADAS
# ------------------------------------------------------------------------------
#
# flock -n no espera:
#   - si obtiene el bloqueo, ejecuta la carga;
#   - si otra carga ya está activa, termina sin lanzar una segunda.
# ------------------------------------------------------------------------------

exec 9>"$LOCK_FILE"

if ! flock -n 9; then
    log "OMITIDO" "Ya existe otra ejecución incremental activa"
    exit 0
fi

# ------------------------------------------------------------------------------
# EJECUCIÓN
# ------------------------------------------------------------------------------

cd "$PROJECT_DIR" || {
    log "ERROR" "No se pudo acceder a $PROJECT_DIR"
    exit 1
}

FECHA_EJECUCION="$(date '+%Y%m%d')"

log "CONFIG" "Fecha objetivo: $FECHA_EJECUCION"
log "CONFIG" "Python: $PYTHON_BIN"
log "CONFIG" "Programa: $PYTHON_SCRIPT"
log "CONFIG" "Workers: $YF_INCREMENTAL_WORKERS"
log "CONFIG" "Batch size: $YF_INCREMENTAL_BATCH_SIZE"
log "EJECUCIÓN" "Comienza la carga incremental"

"$PYTHON_BIN" "$PYTHON_SCRIPT" "$FECHA_EJECUCION" >> "$LOG_FILE" 2>&1
RC=$?

# ------------------------------------------------------------------------------
# RESULTADO
# ------------------------------------------------------------------------------

if [[ "$RC" -eq 0 ]]; then
    log "OK" "Carga incremental finalizada correctamente"
else
    log "ERROR" "La carga incremental terminó con código $RC"
fi

log "FIN" "Finaliza el lanzador incremental"
printf '\n' >> "$LOG_FILE"

exit "$RC"
