# [extensions, written by Claude] PersonaAgent: the one decision engine every player runs (B6).
#
# π(a | b) ∝ exp(U(b, a) / τ): a softened greedy choice (quantal response) on a utility whose
# terms are weighted by the player's personality and fear (models.jl). The belief b is the full
# belief over roles and personalities (filter.jl); the agent also keeps the *public* belief, what
# the village as a whole can infer, as its second-order belief "what the village thinks". Fear uses
# it: the more the village suspects me, the more afraid I get.
#
# What fear does (all in the utilities below):
#   statements: a fearful player talks less, and a fearful seer doesn't reveal herself;
#   votes: a fearful player follows the crowd (conformity + fear/2);
#   wolves: a fearful wolf throws an accused packmate under the bus;
#   little girl: a fearful little girl stays in bed (the risk of being caught weighs more);
#   witch: a fearful witch keeps her healing potion for herself, and poisons sooner.

mutable struct PersonaAgent <: Agent
    rules::Rules
    fear_scale::Float64           # 0 = no fear at all
    tau::Float64                  # temperature of the choice (0 = pure argmax)
    tracker::Union{Nothing,Tracker}
    public::Tracker               # shared by the players of a game (public events only)
    seed::UInt
    fear::Float64                 # fear at the last decision (for the experiments)
end

PersonaAgent(rules::Rules, public::Tracker; fear_scale=1.0, tau=0.1, seed=0) =
    PersonaAgent(rules, fear_scale, tau, nothing, public, UInt(seed), 0.0)

whoami(view) = (e = first(e for e in view if e.type == :role_assigned);
                (e.actor, e.payload[:role], get(e.payload, :personality, :none)))

public_events(view) = filter(e -> e.visible_to === :all, view)

alive_in(view, n) = (dead = Set(e.target for e in view if e.type in (:death_announced, :elimination));
                     [j for j in 1:n if !(j in dead)])

gumbel(rng) = -log(-log(rand(rng)))

p_role(b, j, r) = get(get(b, j, Dict{Symbol,Float64}()), r, 0.0)

# Players who claimed to be the seer (and are still alive)
claimers(view, alive) = Set(e.actor for e in view if e.type == :statement && stmt_kind(e) == :claim_seer && e.actor in alive)

# Today's public pressure on each player, in [0, 1]: accusations (a seer claim counts more if the
# village believes the claimer), minus defenses, plus the main-vote ballots before a runoff
function crowd_pressure(view, alive, pub)
    raw = Dict(j => 0.0 for j in alive)
    for e in since_dawn(view)
        (e.target === nothing || !(e.target in alive)) && continue
        if e.type == :statement
            k = stmt_kind(e)
            k == :accuse && (raw[e.target] += 1.0)
            k == :claim_seer && (raw[e.target] += 1.0 + 2.0 * p_role(pub, e.actor, :seer))
            k == :defend && (raw[e.target] -= 0.5)
        elseif e.type == :vote && get(e.payload, :ballot, :main) == :main
            raw[e.target] += 1.0
        end
    end
    m = maximum(values(raw); init=0.0)
    return Dict(j => m > 0 ? max(raw[j], 0.0) / m : 0.0 for j in alive)
end

# What a wolf fears in j: the village's special roles, and anyone who claims to be the seer
danger(b, j, claimed) = p_role(b, j, :seer) + p_role(b, j, :witch) + p_role(b, j, :little_girl) +
                        (j in claimed ? 0.5 : 0.0)

function act(agent::PersonaAgent, view, kind, legal, rng)
    me = whoami(view)[1]
    if agent.tracker === nothing || agent.tracker.me != me
        agent.tracker = Tracker(agent.rules, me; seed=agent.seed)
    end
    b = marginals(update!(agent.tracker, view))
    pub = marginals(update!(agent.public, public_events(view)))
    U, agent.fear = persona_utilities(agent.rules, view, kind, legal, b, pub, agent.fear_scale)
    noisy = [u + agent.tau * gumbel(rng) for u in U]
    return legal[argmax(noisy)], U
end

# Fear of `me` now: the village shrinks, and the village (public belief) suspects me
function fear_now(rules, view, pub, fear_scale)
    me, _, my_pers = whoami(view)
    n = n_players(rules)
    base_rate = rules.role_counts[:werewolf] / n
    threat = max(0.0, 2 * (p_role(pub, me, :werewolf) - base_rate))
    return fear_level(my_pers, n, length(alive_in(view, n)), threat, fear_scale)
end

