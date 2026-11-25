# Tests for the counting belief (src/beliefs.jl).
# Included from runtests.jl.

using Random
using Werewolf: State, Event, player_view, players_left, elimination, seer_inspect,
                known_roles, consistent_worlds, counting_belief, play_game, RandomAgent

const RC_B = Dict(:werewolf => 2, :seer => 1, :villager => 5)

# Closed form, valid when every fact is "player j has role r" (true in v0):
# an unknown player has role r with probability (r's left) / (players unknown)
function shortcut_belief(view, role_counts)
    known = known_roles(view)
    me = first(e.actor for e in view if e.type == :role_assigned)
    n = sum(values(role_counts))
    unknown = setdiff(1:n, keys(known))
    left = Dict(r => k - count(==(r), values(known)) for (r, k) in role_counts)
    b = Dict{Int,Dict{Symbol,Float64}}()
    for j in 1:n
        j == me && continue
        b[j] = haskey(known, j) ? Dict(r => Float64(known[j] == r) for r in keys(role_counts)) :
                                  Dict(r => left[r] / length(unknown) for r in keys(role_counts))
    end
    return b
end

close_to(b1, b2) = keys(b1) == keys(b2) &&
                   all(j -> all(r -> isapprox(b1[j][r], b2[j][r]; atol=1e-12), keys(b2[j])), keys(b2))

@testset "beliefs: counting belief" begin
    s = State(RC_B, MersenneTwister(1))
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    vill = findall(==(:villager), s.roles)

    # what each player knows at the start
    @test known_roles(player_view(s, vill[1])) == Dict(vill[1] => :villager)
    @test known_roles(player_view(s, seer)) == Dict(seer => :seer)
    @test known_roles(player_view(s, wolves[1])) == Dict(wolves[1] => :werewolf, wolves[2] => :werewolf)

    # number of consistent worlds: 7!/(2!1!4!) = 105 for a villager, 21 for the seer,
    # 6 for a wolf (6 unknown players share 1 seer and 5 villagers)
    worlds(i) = consistent_worlds(known_roles(player_view(s, i)), RC_B)
    @test length(worlds(vill[1])) == 105
    @test length(worlds(seer)) == 21
    @test length(worlds(wolves[1])) == 6
    @test allunique(worlds(vill[1]))
    @test all(w -> count(==(:werewolf), w) == 2 && count(==(:seer), w) == 1, worlds(vill[1]))
    @test s.roles in worlds(vill[1])                                  # the truth is one of them

    # villager at the start: 2/7 wolf, 1/7 seer, 4/7 villager for each other player
    b = counting_belief(player_view(s, vill[1]), RC_B)
    @test sort(collect(keys(b))) == filter(!=(vill[1]), 1:8)          # everyone but me
    for j in keys(b)
        @test b[j][:werewolf] ≈ 2 / 7
        @test b[j][:seer] ≈ 1 / 7
        @test b[j][:villager] ≈ 4 / 7
    end

    # wolf: the packmate is a wolf for sure, nobody else is
    b = counting_belief(player_view(s, wolves[1]), RC_B)
    @test b[wolves[2]][:werewolf] ≈ 1
    for j in filter(j -> !(j in wolves), 1:8)
        @test b[j][:werewolf] ≈ 0
        @test b[j][:seer] ≈ 1 / 6
    end

    # seer inspects a wolf: that one is sure, the other wolf is among the 6 others
    s2, _ = seer_inspect(s, wolves[1])
    b = counting_belief(player_view(s2, seer), RC_B)
    @test b[wolves[1]][:werewolf] ≈ 1
    @test b[vill[1]][:werewolf] ≈ 1 / 6
    # ... and the others don't learn anything from it
    @test counting_belief(player_view(s2, vill[1]), RC_B) == counting_belief(player_view(s, vill[1]), RC_B)

    # a death reveals the card to everyone
    s3, _ = elimination(s, vill[2], :death_announced)
    b = counting_belief(player_view(s3, vill[1]), RC_B)
    @test b[vill[2]][:villager] ≈ 1
    @test b[seer][:werewolf] ≈ 2 / 6
    s4, _ = elimination(s, wolves[1], :elimination)
    b = counting_belief(player_view(s4, vill[1]), RC_B)
    @test b[wolves[1]][:werewolf] ≈ 1
    @test b[wolves[2]][:werewolf] ≈ 1 / 6

    # whole random games: at every point of the history, for every living player, the belief
    # sums to 1, gives the truth a positive probability, and matches the closed form
    for seed in 1:100
        g, _ = play_game(RC_B, [RandomAgent() for _ in 1:8], MersenneTwister(seed))
        for k in 9:length(g.history)                                  # after setup
            prefix = copy(g); prefix.history = g.history[1:k]
            for i in 1:8
                any(e -> e.type in (:death_announced, :elimination) && e.target == i, prefix.history) && continue
                v = player_view(prefix, i)
                b = counting_belief(v, RC_B)
                @test all(j -> sum(values(b[j])) ≈ 1, keys(b))
                @test all(j -> b[j][g.roles[j]] > 0, keys(b))
                @test close_to(b, shortcut_belief(v, RC_B))
            end
        end
    end
end
