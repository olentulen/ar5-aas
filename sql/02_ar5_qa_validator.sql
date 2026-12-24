-- ==============================================================================
-- 02_ar5_qa_validator.sql
-- PostGIS QA Validator for FKB-AR5 5.1 Land Resource Specification
--
-- Target Schema : ar5_aas
-- Target CRS    : EPSG:25832 (ETRS89 / UTM zone 32N)
--
-- Function:
--   ar5_aas.validate_ar5_layer(target_table regclass, aoi_table regclass)
--
-- Returns Table:
--   rule_id     VARCHAR(16)   -- Code of the violated FKB-AR5 rule (AR5-01..AR5-07)
--   severity    VARCHAR(16)   -- Severity level: 'error' (blocking) or 'warning'
--   feature_id  BIGINT        -- ID of the violating feature (or NULL for layer gaps)
--   message     TEXT          -- Diagnostic message detailing the violation
--   area_m2     NUMERIC(12,3) -- Area in m² of the defect (or 0 for linear defects)
--   geom        GEOMETRY      -- Defect geometry (point, line, or polygon in EPSG:25832)
--
-- Implemented FKB-AR5 5.1 Rules:
--   1. AR5-01 (Geometry)          : Invalid (ST_IsValid=false), empty, or non-polygonal geoms.
--   2. AR5-02 (Topology - Overlap): Polygons overlapping > 0.05 m² (heldekkende flate breach).
--   3. AR5-03 (Topology - Gaps)   : Gaps/holes inside AOI uncovered by any polygon (> 0.5 m²).
--   4. AR5-04 (Topology - Redund.): Adjacent polygons with identical (artype, arskogbon,
--                                   artreslag, argrunnf) sharing linear edge > 0.1 m.
--   5. AR5-05 (Minsteareal - MMU) : Polygons below minimum mapping unit (< 500 m² for
--                                   artype 21,22,23; < 2000 m² for 30,50,60), excluding
--                                   boundary-clipped polygons intersecting AOI boundary.
--   6. AR5-06 (Attribute Matrix)  : Disallowed combinations of AR5 classification codes:
--                                   - artype = 30 requires arskogbon IN (11..15) & artreslag IN (31..39)
--                                   - artreslag != 98 only permitted on artype IN (23, 30, 60)
--                                   - arskogbon != 98 only permitted on artype IN (30, 60)
--                                   - artype IN (11,12,70,81,82,99) requires argrunnf=98
--                                   - artype = 60 (Myr) requires argrunnf=45
--                                   - artype IN (21,22,23,30,50) requires argrunnf IN (41..46)
--   7. AR5-07 (Metadata & Dates)  : Null/future capture dates, verifisering < datafangst,
--                                   or missing/blank opphav or målemetode.
-- ==============================================================================

CREATE SCHEMA IF NOT EXISTS ar5_aas;

CREATE OR REPLACE FUNCTION ar5_aas.validate_ar5_layer(
    target_table regclass,
    aoi_table regclass DEFAULT NULL
)
RETURNS TABLE (
    rule_id VARCHAR(16),
    severity VARCHAR(16),
    feature_id BIGINT,
    message TEXT,
    area_m2 NUMERIC(12, 3),
    geom GEOMETRY
)
LANGUAGE plpgsql
AS $$
DECLARE
    col_id TEXT;
    col_geom TEXT;
    col_male TEXT;
    aoi_geom_col TEXT;
    has_aoi BOOLEAN := (aoi_table IS NOT NULL);
