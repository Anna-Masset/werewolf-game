# [extensions, written by Claude] Experiments for the parts added after v0. Glue only: the games
# are played by play_game / run_game with the agents of src/ (see EXTENSIONS.md).
#
#     julia -t 8 --project=. scripts/extensions.jl all 1000      # everything (~1 h on 8 threads)
#     julia -t 8 --project=. scripts/extensions.jl wolves 1000   # one experiment
#
# Experiments (CSV files in out/experiments/ext/):
#   wolves       v0, 8 players: planning wolves (QMDP, POMCP, POMCP with the teammate model) and the
#                POMCP village with the teammate model                      -> matchups.csv
#   statements   8 players, PersonaAgents: votes only / + statements / + personalities -> statements.csv
#   fear         8 and 13 players, PersonaAgents, fear scale 0..3            -> fear.csv
#   personality  win rate and survival by role and personality (13 players); homogeneous
#                villages and packs (8 players)                              -> personality.csv, homogeneous.csv
#   fearpomcp    8 players with statements: the seer (or the pack) is a FearPOMCP -> fearpomcp.csv
#   pf           particle filter vs exact belief, 13 players                 -> pf.csv
#   logs         example logs with beliefs + public beliefs -> out/ext_logs/, and the viewer's
#                experiments page summary -> ../viewer/public/results/summary.csv (with --summary)

using Werewolf, Random, Printf, Statistics
using Werewolf: play_game, run_game, game_log, State, Rules, V0_RULES, V0_TALK_RULES, FULL_RULES, V0_COUNTS,
    RandomAgent, GreedyAgent, QMDPAgent, POMCPAgent, bayes_belief, team_model, PersonaAgent, persona_agents,
    FearPOMCP, Tracker, update!, marginals, player_view, players_left, game_stats, n_players, Agent,
    Beliefs, PERSONALITY_TYPES, DEFAULT_NAMES

const OUT = joinpath(@__DIR__, "..", "out", "experiments", "ext")
const RC = V0_COUNTS
mkpath(OUT)

ci95(p, n) = 1.96 * sqrt(p * (1 - p) / n)
nanmean(x) = (y = filter(!isnan, Float64.(collect(x))); isempty(y) ? NaN : mean(y))
r4(x) = round(x, digits=4)

function threaded(f, n)
    out = Vector{Any}(undef, n)
    Threads.@threads for k in 1:n
        out[k] = f(k)
    end
    return out
end

function write_csv(name, header, rows)
    path = joinpath(OUT, name)
    open(path, "w") do io
        println(io, join(header, ","))
        for r in rows
            println(io, join(r, ","))
        end
    end
    println("  -> ", normpath(path))
end

# ---------------------------------------------------------------- wolves (v0)

const V0_AGENTS = Dict(
    "random" => () -> RandomAgent(),
    "greedy" => () -> GreedyAgent(RC),
    "bayes" => () -> GreedyAgent(RC, bayes_belief),
    "qmdp" => () -> QMDPAgent(RC, 30),
    "pomcp" => () -> POMCPAgent(RC, 200),
    "pomcpT" => () -> POMCPAgent(RC, 200, 1.0, team_model(RC)))   # T = teammate model

const WOLF_MATCHUPS = [("random", "qmdp"), ("greedy", "qmdp"), ("bayes", "qmdp"),
                       ("random", "pomcp"), ("greedy", "pomcp"), ("bayes", "pomcp"),
                       ("random", "pomcpT"), ("greedy", "pomcpT"), ("bayes", "pomcpT"),
                       ("pomcpT", "random"), ("pomcpT", "greedy"), ("pomcpT", "pomcpT"),
                       ("pomcp", "pomcpT"), ("qmdp", "pomcpT")]

