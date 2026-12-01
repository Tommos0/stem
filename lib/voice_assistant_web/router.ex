defmodule VoiceAssistantWeb.Router do
  use VoiceAssistantWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {VoiceAssistantWeb.Layouts, :root}
    plug :protect_from_forgery
    # The framing policy before Phoenix' own (EMBED-1): Elia's page may frame
    # a call panel, and `:put_secure_browser_headers` leaves a policy that is
    # already there alone, so only `frame-ancestors` is widened (EMBED-3).
    plug VoiceAssistantWeb.SecureHeaders
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", VoiceAssistantWeb do
    pipe_through :browser

    get "/", PageController, :home

    # A session's own page, named by its id (SESS-16), and the main page's own
    # new session (SESS-15): a write, so a POST.
    get "/sessions/:id", PageController, :session
    post "/sessions", PageController, :new

    # The stage lab's six pages (LAB-2, LAB-10): one route each, and the socket
    # each page dials is under it (LAB-1).
    get "/lab/:page", LabController, :show
  end

  # Other scopes may use custom stacks.
  # scope "/api", VoiceAssistantWeb do
  #   pipe_through :api
  # end
end
