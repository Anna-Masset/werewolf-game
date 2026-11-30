# [extensions, written by Claude] The general engine: every subphase of RULES.md, for any Rules.
#
# One round: seer -> wolves -> little girl spies -> witch heals -> witch poisons -> dawn ->
# conversations -> statements -> vote -> runoff. A subphase that doesn't apply (no living seer,
# rules without statements, ...) is skipped without touching the rng, so with V0_RULES
# run_game plays exactly like play_game (same draws, same history; test_extensions.jl checks it).
#
# Same contract as the v0 transitions: functions take a state and return (new state, events),
# with no logging and no global randomness, so planners can run them on imagined states.
# Actions of the new kinds are tuples (name, target), target 0 = none:
#   :spy        (:spy, 0) / (:stay_in_bed, 0)
#   :heal       (:pass, 0) / (:heal, victim)
#   :poison     (:pass, 0) / (:poison, j)
#   :statement  (:quiet, 0) / (:accuse, j) / (:defend, j) / (:claim_seer, j)   ("I'm the seer, j is a wolf")

const SUBS = (:seer, :wolves, :spy, :heal, :poison, :dawn, :conversations, :statements, :vote, :runoff)
const NIGHT_SUBS = (:seer, :wolves, :spy, :heal, :poison)
next_sub(sub::Symbol) = SUBS[mod1(findfirst(==(sub), SUBS) + 1, length(SUBS))]
phase_of(sub::Symbol) = sub in NIGHT_SUBS ? :night : :day

# The kind of decision asked in each subphase, and back
const KIND_AT = Dict(:seer => :inspect, :wolves => :wolf_target, :spy => :spy, :heal => :heal,
                     :poison => :poison, :statements => :statement, :vote => :vote, :runoff => :runoff)
const SUB_OF = Dict(v => k for (k, v) in KIND_AT)

living(s::State, role::Symbol) = filter(i -> s.roles[i] == role, players_left(s))
first_living(s::State, role::Symbol) = (l = living(s, role); isempty(l) ? nothing : l[1])

# Events since the last dawn (tonight's, or today's after the dawn)
function since_dawn(h::AbstractVector{Event})
    k = findlast(e -> e.type == :dawn, h)
    return @view h[(k === nothing ? 1 : k + 1):end]
end
tonight(s::State) = since_dawn(s.history)

function tonight_victim(s::State)
    k = findlast(e -> e.type == :wolf_target, tonight(s))
    return k === nothing ? nothing : tonight(s)[k].target
end

# ---------------------------------------------------------------- night (full game)

# R3.4 + R3.7: same as werewolves_kill, and the witch (if alive) sees the victim too
function wolves_kill_x(s::State, target::Int)
    s2, ev = werewolves_kill(s, target)
    witch = first_living(s2, :witch)
    witch === nothing && return s2, ev
    e = ev[1]
    e2 = Event(e.type, e.actor, e.target, e.payload, sort(vcat(e.visible_to, witch)))
    s2.history[end] = e2
    return s2, [e2]
end

# R3.9: the little girl peeks (or not). Sees one random living wolf with p_see and, independently,
# is caught with p_caught. Caught: the wolves learn who she is (R3.10) and she dies at dawn.
function spy(s::State, peek::Bool, rng::AbstractRNG)
    lg = first_living(s, :little_girl)
    @assert lg !== nothing "no living little girl"
    peek || return copy(s), Event[]
    wolves = living(s, :werewolf)
    seen = rand(rng) < s.rules.p_see
    caught = rand(rng) < s.rules.p_caught
    payload = Dict{Symbol,Any}(:outcome => caught ? :caught : seen ? :glimpsed : :nothing)
    seen && (payload[:glimpsed] = rand(rng, wolves))
    e = Event(:spy, lg, nothing, payload, caught ? sort(vcat(lg, wolves)) : [lg])
    s2 = copy(s)
    push!(s2.history, e)
    return s2, [e]
end

# R3.8: each potion once per game; she may heal herself; both potions in one night are allowed
function heal(s::State)
    witch, victim = first_living(s, :witch), tonight_victim(s)
    @assert witch !== nothing && s.heal && victim !== nothing "can't heal now"
    s2 = copy(s)
    s2.heal = false
    e = Event(:potion, witch, victim, Dict{Symbol,Any}(:kind => :heal), [witch])
    push!(s2.history, e)
    return s2, [e]
end

function poison(s::State, target::Int)
    witch = first_living(s, :witch)
    @assert witch !== nothing && s.poison "can't poison now"
    @assert target != witch && s.in_game[target] "illegal poison target"
    s2 = copy(s)
    s2.poison = false
    e = Event(:potion, witch, target, Dict{Symbol,Any}(:kind => :poison), [witch])
    push!(s2.history, e)
    return s2, [e]
