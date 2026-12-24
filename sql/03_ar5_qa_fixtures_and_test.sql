-- ==============================================================================
-- 03_ar5_qa_fixtures_and_test.sql
-- Test Fixtures and Automated Test Runner for FKB-AR5 5.1 QA Validator
--
-- Target Schema : ar5_aas
-- Target CRS    : EPSG:25832 (ETRS89 / UTM zone 32N)
-- Coordinates   : Ås kommune (Solberg / Moer / Ås sentrum)
--
-- Artifacts Created:
--   1. ar5_aas.test_aoi
--      Bounding box polygon (600 m x 500 m = 300 daa) in Ås.
--   2. ar5_aas.endringsforslag_clean
--      Benchmark clean dataset: 7 contiguous, perfectly fitted polygons covering
--      test_aoi with zero overlaps, zero gaps, valid attribute matrix, and valid metadata.
--   3. ar5_aas.endringsforslag_errors
--      Defect dataset: contains 16 features intentionally injecting 1-2 typical errors
--      for EVERY rule AR5-01 through AR5-07.
--   4. Automated Test Runner & Assertions
--      Validates both datasets using ar5_aas.validate_ar5_layer, outputs diagnostic summaries,
--      and executes automated PL/pgSQL assertions ensuring CI/CD readiness.
-- ==============================================================================

CREATE SCHEMA IF NOT EXISTS ar5_aas;

-- ==============================================================================
-- 1. Create Test AOI (Area of Interest) in Ås (EPSG:25832)
--    Envelope: X [600000, 600600], Y [6614400, 6614900]
-- ==============================================================================
DROP TABLE IF EXISTS ar5_aas.test_aoi CASCADE;

CREATE TABLE ar5_aas.test_aoi (
    id SERIAL PRIMARY KEY,
    name VARCHAR(64) NOT NULL,
    area_m2 NUMERIC(12, 1) NOT NULL,
    area_daa NUMERIC(10, 2) NOT NULL,
    geom GEOMETRY(Polygon, 25832) NOT NULL
);

INSERT INTO ar5_aas.test_aoi (name, area_m2, area_daa, geom)
VALUES (
    'Test AOI Ås (Solberg/Moer)',
    300000.0,
    300.0,
    ST_SetSRID(ST_MakeEnvelope(600000.0, 6614400.0, 600600.0, 6614900.0), 25832)
);

CREATE INDEX idx_test_aoi_geom ON ar5_aas.test_aoi USING GIST (geom);
ANALYZE ar5_aas.test_aoi;

-- ==============================================================================
-- 2. Create Benchmark Clean Layer (ar5_aas.endringsforslag_clean)
--    7 perfectly tiled polygons with 100% valid topology, attributes, and dates.
-- ==============================================================================
DROP TABLE IF EXISTS ar5_aas.endringsforslag_clean CASCADE;

CREATE TABLE ar5_aas.endringsforslag_clean (
    id SERIAL PRIMARY KEY,
    artype INT NOT NULL,
    arskogbon INT NOT NULL,
    artreslag INT NOT NULL,
    argrunnf INT NOT NULL,
    datafangstdato DATE NOT NULL,
    verifiseringsdato DATE,
    opphav VARCHAR(32) NOT NULL,
    malemetode VARCHAR(32) NOT NULL,
    description TEXT,
    geom GEOMETRY(Polygon, 25832) NOT NULL
);

