defmodule AgentboardWeb.JobsLiveTest do
  use AgentboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Agentboard.Jobs

  defp job(scope, name), do: Enum.find(Jobs.list(scope), &(&1.name == name))
  defp allows(scope, name), do: job(scope, name).allows

  test "the owner decides what a job allows, and adds one", %{conn: conn} do
    owner = owner()
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people/jobs")

    view |> form("#job-0-commands", may: %{0 => %{commands: "ask"}}) |> render_change()
    assert %{asks: [:commands]} = job(scope(owner), "Engineer")
    assert has_element?(view, "#job-0-commands option[value=ask][selected]")

    view |> form("#job-0-commands", may: %{0 => %{commands: "false"}}) |> render_change()
    assert %{asks: []} = job(scope(owner), "Engineer")
    refute :commands in allows(scope(owner), "Engineer")

    # Only what has a question can be asked about.
    refute has_element?(view, "#jobs input[name*=ask]")

    view |> element("#new-job") |> render_click()
    view |> form("#job-form", job: %{name: "engineer"}) |> render_submit()
    assert has_element?(view, "#job-form .error")
    view |> form("#job-form", job: %{name: "Tester", about: "Breaks things"}) |> render_submit()
    refute has_element?(view, "#job-form")
    assert has_element?(view, "#jobs th", "Tester")
    assert :files in allows(scope(owner), "Tester")
  end

  test "others only read it", %{conn: conn} do
    me = person()
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/people/jobs")
    refute has_element?(view, "#new-job")
    assert has_element?(view, "#job-0-files-choice[disabled]")
    render_change(view, "allow", %{"may" => %{"0" => %{"files" => "false"}}})
    render_submit(view, "add", %{"job" => %{"name" => "Mine"}})
    assert :files in allows(scope(me), "Engineer")
    refute Enum.any?(Jobs.list(scope(me)), &(&1.name == "Mine"))
  end
end
