defmodule Service.Shell.Logs do
  @moduledoc "Structured logs: one JSON object per line on the given device (stdout by default)."

  @spec info(IO.device(), String.t(), %{optional(String.t()) => String.t()}) :: :ok
  def info(device \\ :stdio, msg, fields), do: write(device, "info", msg, fields)

  @spec error(IO.device(), String.t(), %{optional(String.t()) => String.t()}) :: :ok
  def error(device \\ :stdio, msg, fields), do: write(device, "error", msg, fields)

  defp write(device, level, msg, fields) do
    all =
      fields
      |> Map.merge(%{"level" => level, "msg" => msg, "ts" => DateTime.to_iso8601(DateTime.utc_now())})
      |> Enum.sort()

    body = Enum.map_join(all, ",", fn {k, v} -> ~s("#{escape(k)}":"#{escape(v)}") end)
    IO.puts(device, "{" <> body <> "}")
  end

  @doc "Escapes quotes, backslashes and control characters; invalid UTF-8 becomes U+FFFD."
  @spec escape(String.t()) :: String.t()
  def escape(text) do
    text
    |> String.replace_invalid()
    |> String.to_charlist()
    |> Enum.map_join(&escape_char/1)
  end

  defp escape_char(?"), do: "\\\""
  defp escape_char(?\\), do: "\\\\"

  defp escape_char(c) when c < 0x20 do
    "\\u" <> String.pad_leading(String.downcase(Integer.to_string(c, 16)), 4, "0")
  end

  defp escape_char(c), do: <<c::utf8>>
end
