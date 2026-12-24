#!/usr/bin/env python3
"""
scripts/03_render_candidate_cards.py

Generate mobile-friendly HTML review report and multi-panel PNG preview cards
for shortlisted AR5 screening discrepancy candidates in Ås municipality (AOI 1).

Key functionality:
1. Load candidates from data/processed/candidates_aas.gpkg (EPSG:25832).
2. Filter shortlist of 10-12 priority candidates across all three screening detectors:
   - All high-priority building encroachments ('bygg': BYGG_006, 008, 032, 033)
   - Overgrowth candidates in field interior ('gjengroing': GJEN_001, 002)
   - Representative soil and slope candidates ('jord_helning': JORD_012, 011, 033, 004, 005, 027)
3. For each candidate, generate a 3-panel PNG inspection card (bbox ±120m buffer):
   - Panel 1: Composite AR5:
              - Bottom layer: NIBIO AR5 Arealtype (wms.nibio.no/cgi-bin/ar5, full color fill)
                Fallback (if down): desaturated Topo backdrop
              - Top layer: NIBIO ar5forvaltning2 (wms.nibio.no/cgi-bin/ar5forvaltning2, AR5flater boundaries & codes)
              - Candidate polygon outline in bold magenta (#ff0055)
   - Panel 2: Local raster analytics:
              - For 'bygg' & 'gjengroing': CHM canopy/structure height (chm_aas.tif, >= 2.5m)
              - For 'jord_helning': Slope percentage (slope_pct_aas.tif, >= 20% highlight)
   - Panel 3: Open Kartverket Topographic WMS (topo) backdrop + candidate contour outline
4. Generate responsive single-column HTML review report at reports/candidate_review/index.html:
   - Direct clickable links to Kilden (reprojected to native EPSG:25833 UTM 33N)
   - Direct clickable links to Norge i bilder (EPSG:25832 UTM 32N)
   - Candidate attributes (ID, Gnr/Bnr, Area daa/m², UTM 32N & 33N coordinates, reason)
   - Mobile-optimized layout with interactive category filtering
"""

import argparse
from io import BytesIO
import json
import math
import os
from pathlib import Path
import sqlite3
import sys
import time
import urllib.parse
import urllib.request

try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle
    from mpl_toolkits.axes_grid1 import make_axes_locatable
    import numpy as np
    from PIL import Image
    import geopandas as gpd
    import rasterio
    from rasterio.windows import from_bounds
    HAS_GEOSPATIAL_STACK = True
except ImportError:
    HAS_GEOSPATIAL_STACK = False

# ------------------------------------------------------------------------------
# Verified Open WMS Service Endpoints (EPSG:25832 compatible, no token required)
# ------------------------------------------------------------------------------
WMS_NIBIO_AR5_FILL = "https://wms.nibio.no/cgi-bin/ar5"                # Layer: Arealtype (solid land class fill)
WMS_NIBIO_AR5_ADMIN = "https://wms.nibio.no/cgi-bin/ar5forvaltning2"   # Layer: AR5flater (administrative boundaries & codes)
WMS_KARTVERKET_TOPO = "https://wms.geonorge.no/skwms1/wms.topo"        # Layer: topo (Kartverket topographic backdrop)

# Target candidate shortlist IDs (12 candidates representing all 4 case studies)
SHORTLIST_IDS = [
    # Building encroachments on mapped farmland (Case 3 candidates: 21 vs 11 vs 50+46)
    "BYGG_006",  # Active construction IG, 34/90, 0.24 daa
    "BYGG_008",  # Active construction IG, 34/90, 0.24 daa
    "BYGG_032",  # Completed building FA, 54/369, 0.06 daa
    "BYGG_033",  # Completed building FA, 34/94, 0.04 daa
    # Tree/shrub overgrowth in field interior (Case 1 candidates: 21 -> 30)
    "GJEN_001",  # Field interior overgrowth (-8m buffer), 43/3, 0.10 daa, max CHM 18.5m
    "GJEN_002",  # Field interior overgrowth (-8m buffer), 34/4,8, 0.03 daa, max CHM 8.4m
    # Soil and slope anomalies (Case 2: 21/22 <-> 23, Case 4: 21+45 vs 60 vs 30)
    "JORD_012",  # Steep slope 20-33% (helling=23), 54/3, 7.55 daa
    "JORD_011",  # Bakkeplanert terrain (forstyrrelser=1), 34/6, 7.67 daa
    "JORD_033",  # Bakkeplanert terrain (forstyrrelser=1), 44/1, 2.09 daa
    "JORD_004",  # Organic topsoil (organiskmateriale=4, forstyrrelser=9), 42/1, 10.86 daa
    "JORD_005",  # Organic topsoil (organiskmateriale=4, WRB: ST), 54/3, 10.83 daa
    "JORD_027",  # Organic topsoil (organiskmateriale=4, WRB: GL), 43/2, 3.38 daa
]