function exp_wolves(N)
    println("wolves: v0, $N games per matchup (seeds 1..N, same deals as run_games.jl)")
    rows = []
    for (v, w) in WOLF_MATCHUPS
        res = threaded(N) do seed
            roles = State(RC, MersenneTwister(seed)).roles
            s, steps = play_game(RC, [V0_AGENTS[r == :werewolf ? w : v]() for r in roles], MersenneTwister(seed))
            (s.winner == :village, steps[end].round)
        end
        p = mean(first.(res))
        @printf("  %-7s village vs %-7s wolves  %5.1f%% ± %.1f%%\n", v, w, 100p, 100ci95(p, N))
        push!(rows, (v, w, N, r4(p), r4(ci95(p, N)), r4(mean(last.(res)))))
    end
    write_csv("matchups.csv", ("village", "wolves", "games", "village_win_rate", "ci95", "mean_rounds"), rows)
end

# ---------------------------------------------------------------- PersonaAgent games

const STAT_KEYS = (:seer_claimed, :seer_survived, :wolf_bluffs, :quiet_share, :village_hit, :conformity,
                   :bus, :lg_spied, :lg_caught, :heal_used, :heal_self, :poison_used, :poison_wolf, :rounds)

function persona_runs(rules, N; fear_scale=1.0, seed0=0)
    threaded(N) do k
        seed = seed0 + k
        s, _ = run_game(rules, persona_agents(rules; seed=seed, fear_scale=fear_scale), MersenneTwister(seed))
        (stats=game_stats(s), roles=s.roles, pers=s.personalities, alive=copy(s.in_game), winner=s.winner)
    end
end

summary_row(label, res) = (label, length(res), r4(mean(r.winner == :village for r in res)),
                           r4(ci95(mean(r.winner == :village for r in res), length(res))),
                           (r4(nanmean(getfield(r.stats, k) for r in res)) for k in STAT_KEYS)...)
const SUMMARY_HEADER = ("setting", "games", "village_win_rate", "ci95", STAT_KEYS...)

function exp_statements(N)
    println("statements: 8 players, PersonaAgents everywhere (fear scale 1), $N games each")
    variants = [("votes only", Rules(role_counts=RC)),
                ("+ personalities (votes only)", Rules(role_counts=RC, personalities=true)),
                ("+ statements", Rules(role_counts=RC, statements=true)),
                ("+ statements + personalities", V0_TALK_RULES)]
    rows = [summary_row(name, persona_runs(r, N)) for (name, r) in variants]
    for r in rows
        @printf("  %-30s %5.1f%% ± %.1f%%   seer survives %.2f\n", r[1], 100r[3], 100r[4], r[6])
    end
    write_csv("statements.csv", SUMMARY_HEADER, rows)
end

function exp_fear(N)
    println("fear: PersonaAgents, fear scale 0..3 ($N games at 8 players, $(N ÷ 2) at 13)")
    rows = []
    for (game, rules, n) in (("8p", V0_TALK_RULES, N), ("13p", FULL_RULES, N ÷ 2)), fs in (0.0, 0.5, 1.0, 2.0, 3.0)
        r = summary_row("$game fear=$fs", persona_runs(rules, n; fear_scale=fs))
        @printf("  %-14s village %5.1f%% ± %.1f%%  seer claims %.2f  quiet %.2f  conformity %.2f\n",
                r[1], 100r[3], 100r[4], r[5], r[8], r[10])
        push!(rows, (game, fs, r[2:end]...))
    end
    write_csv("fear.csv", ("game", "fear_scale", SUMMARY_HEADER[2:end]...), rows)
end

