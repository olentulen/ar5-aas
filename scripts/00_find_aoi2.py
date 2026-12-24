#!/usr/bin/env python3
"""
scripts/00_find_aoi2.py

Screen Ås municipality (3218) open spatial layers to find the optimal 2.0 x 2.0 km
Area of Interest 2 (AOI 2) for AR5 discrepancy detection (Iteration 2).

Key screening criteria:
1. Cadastral buildings sited strictly INSIDE mapped agricultural soil polygons (Jordsmonn):
   - Separately track fresh/under construction (IG, FA) vs existing (TB, MB).
   - Prioritize genuine new construction conversion on arable land over old farmsteads.
2. Presence of true organic/peat soils (Histosol HS / organiskMateriale IN 1, 2)
   to enable Case 4 (AR5 21+ARGRUNNF=45 vs 60 Myr).
3. Presence of steep agricultural slopes (helling = 23, 20-33%) to enable Case 2
   (21 Fulldyrka vs 22 Overflatedyrka / 23 Innmarksbeite).
4. Exclusion of AOI 1 extent (E: 599800..601200, N: 6614000..6615600).
5. Output full municipal distribution of organiskMateriale, top true Histosol
   polygons, and Top-3 candidate squares with UTM 32/33 and Kilden links.

Designed for headless execution in the Jupyter container (/opt/dev/ar5-aas).
"""

from pathlib import Path
import sys
import tempfile
import zipfile
import numpy as np

try:
    import geopandas as gpd
    from shapely.geometry import box, Point
    HAS_GEO = True
except ImportError:
    HAS_GEO = False


# AOI 1 bounding box to exclude (E: 599800..601200, N: 6614000..6615600)
AOI1_BBOX = (599800.0, 6614000.0, 601200.0, 6615600.0)

# Geographical reference anchors in Ås kommune (UTM 32N)
DISTRICT_ANCHORS = {
    "Vinterbro / Sjøskogen": (598500.0, 6624500.0),
    "Nordby / Daavann": (600500.0, 6620500.0),
    "Korsegården / Brønnerud": (598500.0, 6614500.0),
    "Kroer": (604500.0, 6613000.0),
    "Rustad / Holstad": (602000.0, 6616500.0),
    "Ås Sør / Kile": (600500.0, 6610500.0),
}


