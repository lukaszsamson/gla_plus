# Binaries as bytes: sizes, building, matching.
defmodule Fix.Bytes do
  def sizes(s), do: {byte_size(s), bit_size(s), :erlang.iolist_size([s, "ab", [?c]])}

  # a prefix and the rest
  def command("GET " <> path), do: {:get, path}
  def command("PUT " <> path), do: {:put, path}
  def command(<<"DEL", ?\s, path::binary>>), do: {:del, path}
  def command(other), do: {:unknown, other}

  # one byte at a time
  def count_spaces(<<>>), do: 0
  def count_spaces(<<?\s, rest::binary>>), do: 1 + count_spaces(rest)
  def count_spaces(<<_, rest::binary>>), do: count_spaces(rest)

  def first_byte(<<b, _::binary>>), do: b
  def first_byte(_), do: :empty

  # a frame: a length of two bytes, then that many bytes, then the rest
  def frame(<<len::16, body::binary-size(len), rest::binary>>), do: {:frame, body, rest}
  def frame(other), do: {:incomplete, byte_size(other)}

  def encode(body), do: <<byte_size(body)::16, body::binary>>
  def round_trip(body, more), do: frame(encode(body) <> more)

  # numbers of several sizes, and a fixed layout
  def header(<<1, flags, id::32, 0::16>>), do: {:v1, flags, id}
  def header(<<v, _::binary>>), do: {:version, v}
  def make_header(flags, id), do: <<1, flags, id::32, 0::16>>

  # code points
  def chars(<<c::utf8, rest::binary>>), do: [c | chars(rest)]
  def chars(<<>>), do: []
  def from_chars(list), do: Enum.reduce(list, "", fn c, acc -> acc <> <<c::utf8>> end)

  # conversions
  def numbers(s) do
    n = :erlang.binary_to_integer(s)

    {n, Integer.to_string(n + 1), :erlang.binary_to_list("ab"),
     :erlang.list_to_binary([104, "i", [33]])}
  end

  def parts(s), do: {binary_part(s, 1, 2), :erlang.split_binary(s, 2), :binary.copy(s)}

  # strings built at run time are ordered like any others
  def sorted(n), do: Enum.sort(["b#{n}", "a#{n}", "b", "a#{n + 1}", "B"])
  def as_keys(n), do: %{"k#{n}" => 1, "j#{n}" => 2} |> Map.keys()

  def show(x), do: inspect({x, [1, :two, "three"], %{"k" => nil}, true, Fix.Bytes})

  # a message taken apart by the receiver
  def send_frame(peer, body) do
    send(peer, encode(body))
    :sent
  end

  def take_frame do
    receive do
      <<len::16, body::binary-size(len)>> -> {:got, body}
    end
  end
end

defmodule Fix.Review5 do
  # an encoding that is longer than it has to be, a surrogate, too large
  def utf8(<<c::utf8, _::binary>>), do: {:code_point, c}
  def utf8(_), do: :not_utf8

  def encode(c) do
    <<c::utf8>>
  rescue
    ArgumentError -> :badarg
  end

  def part(s), do: {binary_part(s, 2, -1), binary_part(s, 3, -3), binary_part(s, 0, 0)}

  def part_bad(s) do
    binary_part(s, 1, -2)
  rescue
    ArgumentError -> :badarg
  end

  def lengths, do: {String.length("a\r\nb"), String.length("abc"), String.length("")}
  def combining(s), do: String.length(s)

  def existing(s) do
    String.to_existing_atom(s)
  rescue
    ArgumentError -> :no_such_atom
  end

  def units do
    {System.convert_time_unit(1, :second, :millisecond),
     System.convert_time_unit(1500, :millisecond, :second),
     System.convert_time_unit(-1500, :millisecond, :second),
     System.convert_time_unit(2, :millisecond, :microsecond)}
  end
end

defmodule Fix.Str do
  def cases(s), do: {String.downcase(s), String.upcase(s), String.length(s)}

  def split(s),
    do: {String.split(s, ","), :binary.split(s, ","), :binary.split(s, ",", [:global])}

  def replace(s), do: {String.replace(s, "-", "_"), String.replace(s, "--", "")}

  def trim(s) do
    {String.trim(s), String.trim_leading(s), String.trim_trailing(s),
     String.trim_trailing("a//", "/"), String.trim_leading("//a/", "/"),
     String.trim("xxaxx", "x")}
  end

  def tests(s) do
    {String.starts_with?(s, "ab"), String.starts_with?(s, ["x", "a"]), String.ends_with?(s, "cd"),
     String.contains?(s, "bc"), String.contains?(s, ["zz", "q"])}
  end

  def convert(s) do
    {String.to_integer(s), Integer.parse(s <> "px"), Integer.parse("px"), String.to_charlist(s),
     String.to_atom("ok"), Integer.to_string(12)}
  end

  # a line of a text protocol
  def parse(line) do
    case String.split(String.trim(line), " ") do
      [verb, path, "HTTP/" <> version] ->
        {String.downcase(verb), String.split(path, "/"), version}

      _ ->
        :bad_request
    end
  end
end