function exp_personality(N)
    println("personality: 13 players, fear scale 1, $(N ÷ 2) games; win rate and survival by role and personality")
    res = persona_runs(FULL_RULES, N ÷ 2)
    rows = []
    for role in (:werewolf, :seer, :witch, :little_girl, :villager), p in PERSONALITY_TYPES
        won, surv, n = 0, 0, 0
        for r in res, i in eachindex(r.roles)
            (r.roles[i] == role && r.pers[i] == p) || continue
            n += 1
            won += (r.winner == :werewolves) == (role == :werewolf)
            surv += r.alive[i]
        end
        push!(rows, (role, p, n, r4(won / max(n, 1)), r4(surv / max(n, 1))))
    end
    write_csv("personality.csv", ("role", "personality", "players", "team_win_rate", "survival"), rows)
    println("homogeneous: 8 players with statements, $N games; the whole village (or pack) has one personality")
    rows = []
    for side in (:village, :wolves), p in PERSONALITY_TYPES
        pick = (role, rng) -> (role == :werewolf) == (side == :wolves) ? p : rand(rng, PERSONALITY_TYPES)
        rules = Rules(role_counts=RC, statements=true, personalities=true, personality_of=pick)
        r = summary_row("$side all $p", persona_runs(rules, N))
        @printf("  %-24s village %5.1f%% ± %.1f%%\n", r[1], 100r[3], 100r[4])
        push!(rows, (side, p, r[2:end]...))
    end
    write_csv("homogeneous.csv", ("side", "personality", SUMMARY_HEADER[2:end]...), rows)
end

function exp_fearpomcp(N)
    n = N ÷ 2
    println("fearpomcp: 8 players with statements; PersonaAgents, except the seer (or the pack); $n games each")
    rules = V0_TALK_RULES
    settings = [("persona seer", :seer, nothing),
                ("FearPOMCP seer, fear 0", :seer, 0.0), ("FearPOMCP seer, fear 1", :seer, 1.0),
                ("FearPOMCP seer, fear 3", :seer, 3.0), ("FearPOMCP wolves, fear 1", :werewolf, 1.0)]
    rows = []
    for (label, role, fs) in settings
        res = threaded(n) do seed
            agents = Agent[a for a in persona_agents(rules; seed=seed)]
            roles = State(rules, MersenneTwister(seed)).roles
            if fs !== nothing
                for i in findall(==(role), roles)
                    agents[i] = FearPOMCP(rules; n_sims=200, fear_scale=fs, seed=hash((seed, i)))
                end
            end
            s, _ = run_game(rules, agents, MersenneTwister(seed))
            (stats=game_stats(s), winner=s.winner)
        end
        r = summary_row(label, res)
        @printf("  %-26s village %5.1f%% ± %.1f%%  seer claims %.2f  seer survives %.2f\n", label, 100r[3], 100r[4], r[5], r[6])
        push!(rows, r)
    end
    write_csv("fearpomcp.csv", SUMMARY_HEADER, rows)
end

function exp_pf(N)
    println("pf: particle filter vs exact enumeration, 13 players, villager views at 1/3 and 2/3 of the game")
    rules = FULL_RULES
    cases = []
    for seed in 1:max(4, N ÷ 200)
        s, _ = run_game(rules, persona_agents(rules; seed=seed), MersenneTwister(seed))
        for i in findall(==(:villager), s.roles)[1:2], frac in (1 / 3, 2 / 3)
            v = player_view(s, i)[1:floor(Int, frac * length(player_view(s, i)))]
            t = @elapsed ex = marginals(update!(Tracker(rules, i; max_exact=10^6), v))
            push!(cases, (i, v, ex, t))
        end
    end
    rows = Any[("exact", "-", "-", 0.0, 0.0, 0.0, r4(mean(c[4] for c in cases)))]
    for (N_, sw, mx) in [(200, 2, 0), (600, 4, 0), (1000, 10, 0), (600, 4, 2500), (1000, 5, 2500)]
        errs = Float64[]
        t = @elapsed for (k, (i, v, ex, _)) in enumerate(cases)
            pf = marginals(update!(Tracker(rules, i; seed=k, n_particles=N_, sweeps=sw, max_exact=mx), v))
            append!(errs, [abs(ex[j][:werewolf] - pf[j][:werewolf]) for j in keys(ex)])
        end
        @printf("  N=%-5d sweeps=%-3d exact below %-5d  mean |ΔP(wolf)| %.4f  max %.4f  %.3f s\n", N_, sw, mx,
                mean(errs), maximum(errs), t / length(cases))
        push!(rows, (N_, sw, mx, r4(mean(errs)), r4(quantile(errs, 0.95)), r4(maximum(errs)), r4(t / length(cases))))
    end
    write_csv("pf.csv", ("particles", "sweeps", "exact_below", "mean_abs_err", "p95_abs_err", "max_abs_err", "sec_per_belief"), rows)
