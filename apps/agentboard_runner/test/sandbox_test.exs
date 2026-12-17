defmodule AgentboardRunner.SandboxTest do
  @moduledoc "Tries to get out of the sandbox, and to leave something behind."
  use ExUnit.Case, async: true
  alias AgentboardRunner.Sandbox

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    work = Path.join(dir, "work")
    File.mkdir_p!(work)
    {:ok, box} = Sandbox.new(home: Path.join(dir, "home"))
    %{box: box, work: work}
  end

  defp sh(c, script, opts \\ []), do: Sandbox.run(c.box, c.work, ["sh", "-c", script], opts)

  test "a program works in its own folder", c do
    assert {:ok, 0, "hello\n"} = sh(c, "echo hello | tee made")
    assert File.read!(Path.join(c.work, "made")) == "hello\n"
    assert {:ok, 3, "wrong\n"} = sh(c, "echo wrong >&2; exit 3")
    assert {:ok, 0, "in\0put"} = sh(c, "cat", input: "in\0put")
    assert {:ok, 0, "agent\n"} = sh(c, "whoami")
    assert {:ok, 0, "git version" <> _} = sh(c, "git --version")
  end

  test "it can't read keys", c do
    System.put_env("AGENTBOARD_TEST_KEY", "very-secret")
    on_exit(fn -> System.delete_env("AGENTBOARD_TEST_KEY") end)

    assert {:ok, 0, env} =
             sh(c, "env; cat /proc/[0-9]*/environ | tr '\\0' '\\n'; cat /proc/*/cmdline")

    assert env =~ "PATH="
    refute env =~ "very-secret"
    refute env =~ "AGENTBOARD"
  end

  test "it can't read or write other files", c do
    secret = Path.join(Path.dirname(c.work), "secret")
    File.write!(secret, "very-secret")
    File.ln_s!(secret, Path.join(c.work, "link"))
    File.mkdir_p!(Path.join(c.box.home, "projects"))

    for path <- [
          secret,
          "link",
          "../secret",
          "/proc/1/root#{secret}",
          "/proc/1/cwd/../secret",
          __ENV__.file,
          "/etc/shadow",
          "/etc/hosts",
          "/run",
          "/var",
          "/root",
          "/sys",
          System.user_home!(),
          Path.join(c.box.home, "projects")
        ] do
      assert {:ok, status, output} = sh(c, ~s(ls "#{path}"/ 2>&1 || cat "#{path}"))
      assert {path, status} != {path, 0}
      refute output =~ "very-secret"
    end

    assert {:ok, 0, "agent" <> rest} = sh(c, "cat /etc/passwd")
    assert length(String.split(rest, "\n", trim: true)) == 1

    for path <- [secret, "/nix/store/x", "/usr/x", "/bin/x", "/etc/passwd"],
        do: refute(match?({:ok, 0, _}, sh(c, ~s(echo x > "#{path}"))))

    assert File.read!(secret) == "very-secret"
    # What it writes elsewhere is gone afterwards.
    assert {:ok, 0, _} = sh(c, "echo x > /tmp/x; echo x > ~/x")
    assert {:ok, 0, "0\n"} = sh(c, "ls -A /tmp ~ | grep -c x || true")
  end

  test "it has no network, not even this computer", c do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)
    # It works from here.
    assert {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, port, [])
    :gen_tcp.close(socket)
    {:ok, _} = :gen_tcp.accept(listener)

    script = """
    for {address, port} <- [{{127, 0, 0, 1}, #{port}}, {{127, 0, 0, 1}, 5432}, {{1, 1, 1, 1}, 443}],
        do: IO.inspect(elem(:gen_tcp.connect(address, port, [], 2000), 0))
    IO.inspect(elem(:gen_tcp.connect(~c"openrouter.ai", 443, [], 2000), 0))
    """

    assert {:ok, 0, output} = Sandbox.run(c.box, c.work, ["elixir", "-e", script])
    assert String.split(output, "\n", trim: true) == List.duplicate(":error", 4)
    assert {:error, :timeout} = :gen_tcp.accept(listener, 100)
    assert {:ok, 0, devices} = sh(c, "cat /proc/net/dev")
    assert [_] = Regex.scan(~r/^\s*\w+:/m, devices)
  end

  test "it sees no other program, and can't make a sandbox of its own", c do
    assert {:ok, 0, count} = sh(c, "ls -d /proc/[0-9]* | wc -l")
    assert String.to_integer(String.trim(count)) < 8
    assert {:ok, status, _} = sh(c, "kill -9 #{System.pid()}")
    assert status != 0
    assert {:ok, status, _} = sh(c, "unshare --user true")
    assert status != 0
  end

  test "long output keeps its beginning and its end", c do
    assert {:ok, 0, output} = sh(c, "echo first; seq 100000; echo last", limit: 1000)
    assert String.length(output) < 1100
    assert output =~ ~r/^first\n1\n.*\[…\].*\nlast\n$/s
  end

  # Programs of this test have a number that nothing else has.
  defp number, do: "98765" <> String.pad_leading("#{System.unique_integer([:positive])}", 4, "0")

  defp running?(number) do
    {_, status} = System.cmd("pgrep", ["-f", "^sleep #{number}"])
    status == 0
  end

  defp wait_until(fun, tries \\ 200) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("it didn't happen")
      true -> receive(do: (:never -> nil), after: (25 -> wait_until(fun, tries - 1)))
    end
  end

  # Starts some that don't want to end.
  defp stubborn(n),
    do: "trap '' TERM INT HUP; (setsid sleep #{n} &) ; nohup sleep #{n} & sleep #{n}"

  test "nothing is left when the program ends or its time is up", c do
    n = number()
    assert {:ok, 0, _} = sh(c, "(setsid sleep #{n} >/dev/null 2>&1 &); exit 0")
    wait_until(fn -> not running?(n) end)
    assert {:error, :timeout} = sh(c, stubborn(n), timeout: 500)
    wait_until(fn -> not running?(n) end)
    refute_received {_, _}
  end

  test "nothing is left when whoever started it is killed", c do
    n = number()
    pid = spawn(fn -> sh(c, stubborn(n)) end)
    wait_until(fn -> running?(n) end)
    Process.exit(pid, :kill)
    wait_until(fn -> not running?(n) end)
  end

  test "nothing is left when the whole program crashes", c do
    n = number()

    script = """
    {:ok, box} = AgentboardRunner.Sandbox.new(home: #{inspect(c.box.home)})
    AgentboardRunner.Sandbox.run(box, #{inspect(c.work)}, ["sh", "-c", #{inspect(stubborn(n))}])
    """

    paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])

    port =
      Port.open({:spawn_executable, System.find_executable("elixir")}, [
        :binary,
        :stderr_to_stdout,
        args: paths ++ ["-e", script]
      ])

    {:os_pid, starter} = Port.info(port, :os_pid)
    wait_until(fn -> running?(n) end)
    {_, 0} = System.cmd("kill", ["-9", "#{starter}"])
    wait_until(fn -> not running?(n) end)
  end

  test "one that can't be trusted is never used", %{tmp_dir: dir} do
    assert {:error, _} = Sandbox.new(home: dir, read: ["/does/not/exist"])
    # Its own folder is readable inside, so this one leaks.
    home = Path.join(dir, "leaky")
    File.mkdir_p!(home)
    assert {:error, reason} = Sandbox.new(home: home, read: [home])
    assert reason =~ "can read a file outside"
  end

  test "more folders can be read, and never changed", %{tmp_dir: dir} = c do
    more = Path.join(dir, "more")
    File.mkdir_p!(more)
    File.write!(Path.join(more, "a"), "found")
    {:ok, box} = Sandbox.new(home: c.box.home, read: [more])
    c = %{c | box: box}
    assert {:ok, 0, "found"} = sh(c, "cat #{more}/a")
    assert {:ok, status, _} = sh(c, "echo x > #{more}/a")
    assert status != 0
  end
end
