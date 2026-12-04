# R/selfcheck.R — self-check of the analysis layer. Run: Rscript R/selfcheck.R
#
# Expected values are measured with Luminescence 1.2.1 (after the fix that passes the full integral range, 2026-09-24). A mismatch means the package was upgraded or the computation changed,
# and which one it is directly affects ages, so a person must judge.
# The single-grain checks run only when test_data/ (gitignored, measurement data) exists.

script_arg <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)
here <- dirname(normalizePath(sub("^--file=", "", script_arg)))
source(file.path(here, "Analysis.R"))

tmp <- tempfile("selfcheck_")
dir.create(tmp)

expect_error <- function(expr, pattern) {
  msg <- tryCatch({ expr; NA_character_ }, error = function(e) conditionMessage(e))
  stopifnot("expected an error but it passed" = !is.na(msg), grepl(pattern, msg))
}

# ------------------------------------------------------------
# 1. single-aliquot baseline (fixture built from the package example data)
# ------------------------------------------------------------
data(ExampleData.BINfileData, package = "Luminescence", envir = environment())
fixture <- file.path(tmp, "fixture.rda")
save(CWOSL.SAR.Data, file = fixture)

info <- inspect_positions(fixture)
stopifnot(
  "24 POSITIONs" = identical(info$positions, 1:24),
  "example data is single-aliquot" = !info$single_grain
)

progress <- file.path(tmp, "progress.json")
sar <- run_sar_analysis(fixture, 1:24, "1:2", "900:1000", progress_file = progress)

stopifnot(
  "24/24 analysed" = sar$n_success == 24,
  "21 pass QC" = sum(sar$rc_status == "OK") == 21,
  "POSITIONs 8, 11, 22 fail" = identical(sar$position[sar$rc_status != "OK"], c(8L, 11L, 22L)),
  "De range 673.1–1883.3 s" = min(sar$de) > 673 && max(sar$de) < 1884,
  "POSITION 1 De 1668.3" = abs(sar$de[1] - 1668.3) < 0.1,
  "POSITION 2 De 1534.5" = abs(sar$de[2] - 1534.5) < 0.1,
  # Passing the integral as c(start, end) integrates only two channels and raises this warning (past defect).
  "no integral warning" = !any(grepl("please check your input", sar$warning)),
  "single-aliquot has grain NA" = all(is.na(sar$grain)),
  "progress file shows completion" = identical(readLines(progress), '{"done": 24, "total": 24}')
)

expect_error(
  run_sar_analysis(fixture, 1:2, "1:2", "900:1000", mode = "single_grain"),
  "only possible for files with GRAIN numbers"
)

curve <- get_record_curve(fixture, 1, 2)
stopifnot("curve data" = length(curve$x) == length(curve$y) && length(curve$x) > 1)

cat("[OK] single-aliquot baseline\n")

# ------------------------------------------------------------
# 1b. Analyst-style SAR options (fit, Acceptance criteria, error calculation)
#     Default options = the baseline above. Pins that each option actually changes values, and the formulas.
# ------------------------------------------------------------
sar_opt <- function(o, pos = 1:24) run_sar_analysis(fixture, pos, "1:2", "900:1000", options = o)

stopifnot(
  "default options recorded" = identical(sar$options, .sar_options()),
  "default De error = Monte Carlo" = all(sar$de_error == sar$de_error_mc, na.rm = TRUE)
)

lin <- sar_opt(list(fit_method = "LIN"), pos = 1)
stopifnot(
  "LIN fit recorded" = all(lin$fit == "LIN"),
  "LIN changes De" = abs(lin$de[1] - sar$de[1]) > 1
)

# A criterion turned off (null/NA) rejects nothing: POSITION 22 fails on recycling ratio only
off <- sar_opt(list(recycling_ratio = NULL), pos = 22)
stopifnot(
  "recycling off -> POSITION 22 passes" = off$rc_status == "OK",
  "criterion off recorded as NA" = is.na(off$options$recycling_ratio)
)

# Measurement error: Lx/Tx relative error^2 = counting error^2 + 2*ME^2 (Duller 2007, added to L and T separately)
d0 <- get_dose_response(fixture, 1, "1:2", "900:1000")
d1 <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(measurement_error = 2.5))
rel0 <- d0$points$lxtx_error / d0$points$lxtx
rel1 <- d1$points$lxtx_error / d1$points$lxtx
stopifnot("measurement error 2.5% formula" = all(abs(rel1^2 - (rel0^2 + 2 * 0.025^2)) < 1e-6))

