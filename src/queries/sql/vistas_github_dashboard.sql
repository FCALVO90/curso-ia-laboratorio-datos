-- ============================================================================
-- PROYECTO: GITHUB ARCHIVE
-- OBJETIVO: CREAR VISTAS PARA GRAFANA Y SUPERSET
-- ESQUEMA: github
-- BASE DE DATOS: curso_ia
-- ============================================================================
-- Las vistas no modifican ni eliminan las tablas originales.
-- ============================================================================

-- ============================================================================
-- 1. VISTA PRINCIPAL: DETALLE DE EVENTOS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_detalle_eventos AS
SELECT
    g.github_id,
    g.id AS evento_id,
    g.type AS tipo_evento,
    g.public,
    g.created_at::timestamptz AS fecha_evento,
    a.id AS actor_id,
    a.login AS actor_login,
    a.display_login AS actor_display_login,
    a.url AS actor_url,
    r.id AS repositorio_id,
    r.name AS repositorio,
    r.url AS repositorio_url,
    o.id AS organizacion_id,
    o.login AS organizacion_login,
    CASE WHEN p.github_id IS NOT NULL THEN TRUE ELSE FALSE END AS tiene_payload
FROM github.github_ids g
LEFT JOIN github.actor a
    ON g.github_id = a.github_id
LEFT JOIN github.repo r
    ON g.github_id = r.github_id
LEFT JOIN github.organizations o
    ON g.github_id = o.github_id
LEFT JOIN github.payloads p
    ON g.github_id = p.github_id;


-- ============================================================================
-- 2. KPIs GENERALES
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_kpis AS
SELECT
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT tipo_evento) AS tipos_evento,
    COUNT(DISTINCT actor_login) AS actores_unicos,
    COUNT(DISTINCT repositorio) AS repositorios_unicos,
    COUNT(DISTINCT organizacion_login) AS organizaciones_unicas,
    COUNT(*) FILTER (WHERE tiene_payload) AS eventos_con_payload,
    COUNT(*) FILTER (WHERE NOT tiene_payload) AS eventos_sin_payload,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE tiene_payload)
        / NULLIF(COUNT(*), 0),
        2
    ) AS porcentaje_eventos_con_payload,
    MIN(fecha_evento) AS primera_fecha,
    MAX(fecha_evento) AS ultima_fecha
FROM github.vw_github_detalle_eventos;


-- ============================================================================
-- 3. ACTIVIDAD TEMPORAL DIARIA
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_actividad_temporal AS
SELECT
    DATE_TRUNC('day', fecha_evento) AS time,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT actor_login) AS actores_activos,
    COUNT(DISTINCT repositorio) AS repositorios_activos,
    COUNT(DISTINCT organizacion_login) AS organizaciones_activas
FROM github.vw_github_detalle_eventos
GROUP BY DATE_TRUNC('day', fecha_evento);


-- ============================================================================
-- 4. ACTIVIDAD TEMPORAL POR HORA
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_actividad_horaria AS
SELECT
    DATE_TRUNC('hour', fecha_evento) AS time,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT actor_login) AS actores_activos,
    COUNT(DISTINCT repositorio) AS repositorios_activos
FROM github.vw_github_detalle_eventos
GROUP BY DATE_TRUNC('hour', fecha_evento);


-- ============================================================================
-- 5. DISTRIBUCIÓN POR TIPO DE EVENTO
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_eventos_tipo AS
SELECT
    tipo_evento,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT actor_login) AS actores_unicos,
    COUNT(DISTINCT repositorio) AS repositorios_unicos,
    ROUND(
        100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER (), 0),
        2
    ) AS porcentaje
FROM github.vw_github_detalle_eventos
GROUP BY tipo_evento;


-- ============================================================================
-- 6. RANKING DE ACTORES
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_top_actores AS
SELECT
    actor_id,
    actor_login,
    actor_display_login,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT tipo_evento) AS tipos_evento,
    COUNT(DISTINCT repositorio) AS repositorios_distintos,
    MIN(fecha_evento) AS primera_actividad,
    MAX(fecha_evento) AS ultima_actividad,
    RANK() OVER (ORDER BY COUNT(*) DESC) AS ranking
FROM github.vw_github_detalle_eventos
WHERE actor_login IS NOT NULL
GROUP BY
    actor_id,
    actor_login,
    actor_display_login;


-- ============================================================================
-- 7. RANKING DE REPOSITORIOS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_top_repositorios AS
SELECT
    repositorio_id,
    repositorio,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT actor_login) AS actores_distintos,
    COUNT(DISTINCT tipo_evento) AS tipos_evento,
    MIN(fecha_evento) AS primera_actividad,
    MAX(fecha_evento) AS ultima_actividad,
    RANK() OVER (ORDER BY COUNT(*) DESC) AS ranking
