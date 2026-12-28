defmodule GlaPlus.ReplayOTPTest do
  use ExUnit.Case, async: true
  alias GlaPlus.ReplayOTP

  @moduletag :tmp_dir

  # A minimal output of the transformation. None of the copies is loaded.
  defp forms(copy, value) do
    [
      {:attribute, 1, :module, copy},
      {:attribute, 2, :export, [get: 0]},
      {:function, 3, :get, 0, [{:clause, 3, [], [], [{:atom, 3, value}]}]}
    ]
  end

  test "only identical inputs reuse an OTP copy", %{tmp_dir: dir} do
    {:gen_server, beam, _} = :code.get_object_code(:gen_server)
    gates = %{{:erlang, :monitor, 3} => "gl_monitor"}
    first = forms(:gla_lock, :first)

    compiler = fn copy, input, redirects, forms, opts ->
      assert {:ok, ^copy, code} =
               ReplayOTP.compile(dir, :gen_server, copy, input, redirects, forms, opts)

      code
    end

    code = compiler.(:gla_lock, beam, gates, first, [])
    assert ^code = compiler.(:gla_lock, beam, gates, first, [])
    assert [entry] = File.ls!(dir)
    # A partial write or the wrong input under that name is a miss.
    File.write!(Path.join(dir, entry), "incomplete")
    assert ^code = compiler.(:gla_lock, beam, gates, first, [])
    compiler.(:gla_lock, beam <> "changed", gates, first, [])
    compiler.(:gla_lock, beam, %{}, first, [])
    compiler.(:gla_lock, beam, gates, first, [:debug_info])
    compiler.(:gla_multi, beam, gates, forms(:gla_multi, :first), [])
    refute code == compiler.(:gla_lock, beam, gates, forms(:gla_lock, :other), [])
    assert length(File.ls!(dir)) == 6
  end

  test "scenario modules bypass reuse and a missing directory leaves compilation intact", %{
    tmp_dir: dir
  } do
    for {mod, copy, path} <- [
          {Fix.Server, Fix.Server, dir},
          {:gen, :gen, dir},
          {:gen_server, :gla_lock, Path.join(dir, "absent")}
        ] do
      input = forms(copy, :ok)
      expected = :compile.noenv_forms(input, [])
      assert ^expected = ReplayOTP.compile(path, mod, copy, "", %{}, input, [])
    end

    assert File.ls!(dir) == []
  end
end
