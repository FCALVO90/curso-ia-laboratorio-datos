# Yahoo Finance Full Universe Pipeline - Quick Reference

**Last Updated:** 2026-12-05  
**Pipeline Version:** 2.0 (Enhanced 5 Models)  
**Status:** ✅ All scripts repaired and compliant with structure

---

## 📋 What Each Script Does

### 1️⃣ **full_universe_predictions_enhanced_5models.R**
**Carga las 3 tablas PostgreSQL**

```
├─ INPUT:   PostgreSQL tables
│           • yahoo_finance.price_bar_daily (919K+ OHLCV records)
│           • yahoo_finance.instrument_master (33K+ equities)
│
├─ PROCESS: 5 ML Models
│           • GLM (Logistic Regression)
│           • OLS (Linear Regression)
│           • Random Forest
│           • XGBoost
│           • Neural Network
│
└─ OUTPUT:  2 PostgreSQL Tables (TRUNCATED & RELOADED in ONE transaction)
            • yahoo_finance.predicted_models (~220K rows: backtest + forecast, 6 models)
            • yahoo_finance.model_evaluation_metrics
```

**Execution Time:** ~10 minutes  
**When to Run:** After every retraining cycle  
**How to Run:**
```r
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_predictions_enhanced_5models.R')
```

**Key Metrics:**
- Instruments: ~18.5K active equities with enough history
- Horizons: 5 and 60 sessions

---

### 1b **build_portfolio_simulations.R**
**Simula las 10 estrategias con las predicciones ya guardadas**

```
├─ INPUT:   yahoo_finance.predicted_models (backtest, ensemble) + price_bar_daily (volatility 60d)
└─ OUTPUT:  yahoo_finance.portfolio_simulations (TRUNCATE + reload, one transaction)
```

**Execution Time:** ~1 minute (no retraining needed to change a strategy)  
**How to Run:**
```r
source('/home/fcqdevadmin/curso_ia/src/r/build_portfolio_simulations.R')
```

---

