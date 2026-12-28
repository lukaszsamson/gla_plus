defmodule GlaPlus.Step31BytesTest do
  @moduledoc """
  Binaries are sequences of bytes: sizes, `<<...>>` built from bytes,
  integers of several sizes, binaries and code points, and the same in
  patterns. Compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value
  alias Fix.Bytes

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Bytes, Fix.Str, Fix.Review5]}

  setup_all do
    Loader.compile_file("test/fixtures/bytes.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @spec_base %{
    name: "bytes",
    files: ["test/fixtures/bytes.ex"],
    bounds: %{max_mailbox: 4, min_int: -1000, max_int: 100_000, max_timer_fires: 0}
  }

  defp run(name, clients) do
    r =
      Check.run(
        Map.merge(@spec_base, %{
          name: "bytes_#{name}",
          clients: clients,
          props: "scenarios/results_props.tla",
          observe: true
        })
      )

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  cases = [
    {"sizes", :sizes, ["héllo"]},
    {"get", :command, ["GET /a/b"]},
    {"put", :command, ["PUT x"]},
    {"del", :command, ["DEL y"]},
    {"unknown", :command, ["GE"]},
    {"spaces", :count_spaces, ["a b  c "]},
    {"first", :first_byte, ["zed"]},
    {"first_empty", :first_byte, [""]},
    {"frame", :round_trip, ["hello", "tail"]},
    {"frame_empty", :round_trip, ["", ""]},
    {"frame_short", :frame, [<<0, 9, "abc">>]},
    {"header", :header, [<<1, 7, 0, 1, 2, 3, 0, 0>>]},
    {"header_other", :header, [<<2, 7>>]},
    {"make_header", :make_header, [3, 66_051]},
    {"chars", :chars, ["aé€"]},
    {"from_chars", :from_chars, [[97, 233, 8364]]},
    {"numbers", :numbers, ["-41"]},
    {"parts", :parts, ["abcdef"]},
    {"sorted", :sorted, [1]},
    {"keys", :as_keys, [3]},
    {"show", :show, [42]}
  ]

  string_cases = [
    {"str_cases", :cases, ["Hello World"]},
    {"str_length", :cases, ["abc"]},
    {"str_split", :split, ["a,b,,c"]},
    {"str_split_none", :split, ["abc"]},
    {"str_replace", :replace, ["a-b--c-"]},
    {"str_trim", :trim, ["  \t x y \n"]},
    {"str_tests", :tests, ["abcd"]},
    {"str_convert", :convert, ["42"]},
    {"str_parse", :parse, ["GET /a/b HTTP/1.1\r\n"]},
    {"str_parse_bad", :parse, ["nonsense"]}
  ]

  for group <- ModelBatch.groups(string_cases, ["str_cases"]), {name, fun, args} <- group do
    if name != "str_cases", do: @tag(:full)

    test name, %{batches: batches} do
      fun = unquote(fun)
      args = unquote(Macro.escape(args))

      {r, results} =
        ModelBatch.run(batches, @spec_base, Fix.Str, unquote(Macro.escape(group)), unquote(name))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [apply(Fix.Str, fun, args)]
    end
  end

  describe "review round 5" do
    r5 = [
      {"r5_overlong", :utf8, [<<0xE0, 0x80, 0x80>>]},
      {"r5_surrogate", :utf8, [<<0xED, 0xA0, 0x80>>]},
      {"r5_too_large", :utf8, [<<0xF4, 0x90, 0x80, 0x80>>]},
      {"r5_three_bytes", :utf8, ["€x"]},
      {"r5_four_bytes", :utf8, ["😀"]},
      {"r5_encode_surrogate", :encode, [0xD800]},
      {"r5_encode", :encode, [0x20AC]},
      {"r5_part", :part, ["abc"]},
      {"r5_part_bad", :part_bad, ["abc"]},
      {"r5_lengths", :lengths, []},
      {"r5_existing", :existing, ["not_utf8"]},
      {"r5_units", :units, []}
    ]

    for group <- ModelBatch.groups(r5, ["r5_part_bad", "r5_existing"]),
        {name, fun, args} <- group do
      if name not in ["r5_part_bad"], do: @tag(:full)

      test name, %{batches: batches} do
        fun = unquote(fun)
        args = unquote(Macro.escape(args))

        {r, results} =
          ModelBatch.run(
            batches,
            @spec_base,
            Fix.Review5,
            unquote(Macro.escape(group)),
            unquote(name)
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [apply(Fix.Review5, fun, args)]
      end
    end

    # (round 11: the BEAM has atoms the model does not know of, so for a
    # name that no code of the scenario contains the model cannot say)
    test "r5_not_existing" do
      {r, _} =
        run("r5_not_existing", c1: {Fix.Review5, :existing, ["no atom of this program 123"]})

      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "to_existing_atom"
    end

    @tag :full
    test "String.length of text that is not ASCII stops the run (graphemes are not modelled)" do
      assert Fix.Review5.combining("e\u0301") == 1
      {r, _} = run("r5_combining", c1: {Fix.Review5, :combining, ["e\u0301"]})
      assert r.kind == :unsupported, Check.format(r)
    end
  end

  @tag :full
  test "case mapping of text that is not ASCII stops the run" do
    {r, _} = run("str_unicode", c1: {Fix.Str, :cases, ["Żółw"]})
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "not ASCII"
  end

  for group <- ModelBatch.groups(cases, ["frame"]), {name, fun, args} <- group do
    if name != "frame", do: @tag(:full)

    test name, %{batches: batches} do
      fun = unquote(fun)
      args = unquote(Macro.escape(args))

      {r, results} =
        ModelBatch.run(batches, @spec_base, Bytes, unquote(Macro.escape(group)), unquote(name))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [apply(Bytes, fun, args)]
    end
  end

  @tag :full
  test "a frame sent as a message and taken apart by a receive" do
    {r, results} =
      run("message",
        c1: {Bytes, :send_frame, [{:pid, :c2}, "payload"]},
        c2: {Bytes, :take_frame, []}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:sent, {:got, "payload"}]]
  end
end
