\set ON_ERROR_STOP on
\pset pager off
\timing on

\echo ''
\echo '============================================================'
\echo 'TALLER POSTGRESQL - PALMER PENGUINS'
\echo '============================================================'

\echo ''
\echo 'P01. Inventario y calidad'
SELECT
    COUNT(*) AS registros,
    COUNT(*) FILTER (WHERE registro_completo) AS completos,
    COUNT(*) FILTER (WHERE NOT registro_completo) AS incompletos,
    COUNT(*) FILTER (
        WHERE n_biometricas_disponibles = 0
    ) AS sin_biometria,
    COUNT(*) FILTER (WHERE sex IS NULL) AS sex_nulos
FROM penguins.observaciones;


\echo ''
\echo 'P02. Distribucion por especie'
SELECT
    species,
    COUNT(*) AS registros,
    ROUND(
        100.0 * COUNT(*) /
        SUM(COUNT(*)) OVER (),
        2
    ) AS porcentaje
FROM penguins.observaciones
GROUP BY species
ORDER BY registros DESC;


\echo ''
\echo 'P03. Resumen biometrico por especie'
SELECT
    species,
    COUNT(*) AS registros,
    ROUND(AVG(body_mass_g)::numeric, 2) AS masa_media_g,
    ROUND(AVG(flipper_length_mm)::numeric, 2)
        AS aleta_media_mm,
    ROUND(AVG(bill_length_mm)::numeric, 2)
        AS pico_largo_medio_mm,
    ROUND(AVG(bill_depth_mm)::numeric, 2)
        AS pico_profundo_medio_mm
FROM penguins.observaciones
GROUP BY species
ORDER BY species;


\echo ''
\echo 'P04. Distribucion por especie y sexo'
SELECT
    species,
    COALESCE(sex, 'no_informado') AS sex,
    COUNT(*) AS registros,
    ROUND(AVG(body_mass_g)::numeric, 2) AS masa_media_g
FROM penguins.observaciones
GROUP BY species, COALESCE(sex, 'no_informado')
ORDER BY species, sex;


\echo ''
\echo 'P05. Registros incompletos'
SELECT
    penguin_id,
    species,
    island,
    year,
    sex,
    n_biometricas_disponibles,
    registro_completo
FROM penguins.observaciones
WHERE NOT registro_completo
ORDER BY penguin_id;


\echo ''
\echo 'P06. Nulos por variable'
SELECT
    COUNT(*) FILTER (
        WHERE bill_length_mm IS NULL
    ) AS bill_length_nulos,
    COUNT(*) FILTER (
        WHERE bill_depth_mm IS NULL
    ) AS bill_depth_nulos,
    COUNT(*) FILTER (
        WHERE flipper_length_mm IS NULL
    ) AS flipper_nulos,
    COUNT(*) FILTER (
        WHERE body_mass_g IS NULL
    ) AS body_mass_nulos,
    COUNT(*) FILTER (
        WHERE sex IS NULL
    ) AS sex_nulos
FROM penguins.observaciones;


\echo ''
\echo 'P07. Correlaciones biometricas'
SELECT
    ROUND(
        CORR(flipper_length_mm, body_mass_g)::numeric,
        6
    ) AS corr_aleta_masa,
    ROUND(
        CORR(bill_length_mm, bill_depth_mm)::numeric,
        6
    ) AS corr_largo_profundidad_pico,
    ROUND(
        CORR(bill_length_mm, body_mass_g)::numeric,
        6
    ) AS corr_pico_masa
FROM penguins.observaciones;


\echo ''
\echo 'P08. Ejemplares mas pesados por especie'
WITH ranking AS (
    SELECT
        penguin_id,
        species,
        island,
        sex,
        body_mass_g,
        flipper_length_mm,
        ROW_NUMBER() OVER (
            PARTITION BY species
            ORDER BY body_mass_g DESC NULLS LAST
        ) AS posicion
    FROM penguins.observaciones
)
SELECT *
FROM ranking
WHERE posicion <= 5
ORDER BY species, posicion;


\echo ''
\echo 'P09. Evolucion por año y especie'
SELECT
    year,
    species,
    COUNT(*) AS registros,
    ROUND(AVG(body_mass_g)::numeric, 2) AS masa_media_g
FROM penguins.observaciones
GROUP BY year, species
ORDER BY year, species;


\echo ''
\echo 'P10. Consulta de vista BI'
SELECT *
FROM penguins.vw_resumen_especie
ORDER BY species;

\echo ''
\echo 'FIN TALLER PENGUINS POSTGRESQL'