INSERT INTO ar5_aas.endringsforslag_clean (
    id, artype, arskogbon, artreslag, argrunnf, 
    datafangstdato, verifiseringsdato, opphav, malemetode, description, geom
)
VALUES
    -- Polygon 1: North-West Forest (artype 30, bon 12, treslag 31, grunnf 41) - Area: 60,000 m²
    (1, 30, 12, 31, 41, '2026-05-15', '2026-06-01', 'nibio', 'sOrto', 'North-west productive spruce forest',
     ST_SetSRID(ST_MakeEnvelope(600000.0, 6614700.0, 600300.0, 6614900.0), 25832)),

    -- Polygon 2: North-East Wooded Mire (artype 60, bon 14, treslag 32, grunnf 45) - Area: 60,000 m² (FKB-AR5 5.1 permitted wooded mire)
    (2, 60, 14, 32, 45, '2026-05-15', '2026-06-01', 'nibio', 'sOrto', 'North-east wooded ombrotrophic mire (trebevokst myr: bon=14, treslag=32, grunnf=45)',
     ST_SetSRID(ST_MakeEnvelope(600300.0, 6614700.0, 600600.0, 6614900.0), 25832)),

    -- Polygon 3: Mid-West Wooded Pasture (artype 23, bon 98, treslag 31, grunnf 42) - Area: 30,000 m² (FKB-AR5 5.1 permitted wooded pasture)
    (3, 23, 98, 31, 42, '2026-05-15', '2026-06-01', 'komm', 'sFelt', 'Mid-west wooded cultivated pasture (trebesatt innmarksbeite: bon=98, treslag=31, grunnf=42)',
     ST_SetSRID(ST_MakeEnvelope(600000.0, 6614550.0, 600200.0, 6614700.0), 25832)),

    -- Polygon 4: Mid-Center Arable Land (artype 21, bon 98, treslag 98, grunnf 43) - Area: 37,500 m²
    (4, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto', 'Center arable crop field (fulldyrka)',
     ST_SetSRID(ST_MakeEnvelope(600200.0, 6614550.0, 600450.0, 6614700.0), 25832)),

    -- Polygon 5: Mid-East Farmstead / Built-up (artype 11, bon 98, treslag 98, grunnf 98) - Area: 22,500 m²
    (5, 11, 98, 98, 98, '2026-05-15', '2026-06-01', 'komm', 'sFelt', 'East farmyard and agricultural buildings',
     ST_SetSRID(ST_MakeEnvelope(600450.0, 6614550.0, 600600.0, 6614700.0), 25832)),

    -- Polygon 6: South-West Arable Land (artype 21, bon 98, treslag 98, grunnf 44) - Area: 52,500 m²
    (6, 21, 98, 98, 44, '2026-05-15', '2026-06-01', 'nibio', 'sOrto', 'South-west continuous grain field',
     ST_SetSRID(ST_MakeEnvelope(600000.0, 6614400.0, 600350.0, 6614550.0), 25832)),

    -- Polygon 7: South-East Pine Forest (artype 30, bon 14, treslag 33, grunnf 42) - Area: 37,500 m²
    (7, 30, 14, 33, 42, '2026-05-15', '2026-06-01', 'nibio', 'sOrto', 'South-east pine forest on shallow soil',
     ST_SetSRID(ST_MakeEnvelope(600350.0, 6614400.0, 600600.0, 6614550.0), 25832));

CREATE INDEX idx_endringsforslag_clean_geom ON ar5_aas.endringsforslag_clean USING GIST (geom);
ANALYZE ar5_aas.endringsforslag_clean;

-- ==============================================================================
-- 3. Create Defect Layer (ar5_aas.endringsforslag_errors)
--    Contains intentional violations for EVERY rule AR5-01 through AR5-07.
-- ==============================================================================
DROP TABLE IF EXISTS ar5_aas.endringsforslag_errors CASCADE;

CREATE TABLE ar5_aas.endringsforslag_errors (
    id INT PRIMARY KEY,
    artype INT NOT NULL,
    arskogbon INT NOT NULL,
    artreslag INT NOT NULL,
    argrunnf INT NOT NULL,
    datafangstdato DATE,
    verifiseringsdato DATE,
    opphav VARCHAR(32),
    malemetode VARCHAR(32),
    defect_rule VARCHAR(16) NOT NULL,
    defect_description TEXT NOT NULL,
    geom GEOMETRY(Geometry, 25832)
);

