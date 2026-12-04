# R/03_sar.R — ③ SAR: per-POSITION SAR gives De and a QC verdict.
# The source dose rate (dose_rate_source, seconds -> Gy) enters as an analyse_SAR.CWOSL argument in this stage.
# ============================================================
# Runs SAR per POSITION with the signal/background integrals set in the Signal stage
# to get De values. The collected De values are the input of the next stage (De distribution -> CAM/MAM/FMM).
#
# Parsing the integral strings
# ---------------------
# The caller (UI) passes free-text strings such as "1:2". This is a trust boundary, so
# it must be validated when it reaches R. If validation failures were let through,
# analyse_SAR.CWOSL() would integrate the wrong channels and still return a De without error.
.parse_integral <- function(value, label, n_points) {
  if (is.null(value) || length(value) != 1 || is.na(value) || !nzchar(value)) {
    stop(paste0(label, " is empty. Example: 1:2"))
  }

  parts <- strsplit(trimws(as.character(value)), "[:,-]")[[1]]
  parts <- trimws(parts[nzchar(trimws(parts))])

  if (length(parts) != 2) {
    stop(paste0(label, " has an invalid format: '", value, "' / example: 1:2"))
  }

  nums <- suppressWarnings(as.integer(parts))

  if (any(is.na(nums))) {
    stop(paste0(label, " contains a non-numeric value: '", value, "' / example: 1:2"))
  }

  if (nums[1] < 1) {
    stop(paste0(label, " must start at channel 1 or higher: ", nums[1]))
  }

  if (nums[1] > nums[2]) {
    stop(
      paste0(
        label, " starts after it ends: ", nums[1], ":", nums[2],
        " / example: ", nums[2], ":", nums[1]
      )
    )
  }

  if (!is.na(n_points) && nums[2] > n_points) {
    stop(
      paste0(
        label, " exceeds the number of measured channels: ", nums[1], ":", nums[2],
        " / channels in this file (NPOINTS): ", n_points
      )
    )
  }

  as.integer(nums)
}


# ------------------------------------------------------------
# SAR options (Analyst's SAR screen right-hand panel + Curve Fitting menu)
# ------------------------------------------------------------
# Every value changed on screen changes De and the Accept/Reject verdict, so it is kept on the result (options).
# Defaults are Luminescence's, so results match those from before these options existed
# (EXP fit, each criterion 10%, De error = Monte Carlo, 100 runs).
#
# Sources (Analyst manual 6.2 + Duller 2007, Ancient TL 25(1):15-24):
#   fit_method            Curve Fitting menu. Luminescence fit.method (LIN, QDR, EXP, EXP+LIN, EXP+EXP).
#   fit_weighting         "luminescence": Luminescence fit_DoseResponseCurve as is (1/σ weights normalised to sum 1).
#                         "analyst": fitted here by 1/σ^2-weighted least squares (chi-square minimisation). This reproduced
#                         the Analyst screenshot (bin.BIN disc 1 grain 70, Linear): a, b, De 2361.44, reduced chi^2 46.44
#                         (Luminescence's way gives De 2575). The equation shapes are Luminescence's; coefficient standard errors
#                         are not inflated by the residuals (covariance = (J'WJ)^-1). Monte Carlo errors are also refitted this way.
#   force_origin          Force growth curve through origin -> fit.force_through_origin
#   include_repeated      Use recycled points for fitting   -> fit.includingRepeatedRegPoints
#   use_prev_bg           Use prev. BG for test dose. Not in Luminescence 1.2.1, so done here:
#                         the background channels of each Tx curve are replaced by those of the preceding Lx curve
#                         (= Tx background computed from Lx background; the error formula stays Galbraith 2002).
#   measurement_error     Measurement error (%). Duller 2007 adds the instrument error to the L and T measurements
#                         separately in quadrature -> Lx/Tx relative error^2 = counting error^2 + 2*(ME)^2.
#                         Luminescence's sig0 is added once to the ratio, so sig0 = sqrt(2) * ME.
#                         (Checked against the Analyst screenshot's Natural row 3.508 ± 0.126 with ME 2.5%.)
#   de_error              "mc": Monte Carlo (Luminescence De.Error, n_mc runs = Analyst Monte Carlo repeats).
#                         "interpolate": Analyst default (Monte Carlo off). Ln/Tn ± error is projected onto the fitted curve
#                         to get the De range, and half of it is the error (Duller 2007).
#   fit_error             Incorporate error on curve fitting. With interpolate, the average deviation
#                         (Duller 2007 eq. 7: sqrt(mean((predicted-measured)^2))) is added in quadrature to the Ln/Tn error.
#   Acceptance criteria   On = value (%), off = NA (not applied). Judged by Luminescence rejection.criteria.
#     consider_uncertainties  Use errors when applying criteria
#     recycling_ratio, testdose_error, palaeodose_error, recuperation_rate (%)
#     recuperation_reference  "natural" = % of N, "largest" = % of largest R (the largest regeneration dose point)
#     exceed_max_regpoint     Reject if De exceeds the largest regeneration dose (Luminescence criterion, not in Analyst)
#     tn_3sigma               Tn signal more than 3 sigma above BG. Not in Luminescence, so judged here:
#                             net test-dose signal after the natural, Tn > 3 * sqrt(Tn background)
#                             (background = background counts scaled to the signal channel count, Poisson SD assumed).
.SAR_OPTION_DEFAULTS <- list(
  fit_method = "EXP",
  fit_weighting = "luminescence",
  force_origin = FALSE,
  include_repeated = TRUE,
  use_prev_bg = FALSE,
  measurement_error = 0,
  de_error = "mc",
  n_mc = 100L,
  fit_error = TRUE,
  consider_uncertainties = FALSE,
  recycling_ratio = 10,
  testdose_error = 10,
  palaeodose_error = 10,
  recuperation_rate = 10,
  recuperation_reference = "natural",
  exceed_max_regpoint = TRUE,
  tn_3sigma = FALSE
)

