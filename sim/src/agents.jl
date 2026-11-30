abstract type Agent end 
struct RandomAgent <: Agent end 


struct GreedyAgent <: Agent 
    role_counts::Dict{Symbol,Int}
    belief::Function
end

GreedyAgent(role_counts) = GreedyAgent(role_counts, counting_belief)

function act(agent::RandomAgent, view, kind, legal, rng)
    @assert !isempty(legal)

    action = rand(rng, legal)
    values = fill(1/length(legal), length(legal))
    return action, values
end

function act(agent::GreedyAgent, view, kind, legal, rng)
    @assert !isempty(legal)

    b = agent.belief(view, agent.role_counts)
    me = first(event.actor for event in view if event.type == :role_assigned)
    my_role = first(event.payload[:role] for event in view if event.type == :role_assigned && event.actor == me)

    if my_role == :werewolf
        values = [b[j][:seer] - b[j][:werewolf] for j in legal]   # packmate: 0 - 1 = -1
        best = [j for (j, v) in zip(legal, values) if v == maximum(values)]
        action = rand(rng, best)
    elseif kind == :inspect
        values = [b[j][:werewolf] < 1 ? b[j][:werewolf] : 0.0 for j in legal]
        best = [j for (j, v) in zip(legal, values) if v == maximum(values)]
        action = rand(rng, best)
    else
        values = [b[j][:werewolf] for j in legal]
        best = [j for (j, v) in zip(legal, values) if v == maximum(values)]
        action = rand(rng, best)
    end
    return action, values
end



# Plays knowing the true roles: the "MDP" policy that QMDP assumes from the next step on
struct OracleAgent <: Agent
    roles::Vector{Symbol}
end

function act(agent::OracleAgent, view, kind, legal, rng)
    me = first(event.actor for event in view if event.type == :role_assigned)
    if agent.roles[me] == :werewolf
        seers = filter(j -> agent.roles[j] == :seer, legal)          # the seer, if she's a legal target
        pool = isempty(seers) ? filter(j -> agent.roles[j] != :werewolf, legal) : seers
    elseif kind == :inspect
        pool = legal    # knowing everything, inspecting doesn't matter
    else
        pool = filter(j -> agent.roles[j] == :werewolf, legal)      # the wolves in legal
    end
    isempty(pool) && (pool = legal)
    return rand(rng, pool), fill(1 / length(legal), length(legal))
end

# Plays `first` the first time it's asked, then behaves like `then`
mutable struct FirstThen <: Agent
    first::Union{Int,Nothing}
    then::Agent
end

function act(agent::FirstThen, view, kind, legal, rng)
    if agent.first !== nothing
        action = agent.first
        agent.first = nothing                       # used up
        return action, fill(1 / length(legal), length(legal))
    end
    return act(agent.then, view, kind, legal, rng)
end

struct QMDPAgent <: Agent
    role_counts::Dict{Symbol,Int}
    n_samples::Int                                  # worlds sampled per decision
end

# Where the rollout starts for each kind of decision
const START_OF = Dict(:inspect => :seer, :wolf_target => :wolves, :vote => :vote, :runoff => :runoff)

function act(agent::QMDPAgent, view, kind, legal, rng)
    me = first(event.actor for event in view if event.type == :role_assigned)
    my_role = first(event.payload[:role] for event in view if event.type == :role_assigned && event.actor == me)
    my_team = my_role == :werewolf ? :werewolves : :village
    worlds, weights = weighted_worlds(view, agent.role_counts)
    values = zeros(length(legal))
    for _ in 1:agent.n_samples
        world = sample_world(worlds, weights, rng)
        seed = rand(rng, UInt32)                    # the same randomness for every action (see below)
        for (i, a) in enumerate(legal)
            agents = Agent[RandomAgent() for _ in world]       # the others: random
            agents[me] = FirstThen(a, OracleAgent(world))      # me: `a` now, then the oracle
            winner = rollout(state_from(view, world), agents, MersenneTwister(seed), START_OF[kind])
            values[i] += (winner == my_team ? 1 : -1) / agent.n_samples
        end
    end
    best = [j for (j, v) in zip(legal, values) if v == maximum(values)]
    action = rand(rng, best)
    return action, values
end

