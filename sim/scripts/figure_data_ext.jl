# [extensions, written by Claude] Turns the extension experiments' CSVs (out/experiments/ext/, from
# scripts/extensions.jl) into the data files and LaTeX tables the final report reads
# (report/figures/data/ext_fig/). Rates in %. Glue only: reads numbers, writes tables.
#
#     julia --project=. scripts/figure_data_ext.jl
#     cd ../report/figures && latexmk -pdf fear.tex fear_behavior.tex planner.tex homogeneous.tex

const EXT = joinpath(@__DIR__, "..", "out", "experiments", "ext")
const RUNS = joinpath(@__DIR__, "..", "out", "experiments", "matchups")
const DATA = joinpath(@__DIR__, "..", "..", "report", "figures", "data", "ext_fig")
mkpath(DATA)

function read_csv(path)
    lines = filter(!isempty, readlines(path))
    header = split(lines[1], ",")
    return [Dict(zip(header, split(l, ","))) for l in lines[2:end]]
end
pct(x) = round(100 * parse(Float64, x), digits=1)
f1(x) = round(parse(Float64, x), digits=2)

function write_rows(name, header, rows)
    open(joinpath(DATA, name), "w") do io
        println(io, join(header, ","))
        foreach(r -> println(io, join(r, ",")), rows)
    end
end

# fear sweep, one file per game size
fear = read_csv(joinpath(EXT, "fear.csv"))
for game in ("8p", "13p")
    rows = [(r["fear_scale"], pct(r["village_win_rate"]), pct(r["ci95"]), pct(r["seer_claimed"]), pct(r["quiet_share"]),
             pct(r["village_hit"]), pct(r["conformity"]), f1(r["bus"]))
            for r in fear if r["game"] == game]
    write_rows("fear_$game.csv", ("fear", "win", "ci", "seer_reveals", "quiet", "hit", "conformity", "packmate_votes"), rows)
end

# planning seer with fear in its reward (index 1 = bottom bar group)
fp = read_csv(joinpath(EXT, "fearpomcp.csv"))
label = Dict("persona seer" => "{Heuristic seer}", "FearPOMCP seer fear 0" => "{POMCP seer, fear 0}",
             "FearPOMCP seer fear 1" => "{POMCP seer, fear 1}", "FearPOMCP seer fear 3" => "{POMCP seer, fear 3}",
             "FearPOMCP wolves fear 1" => "{POMCP wolves, fear 1}")
rows = [(k, label[r["setting"]], pct(r["village_win_rate"]), pct(r["ci95"]), pct(r["seer_survived"]), pct(r["seer_claimed"]))
        for (k, r) in enumerate(reverse(fp))]
write_rows("planner.csv", ("index", "setting", "win", "ci", "seer_survives", "seer_reveals"), rows)

# statements
st = read_csv(joinpath(EXT, "statements.csv"))
slabel = Dict("votes only" => "{Votes only}", "+ personalities (votes only)" => "{+ personalities}",
              "+ statements" => "{+ statements}", "+ statements + personalities" => "{+ statements + personalities}")
write_rows("statements.csv", ("index", "variant", "win", "ci", "seer_survives"),
           [(k, slabel[r["setting"]], pct(r["village_win_rate"]), pct(r["ci95"]), pct(r["seer_survived"])) for (k, r) in enumerate(reverse(st))])

# homogeneous sides
hom = read_csv(joinpath(EXT, "homogeneous.csv"))
write_rows("homogeneous.csv", ("index", "personality", "village_all", "village_ci", "pack_all", "pack_ci"),
           [(k, p, pct(v["village_win_rate"]), pct(v["ci95"]), pct(w["village_win_rate"]), pct(w["ci95"]))
            for (k, p) in enumerate(reverse(["aggressive", "discreet", "manipulative", "trusting"]))
            for v in hom if v["side"] == "village" && v["personality"] == p
            for w in hom if w["side"] == "wolves" && w["personality"] == p])

# LaTeX table: village win rate, village agent x wolf agent (v0 runs in italics)
names = Dict("random" => "Random", "greedy" => "Greedy (counting)", "bayes" => "Greedy (Bayes)", "qmdp" => "QMDP",
             "pomcp" => "POMCP", "pomcpT" => "POMCP-T")
cell = Dict{Tuple{String,String},String}()
for f in readdir(RUNS; join=true)
    r = read_csv(f)[1]
    haskey(names, r["village"]) && haskey(names, r["wolves"]) && (cell[(r["village"], r["wolves"])] = "\\textit{$(pct(r["village_win_rate"]))}")
end
for r in read_csv(joinpath(EXT, "matchups.csv"))
    cell[(r["village"], r["wolves"])] = string(pct(r["village_win_rate"]))
end
cell[("bayes", "pomcpT")] = "\\textbf{$(cell[("bayes", "pomcpT")])}"
open(joinpath(DATA, "matchups_rows.tex"), "w") do io
    for v in ("random", "greedy", "bayes", "qmdp", "pomcp", "pomcpT")
        println(io, names[v], " & ", join((get(cell, (v, w), "--") for w in ("random", "greedy", "qmdp", "pomcp", "pomcpT")), " & "), " \\\\")
    end
    println(io, "\\bottomrule")      # here, not after \input in the .tex (a rule after \input breaks)
end

# LaTeX table: team win rate (survival) by role and personality, 13 players
per = read_csv(joinpath(EXT, "personality.csv"))
open(joinpath(DATA, "personality_rows.tex"), "w") do io
    for (role, name) in (("werewolf", "Werewolf"), ("seer", "Seer"), ("witch", "Witch"), ("little_girl", "Little girl"), ("villager", "Villager"))
        cells = [let r = only(filter(x -> x["role"] == role && x["personality"] == p, per))
                     "$(pct(r["team_win_rate"])) ($(pct(r["survival"])))" end
                 for p in ("aggressive", "discreet", "manipulative", "trusting")]
        println(io, name, " & ", join(cells, " & "), " \\\\")
    end
    println(io, "\\bottomrule")
end

# LaTeX table: particle filter vs exact
pf = read_csv(joinpath(EXT, "pf.csv"))
open(joinpath(DATA, "pf_rows.tex"), "w") do io
    for r in pf
        r["particles"] == "exact" && (println(io, "Exact enumeration & -- & -- & 0 & 0 & $(round(parse(Float64, r["sec_per_belief"]), digits=2)) \\\\"); continue)
        println(io, join((r["particles"], r["sweeps"], r["exact_below"] == "0" ? "--" : r["exact_below"],
                          r["mean_abs_err"], r["max_abs_err"], round(parse(Float64, r["sec_per_belief"]), digits=3)), " & "), " \\\\")
    end
    println(io, "\\bottomrule")
end
println("wrote ", normpath(DATA))
