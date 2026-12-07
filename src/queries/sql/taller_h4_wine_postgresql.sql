-- ============================================================
-- H4 - TALLER DE CONSULTAS WINE
-- PostgreSQL
--
-- Cada consulta genera un CSV comparable con MongoDB.
--
-- Esquema:
--   wine.mediciones
--   wine.particiones_h4
--   wine.h4_metricas_particiones
--   wine.h4_perfil_variables
--   wine.h4_parametros_pipeline
--   wine.h4_validaciones
--   wine.mv_h4_dashboard_quality
-- ============================================================

\set ON_ERROR_STOP on
\timing on
\pset pager off

\echo '============================================================'
\echo 'H4 - TALLER POSTGRESQL WINE'
\echo '============================================================'


-- ============================================================
-- Q01. INVENTARIO GENERAL
-- ============================================================

\echo ''
\echo 'Q01. INVENTARIO GENERAL'

SELECT
    COUNT(*)::integer AS filas_totales,
    COUNT(DISTINCT wine_id)::integer AS wine_id_unicos,
    COUNT(DISTINCT grupo_duplicado)::integer AS grupos_unicos,
    (
        COUNT(*)
        - COUNT(DISTINCT grupo_duplicado)
    )::integer AS duplicados_adicionales,
    COUNT(DISTINCT particion)::integer AS particiones
FROM wine.v_h4_dataset;

\pset format csv
\o salidas/wine/queries/postgresql/csv/01_inventario_h4.csv
    SELECT
        COUNT(*)::integer AS filas_totales,
        COUNT(DISTINCT wine_id)::integer AS wine_id_unicos,
        COUNT(DISTINCT grupo_duplicado)::integer AS grupos_unicos,
        (
            COUNT(*)
            - COUNT(DISTINCT grupo_duplicado)
        )::integer AS duplicados_adicionales,
        COUNT(DISTINCT particion)::integer AS particiones
    FROM wine.v_h4_dataset;
\o
\pset format aligned


-- ============================================================
-- Q02. RESUMEN DE PARTICIONES
-- ============================================================

\echo ''
\echo 'Q02. RESUMEN DE PARTICIONES'

SELECT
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
FROM wine.h4_metricas_particiones
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END;

\pset format csv
\o salidas/wine/queries/postgresql/csv/02_resumen_particiones_h4.csv
    SELECT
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
    FROM wine.h4_metricas_particiones
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END;
\o
\pset format aligned


-- ============================================================
-- Q03. DISTRIBUCION DE QUALITY
-- ============================================================

\echo ''
\echo 'Q03. DISTRIBUCION DE QUALITY'

SELECT
    particion,
    quality,
    SUM(filas)::integer AS filas
FROM wine.v_h4_distribucion_quality
GROUP BY
    particion,
    quality
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    quality;

\pset format csv
\o salidas/wine/queries/postgresql/csv/03_distribucion_quality_h4.csv
    SELECT
        particion,
        quality,
        SUM(filas)::integer AS filas
    FROM wine.v_h4_distribucion_quality
    GROUP BY
        particion,
        quality
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        quality;
\o
\pset format aligned


-- ============================================================
-- Q04. DISTRIBUCION TIPO DE VINO Y QUALITY
-- ============================================================

\echo ''
\echo 'Q04. TIPO DE VINO Y QUALITY'

SELECT
    particion,
    tipo_vino,
    quality,
    filas,
    porcentaje_particion_tipo
FROM wine.v_h4_distribucion_quality
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    tipo_vino,
    quality;

\pset format csv
\o salidas/wine/queries/postgresql/csv/04_tipo_vino_quality_h4.csv
    SELECT
        particion,
        tipo_vino,
        quality,
        filas,
        porcentaje_particion_tipo
    FROM wine.v_h4_distribucion_quality
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        tipo_vino,
        quality;
\o
\pset format aligned


-- ============================================================
-- Q05. PERFIL ESTADISTICO DE VARIABLES
-- ============================================================

