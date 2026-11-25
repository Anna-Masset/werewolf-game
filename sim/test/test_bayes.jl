# Tests for the vote model and the weighted (Bayesian) belief (src/beliefs.jl).
# Included from runtests.jl.

using Random
using Werewolf: State, player_view, players_left, elimination, werewolves_kill, dawn, vote,
                counting_belief, bayes_belief, vote_likelihood, play_game, RandomAgent

const RC_Y = Dict(:werewolf => 2, :seer => 1, :villager => 5)

same_belief(b1, b2) = keys(b1) == keys(b2) &&
                      all(j -> all(r -> isapprox(b1[j][r], b2[j][r]; atol=1e-10), keys(b2[j])), keys(b2))

@testset "beliefs: vote model and Bayesian belief" begin
    # ---- vote_likelihood: each voter's probabilities over the possible targets sum to 1
    world = [:werewolf, :werewolf, :seer, :villager, :villager, :villager, :villager, :villager]
    alive = Set(1:8)
    ε = 0.1
    total(voter, alive) = sum(vote_likelihood(world, voter, t, alive, ε) for t in alive if t != voter)
    @test total(1, alive) ≈ 1                                  # wolf with a packmate alive
    @test total(3, alive) ≈ 1                                  # seer
    @test total(4, alive) ≈ 1                                  # villager
    @test total(1, Set([1, 3, 4, 5])) ≈ 1                      # wolf, packmate dead
    @test vote_likelihood(world, 1, 2, alive, ε) ≈ ε           # wolf -> packmate
    @test vote_likelihood(world, 1, 4, alive, ε) ≈ (1 - ε) / 6 # wolf -> one of 6 non-wolves
    @test vote_likelihood(world, 4, 1, alive, ε) ≈ 1 / 7       # villager: uniform
    @test vote_likelihood(world, 1, 4, Set([1, 3, 4, 5]), ε) ≈ 1 / 3

    # ---- before any vote: no evidence beyond the hard facts -> same as the counting belief
    s = State(RC_Y, MersenneTwister(1))
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    vill = findall(==(:villager), s.roles)
    for i in 1:8
        @test same_belief(bayes_belief(player_view(s, i), RC_Y), counting_belief(player_view(s, i), RC_Y))
    end

    # ---- night 1: wolves kill vill[5]; day 1 vote with 7 alive
    s1, _ = werewolves_kill(s, vill[5])
    s1, _ = dawn(s1)
    v = vill[1]                                 # the observer
    w1, w2 = wolves
    g1 = [seer; vill[2:3]]                       # vote for w1 (who turns out to be a wolf)
    g2 = [w2, vill[4]]                           # vote for v
    ballots = Dict{Int,Int}(v => w1, w1 => v)
    for j in g1; ballots[j] = w1; end
    for j in g2; ballots[j] = v; end
    s2, ev = vote(s1, ballots)                  # w1: 4 votes, v: 3 -> w1 eliminated, card revealed
    @test ev[end].type == :elimination && ev[end].target == w1

    # with ε chosen so a wolf votes uniformly (1 packmate among 6 choices -> ε = 1/6),
    # the votes say nothing and the result is the counting belief again
    @test same_belief(bayes_belief(player_view(s2, v), RC_Y; epsilon=1 / 6),
                      counting_belief(player_view(s2, v), RC_Y))

    # with ε = 0.1: voting for the revealed wolf makes you look innocent (wolves rarely vote for
    # their packmate), so the wolf left is more likely among those who didn't
    b = bayes_belief(player_view(s2, v), RC_Y)
    c = counting_belief(player_view(s2, v), RC_Y)
    for j in g1
        @test b[j][:werewolf] < c[j][:werewolf]               # below 1/5, the counting value
        for k in g2
            @test b[j][:werewolf] < b[k][:werewolf]
        end
    end
    @test b[w1][:werewolf] ≈ 1                                 # hard facts still hold
    @test b[vill[5]][:villager] ≈ 1
    @test sum(b[j][:werewolf] for j in keys(b)) ≈ 2           # 2 wolves in total

    # ---- whole random games: at every point, for every living player, a proper distribution
    # that keeps the hard facts and gives the truth a positive probability (thanks to ε > 0)
    for seed in 1:100
        g, _ = play_game(RC_Y, [RandomAgent() for _ in 1:8], MersenneTwister(seed))
        for k in 9:length(g.history)
            prefix = copy(g); prefix.history = g.history[1:k]
            for i in players_left(prefix)
                view = player_view(prefix, i)
                b = bayes_belief(view, RC_Y)
                c = counting_belief(view, RC_Y)
                @test keys(b) == keys(c)
                @test all(j -> sum(values(b[j])) ≈ 1, keys(b))
                @test all(j -> b[j][g.roles[j]] > 0, keys(b))
                # where the counting belief is certain (0 or 1), so is this one
                @test all(j -> all(r -> !(c[j][r] in (0.0, 1.0)) || b[j][r] ≈ c[j][r], keys(c[j])), keys(c))
            end
        end
    end
end
