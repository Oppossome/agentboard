defmodule Agentboard.Runs.Secrets do
  @moduledoc """
  Takes keys and passwords out of what an agent saw, before it's saved. An agent never
  gets any of ours. These are the ones that someone left in a project, and what looks like
  one.
  """
  @gone "[removed]"

  defp patterns do
    [
      ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/s,
      ~r/\b(?:sk|pk|rk)[-_](?=[A-Za-z_-]*\d)[A-Za-z0-9_-]{16,}/,
      ~r/\b(?:gh[pousr]_|github_pat_|glpat-|xox[abprs]-|npm_|hf_)[A-Za-z0-9_-]{16,}/,
      ~r/\b(?:AKIA|ASIA)[A-Z0-9]{16}\b/,
      ~r/\bAIza[A-Za-z0-9_-]{30,}/,
      ~r/\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,}/
    ]
  end

  # These keep the part that says what it was.
  defp after_name do
    [
      ~r/((?:password|passwd|secret|token|api[_-]?key|access[_-]?key|secret[_-]?key[_-]?base)["']?\s*(?:=>|[:=])\s*["'])[^"'\s]{6,}(?=["'])/i,
      ~r/(^[ \t+-]*(?:export +)?[A-Z0-9_]*(?:PASSWORD|SECRET|TOKEN|API_KEY|ACCESS_KEY)[A-Z0-9_]*=)[^\s"'$]{6,}/m,
      ~r/(\bauthorization:\s*(?:bearer|basic)\s+)[^\s"']+/i,
      ~r/(\b[a-z][a-z0-9+.-]*:\/\/[^\s:\/@"']*:)[^\s@\/"']+(?=@)/i
    ]
  end

  @doc "Keys that this program has. They are removed wherever they show up."
  def know(secrets),
    do: :persistent_term.put(__MODULE__, Enum.filter(secrets, &(is_binary(&1) and &1 != "")))

  def clean(nil), do: nil

  def clean(text) do
    # The database can't store a zero byte, or bytes that aren't text.
    text = text |> String.replace_invalid() |> String.replace(<<0>>, "")
    text = Enum.reduce(:persistent_term.get(__MODULE__, []), text, &String.replace(&2, &1, @gone))
    text = Enum.reduce(patterns(), text, &Regex.replace(&1, &2, @gone))
    Enum.reduce(after_name(), text, &Regex.replace(&1, &2, "\\1#{@gone}"))
  end
end