# Detail (③ Lx/Tx table, ④ fit): De equals the table, fit coefficients exist, background is scaled to the signal channel count
stopifnot(
  "detail De = table" = abs(d0$de - sar$de[1]) < 1e-9 && abs(d0$de_error - sar$de_error[1]) < 1e-9,
  "Lx/Tx = (Signal-BG)/(Test-TestBG)" = all(abs(d0$points$lxtx -
    (d0$points$signal - d0$points$bg) / (d0$points$test_signal - d0$points$test_bg)) < 1e-6),
  "EXP coefficients a, b, c" = identical(d0$fit_detail$params$name, c("a", "b", "c")),
  "fitted curve at De is Ln/Tn" = abs(approx(d0$curve_x, d0$curve_y, d0$de)$y - d0$points$lxtx[1]) < 0.01,
  "recycling ratio R5/R1" = d0$recycling$label == "R5/R1" && abs(d0$recycling$ratio - 1.0501) < 1e-3
)

# Monte Carlo off (Analyst default): half the range from projecting Ln/Tn ± S onto the curve. Narrower without the fit error.
ip <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(de_error = "interpolate"))
ip0 <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(de_error = "interpolate", fit_error = FALSE))
stopifnot(
  "interpolated error = half the range" = abs(ip$de_error - (ip$de_error_upper - ip$de_error_lower) / 2) < 1e-9,
  "interpolation keeps De" = abs(ip$de - sar$de[1]) < 1e-9,
  "adding the fit error widens it" = ip$de_error > ip0$de_error,
  "Palaeodose error uses the interpolated error too" = abs(ip$qc$value[ip$qc$criteria == "Palaeodose error"] - ip$de_error / ip$de) < 1e-9
)

# % of largest R, Tn 3 sigma, Prev. BG
lg <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(recuperation_reference = "largest"))
tn <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(tn_3sigma = TRUE))
pb <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(use_prev_bg = TRUE))
stopifnot(
  "largest R = R4(2550 s)" = lg$recuperation_reference == "R4",
  "largest R keeps the MC error" = abs(lg$de_error - d0$de_error) < 1e-9,
  "Tn 3 sigma row" = abs(tn$qc$value[tn$qc$criteria == "Tn > 3 sigma BG"] -
    (tn$points$test_signal[1] - tn$points$test_bg[1]) / sqrt(tn$points$test_bg[1])) < 1e-6,
  "Prev. BG: Tx background = Lx background" = all(abs(pb$points$test_bg - pb$points$bg) < 1e-9)
)

# 1/σ²-weighted (Analyst-style) fit: computed for each equation, and the Monte Carlo error comes from this fit
for (m in c("LIN", "QDR", "EXP", "EXP+LIN", "EXP+EXP")) {
  aw <- get_dose_response(fixture, 1, "1:2", "900:1000", options = list(fit_method = m, fit_weighting = "analyst", n_mc = 20))
  stopifnot("1/σ² fit De" = is.finite(aw$de) && aw$de > 1000 && aw$de < 2500,
            "1/σ² fit MC error" = is.finite(aw$de_error) && aw$de_error > 0,
            "fitted curve at De is Ln/Tn (1/σ²)" = abs(approx(aw$curve_x, aw$curve_y, aw$de)$y - aw$points$lxtx[1]) / aw$points$lxtx[1] < 0.01)
}

expect_error(.sar_options(list(fit_method = "GOK")), "must be one of")
expect_error(.sar_options(list(nope = 1)), "Unknown SAR option")

cat("[OK] SAR options\n")

# 1c. BIN disk cache (.<file name>.rds): the next request (new R process) reads the same object without parsing, and re-parses when the file changes
# (the example object CWOSL.SAR.Data is in an old format that write_R2BIN refuses, so the package's own BINX is copied instead)
binf <- file.path(tmp, "fixture.binx")
invisible(file.copy(system.file("extdata", "BINfile_V8.binx", package = "Luminescence"), binf))
rdsf <- file.path(tmp, ".fixture.binx.rds")
b1 <- load_bin_data(binf)$bin_data
rm(list = ls(.bin_cache, all.names = TRUE), envir = .bin_cache)   # clear the memory cache, as in a new process
b2 <- load_bin_data(binf)$bin_data
stopifnot(
  "disk cache file created" = file.exists(rdsf),
  "disk cache key = memory cache key" = identical(readRDS(rdsf)$key, .bin_cache_key(normalizePath(binf))),
  "same object read from the disk cache" = identical(b1, b2)
)
saveRDS(list(key = "another file", data = "broken value"), rdsf)            # a different key is not used; the file is parsed again
rm(list = ls(.bin_cache, all.names = TRUE), envir = .bin_cache)
stopifnot("disk cache with a different key is ignored" = identical(load_bin_data(binf)$bin_data, b1),
          "re-parsing refreshes the cache" = !identical(readRDS(rdsf)$key, "another file"))
