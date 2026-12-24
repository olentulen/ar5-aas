# AR5 Screening Verification Log: AOI 1 (Ås sentrum / Moer)

**Document Version:** 1.0  
**Date of Verification:** 2026-12-23  
**Target Area:** AOI 1 — Ås sentrum / Moer / NMBU East (2.1 km² / 2100 daa, EPSG:25832)  
**Evaluator:** AR5 Quality Assurance & Screening Pipeline (`ar5-aas`)  
**Specification Reference:** FKB-AR5 5.1, NIBIO Handbok i AR5-kartlegging, NIBIO BOK 5(5)2019  

---

## 1. Executive Summary

Headless screening of AOI 1 generated 75 candidate anomalies across three detectors (`cand_bygg`, `cand_gjengroing`, and `cand_jord_helning`). A representative shortlist of 12 candidates was compiled and verified via 3-panel inspection cards, NIBIO AR5 WMS services (`Arealtype` and `ar5forvaltning2`), high-resolution aerial imagery on *Norge i bilder*, and pedological data from NIBIO *Jordsmonn*.

### Verification Outcomes:
- **Selected Candidates for Article / Dossier:** 2 candidates
  - `GJEN_001` (43/3): Borderline *åkerholme* / *minsteareal* (solitary landmark oak *Eika* at NMBU).
  - `JORD_012` (54/3): Steep agricultural slope (20–33%, `helling=23`) vs continuous mechanization / tillage marks (`21 Fulldyrka jord` vs `22 Overflatedyrka jord`).
- **Confirmed Baseline AR5 `21` (No change required):** 5 candidates (`JORD_033`, `JORD_011`, `JORD_004`, `JORD_005`, `JORD_027`).
- **False Positives (Detector v1 Limitations):** 5 candidates
  - 4 `cand_bygg` (`BYGG_006`, `BYGG_008`, `BYGG_032`, `BYGG_033`): Geometric boundary spillover of 15 m circular buffer across property fence onto active arable land.
  - 1 `cand_gjengroing` (`GJEN_002`): Micro-patch on `23 Innmarksbeite` with temporary timber stacks (*tømmerlunner*).

---

## 2. Shortlist Verification Table

| Candidate ID | Detector | Priority | Gnr/Bnr | Area (daa) | Area (m²) | Coordinates (UTM 32N) | Verification Status | FKB-AR5 Diagnostic Summary |
| :--- | :--- | :--- | :--- | :---: | :---: | :---: | :--- | :--- |
| **`BYGG_006`** | `bygg` | High | 34/90 | 0.240 | 239.9 | (600001.6, 6614758.9) | **False Positive** | House centroid inside `11 Bebygd`. 15 m buffer spilled across boundary fence into active `21 Fulldyrka`. Temporary round bales (*rundballer*) along edge. |
| **`BYGG_008`** | `bygg` | High | 34/90 | 0.237 | 237.1 | (600000.8, 6614766.0) | **False Positive** | Identical cluster with `BYGG_006`. Structure fully within residential perimeter; arable parcel remains unobstructed. |
| **`BYGG_032`** | `bygg` | High | 54/369 | 0.058 | 57.9 | (601189.8, 6614361.4) | **False Positive** | Terraced housing (*rekkehus*) inside `11 Bebygd`. Buffer captures narrow field margin embankment (*åkerreinkant / skråning*) along `21`. |
| **`BYGG_033`** | `bygg` | High | 34/94 | 0.038 | 38.2 | (599997.5, 6614725.6) | **False Positive** | Residential dwelling in `11 Bebygd`. Buffer grazes adjacent active arable field boundary near bale storage. |
| **`GJEN_001`** | `gjengroing` | Medium | 43/3 | 0.099 | 98.5 | (599807.0, 6615330.5) | **Selected Case** | Landmark solitary oak (*Eika* near NMBU idrettshall). Crown CHM = 0.10 daa (< 0.2 daa), unplowed field oval ≈ 0.25–0.35 daa. On boundary of official *åkerholme* threshold. |
| **`GJEN_002`** | `gjengroing` | Medium | 34/4,8 | 0.027 | 27.2 | (599808.8, 6614348.0) | **False Positive** | In pasture `23 Innmarksbeite`. Isolated conifer and temporary log stacks (*tømmerlunner*) by ditch. Sub-MMU (0.03 daa); does not qualify for `30`/`50`. |
| **`JORD_012`** | `jord_helning` | High | 54/3 | 7.546 | 7546.3 | (601170.2, 6614573.3) | **Selected Case** | Steep slope (Moer sykehjem, `helling=23`, DTM 20–30%+). Dense tractor tillage tracks visible on orthophotos; requires multi-year agronomic review (`21` vs `22`). |
| **`JORD_033`** | `jord_helning` | High | 44/1 | 2.094 | 2093.5 | (600219.4, 6614517.9) | **Confirmed `21`** | Textbook morphological imprint of land levelling (*bakkeplanering*, `forstyrrelser=1`) on marine clay. Fully functional arable land; no boundary edit. |
| **`JORD_011`** | `jord_helning` | High | 34/6 | 7.666 | 7666.3 | (600043.0, 6614696.2) | **Confirmed `21`** | Active continuous arable field with historical ravine grading; stable field perimeter; no signs of degradation or wetland conversion. |
| **`JORD_004`** | `jord_helning` | High | 42/1 | 10.860 | 10860.1 | (600337.3, 6615297.0) | **Confirmed `21`** | Humus-rich mineral soil (`organiskmateriale=4`, WRB: Gleysol `GL`). Actively plowed; no peat formation or swamp indicators (`60 Myr`). |
| **`JORD_005`** | `jord_helning` | High | 54/3 | 10.831 | 10831.1 | (601172.4, 6614874.8) | **Confirmed `21`** | Depressional Stagnosol (`ST`, `organiskmateriale=4`). Intact agricultural drainage; actively cultivated cereal crops; AR5 classification valid. |
| **`JORD_027`** | `jord_helning` | High | 43/2 | 3.378 | 3378.3 | (600175.7, 6614808.1) | **Confirmed `21`** | Semi-hydromorphic Gleysol (`organiskmateriale=4`). Standard sub-surface drainage network in active operation; AR5 `21` confirmed. |