.FIT_METHODS <- c("LIN", "QDR", "EXP", "EXP+LIN", "EXP+EXP")
.CRITERIA_KEYS <- c("recycling_ratio", "testdose_error", "palaeodose_error", "recuperation_rate")

# Validate options from the screen (JSON) and merge with defaults. A null/NA criterion value turns that criterion off.
.sar_options <- function(options = NULL) {
  opt <- .SAR_OPTION_DEFAULTS

  if (is.null(options) || length(options) == 0) {
    return(opt)
  }

  if (!is.list(options) || is.null(names(options))) {
    stop("SAR options must be a named list.")
  }

  unknown <- setdiff(names(options), names(opt))
  if (length(unknown) > 0) {
    stop("Unknown SAR option: ", paste(unknown, collapse = ", "))
  }

  flag <- function(key, v) {
    if (!(is.logical(v) && length(v) == 1 && !is.na(v))) stop("SAR option ", key, " must be true/false.")
    v
  }
  num <- function(key, v, lo, hi) {
    v <- suppressWarnings(as.numeric(v))
    if (length(v) != 1 || is.na(v) || v < lo || v > hi) stop("SAR option ", key, " must be a number between ", lo, " and ", hi, ".")
    v
  }
  pick <- function(key, v, choices) {
    if (!(is.character(v) && length(v) == 1 && v %in% choices)) {
      stop("SAR option ", key, " must be one of: ", paste(choices, collapse = ", "))
    }
    v
  }

  for (key in names(options)) {
    v <- options[[key]]

    opt[key] <- list(switch(key,
      fit_method = pick(key, v, .FIT_METHODS),
      de_error = pick(key, v, c("mc", "interpolate")),
      fit_weighting = pick(key, v, c("luminescence", "analyst")),
      recuperation_reference = pick(key, v, c("natural", "largest")),
      measurement_error = num(key, v, 0, 50),
      n_mc = as.integer(num(key, v, 10, 10000)),
      force_origin = , include_repeated = , use_prev_bg = , fit_error = ,
      consider_uncertainties = , exceed_max_regpoint = , tn_3sigma = flag(key, v),
      # criterion value: null/NA = off
      if (is.null(v) || length(v) == 0 || (length(v) == 1 && is.na(v))) NA_real_ else num(key, v, 0, 1000)
    ))
  }

  opt
}


# Use prev. BG for test dose: replace the background channels of each Tx curve with those of the preceding Lx curve.
# Picks the CW curves (the most common of OSL/IRSL/POSL) the same way as analyse_SAR.CWOSL()
# and pairs them in order as Lx, Tx.
.apply_prev_bg <- function(obj, bg_channels) {
  types <- vapply(obj@records, function(r) sub(" .*", "", r@recordType), character(1))
  cw <- types[types %in% c("OSL", "IRSL", "POSL")]

  if (length(cw) == 0) {
    return(obj)
  }

  idx <- which(types == names(which.max(table(cw))))
  lx <- idx[seq(1, length(idx), by = 2)]
  tx <- idx[seq(2, length(idx), by = 2)]

  for (k in seq_along(tx)) {
    L <- obj@records[[lx[k]]]@data
    T <- obj@records[[tx[k]]]@data

    if (nrow(L) != nrow(T) || max(bg_channels) > nrow(T)) {
      stop("Use prev. BG: the Lx and Tx curves have different channel counts, so the background cannot be moved.")
    }

    T[bg_channels, 2] <- L[bg_channels, 2]
    obj@records[[tx[k]]]@data <- T
  }

  obj
}


# Fitted curve detail: coefficients ± standard errors, average deviation (Duller 2007 eq. 7), reduced chi^2, prediction function.
# analyse_SAR.CWOSL() does not return the fit object, so fit_DoseResponseCurve() is called again with the same table and
# arguments (the coefficients do not depend on Monte Carlo; the caller checks that De comes out the same).
.fit_detail <- function(tab, opt) {
  s <- data.frame(
    Dose = tab$Dose, LxTx = tab$LxTx, LxTx.Error = tab$LxTx.Error,
    TnTx = tab$Net_TnTx, Test_Dose = tab$Test_Dose
  )

  gc <- try(suppressWarnings(fit_DoseResponseCurve(
    s,
    fit.method = opt$fit_method,
    fit.force_through_origin = opt$force_origin,
    fit.includingRepeatedRegPoints = opt$include_repeated,
    n.MC = 10L,
    verbose = FALSE
  )), silent = TRUE)

  if (inherits(gc, "try-error") || is.null(gc)) {
    return(NULL)
  }

  fit <- gc@data$Fit

  if (!(inherits(fit, "nls") || inherits(fit, "lm"))) {
    return(NULL)
  }

  predict_at <- function(x) as.numeric(stats::predict(fit, newdata = data.frame(x = x)))

  # Points used in the fit: regeneration points without the Natural (first row). Without repeated points, drop the second and later at the same dose.
  reg <- tab[-1, , drop = FALSE]
  used <- if (opt$include_repeated) rep(TRUE, nrow(reg)) else !duplicated(reg$Dose)
  pred <- predict_at(reg$Dose)
  resid <- reg$LxTx - pred

  co <- summary(fit)$coefficients
  # Rename lm (LIN, QDR) coefficient names ((Intercept), x, I(x^2)) to the equation symbols on screen (a, b, c).
  if (inherits(fit, "lm")) {
    rownames(co) <- c(if ("(Intercept)" %in% rownames(co)) "a", c("b", "c")[seq_len(nrow(co) - ("(Intercept)" %in% rownames(co)))])
  }
  n_used <- sum(used)
  n_par <- nrow(co)

  list(
    fit = fit,
    predict_at = predict_at,
    de_fit = gc@data$De$De,
    param = rownames(co),
    estimate = as.numeric(co[, 1]),
    std_error = as.numeric(co[, 2]),
    used = c(FALSE, used),
    fitted = c(NA_real_, pred),
    avg_dev = sqrt(mean(resid[used]^2)),
    reduced_chi2 = if (n_used > n_par) sum((resid[used] / reg$LxTx.Error[used])^2) / (n_used - n_par) else NA_real_
  )
}