end

# Who dies tonight and why (R4.1): the victim unless healed, the poisoned player, the caught little girl
function night_deaths(s::State)
    causes = Dict{Int,Symbol}()
    victim = tonight_victim(s)
    healed = any(e -> e.type == :potion && e.payload[:kind] == :heal, tonight(s))
    victim !== nothing && !healed && (causes[victim] = :wolves)
    for e in tonight(s)
        e.type == :potion && e.payload[:kind] == :poison && (causes[e.target] = get(causes, e.target, :poison))
        e.type == :spy && e.payload[:outcome] == :caught && (causes[e.actor] = get(causes, e.actor, :caught_spying))
    end
    return causes
end

# R4.1, R4.2, R9.2: dawn with 0-3 deaths, sorted by player (the order says nothing about the
# cause), every card revealed, one win check after all the deaths.
# With one death and no witch this gives the same events as dawn().
function dawn_x(s::State)
    deaths = sort(collect(keys(night_deaths(s))))
    s2 = copy(s)
    events = [Event(:dawn, nothing, nothing, Dict{Symbol,Any}(:deaths => deaths))]
    for d in deaths
        s2.in_game[d] = false
        push!(events, Event(:death_announced, nothing, d, Dict{Symbol,Any}(:role => s2.roles[d])))
    end
    w = winner_check!(s2)
    w !== nothing && push!(events, w)
    append!(s2.history, events)
    return s2, events
end

# ---------------------------------------------------------------- day (full game)

# R5.1 (a) random pairs, the odd one out sits out; R5.2 each partner gets an impression of the
# other, suspicious with a probability set by the other's role and personality (persona.jl)
function conversations(s::State, rng::AbstractRNG)
    order = shuffle(rng, players_left(s))
    s2 = copy(s)
    events = Event[]
    for k in 1:2:length(order)-1
        a, b = order[k], order[k+1]
        push!(events, Event(:conversation, a, b, Dict{Symbol,Any}(), sort([a, b])))
        for (holder, other) in ((a, b), (b, a))
            p = p_suspicious(s.roles[other], s.personalities[other])
            verdict = rand(rng) < p ? :suspicious : :convincing
            push!(events, Event(:impression, holder, other, Dict{Symbol,Any}(:verdict => verdict), [holder]))
        end
    end
    append!(s2.history, events)
    return s2, events
end

const STATEMENT_TEXT = Dict(:quiet => "…", :accuse => "I think %s is a werewolf.",
                            :defend => "I trust %s.", :claim_seer => "I am the Seer. %s is a werewolf!")

# R6: one public statement; everyone hears it at once
function statement(s::State, speaker::Int, action::Tuple{Symbol,Int})
    name, j = action
    payload = Dict{Symbol,Any}(:kind => name == :claim_seer ? :claim_role : name)
    name == :claim_seer && (payload[:claimed_role] = :seer)
    e = Event(:statement, speaker, j == 0 ? nothing : j, payload)
    s2 = copy(s)
    push!(s2.history, e)
    return s2, [e]
end

# Living players who haven't spoken since the dawn (statements are sequential, R6.1 b)
function still_to_speak(s::State)
    spoke = Set(e.actor for e in tonight(s) if e.type == :statement)
    return filter(i -> !(i in spoke), players_left(s))
end

# ---------------------------------------------------------------- legal actions, all kinds

function legal_x(s::State, me::Int, kind::Symbol)
    kind in (:inspect, :vote, :wolf_target, :runoff) && return legal_actions(s, me, kind)
    others = filter(!=(me), players_left(s))
    kind == :spy && return [(:spy, 0), (:stay_in_bed, 0)]
    kind == :heal && return [(:pass, 0), (:heal, tonight_victim(s))]
    kind == :poison && return vcat([(:pass, 0)], [(:poison, j) for j in others])
    kind == :statement && return vcat([(:quiet, 0)], [(:accuse, j) for j in others],
                                      [(:defend, j) for j in others], [(:claim_seer, j) for j in others])
    error("Unknown action kind: $kind")
end

# Does player `me` decide in subphase `sub`?
function acts_at(s::State, sub::Symbol, me::Int)
    s.in_game[me] || return false
    sub == :seer && return s.roles[me] == :seer
    sub == :wolves && return first_living(s, :werewolf) == me
    sub == :spy && return s.roles[me] == :little_girl
    sub == :heal && return s.roles[me] == :witch && s.heal && tonight_victim(s) !== nothing
    sub == :poison && return s.roles[me] == :witch && s.poison
    sub == :statements && return s.rules.statements && me in still_to_speak(s)
    sub == :vote && return true
    sub == :runoff && return runoff_due(s)
    return false
end

