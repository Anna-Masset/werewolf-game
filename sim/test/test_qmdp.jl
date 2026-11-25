# Tests for rollouts (src/game.jl) and the rollout agents + QMDP (src/agents.jl).
# Included from runtests.jl.

using Random
using Werewolf: State, player_view, players_left, legal_actions, act, play_game, game_log,
                werewolves_kill, dawn, vote, seer_inspect,
                rollout, runoff_due, RandomAgent, GreedyAgent, OracleAgent, FirstThen, QMDPAgent

const RC_Q = Dict(:werewolf => 2, :seer => 1, :villager => 5)
const TIE_Q = Dict(1 => 2, 2 => 1, 3 => 1, 4 => 1, 5 => 2, 6 => 2, 7 => 2, 8 => 1)
randoms() = [RandomAgent() for _ in 1:8]

@testset "planning: rollouts and QMDP" begin
    s = State(RC_Q, MersenneTwister(1))
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    vill = findall(==(:villager), s.roles)

    # ---- runoff_due: only right after a tied main vote
    @test !runoff_due(s)
    tied, _ = vote(s, TIE_Q)
    @test runoff_due(tied)
    clear, _ = vote(s, Dict(v => (v == 3 ? 4 : 3) for v in 1:8))
    @test !runoff_due(clear)

    # ---- rollout: plays to the end from any subphase, doesn't touch its input
    n_hist = length(s.history)
    @test rollout(s, randoms(), MersenneTwister(1), :seer) in (:village, :werewolves)
    @test length(s.history) == n_hist && all(s.in_game)
    # from the start, random play gives the same win rate as the game loop (~23%)
    # (a separate rng for the rollout: reusing the deal's seed would correlate the deal and the moves)
    wins = count(seed -> rollout(State(RC_Q, MersenneTwister(seed)), randoms(), MersenneTwister(10^6 + seed), :seer) == :village, 1:3000)
    @test 0.19 < wins / 3000 < 0.27
    # mid-round starts: before the vote, before a runoff, before the wolves
    after_dawn, _ = dawn(werewolves_kill(s, vill[1])[1])
    @test rollout(after_dawn, randoms(), MersenneTwister(2), :vote) in (:village, :werewolves)
    tied7, _ = vote(after_dawn, Dict(p => (p == wolves[1] ? vill[2] : p == vill[2] ? wolves[1] :
                                           p in vill[3:4] || p == seer ? wolves[1] : vill[2])
                                     for p in players_left(after_dawn)))
    if runoff_due(tied7)
        @test rollout(tied7, randoms(), MersenneTwister(3), :runoff) in (:village, :werewolves)
    end
    inspected, _ = seer_inspect(s, wolves[1])
    @test rollout(inspected, randoms(), MersenneTwister(4), :wolves) in (:village, :werewolves)

    # ---- FirstThen: the fixed action once, then the other agent
    a = FirstThen(vill[1], RandomAgent())
    legal = legal_actions(s, wolves[1], :wolf_target)
    @test act(a, player_view(s, wolves[1]), :wolf_target, legal, MersenneTwister(1))[1] == vill[1]
    picks = Set(act(a, player_view(s, wolves[1]), :wolf_target, legal, MersenneTwister(k))[1] for k in 1:100)
    @test length(picks) > 1                                       # now random

    # ---- OracleAgent: knows the roles
    o = OracleAgent(s.roles)
    for k in 1:30
        @test s.roles[act(o, player_view(s, vill[1]), :vote, legal_actions(s, vill[1], :vote), MersenneTwister(k))[1]] == :werewolf
        @test act(o, player_view(s, wolves[1]), :wolf_target, legal_actions(s, wolves[1], :wolf_target), MersenneTwister(k))[1] == seer
        @test s.roles[act(o, player_view(s, wolves[1]), :vote, legal_actions(s, wolves[1], :vote), MersenneTwister(k))[1]] != :werewolf
    end

    # ---- QMDPAgent: a legal action, one value per option in [-1, 1], reproducible
    q = QMDPAgent(RC_Q, 20)
    for (i, kind, st) in [(vill[2], :vote, after_dawn), (seer, :inspect, s), (wolves[1], :wolf_target, s), (wolves[1], :vote, after_dawn)]
        legal = legal_actions(st, i, kind)
        action, values = act(q, player_view(st, i), kind, legal, MersenneTwister(1))
        @test action in legal
        @test length(values) == length(legal)
        @test all(v -> -1 <= v <= 1, values)
        @test act(q, player_view(st, i), kind, legal, MersenneTwister(5)) == act(q, player_view(st, i), kind, legal, MersenneTwister(5))
    end
    # the seer who found a wolf votes for it (her vote for the wolf can only help the village)
    found, _ = seer_inspect(s, wolves[1])
    found, _ = dawn(werewolves_kill(found, vill[1])[1])
    votes = [act(QMDPAgent(RC_Q, 200), player_view(found, seer), :vote, legal_actions(found, seer, :vote), MersenneTwister(k))[1] for k in 1:5]
    @test count(==(wolves[1]), votes) >= 4

    # ---- whole games with a QMDP village: they finish and the logs pass the checks
    for seed in 1:20
        roles = State(RC_Q, MersenneTwister(seed)).roles
        agents = [r == :werewolf ? RandomAgent() : QMDPAgent(RC_Q, 5) for r in roles]
        g, steps = play_game(RC_Q, agents, MersenneTwister(seed))
        @test g.winner in (:village, :werewolves)
        @test isempty(check_log(game_log(g, steps; seed=seed, role_counts=RC_Q)))
    end
end
