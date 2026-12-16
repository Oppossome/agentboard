defmodule AgentboardWeb.PageController do
  use AgentboardWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
