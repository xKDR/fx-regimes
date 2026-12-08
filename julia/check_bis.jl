#!/usr/bin/env julia
# =============================================================================
# check_bis.jl : decide whether BIS has released anything new since the last build.
#
#   julia --project=julia julia/check_bis.jl           probe, then download only if needed
#   julia --project=julia julia/check_bis.jl --full    download everything and compare hashes
#   julia --project=julia julia/check_bis.jl --force   download and report changed=true
#
# The cheap probe asks BIS for the latest observation of every series in one request.
# If a configured area has a newer date than data/bis_state.json records, the full
# download runs and a canonical hash of (area, date, value) is compared. The hash also
# catches revisions to older observations, which the probe cannot see; the scheduled
# workflow therefore forces a full check once a week.
#
# The downloaded CSVs are left in data/raw/bis/, so `build.jl --offline` reuses them.
# data/bis_state.json is written only when the hash changes. The workflow commits it
# after a successful deploy, so a failed run leaves the previous state in place.
#
# Outputs (when GITHUB_OUTPUT is set): changed, max_date, sha, n_observations.
# =============================================================================
include(joinpath(@__DIR__, "common.jl"))

const STATE_PATH = joinpath(ROOT, "data", "bis_state.json")
const PROBE_URL = "https://stats.bis.org/api/v2/data/dataflow/BIS/WS_XRU/1.0/D...A?format=csv&lastNObservations=1"

flags = filter(a -> startswith(a, "--"), ARGS)
force = "--force" in flags
full = "--full" in flags

"Every BIS reference area the build reads: the country areas and the anchor currencies."
function configured_areas(cfg)
    ct = country_table(cfg)
    sort(unique(vcat(ct.iso2, collect(values(cfg["anchor_areas"])))))
end

function read_state()
    isfile(STATE_PATH) || return nothing
    try
        JSON3.read(read(STATE_PATH, String), Dict{String,Any})
    catch e
        println("ignoring unreadable $(basename(STATE_PATH)): ", sprint(showerror, e))
        nothing
    end
end

"Last observation date per area, as recorded by the previous successful build."
function state_latest(state)
    Dict{String,String}(string(k) => string(v) for (k, v) in state["latest"])
end

"Latest observation date per area, from one small request covering every series."
function probe(areas)
    try
        r = HTTP.get(PROBE_URL; connect_timeout = 30, readtimeout = 120, status_exception = false, retry = false)
        r.status == 200 && length(r.body) > 0 || (println("probe: HTTP $(r.status)"); return nothing)
        d = CSV.read(IOBuffer(r.body), DataFrame; select = ["REF_AREA", "TIME_PERIOD"], types = String)
        out = Dict{String,String}()
        for row in eachrow(d)
            (ismissing(row.REF_AREA) || ismissing(row.TIME_PERIOD)) && continue
            a = row.REF_AREA
            a in areas || continue
            (!haskey(out, a) || row.TIME_PERIOD > out[a]) && (out[a] = row.TIME_PERIOD)
        end
        isempty(out) && (println("probe returned no configured areas"); return nothing)
        out
    catch e
        println("probe failed: ", sprint(showerror, e))
        nothing
    end
end

"Download every series and reduce it to a hash of the canonical (area, date, value) rows."
function full_check(cfg, areas)
    panel = bis_panel(cfg, areas; refresh = true)
    io = IOBuffer(); n = 0; newest = Date(0)
    for a in sort(collect(keys(panel)))
        for r in eachrow(panel[a])
            println(io, a, '\t', r.date, '\t', string(r.value))
            n += 1
            r.date > newest && (newest = r.date)
        end
    end
    latest = Dict(a => string(maximum(panel[a].date)) for a in keys(panel) if nrow(panel[a]) > 0)
    (sha = bytes2hex(sha256(take!(io))), n = n, max_date = newest, latest = latest)
end

function write_state!(fp)
    mkpath(dirname(STATE_PATH))
    state = Dict("checked_at" => string(today()), "max_date" => string(fp.max_date),
                 "n_observations" => fp.n, "sha256" => fp.sha, "latest" => fp.latest)
    io = IOBuffer()
    JSON3.pretty(io, state)
    write(STATE_PATH, String(take!(io)) * "\n")
    println("wrote ", relpath(STATE_PATH, ROOT))
end

function report(changed, max_date, sha, n)
    summary = """
    ### BIS check

    | | |
    |---|---|
    | changed | `$(changed)` |
    | data through | `$(max_date)` |
    | observations | `$(n)` |
    | fingerprint | `$(sha[1:min(end, 16)])` |
    """
    print(summary)
    summary_path = get(ENV, "GITHUB_STEP_SUMMARY", "")
    isempty(summary_path) || open(io -> print(io, summary), summary_path, "a")
    out = get(ENV, "GITHUB_OUTPUT", "")
    isempty(out) && return
    open(out, "a") do io
        println(io, "changed=", changed)
        println(io, "max_date=", max_date)
        println(io, "sha=", sha)
        println(io, "n_observations=", n)
    end
end

cfg = load_config()
areas = configured_areas(cfg)
state = read_state()

if force || full || state === nothing
    reason = force ? "--force" : full ? "--full" : "no state file"
    println("Full check ($reason)")
    fp = full_check(cfg, areas)
    changed = force || state === nothing || string(fp.sha) != string(get(state, "sha256", ""))
    changed && write_state!(fp)
    report(changed, fp.max_date, fp.sha, fp.n)
else
    old = state_latest(state)
    now = probe(Set(areas))
    if now === nothing
        println("Probe unavailable; falling back to a full check")
        fp = full_check(cfg, areas)
        changed = fp.sha != string(get(state, "sha256", ""))
        changed && write_state!(fp)
        report(changed, fp.max_date, fp.sha, fp.n)
    elseif now != old
        println("Probe found a change: ", join(["$a $(old[a]) -> $(now[a])" for a in sort(collect(union(keys(old), keys(now)))) if get(old, a, "") != get(now, a, "")], "; "))
        fp = full_check(cfg, areas)
        changed = fp.sha != string(get(state, "sha256", ""))
        changed && write_state!(fp)
        report(changed, fp.max_date, fp.sha, fp.n)
    else
        println("Probe found no change; data through ", maximum(values(now)))
        report(false, maximum(values(now)), string(get(state, "sha256", "")), get(state, "n_observations", 0))
    end
end
