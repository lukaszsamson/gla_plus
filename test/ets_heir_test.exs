defmodule GlaPlus.EtsHeirTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  @moduletag :tlc
  @file_ "test/fixtures/silent_heir.ex"
  @compile {:no_warn_undefined, Fix.SilentHeir}

  test "heirs without transfer data inherit silently from OTP 28" do
    Loader.compile_file(@file_)
    expected = Fix.SilentHeir.run()

    if List.to_integer(:erlang.system_info(:otp_release)) >= 28 do
      assert expected == {[true, true, true], [:gift]}
    else
      assert expected == :badarg
    end

    for async <- [false, true] do
      result =
        Check.run(%{
          name: "silent_heir_#{async}",
          files: [@file_],
          clients: [alice: {Fix.SilentHeir, :run, []}],
          checks: [:one_outcome],
          shared_ets: true,
          async_signals: async,
          bounds: %{max_spawns: 1}
        })

      assert result.kind == :pass, Check.format(result)
      assert [%{alice: {:ok, ^expected}}] = result.terminals
    end
  end
end
