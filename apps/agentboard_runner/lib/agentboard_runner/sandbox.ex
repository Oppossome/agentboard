defmodule AgentboardRunner.Sandbox do
  @moduledoc """
  Runs a program where it can't do harm. From inside there is:

    * one folder that it can change, `/work`
    * the programs of this system, read-only, and nothing else of its files
    * the network namespace of this computer
    * no other program, and none of our environment, where a key could be
    * an empty home and an empty `/tmp`, that are gone afterwards

  It's made with bubblewrap, so it only works on Linux. `new/1` tries it out first. When
  that fails there is no sandbox, and then there are no tools either.

  Everything that ran is gone once the program ends, its time is up, or the process that
  called `run/4` ends for any reason.
  """
  defstruct [:home, :sh, :before, :path, :read, :cert]

  @type t :: %__MODULE__{}

  # The programs of a system are here. Those that don't exist are left out.
  @system ~w(/nix/store /usr /bin /sbin /lib /lib64 /etc/alternatives)
  @minutes 10
  @limit 40_000

  @doc """
  Makes a sandbox and checks that it keeps things out.

  ## Options

    * `:home` - a folder for its own files
    * `:read` - more folders that can be read inside, such as a project's dependencies
    * `:memory` - how much everything inside can use together, such as `"4G"`
  """
  def new(opts) do
    home = Path.expand(opts[:home])
    read = for p <- opts[:read] || [], p != "", do: Path.expand(p)

    with {:ok, sh} <- find("sh"),
         {:ok, env} <- find("env"),
         {:ok, bwrap} <- find("bwrap"),
         [] <- Enum.reject(read, &File.exists?/1) do
      File.mkdir_p!(Path.join(home, "tmp"))
      File.chmod!(home, 0o700)
      names!(home)
      cert = cert!(home)

      box = %__MODULE__{
        home: home,
        sh: sh,
        read: read,
        path: path(read),
        cert: cert,
        # Bubblewrap stays as the first process inside and keeps the environment it was
        # started with, where anything inside can read it. So it gets none.
        before: limits(opts[:memory] || "4G") ++ [env, "-i", bwrap]
      }

      with :ok <- check(box), do: {:ok, box}
    else
      {:missing, name} -> {:error, "#{name} isn't installed"}
      [missing | _] -> {:error, "#{missing} doesn't exist"}
    end
  end

  defp find(name) do
    case System.find_executable(name) do
      nil -> {:missing, name}
      path -> {:ok, path}
    end
  end

  # Some programs want to know who they are.
  defp names!(home) do
    %{uid: uid, gid: gid} = File.stat!(home)

    File.write!(
      Path.join(home, "passwd"),
      "agent:x:#{uid}:#{gid}:agent:/home/agent:/bin/sh\n"
    )

    File.write!(Path.join(home, "group"), "agent:x:#{gid}:\n")
  end

  defp cert!(home) do
    candidates =
      [
        System.get_env("SSL_CERT_FILE"),
        System.get_env("NIX_SSL_CERT_FILE"),
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/ssl/certs/ca-bundle.crt",
        "/etc/pki/tls/certs/ca-bundle.crt"
      ]

    usable? = &(&1 && File.regular?(&1))

    # The Nix store can be huge, so only when there's nothing else.
    case Enum.find(candidates, usable?) ||
           Enum.find(Path.wildcard("/nix/store/*/etc/ssl/certs/ca-bundle.crt"), usable?) do
      nil ->
        nil

      source ->
        cert = Path.join(home, "ca-certificates.crt")
        File.cp!(source, cert)
        File.chmod!(cert, 0o644)
        cert
    end
  end

  # Where programs are, without links that lead out of the sandbox.
  defp path(read) do
    roots = Enum.map(@system ++ read, &real/1)

    (System.get_env("PATH") || "")
    |> String.split(":", trim: true)
    |> Enum.map(&real/1)
    |> Enum.filter(fn dir ->
      Enum.any?(roots, &(dir == &1 or String.starts_with?(dir, &1 <> "/")))
    end)
    |> Enum.uniq()
    |> Enum.join(":")
  end

  defp real(path) do
    case System.cmd("realpath", [path], stderr_to_stdout: true) do
      {found, 0} -> String.trim(found)
      _ -> path
    end
  end

  # Systemd can limit all programs inside together. Where it doesn't run, there is no limit
  # on memory.
  defp limits(memory) do
    with {:ok, systemd} <- find("systemd-run"),
         limit =
           [systemd, "--user", "--scope", "--quiet", "--collect"] ++
             Enum.flat_map(
               ["MemoryMax=#{memory}", "MemorySwapMax=0", "TasksMax=2000"],
               &["-p", &1]
             ),
         {_, 0} <- System.cmd(hd(limit), tl(limit) ++ ["true"], stderr_to_stdout: true) do
      limit
    else
      _ -> []
    end
  end

  @doc """
  Runs a program with its arguments in `dir`, which is `/work` inside. Returns
  `{:ok, status, output}`, with the middle left out if it's long, or `{:error, :timeout}`.

  ## Options

    * `:input` - what the program reads
    * `:input_file` - or a file outside that it reads
    * `:output` - a file outside for what it prints, instead of returning that
    * `:limit` - how many bytes to return at most
    * `:env` - more variables, as pairs
    * `:timeout` - in milliseconds. Usually #{@minutes} minutes
  """
  def run(%__MODULE__{} = box, dir, [_ | _] = command, opts \\ []) do
    input = if opts[:input], do: keep(box, opts[:input])

    try do
      args =
        [script(), input || opts[:input_file] || "/dev/null", opts[:output] || "-"] ++
          box.before ++ inside(box, dir, opts[:env] || []) ++ ["--" | command]

      port =
        Port.open({:spawn_executable, box.sh}, [
          :binary,
          :exit_status,
          :hide,
          args: args
        ])

      until = now() + (opts[:timeout] || @minutes * 60_000)
      collect(port, until, div(opts[:limit] || @limit, 2), "", "", false)
    after
      if input, do: File.rm(input)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp script, do: Application.app_dir(:agentboard_runner, "priv/start.sh")

  defp keep(box, text) do
    path = Path.join([box.home, "tmp", Base.url_encode64(:crypto.strong_rand_bytes(12))])
    File.write!(path, text)
    path
  end

  defp inside(box, dir, env) do
    env =
      [
        {"PATH", box.path},
        {"HOME", "/home/agent"},
        {"TMPDIR", "/tmp"},
        {"LANG", "C.UTF-8"},
        {"SSL_CERT_DIR", "/etc/ssl/certs"}
      ] ++
        if(box.cert,
          do: [{"SSL_CERT_FILE", "/etc/ssl/certs/ca-certificates.crt"}],
          else: []
        ) ++
        env

    Enum.concat([
      # Its own list of processes, users and everything except the network namespace.
      ~w(--unshare-all --share-net --unshare-user --disable-userns --die-with-parent --new-session),
      ~w(--cap-drop ALL --clearenv --hostname sandbox),
      Enum.flat_map(@system, &["--ro-bind-try", &1, &1]),
      Enum.flat_map(box.read, &["--ro-bind", &1, &1]),
      ["--ro-bind", Path.join(box.home, "passwd"), "/etc/passwd"],
      ["--ro-bind", Path.join(box.home, "group"), "/etc/group"],
      if(File.regular?("/etc/resolv.conf"),
        do: ["--ro-bind", "/etc/resolv.conf", "/etc/resolv.conf"],
        else: []
      ),
      if(box.cert,
        do: [
          "--dir",
          "/etc/ssl/certs",
          "--ro-bind",
          box.cert,
          "/etc/ssl/certs/ca-certificates.crt",
          "--ro-bind",
          box.cert,
          "/etc/ssl/certs/ca-bundle.crt"
        ],
        else: []
      ),
      ~w(--proc /proc --dev /dev --tmpfs /tmp --dir /home/agent),
      ["--bind", dir, "/work", "--chdir", "/work"],
      Enum.flat_map(env, fn {name, value} -> ["--setenv", name, value] end)
    ])
  end

  # The first half of what's allowed stays, and the newest of the rest.
  defp collect(port, until, half, first, last, cut?) do
    receive do
      {^port, {:data, data}} ->
        room = half - byte_size(first)
        {more, rest} = split(data, room)
        last = last <> rest
        over = byte_size(last) - half

        if over > 0,
          do: collect(port, until, half, first <> more, binary_part(last, over, half), true),
          else: collect(port, until, half, first <> more, last, cut?)

      {^port, {:exit_status, status}} ->
        middle = if cut?, do: "\n[…]\n", else: ""
        {:ok, status, String.replace_invalid(first <> middle <> last)}
    after
      max(until - now(), 0) ->
        # `start.sh` sees that and kills everything.
        Port.close(port)
        flush(port)
        {:error, :timeout}
    end
  end

  defp split(data, room) when room >= byte_size(data), do: {data, ""}

  defp split(data, room),
    do: {binary_part(data, 0, room), binary_part(data, room, byte_size(data) - room)}

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
    after
      0 -> :ok
    end
  end

  # Tries to get out, with files and a variable that only exist for this.
  defp check(box) do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(12))
    work = Path.join([box.home, "tmp", "check-" <> secret])
    outside = Path.join([box.home, "tmp", "secret-" <> secret])
    File.mkdir_p!(work)
    File.write!(outside, secret)

    script = """
    echo works > made || echo "can't write in its folder"
    cat "$1" 2>/dev/null && echo "can read a file outside"
    (echo x > "$2/x") 2>/dev/null && echo "can write outside"
    cat /proc/[0-9]*/environ | tr '\\0' '\\n' | grep AGENTBOARD_ && echo "can read our environment"
    :
    """

    System.put_env("AGENTBOARD_SANDBOX_CHECK", secret)

    try do
      command = ["sh", "-c", script, "sh", outside, box.home]

      case run(box, work, command, timeout: 20_000) do
        {:ok, 0, ""} ->
          if File.read(Path.join(work, "made")) == {:ok, "works\n"},
            do: :ok,
            else: {:error, "nothing was written in its folder"}

        {:ok, _, output} ->
          {:error, output |> String.replace(secret, "") |> String.trim()}

        {:error, :timeout} ->
          {:error, "it didn't answer"}
      end
    after
      System.delete_env("AGENTBOARD_SANDBOX_CHECK")
      File.rm_rf!(work)
      File.rm!(outside)
    end
  end
end