# Analyst-style fit: 1/σ^2-weighted least squares. Same equation shapes as Luminescence (through the origin drops the constant).
# Starting values are the coefficients Luminescence fitted to the same points (lum_fit), or rough values otherwise.
.ANALYST_MODELS <- list(
  LIN = list(f = function(p, x) p[["a"]] + p[["b"]] * x, par = c("a", "b"), origin = "a", linear = TRUE),
  QDR = list(f = function(p, x) p[["a"]] + p[["b"]] * x + p[["c"]] * x^2, par = c("a", "b", "c"), origin = "a", linear = TRUE),
  EXP = list(f = function(p, x) p[["a"]] * (1 - exp(-(x + p[["c"]]) / p[["b"]])), par = c("a", "b", "c"), origin = "c", linear = FALSE),
  `EXP+LIN` = list(f = function(p, x) p[["a"]] * (1 - exp(-(x + p[["c"]]) / p[["b"]]) + p[["g"]] * x),
                   par = c("a", "b", "c", "g"), origin = "c", linear = FALSE),
  `EXP+EXP` = list(f = function(p, x) p[["a1"]] * (1 - exp(-x / p[["b1"]])) + p[["a2"]] * (1 - exp(-x / p[["b2"]])),
                   par = c("a1", "a2", "b1", "b2"), origin = character(0), linear = FALSE)
)

# One weighted least-squares fit: linear forms (LIN, QDR) solved exactly (lm.wfit), non-linear by Levenberg-Marquardt (minpack.lm;
# the Analyst manual also says L-M). Returns coefficients and standard errors = sqrt(diag((J'WJ)^-1)) (not inflated by residuals).
.wls_fit <- function(x, y, w, model, par, start) {
  full <- function(p) { q <- as.list(p); for (k in setdiff(model$par, par)) q[[k]] <- 0; q }
  f <- function(p) model$f(full(setNames(p, par)), x)

  if (model$linear) {
    X <- cbind(if ("a" %in% par) 1, if ("b" %in% par) x, if ("c" %in% par) x^2)
    p <- setNames(stats::lm.wfit(X, y, w)$coefficients, par)
  } else {
    fit <- minpack.lm::nls.lm(par = start[par], fn = function(p) sqrt(w) * (y - f(p)),
                              control = minpack.lm::nls.lm.control(maxiter = 1000))
    p <- setNames(fit$par, par)
  }

  if (any(!is.finite(p))) stop("The fit did not converge.")

  # covariance from a numerical Jacobian (forward differences)
  J <- vapply(seq_along(p), function(k) {
    h <- 1e-6 * max(abs(p[k]), 1e-8)
    q <- p; q[k] <- q[k] + h
    (f(q) - f(p)) / h
  }, numeric(length(x)))
  J <- matrix(J, nrow = length(x))
  cov <- try(solve(t(J) %*% (w * J)), silent = TRUE)

  list(p = p, predict_at = function(xx) model$f(full(p), xx),
       se = if (inherits(cov, "try-error")) rep(NA_real_, length(p)) else sqrt(pmax(diag(cov), 0)))
}

# Dose where the curve reaches Ln/Tn (intersection). Scans upward from 0 and takes the first intersection (for curves that can
# cross twice, like a quadratic, the one on the regeneration-dose side); otherwise looks below 0 (negative dose). NA if none.
.de_root <- function(predict_at, target, d_max) {
  g <- function(x) predict_at(x) - target
  bracket <- function(xs) {
    v <- g(xs)
    k <- which(is.finite(v[-1]) & is.finite(v[-length(v)]) & sign(v[-1]) != sign(v[-length(v)]))
    if (length(k) == 0) NULL else xs[c(k[1], k[1] + 1)]
  }
  up <- seq(0, 10 * d_max, length.out = 2001)
  br <- bracket(up)
  if (is.null(br)) {
    down <- rev(seq(-d_max, 0, length.out = 401))
    br <- bracket(down)
    if (!is.null(br)) br <- sort(br)
  }
  if (is.null(br)) return(NA_real_)
  if (g(br[1]) == 0) return(br[1])
  r <- try(stats::uniroot(g, lower = br[1], upper = br[2], tol = 1e-10)$root, silent = TRUE)
  if (inherits(r, "try-error")) NA_real_ else r
}

