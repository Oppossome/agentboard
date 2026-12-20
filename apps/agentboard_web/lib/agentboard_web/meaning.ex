defmodule AgentboardWeb.Meaning do
  @moduledoc """
  The model for searching by meaning, see `Agentboard.Meaning`. It runs in this program, so
  nothing that someone looks for is sent anywhere. It's small, and knows about 50 languages.

  The first start downloads it, about 470 MB, and then it's read from the disk. It needs about
  1 GB of memory. AGENTBOARD_MEANING=off turns it off, and then only words are compared.
  """
  use GenServer
  @behaviour Agentboard.Meaning.Model
  require Logger

  @repository "sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2"
  # Always the same files, whatever its makers change.
  @revision "e8f8c211226b894fcb81acc59f3b34ba3efd5f42"
  @serving __MODULE__.Serving
  @again 60_000

  @doc """
  What to start with the server: this and what keeps the vectors, if it answers requests and
  the model isn't off.
  """
  def children do
    if Application.get_env(:agentboard, :meaning) == __MODULE__ and
         Phoenix.Endpoint.server?(:agentboard_web, AgentboardWeb.Endpoint),
       do: Agentboard.Meaning.Keeper.children() ++ [__MODULE__],
       else: []
  end

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl Agentboard.Meaning.Model
  # Its process has a name before it can answer, so that says nothing.
  def ready?, do: :persistent_term.get(__MODULE__, false)

  @impl Agentboard.Meaning.Model
  def name, do: "#{@repository}@#{@revision}"

  @impl Agentboard.Meaning.Model
  def vectors(texts) do
    {:ok, for(t <- texts, do: Nx.to_flat_list(Nx.Serving.batched_run(@serving, t).embedding))}
    # It stopped in the meantime.
  rescue
    ArgumentError -> :error
  catch
    :exit, _ -> :error
  end

  # Pages don't wait for it. Until it's there, a search finds words.
  @impl GenServer
  def init(nil) do
    :persistent_term.put(__MODULE__, false)
    {:ok, load(%{task: nil})}
  end

  defp load(state) do
    task =
      Task.async(fn ->
        try do
          {:ok, serving()}
        rescue
          error -> {:error, Exception.message(error)}
        catch
          kind, reason -> {:error, Exception.format_banner(kind, reason)}
        end
      end)

    %{state | task: task.ref}
  end

  @impl GenServer
  def handle_info(:again, state), do: {:noreply, load(state)}

  def handle_info({ref, result}, %{task: ref} = state) do
    Process.demonitor(ref, [:flush])

    with {:ok, serving} <- result,
         {:ok, _} <- Nx.Serving.start_link(serving: serving, name: @serving, batch_timeout: 5) do
      :persistent_term.put(__MODULE__, true)
      Logger.info("Knowledge can be searched by meaning now.")
    else
      {:error, why} ->
        Logger.warning("The model for searching by meaning didn't load: #{inspect(why)}")
        Process.send_after(self(), :again, @again)
    end

    {:noreply, %{state | task: nil}}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp serving do
    folder = Application.fetch_env!(:agentboard_web, :model_folder)
    there = {:hf, @repository, revision: @revision, cache_dir: folder}

    if not File.dir?(folder),
      do: Logger.info("Downloading the model for searching by meaning, about 470 MB.")

    {:ok, model} =
      Bumblebee.load_model(there,
        architecture: :base,
        params_filename: "model.safetensors",
        # Otherwise its numbers are copied for each request.
        backend: EXLA.Backend
      )

    {:ok, tokenizer} = Bumblebee.load_tokenizer(there, type: :xlm_roberta)

    Bumblebee.Text.text_embedding(model, tokenizer,
      output_attribute: :hidden_state,
      output_pool: :mean_pooling,
      embedding_processor: :l2_norm,
      # Short texts don't have to wait as long as a long one.
      compile: [batch_size: 1, sequence_length: [32, 128, 512]],
      defn_options: [compiler: EXLA]
    )
  end
end
