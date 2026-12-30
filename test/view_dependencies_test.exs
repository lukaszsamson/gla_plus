Code.require_file("fixtures/step216.ex", __DIR__)

defmodule GlaPlus.ViewDependenciesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tmp_dir
  @moduletag :tlc
  @moduletag :capture_log

  defp write_module(dir, name, body) do
    path = Path.join(dir, name <> ".tla")

    File.write!(path, """
    ---------------- MODULE #{name} ----------------
    #{body}
    =================================================
    """)

    path
  end

  defp assert_found(name, props, predicate) do
    r =
      Check.run(%{
        name: "view_#{name}",
        files: ["test/fixtures/step216.ex"],
        servers: [srv: {Fix.Step216.Noisy, :chosen}],
        props: props,
        invariants: [predicate]
      })

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == String.replace_prefix(predicate, "GlaCheck_", "")
    refute File.read!(Path.join(r.dir, "MC.cfg")) =~ "VIEW "
  end

  test "an alias of a predicate from the second line of EXTENDS", %{tmp_dir: dir} do
    File.cp!("test/fixtures/step216_props.tla", Path.join(dir, "step216_props.tla"))
    write_module(dir, "BaseOnly", "Unrelated == TRUE")

    props =
      write_module(dir, "Multi", """
      EXTENDS BaseOnly,
              step216_props
      NoDefaultHandler == Step216NoDefault
      """)

    assert_found("multi", props, "NoDefaultHandler")
  end

  test "TLA string literals can contain comment delimiters", %{tmp_dir: dir} do
    props =
      write_module(dir, "Delimiters", """
      EXTENDS GlaKernel
      OpenText == "(*"
      NoDefaultHandler == last.act = "recv" => last.loc # "use GenServer default"
      CloseText == "*)"
      """)

    assert_found("delimiters", props, "NoDefaultHandler")
  end

  test "a kernel operator can expose the step without spelling out its name", %{tmp_dir: dir} do
    props =
      write_module(dir, "KernelAlias", """
      EXTENDS GlaKernel
      StepRecord == GlaFairVars[Len(GlaFairVars)]
      NoDefaultHandler == StepRecord.act = "recv" => StepRecord.loc # "use GenServer default"
      """)

    assert_found("alias", props, "NoDefaultHandler")
  end

  test "a generated predicate can be named directly without a property module" do
    assert_found("named", nil, "GlaCheck_no_unexpected_messages")
  end
end
