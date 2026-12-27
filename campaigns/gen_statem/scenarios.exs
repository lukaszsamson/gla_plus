# The scenarios, as %{name => {area, modules, plan, steps, options}}: the area
# is the one of "What was checked" in the README, the plan and the steps are
# those of client.ex. Options: idle (how long the driver waits for more, ms),
# link (start_link or start), runs (on the BEAM), clock, only (:beam: nothing
# to compare).
plain = [GS.H, GS.S]
enter = [GS.HE, GS.SE]
all = plain ++ enter

cast = &{:cast, &1}
casts = fn names -> Enum.map(names, cast) end
int = &{:next_event, :internal, &1}
n = &{:timeout, &1}
post = {:keep, [:postpone]}
to_b = {:next, :b}
go = {:a, :go}
ask = fn name, content -> {:spawn, name, [{:call, content}]} end

s = fn area, modules, plan, steps -> {area, modules, plan, steps, []} end
o = fn {area, modules, plan, steps, opts}, more -> {area, modules, plan, steps, opts ++ more} end

# a callback that is busy for `ms` while the events after it arrive
busy = fn ms, reaction -> {:nap, ms, reaction} end

postponing = %{
  p_order:
    s.(1, all, %{{:a, :e1} => post, {:a, :e2} => post, go => to_b}, casts.([:e1, :e2, :go, :e3])),
  p_next_event_first:
    s.(
      1,
      all,
      %{{:a, :e1} => post, {:a, :e2} => post, go => {:next, :b, [int.(:i1), int.(:i2)]}},
      casts.([:e1, :e2, :go, :e3])
    ),
  p_again_in_b:
    s.(
      1,
      plain,
      %{
        {:a, :e1} => post,
        {:a, :e2} => post,
        go => to_b,
        {:b, :e1} => post,
        {:b, :go2} => {:next, :c}
      },
      casts.([:e1, :e2, :go, :go2, :e3])
    ),
  p_retried_changes_state:
    s.(
      1,
      all,
      %{
        {:a, :e1} => post,
        {:a, :e2} => post,
        {:a, :e3} => post,
        go => to_b,
        {:b, :e1} => {:next, :c}
      },
      casts.([:e1, :e2, :e3, :go, :e4])
    ),
  p_postponed_twice_then_back:
    s.(
      1,
      plain,
      %{
        {:a, :e1} => post,
        {:a, :e2} => post,
        go => to_b,
        {:b, :e1} => post,
        {:b, :e2} => {:next, :c, [:postpone, int.(:i)]}
      },
      casts.([:e1, :e2, :go, :e3])
    ),
  p_same_state:
    s.(
      1,
      all,
      %{{:a, :e1} => post, go => {:next, :a, []}, {:a, :go2} => to_b},
      casts.([:e1, :go, :go2])
    ),
  p_repeat:
    s.(
      1,
      all,
      %{
        :tell_enter => true,
        {:a, :e1} => {:repeat, [:postpone]},
        go => {:repeat_and_data, []},
        {:a, :go2} => to_b
      },
      casts.([:e1, :go, :go2])
    ),
  p_false_last:
    s.(
      1,
      plain,
      %{{:a, :e1} => {:keep, [:postpone, {:postpone, false}]}, go => to_b},
      casts.([:e1, :go])
    ),
  p_true_last:
    s.(
      1,
      plain,
      %{{:a, :e1} => {:keep, [{:postpone, false}, {:postpone, true}]}, go => to_b},
      casts.([:e1, :go])
    ),
  p_with_change: s.(1, all, %{{:a, :e1} => {:next, :b, [:postpone]}}, casts.([:e1, :e2])),
  p_change_and_next_event:
    s.(
      1,
      all,
      %{{:a, :e0} => post, {:a, :e1} => {:next, :b, [int.(:i), :postpone]}},
      casts.([:e0, :e1, :e2])
    ),
  p_call:
    s.(
      1,
      all,
      %{{:a, :q} => post, go => to_b, {:b, :q} => {:keep, [{:reply, {:to, :q}, :late}]}},
      [ask.(:h, :q), {:nap, 50}, cast.(:go)]
    ),
  p_two_calls:
    s.(
      1,
      plain,
      %{
        {:a, :q} => post,
        {:a, :r} => post,
        go => to_b,
        {:b, :q} => {:keep, [{:reply, {:to, :q}, 1}]},
        {:b, :r} => {:keep, [{:reply, {:to, :r}, 2}]}
      },
      [ask.(:h1, :q), ask.(:h2, :r), cast.(:go)]
    )
    |> o.(runs: 2000),
  p_call_answered_from_a:
    s.(
      1,
      plain,
      %{{:a, :q} => post, go => {:next, :b, [{:reply, {:to, :q}, :early}]}},
      [ask.(:h, :q), {:nap, 50}, cast.(:go)]
    ),
  p_internal:
    s.(
      1,
      all,
      %{{:a, :e1} => {:keep, [int.(:i), int.(:j)]}, {:a, :i} => post, go => to_b},
      casts.([:e1, :go, :e2])
    ),
  p_internal_after_postponed:
    s.(
      1,
      plain,
      %{{:a, :e1} => post, {:a, :e2} => post, go => to_b, {:b, :e1} => {:keep, [int.(:i)]}},
      casts.([:e1, :e2, :go])
    ),
  p_types:
    s.(
      1,
      plain,
      %{
        {:a, :e} =>
          {:keep,
           [
             {:next_event, :cast, :x},
             {:next_event, :info, :y},
             {:next_event, n.(:k), :z},
             {:next_event, :timeout, :t},
             {:next_event, :state_timeout, :u}
           ]},
        {:a, :x} => post,
        {:a, :y} => post,
        {:a, :z} => post,
        go => to_b
      },
      casts.([:e, :go])
    ),
  p_zero_timeout:
    s.(
      1,
      all,
      %{
        {:a, :e1} => {:keep, [{:state_timeout, 0, :s}, {n.(:k), 0, :k}]},
        {:a, :s} => post,
        {:a, :k} => post,
        go => to_b
      },
      casts.([:e1, :go, :e2])
    ),
  p_info:
    s.(1, plain, %{{:a, :e1} => post, go => to_b}, [{:info, :e1}, {:info, :go}, {:info, :e2}]),
  p_from_init:
    s.(1, all, %{init: [:postpone, int.(:i), int.(:j)], tell_enter: true}, casts.([:e1])),
  p_concurrent:
    o.(
      s.(
        1,
        plain,
        %{{:a, :e1} => post, {:a, :e2} => post, go => to_b, {:b, :e1} => {:next, :c, [int.(:i)]}},
        [{:spawn, :h, casts.([:e1, :e2])}, cast.(:e3), cast.(:go)]
      ),
      runs: 400
    ),
  p_left: s.(1, plain, %{{:a, :e1} => post, go => {:stop, :shutdown}}, casts.([:e1, :go, :e2]))
}

