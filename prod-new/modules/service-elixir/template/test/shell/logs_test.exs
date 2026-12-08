defmodule Service.Shell.LogsTest do
  use ExUnit.Case, async: true

  alias Service.Shell.Logs

  test "logs escape quotes, backslashes and control characters" do
    {:ok, device} = StringIO.open("")
    Logs.info(device, "a\"b\n", %{"k" => "\\"})
    {_in, line} = StringIO.contents(device)
    assert line =~ ~S("msg":"a\"b\u000a")
    assert line =~ ~S("k":"\\")
    assert line =~ ~S("level":"info")
  end

  test "a log line is one JSON object with sorted keys and a timestamp" do
    {:ok, device} = StringIO.open("")
    Logs.error(device, "boom", %{"z" => "1", "a" => "2"})
    {_in, line} = StringIO.contents(device)
    assert String.ends_with?(line, "}\n")
    assert [_] = String.split(line, "\n", trim: true)
    assert Regex.match?(~r/\A\{"a":"2","level":"error","msg":"boom","ts":"[^"]+","z":"1"\}\n\z/, line)
  end

  test "invalid UTF-8 never breaks the line" do
    assert Logs.escape(<<"ok", 255, "x">>) == "ok" <> <<0xEF, 0xBF, 0xBD>> <> "x"
  end
end
