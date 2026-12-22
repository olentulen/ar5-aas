-- ==============================================================================
-- 01_detectors.sql
-- PostGIS Screening Detectors for AR5 Land Resource Discrepancies (AOI 1, Ås)
--
-- Target Schema : ar5_aas
-- Target CRS    : EPSG:25832 (ETRS89 / UTM zone 32N)
-- Area Unit     : Dekar (daa) = 1,000 m² (ST_Area / 1000.0)
--
-- Detectors:
--   1. ar5_aas.cand_bygg
--      Building encroachment on agricultural soil (15m buffer around active
--      buildings intersecting subdivided soil polygons, dissolved by building).
--   2. ar5_aas.cand_gjengroing
--      Tree/shrub overgrowth inside agricultural fields (-8m negative buffer
--      strictly on unbroken field polygons intersecting non-building CHM clusters).
--   3. ar5_aas.cand_jord_helning
--      Marginal soil and relief boundaries (humus-rich soils organiskMateriale=4,
--      reprofiled/levelled fields forstyrrelser IN (1, 9), and steep slopes helling=23).
--   4. ar5_aas.candidates_all
--      Unified candidate table with priority, coordinates, cadastral IDs, and GiST index.
-- ==============================================================================

-- Ensure target schema exists
CREATE SCHEMA IF NOT EXISTS ar5_aas;

-- ==============================================================================
-- DETECTOR 1: cand_bygg (Building Encroachment on Agricultural Soil)
--
-- Domain Rationale:
--   Kartverket Matrikkelen Bygning contains building centroid points.
--   A 15 m buffer represents the physical building footprint, construction zone,
--   curtilage, and farmyard apron. When this buffer intersects mapped agricultural
--   soil (Jordsmonn), it indicates that arable land has been taken out of production
--   or converted to built-up infrastructure (AR5 ARTYPE 11 or 50+46).
--
-- Status Priority:
--   - Active construction / newly finished ('IG', 'FA') -> 'high' priority.
--   - In use / temporary permit ('TB', 'MB')            -> 'medium' priority.
--   - Framework approval ('RA', not yet built)          -> 'low' priority.
--
-- Performance Optimization:
--   Spatial filtering uses ar5_aas.jordsmonn_subdivided (max 64 vertices) for
--   rapid GiST index lookups. ST_Union(j.geom) is then intersected with the
--   building buffer, automatically dissolving subdivision cutlines.
-- ==============================================================================

DROP TABLE IF EXISTS ar5_aas.cand_bygg CASCADE;