entering = %{
  e_change: s.(2, enter, %{tell_enter: true, a: 1} |> Map.put(go, to_b), casts.([:go, :e])),
  e_same: s.(2, enter, %{:tell_enter => true, go => {:next, :a, []}}, casts.([:go, :e])),
  e_repeat: s.(2, enter, %{:tell_enter => true, go => {:repeat, [int.(:i)]}}, casts.([:go, :e])),
  e_repeat_data:
    s.(2, enter, %{:tell_enter => true, go => {:repeat_and_data, []}}, casts.([:go, :e])),
  e_init:
    s.(
      2,
      enter,
      %{
        :tell_enter => true,
        :init => [int.(:i), {:state_timeout, 0, :s}],
        {:enter, :a} => {:count, :a, [{n.(:k), 0, :k}]}
      },
      [cast.(:e), :get_state]
    ),
  e_init_replaces:
    s.(
      2,
      enter,
      %{
        :init => [{:state_timeout, 100, :s}, {n.(:k), 0, :k}],
        {:enter, :a} => {:keep, [{:state_timeout, 200, :t}, {n.(:k), :cancel}]}
      },
      []
    ),
  e_data:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:count, :b, []}}, [
      cast.(:go),
      :get_state
    ]),
  e_reply:
    s.(
      2,
      enter,
      %{{:a, :q} => to_b, {:enter, :b} => {:keep, [{:reply, {:to, :q}, :from_enter}]}},
      [{:call, :q}]
    ),
  e_two_replies:
    s.(
      2,
      enter,
      %{
        {:a, :q} => {:next, :b, [{:reply, {:to, :q}, 1}]},
        {:enter, :b} => {:keep, [{:reply, {:to, :q}, 2}]}
      },
      [{:call, :q}, cast.(:e)]
    ),
  e_other_state:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:count, :c, []}}, casts.([:go])),
  e_other_state_init: s.(2, enter, %{{:enter, :a} => {:next, :b}}, []),
  e_postpone: s.(2, enter, %{go => to_b, {:enter, :b} => {:keep, [:postpone]}}, casts.([:go])),
  e_postpone_true:
    s.(2, enter, %{go => to_b, {:enter, :b} => {:keep, [{:postpone, true}]}}, casts.([:go])),
  e_next_event: s.(2, enter, %{go => to_b, {:enter, :b} => {:keep, [int.(:i)]}}, casts.([:go])),
  e_next_event_bad_type:
    s.(
      2,
      enter,
      %{go => to_b, {:enter, :b} => {:keep, [{:next_event, :nonsense, 1}]}},
      casts.([:go])
    ),
  e_unpostpone:
    s.(
      2,
      enter,
      %{
        {:a, :e0} => post,
        {:a, :e1} => {:next, :b, [:postpone]},
        {:enter, :b} => {:keep, [{:postpone, false}]}
      },
      casts.([:e0, :e1, :e2])
    ),
  e_unpostpone_beside_internal:
    s.(
      2,
      enter,
      %{
        {:a, :e0} => post,
        {:a, :e1} => {:next, :b, [int.(:i), :postpone, int.(:j)]},
        {:enter, :b} => {:keep, [{:postpone, false}]}
      },
      casts.([:e0, :e1, :e2])
    ),
  e_raise: s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => :raise}, casts.([:go])),
  e_raise_init: s.(2, enter, %{{:enter, :a} => :raise}, []),
  e_raise_repeat:
    s.(
      2,
      enter,
      %{go => {:recount, []}, {:enter, :a} => {:until, 1, {:keep, []}, :raise}},
      casts.([:go])
    ),
  e_exit:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:exit, :normal}}, casts.([:go])),
  e_throw:
    s.(
      2,
      enter,
      %{go => to_b, {:enter, :b} => {:throw, {:count, :b, [{:state_timeout, 50, :s}]}}},
      [cast.(:go), :get_state]
    ),
  e_stop:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:stop, :shutdown}}, casts.([:go, :e])),
  e_stop_data:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:stop_data, :normal}}, casts.([:go])),
  e_stop_and_reply:
    s.(
      2,
      enter,
      %{{:a, :q} => to_b, {:enter, :b} => {:bye, :normal, [{:reply, {:to, :q}, :bye}]}},
      [{:call, :q}]
    ),
  e_bad_return:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => {:raw, :nonsense}}, casts.([:go])),
  e_stop_init: s.(2, enter, %{{:enter, :a} => {:stop, :shutdown}}, []),
  e_timeouts:
    s.(
      2,
      enter,
      %{
        go => {:next, :b, [{:state_timeout, 100, :s1}, {n.(:k), 50, :k1}, {n.(:m), 0, :m1}]},
        {:enter, :b} => {:keep, [{:state_timeout, 150, :s2}, {n.(:k), :cancel}, {n.(:l), 0, :l}]}
      },
      casts.([:go])
    ),
  e_zero_order:
    s.(
      2,
      enter,
      %{
        go => {:next, :b, [{:state_timeout, 0, :s1}, {n.(:k), 0, :k1}, {n.(:m), 0, :m1}]},
        {:enter, :b} => {:keep, [{n.(:l), 0, :l}, {:state_timeout, 0, :s2}]}
      },
      casts.([:go, :e])
    ),
  e_postponed_and_zero:
    s.(
      2,
      enter,
      %{
        {:a, :e1} => post,
        go => {:next, :b, [int.(:i), {:state_timeout, 0, :s}]},
        {:enter, :b} => {:keep, [{:timeout, 0, :t}]}
      },
      casts.([:e1, :go, :e2])
    ),
  e_event_timeout:
    s.(
      2,
      enter,
      %{go => {:next, :b, [{:timeout, 50, :t}]}, {:enter, :b} => {:keep, []}},
      casts.([:go])
    ),
  # "a weird way of looping"
  e_loop:
    s.(
      2,
      enter,
      %{
        :tell_enter => true,
        go => to_b,
        {:enter, :b} => {:until, 2, {:recount, []}, {:keep, []}}
      },
      casts.([:go, :e])
    ),
  # ... and timeouts of the callback and of each round
  e_loop_timeouts:
    s.(
      2,
      enter,
      %{
        go => {:next, :b, [{:state_timeout, 100, :s}]},
        {:enter, :b} =>
          {:until, 2, {:recount, [{n.(:k), 50, :k}]}, {:keep, [{:timeout, 150, :t}]}}
      },
      casts.([:go])
    ),
  e_loop_raise:
    s.(
      2,
      enter,
      %{go => to_b, {:enter, :b} => {:until, 2, {:recount, []}, :raise}},
      casts.([:go])
    ),
  e_loop_unpostpone:
    s.(
      2,
      enter,
      %{
        {:a, :e0} => post,
        go => {:next, :b, [:postpone]},
        {:enter, :b} => {:until, 1, {:recount, []}, {:keep, [{:postpone, false}]}}
      },
      casts.([:e0, :go, :e])
    ),
  # the enter call takes 400 ms; the callback before it asked for 200
  e_slow_timeout:
    s.(
      2,
      enter,
      %{go => {:next, :b, [{:state_timeout, 200, :s}]}, {:enter, :b} => busy.(400, {:keep, []})},
      [cast.(:go), {:nap, 500}, cast.(:e)]
    ),
  e_slow_two_timeouts:
    s.(
      2,
      enter,
      %{
        go => {:next, :b, [{n.(:k), 100, :k}]},
        {:enter, :b} => busy.(80, {:keep, [{:state_timeout, 50, :s}]})
      },
      casts.([:go])
    ),
  e_slow_init:
    s.(
      2,
      enter,
      %{:init => [{:state_timeout, 200, :s}], {:enter, :a} => busy.(400, {:keep, []})},
      [{:nap, 500}, cast.(:e)]
    ),
  # an exception, and a result that is thrown, after the callback has waited
  e_slow_raise:
    s.(2, enter, %{go => {:count, :b, []}, {:enter, :b} => busy.(50, :raise)}, casts.([:go])),
  e_slow_throw:
    s.(
      2,
      enter,
      %{
        go => busy.(50, {:throw, {:count, :b, []}}),
        {:enter, :b} => busy.(50, {:throw, {:count, :b, []}})
      },
      [cast.(:go), :get_state]
    ),
  # a timer of the old state fires while the enter call runs
  e_slow_old_timer:
    s.(
      2,
      enter,
      %{
        :init => [{:state_timeout, 100, :s}, {n.(:k), 120, :k}, {:timeout, 110, :t}],
        go => to_b,
        {:enter, :b} => busy.(150, {:keep, []})
      },
      [{:nap, 50}, cast.(:go), cast.(:e)]
    ),
  e_slow_repeat_cancel:
    s.(
      2,
      enter,
      %{
        :init => [{n.(:k), 100, :k}],
        go => {:recount, []},
        {:enter, :a} => {:until, 1, {:keep, []}, busy.(100, {:keep, [{n.(:k), :cancel}]})}
      },
      [{:nap, 50}, cast.(:go), cast.(:e)]
    )
}