cat("[OK] BIN disk cache\n")

# ------------------------------------------------------------
# 2. single-grain files: A (per grain) and B (per disc, convert_SG2MG)
#    The integral 6:10 is the range after the laser turns on (the first 5 channels are laser-off).
# ------------------------------------------------------------
sg_cases <- list(
  list(file = "bin.BIN",  n_pos = 11, a_ok = 4, a_de = c(1195, 2428), b_ok = c(1L, 7L, 8L)),
  list(file = "bin2.BIN", n_pos = 21, a_ok = 3, a_de = c(1157, 1339), b_ok = c(5L, 7L, 8L))
)

for (case in sg_cases) {
  f <- file.path(here, "..", "test_data", case$file)

  if (!file.exists(f)) {
    cat("[SKIP]", case$file, "not found\n")
    next
  }

  info <- inspect_positions(f)
  stopifnot(
    "single-grain detected" = info$single_grain,
    "49 grains" = length(info$grain) == 49,
    "disc count" = info$n_positions == case$n_pos
  )

  p1 <- info$grain_position[1]
  g1 <- info$grain[1]

  # A disc with several grains must be refused when requested without a GRAIN (prevents misaligned curves).
  p_multi <- as.integer(names(which(table(info$grain_position) > 1))[1])
  expect_error(get_record_curve(f, p_multi, 1), "A GRAIN must be given")

  recs <- .load_position_records(f, p1, grain = g1)
  stopifnot("records of one grain" = length(recs$obj) %in% c(16L, 18L), recs$grain == g1)

  curve <- get_record_curve(f, p1, 1, grain = g1)
  stopifnot("grain curve data" = curve$grain == g1 && length(curve$y) == 100)

  # Single-aliquot mode curve = the sum of that disc's grain curves (convert_SG2MG).
  disc <- get_record_curve(f, p_multi, 1, mode = "single_aliquot")
  gs <- info$grain[info$grain_position == p_multi]
  summed <- Reduce(`+`, lapply(gs, function(g) get_record_curve(f, p_multi, 1, grain = g)$y))
  stopifnot("disc summed curve" = isTRUE(all.equal(disc$y, summed)))

  a <- run_sar_analysis(f, info$positions, "6:10", "81:100", mode = "single_grain")
  a_de <- a$de[a$rc_status == "OK"]
  stopifnot(
    "A: 49 units" = a$n_requested == 49,
    "A: QC pass count" = length(a_de) == case$a_ok,
    "A: De range" = all(a_de >= case$a_de[1] & a_de <= case$a_de[2]),
    "A: per-disc grain total" = sum(a$disc_n_units) == 49,
    "A: per-disc pass total" = sum(a$disc_n_accepted) == case$a_ok
  )

  # Reproducibility: with a different global RNG state, and with only some discs selected, a grain must get the same verdict.
  set.seed(999)
  a2 <- run_sar_analysis(f, info$positions[1:3], "6:10", "81:100", mode = "single_grain")
  k <- match(paste(a2$position, a2$grain), paste(a$position, a$grain))
  stopifnot(
    "A: seed stamped" = a$seed == 1L,
    "A: reproducible (De)" = identical(a2$de, a$de[k]),
    "A: reproducible (verdict)" = identical(a2$rc_status, a$rc_status[k])
  )

  b <- run_sar_analysis(f, info$positions, "6:10", "81:100", mode = "single_aliquot")
  stopifnot(
    "B: one per disc" = b$n_requested == case$n_pos,
    "B: discs passing QC" = identical(b$position[b$rc_status == "OK"], case$b_ok)
  )

  cat("[OK]", case$file, "A/B\n")
}

