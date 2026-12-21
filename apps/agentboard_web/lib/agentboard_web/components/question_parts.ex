defmodule AgentboardWeb.QuestionParts do
  @moduledoc """
  What members ask each other, and the answers to pick from. Every page that shows a
  question sends `answer`, `pass-question` and `typing`, and gives the first two to `act/3` or `answered/4`.
  """
  use AgentboardWeb, :html
  alias Agentboard.Issues.Question
  alias Agentboard.Members.AgentRole
  alias Agentboard.Questions

  @doc "The question in words. Those that agentboard asks for an agent are the same each time."
  def asks(%{kind: :command}), do: gettext("May I run a command that isn't on the list?")
  def asks(%{kind: :files}), do: gettext("May I change files for this issue?")
  def asks(%{kind: :work}), do: gettext("May I take this issue?")
  def asks(%{text: text}), do: text

  @doc "Where a question is shown."
  def question_path(%{issue: %{number: number}} = q),
    do: ~p"/spaces/#{q.space_id}/board/#{number}"

  def question_path(%{meeting: %{id: _} = meeting}),
    do: AgentboardWeb.MeetingParts.meeting_path(meeting)

  def question_path(q),
    do: ~p"/spaces/#{q.space_id}/chats/#{q.chat_id}?at=#{q.message_number}"

  @doc "Who asks about what, in words. Needs the space as well."
  def asked_about(%{issue: %{} = issue} = q) do
    gettext("%{name} asks about %{ref} %{title} in %{space}",
      name: q.member.name,
      ref: issue.ref,
      title: issue.title,
      space: q.space.name
    )
  end

  def asked_about(%{meeting: %{title: title}} = q) do
    gettext("The meeting “%{title}” in %{space} couldn't agree",
      title: title,
      space: q.space.name
    )
  end

  def asked_about(q) do
    gettext("%{name} asks in %{space}, %{chat}",
      name: q.member.name,
      space: q.space.name,
      chat: q.chat.name
    )
  end

  @doc "The questions that are open, each with everyone who could answer it, people first."
  def with_able(scope, questions) do
    for %{state: :open} = q <- questions,
        {:ok, people} <- [Questions.people(scope, q.id)],
        {:ok, agents} <- [Questions.agents(scope, q.id)],
        do: {q, people ++ agents}
  end

  @doc """
  Does what someone chose. Returns `{:ok, done}` for `done/3`, `{:error, reason}`, or
  `:nothing` if they chose nothing.
  """
  def act(scope, "answer", %{"answer" => %{"question" => id, "text" => text}}),
    do: saved(Questions.answer(scope, id, text))

  def act(scope, "answer", %{"question" => id, "answer" => value}),
    do: saved(Questions.answer(scope, id, read(value)))

  def act(scope, "pass-question", %{"question" => id, "to" => to}), do: pass(scope, id, to)

  def act(scope, "pass-question", %{"to" => to}) do
    case Map.to_list(to) do
      [{_, ""}] -> :nothing
      [{id, to}] -> pass(scope, id, to)
    end
  end

  defp saved({:ok, question}), do: {:ok, {:answered, question}}
  defp saved(error), do: error

  defp pass(scope, id, to) do
    with {:ok, _} <- Questions.give(scope, id, to), do: {:ok, {:passed, to}}
  end

  defp read(value) when value in ~w(once always no yes), do: String.to_existing_atom(value)
  defp read(value), do: {:option, String.to_integer(value)}

  @doc "What was done, in words. `names` has the name of each member by its id."
  def done({:answered, %{meeting_id: id}}, _, _) when id != nil,
    do: gettext("It's settled, and the meeting goes on")

  def done({:answered, %{automation: nil, member_id: id}}, names, _),
    do: gettext("%{name} has your answer", name: names[id])

  def done({:answered, _}, _, _), do: gettext("The work goes on with your answer")
  def done({:passed, me}, _, me), do: gettext("It's for you now")
  def done({:passed, id}, names, _), do: gettext("%{name} was asked", name: names[id])

  @doc """
  `act/3` for a page with the form `:answer` and the `:names` of members, which says how it
  went. `problem` puts a reason in words. The page reads again what it shows.
  """
  def answered(%{assigns: assigns} = socket, event, params, problem) do
    case act(assigns.current_scope, event, params) do
      :nothing ->
        socket

      {:ok, done} ->
        socket
        |> Phoenix.Component.assign(:answer, to_form(%{}, as: :answer))
        |> Phoenix.LiveView.put_flash(
          :info,
          done(done, assigns.names, assigns.current_scope.member.id)
        )

      {:error, reason} ->
        refused(socket, problem.(reason))
    end
  end

  attr :question, :map, required: true
  attr :me, :string, required: true
  attr :able, :list, required: true, doc: "who could answer it, see `with_able/2`"
  attr :form, :map, required: true

  @doc "A question that waits for an answer."
  def question(assigns) do
    %{question: question, able: able, me: me, form: form} = assigns

    assigns =
      assign(assigns,
        mine?: question.to_id == me,
        could?: question.member_id != me and Enum.any?(able, &(&1.id == me)),
        pass?: me in [question.to_id, question.member_id],
        others:
          for(
            m <- able,
            m.id not in [me, question.to_id, question.member_id],
            do: {name(m), m.id}
          ),
        # There can be several questions. What someone types is for one of them.
        form:
          if(form.params["question"] == question.id, do: form, else: to_form(%{}, as: :answer))
      )

    ~H"""
    <section id={"question-#{@question.id}"} class="box">
      <p class="m">{who_asks(@question)}</p>
      <b class="said">{asks(@question)}</b>
      <pre :if={@question.words != []} class="cmdbox" phx-no-format>{Enum.join(@question.words, " ")}</pre>
      <p :if={@question.why != ""} class="said">{@question.why}</p>

      <div :if={@mine?} class="answers">
        <button
          :for={{value, title, text, first?} <- options(@question)}
          id={"answer-#{value}-#{@question.id}"}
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
          id={"own-answer-#{@question.id}"}
          class="own-answer stack"
          phx-change="typing"
          phx-submit="answer"
        >
          <input type="hidden" name="answer[question]" value={@question.id} />
          <.input
            field={@form[:text]}
            id={"own-answer-text-#{@question.id}"}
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
            <.button class="btn small">{gettext("Answer")}</.button>
          </div>
        </.form>
      </div>

      <div :if={!@mine?}>
        {gettext("Waiting for %{name}.", name: @question.to.name)}
        <.button
          :if={@could?}
          class="btn small myself"
          phx-click="pass-question"
          phx-value-question={@question.id}
          phx-value-to={@me}
        >{gettext("Answer it myself")}</.button>
      </div>
      <p :if={@question.due || @question.holds} class="m"><.due question={@question} /></p>
      <.pick
        :if={@pass? && @others != []}
        id={"pass-question-#{@question.id}"}
        event="pass-question"
        name={"to[#{@question.id}]"}
        saved=""
        options={[{gettext("Someone else knows better…"), ""} | @others]}
        label={gettext("Pass it on")}
      />
    </section>
    """
  end

  @doc "Members and agent roles to choose from, as options."
  def choices(able), do: for(m <- able, do: {name(m), AgentRole.key(m)})

  @doc """
  The name of a member to choose. It says which ones are agents. With a role it's whichever
  of its agents has time.
  """
  def name(%AgentRole{name: name}), do: gettext("%{role}, any agent", role: name)
  def name(%{kind: :agent, name: name}), do: gettext("%{name}, an agent", name: name)
  def name(%{name: name}), do: name

  defp who_asks(%{meeting_id: id}) when id != nil,
    do: gettext("The meeting couldn't agree on this, and waits for the answer")

  defp who_asks(%{automation: automation}) when automation != nil,
    do: gettext("An automation asks, and the work waits for the answer")

  defp who_asks(%{holds: true} = q),
    do: gettext("%{name} asks, and waits for the answer", name: q.member.name)

  defp who_asks(q),
    do: gettext("%{name} asks. No work waits for the answer.", name: q.member.name)

  attr :question, :map, required: true

  defp due(assigns) do
    ~H"""
    <%= cond do %>
      <% @question.due && @question.to.kind == :agent -> %>
        {gettext("Without an answer, a person is asked at")}
        <.time id={"due-#{@question.id}"} at={@question.due} />
      <% @question.due -> %>
        {gettext("Without an answer, what the agent recommends counts from")}
        <.time id={"due-#{@question.id}"} at={@question.due} />
      <% true -> %>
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
  attr :id, :string, default: "answered"

  @doc "The questions that were answered already."
  def answered_questions(assigns) do
    assigns =
      assign(assigns, :done, for(%{state: :answered} = q <- assigns.questions, do: q))

    ~H"""
    <section :if={@done != []} id={@id}>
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

  attr :form, :map, required: true
  attr :able, :list, required: true, doc: "who can be asked"

  @doc "Asks someone. The page gets `typing`, `ask-someone` and `asking-someone`."
  def ask_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="ask-form"
      class="box stack"
      phx-change="typing"
      phx-submit="ask-someone"
    >
      <.input
        field={@form[:text]}
        type="textarea"
        rows="3"
        label={gettext("What do you want to know?")}
        maxlength="2000"
        required
        phx-mounted={JS.focus()}
      />
      <.input
        field={@form[:member]}
        type="select"
        label={gettext("Who knows it?")}
        options={choices(@able)}
      />
      <span class="d">
        {gettext(
          "The answer comes to your inbox, and nothing waits for it. An agent only gives advice. If it can't answer, a person is asked."
        )}
      </span>
      <div class="acts">
        <.button id="send-question" class="btn small primary">{gettext("Ask")}</.button>
        <.button type="button" class="btn small" phx-click="asking-someone">{gettext("Cancel")}</.button>
      </div>
    </.form>
    """
  end

  @doc "Who someone can ask in a space. Nobody if their role doesn't let them."
  def able(scope, space_id) do
    case Questions.able(scope, space_id) do
      {:ok, able} -> able
      {:error, _} -> []
    end
  end
end