end

# ---------------------------------------------------------------- example logs

function logged_game(rules, agents, seed; title)
    # more particles than the agents use, so the logged gauges are smooth
    trackers = Dict(i => Tracker(rules, i; seed=seed, n_particles=2000) for i in 1:n_players(rules))
    pub = Tracker(rules, 0; seed=seed, n_particles=2000)
    beliefs(s) = Beliefs(i => marginals(update!(trackers[i], player_view(s, i))) for i in players_left(s))
    public(s) = marginals(update!(pub, s.history))
    s, steps = run_game(rules, agents, MersenneTwister(seed); beliefs=beliefs, public=public)
    return s, game_log(s, steps; seed=seed, role_counts=rules.role_counts, title=title,
                       config=Dict(:rules => string(rules.statements ? "statements " : "", rules.conversations ? "conversations " : "",
                                                    rules.personalities ? "personalities" : "")))
end

function exp_logs(N; summary=false)
    dir = joinpath(@__DIR__, "..", "out", "ext_logs")
    println("logs: example games with beliefs and public beliefs -> $(normpath(dir))")
    sets = [("full13-persona", FULL_RULES, seed -> Agent[a for a in persona_agents(FULL_RULES; seed=seed)], 10),
            ("talk8-persona", V0_TALK_RULES, seed -> Agent[a for a in persona_agents(V0_TALK_RULES; seed=seed)], 10),
            ("talk8-fearpomcp-seer", V0_TALK_RULES, seed -> begin
                a = Agent[x for x in persona_agents(V0_TALK_RULES; seed=seed)]
                a[findfirst(==(:seer), State(V0_TALK_RULES, MersenneTwister(seed)).roles)] = FearPOMCP(V0_TALK_RULES; seed=seed)
                a end, 5),
            ("v0-bayes-vs-pomcpT-wolves", V0_RULES, seed -> Agent[r == :werewolf ? V0_AGENTS["pomcpT"]() : V0_AGENTS["bayes"]()
                                                         for r in State(RC, MersenneTwister(seed)).roles], 5)]
    for (name, rules, mk, n) in sets
        mkpath(joinpath(dir, name))
        for seed in 1:n
            s, log = logged_game(rules, mk(seed), seed; title="Game $seed ($name)")
            write_log(joinpath(dir, name, "game_$(lpad(seed, 4, '0')).json"), log)
        end
        println("  $name: $n logs")
    end
    summary || return
    # the viewer's experiments page: one row per game, with the roster (13 players, fear scale 1)
    path = joinpath(@__DIR__, "..", "..", "viewer", "public", "results", "summary.csv")
    res = persona_runs(FULL_RULES, N ÷ 2)
    open(path, "w") do io
        println(io, "game_id,log_file,seed,n_players,winner,rounds,roster")
        for (k, r) in enumerate(res)
            roster = join(["$(DEFAULT_NAMES[i])|$(r.roles[i])|$(r.pers[i])|$(r.alive[i] ? "survived" : "died")" for i in eachindex(r.roles)], ";")
            println(io, "g$k,,$k,13,$(r.winner),$(r.stats.rounds),$roster")
        end
    end
    println("  summary -> $(normpath(path))")
end

# ---------------------------------------------------------------- main

const EXPERIMENTS = Dict("wolves" => exp_wolves, "statements" => exp_statements, "fear" => exp_fear,
                         "personality" => exp_personality, "fearpomcp" => exp_fearpomcp, "pf" => exp_pf)
which = length(ARGS) >= 1 ? ARGS[1] : "all"
N = length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 1000
println("$(Threads.nthreads()) threads")
for name in sort(collect(keys(EXPERIMENTS)))
    f = EXPERIMENTS[name]
    if which == "all" || which == name
        t = @elapsed f(N)
        @printf("  (%s: %.0f s)\n", name, t)
    end
end
(which == "all" || which == "logs") && exp_logs(N; summary="--summary" in ARGS || which == "all")