---

## 3. In-Depth Case Analysis

### 3.1 Case Study: Borderline *Åkerholme* / *Minsteareal* (`GJEN_001`)
- **Location:** Gnr/Bnr 43/3, directly northeast of NMBU Idrettshallen / Eika Fettsenter.
- **Physical Characteristics:** A majestic solitary oak tree (*Quercus robur*) standing isolated in the center of an actively cultivated agricultural field (`21 Fulldyrka jord`).
- **Canopy vs Field Footprint:**
  - The CHM canopy height model registers maximum crown height of $18.5\text{ m}$ and a canopy footprint of $98.5\text{ m}^2$ ($0.099\text{ daa}$).
  - In FKB-AR5 5.1 and NIBIO mapping manual BOK 5(5)2019, the absolute minimum mapping unit (*minsteareal*) for an *åkerholme* (mapped as `50 Grupper av trær og busker` or `30 Skog`) surrounded by arable land is **$0.2\text{ daa}$ ($200\text{ m}^2$)**.
  - Orthophoto analysis reveals that farm machinery maneuvers around the crown root protection zone, leaving an unplowed grass/stone oval measuring approximately **$0.25\text{--}0.35\text{ daa}$ ($250\text{--}350\text{ m}^2$)**.
- **Cartographic Verdict:**
  - If measured strictly by LiDAR canopy projection ($0.10\text{ daa}$), the feature falls below the $0.2\text{ daa}$ MMU threshold and must remain unmapped (merged into `21`).
  - If delineated by the uncultivated ground surface footprint ($> 0.2\text{ daa}$), it qualifies for extraction as an *åkerholme*.
  - This candidate is an ideal case study for demonstrating professional cartographic discretion and the boundary criteria of NIBIO circulars.

### 3.2 Case Study: Mechanization Limit on Steep Slopes (`JORD_012`)
- **Location:** Gnr/Bnr 54/3, west-facing hillside immediately below Moer sykehjem.
- **Physical Characteristics:** A $7.55\text{ daa}$ parcel classified as `21 Fulldyrka jord` with pedological attribute `helling=23` ($20\text{--}33\%$ slope). DTM slope calculations confirm terrain gradient exceeding $20\%$ across $> 60\%$ of the polygon.
- **FKB-AR5 Domain Rule:**
  - `21 Fulldyrka jord`: Agricultural land that is plowed or can be mechanically plowed and renewed through ordinary mechanized tillage.
  - `22 Overflatedyrka jord`: Land that is cleared and leveled on the surface for mechanical mowing, but cannot be conventionally plowed due to excessive slope, shallow bedrock, or high water table.
  - A terrain slope of $20\%$ ($1:5$) is considered the standard engineering limit for regular tractor plowing without severe erosion risk.
