# A late reply when the logger flushes its queue

Run from the root of GLA+ with the normal test dependencies installed.

```sh
MIX_ENV=test mix run campaigns/logger_olp/check.exs
elixir campaigns/logger_olp/timeout.exs
```

The first command runs a small client on the BEAM and checks it against
the installed OTP `:logger_olp.handle_cast/2`. A process waits for a signal
before entering the callback with a request, a cast and a marker queued.
The flush consumes the first two, leaving the marker. With the request
active the caller receives `:dropped` and has a clean mailbox. When it
abandons the same request before the flush, the check finds a counterexample
to the clean mailbox law. A reply tagged with that request's alias is
still there after the marker has been handled.

The model starts at the callback with a constructed state. It supplies
the two known queue lengths (3 and 1), a constant timestamp and the
results of changing process priority. The BEAM run reads actual queue
lengths. Neither run changes the VM's logging configuration.

The second command is a separate, standalone check of the actual
`:logger_olp.load/2` path. It starts a private overload process, holds its
callback while a synchronous load times out and releases it with two
messages queued. With a flush threshold of 3 the caller's mailbox stays
empty. With a threshold of 2 the flush notification reports one request
and the caller also gets a stray `{[:alias | ref], :dropped}`. Each case
takes about five seconds. The script asserts both outcomes on the
versions exhibiting this behaviour.

In OTP 27.3.4.21, 28.5.0.11 and 29.2.1, `flush_load/2` sends the
reply to the caller PID directly. An ordinary reply through the
deactivated alias would no longer reach the caller.
