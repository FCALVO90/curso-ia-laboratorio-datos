# ============================================================================
# RENDER PORTFOLIO REPORTS - HTML, WORD, PDF
# Generates commercial reports from R Markdown template
# Outputs to: salidas/yfinance/r/
# ============================================================================

library(rmarkdown)
library(DBI)
library(RPostgres)

message("╔════════════════════════════════════════════════════════════════╗")
message("║   RENDER PORTFOLIO REPORTS (HTML + WORD + PDF)                 ║")
message("║   Template: portfolio_commercial_report_complete_methodology   ║")
message("╚════════════════════════════════════════════════════════════════╝")

# ============================================================================
# SETUP
# ============================================================================

# Configuration
# Portable project discovery: no hard-coded username or machine path.
# Priority: explicit PROJECT_BASE_DIR, current working directory, then ~/curso_ia.
# Never print credentials in diagnostic output.
base_candidates <- unique(c(Sys.getenv("PROJECT_BASE_DIR", ""), getwd(), file.path(Sys.getenv("HOME"), "curso_ia")))
base_candidates <- base_candidates[nzchar(base_candidates)]
valid_base <- vapply(base_candidates, function(x) file.exists(file.path(x, ".env.credentials")), logical(1))
if (!any(valid_base)) stop("[SETUP] .env.credentials not found in: ", paste(base_candidates, collapse=" | "))
base_dir <- normalizePath(base_candidates[which(valid_base)[1L]], mustWork=TRUE)
message(sprintf("[SETUP][%s] Project root: %s",format(Sys.time(),"%Y-%m-%d %H:%M:%S"),base_dir))
env_file <- file.path(base_dir, ".env.credentials")

if (!file.exists(env_file)) {
  stop("❌ .env.credentials not found at ", env_file)
}

# Read credentials
env_vars <- readLines(env_file)
env_list <- as.list(setNames(
  sub("^[^=]*=", "", env_vars),
  sub("=.*", "", env_vars)
))

# Paths
template_file <- file.path(base_dir, "src/markdown_r", 
                          "portfolio_commercial_report_complete_methodology.Rmd")
output_dir <- file.path(base_dir, "salidas/yfinance/r")

if (!dir.exists(output_dir)) {
  dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
}

# Generate timestamp for report filenames
timestamp <- format(Sys.time(), "%Y%m%d_%H%M%S")
report_base <- file.path(output_dir, 
                        paste0("portfolio_report_", timestamp))

message("\n✓ Configuration:")
message("  Base Dir: ", base_dir)
message("  Template: ", basename(template_file))
message("  Output Dir: ", output_dir)
message("  Timestamp: ", timestamp)

# ============================================================================
# VERIFY TEMPLATE
# ============================================================================

if (!file.exists(template_file)) {
  stop("❌ Template not found at ", template_file)
}
message("\n✓ Template found")

# ============================================================================
# RENDER REPORTS
# ============================================================================