def utm32_to_utm33(e32, n32):
    """
    Convert UTM zone 32N (EPSG:25832) to UTM zone 33N (EPSG:25833).
    NIBIO Kilden's native primary projection is EPSG:25833 (UTM 33N).
    Passing UTM 33 coordinates ensures links open directly on the candidate site in Ås.
    """
    try:
        import pyproj
        transformer = pyproj.Transformer.from_crs("EPSG:25832", "EPSG:25833", always_xy=True)
        e33, n33 = transformer.transform(e32, n32)
        return float(e33), float(n33)
    except Exception:
        pass

    # Exact analytical Transverse Mercator transformation (GRS80 ellipsoid)
    a = 6378137.0
    f = 1.0 / 298.257222101
    b = a * (1.0 - f)
    e2 = (a**2 - b**2) / (a**2)
    e_prime2 = (a**2 - b**2) / (b**2)
    k0 = 0.9996

    # 1. UTM 32 to Lat/Lon
    x = e32 - 500000.0
    y = n32
    M = y / k0
    mu = M / (a * (1.0 - e2 / 4.0 - 3.0 * e2**2 / 64.0 - 5.0 * e2**3 / 256.0))
    e1 = (1.0 - math.sqrt(1.0 - e2)) / (1.0 + math.sqrt(1.0 - e2))
    J1 = 3.0 * e1 / 2.0 - 27.0 * e1**3 / 32.0
    J2 = 21.0 * e1**2 / 16.0 - 55.0 * e1**4 / 32.0
    J3 = 151.0 * e1**3 / 96.0
    J4 = 1097.0 * e1**4 / 512.0
    fp = mu + J1 * math.sin(2.0 * mu) + J2 * math.sin(4.0 * mu) + J3 * math.sin(6.0 * mu) + J4 * math.sin(8.0 * mu)

    C1 = e_prime2 * math.cos(fp)**2
    T1 = math.tan(fp)**2
    R1 = a * (1.0 - e2) / ((1.0 - e2 * math.sin(fp)**2)**1.5)
    N1 = a / math.sqrt(1.0 - e2 * math.sin(fp)**2)
    D = x / (N1 * k0)

    lat = fp - (N1 * math.tan(fp) / R1) * (
        D**2 / 2.0
        - (5.0 + 3.0 * T1 + 10.0 * C1 - 4.0 * C1**2 - 9.0 * e_prime2) * D**4 / 24.0
        + (61.0 + 90.0 * T1 + 298.0 * C1 + 45.0 * T1**2 - 252.0 * e_prime2 - 3.0 * C1**2) * D**6 / 720.0
    )
    lon0_32 = math.radians(9.0)
    lon = lon0_32 + (
        D
        - (1.0 + 2.0 * T1 + C1) * D**3 / 6.0
        + (5.0 - 2.0 * C1 + 28.0 * T1 - 3.0 * C1**2 + 8.0 * e_prime2 + 24.0 * T1**2) * D**5 / 120.0
    ) / math.cos(fp)

    # 2. Lat/Lon to UTM 33
    lon0_33 = math.radians(15.0)
    dlon = lon - lon0_33
    N = a / math.sqrt(1.0 - e2 * math.sin(lat)**2)
    T = math.tan(lat)**2
    C = e_prime2 * math.cos(lat)**2
    A = math.cos(lat) * dlon
    M_val = a * (
        (1.0 - e2 / 4.0 - 3.0 * e2**2 / 64.0 - 5.0 * e2**3 / 256.0) * lat
        - (3.0 * e2 / 8.0 + 3.0 * e2**2 / 32.0 + 45.0 * e2**3 / 1024.0) * math.sin(2.0 * lat)
        + (15.0 * e2**2 / 256.0 + 45.0 * e2**3 / 1024.0) * math.sin(4.0 * lat)
        - (35.0 * e2**3 / 3072.0) * math.sin(6.0 * lat)
    )

    e33 = 500000.0 + k0 * N * (
        A
        + (1.0 - T + C) * A**3 / 6.0
        + (5.0 - 18.0 * T + T**2 + 72.0 * C - 58.0 * e_prime2) * A**5 / 120.0
    )
    n33 = k0 * (
        M_val
        + N * math.tan(lat) * (
            A**2 / 2.0
            + (5.0 - T + 9.0 * C + 4.0 * C**2) * A**4 / 24.0
            + (61.0 - 58.0 * T + T**2 + 600.0 * C - 330.0 * e_prime2) * A**6 / 720.0
        )
    )
    return float(e33), float(n33)


def fetch_wms_image(base_url, layers, bbox, width=600, height=600, transparent=True, retries=3, timeout=20):
    """
    Fetch a WMS GetMap PNG image for the given bounding box in EPSG:25832.
    Returns a PIL.Image instance (RGBA) or None on persistent failure.
    """
    minx, miny, maxx, maxy = bbox
    params = {
        "service": "WMS",
        "version": "1.3.0",
        "request": "GetMap",
        "layers": layers,
        "styles": "",
        "crs": "EPSG:25832",
        "bbox": f"{minx:.2f},{miny:.2f},{maxx:.2f},{maxy:.2f}",
        "width": str(width),
        "height": str(height),
        "format": "image/png",
        "transparent": "TRUE" if transparent else "FALSE",
    }
    url = f"{base_url}?{urllib.parse.urlencode(params)}"
    headers = {"User-Agent": "NIBIO-AR5-Review/1.0 (Norwegian Land Resource Candidate Screening)"}
    req = urllib.request.Request(url, headers=headers)

    for attempt in range(1, retries + 1):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as response:
                content = response.read()
                if content.startswith(b"\x89PNG") or b"<ServiceException" not in content[:300]:
                    return Image.open(BytesIO(content)).convert("RGBA")
                else:
                    print(f"  [WARN] WMS returned non-PNG payload (attempt {attempt}/{retries}): {content[:150]}")
        except Exception as exc:
            if attempt == retries:
                print(f"  [ERROR] Failed to fetch WMS from {base_url} after {retries} attempts: {exc}")
                return None
            time.sleep(1.0 * attempt)
    return None


