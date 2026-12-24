#!/usr/bin/env bash
# ==============================================================================
# scripts/02_load_postgis.sh
#
# Load spatial vector datasets for Ås municipality (AOI 1) into PostGIS 17:
# 1. Extract raw archives (Jordsmonn GPKG, Matrikkelen Bygningspunkt FGDB,
#    Matrikkelen Teig FGDB).
# 2. Ingest layers into schema 'ar5_aas' using ogr2ogr with spatial clipping
#    to AOI 1 bounding box (EPSG:25832) and target CRS EPSG:25832.
# 3. Load processed CHM clusters (chm_clusters.gpkg) and AOI 1 (aoi_aas.geojson).
# 4. Generate subdivided geometries for Jordsmonn (ST_Subdivide) for high-performance
#    spatial joins.
# 5. Build GiST spatial indexes, run ANALYZE, and print table verification summary.
#
# Execution environment:
#   Designed to run inside the Jupyter container (/opt/dev/ar5-aas) where
#   PGHOST, PGPORT, PGUSER, PGDATABASE, PGPASSWORD are configured.
# ==============================================================================

set -euo pipefail

# ------------------------------------------------------------------------------
# 1. Directories and Paths
# ------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

RAW_DIR="${PROJECT_ROOT}/data/raw"
PROCESSED_DIR="${PROJECT_ROOT}/data/processed"
SAMPLE_DIR="${PROJECT_ROOT}/data/sample"

echo "========================================================================"
echo " Starting PostGIS Data Ingestion for ar5-aas"
echo " Project root: ${PROJECT_ROOT}"
echo "========================================================================"

# ------------------------------------------------------------------------------
# 2. Database Connection, AOI Selection, and Target Schema
# ------------------------------------------------------------------------------
AOI_TARGET="aoi1"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --aoi)
      AOI_TARGET="$2"
      shift 2
      ;;
    aoi1|aoi2)
      AOI_TARGET="$1"
      shift
      ;;
    *)
      shift
      ;;
  esac
done

PGHOST="${PGHOST:-localhost}"
PGPORT="${PGPORT:-5432}"
PGDATABASE="${PGDATABASE:-sandbox}"
PGUSER="${PGUSER:-sandbox}"
PGPASSWORD="${PGPASSWORD:?Set PGPASSWORD environment variable}"
export PGPASSWORD

if [[ "${AOI_TARGET}" == "aoi2" ]]; then
  TARGET_SCHEMA="ar5_aas_aoi2"
  AOI_ID="AOI_2"
  # AOI 2 Bounding Box: Korsegården / Vollebekk / Fjerdingsagen (2000 x 2500 m = 5.0 km² / 5000 daa)
  BBOX_MINX="${AOI2_BBOX_MINX:-597500}"
  BBOX_MINY="${AOI2_BBOX_MINY:-6612700}"
  BBOX_MAXX="${AOI2_BBOX_MAXX:-599500}"
  BBOX_MAXY="${AOI2_BBOX_MAXY:-6615200}"
  CHM_GPKG="${PROCESSED_DIR}/chm_clusters_aoi2.gpkg"
else
  TARGET_SCHEMA="ar5_aas"
  AOI_ID="AOI_1"
  # AOI 1 Bounding Box: 599800 6614100 601200 6615600 (1400 x 1500 m = 2.1 km² / 2100 daa)
  BBOX_MINX=599800
  BBOX_MINY=6614100
  BBOX_MAXX=601200
  BBOX_MAXY=6615600
  CHM_GPKG="${PROCESSED_DIR}/chm_clusters.gpkg"
fi

PG_CONN="PG:host=${PGHOST} port=${PGPORT} dbname=${PGDATABASE} user=${PGUSER} password=${PGPASSWORD} active_schema=${TARGET_SCHEMA}"

echo "Selected AOI    : ${AOI_TARGET} (${AOI_ID})"
echo "Target Database : ${PGDATABASE} on ${PGHOST}:${PGPORT} (user: ${PGUSER})"
echo "Target Schema   : ${TARGET_SCHEMA}"
echo "Bounding Box    : ${BBOX_MINX} ${BBOX_MINY} ${BBOX_MAXX} ${BBOX_MAXY}"

# ------------------------------------------------------------------------------
# 3. Spatial and Attribute Filters (Bash arrays to prevent word-splitting bugs)
# ------------------------------------------------------------------------------
OGR_WHERE=(-where "id = '${AOI_ID}'")
SPAT_FILTER=(-spat "${BBOX_MINX}" "${BBOX_MINY}" "${BBOX_MAXX}" "${BBOX_MAXY}" -spat_srs "EPSG:25832")

# ------------------------------------------------------------------------------
# 4. Check Required Input Files
# ------------------------------------------------------------------------------
JORDSMONN_ZIP="${RAW_DIR}/3218_25832_jordsmonn_gpkg.zip"
BYGNING_ZIP="${RAW_DIR}/Basisdata_3218_As_25832_MatrikkelenBygning_FGDB.zip"
TEIG_ZIP="${RAW_DIR}/Basisdata_3218_As_25832_MatrikkelenEiendomskartTeig_FGDB.zip"
AOI_GEOJSON="${SAMPLE_DIR}/aoi_aas.geojson"

