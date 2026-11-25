# 1. What I know for sure: player => role
function known_roles(view::Vector{Event})
    known = Dict{Int,Symbol}()
    for event in view
        if event.type == :role_assigned
            known[event.actor] = event.payload[:role]
        elseif event.type == :pack_revealed
            for member in event.payload[:members]
                known[member] = :werewolf
            end
        elseif event.type == :inspect
            known[event.target] = event.payload[:role]
        elseif event.type == :death_announced || event.type == :elimination
            known[event.target] = event.payload[:role]
        end
    end
    return known
end

# 2. Every full deal (roles[i] for i in 1:n) that agrees with `known`
function consistent_worlds(known::Dict{Int,Symbol}, role_counts::Dict{Symbol,Int})
    n = sum(values(role_counts))
    unknown = setdiff(1:n, keys(known))
    remaining = Dict{Symbol,Int}()
    for (role, k) in role_counts
        remaining[role] = k - count(==(role), values(known))
    end
    roles_left = [role for (role, k) in remaining for _ in 1:k]
    worlds = Vector{Vector{Symbol}}()
    for permutation in multiset_permutations(roles_left)
        world = fill(:unknown, n)
        for (player, role) in known
            world[player] = role
        end
        for (i, player) in enumerate(unknown)
            world[player] = permutation[i]
        end
        push!(worlds, world)
    end
    return worlds
end

# 3. Marginals: for each other player j, the fraction of worlds where j has role r
function counting_belief(view::Vector{Event}, role_counts::Dict{Symbol,Int})
    me = first(event.actor for event in view if event.type == :role_assigned)
    known = known_roles(view)
    worlds = consistent_worlds(known, role_counts)
    beliefs = Dict{Int,Dict{Symbol,Float64}}()
    for j in 1:sum(values(role_counts))
        if j != me
            beliefs[j] = Dict{Symbol,Float64}()
            for role in keys(role_counts)
                beliefs[j][role] = count(world -> world[j] == role, worlds) / length(worlds)
            end
        end
    end
    return beliefs
end

function vote_likelihood(world, voter, target, alive, epsilon)
    others = [j for j in alive if j != voter]
    if world[voter] != :werewolf
        return 1 / length(others)
    end

    packmates = count(j -> world[j] == :werewolf, others)
    nonwolves = length(others) - packmates

    if packmates == 0
        return 1 / nonwolves
    elseif world[target] == :werewolf
        return epsilon / packmates
    else
        return (1 - epsilon) / nonwolves
    end
end 


function weighted_worlds(view::Vector{Event}, role_counts::Dict{Symbol,Int}; epsilon=0.1)
    n = sum(values(role_counts))        # ← add this line
    worlds = consistent_worlds(known_roles(view), role_counts)
    weights = ones(length(worlds))
    alive = Set(1:n)

    for event in view                                   # in order: `alive` is right at each vote
        if event.type == :death_announced || event.type == :elimination
            delete!(alive, event.target)         # 1. remove the dead player from `alive`
        elseif event.type == :vote && event.payload[:ballot] == :main
            for k in 1:length(worlds)
                weights[k] *= vote_likelihood(worlds[k], event.actor, event.target, alive, epsilon)                        # 2. the likelihood of this ballot in world k
            end
        end
    end    
    return worlds, weights
end


# Like counting_belief, but each world is weighted by how well it explains the main-vote ballots
function bayes_belief(view::Vector{Event}, role_counts::Dict{Symbol,Int}; epsilon=0.1)
    worlds, weights = weighted_worlds(view, role_counts; epsilon=epsilon)

    me = first(event.actor for event in view if event.type == :role_assigned)
    n = sum(values(role_counts))
    beliefs = Dict{Int,Dict{Symbol,Float64}}()
    
    for j in 1:n
        if j != me
            beliefs[j] = Dict{Symbol,Float64}()
            for role in keys(role_counts)
                matching = sum((weights[k] for k in 1:length(worlds) if worlds[k][j] == role); init=0.0)    # 3. total weight of the worlds where j has `role`
                beliefs[j][role] = matching / sum(weights)                  # 4. as a fraction of the total weight
            end
        end
    end
    return beliefs
end

# Draw one world with probability proportional to its weight
function sample_world(worlds, weights, rng::AbstractRNG)
    cs = cumsum(weights)
    r = rand(rng) * cs[end]
    k = findfirst(>=(r), cs)
    return worlds[k]                      # the k-th world
end