<?php
// web/dashboard.php — the dashboard shell for one sample.
// Only the file layout (inspect.json) is embedded in the page; curves, SAR and models are fetched by assets/app.js from api.php as needed.

declare(strict_types=1);

require __DIR__ . '/../php/bridge.php';

$id = (string) ($_GET['id'] ?? '');
$dir = sample_dir($id);
$meta = $dir ? read_json($dir . '/meta.json') : null;
// Large files uploaded before the record table was split per disc (before 2026-12-04) have an inspect.json of tens of MB,
// which exceeds memory_limit when decoded. Such samples are not opened; the user is asked to upload again.
$legacy_big = $dir && !is_dir($dir . '/records') && is_file($dir . '/inspect.json') && filesize($dir . '/inspect.json') > 8 * 1048576;
$inspect = $dir && !$legacy_big ? read_json($dir . '/inspect.json') : null;
$error = null;

if ($legacy_big) {
    $error = 'Large file saved in the old format; not opened. Upload the same file again to open it.';
} elseif ($meta === null || $inspect === null) {
    http_response_code(404);
    $error = 'Sample not found.';
} elseif (!$inspect['ok']) {
    $error = 'Could not read the file: ' . $inspect['error'];
}
?>
<!doctype html>
<html lang="ko">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="only light">
<title><?= $meta ? h($meta['original_name']) . ' · ' : '' ?>Luminous</title>
<link rel="stylesheet" href="assets/app.css">
</head>
<body>
<?php if ($error): ?>
  <div class="page">
    <p class="axis">Dashboard</p>
    <div class="card error"><?= h($error) ?></div>
    <a class="bracket" href="./">Back to upload</a>
  </div>
