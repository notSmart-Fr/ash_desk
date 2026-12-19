defmodule AshDesk.AgenticWeb.OrderedJson do
  @moduledoc """
  Deterministic JSON encoder with explicit key order.

  Objects are represented as `{:object, [{key, value}, ...]}` so generated files
  keep insertion order. The pretty output matches `JSON.stringify(value, null, 2)`
  followed by a trailing newline, which the reference `build_network.mjs --check`
  compares byte for byte.
  """

  @type value ::
          nil
          | boolean()
          | number()
          | String.t()
          | {:object, [{String.t(), value()}]}
          | [value()]

  @spec object([{String.t(), value()}]) :: {:object, [{String.t(), value()}]}
  def object(entries) when is_list(entries), do: {:object, entries}

  @spec encode(value()) :: String.t()
  def encode(value) do
    [encode_value(value, 0), "\n"]
    |> IO.iodata_to_binary()
  end

  @spec to_plain(value()) :: term()
  def to_plain({:object, entries}) do
    Map.new(entries, fn {key, value} -> {key, to_plain(value)} end)
  end

  def to_plain(list) when is_list(list), do: Enum.map(list, &to_plain/1)
  def to_plain(value), do: value

  defp encode_value({:object, []}, _depth), do: "{}"

  defp encode_value({:object, entries}, depth) do
    inner = String.duplicate(" ", (depth + 1) * 2)
    closing = String.duplicate(" ", depth * 2)

    body =
      entries
      |> Enum.map(fn {key, value} ->
        [inner, encode_string(key), ": ", encode_value(value, depth + 1)]
      end)
      |> Enum.intersperse(",\n")

    ["{\n", body, "\n", closing, "}"]
  end

  defp encode_value([], _depth), do: "[]"

  defp encode_value(list, depth) when is_list(list) do
    inner = String.duplicate(" ", (depth + 1) * 2)
    closing = String.duplicate(" ", depth * 2)

    body =
      list
      |> Enum.map(fn value -> [inner, encode_value(value, depth + 1)] end)
      |> Enum.intersperse(",\n")

    ["[\n", body, "\n", closing, "]"]
  end

  defp encode_value(value, _depth) when is_binary(value), do: encode_string(value)
  defp encode_value(value, _depth) when is_integer(value), do: Integer.to_string(value)
  defp encode_value(value, _depth) when is_float(value), do: Float.to_string(value)
  defp encode_value(true, _depth), do: "true"
  defp encode_value(false, _depth), do: "false"
  defp encode_value(nil, _depth), do: "null"

  @spec encode_string(String.t()) :: String.t()
  def encode_string(value) do
    escaped =
      value
      |> String.to_charlist()
      |> Enum.map(fn character -> escape_character(character) end)

    ["\"", escaped, "\""]
  end

  defp escape_character(?"), do: "\\\""
  defp escape_character(?\\), do: "\\\\"
  defp escape_character(?\b), do: "\\b"
  defp escape_character(?\f), do: "\\f"
  defp escape_character(?\n), do: "\\n"
  defp escape_character(?\r), do: "\\r"
  defp escape_character(?\t), do: "\\t"

  defp escape_character(character) when character < 0x20 do
    "\\u" <>
      (character |> Integer.to_string(16) |> String.pad_leading(4, "0") |> String.downcase())
  end

  defp escape_character(character), do: <<character::utf8>>
end
