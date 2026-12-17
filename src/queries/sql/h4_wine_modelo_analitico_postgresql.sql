-- ============================================================
-- H4 - WINE
-- Ampliacion del modelo analitico PostgreSQL
--
-- No modifica:
--   wine.mediciones
--   wine.particiones_h4
--   vistas anteriores del esquema wine
--
-- Crea objetos especificos H4 para:
--   Python / R
--   Grafana
--   Apache Superset
-- ============================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS wine;


-- ============================================================
-- 1. TABLA: METRICAS DE PARTICIONES
-- ============================================================

CREATE TABLE IF NOT EXISTS wine.h4_metricas_particiones (
    particion VARCHAR(10) PRIMARY KEY,
    filas INTEGER NOT NULL,
    porcentaje NUMERIC(8,4) NOT NULL,
    wine_id_unicos INTEGER NOT NULL,
    grupos_unicos INTEGER NOT NULL,
    quality_media NUMERIC(12,6) NOT NULL,
    quality_mediana NUMERIC(12,6) NOT NULL,
    quality_std NUMERIC(12,6) NOT NULL,
    quality_min INTEGER NOT NULL,
    quality_max INTEGER NOT NULL,
    vino_red INTEGER NOT NULL,
    vino_white INTEGER NOT NULL,
    fecha_actualizacion TIMESTAMP NOT NULL
        DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT ck_h4_metricas_particion
        CHECK (
            particion IN (
                'train',
                'validation',
                'test'
            )
        ),

    CONSTRAINT ck_h4_metricas_filas
        CHECK (filas > 0),

    CONSTRAINT ck_h4_metricas_porcentaje
        CHECK (
            porcentaje > 0
            AND porcentaje <= 100
        )
);


-- ============================================================
-- 2. TABLA: PERFIL DE VARIABLES
-- ============================================================

CREATE TABLE IF NOT EXISTS wine.h4_perfil_variables (
    perfil_id BIGSERIAL PRIMARY KEY,
    particion VARCHAR(10) NOT NULL,
    variable TEXT NOT NULL,
    n INTEGER NOT NULL,
    media DOUBLE PRECISION,
    mediana DOUBLE PRECISION,
    desviacion_estandar DOUBLE PRECISION,
    minimo DOUBLE PRECISION,
    q25 DOUBLE PRECISION,
    q75 DOUBLE PRECISION,
    maximo DOUBLE PRECISION,
    iqr DOUBLE PRECISION,
    fecha_actualizacion TIMESTAMP NOT NULL
        DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT uq_h4_perfil_variable
        UNIQUE (
            particion,
            variable
        ),

    CONSTRAINT ck_h4_perfil_particion
        CHECK (
            particion IN (
                'train',
                'validation',
                'test'
            )
        ),

    CONSTRAINT ck_h4_perfil_n
        CHECK (n > 0)
);


-- ============================================================
-- 3. TABLA: PARAMETROS DEL PIPELINE
-- ============================================================

CREATE TABLE IF NOT EXISTS wine.h4_parametros_pipeline (
    parametro_id BIGSERIAL PRIMARY KEY,
    variable TEXT NOT NULL UNIQUE,
    tipo_variable VARCHAR(20) NOT NULL,
    transformacion VARCHAR(50) NOT NULL,
    media_train DOUBLE PRECISION,
    escala_train DOUBLE PRECISION,
    origen_ajuste VARCHAR(10) NOT NULL
        DEFAULT 'train',
    fecha_actualizacion TIMESTAMP NOT NULL
        DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT ck_h4_parametro_tipo
        CHECK (
            tipo_variable IN (
                'numerica',
                'categorica'
            )
        ),

    CONSTRAINT ck_h4_parametro_origen
        CHECK (
            origen_ajuste = 'train'
        )
);


-- ============================================================
-- 4. TABLA: VALIDACIONES H4
-- ============================================================

CREATE TABLE IF NOT EXISTS wine.h4_validaciones (
    validacion_id BIGSERIAL PRIMARY KEY,
    validacion TEXT NOT NULL UNIQUE,
    resultado DOUBLE PRECISION,
    esperado DOUBLE PRECISION,
    ok BOOLEAN NOT NULL,
    origen VARCHAR(30) NOT NULL,
    fecha_actualizacion TIMESTAMP NOT NULL
        DEFAULT CURRENT_TIMESTAMP
);


-- ============================================================
-- 5. RECARGA REPRODUCIBLE DE TABLAS
-- ============================================================

TRUNCATE TABLE
    wine.h4_metricas_particiones,
    wine.h4_perfil_variables,
    wine.h4_parametros_pipeline,
    wine.h4_validaciones