\echo ''
\echo 'Q05. PERFIL ESTADISTICO'

SELECT
    particion,
    variable,
    n,
    media,
    mediana,
    desviacion_estandar,
    minimo,
    q25,
    q75,
    maximo,
    iqr
FROM wine.h4_perfil_variables
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    variable;

\pset format csv
\o salidas/wine/queries/postgresql/csv/05_perfil_variables_h4.csv
    SELECT
        particion,
        variable,
        n,
        media,
        mediana,
        desviacion_estandar,
        minimo,
        q25,
        q75,
        maximo,
        iqr
    FROM wine.h4_perfil_variables
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        variable;
\o
\pset format aligned


-- ============================================================
-- Q06. RESUMEN POR TIPO DE VINO
-- ============================================================

\echo ''
\echo 'Q06. RESUMEN POR TIPO DE VINO'

SELECT
    particion,
    tipo_vino,
    filas,
    quality_media,
    quality_mediana,
    quality_std,
    quality_min,
    quality_max,
    alcohol_medio,
    density_media,
    volatile_acidity_media,
    chlorides_media
FROM wine.v_h4_quality_tipo_vino
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    tipo_vino;

\pset format csv
\o salidas/wine/queries/postgresql/csv/06_resumen_tipo_vino_h4.csv
    SELECT
        particion,
        tipo_vino,
        filas,
        quality_media,
        quality_mediana,
        quality_std,
        quality_min,
        quality_max,
        alcohol_medio,
        density_media,
        volatile_acidity_media,
        chlorides_media
    FROM wine.v_h4_quality_tipo_vino
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        tipo_vino;
\o
\pset format aligned


-- ============================================================
-- Q07. CORRELACIONES CON QUALITY
-- ============================================================

\echo ''
\echo 'Q07. CORRELACIONES CON QUALITY'

SELECT
    particion,
    variable,
    correlacion_quality,
    abs_correlacion_quality
FROM wine.v_h4_correlaciones_quality_long
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    abs_correlacion_quality DESC,
    variable;

\pset format csv
\o salidas/wine/queries/postgresql/csv/07_correlaciones_quality_h4.csv
    SELECT
        particion,
        variable,
        correlacion_quality,
        abs_correlacion_quality
    FROM wine.v_h4_correlaciones_quality_long
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        abs_correlacion_quality DESC,
        variable;
\o
\pset format aligned


-- ============================================================
-- Q08. MEDIAS DE VARIABLES POR QUALITY
-- ============================================================

\echo ''
\echo 'Q08. MEDIAS POR QUALITY'

SELECT
    particion,
    tipo_vino,
    quality,
    filas,
    fixed_acidity_media,
    volatile_acidity_media,
    citric_acid_media,
    residual_sugar_media,
    chlorides_media,
    free_sulfur_dioxide_media,
    total_sulfur_dioxide_media,
    density_media,
    ph_media,
    sulphates_media,
    alcohol_media
FROM wine.v_h4_medias_por_quality
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    tipo_vino,
    quality;

\pset format csv
\o salidas/wine/queries/postgresql/csv/08_medias_por_quality_h4.csv
    SELECT
        particion,
        tipo_vino,
        quality,
        filas,
        fixed_acidity_media,
        volatile_acidity_media,
        citric_acid_media,
        residual_sugar_media,
        chlorides_media,
        free_sulfur_dioxide_media,
        total_sulfur_dioxide_media,
        density_media,
        ph_media,
        sulphates_media,
        alcohol_media
    FROM wine.v_h4_medias_por_quality
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        tipo_vino,
        quality;
\o
\pset format aligned


-- ============================================================
-- Q09. CASOS DE CALIDAD EXTREMA
-- ============================================================

\echo ''
\echo 'Q09. CALIDAD EXTREMA'

SELECT
    particion,
    quality,
    COUNT(*)::integer AS filas
