# [extensions, written by Claude] Belief over roles AND personalities, for any Rules (B3).
#
# Hidden state: the deal σ (roles) and the personalities π. Every piece of evidence an observer
# gets is either
#   - hard: a card seen (inspection, death, glimpse, own role, pack, a caught little girl), or a
#     player known not to be a wolf (the witch sees the victim);
#   - soft: a main-vote ballot (v0 model, vote_likelihood in beliefs.jl, no personality),
#     a statement (statement_likelihood, depends on the speaker's personality), or one of my
#     conversation impressions (impression_likelihood, depends on the partner's personality).
#
# Personalities are independent of the roles and of each other (R1.3 a), and each likelihood
# term depends on ONE player's personality. So for a deal σ they can be summed out exactly,
# player by player (Rao-Blackwellization):
#     P(obs | σ) = Π votes · Π_j Σ_k P(π_j = k) Π_{evidence about j} P(e | σ, π_j = k)
# and we only need a distribution over deals, never the K^n personality vectors.
#
# The deals: exact enumeration while there are at most MAX_EXACT consistent deals (the v0 game:
# 105 for a villager), otherwise a particle filter (Reader 19.6) whose particles are deals:
# hard evidence kills particles, soft evidence reweights them, and when the effective sample
# size drops below half, the particles are resampled and moved by Metropolis-Hastings swaps of
# two players' roles (which keeps the posterior invariant). Once few enough deals are left, it
# switches to exact enumeration.
#
# A Tracker is incremental: update!(tracker, view) only processes the events it hasn't seen.

const MAX_EXACT = 2500
const N_PARTICLES = 600
const VOTE_EPS = 0.1
const N_SWEEPS = 4

mutable struct Tracker
    rules::Rules
    me::Int                       # observer; 0 = the public (only events visible to all)
    n::Int
    kinds::Vector{Symbol}         # personality types (just [:none] without personalities)
    exact::Bool
    worlds::Vector{Vector{Symbol}}
    base::Vector{Float64}         # log P(personality-free evidence | world)
    pk::Array{Float64,3}          # [world, player, k] log P(evidence about the player | world, π = k)
    lse::Matrix{Float64}          # [world, player] log Σ_k P(k) exp(pk)
    logw::Vector{Float64}         # importance log-weights (exact: = total log-likelihood)
    known::Dict{Int,Symbol}       # hard constraints: exact roles
    notwolf::Set{Int}             # hard constraints: not a wolf
    alive::Vector{Int}
    seen::Vector{Event}
    rng::MersenneTwister
    n_particles::Int
    max_exact::Int                # enumerate when at most this many deals are left
    sweeps::Int                   # MH moves per particle after each resampling
end

function Tracker(rules::Rules, me::Int; seed=UInt(0), n_particles=N_PARTICLES, max_exact=MAX_EXACT, sweeps=N_SWEEPS)
    n = n_players(rules)
    kinds = rules.personalities ? PERSONALITY_TYPES : [:none]
    tr = Tracker(rules, me, n, kinds, true, Vector{Symbol}[], Float64[], zeros(0, n, length(kinds)),
                 zeros(0, n), Float64[], Dict{Int,Symbol}(), Set{Int}(), collect(1:n), Event[],
                 MersenneTwister(hash((seed, me))), n_particles, max_exact, sweeps)
    reset_worlds!(tr)
    return tr
end

total_loglik(tr::Tracker, w::Int) = tr.base[w] + sum(@view tr.lse[w, :])

# ---------------------------------------------------------------- constraints and deals

consistent(tr::Tracker, world) = all(world[j] == r for (j, r) in tr.known) &&
                                 all(world[j] != :werewolf for j in tr.notwolf)

function remaining_roles(tr::Tracker)
    left = copy(tr.rules.role_counts)
    for r in values(tr.known)
        left[r] -= 1
    end
    return [r for (r, k) in sort(collect(left)) for _ in 1:k]
