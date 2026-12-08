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

# ---- next BIS release, from the release calendar -----------------------------------------
# The feed at data.bis.org/feed.xml is a calendar of publication dates, not a data signal:
# the update workflow still downloads and hashes the data before rebuilding. The date shown
# is the first release in the calendar after the build, so the page cannot promise a release
# whose data it has not fetched. `updates.cadence_days` is only the fallback when the feed
# and its cache are both unreadable.
BIS_FEED_URL <- "https://data.bis.org/feed.xml"
BIS_FEED_TOPIC <- "XRU"          # WS_XRU, the only BIS dataflow this site reads
BIS_RELEASE_HOUR <- 10           # GMT, the pubDate time of every XRU release
BIS_CALENDAR_DAYS <- 7           # refresh the cached calendar after this many days

bis_calendar_path <- function() file.path(dirname(err_db_path()), "bis_calendar.json")

# Download the feed as text; a short timeout keeps an unreachable host from stalling a render.
bis_feed_text <- function(url = BIS_FEED_URL, timeout = 10) {
  old <- options(timeout = timeout)
  on.exit(options(old), add = TRUE)
  paste(readLines(url, warn = FALSE), collapse = "\n")
}

# One pubDate ("Thu, 10 Dec 2026 10:00:00 GMT") as UTC, parsed without locale-dependent names.
bis_pubdate <- function(x) {
  m <- regmatches(x, regexec("([0-9]{2}) ([A-Za-z]{3}) ([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2})", x))[[1]]
  if (length(m) < 7) return(as.POSIXct(NA, tz = "UTC"))
  mon <- match(tolower(m[3]), tolower(month.abb))
  if (is.na(mon)) return(as.POSIXct(NA, tz = "UTC"))
  as.POSIXct(sprintf("%s-%02d-%s %s:%s:%s", m[4], mon, m[2], m[5], m[6], m[7]), tz = "UTC")
}

# Release dates for the site's dataflow, oldest first. Items for other BIS topics are dropped.
bis_feed_releases <- function(text) {
  items <- regmatches(text, gregexpr("(?s)<item>.*?</item>", text, perl = TRUE))[[1]]
  items <- items[grepl(paste0("/topics/", BIS_FEED_TOPIC), items, fixed = TRUE)]
  if (!length(items)) return(as.Date(character()))
  stamps <- sub(".*<pubDate>([^<]+)</pubDate>.*", "\\1", items)
  parsed <- do.call(c, lapply(stamps, bis_pubdate))
  as.Date(sort(unique(parsed[!is.na(parsed)])), tz = "UTC")
}

# Read the cached calendar; NULL when there is none or it is unreadable.
bis_calendar_read <- function(path = bis_calendar_path()) {
  if (!file.exists(path)) return(NULL)
  tryCatch(jsonlite::fromJSON(path), error = function(e) NULL)
}

# Cache the dates so a full render fetches the feed once, not once per page.
bis_calendar_write <- function(dates, path = bis_calendar_path()) {
  dir.create(dirname(path), showWarnings = FALSE, recursive = TRUE)
  obj <- list(fetched_at = format(Sys.Date()), url = BIS_FEED_URL, topic = BIS_FEED_TOPIC,
              releases = format(sort(unique(dates))))
  tmp <- paste0(path, ".tmp")
  writeLines(jsonlite::toJSON(obj, auto_unbox = TRUE, pretty = TRUE), tmp)
  file.rename(tmp, path)
}

# Known release dates: the feed when the cache is stale, otherwise the cache, with the cache
# as the last resort when the download fails.
bis_calendar <- function(refresh = FALSE) {
  cache <- bis_calendar_read()
  cached <- if (is.null(cache) || is.null(cache$releases)) as.Date(character()) else as.Date(cache$releases)
  age <- if (is.null(cache) || is.null(cache$fetched_at)) Inf else as.numeric(Sys.Date() - as.Date(cache$fetched_at))
  if (!refresh && is.finite(age) && age < BIS_CALENDAR_DAYS && length(cached)) return(cached)
  text <- tryCatch(bis_feed_text(), error = function(e) NULL)
  fresh <- if (is.null(text)) as.Date(character()) else tryCatch(bis_feed_releases(text), error = function(e) as.Date(character()))
  if (length(fresh)) {
    try(bis_calendar_write(fresh), silent = TRUE)
    return(fresh)
  }
  cached
}

# First release published after the build: the next date the site can honestly promise.
bis_next_release <- function(built_at, releases = bis_calendar()) {
  if (!length(releases)) return(as.Date(NA))
  built <- as.POSIXct(gsub("T", " ", substr(as.character(built_at[1]), 1, 19)), tz = "UTC")
  if (is.na(built)) return(as.Date(NA))
  published <- as.POSIXct(paste(format(releases), sprintf("%02d:00:00", BIS_RELEASE_HOUR)), tz = "UTC")
  upcoming <- releases[!is.na(published) & published > built]
  if (!length(upcoming)) return(as.Date(NA))
  min(upcoming)
}

next_update_date <- function(con, build) {
  from_calendar <- tryCatch(bis_next_release(build$built_at), error = function(e) as.Date(NA))
  if (!is.na(from_calendar)) return(from_calendar)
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
