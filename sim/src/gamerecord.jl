# Game record -> viewer log. Glue between the game loop and the log writer (gamelog.jl).
# No game logic here: the loop plays the game and fills a list of StepRecords;
# game_log turns them into a GameLog that the viewer can replay.
#
# Contract with the game loop:
#   - one StepRecord per subphase the loop runs (setup, seer, wolves, dawn, vote, runoff),
#     in order, holding the events that subphase returned (the same Events as in the history);
#   - one Decision per agent asked in that subphase: who, what kind, the legal targets it was
#     given, the values it returned, and the index of the target it chose;
#   - optionally the beliefs of the living players after the step (observer => target => role => p).
#
# Typical use, at the end of the game loop:
#     log = game_log(final_state, steps; seed=seed, role_counts=role_counts)
#     write_log("out/game_0001.json", log)

struct Decision
    player::Int
    kind::Symbol               # :inspect, :wolf_target, :vote, :runoff
    options::Vector            # the legal actions given to the agent, in the same order:
                               # targets (Int), or (name, target) tuples for the new kinds (engine.jl)
    values::Vector{Float64}    # the agent's value for each option
    chosen::Int                # index into options (1-based)
end

const Beliefs = Dict{Int,Dict{Int,Dict{Symbol,Float64}}}   # observer => target => role => p
const PublicBelief = Dict{Int,Dict{Symbol,Float64}}         # [extensions] target => role => p, public info only

struct StepRecord
    round::Int
    phase::Symbol              # :setup, :night, :day
    subphase::Symbol           # :setup, :seer, :wolves, :dawn, :vote, :runoff
    events::Vector{Event}
    decisions::Vector{Decision}
    beliefs::Beliefs
    causes::Dict{Int,Symbol}   # [extensions] cause of each death in this step, when it isn't the default
    public::PublicBelief       # [extensions] what the village can infer from public events (may be empty)
end

StepRecord(round, phase, subphase, events, decisions=Decision[]; beliefs=Beliefs(),
           causes=Dict{Int,Symbol}(), public=PublicBelief()) =
    StepRecord(round, phase, subphase, events, decisions, beliefs, causes, public)

const DEFAULT_NAMES = ["Amélie", "Bastien", "Camille", "Denis", "Élise", "Fabrice", "Gaëlle",
                       "Hugo", "Inès", "Julien", "Katia", "Léon", "Manon", "Nicolas", "Océane",
                       "Pierre", "Quentin", "Rose", "Samuel", "Théa", "Ulysse", "Valentine",
                       "William", "Yasmine"]

team_of(role::Symbol) = role == :werewolf ? :werewolves : :village

# The log has no "runoff" decision kind: a runoff ballot is a vote (the events say ballot=runoff).
# [extensions] the witch's two decisions are both "potion" decisions.
log_kind(kind::Symbol) = kind == :runoff ? :vote : kind in (:heal, :poison) ? :potion : kind

# [extensions] one decision option for the log: a target (old kinds) or a (name, target) tuple
log_option(k, t::Integer, v) = (action=k, target=t, value=v)
log_option(k, a::Tuple, v) = a[2] == 0 ? (action=a[1], target=nothing, value=v) : (action=a[1], target=a[2], value=v)

# Payload keys that hold player numbers, converted to "p01"-style ids for the log
const PLAYER_LIST_KEYS = (:members, :deaths, :candidates)
const PLAYER_KEYS = (:eliminated, :glimpsed)

function log_payload(payload::Dict{Symbol,Any})
    out = Dict{Symbol,Any}()
    for (k, v) in payload
        if k in PLAYER_LIST_KEYS
            out[k] = [pid(i) for i in v]
        elseif k in PLAYER_KEYS
            out[k] = pid(v)
        elseif k == :tally
            out[k] = Dict(pid(i) => n for (i, n) in v)
        else
            out[k] = v
        end
    end
    return out
end

# [extensions] step labels shown by the viewer for the new subphases
const SUBPHASE_LABEL = Dict(:spy => "little girl", :heal => "witch", :poison => "witch", :statements => "debate")

# Cause of a death, from the event that announces it
const DEATH_CAUSES = Dict(:death_announced => :wolves, :elimination => :vote)

function game_log(s::State, steps::Vector{StepRecord}; seed::Integer, role_counts,
                  names=DEFAULT_NAMES, title=nothing, config=Dict())
    @assert s.winner !== nothing "the game isn't over (no winner yet)"
    @assert length(names) >= length(s.roles) "not enough names for $(length(s.roles)) players"

    log = GameLog(seed=seed, role_counts=role_counts, config=config, title=title)
    for (i, role) in enumerate(s.roles)
        add_player!(log, i, names[i], role, team_of(role), s.personalities[i])
    end

    for st in steps
        begin_step!(log, st.round, st.phase; subphase=get(SUBPHASE_LABEL, st.subphase, st.subphase))
        for e in st.events
            payload = log_payload(e.payload)
            if e.type == :statement && e.target !== nothing      # [extensions] a line for the viewer
                payload[:text] = replace(STATEMENT_TEXT[e.payload[:kind] == :claim_role ? :claim_seer : e.payload[:kind]],
                                         "%s" => names[e.target])
            end
            add_event!(log, e.type, e.actor, e.target, payload; visible_to=e.visible_to)
            if haskey(DEATH_CAUSES, e.type)
                add_elimination!(log, e.target, get(st.causes, e.target, DEATH_CAUSES[e.type]))
            end
        end
        for d in st.decisions
            k = log_kind(d.kind)
            options = [log_option(k, a, v) for (a, v) in zip(d.options, d.values)]
            add_decision!(log, d.player, k, options, d.chosen)
        end
        for (observer, row) in st.beliefs
            set_beliefs!(log, observer, row)
        end
        isempty(st.public) || set_public_beliefs!(log, st.public)
    end

    finish!(log, s.winner)
    return log
end
