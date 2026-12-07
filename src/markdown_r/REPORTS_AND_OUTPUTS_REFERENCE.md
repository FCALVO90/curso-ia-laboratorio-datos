# Yahoo Finance Pipeline - Reports & Outputs Reference

**Last Updated:** 2026-12-05  
**Pipeline Version:** 2.0 (Complete with Reports)  
**Status:** ✅ All reports integrated and compliant

---

## 📋 Complete Pipeline Overview

The Yahoo Finance portfolio optimization system generates **data, visualizations, and commercial reports** in a fully integrated pipeline.

### Full Data Flow
```
PHASE 1: Predictions (12 min)
→ PostgreSQL: 94K predictions in 3 tables

PHASE 2: Visualizations (3 min)
→ 8 PNG charts (300 DPI) in salidas/yfinance/r/graficos/

PHASE 3: Reports (3 min)
→ HTML + Word + PDF in salidas/yfinance/r/
```

---

## 🎯 Reports Generation

### R Markdown Template

**File:** `portfolio_commercial_report_complete_methodology.Rmd`  
**Location:** `src/markdown_r/`  
**Size:** 19.4 KB | 596 lines  
**Status:** ✅ Repaired with .env.credentials + 3 output formats

**Key Features:**
- Credentials read from `.env.credentials` (never hardcoded)
- 3 output formats: HTML, Word, PDF
- Professional styling with TOC
- Embedded SQL queries
- 8 visualizations embedded
- Executive summary + methodology
- Complete architecture documentation

---

### Report Rendering Script

**File:** `render_reports.R`  
**Location:** `src/r/`  
**Size:** 7.8 KB  
**Status:** ✅ Created and ready to use

**Purpose:** Independently render all 3 report formats

**Features:**
1. Reads credentials from `.env.credentials`
2. Verifies R Markdown template exists
3. Renders HTML (always works)
4. Renders Word (requires pandoc)
5. Renders PDF (requires xelatex)
6. Saves timestamped files to `salidas/yfinance/r/`
7. Generates summary with file sizes

**How to Use:**
```r
source('/home/fcqdevadmin/curso_ia/src/r/render_reports.R')
```

**Output:**
- `portfolio_report_YYYYMMDD_HHMMSS.html` (2-5 MB, interactive)
- `portfolio_report_YYYYMMDD_HHMMSS.docx` (500 KB - 1 MB, editable)
- `portfolio_report_YYYYMMDD_HHMMSS.pdf` (500 KB - 2 MB, printable)

---

## 📊 Report Content & Structure

### Sections in Report
1. **Executive Summary** - 3-layer architecture overview
2. **Data Layer** - Python + yfinance pipeline
3. **ML Layer** - 5 models + feature engineering
4. **Portfolio Layer** - 10 strategies analysis
5. **Visualizations** - 8 embedded PNG charts
6. **Methodology** - Complete technical details
7. **Conclusions** - Recommendations by investor profile
8. **SQL Queries** - Validation and reproducibility

---

## 🚀 Execution Workflows

### Option 1: Render Reports ONLY
```r
source('/home/fcqdevadmin/curso_ia/src/r/render_reports.R')
```
**Use When:** Predictions already in PostgreSQL  
**Time:** 3-5 minutes  
**Output:** 3 files in `salidas/yfinance/r/`

---

### Option 2: Full Pipeline (All Phases)
```r
source('/home/fcqdevadmin/curso_ia/src/r/run_full_universe_enhanced.R')
```
**Use When:** Complete end-to-end execution  
**Time:** ~20 minutes total

**Phases:**
1. Predictions (12 min) → PostgreSQL tables
2. Visualizations (3 min) → 8 PNG charts
3. Reports (3 min) → HTML + Word + PDF

---

### Option 3: Individual Components
```r
# Just predictions
source('/home/fcqdevadmin/curso_ia/src/r/full_universe_predictions_enhanced_5models.R')

# Just visualizations
source('/home/fcqdevadmin/curso_ia/src/r/portfolio_strategy_visualizations_10strategies.R')

# Just reports
source('/home/fcqdevadmin/curso_ia/src/r/render_reports.R')
```

---

## 📂 Output Directory Structure

```
salidas/yfinance/r/
├── csv/                           ← Prediction results
├── graficos/                      ← 8 PNG visualizations (300 DPI)
├── json/                          ← Metrics summaries
├── logs/                          ← Execution logs
│
└── REPORTS 📋 (Timestamped)
    ├── portfolio_report_YYYYMMDD_HHMMSS.html
    ├── portfolio_report_YYYYMMDD_HHMMSS.docx
    └── portfolio_report_YYYYMMDD_HHMMSS.pdf
```

---

## 🔐 Security & Best Practices

✅ **Credentials:** Never hardcoded (all read from `.env.credentials`)  
✅ **Structure:** Respects existing directories (datos/, src/, salidas/)  
✅ **Error Handling:** Graceful degradation, detailed logging  
✅ **Modularity:** Each component independent and testable

---

## ✨ Dependencies

### For HTML Reports (Required)
- R packages: rmarkdown, knitr (included)
- No system dependencies

### For Word Reports (Recommended)
```bash
apt-get install pandoc
```

### For PDF Reports (Optional)
```bash
apt-get install texlive-xetex
```

---

## 🎯 Quick Start

```r
# Full pipeline
source('/home/fcqdevadmin/curso_ia/src/r/run_full_universe_enhanced.R')

# Just reports
source('/home/fcqdevadmin/curso_ia/src/r/render_reports.R')

# View outputs
list.files('/home/fcqdevadmin/curso_ia/salidas/yfinance/r/')
```

---

## 📖 Usage Examples

### For Students
```r
source('/home/fcqdevadmin/curso_ia/src/r/run_full_universe_enhanced.R')
```

### For Stakeholders
```r
# Generate fresh reports
source('/home/fcqdevadmin/curso_ia/src/r/render_reports.R')

# Share the files:
# - .html for interactive viewing
# - .docx for editing with Word
# - .pdf for printing
```

---

**Made with ❤️ for Data Science Education**  
Pipeline v2.0 | Complete with Reports | Secure Credentials
