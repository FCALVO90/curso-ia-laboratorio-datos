-- ============================================================
-- H4 - WINE
-- Particiones reproducibles y control anti-fuga
-- PostgreSQL
--
-- La tabla wine.mediciones NO se modifica.
-- Se registra exclusivamente la asignacion H4:
--
-- wine_id -> grupo_duplicado -> particion
-- ============================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS wine;

DROP TABLE IF EXISTS wine.particiones_h4;

CREATE TABLE wine.particiones_h4 (
    wine_id BIGINT PRIMARY KEY,
    grupo_duplicado CHAR(64) NOT NULL,
    particion VARCHAR(10) NOT NULL,
    semilla INTEGER NOT NULL DEFAULT 42,
    experimento VARCHAR(50) NOT NULL DEFAULT 'H4_WINE_SPLIT',
    fecha_registro TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT fk_particiones_h4_wine
        FOREIGN KEY (wine_id)
        REFERENCES wine.mediciones(wine_id),

    CONSTRAINT ck_particiones_h4_particion
        CHECK (
            particion IN ('train', 'validation', 'test')
        ),

    CONSTRAINT ck_particiones_h4_hash
        CHECK (
            char_length(grupo_duplicado) = 64
        )
);

CREATE INDEX idx_particiones_h4_particion
    ON wine.particiones_h4(particion);

CREATE INDEX idx_particiones_h4_grupo
    ON wine.particiones_h4(grupo_duplicado);

COMMIT;


-- ============================================================
-- VALIDACIONES
-- ============================================================

SELECT
    COUNT(*) AS filas_registradas,
    COUNT(DISTINCT wine_id) AS wine_id_unicos
FROM wine.particiones_h4;


SELECT
    particion,
    COUNT(*) AS filas,
    ROUND(
        COUNT(*) * 100.0 /
        SUM(COUNT(*)) OVER (),
        2
    ) AS porcentaje
FROM wine.particiones_h4
GROUP BY particion
ORDER BY
    CASE particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END;


-- Un grupo duplicado nunca debe aparecer
-- en mas de una particion.

SELECT
    grupo_duplicado,
    COUNT(DISTINCT particion) AS numero_particiones
FROM wine.particiones_h4
GROUP BY grupo_duplicado
HAVING COUNT(DISTINCT particion) > 1;


-- Todos los wine_id deben existir en mediciones.

SELECT
    COUNT(*) AS wine_id_sin_medicion
FROM wine.particiones_h4 p
LEFT JOIN wine.mediciones m
    ON m.wine_id = p.wine_id
WHERE m.wine_id IS NULL;


-- Ninguna medicion debe quedarse fuera.

SELECT
    COUNT(*) AS mediciones_sin_particion
FROM wine.mediciones m
LEFT JOIN wine.particiones_h4 p
    ON p.wine_id = m.wine_id
WHERE p.wine_id IS NULL;


-- Distribucion quality por particion.

SELECT
    p.particion,
    m.quality,
    COUNT(*) AS filas
FROM wine.particiones_h4 p
JOIN wine.mediciones m
    ON m.wine_id = p.wine_id
GROUP BY
    p.particion,
    m.quality
ORDER BY
    CASE p.particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END,
    m.quality;


-- Comprobacion especifica de quality = 9.

SELECT
    p.particion,
    COUNT(*) AS quality_9
FROM wine.particiones_h4 p
JOIN wine.mediciones m
    ON m.wine_id = p.wine_id
WHERE m.quality = 9
GROUP BY p.particion
ORDER BY
    CASE p.particion
        WHEN 'train' THEN 1
        WHEN 'validation' THEN 2
        WHEN 'test' THEN 3
    END;
