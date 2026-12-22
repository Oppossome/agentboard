defmodule AgentboardWeb.Typing do
  @moduledoc """
  Keeps what someone types in a form, so that a page that loads again doesn't undo it.

  A form with `phx-change="typing"` sends what it holds. This puts that into the assign that
  holds the form of that name. A page whose form isn't such an assign handles `"typing"`
  itself.
  """
  import Phoenix.Component, only: [assign: 3, to_form: 2]
  alias Phoenix.HTML.Form

  def on_mount(:default, _params, _session, socket),
    do: {:cont, Phoenix.LiveView.attach_hook(socket, :typing, :handle_event, &typing/3)}

  defp typing("typing", params, %{assigns: assigns} = socket) do
    found =
      Enum.find_value(assigns, fn
        {key, %Form{name: name}} when is_map_key(params, name) -> {key, name}
        _ -> nil
      end)

    case found do
      {key, name} -> {:halt, assign(socket, key, to_form(params[name], as: name))}
      nil -> {:cont, socket}
    end
  end

  defp typing(_event, _params, socket), do: {:cont, socket}
end
