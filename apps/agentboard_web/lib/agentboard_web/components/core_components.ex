defmodule AgentboardWeb.CoreComponents do
  @moduledoc """
  The small parts that every screen uses: buttons, form fields, icons and
  messages. Their look is in `assets/css/app.css` and comes from the mock-up.
  """
  use Phoenix.Component
  use Gettext, backend: AgentboardWeb.Gettext

  alias Phoenix.LiveView.JS

  @doc """
  Renders a message about what just happened.

  ## Examples

      <.flash kind={:info} flash={@flash} />
      <.flash id="saved" kind={:info} title="Saved">Everyone can see it now.</.flash>
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      role="alert"
      class={["flash", @kind == :error && "error"]}
      {@rest}
    >
      <div>
        <b :if={@title}>{@title}</b>
        <p>{msg}</p>
      </div>
      <button
        type="button"
        class="btn small"
        phx-click={
          JS.push("lv:clear-flash", value: %{key: @kind})
          |> JS.set_attribute({"hidden", ""}, to: "##{@id}")
        }
      >
        {gettext("Close")}
      </button>
    </div>
    """
  end

  @doc """
  Renders a button, or a link that looks like one.

  ## Examples

      <.button>Send</.button>
      <.button phx-click="go" variant="primary">Send</.button>
      <.button navigate={~p"/"}>Inbox</.button>
  """
  attr :rest, :global, include: ~w(href navigate patch method download name value disabled type)
  attr :class, :any
  attr :variant, :string, default: nil, values: [nil, "primary"]
  slot :inner_block, required: true

  def button(%{rest: rest} = assigns) do
    assigns = assign_new(assigns, :class, fn -> ["btn", assigns.variant] end)

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  @doc """
  Renders an input with label and error messages.

  A `Phoenix.HTML.FormField` may be passed as argument, which is used to
  retrieve the input name, id, and values. Otherwise all attributes may be
  passed explicitly.

  `type="select"` renders a `<select>` and needs `options`. `type="checkbox"` is
  only for yes or no. Write radio buttons directly in the template.

  ## Examples

      <.input field={@form[:name]} label="Name" />
      <.input field={@form[:kind]} type="select" options={[Person: "person", Agent: "agent"]} />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox color date datetime-local email file month number password
               search select tel text textarea time url week hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:name]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: "entry", doc: "the input class to use over the default"

  attr :rest, :global,
    include:
      ~w(accept autocapitalize autocomplete autofocus capture cols disabled form list max maxlength min minlength
                pattern placeholder readonly required rows size step)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class="field">
      <label for={@id}>
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input type="checkbox" id={@id} name={@name} value="true" checked={@checked} {@rest} />{@label}
      </label>
      <p :for={msg <- @errors} class="error">{msg}</p>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class="field">
      <label for={@id}>
        <b :if={@label}>{@label}</b>
        <select
          id={@id}
          name={@name}
          class={[@class, @errors != [] && "wrong"]}
          multiple={@multiple}
          {@rest}
        >
          <option :if={@prompt} value="">{@prompt}</option>
          {Phoenix.HTML.Form.options_for_select(@options, @value)}
        </select>
      </label>
      <p :for={msg <- @errors} class="error">{msg}</p>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class="field">
      <label for={@id}>
        <b :if={@label}>{@label}</b>
        <textarea id={@id} name={@name} class={[@class, @errors != [] && "wrong"]} {@rest}>{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      </label>
      <p :for={msg <- @errors} class="error">{msg}</p>
    </div>
    """
  end

  # All other inputs text, datetime-local, url, password, etc. are handled here...
  def input(assigns) do
    ~H"""
    <div class="field">
      <label for={@id}>
        <b :if={@label}>{@label}</b>
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={[@class, @errors != [] && "wrong"]}
          multiple={@multiple}
          {@rest}
        />
      </label>
      <p :for={msg <- @errors} class="error">{msg}</p>
    </div>
    """
  end

  @doc """
  Renders one of the mock-up's icons. Give the control around it a label.

  ## Examples

      <.icon name="inbox" />
  """
  attr :name, :string, required: true, values: ~w(inbox people plus)

  def icon(%{name: "inbox"} = assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d="M3 12h5l1.5 3h5L16 12h5M5 5h14l2 7v7H3v-7z" />
    </svg>
    """
  end

  def icon(%{name: "people"} = assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <circle cx="9" cy="8" r="3.5" /><path d="M3 20c0-4 2.5-6 6-6s6 2 6 6" />
      <rect x="16" y="6" width="5" height="5" rx="1" /><path d="M17.5 14c2.5 0 4 2 4 5" />
    </svg>
    """
  end

  def icon(%{name: "plus"} = assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5v14M5 12h14" /></svg>
    """
  end

  @doc """
  Translates an error message using gettext.
  """
  def translate_error({msg, opts}) do
    # The messages come from Ecto while the app runs, so they can't be collected
    # from the code. They are in errors.po.
    if count = opts[:count] do
      Gettext.dngettext(AgentboardWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(AgentboardWeb.Gettext, "errors", msg, opts)
    end
  end

  @doc "What is wrong with one field, in words."
  def errors_on(errors, field), do: for({^field, error} <- errors, do: translate_error(error))
end