def add_scale_bar(ax, bbox, length=50.0, label="50 m"):
    """
    Draw a clean, high-contrast metric scale bar in the lower-right corner.
    """
    minx, miny, maxx, maxy = bbox
    width = maxx - minx
    height = maxy - miny

    x0 = maxx - length - width * 0.05
    y0 = miny + height * 0.05
    bar_h = height * 0.018

    # Background dark pill for readability
    bg_pad_x = length * 0.12
    bg_pad_y = bar_h * 1.5
    ax.add_patch(
        Rectangle(
            (x0 - bg_pad_x, y0 - bg_pad_y),
            length + 2 * bg_pad_x,
            bar_h * 4.2 + bg_pad_y,
            facecolor="#0f172a",
            alpha=0.75,
            edgecolor="#334155",
            linewidth=0.8,
            zorder=10,
        )
    )

    # Black and white alternating bar segments
    half_l = length / 2.0
    ax.add_patch(Rectangle((x0, y0), half_l, bar_h, facecolor="#ffffff", edgecolor="#000000", lw=0.6, zorder=11))
    ax.add_patch(Rectangle((x0 + half_l, y0), half_l, bar_h, facecolor="#000000", edgecolor="#ffffff", lw=0.6, zorder=11))

    # Scale label
    ax.text(
        x0 + half_l,
        y0 + bar_h * 1.6,
        label,
        color="#ffffff",
        fontsize=8,
        fontweight="bold",
        ha="center",
        va="bottom",
        zorder=12,
    )


def plot_candidate_geometry(ax, geom, outline_color="#ff0055", lw=2.5):
    """
    Plot candidate polygon outline and centroid marker.
    """
    if geom is None or geom.is_empty:
        return

    if geom.geom_type == "Polygon":
        polys = [geom]
    elif geom.geom_type == "MultiPolygon":
        polys = list(geom.geoms)
    else:
        polys = []

    for poly in polys:
        x, y = poly.exterior.xy
        ax.plot(x, y, color=outline_color, linewidth=lw, zorder=8)
        for interior in poly.interiors:
            ix, iy = interior.xy
            ax.plot(ix, iy, color=outline_color, linewidth=lw * 0.8, linestyle="--", zorder=8)

    # Centroid crosshair
    cx, cy = geom.centroid.x, geom.centroid.y
    ax.plot(cx, cy, marker="+", markersize=9, markeredgewidth=2.2, color=outline_color, zorder=9)


