\set ON_ERROR_STOP on
\pset pager off
\timing on

\echo ''
\echo '============================================================'
\echo 'TALLER POSTGRESQL - MOVIELENS'
\echo '============================================================'

\echo ''
\echo 'M01. Inventario general'
SELECT
    (SELECT COUNT(*) FROM movielens.movies) AS movies,
    (SELECT COUNT(*) FROM movielens.ratings) AS ratings,
    (SELECT COUNT(*) FROM movielens.tags) AS tags,
    (SELECT COUNT(*) FROM movielens.links) AS links,
    (SELECT COUNT(*) FROM movielens.genres) AS genres;


\echo ''
\echo 'M02. Distribucion de ratings'
SELECT
    rating,
    COUNT(*) AS registros,
    ROUND(
        100.0 * COUNT(*) /
        SUM(COUNT(*)) OVER (),
        2
    ) AS porcentaje
FROM movielens.ratings
GROUP BY rating
ORDER BY rating;


\echo ''
\echo 'M03. Peliculas con mas valoraciones'
SELECT
    m.movie_id,
    m.title,
    COUNT(r.user_id) AS numero_ratings,
    ROUND(AVG(r.rating), 4) AS rating_medio
FROM movielens.movies AS m
JOIN movielens.ratings AS r
    ON r.movie_id = m.movie_id
GROUP BY m.movie_id, m.title
ORDER BY numero_ratings DESC, rating_medio DESC
LIMIT 20;


\echo ''
\echo 'M04. Mejores peliculas con minimo 50 votos'
SELECT
    m.movie_id,
    m.title,
    COUNT(*) AS numero_ratings,
    ROUND(AVG(r.rating), 4) AS rating_medio
FROM movielens.movies AS m
JOIN movielens.ratings AS r
    ON r.movie_id = m.movie_id
GROUP BY m.movie_id, m.title
HAVING COUNT(*) >= 50
ORDER BY rating_medio DESC, numero_ratings DESC
LIMIT 20;


\echo ''
\echo 'M05. Usuarios mas activos'
SELECT
    user_id,
    COUNT(*) AS ratings,
    ROUND(AVG(rating), 4) AS rating_medio,
    MIN(to_timestamp(rating_timestamp)) AS primera_actividad,
    MAX(to_timestamp(rating_timestamp)) AS ultima_actividad
FROM movielens.ratings
GROUP BY user_id
ORDER BY ratings DESC
LIMIT 20;


\echo ''
\echo 'M06. Popularidad y rating por genero'
SELECT
    g.genre,
    COUNT(DISTINCT mg.movie_id) AS peliculas,
    COUNT(r.user_id) AS ratings,
    ROUND(AVG(r.rating), 4) AS rating_medio
FROM movielens.genres AS g
JOIN movielens.movie_genres AS mg
    ON mg.genre_id = g.genre_id
LEFT JOIN movielens.ratings AS r
    ON r.movie_id = mg.movie_id
GROUP BY g.genre
ORDER BY ratings DESC, g.genre;


\echo ''
\echo 'M07. Tags mas frecuentes'
SELECT
    lower(btrim(tag)) AS tag_normalizado,
    COUNT(*) AS usos
FROM movielens.tags
GROUP BY lower(btrim(tag))
ORDER BY usos DESC, tag_normalizado
LIMIT 30;


\echo ''
\echo 'M08. Peliculas mas etiquetadas'
SELECT
    m.movie_id,
    m.title,
    COUNT(t.tag_id) AS numero_tags,
    COUNT(DISTINCT lower(btrim(t.tag))) AS tags_distintos
FROM movielens.movies AS m
JOIN movielens.tags AS t
    ON t.movie_id = m.movie_id
GROUP BY m.movie_id, m.title
ORDER BY numero_tags DESC, tags_distintos DESC
LIMIT 20;


\echo ''
\echo 'M09. Actividad mensual'
SELECT
    date_trunc(
        'month',
        to_timestamp(rating_timestamp)
    ) AS mes,
    COUNT(*) AS ratings,
    COUNT(DISTINCT user_id) AS usuarios_activos,
    ROUND(AVG(rating), 4) AS rating_medio
FROM movielens.ratings
GROUP BY 1
ORDER BY 1;


\echo ''
\echo 'M10. Peliculas sin ratings'
SELECT
    m.movie_id,
    m.title
FROM movielens.movies AS m
LEFT JOIN movielens.ratings AS r
    ON r.movie_id = m.movie_id
WHERE r.movie_id IS NULL
ORDER BY m.movie_id;


\echo ''
\echo 'M11. Ranking ponderado con minimo 20 votos'
WITH global AS (
    SELECT AVG(rating) AS media_global
    FROM movielens.ratings
),
peliculas AS (
    SELECT
        m.movie_id,
        m.title,
        COUNT(*) AS votos,
        AVG(r.rating) AS media
    FROM movielens.movies AS m
    JOIN movielens.ratings AS r
        ON r.movie_id = m.movie_id
    GROUP BY m.movie_id, m.title
)
SELECT
    p.movie_id,
    p.title,
    p.votos,
    ROUND(p.media, 4) AS rating_medio,
    ROUND(
        (
            p.votos::numeric /
            (p.votos + 20)
        ) * p.media
        +
        (
            20::numeric /
            (p.votos + 20)
        ) * g.media_global,
        4
    ) AS rating_ponderado
FROM peliculas AS p
CROSS JOIN global AS g
WHERE p.votos >= 20
ORDER BY rating_ponderado DESC, votos DESC
LIMIT 20;


\echo ''
\echo 'M12. Vista BI de peliculas'
SELECT *
FROM movielens.vw_peliculas_ratings
ORDER BY numero_ratings DESC
LIMIT 20;

\echo ''
\echo 'FIN TALLER MOVIELENS POSTGRESQL'