# tab = LnLxTnTx table, lum_fit = the fit Luminescence made to the same points (for starting values; NULL if none)
.analyst_fit <- function(tab, opt, lum_fit = NULL) {
  model <- .ANALYST_MODELS[[opt$fit_method]]
  par <- if (opt$force_origin) setdiff(model$par, model$origin) else model$par

  reg <- tab[-1, , drop = FALSE]
  used <- if (opt$include_repeated) rep(TRUE, nrow(reg)) else !duplicated(reg$Dose)
  x <- reg$Dose[used]; y <- reg$LxTx[used]; sd <- reg$LxTx.Error[used]

  if (length(x) <= length(par)) stop("Fewer points to fit than coefficients.")
  if (any(!(sd > 0))) stop("A point has zero Lx/Tx error, so a 1/σ²-weighted fit is not possible.")
  w <- 1 / sd^2

  # starting values: Luminescence coefficients -> otherwise rough values
  start <- setNames(rep(NA_real_, length(model$par)), model$par)
  if (!is.null(lum_fit)) {
    cf <- try(stats::coef(lum_fit), silent = TRUE)
    if (!inherits(cf, "try-error")) for (k in intersect(names(cf), model$par)) start[[k]] <- cf[[k]]
  }
  guess <- c(a = max(y), b = max(x) / 2, c = 0, g = 0, a1 = max(y) / 2, a2 = max(y) / 2, b1 = max(x) / 4, b2 = max(x) * 2)
  miss <- is.na(start) | !is.finite(start)
  start[miss] <- guess[names(start)[miss]]

  best <- .wls_fit(x, y, w, model, par, start)

  rn <- tab$LxTx[1]
  d_max <- max(tab$Dose, na.rm = TRUE)
  de <- .de_root(best$predict_at, rn, d_max)

  resid <- y - best$predict_at(x)
  n_par <- length(par)

  # Monte Carlo (Duller 2007): draw Ln/Tn and the regeneration points from normal distributions of their own errors, refit; SD of De.
  # De itself comes from the best fit to the original data (Analyst manual 6.2.2.2).
  de_mc <- NA_real_
  if (opt$de_error == "mc" && !is.na(de)) {
    sims <- vapply(seq_len(opt$n_mc), function(i) {
      yy <- stats::rnorm(length(y), y, sd)
      rr <- stats::rnorm(1, rn, tab$LxTx.Error[1])
      fit <- try(.wls_fit(x, yy, w, model, par, best$p), silent = TRUE)
      if (inherits(fit, "try-error")) NA_real_ else .de_root(fit$predict_at, rr, d_max)
    }, numeric(1))
    de_mc <- stats::sd(sims, na.rm = TRUE)
  }

  list(
    predict_at = best$predict_at,
    de = de,
    de_error_mc = de_mc,
    param = par,
    estimate = as.numeric(best$p),
    std_error = as.numeric(best$se),
    used = c(FALSE, used),
    fitted = c(NA_real_, best$predict_at(reg$Dose)),
    avg_dev = sqrt(mean(resid^2)),
    reduced_chi2 = if (length(x) > n_par) sum((resid / sd)^2) / (length(x) - n_par) else NA_real_
  )
}

# Analyst default De error (Monte Carlo off): project Ln/Tn ± S onto the fitted curve to get the De range.
# S = Ln/Tn error (with fit_error, in quadrature with the average deviation). NA if the curve saturates and the range cannot be found.
.interpolate_de_error <- function(detail, tab, opt) {
  rn <- tab$LxTx[1]
  s <- tab$LxTx.Error[1]

  if (opt$fit_error) {
    s <- sqrt(s^2 + detail$avg_dev^2)
  }

  d_max <- max(tab$Dose, na.rm = TRUE)
  lo <- .de_root(detail$predict_at, rn - s, d_max)
  hi <- .de_root(detail$predict_at, rn + s, d_max)

  list(lower = lo, upper = hi, error = (hi - lo) / 2, s = s)
}

# Standard error of a ratio (same formula as .se.ratio inside Luminescence analyse_SAR.CWOSL)
.se_ratio <- function(num, num_err, den, den_err) {
  num / den * sqrt((num_err / num)^2 + (den_err / den)^2)
}