RESTART IDENTITY;


-- ============================================================
-- 6. METRICAS CALCULADAS EN POSTGRESQL
-- ============================================================

INSERT INTO wine.h4_metricas_particiones (
    particion,
    filas,
    porcentaje,
    wine_id_unicos,
    grupos_unicos,
    quality_media,
    quality_mediana,
    quality_std,
    quality_min,
    quality_max,
    vino_red,
    vino_white
)
SELECT
    p.particion,
    COUNT(*)::integer AS filas,

    ROUND(
        COUNT(*) * 100.0
        / SUM(COUNT(*)) OVER (),
        4
    ) AS porcentaje,

    COUNT(
        DISTINCT p.wine_id
    )::integer AS wine_id_unicos,

    COUNT(
        DISTINCT p.grupo_duplicado
    )::integer AS grupos_unicos,

    AVG(
        m.quality
    )::numeric(12,6) AS quality_media,

    PERCENTILE_CONT(0.5)
        WITHIN GROUP (
            ORDER BY m.quality
        )::numeric(12,6)
        AS quality_mediana,

    STDDEV_SAMP(
        m.quality
    )::numeric(12,6)
        AS quality_std,

    MIN(
        m.quality
    )::integer AS quality_min,

    MAX(
        m.quality
    )::integer AS quality_max,

    COUNT(*) FILTER (
        WHERE m.tipo_vino = 'red'
    )::integer AS vino_red,

    COUNT(*) FILTER (
        WHERE m.tipo_vino = 'white'
    )::integer AS vino_white

FROM wine.particiones_h4 AS p

JOIN wine.mediciones AS m
    ON m.wine_id = p.wine_id

GROUP BY p.particion;


-- ============================================================
-- 7. VISTA BASE H4
-- ============================================================

CREATE OR REPLACE VIEW wine.v_h4_dataset AS

SELECT
    m.wine_id,
    p.grupo_duplicado,
    p.particion,
    p.semilla,
    p.experimento,
    m.tipo_vino,
    m.fixed_acidity,
    m.volatile_acidity,
    m.citric_acid,
    m.residual_sugar,
    m.chlorides,
    m.free_sulfur_dioxide,
    m.total_sulfur_dioxide,
    m.density,
    m.ph,
    m.sulphates,
    m.alcohol,
    m.quality

FROM wine.mediciones AS m

JOIN wine.particiones_h4 AS p
    ON p.wine_id = m.wine_id;


-- ============================================================
-- 8. DISTRIBUCION DE QUALITY
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_distribucion_quality AS

SELECT
    particion,
    tipo_vino,
    quality,
    COUNT(*)::integer AS filas,

    ROUND(
        COUNT(*) * 100.0
        / SUM(COUNT(*)) OVER (
            PARTITION BY
                particion,
                tipo_vino
        ),
        4
    ) AS porcentaje_particion_tipo

FROM wine.v_h4_dataset

GROUP BY
    particion,
    tipo_vino,
    quality;


-- ============================================================
-- 9. RESUMEN POR TIPO DE VINO
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_quality_tipo_vino AS

SELECT
    particion,
    tipo_vino,
    COUNT(*)::integer AS filas,
    AVG(quality)::numeric(12,6)
        AS quality_media,
    PERCENTILE_CONT(0.5)
        WITHIN GROUP (
            ORDER BY quality
        )::numeric(12,6)
        AS quality_mediana,
    STDDEV_SAMP(quality)::numeric(12,6)
        AS quality_std,
    MIN(quality)::integer
        AS quality_min,
    MAX(quality)::integer
        AS quality_max,
    AVG(alcohol)::numeric(12,6)
        AS alcohol_medio,
    AVG(density)::numeric(12,6)
        AS density_media,
    AVG(volatile_acidity)::numeric(12,6)
        AS volatile_acidity_media,
    AVG(chlorides)::numeric(12,6)
        AS chlorides_media

FROM wine.v_h4_dataset

GROUP BY
    particion,
    tipo_vino;


-- ============================================================
-- 10. ESTADISTICOS EN FORMATO LARGO
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_estadisticos_variables AS

WITH variables AS (

    SELECT
        particion,
        'fixed acidity'::text AS variable,
        fixed_acidity AS valor
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'volatile acidity',
        volatile_acidity
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'citric acid',
        citric_acid
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'residual sugar',
        residual_sugar
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'chlorides',
        chlorides
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'free sulfur dioxide',
        free_sulfur_dioxide
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'total sulfur dioxide',
        total_sulfur_dioxide
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'density',
        density
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'pH',
        ph
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'sulphates',
        sulphates
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'alcohol',
        alcohol
    FROM wine.v_h4_dataset

    UNION ALL

    SELECT
        particion,
        'quality',
        quality::double precision
    FROM wine.v_h4_dataset
)