timing = %{
  t_event_fires:
    s.(3, all, %{go => {:keep, [{:timeout, 50, :t}]}}, [cast.(:go), {:nap, 100}, cast.(:e)]),
  t_event_by_cast:
    s.(3, plain, %{go => {:keep, [{:timeout, 100, :t}]}}, [cast.(:go), {:nap, 50}, cast.(:e)]),
  t_event_by_info:
    s.(3, plain, %{go => {:keep, [{:timeout, 100, :t}]}}, [cast.(:go), {:nap, 50}, {:info, :e}]),
  t_event_by_get_state:
    s.(3, plain, %{go => {:keep, [{:timeout, 100, :t}]}}, [cast.(:go), {:nap, 50}, :get_state]),
  t_event_by_internal:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{:timeout, 100, :t}, int.(:i)]},
        {:a, :go2} => {:keep, [int.(:i), {:timeout, 0, :t}]}
      },
      casts.([:go, :go2])
    ),
  t_event_by_state_zero:
    s.(3, plain, %{go => {:keep, [{:state_timeout, 0, :s}, {:timeout, 50, :t}]}}, casts.([:go])),
  t_event_by_named:
    s.(3, plain, %{go => {:keep, [{n.(:k), 50, :k}, {:timeout, 100, :t}]}}, casts.([:go])),
  t_event_by_postponed:
    s.(3, plain, %{{:a, :e} => post, go => {:next, :b, [{:timeout, 50, :t}]}}, casts.([:e, :go])),
  t_event_by_change:
    s.(3, plain, %{go => {:keep, [{:timeout, 100, :t}]}, {:a, :go2} => to_b}, casts.([:go, :go2])),
  t_event_kept_by_stale:
    s.(
      3,
      plain,
      %{
        :init => [{n.(:k), 50, :k}],
        go => busy.(100, {:keep, [{n.(:k), :cancel}, {:timeout, 50, :t}]})
      },
      casts.([:go])
    ),
  t_state_keep:
    s.(3, all, %{go => {:keep, [{:state_timeout, 100, :s}]}}, [cast.(:go), {:nap, 50}, cast.(:e)]),
  t_state_repeat:
    s.(3, all, %{go => {:keep, [{:state_timeout, 100, :s}]}, {:a, :go2} => {:repeat, []}}, [
      cast.(:go),
      {:nap, 50},
      cast.(:go2)
    ]),
  t_state_same:
    s.(3, all, %{go => {:keep, [{:state_timeout, 100, :s}]}, {:a, :go2} => {:next, :a}}, [
      cast.(:go),
      {:nap, 50},
      cast.(:go2)
    ]),
  t_state_change:
    s.(3, all, %{go => {:keep, [{:state_timeout, 100, :s}]}, {:a, :go2} => to_b}, [
      cast.(:go),
      {:nap, 50},
      cast.(:go2)
    ]),
  t_state_change_and_back:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{:state_timeout, 100, :s}]},
        {:a, :go2} => {:next, :b, [int.(:back)]},
        {:b, :back} => {:next, :a}
      },
      [cast.(:go), {:nap, 50}, cast.(:go2)]
    ),
  t_state_new_one:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{:state_timeout, 100, :s}]},
        {:a, :go2} => {:next, :b, [{:state_timeout, 100, :s2}]}
      },
      [cast.(:go), {:nap, 50}, cast.(:go2), {:nap, 75}, cast.(:e)]
    ),
  t_named_kept:
    s.(
      3,
      all,
      %{go => {:keep, [{n.(:k), 100, :k}, {n.(:l), 50, :l}]}, {:a, :go2} => to_b},
      casts.([:go, :go2, :e])
    ),
  t_named_restart:
    s.(
      3,
      plain,
      %{go => {:keep, [{n.(:k), 100, :k}]}, {:a, :go2} => {:keep, [{n.(:k), 100, :k2}]}},
      [cast.(:go), {:nap, 50}, cast.(:go2), {:nap, 75}, cast.(:e)]
    ),
  t_named_cancel:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{n.(:k), 50, :k}, {n.(:l), 50, :l}]},
        {:a, :go2} => {:keep, [{n.(:k), :cancel}, {n.(:l), :infinity, 0}]}
      },
      casts.([:go, :go2])
    ),
  t_cancel_none:
    s.(
      3,
      plain,
      %{go => {:keep, [{n.(:k), :cancel}, {:state_timeout, :cancel}, {:timeout, :cancel}]}},
      casts.([:go, :e])
    ),
  t_update_running:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{n.(:k), 100, :k}, {:state_timeout, 150, :s}]},
        {:a, :go2} => {:keep, [{n.(:k), :update, :k2}, {:state_timeout, :update, :s2}]}
      },
      [cast.(:go), {:nap, 50}, cast.(:go2), {:nap, 25}, cast.(:e)]
    ),
  t_update_none:
    s.(
      3,
      plain,
      %{
        go =>
          {:keep, [{n.(:k), :update, :k}, {:state_timeout, :update, :s}, {:timeout, :update, :t}]}
      },
      casts.([:go, :e])
    ),
  t_update_event:
    s.(
      3,
      plain,
      %{go => {:keep, [{:timeout, 200, :t}]}, {:a, :go2} => {:keep, [{:timeout, :update, :t2}]}},
      [cast.(:go), {:nap, 50}, cast.(:go2), {:nap, 50}, cast.(:e)]
    ),
  t_update_state_change:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{:state_timeout, 200, :s}]},
        {:a, :go2} => {:next, :b, [{:state_timeout, :update, :s2}]}
      },
      [cast.(:go), {:nap, 50}, cast.(:go2), {:nap, 50}, cast.(:e)]
    ),
  t_update_zero:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{n.(:k), 0, :k}, {n.(:l), 0, :l}, int.(:i)]},
        {:a, :i} => {:keep, [{n.(:l), :update, :l2}, {n.(:k), :cancel}]}
      },
      casts.([:go, :e])
    ),
  t_update_fired:
    s.(
      3,
      plain,
      %{
        :init => [{n.(:k), 50, :k}, {n.(:l), 60, :l}],
        go => busy.(100, {:keep, [{n.(:k), :update, :k2}]})
      },
      casts.([:go, :e])
    ),
  t_last_wins:
    s.(
      3,
      plain,
      %{
        go =>
          {:keep,
           [
             {:state_timeout, 50, :s},
             {n.(:k), 100, :k},
             {:state_timeout, 150, :s2},
             {n.(:k), 75, :k2}
           ]}
      },
      casts.([:go])
    ),
  t_last_cancel:
    s.(
      3,
      plain,
      %{
        go =>
          {:keep,
           [
             {:state_timeout, 50, :s},
             {n.(:k), :cancel},
             {:state_timeout, :cancel},
             {n.(:k), 50, :k}
           ]}
      },
      casts.([:go])
    ),
  t_last_update:
    s.(3, plain, %{go => {:keep, [{:state_timeout, 100, :s}, {:state_timeout, :update, :s2}]}}, [
      cast.(:go),
      {:nap, 50},
      cast.(:e)
    ]),
  t_update_then_time:
    s.(3, plain, %{go => {:keep, [{:state_timeout, :update, :s2}, {:state_timeout, 100, :s}]}}, [
      cast.(:go),
      {:nap, 50},
      cast.(:e)
    ]),
  t_zero_before_mailbox:
    s.(
      3,
      all,
      %{go => busy.(50, {:keep, [{:state_timeout, 0, :s}, {n.(:k), 0, :k}, {:timeout, 0, :t}]})},
      casts.([:go, :e1, :e2])
    ),
  t_zero_event_alone:
    s.(3, plain, %{go => busy.(50, {:keep, [{:timeout, 0, :t}]})}, casts.([:go, :e1])),
  t_zero_bare:
    s.(3, plain, %{go => busy.(50, {:keep, 0}), {:a, :go2} => {:keep, [50]}}, casts.([:go, :go2])),
  t_zero_in_zero:
    s.(
      3,
      plain,
      %{
        go => {:keep, [{:state_timeout, 0, :s}, {n.(:k), 0, :k}]},
        {:a, :s} => {:keep, [{n.(:l), 0, :l}, {n.(:k), 0, :k2}, int.(:i)]}
      },
      casts.([:go, :e])
    ),
  t_zero_cancelled_by_change:
    s.(
      3,
      plain,
      %{go => {:keep, [{:state_timeout, 0, :s}, {n.(:k), 0, :k}, int.(:i)]}, {:a, :i} => to_b},
      casts.([:go, :e])
    ),
  t_zero_after_postponed:
    s.(
      3,
      plain,
      %{{:a, :e1} => post, go => {:keep, [{n.(:k), 0, :k}, {n.(:l), 0, :l}]}, {:a, :k} => to_b},
      casts.([:e1, :go, :e2])
    ),
  t_fires_while_postponed:
    s.(
      3,
      all,
      %{:init => [{:state_timeout, 50, :s}], {:a, :e1} => post, {:a, :s} => to_b},
      casts.([:e1, :e2])
    ),
  t_fired_then_cancelled:
    s.(
      3,
      plain,
      %{:init => [{n.(:k), 50, :k}], go => busy.(100, {:keep, [{n.(:k), :cancel}]})},
      casts.([:go, :e])
    ),
  t_fired_then_restarted:
    s.(
      3,
      plain,
      %{:init => [{n.(:k), 50, :k}], go => busy.(100, {:keep, [{n.(:k), 50, :k2}]})},
      casts.([:go, :e])
    ),
  t_fired_then_changed:
    s.(
      3,
      plain,
      %{:init => [{:state_timeout, 50, :s}, {:timeout, 60, :t}], go => busy.(100, to_b)},
      casts.([:go, :e])
    ),
  t_fired_in_order:
    s.(
      3,
      plain,
      %{:init => [{n.(:k), 80, :k}, {:state_timeout, 50, :s}], go => busy.(120, {:keep, []})},
      [cast.(:go), {:nap, 65}, cast.(:e)]
    ),
  t_same_time:
    o.(
      s.(
        3,
        plain,
        %{go => {:keep, [{n.(:k), 50, :k}, {:state_timeout, 50, :s}, {n.(:l), 50, :l}]}},
        casts.([:go])
      ),
      runs: 1000
    ),
  t_race_cast:
    o.(s.(3, plain, %{go => {:keep, [{:timeout, 50, :t}]}}, [cast.(:go), {:nap, 50}, cast.(:e)]),
      runs: 1000
    ),
  t_race_change:
    o.(
      s.(3, plain, %{go => {:keep, [{:state_timeout, 50, :s}]}, {:a, :go2} => to_b}, [
        cast.(:go),
        {:nap, 50},
        cast.(:go2)
      ]),
      runs: 1000
    ),
  t_negative: s.(3, plain, %{go => {:keep, [{:state_timeout, -1, :s}]}}, casts.([:go])),
  t_no_time:
    s.(3, plain, %{go => {:keep, [{n.(:k), 0, :k}, {:timeout, :soon, :t}]}}, casts.([:go])),
  t_bare_infinity: s.(3, plain, %{go => {:keep, :infinity}}, casts.([:go, :e])),
  t_own_timer: s.(3, plain, %{go => {:timer, 50, :mine}}, casts.([:go])),
  t_init:
    s.(3, all, %{init: [{:timeout, 50, :t}, {:state_timeout, 100, :s}, {n.(:k), 0, :k}]}, []),
  t_init_bare: s.(3, plain, %{init: 50}, []),
  t_get_state:
    s.(3, plain, %{init: [{:state_timeout, 100, :s}]}, [
      {:nap, 50},
      :get_state,
      {:nap, 75},
      cast.(:e)
    ]),
  t_hibernate:
    s.(
      3,
      all,
      %{
        go => {:keep, [:hibernate, {:state_timeout, 50, :s}]},
        {:a, :s} => {:next, :b, [{:hibernate, true}, {n.(:k), 0, :k}]}
      },
      casts.([:go, :e])
    ),
  t_hibernate_bad: s.(3, plain, %{go => {:keep, [{:hibernate, :maybe}]}}, casts.([:go]))
}

