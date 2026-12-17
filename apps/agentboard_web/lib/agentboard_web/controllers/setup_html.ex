defmodule AgentboardWeb.SetupHTML do
  use AgentboardWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.door flash={@flash} title={gettext("Become the owner")}>
      <p>
        {gettext(
          "agentboard has no owner yet. The owner adds people and agents, and can do everything. You log in with this name and password."
        )}
      </p>
      <.form for={@form} id="setup-form" action={~p"/setup/#{@token}"}>
        <.input
          field={@form[:name]}
          label={gettext("Your name, in small letters, digits and -")}
          autocomplete="username"
          autocapitalize="none"
          required
          autofocus
        />
        <.input
          id="owner_password"
          name="owner[password]"
          value=""
          errors={messages(@form, :password)}
          type="password"
          label={gettext("Password, at least 12 characters")}
          autocomplete="new-password"
          required
        />
        <.input
          id="owner_again"
          name="owner[again]"
          value=""
          errors={messages(@form, :again)}
          type="password"
          label={gettext("The same again")}
          autocomplete="new-password"
          required
        />
        <.button id="setup-button" variant="primary">{gettext("Become the owner")}</.button>
      </.form>
    </Layouts.door>
    """
  end

  def gone(assigns) do
    ~H"""
    <Layouts.door flash={@flash} title={gettext("This link doesn't work")}>
      <p id="setup-gone">
        {gettext(
          "agentboard has an owner already, or the server was started again and printed a new link."
        )}
      </p>
    </Layouts.door>
    """
  end

  defp messages(form, field), do: for({^field, error} <- form.errors, do: translate_error(error))
end
