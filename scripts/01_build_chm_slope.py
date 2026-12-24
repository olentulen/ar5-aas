#!/usr/bin/env python3
"""
scripts/01_build_chm_slope.py

Process elevation models (DTM1 and DOM1) for AOI 1 (Ås sentrum / Moer):
1. Compute Canopy Height Model: CHM = max(0, DOM1 - DTM1).
2. Compute slope percentage (slope_pct) using Horn's method (Horn 1981).
3. Vectorize connected clusters (CHM >= 2.5 m, area >= 25 m²) with area_m2, area_daa, chm_mean, chm_max.
4. Output summary statistics.
"""

import argparse
from pathlib import Path
import sys
import numpy as np
import rasterio
from rasterio.features import shapes, geometry_mask
from rasterio.windows import from_bounds, transform as win_transform
import geopandas as gpd
from shapely.geometry import shape
from shapely.validation import make_valid


def compute_slope_horn_pct(elevation, dx=1.0, dy=1.0, valid_mask=None, nodata=-9999.0):
    pad_z = np.pad(elevation, pad_width=1, mode="edge")

    a = pad_z[:-2, :-2]
    b = pad_z[:-2, 1:-1]
    c = pad_z[:-2, 2:]
    d = pad_z[1:-1, :-2]
    f = pad_z[1:-1, 2:]
    g = pad_z[2:, :-2]
    h = pad_z[2:, 1:-1]
    i = pad_z[2:, 2:]

    dz_dx = ((c + 2.0 * f + i) - (a + 2.0 * d + g)) / (8.0 * dx)
    dz_dy = ((g + 2.0 * h + i) - (a + 2.0 * b + c)) / (8.0 * dy)

    rise_run = np.sqrt(dz_dx**2 + dz_dy**2)
    slope_pct = rise_run * 100.0

    if valid_mask is not None:
        slope_pct[~valid_mask] = nodata

    return slope_pct.astype(np.float32)


def compute_zonal_stats(polygons, data_arr, transform, nodata=-9999.0):
    try:
        from rasterstats import zonal_stats
        stats = zonal_stats(
            polygons,
            data_arr,
            affine=transform,
            nodata=nodata,
            stats=["mean", "max"]
        )
        means = [s["mean"] if s["mean"] is not None else 0.0 for s in stats]
        maxs = [s["max"] if s["max"] is not None else 0.0 for s in stats]
        return means, maxs
    except ImportError:
        means, maxs = [], []
        for poly in polygons:
            minx, miny, maxx, maxy = poly.bounds
            win = from_bounds(minx, miny, maxx, maxy, transform).round_lengths().round_offsets()
            win_slices = win.toslices()
            sub_arr = data_arr[win_slices]
            sub_trans = win_transform(win, transform)
            geom_m = geometry_mask([poly], out_shape=sub_arr.shape, transform=sub_trans, invert=True)
            vals = sub_arr[geom_m & (sub_arr != nodata) & ~np.isnan(sub_arr)]
            if len(vals) > 0:
                means.append(float(np.mean(vals)))
                maxs.append(float(np.max(vals)))
            else:
                means.append(0.0)
                maxs.append(0.0)
        return means, maxs


