defmodule GlaPlus.TraceReadingTest do
  @moduledoc """
  The values of a trace as TLC prints them, read by `GlaPlus.TLC.Value`
  and `GlaPlus.TLC.Output`. The tokens were a regular expression once
  and are read byte by byte now (a long trace took most of
  its time there); what is read is the same. No TLC here.
  """
  use ExUnit.Case, async: true
  alias GlaPlus.TLC.{Output, Value}

  test "sequences, sets, records, functions, model values, numbers" do
    assert Value.parse("<<1, -2, TRUE, FALSE, srv, c_1>>") ==
             [1, -2, true, false, {:mv, "srv"}, {:mv, "c_1"}]

    assert Value.parse("{}") == {:set, []}
    assert Value.parse("{1, {2}}") == {:set, [1, {:set, [2]}]}

    assert Value.parse("[a |-> 1, b |-> <<>>, c |-> [i |-> -7]]") ==
             {:rec, %{"a" => 1, "b" => [], "c" => {:rec, %{"i" => -7}}}}

    assert Value.parse("(c1 :> <<\"ok\">> @@ c2 :> {})") ==
             {:fun, [{{:mv, "c1"}, ["ok"]}, {{:mv, "c2"}, {:set, []}}]}
  end

  test "a value that TLC wrapped over lines, with its indentation" do
    text = """
    [ act |-> "recv",
              p |-> srv,
      out |->
          << "ret",
             [t |-> <<[a |-> "ok"], [i |-> 12]>>] >> ]
    """

    assert Value.parse(text) ==
             {:rec,
              %{
                "act" => "recv",
                "p" => {:mv, "srv"},
                "out" => ["ret", {:rec, %{"t" => [{:rec, %{"a" => "ok"}}, {:rec, %{"i" => 12}}]}}]
              }}
  end

  test "strings: what is in them is no token, and the escapes are undone" do
    assert Value.parse(~S(<<">>", "[a |-> 1]", "", " ", "a,b">>)) ==
             [">>", "[a |-> 1]", "", " ", "a,b"]

    assert Value.parse(~S(<<"say \"hi\"", "a\\b", "l1\nl2", "t\tr\rf\f", "\q">>)) ==
             ["say \"hi\"", "a\\b", "l1\nl2", "t\tr\rf\f", "q"]

    assert Value.parse(~S("zażółć >> ") <> "x") == "zażółć >> "
    # (a line end in a string is part of it)
    assert Value.parse("<<\"a\nb\">>") == ["a\nb"]
  end

  test "what is no token is passed over, as the regular expression did" do
    # a lone | : @ < > - . and a quote that opens no string
    assert Value.parse("<< 1 | 2 : 3 @ 4 < 5 > 6 - 7 . 8 >>") == [1, 2, 3, 4, 5, 6, 7, 8]
    assert Value.parse("<<a, \"b>>") == [{:mv, "a"}, {:mv, "b"}]
    # (a backslash before a line end: the string alternative did not match)
    assert Value.parse("<<\"a\\\nb\", c>>") == [{:mv, "a"}, {:mv, "b"}, {:mv, "c"}]
    # a number goes as far as its digits; a name does not begin with one
    assert Value.parse("<<12ab, -3x, _y9>>") ==
             [12, {:mv, "ab"}, -3, {:mv, "x"}, {:mv, "_y9"}]
  end

  test "a trace: the states, their actions and variables" do
    raw = """
    Error: Invariant GlaElixir1 is violated.
    Error: The behavior up to this point is:
    State 1: <Initial predicate>
    /\\ st = (srv :> [a |-> "idle"])
    /\\ last = [act |-> "init"]

    State 2: <Run(srv) line 12, col 3 to line 40, col 20 of module GlaKernel>
    /\\ st = ( srv :>
          [ t |->
                << [a |-> "busy"],
                   [i |-> 1] >> ] )
    /\\ last = [act |-> "recv", p |-> srv]

    12 states generated, 7 distinct states found, 0 states left on queue.
    """

    out = Output.parse(raw)
    assert out.outcome == {:invariant, "GlaElixir1"}
    assert out.stats == %{generated: 12, distinct: 7}

    assert out.trace == [
             %{
               n: 1,
               action: "Initial predicate",
               vars: %{
                 "st" => {:fun, [{{:mv, "srv"}, {:rec, %{"a" => "idle"}}}]},
                 "last" => {:rec, %{"act" => "init"}}
               }
             },
             %{
               n: 2,
               action: "Run(srv)",
               vars: %{
                 "st" =>
                   {:fun,
                    [
                      {{:mv, "srv"},
                       {:rec, %{"t" => [{:rec, %{"a" => "busy"}}, {:rec, %{"i" => 1}}]}}}
                    ]},
                 "last" => {:rec, %{"act" => "recv", "p" => {:mv, "srv"}}}
               }
             }
           ]
  end
end
