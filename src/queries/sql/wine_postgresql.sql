\set ON_ERROR_STOP on

BEGIN;

DROP TABLE IF EXISTS wine.mediciones CASCADE;

CREATE TABLE wine.mediciones (
    wine_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    tipo_vino TEXT NOT NULL,

    fixed_acidity DOUBLE PRECISION NOT NULL,
    volatile_acidity DOUBLE PRECISION NOT NULL,
    citric_acid DOUBLE PRECISION NOT NULL,
    residual_sugar DOUBLE PRECISION NOT NULL,
    chlorides DOUBLE PRECISION NOT NULL,
    free_sulfur_dioxide DOUBLE PRECISION NOT NULL,
    total_sulfur_dioxide DOUBLE PRECISION NOT NULL,
    density DOUBLE PRECISION NOT NULL,
    ph DOUBLE PRECISION NOT NULL,
    sulphates DOUBLE PRECISION NOT NULL,
    alcohol DOUBLE PRECISION NOT NULL,
    quality INTEGER NOT NULL,

    CONSTRAINT ck_wine_tipo
        CHECK (tipo_vino IN ('red', 'white')),

    CONSTRAINT ck_wine_fixed_acidity
        CHECK (fixed_acidity >= 0),

    CONSTRAINT ck_wine_volatile_acidity
        CHECK (volatile_acidity >= 0),

    CONSTRAINT ck_wine_citric_acid
        CHECK (citric_acid >= 0),

    CONSTRAINT ck_wine_residual_sugar
        CHECK (residual_sugar >= 0),

    CONSTRAINT ck_wine_chlorides
        CHECK (chlorides >= 0),

    CONSTRAINT ck_wine_free_so2
        CHECK (free_sulfur_dioxide >= 0),

    CONSTRAINT ck_wine_total_so2
        CHECK (total_sulfur_dioxide >= 0),

    CONSTRAINT ck_wine_density
        CHECK (density > 0),

    CONSTRAINT ck_wine_ph
        CHECK (ph BETWEEN 0 AND 14),

    CONSTRAINT ck_wine_sulphates
        CHECK (sulphates >= 0),

    CONSTRAINT ck_wine_alcohol
        CHECK (alcohol BETWEEN 0 AND 100),

    CONSTRAINT ck_wine_quality
        CHECK (quality BETWEEN 0 AND 10)
);

CREATE INDEX idx_wine_tipo
    ON wine.mediciones(tipo_vino);

CREATE INDEX idx_wine_quality
    ON wine.mediciones(quality);

CREATE INDEX idx_wine_tipo_quality
    ON wine.mediciones(tipo_vino, quality);

CREATE INDEX idx_wine_alcohol
    ON wine.mediciones(alcohol);

COMMIT;
