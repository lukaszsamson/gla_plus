defmodule Campaign.CompilerFiles do
  # The wait for C may be released only after the second definition in
  # file :pair. In :hard, the later definition is itself behind that wait.
  def program(:pair), do: [{:defmodule, ModA, []}, {:defmodule, ModC, []}]
  def program(:consumer), do: [{:defmodule, ModB, [{ModC, :hard}]}]
  def program(:hard), do: [{:defmodule, ModA, [{ModB, :hard}]}, {:defmodule, ModC, []}]
  def program(:soft), do: [{:defmodule, ModA, [{ModB, :soft}]}, {:defmodule, ModC, []}]
  def program(:first), do: [{:defmodule, ModA, [{ModB, :hard}]}]
  def program(:missing), do: [{:defmodule, ModA, [{ModMissing, :hard}]}]
  def program(:last), do: [{:defmodule, ModC, []}]

  def diagnostics(stubs) do
    stubs
    |> Map.drop([
      {Kernel.ParallelCompiler, :print_error, 5},
      {Kernel.ParallelCompiler, :to_error, 4}
    ])
    |> Map.put({Kernel.CLI, :format_error, 3}, {__MODULE__, :format_error})
    |> Map.put({:unicode, :characters_to_binary, 1}, {Spike.PC.Stubs, :same})
  end

  def format_error(_kind, _reason, _stack), do: "compilation error"

  def compiled(view), do: view.result.c1 == {:ok, {:ok, [ModA, ModB, ModC]}}

  def rejected(view) do
    case view.result.c1 do
      {:ok, {:error, [_ | _] = errors}} ->
        Enum.all?(errors, &match?(%{severity: :error, source: source} when source != nil, &1))

      _ ->
        false
    end
  end

  def cases do
    [
      later: {[:consumer, :pair], 2, :compiled},
      missing: {[:missing], 2, :rejected},
      hard: {[:consumer, :hard], 2, :rejected},
      soft: {[:consumer, :soft], 2, :compiled},
      chain: {[:first, :consumer, :last], 2, :compiled}
    ]
  end
end
