defmodule GlaPlus.Diagnosis.HTML do
  @moduledoc false

  alias GlaPlus.Check

  def render(report, result, graph \\ nil) do
    title = if report, do: report.property, else: result.property || "Counterexample"

    original =
      if report && Map.has_key?(report, :operations),
        do: Enum.map(report.operations, & &1.id),
        else: []

    highlight =
      Enum.map_join(original, "\n", fn id ->
        "main:has(.op#{id}:is(:hover,:focus)) .op#{id}{background:#d5eeff;border-color:#1674a8}"
      end)

    """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{escape(title)} · GLA+</title>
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
    .scroll{overflow:auto;max-height:68vh;border:1px solid #ccd3dd;border-radius:.5rem}
    .lanes{display:grid;grid-template-columns:4rem repeat(var(--count),minmax(15rem,1fr));min-width:100%}
    .lanes>*{border-bottom:1px solid #d6dde4;padding:.45rem;overflow-wrap:anywhere}
    .lane{position:sticky;top:0;background:#18344c;color:white;font-weight:600;z-index:2}
    .track{border-left:1px solid #d6dde4;background:linear-gradient(90deg,transparent 49.5%,#dce4ec 49.5% 50%,transparent 50%)}
    .card{background:white;border:1px solid #c6d6e5;border-radius:.4rem;padding:.5rem;font-size:.9rem}
    .card.active{background:#e5f4ff;border:2px solid #0f73aa}
    .card.ancestor{border-left:4px solid #148179}
    button{color:#124f7b;background:#fff;border:1px solid #bacbd8;border-radius:.35rem;padding:.3rem;cursor:pointer}
    button:hover,button:focus{background:#e5f4ff}button[data-step]{width:100%;font-weight:700}
    .bar{display:flex;align-items:center;gap:1rem;flex-wrap:wrap;margin:1rem 0}
    .row{display:contents}.row[hidden]{display:none}
    .step{position:sticky;left:0;background:#edf2f7;z-index:1}
    #{highlight}
    </style></head>
    <body><main>
    <header>GLA+ / COUNTEREXAMPLE</header>
    <h1>#{escape(title)}</h1>
    #{comparison(report)}
    #{timeline(graph)}
    <details><summary>Original check and trace</summary><pre>#{escape(Check.format(result))}</pre></details>
    </main></body></html>
    """
  end

  defp comparison(nil), do: ""

  defp comparison(%{mailbox: _} = report),
    do: "<pre>" <> escape(GlaPlus.Diagnosis.format(report)) <> "</pre>"

  defp comparison(report) do
    calls = Map.new(report.operations, &{&1.id, &1})
    original = Enum.map(report.operations, & &1.id)
    values = Enum.map(report.operations, & &1.value)
    first = hd(report.operations)
    server = first.server <> if(first.key, do: "[#{GlaPlus.TLC.Value.term(first.key)}]", else: "")

    """
    <p>Server <strong>#{escape(server)}</strong>. Focus or hover over a call to follow it across both orders.
    Numbers refer to the original trace.</p>
    <div class="orders">
    <section class="failed"><h2>Failing order</h2>#{order(original, values, calls, Enum.map(report.operations, & &1.loc))}</section>
    <section class="passed"><h2>#{GlaPlus.Diagnosis.title(report)} in TLC</h2>#{order(report.passing, report.values, calls, report.locations)}</section>
    </div>
    <h2>What changed?</h2>
    <p>The passing execution reversed #{edges(report.changed, calls)}.</p>
    <p>#{escape(GlaPlus.Diagnosis.conclusion(report, &edges(&1, calls)))}
    Each caller kept its own operation order. Other process steps do not count toward distance.</p>
    """
  end

  defp timeline(nil), do: ""

  defp timeline(graph) do
    lanes = graph.events |> Enum.map(&lane/1) |> Enum.uniq()
    headings = Enum.map_join(lanes, fn name -> ~s(<div class="lane">#{escape(name)}</div>) end)

    rows =
      Enum.map_join(graph.events, fn e ->
        parents = Map.get(graph.parents, e.id, [])

        refs =
          Enum.map_join(parents, " ", fn {id, kind} ->
            ~s(<button data-parent="#{id}">#{kind} ##{id}</button>)
          end)

        gap = if e.id in graph.gaps, do: "<small>Unresolved origin</small>", else: ""

        cells =
          Enum.map_join(lanes, fn name ->
            if name == lane(e) do
              """
              <div class="track"><div class="card">
              <b>#{escape(e.act)}</b> #{escape(e.text)}
              <small>#{escape(e.loc || "")}</small>#{gap}#{refs}
              </div></div>
              """
            else
              ~s(<div class="track"></div>)
            end
          end)

        """
        <div class="row" id="row#{e.id}">
        <div class="step"><button data-step="#{e.id}">##{e.id}</button></div>#{cells}
        </div>
        """
      end)

    """
    <h2>Process timelines</h2>
    <p>Choose a step number to highlight its recorded predecessors. Follow a labelled
    edge to its source. Delivery and timer events appear under the process named by
    the model. The graph can omit dependencies, including what the property read.</p>
    <div class="bar"><label><input id="slice" type="checkbox"> Only selected step and predecessors</label>
    <button id="last">Last step</button><output id="count" aria-live="polite"></output></div>
    <div class="scroll"><div class="lanes" style="--count:#{length(lanes)}">
    <div class="lane">Step</div>#{headings}#{rows}
    </div></div>
    <script>
    const rows = Array.from(document.querySelectorAll('.row'));
    const slice = document.getElementById('slice');
    let current = rows[rows.length-1];
    function select(row, jump) {
      current = row;
      const seen = new Set([row]);
      for (const r of seen) {
        for (const link of r.querySelectorAll('[data-parent]')) {
          seen.add(document.getElementById('row' + link.dataset.parent));
        }
      }
      for (const r of rows) {
        r.hidden = slice.checked && !seen.has(r);
        const card = r.querySelector('.card');
        card.classList.toggle('active', r === row);
        card.classList.toggle('ancestor', r !== row && seen.has(r));
      }
      document.getElementById('count').textContent =
        'Step ' + row.id.slice(3) + ' · ' + (seen.size-1) + ' predecessors · ' + rows.length + ' steps';
      if (jump) row.querySelector('.card').scrollIntoView({block:'center', inline:'center'});
    }
    document.querySelector('.lanes').addEventListener('click', event => {
      const id = event.target.dataset.step || event.target.dataset.parent;
      if (id) select(document.getElementById('row' + id), true);
    });
    slice.onchange = () => select(current,true);
    document.getElementById('last').onclick = () => select(rows[rows.length-1], true);
    select(current,false);
    </script>
    """
  end

  defp lane(%{site: nil, proc: p}), do: p
  defp lane(e), do: "#{e.site}/#{e.proc}"

  defp order(ids, values, calls, locations) do
    items =
      Enum.map_join(Enum.zip([ids, values, locations]), "\n", fn {i, v, loc} ->
        op = calls[i]
        action = if op.kind == :read, do: "reads", else: "writes"

        """
        <li class="op#{i}" tabindex="0"><b>##{op.step}</b>#{escape(op.from)} #{action} <code>#{escape(v)}</code>
        <small>#{escape(loc)}</small></li>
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