# Reproduce the Analyst screenshot (bin.BIN disc 1 grain 70, integrals 6:10 / 81:100, measurement error 2.5%,
# Linear, repeated points unused): Analyst values Natural Lx/Tx 3.508 ± 0.126, BG 82.0, De 2361.44 s, reduced chi^2 46.44, b error 2.44e-5.
# The 1/σ²-weighted fit reproduces them (with Luminescence weighting De is ~2575 s).
f <- file.path(here, "..", "test_data", "bin.BIN")
if (file.exists(f)) {
  an <- get_dose_response(f, 1, "6:10", "81:100", grain = 70, mode = "single_grain",
                          options = list(fit_method = "LIN", fit_weighting = "analyst", include_repeated = FALSE,
                                         measurement_error = 2.5, de_error = "interpolate"))
  b_row <- an$fit_detail$params[an$fit_detail$params$name == "b", ]
  stopifnot(
    "Analyst Natural 3.508 ± 0.126" = abs(an$points$lxtx[1] - 3.508) < 5e-4 && abs(an$points$lxtx_error[1] - 0.126) < 5e-4,
    "Analyst BG 82.0" = abs(an$points$bg[1] - 82.0) < 0.05,
    "Analyst De 2361.44" = abs(an$de - 2361.44) < 0.5,
    "Analyst Reduced chi^2 46.44" = abs(an$fit_detail$reduced_chi2 - 46.44) < 0.2,
    "Analyst b 1.48e-3 ± 2.44e-5" = abs(b_row$estimate - 1.48e-3) < 1e-5 && abs(b_row$std_error - 2.44e-5) < 1e-7,
    "repeated points excluded from the fit" = identical(an$points$used[an$points$repeated], c(FALSE, FALSE))
  )
  cat("[OK] Analyst screenshot reproduced\n")
} else {
  cat("[SKIP] Analyst screenshot reproduction (no bin.BIN)\n")
}

# ------------------------------------------------------------
# 3. ⑤ Age model: the rules must match model_recommend.py's regression baseline.
#    CA1 (n=62): OD 34.7%, symmetric, ΔBIC 95.5 -> FMM (k=3) / BT998 (n=25): OD 8.0% -> CAM
# ------------------------------------------------------------
data(ExampleData.DeValues, package = "Luminescence", envir = environment())
ca1 <- ExampleData.DeValues$CA1
bt <- ExampleData.DeValues$BT998

r_ca1 <- run_age_model(ca1[[1]], ca1[[2]], sigmab = 0.15)
stopifnot(
  "CA1 -> FMM" = r_ca1$recommendation$model == "FMM",
  "CA1 ΔBIC" = abs(r_ca1$recommendation$fmm_delta_bic - 95.5) < 0.1,
  "CA1 3 components" = r_ca1$result$n_components == 3,
  "CA1 proportions sum to 1" = abs(sum(r_ca1$result$component_proportion) - 1) < 0.01,
  "FMM does not pick a component" = is.na(r_ca1$result$dose),
  "rule choice recorded" = r_ca1$model_source == "rule"
)

r_bt <- run_age_model(bt[[1]], bt[[2]], sigmab = 0.15)
stopifnot(
  "BT998 -> CAM" = r_bt$recommendation$model == "CAM",
  "BT998 CAM dose" = abs(r_bt$result$dose - 2936) < 1,
  "CAM does not use sigmab" = is.na(r_bt$result$sigmab),
  "package version stamped" = r_bt$result$package_version == as.character(packageVersion("Luminescence"))
)

m_ca1 <- run_age_model(ca1[[1]], ca1[[2]], sigmab = 0.15, model = "MAM")
stopifnot(
  "user choice recorded" = m_ca1$model_source == "user",
  "recommendation kept" = m_ca1$recommendation$model == "FMM",
  "MAM sigmab stamped" = m_ca1$result$sigmab == 0.15,
  "CA1 MAM dose" = abs(m_ca1$result$dose - 40.09) < 0.1
)

expect_error(apply_age_model(bt[[1]], bt[[2]], "MAM"), "sigmab")
expect_error(apply_age_model(c(10, 12, 11, 13), c(1, 1, 1, 1), "FMM", sigmab = 0.2, n_components = 3), "at least 6 De")

# Example data end to end: 21 pass QC -> OD 18.9% -> CAM
acc <- sar$rc_status == "OK"
r_ex <- run_age_model(sar$de[acc], sar$de_error[acc], sigmab = 0.15)
stopifnot(
  "example -> CAM" = r_ex$recommendation$model == "CAM",
  "example CAM dose 1391.9" = abs(r_ex$result$dose - 1391.9) < 0.1
)

cat("[OK] ⑤ age model\n")

# ------------------------------------------------------------
# 4. run.R (web entry point): run with Rscript exactly as PHP calls it.
#    Pins the JSON rules the browser relies on (arrays stay arrays with one element, tables are arrays of row objects).
# ------------------------------------------------------------
library(jsonlite)

call_run <- function(action, args) {
  inp <- tempfile(fileext = ".json", tmpdir = tmp)
  out <- tempfile(fileext = ".json", tmpdir = tmp)
  write_json(list(action = action, args = args), inp, auto_unbox = TRUE, digits = NA)
  status <- system2(file.path(R.home("bin"), "Rscript"), c(file.path(here, "run.R"), inp, out),
                    stdout = FALSE, stderr = FALSE)
  c(fromJSON(out, simplifyVector = FALSE), list(status = status))
}

