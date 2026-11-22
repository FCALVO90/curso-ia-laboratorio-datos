\set ON_ERROR_STOP on

BEGIN;

DROP TABLE IF EXISTS movielens.movie_genres CASCADE;
DROP TABLE IF EXISTS movielens.genres CASCADE;
DROP TABLE IF EXISTS movielens.tags CASCADE;
DROP TABLE IF EXISTS movielens.ratings CASCADE;
DROP TABLE IF EXISTS movielens.links CASCADE;
DROP TABLE IF EXISTS movielens.movies CASCADE;

-- ============================================================
-- MOVIES
-- ============================================================

CREATE TABLE movielens.movies (
    movie_id BIGINT PRIMARY KEY,
    title TEXT NOT NULL,
    genres_original TEXT NOT NULL
);

-- ============================================================
-- RATINGS
-- Una sola valoración por usuario/película según nuestros datos.
-- ============================================================

CREATE TABLE movielens.ratings (
    user_id INTEGER NOT NULL,
    movie_id BIGINT NOT NULL,
    rating NUMERIC(2,1) NOT NULL,
    rating_timestamp BIGINT NOT NULL,

    CONSTRAINT pk_movielens_ratings
        PRIMARY KEY (user_id, movie_id),

    CONSTRAINT fk_movielens_ratings_movie
        FOREIGN KEY (movie_id)
        REFERENCES movielens.movies(movie_id),

    CONSTRAINT ck_movielens_rating
        CHECK (
            rating BETWEEN 0.5 AND 5.0
            AND rating * 2 = trunc(rating * 2)
        )
);

-- ============================================================
-- TAGS
-- Conservamos cada registro original.
-- ============================================================

CREATE TABLE movielens.tags (
    tag_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    user_id INTEGER NOT NULL,
    movie_id BIGINT NOT NULL,
    tag TEXT NOT NULL,
    tag_timestamp BIGINT NOT NULL,

    CONSTRAINT fk_movielens_tags_movie
        FOREIGN KEY (movie_id)
        REFERENCES movielens.movies(movie_id),

    CONSTRAINT ck_movielens_tag_no_vacio
        CHECK (btrim(tag) <> '')
);

-- ============================================================
-- LINKS
-- movie_id es simultáneamente PK y FK.
-- tmdb_id admite NULL y NO lleva UNIQUE.
-- ============================================================

CREATE TABLE movielens.links (
    movie_id BIGINT PRIMARY KEY,
    imdb_id BIGINT NOT NULL,
    tmdb_id BIGINT,

    CONSTRAINT fk_movielens_links_movie
        FOREIGN KEY (movie_id)
        REFERENCES movielens.movies(movie_id),

    CONSTRAINT uq_movielens_imdb
        UNIQUE (imdb_id)
);

-- ============================================================
-- GENEROS NORMALIZADOS
-- ============================================================

CREATE TABLE movielens.genres (
    genre_id INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    genre TEXT NOT NULL UNIQUE
);

CREATE TABLE movielens.movie_genres (
    movie_id BIGINT NOT NULL,
    genre_id INTEGER NOT NULL,

    CONSTRAINT pk_movielens_movie_genres
        PRIMARY KEY (movie_id, genre_id),

    CONSTRAINT fk_movielens_movie_genres_movie
        FOREIGN KEY (movie_id)
        REFERENCES movielens.movies(movie_id),

    CONSTRAINT fk_movielens_movie_genres_genre
        FOREIGN KEY (genre_id)
        REFERENCES movielens.genres(genre_id)
);

-- ============================================================
-- INDICES
-- ============================================================

CREATE INDEX idx_movielens_ratings_movie
    ON movielens.ratings(movie_id);

CREATE INDEX idx_movielens_ratings_rating
    ON movielens.ratings(rating);

CREATE INDEX idx_movielens_ratings_timestamp
    ON movielens.ratings(rating_timestamp);

CREATE INDEX idx_movielens_tags_movie
    ON movielens.tags(movie_id);

CREATE INDEX idx_movielens_tags_user
    ON movielens.tags(user_id);

CREATE INDEX idx_movielens_tags_timestamp
    ON movielens.tags(tag_timestamp);

CREATE INDEX idx_movielens_movie_genres_genre
    ON movielens.movie_genres(genre_id);

COMMIT;
