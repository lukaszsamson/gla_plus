defmodule GlaPlus.Compiler do
  @moduledoc """
  Core Erlang to TLA+ definitions.

  Code is compiled in continuation-passing style at compile time. Pure code
  becomes one TLA+ expression. Every effect ends the expression with an
  *outcome* (see `GlaTerm.tla`) that names the segment to continue in and
  carries that segment's live variables, so an action performs at most one
  enqueue.

  Three kinds of definitions are produced:

    * `S<n>(self, e, r)`  a segment: resumes with environment record `e` and
      the value `r` the effect produced;
    * `J<n>(self, ..., r)` a join point, so the code after a multi-clause
      `case` is emitted once;
    * `E<n>(self, ...)`   a callback entry.

  Anything the compiler cannot translate becomes `OUnsup(id, loc)`. Whether
  that is reached is decided by the model checker, not here.
  """

  alias GlaPlus.{LibraryCalls, Loader}

  @no_floats "a float (floats are not modelled; with floats: :fractions in the scenario they are exact fractions, which is not what a double is)"

  @bifs %{
    {:+, 2} => "BifAdd",
    {:-, 2} => "BifSub",
    {:*, 2} => "BifMul",
    {:div, 2} => "BifDiv",
    {:-, 1} => "BifNeg",
    {:"=:=", 2} => "BifEqExact",
    {:==, 2} => "BifEq",
    {:"=/=", 2} => "BifNeExact",
    {:/, 2} => "BifFDiv",
    {:trunc, 1} => "BifTrunc",
    {:round, 1} => "BifRound",
    {:floor, 1} => "BifFloor",
    {:ceil, 1} => "BifCeil",
    {:float, 1} => "BifFloat",
    {:is_float, 1} => "BifIsFloat",
    {:"/=", 2} => "BifNe",
    {:<, 2} => "BifLt",
    {:>, 2} => "BifGt",
    {:"=<", 2} => "BifLe",
    {:>=, 2} => "BifGe",
    {:not, 1} => "BifNot",
    {:and, 2} => "BifAnd",
    {:or, 2} => "BifOr",
    {:is_integer, 1} => "BifIsInteger",
    {:is_atom, 1} => "BifIsAtom",
    {:is_boolean, 1} => "BifIsBoolean",
    {:is_tuple, 1} => "BifIsTuple",
    {:is_list, 1} => "BifIsList",
    {:is_map, 1} => "BifIsMap",
    {:is_pid, 1} => "BifIsPid",
    {:is_binary, 1} => "BifIsBinary",
    {:is_bitstring, 1} => "BifIsBinary",
    {:is_number, 1} => "BifIsNumber",
    {:is_reference, 1} => "BifIsReference",
    {:element, 2} => "BifElement",
    {:tuple_size, 1} => "BifTupleSize",
    {:hd, 1} => "BifHd",
    {:tl, 1} => "BifTl",
    {:length, 1} => "BifLength",
    {:map_get, 2} => "BifMapGet",
    {:is_map_key, 2} => "BifIsMapKey",
    {:map_size, 1} => "BifMapSize",
    {:++, 2} => "BifAppend",
    {:--, 2} => "BifSubtract",
    {:max, 2} => "BifMax",
    {:min, 2} => "BifMin",
    {:is_function, 1} => "BifIsFunction",
    {:is_function, 2} => "BifIsFunction2",
    {:fun_info, 2} => "BifFunInfo",
    {:setelement, 3} => "BifSetElement",
    {:rem, 2} => "BifRem",
    {:abs, 1} => "BifAbs",
    {:list_to_tuple, 1} => "BifListToTuple",
    {:delete_element, 2} => "BifDeleteElement",
    {:insert_element, 3} => "BifInsertElement",
    {:append_element, 2} => "BifAppendElement",
    {:make_tuple, 2} => "BifMakeTuple",
    {:xor, 2} => "BifXor",
    {:integer_to_binary, 2} => "IntToBinBase",
    {:integer_to_list, 2} => "IntToListBase",
    {:band, 2} => "BifBand",
    {:bnot, 1} => "BifBnot",
    {:is_port, 1} => "BifIsPort",
    {:integer_to_list, 1} => "BifIntToList",
    {:list_to_integer, 1} => "BifListToInt",
    {:bor, 2} => "BifBor",
    {:bxor, 2} => "BifBxor",
    {:bsl, 2} => "BifBsl",
    {:bsr, 2} => "BifBsr",
    {:tuple_to_list, 1} => "BifTupleToList",
    {:is_record, 3} =>
      if(List.to_integer(:erlang.system_info(:otp_release)) >= 29,
        do: "BifIsRecord29",
        else: "BifIsRecord"
      ),
    {:orelse, 2} => "BifOrElse",
    {:andalso, 2} => "BifAndAlso",
    {:iolist_to_binary, 1} => "IoToBin",
    {:list_to_binary, 1} => "ListToBin",
    {:list_to_bitstring, 1} => "ListToBin",
    {:iolist_size, 1} => "IoSize",
    {:byte_size, 1} => "BifByteSize",
    {:bit_size, 1} => "BifBitSize",
    {:binary_part, 3} => "BifBinaryPart",
    {:split_binary, 2} => "BifSplitBinary",
    {:binary_to_list, 1} => "BifBinaryToList",
    {:binary_to_integer, 1} => "BifBinaryToInteger"
  }

  # Library calls implemented by an operator in GlaLib.inc:
  # {operator, needs self (it calls closures), how many leading arguments it takes}
  @intrinsics %{
    {Enum, :reduce, 3} => {"EnumReduce", true, 3},
    {Enum, :reduce_while, 3} => {"EnumReduceWhile", true, 3},
    {Enum, :map, 2} => {"EnumMap", true, 2},
    {Enum, :filter, 2} => {"EnumFilter", true, 2},
    {Enum, :reject, 2} => {"EnumReject", true, 2},
    {Enum, :find, 2} => {"EnumFind", true, 2},
    {Enum, :all?, 2} => {"EnumAll", true, 2},
    {Enum, :any?, 2} => {"EnumAny", true, 2},
    {Enum, :each, 2} => {"EnumEach", true, 2},
    {Enum, :count, 1} => {"EnumCount", false, 1},
    {Enum, :to_list, 1} => {"EnumToList", false, 1},
    {Enum, :reverse, 1} => {"EnumReverse", false, 1},
    {Enum, :sort, 1} => {"EnumSort", false, 1},
    {Enum, :member?, 2} => {"EnumMember", false, 2},
    {Enum, :empty?, 1} => {"EnumEmpty", false, 1},
    {Enum, :with_index, 1} => {"EnumWithIndex", false, 1},
    {:lists, :duplicate, 2} => {"ListsDuplicate", false, 2},
    {:lists, :reverse, 1} => {"ListsReverse", false, 1},
    {:lists, :reverse, 2} => {"ListsReverse2", false, 2},
    {:lists, :member, 2} => {"ListsMember", false, 2},
    {:lists, :keyfind, 3} => {"ListsKeyfind", false, 3},
    {:lists, :keymember, 3} => {"ListsKeymember", false, 3},
    {:lists, :keydelete, 3} => {"ListsKeydelete", false, 3},
    {:lists, :sort, 1} => {"ListsSort", false, 1},
    {:lists, :foldl, 3} => {"ListsFoldl", true, 3},
    {:lists, :map, 2} => {"ListsMap", true, 2},
    {:lists, :filter, 2} => {"ListsFilter", true, 2},
    {:maps, :keys, 1} => {"MapsKeys", false, 1},
    {:maps, :values, 1} => {"MapsValues", false, 1},
    {:maps, :to_list, 1} => {"MapsToList", false, 1},
    {:maps, :iterator, 1} => {"MapsIterator", false, 1},
    {:maps, :iterator, 2} => {"MapsIteratorOrder", false, 2},
    {:maps, :next, 1} => {"MapsNext", false, 1},
    {:maps, :remove, 2} => {"MapsRemove", false, 2},
    {:maps, :find, 2} => {"MapsFind", false, 2},
    {:maps, :take, 2} => {"MapsTake", false, 2},
    {:maps, :get, 3} => {"MapsGet3", false, 3},
    {:maps, :merge, 2} => {"MapsMerge", false, 2},
    {:maps, :with, 2} => {"MapsWith", false, 2},
    {:maps, :without, 2} => {"MapsWithout", false, 2},
    {:maps, :new, 0} => {"MapsNew", false, 0},
    {:maps, :from_list, 1} => {"MapsFromList", false, 1},
    {:maps, :from_keys, 2} => {"MapsFromKeys", false, 2},
    {:maps, :fold, 3} => {"MapsFold", true, 3},
    {:maps, :merge_with, 3} => {"MapsMergeWith", true, 3},
    {:sets, :new, 0} => {"SetsNew", false, 0},
    {:sets, :from_list, 1} => {"SetsFromList", false, 1},
    {:sets, :is_element, 2} => {"SetsIsElement", false, 2},
    {:sets, :add_element, 2} => {"SetsAddElement", false, 2},
    {:sets, :del_element, 2} => {"SetsDelElement", false, 2},
    {:sets, :size, 1} => {"SetsSize", false, 1},
    {:sets, :to_list, 1} => {"SetsToList", false, 1},
    {:sets, :union, 2} => {"SetsUnion", false, 2},
    {:sets, :subtract, 2} => {"SetsSubtract", false, 2},
    {:sets, :intersection, 2} => {"SetsIntersection", false, 2},
    {:sets, :is_subset, 2} => {"SetsIsSubset", false, 2},
    {String, :length, 1} => {"StrLength", false, 1},
    {String, :downcase, 1} => {"StrDowncase", false, 1},
    {String, :downcase, 2} => {"StrDowncase2", false, 2},
    {String, :upcase, 2} => {"StrUpcase2", false, 2},
    {String, :upcase, 1} => {"StrUpcase", false, 1},
    {String, :split, 1} => {"StrSplit1", false, 1},
    {String, :split, 2} => {"StrSplit", false, 2},
    {String, :split, 3} => {"StrSplit3", false, 3},
    {String, :at, 2} => {"StrAt", false, 2},
    {String, :first, 1} => {"StrFirst", false, 1},
    {String, :last, 1} => {"StrLast", false, 1},
    {String, :slice, 3} => {"StrSlice3", false, 3},
    {String, :reverse, 1} => {"StrReverse", false, 1},
    {String, :split_at, 2} => {"StrSplitAt", false, 2},
    {String, :capitalize, 1} => {"StrCapitalize", false, 1},
    {String, :pad_leading, 2} => {"StrPadLeading2", false, 2},
    {String, :pad_leading, 3} => {"StrPadLeading", false, 3},
    {String, :pad_trailing, 2} => {"StrPadTrailing2", false, 2},
    {String, :pad_trailing, 3} => {"StrPadTrailing", false, 3},
    {String, :replace_prefix, 3} => {"StrReplacePrefix", false, 3},
    {String, :replace_leading, 3} => {"StrReplaceLeading", false, 3},
    {String, :replace_trailing, 3} => {"StrReplaceTrailing", false, 3},
    {String, :valid?, 1} => {"StrValid", false, 1},
    {:binary, :matches, 2} => {"BinMatches", false, 2},
    {Process, :set_label, 1} => {"SetLabel", false, 1},
    {:proc_lib, :set_label, 1} => {"SetLabel", false, 1},
    {String, :replace_suffix, 3} => {"StrReplaceSuffix", false, 3},
    {:binary, :split, 2} => {"BinSplit", false, 2},
    {:binary, :split, 3} => {"BinSplit3", false, 3},
    {String, :replace, 3} => {"StrReplace", false, 3},
    {String, :trim, 1} => {"StrTrim", false, 1},
    {String, :trim_leading, 1} => {"StrTrimL", false, 1},
    {String, :trim_trailing, 1} => {"StrTrimR", false, 1},
    {String, :trim, 2} => {"StrTrim2", false, 2},
    {String, :trim_leading, 2} => {"StrTrimL2", false, 2},
    {String, :trim_trailing, 2} => {"StrTrimR2", false, 2},
    {String, :starts_with?, 2} => {"StrStartsWith", false, 2},
    {String, :ends_with?, 2} => {"StrEndsWith", false, 2},
    {String, :contains?, 2} => {"StrContains", false, 2},
    {String, :to_charlist, 1} => {"StrToCharlist", false, 1},
    {List.Chars, :to_charlist, 1} => {"ToCharlist", false, 1},
    {:binary, :match, 2} => {"BinMatch", false, 2},
    {:binary, :at, 2} => {"BinAt", false, 2},
    {:binary, :last, 1} => {"BinLast", false, 1},
    {:binary, :first, 1} => {"BinFirst", false, 1},
    {String, :to_integer, 1} => {"BifBinaryToInteger", false, 1},
    {String, :to_atom, 1} => {"BinToAtom", false, 1},
    {String, :to_existing_atom, 1} => {"BinToExistingAtom", false, 1},
    {Integer, :parse, 1} => {"IntegerParse", false, 1},
    {Integer, :to_string, 1} => {"IntToBin", false, 1},
    {:elixir_erl_pass, :no_parens_remote, 2} => {"NoParensRemote", false, 2}
  }

  # ETS on tables private to the calling process; see GlaLib.inc.
  @ets %{
    {:new, 2} => "EtsNew",
    {:insert, 2} => "EtsInsert",
    {:insert_new, 2} => "EtsInsertNew",
    {:lookup, 2} => "EtsLookup",
    {:member, 2} => "EtsMember",
    {:delete, 2} => "EtsDelete2",
    {:take, 2} => "EtsTake",
    {:delete, 1} => "EtsDelete1",
    {:delete_object, 2} => "EtsDeleteObject",
    {:tab2list, 1} => "EtsTab2List",
    {:first, 1} => "EtsFirst",
    {:last, 1} => "EtsLast",
    {:match_object, 2} => "EtsMatchObject",
    {:select, 2} => "EtsSelect2",
    {:select, 3} => "EtsSelect3",
    {:select, 1} => "EtsSelect1",
    {:select_delete, 2} => "EtsSelectDelete",
    {:lookup_element, 3} => "EtsLookupElement",
    {:update_element, 3} => "EtsUpdateElement",
    {:update_counter, 3} => "EtsUpdateCounter3",
    {:update_counter, 4} => "EtsUpdateCounter4",
    {:delete_all_objects, 1} => "EtsDeleteAllObjects",
    {:safe_fixtable, 2} => "EtsSafeFixtable",
    {:next, 2} => "EtsNext",
    {:prev, 2} => "EtsPrev",
    {:give_away, 3} => "EtsGiveAway",
    {:setopts, 2} => "EtsSetopts",
    {:info, 2} => "EtsInfo2",
    {:info, 1} => "EtsInfo1",
    {:whereis, 1} => "EtsWhereis"
  }

  # Library modules without effects: translated from their own Core Erlang
  # like application code, wherever no operator above covers the function.
  # What such a module reaches and the compiler cannot translate (a
  # protocol call for a value that is not a list, a hash) is reported as
  # unsupported when a run gets there.
  @library [
    Map,
    MapSet,
    Keyword,
    List,
    Tuple,
    Access,
    Enum,
    Stream.Reducers,
    Stream,
    Enumerable.List,
    Enumerable.Map,
    Enumerable.Range,
    Enumerable.MapSet,
    Enumerable.Function,
    Enumerable.Stream,
    Range,
    URI,
    String.Chars.URI,
    # (RFC 3986, for URI.new/1)
    :uri_string,
    Regex,
    GlaPlus.Models.Regex,
    :queue,
    :lists,
    :orddict,
    :ordsets,
    # (its hash, erlang:phash/2, is the scenario's to stub)
    :dict,
    # (what the compiler does not turn into BIFs: struct!/2, put_in/3, ...)
    Kernel,
    Node,
    Base,
    Integer,
    Atom,
    :sets,
    :proplists,
    # (what is not a BIF or an intrinsic: update_with/3,4 and the like)
    :maps,
    # the Elixir side of supervisors: child specs, then :supervisor
    Supervisor,
    Supervisor.Default
  ]

  # OTP modules with process code (receive loops, sends) that a scenario
  # may reach: translated from their own source like the scenario's modules.
  # sys is the system-message protocol (suspend, resume, get_state,
  # terminate), gen what it replies with.
  @otp_process [
    :sys,
    :gen,
    :supervisor,
    # (Supervisor.start_link/2,3: whether a function has effects is asked
    # of the modules listed here. Without it, compiled by Elixir 1.20,
    # the start of a supervisor under a supervisor was taken for a
    # function without effects.)
    Supervisor,
    DynamicSupervisor,
    Task,
    Task.Supervised,
    Task.Supervisor,
    Agent,
    Agent.Server,
    GlaPlus.Prelude,
    GlaPlus.Models.TaskStream,
    # (models: see @models)
    Registry,
    Registry.Supervisor,
    Registry.Partition,
    :pg,
    :global
  ]

  # Library modules whose code in the model is another module's: one
  # written for the model, in Elixir, over operations of the kernel.
  @models %{
    Registry => GlaPlus.Models.Registry,
    :pg => GlaPlus.Models.Pg,
    :global => GlaPlus.Models.Global
  }

  # One translation may compile the same code twice (closures with
  # effects), then read its atoms again to order terms. Keep only the
  # inputs across passes. Another translation must see any changed BEAM.
  @doc false
  def with_inputs(fun) do
    previous = Process.put(:gla_inputs, %{})

    try do
      fun.()
    after
      if previous, do: Process.put(:gla_inputs, previous), else: Process.delete(:gla_inputs)
    end
  end

  defp input(key, read) do
    case Process.get(:gla_inputs) do
      nil ->
        read.()

      %{^key => value} ->
        value

      _ ->
        value = read.()
        # Reading the atoms also reads the Core Erlang.
        Process.put(:gla_inputs, Map.put(Process.get(:gla_inputs), key, value))
        value
    end
  end

  @doc """
  A module that the model has code of its own for (Registry, :pg, :global),
  that one of `modules` mentions, and that the scenario brings in another
  version (`ebin:`, `files:`): the model would not run that version.
  """
  def other_version(modules, beam_dirs, registry) do
    replaced = for mod <- Map.keys(@models), Loader.replaced?(mod, beam_dirs), do: mod
    replaced = if registry == :source, do: replaced -- [Registry], else: replaced

    if replaced != [] do
      atoms = modules |> Enum.flat_map(&module_atoms(&1, beam_dirs)) |> MapSet.new()
      Enum.find(replaced, &(&1 in atoms))
    end
  end

  defp source_module(Registry) do
    if Process.get(:gla_registry) == :source, do: Registry, else: Map.fetch!(@models, Registry)
  end

  defp source_module(mod), do: Map.get(@models, mod, mod)

  defp core_of(mod, dirs \\ []) do
    source = source_module(mod)
    input({:core, source, dirs}, fn -> Loader.core(source, dirs) end)
  end

  # Library modules that a behaviour reaches through a module held in a
  # value (a callback module, the M of an {M, F, A}), like the scenario's
  # own modules: by the library module the scenario's code has to mention
  # for them to be reached. (A computed call can then mean their functions
  # too, so they are not there for a scenario that has no use for them.)
  @otp_callbacks %{
    Supervisor => [],
    DynamicSupervisor => [DynamicSupervisor],
    Task => [Task.Supervised],
    Task.Supervisor => [Task.Supervisor, Task.Supervised, DynamicSupervisor],
    Registry => [Registry, Registry.Supervisor, Registry.Partition],
    :pg => [:pg]
  }

  # The modules a call of a value can mean, written in `caller`. In the
  # scenario's own code: the scenario's modules. In library code (a
  # supervisor starting its child, a task running its function): those and
  # the library's callback modules. So a pool that calls its worker module
  # does not get every function of DynamicSupervisor as a candidate.
  defp value_mods(caller) do
    own = Process.get(:gla_user_mods, MapSet.new())

    if MapSet.member?(own, caller),
      do: own,
      else: MapSet.union(own, Process.get(:gla_lib_mods, MapSet.new()))
  end

  @enumerable_impls [
    Enumerable.List,
    Enumerable.Map,
    Enumerable.Range,
    Enumerable.MapSet,
    Enumerable.Function,
    Enumerable.Stream
  ]

  defp otp_callbacks(modules, beam_dirs) do
    atoms = modules |> Enum.flat_map(&module_atoms(&1, beam_dirs)) |> MapSet.new()

    # Supervisor.start_link/2 hands Supervisor.Default to :supervisor.
    Enum.uniq(
      [Supervisor.Default, GlaPlus.Models.TaskStream | @enumerable_impls] ++
        for({m, cbs} <- @otp_callbacks, m in atoms, cb <- cbs, do: cb)
    )
  end

  # Calls answered by a function of GlaPlus.Prelude (same arguments, the
  # defaults filled in).
  @prelude %{
    {Module, :concat, 2} => {:module_concat, []},
    {:erlang, :phash2, 2} => {:phash2, []},
    {GenServer, :abcast, 2} => {:abcast, []},
    {GenServer, :abcast, 3} => {:abcast, []},
    {:gen_server, :abcast, 2} => {:erl_abcast, []},
    {:gen_server, :abcast, 3} => {:erl_abcast, []},
    {Node, :spawn, 2} => {:node_spawn, []},
    {:erlang, :spawn, 2} => {:node_spawn, []},
    {:rpc, :yield, 1} => {:rpc_yield, []},
    {:rpc, :nb_yield, 1} => {:rpc_nb_yield, [0]},
    {:rpc, :nb_yield, 2} => {:rpc_nb_yield, []},
    {:erpc, :reqids_new, 0} => {:reqids_new, []},
    {:erpc, :reqids_size, 1} => {:reqids_size, []},
    {:erpc, :reqids_add, 3} => {:reqids_add, []},
    {:erpc, :reqids_to_list, 1} => {:reqids_to_list, []},
    {:erpc, :wait_response, 3} => {:collection_wait, [true]},
    {:erpc, :receive_response, 3} => {:collection_wait, [false]},
    {:erpc, :check_response, 3} => {:collection_check, []},
    {:erpc, :call, 2} => {:erpc_call, [:infinity]},
    {:erpc, :call, 3} => {:erpc_call, []},
    {:erpc, :cast, 2} => {:erpc_cast, []},
    {:erpc, :multicall, 2} => {:erpc_multi, [:infinity]},
    {:erpc, :multicall, 3} => {:erpc_multi, []},
    {:erpc, :send_request, 2} => {:erpc_send, []},
    {:erpc, :receive_response, 1} => {:erpc_receive, [:infinity]},
    {:erpc, :receive_response, 2} => {:erpc_receive, []},
    {:erpc, :wait_response, 1} => {:erpc_wait, [0]},
    {:erpc, :wait_response, 2} => {:erpc_wait, []},
    {:erpc, :check_response, 2} => {:erpc_check, []},
    {GenServer, :multi_call, 2} => {:multi_call, []},
    {GenServer, :multi_call, 3} => {:multi_call, [:infinity]},
    {GenServer, :multi_call, 4} => {:multi_call, []},
    {:gen_server, :multi_call, 2} => {:multi_call, []},
    {:gen_server, :multi_call, 3} => {:multi_call, [:infinity]},
    {:gen_server, :multi_call, 4} => {:multi_call, []},
    {GenServer, :stop, 1} => {:stop, [:normal, :infinity]},
    {GenServer, :stop, 2} => {:stop, [:infinity]},
    {GenServer, :stop, 3} => {:stop, []},
    {:gen_server, :stop, 1} => {:gen_stop, [:normal, :infinity]},
    {:gen_server, :stop, 3} => {:gen_stop, []},
    {:gen_statem, :stop, 1} => {:gen_stop, [:normal, :infinity]},
    {:gen_statem, :stop, 3} => {:gen_stop, []},
    {:sys, :terminate, 2} => {:sys_terminate, []},
    {:sys, :terminate, 3} => {:sys_terminate, []},
    {Process, :register, 2} => {:register, []},
    # Regular expressions: Regex from its own source, and what it asks
    # :re for from GlaPlus.Models.Regex
    # (Elixir 1.19 has only safe_run/3; from 1.20 on it calls do_run/3)
    {Regex, :safe_run, 3} => {:regex_do_run, []},
    {Regex, :do_run, 3} => {:regex_do_run, []},
    {Regex, :names, 1} => {:regex_names, []},
    {:re, :compile, 2} => {:re_compile, []},
    {Kernel, :=~, 2} => {:match_op, []},
    {String, :match?, 2} => {:string_match, []},
    # (a pattern can be a regular expression)
    {String, :replace, 3} => {:string_replace, []},
    {String, :replace, 4} => {:string_replace, []},
    {String, :split, 2} => {:string_split, []},
    {String, :split, 3} => {:string_split, []},
    # (Elixir's are two regular expressions and a table in ETS)
    {URI, :parse, 1} => {:uri_parse, []},
    {:erlang, :iolist_to_iovec, 1} => {:iolist_to_iovec, []},
    # (what Agent.Server puts into the process dictionary as
    # :"$initial_call", from fun_info/2 of the function it is given)
    {Agent.Server, :get_initial_call, 1} => {:agent_initial_call, []},
    # a call in two halves (gen.erl's send_request and its receives)
    {:gen_server, :send_request, 2} => {:gs_send_request, []},
    {:gen_server, :wait_response, 2} => {:gs_wait_response, []},
    {:gen_server, :receive_response, 2} => {:gs_receive_response, []},
    {:gen_server, :check_response, 2} => {:gs_check_response, []},
    {URI, :default_port, 1} => {:uri_default_port, []},
    {Process, :sleep, 1} => {:sleep, []},
    {:erlang, :spawn_opt, 2} => {:spawn_opt, []},
    {Task, :async_stream, 2} => {:task_async_stream, [[]]},
    {Task, :async_stream, 3} => {:task_async_stream, []},
    {Task, :async_stream, 4} => {:task_async_stream_mfa, [[]]},
    {Task, :async_stream, 5} => {:task_async_stream_mfa, []},
    {Task.Supervisor, :async_stream, 3} => {:task_sup_stream, [[], :link]},
    {Task.Supervisor, :async_stream, 4} => {:task_sup_stream, [:link]},
    {Task.Supervisor, :async_stream, 5} => {:task_sup_stream_mfa, [[], :link]},
    {Task.Supervisor, :async_stream, 6} => {:task_sup_stream_mfa, [:link]},
    {Task.Supervisor, :async_stream_nolink, 3} => {:task_sup_stream, [[], :nolink]},
    {Task.Supervisor, :async_stream_nolink, 4} => {:task_sup_stream, [:nolink]},
    {Task.Supervisor, :async_stream_nolink, 5} => {:task_sup_stream_mfa, [[], :nolink]},
    {Task.Supervisor, :async_stream_nolink, 6} => {:task_sup_stream_mfa, [:nolink]},
    {Process, :spawn, 2} => {:spawn_opt, []},
    {:sets, :new, 1} => {:set_new, []},
    {:sets, :from_list, 2} => {:set_from_list, []},
    {:binary, :replace, 3} => {:binary_replace, []},
    {:timer, :sleep, 1} => {:timer_sleep, []},
    {:ets, :match, 2} => {:ets_match, []},
    {:ets, :match_delete, 2} => {:ets_match_delete, []},
    {:ets, :select_count, 2} => {:ets_select_count, []},
    {:ets, :foldl, 3} => {:ets_foldl, []},
    {:ets, :foldr, 3} => {:ets_foldr, []}
  }

  # Logging has no effect on the model: the call is skipped, and its
  # arguments (reports with funs in them) are not looked at.
  @log_levels [:emergency, :alert, :critical, :error, :warning, :notice, :info, :debug, :log]

  # Conversions between strings, atoms and integers (the encoding argument
  # of the two-argument forms is ignored: text is text here).
  @text_bifs %{
    {:integer_to_binary, 1} => "IntToBin",
    {:atom_to_binary, 1} => "AtomToBin",
    {:atom_to_list, 1} => "AtomToList",
    {:list_to_atom, 1} => "ListToAtom",
    {:list_to_existing_atom, 1} => "ListToExistingAtom",
    {:atom_to_binary, 2} => "AtomToBin",
    {:binary_to_atom, 1} => "BinToAtom",
    {:binary_to_atom, 2} => "BinToAtom",
    {:binary_to_existing_atom, 1} => "BinToExistingAtom",
    {:binary_to_existing_atom, 2} => "BinToExistingAtom"
  }

  # The process dictionary: operator, and what stands for "no value".
  @pdict %{
    {Process, :put, 2} => {"PdPut", "nil"},
    {Process, :get, 1} => {"PdGet", "nil"},
    {Process, :get, 2} => {"PdGet", :arg},
    {Process, :delete, 1} => {"PdErase", "nil"},
    {:erlang, :put, 2} => {"PdPut", "undefined"},
    {:erlang, :get, 1} => {"PdGet", "undefined"},
    {:erlang, :erase, 1} => {"PdErase", "undefined"}
  }

  @maps_bifs %{
    {:get, 2} => "BifMapGet",
    {:put, 3} => "BifMapPut",
    {:update, 3} => "BifMapUpdate",
    {:is_key, 2} => "BifIsMapKey",
    {:size, 1} => "BifMapSize"
  }

  defstruct defs: [],
            branches: nil,
            segments: [],
            segment_labels: %{},
            diagnostics: [],
            assumptions: [],
            # closures: %{id, arity, ncap, op}
            funs: [],
            # receives: {continuation segment, predicate operator}
            receives: [],
            # forward declarations as {name, number of parameters}
            ops: [],
            atoms: [],
            integers: [],
            binaries: [],
            # continuations of effects inside a try: they take an exception
            catch_segs: [],
            # continuations of receives that take no message (a sleep)
            sleep_segs: [],
            # where timers are started ("file:line"), for budgets by place
            timer_sites: [],
            # the program has a closure with effects (compiled as process code)
            effect_closures: false,
            # the program starts processes (spawn)
            spawns: false,
            # where a server can be started with a name {:via, module, name}
            # of the scenario: the operators of via_register/3 and
            # via_unregister/2 of GlaPlus.Prelude
            via: nil

  # More library functions, outside of :erlang, that the compiler answers
  # itself and that are in none of the tables above.
  @answered [
    {String.Chars, :to_string, 1},
    {System, :convert_time_unit, 3},
    {Kernel, :inspect, 1},
    {Kernel, :inspect, 2},
    {Kernel.Utils, :raise, 1},
    {Exception, :normalize, 3},
    {Exception, :format_exit, 1},
    {Process, :info, 2},
    {Process, :whereis, 1},
    {Process, :get, 0},
    {Process, :get_keys, 0},
    {Process, :get_keys, 1},
    {Process, :send, 3},
    {Code, :ensure_loaded, 1},
    {:maps, :map, 2},
    {:maps, :filter, 2},
    {:maps, :foreach, 2}
  ]

  # Modules whose processes, messages and tables are the kernel's or the
  # model's own code. What the compiler has for a function of these cannot be
  # exchanged for the function's source.
  @own_parts [
    GenServer,
    :gen_server,
    :gen_statem,
    :gen,
    :sys,
    :proc_lib,
    :erpc,
    :rpc,
    :net_kernel,
    Node,
    :timer,
    Task,
    Task.Supervisor,
    :ets,
    :counters,
    :atomics,
    :persistent_term,
    :erlang
  ]

  @doc """
  Whether a call node whose target is decided when it runs is translated:
  `apply/2,3` with the arguments written out, `function_exported?/3` with
  the name and arity written out.
  """
  def dynamic_call?(node) do
    m = :cerl.call_module(node)
    f = :cerl.call_name(node)
    args = :cerl.call_args(node)

    if :cerl.is_literal(m) and :cerl.is_literal(f) do
      case {:cerl.concrete(m), :cerl.concrete(f), args} do
        {:erlang, :apply, [_, _]} -> true
        {:erlang, :apply, [_, _, _]} -> true
        {:erlang, :function_exported, [_, _, _]} -> true
        _ -> false
      end
    else
      false
    end
  end

  @doc "Whether a remote call is translated by the compiler itself."
  def supported_call?(mod, fun, arity) do
    sys_call?({mod, fun, arity}) or supported_other?(mod, fun, arity)
  end

  # a GenServer started during the run
  @starts [
    {GenServer, :start_link, 2},
    {GenServer, :start_link, 3},
    {GenServer, :start, 2},
    {GenServer, :start, 3},
    {:gen_server, :start_link, 3},
    {:gen_server, :start, 3},
    {:gen_server, :start_link, 4},
    {:gen_server, :start, 4},
    {:gen_statem, :start_link, 3},
    {:gen_statem, :start, 3},
    {:gen_statem, :start_link, 4},
    {:gen_statem, :start, 4}
  ]

  # spawn(M, F, Args) is spawn(fun() -> apply(M, F, Args) end)
  @spawn3 for m <- [:erlang, :proc_lib],
              f <- [:spawn, :spawn_link, :spawn_monitor],
              {m, f} != {:proc_lib, :spawn_monitor},
              do: {m, f, 3}

  # The application environment is what the scenario says (app_env:), the
  # same on every node; nothing in the model changes it.
  @app_env [
    {Application, :get_env, 2},
    {Application, :get_env, 3},
    {Application, :fetch_env, 2},
    {Application, :fetch_env!, 2},
    {:application, :get_env, 2},
    {:application, :get_env, 3}
  ]

  @erpc_mfa [
    {:erpc, :call, 4},
    {:erpc, :call, 5},
    {:erpc, :cast, 4},
    {:erpc, :multicall, 4},
    {:erpc, :multicall, 5},
    {:erpc, :send_request, 4},
    {:erpc, :send_request, 6},
    {:rpc, :async_call, 4},
    {:rpc, :call, 4},
    {:rpc, :call, 5},
    {:rpc, :cast, 4},
    {:rpc, :multicall, 3},
    {:rpc, :multicall, 4},
    {:rpc, :multicall, 5},
    {Node, :spawn, 4},
    {:erlang, :spawn, 4}
  ]

  # The modules whose code is in the model: the scenario's, the libraries
  # that are translated, and those with calls that the compiler knows.
  defp modelled_mods do
    known =
      for calls <- [@intrinsics, @prelude, @pdict],
          {mod, _, _} <- Map.keys(calls),
          do: mod

    starts = for {mod, _, _} <- @starts, do: mod

    Process.get(:gla_mods)
    |> MapSet.union(MapSet.new([:erlang, :ets] ++ @library ++ known ++ starts))
    |> Enum.sort()
  end

  # The functions OTP calls of the module of a name {:via, module, name}.
  @via_callbacks [whereis_name: 1, register_name: 2, unregister_name: 1, send: 2]

  # The modules of the scenario that can be such a module (Registry and
  # :global are models of their own).
  defp via_mods do
    case Process.get(:gla_via_mods) do
      nil ->
        mods =
          for m <- Enum.sort(Process.get(:gla_user_mods, MapSet.new())),
              m not in [Registry, :global],
              set = exports(m),
              set != nil,
              {:whereis_name, 1} in set or {:register_name, 2} in set,
              do: m

        Process.put(:gla_via_mods, mods)
        mods

      mods ->
        mods
    end
  end

  # An operation on a server that can have a name {:via, module, name} with a
  # module of the scenario: where `test` says that the value `of` is one,
  # the function `fun` of GlaPlus.Prelude with the arguments `args`, which
  # calls the module's functions; otherwise `plain`, the kernel's operation.
  # Only `plain` in a scenario without such a module, and where the code
  # shows that the name is none.
  defp via_or(fun, args, {test, {name, name_fv} = of}, ctx, k, plain) do
    none? =
      via_mods() == [] or ctx.mode == :guard or Map.get(ctx, :noframes, false) or
        (MapSet.size(name_fv) == 0 and not String.contains?(name, ~s|TAtom("via")|))

    if none? do
      plain.(args, k)
    else
      assume(
        "a name {:via, module, name} with a module of the scenario: the module's functions run as the code they are, in the process and at the point at which OTP calls them"
      )

      here = Process.get(:gla_loc)
      at = Enum.find_index(args, &(&1 == of))

      # (a module or a name written out stays as it is: the code of a start
      # looks at it)
      {short, long} = Enum.split_with(args, fn {code, _} -> code =~ ~r/^\w+\("[^"]*"\)$/ end)

      with_names(long, [], fn named ->
        names = Map.new(Enum.zip(long, named) ++ Enum.zip(short, short))
        args = Enum.map(args, &Map.fetch!(names, &1))
        {of, of_fv} = Enum.at(args, at)
        k = reify(k)
        mfa = {GlaPlus.Prelude, fun, length(args)}

        {asked, afv} =
          if ctx.mode == :code do
            proc = proc_operator(mfa, ctx)

            push_call(
              {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(args, &elem(&1, 0)) ++ [heap()], ", ")})",
               fvs(args)},
              ctx,
              k,
              "the use of a :via name"
            )
          else
            inline(GlaPlus.Prelude, fun, length(args), args, ctx, k)
          end

        Process.put(:gla_loc, here)
        {code, fv} = plain.(args, k)

        {"IF #{test}(#{of})\nTHEN #{asked}\nELSE #{code}",
         fv |> MapSet.union(afv) |> MapSet.union(of_fv)}
      end)
    end
  end

  # What a process started with such a name runs before init/1, and when
  # init/1 gives no server (see gla_via in Emit).
  defp via_started(ctx) do
    if Process.get(:gla_via_ops) == nil do
      Process.put(:gla_via_ops, %{})
      op = fn fun, arity -> proc_operator({GlaPlus.Prelude, fun, arity}, ctx).name end

      Process.put(:gla_via_ops, %{
        register: op.(:via_register, 3),
        unregister: op.(:via_unregister, 2)
      })
    end
  end

  defp supported_other?(mod, fun, arity) do
    (mod == :erlang and is_map_key(@bifs, {fun, arity})) or
      is_map_key(@intrinsics, {mod, fun, arity}) or
      (mod == :ets and is_map_key(@ets, {fun, arity})) or
      (mod in @library and core_of(mod) != :error) or
      (mod == :erlang and fun == :error and arity in [2, 3]) or
      {mod, fun, arity} == {Exception, :normalize, 3} or
      {mod, fun, arity} == {Exception, :format_exit, 1} or
      {mod, fun, arity} == {String.Chars, :to_string, 1} or
      (mod == :erlang and fun == :node and arity in [0, 1]) or
      (mod == :erlang and is_map_key(@text_bifs, {fun, arity})) or
      {mod, fun, arity} in [
        {:binary, :copy, 1},
        {:binary, :copy, 2},
        {:binary, :part, 3},
        {:erlang, :make_fun, 3},
        {:re, :import, 1}
      ] or
      {mod, fun, arity} in [
        {GenServer, :whereis, 1},
        {Process, :whereis, 1},
        {:erlang, :whereis, 1}
      ] or
      (mod == Kernel and fun == :inspect and arity in [1, 2]) or
      {mod, fun, arity} == {Kernel.Utils, :raise, 1} or
      {mod, fun, arity} == {GlaPlus.Prelude, :gl_retry_delays, 1} or
      {mod, fun, arity} == {GlaPlus.Model, :choose, 1} or
      {mod, fun, arity} == {:proc_lib, :hibernate, 3} or
      {mod, fun, arity} in @erpc_mfa or {mod, fun, arity} in @spawn3 or
      {mod, fun, arity} == {:erlang, :spawn_opt, 4} or
      {mod, fun, arity} in @starts or {mod, fun, arity} in @app_env or
      (mod in @otp_process and core_of(mod) != :error) or
      {mod, fun, arity} == {System, :convert_time_unit, 3} or
      is_map_key(@pdict, {mod, fun, arity}) or
      {mod, fun, arity} == {Logger, :__should_log__, 2} or
      {mod, fun, arity} == {:logger, :allow, 2} or
      {mod, fun, arity} in [{Process, :info, 2}, {:erlang, :process_info, 2}] or
      {mod, fun, arity} in [
        {:erlang, :get_keys, 0},
        {Process, :get_keys, 0},
        {:erlang, :get_keys, 1},
        {Process, :get_keys, 1},
        {:erlang, :get, 0},
        {Process, :get, 0},
        {:erlang, :nodes, 0}
      ] or
      {mod, fun, arity} == {:erlang, :fun_info_mfa, 1} or
      {mod, fun, arity} == {:proc_lib, :get_label, 1} or
      (mod == :logger and fun in @log_levels) or
      is_map_key(@prelude, {mod, fun, arity}) or
      (mod == :maps and is_map_key(@maps_bifs, {fun, arity})) or
      {mod, fun, arity} in [{:erlang, :self, 0}, {:erlang, :send, 2}, {:erlang, :!, 2}] or
      {mod, fun, arity} in [
        {Process, :send, 3},
        {Code, :ensure_loaded, 1},
        {:erlang, :module_loaded, 1},
        {:erlang, :send, 3},
        {:erlang, :garbage_collect, 0},
        {:erlang, :garbage_collect, 1}
      ] or
      (mod == :erlang and fun in [:error, :exit, :throw] and arity == 1) or
      {mod, fun, arity} == {:erlang, :raise, 3} or
      (fun == :exception and arity == 1 and builtin_exception?(mod)) or
      (mod in [GenServer, :gen_server, :gen_statem] and
         {fun, arity} in [{:call, 2}, {:call, 3}, {:cast, 2}, {:reply, 2}])
  end

  # ---------------------------------------------------------------------
  # Public API. All calls must happen inside `session/2`.

  @doc """
  Runs `fun` with a fresh compilation state. `modules` are the modules whose
  functions may be inlined. Returns `{fun_result, %Compiler{}}`.
  """
  def session(modules, fun, beam_dirs \\ [], stubs \\ %{}, opts \\ []) do
    Process.put(:gla_beam_dirs, beam_dirs)
    Process.put(:gla_stubs, stubs)
    # tables may be used by processes other than their owner: every use
    # of a table then ends the step
    # (ets_steps: :owner -- a write of a table by its owner ends a step:
    # the code is cut at the same places, and which uses count is the
    # kernel's, TabUsed)
    owner_steps = Keyword.get(opts, :ets_steps) == :owner
    Process.put(:gla_owner_ets_steps, owner_steps)
    Process.put(:gla_trace_ets, opts[:trace_ets])
    Process.put(:gla_shared_ets, Keyword.get(opts, :shared_ets, false) or owner_steps)
    # yield_after: the return of these functions ends a step. A function
    # is named as the code calls it; where a stub is in its place the
    # stub's return is meant.
    Process.put(
      :gla_yield_after,
      for {m, f, a} = mfa <- Keyword.get(opts, :yield_after, []), into: %{} do
        case Map.get(stubs, mfa) do
          nil -> {mfa, mfa}
          {sm, sf} -> {{sm, sf, a}, {m, f, a}}
        end
      end
    )

    Process.put(:gla_floats, Keyword.get(opts, :floats))

    Process.put(
      :gla_app_env,
      for({app, pairs} <- Keyword.get(opts, :app_env, []), {k, v} <- pairs, do: {{app, k}, v})
    )

    Process.put(:gla_registry, Keyword.get(opts, :registry, :model))
    Process.put(:gla_source_stream, Keyword.get(opts, :task_stream) == :source)
    Process.put(:gla_async_signals, Keyword.get(opts, :async_signals, false))
    Process.put(:gla_distributed, Keyword.get(opts, :distributed, false))
    Process.put(:gla_clock, Keyword.get(opts, :clock, false) != false)
    Process.put(:gla_hof_dynamic, Keyword.get(opts, :hof_dynamic, false))
    Process.put(:gla_effect_closures, false)
    Process.put(:gla_spawns, false)
    Process.delete(:gla_via_ops)
    Process.delete(:gla_via_mods)
    for {{:gla_hidden, _} = key, _} <- Process.get(), do: Process.delete(key)
    for {{:gla_replaced, _} = key, _} <- Process.get(), do: Process.delete(key)
    Process.put(:gla_own_exports, %{})
    for {{:gla_dyn_effect, _, _, _, _, _} = key, _} <- Process.get(), do: Process.delete(key)
    Process.delete(:gla_named)
    Process.delete(:gla_named_starts)
    Process.put(:gla_named_given, Keyword.get(opts, :named))
    Process.put(:gla_start_mods, MapSet.new())
    Process.put(:gla_remote_funs, %{})
    Process.put(:gla_kids, %{})
    Process.put(:gla_same_defs, System.get_env("GLA_SHARED_DEFS") == "1")
    Process.put(:gla_def_known, %{})
    Process.put(:gla_def_alias, %{})
    Process.put(:gla_procops, %{})
    Process.put(:gla_exports, %{})

    Process.put(:gla_branch_modules, opts[:branches])

    Process.put(:gla_state, %{
      branches: if(opts[:branches], do: %{}),
      n: 0,
      tables: %{},
      private_mfas: nil,
      exported: %{},
      defs: if(opts[:branches], do: [GlaPlus.Coverage.helpers()], else: []),
      segments: [],
      segment_labels: %{},
      diags: [],
      assumptions: MapSet.new(),
      funs: [],
      receives: [],
      ops: [],
      atoms: MapSet.new(),
      integers: MapSet.new(),
      binaries: MapSet.new(),
      catch_segs: [],
      sleep_segs: [],
      timer_sites: MapSet.new()
    })

    Process.put(:gla_heap, "h")
    Process.put(:gla_recops, %{})
    Process.put(:gla_callees, %{})
    Process.put(:gla_recursive, %{})
    for {{:gla_shared_code, _} = key, _} <- Process.get(), do: Process.delete(key)

    Process.put(
      :gla_shared_code_limit,
      String.to_integer(System.get_env("GLA_SHARED_CODE") || "60")
    )

    for {{:gla_shared_pure, _} = key, _} <- Process.get(), do: Process.delete(key)
    for {{:gla_closure_free, _} = key, _} <- Process.get(), do: Process.delete(key)
    for {{:gla_written_size, _} = key, _} <- Process.get(), do: Process.delete(key)
    for {{:gla_shown, _, _} = key, _} <- Process.get(), do: Process.delete(key)
    for {{:gla_effect_target, _, _} = key, _} <- Process.get(), do: Process.delete(key)

    Process.put(
      :gla_shared_pure_limit,
      String.to_integer(System.get_env("GLA_SHARED_PURE") || "60")
    )

    Process.put(:gla_mods, MapSet.new(modules ++ @otp_process))
    # (a call whose target is a value chooses among the scenario's own modules)
    # (and Supervisor.Default, the callback module Supervisor.start_link/2
    # hands to :supervisor)
    Process.put(:gla_user_mods, MapSet.new(modules))
    Process.put(:gla_lib_mods, MapSet.new(otp_callbacks(modules, beam_dirs)))

    # (Task.async_stream: a stream whose enumeration has effects)
    tasks =
      Enum.any?(modules, fn mod ->
        atoms = module_atoms(mod, beam_dirs)
        :async_stream in atoms or :async_stream_nolink in atoms
      end)

    Process.put(:gla_task_stream, tasks)

    Process.put(
      :gla_lazy_enum,
      tasks or Enum.any?(modules, &(Stream in module_atoms(&1, beam_dirs)))
    )

    Process.put(:gla_loc, "")
    Process.put(:gla_cores, %{})
    Process.put(:gla_entries, %{})

    # GLA_PROF=FILE: what the translation did, per source function (prof/2)
    if System.get_env("GLA_PROF"),
      do: Process.put(:gla_prof, %{}),
      else: Process.delete(:gla_prof)

    # (and a stream made with a closure that has effects: Stream.map/2
    # with a send in its function. Enumerating it has effects too.)
    if not tasks and lazy_effects?(modules, beam_dirs) do
      Process.put(:gla_task_stream, true)
      # (asked while a stream had none)
      for {{:gla_effect_target, _, _} = key, _} <- Process.get(), do: Process.delete(key)
    end

    try do
      result = fun.()
      st = Process.get(:gla_state)

      if prof = Process.get(:gla_prof),
        do: File.write!(System.get_env("GLA_PROF"), :erlang.term_to_binary(prof))

      {result,
       %__MODULE__{
         branches: st.branches,
         defs: Enum.reverse(st.defs),
         segments: Enum.reverse(st.segments),
         segment_labels: st.segment_labels,
         diagnostics: Enum.reverse(st.diags),
         assumptions: Enum.sort(st.assumptions) ++ unused_stubs(stubs, st.assumptions),
         funs: Enum.reverse(st.funs),
         receives: Enum.reverse(st.receives),
         ops: Enum.reverse(st.ops),
         atoms: Enum.sort(st.atoms),
         integers: Enum.sort(st.integers),
         binaries: Enum.sort(st.binaries),
         catch_segs: Enum.reverse(st.catch_segs),
         sleep_segs: Enum.reverse(st.sleep_segs),
         timer_sites: Enum.sort(st.timer_sites),
         effect_closures: Process.get(:gla_effect_closures, false),
         spawns: Process.get(:gla_spawns, false),
         via: Process.get(:gla_via_ops)
       }}
    after
      for key <- [
            :gla_state,
            :gla_branch_modules,
            :gla_mods,
            :gla_loc,
            :gla_trace_ets,
            :gla_cores,
            :gla_entries,
            :gla_recops,
            :gla_callees,
            :gla_recursive,
            :gla_lib_mods,
            :gla_lazy_enum,
            :gla_source_stream,
            :gla_async_signals,
            :gla_distributed,
            :gla_task_stream,
            :gla_heap,
            :gla_stubs,
            :gla_pattern_fv
          ],
          do: Process.delete(key)
    end
  end

  # Can a stream have a closure with effects? A module of the scenario uses
  # Stream, and one of them (it can be another: the closure is handed on)
  # makes such a closure.
  defp lazy_effects?(modules, beam_dirs) do
    Enum.any?(modules, &(Stream in module_atoms(&1, beam_dirs))) and
      Enum.any?(modules, fn mod ->
        case core_of(mod, beam_dirs) do
          {:ok, core} ->
            Enum.any?(:cerl.module_defs(core), fn {_, def} ->
              effect_closure_in?(:cerl.fun_body(def), mod)
            end)

          :error ->
            false
        end
      end)
  end

  defp effect_closure_in?(body, mod) do
    :cerl_trees.fold(
      fn node, acc ->
        acc or
          case :cerl.type(node) do
            :fun ->
              stepful?(:cerl.fun_body(node), mod)

            :literal ->
              Enum.any?(literal_funs(:cerl.concrete(node)), &stepful_target?/1)

            # (&name/arity is bound to a variable before it is used)
            :let ->
              arg = :cerl.let_arg(node)

              :cerl.is_c_fname(arg) and
                stepful_target?({mod, :cerl.fname_id(arg), :cerl.fname_arity(arg)})

            _ ->
              false
          end
      end,
      false,
      body
    )
  end

  @doc """
  The modules that the code compiled so far starts as GenServers
  (`GenServer.start_link(Mod, arg)`), among `modules`: those named at
  the calls, or every GenServer module when one call does not name it.
  """
  def start_mods(modules) do
    Enum.filter(start_candidates(modules ++ @otp_process), fn m ->
      has_init?(m) and public_def(m, :callback_mode, 0) == :error
    end)
  end

  @doc """
  The same for gen_statem modules (`:gen_statem.start_link(Mod, arg, opts)`):
  the modules with a `callback_mode/0`.
  """
  def start_statem_mods(modules) do
    Enum.filter(start_candidates(modules), fn m ->
      has_init?(m) and
        match?({:ok, _}, public_def(m, :callback_mode, 0))
    end)
  end

  # A private init/1 still starts a process. OTP fails inside it when
  # it makes the remote call, after the name and link have been set up.
  defp has_init?(mod) do
    match?({:ok, _}, public_def(mod, :init, 1)) or private?({mod, :init, 1})
  end

  # fun_def reads a module's Core Erlang. Filter the list first, so a
  # check with no starts need not read all the OTP behaviours. Compiling
  # a callback can add starts, so consult the set again on every pass.
  defp start_candidates(modules) do
    case Process.get(:gla_start_mods, MapSet.new()) do
      :any -> modules
      set -> Enum.filter(modules, &(&1 in set))
    end
  end

  @doc """
  Compiles `mod.fun(args...)` as a process entry. Returns
  `{segment_name, env_code}` for the initial frame. `args` are TLA+ codes.
  """
  def entry_segment(mod, fun, args) do
    key = {mod, fun, length(args)}

    # Clients running the same function share one compiled entry.
    {name, params} =
      case Process.get(:gla_entries) do
        %{^key => entry} ->
          entry

        entries ->
          entry = compile_entry_segment(mod, fun, length(args))
          Process.put(:gla_entries, Map.put(Process.get(:gla_entries, entries), key, entry))
          entry
      end

    env_code =
      if params == [],
        do: "<<>>",
        else:
          "[" <>
            Enum.map_join(Enum.zip(params, args), ", ", fn {p, a} -> "#{p} |-> #{a}" end) <> "]"

    {name, env_code}
  end

  defp compile_entry_segment(mod, fun, arity) do
    args = List.duplicate(nil, arity)
    name = fresh("S")
    {mod, fun} = entry_stub(mod, fun, arity)

    case public_def(mod, fun, length(args)) do
      {:ok, def} ->
        params = for _ <- args, do: fresh("x")
        env = bind_params(:cerl.fun_vars(def), params)
        set_loc(def, mod)

        {body, _fv} =
          with_heap("h", fn ->
            comp(:cerl.fun_body(def), env, ctx(mod, {mod, fun, length(args)}), tail_k())
          end)

        add_segment(name, params, "r", body, "#{inspect(mod)}.#{fun}/#{length(args)}")
        {name, params}

      :error ->
        body = missing_entry(mod, fun, arity)
        add_segment(name, [], "r", body, "#{inspect(mod)}.#{fun}/#{length(args)}")
        {name, []}
    end
  end

  @doc """
  Compiles a callback as an operator `E<n>(self, a1, ..., an)`; returns its name.

  `frames: false` for a function whose value is read from the operator
  itself and not by the kernel (a property written in Elixir): nothing in
  it is called through a return frame.
  """
  def entry_operator(mod, fun, arity, opts \\ []) do
    frames = Keyword.get(opts, :frames, true)
    name = fresh("E")
    params = for _ <- 1..arity//1, do: fresh("x")
    {mod, fun} = entry_stub(mod, fun, arity)

    body =
      case public_def(mod, fun, arity) do
        {:ok, def} ->
          if default_callback?(def) do
            note_hidden(
              hits(LibraryCalls.reach_of(:cerl.fun_body(def), mod)),
              "#{fun}/#{arity} of `use GenServer`"
            )

            throw({:gla_default, {name, params, default_body(fun, params)}})
          end

          env = bind_params(:cerl.fun_vars(def), params)
          set_loc(def, mod)

          {body, _fv} =
            with_heap("h", fn ->
              comp(
                :cerl.fun_body(def),
                env,
                Map.put(ctx(mod, {mod, fun, arity}), :noframes, not frames),
                tail_k()
              )
            end)

          body

        :error when fun == :handle_info and arity == 2 ->
          default_body(fun, params)

        :error when {fun, arity} in [{:handle_call, 3}, {:handle_cast, 2}] ->
          ~s|ORaise(TAtom("error"), TAtom("undef"), h, "")|

        :error ->
          missing_entry(mod, fun, arity)
      end

    add_def(
      name,
      "\\* #{inspect(mod)}.#{fun}/#{arity}\n#{name}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(body)}"
    )

    name
  catch
    {:gla_default, {name, params, body}} ->
      add_def(
        name,
        "\\* #{inspect(mod)}.#{fun}/#{arity}: default injected by `use GenServer`\n#{name}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(body)}"
      )

      name
  end

  # A process that starts in a stubbed function, a stubbed callback.
  defp entry_stub(mod, fun, arity) do
    case stub(mod, fun, arity) do
      nil ->
        {mod, fun}

      target ->
        assume_stub(target, {mod, fun, arity})
        target
    end
  end

  @doc """
  Every atom a module contains: in its literals, its function names, its
  own name. (What "an existing atom" means for the scenario's modules.)
  """
  def module_atoms(mod, beam_dirs \\ []) do
    input({:atoms, mod, source_module(mod), beam_dirs}, fn -> read_atoms(mod, beam_dirs) end)
  end

  defp read_atoms(mod, beam_dirs) do
    case core_of(mod, beam_dirs) do
      {:ok, core} ->
        names = for {name, _} <- :cerl.module_defs(core), do: :cerl.fname_id(name)

        in_terms = fn term, acc, rec ->
          cond do
            is_atom(term) -> [term | acc]
            is_tuple(term) -> term |> Tuple.to_list() |> Enum.reduce(acc, &rec.(&1, &2, rec))
            is_list(term) and term != [] and :io_lib.printable_list(term) -> acc
            is_list(term) -> improper(term) |> Enum.reduce(acc, &rec.(&1, &2, rec))
            is_map(term) -> term |> Map.to_list() |> Enum.reduce(acc, &rec.(&1, &2, rec))
            true -> acc
          end
        end

        found =
          Enum.reduce(:cerl.module_defs(core), [], fn {_, def}, acc ->
            :cerl_trees.fold(
              fn node, acc ->
                if :cerl.is_literal(node),
                  do: in_terms.(:cerl.concrete(node), acc, in_terms),
                  else: acc
              end,
              acc,
              def
            )
          end)

        Enum.uniq([mod | names] ++ found)

      :error ->
        [mod]
    end
  end

  defp improper([h | t]) when is_list(t), do: [h | improper(t)]
  defp improper([h | t]), do: [h, t]
  defp improper([]), do: []

  @doc """
  Whether a module defines a callback itself (`:user`), has the default of
  `use GenServer` (`:default`) or none. (One that is not exported is none:
  OTP calls callbacks from outside.)
  """
  def callback_kind(mod, fun, arity) do
    case public_def(mod, fun, arity) do
      {:ok, def} -> if default_callback?(def), do: :default, else: :user
      :error -> :none
    end
  end

  # `use GenServer` injects defaults whose bodies (logging, Process.info)
  # are not translatable. They are recognised by their source file and
  # replaced by what they do: an unexpected call or cast stops the server,
  # an unexpected message is logged and ignored.
  defp default_callback?(def) do
    Enum.any?(:cerl.get_ann(def), fn
      {:file, f} -> String.ends_with?(to_string(f), "lib/elixir/lib/gen_server.ex")
      _ -> false
    end)
  end

  # (Elixir raises for a process that proc_lib started, which a GenServer
  # is: a RuntimeError that names the process. Here the message says
  # "this process" where Elixir prints the pid or the name.)
  defp default_body(:handle_call, [_msg, _from, _s]), do: default_raise("call", "handle_call/3")
  defp default_body(:handle_cast, [_msg, _s]), do: default_raise("cast", "handle_cast/2")

  defp default_body(:handle_info, [_msg, s]),
    do: "ORet(TTup(<<TAtom(\"noreply\"), #{s}>>), h, \"use GenServer default\")"

  defp default_body(_other, _params), do: "OUnsup(0, \"use GenServer default\")"

  defp default_raise(verb, callback) do
    error = %RuntimeError{
      message:
        "attempted to #{verb} GenServer (this process) but no #{callback} clause was provided"
    }

    "ORaise(TAtom(\"error\"), #{literal!(error)}, h, \"use GenServer default\")"
  end

  @doc "TLA+ code of a literal Elixir term, or raises."
  def literal!(term) do
    case lit(term) do
      {:ok, code} -> code
      :error -> raise ArgumentError, "term cannot be modelled: #{inspect(term)}"
    end
  end

  # ---------------------------------------------------------------------
  # State

  defp update(fun), do: Process.put(:gla_state, fun.(Process.get(:gla_state)))

  defp fresh(prefix) do
    st = Process.get(:gla_state)
    Process.put(:gla_state, %{st | n: st.n + 1})
    "#{prefix}#{st.n + 1}"
  end

  # A function whose name is available while its body is being compiled
  # can have callers before its definition. Declare it RECURSIVE up front.
  # Join points, handlers, callbacks and receive predicates only give out
  # their names after emitting the body, so need no forward declaration.
  defp declare(name, nparams), do: update(&%{&1 | ops: [{name, nparams} | &1.ops]})

  defp add_def(name, nparams, text) do
    declare(name, nparams)
    add_def(name, text)
  end

  defp add_def(name, text) do
    text = same_def(name, text)
    update(&%{&1 | defs: [text | &1.defs]})
  end

  # A definition that is the same as an earlier one up to the names of its
  # variables is written as a call of that one: `J7(self, a, h, r) ==
  # J3(self, a, h, r)`. The join points of branches that end alike are,
  # and so is everything built on two of them. Both names stay, so
  # nothing that is named in a state changes.
  # (Only with GLA_SHARED_DEFS=1. Two shards of Group.Replica: 8.3 MB
  # become 7.8, and the translation takes 6 s where it took 4, which is
  # more than TLC saves reading the module.)
  #
  # "The same": the text, with the definition's own name left out, every
  # variable (`x` and a number: parameters and what LET and LAMBDA bind,
  # nothing else has such a name) numbered by its first appearance, and
  # the name of a definition that is itself such a call replaced by the
  # one it calls. Strings are compared as they are, and so are the names
  # of the fields of a record (`e.x12`, `[x12 |-> ...]`): those are a
  # segment's, not this definition's.
  @def_token ~r/"(?:[^"\\]|\\.)*"|\.[A-Za-z_][A-Za-z_0-9]*|[A-Za-z_][A-Za-z_0-9]* \|->|[A-Za-z_][A-Za-z_0-9]*/

  defp same_def(name, text) do
    with true <- Process.get(:gla_same_defs) == true,
         {comment, code} = split_comment(text, ""),
         [header, _body] <- String.split(code, " ==\n", parts: 2),
         true <-
           String.starts_with?(header, name <> "(") and String.ends_with?(header, ")") and
             not String.contains?(header, "\n") and not String.contains?(code, "\\*") do
      aliases = Process.get(:gla_def_alias)

      {parts, _} =
        @def_token
        |> Regex.split(code, include_captures: true)
        |> Enum.map_reduce(%{}, fn part, vars ->
          cond do
            part == name ->
              {"@", vars}

            variable?(part) ->
              case vars do
                %{^part => n} -> {n, vars}
                _ -> {map_size(vars), Map.put(vars, part, map_size(vars))}
              end

            true ->
              {Map.get(aliases, part, part), vars}
          end
        end)

      # (a variable's number after a byte no text has)
      key =
        IO.iodata_to_binary(for p <- parts, do: if(is_integer(p), do: [0, to_string(p)], else: p))

      known = Process.get(:gla_def_known)

      case known do
        %{^key => first} ->
          Process.put(:gla_def_alias, Map.put(aliases, name, first))
          args = binary_part(header, byte_size(name), byte_size(header) - byte_size(name))
          comment <> header <> " ==\n  " <> first <> args

        _ ->
          Process.put(:gla_def_known, Map.put(known, key, name))
          text
      end
    else
      _ -> text
    end
  end

  defp split_comment("\\*" <> _ = text, acc) do
    case String.split(text, "\n", parts: 2) do
      [line, rest] -> split_comment(rest, acc <> line <> "\n")
      [_] -> {acc, text}
    end
  end

  defp split_comment(text, acc), do: {acc, text}

  defp variable?(<<"x", d, rest::binary>>) when d in ?0..?9, do: digits?(rest)
  defp variable?(_), do: false

  defp add_segment(name, env_vars, r, body, what) do
    lets =
      if env_vars == [],
        do: "",
        else: "LET " <> Enum.map_join(env_vars, "\n    ", &"#{&1} == e.#{&1}") <> "\nIN\n"

    # Segments keep their own names in states. Their dispatcher follows
    # all definitions. Only the loop below also calls a segment directly.
    text = "\\* #{what}\n#{name}(self, e, #{r}, h) ==\n#{indent(lets <> body)}"

    update(fn st ->
      %{
        st
        | defs: [text | st.defs],
          segments: [name | st.segments],
          segment_labels: Map.put(st.segment_labels, name, what)
      }
    end)
  end

  defp assume(text), do: update(&%{&1 | assumptions: MapSet.put(&1.assumptions, text)})

  defp ctx(mod, mfa), do: %{mod: mod, stack: List.wrap(mfa), mode: :code, rec: false}

  defp fun_def(mod, fun, arity) do
    cores = Process.get(:gla_cores)

    defs =
      case cores do
        %{^mod => defs} ->
          defs

        _ ->
          defs =
            case core_of(mod, Process.get(:gla_beam_dirs, [])) do
              {:ok, core} ->
                cover = mod in (Process.get(:gla_branch_modules) || [])

                Map.new(:cerl.module_defs(core), fn {name, def} ->
                  key = {:cerl.fname_id(name), :cerl.fname_arity(name)}
                  def = if cover, do: GlaPlus.Coverage.annotate(mod, key, def), else: def
                  {key, if(mod in @library, do: def, else: pg_readers(def))}
                end)

              :error ->
                %{}
            end

          Process.put(:gla_cores, Map.put(cores, mod, defs))
          defs
      end

    Map.fetch(defs, {fun, arity})
  end

  # Calls whose value is the same for every order of a list, by the place of
  # the list among the arguments.
  @any_order %{
    {:erlang, :length, 1} => 0,
    {Enum, :count, 1} => 0,
    {Enum, :empty?, 1} => 0,
    {Enum, :member?, 2} => 0,
    # (`x in list` since Elixir 1.20)
    {Enum, :__in__, 2} => 1,
    {:lists, :member, 2} => 1,
    {Enum, :sort, 1} => 0,
    {:lists, :sort, 1} => 0,
    {:lists, :usort, 1} => 0,
    {MapSet, :new, 1} => 0
  }

  # (Of another module in the place of one of these, or of one that they
  # call, nothing is known: hidden/1.)
  defp any_order(mfa), do: if(hidden(mfa) == [], do: @any_order[mfa])

  # :pg.get_members/1,2 whose list goes only into one of these, into a
  # comparison with a list of at most one element that is written out, or
  # into a `case` that asks no more than whether it is []: the read that
  # does not choose an order (pg_members_any in the kernel; docs/STEP41.md, step
  # 223). The list is an argument of the call, or a variable that is there
  # once and not inside a function. Of any other use nothing is known here,
  # and it is the read that explores every order.
  defp pg_readers(def) do
    # A stub can see the list several calls later. For instance MapSet.new/1
    # calls Enum.to_list/1, and Enum.__in__/2 calls :lists.member/2.
    if map_size(Process.get(:gla_stubs, %{})) > 0,
      do: def,
      else: :cerl_trees.map(&pg_reader/1, def)
  end

  defp pg_reader(node) do
    case :cerl.type(node) do
      :let ->
        with [var] <- :cerl.let_vars(node),
             {:ok, read} <- any_order_read(:cerl.let_arg(node)),
             name = :cerl.var_name(var),
             true <- order_unseen?(:cerl.let_body(node), name) do
          :cerl.update_c_let(node, [var], read, :cerl.let_body(node))
        else
          _ -> node
        end

      type when type in [:call, :case] ->
        args = if type == :call, do: :cerl.call_args(node), else: [:cerl.case_arg(node)]

        new =
          for {arg, i} <- Enum.with_index(args) do
            with {:ok, read} <- any_order_read(arg),
                 true <- any_order?(node, i) do
              read
            else
              _ -> arg
            end
          end

        cond do
          new == args ->
            node

          type == :call ->
            :cerl.update_c_call(node, :cerl.call_module(node), :cerl.call_name(node), new)

          true ->
            :cerl.update_c_case(node, hd(new), :cerl.case_clauses(node))
        end

      _ ->
        node
    end
  end

  # a call of get_members (after what its arguments need), as the other read
  defp any_order_read(node) do
    case :cerl.type(node) do
      :let ->
        with {:ok, body} <- any_order_read(:cerl.let_body(node)),
             do: {:ok, :cerl.update_c_let(node, :cerl.let_vars(node), :cerl.let_arg(node), body)}

      :call ->
        case {core_mfa(node), :cerl.call_args(node)} do
          {{:pg, :get_members, 1}, [group]} ->
            {:ok, any_order_read(node, :cerl.c_atom(:pg), group)}

          {{:pg, :get_members, 2}, [scope, group]} ->
            {:ok, any_order_read(node, scope, group)}

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp any_order_read(node, scope, group) do
    # Keep compiler-only reads out of the public interface of :pg.
    :cerl.update_c_call(node, :cerl.c_atom(GlaPlus.Prelude), :cerl.c_atom(:pg_members_any), [
      scope,
      group
    ])
  end

  defp core_mfa(node) do
    {m, f} = {:cerl.call_module(node), :cerl.call_name(node)}

    if :cerl.is_literal(m) and :cerl.is_literal(f),
      do: {:cerl.concrete(m), :cerl.concrete(f), length(:cerl.call_args(node))}
  end

  # Is the i-th argument of this call, or what this `case` looks at, a list
  # whose order makes no difference?
  defp any_order?(node, i) do
    if :cerl.type(node) == :case do
      Enum.all?(:cerl.case_clauses(node), fn clause ->
        [pat] = :cerl.clause_pats(clause)
        rest = [:cerl.clause_guard(clause), :cerl.clause_body(clause)]

        :cerl.is_c_nil(pat) or
          (:cerl.type(pat) == :var and
             Enum.all?(rest, &(var_count(&1, :cerl.var_name(pat)) == 0)))
      end)
    else
      case core_mfa(node) do
        {:erlang, op, 2} when op in [:==, :"=:=", :"/=", :"=/="] ->
          short_list?(Enum.at(:cerl.call_args(node), 1 - i))

        {_, _, _} = mfa ->
          any_order(mfa) == i

        nil ->
          false
      end
    end
  end

  defp short_list?(node) do
    :cerl.is_c_nil(node) or
      (:cerl.is_c_cons(node) and :cerl.is_c_nil(:cerl.cons_tl(node)))
  end

  # The variable is there once, as such an argument, and not in a function
  # (which would keep the list).
  defp order_unseen?(body, name) do
    var_count(body, name) == 1 and
      :cerl_trees.fold(
        fn node, found ->
          found or
            case :cerl.type(node) do
              :call -> list_at(node, :cerl.call_args(node), name)
              :case -> list_at(node, [:cerl.case_arg(node)], name)
              _ -> false
            end
        end,
        false,
        body
      ) and
      not :cerl_trees.fold(
        fn node, found ->
          found or (:cerl.type(node) in [:fun, :letrec] and var_count(node, name) > 0)
        end,
        false,
        body
      )
  end

  defp list_at(node, args, name) do
    i = Enum.find_index(args, &(:cerl.type(&1) == :var and :cerl.var_name(&1) == name))
    i != nil and any_order?(node, i)
  end

  defp var_count(tree, name) do
    :cerl_trees.fold(
      fn node, n ->
        if :cerl.type(node) == :var and :cerl.var_name(node) == name, do: n + 1, else: n
      end,
      0,
      tree
    )
  end

  # The function as a call from outside its module finds it: exported.
  defp public_def(mod, fun, arity) do
    set = exports(mod)
    if set == nil or {fun, arity} in set, do: fun_def(mod, fun, arity), else: :error
  end

  defp missing_entry(mod, fun, arity) do
    if fun == :init and arity == 1 and private?({mod, fun, arity}) do
      ~s|ORaise(TAtom("error"), TAtom("undef"), h, "")|
    else
      {body, _} = unsup(not_there(mod, fun, arity), ctx(mod, nil))
      body
    end
  end

  defp not_there(mod, fun, arity) do
    "#{inspect(mod)}.#{fun}/#{arity} is not " <>
      if(match?({:ok, _}, fun_def(mod, fun, arity)), do: "exported", else: "defined")
  end

  # A function of the scenario's modules that is there and not exported: a
  # remote call of it is the error undef. (Of one that is nowhere, the
  # check stops.)
  defp private?({mod, fun, arity} = mfa) do
    MapSet.member?(Process.get(:gla_user_mods, MapSet.new()), mod) and
      stub(mod, fun, arity) == nil and not is_map_key(@prelude, mfa) and
      {fun, arity} in private_functions(mod)
  end

  # The function that a call from outside its module does not find: the call
  # is the error undef. Of the scenario's modules, one that is there and not
  # exported (private?/1). Of any other module that can be read, whatever it
  # does not export; the real module decides, also where the model has code
  # of its own for it.
  defp unexported?({mod, fun, arity} = mfa) do
    private?(mfa) or
      (is_atom(mod) and is_atom(fun) and not own_module?(mod) and
         stub(mod, fun, arity) == nil and not :erlang.is_builtin(mod, fun, arity) and
         not (mod == :erlang and is_map_key(@bifs, {fun, arity})) and
         not (real_exports(mod) == nil or {fun, arity} in real_exports(mod)))
  end

  # the scenario's, and those of the model itself
  defp own_module?(mod) do
    MapSet.member?(Process.get(:gla_user_mods, MapSet.new()), mod) or
      mod == GlaPlus.Model or mod == GlaPlus.Prelude or mod == GlaPlus.Node or
      String.starts_with?(Atom.to_string(mod), "Elixir.GlaPlus.Models.")
  end

  defp real_exports(mod) do
    case Process.get(:gla_own_exports, %{}) do
      %{^mod => set} ->
        set

      known ->
        set = Loader.exports(mod, Process.get(:gla_beam_dirs, []))
        Process.put(:gla_own_exports, Map.put(known, mod, set))
        set
    end
  end

  # The error of such a call. Its frame names the function: that is where
  # `rescue` takes the fields of an UndefinedFunctionError from.
  defp undef(mod, fun, args, ctx) do
    frame = "TTup(<<#{str_atom(mod)}, #{str_atom(fun)}, #{args}, Nil>>)"
    on_err(ctx, {"WithTrace(TAtom(\"undef\"), TList(<<#{frame}>>))", no_fv()})
  end

  # ---------------------------------------------------------------------
  # What stands for a library function, and what its source would call
  #
  # An operator for Enum.sort/1 does not call :lists.sort/1. If the scenario
  # has a stub of that, or another :lists in ebin:, the operator is not what
  # the program does. hidden/1 is what an operator would hide: the stubbed
  # functions that the library's own code reaches from there, and the
  # modules on the way that are not the installed ones. Where there is
  # something, the library's code is translated instead (or the check stops
  # at what it cannot translate); for the parts that have no source to
  # translate, a stub is named in the assumptions and another module stops
  # the check.

  defp hidden({mod, fun, arity} = mfa) do
    if map_size(Process.get(:gla_stubs, %{})) == 0 and not other_code?() do
      []
    else
      case Process.get({:gla_hidden, mfa}) do
        nil ->
          found =
            cond do
              not is_atom(mod) or :erlang.is_builtin(mod, fun, arity) -> []
              known_mod?(mod) and replaced?(mod) -> [mod]
              not answered?(mfa) -> []
              true -> hits(LibraryCalls.reach(mfa) ++ stand_in(mfa))
            end

          Process.put({:gla_hidden, mfa}, found)
          found

        found ->
          found
      end
    end
  end

  # Is the library's own code to run in place of what the compiler has?
  defp from_source?({mod, _, _} = mfa), do: mod not in @own_parts and hidden(mfa) != []

  # (what the function in the model's place calls: a stub of that would
  # be used where the library does not call it)
  defp stand_in({mod, _, arity} = mfa) do
    case @prelude[mfa] do
      {fun, defaults} when mod not in @own_parts ->
        LibraryCalls.reach({GlaPlus.Prelude, fun, arity + length(defaults)})

      _
      when mfa in [{:maps, :fold, 3}, {:maps, :map, 2}, {:maps, :filter, 2}] or
             mfa == {:maps, :foreach, 2} ->
        # (maps_over_list)
        [
          {:maps, :to_list, 1},
          {:maps, :from_list, 1},
          {:lists, :foldl, 3},
          {:lists, :foreach, 2},
          {:lists, :map, 2},
          {:lists, :filter, 2}
        ]

      _ ->
        []
    end
  end

  defp hits(called) do
    stubbed = for {m, f, a} = mfa <- called, stub(m, f, a) != nil, do: mfa

    mods =
      if other_code?(),
        do:
          for(
            {m, f, a} <- called,
            not :erlang.is_builtin(m, f, a),
            replaced?(m),
            uniq: true,
            do: m
          ),
        else: []

    Enum.uniq(stubbed) ++ mods
  end

  # Does the compiler have something of its own for the function?
  defp answered?({mod, fun, arity} = mfa) do
    is_map_key(@intrinsics, mfa) or is_map_key(@prelude, mfa) or sys_call?(mfa) or
      is_map_key(@pdict, mfa) or (mod == :maps and is_map_key(@maps_bifs, {fun, arity})) or
      mfa in @app_env or mfa in @answered or mfa in @starts or mfa in @erpc_mfa or
      (mod != :erlang and mfa in @spawn3) or
      (mod in [GenServer, :gen_server, :gen_statem] and
         {fun, arity} in [{:call, 2}, {:call, 3}, {:cast, 2}, {:reply, 2}, {:whereis, 1}]) or
      (mod == System and fun == :monotonic_time and Process.get(:gla_clock) == true)
  end

  # A module of which the compiler has something of its own, or that it
  # translates without being told to.
  defp known_mod?(mod) do
    mod in @library or mod in @otp_process or mod in @own_parts or
      Enum.any?([@intrinsics, @prelude, @pdict], fn known ->
        Enum.any?(known, &(table_mod(&1) == mod))
      end) or Enum.any?(@app_env ++ @answered, &(elem(&1, 0) == mod))
  end

  defp table_mod({{mod, _, _}, _}), do: mod

  defp replaced?(mod) do
    case Process.get({:gla_replaced, mod}) do
      nil ->
        r = other_code?() and Loader.replaced?(mod, Process.get(:gla_beam_dirs, []))
        Process.put({:gla_replaced, mod}, r)
        r

      r ->
        r
    end
  end

  # (code of an installed module can only come from ebin: or from files:,
  # and is then one of the scenario's modules)
  defp other_code? do
    case Process.get({:gla_replaced, :any}) do
      nil ->
        r =
          Process.get(:gla_beam_dirs, []) != [] or
            Enum.any?(Process.get(:gla_user_mods, MapSet.new()), &Loader.replaced?/1)

        Process.put({:gla_replaced, :any}, r)
        r

      r ->
        r
    end
  end

  defp note_hidden(hidden, where) do
    for {m, f, a} <- hidden do
      assume(
        "the stub of #{inspect(m)}.#{f}/#{a} is not used inside #{where}: the model has a part of its own for that, which does not call it"
      )
    end
  end

  # The operator for a library function, unless its source is to run.
  defp intrinsic(mfa) do
    case @intrinsics do
      %{^mfa => op} -> if from_source?(mfa), do: nil, else: op
      _ -> nil
    end
  end

  # A stub that is not used: said in the result, since the check is then one
  # without it.
  defp unused_stubs(stubs, assumptions) do
    unused =
      for {{m, f, a} = mfa, target} <- Enum.sort(stubs),
          stub_text(target, mfa) not in assumptions,
          do: "#{inspect(m)}.#{f}/#{a}"

    if unused == [],
      do: [],
      else: [
        "stubs that replace nothing, because no code that was translated calls the function: " <>
          Enum.join(unused, ", ")
      ]
  end

  defp private_functions(mod) do
    dirs = Process.get(:gla_beam_dirs, [])
    source = source_module(mod)

    input({:private, source, dirs}, fn ->
      with {:ok, core} <- core_of(mod, dirs) do
        defined =
          for {name, _} <- :cerl.module_defs(core),
              do: {:cerl.fname_id(name), :cerl.fname_arity(name)}

        (defined ++ Loader.unused_private(source, dirs))
        |> MapSet.new()
        |> MapSet.difference(exports(mod))
      else
        :error -> MapSet.new()
      end
    end)
  end

  # Source location of the node being compiled, as a TLA+ string literal.
  defp set_loc(node, mod \\ nil) do
    ann = :cerl.get_ann(node)

    line =
      Enum.find_value(ann, fn
        {l, _c} when is_integer(l) -> l
        l when is_integer(l) -> l
        _ -> nil
      end)

    file =
      Enum.find_value(ann, fn
        {:file, f} -> to_string(f)
        _ -> nil
      end)

    cond do
      line && file ->
        # (the module is known where a function begins; inside it, a
        # node of the same file keeps what that gave)
        here = loc_file(Process.get(:gla_loc))

        shown =
          cond do
            mod -> shown(mod, file)
            here == file or String.ends_with?(here, "/" <> file) -> here
            true -> shown(nil, file)
          end

        Process.put(:gla_loc, "#{shown}:#{line}")

      line ->
        Process.put(:gla_loc, loc_file(Process.get(:gla_loc)) <> ":#{line}")

      mod && Process.get(:gla_loc) == "" ->
        Process.put(:gla_loc, Loader.source(mod))

      true ->
        :ok
    end
  end

  # (set_loc/2 runs for every node that is compiled. With a regular
  # expression for the line and the working directory asked of the file
  # server each time, it was most of the time of a translation.)
  defp shown(mod, file) do
    key = {:gla_shown, mod, file}

    case Process.get(key) do
      nil ->
        shown = Loader.shown_file(mod, file)
        Process.put(key, shown)
        shown

      shown ->
        shown
    end
  end

  # "file:12" without its line
  defp loc_file(loc) do
    case :binary.matches(loc, ":") do
      [] ->
        loc

      found ->
        {at, _} = List.last(found)
        line = binary_part(loc, at + 1, byte_size(loc) - at - 1)

        if line != "" and digits?(line), do: binary_part(loc, 0, at), else: loc
    end
  end

  defp digits?(<<c, rest::binary>>) when c in ?0..?9, do: digits?(rest)
  defp digits?(<<>>), do: true
  defp digits?(_), do: false

  defp loc, do: str(Process.get(:gla_loc))

  # The TLA+ expression for the process's heap at the point being compiled.
  # Every generated operator takes the heap as its parameter `h`; code that
  # can change it (closures, recursive functions, ETS) returns a new one.
  defp heap, do: Process.get(:gla_heap)

  defp with_heap(expr, fun) do
    previous = Process.get(:gla_heap)
    Process.put(:gla_heap, expr)

    try do
      fun.()
    after
      Process.put(:gla_heap, previous)
    end
  end

  # ---------------------------------------------------------------------
  # Values and continuations
  #
  # A value or a piece of code is `{code, free_variables}`.
  # A continuation is `{:small | :big, fun}`; big ones are turned into join
  # points before being used in more than one branch.

  # (`tag`: which continuation this is, see kid/1. It is kept in the
  # function, so that the last continuation of one piece of process code
  # is not the same term as that of another: they were, and after a
  # second piece had been compiled inside the first, the first's own last
  # calls were no longer known as such and went through a frame each.)
  defp tail_k(tag \\ nil), do: {:small, fn {v, fv} -> tail_return(tag, v, fv) end}

  defp tail_return(_tag, v, fv), do: {"ORet(#{v}, #{heap()}, #{loc()})", fv}

  defp big(fun), do: {:big, fun}

  defp fvs(list),
    do: Enum.reduce(list, MapSet.new(), fn {_, fv}, acc -> MapSet.union(acc, fv) end)

  defp no_fv, do: MapSet.new()

  # A failing guard expression is false, except when what failed is the
  # model's own integer bound: GuardErr stops the check in that case.
  @error "TAtom(\"error\")"

  defp on_err(ctx, reason, class \\ {@error, MapSet.new()})

  defp on_err(%{mode: :guard}, {reason, fv}, _class), do: {"GuardErr(#{reason})", fv}

  # Inside a closure, a recursive function or the protected part of a try
  # the result is OkH(value, heap) or an error with its class (error, exit,
  # throw), its reason and the heap as it was when it was raised.
  defp on_err(%{mode: :fun}, {reason, fv}, {class, cfv}),
    do: {"ErrC(#{class}, #{reason}, #{heap()})", MapSet.union(fv, cfv)}

  # In the protected part of a try compiled as process code: the handler.
  defp on_err(%{catch: c}, {reason, fv}, {class, cfv}),
    do: raise_to(c, class, reason, heap(), MapSet.union(fv, cfv))

  # (the heap goes along: the tables of a dying process pass to their heirs)
  # and class and reason too, for a handler further up the return frames)
  defp on_err(_ctx, {reason, fv}, {class, cfv}),
    do: {"ORaise(#{class}, #{reason}, #{heap()}, #{loc()})", MapSet.union(fv, cfv)}

  # The error result `r` of an operator, passed on unchanged.
  defp propagate(ctx, r, op \\ nil)

  defp propagate(%{mode: :guard}, r, _), do: {"GuardErr(#{r}.v)", MapSet.new([r])}

  defp propagate(%{mode: :fun}, r, _),
    do: {"GlaError(#{r}, #{heap()})", MapSet.new([r])}

  # A failed operation can observe a shared table or a name clash.
  # Start the handler in its own step if the operation counted a use.
  defp propagate(%{catch: c} = ctx, r, op) do
    if Process.get(:gla_shared_ets) == true or op == "EtsNew" do
      class = fresh("x")
      reason = fresh("x")

      {code, fv} =
        with_heap("ErrHeap(#{r}, #{heap()})", fn ->
          effect(
            "OYield",
            [],
            ctx,
            {:small, fn _ -> raise_to(c, class, reason, heap(), MapSet.new([class, reason])) end},
            {"TAtom(\"ok\")", MapSet.new()}
          )
        end)

      {"(LET #{class} == ErrClass(#{r})\n     #{reason} == #{r}.v\n IN  #{code})",
       fv |> MapSet.delete(class) |> MapSet.delete(reason) |> MapSet.put(r)}
    else
      raise_to(c, "ErrClass(#{r})", "#{r}.v", "ErrHeap(#{r}, #{heap()})", MapSet.new([r]))
    end
  end

  defp propagate(_ctx, r, _),
    do: {"GlaRaise(#{r}, #{heap()}, #{loc()})", MapSet.new([r])}

  defp raise_to(c, class, reason, heap, fv) do
    {"#{c.name}(#{Enum.join(["self" | c.caps] ++ [heap, "<<#{class}, #{reason}>>"], ", ")})",
     MapSet.union(fv, MapSet.new(c.caps))}
  end

  defp fun_tail, do: {:small, fn {v, fv} -> {"OkH(#{v}, #{heap()})", fv} end}

  defp unsup(what, %{mode: :guard}), do: throw({:gla_unsupported, what})

  defp unsup(what, ctx) do
    st = Process.get(:gla_state)
    id = length(st.diags) + 1

    diag = %{
      id: id,
      what: what,
      loc: Process.get(:gla_loc),
      stack: for({m, f, a} <- ctx.stack, do: "#{inspect(m)}.#{f}/#{a}")
    }

    Process.put(:gla_state, %{st | diags: [diag | st.diags]})

    if ctx.mode == :fun,
      do: {"Err(Unsupported(#{id}))", no_fv()},
      else: {"OUnsup(#{id}, #{loc()})", no_fv()}
  end

  defp reify({:small, _} = k), do: k
  defp reify({:big, _} = k), do: same_k(elem(join_point(k), 0), k)

  # The continuation as an operator, and the variables it takes along.
  defp join_point({_, fun}) do
    name = fresh("J")
    r = fresh("x")
    {body, fv} = with_heap("h", fn -> fun.({r, MapSet.new([r])}) end)
    params = fv |> MapSet.delete(r) |> Enum.sort()

    add_def(
      name,
      "#{name}(#{Enum.join(["self" | params] ++ ["h", r], ", ")}) ==\n#{indent(body)}"
    )

    {{:small,
      fn {v, vfv} ->
        {"#{name}(#{Enum.join(["self" | params] ++ [heap(), v], ", ")})",
         MapSet.union(MapSet.new(params), vfv)}
      end}, params}
  end

  # ---------------------------------------------------------------------
  # Expressions

  defp comp_apply_local(node, op, env, ctx, k) do
    # (a name that the environment has is that of a closure: comp_fun)
    with :var <- :cerl.type(op),
         {f, a} <- :cerl.var_name(op),
         false <- is_map_key(env, {f, a}) do
      comp_list(:cerl.apply_args(node), env, ctx, fn vs ->
        case {env[{:gla_letrec, f, a}], stub(ctx.mod, f, a)} do
          # a function bound by an enclosing letrec
          {{name, caps}, _} ->
            hbif(name, [{"self", no_fv()} | caps ++ vs], ctx, k)

          # ... one with effects, compiled as process code: its last
          # call is a call of the operator, any other goes through a
          # return frame
          {{name, caps, lkid}, _} when ctx.mode == :code ->
            call =
              {"#{name}(#{Enum.join(["self"] ++ Enum.map(caps ++ vs, &elem(&1, 0)) ++ [heap()], ", ")})",
               fvs(caps ++ vs)}

            if kid(k) == lkid,
              do: call,
              else: push_call(call, ctx, k, "a local loop")

          {{_, _, _}, _} ->
            unsup("a local loop with effects called inside a closure", ctx)

          # a function of the module; one that calls a closure it is
          # given runs as process code when that closure has effects
          {nil, nil} ->
            mfa = {ctx.mod, f, a}

            case hof_plan(mfa, :cerl.apply_args(node), env, ctx) do
              :normal ->
                inline(ctx.mod, f, a, vs, ctx, k)

              # (Already process code for its closure: a call of
              # the function's own loop stays its last call. Through
              # a frame, a loop over a stream of tasks needed a
              # stack as deep as the input is long.)
              :force ->
                if Map.get(ctx, :hof) == true and kid(k) != nil and recursive?(mfa),
                  do: inline(ctx.mod, f, a, vs, ctx, k),
                  else: hof_call(mfa, vs, ctx, k)

              {:dynamic, at} ->
                here = Process.get(:gla_loc)

                with_names(vs, [], fn vs ->
                  k = reify(k)
                  {forced, ffv} = hof_call(mfa, vs, ctx, k)
                  Process.put(:gla_loc, here)
                  {plain, pfv} = inline(ctx.mod, f, a, vs, nohof(ctx, mfa), k)

                  test =
                    Enum.map_join(at, " \\/ ", &"MayProcFun(#{elem(Enum.at(vs, &1), 0)})")

                  {"IF #{test}\nTHEN #{forced}\nELSE #{plain}", MapSet.union(ffv, pfv)}
                end)
            end

          {nil, target} ->
            stubbed(target, {ctx.mod, f, a}, vs, ctx, k)
        end
      end)
    else
      _ ->
        comp_list([op | :cerl.apply_args(node)], env, ctx, fn [f | args] ->
          apply_closure(f, {"<<" <> codes(args) <> ">>", fvs(args)}, ctx, k)
        end)
    end
  end

  # GLA_PROF: counts per source function. {:nodes, mfa}: Core Erlang nodes
  # compiled with the function on top of the stack; {:inline, mfa}: times
  # its body was written out at a call; {:bytes, mfa}: the text those
  # copies came to, each with everything that follows it in its step.
  defp prof(key, n \\ 1) do
    case Process.get(:gla_prof) do
      nil -> :ok
      prof -> Process.put(:gla_prof, Map.update(prof, key, n, &(&1 + n)))
    end
  end

  defp comp(node, env, ctx, {_, kf} = k) do
    prof({:nodes, List.first(ctx.stack)})
    set_loc(node)

    case :cerl.type(node) do
      :literal ->
        value = :cerl.concrete(node)

        case code_literal(value) do
          {:ok, code} ->
            kf.({code, no_fv()})

          # &Mod.fun/arity: a closure that makes the call
          :error when is_function(value) ->
            if :erlang.fun_info(value, :type) == {:type, :external} do
              {:module, m} = :erlang.fun_info(value, :module)
              {:name, f} = :erlang.fun_info(value, :name)
              {:arity, a} = :erlang.fun_info(value, :arity)
              kf.(remote_fun(m, f, a, ctx))
            else
              unsup("a closure in a literal", ctx)
            end

          # a literal with &Mod.fun/arity somewhere inside: built from
          # its parts, so that the capture becomes the closure it is
          :error ->
            case unfold_literal(value) do
              {:ok, tree} ->
                comp(tree, env, ctx, k)

              :error when is_float(value) ->
                unsup(@no_floats, ctx)

              :error ->
                why =
                  if is_bitstring(value) and not is_binary(value),
                    do: " (a bitstring that is not whole bytes: the model's binaries are bytes)",
                    else: ""

                unsup("literal #{inspect(value, limit: 5)}#{why}", ctx)
            end
        end

      :var ->
        case {Map.fetch(env, :cerl.var_name(node)), :cerl.var_name(node)} do
          {{:ok, v}, _} -> kf.(v)
          # a local function used as a value: &name/arity
          {:error, {f, a}} when is_atom(f) and is_integer(a) -> kf.(local_fun(ctx.mod, f, a))
          {:error, name} -> unsup("reference to #{inspect(name)}", ctx)
        end

      :fun ->
        kf.(comp_fun(node, env, ctx))

      :tuple ->
        comp_list(:cerl.tuple_es(node), env, ctx, fn vs ->
          kf.({"TTup(<<" <> codes(vs) <> ">>)", fvs(vs)})
        end)

      :cons ->
        comp_list([:cerl.cons_hd(node), :cerl.cons_tl(node)], env, ctx, fn vs ->
          bif("BifCons", vs, ctx, k)
        end)

      :let ->
        vars = :cerl.let_vars(node)

        comp_values(:cerl.let_arg(node), length(vars), env, ctx, fn vs ->
          if length(vs) == length(vars) do
            bind_all(vars, vs, env, fn env2 ->
              comp(:cerl.let_body(node), remember_fun(env2, vars, :cerl.let_arg(node)), ctx, k)
            end)
          else
            unsup("let with mismatched values", ctx)
          end
        end)

      :seq ->
        comp(
          :cerl.seq_arg(node),
          env,
          ctx,
          big(fn _ -> comp(:cerl.seq_body(node), env, ctx, k) end)
        )

      :case ->
        comp_case(node, env, ctx, k)

      :call ->
        comp_call(node, env, ctx, k)

      :apply ->
        op = :cerl.apply_op(node)

        with :var <- :cerl.type(op),
             {f, a} <- :cerl.var_name(op),
             # (a library module calling a function of its own that the
             # model has another version of: URI.merge/2 calls parse/1)
             true <-
               is_map_key(@prelude, {ctx.mod, f, a}) and not source_stream?({ctx.mod, f, a}) and
                 env[{:gla_letrec, f, a}] == nil and
                 stub(ctx.mod, f, a) == nil do
          comp_call(
            inner_call(ctx.mod, f, :cerl.apply_args(node)),
            env,
            ctx,
            k
          )
        else
          _ -> comp_apply_local(node, op, env, ctx, k)
        end

      :primop ->
        # in a receive: the kernel has taken the message from the mailbox
        cond do
          primop?(node, :remove_message) ->
            kf.({"TAtom(\"ok\")", no_fv()})

          # The frames retained by the failing operation.
          primop?(node, :build_stacktrace) ->
            comp_list(:cerl.primop_args(node), env, ctx, fn [{tc, fv}] ->
              kf.({"Elem(#{tc}, 3)", fv})
            end)

          # raise again what a handler caught; the class travels with the
          # value the handler got in place of the trace
          primop?(node, :raise) ->
            comp_list(:cerl.primop_args(node), env, ctx, fn [{tc, tfv}, reason] ->
              {raw, fv} = reason

              on_err(
                ctx,
                {"WithTrace(#{raw}, Elem(#{tc}, 3))", MapSet.union(fv, tfv)},
                {"TraceClass(#{tc})", tfv}
              )
            end)

          primop?(node, :raw_raise) ->
            comp_list(:cerl.primop_args(node), env, ctx, fn [class, {reason, rf}, {trace, tf}] ->
              on_err(ctx, {"WithTrace(#{reason}, #{trace})", MapSet.union(rf, tf)}, class)
            end)

          # the binary a comprehension collects into (`for <<c <- s>>,
          # into: ""`): empty; the size is a hint for the allocator
          primop?(node, :bs_init_writable) ->
            kf.({"TBin(<<>>)", no_fv()})

          true ->
            comp_primop(node, env, ctx)
        end

      :map ->
        comp_map(node, env, ctx, k)

      :binary ->
        comp_binary(node, env, ctx, k)

      :try ->
        comp_try(node, env, ctx, k)

      # <A, B> as the value of a branch: a sequence, taken apart by the let
      # it is bound in
      :values ->
        comp_list(:cerl.values_es(node), env, ctx, fn vs ->
          kf.({"<<" <> codes(vs) <> ">>", fvs(vs)})
        end)

      # `catch Expr` (the old form): a try that turns a throw into its
      # value and an exit or an error into {'EXIT', Reason}
      :catch ->
        v = :cerl.c_var(:gla_catch_v)
        c = :cerl.c_var(:gla_catch_c)
        r = :cerl.c_var(:gla_catch_r)
        t = :cerl.c_var(:gla_catch_t)
        exit = :cerl.c_tuple([:cerl.c_atom(:EXIT), r])
        # (the stack trace of an error is not modelled: an empty list)
        error = :cerl.c_tuple([:cerl.c_atom(:EXIT), :cerl.c_tuple([r, :cerl.c_nil()])])

        handler =
          :cerl.c_case(c, [
            :cerl.c_clause([:cerl.c_atom(:throw)], r),
            :cerl.c_clause([:cerl.c_atom(:exit)], exit),
            :cerl.c_clause([:cerl.c_var(:gla_catch_other)], error)
          ])

        comp_try(:cerl.c_try(:cerl.catch_body(node), [v], v, [c, r, t], handler), env, ctx, k)

      :letrec ->
        case receive_shape(node) do
          {:ok, shape} when ctx.mode == :code ->
            comp_receive(node, shape, env, ctx, k)

          {:ok, _shape} ->
            unsup("receive inside a closure or a recursive function", ctx)

          :error ->
            case named_fun_shape(node) do
              {name, fun} -> kf.(comp_fun(fun, env, ctx, name))
              nil -> comp_letrec(node, env, ctx, k)
            end
        end

      other ->
        unsup("#{other} expression", ctx)
    end
  end

  # ---------------------------------------------------------------------
  # receive
  #
  # Core Erlang spells a receive out as a loop over the mailbox:
  #
  #     letrec recv() =
  #       let <more, msg> = primop recv_peek_message()
  #       in case more of
  #            true  -> case msg of
  #                       pattern when guard -> do primop remove_message() body
  #                       ...
  #                       other -> do primop recv_next() recv()
  #                     end
  #            false -> let <timed_out> = primop recv_wait_timeout(timeout)
  #                     in case timed_out of true -> after_body; false -> recv() end
  #          end
  #     in recv()
  #
  # The model does not run that loop. The process waits (ORecv); the kernel
  # finds the oldest message that some clause accepts, using a predicate
  # generated from the patterns and guards, and resumes the continuation
  # with it, or with the timeout.

  defp receive_shape(node) do
    with [{name, fun}] <- :cerl.letrec_defs(node),
         [] <- :cerl.fun_vars(fun),
         true <- applies?(:cerl.letrec_body(node), name),
         peek = :cerl.fun_body(fun),
         :let <- :cerl.type(peek),
         [_more, msg] <- :cerl.let_vars(peek),
         true <- primop?(:cerl.let_arg(peek), :recv_peek_message),
         outer = :cerl.let_body(peek),
         :case <- :cerl.type(outer),
         [on_message, on_empty] <- :cerl.case_clauses(outer),
         wait = :cerl.clause_body(on_empty),
         :let <- :cerl.type(wait),
         true <- primop?(:cerl.let_arg(wait), :recv_wait_timeout),
         [timeout] <- :cerl.primop_args(:cerl.let_arg(wait)),
         timed = :cerl.let_body(wait),
         :case <- :cerl.type(timed),
         [on_timeout | _] <- :cerl.case_clauses(timed) do
      {:ok,
       %{
         msg: msg,
         origin: :cerl.let_arg(peek),
         taken: :cerl.clause_body(on_message),
         timeout: timeout,
         after_body: :cerl.clause_body(on_timeout)
       }}
    else
      _ -> empty_receive_shape(node)
    end
  end

  # `receive do after t -> body end`, with no clause: there is no look
  # into the mailbox, only the wait.
  #
  #     letrec recv() = let <timed_out> = primop recv_wait_timeout(timeout)
  #                     in case timed_out of true -> body; false -> recv() end
  #
  # It is given the shape above with one clause that takes no message.
  defp empty_receive_shape(node) do
    with [{name, fun}] <- :cerl.letrec_defs(node),
         [] <- :cerl.fun_vars(fun),
         true <- applies?(:cerl.letrec_body(node), name),
         wait = :cerl.fun_body(fun),
         :let <- :cerl.type(wait),
         true <- primop?(:cerl.let_arg(wait), :recv_wait_timeout),
         [timeout] <- :cerl.primop_args(:cerl.let_arg(wait)),
         timed = :cerl.let_body(wait),
         :case <- :cerl.type(timed),
         [on_timeout | _] <- :cerl.case_clauses(timed) do
      msg = :cerl.c_var(:gla_no_message)

      skip =
        :cerl.c_seq(
          :cerl.c_primop(:cerl.c_atom(:recv_next), []),
          :cerl.c_apply(name, [])
        )

      {:ok,
       %{
         msg: msg,
         origin: :cerl.let_arg(wait),
         taken: :cerl.c_case(msg, [:cerl.c_clause([:cerl.c_var(:gla_any)], skip)]),
         timeout: timeout,
         after_body: :cerl.clause_body(on_timeout)
       }}
    else
      _ -> :error
    end
  end

  defp applies?(node, name) do
    :cerl.type(node) == :apply and :cerl.type(:cerl.apply_op(node)) == :var and
      :cerl.var_name(:cerl.apply_op(node)) == :cerl.var_name(name)
  end

  defp primop?(node, name),
    do: :cerl.type(node) == :primop and :cerl.concrete(:cerl.primop_name(node)) == name

  # "Does some clause accept the message?" as a case with the bodies
  # replaced by true, and false for everything else.
  defp accepts(%{msg: msg, taken: taken}) do
    yes = :cerl.c_atom(true)
    no = :cerl.c_atom(false)

    if :cerl.type(taken) == :case and :cerl.type(:cerl.case_arg(taken)) == :var and
         :cerl.var_name(:cerl.case_arg(taken)) == :cerl.var_name(msg) do
      clauses =
        for clause <- :cerl.case_clauses(taken) do
          body = :cerl.clause_body(clause)

          skipped? =
            :cerl.type(body) == :seq and primop?(:cerl.seq_arg(body), :recv_next)

          :cerl.c_clause(
            :cerl.clause_pats(clause),
            :cerl.clause_guard(clause),
            if(skipped?, do: no, else: yes)
          )
        end

      :cerl.c_case(msg, clauses)
    else
      # `receive do m -> ... end`: every message is accepted
      yes
    end
  end

  # A receive that takes no message: one with no clause, and the sleep of
  # GlaPlus.Prelude, whose one clause is for an atom that nothing sends.
  # A process that waits in one goes on when its time has come and for no
  # other reason (see GlaAsleep in the kernel).
  defp takes_nothing?(%{msg: msg, taken: taken}) do
    :cerl.type(taken) == :case and :cerl.type(:cerl.case_arg(taken)) == :var and
      :cerl.var_name(:cerl.case_arg(taken)) == :cerl.var_name(msg) and
      Enum.all?(:cerl.case_clauses(taken), fn clause ->
        body = :cerl.clause_body(clause)

        (:cerl.type(body) == :seq and primop?(:cerl.seq_arg(body), :recv_next)) or
          match?(
            [{:c_literal, _, :gla_never_sent_to_a_sleeper}],
            :cerl.clause_pats(clause)
          )
      end)
  end

  defp comp_receive(node, shape, env, ctx, k) do
    here = Process.get(:gla_loc)
    here_code = loc()
    k = reify(k)
    msg_name = :cerl.var_name(shape.msg)

    comp(
      shape.timeout,
      env,
      ctx,
      {:small,
       fn {tc, tfv} ->
         name = fresh("S")
         test = fresh("M")
         r = fresh("x")
         heap_now = heap()

         # the predicate the kernel applies to each queued message
         {{pred, pfv}, untranslated} =
           with_heap("h", fn ->
             diags = Process.get(:gla_state).diags

             code =
               comp(
                 accepts(shape),
                 # (a variable of the predicate: a guard with `or` goes on in
                 # a definition of its own, which is then given the message)
                 Map.put(env, msg_name, {"gla_m", MapSet.new(["gla_m"])}),
                 %{ctx | mode: :fun},
                 fun_tail()
               )

             {code, Enum.drop(Process.get(:gla_state).diags, -length(diags))}
           end)

         # (what stops the check when the predicate cannot say: see GlaRecvErr)
         why =
           case List.last(untranslated) do
             nil -> "a receive clause that cannot be evaluated"
             %{what: what} -> "a receive clause that cannot be translated: #{what}"
           end
           # (GlaPlus.TLC.Output reads the text up to a quote)
           |> String.replace(~r/["\\\s]+/, &if(&1 =~ "\"", do: "'", else: " "))

         # the continuation: resumed with {'$msg', message} or '$timeout'
         {body, bfv} =
           with_heap("h", fn ->
             Process.put(:gla_loc, here)

             {message_site, after_site} =
               if covering?(ctx),
                 do: GlaPlus.Coverage.receive_sites(node, shape, tc),
                 else: {nil, nil}

             {mc, mfv} =
               branch_body(
                 message_site,
                 shape.taken,
                 Map.put(env, msg_name, {"Elem(#{r}, 2)", MapSet.new([r])}),
                 ctx,
                 k
               )

             Process.put(:gla_loc, here)

             {ac, afv} = branch_body(after_site, shape.after_body, env, ctx, k)

             # A time that is no timeout (a negative number, an atom) is
             # the error timeout_value, when no message is there to take.
             {ac, afv} =
               if tc == "TAtom(\"infinity\")" or tc =~ ~r/^TInt\(\d+\)$/ do
                 {ac, afv}
               else
                 {ec, efv} = on_err(ctx, {"TAtom(\"timeout_value\")", no_fv()})

                 {"(IF TimeoutOk(#{tc}) THEN #{ac} ELSE #{ec})",
                  afv |> MapSet.union(efv) |> MapSet.union(tfv)}
               end

             {"IF #{r} = TAtom(\"$timeout\")\nTHEN #{ac}\nELSE #{mc}", MapSet.union(mfv, afv)}
           end)

         Process.put(:gla_loc, here)

         env_vars =
           bfv |> MapSet.union(pfv) |> MapSet.delete(r) |> MapSet.delete("gla_m") |> Enum.sort()

         add_segment(name, env_vars, r, body, "continues after receive at #{here}")

         lets =
           if env_vars == [],
             do: "",
             else: "LET " <> Enum.map_join(env_vars, "\n    ", &"#{&1} == e.#{&1}") <> "\nIN\n"

         add_def(
           test,
           "\\* does the receive at #{here} accept the message gla_m?\n" <>
             "#{test}(self, e, gla_m, h) ==\n" <>
             indent(
               lets <>
                 "\\E gla_r \\in {#{pred}} : IF gla_r.ok THEN gla_r.v = True ELSE GlaRecvErr(gla_r.v, #{str("GLA_UNSUPPORTED #{why} (#{here})")})"
             )
         )

         update(&%{&1 | receives: [{name, test} | &1.receives]})

         if takes_nothing?(shape),
           do: update(&%{&1 | sleep_segs: [name | &1.sleep_segs]})

         env_code =
           if env_vars == [],
             do: "<<>>",
             else: "[" <> Enum.map_join(env_vars, ", ", &"#{&1} |-> #{&1}") <> "]"

         {"ORecv(#{tc}, #{str(name)}, #{env_code}, #{heap_now}, #{here_code})",
          MapSet.union(MapSet.new(env_vars), tfv)}
       end}
    )
  end

  @doc """
  Whether every segment of a `<<...>>` expression or pattern is one the
  compiler handles: whole bytes (integers of 8, 16, ... bits, unsigned,
  the first byte the highest), binaries, UTF-8 code points.
  """
  def bytes_binary?(node), do: :other not in segments(node)

  # The segments of a binary. Integer fields that are not whole bytes by
  # themselves (<<flag::1, len::15>>) are taken together, a run of them
  # that fills whole bytes: {:bits, [{value, bits}], bytes}.
  defp segments(node) do
    {done, open} =
      Enum.reduce(:cerl.binary_segments(node), {[], []}, fn seg, {done, open} ->
        case {bit_field(seg), open, segment(seg)} do
          # inside a run, or a field that starts one
          {{val, bits}, open, kind} when open != [] or kind == :other ->
            open = [{val, bits} | open]
            total = open |> Enum.map(&elem(&1, 1)) |> Enum.sum()

            if rem(total, 8) == 0,
              do: {[{:bits, Enum.reverse(open), div(total, 8)} | done], []},
              else: {done, open}

          {_, [], kind} ->
            {[kind | done], []}

          # something that is not such a field in the middle of a byte
          {nil, _open, _kind} ->
            {[:other | done], []}
        end
      end)

    Enum.reverse(if open == [], do: done, else: [:other | done])
  end

  # an unsigned big-endian integer field with a size that is written out
  defp bit_field(seg) do
    size = :cerl.bitstr_size(seg)
    flags = :cerl.concrete(:cerl.bitstr_flags(seg))

    if :cerl.concrete(:cerl.bitstr_type(seg)) == :integer and :cerl.is_literal(size) and
         is_integer(:cerl.concrete(size)) and :little not in flags and :native not in flags and
         :signed not in flags do
      {:cerl.bitstr_val(seg), :cerl.concrete(size) * :cerl.concrete(:cerl.bitstr_unit(seg))}
    end
  end

  # What a segment is:
  #   {:int, value, size}    an integer of `size` bytes
  #   {:bin, value, size}    a binary of `size` bytes, or :all, or
  #                          {:all, unit}: all, a multiple of `unit` bits
  #   {:utf8, value}         a code point
  #   {:intx, value, size, little?, signed?}   a little-endian or signed integer
  # `size` is a number of bytes or a Core Erlang expression for it.
  defp segment(seg) do
    val = :cerl.bitstr_val(seg)
    size = :cerl.bitstr_size(seg)
    type = :cerl.concrete(:cerl.bitstr_type(seg))
    unit = :cerl.concrete(:cerl.bitstr_unit(seg))
    flags = :cerl.concrete(:cerl.bitstr_flags(seg))
    plain? = :little not in flags and :native not in flags and :signed not in flags
    lit = if :cerl.is_literal(size), do: :cerl.concrete(size)

    bytes =
      cond do
        is_integer(lit) and rem(lit * unit, 8) == 0 -> div(lit * unit, 8)
        lit == nil and unit == 8 -> size
        true -> nil
      end

    cond do
      type == :integer and plain? and bytes != nil ->
        {:int, val, bytes}

      type == :integer and :native not in flags and is_integer(bytes) ->
        {:intx, val, bytes, :little in flags, :signed in flags}

      # (the rest as a bitstring is the rest as a binary: there are only
      # whole bytes. It has to be a multiple of the unit, which whole bytes
      # are of 1, 2, 4 and 8.)
      type in [:binary, :bitstring] and lit == :all ->
        {:bin, val, if(rem(8, unit) == 0, do: :all, else: {:all, unit})}

      type == :binary and bytes != nil ->
        {:bin, val, bytes}

      type == :utf8 ->
        {:utf8, val}

      true ->
        :other
    end
  end

  # <<...>> that builds a binary: whole bytes, binaries, code points.
  # Literal bytes are joined into literal binaries; every other segment
  # becomes a binary by an operator, and the parts are concatenated.
  defp comp_binary(node, env, ctx, k) do
    parts =
      Enum.map(segments(node), fn kind ->
        case kind do
          {:int, val, n} when is_integer(n) ->
            if :cerl.is_literal(val) and is_integer(:cerl.concrete(val)) and
                 :cerl.concrete(val) >= 0,
               do: {:bytes, :erlang.binary_to_list(<<:cerl.concrete(val)::size(n * 8)>>)},
               else: {:int, val, n}

          other ->
            other
        end
      end)

    chunks =
      parts
      |> Enum.chunk_by(&match?({:bytes, _}, &1))
      |> Enum.flat_map(fn
        [{:bytes, _} | _] = runs ->
          [{:text, :erlang.list_to_binary(Enum.map(runs, &elem(&1, 1)))}]

        others ->
          others
      end)

    if :other in chunks do
      unsup(
        "binary construction with a segment that is not an integer, a binary or a code point, or that does not end at a whole byte (floats, bitstrings)",
        ctx
      )
    else
      comp_parts(chunks, env, ctx, [], k)
    end
  end

  defp comp_parts([], _env, ctx, acc, k) do
    items = Enum.reverse(acc)
    bif("BinCat", [{"<<" <> codes(items) <> ">>", fvs(items)}], ctx, k)
  end

  defp comp_parts([part | rest], env, ctx, acc, k) do
    next = fn v -> comp_parts(rest, env, ctx, [v | acc], k) end

    size = fn n, fun ->
      if is_integer(n), do: fun.({"TInt(#{n})", no_fv()}), else: comp(n, env, ctx, big(fun))
    end

    case part do
      {:text, t} ->
        next.({elem(lit(t), 1), no_fv()})

      {:bin, val, :all} ->
        comp(val, env, ctx, big(next))

      {:bin, val, {:all, unit}} ->
        comp(
          val,
          env,
          ctx,
          big(fn v ->
            with_names([v], [], fn [{vc, vfv} = v] ->
              {ok, fv} = next.(v)
              {bad, bad_fv} = on_err(ctx, {"TAtom(\"badarg\")", no_fv()})

              {"IF Is(#{vc}, \"b\") /\\ (8 * Len(#{vc}.b)) % #{unit} # 0\nTHEN #{bad}\nELSE #{ok}",
               vfv |> MapSet.union(fv) |> MapSet.union(bad_fv)}
            end)
          end)
        )

      {:bin, val, n} ->
        comp(
          val,
          env,
          ctx,
          big(fn v -> size.(n, fn sz -> bif("BinTake", [v, sz], ctx, big(next)) end) end)
        )

      {:int, val, n} ->
        comp(
          val,
          env,
          ctx,
          big(fn v -> size.(n, fn sz -> bif("BinOfInt", [v, sz], ctx, big(next)) end) end)
        )

      {:utf8, val} ->
        comp(val, env, ctx, big(fn v -> bif("BinOfUtf8", [v], ctx, big(next)) end))

      {:intx, val, n, little, _signed} ->
        comp(
          val,
          env,
          ctx,
          big(fn v ->
            bif(
              "BinOfIntX",
              [v, {"#{n}", no_fv()}, {if(little, do: "TRUE", else: "FALSE"), no_fv()}],
              ctx,
              big(next)
            )
          end)
        )

      {:bits, fields, _bytes} ->
        comp_list(Enum.map(fields, &elem(&1, 0)), env, ctx, fn vs ->
          sizes = Enum.map_join(fields, ", ", &to_string(elem(&1, 1)))

          bif(
            "BinOfBits",
            [{"<<" <> codes(vs) <> ">>", fvs(vs)}, {"<<#{sizes}>>", no_fv()}],
            ctx,
            big(next)
          )
        end)
    end
  end

  # A binary pattern: the segments in order, each at the place the ones
  # before it end. Conditions come before what they guard.
  defp match_binary(pat, v, env) do
    {conds, binds, env, off, rest?, _local} =
      Enum.reduce(segments(pat), {["IsBin(#{v})"], [], env, "0", false, %{}}, fn seg,
                                                                                 {cs, bs, e, off,
                                                                                  _rest?, local} ->
        size_code = fn
          n when is_integer(n) ->
            "#{n}"

          node ->
            name = if :cerl.type(node) == :var, do: :cerl.var_name(node)

            cond do
              is_map_key(local, name) ->
                "#{local[name]}.i"

              name != nil and is_map_key(e, name) ->
                {code, fv} = e[name]

                Process.put(
                  :gla_pattern_fv,
                  MapSet.to_list(fv) ++ Process.get(:gla_pattern_fv, [])
                )

                "(IF Is(#{code}, \"i\") THEN #{code}.i ELSE -1)"

              true ->
                throw({:gla_unsupported, "binary pattern with a computed size"})
            end
        end

        bind = fn val, expr ->
          {cs2, bs2, e2} = match(val, expr, e)
          name = if :cerl.type(val) == :var, do: :cerl.var_name(val)
          {cs2, bs2, e2, if(name, do: Map.put(local, name, expr), else: local)}
        end

        case seg do
          {:intx, val, n, little, signed} ->
            {cs2, bs2, e2, local} =
              bind.(
                val,
                "BinIntX(#{v}, #{off}, #{n}, #{if little, do: "TRUE", else: "FALSE"}, #{if signed, do: "TRUE", else: "FALSE"})"
              )

            {cs ++ ["BinHas(#{v}, #{off}, #{n})"] ++ cs2, bs ++ bs2, e2, "(#{off} + #{n})", false,
             local}

          # fields of bits: each is cut out of the bytes of the run
          {:bits, fields, n} ->
            start = {cs ++ ["BinHas(#{v}, #{off}, #{n})"], bs, e, local, 0}

            {cs3, bs3, e3, local3, _} =
              Enum.reduce(fields, start, fn {val, bits}, {cs, bs, e, local, used} ->
                expr = "BinBits(#{v}, #{off}, #{n}, #{8 * n - used - bits}, #{bits})"
                {cs2, bs2, e2} = match(val, expr, e)
                name = if :cerl.type(val) == :var, do: :cerl.var_name(val)
                local = if name, do: Map.put(local, name, expr), else: local
                {cs ++ cs2, bs ++ bs2, e2, local, used + bits}
              end)

            {cs3, bs3, e3, "(#{off} + #{n})", false, local3}

          {:int, val, n} ->
            nb = size_code.(n)

            if :cerl.is_literal(val) and is_integer(n) do
              bytes = :erlang.binary_to_list(<<:cerl.concrete(val)::size(n * 8)>>)

              {cs ++ ["BinIs(#{v}, #{off}, <<#{Enum.join(bytes, ", ")}>>)"], bs, e,
               "(#{off} + #{n})", false, local}
            else
              {cs2, bs2, e2, local} = bind.(val, "BinInt(#{v}, #{off}, #{nb})")

              {cs ++ ["BinHas(#{v}, #{off}, #{nb})"] ++ cs2, bs ++ bs2, e2, "(#{off} + #{nb})",
               false, local}
            end

          {:bin, val, :all} ->
            {cs2, bs2, e2, local} = bind.(val, "BinRest(#{v}, #{off})")
            {cs ++ cs2, bs ++ bs2, e2, off, true, local}

          {:bin, val, {:all, unit}} ->
            {cs2, bs2, e2, local} = bind.(val, "BinRest(#{v}, #{off})")

            {cs ++ ["(8 * (Len(#{v}.b) - #{off})) % #{unit} = 0"] ++ cs2, bs ++ bs2, e2, off,
             true, local}

          {:bin, val, n} ->
            nb = size_code.(n)
            {cs2, bs2, e2, local} = bind.(val, "BinSub(#{v}, #{off}, #{nb})")

            {cs ++ ["BinHas(#{v}, #{off}, #{nb})"] ++ cs2, bs ++ bs2, e2, "(#{off} + #{nb})",
             false, local}

          {:utf8, val} ->
            if :cerl.is_literal(val) do
              bytes = :erlang.binary_to_list(<<:cerl.concrete(val)::utf8>>)

              {cs ++ ["BinIs(#{v}, #{off}, <<#{Enum.join(bytes, ", ")}>>)"], bs, e,
               "(#{off} + #{length(bytes)})", false, local}
            else
              {cs2, bs2, e2, local} = bind.(val, "Utf8Val(#{v}, #{off})")

              {cs ++ ["Utf8Ok(#{v}, #{off})"] ++ cs2, bs ++ bs2, e2, "GlaUtf8End(#{v}, #{off})",
               false, local}
            end

          :other ->
            throw(
              {:gla_unsupported,
               "binary pattern with a segment that is not whole bytes, a binary or a code point"}
            )
        end
      end)

    {conds ++ if(rest?, do: [], else: ["Len(#{v}.b) = #{off}"]), binds, env}
  end

  # Erlang's `fun G(N) -> ... G(N - 1) ... end`: a closure that has its own
  # name inside. (letrec 'G'/1 = fun ... in 'G'/1. The name hides the
  # function of the module that is called the same.)
  defp named_fun_shape(node) do
    with [{name, fun}] <- :cerl.letrec_defs(node),
         body = :cerl.letrec_body(node),
         :var <- :cerl.type(body),
         true <- :cerl.var_name(body) == :cerl.var_name(name) do
      {:cerl.var_name(name), fun}
    else
      _ -> nil
    end
  end

  defp comp_letrec(node, env, ctx, k) do
    defs = :cerl.letrec_defs(node)

    free =
      defs
      |> Enum.flat_map(fn {_, fun} -> :cerl_trees.free_variables(fun) end)
      |> Enum.uniq()
      |> Enum.filter(&(is_map_key(env, &1) and not match?({:gla_letrec, _, _}, &1)))
      |> Enum.sort_by(&inspect/1)

    outer = env |> Map.keys() |> Enum.filter(&match?({:gla_letrec, _, _}, &1))
    cap_params = for _ <- free, do: fresh("x")
    names = Map.new(defs, fn {var, _} -> {:cerl.var_name(var), fresh("R")} end)

    # inside the operators the captured variables are parameters
    inner =
      Map.new(Enum.zip(free, cap_params), fn {n, x} -> {n, {x, MapSet.new([x])}} end)
      |> Map.merge(
        Map.new(names, fn {{f, a}, name} ->
          {{:gla_letrec, f, a}, {name, Enum.map(cap_params, &{&1, MapSet.new([&1])})}}
        end)
      )

    # In process code a local loop with effects (an Erlang comprehension
    # that sends, a `for` that calls a closure) is process code itself.
    proc? =
      ctx.mode == :code and
        Enum.any?(defs, fn {_, fun} ->
          stepful?(:cerl.fun_body(fun), ctx.mod) or calls_closure?(:cerl.fun_body(fun), ctx.mod)
        end)

    lkid = if proc?, do: fresh("K")

    inner =
      if proc?,
        do:
          Map.new(inner, fn
            {{:gla_letrec, _, _} = key, {name, caps}} -> {key, {name, caps, lkid}}
            other -> other
          end),
        else: inner

    if outer != [] do
      unsup("a letrec inside another letrec", ctx)
    else
      here = Process.get(:gla_loc)

      for {var, fun} <- defs do
        {f, a} = :cerl.var_name(var)
        params = for _ <- 1..a//1, do: fresh("x")

        {body, _} =
          with_heap("h", fn ->
            if proc? do
              {_, kf} = k = tail_k(lkid)
              Process.put(:gla_kids, Map.put(Process.get(:gla_kids, %{}), kf, lkid))

              comp(
                :cerl.fun_body(fun),
                Map.merge(inner, bind_params(:cerl.fun_vars(fun), params)),
                proc_ctx(ctx),
                k
              )
            else
              comp(
                :cerl.fun_body(fun),
                Map.merge(inner, bind_params(:cerl.fun_vars(fun), params)),
                %{ctx | mode: :fun, rec: true},
                fun_tail()
              )
            end
          end)

        add_def(
          names[{f, a}],
          length(cap_params) + a + 2,
          "\\* local function #{f}/#{a} at #{here}\n#{names[{f, a}]}(#{Enum.join(["self" | cap_params] ++ params ++ ["h"], ", ")}) ==\n#{indent(body)}"
        )
      end

      Process.put(:gla_loc, here)
      caps = Enum.map(free, &Map.fetch!(env, &1))

      env2 =
        Enum.reduce(names, env, fn {{f, a}, name}, acc ->
          Map.put(acc, {:gla_letrec, f, a}, if(proc?, do: {name, caps, lkid}, else: {name, caps}))
        end)

      comp(:cerl.letrec_body(node), env2, ctx, k)
    end
  end

  # try Arg of Vars -> Body catch Class, Reason, Trace -> Handler.
  #
  # In process code see comp_try_steps. Elsewhere (a closure, a recursive
  # function without effects, a guard) the protected part is compiled as
  # code without effects, which evaluates to a value and a heap or to an
  # error with class, reason and the heap at the raise: a table changed
  # before the raise stays changed. The model's own stops (integer bound,
  # unsupported code) are never caught.
  defp comp_try(node, env, ctx, k) do
    arg = :cerl.try_arg(node)
    vars = :cerl.try_vars(node)
    evars = :cerl.try_evars(node)

    cond do
      length(vars) != 1 or length(evars) not in [2, 3] ->
        unsup("try expression of an unusual shape", ctx)

      # As process code: the protected part is cut into steps like any
      # other code, and wherever it can raise, the handler is what follows.
      # (Always: whether a closure called there has effects is only
      # known when it is called.)
      ctx.mode == :code ->
        comp_try_steps(node, env, ctx, k)

      effectful?(arg, ctx.mod, MapSet.new()) ->
        unsup(
          "try around code with effects inside a closure or a recursive function",
          ctx
        )

      # inside a closure or a recursive function: one expression
      true ->
        k = reify(k)
        r = fresh("x")
        rfv = MapSet.new([r])
        {ac, afv} = comp(arg, env, %{ctx | mode: :fun}, fun_tail())

        after_arg = fn values, heap_expr, cont ->
          with_heap(heap_expr, fn -> cont.(values) end)
        end

        {bc, bfv} =
          after_arg.([{"#{r}.v", rfv}], "#{r}.h", fn values ->
            bind_all(vars, values, env, fn env2 ->
              comp(:cerl.try_body(node), env2, ctx, k)
            end)
          end)

        caught =
          Enum.take(
            [{"ErrClass(#{r})", rfv}, {"RawReason(#{r}.v)", rfv}, {"TraceFor(#{r})", rfv}],
            length(evars)
          )

        # a guard's own try has two: class and reason
        caught = if length(evars) == 2, do: Enum.take(caught, 2), else: caught

        {hc, hfv} =
          after_arg.(caught, "ErrHeap(#{r}, #{heap()})", fn values ->
            bind_all(evars, values, env, fn env2 ->
              comp(:cerl.try_handler(node), env2, ctx, k)
            end)
          end)

        {pc, pfv} = propagate(ctx, r)

        code =
          bind_value(
            r,
            ac,
            "IF #{r}.ok\n     THEN #{bc}\n     ELSE IF Uncatchable(#{r}.v) THEN #{pc}\n     ELSE #{hc}"
          )

        {code,
         [bfv, hfv, pfv] |> Enum.reduce(&MapSet.union/2) |> MapSet.delete(r) |> MapSet.union(afv)}
    end
  end

  # The handler becomes an operator that takes <<class, reason>>. It is
  # called where the protected part raises; an effect in the protected part
  # that the runtime fails (a call to a dead process) gets there through
  # its continuation (see `effect`). The model's own stops pass through.
  defp comp_try_steps(node, env, ctx, k) do
    vars = :cerl.try_vars(node)
    evars = :cerl.try_evars(node)
    k = reify(k)
    here = Process.get(:gla_loc)
    name = fresh("J")
    pair = fresh("x")
    pfv = MapSet.new([pair])
    outer = ctx

    {hbody, hfv} =
      with_heap("h", fn ->
        caught =
          Enum.take(
            [
              {"#{pair}[1]", pfv},
              {"RawReason(#{pair}[2])", pfv},
              {"TraceToken(#{pair}[1], #{pair}[2])", pfv}
            ],
            length(evars)
          )

        {hc, hfv} =
          bind_all(evars, caught, env, fn env2 ->
            comp(:cerl.try_handler(node), env2, outer, k)
          end)

        {pc, ppfv} = on_err(outer, {"#{pair}[2]", pfv}, {"#{pair}[1]", pfv})
        {"IF Uncatchable(#{pair}[2])\nTHEN #{pc}\nELSE #{hc}", MapSet.union(hfv, ppfv)}
      end)

    Process.put(:gla_loc, here)
    caps = hfv |> MapSet.delete(pair) |> Enum.sort()

    add_def(
      name,
      "\\* handler of the try at #{here}\n#{name}(#{Enum.join(["self" | caps] ++ ["h", pair], ", ")}) ==\n#{indent(hbody)}"
    )

    inside = Map.put(ctx, :catch, %{name: name, caps: caps})

    comp(
      :cerl.try_arg(node),
      env,
      inside,
      big(fn v ->
        bind_all(vars, [v], env, fn env2 -> comp(:cerl.try_body(node), env2, ctx, k) end)
      end)
    )
  end

  # The values of an expression that is bound to `n` variables. When it is
  # not written as <A, B> itself (a case whose branches are), it evaluates
  # to a sequence of the values: see the :values case of comp.
  defp comp_values(node, n, env, ctx, fun) do
    cond do
      :cerl.type(node) == :values ->
        comp_list(:cerl.values_es(node), env, ctx, fun)

      n == 1 ->
        comp(node, env, ctx, big(fn v -> fun.([v]) end))

      true ->
        comp(
          node,
          env,
          ctx,
          big(fn v ->
            with_names([v], [], fn [{vc, vfv}] ->
              fun.(for i <- 1..n//1, do: {"#{vc}[#{i}]", vfv})
            end)
          end)
        )
    end
  end

  defp comp_list([], _env, _ctx, fun), do: fun.([])

  defp comp_list([node | rest], env, ctx, fun) do
    comp(node, env, ctx, big(fn v -> comp_list(rest, env, ctx, fn vs -> fun.([v | vs]) end) end))
  end

  defp codes(vs), do: Enum.map_join(vs, ", ", &elem(&1, 0))

  # Operators that return Ok(_) for every argument: no branch for a failure
  # is written after them.
  @total ~w(BifCons BifEqExact BifNeExact BifEq BifNe BifLt BifGt BifLe BifGe BifMax BifMin
            BifIsInteger BifIsAtom BifIsBoolean BifIsTuple BifIsList BifIsMap BifIsPid
            BifIsBinary BifIsReference BifIsFunction BifIsFloat BifIsNumber BifIsPort)

  @ordering ~w(BifLt BifGt BifLe BifGe BifMax BifMin)

  # A result-returning BIF: continue with its value, or fail with its reason.
  defp bif(op, vs, ctx, {_, kf}) do
    r = fresh("x")
    rv = {"#{r}.v", MapSet.new([r])}
    {kc, kfv} = kf.(rv)

    cond do
      # (a value nothing uses is not computed: the arguments of an error
      # that is raised without them)
      # (not a comparison: the order of two closures is not in the model,
      # and comparing them stops the check)
      op in @total and op not in @ordering and not MapSet.member?(kfv, r) ->
        {kc, kfv}

      op in @total ->
        {bind_value(r, big_compare(op, vs) || "#{op}(#{codes(vs)})", kc),
         kfv |> MapSet.delete(r) |> MapSet.union(fvs(vs))}

      true ->
        {ec, efv} = propagate(ctx, r)

        {bind_result(r, "#{op}(#{codes(vs)})", kc, ec),
         kfv |> MapSet.union(efv) |> MapSet.delete(r) |> MapSet.union(fvs(vs))}
    end
  end

  # An integer literal that TLC cannot represent (`lit/1`) is in no value of the
  # model: a value beyond the integer bound stops the check where it is made.
  # So a comparison with one needs the other side only (docs/STEP41.md, step
  # 217). Nil for any other comparison. (Both sides such literals: the other
  # side is evaluated, and stops the check.)
  @mirrored %{"BifLt" => "BifGt", "BifGt" => "BifLt", "BifLe" => "BifGe", "BifGe" => "BifLe"}

  defp big_compare(op, [{a, _}, {b, _}]) do
    case {big_literal(a), big_literal(b)} do
      {_, n} when is_integer(n) -> big_compare(op, a, n, b)
      {n, _} when is_integer(n) -> big_compare(Map.get(@mirrored, op, op), b, n, a)
      _ -> nil
    end
  end

  defp big_compare(_, _), do: nil

  # (x compared with n, and the literal n as code)
  defp big_compare(op, x, n, code) do
    below = "GlaBelowBig(#{x}, #{if n > 0, do: "TRUE", else: "FALSE"})"

    case op do
      op when op in ["BifLt", "BifLe"] -> "Ok(Bool(#{below}))"
      op when op in ["BifGt", "BifGe"] -> "Ok(Bool(~#{below}))"
      op when op in ["BifEq", "BifEqExact"] -> "Ok(Bool(GlaIsBig(#{x})))"
      op when op in ["BifNe", "BifNeExact"] -> "Ok(Bool(~GlaIsBig(#{x})))"
      "BifMin" -> "Ok(IF #{below} THEN #{x} ELSE #{code})"
      "BifMax" -> "Ok(IF #{below} THEN #{code} ELSE #{x})"
      _ -> nil
    end
  end

  @big_literal ~r/^Assert\(FALSE, "GLA_OVERFLOW the integer (-?\d+) exceeds TLC's range"\)$/
  defp big_literal(code) do
    case String.starts_with?(code, "Assert(") && Regex.run(@big_literal, code) do
      [_, n] -> String.to_integer(n)
      _ -> nil
    end
  end

  defp big_inside?(n) when is_integer(n), do: n not in -2_147_483_647..2_147_483_647
  defp big_inside?([h | t]), do: big_inside?(h) or big_inside?(t)
  defp big_inside?(t) when is_tuple(t), do: big_inside?(Tuple.to_list(t))
  defp big_inside?(m) when is_map(m), do: big_inside?(:maps.to_list(m))
  defp big_inside?(_), do: false

  # (a big literal keeps its text: big_compare/2 has to see it)
  defp simple?({code, fv}),
    do:
      code =~ ~r/^\w+(\.v)?$/ or (MapSet.size(fv) == 0 and byte_size(code) <= 40) or
        big_literal(code) != nil

  # Binds Core Erlang variables to values; LET only when the value is not
  # already a name or a short literal.
  defp bind_all([], [], env, fun), do: fun.(env)

  defp bind_all([var | vars], [v | vs], env, fun) do
    name = :cerl.var_name(var)

    if simple?(v) do
      bind_all(vars, vs, Map.put(env, name, v), fun)
    else
      x = fresh("x")
      {vc, vfv} = v
      {body, bfv} = bind_all(vars, vs, Map.put(env, name, {x, MapSet.new([x])}), fun)
      {"(LET #{x} == #{vc}\n IN  #{body})", bfv |> MapSet.delete(x) |> MapSet.union(vfv)}
    end
  end

  defp bind_params(vars, names) do
    vars
    |> Enum.zip(names)
    |> Map.new(fn {var, x} -> {:cerl.var_name(var), {x, MapSet.new([x])}} end)
  end

  # Makes every value a plain name, so patterns can refer to it repeatedly.
  defp with_names([], acc, fun), do: fun.(Enum.reverse(acc))

  defp with_names([{code, _} = v | vs], acc, fun) do
    if code =~ ~r/^\w+(\.v)?$/ do
      with_names(vs, [v | acc], fun)
    else
      x = fresh("x")
      {vc, vfv} = v
      {body, bfv} = with_names(vs, [{x, MapSet.new([x])} | acc], fun)
      {"(LET #{x} == #{vc}\n IN  #{body})", bfv |> MapSet.delete(x) |> MapSet.union(vfv)}
    end
  end

  # ---------------------------------------------------------------------
  # case and patterns

  defp covering?(ctx) do
    Process.get(:gla_branch_modules) != nil and ctx.mode != :guard and
      not Map.get(ctx, :noframes, false)
  end

  # Carry the selected body through the rest of the step on the temporary
  # heap. A guard or mailbox predicate alone never enters the body.
  defp branch_body(nil, node, env, ctx, k), do: comp(node, env, ctx, k)

  defp branch_body(site, node, env, ctx, k) do
    sites = Process.get(:gla_state).branches
    id = Map.get(sites, site, map_size(sites) + 1)
    update(&%{&1 | branches: Map.put(sites, site, id)})
    with_heap("GlaHit(#{heap()}, #{id})", fn -> comp(node, env, ctx, k) end)
  end

  defp comp_case(node, env, ctx, k) do
    clauses = :cerl.case_clauses(node)

    comp_values(:cerl.case_arg(node), 1, env, ctx, fn vs ->
      with_names(vs, [], fn vs ->
        k = if length(clauses) > 1, do: reify(k), else: k
        clauses(clauses, vs, env, ctx, k)
      end)
    end)
  end

  defp clauses([], _vs, _env, ctx, _k), do: on_err(ctx, {"TAtom(\"case_clause\")", no_fv()})

  defp clauses([clause | rest], vs, env, ctx, k) do
    set_loc(clause)
    # each clause starts from the heap as it was when the case was entered
    heap_at_case = heap()

    try do
      pats = :cerl.clause_pats(clause)
      if length(pats) != length(vs), do: throw({:gla_unsupported, "clause arity"})

      {conds, binds, env2} =
        pats
        |> Enum.zip(vs)
        |> Enum.reduce({[], [], env}, fn {pat, {vc, _}}, {cs, bs, e} ->
          {cs2, bs2, e2} = match(pat, vc, e)
          {cs ++ cs2, bs ++ bs2, e2}
        end)

      # the variables that pinned keys and sizes of these patterns are made
      # of; taken now, before the guard and the body compile patterns of
      # their own
      Process.put({:gla_pinned, clause}, Process.delete(:gla_pattern_fv) || [])
      guard = :cerl.clause_guard(clause)

      guard_c =
        if :cerl.is_literal(guard) and :cerl.concrete(guard) == true do
          nil
        else
          comp(
            guard,
            env2,
            %{ctx | mode: :guard},
            {:small, fn {v, fv} -> {"(#{v} = True)", fv} end}
          )
        end

      {conds, binds, env2, guard_c}
    catch
      {:gla_unsupported, what} when ctx.mode != :guard -> {:unsupported, what}
    else
      {conds, binds, env2, guard_c} ->
        site = if covering?(ctx), do: :proplists.get_value(:gla_site, :cerl.get_ann(clause), nil)
        {body, bfv} = branch_body(site, :cerl.clause_body(clause), env2, ctx, k)
        bound = MapSet.new(binds, &elem(&1, 0))
        used = if guard_c, do: MapSet.union(bfv, elem(guard_c, 1)), else: bfv
        binds = Enum.filter(binds, fn {x, _} -> MapSet.member?(used, x) end)

        lets =
          if binds == [],
            do: "",
            else:
              "LET " <>
                Enum.map_join(binds, "\n     ", fn {x, c} -> "#{x} == #{c}" end) <> "\n IN  "

        tests = conds ++ if(guard_c, do: ["(#{lets}#{elem(guard_c, 0)})"], else: [])
        gfv = if guard_c, do: elem(guard_c, 1), else: no_fv()

        pinned = Process.delete({:gla_pinned, clause}) || []

        own =
          bfv
          |> MapSet.union(gfv)
          |> MapSet.difference(bound)
          |> MapSet.union(fvs(vs))
          |> MapSet.union(MapSet.new(pinned))

        if tests == [] do
          {"(#{lets}#{body})", own}
        else
          {rc, rfv} = with_heap(heap_at_case, fn -> clauses(rest, vs, env, ctx, k) end)

          {"(IF #{Enum.join(tests, " /\\ ")}\n THEN (#{lets}#{body})\n ELSE #{rc})",
           MapSet.union(own, rfv)}
        end
    end
    |> case do
      {:unsupported, what} -> unsup(what, ctx)
      code -> code
    end
  end

  # Returns {conditions, bindings, env}. `v` is TLA+ code for the matched value.
  defp match(pat, v, env) do
    case :cerl.type(pat) do
      :var ->
        # a value that is a name already needs no second one
        case Regex.run(~r/^(x\d+)(\.v)?$/, v) do
          [_, base | _] ->
            {[], [], Map.put(env, :cerl.var_name(pat), {v, MapSet.new([base])})}

          nil ->
            x = fresh("x")
            {[], [{x, v}], Map.put(env, :cerl.var_name(pat), {x, MapSet.new([x])})}
        end

      :literal ->
        case lit(:cerl.concrete(pat)) do
          {:ok, code} ->
            # (no value has an integer that TLC cannot represent)
            if big_inside?(:cerl.concrete(pat)),
              do: {["GlaIsBig(#{v})"], [], env},
              else: {["(#{v} = #{code})"], [], env}

          :error ->
            throw({:gla_unsupported, "literal pattern"})
        end

      :tuple ->
        es = :cerl.tuple_es(pat)

        es
        |> Enum.with_index(1)
        |> Enum.reduce({["IsTup(#{v}, #{length(es)})"], [], env}, fn {p, i}, {cs, bs, e} ->
          {cs2, bs2, e2} = match(p, "Elem(#{v}, #{i})", e)
          {cs ++ cs2, bs ++ bs2, e2}
        end)

      :cons ->
        {c1, b1, e1} = match(:cerl.cons_hd(pat), "Hd(#{v})", env)
        {c2, b2, e2} = match(:cerl.cons_tl(pat), "Tl(#{v})", e1)
        {["IsCons(#{v})"] ++ c1 ++ c2, b1 ++ b2, e2}

      :alias ->
        {c1, b1, e1} = match(:cerl.alias_var(pat), v, env)
        {c2, b2, e2} = match(:cerl.alias_pat(pat), v, e1)
        {c1 ++ c2, b1 ++ b2, e2}

      :map ->
        Enum.reduce(:cerl.map_es(pat), {["IsMap(#{v})"], [], env}, fn pair, {cs, bs, e} ->
          key = :cerl.map_pair_key(pair)

          kc =
            cond do
              :cerl.is_literal(key) ->
                case lit(:cerl.concrete(key)) do
                  {:ok, kc} -> kc
                  :error -> throw({:gla_unsupported, "map pattern key"})
                end

              # a key bound earlier (the pin operator)
              :cerl.type(key) == :var and is_map_key(e, :cerl.var_name(key)) ->
                {kc, kfv} = e[:cerl.var_name(key)]
                # the names the key's value is made of (none for a literal)
                Process.put(
                  :gla_pattern_fv,
                  MapSet.to_list(kfv) ++ Process.get(:gla_pattern_fv, [])
                )

                kc

              true ->
                throw({:gla_unsupported, "map pattern with a computed key"})
            end

          {cs2, bs2, e2} = match(:cerl.map_pair_val(pair), "MapGet(#{v}, #{kc})", e)
          {cs ++ ["HasKey(#{v}, #{kc})"] ++ cs2, bs ++ bs2, e2}
        end)

      :binary ->
        match_binary(pat, v, env)

      other ->
        throw({:gla_unsupported, "#{other} pattern"})
    end
  end

  # ---------------------------------------------------------------------
  # Calls and effects

  defp maps_over_list({:maps, name, _}, args) do
    call = fn m, f, as -> :cerl.c_call(:cerl.c_atom(m), :cerl.c_atom(f), as) end
    [fv, pv, av] = for n <- [:"gla$f", :"gla$p", :"gla$a"], do: :cerl.c_var(n)
    part = fn i -> call.(:erlang, :element, [:cerl.c_int(i), pv]) end

    {f, body} =
      case {name, args} do
        {:fold, [f, init, map]} ->
          each = :cerl.c_fun([pv, av], :cerl.c_apply(fv, [part.(1), part.(2), av]))
          {f, call.(:lists, :foldl, [each, init, call.(:maps, :to_list, [map])])}

        {:foreach, [f, map]} ->
          each = :cerl.c_fun([pv], :cerl.c_apply(fv, [part.(1), part.(2)]))
          {f, call.(:lists, :foreach, [each, call.(:maps, :to_list, [map])])}

        {:map, [f, map]} ->
          each =
            :cerl.c_fun(
              [pv],
              :cerl.c_tuple_skel([part.(1), :cerl.c_apply(fv, [part.(1), part.(2)])])
            )

          {f,
           call.(:maps, :from_list, [call.(:lists, :map, [each, call.(:maps, :to_list, [map])])])}

        {:filter, [f, map]} ->
          # (maps:filter/2 has a case on what the function gives: anything
          # but true and false is a case_clause)
          other = :cerl.c_var(:"gla$o")

          fail =
            :cerl.c_primop(:cerl.c_atom(:match_fail), [
              :cerl.c_tuple([:cerl.c_atom(:case_clause), other])
            ])

          each =
            :cerl.c_fun(
              [pv],
              :cerl.c_case(:cerl.c_apply(fv, [part.(1), part.(2)]), [
                :cerl.c_clause([:cerl.c_atom(true)], :cerl.c_atom(true)),
                :cerl.c_clause([:cerl.c_atom(false)], :cerl.c_atom(false)),
                :cerl.c_clause([other], fail)
              ])
            )

          {f,
           call.(:maps, :from_list, [
             call.(:lists, :filter, [each, call.(:maps, :to_list, [map])])
           ])}
      end

    :cerl.c_let([fv], f, body)
  end

  defp task_stream_impl? do
    Process.get(:gla_task_stream) == true and not Process.get(:gla_source_stream)
  end

  # Enumerable.fun(Value, ...) as a case on what Value is.
  defp enumerable_dispatch(fun, [value | rest]) do
    x = :cerl.c_var(:"gla$e")
    call = fn impl -> :cerl.c_call(:cerl.c_atom(impl), :cerl.c_atom(fun), [x | rest]) end
    test = fn guard -> :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(guard), [x]) end

    stop = fn what ->
      :cerl.c_call(:cerl.c_atom(GlaPlus.Prelude), :cerl.c_atom(:unsupported), [:cerl.c_atom(what)])
    end

    struct = fn name ->
      :cerl.c_map_pattern([
        :cerl.c_map_pair_exact(:cerl.c_atom(:__struct__), :cerl.c_atom(name))
      ])
    end

    # (what Task.async_stream returns in the model: only in a scenario that
    # has one)
    tasks =
      if task_stream_impl?(),
        do: [
          :cerl.c_clause(
            [:cerl.c_alias(x, struct.(GlaPlus.Models.TaskStream))],
            call.(GlaPlus.Models.TaskStream)
          )
        ],
        else: []

    clauses =
      tasks ++
        [
          :cerl.c_clause([:cerl.c_alias(x, struct.(Stream))], call.(Enumerable.Stream)),
          :cerl.c_clause([:cerl.c_alias(x, struct.(Range))], call.(Enumerable.Range)),
          :cerl.c_clause([:cerl.c_alias(x, struct.(MapSet))], call.(Enumerable.MapSet)),
          # (any other struct has an implementation of its own, or none:
          # neither is looked up, and it is not a map to enumerate)
          :cerl.c_clause(
            [
              :cerl.c_map_pattern([
                :cerl.c_map_pair_exact(:cerl.c_atom(:__struct__), :cerl.c_var(:"gla$s"))
              ])
            ],
            stop.(:enumerable_struct)
          ),
          :cerl.c_clause([x], test.(:is_list), call.(Enumerable.List)),
          :cerl.c_clause([x], test.(:is_map), call.(Enumerable.Map)),
          :cerl.c_clause([x], test.(:is_function), call.(Enumerable.Function)),
          :cerl.c_clause([x], stop.(:enumerable_other))
        ]

    :cerl.c_case(value, clauses)
  end

  defp source_stream?({module, fun, _}) do
    Process.get(:gla_source_stream) == true and module in [Task, Task.Supervisor] and
      fun in [:async_stream, :async_stream_nolink]
  end

  # Evaluate the arguments on the caller, including self() and node().
  # Only the application itself belongs to the worker. Keep the target
  # and arity visible to the compiler when written out at the call site.
  # (The module and the function are variables or literals in Core Erlang:
  # what computes them has run in the caller, once, before this call.)
  #
  # erpc checks the module, the function and the argument list in the
  # caller (`is_atom(M), is_atom(F), is_list(A)`) and raises
  # `error({erpc, badarg})` there, for cast too: so does the closure's
  # call, before any request is sent.
  defp erpc_fun({:erpc, :send_request, 4} = mfa, [site, fun, label, col] = args) do
    send =
      :cerl.c_call(:cerl.c_atom(GlaPlus.Prelude), :cerl.c_atom(:collection_send), [
        site,
        fun,
        label,
        col
      ])

    cond do
      :cerl.type(fun) == :fun ->
        send

      literal_atom?(fun) ->
        erpc_mfa(mfa, args)

      true ->
        :cerl.c_case(:cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:is_function), [fun]), [
          :cerl.c_clause([:cerl.c_atom(true)], send),
          :cerl.c_clause([:cerl.c_atom(false)], erpc_mfa(mfa, args))
        ])
    end
  end

  defp erpc_fun({:rpc, :multicall, n} = mfa, [first | _] = args) when n in [3, 4] do
    default =
      :cerl.c_cons(
        :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:node), []),
        :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:nodes), [])
      )

    if n == 3 or literal_atom?(first) do
      erpc_mfa(mfa, [default | args])
    else
      :cerl.c_case(:cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:is_list), [first]), [
        :cerl.c_clause([:cerl.c_atom(true)], erpc_mfa(mfa, args)),
        :cerl.c_clause([:cerl.c_atom(false)], erpc_mfa(mfa, [default | args]))
      ])
    end
  end

  defp erpc_fun(mfa, args), do: erpc_mfa(mfa, args)

  defp erpc_mfa({module, op, _}, [site, mod, fun, args | timeout]) do
    {values, body, list?} =
      case list_elements(args) do
        {:ok, elems} ->
          {elems, fn vars -> :cerl.c_call(mod, fun, vars) end, true}

        :error ->
          {[args],
           fn [list] ->
             :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:apply), [mod, fun, list])
           end, false}
      end

    inputs = [site | values]
    [dest | argv] = vars = for i <- 1..length(inputs), do: :cerl.c_var(:"gla$rpc#{i}")
    job = :cerl.c_fun([], body.(argv))

    {target, method} =
      case {module, op, timeout} do
        {:erpc, :send_request, [_, _]} -> {GlaPlus.Prelude, :collection_send}
        {:erpc, _, _} -> {:erpc, op}
        {:rpc, :async_call, _} -> {GlaPlus.Prelude, :rpc_async_call}
        {:rpc, :call, _} -> {GlaPlus.Prelude, :rpc_call}
        {:rpc, :cast, _} -> {GlaPlus.Prelude, :rpc_cast}
        {:rpc, :multicall, _} -> {GlaPlus.Prelude, :rpc_multi}
        {_, :spawn, _} -> {GlaPlus.Prelude, :node_spawn}
      end

    call = :cerl.c_call(:cerl.c_atom(target), :cerl.c_atom(method), [dest, job | timeout])

    tests =
      for(
        {node, :is_atom} <- [{mod, :is_atom}, {fun, :is_atom}],
        not literal_atom?(node),
        do: {node, :is_atom}
      ) ++ if(list?, do: [], else: [{hd(argv), :is_list}])

    checked =
      Enum.reduce(Enum.reverse(tests), call, fn {node, test}, rest ->
        :cerl.c_case(:cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(test), [node]), [
          :cerl.c_clause([:cerl.c_atom(true)], rest),
          :cerl.c_clause([:cerl.c_var(:"gla$rpcbad")], erpc_badarg(module))
        ])
      end)

    Enum.reduce(Enum.reverse(Enum.zip(vars, inputs)), checked, fn {var, value}, rest ->
      :cerl.c_let([var], value, rest)
    end)
  end

  defp literal_atom?(node), do: :cerl.is_literal(node) and is_atom(:cerl.concrete(node))

  defp erpc_badarg(module) when module != :erpc,
    do: :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:error), [:cerl.c_atom(:badarg)])

  defp erpc_badarg(:erpc) do
    :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:error), [
      :cerl.c_tuple([:cerl.c_atom(:erpc), :cerl.c_atom(:badarg)])
    ])
  end

  # As for erpc, only the application belongs to the child. Core has
  # already evaluated calls in the options (including a monitor's tag).
  # Keep a literal target and a written-out arity visible for dispatch.
  defp spawn_mfa({module, op, _}, [m, f, args | opts]) do
    {values, written?} =
      case list_elements(args) do
        {:ok, elems} -> {elems, true}
        :error -> {[args], false}
      end

    inputs = [m, f | values]

    vars =
      for {node, i} <- Enum.with_index(inputs) do
        if :cerl.is_c_var(node) or literal_atom?(node) or (i >= 2 and :cerl.is_literal(node)),
          do: node,
          else: :cerl.c_var(:"gla$spawn#{i}")
      end

    [mod, fun | argv] = vars

    body =
      if written?,
        do: :cerl.c_call(mod, fun, argv),
        else: :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:apply), [mod, fun | argv])

    spawn = :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(op), [:cerl.c_fun([], body) | opts])

    # The BIF requires a proper argument list. proc_lib guards with
    # is_list/1, which accepts an improper list, and applies it in init_p.
    checked =
      if not written? and module == :erlang do
        :cerl.c_seq(:cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:length), argv), spawn)
      else
        spawn
      end

    atoms = for node <- [mod, fun], not literal_atom?(node), do: {node, :is_atom}

    tests =
      if not written? and module == :proc_lib, do: atoms ++ [{hd(argv), :is_list}], else: atoms

    reason = if module == :proc_lib, do: :function_clause, else: :badarg
    error = :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:error), [:cerl.c_atom(reason)])

    checked =
      Enum.reduce(Enum.reverse(tests), checked, fn {node, test}, rest ->
        :cerl.c_case(:cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(test), [node]), [
          :cerl.c_clause([:cerl.c_atom(true)], rest),
          :cerl.c_clause([:cerl.c_atom(false)], error)
        ])
      end)

    Enum.reduce(Enum.reverse(Enum.zip(vars, inputs)), checked, fn
      {same, same}, rest -> rest
      {var, value}, rest -> :cerl.c_let([var], value, rest)
    end)
  end

  @spawn_monitor_unread "spawn_opt with a monitor option whose list is not written out in the call"

  # These BIF options require a small integer. A literal can be too
  # large even to emit in TLC. Every integer in the model is small.
  @first_bignum Integer.pow(2, 59)
  defp oversized_spawn_option?({:max_heap_size, %{size: size}}),
    do: oversized_spawn_option?({:max_heap_size, size})

  defp oversized_spawn_option?({key, n})
       when key in [:min_heap_size, :max_heap_size, :min_bin_vheap_size, :fullsweep_after],
       do: is_integer(n) and n >= @first_bignum

  defp oversized_spawn_option?(_), do: false

  # ERTS rounds a requested minimum up to a supported heap size. With
  # literal limits we can check the interval without assuming VM settings.
  defp incompatible_heap_sizes?(opts) do
    latest = Enum.reverse(opts)
    max = List.keyfind(latest, :max_heap_size, 0, {:max_heap_size, 0}) |> elem(1)
    max = if is_map(max), do: max.size, else: max
    min = List.keyfind(latest, :min_heap_size, 0, {:min_heap_size, 0}) |> elem(1)
    max > 0 and not Enum.any?(:erlang.system_info(:heap_sizes), &(&1 >= min and &1 <= max))
  end

  defp spawn_options([fun, opts] = args) do
    # A repeated literal monitor sets the same flag again. Never drop a
    # computed tag, whose evaluation may have an effect.
    if :cerl.is_literal(opts) do
      values = :cerl.concrete(opts)

      cond do
        not GlaPlus.Prelude.valid_spawn_options?(values) or
          Enum.any?(values, &oversized_spawn_option?/1) or incompatible_heap_sizes?(values) ->
          {:badarg, fun}

        Enum.all?(values, &(&1 in [:link, :monitor] or match?({:monitor, _}, &1))) and
            Enum.uniq(values) != values ->
          simple = :cerl.abstract(Enum.uniq(values))
          {:ok, :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:spawn_opt), [fun, simple])}

        true ->
          spawn_monitor_opts(args)
      end
    else
      spawn_monitor_opts(args)
    end
  end

  # spawn_opt(Fun, Options) with {monitor, MonitorOptions} among the
  # options: the call it stands for. :none when there is no such option (or
  # the list of options is a value: GlaPlus.Prelude.spawn_opt/2 matches it).
  defp spawn_monitor_opts([fun, opts]) do
    with {:ok, elems} <- list_elements(opts),
         {[_ | _] = monitors, others} <- Enum.split_with(elems, &pair_of?(&1, :monitor)) do
      plain? = &(:cerl.is_literal(&1) and :cerl.concrete(&1) in &2)

      cond do
        not Enum.all?(others, &plain?.(&1, [:link, :monitor])) ->
          {:unsupported, "spawn_opt with options other than link and monitor"}

        length(monitors) > 1 or Enum.any?(others, &plain?.(&1, [:monitor])) ->
          {:unsupported, "spawn_opt with the option monitor more than once"}

        true ->
          [_, monitor_opts] = :cerl.tuple_es(hd(monitors))
          spawn_tag(fun, others, list_elements(monitor_opts))
      end
    else
      _ -> :none
    end
  end

  defp spawn_tag(_fun, _links, :error), do: {:unsupported, @spawn_monitor_unread}

  # {monitor, []} is monitor
  defp spawn_tag(fun, links, {:ok, []}) do
    opts = :cerl.abstract(if(links == [], do: [:monitor], else: [:link, :monitor]))
    {:ok, :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:spawn_opt), [fun, opts])}
  end

  # the kernel's mode: {tag, Tag}, as for an erpc, or {tag, Tag, link}
  defp spawn_tag(fun, links, {:ok, elems}) do
    case Enum.reject(elems, &pair_of?(&1, :tag)) do
      [] when length(elems) == 1 ->
        [_, tag] = :cerl.tuple_es(hd(elems))
        link = if links == [], do: [], else: [:cerl.c_atom(:link)]
        mode = :cerl.c_tuple([:cerl.c_atom(:tag), tag | link])

        {:ok,
         :cerl.c_call(:cerl.c_atom(GlaPlus.Prelude), :cerl.c_atom(:spawn_tagged), [fun, mode])}

      [] ->
        {:unsupported, "spawn_opt with the monitor option tag more than once"}

      [other | _] ->
        name = if :cerl.is_c_tuple(other), do: List.first(:cerl.tuple_es(other)), else: other

        {:unsupported,
         if(name != nil and :cerl.is_literal(name),
           do:
             "spawn_opt with the monitor option #{inspect(:cerl.concrete(name))} (tag is the only one the model has)",
           else: @spawn_monitor_unread
         )}
    end
  end

  # {Key, _} with the key written out
  defp pair_of?(node, key) do
    :cerl.is_c_tuple(node) and
      match?([_, _], :cerl.tuple_es(node)) and
      :cerl.is_literal(hd(:cerl.tuple_es(node))) and
      :cerl.concrete(hd(:cerl.tuple_es(node))) == key
  end

  # A call of a function of the module at hand, written as a remote one
  # because the model has another version of it.
  defp inner_call(mod, fun, args),
    do: :cerl.ann_c_call([:gla_inner], :cerl.c_atom(mod), :cerl.c_atom(fun), args)

  defp inner_call?(node), do: :gla_inner in :cerl.get_ann(node)

  defp comp_call(node, env, ctx, k) do
    m = :cerl.call_module(node)
    f = :cerl.call_name(node)
    args = :cerl.call_args(node)
    lit? = :cerl.is_literal(m) and :cerl.is_literal(f)
    mfa = if lit?, do: {:cerl.concrete(m), :cerl.concrete(f), length(args)}

    cond do
      # Mod.fun(...) and what stands for it (apply/3, &Mod.fun/1, spawn/3),
      # with a function that only the module itself can call
      lit? and not inner_call?(node) and unexported?(mfa) ->
        comp_list(args, env, ctx, fn vs ->
          {code, fv} = undef(elem(mfa, 0), elem(mfa, 1), "TList(<<#{codes(vs)}>>)", ctx)
          {code, MapSet.union(fv, fvs(vs))}
        end)

      # another GenServer, :erpc, ... in ebin: (or a module that the real one
      # calls): the model's own part is not that
      lit? and elem(mfa, 0) in @own_parts and not stubbed?(mfa) and
          Enum.any?(hidden(mfa), &is_atom/1) ->
        {mod, fun, arity} = mfa
        others = for m <- hidden(mfa), is_atom(m), do: inspect(m)

        unsup(
          "call to #{inspect(mod)}.#{fun}/#{arity}, which is a part of the model, with other code for #{Enum.join(others, ", ")} in ebin: or files:",
          ctx
        )

      mfa in @erpc_mfa and stub(elem(mfa, 0), elem(mfa, 1), length(args)) == nil ->
        note_part(mfa)
        comp(erpc_fun(mfa, args), env, ctx, k)

      # apply(Mod, Fun, [A, B]) and apply(Fun, [A, B]) with the arguments
      # written out: the call they stand for
      mfa == {:erlang, :apply, 3} and stub(:erlang, :apply, 3) == nil ->
        [am, af, list] = args

        case list_elements(list) do
          {:ok, elems} -> comp_call(:cerl.c_call(am, af, elems), env, ctx, k)
          :error -> comp_apply3(am, af, list, env, ctx, k)
        end

      mfa == {:erlang, :apply, 2} and stub(:erlang, :apply, 2) == nil ->
        [af, list] = args

        case list_elements(list) do
          {:ok, elems} ->
            comp(:cerl.c_apply(af, elems), env, ctx, k)

          # the list is a value: the closure is called with its elements
          :error ->
            comp_list([af, list], env, ctx, fn [f, l] ->
              bif(
                "ArgList",
                [l],
                ctx,
                big(fn {lc, lfv} -> apply_closure(f, {"#{lc}.l", lfv}, ctx, k) end)
              )
            end)
        end

      mfa == {:erlang, :make_fun, 3} and stub(:erlang, :make_fun, 3) == nil and
          MapSet.member?(Process.get(:gla_user_mods, MapSet.new()), ctx.mod) ->
        comp_make_fun(args, env, ctx, k)

      mfa == {:erlang, :function_exported, 3} and stub(:erlang, :function_exported, 3) == nil ->
        comp_exported(args, env, ctx, k)

      # maps:fold/3 and maps:foreach/2 with a closure that has (or may
      # have) effects: over the list of the map's pairs
      (mfa == {:maps, :foreach, 2} or
         (mfa == {:maps, :fold, 3} and hof_plan(mfa, args, env, ctx) != :normal)) and
        stub(:maps, elem(mfa, 1), elem(mfa, 2)) == nil and not from_source?(mfa) ->
        comp(maps_over_list(mfa, args), env, ctx, k)

      # maps:map/2 and maps:filter/2 (their own source walks an iterator
      # of the VM): over the list of the map's pairs too
      mfa in [{:maps, :map, 2}, {:maps, :filter, 2}] and stub(:maps, elem(mfa, 1), 2) == nil and
          not from_source?(mfa) ->
        comp(maps_over_list(mfa, args), env, ctx, k)

      # GlaPlus.Prelude.unsupported(what): a library feature the model
      # does not have, named by the model's own code
      mfa == {GlaPlus.Prelude, :unsupported, 1} ->
        what = if :cerl.is_literal(hd(args)), do: :cerl.concrete(hd(args))

        unsup(
          Map.get(
            %{
              sets_version_one: "the version 1 tuple representation of sets",
              registry_options:
                "Registry.start_link with options other than keys, name, meta and partitions",
              registry_parallel: "Registry.dispatch with parallel: true",
              registry_partitions:
                "Registry.lookup or dispatch of a key that several processes have, in a :duplicate registry with more than one partition (the order depends on the partition each pid is hashed to)",
              erpc_timeout: ":erpc with an absolute timeout (VM-specific monotonic clock)",
              spawn_opt:
                "spawn_opt with options other than link and monitor (the options of a monitor, monitor: [tag: term], have to be written out in the call)",
              task_stream_options:
                "Task.async_stream with options other than max_concurrency, ordered and timeout",
              task_stream_suspend:
                "a Task.async_stream that is suspended (zipped with another stream)",
              task_stream_foreign_down:
                "a DOWN message of another monitor arriving while a Task.async_stream is enumerated",
              global_nodes: "a lock of :global on nodes other than this one or its modelled peer",
              enumerable_struct:
                "enumeration of a struct other than a Range, a MapSet or a Stream (its own Enumerable implementation is not looked up)",
              enumerable_other:
                "enumeration of a value that is not a list, a map, a MapSet, a range, a function or a stream",
              registry_partition_ended:
                "a partition of a Registry that ends while the registry lives (its supervisor would start an empty one)",
              phash2:
                ":erlang.phash2 into more than one bucket, of a term that is not written out at the call (the model does not compute the BEAM's hash; a stub can say which bucket)",
              app_env:
                "Application.fetch_env! of a key that app_env: has no value for, or Application.get_env, fetch_env or fetch_env! with an application that is not an atom",
              send_request_server:
                ":gen_server.send_request to a server that is not given as a pid or a registered name",
              request_id_collection:
                ":gen_server.wait_response, receive_response or check_response with a collection of request ids",
              absolute_timeout:
                "a :gen_server response timeout that is not a number of milliseconds or :infinity ({:abs, time})",
              iovec_of_large_binaries: ":erlang.iolist_to_iovec of more than 512 bytes",
              string_replace_options: "String.replace with options other than global: true",
              regex_offset: "a regular expression run with an offset outside the subject",
              regex_unicode:
                "a regular expression with the option unicode or ucp and a pattern or a subject that is not ASCII",
              registry_partition_strategy:
                "a :duplicate Registry with a partition strategy ({:duplicate, :key} or {:duplicate, :pid})"
            },
            what,
            "a library feature the model does not have" <> if(what, do: " (#{what})", else: "")
          ),
          ctx
        )

      # The Enumerable protocol: the implementation for what the value is
      # (a list, a map, a range, a MapSet, a function, a stream), each from
      # its own source.
      lit? and elem(mfa, 0) == Enumerable and
        elem(mfa, 1) in [:reduce, :count, :member?, :slice] and
        stub(Enumerable, elem(mfa, 1), elem(mfa, 2)) == nil and not replaced?(Enumerable) ->
        comp(enumerable_dispatch(elem(mfa, 1), args), env, ctx, k)

      # A regular expression written in the code: `:re.import(Exported)`
      # is the compiled pattern of its %Regex{}. The model matches by the
      # struct's source; the pattern is a name and no more.
      lit? and mfa == {:re, :import, 1} and stub(:re, :import, 1) == nil ->
        {:ok, code} = lit(:gla_re_pattern)
        {_, kf} = k
        kf.({code, no_fv()})

      # spawn_opt with {monitor, Options}: the list is read here, so that
      # the message can name an option the model does not have
      mfa in [{:erlang, :spawn_opt, 2}, {Process, :spawn, 2}] and
        stub(elem(mfa, 0), elem(mfa, 1), 2) == nil and not from_source?(mfa) and
          spawn_options(args) != :none ->
        case spawn_options(args) do
          {:ok, call} ->
            comp_call(call, env, ctx, k)

          {:badarg, fun} ->
            error =
              :cerl.c_call(:cerl.c_atom(:erlang), :cerl.c_atom(:error), [:cerl.c_atom(:badarg)])

            comp(:cerl.c_seq(fun, error), env, ctx, k)

          {:unsupported, what} ->
            # A computed monitor list may itself be malformed. In that case
            # the caller raises before any child or monitor is created.
            [fun, opts] = args

            check =
              :cerl.c_call(
                :cerl.c_atom(GlaPlus.Prelude),
                :cerl.c_atom(:validate_spawn_options),
                [opts]
              )

            comp(:cerl.c_seq(fun, check), env, ctx, big(fn _ -> unsup(what, ctx) end))
        end

      lit? and mfa in @app_env and stub(elem(mfa, 0), elem(mfa, 1), elem(mfa, 2)) == nil and
          not from_source?(mfa) ->
        comp_app_env(mfa, args, env, ctx, k)

      # The hash is the same on every node and release (documented for
      # phash2), so that of a term which is written out is known here.
      mfa in [{:erlang, :phash2, 1}, {:erlang, :phash2, 2}] and constant_hash(args) != nil and
          stub(:erlang, :phash2, elem(mfa, 2)) == nil ->
        comp(:cerl.abstract(constant_hash(args)), env, ctx, k)

      # (not inside the prelude's own function for it: there the call
      # means the function it replaces)
      lit? and is_map_key(@prelude, mfa) and not source_stream?(mfa) and
        stub(elem(mfa, 0), elem(mfa, 1), elem(mfa, 2)) == nil and not from_source?(mfa) and
          {GlaPlus.Prelude, elem(@prelude[mfa], 0), length(args) + length(elem(@prelude[mfa], 1))} not in ctx.stack ->
        {pf, defaults} = @prelude[mfa]
        note_part(mfa)

        if pf in [:stop, :gen_stop, :sys_terminate],
          do:
            assume(
              "GenServer.stop: the caller itself monitors the server and sends the request (no helper process); the server takes it in its turn, like a message of its mailbox"
            )

        comp_call(
          :cerl.c_call(
            :cerl.c_atom(GlaPlus.Prelude),
            :cerl.c_atom(pf),
            args ++ Enum.map(defaults, &:cerl.abstract/1)
          ),
          env,
          ctx,
          k
        )

      lit? and elem(mfa, 0) == :logger and elem(mfa, 1) in @log_levels and
          stub(elem(mfa, 0), elem(mfa, 1), elem(mfa, 2)) == nil ->
        assume("Logger calls are skipped")
        {_, kf} = k
        kf.({"TAtom(\"ok\")", no_fv()})

      (mfa in @spawn3 or mfa == {:erlang, :spawn_opt, 4}) and
          stub(elem(mfa, 0), elem(mfa, 1), elem(mfa, 2)) == nil ->
        comp(spawn_mfa(mfa, args), env, ctx, k)

      # proc_lib:hibernate(M, F, [A, B]): the process continues in M:F(A, B)
      # and nothing of the caller is left (its stack is thrown away); when
      # that function returns, the process ends
      mfa == {:proc_lib, :hibernate, 3} and stub(:proc_lib, :hibernate, 3) == nil ->
        [hm, hf, list] = args

        with true <- ctx.mode == :code,
             true <- :cerl.is_literal(hm) and :cerl.is_literal(hf),
             {:ok, elems} <- list_elements(list),
             target = {:cerl.concrete(hm), :cerl.concrete(hf), length(elems)},
             {:ok, _} <- public_def(elem(target, 0), elem(target, 1), elem(target, 2)) do
          assume(
            "proc_lib:hibernate/3 continues in the function it names with the caller's stack gone; that the process sleeps until a message arrives is not modelled"
          )

          comp_list(elems, env, ctx, fn vs ->
            proc = proc_operator(target, ctx)

            {"Become(#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")}))",
             fvs(vs)}
          end)
        else
          _ ->
            unsup(
              "proc_lib:hibernate/3 with a module, function or arguments that are not written out, or inside a closure",
              ctx
            )
        end

      lit? ->
        {mod, fun, _} = mfa
        here = Process.get(:gla_loc)

        case loop_shape(mod, fun, args, env, ctx) do
          nil ->
            case hof_plan(mfa, args, env, ctx) do
              :normal ->
                comp_list(args, env, ctx, fn vs ->
                  Process.put(:gla_loc, here)
                  dispatch(mod, fun, vs, ctx, k)
                end)

              # a closure with effects goes to a library function: the
              # function runs as process code, from its own source
              :force ->
                comp_list(args, env, ctx, fn vs ->
                  Process.put(:gla_loc, here)
                  hof_call(mfa, vs, ctx, k)
                end)

              # ... which is known only when the call happens
              {:dynamic, at} ->
                comp_list(args, env, ctx, fn vs ->
                  with_names(vs, [], fn vs ->
                    k = reify(k)
                    Process.put(:gla_loc, here)
                    {forced, ffv} = hof_call(mfa, vs, ctx, k)
                    Process.put(:gla_loc, here)
                    {plain, pfv} = dispatch(mod, fun, vs, nohof(ctx, mfa), k)
                    test = Enum.map_join(at, " \\/ ", &"MayProcFun(#{elem(Enum.at(vs, &1), 0)})")
                    {"IF #{test}\nTHEN #{forced}\nELSE #{plain}", MapSet.union(ffv, pfv)}
                  end)
                end)
            end

          # (in a scenario with streams that have effects the value can
          # be one: the function of Enum then runs from its own source,
          # as process code)
          {kind, parts} ->
            if Process.get(:gla_task_stream) == true and mod == Enum and
                 match?({:ok, _}, fun_def(mod, fun, length(args))) and
                 mfa not in ctx.stack do
              comp_list([parts.list], env, ctx, fn [lv] ->
                with_names([lv], [], fn [lv] ->
                  var = String.to_atom("gla_lazy_" <> fresh("x"))
                  env = Map.put(env, var, lv)
                  args = Enum.map(args, &if(&1 == parts.list, do: :cerl.c_var(var), else: &1))
                  k = reify(k)
                  Process.put(:gla_loc, here)
                  {loop, lfv} = comp_loop(kind, %{parts | list: :cerl.c_var(var)}, env, ctx, k)
                  Process.put(:gla_loc, here)

                  {lazy, zfv} =
                    comp_list(args, env, ctx, fn vs ->
                      proc = proc_operator(mfa, Map.put(ctx, :hof, true))

                      push_call(
                        {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
                         fvs(vs)},
                        ctx,
                        k,
                        "the call of #{inspect(mod)}.#{fun}/#{length(args)}"
                      )
                    end)

                  {"IF LazyEnum(#{elem(lv, 0)})\nTHEN #{lazy}\nELSE #{loop}",
                   MapSet.union(lfv, zfv)}
                end)
              end)
            else
              comp_loop(kind, Map.put(parts, :gla_mod, mod), env, ctx, k)
            end
        end

      :cerl.is_literal(f) ->
        comp_callback(m, :cerl.concrete(f), args, env, ctx, k)

      true ->
        comp_computed(m, f, args, env, ctx, k)
    end
  end

  defp constant_hash(args) do
    if Enum.all?(args, &:cerl.is_literal/1) do
      case Enum.map(args, &:cerl.concrete/1) do
        [term] -> :erlang.phash2(term)
        [term, range] when range in 1..4_294_967_296 -> :erlang.phash2(term, range)
        _ -> nil
      end
    end
  end

  # Application.get_env/2,3, fetch_env/2, fetch_env!/2 and their Erlang
  # functions: the value that app_env: of the scenario has. A key without
  # one has the default, and the result says so.
  defp comp_app_env({mod, fun, _}, [app, key | default], env, ctx, k) do
    pairs = Process.get(:gla_app_env, [])

    if pairs != [],
      do:
        assume(
          "the application environment is that of app_env:, on every node and during the whole run"
        )

    name = if mod == Application, do: "Application.#{fun}", else: ":application.#{fun}"
    known? = :cerl.is_literal(app) and :cerl.is_literal(key) and is_atom(:cerl.concrete(app))
    at = if known?, do: {:cerl.concrete(app), :cerl.concrete(key)}

    cond do
      fun == :fetch_env! ->
        :ok

      known? and not List.keymember?(pairs, at, 0) ->
        assume(
          "#{name}(#{inspect(elem(at, 0))}, #{inspect(elem(at, 1))}): app_env: has no value for it, so there is none and a default is taken"
        )

      not known? ->
        assume(
          "#{name} with an application or a key that is a value of the run: one that app_env: has no value for has none and a default is taken"
        )

      true ->
        :ok
    end

    # (only the entry that is meant, where that is known)
    pairs = if known?, do: Enum.filter(pairs, &(elem(&1, 0) == at)), else: pairs

    kind =
      case {mod, fun} do
        {_, :get_env} when default != [] -> :default
        {Application, :get_env} -> :default
        {:application, :get_env} -> :erlang
        {_, :fetch_env} -> :fetch
        {_, :fetch_env!} -> :fetch!
      end

    default = List.first(default) || :cerl.abstract(nil)
    rest = Enum.map([kind, mod == Application, pairs], &:cerl.abstract/1)

    comp_call(
      :cerl.c_call(
        :cerl.c_atom(GlaPlus.Prelude),
        :cerl.c_atom(:app_env),
        [app, key, default | rest]
      ),
      env,
      ctx,
      k
    )
  end

  # how many functions a call with a computed target may choose among
  @max_computed 64

  # Computed remote calls dispatch to exported bodies only. All private
  # targets share a single error arm. Keep their exact arities, even when
  # another arity of the same name is exported. A missing target still
  # stops the check, since the scenario need not include all the code.
  defp private_mfas? do
    case Process.get(:gla_state).private_mfas do
      nil ->
        entries =
          for mod <- Enum.sort(Process.get(:gla_user_mods)),
              {fun, arity} <- Enum.sort(private_functions(mod)),
              private?({mod, fun, arity}) do
            # These are dispatch keys only. Keep the names out of the
            # scenario's table of atoms used for term order.
            "<<#{atom_literal(mod)}, #{atom_literal(fun)}, #{arity}>>"
          end

        present = entries != []

        if present do
          add_def("GlaPrivate", "GlaPrivate == {#{Enum.join(entries, ", ")}}")
        end

        update(&%{&1 | private_mfas: present})
        present

      present ->
        present
    end
  end

  # (`known`: the module, when it is written out. Of one that is not the
  # scenario's all exports are known, and whatever is not among them is the
  # error; the function that a stub replaces is not there for the model.)
  defp private_or_other(mod, fun, arity, args, known, ctx, message) do
    {other, ofv} = unsup(message, ctx)

    frame = "TTup(<<#{mod}, #{fun}, #{args}, Nil>>)"
    error = {"WithTrace(TAtom(\"undef\"), TList(<<#{frame}>>))", no_fv()}

    cond do
      closed?(known) ->
        {error, efv} = on_err(ctx, error)

        {"IF IsAtom(#{fun}) /\\ <<#{fun}, #{arity}>> \\notin #{exported_names(known)}\nTHEN #{error}\nELSE #{other}",
         MapSet.union(ofv, efv)}

      private_mfas?() ->
        {error, efv} = on_err(ctx, error)

        {"IF <<#{mod}, #{fun}, #{arity}>> \\in GlaPrivate\nTHEN #{error}\nELSE #{other}",
         MapSet.union(ofv, efv)}

      true ->
        {other, ofv}
    end
  end

  # a module outside the scenario whose exports are known
  defp closed?(mod), do: mod != nil and not own_module?(mod) and real_exports(mod) != nil

  # The name and arity of each function that a call can find in such a
  # module, as a definition that is written once.
  defp exported_names(mod) do
    case Process.get(:gla_state).exported do
      %{^mod => name} ->
        name

      known ->
        name = "GlaExports#{map_size(known) + 1}"
        stubs = for {{^mod, fun, arity}, _} <- Process.get(:gla_stubs, %{}), do: {fun, arity}
        bifs = if mod == :erlang, do: Map.keys(@bifs), else: []

        entries =
          for {fun, arity} <-
                Enum.uniq(Enum.sort(Enum.to_list(real_exports(mod)) ++ stubs ++ bifs)),
              do: "<<#{atom_literal(fun)}, #{arity}>>"

        add_def(
          name,
          "\\* what #{inspect(mod)} exports\n#{name} == {#{Enum.join(entries, ", ")}}"
        )

        update(&%{&1 | exported: Map.put(&1.exported, mod, name)})
        name
    end
  end

  # apply(Mod, Fun, Args) with the arguments in a list that is a value: a
  # choice among the exported functions, by module, name and the length
  # of the list.
  defp comp_apply3(m, f, list, env, ctx, k) do
    here = Process.get(:gla_loc)

    # a module or a name that is written out, here or where the enclosing
    # function was called (its argument is then a literal in the code)
    known = fn node ->
      cond do
        :cerl.is_literal(node) and is_atom(:cerl.concrete(node)) ->
          :cerl.concrete(node)

        :cerl.type(node) == :var and is_map_key(env, :cerl.var_name(node)) ->
          case Regex.run(~r/^TAtom\("([^"\\\\]+)"\)$/, elem(env[:cerl.var_name(node)], 0)) do
            [_, name] -> String.to_atom(name)
            nil -> nil
          end

        true ->
          nil
      end
    end

    mods = if known.(m), do: [known.(m)], else: Enum.sort(value_mods(ctx.mod))

    candidates =
      for mod <- mods,
          set = exports(mod),
          set != nil,
          {fun, arity} <- Enum.sort(set),
          known.(f) == fun or (known.(f) == nil and named?(mod, fun)),
          fun not in [:module_info, :__info__, :behaviour_info],
          {mod, fun, arity} not in ctx.stack and {mod, fun, arity} not in @starts,
          do: {mod, fun, arity}

    candidates = candidates ++ named_starts(known.(m), known.(f))

    # apply(:erlang, :apply, [fun, args]): how Task carries a closure
    closure? = known.(m) in [nil, :erlang] and known.(f) in [nil, :apply]

    cond do
      candidates == [] and not closure? and not closed?(known.(m)) and not private_mfas?() ->
        unsup("apply/3: no exported function of the scenario can be meant", ctx)

      length(candidates) > @max_computed ->
        unsup(
          "apply/3 with module, name or arguments held in variables: #{length(candidates)} functions could be meant (more than #{@max_computed})",
          ctx
        )

      true ->
        comp_list([m, f, list], env, ctx, fn vs ->
          with_names(vs, [], fn [{mc, mfv}, {fc, ffv}, {lc, lfv}] ->
            k = reify(k)

            {other, other_fv} =
              private_or_other(
                mc,
                fc,
                "Len(#{lc}.l)",
                lc,
                known.(m),
                ctx,
                "apply/3 of something that is not an exported function of the scenario, or whose name is not written next to a module in its code"
              )

            {other, other_fv} =
              if closure? do
                Process.put(:gla_loc, here)

                {code, cfv} =
                  bif(
                    "ArgList",
                    [{"#{lc}.l[2]", lfv}],
                    ctx,
                    big(fn {ac, afv} ->
                      apply_closure({"#{lc}.l[1]", lfv}, {"#{ac}.l", afv}, ctx, k)
                    end)
                  )

                {"IF #{mc} = TAtom(\"erlang\") /\\ #{fc} = TAtom(\"apply\") /\\ Len(#{lc}.l) = 2\nTHEN #{code}\nELSE #{other}",
                 MapSet.union(other_fv, cfv)}
              else
                {other, other_fv}
              end

            {bad, bad_fv} = on_err(ctx, {"TAtom(\"badarg\")", no_fv()})
            fv0 = [other_fv, bad_fv, mfv, ffv, lfv] |> Enum.reduce(&MapSet.union/2)

            {code, fv} =
              Enum.reduce(Enum.reverse(candidates), {other, fv0}, fn {mod, fun, arity},
                                                                     {else_code, fv} ->
                Process.put(:gla_loc, here)
                args = for i <- 1..arity//1, do: {"#{lc}.l[#{i}]", lfv}

                {code, cfv} =
                  if {mod, fun, arity} in @starts,
                    do: dispatch(mod, fun, args, ctx, k),
                    else: inline_one_of(length(candidates), mod, fun, arity, args, ctx, k)

                {"IF #{mc} = #{str_atom(mod)} /\\ #{fc} = #{str_atom(fun)} /\\ Len(#{lc}.l) = #{arity}\nTHEN #{code}\nELSE #{else_code}",
                 MapSet.union(fv, cfv)}
              end)

            {"IF ~IsList(#{lc})\nTHEN #{bad}\nELSE #{code}", fv}
          end)
        end)
    end
  end

  # A closure called with a sequence of arguments. In process code one with
  # effects runs as process code, through a return frame; any other one is
  # evaluated in place.
  defp apply_closure(f, argv, %{mode: :code} = ctx, k) do
    k = reify(k)

    with_names([f], [], fn [{fc, ffv} = f] ->
      {pure, pfv} = hbif("ApplyFun", [{"self", no_fv()}, f, argv], ctx, k)

      {dyn, dfv} =
        push_call(
          {"ApplyFunP(self, #{fc}, #{elem(argv, 0)}, #{heap()})",
           MapSet.union(ffv, elem(argv, 1))},
          ctx,
          k,
          "the call of a closure"
        )

      {"IF IsProcCall(#{fc}, #{elem(argv, 0)})\nTHEN #{dyn}\nELSE #{pure}",
       MapSet.union(pfv, dfv)}
    end)
  end

  defp apply_closure(f, argv, ctx, k),
    do: hbif("ApplyFun", [{"self", no_fv()}, f, argv], ctx, k)

  # Library functions that call a closure they are given (Enum.map/2, a
  # recursive function of the application that applies its argument) are
  # code without effects: an operator, or a recursive operator. When the
  # closure has effects the function is compiled as process code instead,
  # from its own source, so the closure's effects end steps.
  #
  # Where a closure may be among the arguments of a call:
  defp closure_positions({mod, fun, arity} = mfa) do
    case intrinsic(mfa) do
      {_, true, _} ->
        if match?({:ok, _}, fun_def(mod, fun, arity)),
          do: [if(mod == Enum, do: arity - 1, else: 0)],
          else: []

      {_, false, _} ->
        []

      nil ->
        if translated?(mod, fun, arity) and recursive?(mfa) and calls_closure_target?(mfa),
          do: Enum.to_list(0..(arity - 1)//1),
          else: []
    end
  end

  defp hof_plan(mfa, args, env, %{mode: :code} = ctx) do
    {mod, fun, arity} = mfa

    cond do
      stub(mod, fun, arity) != nil ->
        :normal

      # In a scenario with a stream of tasks, what a function of Enum is
      # given may be one: enumerating it has effects, so the function
      # runs as process code. (Those with an operator of their own test
      # the value, see comp_call.)
      Process.get(:gla_task_stream) == true and mod == Enum and arity >= 1 and
        intrinsic(mfa) == nil and not :cerl.is_c_list(hd(args)) and
          match?({:ok, _}, fun_def(mod, fun, arity)) ->
        :force

      true ->
        hof_plan_closures(mfa, args, env, ctx)
    end
  end

  defp hof_plan(_mfa, _args, _env, _ctx), do: :normal

  defp hof_plan_closures(mfa, args, env, ctx) do
    kinds =
      for i <- closure_positions(mfa), node = Enum.at(args, i) do
        # A closure in a variable, or a term that can hold one: inside a
        # function that already runs as process code for its closure, it
        # is that closure. Elsewhere it is tested when the call happens,
        # but only in a program that has closures with effects at all (the
        # second compilation, see Emit): the test doubles the code of the
        # call.
        unknown = fn ->
          cond do
            Map.get(ctx, :hof) -> :force
            # (in the branch for "it has none", it has none further in)
            Map.get(ctx, :nohof) -> :none
            Process.get(:gla_hof_dynamic) == true -> {:dynamic, i}
            true -> :none
          end
        end

        known = known_fun(node, env)

        cond do
          known != nil ->
            body = :cerl.fun_body(known)

            cond do
              stepful?(body, ctx.mod) -> :force
              store_reader?(body, ctx.mod) -> :force
              calls_closure?(body, ctx.mod) -> unknown.()
              true -> :none
            end

          :cerl.is_literal(node) ->
            funs = literal_funs(:cerl.concrete(node))

            cond do
              Enum.any?(funs, &stepful_target?/1) -> :force
              Enum.any?(funs, &store_reader_target?/1) -> :force
              Enum.any?(funs, &calls_closure_target?/1) -> unknown.()
              true -> :none
            end

          true ->
            unknown.()
        end
      end

    cond do
      :force in kinds ->
        :force

      Enum.any?(kinds, &match?({:dynamic, _}, &1)) ->
        {:dynamic, for({:dynamic, i} <- kinds, do: i)}

      true ->
        :normal
    end
  end

  # In the branch of a test that found no closure with effects among the
  # arguments there is none further in either, if the function makes none
  # and gets none from elsewhere.
  defp nohof(ctx, mfa), do: if(stepful_target?(mfa), do: ctx, else: Map.put(ctx, :nohof, true))

  # The call as process code. Enum takes any enumerable: its list first.
  # (One operator per function, shared by every call: the call goes through
  # a return frame.)
  defp hof_call({mod, fun, arity} = mfa, vs, ctx, k) do
    call = fn vs ->
      proc = proc_operator(mfa, Map.put(ctx, :hof, true))

      push_call(
        {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
         fvs(vs)},
        ctx,
        k,
        "the call of #{inspect(mod)}.#{fun}/#{arity}"
      )
    end

    if mod == Enum and intrinsic(mfa) != nil,
      do: bif("EnumToList", [hd(vs)], ctx, big(fn list -> call.([list | tl(vs)]) end)),
      else: call.(vs)
  end

  defp list_elements(node) do
    if :cerl.is_c_list(node), do: {:ok, :cerl.list_elements(node)}, else: :error
  end

  # What a module exports, from its Core Erlang.
  # Can a call whose function name is a value mean `mod.fun`? A name
  # comes from somewhere: only a function whose name is written in the
  # scenario's code next to a module is taken as a candidate:
  # `{Mod, :fun, args}` and `f(Mod, :fun, args)` with the module written
  # out or in a variable, `{Mod, :fun}` with the module written out. Any other target is reported as unsupported when a run
  # gets there.
  # Functions that a model stands for (GlaPlus.Models.TaskStream): their
  # names are written in exit reasons, and nothing calls them by name.
  @never_named [{Task.Supervised, :stream}]

  # GenServer.start_link/2,3 and the other starts that apply/3 can mean: a
  # child whose start is {GenServer, :start_link, [Mod, arg]}. As for the
  # modules of the scenario, the name has to be written next to the module.
  defp named_starts(mod, fun) do
    set =
      case Process.get(:gla_named_starts) do
        nil ->
          starts = Enum.uniq(for {m, _, _} <- @starts, do: m)

          set =
            for {m, f} <- named_pairs(value_mods(nil), starts), m in starts, into: MapSet.new() do
              {m, f}
            end

          Process.put(:gla_named_starts, set)
          set

        set ->
          set
      end

    for {m, f, _} = mfa <- @starts,
        mod in [nil, m] and fun in [nil, f],
        MapSet.member?(set, {m, f}) or (mod == m and fun == f),
        do: mfa
  end

  # the functions named next to one of `mods` in the code of `from`
  defp named_pairs(from, mods) do
    for mod <- from,
        {:ok, core} <- [core_of(mod, Process.get(:gla_beam_dirs, []))],
        {_name, def} <- :cerl.module_defs(core),
        pair <- named_in(def, mods),
        do: pair
  end

  defp named?(mod, fun) do
    set = named()

    {mod, fun} not in @never_named and
      (MapSet.member?(set, {mod, fun}) or MapSet.member?(set, {:any, fun}))
  end

  defp named do
    case Process.get(:gla_named) do
      nil ->
        mods = value_mods(nil)

        set = MapSet.new(named_pairs(mods, mods))

        # ... or as an atom in the arguments the scenario gives its processes
        set =
          for a <- atoms_in(Process.get(:gla_named_given)),
              into: set,
              do: {:any, a}

        Process.put(:gla_named, set)
        set

      set ->
        set
    end
  end

  defp atoms_in(a) when is_atom(a), do: [a]
  defp atoms_in(t) when is_tuple(t), do: atoms_in(Tuple.to_list(t))
  defp atoms_in([h | t]), do: atoms_in(h) ++ atoms_in(t)
  defp atoms_in(m) when is_map(m) and not is_struct(m), do: atoms_in(Map.to_list(m))
  defp atoms_in(_), do: []

  defp named_in(def, mods) do
    atom = fn f -> :cerl.is_literal(f) and is_atom(:cerl.concrete(f)) end
    module = fn x -> :cerl.is_literal(x) and :cerl.concrete(x) in mods end

    # what stands where the arguments of an {M, F, Args} are: not a number,
    # an atom or another literal that is no list
    args = fn z -> not :cerl.is_literal(z) or is_list(:cerl.concrete(z)) end

    triple = fn x, f, z ->
      cond do
        not (atom.(f) and args.(z)) -> []
        :cerl.type(x) == :var -> [{:any, :cerl.concrete(f)}]
        module.(x) -> [{:cerl.concrete(x), :cerl.concrete(f)}]
        true -> []
      end
    end

    triples = fn list ->
      list
      |> Enum.chunk_every(3, 1, :discard)
      |> Enum.flat_map(fn [x, f, z] -> triple.(x, f, z) end)
    end

    :cerl_trees.fold(
      fn node, acc ->
        case :cerl.type(node) do
          :tuple ->
            case :cerl.tuple_es(node) do
              [x, f, z] ->
                triple.(x, f, z) ++ acc

              [x, f] ->
                if module.(x) and atom.(f),
                  do: [{:cerl.concrete(x), :cerl.concrete(f)} | acc],
                  else: acc

              _ ->
                acc
            end

          :call ->
            triples.(:cerl.call_args(node)) ++ acc

          :apply ->
            triples.(:cerl.apply_args(node)) ++ acc

          :literal ->
            named_in_term(:cerl.concrete(node), mods) ++ acc

          _ ->
            acc
        end
      end,
      [],
      def
    )
  end

  defp named_in_term({m, f, _} = t, mods) when is_atom(m) and is_atom(f),
    do: if(m in mods, do: [{m, f}], else: []) ++ named_in_term(Tuple.to_list(t), mods)

  defp named_in_term({m, f}, mods) when is_atom(m) and is_atom(f),
    do: if(m in mods, do: [{m, f}], else: [])

  defp named_in_term(t, mods) when is_tuple(t), do: named_in_term(Tuple.to_list(t), mods)
  defp named_in_term([h | t], mods), do: named_in_term(h, mods) ++ named_in_term(t, mods)

  defp named_in_term(m, mods) when is_map(m) and not is_struct(m),
    do: named_in_term(Map.to_list(m), mods)

  defp named_in_term(_, _), do: []

  defp exports(mod) do
    cache = Process.get(:gla_exports, %{})

    case cache do
      %{^mod => set} ->
        set

      _ ->
        set =
          case core_of(mod, Process.get(:gla_beam_dirs, [])) do
            {:ok, core} ->
              MapSet.new(:cerl.module_exports(core), &{:cerl.fname_id(&1), :cerl.fname_arity(&1)})

            :error ->
              nil
          end

        Process.put(:gla_exports, Map.put(cache, mod, set))
        set
    end
  end

  # function_exported?(Mod, Fun, Arity) with the name and arity written
  # out: known when compiling, for the module at hand or for each module
  # of the scenario that the variable can hold.
  defp comp_exported([m, f, a], env, ctx, {_, kf} = k) do
    answer = fn mod, fun, arity ->
      case real_exports(mod) do
        nil -> false
        set -> MapSet.member?(set, {fun, arity})
      end
    end

    bool = fn b -> {if(b, do: "True", else: "False"), no_fv()} end

    # (the BIF: two atoms and a small integer, negative ones too)
    wrong = fn node, right? -> :cerl.is_literal(node) and not right?.(:cerl.concrete(node)) end
    small = &(is_integer(&1) and &1 in -576_460_752_303_423_488..576_460_752_303_423_487)

    # function_exported_3 (bif.c) narrows a small integer to a 32-bit
    # int. Do this before either lookup, including when the function name
    # is computed. No export can match an arity outside 0..255.
    a =
      if :cerl.is_literal(a) and small.(:cerl.concrete(a)) do
        arity = Integer.mod(:cerl.concrete(a), 4_294_967_296)
        :cerl.c_int(if arity <= 255, do: arity, else: -1)
      else
        a
      end

    cond do
      wrong.(m, &is_atom/1) or wrong.(f, &is_atom/1) or wrong.(a, small) ->
        comp_list([m, f, a], env, ctx, fn _ -> on_err(ctx, {"TAtom(\"badarg\")", no_fv()}) end)

      # the name or the arity is a value: looked up among the exports of
      # the modules that can be meant
      not (:cerl.is_literal(f) and :cerl.is_literal(a)) ->
        mods =
          if :cerl.is_literal(m),
            do: [:cerl.concrete(m)],
            else: Enum.sort(value_mods(ctx.mod))

        triples =
          for mod <- mods,
              {fun, arity} <- Enum.sort(real_exports(mod) || []) do
            "<<#{str_atom(mod)}, #{str_atom(fun)}, TInt(#{arity})>>"
          end

        comp_list([m, f, a], env, ctx, fn vs ->
          with_names(vs, [], fn [{mc, _}, {fc, _}, {ac, _}] = vs ->
            k = reify(k)
            {_, kf} = k
            fv = fvs(vs)

            {yes, yfv} =
              kf.({"Bool(<<#{mc}, #{fc}, #{ac}>> \\in {#{Enum.join(triples, ", ")}})", fv})

            {other, ofv} =
              unsup("function_exported?/3 for a module that is not part of the scenario", ctx)

            {bad, bfv} = on_err(ctx, {"TAtom(\"badarg\")", no_fv()})

            {"IF ~(IsAtom(#{mc}) /\\ IsAtom(#{fc}) /\\ IsInt(#{ac}))\nTHEN #{bad}\n" <>
               "ELSE IF #{mc} \\in {#{Enum.map_join(mods, ", ", &str_atom/1)}}\nTHEN #{yes}\nELSE #{other}",
             fv |> MapSet.union(yfv) |> MapSet.union(ofv) |> MapSet.union(bfv)}
          end)
        end)

      :cerl.is_literal(m) ->
        kf.(bool.(answer.(:cerl.concrete(m), :cerl.concrete(f), :cerl.concrete(a))))

      true ->
        fun = :cerl.concrete(f)
        arity = :cerl.concrete(a)

        comp(
          m,
          env,
          ctx,
          big(fn v ->
            with_names([v], [], fn [{mc, mfv}] ->
              k = reify(k)
              {_, kf} = k

              {other, ofv} =
                unsup("function_exported?/3 for a module that is not part of the scenario", ctx)

              value_mods(ctx.mod)
              |> Enum.sort()
              |> Enum.reverse()
              |> Enum.reduce({other, MapSet.union(ofv, mfv)}, fn mod, {else_code, fv} ->
                {code, cfv} = kf.(bool.(answer.(mod, fun, arity)))

                {"IF #{mc} = #{str_atom(mod)}\nTHEN #{code}\nELSE #{else_code}",
                 MapSet.union(fv, cfv)}
              end)
              |> then(fn {code, fv} ->
                {bad, bfv} = on_err(ctx, {"TAtom(\"badarg\")", no_fv()})
                {"IF ~IsAtom(#{mc})\nTHEN #{bad}\nELSE #{code}", MapSet.union(fv, bfv)}
              end)
            end)
          end)
        )
    end
  end

  # Function.capture(Mod, Fun, Arity), and &mod.fun/1 with the module in a
  # variable: the closure that &Mod.fun/1 is, of the module and the
  # function that the values name (the same one, so the two are equal).
  # What they can name: as for a computed call.
  defp comp_make_fun([m, f, a], env, ctx, {_, kf} = k) do
    lit = fn node -> if :cerl.is_literal(node), do: {:ok, :cerl.concrete(node)}, else: :error end
    here = Process.get(:gla_loc)

    case {lit.(m), lit.(f), lit.(a)} do
      {{:ok, mod}, {:ok, fun}, {:ok, arity}}
      when is_atom(mod) and is_atom(fun) and arity in 0..255 ->
        kf.(remote_fun(mod, fun, arity, ctx))

      {lm, lf, la} ->
        mods = if match?({:ok, _}, lm), do: [elem(lm, 1)], else: Enum.sort(value_mods(ctx.mod))

        # (a function that is not exported can be captured as well: calling
        # it is what fails)
        candidates =
          for mod <- mods,
              is_atom(mod),
              {fun, arity} <- capturable(mod, lf, la),
              do: {mod, fun, arity}

        if length(candidates) > @max_computed do
          unsup(
            "Function.capture/3 with values: #{length(candidates)} functions could be meant (more than #{@max_computed})",
            ctx
          )
        else
          comp_list([m, f, a], env, ctx, fn vs ->
            with_names(vs, [], fn [{mc, _}, {fc, _}, {ac, _}] = vs ->
              k = reify(k)
              {_, kf} = k

              {other, ofv} =
                unsup(
                  "the capture of a function (&mod.fun/1, Function.capture/3) that is none of the scenario's, or whose name is not written next to a module in its code",
                  ctx
                )

              {code, fv} =
                Enum.reduce(Enum.reverse(candidates), {other, ofv}, fn {mod, fun, arity},
                                                                       {else_code, fv} ->
                  Process.put(:gla_loc, here)
                  {code, cfv} = kf.(remote_fun(mod, fun, arity, ctx))

                  {"IF #{mc} = #{str_atom(mod)} /\\ #{fc} = #{str_atom(fun)} /\\ #{ac} = TInt(#{arity})\nTHEN #{code}\nELSE #{else_code}",
                   MapSet.union(fv, cfv)}
                end)

              {bad, bfv} = on_err(ctx, {"TAtom(\"badarg\")", no_fv()})

              {"IF ~(IsAtom(#{mc}) /\\ IsAtom(#{fc}) /\\ IsInt(#{ac}) /\\ #{ac}.i \\in 0..255)\nTHEN #{bad}\nELSE #{code}",
               [fvs(vs), fv, bfv] |> Enum.reduce(&MapSet.union/2)}
            end)
          end)
        end
    end
  end

  # The functions of `mod` that such a capture can name.
  defp capturable(mod, {:ok, fun}, {:ok, arity}) do
    if is_atom(fun) and is_integer(arity) and
         (match?({:ok, _}, fun_def(mod, fun, arity)) or unexported?({mod, fun, arity})),
       do: [{fun, arity}],
       else: []
  end

  defp capturable(mod, fun, arity) do
    for {f, a} <- Enum.sort(exports(mod) || []),
        fun == {:ok, f} or (fun == :error and named?(mod, f)),
        arity in [:error, {:ok, a}],
        f not in [:module_info, :__info__, :behaviour_info],
        do: {f, a}
  end

  # `Mod:Fun(Args)` with the function name held in a variable: a choice
  # among the exported functions of that arity in the scenario's modules
  # (in the one module, if it is written out).
  defp comp_computed(m, f, args, env, ctx, k) do
    arity = length(args)
    here = Process.get(:gla_loc)

    mods =
      if :cerl.is_literal(m),
        do: [:cerl.concrete(m)],
        else: Enum.sort(value_mods(ctx.mod))

    candidates =
      for mod <- mods,
          set = exports(mod),
          set != nil,
          {fun, ^arity} <- Enum.sort(set),
          named?(mod, fun),
          fun not in [:module_info, :__info__, :behaviour_info],
          # A fixed module can dispatch back into a compiled loop,
          # as DeltaCrdt.AWLWWMap does with join_or_maps/4.
          {mod, fun, arity} not in ctx.stack or
            (:cerl.is_literal(m) and recursive?({mod, fun, arity})),
          do: {mod, fun}

    known = if :cerl.is_literal(m), do: :cerl.concrete(m)

    cond do
      candidates == [] and not closed?(known) and not private_mfas?() ->
        unsup(
          "call of a function held in a variable (no exported function of arity #{arity} in the scenario)",
          ctx
        )

      length(candidates) > @max_computed ->
        unsup(
          "call of a function held in a variable: #{length(candidates)} functions of arity #{arity} could be meant (more than #{@max_computed})",
          ctx
        )

      true ->
        comp_list([m, f | args], env, ctx, fn vs ->
          with_names(vs, [], fn [{mc, mfv}, {fc, ffv} | vs] ->
            k = reify(k)

            {other, other_fv} =
              private_or_other(
                mc,
                fc,
                arity,
                "TList(<<#{codes(vs)}>>)",
                known,
                ctx,
                "call of a function held in a variable that is not an exported function of the scenario"
              )

            Enum.reduce(
              Enum.reverse(candidates),
              {other, other_fv |> MapSet.union(mfv) |> MapSet.union(ffv)},
              fn {mod, fun}, {else_code, fv} ->
                Process.put(:gla_loc, here)
                {code, cfv} = inline_one_of(length(candidates), mod, fun, arity, vs, ctx, k)

                {"IF #{mc} = #{str_atom(mod)} /\\ #{fc} = #{str_atom(fun)}\nTHEN #{code}\nELSE #{else_code}",
                 MapSet.union(fv, cfv)}
              end
            )
          end)
        end)
    end
  end

  # Enum calls module.reduce/3 on the {:error, module} returned by
  # Enumerable.count, member? or slice. Only an implementation selected
  # by enumerable_dispatch can give it that module. Including unrelated
  # reducers here can pull in the whole task supervisor for a plain `in`.
  # A stub of the protocol or an implementation can name another module.
  defp callback_mods(Enum, :reduce, 3) do
    impls =
      if task_stream_impl?(),
        do: [GlaPlus.Models.TaskStream | @enumerable_impls],
        else: @enumerable_impls

    if Enum.any?(Process.get(:gla_stubs), fn {{mod, _, _}, _} ->
         mod == Enumerable or mod in impls
       end),
       do: value_mods(Enum),
       else: impls
  end

  defp callback_mods(caller, _, _), do: value_mods(caller)

  # `mod.fun(args)` with the module held in a variable: how a behaviour
  # calls its callback module. The module is one of the scenario's modules
  # that define fun/arity, so the call becomes a choice among them on the
  # value of the variable.
  defp comp_callback(m, fun, args, env, ctx, k) do
    arity = length(args)
    here = Process.get(:gla_loc)

    candidates =
      callback_mods(ctx.mod, fun, arity)
      |> Enum.filter(fn mod ->
        {mod, fun, arity} not in ctx.stack and
          (match?({:ok, _}, fun_def(mod, fun, arity)) or private?({mod, fun, arity}))
      end)
      # (what the prelude asks of the module of a :via name)
      |> Enum.filter(
        &(ctx.mod != GlaPlus.Prelude or {fun, arity} not in @via_callbacks or &1 in via_mods())
      )
      |> Enum.sort()

    if candidates == [] do
      unsup(
        "call to #{fun}/#{arity} of a module held in a variable (no module of the scenario defines it)",
        ctx
      )
    else
      comp_list([m | args], env, ctx, fn vs ->
        with_names(vs, [], fn [{mc, mfv} | vs] ->
          k = reify(k)

          {other, other_fv} =
            unsup("call to #{fun}/#{arity} of a module that is not part of the scenario", ctx)

          Enum.reduce(Enum.reverse(candidates), {other, MapSet.union(other_fv, mfv)}, fn mod,
                                                                                         {else_code,
                                                                                          fv} ->
            Process.put(:gla_loc, here)

            {code, cfv} =
              if unexported?({mod, fun, arity}),
                do: undef(mod, fun, "TList(<<#{codes(vs)}>>)", ctx),
                else: inline_one_of(length(candidates), mod, fun, arity, vs, ctx, k)

            {"IF #{mc} = #{str_atom(mod)}\nTHEN #{code}\nELSE #{else_code}",
             MapSet.union(fv, cfv)}
          end)
        end)
      end)
    end
  end

  # ---------------------------------------------------------------------
  # Loops whose body has effects
  #
  # A closure is normally an operator without effects. But a loop such as
  #
  #     Enum.each(peers, fn p -> send(p, msg) end)
  #
  # sends once per element, and every send must be its own step. When the
  # closure is written at the call and its body (or something it calls) has
  # an effect, the loop is compiled in place instead: a segment that holds
  # the remaining elements and the accumulator in its environment, runs the
  # body for the first element as ordinary process code, and re-enters
  # itself from the body's continuation.

  @loops %{
    {Enum, :each, 2} => {:each, [:list, :fun]},
    {Enum, :reduce, 3} => {:reduce, [:list, :acc, :fun]},
    {Enum, :map, 2} => {:map, [:list, :fun]},
    {:lists, :foreach, 2} => {:each, [:fun, :list]},
    {:lists, :foldl, 3} => {:reduce, [:fun, :acc, :list]},
    {:lists, :map, 2} => {:map, [:fun, :list]}
  }

  # Calls into the runtime (kernel operator SysCall): which operation, and
  # which of the call's arguments (by position, or a literal) it takes.
  @spawn_arity if(List.to_integer(:erlang.system_info(:otp_release)) >= 29,
                 do: "TAtom(\"strict\")",
                 else: "TAtom(\"lax\")"
               )
  @exit_args if(List.to_integer(:erlang.system_info(:otp_release)) >= 28,
               do: [0, 1],
               else: [0, 1, "False"]
             )
  @sys %{
    {:erlang, :disconnect_node, 1} => {"disconnect", [0]},
    {Node, :disconnect, 1} => {"disconnect", [0]},
    {GlaPlus.Node, :stop, 1} => {"node_stop", [0]},
    {GlaPlus.Node, :start, 1} => {"node_start", [0]},
    {:erlang, :nodes, 1} => {"nodes", [0]},
    {Node, :list, 1} => {"nodes", [0]},
    {:net_kernel, :monitor_nodes, 1} => {"node_monitor", [0]},
    {:net_kernel, :monitor_nodes, 2} => {"node_monitor", [0, 1]},
    {Node, :connect, 1} => {"connect", [0]},
    {:erlang, :monitor_node, 2} => {"monitor_node", [0, 1]},
    {Node, :monitor, 2} => {"monitor_node", [0, 1]},
    {:net_kernel, :connect_node, 1} => {"connect", [0]},
    {:erlang, :process_flag, 2} => {"flag", [0, 1]},
    {:erlang, :link, 1} => {"link", [0]},
    {:erlang, :unlink, 1} => {"unlink", [0]},
    {:erlang, :monitor, 2} => {"monitor", [0, 1]},
    {:erlang, :monitor, 3} => {"monitor", [0, 1, 2]},
    {Process, :monitor, 2} => {"monitor", ["TAtom(\"process\")", 0, 1]},
    {:erlang, :group_leader, 0} => {"group_leader", []},
    {:erlang, :group_leader, 2} => {"set_group_leader", [0, 1]},
    {Process, :group_leader, 0} => {"group_leader", []},
    {Process, :group_leader, 2} => {"set_group_leader", [1, 0]},
    {GlaPlus.Prelude, :erpc_request, 3} => {"erpc", [0, 1, 2]},
    {:erlang, :alias, 0} => {"alias", []},
    {:erlang, :alias, 1} => {"alias", [0]},
    {:erlang, :unalias, 1} => {"unalias", [0]},
    {Process, :alias, 0} => {"alias", []},
    {Process, :alias, 1} => {"alias", [0]},
    {Process, :unalias, 1} => {"unalias", [0]},
    {:erlang, :demonitor, 1} => {"demonitor", [0]},
    {:erlang, :demonitor, 2} => {"demonitor", [0, 1]},
    {:erlang, :make_ref, 0} => {"make_ref", []},
    {:erlang, :read_timer, 1} => {"read_timer", [0]},
    {Process, :read_timer, 1} => {"read_timer", [0]},
    {:persistent_term, :put, 2} => {"pt_put", [0, 1]},
    {:persistent_term, :get, 1} => {"pt_get", [0]},
    {:persistent_term, :get, 2} => {"pt_get", [0, 1]},
    {:persistent_term, :erase, 1} => {"pt_erase", [0]},
    {:counters, :new, 2} => {"cnt_new", [0, 1, "TAtom(\"counters\")"]},
    {:atomics, :new, 2} => {"cnt_new", [0, 1, "TAtom(\"atomics\")"]},
    {:counters, :get, 2} => {"counter", ["\"get\"", 0, 1]},
    {:counters, :add, 3} => {"counter", ["\"add\"", 0, 1, 2]},
    {:counters, :sub, 3} => {"counter", ["\"sub\"", 0, 1, 2]},
    {:counters, :put, 3} => {"counter", ["\"put\"", 0, 1, 2]},
    {:atomics, :get, 2} => {"cnt", ["\"get\"", 0, 1]},
    {:atomics, :add, 3} => {"cnt", ["\"add\"", 0, 1, 2]},
    {:atomics, :sub, 3} => {"cnt", ["\"sub\"", 0, 1, 2]},
    {:atomics, :put, 3} => {"cnt", ["\"put\"", 0, 1, 2]},
    {:atomics, :add_get, 3} => {"cnt", ["\"add_get\"", 0, 1, 2]},
    {:atomics, :sub_get, 3} => {"cnt", ["\"sub_get\"", 0, 1, 2]},
    {:atomics, :exchange, 3} => {"cnt", ["\"exchange\"", 0, 1, 2]},
    {:atomics, :compare_exchange, 4} => {"cnt", ["\"cas\"", 0, 1, 2, 3]},
    {:erlang, :send_after, 3} => {"send_after", [0, 1, 2]},
    {:erlang, :start_timer, 3} => {"start_timer", [0, 1, 2]},
    # (abs: true matters with the scenario's clock only)
    {:erlang, :start_timer, 4} => {"start_timer", [0, 1, 2, 3]},
    {:erlang, :send_after, 4} => {"send_after", [0, 1, 2, 3]},
    {Process, :send_after, 4} => {"send_after", [2, 0, 1, 3]},
    {:erlang, :cancel_timer, 1} => {"cancel_timer", [0]},
    {:erlang, :cancel_timer, 2} => {"cancel_timer", [0, 1]},
    {:erlang, :exit, 2} => {"exit", @exit_args},
    {:erlang, :exit_signal, 2} => {"exit_signal", [0, 1]},
    {:erlang, :garbage_collect, 1} => {"alive", [0]},
    {:erlang, :is_process_alive, 1} => {"alive", [0]},
    {Process, :flag, 2} => {"flag", [0, 1]},
    {Process, :link, 1} => {"link", [0]},
    {Process, :unlink, 1} => {"unlink", [0]},
    {Process, :monitor, 1} => {"monitor", ["TAtom(\"process\")", 0]},
    {Process, :demonitor, 1} => {"demonitor", [0]},
    {Process, :demonitor, 2} => {"demonitor", [0, 1]},
    {Process, :send_after, 3} => {"send_after", [2, 0, 1]},
    {Process, :cancel_timer, 1} => {"cancel_timer", [0]},
    # (Elixir 1.21: erlang:exit_signal/2; before: erlang:exit/2 -- what the
    # running Elixir rewrites the call to)
    {Process, :exit, 2} =>
      {if(match?({:erlang, :exit_signal}, :elixir_rewrite.inline(Process, :exit, 2)),
         do: "exit_signal",
         else: "exit"
       ), @exit_args},
    {Process, :alive?, 1} => {"alive", [0]},
    # a process started during the run takes one of the scenario's spare
    # processes (bounds: max_spawns)
    # (a function that takes arguments: a process that ends with badarity;
    # spawn_link/1 of OTP 29 is badarg in the caller)
    {:erlang, :spawn, 1} => {"spawn", [0, "TAtom(\"none\")"]},
    {:erlang, :spawn_link, 1} => {"spawn", [0, "TAtom(\"link\")", @spawn_arity]},
    {:erlang, :spawn_monitor, 1} => {"spawn", [0, "TAtom(\"monitor\")"]},
    {GlaPlus.Prelude, :spawn_link_monitor, 1} => {"spawn", [0, "TAtom(\"link_monitor\")"]},
    {GlaPlus.Prelude, :spawn_tagged, 2} => {"spawn", [0, 1]},
    # (spawn_opt/2 takes a function of any arity on every release)
    {GlaPlus.Prelude, :spawn_any, 2} => {"spawn", [0, 1, "TAtom(\"lax\")"]},
    {:proc_lib, :spawn, 1} => {"spawn", [0, "TAtom(\"none\")"]},
    {:proc_lib, :spawn_link, 1} => {"spawn", [0, "TAtom(\"link\")"]},
    # names given during the run
    {:erlang, :register, 2} => {"register", [0, 1]},
    {GlaPlus.Prelude, :stop_request, 3} => {"stopreq", [0, 1, 2]},
    {GlaPlus.Prelude, :rg_new, 3} => {"rg_new", [0, 1, 2]},
    {GlaPlus.Prelude, :rg_register, 3} => {"rg_register", [0, 1, 2]},
    {GlaPlus.Prelude, :rg_unregister, 2} => {"rg_unregister", [0, 1]},
    {GlaPlus.Prelude, :rg_lookup, 2} => {"rg_lookup", [0, 1]},
    {GlaPlus.Prelude, :rg_keys, 2} => {"rg_keys", [0, 1]},
    {GlaPlus.Prelude, :rg_count, 1} => {"rg_count", [0]},
    {GlaPlus.Prelude, :rg_own, 2} => {"rg_own", [0, 1]},
    {GlaPlus.Prelude, :rg_set, 3} => {"rg_set", [0, 1, 2]},
    {GlaPlus.Prelude, :rg_meta, 2} => {"rg_meta", [0, 1]},
    {GlaPlus.Prelude, :rg_put_meta, 3} => {"rg_put_meta", [0, 1, 2]},
    {GlaPlus.Prelude, :rg_whereis, 2} => {"rg_whereis", [0, 1]},
    {:erlang, :unique_integer, 0} => {"unique_int", []},
    {:erlang, :unique_integer, 1} => {"unique_int", [0]},
    {GlaPlus.Prelude, :pg_new, 2} => {"pg_new", [0, 1]},
    {GlaPlus.Prelude, :pg_join, 3} => {"pg_join", [0, 1, 2]},
    {GlaPlus.Prelude, :pg_leave, 3} => {"pg_leave", [0, 1, 2]},
    {GlaPlus.Prelude, :pg_members, 2} => {"pg_members", [0, 1]},
    {GlaPlus.Prelude, :pg_members_any, 2} => {"pg_members_any", [0, 1]},
    {GlaPlus.Prelude, :pg_local, 2} => {"pg_local", [0, 1]},
    {GlaPlus.Prelude, :pg_leave_strict, 3} => {"pg_leave_strict", [0, 1, 2]},
    {GlaPlus.Prelude, :pg_watch, 2} => {"pg_watch", [0, 1]},
    {GlaPlus.Prelude, :pg_unwatch, 2} => {"pg_unwatch", [0, 1]},
    {GlaPlus.Prelude, :pg_groups, 1} => {"pg_groups", [0]},
    {GlaPlus.Prelude, :gn_register, 3} => {"gn_register", [0, 1, 2]},
    {GlaPlus.Prelude, :gn_replace, 3} => {"gn_replace", [0, 1, 2]},
    {GlaPlus.Prelude, :gn_remove, 1} => {"gn_remove", [0]},
    {GlaPlus.Prelude, :gn_lookup, 1} => {"gn_lookup", [0]},
    {GlaPlus.Prelude, :gn_names, 0} => {"gn_names", []},
    {GlaPlus.Prelude, :gn_done, 0} => {"gn_done", []},
    {GlaPlus.Prelude, :gn_sync, 0} => {"gn_sync", []},
    {GlaPlus.Prelude, :gl_contact, 3} => {"gl_contact", [0, 1, 2]},
    {GlaPlus.Prelude, :gl_reply, 1} => {"gl_reply", [0]},
    {GlaPlus.Prelude, :gl_set, 2} => {"gl_set", [0, 1]},
    {GlaPlus.Prelude, :gl_del, 2} => {"gl_del", [0, 1]},
    {GlaPlus.Prelude, :gl_available, 2} => {"gl_available", [0, 1]},
    {GlaPlus.Prelude, :alias_tag, 1} => {"alias_tag", [0]},
    {GlaPlus.Prelude, :give_up_request, 1} => {"give_up_request", [0]},
    {GlaPlus.Prelude, :stop_timeout, 0} => {"stop_timeout", []},
    {:erlang, :unregister, 1} => {"unregister", [0]},
    {Process, :unregister, 1} => {"unregister", [0]}
  }

  defp sys_call?(mfa), do: is_map_key(@sys, mfa)

  defp builtin_exception?(mod) do
    name = Atom.to_string(mod)
    String.starts_with?(name, "Elixir.") and String.ends_with?(name, "Error")
  end

  defp exception_module?(mod),
    do: builtin_exception?(mod) and not MapSet.member?(Process.get(:gla_mods), mod)

  # The struct of an exception with its default fields, as code, and
  # whether it has a message: for a module whose exception/1 is the one
  # `defexception` writes (it calls nothing but __struct__/1, or struct!/2
  # before Elixir 1.21, and itself).
  defp default_exception(mod) do
    allowed = [
      {:local, :exception, 1},
      {:local, :__struct__, 1},
      # (Elixir before 1.21)
      {Kernel, :struct!, 2},
      {:erlang, :is_binary, 1},
      {:erlang, :is_list, 1},
      {:erlang, :error, 1},
      {:erlang, :error, 2}
    ]

    with {:module, _} <- Code.ensure_loaded(mod),
         true <- function_exported?(mod, :__struct__, 0),
         {:ok, def} <- fun_def(mod, :exception, 1),
         true <- Enum.all?(calls_of(def), &(&1 in allowed)),
         # (a stub of one of them, or of Kernel.struct!/2 inside)
         true <- Enum.all?(calls_of(def), &plain_call?(&1, mod)),
         struct = mod.__struct__(),
         {:ok, code} <- lit(struct) do
      {code, is_map_key(struct, :message)}
    else
      _ -> nil
    end
  end

  defp plain_call?({:local, fun, arity}, mod), do: stub(mod, fun, arity) == nil
  defp plain_call?(mfa, _mod), do: not stubbed?(mfa)

  defp calls_of(tree) do
    :cerl_trees.fold(
      fn node, acc ->
        case :cerl.type(node) do
          :apply ->
            op = :cerl.apply_op(node)

            if :cerl.is_c_fname(op),
              do: [{:local, :cerl.fname_id(op), :cerl.fname_arity(op)} | acc],
              else: [:unknown | acc]

          :call ->
            m = :cerl.call_module(node)
            f = :cerl.call_name(node)

            if :cerl.is_literal(m) and :cerl.is_literal(f),
              do: [{:cerl.concrete(m), :cerl.concrete(f), :cerl.call_arity(node)} | acc],
              else: [:unknown | acc]

          _ ->
            acc
        end
      end,
      [],
      tree
    )
  end

  @effects @erpc_mfa ++
             Map.keys(@sys) ++
             [{:erlang, :spawn_opt, 4} | @spawn3] ++
             Map.keys(@prelude) ++
             @starts ++
             [
               {GlaPlus.Prelude, :multi_send, 2},
               {GlaPlus.Prelude, :via_call_pid, 4},
               {GlaPlus.Prelude, :via_spawn, 4},
               {GlaPlus.Prelude, :via_spawn, 5},
               {GenServer, :call, 2},
               {GenServer, :call, 3},
               {GenServer, :cast, 2},
               {GenServer, :reply, 2},
               {:gen_server, :call, 2},
               {:gen_server, :call, 3},
               {:gen_server, :cast, 2},
               {:gen_server, :reply, 2},
               {:gen_statem, :call, 2},
               {:gen_statem, :call, 3},
               {:gen_statem, :cast, 2},
               {:gen_statem, :reply, 2},
               {:erlang, :send, 2},
               {:erlang, :send, 3},
               {Process, :send, 3},
               {:erlang, :!, 2},
               {GlaPlus.Model, :choose, 1},
               # a lookup of a name: the name can be given up before the next step
               {GenServer, :whereis, 1},
               {Process, :whereis, 1},
               {:erlang, :whereis, 1},
               # ... and what process_info/2 tells (the items the model has)
               {Process, :info, 2},
               {:erlang, :process_info, 2}
             ]

  @doc "Whether a call ends the current step (a send, a call, a runtime operation)."
  def effect_call?(mfa), do: mfa in @effects

  @doc "Whether a call is a loop whose closure may contain effects."
  def loop_call?(mfa), do: is_map_key(@loops, mfa)

  @doc """
  For the census: can a closure with effects be handed to this function?
  To the loops compiled in place; to the functions of the library modules
  that are translated from their source (those of Stream too: a scenario
  whose code hands such a closure to Stream enumerates with effects); to
  :maps fold / map / filter / foreach, which go over a list of pairs; and
  to what starts a process with it.
  """
  def effect_closure_ok?({mod, fun, arity} = mfa) do
    loop_call?(mfa) or
      (mod == :maps and {fun, arity} in [{:fold, 3}, {:foreach, 2}, {:map, 2}, {:filter, 2}]) or
      (mod == :erlang and {fun, arity} in [spawn: 1, spawn_link: 1, spawn_monitor: 1]) or
      (mod == Task and
         {fun, arity} in [async: 1, start: 1, start_link: 1, async_stream: 2, async_stream: 3]) or
      (mod == Task.Supervisor and
         fun in [:async, :async_nolink, :start_child, :async_stream, :async_stream_nolink]) or
      (mod in @library and (not is_map_key(@intrinsics, mfa) or elem(@intrinsics[mfa], 1)))
  end

  # `let f = fun ... in` (how Elixir passes a closure to a call): keep the
  # closure's code with the variable, so a loop can compile it in place.
  defp remember_fun(env, [var], arg) do
    if :cerl.type(arg) == :fun,
      do: Map.put(env, {:gla_fun, :cerl.var_name(var)}, arg),
      else: env
  end

  defp remember_fun(env, _vars, _arg), do: env

  defp known_fun(node, env) do
    case :cerl.type(node) do
      :fun -> node
      :var -> Map.get(env, {:gla_fun, :cerl.var_name(node)})
      _ -> nil
    end
  end

  defp loop_shape(mod, fun, args, env, %{mode: :code} = ctx) do
    mfa = {mod, fun, length(args)}

    with {kind, roles} <- @loops[mfa],
         false <- stubbed?(mfa) or from_source?(mfa),
         parts = Map.new(Enum.zip(roles, args)),
         node when node != nil <- known_fun(parts.fun, env),
         parts = %{parts | fun: node},
         true <- length(:cerl.fun_vars(parts.fun)) == if(kind == :reduce, do: 2, else: 1),
         true <- stepful?(:cerl.fun_body(parts.fun), ctx.mod) do
      {kind, parts}
    else
      _ -> nil
    end
  end

  defp loop_shape(_mod, _fun, _args, _env, _ctx), do: nil

  # The functions named in a literal (&Mod.fun/arity), wherever in it.
  defp literal_funs(f) when is_function(f) do
    info = Function.info(f)
    if info[:type] == :external, do: [{info[:module], info[:name], info[:arity]}], else: []
  end

  defp literal_funs(t) when is_tuple(t), do: t |> Tuple.to_list() |> literal_funs()
  defp literal_funs([h | t]), do: literal_funs(h) ++ literal_funs(t)
  defp literal_funs(m) when is_map(m), do: m |> :maps.to_list() |> literal_funs()
  defp literal_funs(_), do: []

  # Can this code call a closure that is not written in it: one it is
  # given, one it captured, one it got from a function or out of a term?
  # Itself, or in a function it calls however far down, or by handing one
  # to a library function that calls it. What such a call does (does it
  # end steps?) is known only when it happens, so the code is there as
  # process code too, and the call decides (IsProcCall, MayProcFun).
  defp calls_closure?(body, mod, seen \\ MapSet.new()) do
    # `let f = fun ... in`: a closure written here. Its body is part of
    # this code, so calling it says nothing more.
    known =
      :cerl_trees.fold(
        fn node, acc ->
          with :let <- :cerl.type(node),
               [v] <- :cerl.let_vars(node),
               :fun <- :cerl.type(:cerl.let_arg(node)) do
            MapSet.put(acc, :cerl.var_name(v))
          else
            _ -> acc
          end
        end,
        MapSet.new(),
        body
      )

    # can this argument hold a closure that calls for more than a look at
    # the code here?
    given? = fn arg ->
      case :cerl.type(arg) do
        :fun ->
          false

        :var ->
          case :cerl.var_name(arg) do
            {f, a} when is_atom(f) and is_integer(a) -> calls_closure_target?({mod, f, a}, seen)
            name -> not MapSet.member?(known, name)
          end

        :literal ->
          Enum.any?(literal_funs(:cerl.concrete(arg)), &calls_closure_target?(&1, seen))

        _ ->
          true
      end
    end

    :cerl_trees.fold(
      fn node, acc ->
        acc or
          case :cerl.type(node) do
            :apply ->
              op = :cerl.apply_op(node)
              :cerl.type(op) == :fun or given?.(op)

            :call ->
              m = :cerl.call_module(node)
              f = :cerl.call_name(node)
              args = :cerl.call_args(node)

              if :cerl.is_literal(m) and :cerl.is_literal(f) do
                mfa = {:cerl.concrete(m), :cerl.concrete(f), length(args)}

                case {mfa, intrinsic(mfa)} do
                  {{:erlang, :apply, 2}, _} ->
                    given?.(hd(args))

                  # (apply(erlang, apply, [F, Args]) is one of these)
                  {{:erlang, :apply, 3}, _} ->
                    [am, af, list] = args

                    case {:cerl.is_literal(am) and :cerl.is_literal(af), list_elements(list)} do
                      {true, {:ok, elems}} ->
                        calls_closure_target?(
                          {:cerl.concrete(am), :cerl.concrete(af), length(elems)},
                          seen
                        )

                      _ ->
                        true
                    end

                  # (Enum over a stream calls the closures of the stream)
                  {{Enum, _, _}, {_, self?, _}} ->
                    Process.get(:gla_lazy_enum) == true or (self? and Enum.any?(args, given?))

                  {_, {_, self?, _}} ->
                    self? and Enum.any?(args, given?)

                  _ ->
                    calls_closure_target?(mfa, seen)
                end
              else
                true
              end

            _ ->
              false
          end
      end,
      false,
      body
    )
  end

  defp calls_closure_target?(mfa, seen \\ MapSet.new()) do
    key = {:gla_effect_target, :calls_closure, mfa}
    reached(key, true, MapSet.size(seen) == 0, fn -> calls_closure_target1(mfa, seen) end)
  end

  defp calls_closure_target1({mod, fun, arity}, seen) do
    {mod, fun} = stub(mod, fun, arity) || {mod, fun}
    mfa = {mod, fun, arity}

    cond do
      # (a protocol call for what the value is: the function of a stream)
      mod == Enumerable or mfa in [{:erlang, :apply, 2}, {:erlang, :apply, 3}] ->
        true

      intrinsic(mfa) != nil ->
        elem(intrinsic(mfa), 1) or (mod == Enum and Process.get(:gla_lazy_enum) == true)

      # (what starts a process with a closure does not call it)
      sys_call?(mfa) or mfa in @erpc_mfa or mfa in @spawn3 or mfa in @starts ->
        false

      is_map_key(@prelude, mfa) and not from_source?(mfa) ->
        {pf, defaults} = @prelude[mfa]
        calls_closure_in?({GlaPlus.Prelude, pf, arity + length(defaults)}, seen)

      translated?(mod, fun, arity) ->
        calls_closure_in?(mfa, seen)

      true ->
        false
    end
  end

  defp calls_closure_in?({mod, fun, arity} = mfa, seen) do
    case fun_def(mod, fun, arity) do
      {:ok, def} -> calls_closure?(:cerl.fun_body(def), mod, MapSet.put(seen, mfa))
      :error -> false
    end
  end

  # Does this code read a place where a closure can have been put: the
  # process dictionary, a table?
  defp reads_store?(body, mod, seen \\ MapSet.new()) do
    :cerl_trees.fold(
      fn node, acc ->
        acc or
          case :cerl.type(node) do
            :apply ->
              case :cerl.type(:cerl.apply_op(node)) == :var and
                     :cerl.var_name(:cerl.apply_op(node)) do
                {f, a} when is_atom(f) and is_integer(a) -> store_target?({mod, f, a}, seen)
                _ -> false
              end

            :call ->
              m = :cerl.call_module(node)
              f = :cerl.call_name(node)

              :cerl.is_literal(m) and :cerl.is_literal(f) and
                store_target?(
                  {:cerl.concrete(m), :cerl.concrete(f), length(:cerl.call_args(node))},
                  seen
                )

            _ ->
              false
          end
      end,
      false,
      body
    )
  end

  defp store_target?({mod, fun, arity} = mfa, seen) do
    cond do
      mod == :ets or is_map_key(@pdict, mfa) or mfa in [{:erlang, :get, 0}, {Process, :get, 0}] ->
        true

      not translated?(mod, fun, arity) ->
        false

      true ->
        reached(
          {:gla_effect_target, :reads_store, mfa},
          true,
          MapSet.size(seen) == 0,
          fn ->
            case fun_def(mod, fun, arity) do
              {:ok, def} -> reads_store?(:cerl.fun_body(def), mod, MapSet.put(seen, mfa))
              :error -> false
            end
          end
        )
    end
  end

  # A getter need not itself have effects. Its caller can call the closure
  # it returns, as in get.(:f).(n) with &Process.get/1 as an argument.
  defp store_reader?(body, mod),
    do: Process.get(:gla_hof_dynamic) == true and reads_store?(body, mod)

  defp store_reader_target?(mfa),
    do: Process.get(:gla_hof_dynamic) == true and store_target?(mfa, MapSet.new())

  # In a program that has closures with effects: code that calls a closure
  # and reads a place where one can be. Nothing it is given or captured
  # shows that closure.
  defp stored_closure?(body, mod) do
    Process.get(:gla_hof_dynamic) == true and calls_closure?(body, mod) and
      reads_store?(body, mod)
  end

  defp stored_closure_target?(mfa) do
    Process.get(:gla_hof_dynamic) == true and calls_closure_target?(mfa) and
      store_target?(mfa, MapSet.new())
  end

  # Does this code have something that ends a step: an effect, or with
  # tables shared between processes a use of a table? (Or can it call a
  # closure that has, which nothing outside shows?)
  defp stepful?(body, mod) do
    with_ets_steps(fn -> effectful?(body, mod, MapSet.new()) end) or stored_closure?(body, mod)
  end

  defp stepful_target?(mfa) do
    with_ets_steps(fn -> effect_target?(mfa, MapSet.new()) end) or stored_closure_target?(mfa)
  end

  defp with_ets_steps(fun) do
    Process.put(:gla_ets_steps, Process.get(:gla_shared_ets) == true)

    try do
      fun.()
    after
      Process.delete(:gla_ets_steps)
    end
  end

  # Does this code, or a function of the scenario it calls, have an effect?
  defp effectful?(body, mod, seen) do
    :cerl_trees.fold(
      fn node, acc ->
        acc or
          case :cerl.type(node) do
            :call ->
              m = :cerl.call_module(node)
              f = :cerl.call_name(node)

              args = :cerl.call_args(node)
              lit? = :cerl.is_literal(m) and :cerl.is_literal(f)

              cond do
                # apply(M, F, Args) whose target is a value: any function
                # of the scenario that could be meant
                lit? and
                    {:cerl.concrete(m), :cerl.concrete(f), length(args)} == {:erlang, :apply, 3} ->
                  [am, af, list] = args

                  arity =
                    case list_elements(list) do
                      {:ok, elems} -> length(elems)
                      :error -> nil
                    end

                  dynamic_effect?(mod, am, af, arity, seen)

                # Function.capture/3 and &mod.fun/1 with the module in a
                # variable: as the call of what is captured
                lit? and
                    {:cerl.concrete(m), :cerl.concrete(f), length(args)} ==
                      {:erlang, :make_fun, 3} ->
                  [am, af, n] = args

                  dynamic_effect?(
                    mod,
                    am,
                    af,
                    if(:cerl.is_literal(n), do: :cerl.concrete(n)),
                    seen
                  )

                lit? ->
                  effect_target?({:cerl.concrete(m), :cerl.concrete(f), length(args)}, seen)

                true ->
                  dynamic_effect?(mod, m, f, length(args), seen)
              end

            :apply ->
              op = :cerl.apply_op(node)

              with :var <- :cerl.type(op), {f, a} <- :cerl.var_name(op) do
                effect_target?({mod, f, a}, seen)
              else
                _ -> false
              end

            # A function that is not written here but named (&notify/1,
            # &Mod.notify/1, &Process.whereis/1): it is there to be
            # called, by this code or by what it is handed to. Core
            # Erlang has the name of a local one as a variable and the
            # other as a literal, alone or inside a tuple, list or map.
            :var ->
              case :cerl.var_name(node) do
                {f, a} when is_atom(f) and is_integer(a) -> effect_target?({mod, f, a}, seen)
                _ -> false
              end

            :literal ->
              Enum.any?(literal_funs(:cerl.concrete(node)), &effect_target?(&1, seen))

            :letrec ->
              match?({:ok, _}, receive_shape(node))

            _ ->
              false
          end
      end,
      false,
      body
    )
  end

  # A call whose module or function is a value: has one of the functions
  # it can mean (as comp_apply3 chooses them) an effect?
  defp dynamic_effect?(caller, m, f, arity, seen) do
    atom = fn node ->
      if :cerl.is_literal(node) and is_atom(:cerl.concrete(node)), do: :cerl.concrete(node)
    end

    own = MapSet.member?(Process.get(:gla_user_mods, MapSet.new()), caller)

    # As in effect_target?, a shared table access ends a process step
    # even when it is permitted inside the protected part of a try.
    key = {:gla_dyn_effect, Process.get(:gla_ets_steps), own, atom.(m), atom.(f), arity}

    case {MapSet.size(seen), Process.get(key)} do
      {0, known} when is_boolean(known) ->
        known

      _ ->
        mods = if atom.(m), do: [atom.(m)], else: Enum.sort(value_mods(caller))

        candidates =
          for mod <- mods,
              set = exports(mod),
              set != nil,
              {fun, a} <- Enum.sort(set),
              atom.(f) == fun or (atom.(f) == nil and named?(mod, fun)),
              arity == nil or arity == a,
              fun not in [:module_info, :__info__, :behaviour_info],
              do: {mod, fun, a}

        candidates =
          candidates ++
            for {_, _, a} = mfa <- named_starts(atom.(m), atom.(f)),
                arity == nil or arity == a,
                do: mfa

        result =
          length(candidates) <= @max_computed and Enum.any?(candidates, &effect_target?(&1, seen))

        if MapSet.size(seen) == 0, do: Process.put(key, result)
        result
    end
  end

  # (Is a function with an effect reached from this one? `seen` is empty
  # in the question itself and has the path to a function below it.)
  defp effect_target?(mfa, seen) do
    key = {:gla_effect_target, Process.get(:gla_ets_steps), mfa}
    reached(key, true, MapSet.size(seen) == 0, fn -> effect_target1(mfa, seen) end)
  end

  # One question of the kind "is a function with this property reached?"
  # visits every function once: one that was visited adds nothing,
  # whichever path came to it first. (With only the path to know what was
  # visited, functions that call each other took time exponential in their
  # number.) `found` is the answer for a function from which one is
  # reached; it holds whatever was visited on the way, and is kept. The
  # other one is kept when the whole question has it, for all functions
  # that were visited: below that it can mean "asked already".
  defp reached(key, found, whole?, fun) do
    visited = if whole?, do: %{}, else: Process.get(:gla_visited, %{})

    case Process.get(key) do
      nil when is_map_key(visited, key) ->
        not found

      nil ->
        Process.put(:gla_visited, Map.put(visited, key, true))
        r = fun.()

        cond do
          r == found -> Process.put(key, r)
          whole? -> for k <- [key | Map.keys(Process.get(:gla_visited))], do: Process.put(k, r)
          true -> :ok
        end

        r

      r ->
        r
    end
  end

  defp effect_target1({m, f, a}, seen) do
    {mod, fun, _} =
      mfa =
      case stub(m, f, a) do
        nil -> {m, f, a}
        {smod, sfun} -> {smod, sfun, a}
      end

    cond do
      mfa == {:erlang, :nodes, 0} and Process.get(:gla_distributed) ->
        true

      mfa in @effects ->
        true

      # yield_after: its return ends a step
      is_map_key(Process.get(:gla_yield_after, %{}), mfa) ->
        true

      # A full hash batch may finish with either of two results.
      mfa in [{:ets, :select, 1}, {:ets, :select, 3}] and Process.get(:gla_ets_steps) == false ->
        true

      # A named table reserves its name even without shared_ets.
      mfa in [{:ets, :new, 2}, {:ets, :delete, 1}] and Process.get(:gla_ets_steps) == false ->
        true

      mod == :ets and Process.get(:gla_ets_steps) == true and is_map_key(@ets, {fun, a}) ->
        true

      # a stream of tasks is enumerated with effects
      mod == Enumerable and Process.get(:gla_task_stream) == true ->
        effect_target?({GlaPlus.Models.TaskStream, fun, a}, seen)

      not MapSet.member?(Process.get(:gla_mods), mod) and not from_source?(mfa) ->
        false

      true ->
        case fun_def(mod, fun, a) do
          {:ok, def} -> effectful?(:cerl.fun_body(def), mod, MapSet.put(seen, mfa))
          :error -> false
        end
    end
  end

  defp comp_loop(kind, parts, env, ctx, {_, kf}) do
    node = parts.fun
    here = Process.get(:gla_loc)

    comp_list([parts.list | List.wrap(parts[:acc])], env, ctx, fn [list | given] ->
      Process.put(:gla_loc, here)

      acc0 =
        case {kind, given} do
          {:reduce, [acc]} -> acc
          {:each, []} -> {"TAtom(\"ok\")", no_fv()}
          {:map, []} -> {"Nil", no_fv()}
        end

      assume(
        "large integer maps use the running BEAM traversal order within the generated key range; other maps use key order"
      )

      # (the functions of :lists take a list only)
      {to_list, to_list_args} =
        if parts[:gla_mod] == :lists,
          do: {"GlaListArg", [list, {if(kind == :each, do: "TRUE", else: "FALSE"), no_fv()}]},
          else: {"EnumToList", [list]}

      bif(
        to_list,
        to_list_args,
        ctx,
        {:small,
         fn items0 ->
           name = fresh("S")
           items = fresh("x")
           acc = fresh("x")
           heap_now = heap()

           # what follows the loop, run when no element is left
           final =
             if kind == :each, do: {"TAtom(\"ok\")", no_fv()}, else: {acc, MapSet.new([acc])}

           {done, done_fv} = with_heap("h", fn -> kf.(final) end)

           captured =
             node
             |> :cerl_trees.free_variables()
             |> Enum.filter(&is_map_key(env, &1))
             |> Enum.map(&Map.fetch!(env, &1))

           # the loop's environment besides the elements and the accumulator
           rest =
             done_fv
             |> MapSet.union(fvs(captured))
             |> MapSet.union(MapSet.new(catch_caps(ctx)))
             |> MapSet.delete(items)
             |> MapSet.delete(acc)
             |> Enum.sort()

           # The body can call this segment before add_segment emits it.
           declare(name, 4)

           enter = fn items_code, acc_code, heap_code ->
             fields =
               ["#{items} |-> #{items_code}", "#{acc} |-> #{acc_code}"] ++
                 Enum.map(rest, &"#{&1} |-> #{&1}")

             "#{name}(self, [#{Enum.join(fields, ", ")}], TAtom(\"ok\"), #{heap_code})"
           end

           # the body's result decides the next accumulator
           next =
             big(fn {v, vfv} ->
               acc_code =
                 case kind do
                   :reduce -> v
                   :each -> acc
                   :map -> "TList(Append(#{acc}.l, #{v}))"
                 end

               {enter.("Tl(#{items})", acc_code, heap()),
                MapSet.union(vfv, MapSet.new([items, acc | rest]))}
             end)

           element = {"Hd(#{items})", MapSet.new([items])}

           args =
             if kind == :reduce,
               do: [element, {acc, MapSet.new([acc])}],
               else: [element]

           {step, _fv} =
             with_heap("h", fn ->
               bind_all(:cerl.fun_vars(node), args, env, fn env2 ->
                 comp(:cerl.fun_body(node), env2, ctx, next)
               end)
             end)

           Process.put(:gla_loc, here)

           add_segment(
             name,
             [items, acc | rest],
             "r",
             "IF #{items} = Nil\nTHEN #{done}\nELSE #{step}",
             "loop with effects at #{here}"
           )

           {ic, _} = items0
           {ac, _} = acc0
           {enter.(ic, ac, heap_now), MapSet.union(fvs([items0, acc0]), MapSet.new(rest))}
         end}
      )
    end)
  end

  defp dispatch(mod, fun, vs, ctx, {_, kf} = k) do
    arity = length(vs)
    note_part({mod, fun, arity})

    cond do
      # The scenario replaces this function by one written for the model.
      stub(mod, fun, arity) != nil ->
        stubbed(stub(mod, fun, arity), {mod, fun, arity}, vs, ctx, k)

      # The compiler has an operator for this function, which would hide a
      # stub or a module of the scenario (see hidden/1).
      from_source?({mod, fun, arity}) ->
        inline(mod, fun, arity, vs, ctx, k)

      # links, monitors, timers, references: the kernel's SysCall
      is_map_key(@sys, {mod, fun, arity}) ->
        {op, picks} = @sys[{mod, fun, arity}]

        args =
          Enum.map(picks, fn
            i when is_integer(i) -> Enum.at(vs, i)
            code -> {code, no_fv()}
          end)

        if op in ["send_after", "start_timer"] do
          update(&%{&1 | timer_sites: MapSet.put(&1.timer_sites, Process.get(:gla_loc))})

          assume(
            if(Process.get(:gla_clock) == true,
              do:
                "timers: a timer fires when the clock has reached its time, at most max_timer_fires times in a run; a timer cancelled with async: true may still fire afterwards",
              else:
                "timers: time is not modelled, a pending timer may fire at any moment, at most max_timer_fires times in a run; cancel_timer reports the full time as the time left; a timer cancelled with async: true may still fire afterwards"
            )
          )
        end

        if op in ["gn_register", "gn_replace"] and Process.get(:gla_distributed) do
          Process.put(:gla_spawns, true)

          assume(
            "custom :global resolvers: a remote callback starts without a separate RPC request or reply in flight. Once either name server abandons the exchange, the model discards the answer even if the callback finishes"
          )
        end

        if op == "erpc" do
          Process.put(:gla_spawns, true)

          # (the third argument is the mode: a literal of GlaPlus.Prelude)
          assume(
            if match?([_, _, {~S|TAtom("spawn")|, _}], args),
              do:
                "Node.spawn on another node: the process is one of max_spawns; the caller goes on with the pid when the process has told it, in a message that takes a place in the caller's mailbox until then (the BEAM's answer is a signal, not a message); no link and no monitor; an uncaught error ends the process with the bare reason, without a stacktrace; no run in which the connection goes is explored",
              else:
                ":erpc workers use max_spawns. A worker of a call ends as erpc:execute_call/4 does, with exit({Ref, return, Value}) or the exception in that place: the request's monitor reads the result from that reason, a process linked to the worker ends with it, and it is no crash of the worker. Exception stacks are empty."
          )
        end

        if op == "spawn" do
          Process.put(:gla_spawns, true)

          assume(
            "processes started during the run: at most max_spawns in a run; a started process is there when spawn returns and takes its first step at any later moment; an uncaught error ends it with the bare reason, without a stacktrace"
          )
        end

        if op in ["link", "exit", "monitor", "flag"] and !Process.get(:gla_async_signals) do
          assume(
            "exit signals take effect when sent: nothing runs between a death and the EXIT / DOWN messages and kills it causes" <>
              if(Process.get(:gla_distributed),
                do: " on its own node (those for another node are on their way like a message)",
                else: ""
              )
          )
        end

        effect(
          "OSys",
          [{inspect(op), no_fv()}, {"<<" <> codes(args) <> ">>", fvs(args)}],
          ctx,
          k,
          :choice
        )

      # proc_lib:stop/3 and erpc:multicall share a timeout across receives. The
      # kernel clock stays at zero in a scenario without a clock.
      {mod, fun, arity} == {GlaPlus.Prelude, :stop_time, 0} ->
        bif("ClockNow", [{heap(), MapSet.new()}], ctx, k)

      # with the scenario's clock; its unit is the millisecond, which is
      # also the native unit here
      Process.get(:gla_clock) == true and
          {mod, fun, arity} in [
            {System, :monotonic_time, 0},
            {System, :monotonic_time, 1},
            {:erlang, :monotonic_time, 0},
            {:erlang, :monotonic_time, 1}
          ] ->
        assume(
          "time: a clock in milliseconds (the native unit too) that jumps to the moment the next timer, receive timeout or call timeout is due; each of those happens when its time has come, then at any later moment; monotonic_time reads the clock"
        )

        # (bound at once: the heap of a later step has a later time)
        if arity == 0,
          do: bif("ClockNow", [{heap(), MapSet.new()}], ctx, k),
          else: bif("ClockIn", [{heap(), MapSet.new()} | vs], ctx, k)

      {mod, fun, arity} == {System, :convert_time_unit, 3} ->
        assume("time units: the native unit is the millisecond")
        bif("ConvertTime", vs, ctx, k)

      mod == :erlang and is_map_key(@bifs, {fun, arity}) ->
        float? = fun in [:/, :float]

        if float? and Process.get(:gla_floats) == :fractions,
          do:
            assume(
              "floats are exact fractions: arithmetic is exact (0.1 + 0.2 == 0.3), so a result that depends on how a double is rounded differs from the BEAM's"
            )

        if float? and Process.get(:gla_floats) != :fractions do
          unsup(@no_floats, ctx)
        else
          bif(@bifs[{fun, arity}], vs, ctx, k)
        end

      mod == :maps and is_map_key(@maps_bifs, {fun, arity}) ->
        bif(@maps_bifs[{fun, arity}], vs, ctx, k)

      intrinsic({mod, fun, arity}) != nil ->
        {op, self?, take} = intrinsic({mod, fun, arity})

        # (not only Enum: whatever lists a map lists it in this order)
        if mod == Enum or
             {mod, fun} in [
               {:maps, :keys},
               {:maps, :values},
               {:maps, :to_list},
               {:maps, :fold},
               {:maps, :map},
               {:maps, :filter},
               {:maps, :foreach},
               {Map, :keys},
               {Map, :values},
               {Map, :to_list},
               {MapSet, :to_list},
               {:sets, :to_list}
             ] do
          assume(
            "large integer maps use the running BEAM traversal order within the generated key range; other maps use key order"
          )
        end

        native = fn vs, k ->
          args = Enum.take(vs, take)

          cond do
            self? -> hbif(op, [{"self", no_fv()} | args], ctx, k)
            args == [] -> bif_value(op, ctx, k)
            true -> bif(op, args, ctx, k)
          end
        end

        # A function or a stream as the enumerable: the operators above
        # know lists, maps, MapSets and ranges. For those two the function
        # of Enum runs from its own source (written once), which goes
        # through the Enumerable protocol. Only in a scenario whose code
        # mentions Stream: the test at every call of Enum made TLC several
        # times slower on scenarios that have no stream at all.
        if Process.get(:gla_lazy_enum) == true and mod == Enum and arity >= 1 and
             ctx.mode != :guard and
             {Enum, fun, arity} not in ctx.stack and
             match?({:ok, _}, fun_def(Enum, fun, arity)) do
          with_names(vs, [], fn vs ->
            k = reify(k)
            {nat, nfv} = native.(vs, k)

            # (a stream of tasks has effects: the function of Enum runs as
            # process code then, where that is possible)
            {src, sfv} =
              if Process.get(:gla_task_stream) == true and ctx.mode == :code do
                proc = proc_operator({Enum, fun, arity}, Map.put(ctx, :hof, true))

                push_call(
                  {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
                   fvs(vs)},
                  ctx,
                  k,
                  "the call of Enum.#{fun}/#{arity}"
                )
              else
                hbif(rec_operator({Enum, fun, arity}, ctx), [{"self", no_fv()} | vs], ctx, k)
              end

            {"IF LazyEnum(#{elem(hd(vs), 0)})\nTHEN #{src}\nELSE #{nat}", MapSet.union(nfv, sfv)}
          end)
        else
          native.(vs, k)
        end

      mod == :erlang and fun == :error and arity in [2, 3] ->
        on_err(ctx, hd(vs))

      {mod, fun, arity} == {String.Chars, :to_string, 1} ->
        bif("StrOf", vs, ctx, k)

      {mod, fun, arity} == {:binary, :copy, 1} ->
        bif("BinIdentity", vs, ctx, k)

      {mod, fun, arity} == {:binary, :copy, 2} ->
        bif("BinCopyN", vs, ctx, k)

      {mod, fun, arity} == {:binary, :part, 3} ->
        bif("BifBinaryPart", vs, ctx, k)

      # with an encoding that is not known to be UTF-8, the name has to
      # be ASCII: there the encodings agree
      mod == :erlang and fun in [:atom_to_binary, :binary_to_atom, :binary_to_existing_atom] and
        arity == 2 and
          elem(Enum.at(vs, 1), 0) not in ["TAtom(\"utf8\")", "TAtom(\"unicode\")"] ->
        bif(@text_bifs[{fun, arity}] <> "Enc", vs, ctx, k)

      mod == :erlang and is_map_key(@text_bifs, {fun, arity}) ->
        bif(@text_bifs[{fun, arity}], Enum.take(vs, 1), ctx, k)

      # fun M:F/A made from values by a library (Task.Supervised makes one
      # for its log report when a task of a stream fails; of the scenario's
      # code: comp_make_fun)
      {mod, fun, arity} == {:erlang, :make_fun, 3} ->
        assume(
          "erlang:make_fun/3 (Function.capture/3) gives {:\"$fun\", m, f, a}: a value that can be passed on and compared, not called"
        )

        kf.({"TTup(<<TAtom(\"$fun\"), #{Enum.map_join(vs, ", ", &elem(&1, 0))}>>)", fvs(vs)})

      # The node of a process or reference.
      mod == :erlang and fun == :node and arity == 0 ->
        if Process.get(:gla_distributed),
          # (the heap may be the field of a result, `x12.h`: that variable is
          # then one the value needs where it is used, a join point included)
          do:
            kf.(
              {"#{heap()}.site", MapSet.new(Regex.scan(~r/\bx\d+\b/, heap()) |> Enum.map(&hd/1))}
            ),
          else: kf.({"TAtom(\"nonode@nohost\")", fvs(vs)})

      # (of a pid or a reference; of anything else it is badarg, which
      # makes a guard false)
      mod == :erlang and fun == :node and arity == 1 ->
        if Process.get(:gla_distributed),
          do: bif("ProcessNode", vs ++ [{heap(), no_fv()}], ctx, k),
          else: bif("NodeOf", vs, ctx, k)

      # A lookup of a name is a step of its own: the process behind the
      # name can end, or give the name up, before what the caller does next
      # with the pid. (It counts as an effect, so a function with a lookup
      # is cut into steps too, however it is reached: effectful?. Where no
      # step can be made the pass is not exhaustive: uncut_read.)
      {mod, fun, arity} == {GenServer, :whereis, 1} and ctx.mode not in [:fun, :guard] ->
        via_or(:via_whereis, vs, {"GlaViaAsk", hd(vs)}, ctx, k, fn vs, k ->
          effect(
            "OSys",
            [{"\"whereis_g\"", no_fv()}, {"<<" <> codes(vs) <> ">>", fvs(vs)}],
            ctx,
            k,
            :choice
          )
        end)

      {mod, fun, arity} == {GenServer, :whereis, 1} ->
        via_or(:via_whereis, vs, {"GlaViaAsk", hd(vs)}, ctx, k, fn vs, k ->
          [{x, fv}] = vs
          found = {"WhereisG(GlaRefHere(#{x}, #{heap()}), #{heap()})", fv}
          uncut_read("GlaWhereis", vs, ctx, k, [found])
        end)

      # is this a function of a module of the scenario (names by :via)?
      {mod, fun, arity} == {GlaPlus.Prelude, :via_known, 3} ->
        have =
          for m <- via_mods(),
              {f, a} <- @via_callbacks,
              {f, a} in exports(m),
              do: "<<#{str_atom(m)}, TAtom(\"#{f}/#{a}\")>>"

        bif("GlaViaKnown", vs ++ [{"{#{Enum.join(have, ", ")}}", no_fv()}], ctx, k)

      {mod, fun} == {GlaPlus.Prelude, :via_spawn} ->
        via_started(ctx)

        effect(
          "OSys",
          [{"\"start\"", no_fv()}, {"GlaViaStart(<<" <> codes(vs) <> ">>)", fvs(vs)}],
          ctx,
          k,
          :choice
        )

      {mod, fun, arity} == {GlaPlus.Prelude, :via_call_pid, 4} ->
        effect("OCallT", vs, ctx, k, :result)

      # process_info(self(), :links): supervisor.erl asks, to know whether
      # the EXIT message of a child that is gone is still to come. The other
      # end of a link can end or unlink before the caller does anything
      # else: a step of its own, as whereis/1 is.
      {mod, fun, arity} in [{Process, :info, 2}, {:erlang, :process_info, 2}] and
          elem(Enum.at(vs, 1), 0) == "TAtom(\"links\")" ->
        if ctx.mode in [:fun, :guard] do
          uncut_read("InfoLinks", [{"self", no_fv()}, hd(vs)], ctx, k)
        else
          effect(
            "OSys",
            [{"\"gla_info_links\"", no_fv()}, {"<<" <> codes([hd(vs)]) <> ">>", fvs([hd(vs)])}],
            ctx,
            k,
            :choice
          )
        end

      {mod, fun, arity} in [{Process, :info, 2}, {:erlang, :process_info, 2}] and
          elem(Enum.at(vs, 1), 0) == "TAtom(\"trap_exit\")" ->
        bif("InfoTrap", [{"self", no_fv()}, hd(vs), {heap(), MapSet.new()}], ctx, k)

      # Process.info(pid, :registered_name); other items are not modelled
      {mod, fun, arity} in [{Process, :info, 2}, {:erlang, :process_info, 2}] and
          elem(Enum.at(vs, 1), 0) == "TAtom(\"registered_name\")" ->
        {dead, none} =
          if mod == Process,
            do: {"TAtom(\"nil\")", "TTup(<<TAtom(\"registered_name\"), Nil>>)"},
            else: {"TAtom(\"undefined\")", "Nil"}

        # The request is a signal to that process: it arrives behind an
        # exit signal this process sent it before (as alive?/1 does). The
        # answer is a step of its own, as that of whereis/1.
        if ctx.mode in [:fun, :guard] do
          uncut_read("InfoRegName", [hd(vs), {dead, no_fv()}, {none, no_fv()}], ctx, k)
        else
          args = [hd(vs), {dead, no_fv()}, {none, no_fv()}]

          effect(
            "OSys",
            [{"\"gla_info_name\"", no_fv()}, {"<<" <> codes(args) <> ">>", fvs(args)}],
            ctx,
            k,
            :choice
          )
        end

      # the name a closure has for crash reports ($initial_call): no
      # meaning in the model
      {mod, fun, arity} == {:proc_lib, :get_label, 1} ->
        kf.({"TAtom(\"undefined\")", fvs(vs)})

      {mod, fun, arity} == {:erlang, :fun_info_mfa, 1} ->
        bif("FunMFA", vs, ctx, k)

      {mod, fun, arity} in [{Process, :whereis, 1}, {:erlang, :whereis, 1}] and
          ctx.mode not in [:fun, :guard] ->
        none = {"TAtom(\"#{if mod == Process, do: "nil", else: "undefined"}\")", no_fv()}
        args = vs ++ [none]

        effect(
          "OSys",
          [{"\"whereis_a\"", no_fv()}, {"<<" <> codes(args) <> ">>", fvs(args)}],
          ctx,
          k,
          :choice
        )

      {mod, fun, arity} in [{Process, :whereis, 1}, {:erlang, :whereis, 1}] ->
        none = if mod == Process, do: "nil", else: "undefined"

        uncut_read("WhereisA", vs ++ [{"TAtom(\"#{none}\")", no_fv()}], ctx, k)

      mod == Kernel and fun == :inspect and arity in [1, 2] ->
        assume(
          "inspect/1 prints integers, atoms, strings, tuples, lists and maps as Elixir does (no escapes, map keys in term order); pids, references and functions by their names in the model"
        )

        # (options change what is printed: only the two that cannot, for
        # what the model prints, are taken)
        if arity == 1,
          do: bif("Inspect", vs, ctx, k),
          else: bif("InspectOpts", vs, ctx, k)

      # what `rescue e ->` does to a caught reason
      {mod, fun, arity} == {Exception, :normalize, 3} ->
        bif("ExcNormalize", vs, ctx, k)

      # a text for people (a log line, the message of an error that is
      # passed on): what it says about the reason is not modelled
      {mod, fun, arity} == {Exception, :format_exit, 1} ->
        assume(
          "Exception.format_exit/1 gives the text \"an exit\" whatever the reason is: a program that compares or parses that text behaves differently"
        )

        kf.({literal!("an exit"), fvs(vs)})

      # raise/1 and reraise/2 with a message or an exception
      {mod, fun, arity} == {Kernel.Utils, :raise, 1} ->
        bif("UtilsRaise", vs, ctx, k)

      {mod, fun, arity} == {GlaPlus.Prelude, :gl_retry_delays, 1} ->
        bif("GlobalRetryDelays", vs, ctx, k)

      # A nondeterministic choice: the kernel makes one successor per option
      # and hands the chosen value to the continuation in its environment.
      {mod, fun, arity} == {GlaPlus.Model, :choose, 1} ->
        effect("OChoose", vs, ctx, k, :choice)

      # What the Logger macros expand to: "is this level enabled here?".
      # Answering no skips the message; logging has no effect on the model.
      {mod, fun, arity} == {Logger, :__should_log__, 2} ->
        assume("Logger calls are skipped")
        kf.({"TAtom(\"nil\")", no_fv()})

      # ... and what Erlang's ?LOG_ macros ask
      {mod, fun, arity} == {:logger, :allow, 2} ->
        assume("Logger calls are skipped")
        kf.({"False", no_fv()})

      {mod, fun, arity} in [{:erlang, :get_keys, 0}, {Process, :get_keys, 0}] ->
        assume(
          "the keys of the process dictionary come in term order (the BEAM's order is not specified)"
        )

        bif("PdKeys", [{heap(), MapSet.new()}], ctx, k)

      {mod, fun, arity} in [{:erlang, :get_keys, 1}, {Process, :get_keys, 1}] ->
        assume(
          "the keys of the process dictionary come in term order (the BEAM's order is not specified)"
        )

        bif("PdKeysOf", vs ++ [{heap(), MapSet.new()}], ctx, k)

      {mod, fun, arity} in [{:erlang, :get, 0}, {Process, :get, 0}] ->
        assume(
          "the keys of the process dictionary come in term order (the BEAM's order is not specified)"
        )

        bif("PdAll", [{heap(), MapSet.new()}], ctx, k)

      {mod, fun, arity} == {:erlang, :nodes, 0} ->
        if Process.get(:gla_distributed),
          do: effect("OSys", [{~s("nodes"), no_fv()}, {"<<>>", no_fv()}], ctx, k, :choice),
          else: kf.({"Nil", no_fv()})

      is_map_key(@pdict, {mod, fun, arity}) ->
        {op, none} = @pdict[{mod, fun, arity}]

        args =
          if none == :arg, do: vs, else: vs ++ [{"TAtom(\"#{none}\")", no_fv()}]

        hbif(op, args, ctx, k)

      mod == :ets and is_map_key(@ets, {fun, arity}) ->
        if Process.get(:gla_owner_ets_steps) do
          assume(
            "ets_steps: :owner -- a write of a table that has an heir, by its owner, ends a step (in the processes of extra_steps_in:), so that an exit signal can come between two writes; writes in code that could not be cut stay one step, and the result then says that it is not exhaustive"
          )
        end

        assume(
          if(Process.get(:gla_shared_ets) and not Process.get(:gla_owner_ets_steps),
            do:
              "ETS: tables may be used by any process the BEAM would allow, and each use of a table that others can see is a step of its own, except in code that is not cut into steps (a closure that a library function calls from an expression): uses there stay one step, and a pass that met them says it is not exhaustive",
            else:
              "ETS: tables are used by their owner only (use by another process stops the check; set shared_ets: true for it)"
          ) <>
            "; set tables are traversed in key order; select/1 goes on after the last key of an ordered_set, and for the other types stops the check when rows it had not handed out have changed since the batch before"
        )

        if fun == :select and arity in [1, 3] do
          assume(
            "ETS: a full final batch of an unbound hash scan can give a continuation or :\"$end_of_table\". The model assumes an unknown, fixed bucket layout per table"
          )
        end

        if {fun, arity} == {:info, 1} do
          assume(
            "ets:info/1 lists owner, size, type, protection, keypos, named_table, name, id and heir"
          )
        end

        vs =
          if fun in [:new, :whereis] or {fun, arity} == {:select, 1} do
            vs
          else
            [{table, fv} | rest] = vs
            [{"TabKey(#{heap()}, #{table})", fv} | rest]
          end

        hbif(@ets[{fun, arity}], [{"self", no_fv()} | vs], ctx, k)

      {mod, fun, arity} == {:erlang, :self, 0} ->
        kf.({"TPid(self)", no_fv()})

      mod == :erlang and fun in [:error, :exit, :throw] and arity == 1 ->
        on_err(ctx, hd(vs), {"TAtom(\"#{fun}\")", no_fv()})

      # raise with an explicit class (reraise, the end of an `after`)
      {mod, fun, arity} == {:erlang, :raise, 3} ->
        [class, reason, trace] = vs

        {raised, rfv} =
          on_err(
            ctx,
            {"WithTrace(#{elem(reason, 0)}, #{elem(trace, 0)})", fvs([reason, trace])},
            class
          )

        {returned, vfv} = kf.({"TAtom(\"badarg\")", no_fv()})

        {"IF ValidRaise(#{elem(class, 0)}, #{elem(trace, 0)}) THEN #{raised} ELSE #{returned}",
         MapSet.union(fvs(vs), MapSet.union(rfv, vfv))}

      # MyError.exception(message): the struct of a built-in exception.
      # Exception modules of the scenario are translated like other code.
      # What the exception/1 of `defexception` does: a message, or a
      # keyword list of fields, put into the struct with its defaults.
      # (An exception/1 written by hand is translated or stops the check.)
      fun == :exception and arity == 1 and exception_module?(mod) and
          default_exception(mod) != nil ->
        {defaults, message?} = default_exception(mod)

        bif(
          "ExceptionOf",
          [{defaults, no_fv()}, {if(message?, do: "TRUE", else: "FALSE"), no_fv()} | vs],
          ctx,
          k
        )

      {mod, fun, arity} in @starts and stub(mod, fun, arity) == nil ->
        Process.put(:gla_spawns, true)

        assume(
          "a GenServer started during the run takes a spare process (max_spawns); start and start_link return when its init/1 has returned; with timeout: t the start may give up before that (the process is killed, {:error, :timeout}), as often as the bound max_call_timeouts allows and never when it is 0; an init/1 that fails gives {:error, reason} with the bare reason, without a stacktrace"
        )

        # gen_server:start_link(Name, Module, Arg, Opts)
        {name, [m, arg | rest]} = if arity == 4, do: {[hd(vs)], tl(vs)}, else: {[], vs}
        opts = List.first(rest) || {"Nil", no_fv()}

        # (a name among the options is GenServer's; gen passes over it)
        opts =
          if mod != GenServer and arity == 3 and elem(opts, 0) != "Nil",
            do: {"GlaNoNames(#{elem(opts, 0)})", elem(opts, 1)},
            else: opts

        link = if fun == :start_link, do: "link", else: "none"

        # the modules that are started: their callbacks are compiled too
        started =
          case Regex.run(~r/^TAtom\("([^"]*)"\)$/, elem(m, 0)) do
            [_, name] -> MapSet.new([String.to_atom(name)])
            nil -> :any
          end

        Process.put(
          :gla_start_mods,
          case {Process.get(:gla_start_mods, MapSet.new()), started} do
            {:any, _} -> :any
            {_, :any} -> :any
            {a, b} -> MapSet.union(a, b)
          end
        )

        args = [m, arg, opts, {"TAtom(\"#{link}\")", no_fv()}] ++ name
        named = if name == [], do: {"GlaViaOpt", opts}, else: {"GlaViaAsk", hd(name)}

        via_or(:via_start, args, named, ctx, k, fn args, k ->
          effect(
            "OSys",
            [{"\"start\"", no_fv()}, {"<<" <> codes(args) <> ">>", fvs(args)}],
            ctx,
            k,
            :choice
          )
        end)

      mod in [GenServer, :gen_server, :gen_statem] and fun == :call and arity in [2, 3] ->
        assume(
          "GenServer.call timeouts are not modelled unless the scenario sets the bound max_call_timeouts: with it, a call with a finite timeout (the default 5 s included) may time out at any moment while it waits, that many times in a run; the request stays with the server and its late answer is dropped"
        )

        [to, req | rest] = vs

        # (gen_statem:call/2 waits for ever, and says so in its exit reason)
        default = if mod == :gen_statem, do: "TAtom(\"infinity\")", else: "TInt(5000)"
        tmo = List.first(rest) || {default, no_fv()}
        # what the exit reason of a failed call names: {Reason, {Module, call, Args}}
        shown = if mod != :gen_server or rest != [], do: [to, req, tmo], else: [to, req]

        mfa =
          {"TTup(<<#{str_atom(mod)}, TAtom(\"call\"), TList(<<#{codes(shown)}>>)>>)", fvs(shown)}

        via_or(:via_call, [to, req, tmo, mfa], {"GlaViaAsk", to}, ctx, k, fn args, k ->
          effect("OCallT", args, ctx, k, :result)
        end)

      mod in [GenServer, :gen_server, :gen_statem] and fun == :cast and arity == 2 ->
        via_or(:via_cast, vs, {"GlaViaAsk", hd(vs)}, ctx, k, fn vs, k ->
          effect("OCast", vs, ctx, k, {"TAtom(\"ok\")", no_fv()})
        end)

      mod in [GenServer, :gen_server, :gen_statem] and fun == :reply and arity == 2 ->
        effect("OReply", vs, ctx, k, {"TAtom(\"ok\")", no_fv()})

      {mod, fun, arity} in [{:erlang, :send, 2}, {:erlang, :!, 2}] ->
        effect("OSend", vs, ctx, k, List.last(vs))

      # Code.ensure_loaded/1: the modules of a scenario are there
      {mod, fun, arity} == {Code, :ensure_loaded, 1} ->
        assume("Code.ensure_loaded/1 finds every module it is asked for")
        kf.({"TTup(<<TAtom(\"module\"), #{elem(hd(vs), 0)}>>)", fvs(vs)})

      # erlang:module_loaded/1: there is no load state in the model
      {mod, fun, arity} == {:erlang, :module_loaded, 1} ->
        assume(
          "erlang:module_loaded/1 is true for every module of the scenario and of the libraries the model has (another module stops the check)"
        )

        mods = Enum.map_join(modelled_mods(), ", ", &str_atom/1)
        bif("ModuleLoaded", vs ++ [{"{#{mods}}", no_fv()}], ctx, k)

      {mod, fun, arity} == {GlaPlus.Prelude, :multi_send, 2} ->
        effect("OMultiSend", vs, ctx, k, {"TAtom(\"ok\")", no_fv()})

      # send/3: the options (noconnect, nosuspend) concern other nodes;
      # with `nodes:` noconnect decides whether a link is made, and what
      # the call returns
      {mod, fun, arity} in [{:erlang, :send, 3}, {Process, :send, 3}] ->
        bif(
          "SendOpts",
          [List.last(vs)],
          ctx,
          big(fn _ ->
            if Process.get(:gla_distributed) and noconnect?(List.last(vs)),
              do: effect("GlaOSendOpts", vs, ctx, k, :choice),
              else: effect("OSend", Enum.take(vs, 2), ctx, k, {"TAtom(\"ok\")", no_fv()})
          end)
        )

      # no heap to collect
      {mod, fun, arity} == {:erlang, :garbage_collect, 0} ->
        kf.({"True", fvs(vs)})

      MapSet.member?(Process.get(:gla_mods), mod) or mod in @library ->
        inline(mod, fun, arity, vs, ctx, k)

      true ->
        unsup("call to #{inspect(mod)}.#{fun}/#{arity}", ctx)
    end
  end

  # A read of something that other processes change, in code that cannot be
  # cut into steps (a closure that an operator calls): it is read with what
  # surrounds it, and a pass that met one says that it is not exhaustive
  # (GlaUncut, BatchProbe).
  # (`more`: what the operator takes after the heap)
  defp uncut_read(op, vs, ctx, k, more \\ []) do
    args = vs ++ [{heap(), no_fv()} | more]

    if ctx.mode == :fun,
      do: hbif("GlaUncut", [{"#{op}(#{codes(args)})", fvs(args)}], ctx, k, false),
      else: bif(op, args, ctx, k)
  end

  # An operator that may change the heap: it takes the current heap as its
  # last argument and returns OkH(value, heap) or Err(reason).
  defp hbif(op, vs, ctx, k, uses_tables \\ true) do
    # Giving a table away sends a message. Creating and deleting a named
    # table change the names available to others. Settle skips the yield
    # for unnamed tables when there was no shared use.
    {_, kf} =
      cond do
        op in ["EtsGiveAway", "EtsNew", "EtsDelete1"] -> step_end(ctx, k, true)
        uses_tables -> step_end(ets_trace(ctx, op, vs), k)
        true -> k
      end

    r = fresh("x")
    rv = {"#{r}.v", MapSet.new([r])}
    call = "#{op}(#{codes(vs)}, #{heap()})"
    batch = op in ["EtsSelect1", "EtsSelect3"]
    call = if batch and ctx.mode != :code, do: "GlaPlainBatch(#{call})", else: call

    {kc, kfv} =
      with_heap("#{r}.h", fn ->
        if batch and ctx.mode == :code,
          do: effect("GlaSelectStep", [{r, MapSet.new([r])}], ctx, k, :choice),
          else: kf.(rv)
      end)

    {ec, efv} = propagate(ctx, r, op)

    {bind_result(r, call, kc, ec),
     kfv |> MapSet.union(efv) |> MapSet.delete(r) |> MapSet.union(fvs(vs))}
  end

  # Only an actual yield survives Settle. Record its evaluated operands
  # in last.loc (outside the state view), never in a continuation.
  defp ets_trace(%{mode: :code} = ctx, op, [_, {table, _}, {key, _} | _])
       when op in ~w(EtsLookup EtsMember EtsLookupElement) do
    if Process.get(:gla_trace_ets) do
      Map.put(ctx, :ets_loc, ~s(<<"gla_ets", #{loc()}, "#{op}", #{table}, #{key}>>))
    else
      ctx
    end
  end

  defp ets_trace(ctx, _, _), do: ctx

  # With tables shared between processes, an operation on a table is
  # atomic and two of them are not: the step ends after everything that may
  # have used a table (an ETS call, a closure, a recursive function, a try),
  # and what follows is a step of its own. Inside code that cannot be cut
  # (a closure, the protected part of a try) several uses stay one step.
  defp step_end(ctx, k, always \\ false)

  defp step_end(%{mode: :code} = ctx, {_, kf} = k, always) do
    if always or Process.get(:gla_shared_ets),
      do: {:big, fn v -> effect("OYield", [], ctx, {:small, kf}, v) end},
      else: k
  end

  defp step_end(_ctx, k, _always), do: k

  # Binds the result of a call and branches on it.
  #
  # Not with LET: TLC binds LET lazily, and the first time it forces such a
  # value while computing successor states it analyses the "level" of the
  # bound expression by walking, without memoising, into every operator
  # that expression calls. For compiled code (long chains of bindings over
  # large operators) that is exponential. A variable bound by ranging over
  # a set is an evaluated value, so it is analysed in constant time. Hence
  # "the only element of { body : r \in {call} }".
  #
  # Not with that set either, since TLC's parser keeps every variable that
  # is bound by a set (here two a binding) in the level constraints of the
  # definition and of every definition that calls it, which for a large
  # program is more memory than there is. The parameter of a LAMBDA is
  # dropped at the end of the LAMBDA, and TLC evaluates the argument of an
  # operator that is passed (GlaBind in GlaLib) before it applies it.
  defp bind_result(r, call, ok_code, err_code) do
    bind_value(r, call, "IF #{r}.ok\n     THEN #{ok_code}\n     ELSE #{err_code}")
  end

  defp bind_value(r, call, body) do
    if System.get_env("GLA_BIND") == "choose" do
      "(CHOOSE gla_c \\in {(#{body}) : #{r} \\in {#{call}}} : TRUE)"
    else
      "GlaBind(#{call}, LAMBDA #{r} :\n     #{body})"
    end
  end

  # A zero-argument operator that returns a Result.
  defp bif_value(op, ctx, {_, kf}) do
    r = fresh("x")
    rv = {"#{r}.v", MapSet.new([r])}
    {kc, kfv} = kf.(rv)
    {ec, efv} = propagate(ctx, r)

    {bind_result(r, op, kc, ec), kfv |> MapSet.union(efv) |> MapSet.delete(r)}
  end

  # ---------------------------------------------------------------------
  # Closures and recursive functions
  #
  # Both become TLA+ operators that return Ok(value) or Err(reason) and
  # contain no effects. A closure value records which operator it is, its
  # arity and the values it captured; the generated ApplyFun dispatches.

  # `name`: the name the closure has inside itself (named_fun_shape)
  defp comp_fun(node, env, ctx, name \\ nil) do
    vars = :cerl.fun_vars(node)

    free =
      node
      |> :cerl_trees.free_variables()
      |> Enum.filter(&(is_map_key(env, &1) and &1 != name))
      |> Enum.sort_by(&inspect/1)

    caps = Enum.map(free, &Map.fetch!(env, &1))
    # The same `fn` is the same function wherever the code around it was
    # inlined: two closures it makes are equal when they captured equal
    # values, as on the BEAM. (The node carries the name the Erlang
    # compiler gave the fun, so two that read alike are still two.)
    key = {:fn, ctx.mod, node, free, Map.get(ctx, :rec)}

    id =
      case Process.get(:gla_remote_funs)[key] do
        nil -> define_closure(node, vars, free, ctx, key, name)
        id -> id
      end

    {"TFun(#{id}, #{length(vars)}, <<#{codes(caps)}>>)", fvs(caps)}
  end

  # Emit starts over with dynamic closure dispatch as soon as it is
  # needed. Only that first pass is disposable.
  defp effect_closure do
    if Process.get(:gla_hof_dynamic) == :probe, do: throw(:gla_effect_closure)
    Process.put(:gla_effect_closures, true)
  end

  defp define_closure(node, vars, free, ctx, key, name) do
    cap_params = for _ <- free, do: fresh("x")
    arg_params = for _ <- vars, do: fresh("x")

    # (what the bodies are compiled with, when the closure has its number)
    env2 = fn ->
      itself =
        if name do
          id = Map.fetch!(Process.get(:gla_remote_funs), key)
          code = "TFun(#{id}, #{length(vars)}, <<#{Enum.join(cap_params, ", ")}>>)"
          %{name => {code, MapSet.new(cap_params)}}
        else
          %{}
        end

      Map.new(Enum.zip(free, cap_params), fn {n, x} -> {n, {x, MapSet.new([x])}} end)
      |> Map.merge(itself)
      |> Map.merge(bind_params(vars, arg_params))
    end

    here = Process.get(:gla_loc)

    body = fn ->
      {body, _} =
        with_heap("h", fn ->
          comp(:cerl.fun_body(node), env2.(), %{ctx | mode: :fun}, fun_tail())
        end)

      Process.put(:gla_loc, here)
      body
    end

    # A closure with effects is compiled a second time, as process code:
    # that is what a call from process code runs (through a return frame).
    # So is one that calls a closure it was given, which may have effects.
    eff = stepful?(:cerl.fun_body(node), ctx.mod)
    if eff, do: effect_closure()

    proc =
      if eff or calls_closure?(:cerl.fun_body(node), ctx.mod) do
        fn ->
          {pbody, _} =
            with_heap("h", fn -> comp(:cerl.fun_body(node), env2.(), proc_ctx(ctx), tail_k()) end)

          Process.put(:gla_loc, here)
          pbody
        end
      end

    register_fun(
      length(vars),
      cap_params ++ arg_params,
      body,
      "fn at #{here}",
      proc,
      eff,
      not eff and store_reader?(:cerl.fun_body(node), ctx.mod),
      nil,
      key
    )
  end

  # &name/arity of a local function, as a closure that captures nothing.
  defp local_fun(mod, f, a) do
    args = for i <- 1..a//1, do: :cerl.c_var(:"gla$arg#{i}")
    call = :cerl.c_apply(:cerl.c_fname(f, a), args)
    named_fun({:local, mod, f, a}, mod, "&#{f}/#{a}", args, call, nil, {mod, f, a})
  end

  # &Mod.name/arity, as a closure that captures nothing. The same reference
  # is the same value wherever it is written.
  defp remote_fun(mod, f, a, ctx) do
    args = for i <- 1..a//1, do: :cerl.c_var(:"gla$arg#{i}")
    call = :cerl.c_call(:cerl.c_atom(mod), :cerl.c_atom(f), args)
    what = "&#{inspect(mod)}.#{f}/#{a}"
    named_fun({:remote, mod, f, a}, ctx.mod, what, args, call, {mod, f, a}, {mod, f, a})
  end

  # A function that is named and not written out: a closure whose body is
  # the call. (Of its own, not of the place it is named at: the function
  # can be the one it is named in.) As process code too where a call can
  # end a step, as for `fn` (define_closure).
  defp named_fun(key, mod, what, vars, call, mfa, target) do
    case Process.get(:gla_remote_funs)[key] do
      nil ->
        here = Process.get(:gla_loc)
        params = for _ <- vars, do: fresh("x")
        env = bind_params(vars, params)

        body = fn mode, k ->
          fn ->
            {code, _} =
              with_heap("h", fn ->
                comp(call, env, %{mod: mod, stack: [], mode: mode, rec: false}, k.())
              end)

            Process.put(:gla_loc, here)
            code
          end
        end

        eff = stepful_target?(target)
        if eff, do: effect_closure()
        proc = if eff or calls_closure_target?(target), do: body.(:code, &tail_k/0)

        id =
          register_fun(
            length(vars),
            params,
            body.(:fun, &fun_tail/0),
            what,
            proc,
            eff,
            not eff and store_reader_target?(target),
            mfa,
            key
          )

        {"TFun(#{id}, #{length(vars)}, <<>>)", no_fv()}

      id ->
        {"TFun(#{id}, #{length(vars)}, <<>>)", no_fv()}
    end
  end

  # Process code called through a return frame starts afresh: no handler
  # of the code around it, no loop of the code around it.
  defp proc_ctx(ctx), do: %{mod: ctx.mod, stack: ctx.stack, mode: :code, rec: false}

  # `eff`: the closure has effects of its own. One that is process code
  # only because it calls a closure it captured has effects when that one has.
  defp register_fun(arity, params, body, what, proc, eff, store, mfa, key) do
    st = Process.get(:gla_state)
    id = length(st.funs) + 1
    op = "F#{id}"
    pop = if proc, do: "PF#{id}"
    ncap = length(params) - arity

    Process.put(:gla_state, %{
      st
      | funs: [
          %{id: id, arity: arity, ncap: ncap, op: op, pop: pop, eff: eff, store: store, mfa: mfa}
          | st.funs
        ]
    })

    # A resume closure can compile a call back into the function that
    # creates it. Publish its identity before compiling either body.
    if key, do: Process.put(:gla_remote_funs, Map.put(Process.get(:gla_remote_funs), key, id))
    body = if is_function(body, 0), do: body.(), else: body

    if proc do
      add_def(
        pop,
        length(params) + 2,
        "\\* #{what}, as process code\n#{pop}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(proc.())}"
      )
    end

    add_def(
      op,
      length(params) + 2,
      "\\* #{what}\n#{op}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(body)}"
    )

    id
  end

  # The operator for a recursive function, compiled on first use. Its name
  # is registered before its body is compiled, so it can call itself.
  defp rec_operator({mod, fun, arity} = mfa, ctx) do
    case Process.get(:gla_recops) do
      %{^mfa => name} ->
        name

      ops ->
        name = fresh("R")
        Process.put(:gla_recops, Map.put(ops, mfa, name))
        {:ok, def} = fun_def(mod, fun, arity)
        params = for _ <- 1..arity//1, do: fresh("x")
        here = Process.get(:gla_loc)
        set_loc(def, mod)

        {body, _} =
          with_heap("h", fn ->
            comp(
              :cerl.fun_body(def),
              bind_params(:cerl.fun_vars(def), params),
              %{mod: mod, stack: [mfa | ctx.stack], mode: :fun, rec: true},
              fun_tail()
            )
          end)

        Process.put(:gla_loc, here)

        add_def(
          name,
          arity + 2,
          "\\* #{inspect(mod)}.#{fun}/#{arity} (#{if recursive?(mfa), do: "recursive", else: "without steps, written once"})\n#{name}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(body)}"
        )

        name
    end
  end

  # Can the function reach itself through translatable calls?
  #
  # Through the calls written in the code. And, for a function without
  # effects, through the calls whose target is a value as well (any
  # function such a call can mean): Supervisor.child_spec/2 calls the
  # child_spec/1 of a module, which calls Supervisor.child_spec/2. A
  # function with effects is not looked at that way: a computed call that
  # can mean it calls it as process code of its own (inline_one_of), which
  # needs no such knowledge, and taking every function a computed call
  # reaches for a loop would write most of a callback module out as loops.
  defp recursive?(mfa) do
    case Process.get(:gla_recursive, %{}) do
      %{^mfa => r} ->
        r

      cache ->
        r =
          reaches?(callees(mfa), mfa, MapSet.new(), &callees/1) or
            (not stepful_target?(mfa) and
               reaches?(callees_wide(mfa), mfa, MapSet.new(), &callees_wide/1))

        Process.put(:gla_recursive, Map.put(cache, mfa, r))
        r
    end
  end

  defp reaches?([], _target, _seen, _next), do: false

  defp reaches?([mfa | rest], target, seen, next) do
    cond do
      mfa == target -> true
      MapSet.member?(seen, mfa) -> reaches?(rest, target, seen, next)
      true -> reaches?(next.(mfa) ++ rest, target, MapSet.put(seen, mfa), next)
    end
  end

  # The calls written in the code.
  defp callees(mfa), do: for({_, _, _} = c <- all_callees(mfa), do: c)

  # Those, and what the calls of a value can mean.
  defp callees_wide(mfa) do
    Enum.map(all_callees(mfa), fn
      {:value, c} -> c
      c -> c
    end)
  end

  defp all_callees({mod, fun, arity} = mfa) do
    cache = Process.get(:gla_callees)

    case cache do
      %{^mfa => list} ->
        list

      _ ->
        list =
          case fun_def(mod, fun, arity) do
            {:ok, def} ->
              :cerl_trees.fold(
                fn node, acc ->
                  case :cerl.type(node) do
                    :apply ->
                      op = :cerl.apply_op(node)

                      with :var <- :cerl.type(op),
                           {f, a} <- :cerl.var_name(op),
                           do: [{mod, f, a} | acc],
                           else: (_ -> acc)

                    :var ->
                      case :cerl.var_name(node) do
                        {f, a} when is_atom(f) and is_integer(a) -> [{mod, f, a} | acc]
                        _ -> acc
                      end

                    :call ->
                      m = :cerl.call_module(node)
                      f = :cerl.call_name(node)

                      n = length(:cerl.call_args(node))

                      cond do
                        :cerl.is_literal(m) and :cerl.is_literal(f) and
                            translated?(:cerl.concrete(m), :cerl.concrete(f), n) ->
                          [{:cerl.concrete(m), :cerl.concrete(f), n} | acc]

                        # apply(M, F, Args) and M:F(Args) with the name held
                        # in a value: any function that can be meant
                        (:cerl.is_literal(m) and :cerl.is_literal(f) and
                           {:cerl.concrete(m), :cerl.concrete(f), n} == {:erlang, :apply, 3}) or
                            not :cerl.is_literal(f) ->
                          {am, af, arity} =
                            if :cerl.is_literal(f) do
                              [am, af, list] = :cerl.call_args(node)

                              case list_elements(list) do
                                {:ok, elems} -> {am, af, length(elems)}
                                :error -> {am, af, nil}
                              end
                            else
                              {m, f, n}
                            end

                          atom = fn x ->
                            if :cerl.is_literal(x) and is_atom(:cerl.concrete(x)),
                              do: :cerl.concrete(x)
                          end

                          mods =
                            if atom.(am),
                              do: [atom.(am)],
                              else: Enum.sort(value_mods(mod))

                          for um <- mods,
                              set = exports(um),
                              set != nil,
                              {fun, a} <- Enum.sort(set),
                              atom.(af) == fun or (atom.(af) == nil and named?(um, fun)),
                              arity == nil or arity == a,
                              reduce: acc,
                              do: (acc -> [{:value, {um, fun, a}} | acc])

                        # a callback (the module is a value): any module of
                        # the scenario that has the function can be meant;
                        # child_spec/1 of a module calls Supervisor.child_spec/2,
                        # which calls child_spec/1 of a module
                        not :cerl.is_literal(m) and :cerl.is_literal(f) and
                            is_atom(:cerl.concrete(f)) ->
                          for um <- Enum.sort(value_mods(mod)),
                              match?({:ok, _}, fun_def(um, :cerl.concrete(f), n)),
                              reduce: acc,
                              do: (acc -> [{:value, {um, :cerl.concrete(f), n}} | acc])

                        true ->
                          acc
                      end

                    _ ->
                      acc
                  end
                end,
                [],
                :cerl.fun_body(def)
              )
              |> Enum.uniq()

            :error ->
              []
          end

        Process.put(:gla_callees, Map.put(Process.get(:gla_callees), mfa, list))
        list
    end
  end

  # Calls that are compiled from the callee's own Core Erlang.
  defp translated?(mod, fun, arity) do
    intrinsic({mod, fun, arity}) == nil and
      (MapSet.member?(Process.get(:gla_mods), mod) or mod in @library or
         from_source?({mod, fun, arity}))
  end

  defp note_part({mod, fun, arity} = mfa) do
    if mod in @own_parts and not stubbed?(mfa),
      do: note_hidden(hidden(mfa), "#{inspect(mod)}.#{fun}/#{arity}")
  end

  defp stubbed?({mod, fun, arity}), do: stub(mod, fun, arity) != nil

  # An effect ends the current action. The continuation becomes a segment;
  # `value` is what the effect evaluates to there (`:result` = resumed value).
  defp effect(_op, _vs, %{mode: :guard} = ctx, _k, _value), do: unsup("effect in a guard", ctx)

  defp effect(op, _vs, %{mode: :fun} = ctx, _k, _value),
    do: unsup("#{op} effect inside a closure or a recursive function", ctx)

  defp effect(op, vs, ctx, k, value) do
    {here, ctx} = Map.pop(ctx, :ets_loc, loc())
    # the heap as it is when the effect happens; the continuation gets it
    # back from the kernel as its parameter
    heap_now = heap()

    {name, env_code, env_vars} =
      continuation(
        k,
        value,
        ctx,
        op in ~w(OCallT OSend GlaOSendOpts OSys OChoose OReply),
        "continues after #{op}"
      )

    # ApplyOutcome replaces the brief output of a choice or a new process.
    # Only for those effects the location is free to carry the hits instead.
    here =
      if Process.get(:gla_branch_modules) &&
           (op == "OChoose" or
              (op == "OSys" and elem(hd(vs), 0) in ~w("spawn" "start" "erpc"))),
         do: "GlaBranchIds(#{heap_now})",
         else: here

    args = Enum.map(vs, &elem(&1, 0)) ++ [str(name), env_code, heap_now, here]

    {"#{op}(#{Enum.join(args, ", ")})", MapSet.union(MapSet.new(env_vars), fvs(vs))}
  end

  # Can these options of send/3 (code) have noconnect in them? Not if they
  # are written out without it.
  defp noconnect?({code, _}),
    do: code != "Nil" and code != "TList(<<TAtom(\"nosuspend\")>>)"

  # The continuation as a segment: its name, the environment to resume it
  # with, and the variables in it.
  defp continuation({_, kf}, value, ctx, catching?, what) do
    here_text = Process.get(:gla_loc)
    name = fresh("S")
    r = fresh("x")

    {body, fv} =
      with_heap("h", fn ->
        case value do
          :result -> kf.({r, MapSet.new([r])})
          :choice -> kf.({r, MapSet.new([r])})
          v -> kf.(v)
        end
      end)

    # A chosen value arrives in the environment, not as the resumed value.
    {body, param} =
      if value == :choice,
        do: {"(LET #{r} == e.gla_choice\n IN  #{body})", "r"},
        else: {body, r}

    # Inside a try an exception resumes this segment with class and reason
    # in its environment: the handler. (The runtime's own failure of the
    # effect, or an exception from code called through a return frame.)
    catching = if catching?, do: Map.get(ctx, :catch)

    {body, fv} =
      case catching do
        nil ->
          {body, fv}

        c ->
          update(&%{&1 | catch_segs: [name | &1.catch_segs]})
          {hc, hfv} = raise_to(c, "e.gla_raise[1]", "e.gla_raise[2]", "h", MapSet.new())
          {"IF \"gla_raise\" \\in DOMAIN e\nTHEN #{hc}\nELSE #{body}", MapSet.union(fv, hfv)}
      end

    env_vars = fv |> MapSet.delete(r) |> Enum.sort()
    add_segment(name, env_vars, param, body, "#{what} at #{here_text}")

    env_code =
      if env_vars == [],
        do: "<<>>",
        else: "[" <> Enum.map_join(env_vars, ", ", &"#{&1} |-> #{&1}") <> "]"

    {name, env_code, env_vars}
  end

  # A call through a return frame: `call` is code that evaluates to an
  # outcome (the first step of the callee). The rest of the caller is a
  # segment; the kernel continues there when the callee returns, however
  # many steps later, or in the same step if it returns at once.
  defp push_call({call, cfv}, ctx, k, what) do
    {name, env_code, env_vars} = continuation(k, :result, ctx, true, "continues after #{what}")
    {"Push(#{call}, #{str(name)}, #{env_code})", MapSet.union(MapSet.new(env_vars), cfv)}
  end

  defp catch_caps(ctx), do: (Map.get(ctx, :catch) || %{caps: []}).caps

  defp stub(mod, fun, arity), do: Map.get(Process.get(:gla_stubs, %{}), {mod, fun, arity})

  defp stubbed({smod, sfun} = target, {_, _, arity} = mfa, vs, ctx, k) do
    assume_stub(target, mfa)
    inline(smod, sfun, arity, vs, ctx, k)
  end

  defp assume_stub(target, mfa), do: assume(stub_text(target, mfa))

  defp stub_text({smod, sfun}, {mod, fun, arity}),
    do:
      "#{inspect(mod)}.#{fun}/#{arity} is replaced by the scenario's stub #{inspect(smod)}.#{sfun}/#{arity}"

  # One of several functions a computed call can mean. Written out at the
  # call, every candidate with effects would be there once per call site
  # (and a supervisor's apply(M, F, A) can mean any exported function of
  # the scenario). So such a candidate is process code of its own, written
  # once and called through a return frame; the return is taken in the
  # same step, so nothing changes in what can interleave.
  defp inline_one_of(n, mod, fun, arity, vs, ctx, k) do
    target = stub(mod, fun, arity)
    if target, do: assume_stub(target, {mod, fun, arity})
    {mod, fun} = target || {mod, fun}
    mfa = {mod, fun, arity}

    # (A recursive candidate too, unless this is a call from inside its own
    # loop, which the loop answers. Written out here it would be a loop per
    # call site, and candidates that reach each other through such calls,
    # like the init/1 of DynamicSupervisor and of Task.Supervisor, would
    # be copied into each other without end.)
    in_loop =
      Map.has_key?(Map.get(ctx, :loops, %{}), mfa) or
        Map.has_key?(Map.get(ctx, :procs, %{}), mfa)

    if (n > 1 or mfa in ctx.stack) and ctx.mode == :code and not in_loop and
         match?({:ok, _}, fun_def(mod, fun, arity)) and stepful_target?(mfa) do
      proc = proc_operator(mfa, ctx)

      push_call(
        {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
         fvs(vs)},
        ctx,
        reify(k),
        "the call of #{inspect(mod)}.#{fun}/#{arity}"
      )
    else
      inline(mod, fun, arity, vs, ctx, k)
    end
  end

  # yield_after: the step ends when the function has returned, like after
  # a use of a shared table (OYield), with the heap marked so that the
  # kernel does not take what follows into the same step (GlaStepMark).
  # An effect like any other: reached inside a closure or a recursive
  # function that was written without steps, it is unsupported.
  defp inline(mod, fun, arity, vs, ctx, {_, kf} = k) do
    case Process.get(:gla_yield_after, %{}) do
      %{{^mod, ^fun, ^arity} => {m, f, a}} ->
        assume("yield_after: the return of #{inspect(m)}.#{f}/#{a} ends a step")

        inline1(
          mod,
          fun,
          arity,
          vs,
          ctx,
          {:big,
           fn v ->
             with_heap("GlaStepMark(self, #{heap()})", fn ->
               effect("OYield", [], ctx, {:small, kf}, v)
             end)
           end}
        )

      _ ->
        inline1(mod, fun, arity, vs, ctx, k)
    end
  end

  defp inline1(mod, fun, arity, vs, ctx, k) do
    mfa = {mod, fun, arity}

    cond do
      # Elixir 1.21 looks up the parent's error handler for a field in
      # the Task crash report. Only the skipped logger sees the answer.
      mfa == {Task.Supervised, :orphan_compiler_module?, 2} and stub(:logger, :error, 2) == nil ->
        assume("Logger calls are skipped")
        {_, kf} = k
        kf.({"False", fvs(vs)})

      recursive?(mfa) and ctx.mode == :code and
          (stepful_target?(mfa) or (Map.get(ctx, :hof) == true and calls_closure_target?(mfa))) ->
        effect_loop(mfa, vs, ctx, k)

      # It has no effect of its own and calls a closure: whether one with
      # effects is among the arguments is asked here, for the calls that
      # have not asked it (hof_plan): that of a computed target, that of a
      # named function.
      recursive?(mfa) and ctx.mode == :code and Process.get(:gla_hof_dynamic) == true and
        vs != [] and not Map.get(ctx, :nohof, false) and not Map.get(ctx, :noframes, false) and
          calls_closure_target?(mfa) ->
        here = Process.get(:gla_loc)

        with_names(vs, [], fn vs ->
          k = reify(k)
          {forced, ffv} = hof_call(mfa, vs, ctx, k)
          Process.put(:gla_loc, here)
          {plain, pfv} = hbif(rec_operator(mfa, ctx), [{"self", no_fv()} | vs], ctx, k)
          test = Enum.map_join(vs, " \\/ ", &"MayProcFun(#{elem(&1, 0)})")
          {"IF #{test}\nTHEN #{forced}\nELSE #{plain}", MapSet.union(ffv, pfv)}
        end)

      recursive?(mfa) ->
        hbif(rec_operator(mfa, ctx), [{"self", no_fv()} | vs], ctx, k)

      mfa in ctx.stack ->
        unsup("recursive call to #{inspect(mod)}.#{fun}/#{arity}", ctx)

      # A function with steps that is not small: written once, as process
      # code of its own, and called through a return frame (which is
      # taken again in the same step). Written out at every call instead,
      # a module grows with the number of paths to the function, not with
      # the code: Access.get/3 under a supervisor was there 500 times.
      # A function without steps that is not small: written once too, as
      # an operator that evaluates to its value and the heap (what a
      # recursive function without effects is). Written out at every call
      # instead, the text doubles with every level of a chain of functions
      # that each call the next one twice.
      ctx.mode in [:code, :fun] and shared_pure?(mfa, ctx) ->
        prof({:shared_pure, mfa})
        hbif(rec_operator(mfa, ctx), [{"self", no_fv()} | vs], ctx, k, false)

      ctx.mode == :code and
        (not Map.get(ctx, :nohof, false) or System.get_env("GLA_SHARED_NOHOF") != "0") and
          (shared_code?(mfa) or shared_nosteps?(mfa, ctx)) ->
        proc = proc_operator(mfa, ctx)

        push_call(
          {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
           fvs(vs)},
          ctx,
          reify(k),
          "the call of #{inspect(mod)}.#{fun}/#{arity}"
        )

      true ->
        case fun_def(mod, fun, arity) do
          {:ok, def} ->
            here = Process.get(:gla_loc)

            # The caller's continuation must see the caller's location again.
            k2 =
              case k do
                {kind, kf} ->
                  same_k(
                    {kind,
                     fn v ->
                       Process.put(:gla_loc, here)
                       kf.(v)
                     end},
                    k
                  )
              end

            prof({:inline, mfa})

            if Process.get(:gla_prof) do
              size = :cerl_trees.size(:cerl.fun_body(def))
              big = size >= Process.get(:gla_shared_code_limit)

              prof(
                {:inline_why,
                 cond do
                   not big -> :small
                   ctx.mode != :code and stepful_target?(mfa) -> :steps_in_fun_mode
                   ctx.mode != :code -> :no_steps_in_fun_mode
                   stepful_target?(mfa) and Map.get(ctx, :nohof, false) -> :steps_nohof
                   stepful_target?(mfa) -> :steps_other
                   true -> :no_steps
                 end},
                size
              )
            end

            {code, _} =
              out =
              bind_all(:cerl.fun_vars(def), vs, %{}, fn env ->
                set_loc(def, mod)
                comp(:cerl.fun_body(def), env, %{ctx | mod: mod, stack: [mfa | ctx.stack]}, k2)
              end)

            if Process.get(:gla_prof), do: prof({:bytes, mfa}, byte_size(code))
            out

          :error ->
            unsup("call to undefined #{inspect(mod)}.#{fun}/#{arity}", ctx)
        end
    end
  end

  # Is the function written once (see inline/6)? One with steps whose body
  # is not small. (GLA_SHARED_CODE: the size from which, 0 for never.)
  defp shared_code?({mod, fun, arity} = mfa) do
    limit = Process.get(:gla_shared_code_limit)

    limit > 0 and
      case Process.get({:gla_shared_code, mfa}) do
        nil ->
          r =
            case fun_def(mod, fun, arity) do
              {:ok, def} ->
                :cerl_trees.size(:cerl.fun_body(def)) >= limit and stepful_target?(mfa)

              :error ->
                false
            end

          Process.put({:gla_shared_code, mfa}, r)
          r

        r ->
          r
      end
  end

  # Is the function without steps written once (see inline/6)?
  # (GLA_SHARED_PURE: the size from which, 0 for never.)
  #
  # One that calls no closure, in itself and in everything it calls,
  # does the same thing as an operator and written out. One that calls a
  # closure does not when the closure has effects: written out in process
  # code the call of that closure is process code (apply_closure/4), in
  # an operator it is not. So such a function is an operator only where
  # no closure with effects gets to it:
  #
  #   * inside a closure or a recursive function, where every call of a
  #     closure is a call of its operator already;
  #   * in the first of the two compilations (see Emit: its result is
  #     taken only when no closure of the program has effects);
  #   * in the branch of a test that found no closure with effects
  #     (`nohof`: "it has none further in").
  #
  # (With tables shared between processes a closure's use of a table ends
  # a step in process code: there only the first.)
  defp shared_pure?({mod, fun, arity} = mfa, ctx) do
    limit = Process.get(:gla_shared_pure_limit)

    big =
      limit > 0 and
        case Process.get({:gla_shared_pure, mfa}) do
          nil ->
            r =
              match?({:ok, _}, fun_def(mod, fun, arity)) and
                written_size(mfa, MapSet.new(), limit) >= limit

            Process.put({:gla_shared_pure, mfa}, r)
            r

          r ->
            r
        end

    # (inside a closure or a recursive function one with steps too: what
    # is written there is its code without them, an effect that is
    # reached is reported as unsupported)
    big and
      (ctx.mode == :fun or
         (not stepful_target?(mfa) and
            ((Process.get(:gla_shared_ets) != true and
                (Process.get(:gla_hof_dynamic) != true or Map.get(ctx, :nohof, false))) or
               closure_free?(mfa))))
  end

  # A function without steps that is not small and is no operator (see
  # shared_pure?/2: a closure with effects may get to it, and its call is
  # process code only in process code): process code of its own as well,
  # written once and called through a return frame, like one with steps.
  # What it does with a closure is what it does written out at the call;
  # with no step in it the frame is gone in the step that pushed it.
  # (GLA_SHARED_NOSTEPS=0: written out at every call, as before.)
  # Not in a property (`noframes`): its value is the operator's own, and
  # no kernel is there to take the return.
  defp shared_nosteps?({mod, fun, arity} = mfa, ctx) do
    limit = Process.get(:gla_shared_pure_limit)

    limit > 0 and not Map.get(ctx, :noframes, false) and
      System.get_env("GLA_SHARED_NOSTEPS") != "0" and
      match?({:ok, _}, fun_def(mod, fun, arity)) and
      written_size(mfa, MapSet.new(), limit) >= limit
  end

  # The size of a function as it would be written out at a call: its own
  # Core Erlang, and that of every function written out in it in turn, as
  # many times as it is called (a chain of small functions that each call
  # the next one twice is as large as its length doubled that often). Not
  # counted beyond `limit`.
  defp written_size(mfa, seen, limit) do
    case Process.get({:gla_written_size, mfa}) do
      nil ->
        size = written_size1(mfa, seen, limit)
        Process.put({:gla_written_size, mfa}, size)
        size

      size ->
        size
    end
  end

  defp written_size1({mod, fun, arity} = mfa, seen, limit) do
    case fun_def(mod, fun, arity) do
      {:ok, def} ->
        body = :cerl.fun_body(def)
        own = :cerl_trees.size(body)
        seen = MapSet.put(seen, mfa)

        if own >= limit do
          own
        else
          :cerl_trees.fold(
            fn node, acc ->
              callee =
                case :cerl.type(node) do
                  :apply ->
                    op = :cerl.apply_op(node)

                    with :var <- :cerl.type(op),
                         {f, a} when is_atom(f) and is_integer(a) <- :cerl.var_name(op),
                         do: {mod, f, a},
                         else: (_ -> nil)

                  :call ->
                    m = :cerl.call_module(node)
                    f = :cerl.call_name(node)
                    n = length(:cerl.call_args(node))

                    if :cerl.is_literal(m) and :cerl.is_literal(f) and
                         translated?(:cerl.concrete(m), :cerl.concrete(f), n),
                       do: {:cerl.concrete(m), :cerl.concrete(f), n}

                  _ ->
                    nil
                end

              callee =
                with {m, f, a} <- callee, {sm, sf} <- stub(m, f, a) do
                  {sm, sf, a}
                else
                  _ -> callee
                end

              cond do
                acc >= limit or callee == nil or MapSet.member?(seen, callee) ->
                  acc

                # (an operator of its own)
                recursive?(callee) ->
                  acc

                true ->
                  case written_size(callee, seen, limit) do
                    sub when sub >= limit -> acc + 3
                    sub -> acc + sub
                  end
              end
            end,
            own,
            body
          )
        end

      :error ->
        0
    end
  end

  # Does the function call no closure: no value is called in it, nor in a
  # function it calls, and no library function that takes a closure?
  defp closure_free?(mfa, seen \\ MapSet.new()) do
    key = {:gla_closure_free, mfa}
    reached(key, false, MapSet.size(seen) == 0, fn -> closure_free1(mfa, seen) end)
  end

  defp closure_free1({mod, fun, arity}, seen) do
    {mod, fun} =
      case stub(mod, fun, arity) do
        nil -> {mod, fun}
        target -> target
      end

    mfa = {mod, fun, arity}

    cond do
      # (a function of Enum given something that is no list runs what
      # the enumerable is made of: the stages of a stream are closures)
      mod in @library ->
        false

      intrinsic(mfa) != nil ->
        not elem(intrinsic(mfa), 1)

      mfa in @erpc_mfa or is_map_key(@prelude, mfa) or
          mfa in [{:erlang, :apply, 2}, {:erlang, :apply, 3}] ->
        false

      true ->
        case if(translated?(mod, fun, arity) or mod == GlaPlus.Prelude,
               do: fun_def(mod, fun, arity),
               else: :error
             ) do
          {:ok, def} ->
            seen = MapSet.put(seen, mfa)

            :cerl_trees.fold(
              fn node, acc ->
                acc and
                  case :cerl.type(node) do
                    :apply ->
                      op = :cerl.apply_op(node)

                      with :var <- :cerl.type(op),
                           {f, a} when is_atom(f) and is_integer(a) <- :cerl.var_name(op) do
                        closure_free?({mod, f, a}, seen)
                      else
                        _ -> false
                      end

                    :call ->
                      m = :cerl.call_module(node)
                      f = :cerl.call_name(node)

                      :cerl.is_literal(m) and :cerl.is_literal(f) and
                        closure_free?(
                          {:cerl.concrete(m), :cerl.concrete(f), length(:cerl.call_args(node))},
                          seen
                        )

                    _ ->
                      true
                  end
              end,
              true,
              :cerl.fun_body(def)
            )

          # (a function of the runtime: none of those that are not listed
          # above is given a closure to call in the same step)
          :error ->
            true
        end
    end
  end

  # A function with effects that calls itself (a receive loop, a retry).
  #
  # It becomes an operator of its own for this call: its parameters, the
  # variables the caller's continuation needs, and that continuation built
  # in. A call back to it from a place where the continuation is still the
  # same one (its last call, directly or through other functions) is a
  # call of that operator, so a loop runs on without growing anything. A
  # call from any other place would need the rest of the caller to be kept
  # somewhere: that is the frame stack, and it is reported as unsupported.
  defp effect_loop({mod, fun, arity} = mfa, vs, ctx, k) do
    loops = Map.get(ctx, :loops, %{})
    id = kid(k)

    # inside the function compiled as process code of its own: its last
    # call is a call of that operator, any other goes through a frame
    loops =
      case Map.get(ctx, :procs, %{}) do
        %{^mfa => proc} -> Map.put_new(loops, mfa, %{name: proc.name, kid: proc.kid, caps: []})
        _ -> loops
      end

    # A call that is not the last call of a loop (`id`: the continuation
    # is no loop's): nothing can come back to this place by a last call,
    # so an operator with this continuation built in would be for this
    # call alone, and with it one of every loop the function calls, each
    # with its own again. Fifteen clauses that each call handle_info/2
    # and then go on were fifteen copies of the callback, and a thousand
    # of the loops below it. The function runs as process code of its
    # own instead, written once, and the rest of the caller waits in a
    # return frame; a return is taken in the step that makes it, so no
    # step is added. Inside that code the function's own last calls are
    # a loop as before. (GLA_SHARED_CALLS=0: an operator per call.)
    shared_call =
      id == nil and not is_map_key(loops, mfa) and stepful_target?(mfa) and
        System.get_env("GLA_SHARED_CALLS") != "0"

    shared_loop =
      not is_map_key(loops, mfa) and System.get_env("GLA_SHARED_LOOPS") == "1" and
        stepful_target?(mfa) and
        not Enum.any?(Map.keys(loops) ++ Map.keys(Map.get(ctx, :procs, %{})), fn target ->
          key = {:gla_effect_target, :reaches, {mfa, target}}

          case Process.get(key) do
            nil ->
              r = reaches?(callees(mfa), target, MapSet.new(), &callees/1)
              Process.put(key, r)
              r

            r ->
              r
          end
        end)

    case loops do
      %{^mfa => %{kid: ^id} = loop} when id != nil ->
        {"#{loop.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ loop.caps ++ [heap()], ", ")})",
         MapSet.union(fvs(vs), MapSet.new(loop.caps))}

      # Not its last call: the rest of the caller waits in a return frame
      # while the function runs as process code of its own.
      %{^mfa => _} ->
        proc = proc_operator(mfa, ctx)

        push_call(
          {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
           fvs(vs)},
          ctx,
          k,
          "the call of #{inspect(mod)}.#{fun}/#{arity}"
        )

      # Called from where it cannot get back to (no function whose loop
      # this call is in is reached from it): process code of its own as
      # well, written once; the frame is gone when it returns. As an
      # operator with the caller's continuation built in it is written
      # once per call, and so is every loop called in it, per call again.
      # (For a last call only with GLA_SHARED_LOOPS=1, a prototype; for
      # any other call see `shared_call` above.)
      _ when shared_call or shared_loop ->
        proc = proc_operator(mfa, ctx)

        push_call(
          {"#{proc.name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ [heap()], ", ")})",
           fvs(vs)},
          ctx,
          reify(k),
          "the call of #{inspect(mod)}.#{fun}/#{arity}"
        )

      _ ->
        {k, caps} = join_point(k)
        caps = Enum.uniq(caps ++ catch_caps(ctx))
        id = id || fresh("K")
        Process.put(:gla_kids, Map.put(Process.get(:gla_kids, %{}), elem(k, 1), id))
        name = fresh("L")
        loop = %{name: name, kid: id, caps: caps}
        {:ok, def} = fun_def(mod, fun, arity)
        params = for _ <- 1..arity//1, do: fresh("x")
        here = Process.get(:gla_loc)
        set_loc(def, mod)

        {body, _} =
          with_heap("h", fn ->
            comp(
              :cerl.fun_body(def),
              bind_params(:cerl.fun_vars(def), params),
              %{ctx | mod: mod, stack: [mfa | ctx.stack]}
              |> Map.put(:loops, Map.put(loops, mfa, loop)),
              k
            )
          end)

        Process.put(:gla_loc, here)

        add_def(
          name,
          arity + length(caps) + 2,
          "\\* #{inspect(mod)}.#{fun}/#{arity} (a loop with effects)\n#{name}(#{Enum.join(["self"] ++ params ++ caps ++ ["h"], ", ")}) ==\n#{indent(body)}"
        )

        {"#{name}(#{Enum.join(["self"] ++ Enum.map(vs, &elem(&1, 0)) ++ caps ++ [heap()], ", ")})",
         MapSet.union(fvs(vs), MapSet.new(caps))}
    end
  end

  # A recursive function with effects as process code of its own, for the
  # calls that are not last calls: it returns through the return frames.
  defp proc_operator({mod, fun, arity} = mfa, ctx) do
    key = {mfa, Map.get(ctx, :hof, false)}

    case Process.get(:gla_procops, %{}) do
      %{^key => proc} ->
        proc

      ops ->
        name = fresh("P")
        id = fresh("K")
        proc = %{name: name, kid: id}
        Process.put(:gla_procops, Map.put(ops, key, proc))
        {:ok, def} = fun_def(mod, fun, arity)
        params = for _ <- 1..arity//1, do: fresh("x")
        here = Process.get(:gla_loc)
        set_loc(def, mod)
        {_, kf} = k = tail_k(id)
        Process.put(:gla_kids, Map.put(Process.get(:gla_kids, %{}), kf, id))

        {body, _} =
          with_heap("h", fn ->
            comp(
              :cerl.fun_body(def),
              bind_params(:cerl.fun_vars(def), params),
              %{
                mod: mod,
                # (its own stack: the operator is the same one wherever it
                # is called from)
                stack: [mfa],
                mode: :code,
                rec: false,
                procs: %{mfa => proc},
                hof: Map.get(ctx, :hof, false)
              },
              k
            )
          end)

        Process.put(:gla_loc, here)

        add_def(
          name,
          arity + 2,
          "\\* #{inspect(mod)}.#{fun}/#{arity} (process code called through a return frame)\n#{name}(#{Enum.join(["self" | params] ++ ["h"], ", ")}) ==\n#{indent(body)}"
        )

        proc
    end
  end

  # Which continuation is this? Known for the continuation of a loop and
  # for the wrappers that stand for it.
  defp kid({_, f}), do: Map.get(Process.get(:gla_kids, %{}), f)

  defp same_k({_, f2} = k2, k) do
    case kid(k) do
      nil -> k2
      id -> Process.put(:gla_kids, Map.put(Process.get(:gla_kids, %{}), f2, id))
    end

    k2
  end

  defp comp_primop(node, env, ctx) do
    name = :cerl.concrete(:cerl.primop_name(node))

    with :match_fail <- name,
         [arg] <- :cerl.primop_args(node),
         {:ok, reason} <- fail_reason(arg) do
      # The reason as the BEAM has it: {badmatch, Value}, {case_clause,
      # Value}, ... with the value (a `rescue MatchError` and a
      # `catch :error, {:badmatch, _}` look at it). A function that has no
      # clause for its arguments fails with the atom function_clause; the
      # arguments are in the stack trace, which the model does not have.
      if reason == :function_clause or ctx.mode == :guard or
           :cerl.type(arg) not in [:tuple, :literal] do
        on_err(ctx, {str_atom(reason), no_fv()})
      else
        comp(arg, env, ctx, big(fn value -> on_err(ctx, value) end))
      end
    else
      _ -> unsup("primop #{name}", ctx)
    end
  end

  defp fail_reason(arg) do
    case :cerl.type(arg) do
      :literal ->
        case :cerl.concrete(arg) do
          a when is_atom(a) -> {:ok, a}
          t when is_tuple(t) and is_atom(elem(t, 0)) -> {:ok, elem(t, 0)}
          _ -> :error
        end

      :tuple ->
        first = hd(:cerl.tuple_es(arg))

        if :cerl.is_literal(first) and is_atom(:cerl.concrete(first)),
          do: {:ok, :cerl.concrete(first)},
          else: :error

      _ ->
        :error
    end
  end

  defp comp_map(node, env, ctx, k) do
    comp(
      :cerl.map_arg(node),
      env,
      ctx,
      big(fn m -> map_pairs(:cerl.map_es(node), m, env, ctx, k) end)
    )
  end

  defp map_pairs([], m, _env, _ctx, {_, kf}), do: kf.(m)

  defp map_pairs([pair | rest], m, env, ctx, k) do
    op =
      if :cerl.concrete(:cerl.map_pair_op(pair)) == :exact,
        do: "MapExactUpdate",
        else: "BifMapPut"

    comp_list([:cerl.map_pair_key(pair), :cerl.map_pair_val(pair)], env, ctx, fn [key, val] ->
      bif(op, [key, val, m], ctx, big(fn m2 -> map_pairs(rest, m2, env, ctx, k) end))
    end)
  end

  # ---------------------------------------------------------------------
  # Literals and text

  # One level of a literal as the expression that builds it (only for a
  # literal that holds a function capture, which has no term of its own).
  defp unfold_literal(t) when is_tuple(t) and tuple_size(t) > 0 do
    if has_fun?(t),
      do: {:ok, :cerl.c_tuple_skel(t |> Tuple.to_list() |> Enum.map(&:cerl.abstract/1))},
      else: :error
  end

  defp unfold_literal([h | t] = l) do
    if has_fun?(l) and not List.improper?(l),
      do: {:ok, :cerl.c_cons_skel(:cerl.abstract(h), :cerl.abstract(t))},
      else: :error
  end

  defp unfold_literal(m) when is_map(m) do
    if has_fun?(m) do
      pairs =
        for {k, v} <- :maps.to_list(m),
            do: :cerl.c_map_pair(:cerl.abstract(k), :cerl.abstract(v))

      # (cerl has no skeleton for a map: c_map/1 would make the literal again)
      {:ok, {:c_map, [], :cerl.abstract(%{}), pairs, false}}
    else
      :error
    end
  end

  defp unfold_literal(_), do: :error

  defp has_fun?(term), do: literal_funs(term) != []

  # Base.encode64 inlines a 4096-element tuple at every lookup. Give
  # large integer tables a constant operator so TLC evaluates each once.
  # An out-of-range literal must still stop only if its code is reached.
  defp code_literal(t) when is_tuple(t) and tuple_size(t) >= 64 do
    case Process.get(:gla_state).tables do
      %{^t => name} ->
        {:ok, name}

      tables ->
        if Enum.all?(Tuple.to_list(t), &(&1 in -2_147_483_647..2_147_483_647)) do
          {:ok, code} = lit(t)
          name = "GlaIntTuple#{map_size(tables)}"

          update(
            &%{&1 | tables: Map.put(tables, t, name), defs: ["#{name} == #{code}" | &1.defs]}
          )

          {:ok, name}
        else
          lit(t)
        end
    end
  end

  defp code_literal(t), do: lit(t)

  # TLC's integers are 32 bits. A literal beyond them cannot be written in
  # the module; where it is evaluated the check stops as inconclusive (a
  # literal of code that is not reached costs nothing).
  defp lit(n) when is_integer(n) and (n > 2_147_483_647 or n < -2_147_483_647) do
    {:ok, "Assert(FALSE, \"GLA_OVERFLOW the integer #{n} exceeds TLC's range\")"}
  end

  defp lit(n) when is_integer(n) do
    if st = Process.get(:gla_state),
      do: Process.put(:gla_state, %{st | integers: MapSet.put(st.integers, n)})

    {:ok, "TInt(#{n})"}
  end

  # a float: the fraction with the smallest denominator that is this float
  defp lit(f) when is_float(f) do
    # (-0.0 is not 0.0 for =:=, and a fraction has one zero: not modelled)
    case Process.get(:gla_floats) == :fractions && <<f::float>> != <<-0.0::float>> &&
           Enum.find(1..10_000, fn d -> round(f * d) / d == f end) do
      no when no in [nil, false] ->
        :error

      d ->
        assume(
          "floats are exact fractions: arithmetic is exact (0.1 + 0.2 == 0.3), so a result that depends on how a double is rounded differs from the BEAM's"
        )

        {:ok, "TFlt(#{round(f * d)}, #{d})"}
    end
  end

  defp lit(a) when is_atom(a), do: {:ok, str_atom(a)}
  defp lit([]), do: {:ok, "Nil"}

  defp lit(l) when is_list(l) do
    if List.improper?(l) do
      # [a, b | t]: the elements and the tail
      {tail, init} = l |> improper() |> List.pop_at(-1)

      with {:ok, items} <- lit_all(init, & &1),
           {:ok, t} <- lit(tail),
           do: {:ok, "TImp(<<#{items}>>, #{t})"}
    else
      lit_all(l, &"TList(<<#{&1}>>)")
    end
  end

  defp lit(t) when is_tuple(t), do: lit_all(Tuple.to_list(t), &"TTup(<<#{&1}>>)")

  # A regular expression as a value (a literal compiled on OTP 27, an
  # argument of a scenario): what PCRE compiled it to is not a term of
  # the model, and nothing of the model reads it.
  defp lit(%Regex{re_pattern: pattern} = r) when pattern != :gla_re_pattern,
    do: lit(%{r | re_pattern: :gla_re_pattern})

  defp lit(m) when is_map(m) do
    # a struct literal is the map it is, with its :__struct__ key
    pairs =
      Enum.map(:maps.to_list(m), fn {k, v} ->
        with {:ok, kc} <- lit(k), {:ok, vc} <- lit(v), do: {:ok, "<<#{kc}, #{vc}>>"}
      end)

    if Enum.all?(pairs, &match?({:ok, _}, &1)),
      do: {:ok, "MapFromPairs(<<" <> Enum.map_join(pairs, ", ", &elem(&1, 1)) <> ">>)"},
      else: :error
  end

  # a binary: its bytes
  defp lit(b) when is_binary(b), do: {:ok, "TBin(#{bytes(b)})"}

  defp lit(_), do: :error

  defp lit_all(items, wrap) do
    codes = Enum.map(items, &lit/1)

    if Enum.all?(codes, &match?({:ok, _}, &1)),
      do: {:ok, wrap.(Enum.map_join(codes, ", ", &elem(&1, 1)))},
      else: :error
  end

  defp str_atom(a) do
    # remembered so the emitter can generate Erlang's atom order
    if st = Process.get(:gla_state),
      do: Process.put(:gla_state, %{st | atoms: MapSet.put(st.atoms, a)})

    atom_literal(a)
  end

  defp atom_literal(a), do: "TAtom(#{str(Atom.to_string(a))})"

  @doc "The bytes of a binary as a TLA+ sequence."
  def bytes(b), do: "<<" <> (b |> :erlang.binary_to_list() |> Enum.join(", ")) <> ">>"

  @doc "A TLA+ string literal."
  def str(s) do
    "\"" <>
      (s
       |> GlaPlus.TLC.Value.encode_string()
       |> String.replace("\\", "\\\\")
       |> String.replace("\"", "\\\"")
       # (written as TLA+ escapes: two atoms whose names differ by a
       # newline and a space are two atoms)
       |> String.replace("\n", "\\n")
       |> String.replace("\t", "\\t")
       |> String.replace("\r", "\\r")
       |> String.replace("\f", "\\f")) <> "\""
  end

  defp indent(text), do: text |> String.split("\n") |> Enum.map_join("\n", &("  " <> &1))
end