def render_candidate_card(cand, chm_src, slope_src, out_path):
    """
    Render a 3-panel PNG inspection card for a single candidate.
    Panel 1: NIBIO AR5 Arealtype (solid fill) + ar5forvaltning2 (transparent codes/borders).
             Fallback to desaturated topo if ar5 fill is unavailable.
    Panel 2: Local raster analytics (CHM height >= 2.5m or Slope % >= 20%).
    Panel 3: Kartverket Topographic WMS backdrop.
    """
    geom = cand.geometry
    minx, miny, maxx, maxy = geom.bounds
    cx = (minx + maxx) / 2.0
    cy = (miny + maxy) / 2.0

    # Ensure square extent with at least ±120m buffer or 40m padding beyond polygon
    half_span = max(120.0, (maxx - minx) / 2.0 + 40.0, (maxy - miny) / 2.0 + 40.0)
    b_minx = cx - half_span
    b_maxx = cx + half_span
    b_miny = cy - half_span
    b_maxy = cy + half_span
    bbox = (b_minx, b_miny, b_maxx, b_maxy)

    cand_id = cand["cand_id"]
    detector = cand["detector"]
    priority = cand["priority"].upper()
    area_daa = cand["area_daa"]
    area_m2 = cand["area_m2"]
    gnr_bnr = cand["gnr_bnr"] if cand["gnr_bnr"] else "N/A"
    east = cand["east_25832"]
    north = cand["north_25832"]
    reason = cand["summary_reason"]

    # 1. Fetch Panel 3: Kartverket Topo (topo) first (used also as fallback backdrop for Panel 1)
    img_topo = fetch_wms_image(WMS_KARTVERKET_TOPO, layers="topo", bbox=bbox, width=600, height=600)

    # 2. Fetch Panel 1 WMS:
    #    Layer A (bottom): NIBIO AR5 Arealtype color fill
    #    Layer B (top): NIBIO ar5forvaltning2 AR5flater boundaries & labels
    img_ar5_fill = fetch_wms_image(WMS_NIBIO_AR5_FILL, layers="Arealtype", bbox=bbox, width=600, height=600)
    img_ar5_admin = fetch_wms_image(WMS_NIBIO_AR5_ADMIN, layers="AR5flater", bbox=bbox, width=600, height=600)

    # Compose Panel 1 image:
    if img_ar5_fill is not None:
        base_panel1 = img_ar5_fill
    elif img_topo is not None:
        # Fallback to desaturated grayscale topo map with soft contrast
        gray_topo = img_topo.convert("L").convert("RGBA")
        base_panel1 = Image.blend(gray_topo, Image.new("RGBA", gray_topo.size, (255, 255, 255, 255)), 0.25)
    else:
        base_panel1 = Image.new("RGBA", (600, 600), (30, 41, 59, 255))

    if img_ar5_admin is not None:
        panel1_composite = Image.alpha_composite(base_panel1, img_ar5_admin)
    else:
        panel1_composite = base_panel1

    # 3. Extract Raster Window Panel 2: CHM or Slope
    win = from_bounds(b_minx, b_miny, b_maxx, b_maxy, chm_src.transform)
    if detector in ("bygg", "gjengroing"):
        raster_data = chm_src.read(1, window=win, boundless=True, fill_value=-9999.0)
        panel2_mode = "chm"
    else:
        raster_data = slope_src.read(1, window=win, boundless=True, fill_value=-9999.0)
        panel2_mode = "slope"

    # 4. Construct Multi-panel Figure
    fig, axes = plt.subplots(1, 3, figsize=(18, 6.4), facecolor="#0f172a")

    # Header title banner
    title_text = (
        f"Candidate: {cand_id}  |  Detector: {detector} ({priority})  |  "
        f"Gnr/Bnr: {gnr_bnr}  |  Areal: {area_daa:.2f} daa ({area_m2:.0f} m²)\n"
        f"UTM 32N: E {east:.1f}, N {north:.1f}  |  {reason}"
    )
    fig.suptitle(title_text, color="#f8fafc", fontsize=11, fontweight="bold", y=0.98)

    # ---- Panel 1: NIBIO AR5 Arealtype + ar5forvaltning2 ----
    ax1 = axes[0]
    ax1.set_facecolor("#1e293b")
    ax1.imshow(panel1_composite, extent=[b_minx, b_maxx, b_miny, b_maxy], origin="upper")
    plot_candidate_geometry(ax1, geom, outline_color="#ff0055", lw=2.5)
    add_scale_bar(ax1, bbox, length=50.0, label="50 m")
    ax1.set_title("1. NIBIO AR5 Arealtype + Grenser", color="#38bdf8", fontsize=11, fontweight="bold", pad=8)
    ax1.set_xlim(b_minx, b_maxx)
    ax1.set_ylim(b_miny, b_maxy)
    ax1.tick_params(colors="#94a3b8", labelsize=8)
    ax1.set_xlabel("East (EPSG:25832)", color="#94a3b8", fontsize=8)
    ax1.set_ylabel("North (EPSG:25832)", color="#94a3b8", fontsize=8)

    # ---- Panel 2: CHM or Slope % ----
    ax2 = axes[1]
    ax2.set_facecolor("#1e293b")
    clean_raster = np.where(raster_data == -9999.0, np.nan, raster_data)

    if panel2_mode == "chm":
        im2 = ax2.imshow(
            clean_raster,
            extent=[b_minx, b_maxx, b_miny, b_maxy],
            origin="upper",
            cmap="viridis",
            vmin=0.0,
            vmax=20.0,
        )
        panel2_title = "2. CHM Tre-/Bygghøyde (≥2.5m markert)"
        cbar_label = "CHM Høyde (m)"
        try:
            ny, nx = clean_raster.shape
            gx = np.linspace(b_minx, b_maxx, nx)
            gy = np.linspace(b_maxy, b_miny, ny)
            valid_mask = ~np.isnan(clean_raster)
            if np.any(clean_raster[valid_mask] >= 2.5):
                ax2.contour(gx, gy, clean_raster, levels=[2.5], colors=["#ef4444"], linewidths=1.2, zorder=7)
        except Exception:
            pass
    else:
        im2 = ax2.imshow(
            clean_raster,
            extent=[b_minx, b_maxx, b_miny, b_maxy],
            origin="upper",
            cmap="YlOrRd",
            vmin=0.0,
            vmax=35.0,
        )
        panel2_title = "2. Helning % (Horn 1981, ≥20% markert)"
        cbar_label = "Helning (%)"
        try:
            ny, nx = clean_raster.shape
            gx = np.linspace(b_minx, b_maxx, nx)
            gy = np.linspace(b_maxy, b_miny, ny)
            valid_mask = ~np.isnan(clean_raster)
            if np.any(clean_raster[valid_mask] >= 20.0):
                ax2.contour(gx, gy, clean_raster, levels=[20.0], colors=["#7c3aed"], linewidths=1.2, zorder=7)
        except Exception:
            pass

    plot_candidate_geometry(ax2, geom, outline_color="#ff0055", lw=2.5)
    ax2.set_title(panel2_title, color="#a78bfa", fontsize=11, fontweight="bold", pad=8)
    ax2.set_xlim(b_minx, b_maxx)
    ax2.set_ylim(b_miny, b_maxy)
    ax2.tick_params(colors="#94a3b8", labelsize=8)
    ax2.set_xlabel("East (EPSG:25832)", color="#94a3b8", fontsize=8)

    divider2 = make_axes_locatable(ax2)
    cax2 = divider2.append_axes("right", size="3.5%", pad=0.08)
    cbar2 = fig.colorbar(im2, cax=cax2)
    cbar2.set_label(cbar_label, color="#94a3b8", fontsize=8)
    cbar2.ax.tick_params(colors="#94a3b8", labelsize=7)

    # ---- Panel 3: Kartverket Topo WMS ----
    ax3 = axes[2]
    ax3.set_facecolor("#1e293b")
    if img_topo is not None:
        ax3.imshow(img_topo, extent=[b_minx, b_maxx, b_miny, b_maxy], origin="upper")
    else:
        ax3.text(0.5, 0.5, "Topo WMS Unavailable", color="#f87171", ha="center", va="center", transform=ax3.transAxes)
    plot_candidate_geometry(ax3, geom, outline_color="#ff0055", lw=2.5)
    add_scale_bar(ax3, bbox, length=50.0, label="50 m")
    ax3.set_title("3. Kartverket Topo (FKB / N50)", color="#4ade80", fontsize=11, fontweight="bold", pad=8)
    ax3.set_xlim(b_minx, b_maxx)
    ax3.set_ylim(b_miny, b_maxy)
    ax3.tick_params(colors="#94a3b8", labelsize=8)
    ax3.set_xlabel("East (EPSG:25832)", color="#94a3b8", fontsize=8)

    plt.tight_layout(rect=[0.01, 0.02, 0.99, 0.93])
    fig.savefig(out_path, dpi=130, facecolor=fig.get_facecolor(), edgecolor="none")
    plt.close(fig)