CREATE TABLE ar5_aas.cand_bygg AS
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
    FROM ar5_aas.matrikkel_bygningspunkt b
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
        ST_CollectionExtract(
            ST_MakeValid(ST_Intersection(b.geom_buf, ST_Union(j.geom))),
            3
        ) AS geom_raw
    FROM b_filtered b
    INNER JOIN ar5_aas.jordsmonn_subdivided j
        ON ST_Intersects(b.geom_buf, j.geom)
    GROUP BY 
        b.bygningid,
        b.bygningstype,
        b.bygningsstatus,
        b.oppdateringsdato,
        b.priority,
        b.geom_point,
        b.geom_buf
)
SELECT 
    row_number() OVER (
        ORDER BY 
            CASE bsi.priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END,
            ST_Area(bsi.geom_raw) DESC
    ) AS id,
    bsi.bygningid,
    bsi.bygningstype,
    bsi.bygningsstatus,
    bsi.oppdateringsdato,
    bsi.priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(bsi.geom_raw)::numeric, 1) AS area_m2,
    ROUND((ST_Area(bsi.geom_raw) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(bsi.geom_point)::numeric, 1) AS east_25832,
    ROUND(ST_Y(bsi.geom_point)::numeric, 1) AS north_25832,
    'Building (status: ' || COALESCE(bsi.bygningsstatus, 'NA') || 
        ', type: ' || COALESCE(bsi.bygningstype::text, 'NA') || 
        ') 15m buffer encroaches ' || ROUND((ST_Area(bsi.geom_raw) / 1000.0)::numeric, 2) || 
        ' daa on mapped agricultural soil' AS summary_reason,
    ST_Multi(bsi.geom_raw)::geometry(MultiPolygon, 25832) AS geom
FROM b_soil_intersections bsi
LEFT JOIN LATERAL (
    SELECT teig.matrikkelnummertekst
    FROM ar5_aas.matrikkel_teig teig
    WHERE ST_Intersects(bsi.geom_point, teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true
WHERE ST_Area(bsi.geom_raw) >= 25.0; -- Filter out border slivers (< 25 m²)

CREATE INDEX idx_cand_bygg_geom ON ar5_aas.cand_bygg USING GIST (geom);
CREATE INDEX idx_cand_bygg_priority ON ar5_aas.cand_bygg (priority);
ANALYZE ar5_aas.cand_bygg;


-- ==============================================================================
-- DETECTOR 2: cand_gjengroing (Vegetation Overgrowth Inside Field Cores)
--
-- Domain Rationale:
--   Woody encroachment on agricultural land (Case 1: AR5 21 -> 30) typically
--   begins from field borders or wet depressions.
--   CRITICAL SPATIAL RULE:
--   Negative buffer -8 m (ST_Buffer(geom, -8)) MUST be applied strictly to
--   unbroken ar5_aas.jordsmonn polygons (NOT jordsmonn_subdivided!).
--   Buffering subdivided geometries would shrink internal tiling seams, carving
--   false 16-meter trenches across the middle of active fields.
--
-- False Positive Mitigation:
--   CHM clusters located within 15 m of any building point (matrikkel_bygningspunkt)
--   are excluded to prevent houses, sheds, silos, and barns from being mistaken
--   for tree canopies.
--
-- Priority Classification (AR5 mapping thresholds):
--   - area >= 2.0 daa AND chm_max >= 5.0 m -> 'high' (meets AR5 Art 30 Forest
--     minimum mapping unit and crown height thresholds).
--   - area >= 0.5 daa OR chm_max >= 3.5 m  -> 'medium' (significant shrub/pioneer patch).
--   - otherwise                            -> 'low'.
-- ==============================================================================

DROP TABLE IF EXISTS ar5_aas.cand_gjengroing CASCADE;

CREATE TABLE ar5_aas.cand_gjengroing AS
WITH field_interior AS (
    -- Apply -8m negative buffer strictly to whole, unbroken Jordsmonn polygons
    SELECT 
        j.id AS jordsmonn_id,
        ST_MakeValid(ST_Buffer(j.geom, -8.0)) AS geom_inner
    FROM ar5_aas.jordsmonn j
    WHERE j.geom IS NOT NULL 
      AND ST_Buffer(j.geom, -8.0) IS NOT NULL 
      AND NOT ST_IsEmpty(ST_Buffer(j.geom, -8.0))
),
vegetation_clusters AS (
    -- Select CHM vegetation clusters (>= 2.5m) excluding building footprints
    SELECT 
        c.cluster_id,
        c.chm_mean,
        c.chm_max,
        c.geom
    FROM ar5_aas.chm_clusters c
    WHERE c.chm_max >= 2.5
      AND NOT EXISTS (
          SELECT 1 
          FROM ar5_aas.matrikkel_bygningspunkt b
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
                WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 2.0 AND ri.chm_max >= 5.0 THEN 1
                WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 0.5 OR ri.chm_max >= 3.5 THEN 2
                ELSE 3
            END,
            ST_Area(ri.geom_raw) DESC
    ) AS id,
    ri.cluster_id,
    ri.jordsmonn_id,
    ri.chm_mean,
    ri.chm_max,
    CASE 
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 2.0 AND ri.chm_max >= 5.0 THEN 'high'
        WHEN ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) >= 0.5 OR ri.chm_max >= 3.5 THEN 'medium'
        ELSE 'low'
    END AS priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(ri.geom_raw)::numeric, 1) AS area_m2,
    ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(ST_Centroid(ri.geom_raw))::numeric, 1) AS east_25832,
    ROUND(ST_Y(ST_Centroid(ri.geom_raw))::numeric, 1) AS north_25832,
    'Tree/shrub overgrowth in field interior (-8m buffer): ' || 
        ROUND((ST_Area(ri.geom_raw) / 1000.0)::numeric, 2) || ' daa, max CHM ' || 
        ROUND(ri.chm_max::numeric, 1) || ' m (mean ' || ROUND(ri.chm_mean::numeric, 1) || ' m)' AS summary_reason,
    ST_Multi(ri.geom_raw)::geometry(MultiPolygon, 25832) AS geom
FROM raw_intersections ri
LEFT JOIN LATERAL (
    SELECT teig.matrikkelnummertekst
    FROM ar5_aas.matrikkel_teig teig
    WHERE ST_Intersects(ST_PointOnSurface(ri.geom_raw), teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true
WHERE ST_Area(ri.geom_raw) >= 15.0; -- Filter out small noise fragments

CREATE INDEX idx_cand_gjengroing_geom ON ar5_aas.cand_gjengroing USING GIST (geom);
CREATE INDEX idx_cand_gjengroing_priority ON ar5_aas.cand_gjengroing (priority);
ANALYZE ar5_aas.cand_gjengroing;


-- ==============================================================================
-- DETECTOR 3: cand_jord_helning (Marginal Soil and Relief Boundaries)
--
-- Domain Rationale:
--   NIBIO Jordsmonn dataset provides pedological characteristics:
--   1. organiskMateriale = 4:
--      "Mineraljord med humusrikt overflatesjikt" (elevated organic topsoil).
--      In AOI 1, these polygons are hydromorphic soils (WRB: GL - Gleysol, ST - Stagnosol)
--      in depressions. Critical transition to peatland (ARGRUNNF=45). Susceptible to
--      subsidence, waterlogging, and reclassification to wetland (60) or forest (30).
--   2. forstyrrelser = 1:
--      "Bakkeplanert" (reprofiled/levelled terrain from 1970-1980s drainage schemes).
--      High soil compaction, altered infiltration, and surface erosion risk.
--   3. forstyrrelser = 9:
--      "Antydning til forstyrrelse" (minor landform/tillage modification).
--   4. helling = 23:
--      "20-33 % helling" (steep agricultural slope). Exceeds the 20% (1:5) guideline
--      threshold for safe tractor operation. Primary candidate for AR5 reclassification
--      between fulldyrka jord (21) and overflatedyrka jord / innmarksbeite (22/23).
--
-- Priority Classification:
--   - helling = 23 OR organiskMateriale = 4 OR forstyrrelser = 1 -> 'high' priority.
--   - forstyrrelser = 9                                          -> 'medium' priority.
--   - other marginal conditions                                  -> 'low' priority.
-- ==============================================================================

DROP TABLE IF EXISTS ar5_aas.cand_jord_helning CASCADE;

CREATE TABLE ar5_aas.cand_jord_helning AS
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
    FROM ar5_aas.jordsmonn j
    WHERE j.organiskmateriale = 4
       OR j.forstyrrelser IN (1, 9)
       OR j.helling = 23
       OR j.naturligedreneringsforhold IN (1, 2, 3)
)
SELECT 
    row_number() OVER (
        ORDER BY 
            CASE 
                WHEN fs.helling = 23 OR fs.organiskmateriale = 4 OR fs.forstyrrelser = 1 THEN 1
                WHEN fs.forstyrrelser = 9 THEN 2
                ELSE 3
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
        WHEN fs.helling = 23 OR fs.organiskmateriale = 4 OR fs.forstyrrelser = 1 THEN 'high'
        WHEN fs.forstyrrelser = 9 THEN 'medium'
        ELSE 'low'
    END AS priority,
    t.matrikkelnummertekst AS gnr_bnr,
    ROUND(ST_Area(fs.geom)::numeric, 1) AS area_m2,
    ROUND((ST_Area(fs.geom) / 1000.0)::numeric, 3) AS area_daa,
    ROUND(ST_X(ST_Centroid(fs.geom))::numeric, 1) AS east_25832,
    ROUND(ST_Y(ST_Centroid(fs.geom))::numeric, 1) AS north_25832,
    CASE 
        WHEN fs.organiskmateriale = 4 AND fs.forstyrrelser IN (1, 9) THEN 
            'Elevated organic topsoil (organiskmateriale=4, WRB: ' || COALESCE(fs.jordsmonnklassifikasjon, 'NA') || 
            ') with terrain disturbance (forstyrrelser=' || fs.forstyrrelser || '); verify ARGRUNNF=45 vs 41/42'
        WHEN fs.organiskmateriale = 4 THEN 
            'Elevated organic topsoil (organiskmateriale=4, WRB: ' || COALESCE(fs.jordsmonnklassifikasjon, 'NA') || 
            '); verify ARGRUNNF=45 (dyrka myr) vs mineral soil'
        WHEN fs.helling = 23 THEN 
            'Steep slope 20-33% (helling=23, mechanization limit, erosion risk); verify fulldyrka (21) vs overflatedyrka/beite (22/23)'
        WHEN fs.forstyrrelser = 1 THEN 
            'Bakkeplanert terrain (forstyrrelser=1, reprofiled ravines/slopes); inspect compaction, ponding, and field boundary shift'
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
    FROM ar5_aas.matrikkel_teig teig
    WHERE ST_Intersects(ST_PointOnSurface(fs.geom), teig.geom)
    ORDER BY ST_Area(teig.geom) DESC
    LIMIT 1
) t ON true;

CREATE INDEX idx_cand_jord_helning_geom ON ar5_aas.cand_jord_helning USING GIST (geom);
CREATE INDEX idx_cand_jord_helning_priority ON ar5_aas.cand_jord_helning (priority);
ANALYZE ar5_aas.cand_jord_helning;


-- ==============================================================================
-- SECTION 4: ar5_aas.candidates_all (Unified AR5 Update Candidate Table)
--
-- Harmonized schema across all detectors:
--   - cand_id        : Unique human-readable code (e.g., BYGG_001, GJEN_001, JORD_001)
--   - detector       : Detector name ('bygg', 'gjengroing', 'jord_helning')
--   - priority       : Verification priority ('high', 'medium', 'low')
--   - area_m2        : Candidate area in square meters
--   - area_daa       : Candidate area in dekar (1 daa = 1,000 m²)
--   - gnr_bnr        : Cadastral parcel identifier (e.g., 3218-30/1)
--   - east_25832     : UTM Zone 32N Easting coordinate (meters)
--   - north_25832    : UTM Zone 32N Northing coordinate (meters)
--   - summary_reason : Human-readable diagnostic description
--   - geom           : Geometry (MultiPolygon, EPSG:25832)
-- ==============================================================================

DROP TABLE IF EXISTS ar5_aas.candidates_all CASCADE;

CREATE TABLE ar5_aas.candidates_all (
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

-- Ingest Detector 1: Building encroachment
INSERT INTO ar5_aas.candidates_all (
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
FROM ar5_aas.cand_bygg;

-- Ingest Detector 2: Overgrowth
INSERT INTO ar5_aas.candidates_all (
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
FROM ar5_aas.cand_gjengroing;

-- Ingest Detector 3: Soil and relief boundaries
INSERT INTO ar5_aas.candidates_all (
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
FROM ar5_aas.cand_jord_helning;

-- Spatial and attribute indexes
CREATE INDEX idx_candidates_all_geom ON ar5_aas.candidates_all USING GIST (geom);
CREATE INDEX idx_candidates_all_detector ON ar5_aas.candidates_all (detector);
CREATE INDEX idx_candidates_all_priority ON ar5_aas.candidates_all (priority);
CREATE INDEX idx_candidates_all_gnr_bnr ON ar5_aas.candidates_all (gnr_bnr);

ANALYZE ar5_aas.candidates_all;


-- ==============================================================================
-- SECTION 5: Verification and Screening Summary
-- ==============================================================================

-- 5.1 Aggregate summary by detector and priority level
SELECT 
    detector,
    priority,
    count(*) AS candidate_count,
    ROUND(sum(area_daa), 2) AS total_area_daa,
    ROUND(avg(area_daa), 2) AS avg_area_daa,
    ROUND(min(area_daa), 2) AS min_area_daa,
    ROUND(max(area_daa), 2) AS max_area_daa
FROM ar5_aas.candidates_all
GROUP BY detector, priority
ORDER BY 
    detector, 
    CASE priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END;

-- 5.2 Top 15 Priority Candidates for Visual Orthophoto / WMS Verification
SELECT 
    cand_id,
    detector,
    priority,
    area_daa,
    gnr_bnr,
    east_25832,
    north_25832,
    summary_reason
FROM ar5_aas.candidates_all
ORDER BY 
    CASE priority WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END,
    area_daa DESC
LIMIT 15;
