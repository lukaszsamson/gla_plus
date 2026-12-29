defmodule GlaPlus.DiffStorageTest do
  use ExUnit.Case, async: true

  alias GlaPlus.Diff.Storage

  test "each storage target has unique arguments and exercises success and badarg" do
    for target <- Storage.targets() do
      cases = Storage.cases(target)
      assert cases == Enum.uniq_by(cases, &elem(&1, 0))

      outcomes =
        for {args, expression} <- cases do
          assert is_list(args)
          assert expression =~ target <> "("
          {value, _} = Code.eval_string("try do\n#{expression}\ncatch k, r -> {k, r} end")

          case value do
            {:error, :badarg} -> :badarg
            {{:error, :badarg}, _rows} -> :badarg
            {:error, reason} -> flunk("#{target} #{inspect(args)} raised #{inspect(reason)}")
            _ -> :success
          end
        end

      assert hd(outcomes) == :success
      assert :badarg in outcomes
    end
  end
end