# Runs SAR for one analysis unit (single-aliquot: POSITION, single-grain: POSITION+GRAIN)
# and extracts only the needed values. found is the return value of .position_records().
# opt is the result of .sar_options(). With detail = TRUE, also builds the on-screen detail (Lx/Tx table, fit coefficients).
.run_sar_one <- function(found, signal_integral, background_integral, opt = .sar_options(),
                         detail = FALSE) {

  # signal_integral/background_integral are c(start, end). analyse_SAR.CWOSL() takes "a vector
  # of the channels to integrate", so passing c(900, 1000) integrates only channels 900 and 1000.
  # Always pass the full start:end.
  sig_ch <- seq(signal_integral[1], signal_integral[2])
  bg_ch <- seq(background_integral[1], background_integral[2])

  obj <- found$obj
  if (opt$use_prev_bg) {
    obj <- .apply_prev_bg(obj, bg_ch)
  }

  # % of largest R: the name of the largest regeneration dose point (R1, R2 ...) differs per unit, so build the table first to find it.
  recup_ref <- "Natural"
  if (opt$recuperation_reference == "largest") {
    # If this pre-run consumed random numbers, the Monte Carlo errors below would depend on the option, so restore the RNG state.
    rng <- get0(".Random.seed", envir = globalenv(), inherits = FALSE)
    t0 <- try(get_RLum(analyse_SAR.CWOSL(obj, sig_ch, bg_ch, onlyLxTxTable = TRUE,
                                         plot = FALSE, verbose = FALSE), "LnLxTnTx.table"), silent = TRUE)
    if (!inherits(t0, "try-error") && !is.null(t0)) {
      reg <- t0[t0$Name != "Natural" & !t0$Repeated & t0$Dose > 0, , drop = FALSE]
      if (nrow(reg) > 0) recup_ref <- reg$Name[which.max(reg$Dose)]
    }
    if (!is.null(rng)) assign(".Random.seed", rng, envir = globalenv())
  }

  res <- analyse_SAR.CWOSL(
    object = obj,
    signal_integral = sig_ch,
    background_integral = bg_ch,
    rejection.criteria = list(
      recycling.ratio = opt$recycling_ratio,
      recuperation.rate = opt$recuperation_rate,
      palaeodose.error = opt$palaeodose_error,
      testdose.error = opt$testdose_error,
      exceed.max.regpoint = opt$exceed_max_regpoint,
      consider.uncertainties = opt$consider_uncertainties,
      recuperation_reference = recup_ref
    ),
    fit.method = opt$fit_method,
    fit.force_through_origin = opt$force_origin,
    fit.includingRepeatedRegPoints = opt$include_repeated,
    n.MC = opt$n_mc,
    sig0 = sqrt(2) * opt$measurement_error / 100,
    plot = FALSE,
    verbose = FALSE
  )

  if (is.null(res)) {
    stop("The SAR analysis returned no result.")
  }

  data <- get_RLum(res, "data")

  if (is.null(data) || nrow(data) == 0) {
    stop("The SAR result contains no De value.")
  }

  tab <- as.data.frame(get_RLum(res, "LnLxTnTx.table"))

  # Quality indicators arrive as Criteria/Value rows of the rejection.criteria table.
  rc <- try(as.data.frame(get_RLum(res, "rejection.criteria")), silent = TRUE)
  if (inherits(rc, "try-error") || is.null(rc)) {
    rc <- data.frame(Criteria = character(0), Value = numeric(0), Threshold = numeric(0), Status = character(0))
  }
  rc <- rc[, c("Criteria", "Value", "Threshold", "Status")]

  get_one <- function(col) {
    if (col %in% colnames(data)) data[[col]][1] else NA
  }

  de <- as.numeric(get_one("De"))
  de_error_mc <- as.numeric(get_one("De.Error"))
  de_error <- de_error_mc
  de_error_lower <- NA_real_
  de_error_upper <- NA_real_

  fd <- if (detail || opt$de_error == "interpolate" || opt$fit_weighting == "analyst") .fit_detail(tab, opt) else NULL

  # Analyst-style 1/σ^2 fit: recompute De and the Monte Carlo error from this fit.
  if (opt$fit_weighting == "analyst") {
    af <- try(.analyst_fit(tab, opt, if (is.null(fd)) NULL else fd$fit), silent = TRUE)
    if (inherits(af, "try-error")) {
      warning("Analyst-style fit failed: ", trimws(attr(af, "condition")$message))
      fd <- NULL
      de <- de_error_mc <- de_error <- NA_real_
    } else {
      fd <- af
      de <- af$de
      de_error_mc <- de_error <- af$de_error_mc
    }
  }

  # Analyst default error (Monte Carlo off).
  if (opt$de_error == "interpolate") {
    if (is.null(fd) || is.na(de)) {
      de_error <- NA_real_
    } else {
      ie <- .interpolate_de_error(fd, tab, opt)
      de_error <- ie$error
      de_error_lower <- ie$lower
      de_error_upper <- ie$upper
    }
  }

  # If De or its error was computed differently from Luminescence, re-judge the criteria that depend on De (Palaeodose error,
  # De > max. dose point) by the same rule (analyse_SAR.CWOSL).
  if (opt$fit_weighting == "analyst" || opt$de_error == "interpolate") {
    k <- which(rc$Criteria == "Palaeodose error")
    if (length(k) == 1) {
      rc$Value[k] <- de_error / de
      th <- rc$Threshold[k]
      rc$Status[k] <- if (is.na(th)) "OK" else if (isTRUE(rc$Value[k] <= th)) "OK" else "FAILED"
    }
    k <- which(rc$Criteria == "De > max. dose point")
    if (length(k) == 1) {
      rc$Value[k] <- de - if (opt$consider_uncertainties) de_error else 0
      th <- rc$Threshold[k]
      rc$Status[k] <- if (is.na(th)) "OK" else if (isTRUE(de <= th)) "OK" else "FAILED"
    }
  }

  # Tn signal more than 3 sigma above BG (test dose after the natural = first row of the table)
  if (opt$tn_3sigma) {
    tn_sigma <- tab$Net_TnTx[1] / sqrt(max(tab$TnTx.BG[1], 0))
    rc <- rbind(rc, data.frame(
      Criteria = "Tn > 3 sigma BG", Value = tn_sigma, Threshold = 3,
      Status = if (isTRUE(tn_sigma >= 3)) "OK" else "FAILED"
    ))
  }

  # Final verdict: rejected if any criterion row is FAILED. Without De, Luminescence's verdict (NA) stands.
  rc_status <- as.character(get_one("RC.Status"))
  if (is.na(de) && opt$fit_weighting == "analyst") {
    rc_status <- "FAILED"   # no De (intersection) from the 1/σ² fit, so it cannot be judged: rejected
  } else if (!is.na(rc_status)) {
    rc_status <- if (any(rc$Status == "FAILED")) "FAILED" else "OK"
  }

  # Screen ④: recycling ratio and recuperation (value ± error). The values used for judging (rc table) are adjusted by
  # the error when Use errors is on, so the raw ratios before adjustment are computed separately here for display.
  recycling <- NULL
  recuperation <- NULL
  if (detail) {
    rep_rows <- which(tab$Repeated)
    if (length(rep_rows) > 0) {
      prev_rows <- vapply(rep_rows, function(i) which(tab$Dose == tab$Dose[i] & !tab$Repeated)[1], integer(1))
      recycling <- data.frame(
        label = paste0(tab$Name[rep_rows], "/", tab$Name[prev_rows]),
        ratio = tab$LxTx[rep_rows] / tab$LxTx[prev_rows],
        error = .se_ratio(tab$LxTx[rep_rows], tab$LxTx.Error[rep_rows], tab$LxTx[prev_rows], tab$LxTx.Error[prev_rows])
      )
    }
    r0 <- which(tab$Name == "R0")
    ref <- which(tab$Name == recup_ref)
    if (length(r0) > 0 && length(ref) == 1) {
      recuperation <- data.frame(
        label = paste0(tab$Name[r0], "/", if (recup_ref == "Natural") "N" else recup_ref),
        percent = 100 * tab$LxTx[r0] / tab$LxTx[ref],
        error = 100 * .se_ratio(tab$LxTx[r0], tab$LxTx.Error[r0], tab$LxTx[ref], tab$LxTx.Error[ref])
      )
    }
  }

  pick_rc <- function(pattern) {
    hit <- grep(pattern, rc$Criteria, ignore.case = TRUE)
    if (length(hit) == 0) NA_real_ else as.numeric(rc$Value[hit[1]])
  }

  list(
    de = de,
    de_error = de_error,
    de_error_mc = de_error_mc,
    de_error_lower = de_error_lower,
    de_error_upper = de_error_upper,
    rc_status = rc_status,
    fit = as.character(get_one("Fit")),
    n_n = as.numeric(get_one("n_N")),
    recycling_ratio = pick_rc("Recycling ratio"),
    recuperation = pick_rc("Recuperation"),
    recuperation_reference = recup_ref,
    # Passing only two extracted indicators would drop the other criteria (testdose error, S/N, etc.).
    # Researchers need every row to see why a unit FAILED, so the whole table is passed.
    qc_criteria = as.character(rc$Criteria),
    qc_value = suppressWarnings(as.numeric(rc$Value)),
    qc_threshold = suppressWarnings(as.numeric(rc$Threshold)),
    qc_status = as.character(rc$Status),
    table = tab,
    fit_detail = fd,
    recycling = recycling,
    recuperation_detail = recuperation,

    res = res
  )
}


