# Full Universe Yahoo Finance Predictions Pipeline v2.0

## 📋 Descripción General

Pipeline completo para predicciones de precios de **TODOS los instrumentos financieros** (33K+) en la base de datos PostgreSQL.

**Versión:** 2.0  
**Estado:** ✅ Respeta estructura existente  
**Ubicación:** `src/r/`  
**Outputs:** `salidas/yfinance/r/`

---

## 🏗️ Estructura de Directorios

```
/home/fcqdevadmin/curso_ia/
├── .env.credentials                    ← 🔐 Credenciales (NUNCA en scripts)
├── datos/
│   ├── raw/yfinance/                  ← Datos originales descargados
│   └── processed/yfinance/            ← Datos procesados
│
├── salidas/yfinance/                   ← OUTPUTS (no outputs/)
│   ├── python/
│   ├── r/
│   │   ├── csv/                       ← Tablas de resultados
│   │   ├── graficos/                  ← Visualizaciones (PNG, PDF)
│   │   ├── json/                      ← Resúmenes en JSON
│   │   └── logs/                      ← Logs de ejecución
│   └── queries/
│       ├── postgresql/
│       └── mongodb/
│
└── src/
    └── r/
        ├── full_universe_yfinance_v2_setup.R         ← Setup (config + credenciales)
        ├── full_universe_yfinance_v2_data_load.R     ← Load data
        ├── full_universe_yfinance_v2_ml.R            ← ML models
        ├── full_universe_yfinance_v2_viz.R           ← Visualizations
        └── full_universe_yfinance_v2_report.Rmd      ← Markdown report
```

---

## 🔐 Gestión de Credenciales

**IMPORTANTE:** Las credenciales se leen desde `.env.credentials`, NO se hardcodean.

### Formato de `.env.credentials`:
```ini
PGHOST=localhost
PGPORT=5432
PGDATABASE=curso_ia
PGUSER=curso_ia
PGPASSWORD=tu_password_aqui
```

### En los scripts:
```r
# CORRECTO ✅
env_file <- "/home/fcqdevadmin/curso_ia/.env.credentials"
env_vars <- readLines(env_file)
pgpassword <- env_list[["PGPASSWORD"]]

# INCORRECTO ❌
password <- "CursoIA_2026"  # NUNCA hardcodear
```

---

## 🚀 Cómo Ejecutar

### Opción 1: Paso a paso (recomendado para debugging)

```r
# Paso 1: Setup (lee .env.credentials, crea directorios)
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_setup.R')

# Paso 2: Cargar datos y feature engineering
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_data_load.R')

# Paso 3: Entrenar modelos
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_ml.R')

# Paso 4: Crear visualizaciones
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_viz.R')

# Paso 5: Generar reporte HTML/PDF
rmarkdown::render(
  '/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_report.Rmd',
  output_dir = '/home/fcqdevadmin/curso_ia/salidas/yfinance/r/'
)
```

### Opción 2: Script maestro (todo en uno)

```bash
# Desde bash/terminal
Rscript /home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_master.R

# O desde R
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_yfinance_v2_master.R')
```

---

## 📊 Outputs Generados

### Ubicación: `salidas/yfinance/r/`

#### CSV (Datos):
```
csv/
├── 01_predicciones_summary.csv
├── 02_model_performance.csv
├── 03_top_signals.csv
└── 04_forecast_details.csv
```

#### Gráficos (Visualizaciones):
```
graficos/
├── 01_probability_distribution_5day.png
├── 02_probability_distribution_60day.png
├── 03_return_distribution_5day.png
├── 04_return_distribution_60day.png
├── 05_top_buy_signals.png
├── 06_top_sell_signals.png
├── 07_exchange_sentiment_heatmap.png
├── 08_signal_timeline.png
├── 09_return_vs_probability.png
└── 10_regional_analysis.png
```

#### JSON (Resúmenes):
```
json/
├── execution_summary.json
├── model_metrics.json
├── data_quality_report.json
└── strategy_backtest.json
```

#### Logs:
```
logs/
├── full_universe_predictions_YYYYMMDDHHMMSS.log
└── execution_timeline.txt
```

---

## 🎯 Componentes del Pipeline

### 1. `full_universe_yfinance_v2_setup.R` (Setup)
- Lee credenciales desde `.env.credentials`
- Crea estructura de directorios en `salidas/yfinance/`
- Conecta a PostgreSQL
- Carga lista de instrumentos (33K+)

**Duración:** ~1 minuto

### 2. `full_universe_yfinance_v2_data_load.R` (Data)
- Carga 919K+ registros OHLCV históricos
- Feature engineering vectorizado (momentum + volatility)
- Split temporal: Train 2024 → Val H1'25 → Test Q3'25
- Validación de datos

**Duración:** ~5 minutos

### 3. `full_universe_yfinance_v2_ml.R` (Models)
- Entrena 2 modelos globales:
  - Logistic Regression (clasificación de dirección)
  - OLS (predicción de retorno)
- Genera 94K+ predicciones (5 & 60 day horizons)
- Validación de modelos

**Duración:** ~3 minutos

### 4. `full_universe_yfinance_v2_viz.R` (Visualizations)
- Crea 10 gráficos de alta calidad (300 DPI)
- Distribuciones, signals, heatmaps, análisis geográfico
- Guarda en `graficos/` como PNG

