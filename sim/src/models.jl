# [extensions, written by Claude] Personalities and the observation model of the others (B2).
#
# A personality is a handful of numbers. The same numbers are used twice:
#   - by PersonaAgent (persona.jl), the "one decision engine" every player runs, where they weight
#     the terms of its utility;
#   - by the belief (filter.jl), as the simple stochastic policy P(action | role, personality)
#     an agent assumes the others follow (proposal §3). The mismatch between the two is on purpose.
#
# Fear (proposal §2): f ∈ [0, 1] grows as the village shrinks and as the village suspects me
# (my second-order belief: the public P(I'm a wolf)). `fear` is how strongly a personality reacts.

struct Persona
    talk::Float64          # how much they speak in the debate
    accuse::Float64        # accuse rather than defend when they speak
    claim::Float64         # as the seer: how readily they reveal themselves
    bluff::Float64         # as a wolf: how readily they fake a seer claim
    conform::Float64       # weight of the crowd (accusations, claims) in their vote
    fear::Float64          # φ: how strongly fear grows
    susp_village::Float64  # P(seems suspicious in a conversation | village team)
    susp_wolf::Float64     # P(seems suspicious | werewolf)
end

const PERSONAS = Dict(
    #                     talk  accuse claim bluff conform fear  susp_v susp_w
    :aggressive   => Persona(0.90, 0.85, 0.80, 0.15, 0.20, 0.30, 0.45, 0.65),
    :discreet     => Persona(0.30, 0.50, 0.30, 0.05, 0.40, 1.00, 0.30, 0.50),
    :manipulative => Persona(0.70, 0.65, 0.50, 0.45, 0.30, 0.50, 0.35, 0.30),
    :trusting     => Persona(0.50, 0.40, 0.50, 0.05, 0.80, 0.70, 0.20, 0.45),
    :none         => Persona(0.60, 0.65, 0.50, 0.15, 0.40, 0.60, 0.30, 0.50))

persona(p::Symbol) = PERSONAS[p]

# R5.2: how a conversation partner comes across (used by the engine and by the belief)
p_suspicious(role::Symbol, pers::Symbol) =
    role == :werewolf ? persona(pers).susp_wolf : persona(pers).susp_village

impression_likelihood(verdict::Symbol, role::Symbol, pers::Symbol) =
    (p = p_suspicious(role, pers); verdict == :suspicious ? p : 1 - p)

# Fear level. shrink = share of the village that's gone; threat = how much more than at the start
# the village suspects me (public P(wolf) of me above the base rate). `scale` = 0 turns fear off.
function fear_level(pers::Symbol, n_start::Int, n_alive::Int, threat::Float64, scale::Float64)
    shrink = 1 - n_alive / n_start
    return clamp(scale * persona(pers).fear * (shrink + threat), 0.0, 1.0)
end

# ---------------------------------------------------------------- statement model

const EPS_WOLF = 0.05     # a wolf accuses / names a packmate
const RHO_DEFEND = 0.5    # a wolf's defense goes to a packmate
const DELTA_SEER = 0.3    # a seer's claim names a non-wolf (she found none, or got it wrong)
const ETA_FAKE = 0.02     # a non-seer villager claims to be the seer

# P(statement | world, speaker, personality), for the observer's belief.
# `alive`: who is alive when the statement is made. Each (role, personality) gives a proper
# distribution over every legal statement (quiet, accuse j, defend j, claim_seer j).
function statement_likelihood(world::Vector{Symbol}, speaker::Int, kind::Symbol, target,
                              alive, pers::Symbol)
    P = persona(pers)
    kind == :quiet && return 1 - P.talk
    others = 0; wolves = 0
    for j in alive
        j == speaker && continue
        others += 1
        world[j] == :werewolf && (wolves += 1)
    end
    non = others - wolves
    tw = world[target] == :werewolf
    role = world[speaker]
    # target distributions: `lean` = share of mass on wolves, split evenly within each group
    split(lean) = wolves == 0 ? 1 / non : non == 0 ? 1 / wolves : (tw ? lean / wolves : (1 - lean) / non)
    if role == :werewolf
        if kind == :claim_seer
            return P.talk * P.bluff * split(EPS_WOLF)
        elseif kind == :accuse
            return P.talk * (1 - P.bluff) * P.accuse * split(EPS_WOLF)
        else  # defend
            return P.talk * (1 - P.bluff) * (1 - P.accuse) * split(RHO_DEFEND)
        end
    elseif role == :seer
        if kind == :claim_seer
            return P.talk * P.claim * split(1 - DELTA_SEER)
        elseif kind == :accuse
            return P.talk * (1 - P.claim) * P.accuse * split(0.5)
        else
            return P.talk * (1 - P.claim) * (1 - P.accuse) * split(DELTA_SEER)
        end
    else
        if kind == :claim_seer
            return P.talk * ETA_FAKE / others
        elseif kind == :accuse
            return P.talk * (1 - ETA_FAKE) * P.accuse / others
        else
            return P.talk * (1 - ETA_FAKE) * (1 - P.accuse) / others
        end
    end
end

# Statement kind as the model sees it, from the event
stmt_kind(e::Event) = e.payload[:kind] == :claim_role ? :claim_seer : e.payload[:kind]