def main():
    parser = argparse.ArgumentParser(description="Process elevation models for CHM and slope")
    parser.add_argument("--aoi", type=str, default="aoi1", choices=["aoi1", "aoi2"], help="AOI identifier (default: aoi1)")
    args = parser.parse_args()

    project_root = Path(__file__).resolve().parents[1]
    raw_dir = project_root / "data" / "raw"
    processed_dir = project_root / "data" / "processed"
    processed_dir.mkdir(parents=True, exist_ok=True)

    if args.aoi == "aoi2":
        dtm_path = raw_dir / "dtm1_aoi2.tif"
        if not dtm_path.exists():
            dtm_path = raw_dir / "dtm1_aas_aoi2.tif"
        dom_path = raw_dir / "dom1_aoi2.tif"
        if not dom_path.exists():
            dom_path = raw_dir / "dom1_aas_aoi2.tif"
        chm_path = processed_dir / "chm_aoi2.tif"
        slope_path = processed_dir / "slope_pct_aoi2.tif"
        clusters_path = processed_dir / "chm_clusters_aoi2.gpkg"
    else:
        dtm_path = raw_dir / "dtm1_aas.tif"
        dom_path = raw_dir / "dom1_aas.tif"
        chm_path = processed_dir / "chm_aas.tif"
        slope_path = processed_dir / "slope_pct_aas.tif"
        clusters_path = processed_dir / "chm_clusters.gpkg"

    if not dtm_path.exists() or not dom_path.exists():
        sys.exit(f"Error: input files not found for {args.aoi} in {raw_dir}: {dtm_path.name}, {dom_path.name}")

    print(f"=== 1. Reading DTM1 and DOM1 for {args.aoi.upper()} ===")
    with rasterio.open(dtm_path) as src_dtm, rasterio.open(dom_path) as src_dom:
        profile = src_dtm.profile.copy()
        dtm = src_dtm.read(1)
        dom = src_dom.read(1)
        transform = src_dtm.transform
        crs = src_dtm.crs
        dtm_nodata = src_dtm.nodata
        dom_nodata = src_dom.nodata

    print(f"Grid dimensions: {dtm.shape[1]}x{dtm.shape[0]} px")
    print(f"Resolution: {abs(transform.a):.1f}x{abs(transform.e):.1f} m, CRS: {crs}")

    valid_mask = np.ones_like(dtm, dtype=bool)
    if dtm_nodata is not None:
        valid_mask &= (dtm != dtm_nodata)
    valid_mask &= ~np.isnan(dtm)

    if dom_nodata is not None:
        valid_mask &= (dom != dom_nodata)
    valid_mask &= ~np.isnan(dom)

    valid_count = int(np.sum(valid_mask))
    total_pixels = dtm.size
    print(f"Valid pixels: {valid_count} of {total_pixels} ({valid_count / total_pixels * 100:.1f}%)")

    print("\n=== 2. Computing CHM (DOM1 - DTM1) ===")
    chm = np.full_like(dtm, -9999.0, dtype=np.float32)
    diff = dom[valid_mask] - dtm[valid_mask]
    chm[valid_mask] = np.maximum(0.0, diff)

    valid_chm = chm[valid_mask]
    chm_min, chm_max, chm_mean = float(np.min(valid_chm)), float(np.max(valid_chm)), float(np.mean(valid_chm))
    pct_above_25 = float(np.sum(valid_chm >= 2.5) / valid_count * 100.0)

    print(f"CHM range: {chm_min:.2f} .. {chm_max:.2f} m (mean: {chm_mean:.2f} m)")
    print(f"Pixels with CHM >= 2.5 m: {pct_above_25:.1f}% of area")

    chm_profile = profile.copy()
    chm_profile.update(
        dtype=rasterio.float32,
        count=1,
        nodata=-9999.0,
        compress="lzw"
    )
    with rasterio.open(chm_path, "w", **chm_profile) as dst:
        dst.write(chm, 1)
    print(f"Saved: {chm_path.relative_to(project_root)}")

    print("\n=== 3. Computing slope_pct (Horn's method) ===")
    dx = abs(transform.a)
    dy = abs(transform.e)
    slope_pct = compute_slope_horn_pct(dtm, dx=dx, dy=dy, valid_mask=valid_mask, nodata=-9999.0)

    valid_slope = slope_pct[valid_mask]
    slope_min, slope_max = float(np.min(valid_slope)), float(np.max(valid_slope))
    slope_mean, slope_median = float(np.mean(valid_slope)), float(np.median(valid_slope))
    pct_steep_20 = float(np.sum(valid_slope >= 20.0) / valid_count * 100.0)

    print(f"Slope range: {slope_min:.1f}% .. {slope_max:.1f}% (mean: {slope_mean:.1f}%, median: {slope_median:.1f}%)")
    print(f"Slopes >= 20% (indicative machinery threshold): {pct_steep_20:.1f}% of area")

    slope_profile = profile.copy()
    slope_profile.update(
        dtype=rasterio.float32,
        count=1,
        nodata=-9999.0,
        compress="lzw"
    )
    with rasterio.open(slope_path, "w", **slope_profile) as dst:
        dst.write(slope_pct, 1)
    print(f"Saved: {slope_path.relative_to(project_root)}")

    print("\n=== 4. Vectorizing clusters (CHM >= 2.5 m, >= 25 m²) ===")
    chm_bin = (chm >= 2.5) & valid_mask
    chm_bin_uint8 = chm_bin.astype(np.uint8)

    raw_features = []
    filtered_count = 0
    for geom_dict, val in shapes(chm_bin_uint8, mask=chm_bin_uint8, transform=transform, connectivity=8):
        if val == 1:
            poly = shape(geom_dict)
            if not poly.is_valid:
                poly = make_valid(poly)
            if poly.area >= 25.0:
                raw_features.append(poly)
            else:
                filtered_count += 1

    print(f"Extracted clusters: {len(raw_features)} (filtered noise < 25 m²: {filtered_count} polygons)")

    if len(raw_features) == 0:
        print("Warning: no clusters found.")
        return

    means, maxs = compute_zonal_stats(raw_features, chm, transform, nodata=-9999.0)

    areas_m2 = [round(float(p.area), 2) for p in raw_features]
    areas_daa = [round(float(p.area / 1000.0), 4) for p in raw_features]

    gdf = gpd.GeoDataFrame(
        {
            "cluster_id": np.arange(1, len(raw_features) + 1, dtype=int),
            "area_m2": areas_m2,
            "area_daa": areas_daa,
            "chm_mean": [round(float(m), 2) for m in means],
            "chm_max": [round(float(mx), 2) for mx in maxs],
            "geometry": raw_features,
        },
        crs=crs,
    )

    gdf.to_file(clusters_path, layer="chm_clusters", driver="GPKG")
    print(f"Saved: {clusters_path.relative_to(project_root)}")

    total_area_daa = float(gdf["area_daa"].sum())
    mean_area_m2 = float(gdf["area_m2"].mean())
    max_height = float(gdf["chm_max"].max())
    total_grid_daa = total_pixels / 1000.0
    print(f"Total cluster area: {total_area_daa:.2f} daa ({total_area_daa / total_grid_daa * 100:.1f}% of {args.aoi.upper()})")
    print(f"Mean cluster area: {mean_area_m2:.1f} m²")
    print(f"Max cluster height: {max_height:.2f} m")
    print("\nDone.")


if __name__ == "__main__":
    main()
