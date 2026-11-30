# Collects the experiment CSVs into the data files the report's figures read (report/figures/data/).
#
#     julia --project=. scripts/run_games.jl 2000 5            # all matchups -> out/experiments/matchups/
#     julia -t 8 --project=. scripts/sweep_pomcp.jl 1000        # -> out/experiments/pomcp_sweep.csv
#     julia --project=. scripts/figure_data.jl                  # -> report/figures/data/
#     cd ../report/figures && latexmk -pdf win_rates.tex search.tex
#
# Glue only: reads numbers, writes tables (rates in %).

const EXP = joinpath(@__DIR__, "..", "out", "experiments")
const DATA = joinpath(@__DIR__, "..", "..", "report", "figures", "data")

# village agent => label on the figure, in the order of the figure (top to bottom)
const AGENTS = [("random", "Random"), ("greedy", "Greedy (counting)"), ("bayes", "Greedy (Bayes)"),
                ("qmdp", "QMDP"), ("pomcp", "POMCP"), ("pomcpg", "POMCP, greedy model")]

function read_csv(path)
    lines = filter(!isempty, readlines(path))
    header = split(lines[1], ",")
    return [Dict(zip(header, split(l, ","))) for l in lines[2:end]]
end
pct(x) = round(100 * parse(Float64, x), digits=1)

mkpath(DATA)

# win rates by village agent, one row per agent, both wolf types
rows = Dict{Tuple{String,String},Dict}()
for f in readdir(joinpath(EXP, "matchups"); join=true)
    for r in read_csv(f)
        rows[(r["village"], r["wolves"])] = r
    end
end
open(joinpath(DATA, "win_rates.csv"), "w") do io
    println(io, "index,agent,vs_random,ci_random,vs_greedy,ci_greedy,games")
    for (k, (key, label)) in enumerate(reverse(AGENTS))          # pgfplots draws index 1 at the bottom
        r, g = rows[(key, "random")], rows[(key, "greedy")]
        println(io, join((k, "{$label}", pct(r["village_win_rate"]), pct(r["ci95"]),
                          pct(g["village_win_rate"]), pct(g["ci95"]), r["games"]), ","))
    end
end

# POMCP vs number of simulations (c = 1), one row per n_sims, both wolf types
sweep = filter(r -> r["c"] == "1.0", read_csv(joinpath(EXP, "pomcp_sweep.csv")))
open(joinpath(DATA, "search.csv"), "w") do io
    println(io, "n_sims,vs_random,ci_random,vs_greedy,ci_greedy,games")
    for n in sort(unique(parse(Int, r["n_sims"]) for r in sweep))
        r = only(filter(x -> x["n_sims"] == string(n) && x["wolves"] == "random", sweep))
        g = only(filter(x -> x["n_sims"] == string(n) && x["wolves"] == "greedy", sweep))
        println(io, join((n, pct(r["village_win_rate"]), pct(r["ci95"]),
                          pct(g["village_win_rate"]), pct(g["ci95"]), r["games"]), ","))
    end
end

# reference numbers the figures draw as lines (Bayes greedy village)
open(joinpath(DATA, "reference.tex"), "w") do io
    println(io, "\\def\\bayesVsRandom{$(pct(rows[("bayes", "random")]["village_win_rate"]))}")
    println(io, "\\def\\bayesVsGreedy{$(pct(rows[("bayes", "greedy")]["village_win_rate"]))}")
end
println("wrote ", normpath(DATA))
