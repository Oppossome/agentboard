defmodule AgentboardRunner.KeyTest do
  use ExUnit.Case
  alias AgentboardRunner.Key

  @moduletag :tmp_dir

  setup do
    on_exit(fn ->
      System.delete_env("OPENROUTER_API_KEY")
      Application.delete_env(:agentboard_runner, :key)
      Application.put_env(:agentboard_runner, :env_file, nil)
    end)
  end

  defp env_file(dir, text) do
    path = Path.join(dir, ".env")
    File.write!(path, text)
    Application.put_env(:agentboard_runner, :env_file, path)
  end

  defp key, do: Application.get_env(:agentboard_runner, :key)

  test "a saved key is found, and only its owner can read it", %{tmp_dir: dir} do
    home = Path.join(dir, "home")
    refute Key.take(home)

    assert :ok = Key.save(home, "sk-or-v1-first1\n")
    assert :ok = Key.save(home, "sk-or-v1-second2\n")
    assert Key.take(home)
    assert key() == "sk-or-v1-second2"

    assert [file] = File.ls!(home)
    assert Bitwise.band(File.stat!(Path.join(home, file)).mode, 0o777) == 0o600
    assert Bitwise.band(File.stat!(home).mode, 0o777) == 0o700
  end

  test "nothing and several words are no key", %{tmp_dir: dir} do
    for wrong <- ["", " \n", "two words"], do: assert({:error, _} = Key.save(dir, wrong))
    refute Key.take(dir)
  end

  test "a key in .env is found, however it's written", %{tmp_dir: dir} do
    for line <- [
          "OPENROUTER_API_KEY=sk-1",
          "export OPENROUTER_API_KEY='sk-1'",
          ~s(OPENROUTER_API_KEY = "sk-1" # mine),
          "OPENROUTER_API_KEY=sk-1 # mine",
          "A=1\r\nOPENROUTER_API_KEY=sk-1\r\nB=2\r\n",
          "OPENROUTER_API_KEY=old\nOPENROUTER_API_KEY=sk-1"
        ] do
      Application.delete_env(:agentboard_runner, :key)
      env_file(dir, line)
      assert Key.take(dir), line
      assert key() == "sk-1", line
      # Programs that we start would get it from there.
      assert System.get_env("OPENROUTER_API_KEY") == nil
    end
  end

  test "a .env without a key is no key", %{tmp_dir: dir} do
    for text <- [
          "",
          "OPENROUTER_API_KEY=",
          "#OPENROUTER_API_KEY=sk-1",
          "MY_OPENROUTER_API_KEY=sk-1"
        ] do
      env_file(dir, text)
      refute Key.take(dir), text
    end
  end

  test "the environment counts before .env, and that before a saved key", %{tmp_dir: dir} do
    :ok = Key.save(dir, "saved")
    env_file(dir, "OPENROUTER_API_KEY=")
    System.put_env("OPENROUTER_API_KEY", "")
    assert Key.take(dir)
    assert key() == "saved"

    env_file(dir, "OPENROUTER_API_KEY=file")
    assert Key.take(dir)
    assert key() == "file"

    System.put_env("OPENROUTER_API_KEY", "given")
    assert Key.take(dir)
    assert key() == "given"
  end

  test "one from the environment counts first, and is gone from there", %{tmp_dir: dir} do
    :ok = Key.save(dir, "sk-or-v1-saved1")
    System.put_env("OPENROUTER_API_KEY", "sk-or-v1-given1")
    assert Key.take(dir)
    assert key() == "sk-or-v1-given1"
    assert System.get_env("OPENROUTER_API_KEY") == nil
  end
end
