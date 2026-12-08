# =============================================================================
# rolling.jl : the daily rolling-window alarm (module RollingAlarm). `include`d by build.jl.
#
# The alarm the lab recommends: each day the Frankel-Wei regression is re-estimated on the last 26
# weeks of daily returns, standardised by a GARCH(1,1) fitted on the history, and compared with the
# history fit by a Wald distance for the basket plus one for the log band. The threshold is set for
# each currency by simulation from its own history: a GARCH(1,1) with Student-t innovations fitted
# to the history generates R constant regimes, the whole procedure is rerun on each, and the
# threshold is the (1 - alpha) quantile of the largest distance over two years of monitoring.
# Exact pegs (history residual s.d. below peg_tol) alarm on a departure from the history basket of
# more than peg_bp per cent on any day.
#
# A port of the lab's JULIA/rolling_live.jl and 34_live_thresholds.jl; the numbers agree with them
# for the same history and seed.
# =============================================================================
module RollingAlarm

using Random, Statistics, LinearAlgebra, SpecialFunctions, Dates

export RollingSettings, window_days, horizon_days, garch_fit, tdf, procedure, sim_threshold, peg_dev, monitor_regime

Base.@kwdef struct RollingSettings
    window_weeks::Int = 26        # rolling window
    hist_weeks::Int = 52          # history: the first year of the dated regime
    horizon_weeks::Int = 104      # the threshold holds false alarms to alpha over this many weeks
    days_per_week::Int = 5
    reps::Int = 1000              # simulated constant regimes per threshold
    alpha::Float64 = 0.05
    block::Int = 20               # regressor days are resampled from the history in blocks of this length
    peg_tol::Float64 = 1e-8       # history residual s.d. below this: an exact peg
    peg_bp::Float64 = 0.01        # exact pegs alarm on a departure of more than this (per cent)
    seed::Int = 20261201
end
window_days(s::RollingSettings) = s.window_weeks * s.days_per_week
horizon_days(s::RollingSettings) = s.horizon_weeks * s.days_per_week

"GARCH(1,1) by Gaussian QML on a grid with variance targeting: (a, b, s2, h) with h the fitted variances."
function garch_fit(r, n)
    s2 = sum(abs2, view(r, 1:n)) / n; best = (-Inf, 0.0, 0.0)
    for rho in (0.0, 0.8, 0.9, 0.95, 0.97, 0.98, 0.99, 0.995), a in 0.01:0.01:0.2
        (rho == 0.0 && a > 0.01) && continue
        aa = rho == 0.0 ? 0.0 : a; aa >= rho && rho > 0 && continue
        bb = rho - aa; w = s2 * (1 - rho); h = s2; ll = 0.0
        for t in 1:n; ll -= 0.5 * (log(h) + r[t]^2 / h); h = w + aa * r[t]^2 + bb * h; end
        ll > best[1] && (best = (ll, aa, bb))
    end
    (_, aa, bb) = best; w = s2 * (1 - aa - bb); h = zeros(length(r)); h[1] = s2
    for t in 2:length(r); h[t] = w + aa * r[t-1]^2 + bb * h[t-1]; end
    aa, bb, s2, h
end

"Degrees of freedom of a standardised t by ML on a grid; Inf when the Gaussian fits better."
function tdf(z)
    best = (sum(@. -0.5 * log(2pi) - 0.5 * z^2), Inf)
    for nu in 2.5:0.25:40.0
        c = loggamma((nu + 1) / 2) - loggamma(nu / 2) - 0.5 * log(pi * (nu - 2))
        ll = sum(@. c - (nu + 1) / 2 * log1p(z^2 / (nu - 2)))
        ll > best[1] && (best = (ll, nu))
    end
    best[2]
end

"Gamma(k, 1) draw (Marsaglia-Tsang)."
function randgamma(rng, k)
    k < 1 && return randgamma(rng, k + 1) * rand(rng)^(1 / k)
    d = k - 1 / 3; c = 1 / sqrt(9d)
    while true
        x = randn(rng); v = (1 + c * x)^3
        v <= 0 && continue
        u = rand(rng)
        log(u) < 0.5x^2 + d - d * v + d * log(v) && return d * v
    end
end
rchisq(rng, nu, N) = [2 * randgamma(rng, nu / 2) for _ in 1:N]

function cumxp(y, X)
    Np = length(y); q = size(X, 2)
    CXX = zeros(q, q, Np + 1); CXy = zeros(q, Np + 1); Cyy = zeros(Np + 1)
    for t in 1:Np
        x = view(X, t, :)
        @views CXX[:, :, t+1] .= CXX[:, :, t] .+ x * x'; @views CXy[:, t+1] .= CXy[:, t] .+ x .* y[t]; Cyy[t+1] = Cyy[t] + y[t]^2
    end
    CXX, CXy, Cyy
end
function segfit(C, a, b)
    CXX, CXy, Cyy = C
    A = Symmetric(CXX[:, :, b+1] .- CXX[:, :, a]); c = CXy[:, b+1] .- CXy[:, a]
    Ai = inv(A); bh = Ai * c; m = b - a + 1; q = length(c)
    s2 = max(Cyy[b+1] - Cyy[a] - dot(c, bh), 1e-12) / (m - q)
    bh, s2, Ai
end

