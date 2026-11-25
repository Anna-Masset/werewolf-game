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