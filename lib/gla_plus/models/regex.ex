defmodule GlaPlus.Models.Regex do
  @moduledoc """
  `:re.run/3` for the model: a backtracking matcher in plain Elixir, which
  the compiler translates like any other library code.

  Elixir's `Regex` is translated from its own source; the one function of
  it that calls `:re.run/3` (its private `do_run/3`, in Elixir 1.19 `safe_run/3`) comes here instead. So
  `Regex.run/3`, `scan/3`, `replace/4`, `split/3`, `named_captures/3` and
  `match?/2` are Elixir's, and only the matching is this module's.

  What it matches as PCRE does: literals, `.`, classes (ranges, negation,
  `\\d \\w \\s` and their complements, POSIX names), `^ $ \\A \\z \\Z \\b
  \\B`, groups (capturing, named, `(?:)`), alternation, the quantifiers
  `* + ? {n} {n,} {n,m}` greedy and lazy, backreferences `\\1`..`\\9`,
  lookahead. With the options caseless, multiline and dotall; `unicode`
  for text and patterns that are ASCII.

  Anything else (lookbehind, possessive quantifiers, atomic groups,
  inline options, `\\p{..}`, the options extended / ungreedy / firstline,
  text that is not ASCII with `unicode`) stops the check as unsupported:
  it is never matched approximately.

  A positive lookahead that can come before the first character a match
  takes (`(?:(?=a))a`, `((?=a)|(?=a))a`; not `(?=a)a`) is left to PCRE on
  OTP 27, and with caseless on later versions: its search optimization
  can discard a match. On OTP 27 a capturing group inside a lookaround
  under a repetition (`(?:(?=(a?)).)+`) is too: PCRE 8 keeps what a
  failed iteration captured there. On OTP 28 and later a zero count on
  a group with alternatives (`(|(?=b)){0}`) is left to PCRE2 because
  a skipped alternative can still affect where its search starts.

  It is compared with `:re.run/3` on generated patterns and subjects in
  `test/step63_regex_test.exs`.
  """

  alias GlaPlus.Prelude

  @doc "What `:re.run(subject, compiled, options)` returns."
  def run(source, copts, subject, options) do
    fl = flags(copts, source, subject)
    {ast, ngroups, names} = parse(source)
    supported(ast, fl)
    global = :lists.member(:global, options)
    offset = offset(options)
    {what, type} = capture(options)

    # :re validates capture numbers even when the subject does not match.
    if is_list(what) and :lists.any(fn x -> is_integer(x) and x < 0 end, what),
      do: :erlang.error(:badarg)

    if offset < 0 or offset > byte_size(subject), do: Prelude.unsupported(:regex_offset)

    found =
      if global,
        do: all(ast, subject, offset, fl),
        else: first(ast, subject, offset, fl)

    idxs = fn m -> indexes(what, m, ngroups, names) end

    case found do
      [] ->
        :nomatch

      # (nothing asked for: an empty list of groups, or the names of none)
      _ when what == :none or what == [] or (what == :all_names and names == []) ->
        :match

      [m | _] when not global ->
        {:match, values(idxs.(m), m, subject, type)}

      ms ->
        {:match, :lists.map(fn m -> values(idxs.(m), m, subject, type) end, ms)}
    end
  end

  @doc "The names of the groups, sorted: `:re.inspect(pattern, :namelist)`."
  def names(source) do
    {_ast, _n, names} = parse(source)
    :lists.sort(:lists.map(fn {name, _} -> name end, names))
  end

  @doc "Is the pattern one this module matches? (Stops the check if not.)"
  def check(source, copts) do
    fl = flags(copts, source, "")
    {ast, _n, _names} = parse(source)
    supported(ast, fl)
    :ok
  end

  # --- options --------------------------------------------------------

  # (PCRE2, from OTP 28: with ucp, [:upper:] and [:lower:] are properties
  # that caseless does not widen. PCRE before it widens them.)
  if List.to_integer(:erlang.system_info(:otp_release)) >= 28 do
    defp ucp?(copts), do: :lists.member(:ucp, copts)
  else
    defp ucp?(_copts), do: false
  end

  # {caseless, multiline, dotall, ucp}
  defp flags(copts, source, subject) do
    :lists.foreach(
      fn opt ->
        cond do
          opt == :caseless or opt == :multiline or opt == :dotall or opt == :export ->
            :ok

          opt == :unicode or opt == :ucp ->
            if ascii?(source, 0) and ascii?(subject, 0),
              do: :ok,
              else: Prelude.unsupported(:regex_unicode)

          # (what Elixir's `s` adds: a carriage return then ends a line)
          opt == {:newline, :anycrlf} ->
            if has?(subject, 13, 0), do: Prelude.unsupported(:regex_newline), else: :ok

          true ->
            Prelude.unsupported(:regex_option)
        end
      end,
      copts
    )

    {:lists.member(:caseless, copts), :lists.member(:multiline, copts),
     :lists.member(:dotall, copts), ucp?(copts)}
  end

  defp ascii?(bin, i) do
    cond do
      i >= byte_size(bin) -> true
      :binary.at(bin, i) >= 128 -> false
      true -> ascii?(bin, i + 1)
    end
  end

  defp has?(bin, c, i) do
    cond do
      i >= byte_size(bin) -> false
      :binary.at(bin, i) == c -> true
      true -> has?(bin, c, i + 1)
    end
  end

  defp offset([{:offset, n} | _]), do: n
  defp offset([_ | rest]), do: offset(rest)
  defp offset([]), do: 0

  defp capture([{:capture, :none} | _]), do: {:none, :index}
  defp capture([{:capture, what} | _]), do: {what, :index}

  defp capture([{:capture, what, type} | _]) do
    if type == :index or type == :binary,
      do: {what, type},
      else: Prelude.unsupported(:regex_capture_type)
  end

  defp capture([_ | rest]), do: capture(rest)
  defp capture([]), do: {:all, :index}

  # --- results --------------------------------------------------------

  # which groups a match gives: 0 is the whole match
  defp indexes(what, {_s, _e, caps}, ngroups, names) do
    cond do
      what == :all -> :lists.seq(0, highest(caps, ngroups))
      what == :first -> [0]
      what == :all_but_first -> :lists.seq(1, highest(caps, ngroups))
      what == :none -> []
      what == :all_names -> :lists.map(fn n -> named(n, names) end, sorted_names(names))
      is_list(what) -> :lists.map(fn x -> index_of(x, names, ngroups) end, what)
      true -> Prelude.unsupported(:regex_capture)
    end
  end

  defp sorted_names(names), do: :lists.sort(:lists.map(fn {name, _} -> name end, names))

  # (trailing groups that took no part are left out, as :re does)
  defp highest(_caps, 0), do: 0

  defp highest(caps, n) do
    if :erlang.is_map_key(n, caps), do: n, else: highest(caps, n - 1)
  end

  defp index_of(x, names, ngroups) do
    cond do
      is_integer(x) and x >= 0 and x <= ngroups -> x
      is_integer(x) -> -1
      is_binary(x) -> named(x, names)
      is_atom(x) -> named(:erlang.atom_to_binary(x), names)
      true -> Prelude.unsupported(:regex_capture)
    end
  end

  defp named(_name, []), do: -1
  defp named(name, [{name, i} | _]), do: i
  defp named(name, [_ | rest]), do: named(name, rest)

  defp values(idxs, {s, e, caps}, subject, type) do
    :lists.map(
      fn i ->
        span =
          cond do
            i == 0 -> {s, e - s}
            i > 0 and :erlang.is_map_key(i, caps) -> :erlang.map_get(i, caps)
            true -> {-1, 0}
          end

        case {type, span} do
          {:index, _} -> span
          {:binary, {-1, 0}} -> ""
          {:binary, {at, len}} -> :erlang.binary_part(subject, at, len)
        end
      end,
      idxs
    )
  end

  # --- searching ------------------------------------------------------

  # the leftmost match from `pos` on: [] or [{start, end, captures}]
  defp first(ast, s, pos, fl) do
    case m([ast], s, pos, %{}, fl) do
      nil -> if pos < byte_size(s), do: first(ast, s, pos + 1, fl), else: []
      {e, caps} -> [{pos, e, caps}]
    end
  end

  # every match, as :re's `global` gives them: after an empty match, one
  # that is not empty at the same place, else from the next byte on
  # OTP 27's re:loopexec retries at the original search offset even when
  # the empty match was found later. PCRE2 retries at the match itself.
  if List.to_integer(:erlang.system_info(:otp_release)) < 28 do
    defp retry_offset(offset, _start), do: offset
  else
    defp retry_offset(_offset, start), do: start
  end

  defp all(ast, s, pos, fl) when pos <= byte_size(s) do
    case first(ast, s, pos, fl) do
      [] ->
        []

      [{st, e, _} = found] when st != e ->
        [found | all(ast, s, e, fl)]

      [{st, _, _} = found] ->
        at = retry_offset(pos, st)

        retry =
          if at < byte_size(s) and not zero_width?(ast),
            do: m([ast, {:nonempty, at}], s, at, %{}, fl)

        case retry do
          nil when st == byte_size(s) -> [found]
          nil -> [found | all(ast, s, st + 1, fl)]
          {e, caps} -> [found, {at, e, caps} | all(ast, s, st + (e - at), fl)]
        end
    end
  end

  defp all(_ast, _s, _pos, _fl), do: []

  # A nonempty retry of nested repetitions of empty alternatives can
  # exhaust every combination. Keep the first match and its captures.
  # A backreference can consume text captured inside a lookahead.
  defp zero_width?({:group, _, inner}), do: zero_width?(inner)
  defp zero_width?({:rep, _, 0, 0, _}), do: true
  defp zero_width?({:rep, inner, _, _, _}), do: zero_width?(inner)
  defp zero_width?({:seq, nodes}), do: zero_width?(nodes)
  defp zero_width?({:alt, nodes}), do: zero_width?(nodes)
  defp zero_width?([]), do: true
  defp zero_width?([node | rest]), do: zero_width?(node) and zero_width?(rest)
  defp zero_width?(node), do: assertion?(node)

  # --- matching -------------------------------------------------------
  #
  # `todo` is what is still to be matched, in order: the continuation,
  # as a list. An alternative that fails gives nil and the next is tried.

  defp m([], _s, pos, caps, _fl), do: {pos, caps}

  defp m([node | rest], s, pos, caps, fl) do
    size = byte_size(s)

    case node do
      {:char, c} ->
        if pos < size and same?(:binary.at(s, pos), c, fl),
          do: m(rest, s, pos + 1, caps, fl),
          else: nil

      :any ->
        if pos < size and (elem(fl, 2) or :binary.at(s, pos) != 10),
          do: m(rest, s, pos + 1, caps, fl),
          else: nil

      {:set, neg, items} ->
        if pos < size and member?(:binary.at(s, pos), items, fl) != neg,
          do: m(rest, s, pos + 1, caps, fl),
          else: nil

      {:seq, nodes} ->
        m(nodes ++ rest, s, pos, caps, fl)

      {:alt, [only]} ->
        m([only | rest], s, pos, caps, fl)

      {:alt, [one | more]} ->
        case m([one | rest], s, pos, caps, fl) do
          nil -> m([{:alt, more} | rest], s, pos, caps, fl)
          found -> found
        end

      {:group, nil, inner} ->
        m([inner | rest], s, pos, caps, fl)

      {:group, i, inner} ->
        capture_group(inner, i, rest, s, pos, caps, fl)

      {:close, i, start} ->
        m(rest, s, pos, :maps.put(i, {start, pos - start}, caps), fl)

      # A character class consumes exactly one byte and changes no
      # captures. Try the rest at the end of the run, then back up a
      # byte at a time without building the continuation for each byte.
      {:rep, {:set, neg, items}, min, :inf, true} when min <= 1 ->
        last = set_end(s, pos, neg, items, fl)

        if min == 1 and last == pos,
          do: nil,
          else: back_up(rest, s, last, pos + min, caps, fl)

      # (x+ and the last of x{n,} is the loop itself: an iteration that
      # matched nothing ends it, the first one too)
      {:rep, inner, 1, :inf, greedy} ->
        m([inner, {:again, inner, :inf, greedy, pos} | rest], s, pos, caps, fl)

      {:rep, inner, min, max, greedy} when min > 0 ->
        m([inner, {:rep, inner, min - 1, less(max), greedy} | rest], s, pos, caps, fl)

      {:rep, _inner, 0, 0, _greedy} ->
        m(rest, s, pos, caps, fl)

      {:rep, inner, 0, max, true} ->
        case m([inner, more(inner, max, true, pos) | rest], s, pos, caps, fl) do
          nil -> m(rest, s, pos, caps, fl)
          found -> found
        end

      {:rep, inner, 0, max, false} ->
        case m(rest, s, pos, caps, fl) do
          nil -> m([inner, more(inner, max, false, pos) | rest], s, pos, caps, fl)
          found -> found
        end

      # (a repetition without an upper bound that matched nothing is not
      # repeated; one with a bound is that many optional copies, and each
      # is tried whatever the one before it matched)
      {:again, inner, max, greedy, start} ->
        if pos == start,
          do: m(rest, s, pos, caps, fl),
          else: m([{:rep, inner, 0, max, greedy} | rest], s, pos, caps, fl)

      :bol ->
        # (multiline: after a line feed, but not after the one that ends the text)
        if pos == 0 or (elem(fl, 1) and pos < size and :binary.at(s, pos - 1) == 10),
          do: m(rest, s, pos, caps, fl),
          else: nil

      :eol ->
        if pos == size or (pos == size - 1 and :binary.at(s, pos) == 10) or
             (elem(fl, 1) and :binary.at(s, pos) == 10),
           do: m(rest, s, pos, caps, fl),
           else: nil

      :bos ->
        if pos == 0, do: m(rest, s, pos, caps, fl), else: nil

      :eos ->
        if pos == size, do: m(rest, s, pos, caps, fl), else: nil

      :eosn ->
        if pos == size or (pos == size - 1 and :binary.at(s, pos) == 10),
          do: m(rest, s, pos, caps, fl),
          else: nil

      {:wordb, want} ->
        if word_at?(s, pos - 1) != word_at?(s, pos) == want,
          do: m(rest, s, pos, caps, fl),
          else: nil

      {:look, inner, true} ->
        case m([inner], s, pos, caps, fl) do
          nil -> nil
          {_, caps} -> m(rest, s, pos, caps, fl)
        end

      {:look, inner, false} ->
        case m([inner], s, pos, caps, fl) do
          nil -> m(rest, s, pos, caps, fl)
          _ -> nil
        end

      {:backref, i} ->
        if :erlang.is_map_key(i, caps) do
          {at, len} = :erlang.map_get(i, caps)

          if pos + len <= size and same_part?(s, at, pos, len, fl),
            do: m(rest, s, pos + len, caps, fl),
            else: nil
        else
          nil
        end

      {:nonempty, start} ->
        if pos == start, do: nil, else: m(rest, s, pos, caps, fl)
    end
  end

  defp set_end(s, pos, neg, items, fl) do
    if pos < byte_size(s) and member?(:binary.at(s, pos), items, fl) != neg,
      do: set_end(s, pos + 1, neg, items, fl),
      else: pos
  end

  defp back_up(rest, s, pos, first, caps, fl) do
    case m(rest, s, pos, caps, fl) do
      nil when pos > first -> back_up(rest, s, pos - 1, first, caps, fl)
      result -> result
    end
  end

  defp more(inner, :inf, greedy, pos), do: {:again, inner, :inf, greedy, pos}
  defp more(inner, max, greedy, _pos), do: {:rep, inner, 0, max - 1, greedy}

  defp less(:inf), do: :inf
  defp less(n), do: n - 1

  defp same?(a, b, fl), do: a == b or (elem(fl, 0) and lower(a) == lower(b))

  defp lower(c) when c >= ?A and c <= ?Z, do: c + 32
  defp lower(c), do: c

  defp other_case(c) when c >= ?A and c <= ?Z, do: c + 32
  defp other_case(c) when c >= ?a and c <= ?z, do: c - 32
  defp other_case(c), do: c

  # Caseless: the letter in its other case is asked for too. With `ucp`
  # [:upper:] and [:lower:] are properties of the character (Lu, Ll),
  # which caseless does not widen; without it they are ranges like any.
  defp member?(c, items, fl),
    do:
      in_items?(c, items, true) or
        (elem(fl, 0) and in_items?(other_case(c), items, not elem(fl, 3)))

  defp in_items?(_c, [], _cased), do: false

  defp in_items?(c, [{:not, ranges} | rest], cased),
    do: not in_items?(c, ranges, cased) or in_items?(c, rest, cased)

  defp in_items?(c, [{:cased, lo, hi} | rest], cased),
    do: (cased and c >= lo and c <= hi) or in_items?(c, rest, cased)

  defp in_items?(c, [{lo, hi} | rest], cased),
    do: (c >= lo and c <= hi) or in_items?(c, rest, cased)

  defp word_at?(s, i) do
    i >= 0 and i < byte_size(s) and word?(:binary.at(s, i))
  end

  defp word?(c),
    do: (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) or c == ?_

  defp same_part?(_s, _a, _b, 0, _fl), do: true

  defp same_part?(s, a, b, len, fl) do
    same?(:binary.at(s, a), :binary.at(s, b), fl) and same_part?(s, a + 1, b + 1, len - 1, fl)
  end

  if List.to_integer(:erlang.system_info(:otp_release)) < 28 do
    # PCRE 8 wraps a group containing a reference to itself in atomic
    # brackets. Once the group matches, it cannot be entered again on
    # backtracking (pcre_compile.c, compile_regex).
    defp capture_group(inner, i, rest, s, pos, caps, fl) do
      if refers?(inner, i, true) do
        case m([inner, {:close, i, pos}], s, pos, caps, fl) do
          nil -> nil
          {at, captured} -> m(rest, s, at, captured, fl)
        end
      else
        m([inner, {:close, i, pos} | rest], s, pos, caps, fl)
      end
    end
  else
    defp capture_group(inner, i, rest, s, pos, caps, fl),
      do: m([inner, {:close, i, pos} | rest], s, pos, caps, fl)
  end

  # --- parsing --------------------------------------------------------
  #
  # {tree, number of capturing groups, [{name, group}]}

  defp parse(source) do
    case p_alt(source, {0, []}) do
      {ast, "", {n, names}} -> {ast, n, names}
      _ -> Prelude.unsupported(:regex_syntax)
    end
  end

  # PCRE's search starts only where the first character it takes from a
  # lookahead stands, and then looks for the required character (a
  # character the match has to hold) after that first one:
  # (?:(?=a))a, ((?=a))a, (?=a)a?a, \b((?=a)|(?=a))a on "a" find nothing
  # unless :no_start_optimize is set. On OTP 28 and later (PCRE2) only
  # when the two differ in case, with caseless: (?=a)b*A on "A". Refused
  # by shape, wider than where it shows, never narrower.
  if List.to_integer(:erlang.system_info(:otp_release)) < 28 do
    defp supported(ast, fl) do
      if start_look?(ast) and (not literal_first?(ast) or (elem(fl, 1) and look_before_bol?(ast))) do
        Prelude.unsupported(:regex_lookahead)
      end

      look_captures(ast, false, false)
    end

    # With multiline, a ^ after a positive assertion also prevents
    # PCRE 8 from taking the first literal from the text: (?=b)^b.
    # Only a plain sequence passed literal_first? above.
    defp look_before_bol?({:seq, nodes}), do: before_bol?(nodes, false)
    defp before_bol?([:bol | _], true), do: true
    defp before_bol?([{:char, _} | _], _), do: false
    defp before_bol?([node | rest], seen), do: before_bol?(rest, seen or start_look?(node))
    defp before_bol?([], _), do: false

    # PCRE 8 does not undo what a lookaround captured when it backtracks
    # past it: (?:(?=(a?)).)+ on " " gives group 1 at 1, where the
    # iteration that set it failed. Refused: a group inside a lookaround
    # under a repetition that can run more than once.
    # (rep: under such a repetition; look: inside a lookaround under one)
    defp look_captures({:group, i, inner}, rep, look) do
      if look and i != nil, do: Prelude.unsupported(:regex_lookahead)
      look_captures(inner, rep, look)
    end

    defp look_captures({:look, inner, _}, rep, look), do: look_captures(inner, rep, look or rep)

    defp look_captures({:rep, inner, _min, max, _greedy}, rep, look),
      do: look_captures(inner, rep or max == :inf or max > 1, look)

    defp look_captures({:seq, nodes}, rep, look),
      do: :lists.foreach(fn node -> look_captures(node, rep, look) end, nodes)

    defp look_captures({:alt, nodes}, rep, look),
      do: :lists.foreach(fn node -> look_captures(node, rep, look) end, nodes)

    defp look_captures(_node, _rep, _look), do: :ok
  else
    defp supported(ast, fl) do
      if elem(fl, 0) and start_look?(ast) and not literal_first?(ast),
        do: Prelude.unsupported(:regex_lookahead)

      :ok
    end
  end

  # (assertions and then a character, outside any group: (?=a)a. PCRE
  # takes the first character from the character)
  defp literal_first?({:seq, nodes}), do: literal_after_assertions?(nodes)
  defp literal_first?(_ast), do: false

  defp literal_after_assertions?([{:char, _} | _]), do: true

  defp literal_after_assertions?([node | rest]),
    do: assertion?(node) and literal_after_assertions?(rest)

  defp literal_after_assertions?([]), do: false

  # Can a positive lookahead come before anything that takes text, in
  # any group, alternative or repetition? (After what matches nothing
  # but takes no text either: an anchor, \b, another lookaround, (),
  # PCRE looks further. A ? or * of what takes text ends its search.)
  defp start_look?({:look, _inner, positive}), do: positive
  defp start_look?({:group, _, inner}), do: start_look?(inner)
  defp start_look?({:rep, _, 0, 0, _}), do: false
  defp start_look?({:rep, inner, _min, _max, _greedy}), do: start_look?(inner)
  defp start_look?({:alt, nodes}), do: any_start_look?(nodes)
  defp start_look?({:seq, nodes}), do: start_look_seq?(nodes)
  defp start_look?(_node), do: false

  defp any_start_look?([]), do: false
  defp any_start_look?([node | rest]), do: start_look?(node) or any_start_look?(rest)

  defp start_look_seq?([]), do: false

  defp start_look_seq?([node | rest]),
    do: start_look?(node) or (zero_width?(node) and start_look_seq?(rest))

  defp p_alt(bin, st) do
    {seq, rest, st} = p_seq(bin, [], st)

    case rest do
      "|" <> more ->
        {other, rest, st} = p_alt(more, st)

        case other do
          {:alt, list} -> {{:alt, [seq | list]}, rest, st}
          _ -> {{:alt, [seq, other]}, rest, st}
        end

      _ ->
        {seq, rest, st}
    end
  end

  defp p_seq(<<>>, acc, st), do: {{:seq, :lists.reverse(acc)}, "", st}

  defp p_seq(<<c, _::binary>> = bin, acc, st) when c == ?| or c == ?),
    do: {{:seq, :lists.reverse(acc)}, bin, st}

  defp p_seq(bin, acc, st) do
    {atom, rest, st} = p_atom(bin, st)
    {node, rest} = p_quant(atom, rest)
    # (what a quantifier after an assertion means differs between the
    # versions of PCRE, and one of them refuses it)
    if node != atom and assertion?(atom), do: Prelude.unsupported(:regex_syntax)
    p_seq(rest, [node | acc], st)
  end

  defp p_atom("(?:" <> rest, st) do
    {inner, rest, st} = p_alt(rest, st)
    {{:group, nil, inner}, closed(rest), st}
  end

  defp p_atom("(?=" <> rest, st) do
    {inner, rest, st} = p_alt(rest, st)
    {{:look, inner, true}, closed(rest), st}
  end

  defp p_atom("(?!" <> rest, st) do
    {inner, rest, st} = p_alt(rest, st)
    {{:look, inner, false}, closed(rest), st}
  end

  defp p_atom("(?<=" <> _, _st), do: Prelude.unsupported(:regex_lookbehind)
  defp p_atom("(?<!" <> _, _st), do: Prelude.unsupported(:regex_lookbehind)
  defp p_atom("(?<" <> rest, st), do: p_named(rest, st)
  defp p_atom("(?P<" <> rest, st), do: p_named(rest, st)
  defp p_atom("(?" <> _, _st), do: Prelude.unsupported(:regex_group)

  defp p_atom("(" <> rest, {n, names}) do
    {inner, rest, st} = p_alt(rest, {n + 1, names})
    not_inside(inner, n + 1)
    {{:group, n + 1, inner}, closed(rest), st}
  end

  # ([:alpha:] outside a class is an error in PCRE; [.x.] and [=x=] too)
  defp p_atom(<<?[, c, _::binary>>, _st) when c == ?: or c == ?. or c == ?=,
    do: Prelude.unsupported(:regex_class)

  defp p_atom("[" <> rest, st) do
    {neg, rest} =
      case rest do
        "^" <> more -> {true, more}
        _ -> {false, rest}
      end

    {items, rest} =
      case rest do
        # (a range that begins with the ] is left to PCRE)
        "]-" <> _ -> Prelude.unsupported(:regex_class)
        "]" <> more -> p_items(more, [{?], ?]}])
        _ -> p_items(rest, [])
      end

    {{:set, neg, items}, rest, st}
  end

  defp p_atom("." <> rest, st), do: {:any, rest, st}
  defp p_atom("^" <> rest, st), do: {:bol, rest, st}
  defp p_atom("$" <> rest, st), do: {:eol, rest, st}

  defp p_atom(<<?\\, c, rest::binary>>, st) do
    cond do
      c == ?d -> {{:set, false, digits()}, rest, st}
      c == ?D -> {{:set, true, digits()}, rest, st}
      c == ?w -> {{:set, false, words()}, rest, st}
      c == ?W -> {{:set, true, words()}, rest, st}
      c == ?s -> {{:set, false, spaces()}, rest, st}
      c == ?S -> {{:set, true, spaces()}, rest, st}
      c == ?b -> {{:wordb, true}, rest, st}
      c == ?B -> {{:wordb, false}, rest, st}
      c == ?A -> {:bos, rest, st}
      c == ?z -> {:eos, rest, st}
      c == ?Z -> {:eosn, rest, st}
      c >= ?1 and c <= ?9 -> p_backref(c - ?0, rest, st)
      true -> p_char_escape(c, rest, st)
    end
  end

  defp p_atom(<<c, _::binary>>, _st) when c == ?* or c == ?+ or c == ??,
    do: Prelude.unsupported(:regex_syntax)

  # (a count with nothing before it to repeat)
  defp p_atom("{" <> rest, st) do
    if count_like?(rest),
      do: Prelude.unsupported(:regex_syntax),
      else: {{:char, ?{}, rest, st}
  end

  # (a backslash at the end is an error)
  defp p_atom(<<?\\>>, _st), do: Prelude.unsupported(:regex_syntax)

  defp p_atom(<<c, rest::binary>>, st), do: {{:char, c}, rest, st}

  defp assertion?(node) do
    node == :bol or node == :eol or node == :bos or node == :eos or node == :eosn or
      (is_tuple(node) and (elem(node, 0) == :wordb or elem(node, 0) == :look))
  end

  # A reference to the group it stands in. Where the group is entered
  # once, the group is not set yet and the reference fails, there as
  # here. Under a repetition (of the reference inside the group, or of
  # anything the group stands in: `(\\1a|)+`) it means what the group
  # held the time before, by rules that are left to PCRE.
  defp not_inside(inner, i),
    do: if(refers?(inner, i, false), do: Prelude.unsupported(:regex_backreference), else: :ok)

  # (rep: under a repetition inside the group)
  defp refers?({:backref, j}, i, rep), do: rep and j == i
  defp refers?({:seq, nodes}, i, rep), do: any_refers?(nodes, i, rep)
  defp refers?({:alt, nodes}, i, rep), do: any_refers?(nodes, i, rep)
  defp refers?({:group, _, inner}, i, rep), do: refers?(inner, i, rep)
  defp refers?({:look, inner, _}, i, rep), do: refers?(inner, i, rep)
  defp refers?({:rep, inner, _, _, _}, i, _rep), do: refers?(inner, i, true)
  defp refers?(_, _i, _rep), do: false

  defp any_refers?([], _i, _rep), do: false

  defp any_refers?([node | rest], i, rep),
    do: refers?(node, i, rep) or any_refers?(rest, i, rep)

  # Is there a group in what is repeated that holds a reference to itself?
  defp self_ref?({:group, i, inner}) when i != nil,
    do: refers?(inner, i, true) or self_ref?(inner)

  defp self_ref?({:group, nil, inner}), do: self_ref?(inner)
  defp self_ref?({:seq, nodes}), do: any_self_ref?(nodes)
  defp self_ref?({:alt, nodes}), do: any_self_ref?(nodes)
  defp self_ref?({:look, inner, _}), do: self_ref?(inner)
  defp self_ref?({:rep, inner, _, _, _}), do: self_ref?(inner)
  defp self_ref?(_), do: false

  defp any_self_ref?([]), do: false
  defp any_self_ref?([node | rest]), do: self_ref?(node) or any_self_ref?(rest)

  defp closed(")" <> rest), do: rest
  defp closed(_), do: Prelude.unsupported(:regex_syntax)

  defp p_named(rest, {n, names}) do
    {name, rest} = p_name(rest, "")
    # (a name that begins with a digit, is longer than 32 or is used
    # twice is an error)
    c = :binary.at(name, 0)

    if (c >= ?0 and c <= ?9) or byte_size(name) > 32 or named(name, names) != -1,
      do: Prelude.unsupported(:regex_syntax)

    {inner, rest, {n2, names2}} = p_alt(rest, {n + 1, names})

    if named(name, names2) != -1, do: Prelude.unsupported(:regex_syntax)
    not_inside(inner, n + 1)
    {{:group, n + 1, inner}, closed(rest), {n2, names2 ++ [{name, n + 1}]}}
  end

  defp p_name(">" <> rest, acc) when acc != "", do: {acc, rest}

  defp p_name(<<c, rest::binary>>, acc)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) or c == ?_,
       do: p_name(rest, <<acc::binary, c>>)

  defp p_name(_, _), do: Prelude.unsupported(:regex_syntax)

  # (\10 and up are a reference or an octal number, by rules of their own)
  defp p_backref(_i, <<c, _::binary>>, _st) when c >= ?0 and c <= ?9,
    do: Prelude.unsupported(:regex_backreference)

  defp p_backref(i, rest, {n, _} = st) do
    if i <= n, do: {{:backref, i}, rest, st}, else: Prelude.unsupported(:regex_backreference)
  end

  defp p_char_escape(c, rest, st) do
    case escaped_byte(c, rest) do
      {byte, rest} -> {{:char, byte}, rest, st}
    end
  end

  # a character written with a backslash, outside a class and inside one
  defp escaped_byte(c, rest) do
    cond do
      c == ?n ->
        {10, rest}

      c == ?r ->
        {13, rest}

      c == ?t ->
        {9, rest}

      c == ?f ->
        {12, rest}

      c == ?e ->
        {27, rest}

      c == ?a ->
        {7, rest}

      c == ?0 ->
        p_zero(rest)

      c == ?x ->
        p_hex(rest)

      (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) ->
        Prelude.unsupported(:regex_escape)

      c >= 128 ->
        Prelude.unsupported(:regex_escape)

      true ->
        {c, rest}
    end
  end

  defp p_zero(<<c, _::binary>>) when c >= ?0 and c <= ?7, do: Prelude.unsupported(:regex_escape)
  defp p_zero(rest), do: {0, rest}

  defp p_hex(<<a, b, rest::binary>>) do
    if hex?(a) and hex?(b),
      do: {hex(a) * 16 + hex(b), rest},
      else: Prelude.unsupported(:regex_escape)
  end

  defp p_hex(_), do: Prelude.unsupported(:regex_escape)

  defp hex?(c), do: (c >= ?0 and c <= ?9) or (c >= ?a and c <= ?f) or (c >= ?A and c <= ?F)
  defp hex(c) when c >= ?0 and c <= ?9, do: c - ?0
  defp hex(c) when c >= ?a and c <= ?f, do: c - ?a + 10
  defp hex(c), do: c - ?A + 10

  defp digits, do: [{?0, ?9}]
  defp words, do: [{?a, ?z}, {?A, ?Z}, {?0, ?9}, {?_, ?_}]
  defp spaces, do: [{9, 13}, {32, 32}]

  # the items of a class, up to its ]
  defp p_items("]" <> rest, acc), do: {acc, rest}
  defp p_items(<<>>, _acc), do: Prelude.unsupported(:regex_syntax)

  defp p_items("[:" <> rest, acc) do
    {name, rest} = p_posix(rest, "")
    p_items(no_range(rest), posix(name) ++ acc)
  end

  defp p_items(bin, acc) do
    {item, rest} = p_item(bin)

    case {item, rest} do
      # a-z; a - before the ] is a character
      {{:byte, lo}, <<?-, c, _::binary>>} when c != ?] ->
        <<?-, after_dash::binary>> = rest

        case p_item(after_dash) do
          {{:byte, hi}, rest} when hi >= lo -> p_items(rest, [{lo, hi} | acc])
          _ -> Prelude.unsupported(:regex_class)
        end

      {{:byte, c}, _} ->
        p_items(rest, [{c, c} | acc])

      {{:ranges, ranges}, _} ->
        p_items(no_range(rest), ranges ++ acc)
    end
  end

  # (\d-z, [:alpha:]-z: "invalid range in character class"; a - before
  # the ] is a character)
  defp no_range(<<?-, c, _::binary>>) when c != ?], do: Prelude.unsupported(:regex_class)
  defp no_range(rest), do: rest

  defp p_item(<<?\\, c, rest::binary>>) do
    cond do
      c == ?d -> {{:ranges, digits()}, rest}
      c == ?D -> {{:ranges, [{:not, digits()}]}, rest}
      c == ?w -> {{:ranges, words()}, rest}
      c == ?W -> {{:ranges, [{:not, words()}]}, rest}
      c == ?s -> {{:ranges, spaces()}, rest}
      c == ?S -> {{:ranges, [{:not, spaces()}]}, rest}
      c == ?b -> {{:byte, 8}, rest}
      true -> with({byte, rest} <- escaped_byte(c, rest), do: {{:byte, byte}, rest})
    end
  end

  # A named class is handled by p_items, never as a range endpoint.
  defp p_item("[:" <> _), do: Prelude.unsupported(:regex_class)

  defp p_item(<<?[, marker, tail::binary>>) when marker == ?. or marker == ?= do
    no_collation(tail, marker)
    {{:byte, ?[}, <<marker, tail::binary>>}
  end

  defp p_item(<<c, rest::binary>>), do: {{:byte, c}, rest}

  # PCRE refuses [.x.] and [=x=] inside a class. Without the closing
  # marker the opening bracket is just another character.
  defp no_collation(<<c, ?], _::binary>>, marker) when c == marker,
    do: Prelude.unsupported(:regex_class)

  defp no_collation(<<?\\, c, rest::binary>>, marker) when c == ?\\ or c == ?],
    do: no_collation(rest, marker)

  defp no_collation("]" <> _, _marker), do: :ok
  defp no_collation(<<_, rest::binary>>, marker), do: no_collation(rest, marker)
  defp no_collation(<<>>, _marker), do: :ok

  defp p_posix(":]" <> rest, acc), do: {acc, rest}

  defp p_posix(<<c, rest::binary>>, acc) when c >= ?a and c <= ?z,
    do: p_posix(rest, <<acc::binary, c>>)

  defp p_posix(_, _), do: Prelude.unsupported(:regex_class)

  defp posix("alpha"), do: [{?a, ?z}, {?A, ?Z}]
  defp posix("digit"), do: digits()
  defp posix("alnum"), do: [{?a, ?z}, {?A, ?Z}, {?0, ?9}]
  defp posix("upper"), do: [{:cased, ?A, ?Z}]
  defp posix("lower"), do: [{:cased, ?a, ?z}]
  defp posix("space"), do: spaces()
  defp posix("word"), do: words()
  defp posix("xdigit"), do: [{?0, ?9}, {?a, ?f}, {?A, ?F}]
  defp posix("punct"), do: [{33, 47}, {58, 64}, {91, 96}, {123, 126}]
  defp posix(_), do: Prelude.unsupported(:regex_class)

  # a quantifier after an atom, if there is one
  defp p_quant(atom, "*" <> rest), do: p_lazy(atom, 0, :inf, rest)
  defp p_quant(atom, "+" <> rest), do: p_lazy(atom, 1, :inf, rest)
  defp p_quant(atom, "?" <> rest), do: p_lazy(atom, 0, 1, rest)

  defp p_quant(atom, "{" <> rest = all) do
    # ({ is a character when what follows is not a count)
    case p_count(rest) do
      nil -> if count_like?(rest), do: Prelude.unsupported(:regex_syntax), else: {atom, all}
      {min, max, rest} -> p_lazy(atom, min, max, rest)
    end
  end

  defp p_quant(atom, rest), do: {atom, rest}

  # After a {: what is a count in one version of PCRE and text in
  # another ({,3}, { 2 }), or a count that is refused ({3,2}, {70000}).
  # PCRE2 allows spaces and tabs around each number. Probe the linked
  # matcher, since a system PCRE can differ from the one bundled with OTP.
  if match?({:match, _}, :re.run("aa", "a{\t2}")) do
    defp count_space(<<c, rest::binary>>) when c == 32 or c == ?\t, do: count_space(rest)
    defp count_space(rest), do: rest
    defp count_like?(<<?\t, _::binary>>), do: true
  else
    defp count_space(rest), do: rest
  end

  defp count_like?(<<c, _::binary>>), do: (c >= ?0 and c <= ?9) or c == ?, or c == 32
  defp count_like?(_), do: false

  defp p_lazy(_atom, _min, _max, "+" <> _), do: Prelude.unsupported(:regex_possessive)

  if List.to_integer(:erlang.system_info(:otp_release)) >= 28 do
    # PCRE2's first_significant_code skips OP_SKIPZERO by following
    # one link. When it leads to OP_ALT instead of the end of the group,
    # the second branch can supply an anchor or an asserted first byte.
    defp p_lazy({:group, _, {:alt, _}}, 0, 0, _), do: Prelude.unsupported(:regex_zero_alternative)
  end

  defp p_lazy(atom, min, max, rest) do
    if self_ref?(atom), do: Prelude.unsupported(:regex_backreference)

    case rest do
      "?" <> rest -> {{:rep, atom, min, max, false}, not_again(rest)}
      _ -> {{:rep, atom, min, max, true}, not_again(rest)}
    end
  end

  # (a quantifier of a quantifier is a syntax error in PCRE)
  defp not_again(<<c, _::binary>>) when c == ?* or c == ?+ or c == ?? or c == ?{,
    do: Prelude.unsupported(:regex_syntax)

  defp not_again(rest), do: rest

  defp p_count(bin) do
    case p_int(count_space(bin), nil) do
      {nil, _} ->
        nil

      {min, _} when min > 65535 ->
        nil

      {min, "}" <> rest} ->
        {min, min, rest}

      {min, "," <> rest} ->
        case p_int(count_space(rest), nil) do
          {nil, "}" <> rest} -> {min, :inf, rest}
          {max, "}" <> rest} when max >= min and max <= 65535 -> {min, max, rest}
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp p_int(<<c, rest::binary>>, acc) when c >= ?0 and c <= ?9 do
    p_int(rest, if(acc == nil, do: c - ?0, else: acc * 10 + c - ?0))
  end

  defp p_int(rest, acc), do: {acc, count_space(rest)}
end