message("\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
message("RENDERING REPORTS")
message("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n")

# Track results
render_results <- list()

# 1. HTML Report
message("[1/3] Rendering HTML report...")
html_start <- Sys.time()
html_file <- paste0(report_base, ".html")

tryCatch({
  rmarkdown::render(
    template_file,
    output_format = "html_document",
    output_file = html_file,
    quiet = TRUE,
    envir = new.env()
  )
  
  html_time <- difftime(Sys.time(), html_start, units = "secs")
  message("   ✓ HTML generated: ", basename(html_file))
  message("   ⏱️ Time: ", format(html_time, digits=2), "s")
  message("   📊 Size: ", format(file.size(html_file)/1024/1024, digits=2), " MB")
  
  render_results$html <- list(
    file = html_file,
    status = "✓ SUCCESS",
    time = html_time,
    size = file.size(html_file)
  )
  
}, error = function(e) {
  html_time <- difftime(Sys.time(), html_start, units = "secs")
  message("   ✗ FAILED: ", conditionMessage(e))
  
  render_results$html <- list(
    file = html_file,
    status = "✗ FAILED",
    error = conditionMessage(e),
    time = html_time
  )
  
  warning("HTML rendering failed but continuing...")
})

# 2. Word Report
message("\n[2/3] Rendering Word report...")
word_start <- Sys.time()
word_file <- paste0(report_base, ".docx")

tryCatch({
  rmarkdown::render(
    template_file,
    output_format = "word_document",
    output_file = word_file,
    quiet = TRUE,
    envir = new.env()
  )
  
  word_time <- difftime(Sys.time(), word_start, units = "secs")
  message("   ✓ Word generated: ", basename(word_file))
  message("   ⏱️ Time: ", format(word_time, digits=2), "s")
  message("   📊 Size: ", format(file.size(word_file)/1024, digits=2), " KB")
  
  render_results$word <- list(
    file = word_file,
    status = "✓ SUCCESS",
    time = word_time,
    size = file.size(word_file)
  )
  
}, error = function(e) {
  word_time <- difftime(Sys.time(), word_start, units = "secs")
  message("   ✗ FAILED: ", conditionMessage(e))
  message("   📌 Note: Word requires pandoc. Install: apt-get install pandoc")
  
  render_results$word <- list(
    file = word_file,
    status = "✗ FAILED",
    error = conditionMessage(e),
    time = word_time
  )
  
  warning("Word rendering failed but continuing...")
})

# 3. PDF Report
message("\n[3/3] Rendering PDF report...")
pdf_start <- Sys.time()
pdf_file <- paste0(report_base, ".pdf")

tryCatch({
  # Check if tinytex/xelatex available
  tex_check <- system("which xelatex", ignore.stdout = TRUE, ignore.stderr = TRUE)
  
  if (tex_check != 0) {
    message("   ⚠️ Warning: xelatex not found (required for PDF)")
    message("   📌 Install: apt-get install texlive-xetex")
    message("   ⏭️ Skipping PDF generation...")
    
    render_results$pdf <- list(
      file = pdf_file,
      status = "⏭️ SKIPPED",
      reason = "xelatex not installed",
      install = "apt-get install texlive-xetex"
    )
  } else {
    rmarkdown::render(
      template_file,
      output_format = "pdf_document",
      output_file = pdf_file,
      quiet = TRUE,
      envir = new.env()
    )
    
    pdf_time <- difftime(Sys.time(), pdf_start, units = "secs")
    message("   ✓ PDF generated: ", basename(pdf_file))
    message("   ⏱️ Time: ", format(pdf_time, digits=2), "s")
    message("   📊 Size: ", format(file.size(pdf_file)/1024, digits=2), " KB")
    
    render_results$pdf <- list(
      file = pdf_file,
      status = "✓ SUCCESS",
      time = pdf_time,
      size = file.size(pdf_file)
    )
  }
  
}, error = function(e) {
  pdf_time <- difftime(Sys.time(), pdf_start, units = "secs")
  message("   ✗ FAILED: ", conditionMessage(e))
  
  render_results$pdf <- list(
    file = pdf_file,
    status = "✗ FAILED",
    error = conditionMessage(e),
    time = pdf_time
  )
  
  warning("PDF rendering failed but continuing...")
})

# ============================================================================
# SUMMARY
# ============================================================================

message("\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
message("RENDERING SUMMARY")
message("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n")

# Summary table
summary_df <- data.frame(
  Format = c("HTML", "Word", "PDF"),
  Status = c(
    render_results$html$status,
    render_results$word$status,
    render_results$pdf$status
  ),
  File = c(
    basename(render_results$html$file),
    basename(render_results$word$file),
    basename(render_results$pdf$file)
  ),
  stringsAsFactors = FALSE
)

print(summary_df, row.names = FALSE)

message("\n📂 Output Directory: ", output_dir)
message("\n📋 Generated Files:")

files_created <- list.files(output_dir, 
                           pattern = paste0("portfolio_report_", 
                                          format(Sys.time(), "%Y%m%d")),
                           full.names = FALSE)

for (f in sort(files_created)) {
  fsize <- file.size(file.path(output_dir, f))
  if (fsize > 1024*1024) {
    size_str <- format(fsize/1024/1024, digits=2)
    unit_str <- "MB"
  } else if (fsize > 1024) {
    size_str <- format(fsize/1024, digits=2)
    unit_str <- "KB"
  } else {
    size_str <- format(fsize, digits=0)
    unit_str <- "bytes"
  }
  
  message("   ✓ ", f, " (", size_str, " ", unit_str, ")")
}

message("\n╔════════════════════════════════════════════════════════════════╗")
message("║ ✓ REPORT RENDERING COMPLETE                                  ║")
message("╚════════════════════════════════════════════════════════════════╝\n")

message("📖 NEXT STEPS:")
message("   1. Open HTML report in browser:")
message("      open ", render_results$html$file)
message("   2. Share Word/PDF with stakeholders")
message("   3. Update reports by re-running this script\n")

invisible(render_results)