def utm32_to_utm33(e32, n32):
    """
    Convert UTM zone 32N (EPSG:25832) to UTM zone 33N (EPSG:25833).
    NIBIO Kilden uses native EPSG:25833 coordinates.
    """
    try:
        import pyproj
        transformer = pyproj.Transformer.from_crs("EPSG:25832", "EPSG:25833", always_xy=True)
        e33, n33 = transformer.transform(e32, n32)
        return float(e33), float(n33)
    except Exception:
        pass

    # Analytical Transverse Mercator transformation fallback (GRS80)
    import math
    a = 6378137.0
    f = 1.0 / 298.257222101
    k0 = 0.9996
    e2 = 2 * f - f * f
    e_prime2 = e2 / (1.0 - e2)

    # 1. UTM 32N to Lat/Lon
    x = e32 - 500000.0
    y = n32
    M = y / k0
    mu = M / (a * (1.0 - e2 / 4.0 - 3.0 * e2**2 / 64.0 - 5.0 * e2**3 / 256.0))
    e1 = (1.0 - math.sqrt(1.0 - e2)) / (1.0 + math.sqrt(1.0 - e2))

    phi1 = (mu + (3.0 * e1 / 2.0 - 27.0 * e1**3 / 32.0) * math.sin(2.0 * mu)
            + (21.0 * e1**2 / 16.0 - 55.0 * e1**4 / 32.0) * math.sin(4.0 * mu)
            + (151.0 * e1**3 / 96.0) * math.sin(6.0 * mu)
            + (1097.0 * e1**4 / 512.0) * math.sin(8.0 * mu))

    C1 = e_prime2 * math.cos(phi1)**2
    T1 = math.tan(phi1)**2
    N1 = a / math.sqrt(1.0 - e2 * math.sin(phi1)**2)
    R1 = a * (1.0 - e2) / ((1.0 - e2 * math.sin(phi1)**2)**1.5)
    D = x / (N1 * k0)

    lat = phi1 - (N1 * math.tan(phi1) / R1) * (
        D**2 / 2.0
        - (5.0 + 3.0 * T1 + 10.0 * C1 - 4.0 * C1**2 - 9.0 * e_prime2) * D**4 / 24.0
        + (61.0 + 90.0 * T1 + 298.0 * C1 + 45.0 * T1**2 - 252.0 * e_prime2 - 3.0 * C1**2) * D**6 / 720.0
    )
    lon = math.radians(9.0) + (
        D
        - (1.0 + 2.0 * T1 + C1) * D**3 / 6.0
        + (5.0 - 2.0 * C1 + 28.0 * T1 - 3.0 * C1**2 + 8.0 * e_prime2 + 24.0 * T1**2) * D**5 / 120.0
    ) / math.cos(phi1)

    # 2. Lat/Lon to UTM 33N (central meridian 15 deg E)
    lon0 = math.radians(15.0)
    dlon = lon - lon0
    sin_lat = math.sin(lat)
    cos_lat = math.cos(lat)
    tan_lat = math.tan(lat)

    N = a / math.sqrt(1.0 - e2 * sin_lat**2)
    T = tan_lat**2
    C = e_prime2 * cos_lat**2
    A_coeff = cos_lat * dlon

    M_lat = a * (
        (1.0 - e2 / 4.0 - 3.0 * e2**2 / 64.0 - 5.0 * e2**3 / 256.0) * lat
        - (3.0 * e2 / 8.0 + 3.0 * e2**2 / 32.0 + 45.0 * e2**3 / 1024.0) * math.sin(2.0 * lat)
        + (15.0 * e2**2 / 256.0 + 45.0 * e2**3 / 1024.0) * math.sin(4.0 * lat)
        - (35.0 * e2**3 / 3072.0) * math.sin(6.0 * lat)
    )

    e33 = 500000.0 + k0 * N * (
        A_coeff
        + (1.0 - T + C) * A_coeff**3 / 6.0
        + (5.0 - 18.0 * T + T**2 + 72.0 * C - 58.0 * e_prime2) * A_coeff**5 / 120.0
    )
    n33 = k0 * (
        M_lat
        + N * tan_lat * (
            A_coeff**2 / 2.0
            + (5.0 - T + 9.0 * C + 4.0 * C**2) * A_coeff**4 / 24.0
            + (61.0 - 58.0 * T + T**2 + 600.0 * C - 330.0 * e_prime2) * A_coeff**6 / 720.0
        )
    )
    return float(e33), float(n33)


def identify_district(cx, cy):
    best_dist = float("inf")
    best_name = "Ås Landdistrikt"
    for name, (ax, ay) in DISTRICT_ANCHORS.items():
        d = ((cx - ax) ** 2 + (cy - ay) ** 2) ** 0.5
        if d < best_dist:
            best_dist = d
            best_name = name
    return best_name, best_dist