FROM wine.v_h4_dataset
WHERE quality IN (3, 8, 9)
GROUP BY
    particion,
    quality
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    quality;

\pset format csv
\o salidas/wine/queries/postgresql/csv/09_calidad_extrema_h4.csv
    SELECT
        particion,
        quality,
        COUNT(*)::integer AS filas
    FROM wine.v_h4_dataset
    WHERE quality IN (3, 8, 9)
    GROUP BY
        particion,
        quality
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        quality;
\o
\pset format aligned


-- ============================================================
-- Q10. DUPLICADOS ADICIONALES POR PARTICION
-- ============================================================

\echo ''
\echo 'Q10. DUPLICADOS ADICIONALES'

SELECT
    particion,
    COUNT(*)::integer AS filas,
    COUNT(
        DISTINCT grupo_duplicado
    )::integer AS grupos_unicos,
    (
        COUNT(*)
        - COUNT(DISTINCT grupo_duplicado)
    )::integer AS duplicados_adicionales
FROM wine.v_h4_dataset
GROUP BY particion
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END;

\pset format csv
\o salidas/wine/queries/postgresql/csv/10_duplicados_particion_h4.csv
    SELECT
        particion,
        COUNT(*)::integer AS filas,
        COUNT(
            DISTINCT grupo_duplicado
        )::integer AS grupos_unicos,
        (
            COUNT(*)
            - COUNT(DISTINCT grupo_duplicado)
        )::integer AS duplicados_adicionales
    FROM wine.v_h4_dataset
    GROUP BY particion
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END;
\o
\pset format aligned


-- ============================================================
-- Q11. CONTROL ANTI-FUGA
-- ============================================================

\echo ''
\echo 'Q11. CONTROL ANTI-FUGA'

SELECT
    COUNT(*)::integer AS grupos_con_fuga
FROM (
    SELECT grupo_duplicado
    FROM wine.v_h4_dataset
    GROUP BY grupo_duplicado
    HAVING COUNT(
        DISTINCT particion
    ) > 1
) AS fugas;

\pset format csv
\o salidas/wine/queries/postgresql/csv/11_control_fuga_h4.csv
    SELECT
        COUNT(*)::integer AS grupos_con_fuga
    FROM (
        SELECT grupo_duplicado
        FROM wine.v_h4_dataset
        GROUP BY grupo_duplicado
        HAVING COUNT(
            DISTINCT particion
        ) > 1
    ) AS fugas;
\o
\pset format aligned


-- ============================================================
-- Q12. PARAMETROS DEL PIPELINE
-- ============================================================

\echo ''
\echo 'Q12. PARAMETROS DEL PIPELINE'

SELECT
    variable,
    tipo_variable,
    transformacion,
    media_train,
    escala_train,
    origen_ajuste
FROM wine.h4_parametros_pipeline
ORDER BY
    CASE
        WHEN tipo_variable = 'numerica' THEN 1
        ELSE 2
    END,
    variable;

\pset format csv
\o salidas/wine/queries/postgresql/csv/12_parametros_pipeline_h4.csv
    SELECT
        variable,
        tipo_variable,
        transformacion,
        media_train,
        escala_train,
        origen_ajuste
    FROM wine.h4_parametros_pipeline
    ORDER BY
        CASE
            WHEN tipo_variable = 'numerica' THEN 1
            ELSE 2
        END,
        variable;
\o
\pset format aligned


-- ============================================================
-- Q13. VALIDACIONES DEL EXPERIMENTO
-- ============================================================

\echo ''
\echo 'Q13. VALIDACIONES'

SELECT
    validacion,
    resultado,
    esperado,
    ok,
    origen
FROM wine.h4_validaciones
ORDER BY validacion;

\pset format csv
\o salidas/wine/queries/postgresql/csv/13_validaciones_h4.csv
    SELECT
        validacion,
        resultado,
        esperado,
        ok,
        origen
    FROM wine.h4_validaciones
    ORDER BY validacion;
