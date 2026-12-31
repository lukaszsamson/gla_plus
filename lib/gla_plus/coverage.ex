defmodule GlaPlus.Coverage do
  @moduledoc false

  alias GlaPlus.{Check, Loader, RunDir, Scenario, TLC}
  alias GlaPlus.TLC.Output

  def run(input) do
    {scenario, model} = build(input)
    {hits, reason, stats} = explore(scenario, model)
    %{sites: sites(hits), incomplete: reason, stats: stats}
  end

  def run_many(scenarios) do
    {hits, _, reasons} =
      Enum.reduce(scenarios, {%{}, %{}, []}, fn {path, input}, {hits, builds, reasons} ->
        {scenario, model} = build(input)
        builds = check_builds(builds, path, scenario, model)
        {observed, reason, _stats} = explore(scenario, model)

        hits = Map.merge(hits, observed, fn _site, left, right -> left or right end)
        reasons = if reason, do: ["#{path}: #{reason}" | reasons], else: reasons
        {hits, builds, reasons}
      end)

    incomplete = if reasons != [], do: Enum.join(Enum.reverse(reasons), "\n  ")
    %{sites: sites(hits), incomplete: incomplete}
  end

  # A later file can redefine a module, and ebin: can select a patched
  # build with identical source positions. Check before the next load.
  defp check_builds(builds, path, scenario, model) do
    modules =
      for {site, _} <- Map.get(model, :branches, %{}), into: MapSet.new(), do: elem(site.mfa, 0)

    Enum.reduce(modules, builds, fn mod, acc ->
      digest = Loader.beam_digest(mod, scenario.ebin)

      case acc do
        %{^mod => {^digest, _}} when digest != "unknown" ->
          acc

        %{^mod => {_, first}} ->
          raise ArgumentError,
                "cannot combine coverage for #{inspect(mod)} from different builds in #{first} and #{path}"

        _ ->
          Map.put(acc, mod, {digest, path})
      end
    end)
  end

  defp sites(hits) do
    sites = for {site, hit} <- hits, do: Map.put(site, :hit, hit)
    Enum.sort_by(sites, &{&1.file, &1.line, &1.column, &1.decision, &1.index, &1.mfa, &1.kind})
  end

  defp build(input) do
    scenario = input |> Scenario.new() |> Scenario.check_search!()

    if scenario.search != :exhaustive,
      do: raise(ArgumentError, "branch coverage needs search: :exhaustive")

    if scenario.files == [] and scenario.modules == [],
      do: raise(ArgumentError, "name the code to cover in files: or modules:")

    # The search must go on after a property would have failed. Leave
    # property code out of the translation as well as out of the report.
    projected = %{
      scenario
      | node_steps: :apart,
        observe: false,
        checks: [],
        props: nil,
        invariants: [],
        properties: [],
        finally: [],
        cover: [],
        cover_finally: [],
        eventually: [],
        leads_to: [],
        refines: []
    }

    {scenario, Check.branch_model(projected)}
  end

  defp explore(_, %{reason: reason}), do: {%{}, reason, %{}}

  defp explore(scenario, %{dir: dir, branches: branches, diagnostics: diagnostics}) do
    {status, raw} = TLC.run(dir, workers: scenario.workers, timeout: scenario.timeout)
    out = Output.parse(raw)
    ids = MapSet.new(Output.printed(raw, "GLA_BRANCH"), &elem(&1, 0))

    # Numeric ids are local to a translation. Keep the translator's full
    # site key, including the decision number for tests on the same line.
    hits = Map.new(branches, fn {site, id} -> {site, MapSet.member?(ids, id)} end)

    reason =
      incomplete(status, out, diagnostics) || List.first(Scenario.ets_select_limits(scenario))

    {hits, reason, out.stats}
  end

  defp incomplete(:timeout, _, _), do: "TLC timed out"

  defp incomplete(_, %{outcome: :no_error, raw: raw}, _) do
    cond do
      raw =~ "GLA_TIMER_CUT" -> "timer fire budget reached"
      raw =~ "GLA_CALL_CUT" -> "call timeout budget reached"
      raw =~ "GLA_ETS_BATCH" -> "shared table accesses were batched"
      true -> nil
    end
  end

  defp incomplete(_, %{outcome: {:invariant, "GlaNoHalt"}, trace: trace}, diagnostics) do
    case List.last(trace) do
      %{vars: %{"halt" => ["overflow", bound, who]}} ->
        "#{bound} bound exceeded by #{inspect(who)}"

      %{vars: %{"halt" => ["unsupported", why]}} when is_binary(why) ->
        why

      %{vars: %{"halt" => ["unsupported", id]}} when is_map_key(diagnostics, id) ->
        Map.fetch!(diagnostics, id)

      _ ->
        "a bound or unsupported operation stopped the search. Run mix gla.check for details"
    end
  end

  defp incomplete(_, %{outcome: {:error, message}}, _), do: message
  defp incomplete(_, %{outcome: reason}, _), do: inspect(reason)

  def format(%{sites: sites, incomplete: incomplete}) do
    count = Enum.count(sites, & &1.hit)

    labels = Enum.frequencies_by(sites, &location/1)

    lines =
      for site <- sites do
        {m, f, a} = site.mfa

        status =
          cond do
            site.hit -> "hit"
            incomplete -> "unknown"
            true -> "unseen"
          end

        suffix = if labels[location(site)] > 1, do: " (decision #{site.decision})", else: ""
        "#{status}  #{site.file}:#{site.line}  #{inspect(m)}.#{f}/#{a}  #{site.label}#{suffix}"
      end

    summary = "#{count} of #{length(sites)} translated alternatives observed within bounds."

    Enum.join(
      lines ++ [summary] ++ if(incomplete, do: ["INCOMPLETE: #{incomplete}"], else: []),
      "\n"
    )
  end

  defp location(s), do: {s.file, s.line, s.mfa, s.label}

  # Number before inlining. The same function can be translated at several
  # call sites, and two decisions can have the same source line.
  def annotate(mod, {fun, arity}, definition) do
    mfa = {mod, fun, arity}

    {tree, _} =
      :cerl_trees.mapfold(
        fn node, n ->
          case :cerl.type(node) do
            :case ->
              clauses = clauses(node, mfa, n)
              {:cerl.update_c_case(node, :cerl.case_arg(node), clauses), n + 1}

            :letrec ->
              {:cerl.add_ann([{:gla_receive, {mfa, n}}], node), n + 1}

            _ ->
              {node, n}
          end
        end,
        1,
        definition
      )

    tree
  end

  # Core retains the source positions of the alternatives still present
  # after Elixir and Erlang optimizations. Do not count match failures or
  # the compiler's own tests nested inside a guard.
  defp clauses(node, mfa, n) do
    ann = :cerl.get_ann(node)
    clauses = :cerl.case_clauses(node)

    kind =
      cond do
        Enum.any?(clauses, &takes_message?/1) -> :receive
        List.keymember?(ann, :function, 0) -> :clause
        true -> :branch
      end

    for {clause, i} <- Enum.with_index(clauses, 1) do
      info = :cerl.get_ann(clause)
      site = site(info, mfa, kind, n, i)

      if site && :compiler_generated not in ann &&
           (:compiler_generated not in info or
              (kind == :branch and length(clauses) == 2 and not failure?(clause))) do
        label = site.label <> literal(clause)
        :cerl.add_ann([{:gla_site, Map.put(site, :label, label)}], clause)
      else
        clause
      end
    end
  end

  defp takes_message?(clause) do
    body = :cerl.clause_body(clause)

    :cerl.type(body) == :seq and remove_message?(:cerl.seq_arg(body))
  end

  defp remove_message?(node) do
    :cerl.type(node) == :primop and :cerl.concrete(:cerl.primop_name(node)) == :remove_message
  end

  defp failure?(clause) do
    body = :cerl.clause_body(clause)
    :cerl.type(body) == :primop and :cerl.concrete(:cerl.primop_name(body)) == :match_fail
  end

  defp literal(clause) do
    case :cerl.clause_pats(clause) do
      [one | _] ->
        if :cerl.is_literal(one), do: " (#{inspect(:cerl.concrete(one), limit: 3)})", else: ""

      _ ->
        ""
    end
  end

  # A single catch-all clause can lose its case entirely. The receive
  # primitive still gives us the source position of the message arm.
  def receive_sites(node, shape, timeout) do
    case List.keyfind(:cerl.get_ann(node), :gla_receive, 0) do
      {:gla_receive, {mfa, n}} ->
        message =
          if :cerl.type(shape.taken) == :seq and remove_message?(:cerl.seq_arg(shape.taken)) do
            site(:cerl.get_ann(shape.origin), mfa, :receive, n, 1)
          end

        timed =
          if timeout != ~S|TAtom("infinity")| do
            Enum.find_value([shape.timeout, shape.after_body, shape.origin], fn source ->
              site(:cerl.get_ann(source), mfa, :after, n, 0)
            end)
          end

        {message, timed}

      nil ->
        {nil, nil}
    end
  end

  defp site(ann, {m, _, _} = mfa, kind, n, index) do
    pos =
      Enum.find_value(ann, fn
        {l, c} when is_integer(l) and l > 0 -> {l, c}
        l when is_integer(l) and l > 0 -> {l, 0}
        _ -> nil
      end)

    with {line, column} <- pos, {:file, file} <- List.keyfind(ann, :file, 0) do
      %{
        mfa: mfa,
        file: Loader.shown_file(m, to_string(file)),
        line: line,
        column: column,
        decision: n,
        kind: kind,
        index: index,
        label: if(kind == :after, do: "after", else: "#{kind} ##{index}")
      }
    end
  end

  # h is the step's working heap. Filed saves only the process dictionary
  # and tables, so the set travels through continuations but never becomes
  # part of a state or the next step's heap.
  def helpers do
    ~S"""
    GlaBranchIds(h) == IF "glaHits" \in DOMAIN h THEN h.glaHits ELSE {}
    GlaHit(h, i) == ("glaHits" :> (GlaBranchIds(h) \cup {i})) @@ h
    """
  end

  # The action constraint sees even transitions to an already seen state.
  # It always returns TRUE. As with cover:, a register per site only
  # suppresses repeat printing on that worker. The reader unions the hits
  # from all workers. No set of hits grows in the state graph.
  def prepare(scenario, code, branches, constants) do
    init =
      "GlaBranchInit == Init /\\ (\\A i \\in 1..#{map_size(branches)} : TLCSet(10 + i, FALSE))"

    extra = ~S"""
    GlaBranchOut(o) == <<"gla_branches", IF "h" \in DOMAIN o THEN GlaBranchIds(o.h) ELSE {}>>
    GlaBranchHits(step) ==
      IF Len(step.out) = 0 THEN {}
      ELSE IF step.out[1] = "gla_branches" THEN step.out[2]
      ELSE IF step.out[1] \in {"chose", "spawn"} /\ step.act # "erpc" THEN step.loc
      ELSE {}
    GlaBranchTrack ==
      IF halt' = <<>>
      THEN \A i \in GlaBranchHits(last') :
             TLCGet(10 + i) \/ (PrintT(<<"GLA_BRANCH", i>>) /\ TLCSet(10 + i, TRUE))
      ELSE TRUE
    """

    cfg =
      RunDir.cfg(constants ++ [Brief: "<- GlaBranchOut"], ["GlaNoHalt", "GlaTimerProbe"], [],
        init: "GlaBranchInit",
        deadlock: false
      )

    dir =
      RunDir.prepare("coverage_#{scenario.name}", [], %{
        "GlaCode.tla" => code,
        "MC.tla" => RunDir.root("GlaKernel", nil, scenario.bounds, init <> "\n" <> extra),
        "MC.cfg" => cfg <> "\nACTION_CONSTRAINT GlaBranchTrack\n"
      })

    %{dir: dir, branches: branches}
  end
end
