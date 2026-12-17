# Exchange rate regimes

A Quarto website that dates the de facto exchange rate regimes of emerging-market and
developing-economy currencies and watches, week by week, for the next change. Computation is
in Julia; the pages only read the results. The dating uses
[FXRegime.jl](https://github.com/xKDR/FXRegime.jl), a Julia port of the R package `fxregime`
that returns the same break dates and coefficients and is much faster.

- Site: https://xkdr.github.io/fx-regimes/
- Repository: https://github.com/xKDR/fx-regimes

## Building the site

The site is rebuilt automatically. `.github/workflows/update.yml` asks BIS once a week whether
the data changed and stops without touching the site when they did not. A push to `main` that
changes the site sources instead runs `.github/workflows/site.yml`, which restores the existing
database, renders and deploys without polling BIS. `.github/workflows/watch.yml` runs daily and opens an issue
when the newest data on the site are more than 16 days old, so a stalled update does not go unnoticed. The commands below are for a local build or
a manual rebuild; the scheduled update does not run on a developer's machine.

Two commands, run from the repository root:

```sh
julia --project=julia julia/build.jl     # fetch BIS data, date, filter, log, feeds, pages
quarto render                            # render the site from the database
```

The first command needs Julia 1.12 and, the first time, an internet connection to install the
packages listed in `julia/Project.toml` (`FXRegime.jl` is installed from GitHub). It downloads
the BIS series it does not already have from today into `data/raw/bis/` (`--refresh-data`
forces a download, `--offline` never downloads), dates the regimes of every currency in
`config.yml`, runs the online filter, the variance detector and the daily rolling-window alarm (its thresholds are
simulated once per history and cached in the database; the first build after a change of the dating or
of the `rolling` settings takes a few minutes longer), logs alerts, statuses and
revisions, writes the two Atom feeds under `feeds/`, one `index.qmd` per country under
`countries/` and the sidebar. It takes about half a minute on one thread;
`JULIA_NUM_THREADS=auto` spreads the countries over the cores. The raw BIS CSVs are downloaded
by the build and are not committed.

The second command needs R with the packages the pages load, pinned in `renv.lock`. Restore
them once with `Rscript -e 'renv::restore()'`. The pages compute nothing: every figure, table
and sentence is a query against the database.

To check for new BIS data without building, run
`julia --project=julia julia/check_bis.jl` (add `--full` to download everything and compare the
fingerprint, `--force` to report a change regardless).

## Where things are

- `config.yml`: the only file to edit. Countries (BIS reference area, ISO3, currency, name,
  region), the `map` block for countries shown on the home-page map but not analysed, the
  regression and dating settings, the filter's fixed prior and the alert, variance and status
  rules.
- `data/err.sqlite`: the database, not committed. Its schema and invariants are in
  `docs/DATABASE.md`. The online filter output and the alerts are append-only; every build's
  dating and status are kept.
- `data/bis_state.json`: the fingerprint of the BIS data used by the last successful build.
  The scheduled update compares new downloads against it.
- `julia/`: `build.jl` (the entry point), `check_bis.jl` (the change gate), `common.jl`
  (configuration, BIS download, data set, dating table, database layer), `bocpd.jl` and
  `variance.jl` (the filter and the variance detector, copied verbatim from the research lab),
  `export.jl` and `reproduce.jl`.
- `R/db.R` and `R/plots.R`: the queries and the charts used by the pages.
- `templates/country.qmd.tpl`: the country page, filled in by the build.
- `feeds/alerts.xml`, `feeds/revisions.xml`: written by the build from the `alerts` and
  `revisions` tables.

## Home-page map

The map colours the analysed emerging-market currencies by status. It also shows three classes
of countries that are not analysed, defined in the `map` block of `config.yml`:

- **Anchor currency**: the countries that issue the four currencies in the basket regression
  (USD, JPY, EUR, GBP). Euro-area members are listed individually.
- **Numeraire**: New Zealand, issuer of the NZD against which every return is measured.
- **Developed, not analysed**: developed economies for which the BIS publishes a daily rate
  but which are outside the emerging-market sample.

The build writes these rows to the `map_countries` table; the map and its legend read them from
there. A country in the `map` block should not also appear in `countries`. The extra countries
carry a hover note and do not link to a country page.

## Country pages

A country page opens with the level of the currency against the US dollar, with the dated
breaks as dashed lines and their dates as rotated labels. A date label that would collide with
a more recent one at the current chart width is hidden, so the labels stay readable on narrow
screens; widening the chart brings the hidden labels back. The dated-regime table shows each
regime's span as readable dates, its number of weekly observations, the R² of the segment
regression, the intercept and basket weights, and the residual standard error (RSE). RSE is the
square root of the residual variance, in percentage points per week, and is easier to read than
the variance itself.

Below the table, two step charts show R² and RSE for every dated regime. The light dashed
vertical lines in both charts, and in the basket-weight chart, are the dated breaks between
regimes. The table and its CSV download use the same labels (`Regime`, `Observations`, `R²`,
`Intercept`, `RSE`); the raw data exports keep the machine-readable `variance` column.

## Downloads

Every page carries the same toolbar: `Data through`, `Updated`, `Next update`, and two
buttons. `Next update` is the first BIS release in its
[release calendar](https://data.bis.org/feed.xml) after the build, so it names the next date
BIS should publish, not a fixed interval; `updates.cadence_days` in `config.yml` is only the
fallback when the calendar cannot be read. On the front page the packages cover all countries;
on a country page they cover that country only. `Download dataset` gives a zip of CSVs and a
manifest. `Download code` gives a self-contained zip with that country's inputs, settings,
reproduction script and expected outputs. The zips are written next to the page at render time
and are not committed.

## Exporting

`julia --project=julia julia/export.jl` writes every table to CSV under `data/export/`
(`julia/export.jl online alerts` for a subset). `julia --project=julia julia/reproduce.jl INR`
reproduces one currency's dating and filter from the stored returns and writes the two tables
to `data/export/`. The country pages also offer their dated-regime table and filter output as
CSV, written next to the page at render time.

## Automated updates

`.github/workflows/update.yml` runs once a week, on Thursday at 10:10 UTC, ten minutes after
the BIS release that day (BIS publishes the bilateral exchange rates on Thursdays, 10:00 GMT),
and can be started by hand from the Actions tab. It first calls `julia/check_bis.jl`:

- It downloads every series and compares a SHA-256 hash of all `(area, date, value)` rows with
  `data/bis_state.json`. The hash catches both new observations and revisions to older ones,
  which a date probe cannot see. A run with nothing new ends in a couple of minutes without
  touching the site.
- If the hash changed, the workflow rebuilds the database and the pages, deploys, and only then
  saves the new state and commits the regenerated country pages and feeds back to `main`.

The toolbar's `Next update` comes from BIS's release calendar, not from the run schedule. The
pages read `https://data.bis.org/feed.xml` (cached in `data/bis_calendar.json`) and show the
first release published after the build, so the label tracks the actual publication dates —
including the occasional Wednesday, such as 23 December — without claiming a release whose
data the site has not fetched. The feed does not trigger the workflow: only the hash check can
see whether the data changed.

`data/err.sqlite` is not in git. The workflow restores it from the Actions cache and, when the
cache is empty, from `err.sqlite.gz` attached to the `state` release. It refuses to build
without it: a fresh database would silently lose the online history, the alerts and the
revisions feed. A failed render rolls the database back to its copy from the start of the run.

The release asset is the durable copy. If both the cache and the asset are lost, restore an
older `err.sqlite` before re-enabling the schedule.

To be told when the workflow stops running, create a check at healthchecks.io and store its
ping URL as the repository secret `HEALTHCHECK_URL`. The workflow pings it after every
successful run, including weeks with no new data; set the check's period to 8 days, because the
pings are a week apart. A missing ping sends an email. Failures also open or update a GitHub
issue titled "Scheduled update failed".

## Publishing

The site is deployed from the workflow with GitHub's Pages artifact deployment, so nothing is
pushed to `gh-pages` and `_site/` is not committed. Two workflows publish, and they share a
concurrency group so they never deploy over each other:

- `site.yml` runs on a push to `main` that changes the site sources. It restores
  `data/err.sqlite` from the `state` release, renders and deploys. It skips pushes from the
  Actions bot, because `update.yml` has already deployed those generated files.
- `update.yml` owns data changes: it polls BIS, rebuilds the database in Julia, renders,
  deploys, and only then commits the regenerated files. To force a deploy by hand, run it with
  `force` enabled.

The deployed address is set in two places, and both must agree with the Pages URL:
`site_url` in `config.yml` (absolute links in the feeds) and `site-url` in `_quarto.yml`
(the sitemap and canonical links).

## Licence

The code is released under the MIT Licence; see `LICENSE`. The site's text, tables
and figures are released under CC BY 4.0; see `LICENSE-CONTENT.md`. The BIS series
used to build the site remain subject to the [BIS terms of
use](https://data.bis.org/help/legal).

## Citing

Citation metadata is in `CITATION.cff`, which GitHub shows as a "Cite this
repository" button. The same citation appears on the About page. If you publish
work that uses these regimes, cite the site as:

> XKDR Forum. 2026. *Exchange rate regimes*. https://xkdr.github.io/fx-regimes/.

## Notifications

`.github/workflows/notify.yml` emails the newest entries of both feeds when started by hand;
see the comments in that file for the secrets it needs.

## Email sign-up

The site is static, so subscriber addresses are held by a newsletter service that turns each feed into email. The default is Buttondown: create one newsletter for alerts and one for revisions, set each newsletter's RSS-to-email source to the corresponding feed address (`<site_url>/feeds/alerts.xml`, `<site_url>/feeds/revisions.xml`), and enter the two newsletter usernames under `subscribe:` in `config.yml`. The subscribe page then shows a sign-up form for each; while the usernames are empty it shows the feed addresses only. The GitHub workflow `notify.yml` remains as a manual fallback that emails the newest entries to a fixed list.
