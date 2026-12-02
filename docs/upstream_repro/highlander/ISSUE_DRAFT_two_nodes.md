# Draft: a globally named child, after a netsplit heals or the owning Highlander is killed

(For derekkraan/highlander. Reproduction: `two_nodes.exs` next to this
file, `elixir two_nodes.exs`; it installs Highlander main from GitHub
and starts two `:peer` nodes.)

## Setup

Highlander main (e35ad71, 0.2.1), OTP 28, Elixir 1.21.0-rc.0. Two
nodes; on each a supervisor with one child, `{Highlander, {Child, arg}}`.
`Child` is a GenServer that traps exits. Two things are varied: whether
it is started with `name: {:global, :repro_child}`, and how long its
`terminate/2` takes (0 or 300 ms).

## What I see

**A. Netsplit and heal, child named `{:global, _}`, `terminate/2` takes 300 ms.**
During the split each node has a Highlander that owns a child. After
the nodes reconnect (5 of 5 runs each):

- Highlander with the default restart: one child is left, and on the
  other node the supervisor above Highlander has stopped (`:shutdown`). Nothing on that node would take
  over later.
- Highlander with `restart: :temporary`: no child and no Highlander on
  either node.

With no name on the child, or a child that stops at once, the result
was one child and a Highlander on each node (5 of 5).

What happens, as far as I can tell: `:global` resolves two names. For
the child's name its default resolver kills one child. For
`{Highlander, id}` `handle_conflict/3` sends `:name_conflict` to one
Highlander, which stops its supervisor and child. These can be the
children of different nodes. The supervisor whose child was killed
restarts it, gets `{:already_started, pid}` while the other child is
still in `terminate/2`, and gives up with `:shutdown`. Highlander traps
exits and has a `handle_info/2` clause only for
`{:EXIT, _, :name_conflict}`, so `{:EXIT, supervisor, :shutdown}` is a
FunctionClauseError, and `terminate/2` then exits with `:noproc` from
`Supervisor.stop/2`.

**B. The owning Highlander is killed (`Process.exit(pid, :kill)`), child named, `terminate/2` takes 300 ms.**
The Highlander on the other node gets the `DOWN`, registers, and
`{:ok, pid} = Supervisor.start_link(...)` in `start/1` fails with
`{:error, {:shutdown, {:failed_to_start_child, _, {:already_started, _}}}}`:
the old child is still alive, its supervisor has not finished stopping
it. In 5 of 5 runs the Highlanders on both nodes ran into this until
both supervisors above them stopped: no child, no Highlander.

**C. The same without a name on the child.** The new child starts
while the old one is still in `terminate/2`: two children are alive at
the same time for that long (5 of 5 runs), one afterwards.

## Questions

- Is a child with a `:global` name of its own supported under
  Highlander? If not, a sentence in the README would help; if so, A and
  B look unintended.
- Independent of names: should Highlander handle `{:EXIT, pid, reason}`
  of its own supervisor (A), and is the overlap in C expected when the
  owner is killed rather than stopped?