# U(b, a) for every legal action, given my belief b and the public belief pub. Returns (U, fear).
function persona_utilities(rules::Rules, view, kind, legal, b, pub, fear_scale)
    me, my_role, my_pers = whoami(view)
    n = n_players(rules)
    alive = alive_in(view, n)
    f = fear_now(rules, view, pub, fear_scale)
    threat = max(0.0, 2 * (p_role(pub, me, :werewolf) - rules.role_counts[:werewolf] / n))
    P = persona(my_pers)
    crowd = crowd_pressure(view, alive, pub)
    claimed = claimers(view, alive)
    wolf = my_role == :werewolf
    c = clamp(P.conform + 0.5f, 0.0, 1.0)
    U = Float64[]

    if kind in (:vote, :runoff)
        for j in legal
            if !wolf
                push!(U, (1 - c) * p_role(b, j, :werewolf) + c * crowd[j])
            elseif p_role(b, j, :werewolf) > 0.999
                push!(U, -1 + 2f * crowd[j])                       # packmate: only to save myself
            else
                push!(U, (1 - c) * danger(b, j, claimed) + c * crowd[j])
            end
        end
    elseif kind == :wolf_target
        accused_us = Set(e.actor for e in since_dawn(view) if e.type == :statement && e.target !== nothing &&
                         stmt_kind(e) in (:accuse, :claim_seer) && p_role(b, e.target, :werewolf) > 0.999)
        U = [danger(b, j, claimed) + (j in accused_us ? 0.3 : 0.0) for j in legal]
    elseif kind == :inspect
        known(j) = maximum(values(b[j])) > 0.999
        U = [known(j) ? 0.0 : p_role(b, j, :werewolf) + (j in claimed ? 0.3 : 0.0) for j in legal]
    elseif kind == :spy
        wolves_alive = rules.role_counts[:werewolf] - count(e -> e.type in (:death_announced, :elimination) &&
                                                                       e.payload[:role] == :werewolf, view)
        found = count(j -> p_role(b, j, :werewolf) > 0.999, alive)
        v = 1 - found / max(wolves_alive, 1)
        U = [rules.p_see * v - rules.p_caught * (1 + 4f), 0.0]       # (spy, stay_in_bed)
    elseif kind == :heal
        victim = legal[2][2]
        U = [0.0, victim == me ? 2.0 : 0.4 + p_role(b, victim, :seer) + (victim in claimed ? 0.5 : 0.0) - 1.2f]
    elseif kind == :poison
        θ = 0.75 - 0.35f - 0.2 * (P.accuse - 0.5)
        U = [a[1] == :pass ? 0.0 : p_role(b, a[2], :werewolf) - θ for a in legal]
    elseif kind == :statement
        talk = P.talk * (1 - 0.6f)
        others = filter(!=(me), alive)
        mean_s = sum(p_role(b, j, :werewolf) for j in others) / length(others)
        for (name, j) in legal
            if name == :quiet
                push!(U, 1 - talk + (wolf ? 0.3 * threat : 0.0))
                continue
            end
            s = p_role(b, j, :werewolf)
            z = s - mean_s                                   # how much j stands out
            if !wolf
                u = name == :accuse ? 0.4 + 2P.accuse * z + 0.6c * crowd[j] - 0.3f :
                    name == :defend ? 0.25 - 2(1 - P.accuse) * z :
                    my_role == :seer ? P.claim * (1 - f) * (0.5 + 2z + (s > 0.999 ? 0.8 : 0.0)) : -1.0
            elseif s > 0.999                                 # packmate
                u = name == :accuse ? -0.5 + 2f * crowd[j] :
                    name == :defend ? 0.2 + (1 - P.accuse) * (1 - f) * crowd[j] : -1.0
            else
                d = danger(b, j, claimed)
                u = name == :accuse ? 0.4 + P.accuse * (d + c * crowd[j]) :
                    name == :defend ? 0.1 :
                    P.bluff * (1.5 + (j in claimed ? 1.5 : 0.0)) - 0.3
            end
            push!(U, talk * u)
        end
    else
        error("PersonaAgent: unknown kind $kind")
    end
    return U, f
end

# ---------------------------------------------------------------- the cheap version, for planners

# The same decision engine on a closed-form counting belief (no filter): known cards, and the
# remaining roles spread evenly over the unknown players. Planners use it as their model of the
# others ("simple stochastic policies set by role and personality", proposal §3).
struct CheapPersona <: Agent
    rules::Rules
    fear_scale::Float64
    tau::Float64
end

function quick_belief(view, rules::Rules, me::Int)
    n = n_players(rules)
    known = known_roles(view)
    for e in view
        e.type == :spy && haskey(e.payload, :glimpsed) && (known[e.payload[:glimpsed]] = :werewolf)
        e.type == :spy && e.payload[:outcome] == :caught && (known[e.actor] = :little_girl)
    end
    left = copy(rules.role_counts)
    for r in values(known)
        left[r] -= 1
    end
    n_unknown = n - length(known)
    b = Dict{Int,Dict{Symbol,Float64}}()
    for j in 1:n
        j == me && continue
        b[j] = haskey(known, j) ? Dict(r => (r == known[j] ? 1.0 : 0.0) for r in keys(rules.role_counts)) :
                                  Dict(r => k / n_unknown for (r, k) in left)
    end
    return b
end

function act(agent::CheapPersona, view, kind, legal, rng)
    me = whoami(view)[1]
    b = quick_belief(view, agent.rules, me)
    pub = quick_belief(public_events(view), agent.rules, 0)
    U, _ = persona_utilities(agent.rules, view, kind, legal, b, pub, agent.fear_scale)
    return legal[argmax([u + agent.tau * gumbel(rng) for u in U])], U
end

# One shared public tracker and a PersonaAgent per player
persona_agents(rules::Rules; fear_scale=1.0, tau=0.1, seed=0) =
    (pub = Tracker(rules, 0; seed=seed);
     [PersonaAgent(rules, pub; fear_scale=fear_scale, tau=tau, seed=hash((seed, i))) for i in 1:n_players(rules)])
