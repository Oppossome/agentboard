defmodule AgentboardWeb.LinkController do
  @moduledoc """
  The link with which someone chooses a password. Opening it doesn't use it up,
  because chat programs open links to show a preview.
  """
  use AgentboardWeb, :controller
  alias Agentboard.Accounts
  alias AgentboardWeb.Auth

  def show(conn, %{"token" => token}), do: form(conn, token, %{}, [])

  def use(conn, %{"token" => token, "account" => %{"password" => password, "again" => again}})
      when is_binary(password) do
    if password == again do
      case Accounts.use_link(token, password) do
        {:ok, {session, ended}} ->
          Auth.close_pages(ended)
          Auth.log_in(conn, session)

        {:error, :not_found} ->
          gone(conn)

        {:error, %Ecto.Changeset{} = changeset} ->
          form(conn, token, %{}, changeset.errors)
      end
    else
      form(conn, token, %{}, again: {gettext("isn't the same"), []})
    end
  end

  def use(conn, %{"token" => token}), do: form(conn, token, %{}, [])

  defp form(conn, token, params, errors) do
    case Accounts.name_for_link(token) do
      nil ->
        gone(conn)

      name ->
        conn
        |> put_status(if errors == [], do: :ok, else: :unprocessable_entity)
        |> page(gettext("Choose a password"))
        |> render(:show,
          token: token,
          name: name,
          form: Phoenix.Component.to_form(params, as: :account, errors: errors)
        )
    end
  end

  defp gone(conn) do
    conn
    |> put_status(:not_found)
    |> page(gettext("This link doesn't work"))
    |> render(:gone)
  end

  # The address is a secret until it's used: keep it out of caches and other sites.
  defp page(conn, title) do
    conn
    |> assign(:page_title, title)
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end
end
