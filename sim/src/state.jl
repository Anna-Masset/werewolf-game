using Random

# ---------------------------------------------------------------- events
# An immutable struct: once created, an event never changes.
struct Event
    type::Symbol                       
    actor::Union{Int,Nothing}
    target::Union{Int,Nothing}
    payload::Dict{Symbol,Any}
    visible_to::Union{Symbol,Vector{Int}} 
end

# A second constructor with a default for `visible_to`
Event(type, actor, target, payload=Dict{Symbol,Any}(); visible_to=:all) =
    Event(type, actor, target, payload, visible_to)

# ---------------------------------------------------------------- the state
# A mutable struct: fields can be changed after creation (s.round += 1).
mutable struct State
    roles::Vector{Symbol}  # hidden part: roles[i] = player i's role (never changes)
    in_game::BitVector     # in_game[i] = is player i still playing (a compact Vector{Bool})
    round::Int
    phase::Symbol          # :setup, :day, :night, :end
    history::Vector{Event} # everything that happened, with its visibility
    winner::Union{Symbol,Nothing}
    # [extensions, Claude] fields for the full game (src/rules.jl, src/engine.jl)
    personalities::Vector{Symbol}  # hidden too; :none when the rules have no personalities
    heal::Bool                     # the witch still has her healing potion
    poison::Bool                   # ... and her poison
    rules::Rules
end

# [extensions] the original 6-field constructor: no personalities, no potions, v0 rules
State(roles, in_game, round, phase, history, winner) =
    State(roles, in_game, round, phase, history, winner, fill(:none, length(roles)),
          false, false, rules_for(roles))

# Constructor: build the starting state from the list of roles and an rng.
function State(role_numbers::Dict, rng::AbstractRNG)
    # Deal a random role to each player: :villager, :werewolf and :seer 
    n = sum(values(role_numbers))
    role_list = [fill(role, k) for (role, k) in sort(collect(role_numbers))]
    roles = shuffle!(rng, reduce(vcat, role_list))
    s = State(roles, trues(n), 0, :setup, Event[], nothing)
    for i in 1:n
        push!(s.history, Event(:role_assigned, i, nothing, Dict{Symbol,Any}(:role => roles[i]);
                               visible_to=[i]))
    end
    werewolves = findall(==(:werewolf), s.roles)
    pack_revealed = Event(:pack_revealed, nothing, nothing, Dict{Symbol,Any}(:members => werewolves), werewolves)
    push!(s.history, pack_revealed)
    return s
end

# [extensions, Claude] The starting state for any Rules. Deals the roles exactly like the
# constructor above (same rng draws), then the personalities (R1.3) if the rules have them.
# Each player knows their own personality: it's in their role_assigned payload.
function State(rules::Rules, rng::AbstractRNG)
    s = State(rules.role_counts, rng)
    s.rules = rules
    s.heal = s.poison = has_role(rules, :witch)
    if rules.personalities
        pick = rules.personality_of === nothing ? (role, rng) -> rand(rng, PERSONALITY_TYPES) : rules.personality_of
        s.personalities = [pick(role, rng) for role in s.roles]
        for (k, e) in enumerate(s.history)
            if e.type == :role_assigned
                s.history[k] = Event(:role_assigned, e.actor, nothing,
                                     Dict{Symbol,Any}(:role => e.payload[:role], :personality => s.personalities[e.actor]);
                                     visible_to=e.visible_to)
            end
        end
    end
    return s
end

# ---------------------------------------------------------------- copy
# POMCP-style planners copy states a lot. `copy` the vectors so the two states don't share
# them. Events are immutable, so copying the history vector (not each event) is enough.
Base.copy(s::State) = State(s.roles, copy(s.in_game), s.round, s.phase,
                                  copy(s.history), s.winner,
                                  s.personalities, s.heal, s.poison, s.rules)   # [extensions] new fields

# A full game state built from what I've seen, with a guessed role assignment.
# It's what the planner simulates on. It never touches the real state.
function state_from(view::Vector{Event}, world::Vector{Symbol})
    in_game = trues(length(world))
    for event in view
        if event.type == :death_announced || event.type == :elimination
            in_game[event.target] = false
        end
    end

    history = Event[]
    for i in 1:length(world)
        push!(history, Event(:role_assigned, i, nothing, Dict{Symbol,Any}(:role => world[i]);
                             visible_to=[i]))
    end

    werewolves = findall(==(:werewolf), world)
    pack_revealed = Event(:pack_revealed, nothing, nothing, Dict{Symbol,Any}(:members => werewolves), werewolves)
    push!(history, pack_revealed)

    append!(history, [e for e in view if !(e.type in (:role_assigned, :pack_revealed))])

    return State(copy(world), in_game, 0, :night, history, nothing)
end

# ---------------------------------------------------------------- rules (not state)
# Rules are constants and functions next to the state, not fields in it.
const PHASE_ORDER = (:setup, :night, :day, :end)

players_left(s::State) = findall(s.in_game)        # indices where in_game is true
is_over(s::State) = s.phase == :end

# ---------------------------------------------------------------- views
# What player i sees: the events visible to them. Agents get this, never the state.
can_see(e::Event, i::Int) = e.visible_to === :all || i in e.visible_to
player_view(s::State, i::Int) = filter(e -> can_see(e, i), s.history)

# ---------------------------------------------------------------- winner check
function winner_check!(s::State)
    werewolves_left = length(filter(x -> s.roles[x] == :werewolf, players_left(s)))
    villagers_left = length(filter(x -> s.roles[x] != :werewolf, players_left(s)))
    if werewolves_left == 0
        s.phase = :end
        s.winner = :village
        return Event(:game_end, nothing, nothing, Dict{Symbol,Any}(:winner => s.winner))
    elseif villagers_left <= werewolves_left
        s.phase = :end
        s.winner = :werewolves
        return Event(:game_end, nothing, nothing, Dict{Symbol,Any}(:winner => s.winner))
    end
    return
end 

# ---------------------------------------------------------------- transitions
# A player is voted out or eaten by the wolves
function elimination(s::State, target::Int, type::Symbol)
    s2 = copy(s)
    @assert s2.in_game[target] "can't eliminate a player who's already out"
    s2.in_game[target] = false
    events = [Event(type, nothing, target, Dict{Symbol,Any}(:role => s2.roles[target]))]
    winner_check = winner_check!(s2)
    if winner_check !== nothing
        push!(events, winner_check)
    end
    append!(s2.history, events)
    return s2, events
end