INSERT INTO ar5_aas.endringsforslag_errors (
    id, artype, arskogbon, artreslag, argrunnf,
    datafangstdato, verifiseringsdato, opphav, malemetode,
    defect_rule, defect_description, geom
)
VALUES
    -- -------------------------------------------------------------------------
    -- RULE AR5-01 (Geometry Defects: self-intersection bowtie and empty geom)
    -- -------------------------------------------------------------------------
    (1, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-01', 'Self-intersecting bowtie polygon (figure-8 invalid topology)',
     ST_SetSRID(ST_GeomFromText('POLYGON((600020 6614880, 600120 6614780, 600020 6614780, 600120 6614880, 600020 6614880))'), 25832)),

    (2, 30, 12, 31, 41, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-01', 'Empty polygon geometry (ST_IsEmpty = true)',
     ST_SetSRID(ST_GeomFromText('POLYGON EMPTY'), 25832)),

    -- -------------------------------------------------------------------------
    -- RULE AR5-02 (Topology - Overlaps: features 3 and 4 overlap by 2,600 m²)
    -- -------------------------------------------------------------------------
    (3, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-02', 'Polygon base for overlap (X: 600150..600300, Y: 6614750..6614880)',
     ST_SetSRID(ST_MakeEnvelope(600150.0, 6614750.0, 600300.0, 6614880.0), 25832)),

    (4, 23, 98, 98, 42, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-02', 'Polygon encroaching into feature 3 by 20 m (area 2600 m²)',
     ST_SetSRID(ST_MakeEnvelope(600280.0, 6614750.0, 600420.0, 6614880.0), 25832)),

    -- -------------------------------------------------------------------------
    -- RULE AR5-04 (Topology - Redundant Boundary: features 5 & 6 share edge with identical codes)
    -- -------------------------------------------------------------------------
    (5, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-04', 'Adjacent polygon south with identical AR5 quartet (21,98,98,43)',
     ST_SetSRID(ST_MakeEnvelope(600100.0, 6614580.0, 600250.0, 6614660.0), 25832)),

    (6, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-04', 'Adjacent polygon north with identical AR5 quartet (21,98,98,43) sharing 150 m border',
     ST_SetSRID(ST_MakeEnvelope(600100.0, 6614660.0, 600250.0, 6614740.0), 25832)),

    -- -------------------------------------------------------------------------
    -- RULE AR5-05 (Minsteareal: sub-MMU interior polygons not touching AOI perimeter)
    -- -------------------------------------------------------------------------
    (7, 21, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-05', 'Interior parcel with area 300 m² (< 500 m² threshold for artype 21)',
     ST_SetSRID(ST_MakeEnvelope(600450.0, 6614720.0, 600470.0, 6614735.0), 25832)),

    (8, 30, 12, 31, 41, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-05', 'Interior forest stand with area 1,200 m² (< 2000 m² threshold for artype 30)',
     ST_SetSRID(ST_MakeEnvelope(600480.0, 6614750.0, 600520.0, 6614780.0), 25832)),

    -- -------------------------------------------------------------------------
    -- RULE AR5-06 (Attribute Matrix: illegal combinations of FKB-AR5 5.1 code lists)
    -- -------------------------------------------------------------------------
    (9, 21, 12, 31, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-06', 'Arable land (artype 21) coded with forestry parameters bon=12, treslag=31',
     ST_SetSRID(ST_MakeEnvelope(600100.0, 6614480.0, 600250.0, 6614560.0), 25832)),

    (10, 60, 98, 98, 41, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-06', 'Mire (artype 60 Myr) erroneously assigned mineral soil grunnf=41 instead of 45',
     ST_SetSRID(ST_MakeEnvelope(600260.0, 6614480.0, 600400.0, 6614560.0), 25832)),

    (11, 11, 98, 98, 43, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-06', 'Built-up area (artype 11) assigned agricultural soil grunnf=43 instead of 98',
     ST_SetSRID(ST_MakeEnvelope(600410.0, 6614480.0, 600550.0, 6614560.0), 25832)),

    (12, 30, 99, 99, 41, '2026-05-15', '2026-06-01', 'nibio', 'sOrto',
     'AR5-06', 'Forest (artype 30) with invalid code combinations bon=99, treslag=99',
     ST_SetSRID(ST_MakeEnvelope(600100.0, 6614410.0, 600250.0, 6614470.0), 25832)),

    -- -------------------------------------------------------------------------
    -- RULE AR5-07 (Metadata & Dates: null dates, future dates, invalid chronology)
    -- -------------------------------------------------------------------------
    (13, 21, 98, 98, 43, NULL, '2026-06-01', 'nibio', 'sOrto',
     'AR5-07', 'Missing mandatory datafangstdato (NULL)',
     ST_SetSRID(ST_MakeEnvelope(600260.0, 6614410.0, 600380.0, 6614470.0), 25832)),

    (14, 21, 98, 98, 43, CURRENT_DATE + INTERVAL '30 days', '2026-06-01', 'nibio', 'sOrto',
     'AR5-07', 'Capture date situated in the future (> CURRENT_DATE)',
     ST_SetSRID(ST_MakeEnvelope(600390.0, 6614410.0, 600480.0, 6614470.0), 25832)),

    (15, 21, 98, 98, 43, '2026-06-01', '2025-01-01', 'nibio', 'sOrto',
     'AR5-07', 'Chronology error: verification date earlier than capture date',
     ST_SetSRID(ST_MakeEnvelope(600490.0, 6614410.0, 600580.0, 6614470.0), 25832)),

    (16, 21, 98, 98, 43, '2026-05-15', '2026-06-01', '', NULL,
     'AR5-07', 'Missing mandatory opphav (blank) and missing målemetode (NULL)',
     ST_SetSRID(ST_MakeEnvelope(600450.0, 6614600.0, 600580.0, 6614700.0), 25832));