SELECT
    particion,
    variable,
    COUNT(*)::integer AS n,
    AVG(valor) AS media,

    PERCENTILE_CONT(0.5)
        WITHIN GROUP (
            ORDER BY valor
        ) AS mediana,

    STDDEV_SAMP(valor)
        AS desviacion_estandar,

    MIN(valor)
        AS minimo,

    PERCENTILE_CONT(0.25)
        WITHIN GROUP (
            ORDER BY valor
        ) AS q25,

    PERCENTILE_CONT(0.75)
        WITHIN GROUP (
            ORDER BY valor
        ) AS q75,

    MAX(valor)
        AS maximo

FROM variables

GROUP BY
    particion,
    variable;


-- ============================================================
-- 11. CORRELACIONES CON QUALITY
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_correlaciones_quality AS

SELECT
    particion,
    CORR(fixed_acidity, quality)
        AS fixed_acidity,
    CORR(volatile_acidity, quality)
        AS volatile_acidity,
    CORR(citric_acid, quality)
        AS citric_acid,
    CORR(residual_sugar, quality)
        AS residual_sugar,
    CORR(chlorides, quality)
        AS chlorides,
    CORR(free_sulfur_dioxide, quality)
        AS free_sulfur_dioxide,
    CORR(total_sulfur_dioxide, quality)
        AS total_sulfur_dioxide,
    CORR(density, quality)
        AS density,
    CORR(ph, quality)
        AS ph,
    CORR(sulphates, quality)
        AS sulphates,
    CORR(alcohol, quality)
        AS alcohol

FROM wine.v_h4_dataset

GROUP BY particion;


-- ============================================================
-- 12. CORRELACIONES EN FORMATO LARGO
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_correlaciones_quality_long AS

SELECT
    particion,
    variable,
    correlacion_quality,
    ABS(correlacion_quality)
        AS abs_correlacion_quality

FROM wine.v_h4_correlaciones_quality

CROSS JOIN LATERAL (

    VALUES
        (
            'fixed acidity',
            fixed_acidity
        ),
        (
            'volatile acidity',
            volatile_acidity
        ),
        (
            'citric acid',
            citric_acid
        ),
        (
            'residual sugar',
            residual_sugar
        ),
        (
            'chlorides',
            chlorides
        ),
        (
            'free sulfur dioxide',
            free_sulfur_dioxide
        ),
        (
            'total sulfur dioxide',
            total_sulfur_dioxide
        ),
        (
            'density',
            density
        ),
        (
            'pH',
            ph
        ),
        (
            'sulphates',
            sulphates
        ),
        (
            'alcohol',
            alcohol
        )

) AS correlaciones(
    variable,
    correlacion_quality
);


-- ============================================================
-- 13. MEDIAS POR QUALITY
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_medias_por_quality AS

SELECT
    particion,
    tipo_vino,
    quality,
    COUNT(*)::integer AS filas,
    AVG(fixed_acidity)
        AS fixed_acidity_media,
    AVG(volatile_acidity)
        AS volatile_acidity_media,
    AVG(citric_acid)
        AS citric_acid_media,
    AVG(residual_sugar)
        AS residual_sugar_media,
    AVG(chlorides)
        AS chlorides_media,
    AVG(free_sulfur_dioxide)
        AS free_sulfur_dioxide_media,
    AVG(total_sulfur_dioxide)
        AS total_sulfur_dioxide_media,
    AVG(density)
        AS density_media,
    AVG(ph)
        AS ph_media,
    AVG(sulphates)
        AS sulphates_media,
    AVG(alcohol)
        AS alcohol_media

FROM wine.v_h4_dataset

GROUP BY
    particion,
    tipo_vino,
    quality;


-- ============================================================
-- 14. VALIDACIONES CALCULADAS
-- ============================================================

INSERT INTO wine.h4_validaciones (
    validacion,
    resultado,
    esperado,
    ok,
    origen
)

SELECT
    'filas_totales',
    COUNT(*)::double precision,
    6497,
    COUNT(*) = 6497,
    'PostgreSQL'
FROM wine.v_h4_dataset

UNION ALL

SELECT
    'wine_id_unicos',
    COUNT(DISTINCT wine_id)::double precision,
    6497,
    COUNT(DISTINCT wine_id) = 6497,
    'PostgreSQL'
FROM wine.v_h4_dataset

UNION ALL

