# =============================================================================
# V4 FX FORECAST MODE
# =============================================================================
# Este modulo separa dos usos distintos del FX:
#
# 1. BACKTEST / EVALUACION REALIZADA
#    Usa el FX realmente observado entre la fecha inicial y la fecha final.
#
# 2. FORECAST / SELECCION FUTURA
#    Usa una hipotesis explicita y auditable para el FX futuro.
#
# Tras la validacion walk-forward, el modo operativo recomendado es "zero":
# no se atribuye retorno FX esperado porque los modelos H5/H60 no demostraron
# una mejora estable frente al benchmark neutral.
#
# IMPORTANTE:
# - zero NO significa que no exista riesgo de divisa.
# - zero significa que no existe evidencia suficiente para predecir su retorno.
# - el backtest sigue incorporando el efecto FX realmente observado.
# =============================================================================

fx_forecast_mode <- tolower(trimws(Sys.getenv("PIPELINE_FX_FORECAST_MODE", "zero")))
fx_forecast_allowed_modes <- c("zero", "disabled")

if (!fx_forecast_mode %in% fx_forecast_allowed_modes) {
  stop(
    "PIPELINE_FX_FORECAST_MODE must be one of: ",
    paste(fx_forecast_allowed_modes, collapse = ", ")
  )
}

# Devuelve el retorno FX previsto para cada fila.
# En V4 solo se admite el benchmark neutral validado: 0.
get_predicted_fx_return <- function(currency_code, horizon_sessions = NA_integer_) {
  currencies <- toupper(trimws(as.character(currency_code)))
  horizons <- rep_len(as.integer(horizon_sessions), length(currencies))

  invalid_currency <- is.na(currencies) | !grepl("^[A-Z]{3}$", currencies)
  if (any(invalid_currency)) {
    stop("get_predicted_fx_return(): invalid currency codes")
  }

  if (fx_forecast_mode == "disabled") {
    return(rep(NA_real_, length(currencies)))
  }

  # EUR y divisas extranjeras reciben 0 como retorno FX esperado.
  # Para divisas extranjeras sigue existiendo exposicion y riesgo FX.
  result <- rep(0, length(currencies))
  attr(result, "mode") <- fx_forecast_mode
  attr(result, "horizons") <- horizons
  result
}

# Combina el retorno previsto del activo en moneda local con el retorno FX
# previsto desde la perspectiva de la moneda base.
calculate_predicted_base_return <- function(
  predicted_return_local,
  currency_code,
  horizon_sessions = NA_integer_
) {
  local_return <- as.numeric(predicted_return_local)
  fx_return <- get_predicted_fx_return(currency_code, horizon_sessions)

  # Guardamos explícitamente la moneda base configurada antes de construir
  # cualquier columna con el mismo nombre.
  base_currency_value <- toupper(
    trimws(
      as.character(base_currency)
    )
  )

  if (
    length(base_currency_value) != 1L ||
    is.na(base_currency_value) ||
    !grepl("^[A-Z]{3}$", base_currency_value)
  ) {
    stop(
      "calculate_predicted_base_return(): invalid base_currency"
    )
  }

  if (length(local_return) != length(fx_return)) {
    stop("calculate_predicted_base_return(): incompatible vector lengths")
  }

  predicted_return_base <- rep(NA_real_, length(local_return))
  valid <- is.finite(local_return) & is.finite(fx_return)

  predicted_return_base[valid] <-
    (1 + local_return[valid]) * (1 + fx_return[valid]) - 1

  data.table::data.table(
    predicted_return_local = local_return,
    predicted_fx_return = fx_return,
    predicted_return_base = predicted_return_base,

    # Moneda en la que se expresa predicted_return_base.
    base_currency = rep(
      base_currency_value,
      length(local_return)
    ),

    fx_forecast_mode = fx_forecast_mode,
    fx_forecast_available = FALSE,

    # Existe exposición FX cuando la moneda del instrumento es distinta
    # de la moneda base, aunque el retorno FX previsto sea neutral.
    fx_exposure_present =
      toupper(trimws(as.character(currency_code))) != base_currency_value
  )
}

# Aplica el modo V4 a una data.table sin perder la columna local original.
apply_fx_forecast_mode <- function(
  data,
  local_return_col,
  currency_col = "currency_code",
  horizon_col = "horizon_sessions",
  output_prefix = "predicted"
) {
  x <- data.table::as.data.table(data.table::copy(data))
  required <- c(local_return_col, currency_col)
  missing <- setdiff(required, names(x))

  if (length(missing)) {
    stop("apply_fx_forecast_mode(): missing columns: ", paste(missing, collapse = ", "))
  }

  horizons <- if (horizon_col %in% names(x)) {
    x[[horizon_col]]
  } else {
    rep(NA_integer_, nrow(x))
  }

  calculated <- calculate_predicted_base_return(
    predicted_return_local = x[[local_return_col]],
    currency_code = x[[currency_col]],
    horizon_sessions = horizons
  )

  data.table::set(x, j = paste0(output_prefix, "_return_local"),
                  value = calculated$predicted_return_local)
  data.table::set(x, j = paste0(output_prefix, "_fx_return"),
                  value = calculated$predicted_fx_return)
  data.table::set(x, j = paste0(output_prefix, "_return_base"),
                  value = calculated$predicted_return_base)

  # Moneda de referencia del retorno previsto combinado.
  data.table::set(x, j = "base_currency",
                  value = calculated$base_currency)

  data.table::set(x, j = "fx_forecast_mode",
                  value = calculated$fx_forecast_mode)
  data.table::set(x, j = "fx_forecast_available",
                  value = calculated$fx_forecast_available)
  data.table::set(x, j = "fx_exposure_present",
                  value = calculated$fx_exposure_present)

  x
}

validate_fx_forecast_mode <- function() {
  test <- calculate_predicted_base_return(
    predicted_return_local = c(0.10, 0.10, -0.05),
    currency_code = c("EUR", "USD", "GBP"),
    horizon_sessions = c(5L, 60L, 60L)
  )

  if (!all(test$predicted_fx_return == 0)) {
    stop("FX zero mode validation failed: predicted FX return is not zero")
  }

  if (!isTRUE(all.equal(
    test$predicted_return_local,
    test$predicted_return_base,
    tolerance = 1e-12
  ))) {
    stop("FX zero mode validation failed: base return differs from local return")
  }

  if (!"base_currency" %in% names(test)) {
    stop("FX zero mode validation failed: base_currency column is missing")
  }

  expected_base_currency <- toupper(
    trimws(
      as.character(base_currency)
    )
  )

  if (any(test$base_currency != expected_base_currency)) {
    stop(
      "FX zero mode validation failed: unexpected base_currency values"
    )
  }

  if (isTRUE(test$fx_exposure_present[1])) {
    stop(
      "FX zero mode validation failed: base-currency asset ",
      "must not have FX exposure"
    )
  }

  if (!all(test$fx_exposure_present[2:3])) {
    stop(
      "FX zero mode validation failed: USD/GBP must have FX exposure"
    )
  }

  invisible(TRUE)
}

validate_fx_forecast_mode()

msg(
  "FX forecast configuration | mode=", fx_forecast_mode,
  " | forecast_available=FALSE",
  " | backtest_fx=REALIZED",
  " | forecast_fx=ZERO",
  " | base_currency=", base_currency
)
