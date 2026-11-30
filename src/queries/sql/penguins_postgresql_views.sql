-- ============================================================
-- VISTAS BI - PALMER PENGUINS
-- ============================================================

CREATE OR REPLACE VIEW penguins.vw_resumen_especie AS
SELECT
    species,
    COUNT(*) AS registros,
    COUNT(DISTINCT island) AS numero_islas,
    ROUND(AVG(bill_length_mm)::numeric, 2) AS longitud_pico_media_mm,
    ROUND(AVG(bill_depth_mm)::numeric, 2) AS profundidad_pico_media_mm,
    ROUND(AVG(flipper_length_mm)::numeric, 2) AS longitud_aleta_media_mm,
    ROUND(AVG(body_mass_g)::numeric, 2) AS masa_media_g,
    ROUND(AVG(year)::numeric, 2) AS year_medio,
    COUNT(*) FILTER (WHERE sex = 'male') AS machos,
    COUNT(*) FILTER (WHERE sex = 'female') AS hembras,
    COUNT(*) FILTER (WHERE biometria_completa) AS registros_biometria_completa,
    COUNT(*) FILTER (WHERE registro_completo) AS registros_completos,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE registro_completo)
        / NULLIF(COUNT(*), 0),
        2
    ) AS porcentaje_registros_completos
FROM penguins.observaciones
GROUP BY species;

