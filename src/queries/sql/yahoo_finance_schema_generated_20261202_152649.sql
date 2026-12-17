/*
 H6.3 - DDL GENERADO AUTOMATICAMENTE DESDE EL CATALOGO REAL
 Timestamp de generacion: 20261202_152649
 Este fichero NO se ha ejecutado y NO contiene cargas de datos.
 Revisar restricciones, precision numerica y estrategia historica antes de aplicarlo.
*/

BEGIN;
CREATE SCHEMA IF NOT EXISTS yahoo_finance;
SET search_path TO yahoo_finance, public;

CREATE TABLE IF NOT EXISTS extraction_run (
    run_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    extraction_timestamp TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    source_name TEXT NOT NULL DEFAULT 'yfinance',
    source_version TEXT,
    status TEXT NOT NULL DEFAULT 'planned'
);

CREATE TABLE IF NOT EXISTS market (
    market_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    region_code VARCHAR(8) NOT NULL UNIQUE,
    oecd_member_name TEXT,
    supported_by_yfinance BOOLEAN NOT NULL,
    source_metadata JSONB
);

CREATE TABLE IF NOT EXISTS exchange (
    exchange_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    market_id BIGINT NOT NULL REFERENCES market(market_id),
    exchange_code VARCHAR(32) NOT NULL,
    UNIQUE (market_id, exchange_code)
);

CREATE TABLE IF NOT EXISTS instrument (
    row_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id BIGINT REFERENCES extraction_run(run_id),
    language VARCHAR(16),
    region VARCHAR(16),
    quote_type VARCHAR(16),
    type_disp VARCHAR(16),
    quote_source_name VARCHAR(22),
    triggerable BOOLEAN,
    custom_price_alert_confidence VARCHAR(16),
    esg_populated BOOLEAN,
    tradeable BOOLEAN,
    crypto_tradeable BOOLEAN,
    currency VARCHAR(16),
    regular_market_change_percent DOUBLE PRECISION,
    has_pre_post_market_data BOOLEAN,
    first_trade_date_milliseconds TIMESTAMPTZ,
    price_hint BIGINT,
    regular_market_change DOUBLE PRECISION,
    regular_market_time TIMESTAMPTZ,
    regular_market_price DOUBLE PRECISION,
    regular_market_day_high DOUBLE PRECISION,
    regular_market_day_range VARCHAR(21),
    regular_market_day_low DOUBLE PRECISION,
    regular_market_volume DOUBLE PRECISION,
    regular_market_previous_close DOUBLE PRECISION,
    bid_size DOUBLE PRECISION,
    ask_size DOUBLE PRECISION,
    market VARCHAR(16),
    message_board_id VARCHAR(19),
    full_exchange_name VARCHAR(17),
    long_name VARCHAR(158),
    regular_market_open DOUBLE PRECISION,
    average_daily_volume3_month DOUBLE PRECISION,
    average_daily_volume10_day DOUBLE PRECISION,
    fifty_two_week_low_change DOUBLE PRECISION,
    fifty_two_week_low_change_percent DOUBLE PRECISION,
    fifty_two_week_range VARCHAR(21),
    fifty_two_week_high_change DOUBLE PRECISION,
    fifty_two_week_high_change_percent DOUBLE PRECISION,
    fifty_two_week_change_percent DOUBLE PRECISION,
    earnings_timestamp TIMESTAMPTZ,
    earnings_timestamp_start TIMESTAMPTZ,
    earnings_timestamp_end TIMESTAMPTZ,
    earnings_call_timestamp_start TIMESTAMPTZ,
    earnings_call_timestamp_end TIMESTAMPTZ,
    is_earnings_date_estimate VARCHAR(16),
    trailing_annual_dividend_rate DOUBLE PRECISION,
    trailing_pe DOUBLE PRECISION,
    dividend_rate DOUBLE PRECISION,
    trailing_annual_dividend_yield DOUBLE PRECISION,
    market_state VARCHAR(16),
    eps_trailing_twelve_months DOUBLE PRECISION,
    eps_forward DOUBLE PRECISION,
    eps_current_year DOUBLE PRECISION,
    price_eps_current_year DOUBLE PRECISION,
    shares_outstanding DOUBLE PRECISION,
    implied_shares_outstanding DOUBLE PRECISION,
    book_value DOUBLE PRECISION,
    fifty_day_average DOUBLE PRECISION,
    fifty_day_average_change DOUBLE PRECISION,
    fifty_day_average_change_percent DOUBLE PRECISION,
    two_hundred_day_average DOUBLE PRECISION,
    two_hundred_day_average_change DOUBLE PRECISION,
    two_hundred_day_average_change_percent DOUBLE PRECISION,
    forward_pe DOUBLE PRECISION,
    price_to_book DOUBLE PRECISION,
    source_interval BIGINT,
    exchange_data_delayed_by BIGINT,
    exchange_timezone_name VARCHAR(17),
    exchange_timezone_short_name VARCHAR(16),
    gmt_off_set_milliseconds BIGINT,
    exchange VARCHAR(16),
    fifty_two_week_high DOUBLE PRECISION,
    fifty_two_week_low DOUBLE PRECISION,
    average_analyst_rating VARCHAR(18),
    dividend_yield DOUBLE PRECISION,
    financial_currency VARCHAR(16),
    short_name VARCHAR(73),
    fullday_price DOUBLE PRECISION,
    fullday_change DOUBLE PRECISION,
    fullday_change_percent DOUBLE PRECISION,
    ask DOUBLE PRECISION,
    bid DOUBLE PRECISION,
    market_cap DOUBLE PRECISION,
    is_cmefuture BOOLEAN,
    symbol VARCHAR(21),
    h6_query_region VARCHAR(16),
    h6_extraction_timestamp VARCHAR(16),
    prev_name VARCHAR(100),
    name_change_date VARCHAR(16),
    dividend_date TIMESTAMPTZ,
    delisting_date VARCHAR(16),
    expire_date TIMESTAMPTZ,
    expire_iso_date VARCHAR(20),
    underlying_symbol VARCHAR(16),
    ytd_return DOUBLE PRECISION,
    trailing_three_month_returns DOUBLE PRECISION,
    net_assets DOUBLE PRECISION,
    open_interest DOUBLE PRECISION,
    prev_ticker VARCHAR(16),
    ticker_change_date VARCHAR(16),
    ipo_expected_date VARCHAR(16),
    new_listing_date VARCHAR(16),
    prev_exchange VARCHAR(16),
    exchange_transfer_date VARCHAR(16),
    pre_market_change DOUBLE PRECISION,
    pre_market_change_percent DOUBLE PRECISION,
    pre_market_time TIMESTAMPTZ,
    pre_market_price DOUBLE PRECISION,
    display_name VARCHAR(31),
    net_expense_ratio DOUBLE PRECISION,
    trailing_three_month_nav_returns DOUBLE PRECISION
);