const KIND_OF = Dict(:seer => :inspect, :wolves => :wolf_target, :vote => :vote, :runoff => :runoff)

# One node of the tree: stats for each of my actions, and the children by observation
mutable struct Node
    N::Dict{Int,Int}              # action => times tried
    Q::Dict{Int,Float64}          # action => average value
    total::Int                    # simulations through this node
    children::Dict{Any,Node}      # observation => next node
end
Node() = Node(Dict{Int,Int}(), Dict{Int,Float64}(), 0, Dict{Any,Node}())

struct POMCPAgent <: Agent
    role_counts::Dict{Symbol,Int}
    n_sims::Int
    c::Float64                    # exploration constant for UCB
        model::Function           # role => the agent that plays that role in my simulations
end
POMCPAgent(role_counts, n_sims, c=1.0) = POMCPAgent(role_counts, n_sims, c, role -> RandomAgent())

# What I'd observe between two of my decisions: deaths, revealed cards, inspections I can see
# (not the individual votes), plus which decision comes next. A tuple, so it can be a Dict key.
obs_key(events, me, next_sub) =
    (Tuple((e.type, e.target, get(e.payload, :role, nothing)) for e in events
           if can_see(e, me) && e.type in (:inspect, :death_announced, :elimination)), next_sub)

# UCB: try every action once, then Q(a) + c * sqrt(log(total) / N(a))
function ucb_action(node::Node, legal, c, rng)
    unvisited = filter(a -> get(node.N, a, 0) == 0, legal)
    !isempty(unvisited) && return rand(rng, unvisited)
    scores = [get(node.Q, a, 0.0) + c * sqrt(log(node.total) / get(node.N, a, 0)) for a in legal]                
    return legal[argmax(scores)]
end

# One simulation from `node`, where `me` decides in subphase `sub` of state `s`.
# Returns the value (+1/-1) and updates the stats on the way back.
function simulate!(node::Node, s::State, sub::Symbol, me::Int, team::Symbol, agent::POMCPAgent, rng)
    legal = legal_actions(s, me, KIND_OF[sub])
    a = ucb_action(node, legal, agent.c, rng)

    agents = Agent[agent.model(role) for role in s.roles]   # the others: the model, by role
    agents[me] = FirstThen(a, agent.model(s.roles[me]))     # me: `a` now, then the model
    n_before = length(s.history)
    s = play_subphase(s, sub, agents, rng)
    s, next_sub = advance(s, agents, rng, next_subphase(sub), me)

    if next_sub === nothing                                 # the game ended
        v = s.winner == team ? 1.0 : -1.0                      # +1.0 if s.winner == team, else -1.0
    else
        key = obs_key(s.history[n_before+1:end], me, next_sub)
        if haskey(node.children, key)
            v = simulate!(node.children[key], s, next_sub, me, team, agent, rng)        # go deeper: simulate! from that child
        else
            node.children[key] = Node()                     # new branch: create it,
            winner = rollout(s, Agent[agent.model(role) for role in s.roles], rng, next_sub)
            v = winner == team ? 1.0 : -1.0                         # and use the rollout's result
        end
    end

    # back up: update total, N[a], and Q[a] as a running average
    node.total += 1
    node.N[a] = get(node.N, a, 0) + 1
    node.Q[a] = get(node.Q, a, 0.0) + (v - get(node.Q, a, 0.0)) / get(node.N, a, 0)         # old Q + (v - old Q) / N[a]   (old Q = get(node.Q, a, 0.0))
    return v
end

function act(agent::POMCPAgent, view, kind, legal, rng)
    me = first(event.actor for event in view if event.type == :role_assigned)
    my_role = first(event.payload[:role] for event in view if event.type == :role_assigned && event.actor == me)
    team = my_role == :werewolf ? :werewolves : :village
    worlds, weights = weighted_worlds(view, agent.role_counts)
    root = Node()
    for _ in 1:agent.n_sims
        s = state_from(view, sample_world(worlds, weights, rng))
        simulate!(root, s, START_OF[kind], me, team, agent, rng)
    end
    values = [get(root.Q, a, 0.0) for a in legal]
    best = [a for (a, v) in zip(legal, values) if v == maximum(values)]
    return rand(rng, best), values
end