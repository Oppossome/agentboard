defmodule AgentboardWeb.Router do
  use AgentboardWeb, :router
  import AgentboardWeb.Auth
  import AgentboardWeb.ArtifactController, only: [frames: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {AgentboardWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :frames, []
    plug :fetch_scope
  end

  # Outside of `:browser`, because these pages may not know who opens them.
  get "/artifacts/:code/*path", AgentboardWeb.ArtifactController, :show, log: false

  scope "/", AgentboardWeb do
    pipe_through [:browser, :require_nobody]

    get "/login", SessionController, :new
    post "/login", SessionController, :create
  end

  scope "/", AgentboardWeb do
    pipe_through :browser

    delete "/login", SessionController, :delete
    get "/setup/:token", SetupController, :show, log: false
    post "/setup/:token", SetupController, :create, log: false
    get "/link/:token", LinkController, :show, log: false
    post "/link/:token", LinkController, :use, log: false
  end

  scope "/", AgentboardWeb do
    pipe_through [:browser, :require_member]

    live_session :member, on_mount: {AgentboardWeb.Auth, :member} do
      live "/", InboxLive
      live "/notifications", NotificationsLive
      live "/people", PeopleLive, :list
      live "/people/new", PeopleLive, :new
      live "/people/jobs", JobsLive
      live "/people/work", HandoversLive
      live "/people/:member/change", PeopleLive, :change
      live "/running", RunningLive
      live "/running/:agent", RunningLive
      live "/spaces", SpacesLive, :list
      live "/spaces/new", SpacesLive, :new
      live "/spaces/:id", ChatLive
      live "/spaces/:id/chats/new", ChatFormLive, :new
      live "/spaces/:id/chats/:chat", ChatLive
      live "/spaces/:id/chats/:chat/threads/:number", ChatLive, :thread
      live "/spaces/:id/chats/:chat/change", ChatFormLive, :change
      live "/spaces/:id/board", BoardLive, :board
      live "/spaces/:id/board/new", BoardLive, :new
      live "/spaces/:id/board/:number", BoardLive, :board
      live "/spaces/:id/issues/:number", BoardLive, :page
      live "/spaces/:id/epics/new", EpicLive, :new
      live "/spaces/:id/epics/:epic", EpicLive, :change
      live "/spaces/:id/meetings", MeetingsLive, :meetings
      live "/spaces/:id/meetings/new", MeetingsLive, :new
      live "/spaces/:id/meetings/:meeting", MeetingsLive, :meeting
      live "/spaces/:id/knowledge", KnowledgeLive, :list
      live "/spaces/:id/knowledge/new", KnowledgeLive, :new
      live "/spaces/:id/knowledge/:entry", KnowledgeLive, :entry
      live "/spaces/:id/artifacts", ArtifactsLive, :list
      live "/spaces/:id/artifacts/:artifact", ArtifactsLive, :artifact
      live "/spaces/:id/between", MeetingsLive, :between
      live "/spaces/:id/workflow", WorkflowLive, :workflow
      live "/spaces/:id/workflow/stage", WorkflowLive, :stage
      live "/spaces/:id/workflow/automation", WorkflowLive, :automation
      live "/spaces/:id/activity", SpaceLive, :activity
      live "/spaces/:id/members", SpaceLive, :members
      live "/spaces/:id/roles", SpaceLive, :roles
      live "/spaces/:id/rules", SpaceLive, :rules
      live "/account", AccountLive
    end
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:agentboard_web, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only the owner to access it.
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: AgentboardWeb.Telemetry
    end
  end
end
