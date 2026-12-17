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

  test "the owner changes what a job is for", %{conn: conn} do
    owner = owner()
    {:ok, view, _} = conn |> log_in(owner) |> live(~p"/people/jobs")
    reviewer = Enum.find_index(Jobs.list(scope(owner)), &(&1.name == "Reviewer"))

    view |> element("#describe-#{reviewer}") |> render_click()
    assert has_element?(view, "#about-form input[value='Checks finished work']")

    long = String.duplicate("x", 101)
    view |> form("#about-form", about: %{about: long}) |> render_submit()
    assert has_element?(view, "#about-form .error")
    assert job(scope(owner), "Reviewer").about == "Checks finished work"

    view |> form("#about-form", about: %{about: "Finds what could be simpler"}) |> render_submit()
    refute has_element?(view, "#about-form")
    assert job(scope(owner), "Reviewer").about == "Finds what could be simpler"
    assert has_element?(view, "#describe-#{reviewer}", "Finds what could be simpler")

    # Cancelled, nothing changes.
    view |> element("#describe-#{reviewer}") |> render_click()
    view |> element("#about-form button", "Cancel") |> render_click()
    refute has_element?(view, "#about-form")
  end

  test "others only read it", %{conn: conn} do
    me = person()
    {:ok, view, _} = conn |> log_in(me) |> live(~p"/people/jobs")
    refute has_element?(view, "#describe-0")
    render_click(view, "describe", %{"job" => "0"})
    render_submit(view, "save_about", %{"about" => %{"about" => "Mine"}})
    refute job(scope(me), "Engineer").about == "Mine"
    refute has_element?(view, "#new-job")
    assert has_element?(view, "#job-0-files-choice[disabled]")
    render_change(view, "allow", %{"may" => %{"0" => %{"files" => "false"}}})
    render_submit(view, "add", %{"job" => %{"name" => "Mine"}})
    assert :files in allows(scope(me), "Engineer")
    refute Enum.any?(Jobs.list(scope(me)), &(&1.name == "Mine"))
  end
end