BEGIN
    -- -------------------------------------------------------------------------
    -- 0. Introspect Target Layer Schema
    -- -------------------------------------------------------------------------
    -- Detect primary key / identifier column
    SELECT attname INTO col_id
    FROM pg_attribute
    WHERE attrelid = target_table 
      AND attname IN ('id', 'ogc_fid', 'gid') 
      AND NOT attisdropped
    ORDER BY CASE attname WHEN 'id' THEN 1 WHEN 'ogc_fid' THEN 2 ELSE 3 END
    LIMIT 1;

    IF col_id IS NULL THEN
        col_id := 'id';
    END IF;

    -- Detect geometry column
    SELECT attname INTO col_geom
    FROM pg_attribute
    WHERE attrelid = target_table 
      AND attname IN ('geom', 'geometry', 'the_geom') 
      AND NOT attisdropped
    ORDER BY CASE attname WHEN 'geom' THEN 1 WHEN 'geometry' THEN 2 ELSE 3 END
    LIMIT 1;

    IF col_geom IS NULL THEN
        col_geom := 'geom';
    END IF;

    -- Detect acquisition method column (målemetode / malemetode)
    SELECT attname INTO col_male
    FROM pg_attribute
    WHERE attrelid = target_table 
      AND attname IN ('malemetode', 'målemetode') 
      AND NOT attisdropped
    LIMIT 1;

    IF col_male IS NULL THEN
        col_male := 'malemetode';
    END IF;

    -- Detect AOI geometry column if provided
    IF has_aoi THEN
        SELECT attname INTO aoi_geom_col
        FROM pg_attribute
        WHERE attrelid = aoi_table 
          AND attname IN ('geom', 'geometry', 'the_geom') 
          AND NOT attisdropped
        LIMIT 1;

        IF aoi_geom_col IS NULL THEN
            aoi_geom_col := 'geom';
        END IF;
    END IF;

    -- Temporary collector table for all rule evaluations
    CREATE TEMP TABLE IF NOT EXISTS _qa_violations_output (
        rule_id VARCHAR(16),
        severity VARCHAR(16),
        feature_id BIGINT,
        message TEXT,
        area_m2 NUMERIC(12, 3),
        geom GEOMETRY
    ) ON COMMIT DROP;

    TRUNCATE TABLE _qa_violations_output;

    -- =========================================================================
    -- RULE AR5-01: Geometry Validity (ST_IsValid, Empty, Polygon Dimension)
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom
    -- =========================================================================
    EXECUTE format($sql$
        INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
        SELECT 
            'AR5-01'::varchar(16),
            'error'::varchar(16),
            t.%2$I::bigint,
            CASE 
                WHEN t.%3$I IS NULL THEN 'Geometry is NULL'
                WHEN ST_IsEmpty(t.%3$I) THEN 'Geometry is EMPTY'
                WHEN NOT ST_IsValid(t.%3$I) THEN 'Invalid geometry: ' || ST_IsValidReason(t.%3$I)
                WHEN ST_GeometryType(t.%3$I) NOT IN ('ST_Polygon', 'ST_MultiPolygon') 
                     THEN 'Invalid geometry type: ' || ST_GeometryType(t.%3$I) || ', expected Polygon or MultiPolygon'
                ELSE 'Unknown geometry defect'
            END,
            CASE 
                WHEN t.%3$I IS NOT NULL AND NOT ST_IsEmpty(t.%3$I) AND ST_IsValid(t.%3$I) 
                     THEN ROUND(ST_Area(t.%3$I)::numeric, 3)
                ELSE 0.000 
            END,
            t.%3$I
        FROM %1$s t
        WHERE t.%3$I IS NULL 
           OR ST_IsEmpty(t.%3$I) 
           OR NOT ST_IsValid(t.%3$I) 
           OR ST_GeometryType(t.%3$I) NOT IN ('ST_Polygon', 'ST_MultiPolygon')
    $sql$, target_table, col_id, col_geom);

    -- =========================================================================
    -- RULE AR5-02: Topology - Overlaps (heldekkende flater, area > 0.05 m²)
    -- Filters: Both geometries must be non-null, valid, and Polygon/MultiPolygon
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom
    -- =========================================================================
    EXECUTE format($sql$
        INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
        SELECT 
            'AR5-02'::varchar(16),
            'error'::varchar(16),
            a.%2$I::bigint,
            'Topological overlap of ' || ROUND(ST_Area(ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 3))::numeric, 3)::text || ' m² between feature ' || a.%2$I::text || ' and ' || b.%2$I::text || ' (heldekkende flate breach)',
            ROUND(ST_Area(ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 3))::numeric, 3),
            ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 3)
        FROM %1$s a
        JOIN %1$s b ON a.%2$I < b.%2$I AND a.%3$I && b.%3$I
        WHERE a.%3$I IS NOT NULL 
          AND NOT ST_IsEmpty(a.%3$I)
          AND ST_IsValid(a.%3$I)
          AND ST_GeometryType(a.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
          AND b.%3$I IS NOT NULL 
          AND NOT ST_IsEmpty(b.%3$I)
          AND ST_IsValid(b.%3$I)
          AND ST_GeometryType(b.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
          AND ST_Area(ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 3)) > 0.05
    $sql$, target_table, col_id, col_geom);

    -- =========================================================================
    -- RULE AR5-03: Topology - Gaps / Uncovered Areas inside AOI (> 0.5 m²)
    -- Filters: Layer union takes only valid, non-empty polygons
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom,
    --          %4$I = col_male, %5$s = aoi_table, %6$I = aoi_geom_col
    -- =========================================================================
    IF has_aoi THEN
        EXECUTE format($sql$
            WITH aoi_union AS (
                SELECT ST_Union(a.%6$I) AS geom 
                FROM %5$s a
                WHERE a.%6$I IS NOT NULL 
                  AND NOT ST_IsEmpty(a.%6$I) 
                  AND ST_IsValid(a.%6$I)
            ),
            target_union AS (
                SELECT ST_Union(t.%3$I) AS geom 
                FROM %1$s t 
                WHERE t.%3$I IS NOT NULL 
                  AND NOT ST_IsEmpty(t.%3$I) 
                  AND ST_IsValid(t.%3$I)
                  AND ST_GeometryType(t.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
            ),
            diff AS (
                SELECT ST_Difference(
                    a.geom, 
                    COALESCE(t.geom, ST_GeomFromText('POLYGON EMPTY', ST_SRID(a.geom)))
                ) AS geom
                FROM aoi_union a
                LEFT JOIN target_union t ON true
            ),
            dumped_gaps AS (
                SELECT (ST_Dump(ST_CollectionExtract(d.geom, 3))).geom AS gap_geom
                FROM diff d
            )
            INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
            SELECT 
                'AR5-03'::varchar(16),
                'error'::varchar(16),
                NULL::bigint,
                'Uncovered gap in continuous AR5 surface: area ' || ROUND(ST_Area(gap_geom)::numeric, 3)::text || ' m² (> 0.5 m² threshold)',
                ROUND(ST_Area(gap_geom)::numeric, 3),
                gap_geom
            FROM dumped_gaps
            WHERE ST_Area(gap_geom) > 0.5
        $sql$, target_table, col_id, col_geom, col_male, aoi_table, aoi_geom_col);
    END IF;

    -- =========================================================================
    -- RULE AR5-04: Topology - Redundant Boundaries (Identical quartet, edge > 0.1 m)
    -- Filters: Both geometries must be non-null, valid, and Polygon/MultiPolygon
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom
    -- =========================================================================
    EXECUTE format($sql$
        INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
        SELECT 
            'AR5-04'::varchar(16),
            'warning'::varchar(16),
            a.%2$I::bigint,
            'Redundant shared boundary between features ' || a.%2$I::text || ' and ' || b.%2$I::text || ': identical AR5 quartet (artype=' || a.artype::text || ', arskogbon=' || a.arskogbon::text || ', artreslag=' || a.artreslag::text || ', argrunnf=' || a.argrunnf::text || ') with edge length ' || ROUND(ST_Length(ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 2))::numeric, 2)::text || ' m',
            0.000,
            ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 2)
        FROM %1$s a
        JOIN %1$s b ON a.%2$I < b.%2$I AND a.%3$I && b.%3$I
        WHERE a.%3$I IS NOT NULL 
          AND NOT ST_IsEmpty(a.%3$I)
          AND ST_IsValid(a.%3$I)
          AND ST_GeometryType(a.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
          AND b.%3$I IS NOT NULL 
          AND NOT ST_IsEmpty(b.%3$I)
          AND ST_IsValid(b.%3$I)
          AND ST_GeometryType(b.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
          AND a.artype = b.artype
          AND a.arskogbon = b.arskogbon
          AND a.artreslag = b.artreslag
          AND a.argrunnf = b.argrunnf
          AND ST_Length(ST_CollectionExtract(ST_Intersection(a.%3$I, b.%3$I), 2)) > 0.1
    $sql$, target_table, col_id, col_geom);

    -- =========================================================================
    -- RULE AR5-05: Minsteareal (MMU: < 500 m² for 21..23; < 2000 m² for 30,50,60)
    --              Excludes polygons intersecting the outer boundary of the AOI.
    -- Filters: Geometry must be non-null, valid, and Polygon/MultiPolygon
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom,
    --          %4$I = col_male, %5$s = aoi_table, %6$I = aoi_geom_col
    -- =========================================================================
    IF has_aoi THEN
        EXECUTE format($sql$
            WITH aoi_bnd AS (
                SELECT ST_Boundary(ST_Union(a.%6$I)) AS geom 
                FROM %5$s a
                WHERE a.%6$I IS NOT NULL 
                  AND NOT ST_IsEmpty(a.%6$I) 
                  AND ST_IsValid(a.%6$I)
            )
            INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
            SELECT 
                'AR5-05'::varchar(16),
                'warning'::varchar(16),
                t.%2$I::bigint,
                'Polygon area ' || ROUND(ST_Area(t.%3$I)::numeric, 1)::text || ' m² is below FKB-AR5 MMU threshold (' || (CASE WHEN t.artype IN (21, 22, 23) THEN 500 ELSE 2000 END)::text || ' m²) for artype ' || t.artype::text,
                ROUND(ST_Area(t.%3$I)::numeric, 3),
                t.%3$I
            FROM %1$s t
            CROSS JOIN aoi_bnd b
            WHERE t.%3$I IS NOT NULL 
              AND NOT ST_IsEmpty(t.%3$I)
              AND ST_IsValid(t.%3$I)
              AND ST_GeometryType(t.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
              AND (
                    (t.artype IN (21, 22, 23) AND ST_Area(t.%3$I) < 500.0)
                 OR (t.artype IN (30, 50, 60) AND ST_Area(t.%3$I) < 2000.0)
              )
              AND NOT ST_Intersects(t.%3$I, b.geom)
        $sql$, target_table, col_id, col_geom, col_male, aoi_table, aoi_geom_col);
    ELSE
        EXECUTE format($sql$
            INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
            SELECT 
                'AR5-05'::varchar(16),
                'warning'::varchar(16),
                t.%2$I::bigint,
                'Polygon area ' || ROUND(ST_Area(t.%3$I)::numeric, 1)::text || ' m² is below FKB-AR5 MMU threshold (' || (CASE WHEN t.artype IN (21, 22, 23) THEN 500 ELSE 2000 END)::text || ' m²) for artype ' || t.artype::text,
                ROUND(ST_Area(t.%3$I)::numeric, 3),
                t.%3$I
            FROM %1$s t
            WHERE t.%3$I IS NOT NULL 
              AND NOT ST_IsEmpty(t.%3$I)
              AND ST_IsValid(t.%3$I)
              AND ST_GeometryType(t.%3$I) IN ('ST_Polygon', 'ST_MultiPolygon')
              AND (
                    (t.artype IN (21, 22, 23) AND ST_Area(t.%3$I) < 500.0)
                 OR (t.artype IN (30, 50, 60) AND ST_Area(t.%3$I) < 2000.0)
              )
        $sql$, target_table, col_id, col_geom);
    END IF;

    -- =========================================================================
    -- RULE AR5-06: Attribute Matrix (FKB-AR5 5.1 Permitted Combinations)
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom
    -- =========================================================================
    EXECUTE format($sql$
        INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
        SELECT 
            'AR5-06'::varchar(16),
            'error'::varchar(16),
            t.%2$I::bigint,
            CASE 
                WHEN t.artype NOT IN (11,12,21,22,23,30,50,60,70,81,82,99) THEN
                    'Invalid or unrecognized artype code ' || t.artype::text
                WHEN t.artype = 30 AND (t.arskogbon NOT IN (11,12,13,14,15) OR t.artreslag NOT IN (31,32,33,39)) THEN
                    'Forest artype 30 requires arskogbon IN (11..15) and artreslag IN (31,32,33,39), found arskogbon=' || t.arskogbon::text || ', artreslag=' || t.artreslag::text
                WHEN t.artype NOT IN (30, 60) AND t.arskogbon != 98 THEN
                    'artype ' || t.artype::text || ' does not permit arskogbon (must be 98), found arskogbon=' || t.arskogbon::text
                WHEN t.artype = 60 AND t.arskogbon NOT IN (11,12,13,14,15,98) THEN
                    'Myr artype 60 permits arskogbon IN (11..15, 98), found arskogbon=' || t.arskogbon::text
                WHEN t.artype NOT IN (23, 30, 60) AND t.artreslag != 98 THEN
                    'artype ' || t.artype::text || ' does not permit artreslag (must be 98), found artreslag=' || t.artreslag::text
                WHEN t.artype IN (23, 60) AND t.artreslag NOT IN (31,32,33,39,98) THEN
                    'artype ' || t.artype::text || ' permits artreslag IN (31,32,33,39, 98), found artreslag=' || t.artreslag::text
                WHEN t.artype IN (11,12,70,81,82,99) AND t.argrunnf != 98 THEN
                    'artype ' || t.artype::text || ' requires argrunnf=98 (Ikke relevant), found argrunnf=' || t.argrunnf::text
                WHEN t.artype = 60 AND t.argrunnf != 45 THEN
                    'artype 60 (Myr) requires argrunnf=45 (Organisk jord), found argrunnf=' || t.argrunnf::text
                WHEN t.artype IN (21,22,23,30,50) AND t.argrunnf NOT IN (41,42,43,44,45,46) THEN
                    'artype ' || t.artype::text || ' requires argrunnf IN (41..46), found argrunnf=' || t.argrunnf::text
                ELSE
                    'Attribute matrix violation for artype ' || t.artype::text
            END,
            CASE 
                WHEN t.%3$I IS NOT NULL AND NOT ST_IsEmpty(t.%3$I) AND ST_IsValid(t.%3$I) 
                     THEN ROUND(ST_Area(t.%3$I)::numeric, 3) 
                ELSE 0.000 
            END,
            t.%3$I
        FROM %1$s t
        WHERE (t.artype NOT IN (11,12,21,22,23,30,50,60,70,81,82,99))
           OR (t.artype = 30 AND (t.arskogbon NOT IN (11,12,13,14,15) OR t.artreslag NOT IN (31,32,33,39)))
           OR (t.artype NOT IN (30, 60) AND t.arskogbon != 98)
           OR (t.artype = 60 AND t.arskogbon NOT IN (11,12,13,14,15,98))
           OR (t.artype NOT IN (23, 30, 60) AND t.artreslag != 98)
           OR (t.artype IN (23, 60) AND t.artreslag NOT IN (31,32,33,39,98))
           OR (t.artype IN (11,12,70,81,82,99) AND t.argrunnf != 98)
           OR (t.artype = 60 AND t.argrunnf != 45)
           OR (t.artype IN (21,22,23,30,50) AND t.argrunnf NOT IN (41,42,43,44,45,46))
    $sql$, target_table, col_id, col_geom);

    -- =========================================================================
    -- RULE AR5-07: Metadata & Dates (datafangstdato, verifisering, opphav, målemetode)
    -- Mapping: %1$s = target_table, %2$I = col_id, %3$I = col_geom, %4$I = col_male
    -- =========================================================================
    EXECUTE format($sql$
        INSERT INTO _qa_violations_output (rule_id, severity, feature_id, message, area_m2, geom)
        SELECT 
            'AR5-07'::varchar(16),
            'error'::varchar(16),
            t.%2$I::bigint,
            CASE 
                WHEN t.datafangstdato IS NULL THEN
                    'Missing mandatory capture date (datafangstdato is NULL)'
                WHEN t.datafangstdato > CURRENT_DATE THEN
                    'Future capture date: datafangstdato (' || t.datafangstdato::text || ') > CURRENT_DATE (' || CURRENT_DATE::text || ')'
                WHEN t.verifiseringsdato IS NOT NULL AND t.verifiseringsdato > CURRENT_DATE THEN
                    'Future verification date: verifiseringsdato (' || t.verifiseringsdato::text || ') > CURRENT_DATE (' || CURRENT_DATE::text || ')'
                WHEN t.verifiseringsdato IS NOT NULL AND t.datafangstdato IS NOT NULL 
                     AND t.verifiseringsdato < t.datafangstdato THEN
                    'Verification date (' || t.verifiseringsdato::text || ') is earlier than capture date (' || t.datafangstdato::text || ')'
                WHEN t.opphav IS NULL OR trim(t.opphav::text) = '' THEN
                    'Missing mandatory origin metadata (opphav is NULL or blank)'
                WHEN t.%4$I IS NULL OR trim(t.%4$I::text) = '' OR trim(t.%4$I::text) = '0' THEN
                    'Missing mandatory acquisition method (målemetode is NULL, blank, or 0)'
                ELSE
                    'Unspecified metadata validation error'
            END,
            CASE 
                WHEN t.%3$I IS NOT NULL AND NOT ST_IsEmpty(t.%3$I) AND ST_IsValid(t.%3$I) 
                     THEN ROUND(ST_Area(t.%3$I)::numeric, 3) 
                ELSE 0.000 
            END,
            t.%3$I
        FROM %1$s t
        WHERE t.datafangstdato IS NULL
           OR t.datafangstdato > CURRENT_DATE
           OR (t.verifiseringsdato IS NOT NULL AND t.verifiseringsdato > CURRENT_DATE)
           OR (t.verifiseringsdato IS NOT NULL AND t.datafangstdato IS NOT NULL AND t.verifiseringsdato < t.datafangstdato)
           OR (t.opphav IS NULL OR trim(t.opphav::text) = '')
           OR (t.%4$I IS NULL OR trim(t.%4$I::text) = '' OR trim(t.%4$I::text) = '0')
    $sql$, target_table, col_id, col_geom, col_male);

    -- -------------------------------------------------------------------------
    -- Return Sorted Violations
    -- -------------------------------------------------------------------------
    RETURN QUERY 
    SELECT v.rule_id, v.severity, v.feature_id, v.message, v.area_m2, v.geom
    FROM _qa_violations_output v
    ORDER BY v.rule_id, v.feature_id NULLS LAST, v.severity;
END;
$$;
