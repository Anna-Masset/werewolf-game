# Plays N games from seeds 1..N for each matchup, checks every log, writes the first few to out/,
# prints win rates, and saves each matchup's result to out/experiments/matchups/<matchup>.csv.
#
#     julia --project=. scripts/run_games.jl                  # every matchup, 1000 games each, 5 logs each
#     julia --project=. scripts/run_games.jl 5000 20          # 5000 games, 20 logs each
#     julia --project=. scripts/run_games.jl 1000 5 bayes-greedy    # one matchup only
#
# A matchup is "<village agent>-<wolf agent>": the seer and villagers use the first, the wolves
# the second. Logs go to out/<matchup>/game_NNNN.json. Open one in the viewer ("Open a log
# file…" on the start screen), or copy them to ../viewer/public/logs/ and run `npm run index-logs`.
#
# Glue only: the game itself is play_game (src/game.jl) with the agents chosen below.

using Werewolf, Random
using Werewolf: play_game, game_log, State, RandomAgent, GreedyAgent, QMDPAgent, POMCPAgent, bayes_belief

const ROLE_COUNTS = Dict(:werewolf => 2, :seer => 1, :villager => 5)
const N_PLAYERS = sum(values(ROLE_COUNTS))

# random: uniform over legal targets; greedy: greedy on the counting belief; bayes: greedy on the
# Bayesian belief (votes as evidence); qmdp: QMDP with rollouts on worlds sampled from the
# Bayesian belief (QMDP_SAMPLES worlds per decision; slower, ~0.1 s per game); pomcp: POMCP tree
# search from the Bayesian belief (POMCP_SIMS simulations per decision), imagining the others play
# at random; pomcpg: the same, imagining greedy wolves and seer (GREEDY_MODEL; a greedy villager
# on the counting belief is the same as random, and random is much faster)
const QMDP_SAMPLES = 30
const POMCP_SIMS = 200
const GREEDY_MODEL = role -> role == :villager ? RandomAgent() : GreedyAgent(ROLE_COUNTS)
const AGENT_TYPES = Dict("random" => () -> RandomAgent(),
                         "greedy" => () -> GreedyAgent(ROLE_COUNTS),
                         "bayes" => () -> GreedyAgent(ROLE_COUNTS, bayes_belief),
                         "qmdp" => () -> QMDPAgent(ROLE_COUNTS, QMDP_SAMPLES),
                         "pomcp" => () -> POMCPAgent(ROLE_COUNTS, POMCP_SIMS),
                         "pomcpg" => () -> POMCPAgent(ROLE_COUNTS, POMCP_SIMS, 1.0, GREEDY_MODEL))
const MATCHUPS = ["random-random", "greedy-random", "random-greedy", "greedy-greedy",
                  "bayes-random", "bayes-greedy", "qmdp-random", "qmdp-greedy",
                  "pomcp-random", "pomcp-greedy", "pomcpg-random", "pomcpg-greedy"]

# One agent per player, chosen by role. play_game deals the roles with State(role_counts, rng)
# as its first use of the rng, so the same seed gives the same deal here.
function make_agents(matchup, seed)
    village, wolves = split(matchup, "-")
    roles = State(ROLE_COUNTS, MersenneTwister(seed)).roles
    return [AGENT_TYPES[r == :werewolf ? wolves : village]() for r in roles]
end

function run_matchup(matchup, n_games, n_write, outdir)
    label = replace(matchup, "-" => " village vs ") * " wolves"
    dir = joinpath(outdir, matchup)
    mkpath(dir)
    village_wins, bad = 0, 0
    rounds = Int[]
    for seed in 1:n_games
        agents = make_agents(matchup, seed)
        s, steps = play_game(ROLE_COUNTS, agents, MersenneTwister(seed))
        @assert [r == :werewolf for r in s.roles] == [r == :werewolf for r in State(ROLE_COUNTS, MersenneTwister(seed)).roles]
        village_wins += s.winner == :village
        push!(rounds, steps[end].round)

        log = game_log(s, steps; seed=seed, role_counts=ROLE_COUNTS,
                       title="Game $seed ($label)", config=Dict(:agents => label))
        problems = check_log(log)
        if !isempty(problems)
            bad += 1
            bad <= 3 && println("  seed $seed: ", join(problems[1:min(3, end)], "; "))
            continue
        end
        seed <= n_write && write_log(joinpath(dir, "game_$(lpad(seed, 4, '0')).json"), log)
    end
    p = village_wins / n_games
    se = sqrt(p * (1 - p) / n_games)
    village_agent, wolf_agent = split(matchup, "-")
    csvdir = joinpath(outdir, "experiments", "matchups")
    mkpath(csvdir)
    open(joinpath(csvdir, "$matchup.csv"), "w") do io
        println(io, "village,wolves,games,village_win_rate,ci95,mean_rounds")
        println(io, join((village_agent, wolf_agent, n_games, round(p, digits=4), round(1.96se, digits=4),
                          round(sum(rounds) / length(rounds), digits=3)), ","))
    end
    println(rpad(label, 34), lpad("$(round(100p, digits=1))%", 7), "  ± $(round(196se, digits=1))%",
            "   rounds: mean $(round(sum(rounds) / length(rounds), digits=2)), max $(maximum(rounds))",
            bad > 0 ? "   BAD LOGS: $bad" : "")
end

n_games = length(ARGS) >= 1 ? parse(Int, ARGS[1]) : 1000
n_write = length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 5
matchups = length(ARGS) >= 3 ? [ARGS[3]] : MATCHUPS

outdir = joinpath(@__DIR__, "..", "out")
println("$n_games games per matchup, $N_PLAYERS players; village win rate (95% interval)")
for m in matchups
    run_matchup(m, n_games, n_write, outdir)
end
println("wrote up to $n_write logs per matchup to $(normpath(outdir))/<matchup>/")