### 2️⃣ **portfolio_strategy_visualizations_10strategies.R**
**Genera 8 gráficos PNG en salidas/yfinance/r/graficos/**

```
├─ INPUT:   PostgreSQL table
│           • yahoo_finance.portfolio_simulations
│
├─ PROCESS: Create 8 publication-quality PNG charts
│           • 300 DPI resolution
│           • 16x10 inch size
│           • Professional color scheme
│
└─ OUTPUT:  PNG Files in salidas/yfinance/r/graficos/
            • P01_portfolio_returns_by_strategy.png
            • P02_risk_return_profile.png
            • P03_holdings_distribution.png
            • P04_top_holdings_by_strategy.png
            • P05_probability_up_by_strategy.png
            • P06_concentration_analysis.png
            • P07_sector_allocation.png
            • P08_strategy_comparison_matrix.png
```

**Execution Time:** ~3 minutes  
**When to Run:** After predictions complete  
**How to Run:**
```r
source('/home/fcqdevadmin/curso_ia/src/r/portfolio_strategy_visualizations_10strategies.R')
```

**Chart Details:**
- Each chart optimized for printing (300 DPI)
- Color palette: Professional viridis + custom theme
- Titles/axes: Spanish language labels

---

### 3️⃣ **run_full_universe_enhanced.R** (ORCHESTRATOR)
**Ejecuta TODO en secuencia**

```
PHASE 1: Predictions (~10 min)
├─ Full universe model training
└─ predicted_models + model_evaluation_metrics truncated and reloaded

PHASE 2: Portfolio simulations (~1 min)
└─ portfolio_simulations truncated and reloaded from the stored predictions

PHASE 3: Visualizations (3 min)
├─ 8 PNG charts generated
└─ Saved to salidas/yfinance/r/graficos/

PHASE 4: Report Rendering (~4 min)
├─ HTML / Word (/ PDF if LaTeX works) report generated
└─ Saved to salidas/yfinance/r/

PHASE 5: Top picks (~1 min)
├─ Most profitable, safest, rising assets (25 PNG charts + CSV)
└─ HTML/Word report saved to salidas/yfinance/r/top_picks/

TOTAL TIME: ~20 minutes
```

**Execution Time:** ~20 minutes (end-to-end)  
**When to Run:** When you want complete pipeline execution  
**How to Run:**
```bash
bash /home/fcqdevadmin/curso_ia/src/shell/ejecutar_yfinance_completo.sh
```

**Features:**
- Error handling: Continues even if one phase fails
- Logging: All output to `salidas/yfinance/r/logs/`
- Validation: DB connection check before starting
- Timing: Reports execution time per phase

---

## 📂 Directory Structure (RESPETADA)

```
curso_ia/
├── .env.credentials          ← 🔐 Database credentials (NEVER hardcoded)
│   ├── PGHOST=localhost
│   ├── PGPORT=5432
│   ├── PGDATABASE=curso_ia
│   ├── PGUSER=curso_ia
│   └── PGPASSWORD=CursoIA_2026
│
├── datos/
│   ├── raw/yfinance/        ← Original OHLCV data (919K+ records)
│   └── processed/yfinance/  ← Processed data
│
├── salidas/yfinance/        ← OUTPUTS LOCATION ✓
│   └── r/
│       ├── csv/             ← Results tables (from predictions)
│       ├── graficos/        ← 8 PNG charts (300 DPI) ✓
│       ├── json/            ← JSON metrics summaries
│       └── logs/            ← Execution logs ✓
│
└── src/r/
    ├── full_universe_predictions_enhanced_5models.R         ✓
    ├── portfolio_strategy_visualizations_10strategies.R     ✓
    ├── run_full_universe_enhanced.R                         ✓
    └── [other scripts]
```

---

## 🔐 Credentials Management

**CRITICAL:** All 3 scripts now read credentials from `.env.credentials`:

```r
# How it works in each script:
env_file <- file.path(base_dir, ".env.credentials")
env_vars <- readLines(env_file)
env_list <- as.list(setNames(
  sub("^[^=]*=", "", env_vars),
  sub("=.*", "", env_vars)
))

con <- DBI::dbConnect(
  RPostgres::Postgres(),
  host = env_list[["PGHOST"]],
  port = as.integer(env_list[["PGPORT"]]),
  dbname = env_list[["PGDATABASE"]],
  user = env_list[["PGUSER"]],
  password = env_list[["PGPASSWORD"]]
)
```

**Verification:**
```bash
# Check credentials file exists
ls -la /home/fcqdevadmin/curso_ia/.env.credentials

# Check format (should contain 5 KEY=value lines)
cat /home/fcqdevadmin/curso_ia/.env.credentials
```

---

## 🚀 Execution Workflow

### Option 1: Full Pipeline (Recommended)
```r
# Runs all 3 phases: predictions → visualizations → report
source('/home/fcqdevadmin/curso_ia/src/r/run_full_universe_enhanced.R')
```

### Option 2: Individual Components
```r
# Only predictions (predicted_models + model_evaluation_metrics)
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_predictions_enhanced_5models.R')

# Only visualizations (8 PNG charts)
source('/home/fcqdevadmin/curso_ia/src/r/portfolio_strategy_visualizations_10strategies.R')
```

### Option 3: Command Line (Unix/Linux)
```bash
# Run orchestrator from shell
Rscript /home/fcqdevadmin/curso_ia/src/r/run_full_universe_enhanced.R
```

---

## ✅ Pre-Execution Checklist

Before running any script:

- [ ] `.env.credentials` file exists: `ls -la /home/fcqdevadmin/curso_ia/.env.credentials`
- [ ] PostgreSQL running: `psql -h localhost -U curso_ia -d curso_ia -c "SELECT version()"`
- [ ] Database tables exist: Check `price_bar_daily` has data
- [ ] Directory structure exists: `ls -la /home/fcqdevadmin/curso_ia/salidas/yfinance/r/`
- [ ] No hardcoded passwords in scripts: `grep -r "CursoIA_2026" src/r/ | grep -v README | grep -v ".md"`

---

## 📊 Expected Outputs

### After full_universe_predictions_enhanced_5models.R:
```
PostgreSQL Tables:
├── yahoo_finance.predicted_models         (94,371 rows)
├── yahoo_finance.model_evaluation_metrics (100 rows)
└── yahoo_finance.portfolio_simulations    (3,500+ rows)
```

### After portfolio_strategy_visualizations_10strategies.R:
```
salidas/yfinance/r/graficos/:
├── P01_portfolio_returns_by_strategy.png
├── P02_risk_return_profile.png
├── P03_holdings_distribution.png
├── P04_top_holdings_by_strategy.png
├── P05_probability_up_by_strategy.png
├── P06_concentration_analysis.png
├── P07_sector_allocation.png
└── P08_strategy_comparison_matrix.png
```

### After run_full_universe_enhanced.R:
```
salidas/yfinance/r/:
├── csv/        (prediction results)
├── graficos/   (8 PNG files)
├── json/       (metrics summaries)
└── logs/       (execution.log file)
```

---

## 🎓 Key Pedagogical Concepts

### For Your Students:

1. **Never Hardcode Credentials**
   - All secrets go in `.env.credentials`
   - Scripts read from environment, not embedded
   - Security best practice for production systems

2. **Respect Directory Structure**
   - `datos/` → Original + processed data
   - `salidas/` → All outputs (never create new dirs)
   - `src/` → Source code organized by language
   - Consistent structure enables collaboration

3. **Modular Pipeline Design**
   - Each script has single responsibility
   - Components can run independently
   - Orchestrator coordinates everything
   - Easy to test and debug each phase

4. **Logging & Auditing**
   - All execution logged to `salidas/yfinance/r/logs/`
   - Timestamps on all outputs
   - Traceable for reproducibility & debugging

5. **Data Pipeline Best Practices**
   - Train/Val/Test separation (temporal splits)
   - Feature engineering vectorized (data.table)
   - Multiple model comparison + selection
   - Portfolio strategies evaluated separately

---

## 🔧 Troubleshooting

### "❌ .env.credentials not found"
```bash
# Check file exists and is readable
ls -la /home/fcqdevadmin/curso_ia/.env.credentials
# If missing, create it with correct credentials
```

### PostgreSQL Connection Error
```bash
# Test connection
psql -h localhost -U curso_ia -d curso_ia -c "SELECT COUNT(*) FROM yahoo_finance.price_bar_daily"

# If fails, check:
# 1. PostgreSQL is running: service postgresql status
# 2. Credentials in .env.credentials are correct
# 3. Database exists: psql -l | grep curso_ia
```

### "No portfolio data found"
```r
# Check if predictions table has data
dbGetQuery(con, "SELECT COUNT(*) FROM yahoo_finance.predicted_models")

# If 0 rows, run predictions first:
source('full_universe_predictions_enhanced_5models.R')
```

### Output Directory Not Created
```r
# Check salidas/yfinance/r exists
dir.exists('/home/fcqdevadmin/curso_ia/salidas/yfinance/r/')

# If not, create manually
dir.create('/home/fcqdevadmin/curso_ia/salidas/yfinance/r/graficos', recursive=TRUE)
```

---

## 📈 Performance Benchmarks

| Component | Time | Records | Output |
|-----------|------|---------|--------|
| Predictions | 12 min | 919K OHLCV → 94K pred | 3 tables |
| Visualizations | 3 min | 94K pred → 8 charts | 8 PNG (300 DPI) |
| Report | 3 min | Charts + metrics | HTML |
| **Total** | **~18 min** | - | Complete |

---

## 📞 Contact & Support

For issues or questions:
1. Check `salidas/yfinance/r/logs/` for execution details
2. Verify `.env.credentials` is properly configured
3. Test PostgreSQL connection independently
4. Review this Quick Reference for common issues

---

**Made with ❤️ for Data Science Education**  
Pipeline v2.0 | Respecting Directory Structure | Secure Credentials
