# Ranch admission after a connection exits

Phoenix's Cowboy2 adapter calls `Plug.Cowboy.child_spec/1`. Plug Cowboy
builds a Ranch listener child spec with a Cowboy protocol. This campaign
exercises the Ranch layer with a one-byte echo protocol so the driver can
identify the worker for each connection. Phoenix's Bandit adapter uses
Thousand Island. Broadway uses GenStage for pipeline back-pressure and
doesn't participate in this listener.

Run from the GLA+ root with an unpacked Ranch package containing
`ebin/ranch.app` and `src/`. Tested on OTP 28 with Ranch 2.2.0 and 2.4.0.
With a local Hex cache, installed GLA+ dependencies and TLC available,
both runs work offline.

```sh
mkdir -p _gla/ranch-2.4.0
tar -xOf ~/.hex/packages/hexpm/ranch-2.4.0.tar contents.tar.gz | tar -xz -C _gla/ranch-2.4.0
elixir campaigns/ranch/loopback.exs _gla/ranch-2.4.0
MIX_ENV=test mix run campaigns/ranch/check.exs _gla/ranch-2.4.0
```

## Loopback on the BEAM

Each case starts a fresh listener on 127.0.0.1 with an ephemeral port,
one acceptor, one connection supervisor and one counted slot. A TCP
connect can succeed in the kernel backlog. Admission requires both an
echo and a matching message from the protocol worker. While a request
is queued the original acceptor must be in the supervisor's sleeper
list. The driver also checks worker identities, active and total counts,
and acceptance and termination counters.

- `close` closes the first socket. The worker must exit normally and the
  second request must reach a worker.
- `kill` kills the first worker and requires the same capacity recovery.
- `remove` calls `ranch:remove_connection/1` from the first worker. The
  second worker must start while the first is alive. A third request
  must stay queued across repeated removal and the first worker's death.
  Closing the second socket must admit the third request.

Ranch logs the two intentional kills at error level. All cases must end
with zero workers and equal accept and terminate counters. The sleeper
check reads private supervisor state. Recheck its layout when upgrading
Ranch. The single-acceptor setup makes no claim about a hard global
limit across multiple acceptors.

## Bounded supervisor protocol

`check.exs` compiles the original `ranch_conns_sup.erl` with debug info.
The same client runs on the BEAM and in GLA+. It enters the upstream
`system_continue/3` callback with synthetic post-handshake state, a linked
worker and the driver as the sleeping acceptor. After the wakeup the
driver queries the active count and reads the termination counter.

| Trigger | Active | Terminated |
| --- | ---: | ---: |
| Normal worker exit | 0 | 1 |
| Explicit removal with worker still alive | 0 | 0 |

Each bounded check requires an exhaustive pass and exactly the listed
outcome. The negative control must refute the claim that waking the
acceptor implies a termination. Explicit removal releases a slot by
design. This counterexample does not indicate a Ranch defect.

The model stops the supervisor after observing the worker's exit.
It omits socket I/O, listener startup, the next handshake, abnormal
worker exits and the final accounting for the removed worker. The
loopback cases cover those steps. Neither run exercises HTTP or TLS.
