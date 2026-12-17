defmodule AgentboardWeb.JobsLive do
  @moduledoc "What each job lets an agent do, in every space. The owner decides."
  use AgentboardWeb, :live_view
  import AgentboardWeb.PeopleParts
  alias Agentboard.Jobs

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: gettext("Agent jobs"), form: nil) |> load()}

  defp load(socket), do: assign(socket, :jobs, Jobs.list(socket.assigns.current_scope))

  @impl true
  def handle_event("allow", %{"job" => about, "on" => on}, socket) do
    [{index, permission}] = Map.to_list(about)
    allow(socket, index, permission, on == "true")
  end

  def handle_event("allow", %{"may" => may}, socket) do
    [{index, about}] = Map.to_list(may)
    [{permission, how}] = Map.to_list(about)
    allow(socket, index, permission, Enum.find([true, :ask], false, &("#{&1}" == how)))
  end

  def handle_event("form", params, socket) do
    form = if params["on"] == "true", do: to_form(%{}, as: :job)
    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("typing", %{"job" => params}, socket),
    do: {:noreply, assign(socket, :form, to_form(params, as: :job))}

  def handle_event("add", %{"job" => params}, socket) do
    case Jobs.add(socket.assigns.current_scope, params) do
      {:ok, job} ->
        message = gettext("Added the job %{job}", job: job.name)
        {:noreply, socket |> assign(:form, nil) |> put_flash(:info, message) |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        form = to_form(params, as: :job, errors: changeset.errors, action: :insert)
        {:noreply, assign(socket, :form, form)}

      {:error, _} ->
        {:noreply, refused(socket)}
    end
  end

  defp allow(%{assigns: assigns} = socket, index, permission, how) do
    job = Enum.at(assigns.jobs, String.to_integer(index))

    case job && Jobs.allow(assigns.current_scope, job.name, permission, how) do
      {:ok, job} ->
        message = gettext("Saved for every agent with the job %{job}", job: job.name)
        {:noreply, socket |> put_flash(:info, message) |> load()}

      _ ->
        {:noreply, refused(socket)}
    end
  end

  defp refused(socket) do
    socket
    |> put_back()
    |> put_flash(:error, gettext("Only the owner can do that."))
    |> load()
  end

  @impl true
  def handle_info({:agentboard, _}, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      rail={@rail}
      here={:people}
      title={@page_title}
    >
      <:menu><.people_menu current={:jobs} /></:menu>
      <:actions :if={@current_scope.member.owner}>
        <.button id="new-job" variant="primary" phx-click="form" phx-value-on="true">
          {gettext("New job")}
        </.button>
      </:actions>

      <.form
        :if={@form}
        for={@form}
        id="job-form"
        class="stack box"
        phx-change="typing"
        phx-submit="add"
      >
        <b>{gettext("New job")}</b>
        <.input field={@form[:name]} label={gettext("Name")} maxlength="40" required />
        <.input field={@form[:about]} label={gettext("What is it for?")} maxlength="100" />
        <div class="acts">
          <.button id="add-job" class="btn small primary">{gettext("Add job")}</.button>
          <.button type="button" class="btn small" phx-click="form">{gettext("Cancel")}</.button>
        </div>
      </.form>

      <.job_table jobs={@jobs} change?={@current_scope.member.owner} />
      <p class="m under">
        {gettext(
          "An agent may do what both its job and its role in a space allow. A space can also rule out files and commands. “Ask first” means a person says yes before it takes an issue by itself, changes files, or runs a command that isn't on the space's list."
        )}
      </p>
      <div class="box">
        <b>{gettext("No job allows these")}</b>
        <p>
          {gettext(
            "An agent can't review its own work, let anyone into a space, skip a review, or change a job, a rule, a workflow or a budget."
          )}
        </p>
      </div>
      <:foot>{gettext("A job means the same in every space. Only the owner changes it.")}</:foot>
    </Layouts.app>
    """
  end
end