for req_file in "${JORDSMONN_ZIP}" "${BYGNING_ZIP}" "${TEIG_ZIP}" "${CHM_GPKG}" "${AOI_GEOJSON}"; do
  if [[ ! -f "${req_file}" ]]; then
    echo "Error: Required input file not found: ${req_file}" >&2
    exit 1
  fi
done

# ------------------------------------------------------------------------------
# 5. Extract Raw Archives into Temporary Workspace
# ------------------------------------------------------------------------------
TMP_UNPACK_DIR="$(mktemp -d -t ar5_load_XXXXXX)"
trap 'echo "Cleaning temporary files..."; rm -rf "${TMP_UNPACK_DIR}"' EXIT

echo "Extracting raw archives to temporary directory: ${TMP_UNPACK_DIR}..."
python3 - <<EOF
import zipfile, os

archives = [
    "${JORDSMONN_ZIP}",
    "${BYGNING_ZIP}",
    "${TEIG_ZIP}"
]

for arch in archives:
    print(f"  Unpacking {os.path.basename(arch)}...")
    with zipfile.ZipFile(arch, 'r') as zf:
        zf.extractall("${TMP_UNPACK_DIR}")
EOF

JORDSMONN_FILE="${TMP_UNPACK_DIR}/3218_25832_jordsmonn_gpkg.gpkg"
BYGNING_GDB="${TMP_UNPACK_DIR}/Basisdata_3218_As_25832_MatrikkelenBygning_FGDB.gdb"
TEIG_GDB="${TMP_UNPACK_DIR}/Basisdata_3218_As_25832_MatrikkelenEiendomskartTeig_FGDB.gdb"

# ------------------------------------------------------------------------------
# 6. Ensure Target Schema Exists
# ------------------------------------------------------------------------------
echo "Ensuring schema '${TARGET_SCHEMA}' exists in database..."
psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -v ON_ERROR_STOP=1 -c \
  "CREATE SCHEMA IF NOT EXISTS ${TARGET_SCHEMA};"

# ------------------------------------------------------------------------------
# 7. Ingest Layers via ogr2ogr
# ------------------------------------------------------------------------------

# 7.1 AOI Boundary (aoi_aas.geojson -> :schema.aoi)
echo "Loading ${AOI_TARGET} polygon into ${TARGET_SCHEMA}.aoi..."
ogr2ogr -f "PostgreSQL" "${PG_CONN}" "${AOI_GEOJSON}" \
  -nln "aoi" \
  "${OGR_WHERE[@]}" \
  -lco SCHEMA="${TARGET_SCHEMA}" \
  -lco OVERWRITE=YES \
  -lco GEOMETRY_NAME=geom \
  -lco SPATIAL_INDEX=GIST \
  -t_srs EPSG:25832 \
  -nlt PROMOTE_TO_MULTI

# 7.2 Jordsmonn (GPKG -> :schema.jordsmonn)
echo "Loading Jordsmonn (clipped to ${AOI_TARGET}) into ${TARGET_SCHEMA}.jordsmonn..."
ogr2ogr -f "PostgreSQL" "${PG_CONN}" "${JORDSMONN_FILE}" "Jordsmonn" \
  -nln "jordsmonn" \
  -lco SCHEMA="${TARGET_SCHEMA}" \
  -lco OVERWRITE=YES \
  -lco GEOMETRY_NAME=geom \
  -lco SPATIAL_INDEX=GIST \
  "${SPAT_FILTER[@]}" \
  -t_srs EPSG:25832 \
  -nlt PROMOTE_TO_MULTI

# 7.3 Matrikkelen Bygningspunkt (FGDB -> :schema.matrikkel_bygningspunkt)
echo "Loading Matrikkelen Bygning (clipped to ${AOI_TARGET}) into ${TARGET_SCHEMA}.matrikkel_bygningspunkt..."
ogr2ogr -f "PostgreSQL" "${PG_CONN}" "${BYGNING_GDB}" "bygning" \
  -nln "matrikkel_bygningspunkt" \
  -lco SCHEMA="${TARGET_SCHEMA}" \
  -lco OVERWRITE=YES \
  -lco GEOMETRY_NAME=geom \
  -lco SPATIAL_INDEX=GIST \
  "${SPAT_FILTER[@]}" \
  -t_srs EPSG:25832 \
  -nlt POINT

# 7.4 Matrikkelen Teig (FGDB -> :schema.matrikkel_teig)
echo "Loading Matrikkelen Teig (clipped to ${AOI_TARGET}) into ${TARGET_SCHEMA}.matrikkel_teig..."
ogr2ogr -f "PostgreSQL" "${PG_CONN}" "${TEIG_GDB}" "teig" \
  -nln "matrikkel_teig" \
  -lco SCHEMA="${TARGET_SCHEMA}" \
  -lco OVERWRITE=YES \
  -lco GEOMETRY_NAME=geom \
  -lco SPATIAL_INDEX=GIST \
  "${SPAT_FILTER[@]}" \
  -t_srs EPSG:25832 \
  -nlt PROMOTE_TO_MULTI