CREATE TABLE IF NOT EXISTS corporate_actions (
    row_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id BIGINT REFERENCES extraction_run(run_id),
    parent_symbol VARCHAR(16),
    parent_query_region VARCHAR(16),
    item_index BIGINT,
    h6_extraction_timestamp VARCHAR(16),
    header VARCHAR(19),
    message VARCHAR(105),
    meta_event_type VARCHAR(16),
    meta_date_epoch_ms TIMESTAMPTZ,
    meta_amount VARCHAR(16),
    meta_new_ticker VARCHAR(16),
    meta_split_ratio VARCHAR(16),
    meta_old_exchange VARCHAR(22),
    meta_new_exchange VARCHAR(22),
    meta_percent VARCHAR(16),
    meta_exchange VARCHAR(16)
);

-- Relacion descubierta: one_to_many instrument -> corporate_actions
-- Se recomienda materializar una clave tecnica de instrumento antes de activar esta FK.
-- ALTER TABLE corporate_actions ADD CONSTRAINT fk_corporate_actions_instrument
-- FOREIGN KEY (parent_symbol) REFERENCES instrument(symbol);

CREATE TABLE IF NOT EXISTS attribute_catalog (
    entity_name TEXT NOT NULL,
    source_column TEXT NOT NULL,
    sql_column TEXT NOT NULL,
    pandas_dtype TEXT,
    postgresql_type TEXT NOT NULL,
    nullable_observed BOOLEAN NOT NULL,
    null_percentage DOUBLE PRECISION,
    inference_reason TEXT,
    PRIMARY KEY (entity_name, source_column)
);

COMMIT;