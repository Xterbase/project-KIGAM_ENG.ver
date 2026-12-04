# R/run.R — the entry point the web layer (PHP) calls.
#
#   Rscript R/run.R <input.json> <output.json>
#
# Input:  {"action": "<action>", "args": {...}}
# Output: {"ok": true,  "action": ..., "result": {...}, "meta": {...}}
#         {"ok": false, "action": ..., "error": "<message>", "meta": {...}}
# Exit code: 0 on success, 1 on failure. The output file is written even on failure (PHP reads the error message).
#
# JSON rules (so the browser can trust the shape as is):
#   - Array fields are arrays even with one element (marked with I()). Scalars are scalars.
#   - Tables are arrays of row objects: [{"position": 1, "de": ...}, ...]
#   - NA / NaN / Inf are null. Numbers are not rounded (digits = NA).
#
# Actions (args):
#   inspect        path, records_dir?  (records_dir: write the record table as one file per disc — set by PHP only)
#   curve          path, position, record_index, grain?, mode?
#   sar            path, positions, signal_integral, background_integral, mode?, seed?, progress_file?, options?
#   dose_response  path, position, signal_integral, background_integral, grain?, mode?, seed?, options?
#                  options = Analyst-style SAR options (fit, Acceptance criteria, error calculation). Keys and meanings:
#                  .SAR_OPTION_DEFAULTS in 03_sar.R. Missing keys take the default; a null criterion value turns it off.
#                  The full set of options actually used is kept in the result's options.
#   age_model      de, de_error, sigmab, model?, max_k?, selection?
#                  selection = per-unit verdicts [{position, grain, auto, final}] — not used in the calculation;
#                  kept as-is in the result (records which units a person overturned).
#
# PHP must pass user input only through this JSON file, never spliced into a shell string.

script_arg <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)
here <- dirname(normalizePath(sub("^--file=", "", script_arg)))

suppressPackageStartupMessages({
  source(file.path(here, "Analysis.R"))
  library(jsonlite)
})

.arr <- function(x) I(x)

.opt <- function(args, name, default = NULL) {
  if (is.null(args[[name]])) default else args[[name]]
}