\o
\pset format aligned


-- ============================================================
-- Q14. DATASET AGREGADO PARA DASHBOARDS
-- ============================================================

\echo ''
\echo 'Q14. DATASET PARA DASHBOARDS'

SELECT
    particion,
    tipo_vino,
    quality,
    filas,
    grupos_unicos,
    alcohol_medio,
    density_media,
    volatile_acidity_media,
    chlorides_media,
    residual_sugar_media,
    sulphates_media
FROM wine.mv_h4_dashboard_quality
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    tipo_vino,
    quality;

\pset format csv
\o salidas/wine/queries/postgresql/csv/14_dashboard_quality_h4.csv
    SELECT
        particion,
        tipo_vino,
        quality,
        filas,
        grupos_unicos,
        alcohol_medio,
        density_media,
        volatile_acidity_media,
        chlorides_media,
        residual_sugar_media,
        sulphates_media
    FROM wine.mv_h4_dashboard_quality
    ORDER BY
        CASE particion
            WHEN 'train' THEN 1
            WHEN 'validation' THEN 2
            WHEN 'test' THEN 3
        END,
        tipo_vino,
        quality;
\o
\pset format aligned


-- ============================================================
-- Q15. RESUMEN FINAL
-- ============================================================

\echo ''
\echo 'Q15. RESUMEN FINAL'

SELECT
    (
        SELECT COUNT(*)
        FROM wine.v_h4_dataset
    )::integer AS filas_totales,

    (
        SELECT COUNT(
            DISTINCT wine_id
        )
        FROM wine.v_h4_dataset
    )::integer AS wine_id_unicos,

    (
        SELECT COUNT(
            DISTINCT grupo_duplicado
        )
        FROM wine.v_h4_dataset
    )::integer AS grupos_unicos,

    (
        SELECT COUNT(*)
        FROM wine.h4_validaciones
        WHERE ok
    )::integer AS validaciones_ok,

    (
        SELECT COUNT(*)
        FROM wine.h4_validaciones
        WHERE NOT ok
    )::integer AS validaciones_error,

    (
        SELECT COUNT(*)
        FROM wine.h4_perfil_variables
    )::integer AS perfiles_variables,

    (
        SELECT COUNT(*)
        FROM wine.h4_parametros_pipeline
    )::integer AS parametros_pipeline,

    (
        SELECT COUNT(*)
        FROM wine.mv_h4_dashboard_quality
    )::integer AS filas_dashboard;

\pset format csv
\o salidas/wine/queries/postgresql/csv/15_resumen_final_h4.csv
    SELECT
        (
            SELECT COUNT(*)
            FROM wine.v_h4_dataset
        )::integer AS filas_totales,

        (
            SELECT COUNT(
                DISTINCT wine_id
            )
            FROM wine.v_h4_dataset
        )::integer AS wine_id_unicos,

        (
            SELECT COUNT(
                DISTINCT grupo_duplicado
            )
            FROM wine.v_h4_dataset
        )::integer AS grupos_unicos,

        (
            SELECT COUNT(*)
            FROM wine.h4_validaciones
            WHERE ok
        )::integer AS validaciones_ok,

        (
            SELECT COUNT(*)
            FROM wine.h4_validaciones
            WHERE NOT ok
        )::integer AS validaciones_error,

        (
            SELECT COUNT(*)
            FROM wine.h4_perfil_variables
        )::integer AS perfiles_variables,

        (
            SELECT COUNT(*)
            FROM wine.h4_parametros_pipeline
        )::integer AS parametros_pipeline,

        (
            SELECT COUNT(*)
            FROM wine.mv_h4_dashboard_quality
        )::integer AS filas_dashboard;
\o
\pset format aligned


\echo ''
\echo '============================================================'
\echo 'TALLER H4 POSTGRESQL COMPLETADO'
\echo '15 consultas ejecutadas'
\echo '15 CSV generados'
\echo '============================================================'
