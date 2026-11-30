# [extensions, written by Claude] Planners beyond v0.
#
# 1. A teammate model for the v0 planners. The v0 experiments showed POMCP loses to the Bayes greedy
#    village because it imagines its teammates voting at random, so one ballot barely matters.
#    BayesTeammate plays exactly like GreedyAgent(bayes_belief), but fast: the posterior over deals
#    given the PUBLIC events is computed once per public history (cached) and each player only
#    conditions it on what they know privately (own role, pack, inspections). Plug it into the v0
#    POMCPAgent / QMDP as `model` (team_model below), for the village side or the wolf side.
#
# 2. FearPOMCP: POMCP (Reader 22.5) for any Rules, on the general engine (engine.jl). Belief:
#    Tracker (roles + personalities). Model of the others: CheapPersona (the shared decision
#    engine on a counting belief). Reward (proposal §2): ±1 for the team, plus a survival term
#    that grows with fear, w·f·(±1 if I'm alive / dead at the end); fear also shortens the
#    horizon, γ = 1 − 0.3 f per round.

# ---------------------------------------------------------------- 1. teammate model (v0)

mutable struct PublicCache
    role_counts::Dict{Symbol,Int}
    store::Dict{UInt64,Tuple{Vector{Vector{Symbol}},Vector{Float64}}}
end
PublicCache(role_counts) = PublicCache(role_counts, Dict{UInt64,Tuple{Vector{Vector{Symbol}},Vector{Float64}}}())

# Posterior over deals given only public events (main votes, revealed cards): the v0 vote model
function public_posterior(cache::PublicCache, view)
    pub = [e for e in view if e.visible_to === :all &&
           e.type in (:vote, :death_announced, :elimination) && get(e.payload, :ballot, :main) == :main]
    key = hash([(e.type, e.actor, e.target, get(e.payload, :role, nothing)) for e in pub])
    get!(cache.store, key) do
        length(cache.store) > 20_000 && empty!(cache.store)
        known = Dict{Int,Symbol}(e.target => e.payload[:role] for e in pub if e.type != :vote)
        worlds = consistent_worlds(known, cache.role_counts)
        n = sum(values(cache.role_counts))
        weights = ones(length(worlds))
        alive = Set(1:n)
        for e in pub
            if e.type == :vote
                for k in eachindex(worlds)
                    weights[k] *= vote_likelihood(worlds[k], e.actor, e.target, alive, VOTE_EPS)
                end
            else
                delete!(alive, e.target)
            end
        end
        (worlds, weights)
    end
end

struct BayesTeammate <: Agent
    cache::PublicCache
end

function act(agent::BayesTeammate, view, kind, legal, rng)
    worlds, weights = public_posterior(agent.cache, view)
    known = known_roles(view)                       # own role, pack, inspections, cards
    pw = Dict(j => 0.0 for j in legal)              # P(wolf), P(seer) of each legal target
    ps = Dict(j => 0.0 for j in legal)
    total = 0.0
    for (w, x) in zip(worlds, weights)
        all(w[j] == r for (j, r) in known) || continue
        total += x
        for j in legal
            w[j] == :werewolf && (pw[j] += x)
            w[j] == :seer && (ps[j] += x)
        end
    end
    me = first(e.actor for e in view if e.type == :role_assigned)
    if known[me] == :werewolf                       # same rule as GreedyAgent for wolves
        values = [(ps[j] - pw[j]) / total for j in legal]
    elseif kind == :inspect
        values = [pw[j] / total < 1 ? pw[j] / total : 0.0 for j in legal]
    else
        values = [pw[j] / total for j in legal]
    end
    best = [j for (j, v) in zip(legal, values) if v >= maximum(values) - 1e-12]
    return rand(rng, best), values
end

# role => agent, for POMCPAgent's `model` argument: everyone plays the Bayes greedy policy
# (wolves too: for a wolf, Bayes greedy and counting greedy coincide)
team_model(role_counts) = (cache = PublicCache(role_counts); role -> BayesTeammate(cache))

# ---------------------------------------------------------------- 2. FearPOMCP (any rules)

mutable struct FirstThenX <: Agent
    first::Any
    then::Agent
end
function act(agent::FirstThenX, view, kind, legal, rng)
    if agent.first !== nothing && agent.first in legal
        a = agent.first
        agent.first = nothing
        return a, fill(1 / length(legal), length(legal))
    end
    return act(agent.then, view, kind, legal, rng)
end

# A full state from my view and a sampled (deal, personalities). Potions: exact if I'm the
# witch; otherwise guessed from the dawns (a dawn without deaths means the heal was used, a
# dawn with 2+ deaths that the little girl doesn't explain means the poison was used).
function state_from_x(view::Vector{Event}, world::Vector{Symbol}, pers::Vector{Symbol}, rules::Rules)
    n = length(world)
    in_game = trues(n)
    for e in view
        e.type in (:death_announced, :elimination) && (in_game[e.target] = false)
    end
    history = Event[]
    for i in 1:n
        payload = Dict{Symbol,Any}(:role => world[i])
        rules.personalities && (payload[:personality] = pers[i])
        push!(history, Event(:role_assigned, i, nothing, payload; visible_to=[i]))
    end
    wolves = findall(==(:werewolf), world)
    push!(history, Event(:pack_revealed, nothing, nothing, Dict{Symbol,Any}(:members => wolves), wolves))
    append!(history, [e for e in view if !(e.type in (:role_assigned, :pack_revealed))])
    me = first(e.actor for e in view if e.type == :role_assigned)
    if !has_role(rules, :witch)
        heal = poison = false
    elseif world[me] == :witch
        heal = !any(e -> e.type == :potion && e.payload[:kind] == :heal, view)
        poison = !any(e -> e.type == :potion && e.payload[:kind] == :poison, view)
    else
        dawns = [e for e in view if e.type == :dawn]
        heal = !any(d -> isempty(d.payload[:deaths]), dawns)
        poison = !any(d -> length(d.payload[:deaths]) >= 2 &&
                          !any(j -> world[j] == :little_girl, d.payload[:deaths]), dawns)
    end
    return State(copy(world), in_game, 0, :night, history, nothing, pers, heal, poison, rules)
