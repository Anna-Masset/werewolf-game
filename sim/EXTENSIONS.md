# Extensions: what was cut from v0, now implemented

**Who wrote this:** everything on the `claude-extensions` branch below the line "written by Claude" in
each file was written by Claude (Opus 5.5) on 2026-11-29, at the author's request, to see the
differences with the v0 that the author coded herself (commit `ace4304` on `master`). Her files are
unchanged in behavior: `run_game(V0_RULES, …)` replays `play_game` event for event (tested), and the
new belief equals her `bayes_belief` on v0 views to 1e-15 (tested).

| file | what |
|---|---|
| `src/rules.jl` | `Rules`: role counts, statements, conversations, personalities, `p_see`, `p_caught`. Presets `V0_RULES`, `V0_TALK_RULES` (8 players + statements + personalities), `FULL_RULES` (13 players, the proposal's game) |
| `src/state.jl` (edited) | `State` gains personalities, potions, rules; the old constructors still work |
| `src/engine.jl` | every subphase: little girl, witch, multi-death dawn, conversations, statements; `run_game`, and a step-by-step simulator for planners |
| `src/models.jl` | personalities (`Persona`), fear, and the model of the others: P(statement \| role, personality), P(impression \| role, personality) |
| `src/filter.jl` | belief over roles **and** personalities: exact enumeration when ≤ 2500 deals, otherwise a particle filter with MH rejuvenation |
| `src/persona.jl` | `PersonaAgent`: the one decision engine, with personality and fear in the utility; `CheapPersona`, its cheap version for planners |
| `src/planners.jl` | `BayesTeammate` / `team_model` (teammate model for the v0 POMCP/QMDP), `FearPOMCP` (POMCP for any rules, fear in the reward) |
| `src/stats.jl` | behavior statistics of a game (claims, conformity, spying, potions, …) |
| `scripts/extensions.jl` | all the experiments below → `out/experiments/ext/*.csv`, example logs → `out/ext_logs/` |
| `test/test_extensions.jl` | regression vs v0, invariants of the full game, model normalization, PF vs exact, planners |
| `RULES.md` §13 | the `[full]` / `[v0+]` rule decisions |
| viewer + schema | optional step field `public_beliefs`; the thin gold ring uses it (no more leak of private beliefs) |

```bash
cd sim
julia --project=. -e 'using Pkg; Pkg.test()'                 # all tests (~1 min)
julia -t 8 --project=. scripts/extensions.jl all 1000         # every experiment (~1 h on 8 threads)
julia -t 8 --project=. scripts/extensions.jl fear 1000        # one of: wolves statements fear personality fearpomcp pf logs
```

---

## What each missing piece became

### 1. Fear and personalities (the title of the proposal)

**Personalities** (R1.3): `aggressive, discreet, manipulative, trusting`, uniform and independent
of the role, known only to their holder. A personality is 8 numbers (`models.jl`): how much they
talk, accuse vs defend, reveal themselves as the seer, bluff as a wolf, follow the crowd, react to
fear, and how suspicious they look in a conversation.

**One decision engine** (`PersonaAgent`): π(a | b) ∝ exp(U(b, a)/τ), a softened greedy choice on a
utility whose terms are weighted by the personality. b is the full Bayesian belief.

**Fear** grows as the village shrinks and as *the village suspects me*:
`f = clamp(scale · φ_personality · (1 − alive/n + threat), 0, 1)`, where
`threat = 2·(public P(I'm a wolf) − base rate)`. The public P comes from the second-order belief
(below). Fear makes a player talk less, follow the crowd more (conformity + f/2), keeps the seer from
revealing herself, makes a wolf vote out an accused packmate, keeps the little girl in bed, and
makes the witch keep her heal and poison sooner.

**Fear in a planner's reward** (`FearPOMCP`, proposal §2): `r = ±1 (team) + w·f·(±1 if I survive /
die)`, discounted by `γ = 1 − 0.3f` per round. So fear changes the reward and the discount, not the
choices directly.

### 2. The full game: 13 players, witch, little girl, conversations, statements

Night: seer → wolves → little girl peeks → witch heals → witch poisons → dawn (0–3 deaths). Day:
random pair conversations (private impressions) → statements in a random order (`quiet`,
`accuse j`, `defend j`, `claim_seer j` = "I'm the Seer, j is a wolf"; bluffs allowed) → vote →
runoff. Decisions in `RULES.md` §13.

### 3. The particle filter, and personalities in the belief

The hidden state is (σ, π): roles and personalities. With 4 personalities and 13 players that's
110,880 · 4¹² hypotheses for a villager. But personalities are independent of each other and of the
roles, and each likelihood term (a statement, an impression) depends on **one** player's
personality, so for a fixed deal they sum out exactly, player by player (Rao-Blackwellization):

    P(obs | σ) = Π_votes P(v | σ) · Π_j Σ_k P(π_j = k) Π_{evidence about j} P(e | σ, π_j = k)

The filter therefore only tracks deals. Exact enumeration below 2500 deals (every 8-player game; a
13-player wolf after the pack is revealed). Otherwise a particle filter (Reader 19.6): hard evidence
kills particles, soft evidence reweights them, and below ESS = N/2 they are resampled and moved by
Metropolis-Hastings swaps of two players' roles. This leaves the posterior invariant: the prior over
deals is uniform and the proposal is symmetric. Once few deals are left it switches to exact.
Personality posteriors come for free (`personality_marginals`).

### 4. Modeling teammates, second-order beliefs, planning wolves

- **Teammate model** (`BayesTeammate`): exactly your `GreedyAgent(bayes_belief)` (tested), but fast.
  The posterior given public events is cached and each player conditions on their private cards.
  `team_model(RC)` plugs into your `POMCPAgent` as its `model` (village or wolf side).
- **Second-order belief** (your village-ring idea): the *public belief*, the posterior from
  public events only. It's what any villager can assume the village believes. It's logged as
  `public_beliefs` and drawn as the thin ring, and PersonaAgent's fear reads it.
- **Planning wolves**: your QMDP and POMCP agents already worked for wolves (the team comes from the
  role); they had never been run. Here they run with the random model and with the teammate model.

---

## Results

1000 games per setting unless noted; ± = 95% interval. v0 numbers in the first table use the same
seeds (same deals) as `run_games.jl`.

### Planning wolves and the teammate model (v0, 8 players, votes only)

Village win rate. Rows: village agent; columns: wolf agent. *Italic* = your v0 runs (2000 games,
`out/experiments/matchups/`); POMCP = 200 simulations; POMCP-T = POMCP with the teammate model.

| village \ wolves | random | greedy | QMDP | POMCP | POMCP-T |
|---|---|---|---|---|---|
| random | *23.3%* | *13.4%* | 15.1% ± 2.2 | 13.3% ± 2.1 | 35.9% ± 3.0 |
| greedy (counting) | *35.5%* | *22.2%* | 22.4% ± 2.6 | 21.1% ± 2.5 | 47.4% ± 3.1 |
| greedy (Bayes) | *40.1%* | *50.9%* | 49.6% ± 3.1 | 51.3% ± 3.1 | **1.5% ± 0.8** |
| QMDP | *35%* | *35%* | | | 8.8% ± 1.8 |
| POMCP | *32.0%* | *36.8%* | | | 7.3% ± 1.6 |
| POMCP-T | 36.9% ± 3.0 | **48.5% ± 3.1** | | | 13.2% ± 2.1 |

- **The teammate model fixes most of POMCP's gap.** Imagining Bayes greedy teammates instead of
  random voters takes the POMCP village from 36.8% to 48.5% against greedy wolves (Bayes greedy:
  50.9%), and from 32.0% to 36.9% against random wolves. This confirms the explanation from the v0
  experiments: one ballot only matters if the planner expects its teammates to coordinate.
- **Planning wolves with a random model of the village are no better than greedy wolves** (QMDP
  and POMCP ≈ the greedy column). The wolves' belief is tiny (6 deals), so the plan, not the belief,
  is the bottleneck.
- **Planning wolves with the teammate model crush the Bayes greedy village (1.5%)**, because their
  model of it is exact. They manipulate a deterministic, predictable village. The same wolves are
  much *worse* than greedy wolves against villages they model wrongly (35.9% vs 13.4% against random,
  47.4% vs 22.2% against counting greedy). That's model mismatch in both directions, measured. The
  POMCP-T vs POMCP-T game (13.2%) is the planner-vs-planner baseline.

### Statements and personalities (8 players, PersonaAgents everywhere, fear scale 1)

| variant | village wins | seer survives |
|---|---|---|
| votes only | 33.6% ± 2.9 | 34% |
| + personalities (votes only) | 30.0% ± 2.8 | 34% |
| + statements | 48.2% ± 3.1 | 25% |
| + statements + personalities | 45.4% ± 3.1 | 21% |

Statements are worth +15 points to the village: the seer's knowledge finally reaches it. The seer
pays for it with her life more often.

### Fear (PersonaAgents everywhere; 13 players: 500 games)

| game | fear scale | village wins | seer reveals | quiet | votes on a wolf | wolves vote out a packmate | little girl peeks |
|---|---|---|---|---|---|---|---|
| 8p | 0 | 59.9% ± 3.0 | 39% | 43% | 55% | 0.00 | — |
| 8p | 1 | 45.4% ± 3.1 | 28% | 55% | 48% | 0.07 | — |
| 8p | 3 | 36.8% ± 3.0 | 15% | 72% | 43% | 0.14 | — |
| 13p | 0 | 81.0% ± 3.4 | 56% | 37% | 53% | 0.00 | 2.50 nights |
| 13p | 1 | 68.2% ± 4.1 | 44% | 46% | 47% | 0.26 | 2.23 |
| 13p | 3 | 46.4% ± 4.4 | 32% | 60% | 39% | 0.61 | 1.84 |

(Full table with 0.5 and 2: `out/experiments/ext/fear.csv`.) **A frightened village loses.** Fear
silences the seer, makes the village quieter and more conformist, and makes its ballots worse. The
wolves gain from fear even though they start betraying each other.

### Fear in the reward of a planning seer (8 players with statements, others PersonaAgents, 500 games)

| seer | village wins | seer reveals | seer survives |
|---|---|---|---|
| PersonaAgent | 45.6% ± 4.4 | 31% | 19% |
| FearPOMCP, fear 0 | 46.8% ± 4.4 | 46% | 28% |
| FearPOMCP, fear 1 | 43.6% ± 4.3 | 27% | 41% |
| FearPOMCP, fear 3 | 36.0% ± 4.2 | 17% | 49% |
| (FearPOMCP **wolves**, fear 1; persona seer) | 32.8% ± 4.1 | 22% | 29% |

The cleanest picture of the proposal's idea. With fear in its reward the same planner reveals
itself less, survives more than twice as often, and costs its village 11 points. Fear trades the
team's win for the agent's own survival. A fearless planning seer reveals more than the heuristic
one and survives more too (it times its claim). Planning wolves cut the village from ~46% to 33%.

### Personalities

13 players, fear scale 1, 500 games: how often a player's team wins, by role and personality
(`personality.csv`):

| | aggressive | discreet | manipulative | trusting |
|---|---|---|---|---|
| werewolf | **41%** | 28% | 29% | 28% |
| seer | 67% (survives 2%) | 57% (survives 29%) | **81%** | 70% |
| villager | **74%** | 65% | 71% | 62% |

8 players with statements, one personality for a whole side (`homogeneous.csv`):

| | aggressive | discreet | manipulative | trusting |
|---|---|---|---|---|
| village all X → village wins | **73.6%** | 13.6% | 60.1% | 13.5% |
| pack all X → village wins | 30.9% | 51.1% | 51.2% | 51.8% |

A silent (discreet) or credulous (trusting) village loses almost every game. Talking is how the
village coordinates. Aggressive wolves are the most dangerous. Manipulative wolves bluff a seer
claim in 53% of games but win no more than discreet ones: the Bayesian belief models bluffs
(P(claim | wolf, manipulative)), so the village discounts them.

### Particle filter vs exact (13 players, villager views, `pf.csv`)

| particles | MH sweeps | exact below | mean \|ΔP(wolf)\| | max | s / belief |
|---|---|---|---|---|---|
| exact enumeration | | | 0 | 0 | 1.70 |
| 200 | 2 | — | 0.037 | 0.25 | 0.03 |
| 600 | 4 | — | 0.019 | 0.12 | 0.17 |
| 1000 | 10 | — | 0.010 | 0.06 | 0.58 |
| **600 (default)** | **4** | **2500 deals** | **0.009** | **0.08** | **0.09** |
| 1000 | 5 | 2500 deals | 0.006 | 0.04 | 0.18 |

It converges to the exact belief as the number of particles grows, and is ~18× faster at the
default settings.

---

## Caveats (worth saying in the report)

- The PersonaAgent utilities are hand-designed. The personality effects are what those terms
  produce, not something learned. The model the beliefs assume (`models.jl`) deliberately differs
  from what the agents do (proposal §3, "we will measure the effect of this mismatch").
- The 13-player game is village-favored with PersonaAgents (81% without fear). Fear brings it to ~50%.
- `FearPOMCP` models the others with `CheapPersona` on a counting belief, and its simulated seer
  doesn't remember inspections made before the decision.
- POMCP wolves with the teammate model have an *exact* model of a Bayes greedy village (that's
  what the village is). The matchup table shows how much of their edge survives against other villages.
- Result CSVs: `out/experiments/ext/` (git-ignored) and a copy in `report/figures/data/ext/`.
- Example logs: `out/ext_logs/` (and four copied to `viewer/public/logs/ext_*.json`); the viewer's
  experiments page reads `viewer/public/results/summary.csv` (13-player games, fear scale 1).