# Validates and converts the integral strings against the file's channel count (max NPOINTS).
.parse_integrals <- function(loaded, signal_integral, background_integral) {
  metadata <- loaded$metadata

  n_points <- if ("NPOINTS" %in% colnames(metadata)) {
    suppressWarnings(max(as.integer(metadata$NPOINTS), na.rm = TRUE))
  } else {
    NA_integer_
  }

  if (!is.finite(n_points)) {
    n_points <- NA_integer_
  }

  list(
    sig = .parse_integral(signal_integral, "Signal integral", n_points),
    bg = .parse_integral(background_integral, "Background integral", n_points)
  )
}

# The data to analyse for the mode. In single-aliquot mode a single-grain file is first
# passed through convert_SG2MG(), which sums the grain signals per disc (not a De average).
.mode_bin_data <- function(loaded, mode) {
  if (mode == "single_grain") {
    if (!loaded$single_grain) {
      stop(
        "single-grain mode is only possible for files with GRAIN numbers recorded. ",
        "This file is a single-aliquot measurement."
      )
    }

    return(loaded$bin_data)
  }

  if (loaded$single_grain) convert_SG2MG(loaded$bin_data) else loaded$bin_data
}

# Writes progress to a JSON file. The web layer (PHP) reads it to draw the progress bar.
# It writes to a temp file and renames it, so a reader never sees a half-written file.
.write_progress <- function(progress_file, done, total) {
  if (is.null(progress_file)) {
    return(invisible(NULL))
  }

  tmp <- paste0(progress_file, ".tmp")
  writeLines(sprintf('{"done": %d, "total": %d}', as.integer(done), as.integer(total)), tmp)
  file.rename(tmp, progress_file)

  invisible(NULL)
}


