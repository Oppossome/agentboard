defmodule AgentboardWeb.AccountLive do
  @moduledoc "You: changing your password and logging out."
  use AgentboardWeb, :live_view
  alias Agentboard.Accounts
  alias AgentboardWeb.Auth

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: gettext("You"), errors: [], round: 0)}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event(
        "password",
        %{"account" => %{"current_password" => current, "password" => new, "again" => again}},
        socket
      )
      when is_binary(current) and is_binary(new) do
    result =
      if new == again,
        do: Accounts.change_password(socket.assigns.current_scope, current, new),
        else: {:error, %{errors: [again: {gettext("isn't the same"), []}]}}

    case result do
      {:ok, ended} ->
        Auth.close_pages(ended)

        # A new round makes new, empty fields.
        {:noreply,
         socket
         |> update(:round, &(&1 + 1))
         |> assign(:errors, [])
         |> put_flash(
           :info,
           gettext("Your password is changed. You're logged out everywhere else.")
         )}

      {:error, {:wait, seconds}} ->
        {:noreply, put_flash(socket, :error, Auth.wait_message(seconds))}

      {:error, %{errors: errors}} ->
        {:noreply, assign(socket, :errors, errors)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, gettext("That didn't work. Try again."))}
    end
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, socket}

  defp messages(errors, field), do: for({^field, error} <- errors, do: translate_error(error))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:account}
      title={@page_title}
    >
      <:menu>
        <div class="mtop">
          <b>{@current_scope.member.name}</b>
          <span class="d">{@current_scope.member.job}</span>
        </div>
        <h4>{gettext("Your account")}</h4>
        <.nav id="menu-password" patch={~p"/account"} current>{gettext("Password")}</.nav>
      </:menu>
      <:actions>
        <.button id="log-out" href={~p"/login"} method="delete">{gettext("Log out")}</.button>
      </:actions>

      <form id={"password-form-#{@round}"} class="stack" phx-submit="password">
        <h3>{gettext("Change your password")}</h3>
        <input
          type="text"
          name="username"
          value={@current_scope.member.name}
          autocomplete="username"
          hidden
        />
        <.input
          :for={
            {field, label, complete} <- [
              {:current_password, gettext("Current password"), "current-password"},
              {:password, gettext("New password, at least 12 characters"), "new-password"},
              {:again, gettext("The same again"), "new-password"}
            ]
          }
          id={"account_#{field}_#{@round}"}
          name={"account[#{field}]"}
          value=""
          errors={messages(@errors, field)}
          type="password"
          label={label}
          autocomplete={complete}
          required
        />
        <div class="acts">
          <.button id="change-password" variant="primary">{gettext("Change password")}</.button>
        </div>
      </form>

      <:foot>{gettext("Changing it logs you out everywhere else")}</:foot>
    </Layouts.app>
    """
  end
end