def fetch_ar5_feature_info(east, north):
    """
    Fetch live FKB-AR5 polygon attributes from NIBIO WMS GetFeatureInfo.
    Layer: AR5flater from https://wms.nibio.no/cgi-bin/ar5forvaltning2
    """
    buf = 10.0
    bbox_str = f"{east - buf:.1f},{north - buf:.1f},{east + buf:.1f},{north + buf:.1f}"
    params = {
        "SERVICE": "WMS",
        "VERSION": "1.1.1",
        "REQUEST": "GetFeatureInfo",
        "LAYERS": "AR5flater",
        "QUERY_LAYERS": "AR5flater",
        "SRS": "EPSG:25832",
        "BBOX": bbox_str,
        "WIDTH": "101",
        "HEIGHT": "101",
        "X": "50",
        "Y": "50",
        "INFO_FORMAT": "application/vnd.ogc.gml"
    }
    url = f"{WMS_NIBIO_AR5_ADMIN}?{urllib.parse.urlencode(params)}"
    info = {
        "artype": "N/A",
        "artype_beskrivelse": "N/A",
        "argrunnf": "N/A",
        "argrunnf_beskrivelse": "N/A",
        "verifiseringsdato": "N/A",
        "areal_da": "N/A",
        "opphav": "N/A",
    }
    try:
        import xml.etree.ElementTree as ET
        req = urllib.request.Request(url, headers={"User-Agent": "AR5-Screening-QA/1.0"})
        with urllib.request.urlopen(req, timeout=4) as resp:
            xml_text = resp.read().decode("utf-8", errors="replace")
        root = ET.fromstring(xml_text)
        for elem in root.iter():
            tag = elem.tag.split("}")[-1]
            if tag in info and elem.text:
                info[tag] = elem.text.strip()
    except Exception:
        pass
    return info


