defmodule Agentboard.Meaning.Keeper do
  @moduledoc """
  Makes the vectors that are missing: of what is new, of what was changed, and of everything
  after the model was changed. It only runs where the model is, and does nothing until that's
  ready. It answers other programs that ask for a vector too, see `Agentboard.Meaning`.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias Agentboard.Events.Log
  alias Agentboard.Issues.Issue
  alias Agentboard.Knowledge.{Entry, Gap}
  alias Agentboard.Notes.Note
  alias Agentboard.{Meaning, Relay, Repo}

  # A change is often followed by another one.
  @soon 300
  @look 5_000
  @at_once 8

  # What people look for, first.
  @kinds [Entry, Gap, Note, Issue]

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # Those who wait for an answer get it from a task.
  @answers __MODULE__.Answers

  @doc "What to start beside the model, in the program that has it."
  def children, do: [{Task.Supervisor, name: @answers}, __MODULE__]

  @impl true
  def init(nil) do
    Phoenix.PubSub.subscribe(Agentboard.PubSub, Meaning.topic())
    Phoenix.PubSub.subscribe(Agentboard.PubSub, Log.runs_topic())
    {:ok, plan(%{timer: nil, spaces: MapSet.new()}, @look)}
  end

  @impl true
  def handle_info(:look, state) do
    {more, spaces} = work()
    state = %{state | timer: nil, spaces: Enum.into(spaces, state.spaces)}

    if more == :more do
      {:noreply, plan(state, 0)}
    else
      # What fits something may be different now, so open pages look again. Only once, also
      # when there was a lot to do.
      for id <- state.spaces,
          do: Relay.broadcast(Log.topic(id), {:event, id, Log.last_number(id)})

      {:noreply, plan(%{state | spaces: MapSet.new()}, @look)}
    end
  end

  # Others wait for this one, so it doesn't wait for what is missing.
  def handle_info({:agentboard, {:question, id}}, state) do
    Task.Supervisor.start_child(@answers, fn -> Meaning.answer(id) end)
    {:noreply, state}
  end

  def handle_info({:agentboard, _}, state), do: {:noreply, plan(state, @soon)}

  defp plan(state, wait) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :look, wait)}
  end

  @doc """
  Makes a few that are missing. Says whether there are `:more` or it's `:done`, and in which
  spaces something was made.
  """
  def work do
    module = Meaning.module()
    ready? = module.ready?()
    if ready?, do: Meaning.only(module.name())
    missing = if ready?, do: missing(), else: []

    if missing == [] do
      Meaning.tidy()
      {:done, []}
    else
      spaces = for {_, space_id, _} = one <- missing, save(module, one), do: space_id
      {if(spaces == [], do: :done, else: :more), Enum.uniq(spaces)}
    end
  rescue
    # The database can be away for a moment.
    error ->
      Logger.warning("Looking for what is missing failed: #{Exception.message(error)}")
      {:done, []}
  end

  defp save(module, {id, space_id, sections}) do
    with {:ok, vectors} <- module.vectors(sections) do
      # Its words, or the name of its folder, may have changed in the meantime. Then this is
      # made again. Nobody changes them while the log is held.
      Log.write(space_id, fn ->
        {:unchanged, if(sections == now(id), do: Meaning.save(id, module.name(), vectors))}
      end) == {:ok, :ok}
    else
      :error -> false
    end
  end

  defp missing do
    Enum.reduce(@kinds, [], fn schema, found ->
      case @at_once - length(found) do
        0 ->
          found

        most ->
          found ++
            read(
              from r in wanted(schema),
                where: r.id not in subquery(Meaning.known()),
                order_by: r.inserted_at,
                limit: ^most
            )
      end
    end)
  end

  defp now(id) do
    Enum.find_value(@kinds, fn schema ->
      case read(from r in wanted(schema), where: r.id == ^id) do
        [{_, _, sections}] -> sections
        [] -> nil
      end
    end)
  end

  defp read(query), do: for(r <- Repo.all(query), do: {r.id, r.space_id, sections(r)})

  # What is over is never looked for.
  defp wanted(Entry),
    do: from(e in Entry, where: e.state in ^Entry.shown(), preload: :folder)

  defp wanted(Issue), do: from(i in Issue, where: is_nil(i.finished_at))
  defp wanted(kind) when kind in [Gap, Note], do: kind

  defp sections(%Entry{} = e) do
    head =
      if e.folder, do: "#{e.title}\n#{String.replace(e.folder.path, "/", ", ")}", else: e.title

    Meaning.sections(head, e.text)
  end

  defp sections(%Gap{} = g), do: [g.question]
  defp sections(%Note{} = n), do: Meaning.sections("", n.text)

  defp sections(%Issue{} = i) do
    list = Enum.map_join(i.checklist, "\n", & &1["text"])
    Meaning.sections(i.title, i.text <> "\n\n" <> list)
  end
end