SELECT
    'grupos_unicos',
    COUNT(DISTINCT grupo_duplicado)::double precision,
    5320,
    COUNT(DISTINCT grupo_duplicado) = 5320,
    'PostgreSQL'
FROM wine.v_h4_dataset

UNION ALL

SELECT
    'grupos_con_fuga',
    COUNT(*)::double precision,
    0,
    COUNT(*) = 0,
    'PostgreSQL'

FROM (
    SELECT grupo_duplicado
    FROM wine.v_h4_dataset
    GROUP BY grupo_duplicado
    HAVING COUNT(
        DISTINCT particion
    ) > 1
) AS fugas

UNION ALL

SELECT
    'quality9_train',
    COUNT(*)::double precision,
    3,
    COUNT(*) = 3,
    'PostgreSQL'
FROM wine.v_h4_dataset
WHERE particion = 'train'
  AND quality = 9

UNION ALL

SELECT
    'quality9_validation',
    COUNT(*)::double precision,
    1,
    COUNT(*) = 1,
    'PostgreSQL'
FROM wine.v_h4_dataset
WHERE particion = 'validation'
  AND quality = 9

UNION ALL

SELECT
    'quality9_test',
    COUNT(*)::double precision,
    1,
    COUNT(*) = 1,
    'PostgreSQL'
FROM wine.v_h4_dataset
WHERE particion = 'test'
  AND quality = 9;


-- ============================================================
-- 15. VISTA MATERIALIZADA PARA DASHBOARDS
-- ============================================================

DROP MATERIALIZED VIEW IF EXISTS
wine.mv_h4_dashboard_quality;

CREATE MATERIALIZED VIEW
wine.mv_h4_dashboard_quality AS

SELECT
    particion,
    tipo_vino,
    quality,
    COUNT(*)::integer AS filas,
    COUNT(
        DISTINCT grupo_duplicado
    )::integer AS grupos_unicos,
    AVG(alcohol)
        AS alcohol_medio,
    AVG(density)
        AS density_media,
    AVG(volatile_acidity)
        AS volatile_acidity_media,
    AVG(chlorides)
        AS chlorides_media,
    AVG(residual_sugar)
        AS residual_sugar_media,
    AVG(sulphates)
        AS sulphates_media

FROM wine.v_h4_dataset

GROUP BY
    particion,
    tipo_vino,
    quality

WITH DATA;


CREATE UNIQUE INDEX
uq_mv_h4_dashboard_quality

ON wine.mv_h4_dashboard_quality (
    particion,
    tipo_vino,
    quality
);


-- ============================================================
-- 16. VISTA RESUMEN PARA KPI
-- ============================================================

CREATE OR REPLACE VIEW
wine.v_h4_dashboard_resumen AS

SELECT
    m.particion,
    m.filas,
    m.porcentaje,
    m.grupos_unicos,
    m.quality_media,
    m.quality_mediana,
    m.quality_std,
    m.quality_min,
    m.quality_max,
    m.vino_red,
    m.vino_white,

    (
        SELECT COUNT(*)
        FROM wine.h4_validaciones
        WHERE ok = TRUE
    ) AS validaciones_ok,

    (
        SELECT COUNT(*)
        FROM wine.h4_validaciones
        WHERE ok = FALSE
    ) AS validaciones_error

FROM wine.h4_metricas_particiones AS m;


COMMIT;


-- ============================================================
-- 17. VALIDACION FINAL
-- ============================================================

SELECT
    'wine.h4_metricas_particiones'
        AS objeto,
    COUNT(*) AS filas
FROM wine.h4_metricas_particiones

UNION ALL

SELECT
    'wine.h4_perfil_variables',
    COUNT(*)
FROM wine.h4_perfil_variables

UNION ALL

SELECT
    'wine.h4_parametros_pipeline',
    COUNT(*)
FROM wine.h4_parametros_pipeline

UNION ALL

SELECT
    'wine.h4_validaciones',
    COUNT(*)
FROM wine.h4_validaciones

UNION ALL

SELECT
    'wine.mv_h4_dashboard_quality',
    COUNT(*)
FROM wine.mv_h4_dashboard_quality;


SELECT
    particion,
    filas,
    porcentaje,
    grupos_unicos,
    quality_media,
    validaciones_ok,
    validaciones_error
FROM wine.v_h4_dashboard_resumen
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END;


SELECT
    particion,
    variable,
    ROUND(
        correlacion_quality::numeric,
        6
    ) AS correlacion_quality
FROM wine.v_h4_correlaciones_quality_long
ORDER BY
    particion,
    abs_correlacion_quality DESC;