q = {:to, :q}

replying = %{
  r_keep: s.(4, all, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [{:call, :q}]),
  r_keep_and_data: s.(4, plain, %{{:a, :q} => {:keep_and_data, {:reply, q, 1}}}, [{:call, :q}]),
  r_next:
    s.(4, all, %{:tell_enter => true, {:a, :q} => {:next, :b, [{:reply, q, 1}]}}, [{:call, :q}]),
  r_repeat:
    s.(4, all, %{:tell_enter => true, {:a, :q} => {:repeat, [{:reply, q, 1}]}}, [{:call, :q}]),
  r_two_callers:
    s.(
      4,
      plain,
      %{{:a, :q} => {:keep, [{:reply, {:to, :r}, 1}, {:reply, q, 2}]}},
      [ask.(:h1, :r), {:nap, 50}, ask.(:h2, :q)]
    ),
  r_twice:
    s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}, {:reply, q, 2}]}}, [
      {:call, :q},
      cast.(:e)
    ]),
  r_after_next_event:
    s.(4, all, %{{:a, :q} => {:keep, [int.(:i), {:reply, q, 1}, int.(:j)]}}, [
      {:call, :q},
      cast.(:e)
    ]),
  r_from_internal:
    s.(4, plain, %{{:a, :q} => {:keep, [int.(:i)]}, {:a, :i} => {:keep, [{:reply, q, 1}]}}, [
      {:call, :q}
    ]),
  r_call_as_event:
    s.(
      4,
      plain,
      %{
        {:a, :q} => {:keep, [{:next_event, {:call, q}, :r}]},
        {:a, :r} => {:keep, [{:reply, {:to, :r}, 1}]}
      },
      [{:call, :q}]
    ),
  r_from_timeout:
    s.(
      4,
      plain,
      %{{:a, :q} => {:keep, [{:state_timeout, 50, :s}]}, {:a, :s} => {:keep, [{:reply, q, 1}]}},
      [{:call, :q}]
    ),
  r_reply_2:
    s.(4, all, %{{:a, :q} => {:tell, :q, 1, {:keep, [{:reply, q, 2}]}}}, [{:call, :q}, cast.(:e)]),
  r_late:
    s.(4, plain, %{{:a, :q} => busy.(100, {:keep, [{:reply, q, :late}]})}, [
      {:call, :q, 50},
      {:nap, 100},
      cast.(:e)
    ]),
  r_late_clean:
    s.(4, plain, %{{:a, :q} => busy.(100, {:keep, [{:reply, q, :late}]})}, [
      {:call, :q, {:clean_timeout, 50}},
      {:nap, 100}
    ]),
  r_late_dirty:
    s.(4, plain, %{{:a, :q} => busy.(100, {:keep, [{:reply, q, :late}]})}, [
      {:call, :q, {:dirty_timeout, 50}},
      {:nap, 100}
    ]),
  r_in_time_clean:
    s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [
      {:call, :q, {:clean_timeout, 100}},
      {:call, :q, {:dirty_timeout, :infinity}}
    ]),
  r_other_timeout:
    s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [{:call, :q, {:other_timeout, 100}}]),
  r_race_timeout:
    o.(
      s.(4, plain, %{{:a, :q} => busy.(50, {:keep, [{:reply, q, 1}]})}, [
        {:call, :q, 50},
        cast.(:e)
      ]),
      runs: 1000
    ),
  r_zero_timeout:
    o.(s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [{:call, :q, 0}]), runs: 400),
  r_dead_caller:
    s.(4, plain, %{{:a, :q} => busy.(100, {:keep, [{:reply, q, 1}]})}, [
      {:doomed_call, :q, 50},
      cast.(:e)
    ]),
  r_raw_tag: s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [{:raw_call, :my_tag, :q}]),
  # (a from that is no {pid, tag})
  r_odd_call: s.(4, plain, %{}, [{:info, {:"$gen_call", :nobody, :e}}]),
  r_raw_cast: s.(4, plain, %{}, [{:info, {:"$gen_cast", :e}}]),
  r_bye: s.(4, all, %{{:a, :q} => {:bye, :normal, [{:reply, q, 1}]}}, [{:call, :q}]),
  r_bye_none:
    s.(4, [GS.HN], %{{:a, :q} => {:bye, :normal, [{:reply, q, 1}]}}, [{:call, :q}, {:call, :q}]),
  r_bye_two:
    s.(
      4,
      [GS.H, GS.HN],
      %{{:a, :q} => {:bye, {:shutdown, 1}, [{:reply, {:to, :r}, 1}, {:reply, q, 2}]}},
      [ask.(:h1, :r), {:nap, 50}, ask.(:h2, :q)]
    ),
  r_bye_data: s.(4, plain, %{{:a, :q} => {:bye_data, :boom, {:reply, q, 1}}}, [{:call, :q}]),
  r_bye_no_reply: s.(4, plain, %{{:a, :q} => {:bye, :normal, []}}, [{:call, :q}]),
  r_bye_bad:
    s.(4, plain, %{{:a, :q} => {:bye, :normal, [{:reply, q, 1}, int.(:i)]}}, [{:call, :q}]),
  r_bad_after:
    s.(4, plain, %{{:a, :q} => {:count, :b, [{:reply, q, 1}, {:next_event, :nonsense, 1}]}}, [
      {:call, :q}
    ]),
  r_dies: s.(4, plain, %{{:a, :q} => :raise}, [{:call, :q}]),
  r_dies_waiting:
    s.(4, plain, %{{:a, :q} => post, go => :stop}, [ask.(:h, :q), {:nap, 50}, cast.(:go)]),
  r_no_process:
    s.(4, plain, %{go => :stop}, [cast.(:go), {:nap, 50}, {:call, :q}, cast.(:e), {:call, :q, 50}]),
  r_order:
    s.(4, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [cast.(:e1), {:call, :q}, cast.(:e2)]),
  r_two_clients:
    o.(
      s.(
        4,
        plain,
        %{{:a, :q} => {:next, :b, [{:reply, q, 1}]}, {:b, :q} => {:next, :a, [{:reply, q, 2}]}},
        [ask.(:h1, :q), ask.(:h2, :q)]
      ),
      runs: 1000
    )
}