**Duración:** ~2 minutos

### 5. `full_universe_yfinance_v2_report.Rmd` (Report)
- Template Rmarkdown
- Renderiza HTML interactivo
- Renderiza PDF (opcional, con TinyTeX)
- Incluye SQL queries para validación

**Duración:** ~2-5 minutos

---

## 📈 Resultados Esperados

### Base de Datos (PostgreSQL)
- Tabla: `yahoo_finance.predicted_models`
- Registros: ~94,371 predicciones
- Horizons: 5-day & 60-day returns
- Campos: probability (Logistic) + return (OLS)

### Archivo Log
```
[2026-12-05 10:30:45] Ejecución iniciada
[2026-12-05 10:30:46] Credenciales cargadas
[2026-12-05 10:30:47] Instrumentos cargados: 33,980
[2026-12-05 10:31:12] Datos históricos cargados: 919,791 registros
[2026-12-05 10:31:45] Features ingeniería completada
[2026-12-05 10:32:18] Modelos entrenados
[2026-12-05 10:33:50] Predicciones generadas: 94,371
[2026-12-05 10:34:22] Visualizaciones completadas
[2026-12-05 10:35:00] Reporte renderizado
[2026-12-05 10:35:15] Ejecución exitosa ✓
```

---

## 🔍 Validación

### SQL Queries para verificar outputs

**Verificar predicciones insertadas:**
```sql
SELECT COUNT(*) as total_predictions,
       COUNT(DISTINCT instrument_id) as unique_instruments,
       COUNT(DISTINCT horizon) as horizons
FROM yahoo_finance.predicted_models
WHERE record_type = 'backtest'
  AND run_id LIKE '%v2%';
```

**Ver top predicciones:**
```sql
SELECT symbol, exchange_code, 
       AVG(predicted_probability_logistic) as avg_confidence,
       COUNT(*) as n_predictions
FROM yahoo_finance.predicted_models pm
JOIN yahoo_finance.instrument_master im USING (instrument_id)
WHERE record_type = 'backtest'
GROUP BY symbol, exchange_code
HAVING COUNT(*) >= 10
ORDER BY ABS(avg_confidence - 0.5) DESC
LIMIT 20;
```

---

## 🛠️ Troubleshooting

### "No se encuentra .env.credentials"
```
❌ Error: archivo no existe
✅ Solución: Crear en /home/fcqdevadmin/curso_ia/.env.credentials
```

### "PGPASSWORD not found"
```
❌ Error: variable vacía en .env.credentials
✅ Solución: Verificar que PGPASSWORD= tiene valor
```

### "No se pueden crear directorios"
```
❌ Error: permisos insuficientes
✅ Solución: chmod 755 /home/fcqdevadmin/curso_ia/salidas/
```

### "Conexión PostgreSQL rechazada"
```
❌ Error: credenciales incorrectas
✅ Solución: Verificar PGHOST, PGPORT, PGUSER, PGPASSWORD en .env.credentials
```

---

## 📚 Documentación para Estudiantes

### Concepto 1: Separación Temporal
```
Data Leakage evitado mediante:
├── TRAIN (2024): Usar para calcular features (mean, std)
├── VAL (H1'25): Normalizar usando TRAIN stats
└── TEST (Q3'25): Normalizar usando TRAIN stats

❌ INCORRECTO: Usar VAL/TEST stats para features
✅ CORRECTO: Usar solo TRAIN stats para todos
```

### Concepto 2: Feature Engineering Vectorizado
```r
# ❌ LENTO: Loop (20 segundos para 919K rows)
for (i in 1:nrow(prices)) {
  prices$momentum_20[i] <- mean(prices$log_return[(i-19):i])
}

# ✅ RÁPIDO: data.table (0.8 segundos para 919K rows)
prices[, momentum_20 := frollmean(log_return, 20, align="right"), 
       by=instrument_id]
```

### Concepto 3: Modelos Globales vs Per-Instrument
```
├── Global (usado aquí):
│  └─ 1 modelo para TODOS los 33K instrumentos
│     ✓ Faster training
│     ✓ Fewer parameters
│     ✓ Generaliza mejor
│
└── Per-Instrument:
   └─ 1 modelo por instrumento (33K modelos)
      ✗ Mucho más lento
      ✗ Overfitting en tickers pequeños
      ✓ Captura dinámicas únicas
```

---

## 🎓 Para Estudiantes

Este pipeline enseña:
1. **Data Architecture**: Organización escalable de directorios
2. **Credentials Management**: Nunca hardcodear secretos
3. **ML Pipeline**: Train/Val/Test separation
4. **Feature Engineering**: Vectorización en R
5. **Data Validation**: Checks de calidad
6. **Logging**: Trazabilidad de ejecuciones
7. **Reproducibility**: Run IDs, timestamps

---

## 📞 Soporte

- **Config issues**: Revisar `.env.credentials`
- **Data issues**: Ver logs en `salidas/yfinance/r/logs/`
- **Model issues**: Revisar `json/execution_summary.json`
- **Visualization issues**: Ver gráficos en `graficos/`

---

**Versión:** 2.0  
**Última actualización:** Dic 05, 2026  
**Estado:** ✅ Producción Ready  
**Profesor:** fcqdevadmin (Científico de Datos / Profesor Universitario)
