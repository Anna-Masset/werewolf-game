# Tests for the planning helpers: weighted worlds, sampling a world, building a state from a view.
# Included from runtests.jl.

using Random
using Werewolf: State, player_view, players_left, legal_actions, play_game, RandomAgent,
                weighted_worlds, sample_world, state_from, consistent_worlds, known_roles

const RC_P = Dict(:werewolf => 2, :seer => 1, :villager => 5)
# same events, field by field (== on two Events with equal payloads is false: the Dicts are different objects)
same_events(a, b) = length(a) == length(b) && all(x.type == y.type && x.actor == y.actor && x.target == y.target &&
                                                  x.payload == y.payload && x.visible_to == y.visible_to for (x, y) in zip(a, b))

@testset "planning: worlds, sampling, states from views" begin
    s = State(RC_P, MersenneTwister(1))
    vill = findfirst(==(:villager), s.roles)

    # weighted_worlds: the consistent worlds, all weight 1 before any vote
    worlds, weights = weighted_worlds(player_view(s, vill), RC_P)
    @test worlds == consistent_worlds(known_roles(player_view(s, vill)), RC_P)
    @test length(weights) == length(worlds) == 105
    @test all(==(1.0), weights)

    # sample_world: frequencies follow the weights, zero weight never drawn, reproducible
    ws = [[:a], [:b], [:c], [:d]]
    w = [1.0, 2.0, 7.0, 0.0]
    rng = MersenneTwister(3)
    draws = [sample_world(ws, w, rng)[1] for _ in 1:20_000]
    @test isapprox(count(==(:a), draws) / 20_000, 0.1; atol=0.015)
    @test isapprox(count(==(:b), draws) / 20_000, 0.2; atol=0.015)
    @test isapprox(count(==(:c), draws) / 20_000, 0.7; atol=0.015)
    @test count(==(:d), draws) == 0
    @test sample_world(ws, w, MersenneTwister(9)) == sample_world(ws, w, MersenneTwister(9))
    @test sample_world(worlds, weights, MersenneTwister(1)) in worlds

    # state_from: built from a player's view in the middle of real games
    for seed in 1:50
        g, _ = play_game(RC_P, [RandomAgent() for _ in 1:8], MersenneTwister(seed))
        for k in 9:length(g.history)
            prefix = copy(g); prefix.history = g.history[1:k]
            prefix.in_game = trues(8)
            for e in prefix.history
                e.type in (:death_announced, :elimination) && (prefix.in_game[e.target] = false)
            end
            for i in players_left(prefix)
                view = player_view(prefix, i)
                ws, wt = weighted_worlds(view, RC_P)
                world = sample_world(ws, wt, MersenneTwister(seed))
                t = state_from(view, world)
                @test t.roles == world
                @test t.in_game == prefix.in_game                 # deaths are public
                @test same_events(player_view(t, i), view)        # i sees exactly what i saw
                # and in this world, everyone knows their own card (and the wolves the pack)
                @test all(any(e -> e.type == :role_assigned && e.actor == j && e.payload[:role] == world[j],
                              player_view(t, j)) for j in 1:8)
                @test all(any(e -> e.type == :pack_revealed && sort(e.payload[:members]) == findall(==(:werewolf), world),
                              player_view(t, j)) for j in findall(==(:werewolf), world))
                @test t.winner === nothing
                @test legal_actions(t, i, :vote) == legal_actions(prefix, i, :vote)
                # the guessed state agrees with everything i knows for sure
                @test all(t.roles[j] == r for (j, r) in known_roles(view))
            end
        end
    end

    # the real roles are one of the guesses, and the state built from them matches the real one
    g, _ = play_game(RC_P, [RandomAgent() for _ in 1:8], MersenneTwister(4))
    i = players_left(g)[1]
    t = state_from(player_view(g, i), g.roles)
    @test t.in_game == g.in_game
    before = copy(g.roles)
    t.roles[1] = t.roles[1] == :seer ? :villager : :seer          # a copy: the world isn't changed
    @test g.roles == before
end
