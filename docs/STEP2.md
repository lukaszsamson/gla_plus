# Step 2 results

Callbacks that block in a nested `GenServer.call`.

| Scenario | Result |
|---|---|
| Two servers that call each other, both started | `NoWaitCycle` counterexample, 6 steps, ending at `ping_pong.ex:9` in both servers; found with no user property |
| Same, cycle invariant switched off | TLC `Deadlock` on the same state |
| Same, plus an unrelated counter server and client still running | `NoWaitCycle` still reported, before the bystander finishes |
| Only one server started | pass, client gets `:pong` |
| Server whose peer is itself | `NoCrash`: exits with `:calling_self` |
| Repair: hand the reply token to the peer with a cast, peer calls `GenServer.reply` | pass, both clients get `:pong` (132 distinct states) |
| "Repair" that casts but never replies | `Deadlock`: nothing blocks between servers, but the clients wait forever |
| BEAM witness, buggy | both servers blocked in `gen:do_call`, each with the other's ping queued |
| BEAM witness, repaired | both clients get `:pong` |

What this exercised beyond step 1: segments inside callbacks (a server frame
that waits and resumes), a busy server accumulating messages, `{:noreply, s}`
from `handle_call`, `GenServer.cast`, `GenServer.reply/2`, `handle_cast`.

Finding: process names become TLA+ constants and can collide with the
runtime's own identifiers (a server named `t` broke `Resolve(t)`). Names must
now have at least two characters and avoid a reserved list.

The repair uses a deferred reply (`GenServer.reply` from another process).
`NoWaitCycle` is still sound there because no process waits on a token held
by a third one, but the invariant does not track token holders in general;
see HLD 6.1.
