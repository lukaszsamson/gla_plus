defmodule GlaPlus.Diagnosis.HTML do
  @moduledoc false

  alias GlaPlus.Check

  # Standalone. Hover over or focus a call to find it in the other order.
  def render(report, result) do
    calls = Map.new(report.operations, &{&1.id, &1})
    original = Enum.map(report.operations, & &1.id)
    values = Enum.map(report.operations, & &1.value)
    first = hd(report.operations)
    server = first.server <> if(first.key, do: "[#{GlaPlus.TLC.Value.term(first.key)}]", else: "")

    highlight =
      Enum.map_join(original, "\n", fn id ->
        "main:has(.op#{id}:is(:hover,:focus)) .op#{id}{background:#d5eeff;border-color:#1674a8}"
      end)

    """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{escape(report.property)} · GLA+</title>
    <style>
    *{box-sizing:border-box}
    body{background:#f5f6f7;color:#162739;font:16px/1.5 system-ui;margin:0}
    main{max-width:70rem;padding:3rem 1.5rem;margin:auto}
    h1{font-size:clamp(1.6rem,4vw,2.4rem);margin:.3rem 0;overflow-wrap:anywhere}
    h2{font-size:1.15rem;margin:0 0 .7rem}
    header{font-weight:700;color:#415974;letter-spacing:.1em;font-size:.8rem}
    .orders{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:1.5rem;margin:2rem 0}
    .failed h2{color:#a6361f}.passed h2{color:#116356}
    ol{list-style:none;padding:0;margin:0}
    li{border:1px solid #d5dce1;border-radius:.5rem;padding:1rem;background:white;margin:.6rem 0;overflow-wrap:anywhere}
    b{color:#455c71;margin-right:.65rem}
    small{display:block;color:#546679;font:13px/1.6 monospace;margin-top:.4rem}
    details{background:white;border:1px solid #d5dce1;border-radius:.5rem;padding:1rem;margin-top:1.5rem}
    summary{cursor:pointer;font-weight:600}pre{overflow:auto;padding:.5rem}
    @media(max-width:44rem){.orders{grid-template-columns:minmax(0,1fr)}}
    #{highlight}
    </style></head>
    <body><main>
    <header>GLA+ / COUNTEREXAMPLE</header>
    <h1>#{escape(report.property)}</h1>
    <p>Server <strong>#{escape(server)}</strong>. Focus or hover over a call to follow it across both orders.
    Numbers refer to the original trace.</p>
    <div class="orders">
    <section class="failed"><h2>Failing order</h2>#{order(original, values, calls)}</section>
    <section class="passed"><h2>Nearest passing execution in TLC</h2>#{order(report.passing, report.values, calls)}</section>
    </div>
    <h2>Which order mattered?</h2>
    <p>The passing execution reversed #{edges(report.changed, calls)}.</p>
    <p>Among completed orders checked, none passed with #{edges(report.slice, calls)}.
    Each caller kept its own operation order. Other process steps do not count toward distance.</p>
    <details><summary>Original check and trace</summary><pre>#{escape(Check.format(result))}</pre></details>
    </main></body></html>
    """
  end

  defp order(ids, values, calls) do
    items =
      Enum.map_join(Enum.zip(ids, values), "\n", fn {i, v} ->
        op = calls[i]
        action = if op.kind == :read, do: "reads", else: "writes"

        """
        <li class="op#{i}" tabindex="0"><b>##{op.step}</b>#{escape(op.from)} #{action} <code>#{escape(v)}</code>
        <small>#{escape(op.loc)}</small></li>
        """
      end)

    "<ol>#{items}</ol>"
  end

  defp edges(pairs, calls),
    do:
      Enum.map_join(pairs, " and ", fn {a, b} -> "##{calls[a].step} before ##{calls[b].step}" end)

  defp escape(s) do
    s
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
