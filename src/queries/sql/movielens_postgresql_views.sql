-- ============================================================
-- VISTAS BI - MOVIELENS
-- ============================================================

CREATE OR REPLACE VIEW movielens.vw_peliculas_ratings AS
SELECT
    m.movie_id,
    m.title,
    m.genres_original AS generos,
    COUNT(r.rating) AS numero_ratings,
    COUNT(DISTINCT r.user_id) AS usuarios_distintos,
    ROUND(AVG(r.rating), 4) AS rating_medio,
    ROUND(MIN(r.rating), 2) AS rating_minimo,
    ROUND(MAX(r.rating), 2) AS rating_maximo,
    ROUND(STDDEV_POP(r.rating)::numeric, 4) AS desviacion_rating,
    COUNT(*) FILTER (WHERE r.rating >= 4.0) AS ratings_positivos,
    COUNT(*) FILTER (WHERE r.rating <= 2.0) AS ratings_bajos
FROM movielens.movies AS m
LEFT JOIN movielens.ratings AS r
    ON m.movie_id = r.movie_id
GROUP BY
    m.movie_id,
    m.title,
    m.genres_original;

