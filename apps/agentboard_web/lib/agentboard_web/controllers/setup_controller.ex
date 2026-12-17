defmodule AgentboardWeb.SetupController do
  @moduledoc """
  The page on which the first person becomes the owner, with the link that the server
  printed on its console.
  """
  use AgentboardWeb, :controller
  alias Agentboard.Accounts
  alias AgentboardWeb.Auth

  def show(conn, %{"token" => token}), do: form(conn, token, %{}, [])

  def create(conn, %{"token" => token, "owner" => %{} = params}) do
    %{"name" => name, "password" => password, "again" => again} =
      Map.merge(%{"name" => "", "password" => "", "again" => ""}, params)

    cond do
      not Enum.all?([name, password, again], &is_binary/1) ->
        form(conn, token, %{}, [])

      password != again ->
        form(conn, token, %{"name" => name}, again: {gettext("isn't the same"), []})

      true ->
        case Accounts.become_owner(token, name, password) do
          {:ok, session} ->
            Auth.log_in(conn, session)

          {:error, :not_found} ->
            gone(conn)

          {:error, %Ecto.Changeset{} = changeset} ->
            form(conn, token, %{"name" => name}, changeset.errors)
        end
    end
  end

  def create(conn, %{"token" => token}), do: form(conn, token, %{}, [])

  defp form(conn, token, params, errors) do
    if Accounts.setup_token?(token) do
      conn
      |> put_status(if errors == [], do: :ok, else: :unprocessable_entity)
      |> page(gettext("Become the owner"))
      |> render(:show,
        token: token,
        form: Phoenix.Component.to_form(params, as: :owner, errors: errors)
      )
    else
      gone(conn)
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
