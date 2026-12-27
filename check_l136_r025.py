# Check an ERA5r025 ELM run that reads ERA5 model level 136 (~30 m) forcing
# Forcing is on the 0.25 degree grid and the land on the 0.5 degree grid: the coupler maps
# the forcing to each land cell as an area weighted mean of the surrounding 0.25 degree
# points (weights 1/4, 1/2, 1/4 in longitude and in latitude; cell area changes with latitude
# are ignored, so agreement is close to, not exactly, float precision)
# Output at time t holds the forcing for t - 30 min, so inputs are interpolated to t - 30 min
# For each month: median and 99th percentile relative difference of TBOT, PBOT, WIND, QBOT
# against the mapped L136 input, and the share of land times where QBOT is more than 1%
# below the mapped q (saturation capping), overall and by latitude band
# Usage: python check_l136_r025.py RUNDIR D OUTPREFIX
#   writes OUTPREFIX_check.csv
import sys, glob, os, warnings, numpy as np, xarray as xr
warnings.filterwarnings('ignore')
run, D, pre = sys.argv[1], sys.argv[2], sys.argv[3]
def opn(f):
    try:
        return xr.open_dataset(f, decode_times=xr.coders.CFDatetimeCoder(use_cftime=True))
    except AttributeError:
        return xr.open_dataset(f, use_cftime=True)
h1 = xr.concat([opn(f) for f in sorted(glob.glob(f'{run}/*.elm.h1.*.nc')) if os.path.getsize(f) > 1e6],
               dim='time', data_vars='minimal', coords='minimal', compat='override')
hlat, hlon = h1.lat.values, h1.lon.values
fields = [('t', 'tbot_30m', 'TBOT'), ('p', 'pbot_30m', 'PBOT'), ('w', 'wind_30m', 'WIND'), ('q', 'qbot_30m', 'QBOT')]
bands = [(-90, -60), (-60, -30), (-30, 0), (0, 30), (30, 60), (60, 90)]
LAT2 = np.repeat(hlat[:, None], hlon.size, axis=1)

def smooth(a):
    b = 0.25 * np.roll(a, 1, -1) + 0.5 * a + 0.25 * np.roll(a, -1, -1)
    c = b.copy(); c[1:-1, :] = 0.25 * b[:-2, :] + 0.5 * b[1:-1, :] + 0.25 * b[2:, :]
    return c

idx = None
def land_index(lat, lon):
    # indices of the land cell centers in the forcing grid (centers coincide with forcing points)
    dlat, dlon = lat[1] - lat[0], lon[1] - lon[0]
    il = np.rint((hlat - lat[0]) / dlat).astype(int)
    jl = np.rint(((hlon - lon[0]) % 360) / dlon).astype(int) % lon.size
    dl = (lon[jl] - hlon + 180) % 360 - 180
    assert np.allclose(lat[il], hlat, atol=1e-3) and np.all(np.abs(dl) < 1e-3), 'grids do not line up'
    return np.ix_(il, jl)

months = sorted({(t.year, t.month) for t in h1.time.values})
rows = []
for (yr, mo) in months:
    its = [i for i, t in enumerate(h1.time.values) if t.year == yr and t.month == mo]
    row = {'month': f'{yr}-{mo:02d}'}
    for v, d, ev in fields:
        f = f'{D}/{d}/elmforc.ERA5.L136.0.25d.{v}.{yr}-{mo:02d}.nc'
        if not os.path.exists(f):
            continue
        da = xr.open_dataset(f, decode_times=False)[v].sortby('lat')
        lat, lon = da.lat.values, da.lon.values
        if idx is None:
            idx = land_index(lat, lon)
        x = da.values
        rel = []; ncap = None; nland = None; n = 0
        for it in its:
            t = h1.time.values[it]
            hrs = (t.day - 1) * 24 + t.hour + t.minute / 60 - 0.5
            k = int(np.floor(hrs / 6)); w = (hrs - 6 * k) / 6
            if k < 0 or k + 1 >= x.shape[0]:
                continue                      # needs a record from the neighbouring month
            xi = ((1 - w) * smooth(x[k]) + w * smooth(x[k + 1]))[idx]
            E = h1[ev].isel(time=it).values
            m = np.isfinite(E) & (E < 1e30) & ((xi > 0.5) if v == 'w' else True)
            rel.append(np.abs(E[m] - xi[m]) / np.abs(xi[m]))
            if v == 'q':
                land = np.isfinite(E) & (E < 1e30)
                cap = land & (E < 0.99 * xi)
                ncap = cap.astype(int) if ncap is None else ncap + cap
                nland = land.astype(int) if nland is None else nland + land
            if v == 'w':
                row['wind_noise'] = row.get('wind_noise', 0) + int(np.sum(E[m] < 0.99 * xi[m])); row['wind_n'] = row.get('wind_n', 0) + int(m.sum())
            n += 1
        r = np.concatenate(rel)
        row['times'] = n
        row[f'{ev}_median'] = np.median(r); row[f'{ev}_p99'] = np.percentile(r, 99)
        if v == 'q':
            row['cap_all'] = ncap.sum() / max(nland.sum(), 1)
            for lo, hi in bands:
                b = (LAT2 >= lo) & (LAT2 < hi)
                row[f'cap_{lo}_{hi}'] = ncap[b].sum() / max(nland[b].sum(), 1)
        del x
    if 'cap_all' not in row:
        print(f"{row['month']}: no L136 q input, skipped"); continue
    row['wind_noise'] = row.get('wind_noise', 0) / max(row.get('wind_n', 1), 1)
    rows.append(row)
    print(f"{row['month']}: {row['times']} times   median rel diff  TBOT {row['TBOT_median']:.1e}  PBOT {row['PBOT_median']:.1e}  "
          f"WIND {row['WIND_median']:.1e}  QBOT {row['QBOT_median']:.1e}", flush=True)
    print(f"         capped (QBOT > 1% below mapped q): all land {row['cap_all']:.3f}   " +
          "  ".join(f"{lo}..{hi} {row[f'cap_{lo}_{hi}']:.3f}" for lo, hi in bands) +
          f"   (check noise from WIND {row['wind_noise']:.3f})", flush=True)
cols = ['month', 'times'] + [f'{ev}_{s}' for _, _, ev in fields for s in ('median', 'p99')] + ['cap_all'] + [f'cap_{lo}_{hi}' for lo, hi in bands] + ['wind_noise']
with open(f'{pre}_check.csv', 'w') as fh:
    fh.write(','.join(cols) + '\n')
    for r in rows:
        fh.write(','.join(str(r[c]) if c in ('month', 'times') else f'{r[c]:.4g}' for c in cols) + '\n')
print('saved', f'{pre}_check.csv')
