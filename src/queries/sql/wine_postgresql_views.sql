-- ============================================================
-- VISTAS BI - WINE QUALITY
-- ============================================================

CREATE OR REPLACE VIEW wine.vw_resumen_tipo AS
SELECT
    tipo_vino,
    COUNT(*) AS registros,
    ROUND(AVG(quality)::numeric, 4) AS quality_media,
    ROUND(AVG(alcohol)::numeric, 4) AS alcohol_medio,
    ROUND(AVG(density)::numeric, 6) AS density_media,
    ROUND(AVG(volatile_acidity)::numeric, 4) AS volatile_acidity_media,
    ROUND(AVG(sulphates)::numeric, 4) AS sulphates_media,
    MIN(quality) AS quality_min,
    MAX(quality) AS quality_max
FROM wine.mediciones
GROUP BY tipo_vino;

