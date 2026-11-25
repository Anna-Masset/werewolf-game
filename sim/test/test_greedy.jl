# Tests for the greedy agent (src/agents.jl).
# Included from runtests.jl.

using Random
using Werewolf: State, player_view, players_left, elimination, seer_inspect, vote,
                legal_actions, act, GreedyAgent, RandomAgent, play_game, game_log

const RC_G = Dict(:werewolf => 2, :seer => 1, :villager => 5)

# Asks a greedy agent for `kind` as player i, with the engine's legal targets
greedy(s, i, kind, seed) = act(GreedyAgent(RC_G), player_view(s, i), kind,
                               legal_actions(s, i, kind), MersenneTwister(seed))
picks(s, i, kind) = Set(greedy(s, i, kind, seed)[1] for seed in 1:200)

@testset "agents: greedy" begin
    s = State(RC_G, MersenneTwister(1))
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    vill = findall(==(:villager), s.roles)
    non_wolves = findall(!=(:werewolf), s.roles)

    # basic contract: a legal action, one value per option, reproducible
    for (i, kind) in [(vill[1], :vote), (seer, :inspect), (seer, :vote), (wolves[1], :wolf_target), (wolves[1], :vote)]
        legal = legal_actions(s, i, kind)
        a, v = greedy(s, i, kind, 1)
        @test a in legal
        @test length(v) == length(legal)
        @test greedy(s, i, kind, 5) == greedy(s, i, kind, 5)
    end

    # day 1, nothing known: a villager picks at random among everyone (ties broken by the rng)
    @test picks(s, vill[1], :vote) == Set(filter(!=(vill[1]), 1:8))

    # wolves: the night target is the most likely seer; on night 1 that's any non-wolf
    @test picks(s, wolves[1], :wolf_target) == Set(non_wolves)
    # wolves never vote for their packmate
    @test !(wolves[2] in picks(s, wolves[1], :vote))
    @test greedy(s, wolves[1], :vote, 1)[2][findfirst(==(wolves[2]), legal_actions(s, wolves[1], :vote))] < 0

    # seer finds a wolf: she votes for it, and doesn't waste the next inspection on it
    s2, _ = seer_inspect(s, wolves[1])
    @test picks(s2, seer, :vote) == Set([wolves[1]])
    @test !(wolves[1] in picks(s2, seer, :inspect))
    # ... she doesn't re-inspect a villager she cleared either
    s3, _ = seer_inspect(s, vill[1])
    @test !(vill[1] in picks(s3, seer, :inspect))
    # a villager who doesn't see the inspection still picks at random
    @test length(picks(s2, vill[1], :vote)) == 7

    # seer revealed dead: the wolves pick any villager at random, never the packmate
    dead_seer, _ = elimination(s, seer, :death_announced)
    @test picks(dead_seer, wolves[1], :wolf_target) == Set(vill)
    @test picks(dead_seer, wolves[1], :vote) == Set(vill)

    # whole games, everyone greedy: they finish, and every log passes the checks
    for seed in 1:200
        g, steps = play_game(RC_G, [GreedyAgent(RC_G) for _ in 1:8], MersenneTwister(seed))
        @test g.winner in (:village, :werewolves)
        @test isempty(check_log(game_log(g, steps; seed=seed, role_counts=RC_G)))
    end
end
