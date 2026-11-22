\set ON_ERROR_STOP on
\pset pager off
\timing on

\echo ''
\echo '============================================================'
\echo 'TALLER POSTGRESQL - WINE QUALITY'
\echo '============================================================'

\echo ''
\echo 'W01. Inventario general'
SELECT
    COUNT(*) AS registros,
    COUNT(*) FILTER (WHERE tipo_vino = 'red') AS tintos,
    COUNT(*) FILTER (WHERE tipo_vino = 'white') AS blancos,
    MIN(quality) AS quality_min,
    MAX(quality) AS quality_max,
    ROUND(AVG(quality)::numeric, 4) AS quality_media
FROM wine.mediciones;


\echo ''
\echo 'W02. Resumen por tipo de vino'
SELECT
    tipo_vino,
    COUNT(*) AS registros,
    ROUND(AVG(quality)::numeric, 4) AS quality_media,
    ROUND(AVG(alcohol)::numeric, 4) AS alcohol_medio,
    ROUND(AVG(density)::numeric, 6) AS density_media
FROM wine.mediciones
GROUP BY tipo_vino
ORDER BY tipo_vino;


\echo ''
\echo 'W03. Distribucion de quality por tipo'
SELECT
    tipo_vino,
    quality,
    COUNT(*) AS registros,
    ROUND(
        100.0 * COUNT(*) /
        SUM(COUNT(*)) OVER (
            PARTITION BY tipo_vino
        ),
        2
    ) AS porcentaje_tipo
FROM wine.mediciones
GROUP BY tipo_vino, quality
ORDER BY tipo_vino, quality;


\echo ''
\echo 'W04. Vinos con calidad alta'
SELECT
    tipo_vino,
    COUNT(*) AS vinos_quality_7_o_mas,
    ROUND(AVG(alcohol)::numeric, 4) AS alcohol_medio,
    ROUND(AVG(sulphates)::numeric, 4) AS sulphates_medio
FROM wine.mediciones
WHERE quality >= 7
GROUP BY tipo_vino
ORDER BY tipo_vino;


\echo ''
\echo 'W05. Comparacion calidad baja, media y alta'
SELECT
    tipo_vino,
    CASE
        WHEN quality <= 4 THEN 'baja'
        WHEN quality <= 6 THEN 'media'
        ELSE 'alta'
    END AS nivel_calidad,
    COUNT(*) AS registros,
    ROUND(AVG(alcohol)::numeric, 4) AS alcohol_medio,
    ROUND(AVG(volatile_acidity)::numeric, 4)
        AS volatile_acidity_media
FROM wine.mediciones
GROUP BY
    tipo_vino,
    CASE
        WHEN quality <= 4 THEN 'baja'
        WHEN quality <= 6 THEN 'media'
        ELSE 'alta'
    END
ORDER BY tipo_vino, nivel_calidad;


\echo ''
\echo 'W06. Correlaciones por tipo de vino'
SELECT
    tipo_vino,
    ROUND(CORR(alcohol, quality)::numeric, 6)
        AS corr_alcohol_quality,
    ROUND(CORR(volatile_acidity, quality)::numeric, 6)
        AS corr_volatile_acidity_quality,
    ROUND(CORR(density, quality)::numeric, 6)
        AS corr_density_quality,
    ROUND(CORR(sulphates, quality)::numeric, 6)
        AS corr_sulphates_quality
FROM wine.mediciones
GROUP BY tipo_vino
ORDER BY tipo_vino;


\echo ''
\echo 'W07. Top 10 observaciones por quality y alcohol'
SELECT
    wine_id,
    tipo_vino,
    quality,
    alcohol,
    volatile_acidity,
    density,
    sulphates
FROM wine.mediciones
ORDER BY
    quality DESC,
    alcohol DESC,
    wine_id
LIMIT 10;


\echo ''
\echo 'W08. Duplicados fisicoquimicos conservados'
SELECT
    SUM(repeticiones - 1) AS duplicados_conservados
FROM (
    SELECT
        COUNT(*) AS repeticiones
    FROM wine.mediciones
    GROUP BY
        tipo_vino,
        fixed_acidity,
        volatile_acidity,
        citric_acid,
        residual_sugar,
        chlorides,
        free_sulfur_dioxide,
        total_sulfur_dioxide,
        density,
        ph,
        sulphates,
        alcohol,
        quality
    HAVING COUNT(*) > 1
) AS duplicados;


\echo ''
\echo 'W09. Consulta de vista BI'
SELECT *
FROM wine.vw_resumen_tipo
ORDER BY tipo_vino;


\echo ''
\echo 'W10. Plan de ejecucion'
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    tipo_vino,
    quality,
    COUNT(*)
FROM wine.mediciones
GROUP BY tipo_vino, quality
ORDER BY tipo_vino, quality;

\echo ''
\echo 'FIN TALLER WINE POSTGRESQL'
