defmodule AgentboardWeb.LinkHTML do
  use AgentboardWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.door flash={@flash} title={gettext("Hello, %{name}", name: @name)}>
      <p>
        {gettext("Choose a password. You log in with your name, %{name}, and this password.",
          name: @name
        )}
      </p>
      <.form for={@form} id="link-form" action={~p"/link/#{@token}"}>
        <input type="text" name="username" value={@name} autocomplete="username" hidden />
        <.input
          id="account_password"
          name="account[password]"
          value=""
          errors={messages(@form, :password)}
          type="password"
          label={gettext("New password, at least 12 characters")}
          autocomplete="new-password"
          required
          autofocus
        />
        <.input
          id="account_again"
          name="account[again]"
          value=""
          errors={messages(@form, :again)}
          type="password"
          label={gettext("The same again")}
          autocomplete="new-password"
          required
        />
        <.button id="link-button" variant="primary">{gettext("Save and log in")}</.button>
      </.form>
    </Layouts.door>
    """
  end

  def gone(assigns) do
    ~H"""
    <Layouts.door flash={@flash} title={gettext("This link doesn't work")}>
      <p id="link-gone">
        {gettext("It was used already, or it's too old. Ask the owner of agentboard for a new one.")}
      </p>
    </Layouts.door>
    """
  end

  defp messages(form, field), do: for({^field, error} <- form.errors, do: translate_error(error))
end
