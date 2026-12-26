# A deadline expires with work still running

Run `mix run campaigns/deadlines/model.exs` from the repository root.
Pass case names to restrict the run. Each case runs on two local BEAM
peers and then under GLA+. The model uses a quiet clock. The remote
worker waits for a release message so that these checks do not depend
on sleeping for just longer than a timeout.

| Case | What the caller observes |
| --- | --- |
| `multi` | `GenServer.multi_call/4` times out on the remote node and drains an early local reply. The retry sees the remote operation committed. |
| `batch` | `:erpc.multicall/3` returns the remote timeout and local answer in input order. The remote worker still finishes. |
| `wait` | After `:erpc.wait_response/2` returns `:no_response`, the result is still retrievable. |
| `abandon` | Timing out in `:erpc.receive_response/2` abandons the reply. The remote effect still occurs. |
| `absolute` | A real caller-local absolute deadline expires. The model must refuse the VM-specific epoch. |
| `retry` and `dedup` | A timed-out `:erpc.call/3` can commit after a successful retry. An Agent records the same request twice unless its update checks the request ID. |

The checks require the expected results, an empty caller mailbox and no
leftover timers or monitors. The two negative controls must refute the
assumptions that a bad node cannot have committed and that a blind retry
executes only once. The repeated request uses one fixed ID. The example
does not establish durability or deduplication across an Agent restart.
