# [extensions, written by Claude] Which variant of the game is played (RULES.md).
#
# V0_RULES is the 8-player game of the project update and plays exactly like play_game
# (test_extensions.jl checks it). The other presets switch on the rules that were cut in v0:
# statements (R6), conversations (R5), personalities (R1.3), the witch and the little girl (R3.7–R3.10).

const PERSONALITY_TYPES = [:aggressive, :discreet, :manipulative, :trusting]

Base.@kwdef struct Rules
    role_counts::Dict{Symbol,Int}
    statements::Bool = false        # R6: one public statement per player per day, before the vote
    conversations::Bool = false     # R5: random pairs talk, each leaves a private impression
    personalities::Bool = false     # R1.3: each player has a hidden personality
    # personality of a player from their role (experiments use it to fix the mix);
    # `nothing` = independent and uniform over PERSONALITY_TYPES (R1.3 a)
    personality_of::Union{Nothing,Function} = nothing
    p_see::Float64 = 0.3            # R3.9: the little girl glimpses one living wolf
    p_caught::Float64 = 0.1         # R3.9: ... and, independently, is caught
end

n_players(r::Rules) = sum(values(r.role_counts))
has_role(r::Rules, role::Symbol) = get(r.role_counts, role, 0) > 0

const V0_COUNTS = Dict(:werewolf => 2, :seer => 1, :villager => 5)
const FULL_COUNTS = Dict(:werewolf => 3, :seer => 1, :witch => 1, :little_girl => 1, :villager => 7)

const V0_RULES = Rules(role_counts=V0_COUNTS)
# v0 + statements and personalities (still exact beliefs: 168 deals)
const V0_TALK_RULES = Rules(role_counts=V0_COUNTS, statements=true, personalities=true)
# the game of the proposal: 13 players, witch, little girl, conversations, statements, personalities
const FULL_RULES = Rules(role_counts=FULL_COUNTS, statements=true, conversations=true, personalities=true)

# Rules for a state built by the old positional constructor: v0 rules for its role counts
function rules_for(roles::Vector{Symbol})
    counts = Dict{Symbol,Int}()
    for r in roles
        counts[r] = get(counts, r, 0) + 1
    end
    return Rules(role_counts=counts)
end