end

struct FearPOMCP <: Agent
    rules::Rules
    n_sims::Int
    c::Float64
    fear_scale::Float64
    survive_weight::Float64      # w: weight of my own survival, times fear
    model_fear::Float64          # fear scale the model gives the others
    tracker::Ref{Union{Nothing,Tracker}}
    public::Ref{Union{Nothing,Tracker}}
    seed::UInt
end
FearPOMCP(rules; n_sims=200, c=1.0, fear_scale=1.0, survive_weight=1.0, model_fear=1.0, seed=0) =
    FearPOMCP(rules, n_sims, c, fear_scale, survive_weight, model_fear, Ref{Union{Nothing,Tracker}}(nothing),
              Ref{Union{Nothing,Tracker}}(nothing), UInt(seed))

mutable struct XNode
    N::Dict{Any,Int}
    Q::Dict{Any,Float64}
    total::Int
    children::Dict{Any,XNode}
end
XNode() = XNode(Dict{Any,Int}(), Dict{Any,Float64}(), 0, Dict{Any,XNode}())

function ucb_x(node::XNode, legal, c, rng)
    unvisited = filter(a -> get(node.N, a, 0) == 0, legal)
    !isempty(unvisited) && return rand(rng, unvisited)
    return legal[argmax([node.Q[a] + c * sqrt(log(node.total) / node.N[a]) for a in legal])]
end

# What I observe between two of my decisions: cards, inspections, glimpses, seer claims
obs_key_x(events, me, next_sub) =
    (Tuple((e.type, e.actor, e.target, get(e.payload, :role, get(e.payload, :outcome, nothing)))
           for e in events if can_see(e, me) &&
           (e.type in (:inspect, :death_announced, :elimination, :spy) ||
            (e.type == :statement && stmt_kind(e) == :claim_seer))), next_sub)

# Value of a finished simulated game for me
function terminal_value(s::State, me::Int, team::Symbol, f::Float64, agent::FearPOMCP, rounds::Int)
    v = (s.winner == team ? 1.0 : -1.0) + agent.survive_weight * f * (s.in_game[me] ? 1.0 : -1.0)
    return v * (1 - 0.3f)^rounds
end

rounds_between(events) = count(e -> e.type == :dawn, events)

function simulate_x!(node::XNode, s::State, sub::Symbol, me::Int, team::Symbol, f::Float64,
                     agent::FearPOMCP, rng, depth_rounds::Int)
    legal = legal_x(s, me, KIND_AT[sub])
    a = ucb_x(node, legal, agent.c, rng)
    model = CheapPersona(agent.rules, agent.model_fear, 0.1)
    agents = Agent[model for _ in s.roles]
    agents[me] = FirstThenX(a, model)
    n_before = length(s.history)
    s = play_sub(s, sub, agents, rng)[1]
    s, next = advance_x(s, agents, rng, next_sub(sub), me)
    new_events = @view s.history[n_before+1:end]
    r = depth_rounds + rounds_between(new_events)
    if next === nothing
        v = terminal_value(s, me, team, f, agent, r)
    else
        key = obs_key_x(new_events, me, next)
        if haskey(node.children, key)
            v = simulate_x!(node.children[key], s, next, me, team, f, agent, rng, r)
        else
            node.children[key] = XNode()
            n2 = length(s.history)
            s = advance_x(s, Agent[model for _ in s.roles], rng, next, 0)[1]
            v = terminal_value(s, me, team, f, agent, r + rounds_between(@view s.history[n2+1:end]))
        end
    end
    node.total += 1
    node.N[a] = get(node.N, a, 0) + 1
    node.Q[a] = get(node.Q, a, 0.0) + (v - get(node.Q, a, 0.0)) / node.N[a]
    return v
end

function act(agent::FearPOMCP, view, kind, legal, rng)
    me, my_role, my_pers = whoami(view)
    tr = agent.tracker[]
    (tr === nothing || tr.me != me) && (agent.tracker[] = tr = Tracker(agent.rules, me; seed=agent.seed))
    update!(tr, view)
    pub = agent.public[]
    pub === nothing && (agent.public[] = pub = Tracker(agent.rules, 0; seed=agent.seed))
    f = fear_now(agent.rules, view, marginals(update!(pub, public_events(view))), agent.fear_scale)
    team = my_role == :werewolf ? :werewolves : :village
    root = XNode()
    for _ in 1:agent.n_sims
        world, pers = sample_state(tr, rng; mine=my_pers)
        simulate_x!(root, state_from_x(view, world, pers, agent.rules), SUB_OF[kind], me, team, f, agent, rng, 0)
    end
    values = [get(root.Q, a, 0.0) for a in legal]
    best = [a for (a, v) in zip(legal, values) if v == maximum(values)]
    return rand(rng, best), values
end