ending = %{
  s_stop: s.(5, all, %{go => :stop}, casts.([:go, :e])),
  s_normal: s.(5, all, %{go => {:stop, :normal}}, casts.([:go])),
  s_shutdown: s.(5, plain, %{go => {:stop, {:shutdown, 1}}}, casts.([:go])),
  s_boom: s.(5, plain ++ [GS.HN], %{go => {:stop, :boom}}, casts.([:go])),
  s_data: s.(5, plain, %{go => {:stop_data, :boom}}, casts.([:go])),
  s_raise: s.(5, plain ++ [GS.HN], %{go => :raise}, casts.([:go])),
  s_exit: s.(5, plain, %{go => {:exit, :gone}}, casts.([:go])),
  s_error: s.(5, plain, %{go => {:error, {:an, :error}}}, casts.([:go])),
  s_throw:
    s.(
      5,
      plain,
      %{go => {:throw, {:next, :b, [int.(:i)]}}, {:b, :i} => {:throw, {:stop, :shutdown}}},
      casts.([:go])
    ),
  s_throw_bad: s.(5, plain, %{go => {:throw, {:raw, :ball}}}, casts.([:go])),
  s_bad_return: s.(5, plain ++ [GS.HN], %{go => {:raw, {:ok, 1}}}, casts.([:go])),
  s_bad_event_type:
    s.(5, plain, %{go => {:count, :b, [{:next_event, :nonsense, 1}]}}, casts.([:go])),
  s_init_stop: s.(5, plain, %{init: {:raw, {:stop, :no}}}, []),
  s_init_error: s.(5, plain, %{init: {:raw, {:error, :no}}}, []),
  s_init_ignore: s.(5, plain, %{init: {:raw, :ignore}}, []),
  s_init_raise: s.(5, plain, %{init: :raise}, []),
  s_init_exit: s.(5, plain, %{init: {:exit, :no}}, []),
  s_init_throw: s.(5, plain, %{init: {:throw, [int.(:i)]}}, []),
  s_init_bad: s.(5, plain, %{init: {:raw, {:ok, :a}}}, []),
  s_init_bad_action: s.(5, all, %{init: [{:next_event, :nonsense, 1}]}, []),
  s_init_unlinked: o.(s.(5, plain, %{init: {:raw, {:stop, :no}}}, []), link: false),
  s_parent_exit: s.(5, plain, %{trap: true}, [cast.(:e), {:exit, :boom}, cast.(:f)]),
  s_parent_exit_normal: s.(5, plain, %{trap: true}, [{:exit, :normal}, cast.(:f)]),
  s_parent_exit_no_trap: s.(5, plain, %{}, [{:nap, 50}, {:exit, :boom}]),
  s_parent_exit_kill: s.(5, plain, %{trap: true}, [{:nap, 50}, {:exit, :kill}]),
  # (a zero timeout and what is in the queue come before the parent's exit)
  s_parent_exit_queued:
    s.(
      5,
      plain,
      %{:trap => true, go => busy.(50, {:keep, [int.(:i), {:state_timeout, 0, :s}]})},
      [cast.(:go), {:exit, :boom}]
    ),
  s_no_parent_exit: o.(s.(5, plain, %{trap: true}, [{:exit, :boom}, cast.(:e)]), link: false),
  s_other_exit: s.(5, plain, %{trap: true}, [{:linked_exit, :boom}, {:nap, 50}, cast.(:e)]),
  s_other_exit_no_trap: s.(5, plain, %{}, [{:linked_exit, :boom}]),
  s_api: s.(5, all, %{{:a, :e1} => post}, [cast.(:e1), :stop]),
  s_api_reason: s.(5, plain, %{}, [{:stop, :boom, 100}]),
  s_api_none: s.(5, [GS.HN], %{}, [{:stop, {:shutdown, 1}, 100}, :stop]),
  s_api_busy:
    s.(5, plain, %{go => busy.(100, {:keep, [int.(:i)]})}, [
      cast.(:go),
      {:stop, :normal, 50},
      cast.(:e)
    ]),
  s_api_queued:
    s.(
      5,
      plain,
      %{go => busy.(50, {:keep, [{:state_timeout, 0, :s}, int.(:i)]})},
      casts.([:go, :e]) ++ [:stop]
    ),
  s_api_race: o.(s.(5, plain, %{go => :stop}, [{:spawn, :h, [cast.(:go)]}, :stop]), runs: 1000),
  s_api_race_call:
    o.(s.(5, plain, %{{:a, :q} => {:keep, [{:reply, q, 1}]}}, [ask.(:h, :q), :stop]), runs: 1000),
  s_api_two: o.(s.(5, plain, %{}, [{:spawn, :h, [{:stop, :shutdown, 200}]}, :stop]), runs: 1000),
  s_calls_left:
    s.(5, plain, %{go => busy.(100, {:stop, :shutdown}), {:a, :r} => post}, [
      ask.(:h1, :r),
      {:nap, 50},
      cast.(:go),
      {:nap, 50},
      {:call, :q}
    ]),
  s_terminate_raise:
    s.(5, plain, %{:terminate => :raise, go => {:stop, :shutdown}}, casts.([:go])),
  s_terminate_exit:
    s.(5, plain, %{:terminate => {:exit, :other}, go => {:stop, :shutdown}}, casts.([:go])),
  s_terminate_throw:
    s.(5, plain, %{:terminate => {:throw, :ball}, go => {:stop, :shutdown}}, casts.([:go])),
  s_terminate_slow:
    s.(5, plain, %{:terminate => {:nap, 100}, go => {:stop, :shutdown}}, [
      cast.(:go),
      {:nap, 50},
      {:call, :q}
    ]),
  s_terminate_raise_reply:
    s.(5, plain, %{:terminate => :raise, {:a, :q} => {:bye, :normal, [{:reply, q, 1}]}}, [
      {:call, :q}
    ]),
  s_terminate_raise_api: s.(5, plain, %{terminate: :raise}, [:stop]),
  s_enter_state_in_terminate: s.(5, enter, %{go => {:next, :b, [{:hibernate, 1}]}}, casts.([:go]))
}

[postponing, entering, timing, replying, ending] |> Enum.reduce(&Map.merge/2)