end
free_players(tr::Tracker) = [j for j in 1:tr.n if !haskey(tr.known, j)]

# Number of deals consistent with the exact roles (ignores `notwolf`: an upper bound)
function n_deals(tr::Tracker)
    roles = remaining_roles(tr)
    c = factorial(big(length(roles)))
    for r in unique(roles)
        c ÷= factorial(big(count(==(r), roles)))
    end
    return c
end

# A deal drawn uniformly among the consistent ones (rejection on `notwolf`)
function random_deal(tr::Tracker)
    free, roles = free_players(tr), remaining_roles(tr)
    world = fill(:unknown, tr.n)
    for (j, r) in tr.known
        world[j] = r
    end
    for _ in 1:1000
        shuffle!(tr.rng, roles)
        for (i, j) in enumerate(free)
            world[j] = roles[i]
        end
        consistent(tr, world) && return copy(world)
    end
    error("no deal consistent with the constraints")
end

# Rebuilds the set of deals from the constraints, and their likelihood from the events seen
function reset_worlds!(tr::Tracker)
    if n_deals(tr) <= tr.max_exact
        tr.exact = true
        tr.worlds = filter(w -> consistent(tr, w), consistent_worlds(tr.known, tr.rules.role_counts))
    else
        tr.exact = false
        tr.worlds = [random_deal(tr) for _ in 1:tr.n_particles]
    end
    W, K = length(tr.worlds), length(tr.kinds)
    tr.base, tr.pk, tr.lse = zeros(W), zeros(W, tr.n, K), zeros(W, tr.n)
    for w in 1:W
        recompute!(tr, w)
    end
    tr.logw = tr.exact ? [total_loglik(tr, w) for w in 1:W] : zeros(W)
    return tr
end

# ---------------------------------------------------------------- evidence

# Adds one soft event's log-likelihood for world `w` (alive = who was alive then)
function add_soft!(tr::Tracker, w::Int, e::Event, alive)
    world = tr.worlds[w]
    if e.type == :vote
        tr.base[w] += log(vote_likelihood(world, e.actor, e.target, alive, VOTE_EPS))
    else
        j = e.type == :statement ? e.actor : e.target
        for (k, pers) in enumerate(tr.kinds)
            tr.pk[w, j, k] += log(e.type == :statement ?
                statement_likelihood(world, j, stmt_kind(e), e.target, alive, pers) :
                impression_likelihood(e.payload[:verdict], world[j], pers))
        end
        tr.lse[w, j] = logsumexp(@view(tr.pk[w, j, :])) - log(length(tr.kinds))
    end
end

is_soft(tr::Tracker, e::Event) =
    (e.type == :vote && get(e.payload, :ballot, :main) == :main && e.actor != tr.me) ||
    (e.type == :statement && e.actor != tr.me && e.target !== nothing) ||
    (e.type == :statement && e.actor != tr.me && length(tr.kinds) > 1) ||      # quiet: personality evidence
    (e.type == :impression && e.actor == tr.me)

# Hard evidence in an event, as (player, role) or (player, :notwolf) pairs
function hard_facts(tr::Tracker, e::Event)
    t = e.type
    t == :role_assigned && return [(e.actor, e.payload[:role])]
    t == :pack_revealed && return [(m, :werewolf) for m in e.payload[:members]]
    t in (:inspect, :death_announced, :elimination) && return [(e.target, e.payload[:role])]
    if t == :spy
        f = Tuple{Int,Symbol}[]
        haskey(e.payload, :glimpsed) && push!(f, (e.payload[:glimpsed], :werewolf))
        e.payload[:outcome] == :caught && push!(f, (e.actor, :little_girl))
        return f
    end
    t == :wolf_target && return [(e.target, :notwolf)]
    return Tuple{Int,Symbol}[]
end