-- Note: In ar5_aas.endringsforslag_errors, the south-west zone X:[600000..600080], Y:[6614400..6614480]
-- is deliberately left uncovered inside ar5_aas.test_aoi, triggering rule AR5-03 (Topology - Gaps).

CREATE INDEX idx_endringsforslag_errors_geom ON ar5_aas.endringsforslag_errors USING GIST (geom);
ANALYZE ar5_aas.endringsforslag_errors;

-- ==============================================================================
-- 4. Execute Automated QA Validation & Summary Reports
-- ==============================================================================

\echo '----------------------------------------------------------------------'
\echo 'RUNNING VALIDATION ON BENCHMARK CLEAN DATASET (ar5_aas.endringsforslag_clean)'
\echo '----------------------------------------------------------------------'

SELECT 
    'CLEAN LAYER VALIDATION' AS test_suite,
    count(*) AS total_violations,
    CASE 
        WHEN count(*) = 0 THEN 'PASS: Exactly 0 violations detected' 
        ELSE 'FAIL: Unexpected violations found' 
    END AS status
FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_clean'::regclass, 'ar5_aas.test_aoi'::regclass);

\echo '----------------------------------------------------------------------'
\echo 'RUNNING VALIDATION ON DEFECT DATASET (ar5_aas.endringsforslag_errors)'
\echo '----------------------------------------------------------------------'

-- Aggregate summary grouped by Rule and Severity
SELECT 
    v.rule_id,
    v.severity,
    count(*) AS violation_count,
    string_agg(DISTINCT COALESCE(v.feature_id::text, 'GAP'), ', ' ORDER BY COALESCE(v.feature_id::text, 'GAP')) AS affected_features,
    min(v.message) AS sample_diagnostic_message
FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_errors'::regclass, 'ar5_aas.test_aoi'::regclass) v
GROUP BY v.rule_id, v.severity
ORDER BY v.rule_id, v.severity;

-- Detailed listing of all detected violations
SELECT 
    v.rule_id,
    v.severity,
    COALESCE(v.feature_id::text, 'N/A (Layer Gap)') AS feature_id,
    v.area_m2,
    v.message
FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_errors'::regclass, 'ar5_aas.test_aoi'::regclass) v
ORDER BY v.rule_id, v.feature_id NULLS LAST;

-- ==============================================================================
-- 5. Automated Regression Test Assertions (PL/pgSQL Block)
-- ==============================================================================
DO $$
DECLARE
    v_clean_count INT;
    v_distinct_rules INT;
    v_missing_rules TEXT;
BEGIN
    -- Assertion 1: Clean layer must produce exactly 0 violations
    SELECT count(*) INTO v_clean_count
    FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_clean'::regclass, 'ar5_aas.test_aoi'::regclass);

    IF v_clean_count != 0 THEN
        RAISE EXCEPTION 'QA REGRESSION FAILED: Clean fixture produced % violations (expected 0)', v_clean_count;
    END IF;

    -- Assertion 2: Error fixture must trigger all 7 rules AR5-01 through AR5-07
    SELECT count(DISTINCT rule_id) INTO v_distinct_rules
    FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_errors'::regclass, 'ar5_aas.test_aoi'::regclass);

    IF v_distinct_rules < 7 THEN
        SELECT string_agg(expected_rule, ', ') INTO v_missing_rules
        FROM (
            VALUES ('AR5-01'), ('AR5-02'), ('AR5-03'), ('AR5-04'), ('AR5-05'), ('AR5-06'), ('AR5-07')
        ) AS r(expected_rule)
        WHERE expected_rule NOT IN (
            SELECT DISTINCT rule_id 
            FROM ar5_aas.validate_ar5_layer('ar5_aas.endringsforslag_errors'::regclass, 'ar5_aas.test_aoi'::regclass)
        );

        RAISE EXCEPTION 'QA REGRESSION FAILED: Error fixture triggered only % / 7 rules. Missing rules: %', 
            v_distinct_rules, v_missing_rules;
    END IF;

    RAISE NOTICE '================================================================';
    RAISE NOTICE 'SUCCESS: All FKB-AR5 5.1 QA validation tests completed successfully!';
    RAISE NOTICE '- Benchmark clean fixture: 0 violations (PASS)';
    RAISE NOTICE '- Defect fixture: All 7 rules AR5-01..AR5-07 triggered and verified (PASS)';
    RAISE NOTICE '================================================================';
END $$;
