defmodule Fix.IntegerTables do
  @too_large List.to_tuple([2_147_483_648 | Enum.to_list(1..63)])

  def encode(bytes) do
    {Base.encode64(bytes), Base.url_encode64(bytes, padding: false)}
  end

  def lookup(use_table, index) do
    if use_table, do: elem(@too_large, index), else: :skipped
  end
end
