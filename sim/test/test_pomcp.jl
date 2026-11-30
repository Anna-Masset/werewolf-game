# Tests for the step-by-step simulator (src/game.jl) and the POMCP agent (src/agents.jl).
# Included from runtests.jl.

using Random
using Werewolf: State, Event, player_view, players_left, legal_actions, act, play_game, game_log,
                werewolves_kill, dawn, vote, seer_inspect, elimination,
                play_subphase, next_subphase, acts_in, advance, obs_key, rollout, runoff_due,
                RandomAgent, GreedyAgent, POMCPAgent

const RC_M = Dict(:werewolf => 2, :seer => 1, :villager => 5)
const TIE_M = Dict(1 => 2, 2 => 1, 3 => 1, 4 => 1, 5 => 2, 6 => 2, 7 => 2, 8 => 1)
rand_agents() = [RandomAgent() for _ in 1:8]

@testset "planning: step-by-step simulator and POMCP" begin
    s = State(RC_M, MersenneTwister(1))
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    vill = findall(==(:villager), s.roles)

    # ---- next_subphase: the order of a round, then the next round
    @test [next_subphase(x) for x in (:seer, :wolves, :dawn, :vote, :runoff)] == [:wolves, :dawn, :vote, :runoff, :seer]

    # ---- play_subphase: exactly one subphase
    t = play_subphase(s, :seer, rand_agents(), MersenneTwister(1))
    @test [e.type for e in t.history[length(s.history)+1:end]] == [:inspect]
    t = play_subphase(t, :wolves, rand_agents(), MersenneTwister(1))
    @test t.history[end].type == :wolf_target
    t = play_subphase(t, :dawn, rand_agents(), MersenneTwister(1))
    @test count(!, t.in_game) == 1
    @test play_subphase(t, :runoff, rand_agents(), MersenneTwister(1)).history == t.history   # no runoff due: nothing
    t2 = play_subphase(t, :vote, rand_agents(), MersenneTwister(1))
    @test count(e -> e.type == :vote, t2.history) == 7
    @test length(s.history) == 9 && all(s.in_game)                 # the input is never changed

    # ---- rollout still works (now built on play_subphase), ~23% for the village with random play
    wins = count(seed -> rollout(State(RC_M, MersenneTwister(seed)), rand_agents(), MersenneTwister(10^6 + seed), :seer) == :village, 1:3000)
    @test 0.19 < wins / 3000 < 0.27

    # ---- acts_in: who has to decide in which subphase
    @test acts_in(s, :seer, seer) && !acts_in(s, :seer, vill[1])
    @test acts_in(s, :wolves, wolves[1]) && !acts_in(s, :wolves, wolves[2])   # the first living wolf decides
    @test !acts_in(s, :dawn, vill[1])
    @test acts_in(s, :vote, vill[1])
    @test !acts_in(s, :runoff, vill[1])
    tied, _ = vote(s, TIE_M)
    @test acts_in(tied, :runoff, vill[1])
    one_wolf, _ = elimination(s, wolves[1], :elimination)
    @test acts_in(one_wolf, :wolves, wolves[2])                    # now the other wolf decides
    dead_v, _ = elimination(s, vill[1], :elimination)
    @test !acts_in(dead_v, :vote, vill[1])                         # the dead don't act

    # ---- advance: plays until `me` has to decide, and stops before that subphase
    t, sub = advance(s, rand_agents(), MersenneTwister(2), :seer, vill[1])
    @test sub == :vote                                             # a villager's first decision
    @test count(!, t.in_game) == 1                                 # the night happened
    @test !any(e -> e.type == :vote, t.history)                    # the vote didn't
    t, sub = advance(s, rand_agents(), MersenneTwister(2), :seer, seer)
    @test sub == :seer && t.history == s.history                   # she decides right away
    t, sub = advance(s, rand_agents(), MersenneTwister(2), :seer, wolves[1])
    @test sub == :wolves && t.history[end].type == :inspect        # after the seer, before the wolves
    t, sub = advance(dead_v, rand_agents(), MersenneTwister(2), :seer, vill[1])
    @test sub === nothing && t.winner in (:village, :werewolves)   # dead: plays to the end

    # ---- obs_key: deaths, revealed cards and inspections; not the individual votes
    after, _ = vote(s, Dict(v => (v == 3 ? 4 : 3) for v in 1:8))
    other, _ = vote(s, Dict(v => (v == 3 ? 5 : 3) for v in 1:8))
    new(t) = t.history[length(s.history)+1:end]
    @test obs_key(new(after), vill[1], :seer) == obs_key(new(other), vill[1], :seer)
    @test obs_key(new(after), vill[1], :seer) != obs_key(new(after), vill[1], :wolves)
    @test obs_key(new(after), vill[1], :seer) != obs_key(new(vote(s, Dict(v => (v == 4 ? 3 : 4) for v in 1:8))[1]), vill[1], :seer)
    insp, _ = seer_inspect(s, wolves[1])
    @test obs_key(new(insp), seer, :wolves) != obs_key(new(insp), vill[1], :wolves)   # only the seer sees it
    @test obs_key(new(insp), vill[1], :wolves) == obs_key(Event[], vill[1], :wolves)
    k = obs_key(new(after), vill[1], :seer)
    @test hash(k) == hash(obs_key(new(after), vill[1], :seer))     # usable as a Dict key

    # ---- POMCPAgent: a legal action, values in [-1, 1], reproducible, for every kind of decision
    after_dawn, _ = dawn(werewolves_kill(s, vill[1])[1])
    p = POMCPAgent(RC_M, 50)
    for (i, kind, st) in [(vill[2], :vote, after_dawn), (seer, :inspect, s), (wolves[1], :wolf_target, s),
                          (wolves[1], :vote, after_dawn), (vill[2], :runoff, vote(after_dawn, Dict(
                              p => (p == vill[2] ? vill[3] : p == vill[3] ? vill[2] : p in (seer, wolves[1], vill[4]) ? vill[2] : vill[3])
                              for p in players_left(after_dawn)))[1])]
        kind == :runoff && !runoff_due(st) && continue
        legal = legal_actions(st, i, kind)
        action, values = act(p, player_view(st, i), kind, legal, MersenneTwister(1))
        @test action in legal
        @test length(values) == length(legal)
        @test all(v -> -1 <= v <= 1, values)
        @test act(p, player_view(st, i), kind, legal, MersenneTwister(5)) == act(p, player_view(st, i), kind, legal, MersenneTwister(5))
    end
    # the seer who found a wolf votes for it, most of the time
    found, _ = seer_inspect(s, wolves[1])
    found, _ = dawn(werewolves_kill(found, vill[1])[1])
    votes = [act(POMCPAgent(RC_M, 300), player_view(found, seer), :vote, legal_actions(found, seer, :vote), MersenneTwister(k))[1] for k in 1:5]
    @test count(==(wolves[1]), votes) >= 3

    # ---- whole games with a POMCP village: they finish and the logs pass the checks
    for seed in 1:15
        roles = State(RC_M, MersenneTwister(seed)).roles
        agents = [r == :werewolf ? RandomAgent() : POMCPAgent(RC_M, 20) for r in roles]
        g, steps = play_game(RC_M, agents, MersenneTwister(seed))
        @test g.winner in (:village, :werewolves)
        @test isempty(check_log(game_log(g, steps; seed=seed, role_counts=RC_M)))
    end
    # with a model of the others that reads its view (greedy players inside the simulations)
    model = role -> role == :villager ? RandomAgent() : GreedyAgent(RC_M)
    for seed in 1:5
        roles = State(RC_M, MersenneTwister(seed)).roles
        agents = [r == :werewolf ? GreedyAgent(RC_M) : POMCPAgent(RC_M, 20, 1.0, model) for r in roles]
        g, steps = play_game(RC_M, agents, MersenneTwister(seed))
        @test g.winner in (:village, :werewolves)
    end
end