# Runs SAR in batch for the chosen POSITIONs.
#
# mode:
#   "single_aliquot"  one De per disc (POSITION). A single-grain file is first passed through
#                     convert_SG2MG(), which sums the grain signals per disc (not a De average).
#   "single_grain"    one De per grain (POSITION+GRAIN). Only for files with GRAIN numbers.
#
#   One failing unit does not stop the whole run.
#   A De distribution needs many De values; throwing away the good results because one
#   unit failed to fit would make the analysis impossible.
#   Failed units are collected with their reasons and returned so the UI can show them.
#
# With progress_file, {"done": i, "total": n} is written after each unit.
#
# seed: analyse_SAR.CWOSL() estimates the De error by Monte Carlo, and the QC "Palaeodose error"
# criterion judges by that error. Unseeded, a borderline grain flips between pass and fail on
# the same input (measured: 1 of 49 grains flipped with the seed). Every unit gets the same
# seed, so a verdict is reproducible regardless of which other units were selected; it is stamped on the result.
run_sar_analysis <- function(path, positions, signal_integral, background_integral,
                             mode = "single_aliquot",
                             progress_file = NULL, seed = 1L, options = NULL) {
  loaded <- load_bin_data(path)
  opt <- .sar_options(options)

  mode <- match.arg(mode, c("single_aliquot", "single_grain"))

  if (is.null(positions) || length(positions) == 0) {
    stop("No POSITION was selected for analysis.")
  }

  positions <- sort(unique(as.integer(positions)))

  unknown <- setdiff(positions, loaded$positions)

  if (length(unknown) > 0) {
    stop(
      paste0(
        "POSITION not in the file: ",
        paste(unknown, collapse = ", ")
      )
    )
  }

  integrals <- .parse_integrals(loaded, signal_integral, background_integral)
  sig <- integrals$sig
  bg <- integrals$bg


  # ------------------------------------------------------------
  # Build the analysis units
  # ------------------------------------------------------------
  bin_data <- .mode_bin_data(loaded, mode)

  if (mode == "single_grain") {
    keep <- loaded$grain_position %in% positions
    unit_pos <- loaded$grain_position[keep]
    unit_grain <- loaded$grain[keep]
  } else {
    unit_pos <- positions
    unit_grain <- rep(NA_integer_, length(positions))
  }

  n_units <- length(unit_pos)

  ok_position <- integer(0)
  ok_grain <- integer(0)
  ok_de <- numeric(0)
  ok_de_error <- numeric(0)
  ok_de_error_mc <- numeric(0)
  ok_rc_status <- character(0)
  ok_fit <- character(0)
  ok_n_n <- numeric(0)
  ok_recycling <- numeric(0)
  ok_recuperation <- numeric(0)
  ok_warning <- character(0)

  # The QC table has several rows per unit, so it is stacked long with position/grain columns.
  qc_position <- integer(0)
  qc_grain <- integer(0)
  qc_criteria <- character(0)
  qc_value <- numeric(0)
  qc_threshold <- numeric(0)
  qc_status <- character(0)

  failed_position <- integer(0)
  failed_grain <- integer(0)
  failed_reason <- character(0)

  .write_progress(progress_file, 0L, n_units)

  for (i in seq_len(n_units)) {
    pos <- unit_pos[i]
    grain <- unit_grain[i]

    # Warnings are only printed to the console and lost, so they are collected per unit into the result.
    # (The integral format error also showed up only as a warning.)
    unit_warnings <- character(0)

    set.seed(seed)
    one <- try(
      withCallingHandlers(
        .run_sar_one(
          .position_records(bin_data, pos, if (is.na(grain)) NULL else grain),
          sig, bg, opt
        ),
        warning = function(w) {
          unit_warnings <<- c(unit_warnings, conditionMessage(w))
          invokeRestart("muffleWarning")
        }
      ),
      silent = TRUE
    )

    .write_progress(progress_file, i, n_units)

    if (inherits(one, "try-error")) {
      failed_position <- c(failed_position, pos)
      failed_grain <- c(failed_grain, grain)
      failed_reason <- c(
        failed_reason,
        trimws(as.character(attr(one, "condition")$message))
      )

      next
    }

    ok_position <- c(ok_position, pos)
    ok_grain <- c(ok_grain, grain)
    ok_de <- c(ok_de, one$de)
    ok_de_error <- c(ok_de_error, one$de_error)
    ok_de_error_mc <- c(ok_de_error_mc, one$de_error_mc)
    ok_rc_status <- c(ok_rc_status, one$rc_status)
    ok_fit <- c(ok_fit, one$fit)
    ok_n_n <- c(ok_n_n, one$n_n)
    ok_recycling <- c(ok_recycling, one$recycling_ratio)
    ok_recuperation <- c(ok_recuperation, one$recuperation)
    ok_warning <- c(ok_warning, paste(unique(unit_warnings), collapse = " | "))

    n_rows <- length(one$qc_criteria)

    if (n_rows > 0) {
      qc_position <- c(qc_position, rep(pos, n_rows))
      qc_grain <- c(qc_grain, rep(grain, n_rows))
      qc_criteria <- c(qc_criteria, one$qc_criteria)
      qc_value <- c(qc_value, one$qc_value)
      qc_threshold <- c(qc_threshold, one$qc_threshold)
      qc_status <- c(qc_status, one$qc_status)
    }
  }

  if (length(ok_position) == 0) {
    stop(
      paste0(
        "All ", n_units, " selected analysis units failed SAR analysis. ",
        "First reason: ",
        if (length(failed_reason) > 0) failed_reason[1] else "(no reason)"
      )
    )
  }

  # Per-disc summary: number of analysis units (grains for single-grain) and number passing QC.
  disc <- sort(unique(unit_pos))
  disc_n_units <- as.integer(table(factor(unit_pos, levels = disc)))
  disc_n_accepted <- as.integer(table(factor(ok_position[ok_rc_status == "OK"], levels = disc)))

  list(
    mode = mode,
    seed = as.integer(seed),
    options = opt,
    signal_integral = as.integer(sig),
    background_integral = as.integer(bg),

    n_requested = as.integer(n_units),
    n_success = as.integer(length(ok_position)),
    n_failed = as.integer(length(failed_position)),

    position = as.integer(ok_position),
    grain = as.integer(ok_grain),
    de = as.numeric(ok_de),
    de_error = as.numeric(ok_de_error),
    de_error_mc = as.numeric(ok_de_error_mc),
    rc_status = as.character(ok_rc_status),
    fit = as.character(ok_fit),
    n_n = as.numeric(ok_n_n),
    recycling_ratio = as.numeric(ok_recycling),
    recuperation = as.numeric(ok_recuperation),
    warning = as.character(ok_warning),

    qc_position = as.integer(qc_position),
    qc_grain = as.integer(qc_grain),
    qc_criteria = as.character(qc_criteria),
    qc_value = as.numeric(qc_value),
    qc_threshold = as.numeric(qc_threshold),
    qc_status = as.character(qc_status),

    failed_position = as.integer(failed_position),
    failed_grain = as.integer(failed_grain),
    failed_reason = as.character(failed_reason),

    disc_position = as.integer(disc),
    disc_n_units = disc_n_units,
    disc_n_accepted = disc_n_accepted
  )
}


