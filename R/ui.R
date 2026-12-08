# ---------------------------------------------------------------------------
# ui.R : shared page chrome. The page toolbar gives every page the same
# update dates and the same two download actions; only the scope changes.
# Sourced after db.R, which supplies latest_build(), status_all(), etc.
# ---------------------------------------------------------------------------

html_escape <- function(x) {
  x <- gsub("&", "&amp;", x, fixed = TRUE)
  x <- gsub("<", "&lt;", x, fixed = TRUE)
  gsub(">", "&gt;", x, fixed = TRUE)
}

fmt_day <- function(x) {
  if (is.null(x) || !length(x) || all(is.na(x))) return("n/a")
  d <- as.Date(substr(as.character(x[1]), 1, 10))
  if (is.na(d)) return("n/a")
  trimws(format(d, "%e %b %Y"))
}

cadence_days <- function(con, build_id) {
  v <- tryCatch(setting(con, build_id, "updates.cadence_days"), error = function(e) NULL)
  if (is.null(v) || !length(v) || is.na(v)) 14L else as.integer(v)
}

next_update_date <- function(con, build) {
  as.Date(substr(build$built_at[1], 1, 10)) + cadence_days(con, build$build_id)
}

icon_code <- '<span class="page-toolbar-icon" aria-hidden="true">&lt;/&gt;</span>'
icon_download <- '<span class="page-toolbar-icon" aria-hidden="true">&#8595;</span>'

# The landing-page hero card: the headline counts, in the XKDR stats layout.
hero_stats <- function(st, build, n_new, n_var, n_likely) {
  row <- function(value, label, small = FALSE) {
    sprintf('<div class="stat"><b%s>%s</b><span>%s</span></div>',
            if (small) ' class="sm"' else '', value, label)
  }
  paste0(
    '<div class="stats">',
    row(nrow(st), "currencies analysed"),
    row(n_new, "new regime"),
    row(n_var, "variance change"),
    row(n_likely, "change likely"),
    row(fmt_day(build$data_end), "data through", small = TRUE),
    '</div>'
  )
}

# iso3 = NULL gives the global toolbar; otherwise the country toolbar.
page_toolbar <- function(con, build, iso3 = NULL) {
  updated <- fmt_day(build$built_at)
  next_txt <- fmt_day(next_update_date(con, build))

  if (is.null(iso3)) {
    st <- status_all(con, build$build_id)
    scope <- sprintf("All countries · %d currencies", nrow(st))
    data_through <- fmt_day(build$data_end)
    code_file <- "err_code.zip"
    data_file <- "err_data.zip"
    ccy <- ""
  } else {
    ctry <- country_row(con, iso3)
    st <- status_all(con, build$build_id)
    st <- st[st$iso3 == iso3, , drop = FALSE]
    # The page title already carries the country, so no scope line here; the
    # currency code opens the dates row instead.
    scope <- ""
    ccy <- ctry$ccy[1]
    data_through <- if (nrow(st)) fmt_day(st$last_obs[1]) else fmt_day(build$data_end)
    if (nrow(st) && st$status[1] == "Data ended") next_txt <- "Not monitored"
    code_file <- paste0(iso3, "_code.zip")
    data_file <- paste0(iso3, "_data.zip")
  }
  scope_html <- if (nzchar(scope)) sprintf('<div class="page-toolbar-scope">%s</div>', html_escape(scope)) else ""
  ccy_html <- if (nzchar(ccy)) sprintf('<span class="page-toolbar-ccy">%s</span> · ', html_escape(ccy)) else ""

  sprintf(
    paste0(
      '<div class="page-toolbar">',
      '%s',
      '<div class="page-toolbar-row">',
      '<div class="page-toolbar-dates">',
      '<span>%s<span class="page-toolbar-label">Data through</span> %s</span>',
      '<span><span class="page-toolbar-label">Updated</span> %s</span>',
      '<span><span class="page-toolbar-label">Next update</span> %s</span>',
      '</div>',
      '<div class="page-toolbar-actions">',
      '<a class="btn btn-outline-secondary btn-sm" href="%s" download>%s Download code</a>',
      '<a class="btn btn-outline-secondary btn-sm" href="%s" download>%s Download dataset</a>',
      '</div>',
      '</div>',
      '</div>'
    ),
    scope_html, ccy_html, data_through, updated, next_txt,
    code_file, icon_code, data_file, icon_download
  )
}