# 7.5 CHM Clusters (GPKG -> ar5_aas.chm_clusters)
echo "Loading CHM Clusters into ${TARGET_SCHEMA}.chm_clusters..."
ogr2ogr -f "PostgreSQL" "${PG_CONN}" "${CHM_GPKG}" "chm_clusters" \
  -nln "chm_clusters" \
  -lco SCHEMA="${TARGET_SCHEMA}" \
  -lco OVERWRITE=YES \
  -lco GEOMETRY_NAME=geom \
  -lco SPATIAL_INDEX=GIST \
  -t_srs EPSG:25832 \
  -nlt PROMOTE_TO_MULTI

# ------------------------------------------------------------------------------
# 8. Post-processing: Subdivided Jordsmonn, Indexes, and ANALYZE
# ------------------------------------------------------------------------------
echo "Running post-ingestion SQL optimizations for schema '${TARGET_SCHEMA}'..."

psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -v ON_ERROR_STOP=1 -v schema="${TARGET_SCHEMA}" <<'SQL'
-- 1. Create subdivided Jordsmonn polygons for fast spatial intersection
DROP TABLE IF EXISTS :schema.jordsmonn_subdivided CASCADE;

CREATE TABLE :schema.jordsmonn_subdivided AS
SELECT 
    id AS jordsmonn_id,
    jordsmonnklassifikasjon,
    dominerendeteksturoverflatesjikt,
    naturligedreneringsforhold,
    mestbegrensendejordegenskap,
    organiskmateriale,
    helling,
    steinblokk,
    forstyrrelser,
    kartleggingsår,
    ST_Subdivide(ST_MakeValid(geom), 64)::geometry(Geometry, 25832) AS geom
FROM :schema.jordsmonn;

-- 2. Build spatial GiST indexes
CREATE INDEX IF NOT EXISTS idx_aoi_geom ON :schema.aoi USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_jordsmonn_geom ON :schema.jordsmonn USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_jordsmonn_subdivided_geom ON :schema.jordsmonn_subdivided USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_matrikkel_bygningspunkt_geom ON :schema.matrikkel_bygningspunkt USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_matrikkel_teig_geom ON :schema.matrikkel_teig USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_chm_clusters_geom ON :schema.chm_clusters USING GIST (geom);

-- Attribute indexes for key filter columns
CREATE INDEX IF NOT EXISTS idx_bygning_status ON :schema.matrikkel_bygningspunkt (bygningsstatus);
CREATE INDEX IF NOT EXISTS idx_bygning_type ON :schema.matrikkel_bygningspunkt (bygningstype);
CREATE INDEX IF NOT EXISTS idx_teig_matrikkel ON :schema.matrikkel_teig (matrikkelnummertekst);
CREATE INDEX IF NOT EXISTS idx_jordsmonn_sub_id ON :schema.jordsmonn_subdivided (jordsmonn_id);

-- 3. Update query planner statistics
ANALYZE :schema.aoi;
ANALYZE :schema.jordsmonn;
ANALYZE :schema.jordsmonn_subdivided;
ANALYZE :schema.matrikkel_bygningspunkt;
ANALYZE :schema.matrikkel_teig;
ANALYZE :schema.chm_clusters;
SQL

# ------------------------------------------------------------------------------
# 9. Verification Summary
# ------------------------------------------------------------------------------
echo ""
echo "========================================================================"
echo " PostGIS Ingestion Verification Summary (${TARGET_SCHEMA})"
echo "========================================================================"

psql -h "${PGHOST}" -p "${PGPORT}" -U "${PGUSER}" -d "${PGDATABASE}" -v ON_ERROR_STOP=1 -v schema="${TARGET_SCHEMA}" <<'SQL'
SELECT 
    'aoi' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.aoi 
GROUP BY 1, 2, 3
UNION ALL
SELECT 
    'jordsmonn' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.jordsmonn 
GROUP BY 1, 2, 3
UNION ALL
SELECT 
    'jordsmonn_subdivided' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.jordsmonn_subdivided 
GROUP BY 1, 2, 3
UNION ALL
SELECT 
    'matrikkel_bygningspunkt' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.matrikkel_bygningspunkt 
GROUP BY 1, 2, 3
UNION ALL
SELECT 
    'matrikkel_teig' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.matrikkel_teig 
GROUP BY 1, 2, 3
UNION ALL
SELECT 
    'chm_clusters' AS table_name, 
    GeometryType(geom) AS geom_type, 
    ST_SRID(geom) AS srid, 
    count(*) AS row_count 
FROM :schema.chm_clusters 
GROUP BY 1, 2, 3
ORDER BY table_name;
SQL

echo ""
echo "Ingestion completed successfully."
