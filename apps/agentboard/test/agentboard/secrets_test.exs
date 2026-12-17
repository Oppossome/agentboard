defmodule Agentboard.SecretsTest do
  use ExUnit.Case, async: true
  alias Agentboard.Runs.Secrets

  # Put together here, so that nothing that looks for keys in this project finds one.
  @letters "abcdefghij0123456789ABCD"

  test "keys and passwords are gone, and what they were for stays" do
    for {text, left} <- [
          {"use sk-or-v1-#{@letters} now", "use [removed] now"},
          {"sk-ant-api03-#{@letters}-#{@letters}", nil},
          {"sk_live_#{@letters}", "[removed]"},
          {"ghp_#{@letters}", "[removed]"},
          {"github_pat_#{@letters}_x", "[removed]"},
          {"AKIA" <> "ABCDEFGH12345678", "[removed]"},
          {"eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.abcdefghijk", "[removed]"},
          {"OPENROUTER_API_KEY=#{@letters}\nPORT=4000",
           "OPENROUTER_API_KEY=[removed]\nPORT=4000"},
          {"+  export DB_PASSWORD=hunter22", "+  export DB_PASSWORD=[removed]"},
          {~s(password: "hunter22", port: 1), ~s(password: "[removed]", port: 1)},
          {~s("api_key" => 'hunter22'), ~s("api_key" => '[removed]')},
          {"Authorization: Bearer abc", "Authorization: Bearer [removed]"},
          {"ecto://me:hunter2@host/db", "ecto://me:[removed]@host/db"},
          {"a\n-----BEGIN RSA PRIVATE KEY-----\nMII\n-----END RSA PRIVATE KEY-----\nb",
           "a\n[removed]\nb"},
          # One that is cut off.
          {"-----BEGIN PRIVATE KEY-----\nMII", "[removed]"}
        ] do
      cleaned = Secrets.clean(text)
      if left, do: assert(cleaned == left)
      refute cleaned =~ @letters
      refute cleaned =~ "hunter2"
    end
  end

  test "what only talks about them stays" do
    for text <- [
          "The password must have 12 characters.",
          "token = tokenize(text)",
          ~s|System.get_env("API_KEY")|,
          "def secret?(value), do: value",
          "https://example.com/a:b@c",
          "commit 4b825dc642cb6eb9a060e54bf8d69288fbee4904"
        ],
        do: assert(Secrets.clean(text) == text)
  end

  test "text that the database can't store is made fit" do
    assert Secrets.clean("a\0b" <> <<255>>) == "ab�"
    assert Secrets.clean(nil) == nil
  end

  test "a key that this program has is removed wherever it is" do
    Secrets.know(["plain words as a key", nil, ""])
    assert Secrets.clean("xplain words as a keyx") == "x[removed]x"
  after
    Secrets.know([])
  end
end
