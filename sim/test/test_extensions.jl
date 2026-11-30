# [extensions, written by Claude] Tests for the code added after v0 (rules.jl, engine.jl,
# models.jl, filter.jl, persona.jl, planners.jl). Included from runtests.jl.

using Random
using Werewolf: State, Rules, V0_RULES, V0_TALK_RULES, FULL_RULES, run_game, play_game, game_log,
                RandomAgent, GreedyAgent, bayes_belief, player_view, legal_actions, act,
                Tracker, update!, marginals, personality_marginals, sample_state, statement_likelihood,
                PERSONALITY_TYPES, persona_agents, BayesTeammate, PublicCache, FearPOMCP, game_stats,
                legal_x, night_deaths, n_players, Agent

const RC_X = Dict(:werewolf => 2, :seer => 1, :villager => 5)
ev_key(e) = (e.type, e.actor, e.target, e.payload, e.visible_to)

@testset "extensions: v0 rules replay play_game exactly" begin
    for seed in 1:150, bayes in (false, true)
        roles = State(RC_X, MersenneTwister(seed)).roles
        mk() = [bayes ? GreedyAgent(RC_X, bayes_belief) : RandomAgent() for _ in roles]
        s1, st1 = play_game(RC_X, mk(), MersenneTwister(seed))
        s2, st2 = run_game(V0_RULES, mk(), MersenneTwister(seed))
        @test map(ev_key, s1.history) == map(ev_key, s2.history)
        @test [st.subphase for st in st1] == [st.subphase for st in st2]
        @test s1.winner == s2.winner
    end
end

@testset "extensions: full game invariants (R3.7-R3.10, R4, R9)" begin
    for seed in 1:150
        rules = seed % 2 == 0 ? FULL_RULES : V0_TALK_RULES
        agents = seed % 3 == 0 ? Agent[a for a in persona_agents(rules; seed=seed)] : Agent[RandomAgent() for _ in 1:n_players(rules)]
        s, steps = run_game(rules, agents, MersenneTwister(seed))
        h = s.history
        @test s.winner in (:village, :werewolves)
        wolves_left = count(i -> s.in_game[i] && s.roles[i] == :werewolf, eachindex(s.roles))
        others_left = count(i -> s.in_game[i] && s.roles[i] != :werewolf, eachindex(s.roles))
        @test s.winner == :village ? wolves_left == 0 : wolves_left >= others_left
        @test count(e -> e.type == :game_end, h) == 1
        # each potion at most once, the witch only
        @test count(e -> e.type == :potion && e.payload[:kind] == :heal, h) <= 1
        @test count(e -> e.type == :potion && e.payload[:kind] == :poison, h) <= 1
        @test all(e -> s.roles[e.actor] == :witch, filter(e -> e.type == :potion, h))
        # dead players never act; every death is announced once with the true card
        dead = Set{Int}()
        for e in h
            if e.type in (:death_announced, :elimination)
                @test !(e.target in dead)
                @test e.payload[:role] == s.roles[e.target]
                push!(dead, e.target)
            elseif e.type in (:vote, :statement, :inspect, :potion, :spy) && e.actor !== nothing
                @test !(e.actor in dead)
            end
        end
        # a caught little girl dies at the next dawn; a healed victim survives the night
        for (k, e) in enumerate(h)
            if e.type == :spy && e.payload[:outcome] == :caught
                d = h[findnext(x -> x.type == :dawn, h, k)]
                @test e.actor in d.payload[:deaths]
            end
            if e.type == :potion && e.payload[:kind] == :heal
                d = h[findnext(x -> x.type == :dawn, h, k)]
                poisoned = [x.target for x in h[k:findnext(x -> x.type == :dawn, h, k)] if x.type == :potion && x.payload[:kind] == :poison]
                caught = [x.actor for x in h[k:findnext(x -> x.type == :dawn, h, k)] if x.type == :spy && x.payload[:outcome] == :caught]
                @test !(e.target in d.payload[:deaths]) || e.target in poisoned || e.target in caught
            end
        end
        # every statement is made by a living player once per day, and the log is valid
        log = game_log(s, steps; seed=seed, role_counts=rules.role_counts)
        @test isempty(check_log(log))
    end
end

