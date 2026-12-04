<?php
// web/api.php — takes the dashboard's (assets/app.js) fetch, runs R (run.R), and returns the result JSON as is.
//
// Request:  POST {"id": "<sample id>", "action": "<action>", "args": {...}}
// Response: run.R's output as is {"ok", "action", "result" | "error", "meta"}
//
// The server adds the measurement file path. Of the args the browser sends, only the keys allowed for each action reach R
// (so the browser cannot choose arguments that point at server files, such as path or progress_file).

declare(strict_types=1);

require __DIR__ . '/../php/bridge.php';

// action => [allowed args keys, needs the measurement file, result record file (null = display only, not kept)]
const ACTIONS = [
    'curve' => [['position', 'record_index', 'grain', 'mode'], true, null],
    'dose_response' => [['position', 'signal_integral', 'background_integral', 'grain', 'mode', 'seed', 'options'], true, null],
    // A full SAR can take minutes, so it runs in the background: sar_start starts it, sar_status is polled every few seconds for progress and the result.
    'sar_start' => [['positions', 'signal_integral', 'background_integral', 'mode', 'seed', 'options'], true, null],
    'sar_status' => [[], false, 'sar.json'],
    'age_model' => [['de', 'de_error', 'sigmab', 'model', 'max_k', 'selection'], false, 'age_model.json'],
    'records' => [['position'], false, null],   // does not call R (the file is sent as is below)
];

header('Content-Type: application/json; charset=utf-8');

function fail(int $code, string $msg): void
{
    http_response_code($code);
    echo json_encode(['ok' => false, 'error' => $msg], JSON_UNESCAPED_UNICODE);
    exit;
}

if ($_SERVER['REQUEST_METHOD'] !== 'POST') {
    fail(405, 'POST requests only.');
}

$req = json_decode((string) file_get_contents('php://input'), true);
$action = is_array($req) ? ($req['action'] ?? null) : null;
if (!is_string($action) || !isset(ACTIONS[$action]) || !is_array($req['args'] ?? null)) {
    fail(400, 'Malformed request.');
}

$dir = sample_dir((string) ($req['id'] ?? ''));
if ($dir === null || !is_dir($dir)) {
    fail(404, 'Sample not found.');
}

// One disc's record table: send the records/{position}.json written by inspect as is, without R (not decoded, so almost no memory).
if ($action === 'records') {
    $pos = $req['args']['position'] ?? null;
    $file = is_int($pos) && $pos >= 0 ? $dir . '/records/' . $pos . '.json' : null;
    if ($file === null || !is_file($file)) {
        fail(404, 'No record file for that disc.');
    }
    echo '{"ok":true,"action":"records","result":';
    readfile($file);
    echo '}';
    exit;
}

[$keys, $needs_file, $keep_as] = ACTIONS[$action];
$args = array_intersect_key($req['args'], array_flip($keys));

if ($needs_file) {
    $args['path'] = sample_input($dir);
    if ($args['path'] === null) {
        fail(404, 'Measurement file missing.');
    }
}

if ($action === 'sar_start') {
    try {
        start_r_job('sar', $args, $dir, 'sar');
    } catch (RuntimeException $e) {
        fail(500, $e->getMessage());
    }
    echo json_encode(['ok' => true, 'state' => 'running', 'done' => 0, 'total' => null]);
    exit;
}
if ($action === 'sar_status') {
    $st = r_job_status($dir, 'sar', $keep_as);
    if ($st['state'] === 'failed') {
        fail(500, $st['error']);
    }
    if ($st['state'] === 'done') {
        // The result (several MB) is sent as is, not decoded: {"ok":true,"state":"done","run":<run.R output>}
        echo '{"ok":true,"state":"done","run":';
        readfile($st['out']);
        echo '}';
        exit;
    }
    echo json_encode(['ok' => true] + $st);
    exit;
}

$result = run_r($action, $args, $dir, $keep_as);
echo json_encode($result, JSON_UNESCAPED_UNICODE);