# Returns one unit's dose-response curve and SAR detail (Analyst screen ③ Lx/Tx table, ④ fit result).
# Computed with the same data, seed and options as run_sar_analysis(), so De matches the table.
#
# points: SAR measurement points. Natural (natural signal), R1.. (regeneration doses), Repeated=TRUE (recycling point),
#         Dose-0 regeneration point (recuperation). The dose unit is the file's IRR_TIME as is (seconds for now).
#         signal/bg/test_signal/test_bg are the Analyst table's columns (background scaled to the signal channel count).
#         used = points used in the curve fit, fitted = the curve value at that dose.
# curve : curve computed on a grid from the unrounded fit object (from Luminescence's Formula if there is no fit object).
# fit   : fit coefficients ± standard errors, average deviation (Duller 2007 eq. 7), reduced chi^2.
get_dose_response <- function(path, pos, signal_integral, background_integral,
                              grain = NULL, mode = "single_aliquot", seed = 1L,
                              n_curve = 100L, options = NULL) {
  loaded <- load_bin_data(path)
  mode <- match.arg(mode, c("single_aliquot", "single_grain"))
  opt <- .sar_options(options)
  integrals <- .parse_integrals(loaded, signal_integral, background_integral)
  bin_data <- .mode_bin_data(loaded, mode)

  if (mode == "single_grain" && is.null(grain)) {
    stop("A GRAIN must be given in single-grain mode.")
  }

  if (mode == "single_aliquot") {
    grain <- NULL
  }

  set.seed(seed)
  one <- .run_sar_one(.position_records(bin_data, pos, grain), integrals$sig, integrals$bg, opt, detail = TRUE)

  tab <- one$table
  fd <- one$fit_detail
  formula <- one$res@data$Formula

  curve_x <- numeric(0)
  curve_y <- numeric(0)

  if (length(tab$Dose) > 0) {
    x_max <- max(c(tab$Dose, one$de), na.rm = TRUE) * 1.1
    x <- seq(0, x_max, length.out = n_curve)
    y <- if (!is.null(fd)) {
      try(fd$predict_at(x), silent = TRUE)
    } else if (is.expression(formula)) {
      try(eval(formula[[1]], list(x = x)), silent = TRUE)
    } else {
      NULL
    }

    if (!is.null(y) && !inherits(y, "try-error") && length(y) == length(x)) {
      curve_x <- x
      curve_y <- as.numeric(y)
    }
  }

  n_rows <- nrow(tab)

  list(
    position = as.integer(pos),
    grain = if (is.null(grain)) NA_integer_ else as.integer(grain),
    mode = mode,
    seed = as.integer(seed),
    options = opt,
    signal_integral = as.integer(integrals$sig),
    background_integral = as.integer(integrals$bg),
    de = one$de,
    de_error = one$de_error,
    de_error_mc = one$de_error_mc,
    de_error_lower = one$de_error_lower,
    de_error_upper = one$de_error_upper,
    rc_status = one$rc_status,
    fit = one$fit,
    formula = if (is.expression(formula)) paste(deparse(formula[[1]]), collapse = "") else NA_character_,
    points = data.frame(
      name = as.character(tab$Name),
      dose = as.numeric(tab$Dose),
      signal = as.numeric(tab$LnLx),
      bg = as.numeric(tab$LnLx.BG),
      test_signal = as.numeric(tab$TnTx),
      test_bg = as.numeric(tab$TnTx.BG),
      lxtx = as.numeric(tab$LxTx),
      lxtx_error = as.numeric(tab$LxTx.Error),
      repeated = as.logical(tab$Repeated),
      used = if (is.null(fd)) rep(NA, n_rows) else fd$used,
      fitted = if (is.null(fd)) rep(NA_real_, n_rows) else fd$fitted
    ),
    fit_detail = if (is.null(fd)) NULL else list(
      params = data.frame(name = fd$param, estimate = fd$estimate, std_error = fd$std_error),
      avg_dev = fd$avg_dev,
      reduced_chi2 = fd$reduced_chi2
    ),
    recycling = one$recycling,
    recuperation = one$recuperation_detail,
    recuperation_reference = one$recuperation_reference,
    qc = data.frame(criteria = one$qc_criteria, value = one$qc_value,
                    threshold = one$qc_threshold, status = one$qc_status),
    curve_x = curve_x,
    curve_y = curve_y
  )
}
