-- ==============================================================================
-- 01_detectors_v2.sql
-- PostGIS Screening Detectors v2 for AR5 Discrepancies (Ås Municipality)
--
-- Target Schema : Configurable via psql variable -v schema=... (default: ar5_aas_aoi2)
-- Target CRS    : EPSG:25832 (ETRS89 / UTM zone 32N)
-- Area Unit     : Dekar (daa) = 1,000 m² (ST_Area / 1000.0)
--
-- Improvements in v2 (False Positive Suppression & FKB-AR5 Alignment):
--   1. cand_bygg v2:
--      Eliminates buffer overflow across property fences. A building candidate is
--      retained ONLY if the cadastral building point is directly inside agricultural
--      soil (ST_Intersects(b.geom, j.geom)), OR if the buffer intersection on soil
--      contains a physical vertical structure confirmed by LiDAR CHM >= 2.5m (>= 20 m²).
--   2. cand_gjengroing v2:
--      Relaxes unbroken field interior negative buffer from -8m to -5m to capture
--      genuine forest margin encroachment without missing field borders, while
--      retaining the 15m building exclusion. Priority calibrated strictly to FKB-AR5
--      mapping standards (high >= 2.0 daa for Skog 30; medium 0.2-2.0 daa for
--      åkerholme/tre- og buskgrupper 50; low < 0.2 daa).
--   3. cand_jord_helning v2:
--      Identifies true peatlands strictly via WRB Histosols (jordsmonnklassifikasjon
--      LIKE 'HS%' OR organiskmateriale IN (1, 2)) as high priority to screen for
--      ARTYPE 60 (Myr) vs 21+ARGRUNNF=45 (Dyrka myr), alongside steep slope
--      mechanization limits (helling=23). Demotes organiskmateriale=4 to medium.
-- ==============================================================================

\if :{?schema}
\else
  \set schema ar5_aas_aoi2
\endif

CREATE SCHEMA IF NOT EXISTS :schema;

-- ==============================================================================
-- DETECTOR 1: cand_bygg v2 (Physical & Cadastral Agricultural Encroachment)
-- ==============================================================================

DROP TABLE IF EXISTS :schema.cand_bygg CASCADE;