- **Orthophoto Evidence:**
  - High-resolution spring orthophotos display distinct, parallel tractor tracks traversing the slope.
  - While agricultural machinery clearly operates on the hillside, multi-temporal analysis is required to determine whether the management regime represents cereal tillage (*åker*) or perennial forage harvesting (*eng til slått*).
  - Selected as the primary showcase for combining DTM1 slope analytics with agronomic ground realities.

### 3.3 Confirmed Baseline: Geomorphology of *Bakkeplanering* (`JORD_033` & `JORD_011`)
- **Pedological Attribute:** `forstyrrelser=1` (*Bakkeplanert*).
- **Physical Setting:** 1970s–1980s agricultural land improvement projects extensively re-graded ravine networks (*raviner*) and undulating marine clay topography in southeastern Norway to create large, contiguous tractor runs.
- **Visual Evidence:**
  - Exposed subsoil (*undergrunnsjord*) with reduced organic matter creates sharp tonal variegation (pale clay patches juxtaposed against darker topsoil).
  - Orthophotos confirm active, unbroken cultivation across the entire $2.09\text{ daa}$ and $7.67\text{ daa}$ expanses.
  - The detector correctly identified these areas based on pedological records, confirming that *bakkeplanering* does not inherently warrant an AR5 boundary revision unless drainage failure has occurred.

---

## 4. Root Cause Analysis: False Positives in Iteration 1

The initial screening rules in `01_detectors.sql` yielded two primary categories of False Positives:

### 1. Radial Buffer Overflow in `cand_bygg`
- **Mechanism:** In detector v1, building points from Matrikkelen were given an isotropic $15\text{ m}$ circular buffer. When a newly constructed residential house or outbuilding (`IG`, `FA`) was built strictly within existing urban land (`11 Bebygd`), its $15\text{ m}$ buffer extended across the cadastral parcel boundary and intersected the adjacent agricultural polygon.
- **Visual Verification:** In `BYGG_006`, `BYGG_008`, `BYGG_032`, and `BYGG_033`, the buildings stand entirely inside the residential curtilage. The agricultural soil inside the buffer is undisturbed arable land; in fact, silage round bales (*rundballer*) were stored directly on the field edge.
- **Engineering Fix (Detector v2):**
  - Require the building centroid point itself to lie inside the agricultural soil polygon (`ST_Intersects(b.geom_point, j.geom)`), **OR**
  - If the centroid lies outside, require that the buffer intersection area on agricultural soil contains an active vertical physical structure confirmed by CHM canopy clusters ($\text{CHM} \ge 2.5\text{ m}$, area $\ge 20\text{ m}^2$). This eliminates empty grass or field slivers across property fences.

### 2. Micro-Vegetation and Log Stacks in `cand_gjengroing`
- **Mechanism:** In `GJEN_002`, an isolated pine tree and adjacent temporary forestry log stacks (*tømmerlunner*) by a stream ditch on `23 Innmarksbeite` generated a $27.2\text{ m}^2$ ($0.027\text{ daa}$) cluster.
- **Visual Verification:** The feature is an order of magnitude smaller than the AR5 minimum mapping units ($200\text{ m}^2$ for `50`, $2000\text{ m}^2$ for `30`).
- **Engineering Fix (Detector v2):**
  - Calibrate detector priority strictly to FKB-AR5 mapping thresholds:
    - `high`: Area $\ge 2.0\text{ daa}$ ($2000\text{ m}^2$, threshold for `30 Skog`).
    - `medium`: Area $0.2\text{--}2.0\text{ daa}$ ($200\text{--}2000\text{ m}^2$, threshold for *åkerholme* / `50 Grupper av trær`).
    - `low`: Area $< 0.2\text{ daa}$ (sub-MMU noise).
  - Relax the negative buffer from $-8\text{ m}$ to $-5\text{ m}$ to capture genuine woodland encroachment advancing inward from forest margins, while retaining the $15\text{ m}$ building exclusion.