.ACTIONS <- list(
  inspect = function(a) {
    info <- inspect_positions(a$path)
    meta <- load_bin_data(a$path)$metadata

    # record_index = sequence number within the analysis unit (POSITION, +GRAIN for single-grain).
    # .position_records() takes records in metadata order, so this is the same numbering.
    unit_key <- paste(meta$POSITION, meta$GRAIN)
    record_index <- ave(seq_len(nrow(meta)), unit_key, FUN = seq_along)

    # Pass every BIN header field (the upload tab lets the user pick columns, Analyst-style). Values exactly as read_BIN2R read them.
    # SEL is Luminescence's selection flag (not a file field), an internal column, so it is dropped.
    cols <- setdiff(colnames(meta), "SEL")
    records <- data.frame(record_index = record_index, meta[, cols, drop = FALSE])
    names(records) <- tolower(names(records))

    # File header info (sample name, user, measurement date, ...): shown in the sample list. All values if there are several.
    # BIN DATE is a ddmmyy string. null if it cannot be read.
    distinct <- function(col) {
      v <- if (col %in% colnames(meta)) trimws(as.character(meta[[col]])) else character(0)
      .arr(sort(setdiff(unique(v), c("", "None"))))
    }
    dates <- if ("DATE" %in% colnames(meta)) as.Date(as.character(meta$DATE), "%d%m%y") else NA
    date_of <- function(f) if (all(is.na(dates))) NULL else format(f(dates, na.rm = TRUE))

    # The record table has tens of thousands of rows for a single-grain file (57,600 records -> ~70 MB JSON), so it is not sent in one response.
    # With records_dir (a path inside the sample folder chosen by PHP) it is split into one file per disc, {position}.json,
    # and the result keeps only a summary (n_records, n_channels, record_fields). Without it, the whole records table is included as before.
    osl <- !grepl("^TL", records$ltype)
    summary <- list(
      n_records = nrow(records),
      n_channels = if (any(osl)) max(records$npoints[osl]) else max(records$npoints),
      record_fields = .arr(names(records))
    )
    if (!is.null(a$records_dir)) {
      dir.create(a$records_dir, showWarnings = FALSE, recursive = TRUE)
      old <- list.files(a$records_dir, "\\.json$", full.names = TRUE)
      unlink(old)   # so that old disc files do not mix in when inspect runs again
      for (part in split(records, records$position)) {
        f <- file.path(a$records_dir, paste0(part$position[1], ".json"))
        rownames(part) <- NULL
        write_json(part, paste0(f, ".tmp"), auto_unbox = TRUE, digits = NA, na = "null", null = "null", pretty = FALSE)
        file.rename(paste0(f, ".tmp"), f)
      }
      records <- NULL
    }

    c(list(
      file = info$file,
      file_type = info$file_type,
      object_name = info$object_name,
      ignored_objects = .arr(info$ignored_objects),
      single_grain = info$single_grain,
      n_positions = info$n_positions,
      positions = .arr(info$positions),
      grains = data.frame(position = info$grain_position, grain = info$grain),
      record_types = .arr(info$record_types),
      header = list(
        sample = distinct("SAMPLE"), comment = distinct("COMMENT"), user = distinct("USER"),
        sequence = distinct("SEQUENCE"), lightsource = distinct("LIGHTSOURCE"),
        date_first = date_of(min), date_last = date_of(max)
      )
    ), summary, if (!is.null(records)) list(records = records))
  },

  curve = function(a) {
    r <- get_record_curve(a$path, a$position, a$record_index, grain = .opt(a, "grain"), mode = .opt(a, "mode"))
    r$x <- .arr(r$x)
    r$y <- .arr(r$y)
    r
  },

  sar = function(a) {
    s <- run_sar_analysis(
      a$path, a$positions, a$signal_integral, a$background_integral,
      mode = .opt(a, "mode", "single_aliquot"),
      seed = .opt(a, "seed", 1L),
      progress_file = .opt(a, "progress_file"),
      options = .opt(a, "options")
    )

    list(
      mode = s$mode,
      seed = s$seed,
      options = s$options,
      signal_integral = .arr(s$signal_integral),
      background_integral = .arr(s$background_integral),
      n_requested = s$n_requested,
      n_success = s$n_success,
      n_failed = s$n_failed,
      units = data.frame(
        position = s$position, grain = s$grain, de = s$de, de_error = s$de_error, de_error_mc = s$de_error_mc,
        rc_status = s$rc_status, fit = s$fit, recycling_ratio = s$recycling_ratio,
        recuperation = s$recuperation, warning = s$warning
      ),
      qc = data.frame(
        position = s$qc_position, grain = s$qc_grain, criteria = s$qc_criteria,
        value = s$qc_value, threshold = s$qc_threshold, status = s$qc_status
      ),
      failed = data.frame(position = s$failed_position, grain = s$failed_grain, reason = s$failed_reason),
      discs = data.frame(position = s$disc_position, n_units = s$disc_n_units, n_accepted = s$disc_n_accepted)
    )
  },

  dose_response = function(a) {
    d <- get_dose_response(
      a$path, a$position, a$signal_integral, a$background_integral,
      grain = .opt(a, "grain"),
      mode = .opt(a, "mode", "single_aliquot"),
      seed = .opt(a, "seed", 1L),
      options = .opt(a, "options")
    )
    d$signal_integral <- .arr(d$signal_integral)
    d$background_integral <- .arr(d$background_integral)
    d$curve_x <- .arr(d$curve_x)
    d$curve_y <- .arr(d$curve_y)
    d
  },

  age_model = function(a) {
    r <- run_age_model(a$de, a$de_error, sigmab = a$sigmab,
                       model = .opt(a, "model"), max_k = .opt(a, "max_k", 4L))
    d <- r$distribution
    res <- r$result
    rec <- r$recommendation

    fmm <- NULL
    if (!is.null(r$fmm)) {
      fmm <- list(sigmab = r$fmm$sigmab, single_bic = r$fmm$single_bic,
                  bic = data.frame(k = r$fmm$k, bic = r$fmm$bic),
                  best_k = r$fmm$best_k, delta_bic = r$fmm$delta_bic)
    }

    if (res$model == "FMM") {
      res$components <- data.frame(dose = res$component_dose, dose_error = res$component_dose_error,
                                   proportion = res$component_proportion)
      res$component_dose <- res$component_dose_error <- res$component_proportion <- NULL
    }

    rec$reasons <- .arr(rec$reasons)

    list(
      distribution = list(
        n = d$n, n_dropped = d$n_dropped,
        central_de = d$central_de, central_de_error = d$central_de_error,
        od_rel = d$od_rel, od_rel_error = d$od_rel_error,
        skewness = d$skewness, kurtosis = d$kurtosis,
        mean_de = d$mean_de, median_de = d$median_de, sd_rel = d$sd_rel,
        points = data.frame(de = d$de, de_error = d$de_error, radial_x = d$radial_x, radial_y = d$radial_y)
      ),
      fmm = fmm,
      fmm_error = r$fmm_error,
      recommendation = rec,
      model_source = r$model_source,
      result = res,
      selection = a$selection
    )
  }
)

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 2) {
  stop("Usage: Rscript R/run.R <input.json> <output.json>")
}

input <- tryCatch(fromJSON(args[1], simplifyVector = TRUE), error = function(e) e)
action <- if (is.list(input) && !inherits(input, "error")) input$action else NA_character_

out <- tryCatch({
  if (inherits(input, "error")) stop("Could not read the input JSON: ", conditionMessage(input))
  if (is.null(action) || !(action %in% names(.ACTIONS))) {
    stop("Unknown action: ", format(action), " / available: ", paste(names(.ACTIONS), collapse = ", "))
  }
  list(ok = TRUE, action = action, result = .ACTIONS[[action]](input$args))
}, error = function(e) {
  list(ok = FALSE, action = if (is.null(action)) NA_character_ else action, error = conditionMessage(e))
})

out$meta <- list(
  r_version = paste(R.version$major, R.version$minor, sep = "."),
  luminescence_version = as.character(packageVersion("Luminescence"))
)

# Write to a temp file and rename: PHP never reads a half-written file.
tmp <- paste0(args[2], ".tmp")
write_json(out, tmp, auto_unbox = TRUE, digits = NA, na = "null", null = "null", pretty = FALSE)
invisible(file.rename(tmp, args[2]))

quit(status = if (isTRUE(out$ok)) 0L else 1L, save = "no")
