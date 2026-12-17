defmodule AgentboardWeb.QuestionParts do
  @moduledoc "What an agent asks, and the answers to pick from."
  use AgentboardWeb, :html
  alias Agentboard.Issues.Question

  @doc "The question in words. Those that agentboard asks for an agent are the same each time."
  def asks(%{kind: :command}), do: gettext("May I run a command that isn't on the list?")
  def asks(%{kind: :files}), do: gettext("May I change files for this issue?")
  def asks(%{kind: :work}), do: gettext("May I take this issue?")
  def asks(%{text: text}), do: text

  attr :question, :map, required: true
  attr :me, :string, required: true
  attr :people, :list, required: true, doc: "who may answer it"
  attr :form, :map, required: true

  @doc "A question that waits for an answer."
  def question(assigns) do
    %{question: question, people: people, me: me} = assigns

    assigns =
      assign(assigns,
        mine?: question.to_id == me,
        could?: Enum.any?(people, &(&1.id == me)),
        others: for(p <- people, p.id not in [me, question.to_id], do: {p.name, p.id})
      )

    ~H"""
    <section id={"question-#{@question.id}"} class="box">
      <p class="m">
        {gettext("%{name} asks, and waits for the answer", name: @question.member.name)}
      </p>
      <b class="said">{asks(@question)}</b>
      <pre :if={@question.words != []} class="cmdbox" phx-no-format>{Enum.join(@question.words, " ")}</pre>
      <p :if={@question.why != ""} class="said">{@question.why}</p>

      <div :if={@mine?} id="answers">
        <button
          :for={{value, title, text, first?} <- options(@question)}
          id={"answer-#{value}"}
          type="button"
          class="opt"
          phx-click="answer"
          phx-value-question={@question.id}
          phx-value-answer={value}
        >
          <b>{title}</b>
          <span :if={first?} class="chip ok">{gettext("Recommended")}</span>
          <span :if={text} class="d">{text}</span>
        </button>
        <.form
          :if={@question.kind == :question}
          for={@form}
          id="own-answer"
          class="stack"
          phx-change="typing"
          phx-submit="answer"
        >
          <input type="hidden" name="answer[question]" value={@question.id} />
          <.input
            field={@form[:text]}
            label={
              if @question.options == [],
                do: gettext("Your answer"),
                else: gettext("Or in your words")
            }
            autocomplete="off"
            maxlength="2000"
            required
          />
          <div class="acts">
            <.button id="send-answer" class="btn small">{gettext("Answer")}</.button>
          </div>
        </.form>
        <p class="m"><.due question={@question} /></p>
        <.pick
          :if={@others != []}
          id="pass-question"
          event="pass-question"
          name={"to[#{@question.id}]"}
          saved=""
          options={[{gettext("Someone else knows better…"), ""} | @others]}
          label={gettext("Pass it on")}
        />
      </div>

      <div :if={!@mine?}>
        {gettext("Waiting for %{name}.", name: @question.to.name)}
        <.button
          :if={@could?}
          id="answer-myself"
          class="btn small"
          phx-click="pass-question"
          phx-value-question={@question.id}
          phx-value-to={@me}
        >{gettext("Answer it myself")}</.button>
        <p class="m"><.due question={@question} /></p>
      </div>
    </section>
    """
  end

  attr :question, :map, required: true

  defp due(assigns) do
    ~H"""
    <%= if @question.due do %>
      {gettext("Without an answer, what the agent recommends counts from")}
      <.time id={"due-#{@question.id}"} at={@question.due} />
    <% else %>
      {gettext("It waits for an answer. Silence never allows anything.")}
    <% end %>
    """
  end

  defp options(%{kind: :question, options: options}) do
    for {text, i} <- Enum.with_index(options, 1), do: {to_string(i), text, nil, i == 1}
  end

  defp options(%{kind: :command} = question) do
    always =
      {"always", gettext("Always allow it here"), gettext("It goes on the list of this space"),
       false}

    [{"once", gettext("Allow it once"), gettext("Only this command, one time"), false}] ++
      if(Question.listable?(question), do: [always], else: []) ++
      [{"no", gettext("No"), gettext("The agent has to find another way"), false}]
  end

  defp options(%{kind: :files}) do
    [
      {"yes", gettext("Yes"), gettext("For this issue, for as long as the agent has it"), false},
      {"no", gettext("No"), gettext("It can only read"), false}
    ]
  end

  defp options(%{kind: :work}) do
    [
      {"yes", gettext("Yes"), gettext("It starts when it's free"), false},
      {"no", gettext("No"), gettext("It's for someone else"), false}
    ]
  end

  @doc "What was answered, in words."
  def answer(%{kind: :question, answer: text}), do: text

  def answer(question),
    do: question |> options() |> Enum.find_value(&(elem(&1, 0) == question.answer && elem(&1, 1)))

  attr :questions, :list, required: true

  @doc "The questions that were answered already."
  def answered(assigns) do
    assigns =
      assign(assigns, :done, for(%{state: :answered} = q <- assigns.questions, do: q))

    ~H"""
    <section :if={@done != []} id="answered">
      <h4>{gettext("Questions")}</h4>
      <div :for={q <- Enum.reverse(@done)} id={"answered-#{q.id}"} class="round">
        <div>
          <.who member={q.member} />
          <span class="said">{asks(q)}</span>
          <code :if={q.words != []}>{Enum.join(q.words, " ")}</code>
        </div>
        <div>
          <b class="said">{answer(q)}</b>
          <span class="d">
            {if q.answered_by,
              do: q.answered_by.name,
              else: gettext("Nobody answered in time, so this counted")},
            <.time id={"answered-#{q.id}-at"} at={q.answered_at} />
          </span>
        </div>
      </div>
    </section>
    """
  end

  @doc "Reads what a button sent, for `Agentboard.Questions.answer/3`."
  def read(value) when value in ~w(once always no yes), do: String.to_existing_atom(value)
  def read(value), do: {:option, String.to_integer(value)}
end
