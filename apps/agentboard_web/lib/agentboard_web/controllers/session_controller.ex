defmodule AgentboardWeb.SessionController do
  use AgentboardWeb, :controller
  alias Agentboard.Accounts
  alias AgentboardWeb.Auth

  def new(conn, _params), do: show(conn, "", nil)

  def create(conn, %{"login" => %{"name" => name, "password" => password}})
      when is_binary(name) and is_binary(password) do
    case Accounts.log_in(name, password, Auth.ip(conn)) do
      {:ok, token} -> Auth.log_in(conn, token)
      {:error, :wrong} -> show(conn, name, gettext("The name or the password is wrong."))
      {:error, {:wait, seconds}} -> show(conn, name, Auth.wait_message(seconds))
    end
  end

  def create(conn, _params), do: show(conn, "", nil)

  def delete(conn, _params), do: Auth.log_out(conn)

  defp show(conn, name, problem) do
    conn
    |> put_status(if problem, do: :unprocessable_entity, else: :ok)
    |> assign(:page_title, gettext("Log in"))
    |> render(:new,
      form: Phoenix.Component.to_form(%{"name" => name}, as: :login),
      problem: problem,
      owner?: Accounts.owner?()
    )
  end
end
