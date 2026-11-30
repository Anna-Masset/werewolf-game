# julia --project=. scripts/vote_agreement.jl   (~30 s). Glue/diagnostic only.
# At village vote decisions from real games (bayes village vs greedy wolves), how often does POMCP vote
# for a player the Bayesian belief rates most likely to be a wolf?
using Werewolf, Random
using Werewolf: play_game, State, player_view, players_left, legal_actions, act, GreedyAgent, RandomAgent, POMCPAgent, bayes_belief
RC = Dict(:werewolf => 2, :seer => 1, :villager => 5)
GM = role -> role == :villager ? RandomAgent() : GreedyAgent(RC)
points = []
for seed in 1:60
    roles = State(RC, MersenneTwister(seed)).roles
    g, _ = play_game(RC, [r == :werewolf ? GreedyAgent(RC) : GreedyAgent(RC, bayes_belief) for r in roles], MersenneTwister(seed))
    for k in eachindex(g.history)
        g.history[k].type == :vote && g.history[k].actor !== nothing || continue
        i = g.history[k].actor; g.roles[i] == :werewolf && continue
        p = copy(g); p.history = g.history[1:k-1]; p.in_game = trues(8)
        for e in p.history; e.type in (:death_announced, :elimination) && (p.in_game[e.target] = false); end
        any(e -> e.type == :vote && e.actor == i, p.history[max(1,end-8):end]) && continue
        push!(points, (p, i))
    end
end
points = points[1:min(end, 150)]
function agree(agent)
    hits = 0; wolfhit = 0
    for (n, (p, i)) in enumerate(points)
        v = player_view(p, i); legal = legal_actions(p, i, :vote)
        b = bayes_belief(v, RC); w = [b[j][:werewolf] for j in legal]
        a = act(agent, v, :vote, legal, MersenneTwister(n))[1]
        hits += w[findfirst(==(a), legal)] >= maximum(w) - 1e-9
        wolfhit += p.roles[a] == :werewolf
    end
    return round(100hits / length(points), digits=1), round(100wolfhit / length(points), digits=1)
end
println(length(points), " village vote decisions; (% votes for a most-likely wolf, % votes for an actual wolf)")
for (name, ag) in [("bayes greedy", GreedyAgent(RC, bayes_belief)), ("random", RandomAgent()),
                   ("pomcp 200", POMCPAgent(RC, 200)), ("pomcp 200 greedy model", POMCPAgent(RC, 200, 1.0, GM)),
                   ("pomcp 1000", POMCPAgent(RC, 1000)), ("pomcp 1000 greedy model", POMCPAgent(RC, 1000, 1.0, GM))]
    println(rpad(name, 26), agree(ag))
end
