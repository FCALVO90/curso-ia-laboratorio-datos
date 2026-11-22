\set ON_ERROR_STOP on

BEGIN;

DROP TABLE IF EXISTS penguins.observaciones CASCADE;

CREATE TABLE penguins.observaciones (
    penguin_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    species TEXT NOT NULL,
    island TEXT NOT NULL,

    bill_length_mm DOUBLE PRECISION,
    bill_depth_mm DOUBLE PRECISION,
    flipper_length_mm DOUBLE PRECISION,
    body_mass_g DOUBLE PRECISION,

    sex TEXT,
    year INTEGER NOT NULL,

    n_biometricas_disponibles INTEGER NOT NULL,
    biometria_completa BOOLEAN NOT NULL,
    sex_informado BOOLEAN NOT NULL,
    registro_completo BOOLEAN NOT NULL,

    CONSTRAINT ck_penguins_species
        CHECK (species IN ('Adelie', 'Chinstrap', 'Gentoo')),

    CONSTRAINT ck_penguins_island
        CHECK (island IN ('Biscoe', 'Dream', 'Torgersen')),

    CONSTRAINT ck_penguins_sex
        CHECK (
            sex IS NULL
            OR sex IN ('male', 'female')
        ),

    CONSTRAINT ck_penguins_year
        CHECK (year IN (2007, 2008, 2009)),

    CONSTRAINT ck_penguins_bill_length
        CHECK (
            bill_length_mm IS NULL
            OR bill_length_mm BETWEEN 20 AND 80
        ),

    CONSTRAINT ck_penguins_bill_depth
        CHECK (
            bill_depth_mm IS NULL
            OR bill_depth_mm BETWEEN 5 AND 40
        ),

    CONSTRAINT ck_penguins_flipper_length
        CHECK (
            flipper_length_mm IS NULL
            OR flipper_length_mm BETWEEN 100 AND 300
        ),

    CONSTRAINT ck_penguins_body_mass
        CHECK (
            body_mass_g IS NULL
            OR body_mass_g BETWEEN 1000 AND 10000
        ),

    CONSTRAINT ck_penguins_n_biometricas
        CHECK (
            n_biometricas_disponibles BETWEEN 0 AND 4
        ),

    CONSTRAINT ck_penguins_biometria_coherente
        CHECK (
            biometria_completa =
            (n_biometricas_disponibles = 4)
        ),

    CONSTRAINT ck_penguins_sex_coherente
        CHECK (
            sex_informado =
            (sex IS NOT NULL)
        ),

    CONSTRAINT ck_penguins_registro_coherente
        CHECK (
            registro_completo =
            (
                n_biometricas_disponibles = 4
                AND sex IS NOT NULL
            )
        )
);

CREATE INDEX idx_penguins_species
    ON penguins.observaciones(species);

CREATE INDEX idx_penguins_island
    ON penguins.observaciones(island);

CREATE INDEX idx_penguins_sex
    ON penguins.observaciones(sex);

CREATE INDEX idx_penguins_year
    ON penguins.observaciones(year);

CREATE INDEX idx_penguins_flipper_mass
    ON penguins.observaciones(
        flipper_length_mm,
        body_mass_g
    );

COMMIT;