def generate_html_report(candidates, cards_dir_rel, out_html_path):
    """
    Generate responsive mobile-friendly HTML review report.
    Coordinates are provided in native UTM 32N and converted to UTM 33N for Kilden.
    """
    cards_html = []
    category_counts = {"all": len(candidates), "bygg": 0, "gjengroing": 0, "jord_helning": 0}

    for cand in candidates:
        cand_id = cand["cand_id"]
        detector = cand["detector"]
        priority = cand["priority"].lower()
        area_daa = cand["area_daa"]
        area_m2 = cand["area_m2"]
        gnr_bnr = cand["gnr_bnr"] if cand["gnr_bnr"] else "N/A"
        east = cand["east_25832"]
        north = cand["north_25832"]
        reason = cand["summary_reason"]
        category_counts[detector] = category_counts.get(detector, 0) + 1

        # Coordinate transformation: Kilden defaults to EPSG:25833 (UTM 33N)
        east33, north33 = utm32_to_utm33(east, north)
        kilden_url = f"https://kilden.nibio.no/?x={east33:.1f}&y={north33:.1f}&zoom=12"
        nib_url = f"https://norgeibilder.no/?x={east:.0f}&y={north:.0f}&level=16&utm=32"
        card_img_rel = f"{cards_dir_rel}/{cand_id}.png"

        if detector == "bygg":
            case_badge = "Kandidat for Case 3 (21 vs 11 Bebygd)"
        elif detector == "gjengroing":
            case_badge = "Kandidat for Case 1 (21 -> 30 Skog)"
        elif cand_id in ("JORD_011", "JORD_012", "JORD_033"):
            case_badge = "Kandidat for Case 2 (21/22 <-> 23 Innmarksbeite)"
        else:
            case_badge = "Kandidat for Case 4 (21+45 Myr vs 60 vs 30)"

        priority_class = "badge-priority-high" if priority == "high" else "badge-priority-med"
        detector_class = f"badge-detector-{detector}"

        # Live FKB-AR5 GetFeatureInfo (GML)
        ar5_live = fetch_ar5_feature_info(east, north)

        card_markup = f"""
        <article class="candidate-card" data-detector="{detector}">
          <div class="card-header">
            <div class="header-left">
              <span class="cand-id">{cand_id}</span>
              <span class="badge {priority_class}">{priority.upper()}</span>
              <span class="badge {detector_class}">{detector}</span>
            </div>
            <span class="case-badge">{case_badge}</span>
          </div>

          <div class="meta-grid">
            <div class="meta-item">
              <span class="meta-label">Matrikkel (Gnr/Bnr)</span>
              <span class="meta-value">{gnr_bnr}</span>
            </div>
            <div class="meta-item">
              <span class="meta-label">Areal</span>
              <span class="meta-value">{area_daa:.2f} daa <small>({area_m2:.0f} m²)</small></span>
            </div>
            <div class="meta-item">
              <span class="meta-label">Koordinater</span>
              <span class="meta-value">UTM 32: E {east:.1f}, N {north:.1f}<br><small style="color:#38bdf8;">UTM 33 (Kilden): E {east33:.1f}, N {north33:.1f}</small></span>
            </div>
            <div class="meta-item full-width" style="background: rgba(14, 165, 233, 0.08); border-left: 3px solid #38bdf8; padding: 8px 12px; border-radius: 4px;">
              <span class="meta-label" style="color: #38bdf8; font-weight: 600;">Gjeldende FKB-AR5 (Live WMS GetFeatureInfo)</span>
              <span class="meta-value" style="font-size: 0.85rem; line-height: 1.5;">
                <b>Arealtype:</b> {ar5_live.get('artype', 'N/A')} ({ar5_live.get('artype_beskrivelse', 'Ukjent')}) &bull; 
                <b>Grunnforhold:</b> {ar5_live.get('argrunnf', 'N/A')} ({ar5_live.get('argrunnf_beskrivelse', 'Ukjent')}) &bull; 
                <b>Verifisert:</b> <span style="color:#f59e0b; font-weight:600;">{ar5_live.get('verifiseringsdato', 'N/A')}</span> &bull; 
                <b>Areal flate:</b> {ar5_live.get('areal_da', 'N/A')} daa &bull; 
                <b>Opphav:</b> {ar5_live.get('opphav', 'N/A')}
              </span>
            </div>
            <div class="meta-item full-width">
              <span class="meta-label">Avviksårsak / Skjermingsgrunn</span>
              <span class="meta-value reason-text">{reason}</span>
            </div>
          </div>

          <div class="card-image-wrapper">
            <a href="{card_img_rel}" target="_blank" title="Klikk for full oppløsning">
              <img src="{card_img_rel}" alt="Kartkort {cand_id}" loading="lazy" class="card-img" onerror="this.parentElement.innerHTML='<div style=\\'padding:30px;text-align:center;color:#94a3b8;font-size:0.85rem;\\'>Kort ikke generert ennå (kjør skript i Jupyter for PNG-rendering)</div>'">
            </a>
            <div class="image-hint">3 paneler: 1. NIBIO AR5 Arealtype + Grenser | 2. CHM / Helning % | 3. Kartverket Topo WMS</div>
          </div>

          <div class="action-buttons">
            <a href="{kilden_url}" target="_blank" rel="noopener" class="btn btn-kilden" title="Åpne i NIBIO Kilden (UTM 33N)">
              <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 2a8 8 0 0 0-8 8c0 5.25 8 12 8 12s8-6.75 8-12a8 8 0 0 0-8-8z"/><circle cx="12" cy="10" r="3"/></svg>
              Åpne i Kilden
            </a>
            <a href="{nib_url}" target="_blank" rel="noopener" class="btn btn-nib" title="Åpne i Norge i bilder (UTM 32N)">
              <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="8.5" cy="8.5" r="1.5"/><polyline points="21 15 16 10 5 21"/></svg>
              Norge i bilder
            </a>
            <button class="btn btn-copy" onclick="copyCoords('{east:.1f}', '{north:.1f}', this)" title="Kopier UTM 32N koordinater">
              <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="9" y="9" width="13" height="13" rx="2" ry="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>
              Kopier E/N (32)
            </button>
          </div>
        </article>
        """
        cards_html.append(card_markup)

    all_cards_str = "\n".join(cards_html)

    html_content = f"""<!doctype html>
<html lang="no">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0">
  <title>AR5 Screening Review | Ås kommune (3218)</title>
  <style>
    :root {{
      --bg: #090d16;
      --card-bg: #131c2e;
      --border: #1e293b;
      --border-focus: #3b82f6;
      --text: #f1f5f9;
      --text-muted: #94a3b8;
      --accent-blue: #38bdf8;
      --accent-green: #34d399;
      --accent-purple: #a78bfa;
      --accent-red: #f43f5e;
      --accent-amber: #f59e0b;
      --font: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
    }}
    * {{ box-sizing: border-box; margin: 0; padding: 0; }}
    body {{
      background-color: var(--bg);
      color: var(--text);
      font-family: var(--font);
      line-height: 1.45;
      padding-bottom: 60px;
    }}
    header {{
      background: #0f172a;
      border-bottom: 1px solid var(--border);
      position: sticky;
      top: 0;
      z-index: 100;
      padding: 12px 16px;
      backdrop-filter: blur(8px);
    }}
    .header-content {{
      max-width: 820px;
      margin: 0 auto;
    }}
    .title-row {{
      display: flex;
      justify-content: space-between;
      align-items: center;
      margin-bottom: 8px;
    }}
    h1 {{
      font-size: 1.15rem;
      font-weight: 700;
      color: #ffffff;
      letter-spacing: -0.01em;
    }}
    .meta-sub {{
      font-size: 0.78rem;
      color: var(--text-muted);
    }}
    .filter-bar {{
      display: flex;
      gap: 6px;
      overflow-x: auto;
      padding-top: 4px;
      -webkit-overflow-scrolling: touch;
      scrollbar-width: none;
    }}
    .filter-bar::-webkit-scrollbar {{ display: none; }}
    .filter-btn {{
      background: #1e293b;
      border: 1px solid #334155;
      color: #cbd5e1;
      padding: 5px 12px;
      border-radius: 9999px;
      font-size: 0.78rem;
      font-weight: 500;
      cursor: pointer;
      white-space: nowrap;
      transition: all 0.15s ease;
    }}
    .filter-btn.active {{
      background: #2563eb;
      border-color: #3b82f6;
      color: #ffffff;
    }}
    main {{
      max-width: 820px;
      margin: 16px auto;
      padding: 0 12px;
      display: flex;
      flex-direction: column;
      gap: 20px;
    }}
    .candidate-card {{
      background: var(--card-bg);
      border: 1px solid var(--border);
      border-radius: 12px;
      overflow: hidden;
      box-shadow: 0 4px 12px rgba(0, 0, 0, 0.4);
      display: flex;
      flex-direction: column;
    }}
    .card-header {{
      background: #0f172a;
      padding: 10px 14px;
      display: flex;
      justify-content: space-between;
      align-items: center;
      border-bottom: 1px solid var(--border);
      flex-wrap: wrap;
      gap: 6px;
    }}
    .header-left {{
      display: flex;
      align-items: center;
      gap: 8px;
    }}
    .cand-id {{
      font-size: 1.05rem;
      font-weight: 800;
      color: #ffffff;
      letter-spacing: 0.02em;
    }}
    .badge {{
      font-size: 0.7rem;
      font-weight: 700;
      padding: 2px 7px;
      border-radius: 4px;
      text-transform: uppercase;
      letter-spacing: 0.03em;
    }}
    .badge-priority-high {{ background: #dc2626; color: #fee2e2; }}
    .badge-priority-med {{ background: #d97706; color: #fef3c7; }}
    .badge-detector-bygg {{ background: #1e40af; color: #dbeafe; }}
    .badge-detector-gjengroing {{ background: #065f46; color: #d1fae5; }}
    .badge-detector-jord_helning {{ background: #5b21b6; color: #ede9fe; }}
    .case-badge {{
      font-size: 0.74rem;
      color: #94a3b8;
      background: #1e293b;
      padding: 2px 8px;
      border-radius: 4px;
      border: 1px solid #334155;
    }}
    .meta-grid {{
      padding: 12px 14px;
      display: grid;
      grid-template-columns: repeat(3, 1fr);
      gap: 8px 12px;
      background: rgba(15, 23, 42, 0.4);
      border-bottom: 1px solid var(--border);
    }}
    .meta-item {{
      display: flex;
      flex-direction: column;
      gap: 2px;
    }}
    .meta-item.full-width {{
      grid-column: 1 / -1;
      margin-top: 4px;
      padding-top: 8px;
      border-top: 1px dashed #334155;
    }}
    .meta-label {{
      font-size: 0.68rem;
      text-transform: uppercase;
      letter-spacing: 0.04em;
      color: #64748b;
      font-weight: 600;
    }}
    .meta-value {{
      font-size: 0.86rem;
      color: #e2e8f0;
      font-weight: 500;
      line-height: 1.35;
    }}
    .meta-value small {{
      color: #94a3b8;
      font-weight: 400;
    }}
    .reason-text {{
      color: #cbd5e1;
      font-size: 0.83rem;
      line-height: 1.35;
    }}
    .card-image-wrapper {{
      position: relative;
      background: #000000;
      border-bottom: 1px solid var(--border);
    }}
    .card-img {{
      width: 100%;
      height: auto;
      display: block;
      transition: opacity 0.2s;
    }}
    .image-hint {{
      position: absolute;
      bottom: 4px;
      left: 6px;
      background: rgba(15, 23, 42, 0.75);
      color: #cbd5e1;
      font-size: 0.68rem;
      padding: 2px 6px;
      border-radius: 4px;
      pointer-events: none;
    }}
    .action-buttons {{
      padding: 10px 14px;
      display: flex;
      gap: 8px;
      background: #0f172a;
    }}
    .btn {{
      flex: 1;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      gap: 6px;
      padding: 8px 10px;
      border-radius: 6px;
      font-size: 0.8rem;
      font-weight: 600;
      text-decoration: none;
      border: none;
      cursor: pointer;
      transition: background 0.15s ease;
      white-space: nowrap;
    }}
    .btn-kilden {{
      background: #0284c7;
      color: #ffffff;
    }}
    .btn-kilden:hover {{ background: #0369a1; }}
    .btn-nib {{
      background: #059669;
      color: #ffffff;
    }}
    .btn-nib:hover {{ background: #047857; }}
    .btn-copy {{
      background: #334155;
      color: #f1f5f9;
      flex: 0 0 auto;
      padding: 8px 12px;
    }}
    .btn-copy:hover {{ background: #475569; }}
    @media (max-width: 600px) {{
      .meta-grid {{
        grid-template-columns: 1fr 1fr;
      }}
      .card-header {{
        flex-direction: column;
        align-items: flex-start;
      }}
      .case-badge {{
        margin-top: 4px;
      }}
      .action-buttons {{
        flex-wrap: wrap;
      }}
      .btn {{
        min-width: 120px;
      }}
    }}
  </style>
</head>
<body>

  <header>
    <div class="header-content">
      <div class="title-row">
        <div>
          <h1>AR5 Screening: Kandidatgjennomgang</h1>
          <div class="meta-sub">Ås sentrum / Moer (AOI 1) &bull; 12 utvalgte avvik</div>
        </div>
      </div>
      <div class="filter-bar">
        <button class="filter-btn active" onclick="filterCandidates('all', this)">Alle ({category_counts['all']})</button>
        <button class="filter-btn" onclick="filterCandidates('bygg', this)">Bygg ({category_counts['bygg']})</button>
        <button class="filter-btn" onclick="filterCandidates('gjengroing', this)">Gjengroing ({category_counts['gjengroing']})</button>
        <button class="filter-btn" onclick="filterCandidates('jord_helning', this)">Jord / Helning ({category_counts['jord_helning']})</button>
      </div>
    </div>
  </header>

  <main id="candidate-list">
    {all_cards_str}
  </main>

  <script>
    function filterCandidates(cat, btn) {{
      document.querySelectorAll('.filter-btn').forEach(b => b.classList.remove('active'));
      btn.classList.add('active');
      const cards = document.querySelectorAll('.candidate-card');
      cards.forEach(card => {{
        if (cat === 'all' || card.getAttribute('data-detector') === cat) {{
          card.style.display = 'flex';
        }} else {{
          card.style.display = 'none';
        }}
      }});
    }}

    function copyCoords(east, north, btn) {{
      const text = east + ', ' + north;
      navigator.clipboard.writeText(text).then(() => {{
        const originalText = btn.innerHTML;
        btn.innerHTML = 'Kopiert!';
        setTimeout(() => {{
          btn.innerHTML = originalText;
        }}, 1600);
      }});
    }}
  </script>
</body>
</html>
"""
    with open(out_html_path, "w", encoding="utf-8") as f:
        f.write(html_content)


