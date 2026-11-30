# POMCP parameter sweep: village win rate for several numbers of simulations and exploration
# constants, against random and greedy wolves. Same seeds (same deals) for every setting.
#
#     julia -t 8 --project=. scripts/sweep_pomcp.jl            # 1000 games per setting
#     julia -t 8 --project=. scripts/sweep_pomcp.jl 300        # quicker
#
# Writes out/experiments/pomcp_sweep.csv and prints a table. Games run in parallel on the
# threads given with -t (each game has its own rng and its own agents, so results don't depend
# on the number of threads).
#
# Glue only: the agents are POMCPAgent / GreedyAgent / RandomAgent from src/agents.jl.

using Werewolf, Random, Printf
using Werewolf: play_game, State, RandomAgent, GreedyAgent, POMCPAgent

const ROLE_COUNTS = Dict(:werewolf => 2, :seer => 1, :villager => 5)

# (n_sims, c): first the number of simulations at c = 1, then c at 200 simulations
const SETTINGS = [(50, 1.0), (200, 1.0), (1000, 1.0), (200, 0.5), (200, 2.0)]
const WOLVES = Dict("random" => () -> RandomAgent(), "greedy" => () -> GreedyAgent(ROLE_COUNTS))

function run_setting(n_sims, c, wolves, n_games)
    wins = zeros(Bool, n_games)
    t = @elapsed Threads.@threads for seed in 1:n_games
        roles = State(ROLE_COUNTS, MersenneTwister(seed)).roles
        agents = [r == :werewolf ? WOLVES[wolves]() : POMCPAgent(ROLE_COUNTS, n_sims, c) for r in roles]
        s, _ = play_game(ROLE_COUNTS, agents, MersenneTwister(seed))
        wins[seed] = s.winner == :village
    end
    p = sum(wins) / n_games
    return (p=p, ci=1.96 * sqrt(p * (1 - p) / n_games), sec=t / n_games * Threads.nthreads())
end

n_games = length(ARGS) >= 1 ? parse(Int, ARGS[1]) : 1000
outdir = joinpath(@__DIR__, "..", "out", "experiments")
mkpath(outdir)
csv = joinpath(outdir, "pomcp_sweep.csv")
open(csv, "w") do io
    println(io, "n_sims,c,wolves,games,village_win_rate,ci95,cpu_sec_per_game")
end

println("$n_games games per setting, $(Threads.nthreads()) threads; POMCP village win rate (95% interval)")
println(rpad("n_sims", 8), rpad("c", 6), rpad("wolves", 9), rpad("win rate", 18), "cpu s/game")
for (n_sims, c) in SETTINGS, wolves in ("random", "greedy")
    r = run_setting(n_sims, c, wolves, n_games)
    @printf("%-8d%-6.1f%-9s%5.1f%% ± %4.1f%%      %.3f\n", n_sims, c, wolves, 100r.p, 100r.ci, r.sec)
    open(csv, "a") do io
        println(io, join((n_sims, c, wolves, n_games, round(r.p, digits=4), round(r.ci, digits=4), round(r.sec, digits=4)), ","))
    end
end
println("wrote $(normpath(csv))")