<?php else: ?>
<div class="layout">
  <nav>
    <div class="id"><div class="brand">Luminous</div>
    <div class="file" title="<?= h($meta['original_name']) ?>"><?= h($meta['original_name']) ?></div></div>
    <!-- Top tabs: one selection box (pill) slides sideways between tabs. Shortcuts open on hover or keyboard focus. -->
    <ul class="tree" id="tree">
      <li class="pill" id="pill" aria-hidden="true"></li>
      <li data-v="upload"><a class="tab" href="#upload"><span class="dot"></span>Upload</a></li>
      <li data-v="calc"><a class="tab" href="#calc"><span class="dot"></span>De calculation &amp; distribution</a>
        <div class="sub"><ul><li><a href="#sigcurve">Signal curve</a></li><li><a href="#dresult">SAR analysis</a></li></ul></div></li>
      <li data-v="model"><a class="tab" href="#model"><span class="dot"></span>Age model</a></li>
    </ul>
    <!-- Analysis settings card: always pinned under the top tab bar. Card and button are one body (.drawer), so pressing the button brings the card down with it. Every tab uses this one form. -->
    <div class="dock" id="dock">
      <div class="drawer">
      <div class="sheet" id="dockSheet">
        <form id="runForm">
          <div class="row">
            <label>Measurement mode <b id="modeVal"></b></label>
            <!-- Integral = start channel : end channel. The ':' is fixed; only the two numbers are typed. -->
            <label>Signal integral <span class="range"><input type="number" id="sig1" min="1" placeholder="6" required><i>:</i><input type="number" id="sig2" min="1" placeholder="10" required></span></label>
            <label>Background integral <span class="range"><input type="number" id="bg1" min="1" placeholder="81" required><i>:</i><input type="number" id="bg2" min="1" placeholder="100" required></span></label>
          </div>
          <!-- Analyst SAR screen's right-hand panel (Parameters · Error Calculations · Acceptance Criteria) and Curve Fitting menu.
               Values go as is to R (run.R options), which recalculates De and the Accept/Reject verdicts. Defaults = Luminescence defaults. -->
          <div class="sarset" id="sarset">
            <fieldset>
              <legend>Curve fitting</legend>
              <label>Fit <select id="optFit">
                <option value="LIN">Linear · y = a + bx</option>
                <option value="QDR">Quadratic · y = a + bx + cx²</option>
                <option value="EXP" selected>Exponential · y = a(1 − e^(−(x+c)/b))</option>
                <option value="EXP+LIN">Exponential + linear</option>
                <option value="EXP+EXP">Sum of two exponentials</option>
              </select></label>
              <label>Weighting <select id="optWeight">
                <option value="luminescence" selected>Luminescence (1/σ normalised)</option>
                <option value="analyst">Analyst (1/σ², chi-square minimisation)</option>
              </select></label>
              <label class="chk"><input type="checkbox" id="optOrigin">Force growth curve through origin</label>
              <label class="chk"><input type="checkbox" id="optRepeated" checked>Use recycled points for fitting</label>
              <label class="chk"><input type="checkbox" id="optPrevBg">Use prev. BG for test dose</label>
            </fieldset>
            <fieldset>
              <legend>Error calculation</legend>
              <label>Measurement error <span class="unit"><input type="number" id="optMeasErr" min="0" max="50" step="0.1" value="0">%</span></label>
              <label class="chk"><input type="radio" name="optDeErr" value="mc" checked>Monte Carlo <span class="unit"><input type="number" id="optNmc" min="10" max="10000" step="10" value="100">runs</span></label>
              <label class="chk"><input type="radio" name="optDeErr" value="interpolate">Project Ln/Tn ± error onto the curve (Analyst default)</label>
              <label class="chk indent"><input type="checkbox" id="optFitErr" checked>Incorporate error on curve fitting</label>
            </fieldset>
            <fieldset>
              <legend>Acceptance criteria</legend>
              <label class="chk"><input type="checkbox" id="optUseErr">Use errors when applying criteria</label>
              <label class="chk crit"><input type="checkbox" id="onRecycling" checked>Recycling ratio limit <span class="unit"><input type="number" id="optRecycling" min="0" step="0.5" value="10">%</span></label>
              <label class="chk crit"><input type="checkbox" id="onTestdose" checked>Max test dose error <span class="unit"><input type="number" id="optTestdose" min="0" step="0.5" value="10">%</span></label>
              <label class="chk crit"><input type="checkbox" id="onPalaeo" checked>Max palaeodose error <span class="unit"><input type="number" id="optPalaeo" min="0" step="0.5" value="10">%</span></label>
              <label class="chk crit"><input type="checkbox" id="onRecup" checked>Max recup. <select id="optRecupRef"><option value="natural">% of N</option><option value="largest">% of largest R</option></select>
                <span class="unit"><input type="number" id="optRecup" min="0" step="0.5" value="10">%</span></label>
              <label class="chk"><input type="checkbox" id="optTn3">Tn signal more than 3 sigma above BG</label>
              <label class="chk"><input type="checkbox" id="optExceed" checked>Reject if De exceeds the largest regeneration dose</label>
            </fieldset>
          </div>
          <div class="notes">
            <p class="note">Change settings and press Calculate De to recalculate every unit and redo Accept/Reject.</p>
            <p class="note">Weighting: Analyst fits with 1/σ² (reproduces De 2361.44 s on the screenshot grain). Luminescence's default normalises 1/σ, so De may differ.</p>
            <p class="note">Measurement error is added to the L and T measurements separately (Duller 2007), as in Analyst.</p>
            <p class="note">With Monte Carlo off, De error = half the range from projecting Ln/Tn ± error onto the fitted curve. Incorporate error adds the average deviation (Duller 2007 eq. 7).</p>
            <p class="note" id="runHint"></p>
          </div>
        </form>
      </div>
      <button type="button" class="handle" id="dockBtn" aria-expanded="false" aria-controls="dockSheet">Analysis settings<span class="note" id="dockNote"></span><svg viewBox="0 0 12 12" aria-hidden="true"><path d="M2 4l4 4 4-4"/></svg></button>
    </div></div>
  </nav>

  <main class="panel">
    <div class="context" id="context"></div>

    <section class="view" id="upload">
      <p class="axis">Upload</p>
      <!-- This page shows a file already uploaded, so the drop zone stays hidden until 'Upload another file' is pressed. -->
      <div class="headrow"><h2>Upload a measurement file</h2><button class="btn" type="button" id="reupBtn">Upload another file</button></div>
      <!-- index.php handles the upload (save → inspect → redirect to the new dashboard). -->
      <form method="post" action="./" enctype="multipart/form-data" id="upForm" hidden>
        <label class="drop" id="drop">
          <input type="file" name="bin" accept=".bin,.BIN,.binx,.BINX,.rda,.rdata,.RData" hidden>
          <b>Drop a BIN / BINX / RDA file here</b><span class="note">or click to choose · after upload the file layout is read and the new dashboard opens (a few seconds)</span>
        </label>
      </form>

      <h3 id="file">Uploaded file info</h3>
      <div class="card facts" id="facts"></div>
      <h3>Records</h3>
      <!-- A single-grain file has tens of thousands of records, so they are loaded and shown one disc at a time (api.php records). -->
      <div class="row">
        <label>Disc <select id="recPos"></select></label>
        <span class="note" id="recNote"></span>
      </div>
      <div class="tablewrap"><table id="discs"></table></div>
      <div class="card cols">
        <div class="headrow"><span class="note">Columns to show · check to add to the table</span><button class="btn" type="button" id="colsNone">Deselect all</button></div>
        <div id="cols"></div>
      </div>

      <h3 id="uplist">Recent uploads (latest 10 files)</h3>
      <?php sample_table(list_samples(), $id); ?>
    </section>

    <!-- Before De calculation only the curves show; after it the distribution results (distBody) appear below. -->
    <section class="view" id="calc">
      <p class="axis">De calculation &amp; distribution</p>
      <h2>Signal curves</h2>
      <div class="row" id="sigcurve">
        <label>Disc <select id="selPos"></select></label>
        <label id="grainLabel">Grain <select id="selGrain"></select></label>
        <label>Record <select id="selRec"></select></label>
      </div>
      <div class="howto"></div>
      <div class="plotbox"><div id="curvePlot" class="plot tall"></div></div>
      <p class="note" id="curveInfo"></p>

      <!-- The settings form (runForm) lives in the pinned card at the top; only the run buttons are here. -->
      <div class="row" id="runRow">
        <button type="submit" form="runForm" class="btn primary" id="runBtn">Calculate De</button>
        <button type="button" class="btn" id="optReset">Reset to defaults</button>
        <progress id="runProg" max="1" value="0" hidden></progress>
        <span class="note" id="runStatus"></span>
      </div>
      <p class="note">Set the integrals and SAR settings in 'Analysis settings' at the top. Results appear below.</p>

      <div id="distBody" hidden>
        <h2 id="dresult">De distribution</h2>
        <p class="note no" id="staleNote" hidden></p>
        <div class="selbar">
          <button class="btn" id="prevBtn" title="Previous (←)">Previous</button>
          <span class="big" id="selTitle"></span>
          <span id="selDetail"></span>
          <button class="btn" id="nextBtn" title="Next (→)">Next</button>
          <button class="btn" id="accBtn" title="Accept (A) · moves to the next unit">Accept</button>
          <button class="btn" id="rejBtn" title="Reject (R) · moves to the next unit">Reject</button>
          <span class="note">Click the table or map, or use the ← → keys · A / R keys to Accept / Reject (moves to the next)</span>
        </div>
        <div class="howto"></div>
        <div class="dash" id="dplots">
          <div class="plotbox"><div id="dCurve" class="plot"></div></div>
          <div class="plotbox"><div id="dDR" class="plot"></div></div>
          <div class="plotbox"><div id="dHist" class="plot"></div></div>
          <div class="plotbox"><div id="dWHist" class="plot"></div></div>
          <div class="plotbox"><div id="dRadial" class="plot"></div></div>
        </div>
        <div class="sardetail" id="dsar">
          <div>
            <h3>Lx/Tx table <span class="note" id="lxtxNote"></span></h3>
            <div class="tablewrap"><table id="lxtx"></table></div>
          </div>
          <div>
            <h3>Curve fit result</h3>
            <div class="card" id="fitBox"><p class="note">Shown when a unit is selected.</p></div>
          </div>
        </div>
        <p class="note">Histogram · Weighted histogram: dashed = selected unit. Radial plot: only accepted De shown; the arc scale is De (s). Read a De by extending the line from the origin (left 0) through the point to the arc on the right. Inside the grey band (±2) a point equals the central value within its own error.</p>
        <div class="lower">
          <div id="dmap">
            <div class="row"><b id="mapTitle"></b> <select id="mapDisc"></select></div>
            <div class="map" id="map"></div>
            <div class="legend"><span><i style="background:var(--pass)"></i>Accept</span><span><i style="background:var(--fail)"></i>Reject</span>
              <span><i style="box-shadow:inset 0 0 0 0.5px var(--slate-smoke)"></i>Not in file</span></div>
            <p class="note" id="mapNote"></p>
          </div>
          <div>
            <div class="row" id="dtable"><b>Results per analysis unit</b>
              <label class="switch"><input type="checkbox" id="onlyPass"><span class="track"><span class="knob"></span></span>Accepted only</label>
              <span class="note" id="tableCount"></span></div>
            <div class="tablewrap"><table id="units"></table></div>
            <p class="note" id="failedNote"></p>
            <h3 id="dqc">QC of the selected unit</h3>
            <div class="tablewrap"><table id="qc"></table></div>
            <p class="note" id="optNote"></p>
          </div>
        </div>
      </div>
    </section>

    <section class="view" id="model">
      <p class="axis">Age model</p>
      <h2>Statistical model recommendation</h2>
      <div class="card" id="modelBox"><p class="note">Waiting for De calculation.</p></div>
    </section>
  </main>
</div>
<div class="chip" id="chip"></div>

<script id="boot" type="application/json"><?= json_encode(
    ['id' => $id, 'file' => $meta['original_name'], 'inspect' => $inspect['result'], 'meta' => $inspect['meta']],
    JSON_UNESCAPED_UNICODE | JSON_HEX_TAG | JSON_HEX_AMP
) ?></script>
<script src="assets/vendor/plotly-basic-2.35.2.min.js"></script>
<script src="assets/drop.js"></script>
<script src="assets/app.js"></script>
<?php endif; ?>
</body>
</html>
