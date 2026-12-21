defmodule Agentboard.Issues.Plan do
  @moduledoc """
  Issues that an agent proposes. Nothing is on the board until a person approves it.

  It's about an issue, and then they are its parts. Or it's about a chat, where someone
  talked about what to do. It is:

    * `:asked` - a person asked the agent for it, also when `reason` says what to change
    * `:open` - a person has to look at it
    * `:approved` - the issues were made
    * `:declined` - nobody wants it, maybe with a `reason`
    * `:withdrawn` - the issue moved, or the agent proposed another one

  Each of `parts` is a map with `"title"`, `"text"`, `"kind"`, `"priority"`, `"checklist"`, a
  list of texts, `"after"`, the numbers of earlier parts that come first, and `"member"`,
  who should do it as `Agentboard.Members.AgentRole.key/1` says it: the id of a person or an agent,
  `"role:Engineer"` for any agent with that role, or `nil`.
  """
  use Agentboard.Schema
  import Ecto.Query
  alias Agentboard.Issues.{Issue, Words}
  alias Agentboard.Members.{AgentRole, Member}
  alias Agentboard.Workflow

  @type t :: %__MODULE__{}

  # While it's one of these, nobody has decided.
  @pending [:asked, :open]
  @most_parts 20
  @most_items 20
  @item_length 300

  schema "plans" do
    field :state, Ecto.Enum, values: [:asked, :open, :approved, :declined, :withdrawn]
    field :version, :integer, default: 1
    field :why, :string, default: ""
    field :parts, {:array, :map}, default: []
    field :reason, :string
    # The message in the chat that it belongs to. Filled by `Agentboard.Plans`.
    field :message_number, :integer, virtual: true
    belongs_to :space, Agentboard.Spaces.Space
    belongs_to :issue, Issue
    belongs_to :chat, Agentboard.Chats.Chat
    belongs_to :run, Agentboard.Runs.Run
    belongs_to :claim, Agentboard.Issues.Claim
    belongs_to :member, Member
    belongs_to :to, Member
    belongs_to :answered_by, Member
    timestamps()
  end

  @doc "Those that aren't over yet."
  def pending, do: from(p in __MODULE__, where: p.state in @pending)

  @doc "The ids of the issues that they're about, as a query."
  def pending_issues,
    do: from(p in pending(), where: not is_nil(p.issue_id), select: p.issue_id)

  @doc "Whether there is a plan and it isn't over yet."
  def pending?(plan), do: plan != nil and plan.state in @pending

  @doc """
  Reads the parts that an agent wrote, with the names of `workers` who could do them, members
  and agent roles.
  Returns `{:ok, parts}`, or `{:error, text}` that says what's wrong, for the agent.
  """
  def read(parts, workers) when is_list(parts) and parts != [] do
    if length(parts) > @most_parts do
      {:error, "That's more than #{@most_parts} issues. Make fewer, larger ones."}
    else
      parts
      |> Enum.with_index(1)
      |> Enum.reduce_while({:ok, []}, fn {part, n}, {:ok, done} ->
        case read_one(part, n, workers) do
          {:ok, part} -> {:cont, {:ok, done ++ [part]}}
          {:error, text} -> {:halt, {:error, "Issue #{n}: #{text}"}}
        end
      end)
    end
  end

  def read(_, _), do: {:error, "There are no issues in it."}

  defp read_one(%{} = part, n, workers) do
    with {:ok, title} <- text(part, "title", Issue.title_length()),
         {:ok, text} <- text(part, "text", Issue.text_length()),
         {:ok, kind} <- one_of(part, "kind", Workflow.kinds(), "feature"),
         {:ok, priority} <- one_of(part, "priority", priorities(), "normal"),
         {:ok, items} <- checklist(part["checklist"] || []),
         {:ok, earlier} <- earlier(part["after"] || [], n),
         {:ok, member} <- member(part["member"], workers) do
      {:ok,
       %{
         "title" => title,
         "text" => text,
         "kind" => kind,
         "priority" => priority,
         "checklist" => items,
         "after" => earlier,
         "member" => member
       }}
    end
  end

  defp read_one(_, _, _), do: {:error, "it isn't an object"}

  defp priorities, do: Enum.map(Issue.priorities(), &to_string/1)

  defp text(part, "text", longest) do
    if part["text"] in [nil, ""], do: {:ok, ""}, else: tidy(part, "text", longest)
  end

  defp text(part, key, longest), do: tidy(part, key, longest)

  defp tidy(part, key, longest) do
    with {:error, _} <- Words.tidy(part[key], longest),
         do: {:error, "the #{key} is missing, or longer than #{longest} letters"}
  end

  defp one_of(part, key, values, default) do
    case part[key] do
      none when none in [nil, ""] ->
        {:ok, default}

      value ->
        if value in values,
          do: {:ok, value},
          else: {:error, "#{key} has to be one of #{Enum.join(values, ", ")}"}
    end
  end

  @doc "Reads the texts of a checklist. Returns `{:ok, texts}`, or `{:error, text}`."
  def checklist(items) when is_list(items) do
    tidy = for i <- items, {:ok, text} <- [Words.tidy(i, @item_length)], do: text

    if length(tidy) == length(items) and length(items) <= @most_items,
      do: {:ok, Enum.uniq(tidy)},
      else:
        {:error,
         "a checklist has at most #{@most_items} lines, each with 1 to #{@item_length} letters"}
  end

  def checklist(_), do: {:error, "checklist has to be a list"}

  # Only earlier ones, so they can't wait for each other.
  defp earlier(numbers, n) when is_list(numbers) do
    if Enum.all?(numbers, &(is_integer(&1) and &1 in 1..(n - 1)//1)),
      do: {:ok, numbers |> Enum.uniq() |> Enum.sort()},
      else: {:error, "after can only have the numbers of earlier issues in this list"}
  end

  defp earlier(_, _), do: {:error, "after has to be a list of numbers"}

  defp member(none, _) when none in [nil, ""], do: {:ok, nil}

  defp member(name, workers) do
    case Enum.find(workers, &called?(&1, name)) do
      nil -> {:error, "nobody who works here is called #{inspect(name)}"}
      worker -> {:ok, AgentRole.key(worker)}
    end
  end

  defp called?(%AgentRole{} = role, name) when is_binary(name), do: AgentRole.called?(role, name)

  defp called?(worker, name), do: worker.name == name

  @doc "Takes out a part. What came after it now comes after what it waited for."
  def without(parts, n) when n in 1..length(parts)//1 do
    gone = Enum.at(parts, n - 1)

    parts
    |> List.delete_at(n - 1)
    |> Enum.map(fn part ->
      numbers =
        Enum.flat_map(part["after"], fn
          ^n -> gone["after"]
          m when m > n -> [m - 1]
          m -> [m]
        end)

      %{part | "after" => numbers |> Enum.uniq() |> Enum.sort()}
    end)
  end
end