CREATE TABLE :schema.cand_bygg AS
WITH b_filtered AS (
    SELECT 
        b.bygningid,
        b.bygningstype,
        b.bygningsstatus,
        b.oppdateringsdato,
        b.geom AS geom_point,
        ST_Buffer(b.geom, 15.0) AS geom_buf,
        CASE 
            WHEN b.bygningsstatus IN ('IG', 'FA') THEN 'high'
            WHEN b.bygningsstatus IN ('TB', 'MB') THEN 'medium'
            WHEN b.bygningsstatus = 'RA' THEN 'low'
            ELSE 'low'
        END AS priority
    FROM :schema.matrikkel_bygningspunkt b
    WHERE b.bygningsstatus IN ('TB', 'FA', 'MB', 'IG', 'RA')
),
b_soil_intersections AS (
    SELECT 
        b.bygningid,
        b.bygningstype,
        b.bygningsstatus,
        b.oppdateringsdato,
        b.priority,
        b.geom_point,
        b.geom_buf,
        ST_CollectionExtract(
            ST_MakeValid(ST_Intersection(b.geom_buf, ST_Union(j.geom))),
            3
        ) AS geom_raw,
        -- Check whether building point itself is directly sited on agricultural soil
        EXISTS (
            SELECT 1 
            FROM :schema.jordsmonn j_orig 
            WHERE ST_Intersects(b.geom_point, j_orig.geom)
        ) AS point_in_soil
    FROM b_filtered b
    INNER JOIN :schema.jordsmonn_subdivided j
        ON ST_Intersects(b.geom_buf, j.geom)
    GROUP BY 
        b.bygningid,
        b.bygningstype,
        b.bygningsstatus,
        b.oppdateringsdato,
        b.priority,
        b.geom_point,
        b.geom_buf
),
b_physical_verified AS (
    SELECT 
        bsi.*,
        -- Measure physical CHM structure (>= 2.5m) within the encroaching soil footprint
        COALESCE((
            SELECT SUM(ST_Area(ST_Intersection(bsi.geom_raw, c.geom)))
            FROM :schema.chm_clusters c
            WHERE ST_Intersects(bsi.geom_raw, c.geom)
        ), 0.0) AS chm_encroach_area_m2
    FROM b_soil_intersections bsi
    WHERE ST_Area(bsi.geom_raw) >= 25.0
)
SELECT 
    row_number() OVER (
        ORDER BY 
            CASE bpv.priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END,
            ST_Area(bpv.geom_raw) DESC
    ) AS id,
    bpv.bygningid,
    bpv.bygningstype,
    bpv.bygningsstatus,
    bpv.oppdateringsdato,
    bpv.priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(bpv.geom_raw)::numeric, 1) AS area_m2,
    ROUND((ST_Area(bpv.geom_raw) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(bpv.geom_point)::numeric, 1) AS east_25832,
    ROUND(ST_Y(bpv.geom_point)::numeric, 1) AS north_25832,
    CASE 
        WHEN bpv.point_in_soil THEN 
            'Building centroid directly on agricultural soil (status: ' || COALESCE(bpv.bygningsstatus, 'NA') || 
            ', type: ' || COALESCE(bpv.bygningstype::text, 'NA') || '); 15m envelope ' || 
            ROUND((ST_Area(bpv.geom_raw) / 1000.0)::numeric, 2) || ' daa'
        ELSE 
            'Building buffer encroaches on soil confirmed by LiDAR CHM (' || ROUND(bpv.chm_encroach_area_m2::numeric, 1) || 
            ' m² roof/structure on soil; status: ' || COALESCE(bpv.bygningsstatus, 'NA') || ')'
    END AS summary_reason,
    ST_Multi(bpv.geom_raw)::geometry(MultiPolygon, 25832) AS geom
FROM b_physical_verified bpv
LEFT JOIN LATERAL (
    SELECT teig.matrikkelnummertekst
    FROM :schema.matrikkel_teig teig
    WHERE ST_Intersects(bpv.geom_point, teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true
-- Key filter v2: Point must be inside soil OR physical structure >= 20 m² must exist on the soil
WHERE bpv.point_in_soil OR bpv.chm_encroach_area_m2 >= 20.0;

CREATE INDEX idx_cand_bygg_geom_v2 ON :schema.cand_bygg USING GIST (geom);
CREATE INDEX idx_cand_bygg_priority_v2 ON :schema.cand_bygg (priority);
ANALYZE :schema.cand_bygg;


-- ==============================================================================
-- DETECTOR 2: cand_gjengroing v2 (Woody Encroachment & Åkerholmer)
-- ==============================================================================

DROP TABLE IF EXISTS :schema.cand_gjengroing CASCADE;

CREATE TABLE :schema.cand_gjengroing AS
WITH field_interior AS (
    -- Relaxed negative buffer (-5m) strictly on unbroken parent Jordsmonn polygons
    SELECT 
        j.id AS jordsmonn_id,
        ST_MakeValid(ST_Buffer(j.geom, -5.0)) AS geom_inner
    FROM :schema.jordsmonn j
    WHERE j.geom IS NOT NULL 
      AND ST_Buffer(j.geom, -5.0) IS NOT NULL 
      AND NOT ST_IsEmpty(ST_Buffer(j.geom, -5.0))
),
vegetation_clusters AS (
    -- Select CHM vegetation clusters (>= 2.5m) excluding building footprints (15m buffer)
    SELECT 
        c.cluster_id,
        c.chm_mean,
        c.chm_max,
        c.geom
    FROM :schema.chm_clusters c
    WHERE c.chm_max >= 2.5
      AND NOT EXISTS (
          SELECT 1 
          FROM :schema.matrikkel_bygningspunkt b
          WHERE ST_DWithin(c.geom, b.geom, 15.0)
      )
),
raw_intersections AS (
    SELECT 
        c.cluster_id,
        fi.jordsmonn_id,
        c.chm_mean,
        c.chm_max,
        ST_CollectionExtract(
            ST_MakeValid(ST_Intersection(c.geom, fi.geom_inner)),
            3
        ) AS geom_raw
    FROM vegetation_clusters c
    INNER JOIN field_interior fi
        ON ST_Intersects(c.geom, fi.geom_inner)
)
SELECT 
    row_number() OVER (
        ORDER BY 
            CASE 
                WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 2.0 THEN 1  -- AR5 30 Skog MMU (>= 2.0 daa)
                WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 0.2 THEN 2  -- AR5 åkerholme / 50 MMU (0.2 - 2.0 daa)
                ELSE 3                                                                 -- Sub-MMU (< 0.2 daa)
            END,
            ST_Area(ri.geom_raw) DESC
    ) AS id,
    ri.cluster_id,
    ri.jordsmonn_id,
    ri.chm_mean,
    ri.chm_max,
    CASE 
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 2.0 THEN 'high'
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 0.2 THEN 'medium'
        ELSE 'low'
    END AS priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(ri.geom_raw)::numeric, 1) AS area_m2,
    ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(ST_Centroid(ri.geom_raw))::numeric, 1) AS east_25832,
    ROUND(ST_Y(ST_Centroid(ri.geom_raw))::numeric, 1) AS north_25832,
    CASE 
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 2.0 THEN 
            'Woody encroachment meets AR5 Skog (30) MMU (>= 2.0 daa): ' || 
            ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 2) || ' daa, max CHM ' || 
            ROUND(ri.chm_max::numeric, 1) || ' m (mean ' || ROUND(ri.chm_mean::numeric, 1) || ' m)'
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 0.2 THEN 
            'Overgrowth / Åkerholme meets AR5 50 MMU (0.2-2.0 daa): ' || 
            ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 2) || ' daa, max CHM ' || 
            ROUND(ri.chm_max::numeric, 1) || ' m'
        ELSE 
            'Sub-MMU vegetation patch (< 0.2 daa): ' || 
            ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) || ' daa, max CHM ' || 
            ROUND(ri.chm_max::numeric, 1) || ' m'
    END AS summary_reason,
    ST_Multi(ri.geom_raw)::geometry(MultiPolygon, 25832) AS geom