# Recomputes world w's likelihood terms from every event seen so far
function recompute!(tr::Tracker, w::Int)
    tr.base[w] = 0.0
    tr.pk[w, :, :] .= 0.0
    tr.lse[w, :] .= 0.0
    alive = collect(1:tr.n)
    for e in tr.seen
        visible(tr, e) || continue
        if e.type in (:death_announced, :elimination)
            filter!(!=(e.target), alive)
        elseif is_soft(tr, e)
            add_soft!(tr, w, e, alive)
        end
    end
end

function logsumexp(x)
    m = maximum(x)
    return m == -Inf ? -Inf : m + log(sum(exp(v - m) for v in x))
end

# ---------------------------------------------------------------- particle moves

ess(logw) = (m = maximum(logw); w = exp.(logw .- m); sum(w)^2 / sum(abs2, w))

function resample!(tr::Tracker)
    W = length(tr.worlds)
    m = maximum(tr.logw)
    w = exp.(tr.logw .- m)
    cs = cumsum(w ./ sum(w))
    u = rand(tr.rng) / W
    idx = Int[]
    k = 1
    for i in 1:W                      # systematic resampling
        while k < W && cs[k] < u
            k += 1
        end
        push!(idx, k)
        u += 1 / W
    end
    tr.worlds = [copy(tr.worlds[i]) for i in idx]
    tr.base, tr.pk, tr.lse = tr.base[idx], tr.pk[idx, :, :], tr.lse[idx, :]
    tr.logw = zeros(W)
end

# Metropolis-Hastings: propose swapping the roles of a free player a and a free player b with a
# different role; accept with the likelihood ratio. The prior over deals is uniform and the
# proposal is symmetric (a swap doesn't change how many free players hold each role).
function rejuvenate!(tr::Tracker, sweeps::Int)
    free = free_players(tr)
    length(free) < 2 && return
    for w in eachindex(tr.worlds), _ in 1:sweeps
        world = tr.worlds[w]
        a = rand(tr.rng, free)
        partners = filter(j -> world[j] != world[a], free)
        isempty(partners) && continue
        b = rand(tr.rng, partners)
        old = (tr.base[w], tr.pk[w, :, :], tr.lse[w, :], total_loglik(tr, w))
        world[a], world[b] = world[b], world[a]
        if !consistent(tr, world)
            world[a], world[b] = world[b], world[a]
            continue
        end
        recompute!(tr, w)
        if log(rand(tr.rng)) > total_loglik(tr, w) - old[4]      # reject: undo
            world[a], world[b] = world[b], world[a]
            tr.base[w] = old[1]; tr.pk[w, :, :] = old[2]; tr.lse[w, :] = old[3]
        end
    end
end

# After new hard constraints: drop inconsistent deals; particles get resampled and moved
function constrain!(tr::Tracker)
    keep = [consistent(tr, w) for w in tr.worlds]
    if (tr.exact && !all(keep)) || (!tr.exact && n_deals(tr) <= tr.max_exact)
        # exact: filter; particles with few deals left: switch to exact
        if tr.exact
            idx = findall(keep)
            tr.worlds, tr.base, tr.pk, tr.lse, tr.logw = tr.worlds[idx], tr.base[idx], tr.pk[idx, :, :], tr.lse[idx, :], tr.logw[idx]
        else
            reset_worlds!(tr)
        end
        return
    end
    tr.exact && return
    if !any(keep)
        tr.worlds = [random_deal(tr) for _ in 1:tr.n_particles]
        for w in eachindex(tr.worlds)
            recompute!(tr, w)
        end
        tr.logw = [total_loglik(tr, w) for w in eachindex(tr.worlds)]
        resample!(tr)
        rejuvenate!(tr, 2tr.sweeps)
        return
    end
    tr.logw[.!keep] .= -Inf
    if ess(tr.logw) < tr.n_particles / 2
        resample!(tr)
        rejuvenate!(tr, tr.sweeps)
    end
end

# ---------------------------------------------------------------- update

visible(tr::Tracker, e::Event) = tr.me == 0 ? e.visible_to === :all : can_see(e, tr.me)