"Rolling-window distance D_t, t = n+1..N, against the history fit on 1..n, window m."
function rolling(y, X, n, m)
    n >= m || throw(ArgumentError("history ($n) shorter than the window ($m)"))
    C = cumxp(y, X); bH, sH, AH = segfit(C, 1, n); VH = sH .* AH
    D = zeros(length(y) - n); q = length(bH)
    for t in n+1:length(y)
        bw, sw, Aw = segfit(C, t - m + 1, t)
        d = bw .- bH; V = Symmetric(sw .* Aw .+ VH)
        D[t - n] = dot(d, V \ d) + (log(sw) - log(sH))^2 / (2 / (m - q) + 2 / (n - q))
    end
    D
end

"The procedure on (y, X) with history 1..n: OLS, GARCH weights from the history, rolling distance."
function procedure(y, X, n, s::RollingSettings)
    bh = X[1:n, :] \ y[1:n]; (_, _, s2, h) = garch_fit(y .- X * bh, n); sw = sqrt.(h ./ s2)
    rolling(y ./ sw, X ./ sw, n, window_days(s))
end

"Departure of an exact peg from its history basket, per day, in per cent."
peg_dev(y, X, n) = (bh = X[1:n, :] \ y[1:n]; abs.(y[n+1:end] .- X[n+1:end, :] * bh))

is_peg(y, X, n, s::RollingSettings) = (bh = X[1:n, :] \ y[1:n]; std(y[1:n] .- X[1:n, :] * bh) < s.peg_tol)

"""
Threshold for a history (y, X)[1:n]: simulate `reps` constant regimes from the GARCH(1,1)-t fitted to
the history, with the regressors resampled in blocks, rerun the procedure on each and take the
(1 - alpha) quantile of the largest distance over the horizon. Exact pegs: the fixed peg_bp rule.
"""
function sim_threshold(y, X, n, rng, s::RollingSettings)
    if is_peg(y, X, n, s)
        return (threshold = s.peg_bp, peg = true, garch_a = NaN, garch_b = NaN, nu = NaN)
    end
    bh = X[1:n, :] \ y[1:n]; e = y[1:n] .- X[1:n, :] * bh
    (ga, gb, s2, h) = garch_fit(e, n); nu = tdf(e ./ sqrt.(h[1:n]))
    M = zeros(s.reps); N = n + horizon_days(s); B = 500
    for r in 1:s.reps
        rows_x = Int[]; while length(rows_x) < N; st = rand(rng, 1:n); append!(rows_x, [mod1(st + j, n) for j in 0:s.block-1]); end
        Xs = X[rows_x[1:N], :]
        z = isinf(nu) ? randn(rng, N + B) : randn(rng, N + B) ./ sqrt.(rchisq(rng, nu, N + B) ./ nu) .* sqrt((nu - 2) / nu)
        g = ones(N + B); for t in 2:N+B; g[t] = (1 - ga - gb) + ga * z[t-1]^2 * g[t-1] + gb * g[t-1]; end
        ys = Xs * bh .+ sqrt.(s2 .* g[B+1:end]) .* z[B+1:end]
        M[r] = maximum(procedure(ys, Xs, n, s))
    end
    (threshold = quantile(M, 1 - s.alpha), peg = false, garch_a = ga, garch_b = gb, nu = nu)
end

"""
    monitor_regime(dates, y, X, n, s; threshold_for) -> NamedTuple

Monitor one dated regime on daily data. `dates`, `y`, `X` are the regime's daily observations,
the first `n` of them its history. The threshold of a history holds false alarms to alpha over
`horizon_weeks`, so the monitored span is cut into segments of that length: when a segment ends
without an alarm, the last `n` days of it become the history of the next segment and a new
threshold is set from them (renewal). Monitoring of the regime stops at the first alarm; the
distance is still reported to the end of that segment.

`threshold_for(a, b)` returns the threshold NamedTuple of `sim_threshold` for the history
`a:b` (the caller caches it). Returns the daily rows (date, segment, distance, threshold) and the
alarm (or `nothing`), with the history of each segment.
"""
function monitor_regime(dates, y, X, n, s::RollingSettings; threshold_for)
    N = length(y); H = horizon_days(s)
    rows = (date = Date[], segment = Int[], distance = Float64[], threshold = Float64[])
    segs = NamedTuple[]; alarm = nothing
    a = 1; seg = 0
    while a + n - 1 < N
        seg += 1
        b = a + n - 1; e = min(b + H, N)
        th = threshold_for(a, b)
        D = th.peg ? peg_dev(y[a:e], X[a:e, :], n) : procedure(y[a:e], X[a:e, :], n, s)
        append!(rows.date, dates[b+1:e]); append!(rows.segment, fill(seg, e - b)); append!(rows.distance, D)
        append!(rows.threshold, fill(th.threshold, e - b))
        push!(segs, (segment = seg, hist_start = dates[a], hist_end = dates[b], mon_end = dates[e], th...))
        i = findfirst(>(th.threshold), D)
        if i !== nothing
            alarm = (date = dates[b + i], distance = D[i], threshold = th.threshold, segment = seg, peg = th.peg)
            break
        end
        e == N && break
        a = e - n + 1                     # renewal: the last n days of the segment are the next history
    end
    (rows = rows, segments = segs, alarm = alarm)
end

end # module
