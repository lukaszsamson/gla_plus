# Binaries with fields that are not whole bytes, and little-endian and
# signed integers: built and matched.
defmodule Fix.Bits do
  # a frame header as protocols have them: a flag, a length, a type
  def header(fin, len, type), do: <<fin::1, 0::3, type::4, len::16>>

  def parse(<<fin::1, _rsv::3, type::4, len::16, body::binary-size(len), rest::binary>>),
    do: {fin, type, len, body, rest}

  def parse(_), do: :more

  def frames do
    b = header(1, 3, 9) <> "abc" <> "x"
    {b, parse(b), parse(header(0, 5, 2) <> "ab"), byte_size(header(1, 0, 15))}
  end

  # the length is in the bits: four bits of it
  def nibbles do
    <<hi::4, lo::4>> = <<0xA7>>
    <<n::4, _::4, data::binary-size(n), _::binary>> = <<0x30, "hello">>
    {hi, lo, <<lo::4, hi::4>>, n, data, <<1::1, 2::2, 3::3, 4::10>>}
  end

  def literal_bits(<<1::1, 0::1, x::6>>), do: {:ten, x}
  def literal_bits(<<0::2, x::6>>), do: {:zero, x}
  def literal_bits(_), do: :other

  def literals, do: {literal_bits(<<0x85>>), literal_bits(<<0x05>>), literal_bits(<<0xC5>>)}

  def endian do
    <<a::little-16, b::signed-8, c::little-signed-16>> = <<0x34, 0x12, 0xFF, 0xFE, 0xFF>>
    {a, b, c, <<0x1234::little-16>>, <<-2::signed-16>>, <<-2::little-16>>, <<300::8>>}
  end

  def truncation, do: {<<17::4, 1::4>>, <<-1::4, 0::4>>}
end