FROM raw_intersections ri
LEFT JOIN LATERAL (
    SELECT teig.matrikkelnummertekst
    FROM :schema.matrikkel_teig teig
    WHERE ST_Intersects(ST_PointOnSurface(ri.geom_raw), teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true
WHERE ST_Area(ri.geom_raw) >= 15.0;

CREATE INDEX idx_cand_gjengroing_geom_v2 ON :schema.cand_gjengroing USING GIST (geom);
CREATE INDEX idx_cand_gjengroing_priority_v2 ON :schema.cand_gjengroing (priority);
ANALYZE :schema.cand_gjengroing;


-- ==============================================================================
-- DETECTOR 3: cand_jord_helning v2 (Peat, Organic Soil & Steep Slope Screening)
-- ==============================================================================

DROP TABLE IF EXISTS :schema.cand_jord_helning CASCADE;

CREATE TABLE :schema.cand_jord_helning AS
WITH flagged_soils AS (
    SELECT 
        j.id AS jordsmonn_id,
        j.jordsmonnklassifikasjon,
        j.dominerendeteksturoverflatesjikt,
        j.naturligedreneringsforhold,
        j.mestbegrensendejordegenskap,
        j.organiskmateriale,
        j.helling,
        j.forstyrrelser,
        j.kartleggingsår,
        j.geom
    FROM :schema.jordsmonn j
    WHERE j.jordsmonnklassifikasjon LIKE 'HS%'
       OR j.organiskmateriale IN (1, 2, 4)
       OR j.forstyrrelser IN (1, 9)
       OR j.helling = 23
       OR j.naturligedreneringsforhold IN (1, 2, 3)
)
SELECT 
    row_number() OVER (
        ORDER BY 
            CASE 
                WHEN fs.jordsmonnklassifikasjon LIKE 'HS%' OR fs.organiskmateriale IN (1, 2) THEN 1
                WHEN fs.helling = 23 OR fs.forstyrrelser = 1 THEN 2
                WHEN fs.organiskmateriale = 4 OR fs.forstyrrelser = 9 THEN 3
                ELSE 4
            END,
            ST_Area(fs.geom) DESC
    ) AS id,
    fs.jordsmonn_id,
    fs.jordsmonnklassifikasjon,
    fs.dominerendeteksturoverflatesjikt,
    fs.naturligedreneringsforhold,
    fs.mestbegrensendejordegenskap,
    fs.organiskmateriale,
    fs.helling,
    fs.forstyrrelser,
    fs.kartleggingsår,
    CASE 
        WHEN fs.jordsmonnklassifikasjon LIKE 'HS%' OR fs.organiskmateriale IN (1, 2) OR fs.helling = 23 OR fs.forstyrrelser = 1 THEN 'high'
        WHEN fs.organiskmateriale = 4 OR fs.forstyrrelser = 9 THEN 'medium'
        ELSE 'low'
    END AS priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(fs.geom)::numeric, 1) AS area_m2,
    ROUND((ST_Area(fs.geom) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(ST_Centroid(fs.geom))::numeric, 1) AS east_25832,
    ROUND(ST_Y(ST_Centroid(fs.geom))::numeric, 1) AS north_25832,
    CASE 
        WHEN fs.jordsmonnklassifikasjon LIKE 'HS%' OR fs.organiskmateriale IN (1, 2) THEN 
            'True peat soil (WRB: ' || COALESCE(fs.jordsmonnklassifikasjon, 'HS') || 
            ', organisk=' || COALESCE(fs.organiskmateriale::text, 'NA') || 
            '); evaluate ARTYPE=60 (Myr) vs 21+ARGRUNNF=45 (Dyrka myr)'
        WHEN fs.helling = 23 THEN 
            'Steep slope 20-33% (helling=23, mechanization limit, erosion risk); verify fulldyrka (21) vs overflatedyrka/beite (22/23)'
        WHEN fs.forstyrrelser = 1 THEN 
            'Bakkeplanert terrain (forstyrrelser=1, reprofiled ravines/slopes); inspect compaction, ponding, and field boundary shift'
        WHEN fs.organiskmateriale = 4 AND fs.forstyrrelser = 9 THEN 
            'Humus-rich mineral soil (organiskmateriale=4, WRB: ' || COALESCE(fs.jordsmonnklassifikasjon, 'NA') || 
            ') with slight disturbance (forstyrrelser=9); verify ARGRUNNF=45 vs 41/42'
        WHEN fs.organiskmateriale = 4 THEN 
            'Humus-rich mineral topsoil (organiskmateriale=4, WRB: ' || COALESCE(fs.jordsmonnklassifikasjon, 'NA') || 
            '); check if ARGRUNNF=45 (dyrka myr) applies'
        WHEN fs.forstyrrelser = 9 THEN 
            'Slight terrain disturbance (forstyrrelser=9); verify field boundary stability'
        WHEN fs.naturligedreneringsforhold IN (1, 2, 3) THEN 
            'Marginal soil drainage condition (naturligedreneringsforhold=' || fs.naturligedreneringsforhold || 
            ', mestbegrensendejordegenskap=' || COALESCE(fs.mestbegrensendejordegenskap::text, 'NA') || ')'
        ELSE 
            'Marginal soil/drainage condition (forstyrrelser=' || COALESCE(fs.forstyrrelser::text, 'NA') || 
            ', organisk=' || COALESCE(fs.organiskmateriale::text, 'NA') || 
            ', helling=' || COALESCE(fs.helling::text, 'NA') || ')'
    END AS summary_reason,
    ST_Multi(ST_MakeValid(fs.geom))::geometry(MultiPolygon, 25832) AS geom
FROM flagged_soils fs
LEFT JOIN LATERAL (
    SELECT teig.matrikkelnummertekst
    FROM :schema.matrikkel_teig teig
    WHERE ST_Intersects(ST_PointOnSurface(fs.geom), teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true;

CREATE INDEX idx_cand_jord_helning_geom_v2 ON :schema.cand_jord_helning USING GIST (geom);
CREATE INDEX idx_cand_jord_helning_priority_v2 ON :schema.cand_jord_helning (priority);
ANALYZE :schema.cand_jord_helning;


-- ==============================================================================
-- SECTION 4: candidates_all (Unified Candidate Queue v2)
-- ==============================================================================

DROP TABLE IF EXISTS :schema.candidates_all CASCADE;

CREATE TABLE :schema.candidates_all (
    cand_id VARCHAR(32) PRIMARY KEY,
    detector VARCHAR(32) NOT NULL,
    priority VARCHAR(16) NOT NULL,
    area_m2 NUMERIC(12, 1) NOT NULL,
    area_daa NUMERIC(10, 3) NOT NULL,
    gnr_bnr VARCHAR(64),
    east_25832 NUMERIC(10, 1),
    north_25832 NUMERIC(10, 1),
    summary_reason TEXT NOT NULL,
    geom GEOMETRY(MultiPolygon, 25832) NOT NULL
);

-- Ingest Detector 1: Building encroachment v2
INSERT INTO :schema.candidates_all (
    cand_id, detector, priority, area_m2, area_daa, gnr_bnr, east_25832, north_25832, summary_reason, geom
)
SELECT 
    'BYGG_' || lpad(row_number() OVER (ORDER BY area_daa DESC)::text, 3, '0') AS cand_id,
    'bygg' AS detector,
    priority,
    area_m2,
    area_daa,
    gnr_bnr,
    east_25832,
    north_25832,
    summary_reason,
    geom
FROM :schema.cand_bygg;

-- Ingest Detector 2: Overgrowth & Åkerholmer v2
INSERT INTO :schema.candidates_all (
    cand_id, detector, priority, area_m2, area_daa, gnr_bnr, east_25832, north_25832, summary_reason, geom
)
SELECT 
    'GJEN_' || lpad(row_number() OVER (ORDER BY area_daa DESC)::text, 3, '0') AS cand_id,
    'gjengroing' AS detector,
    priority,
    area_m2,
    area_daa,
    gnr_bnr,
    east_25832,
    north_25832,
    summary_reason,
    geom
FROM :schema.cand_gjengroing;

-- Ingest Detector 3: Peat, Soil & Slope v2
INSERT INTO :schema.candidates_all (
    cand_id, detector, priority, area_m2, area_daa, gnr_bnr, east_25832, north_25832, summary_reason, geom
)
SELECT 
    'JORD_' || lpad(row_number() OVER (ORDER BY area_daa DESC)::text, 3, '0') AS cand_id,
    'jord_helning' AS detector,
    priority,
    area_m2,
    area_daa,
    gnr_bnr,
    east_25832,
    north_25832,
    summary_reason,
    geom
FROM :schema.cand_jord_helning;

CREATE INDEX idx_candidates_all_geom_v2 ON :schema.candidates_all USING GIST (geom);
CREATE INDEX idx_candidates_all_detector_v2 ON :schema.candidates_all (detector);
CREATE INDEX idx_candidates_all_priority_v2 ON :schema.candidates_all (priority);
CREATE INDEX idx_candidates_all_gnr_bnr_v2 ON :schema.candidates_all (gnr_bnr);

ANALYZE :schema.candidates_all;

-- ==============================================================================
-- SECTION 5: Verification Summary
-- ==============================================================================

SELECT 
    detector,
    priority,
    count(*) AS candidate_count,
    ROUND(sum(area_daa), 2) AS total_area_daa,
    ROUND(avg(area_daa), 2) AS avg_area_daa,
    ROUND(min(area_daa), 2) AS min_area_daa,
    ROUND(max(area_daa), 2) AS max_area_daa
FROM :schema.candidates_all
GROUP BY detector, priority
ORDER BY 
    detector, 
    CASE priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END;
