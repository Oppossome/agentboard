defmodule AgentboardWeb.SessionHTML do
  use AgentboardWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.door flash={@flash} title={gettext("Log in")}>
      <.form for={@form} id="login-form" action={~p"/login"}>
        <p :if={@problem} id="login-problem" class="box risk" role="alert">{@problem}</p>
        <.input
          field={@form[:name]}
          label={gettext("Name")}
          autocomplete="username"
          autocapitalize="none"
          required
          autofocus
        />
        <.input
          field={@form[:password]}
          type="password"
          label={gettext("Password")}
          autocomplete="current-password"
          required
        />
        <.button id="login-button" variant="primary">{gettext("Log in")}</.button>
      </.form>
      <p class="m">
        {gettext("No account, or forgot your password? Ask the owner of agentboard for a link.")}
      </p>
    </Layouts.door>
    """
  end
end
