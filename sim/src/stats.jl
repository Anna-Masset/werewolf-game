# [extensions, written by Claude] Behavior statistics of one finished game, read from its history
# (no game logic). Used by scripts/extensions.jl.

function game_stats(s::State)
    h = s.history
    n = length(s.roles)
    wolves = findall(==(:werewolf), s.roles)
    seer = findfirst(==(:seer), s.roles)
    lg = findfirst(==(:little_girl), s.roles)
    witch = findfirst(==(:witch), s.roles)
    stmts = [e for e in h if e.type == :statement]
    claims = [e for e in stmts if stmt_kind(e) == :claim_seer]
    main_votes = [e for e in h if e.type == :vote && e.payload[:ballot] == :main]
    village_votes = [e for e in main_votes if s.roles[e.actor] != :werewolf]
    elim = [e for e in h if e.type == :elimination]
    # conformity: share of village main ballots that go to the player accused most that day
    conform, n_conf = 0, 0
    day = Event[]
    for e in h
        e.type == :dawn && empty!(day)
        e.type == :statement && e.target !== nothing && stmt_kind(e) != :defend && push!(day, e)
        if e.type == :vote && e.payload[:ballot] == :main && s.roles[e.actor] != :werewolf && !isempty(day)
            counts = Dict{Int,Int}()
            for d in day
                counts[d.target] = get(counts, d.target, 0) + 1
            end
            top = maximum(values(counts))
            n_conf += 1
            conform += get(counts, e.target, 0) == top
        end
    end
    return (
        winner = s.winner,
        rounds = count(e -> e.type == :dawn, h),
        seer_claimed = seer !== nothing && any(e -> e.actor == seer, claims),
        seer_survived = seer !== nothing && s.in_game[seer],
        seer_killed_after_claim = seer !== nothing && any(e -> e.actor == seer, claims) &&
                                  any(e -> e.type == :wolf_target && e.target == seer, h),
        wolf_bluffs = count(e -> s.roles[e.actor] == :werewolf, claims),
        quiet_share = isempty(stmts) ? NaN : count(e -> stmt_kind(e) == :quiet, stmts) / length(stmts),
        village_hit = isempty(village_votes) ? NaN : count(e -> s.roles[e.target] == :werewolf, village_votes) / length(village_votes),
        conformity = n_conf == 0 ? NaN : conform / n_conf,
        wolves_voted_out = count(e -> s.roles[e.target] == :werewolf, elim),
        bus = count(e -> s.roles[e.actor] == :werewolf && s.roles[e.target] == :werewolf, main_votes),
        lg_spied = lg === nothing ? NaN : count(e -> e.type == :spy, h),
        lg_caught = lg !== nothing && any(e -> e.type == :spy && e.payload[:outcome] == :caught, h),
        heal_used = witch !== nothing && any(e -> e.type == :potion && e.payload[:kind] == :heal, h),
        heal_self = witch !== nothing && any(e -> e.type == :potion && e.payload[:kind] == :heal && e.target == witch, h),
        poison_wolf = witch !== nothing && any(e -> e.type == :potion && e.payload[:kind] == :poison && s.roles[e.target] == :werewolf, h),
        poison_used = witch !== nothing && any(e -> e.type == :potion && e.payload[:kind] == :poison, h),
    )
end
