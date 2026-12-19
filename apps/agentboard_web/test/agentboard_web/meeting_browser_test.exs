defmodule AgentboardWeb.MeetingBrowserTest do
  @moduledoc "Speaking in a meeting, where the cursor and what was typed matter."
  use AgentboardWeb.BrowserCase
  alias Agentboard.Meetings
  alias AgentboardWeb.Browser

  setup %{browser: browser, server: server} do
    [sam, dana] = [person(), person()]
    space = space(sam, :private, [dana])
    attrs = %{"title" => "Colors", "items" => ["Which?"], "members" => [dana.id]}
    {:ok, meeting} = Meetings.call(scope(sam), space.id, attrs)
    page = logged_in(browser, server, sam)
    %{page: page, sam: sam, dana: dana, space: space, meeting: meeting}
  end

  @box "document.querySelector('#speak .entry')"

  test "goes on without the mouse, and news don't take away what someone types", c do
    go(c.page, c.server, "/spaces/#{c.space.id}/meetings/#{c.meeting.id}")
    Browser.eval(c.page, "#{@box}.focus()")

    for text <- ["Green", "Or blue"] do
      Browser.type(c.page, text)
      Browser.enter(c.page)
      said = "[...document.querySelectorAll('#meeting-messages .said')].at(-1)?.textContent"
      Browser.wait(c.page, "#{said} === '#{text}'")
      Browser.wait(c.page, "#{@box}.value === '' && document.activeElement === #{@box}")
    end

    Browser.type(c.page, "And r")
    {:ok, _} = Meetings.say(scope(c.dana), c.meeting.id, Ecto.UUID.generate(), "Blue")
    Browser.wait(c.page, "document.querySelectorAll('#meeting-messages .msg').length === 3")
    Browser.type(c.page, "ed")
    assert Browser.eval(c.page, "#{@box}.value") == "And red"
  end
end