FROM github.vw_github_detalle_eventos
WHERE repositorio IS NOT NULL
GROUP BY
    repositorio_id,
    repositorio;


-- ============================================================================
-- 8. RANKING DE ORGANIZACIONES
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_top_organizaciones AS
SELECT
    organizacion_id,
    organizacion_login,
    COUNT(*) AS total_eventos,
    COUNT(DISTINCT actor_login) AS actores_distintos,
    COUNT(DISTINCT repositorio) AS repositorios_distintos,
    MIN(fecha_evento) AS primera_actividad,
    MAX(fecha_evento) AS ultima_actividad,
    RANK() OVER (ORDER BY COUNT(*) DESC) AS ranking
FROM github.vw_github_detalle_eventos
WHERE organizacion_login IS NOT NULL
GROUP BY
    organizacion_id,
    organizacion_login;


-- ============================================================================
-- 9. ANÁLISIS DE COMMITS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_commits AS
SELECT
    commits_id,
    sha,
    message,
    "distinct" AS commit_distinct,
    url,
    payload_id,
    author_email,
    author_name,
    LENGTH(message) AS longitud_mensaje,
    CASE
        WHEN message IS NULL OR TRIM(message) = '' THEN 'Sin mensaje'
        WHEN LENGTH(message) < 20 THEN 'Mensaje corto'
        WHEN LENGTH(message) < 80 THEN 'Mensaje medio'
        ELSE 'Mensaje largo'
    END AS categoria_mensaje
FROM github.commits;


-- ============================================================================
-- 10. ACTIVIDAD DE AUTORES DE COMMITS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_actividad_commits AS
SELECT
    author_name,
    author_email,
    COUNT(*) AS total_commits,
    COUNT(DISTINCT sha) AS sha_unicos,
    COUNT(*) FILTER (WHERE commit_distinct IS TRUE) AS commits_distinct,
    COUNT(*) FILTER (WHERE commit_distinct IS FALSE) AS commits_no_distinct,
    ROUND(AVG(longitud_mensaje), 2) AS longitud_media_mensaje,
    RANK() OVER (ORDER BY COUNT(*) DESC) AS ranking
FROM github.vw_github_commits
GROUP BY
    author_name,
    author_email;


-- ============================================================================
-- 11. ANÁLISIS DE MENSAJES DE COMMITS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_mensajes_commits AS
SELECT
    categoria_mensaje,
    COUNT(*) AS total_commits,
    ROUND(AVG(longitud_mensaje), 2) AS longitud_media,
    MIN(longitud_mensaje) AS longitud_minima,
    MAX(longitud_mensaje) AS longitud_maxima
FROM github.vw_github_commits
GROUP BY categoria_mensaje;


-- ============================================================================
-- 12. CALIDAD Y COBERTURA DE LOS DATOS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_calidad_datos AS
SELECT
    COUNT(*) AS total_eventos,
    COUNT(*) FILTER (WHERE actor_login IS NOT NULL) AS eventos_con_actor,
    COUNT(*) FILTER (WHERE repositorio IS NOT NULL) AS eventos_con_repo,
    COUNT(*) FILTER (WHERE tiene_payload) AS eventos_con_payload,
    COUNT(*) FILTER (WHERE organizacion_login IS NOT NULL) AS eventos_con_organizacion,
    COUNT(*) FILTER (WHERE fecha_evento IS NOT NULL) AS eventos_con_fecha,
    COUNT(*) FILTER (WHERE tipo_evento IS NULL) AS eventos_sin_tipo,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE actor_login IS NOT NULL)
        / NULLIF(COUNT(*), 0),
        2
    ) AS porcentaje_con_actor,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE repositorio IS NOT NULL)
        / NULLIF(COUNT(*), 0),
        2
    ) AS porcentaje_con_repo,
    ROUND(
        100.0 * COUNT(*) FILTER (WHERE tiene_payload)
        / NULLIF(COUNT(*), 0),
        2
    ) AS porcentaje_con_payload
FROM github.vw_github_detalle_eventos;


-- ============================================================================
-- 13. RESUMEN DE COMMITS
-- ============================================================================
CREATE OR REPLACE VIEW github.vw_github_resumen_commits AS
SELECT
    COUNT(*) AS total_commits,
    COUNT(DISTINCT sha) AS sha_unicos,
    COUNT(DISTINCT author_email) AS autores_email,
    COUNT(DISTINCT author_name) AS autores_nombre,
    COUNT(*) FILTER (WHERE message IS NULL OR TRIM(message) = '') AS commits_sin_mensaje,
    COUNT(*) FILTER (WHERE author_email IS NULL) AS commits_sin_email,
    ROUND(AVG(LENGTH(message)), 2) AS longitud_media_mensaje
FROM github.commits;


-- ============================================================================
-- FIN DE CREACIÓN DE VISTAS
-- ============================================================================