def load_candidates_sqlite(gpkg_path, shortlist_ids):
    """
    Fallback loader for candidates using standard sqlite3 when geopandas is unavailable.
    """
    conn = sqlite3.connect(gpkg_path)
    cur = conn.cursor()
    placeholders = ",".join("?" for _ in shortlist_ids)
    query = f"""
    SELECT cand_id, detector, priority, area_m2, area_daa, gnr_bnr, east_25832, north_25832, summary_reason
    FROM candidates_all
    WHERE cand_id IN ({placeholders})
    """
    cur.execute(query, shortlist_ids)
    rows = cur.fetchall()
    conn.close()

    candidates = []
    sorter = {cid: idx for idx, cid in enumerate(shortlist_ids)}
    for r in rows:
        candidates.append({
            "cand_id": r[0],
            "detector": r[1],
            "priority": r[2],
            "area_m2": r[3],
            "area_daa": r[4],
            "gnr_bnr": r[5],
            "east_25832": r[6],
            "north_25832": r[7],
            "summary_reason": r[8],
            "sort_order": sorter.get(r[0], 999)
        })
    candidates.sort(key=lambda x: x["sort_order"])
    for c in candidates:
        c.pop("sort_order", None)
    return candidates


def main():
    parser = argparse.ArgumentParser(description="Render candidate cards and mobile HTML review report.")
    parser.add_argument("--aoi", type=str, default="aoi1", choices=["aoi1", "aoi2"], help="AOI identifier (default: aoi1)")
    parser.add_argument("--limit", type=int, default=None, help="Limit number of cards rendered")
    parser.add_argument("--cand-id", type=str, default=None, help="Render a specific candidate ID only")
    parser.add_argument("--html-only", action="store_true", help="Generate HTML report only without rendering PNG cards")
    args = parser.parse_args()

    project_root = Path(__file__).resolve().parents[1]
    if args.aoi == "aoi2":
        gpkg_path = project_root / "data" / "processed" / "candidates_aoi2.gpkg"
        chm_path = project_root / "data" / "processed" / "chm_aoi2.tif"
        slope_path = project_root / "data" / "processed" / "slope_pct_aoi2.tif"
        reports_dir = project_root / "reports" / "candidate_review_aoi2"
    else:
        gpkg_path = project_root / "data" / "processed" / "candidates_aas.gpkg"
        chm_path = project_root / "data" / "processed" / "chm_aas.tif"
        slope_path = project_root / "data" / "processed" / "slope_pct_aas.tif"
        reports_dir = project_root / "reports" / "candidate_review"
    cards_dir = reports_dir / "cards"
    cards_dir.mkdir(parents=True, exist_ok=True)
    html_path = reports_dir / "index.html"

    # Verify input datasets
    for p in (gpkg_path, chm_path, slope_path):
        if not p.exists():
            sys.exit(f"Error: required file not found: {p}")

    print("========================================================================")
    print(" NIBIO AR5 Screening: Candidate Card & HTML Report Generator")
    print(f" GPKG source   : {gpkg_path}")
    print(f" Output reports: {reports_dir}")
    print("========================================================================")

    # Check execution environment
    if not HAS_GEOSPATIAL_STACK or args.html_only:
        print("Note: Geopandas/Rasterio/Matplotlib stack not detected or --html-only requested.")
        print("Loading candidate records via SQLite fallback to generate HTML report...")
        target_ids = [args.cand_id] if args.cand_id else SHORTLIST_IDS
        candidates_list = load_candidates_sqlite(gpkg_path, target_ids)
        if args.limit:
            candidates_list = candidates_list[:args.limit]

        generate_html_report(candidates_list, cards_dir_rel="cards", out_html_path=html_path)
        print(f"HTML review report generated successfully at:\n  {html_path}")
        print("\nTo render full 3-panel PNG cards, execute inside the Jupyter container:")
        print("  docker exec -it $(docker ps --format '{{.Names}}' | grep jupyter | grep -v db) bash -c \"cd /opt/dev/ar5-aas && python3 scripts/03_render_candidate_cards.py\"")
        print("========================================================================")
        return

    # 1. Load candidates from GPKG using GeoPandas
    print("Loading candidate features from candidates_aas.gpkg...")
    gdf = gpd.read_file(gpkg_path, layer="candidates_all")

    if args.cand_id:
        target_gdf = gdf[gdf["cand_id"] == args.cand_id].copy()
        if target_gdf.empty:
            sys.exit(f"Error: candidate ID '{args.cand_id}' not found in {gpkg_path}")
    elif args.aoi == "aoi2":
        priority_order = {"high": 1, "medium": 2, "low": 3}
        target_gdf = gdf.copy()
        target_gdf["p_order"] = target_gdf["priority"].map(priority_order).fillna(4)
        target_gdf = target_gdf.sort_values(by=["p_order", "area_daa"], ascending=[True, False]).drop(columns=["p_order"])
    else:
        target_gdf = gdf[gdf["cand_id"].isin(SHORTLIST_IDS)].copy()
        sorter = {cid: idx for idx, cid in enumerate(SHORTLIST_IDS)}
        target_gdf["sort_order"] = target_gdf["cand_id"].map(sorter)
        target_gdf = target_gdf.sort_values("sort_order").drop(columns=["sort_order"])

    if args.limit:
        target_gdf = target_gdf.head(args.limit)

    total_candidates = len(target_gdf)
    print(f"Selected {total_candidates} candidates for card rendering:")
    for _, row in target_gdf.iterrows():
        print(f"  - {row['cand_id']:<10} | {row['detector']:<13} | {row['priority']:<6} | {row['area_daa']:>6.2f} daa | {row['gnr_bnr']}")

    # 2. Open raster sources and render cards
    print("\nOpening raster sources (CHM and Slope)...")
    with rasterio.open(chm_path) as chm_src, rasterio.open(slope_path) as slope_src:
        for idx, (_, cand) in enumerate(target_gdf.iterrows(), start=1):
            cand_id = cand["cand_id"]
            out_png = cards_dir / f"{cand_id}.png"
            print(f"[{idx}/{total_candidates}] Rendering card for {cand_id} -> {out_png.name}...")
            start_t = time.time()
            render_candidate_card(cand, chm_src, slope_src, out_png)
            elapsed = time.time() - start_t
            print(f"      Done in {elapsed:.2f}s ({out_png.stat().st_size / 1024:.1f} KB)")

    # 3. Generate HTML report
    print("\nGenerating mobile-friendly HTML review report...")
    candidates_list = [row.to_dict() for _, row in target_gdf.iterrows()]
    generate_html_report(candidates_list, cards_dir_rel="cards", out_html_path=html_path)
    print(f"Report written to: {html_path} ({html_path.stat().st_size / 1024:.1f} KB)")

    print("\n========================================================================")
    print(" Successfully generated review artifacts!")
    print(f" Cards directory : {cards_dir}")
    print(f" HTML Report     : {html_path}")
    print("========================================================================")


if __name__ == "__main__":
    main()
