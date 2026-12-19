defmodule Agentboard.Notifications.Sender do
  @moduledoc """
  Puts a notification into words and sends it. That is up to the web, which knows where things
  are shown. `config :agentboard, notifier: ...` says which module does it.
  """
  alias Agentboard.Notifications.{Browser, Choices}

  @type push :: %{
          browser: Browser.t(),
          choices: Choices.t(),
          keys: {binary, binary},
          items: [map, ...],
          still: [String.t()]
        }

  @doc """
  Sends one to a browser. `items` is what it's about, see `Agentboard.Inbox.items/1`. `still`
  has the tags of everything that waits, so the browser can take away the rest.

  Returns `:ok`, `:gone` if this browser can't be reached any more, `{:later, seconds}`,
  `{:error, reason}` to try again, or `{:refused, reason}` if that makes no sense.
  """
  @callback deliver(push) ::
              :ok
              | :gone
              | {:later, pos_integer}
              | {:error, String.t()}
              | {:refused, String.t()}
end