def main():
    if not HAS_GEO:
        sys.exit("Error: geopandas and shapely are required. Please run inside the Jupyter container.")

    project_root = Path(__file__).resolve().parents[1]
    raw_dir = project_root / "data" / "raw"

    jordsmonn_zip = raw_dir / "3218_25832_jordsmonn_gpkg.zip"
    bygning_zip = raw_dir / "Basisdata_3218_As_25832_MatrikkelenBygning_FGDB.zip"

    for f in (jordsmonn_zip, bygning_zip):
        if not f.exists():
            sys.exit(f"Error: required archive not found: {f}")

    print("========================================================================")
    print(" AOI 2 Candidate Screening: Data-Driven Selection in Ås (3218)")
    print(f" Raw data path: {raw_dir}")
    print("========================================================================")

    with tempfile.TemporaryDirectory(prefix="aoi2_search_") as tmpdir:
        tmp_path = Path(tmpdir)
        print("\n1. Unpacking raw spatial datasets into temporary workspace...")

        with zipfile.ZipFile(jordsmonn_zip, "r") as zf:
            zf.extractall(tmp_path)
        jordsmonn_gpkg = tmp_path / "3218_25832_jordsmonn_gpkg.gpkg"

        with zipfile.ZipFile(bygning_zip, "r") as zf:
            zf.extractall(tmp_path)
        bygning_gdb = tmp_path / "Basisdata_3218_As_25832_MatrikkelenBygning_FGDB.gdb"

        print("2. Ingesting full municipal layers via GeoPandas...")
        print("   - Reading Jordsmonn polygons (layer='Jordsmonn')...")
        soil_gdf = gpd.read_file(jordsmonn_gpkg, layer="Jordsmonn")
        print(f"     Loaded {len(soil_gdf)} soil polygons across Ås kommune.")

        print("   - Reading Matrikkelen Bygningspunkt (layer='bygning')...")
        byg_gdf = gpd.read_file(bygning_gdb, layer="bygning")
        print(f"     Loaded {len(byg_gdf)} building points across Ås kommune.")

    # --------------------------------------------------------------------------
    # 2. Safely Normalize Column Names (lowercase and alias missing keys)
    # --------------------------------------------------------------------------
    soil_gdf.columns = [c.lower() for c in soil_gdf.columns]
    byg_gdf.columns = [c.lower() for c in byg_gdf.columns]

    # Assign stable polygon ID for Jordsmonn
    if "id" not in soil_gdf.columns:
        if "_gdm_polygon_id" in soil_gdf.columns:
            soil_gdf["id"] = soil_gdf["_gdm_polygon_id"]
        elif "identifikasjon.identifikasjon.lokalid" in soil_gdf.columns:
            soil_gdf["id"] = soil_gdf["identifikasjon.identifikasjon.lokalid"]
        else:
            soil_gdf["id"] = soil_gdf.index + 1

    # Standardize bygningsstatus in Matrikkelen
    if "bygningsstatus" not in byg_gdf.columns:
        for alt in ("bygningsstatuskode", "status"):
            if alt in byg_gdf.columns:
                byg_gdf["bygningsstatus"] = byg_gdf[alt]
                break

    # Standardize CRS
    if soil_gdf.crs != "EPSG:25832":
        soil_gdf = soil_gdf.to_crs("EPSG:25832")
    if byg_gdf.crs != "EPSG:25832":
        byg_gdf = byg_gdf.to_crs("EPSG:25832")

    # Filter active or relevant buildings
    byg_active = byg_gdf[byg_gdf["bygningsstatus"].isin(["IG", "FA", "TB", "MB"])].copy()
    print(f"   - Active/Recent buildings (IG, FA, TB, MB): {len(byg_active)}")

    # --------------------------------------------------------------------------
    # 3. Pedological Distribution Across Ås Kommune
    # --------------------------------------------------------------------------
    print("\n========================================================================")
    print(" Municipal Pedological Distribution in Ås (Jordsmonn)")
    print("========================================================================")
    org_counts = soil_gdf["organiskmateriale"].value_counts().sort_index()
    org_labels = {
        1: "Torvjord / Dyrka myr (> 40 cm torvlag) [WRB: Histosol HS]",
        2: "Grunn torvjord / Organisk jord [WRB: Histosol HS]",
        3: "Overgangsjord / Humusrik torv-Gleysol [WRB: Gleysol GL]",
        4: "Mineraljord med humusrikt overflatesjikt [WRB: GL / ST / UM / PZ]",
        5: "Mineraljord med forstyrret/annet profil [WRB: CM / LV / TC]",
        6: "Vanlig mineraljord (88% av Ås kommune)",
    }
    for val, count in org_counts.items():
        label = org_labels.get(val, "Ukjent klasse")
        print(f"   organiskMateriale = {val:<2} : {count:>5} polygons | {label}")

    # Identify true peatlands strictly by WRB Histosols (HS) or organiskMateriale in (1, 2)
    soil_gdf["is_hs"] = (
        soil_gdf["jordsmonnklassifikasjon"].fillna("").str.startswith("HS") |
        soil_gdf["organiskmateriale"].isin([1, 2])
    )
    soil_hs = soil_gdf[soil_gdf["is_hs"]].copy()
    soil_org4 = soil_gdf[soil_gdf["organiskmateriale"] == 4]
    soil_helling23 = soil_gdf[soil_gdf["helling"] == 23]

    print(f"\nKey Screening Highlights:")
    print(f"   * True Peatlands WRB = HS (organiskMateriale IN 1, 2) : {len(soil_hs)} polygons in municipality")
    print(f"   * Humus-rich topsoils (organiskMateriale = 4)          : {len(soil_org4)} polygons in municipality")
    print(f"   * Steep slopes 20-33% (helling = 23)                  : {len(soil_helling23)} polygons in municipality")

    # Output Top-5 largest HS peatland polygons
    if len(soil_hs) > 0:
        soil_hs["area_daa"] = soil_hs.geometry.area / 1000.0
        top5_hs = soil_hs.sort_values(by="area_daa", ascending=False).head(5)
        print("\nTop 5 Largest True Peatland Polygons (Histosol HS / Case 4 Candidates):")
        for idx, row in top5_hs.iterrows():
            poly_id = row["id"]
            klass = row.get("jordsmonnklassifikasjon", "HS")
            org_m = row.get("organiskmateriale", "NA")
            area_d = row["area_daa"]
            cx32, cy32 = row.geometry.centroid.x, row.geometry.centroid.y
            cx33, cy33 = utm32_to_utm33(cx32, cy32)
            b = row.geometry.bounds
            dist_name, _ = identify_district(cx32, cy32)
            print(f"   - Polygon ID: {poly_id} | WRB: {klass} (org={org_m}) | Area: {area_d:.2f} daa | District: {dist_name}")
            print(f"     BBOX (UTM 32N) : [{b[0]:.1f}, {b[1]:.1f}, {b[2]:.1f}, {b[3]:.1f}]")
            print(f"     Centroid       : UTM 32N ({cx32:.1f}, {cy32:.1f}) | UTM 33N ({cx33:.1f}, {cy33:.1f})")
            print(f"     Kilden URL     : https://kilden.nibio.no/?x={cx33:.1f}&y={cy33:.1f}&zoom=12")

    # --------------------------------------------------------------------------
    # 4. Spatial Intersection: Buildings Strictly INSIDE Jordsmonn
    # --------------------------------------------------------------------------
    print("\n========================================================================")
    print(" Spatial Intersection: Buildings Strictly INSIDE Agricultural Soil")
    print("========================================================================")
    soil_sub = soil_gdf[["id", "is_hs", "organiskmateriale", "helling", "forstyrrelser", "geometry"]]
    byg_in_soil = gpd.sjoin(byg_active, soil_sub, predicate="within", how="inner")
    
    n_ig_fa_total = int(byg_in_soil["bygningsstatus"].isin(["IG", "FA"]).sum())
    n_tb_mb_total = int(byg_in_soil["bygningsstatus"].isin(["TB", "MB"]).sum())
    print(f"Total buildings strictly inside Jordsmonn: {len(byg_in_soil)}")
    print(f"   * Fresh / Construction permits (IG, FA) : {n_ig_fa_total} (High priority)")
    print(f"   * Existing in operation (TB, MB)        : {n_tb_mb_total} (Farmsteads / older)")

    # --------------------------------------------------------------------------
    # 5. Grid Scanning: 2.0 x 2.0 km Windows (Excluding AOI 1)
    # --------------------------------------------------------------------------
    minx, miny, maxx, maxy = soil_gdf.total_bounds
    window_size = 2000.0  # 2.0 km
    step = 500.0          # 500 m sliding step

    xs = np.arange(np.floor(minx / 500.0) * 500.0, maxx - window_size + 1.0, step)
    ys = np.arange(np.floor(miny / 500.0) * 500.0, maxy - window_size + 1.0, step)

    aoi1_geom = box(*AOI1_BBOX)

    candidates = []

    soil_sindex = soil_gdf.sindex
    byg_soil_sindex = byg_in_soil.sindex

    for x in xs:
        for y in ys:
            w_box = box(x, y, x + window_size, y + window_size)

            # Exclude overlap with AOI 1 (> 5% intersection area)
            overlap_area = w_box.intersection(aoi1_geom).area
            if overlap_area > 0.05 * (window_size * window_size):
                continue

            # Check buildings inside soil in this window
            possible_byg_idx = list(byg_soil_sindex.intersection((x, y, x + window_size, y + window_size)))
            if not possible_byg_idx:
                continue
            byg_win = byg_in_soil.iloc[possible_byg_idx]
            byg_win = byg_win[byg_win.geometry.within(w_box)]
            
            n_ig_fa = int(byg_win["bygningsstatus"].isin(["IG", "FA"]).sum())
            n_tb_mb = int(byg_win["bygningsstatus"].isin(["TB", "MB"]).sum())
            n_byg = n_ig_fa + n_tb_mb

            # Check soils in this window
            possible_soil_idx = list(soil_sindex.intersection((x, y, x + window_size, y + window_size)))
            if not possible_soil_idx:
                continue
            soil_win = soil_gdf.iloc[possible_soil_idx]
            soil_win = soil_win[soil_win.geometry.intersects(w_box)]

            if soil_win.empty:
                continue

            # Farmland area inside window
            soil_area_daa = float(soil_win.geometry.intersection(w_box).area.sum() / 1000.0)
            if soil_area_daa < 200.0:  # Require at least 200 daa of agricultural soil
                continue

            n_hs = int((soil_win["is_hs"]).sum())
            hs_area_daa = float(soil_win[soil_win["is_hs"]].geometry.intersection(w_box).area.sum() / 1000.0) if n_hs > 0 else 0.0
            n_org4 = int((soil_win["organiskmateriale"] == 4).sum())
            n_slope23 = int((soil_win["helling"] == 23).sum())

            cx = x + window_size / 2.0
            cy = y + window_size / 2.0
            district, dist_m = identify_district(cx, cy)

            # Synergy bonus: candidate window combining BOTH active construction (IG/FA) AND true peatland (HS)
            synergy_bonus = 60.0 if (n_ig_fa > 0 and n_hs > 0) else 0.0

            # Composite ranking score:
            # - Synergy bonus: pairs active construction + true peatland
            # - Massive weight for true Histosol peatland (HS / organiskMateriale 1, 2)
            # - Heavy weight for active construction (IG, FA) strictly on farmland
            # - Solid weight for steep tractor mechanization limits (helling = 23)
            # - Minor weight for humus topsoil (organiskMateriale = 4) & existing farm buildings (TB, MB)
            score = (
                synergy_bonus +
                n_hs * 20.0 +
                min(hs_area_daa, 30.0) * 2.0 +
                n_ig_fa * 25.0 +
                n_slope23 * 4.0 +
                n_org4 * 0.5 +
                n_tb_mb * 0.1 +
                min(soil_area_daa / 100.0, 10.0)
            )

            candidates.append({
                "minx": float(x),
                "miny": float(y),
                "maxx": float(x + window_size),
                "maxy": float(y + window_size),
                "cx": float(cx),
                "cy": float(cy),
                "district": district,
                "dist_m": dist_m,
                "score": score,
                "n_byg": n_byg,
                "n_ig_fa": n_ig_fa,
                "n_tb_mb": n_tb_mb,
                "n_hs": n_hs,
                "hs_area_daa": hs_area_daa,
                "n_org4": n_org4,
                "n_slope23": n_slope23,
                "soil_area_daa": soil_area_daa,
            })

    if not candidates:
        sys.exit("Error: No candidate windows matched screening criteria.")

    # Sort descending by score
    candidates.sort(key=lambda c: c["score"], reverse=True)

    # Deduplicate overlapping windows (keep highest score among windows with center distance < 1200m)
    deduped = []
    for cand in candidates:
        too_close = False
        for kept in deduped:
            dist = ((cand["cx"] - kept["cx"]) ** 2 + (cand["cy"] - kept["cy"]) ** 2) ** 0.5
            if dist < 1200.0:
                too_close = True
                break
        if not too_close:
            deduped.append(cand)

    print("\n========================================================================")
    print(" TOP 3 CANDIDATE SQUARES FOR AOI 2 (2.0 x 2.0 km = 4.0 km² / 4000 daa)")
    print("========================================================================")

    for rank, cand in enumerate(deduped[:3], start=1):
        cx32, cy32 = cand["cx"], cand["cy"]
        cx33, cy33 = utm32_to_utm33(cx32, cy32)
        kilden_url = f"https://kilden.nibio.no/?x={cx33:.1f}&y={cy33:.1f}&zoom=12"
        norge_url = f"https://norgeibilder.no/?x={cx32:.0f}&y={cy32:.0f}&level=15&utm=32"

        print(f"\n[RANK {rank}] District: {cand['district']} (Composite Score: {cand['score']:.1f})")
        print(f"  BBOX (EPSG:25832) : [{cand['minx']:.0f}, {cand['miny']:.0f}, {cand['maxx']:.0f}, {cand['maxy']:.0f}]")
        print(f"  Center UTM 32N    : ({cx32:.1f}, {cy32:.1f})")
        print(f"  Center UTM 33N    : ({cx33:.1f}, {cy33:.1f})")
        print(f"  Kilden Direct URL : {kilden_url}")
        print(f"  Norge i bilder    : {norge_url}")
        print(f"  Farmland Area     : {cand['soil_area_daa']:.1f} daa ({cand['soil_area_daa'] / 4000.0 * 100:.1f}% of window)")
        print(f"  Features Breakdown:")
        print(f"    * New construction on farmland (IG / FA) : {cand['n_ig_fa']} buildings (High priority)")
        print(f"    * Existing buildings on farmland (TB / MB): {cand['n_tb_mb']} buildings")
        print(f"    * True peat soils (Histosol HS / org 1,2): {cand['n_hs']} polygons ({cand['hs_area_daa']:.1f} daa)")
        print(f"    * Humus soils (organiskMateriale = 4)    : {cand['n_org4']} polygons")
        print(f"    * Steep slopes 20-33% (helling = 23)     : {cand['n_slope23']} polygons")
        print(f"  Case Suitability:")
        if cand['n_hs'] > 0 and cand['n_ig_fa'] > 0:
            print(f"    -> [JACKPOT] Combines active construction (Case 3) AND true peatland (Case 4) in one AOI!")
        elif cand['n_hs'] > 0:
            print(f"    -> [Case 4: 21+45 vs 60 Myr] HIGH PRIORITY: contains {cand['n_hs']} Histosol peatland polygons ({cand['hs_area_daa']:.1f} daa)!")
        if cand['n_ig_fa'] > 0:
            print(f"    -> [Case 3: 21 vs 11 Bebygd] HIGH PRIORITY: {cand['n_ig_fa']} new construction permits on farmland!")
        if cand['n_slope23'] > 0:
            print(f"    -> [Case 2: 21 vs 22/23] EXCELLENT: {cand['n_slope23']} steep agricultural slopes (> 20%)!")

    best = deduped[0]
    print("\n========================================================================")
    print(" Recommended Top Candidate (Rank 1) BBOX Definition for GeoJSON:")
    print(f' "bbox_25832": [{best["minx"]:.1f}, {best["miny"]:.1f}, {best["maxx"]:.1f}, {best["maxy"]:.1f}]')
    print("========================================================================")


if __name__ == "__main__":
    main()