@testset "extensions: statement model is a distribution" begin
    rules = V0_TALK_RULES
    s = State(rules, MersenneTwister(3))
    alive = collect(1:8)
    for speaker in 1:8, pers in vcat(PERSONALITY_TYPES, :none)
        total = statement_likelihood(s.roles, speaker, :quiet, nothing, alive, pers)
        for (name, j) in legal_x(s, speaker, :statement)
            name == :quiet && continue
            total += statement_likelihood(s.roles, speaker, name, j, alive, pers)
        end
        @test total ≈ 1 atol = 1e-12
    end
end

@testset "extensions: exact tracker = bayes_belief on v0; particle filter close to exact" begin
    for seed in 1:40
        roles = State(RC_X, MersenneTwister(seed)).roles
        s, _ = play_game(RC_X, [GreedyAgent(RC_X, bayes_belief) for _ in roles], MersenneTwister(seed))
        for i in 1:8
            v = player_view(s, i)
            b1, b2 = bayes_belief(v, RC_X), marginals(update!(Tracker(V0_RULES, i), v))
            @test all(isapprox(b1[j][r], b2[j][r]; atol=1e-9) for j in keys(b1) for r in keys(b1[j]))
        end
    end
    # incremental updates = one update with the whole view
    rules = V0_TALK_RULES
    s, _ = run_game(rules, persona_agents(rules; seed=5), MersenneTwister(5))
    v = player_view(s, 1)
    tr = Tracker(rules, 1)
    for k in 1:length(v)
        update!(tr, v[1:k])
    end
    b1, b2 = marginals(tr), marginals(update!(Tracker(rules, 1), v))
    @test all(isapprox(b1[j][r], b2[j][r]; atol=1e-9) for j in keys(b1) for r in keys(b1[j]))
    pm = personality_marginals(tr)
    @test all(isapprox(sum(values(d)), 1; atol=1e-9) for d in values(pm))
    world, pers = sample_state(tr, MersenneTwister(1); mine=:discreet)
    @test world[1] == s.roles[1] && pers[1] == :discreet
    # 13 players: the particle filter agrees with exact enumeration
    rules = FULL_RULES
    s, _ = run_game(rules, persona_agents(rules; seed=2), MersenneTwister(2))
    i = findfirst(==(:villager), s.roles)
    v = player_view(s, i)[1:end÷3]
    ex = marginals(update!(Tracker(rules, i; max_exact=10^6), v))
    pf = marginals(update!(Tracker(rules, i; seed=1), v))
    @test maximum(abs(ex[j][:werewolf] - pf[j][:werewolf]) for j in keys(ex)) < 0.15
    @test sum(abs(ex[j][:werewolf] - pf[j][:werewolf]) for j in keys(ex)) / length(ex) < 0.05
end

@testset "extensions: teammate model = Bayes greedy; planners play legal games" begin
    for seed in 1:20
        roles = State(RC_X, MersenneTwister(seed)).roles
        s, _ = play_game(RC_X, [GreedyAgent(RC_X, bayes_belief) for _ in roles], MersenneTwister(seed))
        p = copy(s); p.history = s.history[1:min(15, end)]; p.in_game = trues(8)
        for e in p.history
            e.type in (:death_announced, :elimination) && (p.in_game[e.target] = false)
        end
        for i in findall(p.in_game)
            v, legal = player_view(p, i), legal_actions(p, i, :vote)
            _, v1 = act(GreedyAgent(RC_X, bayes_belief), v, :vote, legal, MersenneTwister(1))
            _, v2 = act(BayesTeammate(PublicCache(RC_X)), v, :vote, legal, MersenneTwister(1))
            @test v1 ≈ v2
        end
    end
    rules = V0_TALK_RULES
    for seed in 1:4
        agents = Agent[a for a in persona_agents(rules; seed=seed)]
        roles = State(rules, MersenneTwister(seed)).roles
        agents[findfirst(==(:seer), roles)] = FearPOMCP(rules; n_sims=30, seed=seed)
        agents[findfirst(==(:werewolf), roles)] = FearPOMCP(rules; n_sims=30, seed=seed + 100)
        s, steps = run_game(rules, agents, MersenneTwister(seed))
        @test s.winner in (:village, :werewolves)
        @test isempty(check_log(game_log(s, steps; seed=seed, role_counts=rules.role_counts)))
    end
end