# Brings the tracker up to date with `view` (the observer's view, or any event list for the
# public tracker: only the events visible to all are used then)
function update!(tr::Tracker, view::AbstractVector{Event})
    k = length(tr.seen)
    if length(view) < k || (k > 0 && view[k] !== tr.seen[k])
        # not a continuation of what I've seen (a new game, a simulated state): start over
        tr.known, tr.notwolf, tr.alive, tr.seen = Dict{Int,Symbol}(), Set{Int}(), collect(1:tr.n), Event[]
        reset_worlds!(tr)
        k = 0
    end
    for e in @view view[k+1:end]
        push!(tr.seen, e)
        visible(tr, e) || continue
        facts = hard_facts(tr, e)
        new = false
        for (j, r) in facts
            if r == :notwolf
                haskey(tr.known, j) || j in tr.notwolf || (push!(tr.notwolf, j); new = true)
            elseif !haskey(tr.known, j)
                tr.known[j] = r
                delete!(tr.notwolf, j)
                new = true
            end
        end
        new && constrain!(tr)
        if e.type in (:death_announced, :elimination)
            filter!(!=(e.target), tr.alive)
        elseif is_soft(tr, e)
            for w in eachindex(tr.worlds)
                before = total_loglik(tr, w)
                add_soft!(tr, w, e, tr.alive)
                tr.logw[w] += total_loglik(tr, w) - before
            end
            !tr.exact && ess(tr.logw) < tr.n_particles / 2 && (resample!(tr); rejuvenate!(tr, tr.sweeps))
        end
    end
    return tr
end

# ---------------------------------------------------------------- reading the belief

function normalized_weights(tr::Tracker)
    m = maximum(tr.logw)
    w = exp.(tr.logw .- m)
    return w ./ sum(w)
end

# For each other player j: P(role of j = r). The public tracker covers every player.
function marginals(tr::Tracker)
    w = normalized_weights(tr)
    out = Dict{Int,Dict{Symbol,Float64}}()
    for j in 1:tr.n
        j == tr.me && continue
        d = Dict(r => 0.0 for r in keys(tr.rules.role_counts))
        for (k, world) in enumerate(tr.worlds)
            d[world[j]] += w[k]
        end
        out[j] = d
    end
    return out
end

# P(personality of j = k), averaged over the deals
function personality_marginals(tr::Tracker)
    w = normalized_weights(tr)
    out = Dict{Int,Dict{Symbol,Float64}}()
    for j in 1:tr.n
        j == tr.me && continue
        d = Dict(k => 0.0 for k in tr.kinds)
        for wi in eachindex(tr.worlds)
            post = exp.(@view(tr.pk[wi, j, :]) .- logsumexp(@view(tr.pk[wi, j, :])))
            for (k, pers) in enumerate(tr.kinds)
                d[pers] += w[wi] * post[k]
            end
        end
        out[j] = d
    end
    return out
end

# One (deal, personalities) drawn from the belief; my own personality is `mine`
function sample_state(tr::Tracker, rng::AbstractRNG; mine=:none)
    w = normalized_weights(tr)
    wi = something(findfirst(>=(rand(rng)), cumsum(w)), length(w))
    pers = fill(:none, tr.n)
    for j in 1:tr.n
        if j == tr.me
            pers[j] = mine
        elseif length(tr.kinds) > 1
            post = exp.(@view(tr.pk[wi, j, :]) .- logsumexp(@view(tr.pk[wi, j, :])))
            pers[j] = tr.kinds[something(findfirst(>=(rand(rng)), cumsum(post)), length(post))]
        end
    end
    return copy(tr.worlds[wi]), pers
end

# Convenience: a fresh belief from a view (like bayes_belief, for any Rules)
function full_belief(view::Vector{Event}, rules::Rules)
    me = first(e.actor for e in view if e.type == :role_assigned)
    return marginals(update!(Tracker(rules, me), view))
end