r <- call_run("inspect", list(path = fixture))
stopifnot(
  "inspect succeeds" = r$ok && r$status == 0,
  "records table" = length(r$result$records) == nrow(CWOSL.SAR.Data@METADATA),
  "positions array" = length(r$result$positions) == 24
)

# For large files: write the record table as one file per disc and only a summary in the result (so PHP never decodes a 70 MB JSON)
rdir <- file.path(tmp, "records")
r <- call_run("inspect", list(path = fixture, records_dir = rdir))
parts <- lapply(list.files(rdir, "\\.json$", full.names = TRUE), fromJSON)
stopifnot(
  "inspect(records_dir) succeeds" = r$ok && r$status == 0,
  "no records in the result" = is.null(r$result$records),
  "record count summary" = r$result$n_records == nrow(CWOSL.SAR.Data@METADATA),
  "24 per-disc files" = length(parts) == 24,
  "per-disc files add up to all" = sum(vapply(parts, nrow, 0L)) == nrow(CWOSL.SAR.Data@METADATA),
  "each disc file holds one disc" = all(vapply(parts, function(d) length(unique(d$position)) == 1, TRUE)),
  "OSL channel count" = r$result$n_channels == max(CWOSL.SAR.Data@METADATA$NPOINTS[CWOSL.SAR.Data@METADATA$LTYPE != "TL"]),
  "field list" = "irr_time" %in% unlist(r$result$record_fields)
)

r <- call_run("curve", list(path = fixture, position = 1, record_index = 2))
stopifnot("curve data" = r$ok && length(r$result$x) == length(r$result$y) && length(r$result$x) > 1)

prog <- file.path(tmp, "run_progress.json")
r <- call_run("sar", list(path = fixture, positions = 1, signal_integral = "1:2",
                          background_integral = "900:1000", progress_file = prog))
stopifnot(
  "sar succeeds" = r$ok,
  "units is an array even for one POSITION" = is.list(r$result$units) && length(r$result$units) == 1,
  "sar De = direct R computation" = abs(r$result$units[[1]]$de - sar$de[1]) < 1e-9,
  "integral array" = length(r$result$signal_integral) == 2,
  "progress" = identical(readLines(prog), '{"done": 1, "total": 1}')
)

r <- call_run("dose_response", list(path = fixture, position = 1, signal_integral = "1:2",
                                    background_integral = "900:1000"))
stopifnot(
  "dose_response De = table" = r$ok && abs(r$result$de - sar$de[1]) < 1e-9,
  "points table" = length(r$result$points) >= 5,
  "curve data" = length(r$result$curve_x) == 100
)

# Options mean the same over JSON: null = criterion off, every option used is kept in the result
r <- call_run("sar", list(path = fixture, positions = 22, signal_integral = "1:2", background_integral = "900:1000",
                          options = list(recycling_ratio = NA, fit_method = "EXP")))
stopifnot(
  "JSON null turns the criterion off" = r$ok && r$result$units[[1]]$rc_status == "OK",
  "options recorded" = is.null(r$result$options$recycling_ratio) && r$result$options$testdose_error == 10
)
r <- call_run("sar", list(path = fixture, positions = 1, signal_integral = "1:2", background_integral = "900:1000",
                          options = list(fit_method = "nope")))
stopifnot("invalid option fails" = !r$ok && grepl("fit_method", r$error))

sel <- list(list(position = 1, grain = NA, auto = "reject", final = "accept"))
r <- call_run("age_model", list(de = ca1[[1]], de_error = ca1[[2]], sigmab = 0.15, selection = sel))
stopifnot(
  "age_model succeeds" = r$ok,
  "verdict record kept in the result" = r$result$selection[[1]]$final == "accept" && is.null(r$result$selection[[1]]$grain),
  "FMM component table" = length(r$result$result$components) == 3,
  "FMM dose is null" = is.null(r$result$result$dose),
  "radial coordinates" = length(r$result$distribution$points) == 62,
  "reasons array" = is.list(r$result$recommendation$reasons)
)

r <- call_run("nope", list())
stopifnot("unknown action fails" = !r$ok && r$status == 1 && grepl("Unknown action", r$error))

r <- call_run("inspect", list(path = file.path(tmp, "missing_file.bin")))
stopifnot("R error delivered as JSON" = !r$ok && r$status == 1 && grepl("File not found", r$error))

cat("[OK] run.R\n")

unlink(tmp, recursive = TRUE)
cat("selfcheck OK\n")
