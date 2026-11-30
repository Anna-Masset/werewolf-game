module Werewolf
using Combinatorics

# Werewolf simulator. Each player is an agent with a belief over the hidden roles.
#
# Files:
#   gamelog.jl     writes game logs for the viewer (schema/game_log.schema.json)
#   gamerecord.jl  turns a played game (StepRecords) into a log (glue, no game logic)
# Your engine, models, beliefs and agents go in new files here; include them below.

include("gamelog.jl")
include("rules.jl")         # [extensions, Claude]
include("state.jl")
include("transitions.jl")
include("beliefs.jl")
include("agents.jl")
include("gamerecord.jl")
include("game.jl")
# [extensions, written by Claude] the parts that were cut from v0 (see EXTENSIONS.md)
include("models.jl")        # personalities, fear, P(statement | role, personality), impressions
include("engine.jl")        # every subphase: witch, little girl, conversations, statements
include("filter.jl")        # belief over roles and personalities: exact or particle filter
include("persona.jl")       # PersonaAgent: one decision engine, personality + fear in the utility
include("planners.jl")      # teammate model for the v0 planners, FearPOMCP for any rules
include("stats.jl")         # behavior statistics of a finished game (experiments)

export GameLog, add_player!, begin_step!, add_event!, set_belief!, set_beliefs!,
       add_decision!, add_elimination!, finish!, check_log, write_log, validate_with_viewer, pid

end
