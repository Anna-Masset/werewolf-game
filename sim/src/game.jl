function ask(s::State, agents::AbstractVector{<:Agent}, player::Int, kind::Symbol, rng::AbstractRNG)
    legal = legal_actions(s, player, kind)
    agent = agents[player]
    view = player_view(s, player)
    action, values = act(agent, view, kind, legal, rng)
    decision = Decision(player, kind, legal, values, findfirst(==(action), legal))
    return action, decision
end

# Each living player's belief, for the viewer's gauges
beliefs_of(s::State, role_counts, belief) =
    Beliefs(i => belief(player_view(s, i), role_counts) for i in players_left(s))

function play_game(role_counts::Dict{Symbol, Int}, agents::AbstractVector{<:Agent}, rng::AbstractRNG, belief=bayes_belief)
    s = State(role_counts, rng)
    steps = StepRecord[]
    push!(steps, StepRecord(0, :setup, :setup, copy(s.history); beliefs=beliefs_of(s, role_counts, belief)))

    round = 1
    # The order is always the same: night (inspect, kill), day (announce death, vote)
    while !is_over(s)
        alive = players_left(s)

        # NIGHT
        # Seer inspects a player 
        k = findfirst(player -> s.roles[player] == :seer, alive)
        if k !== nothing
            seer = alive[k]
            action, d = ask(s, agents, seer, :inspect, rng)
            s, ev = seer_inspect(s, action)
            push!(steps, StepRecord(round, :night, :seer, ev, [d]; beliefs=beliefs_of(s, role_counts, belief)))
        end
        
        # Werewolf kills a player
        k = findfirst(player -> s.roles[player] == :werewolf, alive)
        if k !== nothing
            werewolf = alive[k]
            action, d = ask(s, agents, werewolf, :wolf_target, rng)
            s, ev = werewolves_kill(s, action)
            push!(steps, StepRecord(round, :night, :wolves, ev, [d]; beliefs=beliefs_of(s, role_counts, belief)))
        end

        # DAY
        # Announce death
        s, ev = dawn(s)
        push!(steps, StepRecord(round, :day, :dawn, ev; beliefs=beliefs_of(s, role_counts, belief)))
        is_over(s) && break
        alive = players_left(s)

        # Vote
        ballots = Dict{Int, Int}()
        decisions = Decision[]
        for player in alive
            action, d = ask(s, agents, player, :vote, rng)
            ballots[player] = action
            push!(decisions, d)
        end
        s, ev = vote(s, ballots)
        push!(steps, StepRecord(round, :day, :vote, ev, decisions; beliefs=beliefs_of(s, role_counts, belief)))

        r = ev[findfirst(e -> e.type == :vote_result, ev)]
        if r.payload[:runoff]
            ballots = Dict{Int, Int}()
            decisions = Decision[]
            tied_candidates = runoff_candidates(s)
            for player in alive
                action, d = ask(s, agents, player, :runoff, rng)
                ballots[player] = action
                push!(decisions, d)
            end
            s, ev = runoff(s, ballots, rng)
            push!(steps, StepRecord(round, :day, :runoff, ev, decisions; beliefs=beliefs_of(s, role_counts, belief)))
        end
        round += 1
        
    end
    return s, steps
end

const SUBPHASES = (:seer, :wolves, :dawn, :vote, :runoff)

# Is a runoff due? Yes if the last vote result says so.
function runoff_due(s::State)
    k = findlast(e -> e.type == :vote_result, s.history)
    return k !== nothing && s.history[k].payload[:runoff]
end


# Plays exactly one subphase.
function play_subphase(s::State, sub::Symbol, agents::AbstractVector{<:Agent}, rng::AbstractRNG)
    alive = players_left(s)
    if sub == :seer
                k = findfirst(player -> s.roles[player] == :seer, alive)
                if k !== nothing
                    action, _ = ask(s, agents, alive[k], :inspect, rng)
                    s, _ = seer_inspect(s, action)
                end
            elseif sub == :wolves
                k = findfirst(player -> s.roles[player] == :werewolf, alive)
                action, _ = ask(s, agents, alive[k], :wolf_target, rng)
                s, _ = werewolves_kill(s, action)
            elseif sub == :dawn
                s, _ = dawn(s)
            elseif sub == :vote
                ballots = Dict{Int, Int}()
                for player in alive
                    action, _ = ask(s, agents, player, :vote, rng)
                    ballots[player] = action
                end
                s, _ = vote(s, ballots)
            elseif sub == :runoff && runoff_due(s)
                ballots = Dict{Int, Int}()
                for player in alive
                    action, _ = ask(s, agents, player, :runoff, rng)
                    ballots[player] = action    
                end 
                s, _ = runoff(s, ballots, rng)
            end
    return s
end

# The subphase after `sub`; after the runoff comes the next night's seer
next_subphase(sub::Symbol) = SUBPHASES[mod1(findfirst(==(sub), SUBPHASES) + 1, length(SUBPHASES))]

function rollout(s::State, agents::AbstractVector{<:Agent}, rng::AbstractRNG, start::Symbol)
    sub = start
    while !is_over(s)
        s = play_subphase(s, sub, agents, rng)
        sub = next_subphase(sub)
    end
    return s.winner
end

# Does player `me` have to decide in subphase `sub`?
function acts_in(s::State, sub::Symbol, me::Int)
    s.in_game[me] || return false                  # the dead never act
    alive = players_left(s)
    sub == :seer   && return s.roles[me] == :seer                   # me is the seer
    sub == :wolves && return alive[findfirst(player -> s.roles[player] == :werewolf, alive)] == me              # me is the FIRST living wolf (the one asked)
    sub == :vote   && return true
    sub == :runoff && return runoff_due(s)                   # a runoff is due
    return false                                   # :dawn
end

# Plays from `start` until `me` has to decide. Returns (state, that subphase),
# or (final state, nothing) if the game ends first.
function advance(s::State, agents::AbstractVector{<:Agent}, rng::AbstractRNG, start::Symbol, me::Int)
    sub = start
    while !is_over(s)
        acts_in(s, sub, me) && return s, sub                     
        s = play_subphase(s, sub, agents, rng)
        sub = next_subphase(sub)
    end
    return s, nothing
end



        