function ask_x(s::State, agents::AbstractVector{<:Agent}, player::Int, kind::Symbol, rng::AbstractRNG)
    legal = legal_x(s, player, kind)
    action, values = act(agents[player], player_view(s, player), kind, legal, rng)
    k = findfirst(==(action), legal)
    @assert k !== nothing "player $player chose an illegal $kind: $action"
    return action, Decision(player, kind, legal, values, k)
end

# Plays one subphase. Returns (state, events, decisions); a skipped subphase returns no events.
function play_sub(s::State, sub::Symbol, agents::AbstractVector{<:Agent}, rng::AbstractRNG)
    is_over(s) && return s, Event[], Decision[]
    events, decisions = Event[], Decision[]
    if sub == :seer
        seer = first_living(s, :seer)
        if seer !== nothing
            a, d = ask_x(s, agents, seer, :inspect, rng)
            s, events = seer_inspect(s, a)
            push!(decisions, d)
        end
    elseif sub == :wolves
        wolf = first_living(s, :werewolf)
        a, d = ask_x(s, agents, wolf, :wolf_target, rng)
        s, events = wolves_kill_x(s, a)
        push!(decisions, d)
    elseif sub in (:spy, :heal, :poison)
        actor = first_living(s, sub == :spy ? :little_girl : :witch)
        if actor !== nothing && acts_at(s, sub, actor)
            a, d = ask_x(s, agents, actor, KIND_AT[sub], rng)
            push!(decisions, d)
            if sub == :spy
                s, events = spy(s, a[1] == :spy, rng)
            elseif a[1] != :pass
                s, events = sub == :heal ? heal(s) : poison(s, a[2])
            end
        end
    elseif sub == :dawn
        s, events = dawn_x(s)
    elseif sub == :conversations
        s.rules.conversations && ((s, events) = conversations(s, rng))
    elseif sub == :statements
        if s.rules.statements
            for speaker in shuffle(rng, still_to_speak(s))
                a, d = ask_x(s, agents, speaker, :statement, rng)
                s, ev = statement(s, speaker, a)
                append!(events, ev)
                push!(decisions, d)
            end
        end
    elseif sub == :vote
        ballots = Dict{Int,Int}()
        for player in players_left(s)
            a, d = ask_x(s, agents, player, :vote, rng)
            ballots[player] = a
            push!(decisions, d)
        end
        s, events = vote(s, ballots)
    elseif sub == :runoff && runoff_due(s)
        ballots = Dict{Int,Int}()
        for player in players_left(s)
            a, d = ask_x(s, agents, player, :runoff, rng)
            ballots[player] = a
            push!(decisions, d)
        end
        s, events = runoff(s, ballots, rng)
    end
    return s, events, decisions
end

# ---------------------------------------------------------------- simulator for planners

rollout_x(s::State, agents, rng, start::Symbol) = (s = advance_x(s, agents, rng, start, 0)[1]; s.winner)

# Plays from `start` until `me` has to decide (me = 0: until the end). Returns (state, subphase)
# or (final state, nothing).
function advance_x(s::State, agents::AbstractVector{<:Agent}, rng::AbstractRNG, start::Symbol, me::Int)
    sub = start
    while !is_over(s)
        # (statements: when I still have to speak, the simulation lets me speak first among
        # those left; the others speak after me, in a random order)
        me != 0 && acts_at(s, sub, me) && return s, sub
        s = play_sub(s, sub, agents, rng)[1]
        sub = next_sub(sub)
    end
    return s, nothing
end

# ---------------------------------------------------------------- the game loop

# Plays one game. `beliefs(s)` (optional) returns the Beliefs to log after each step, and
# `public(s)` the village's public belief (second-order ring in the viewer).
# Returns the final state and the StepRecords (see gamerecord.jl).
function run_game(rules::Rules, agents::AbstractVector{<:Agent}, rng::AbstractRNG;
                  beliefs=nothing, public=nothing)
    s = State(rules, rng)
    record(round, phase, sub, ev, dec=Decision[]; causes=Dict{Int,Symbol}()) =
        StepRecord(round, phase, sub, ev, dec; beliefs=beliefs === nothing ? Beliefs() : beliefs(s),
                   causes=causes, public=public === nothing ? PublicBelief() : public(s))
    steps = [record(0, :setup, :setup, copy(s.history))]
    round, sub = 1, :seer
    while !is_over(s)
        causes = sub == :dawn ? night_deaths(s) : Dict{Int,Symbol}()
        s, ev, dec = play_sub(s, sub, agents, rng)
        if !isempty(ev) || !isempty(dec)
            push!(steps, record(round, phase_of(sub), sub, ev, dec; causes=causes))
        end
        sub == :runoff && (round += 1)
        sub = next_sub(sub)
    end
    s.round = steps[end].round
    return s, steps
end
