defmodule Sosh.DaylightTest do
  use ExUnit.Case, async: true

  alias Sosh.Daylight

  test "a day is 15 minutes, and begins again" do
    day = :timer.minutes(15)
    assert Daylight.now(0) == %{at: 0, length: day}
    assert Daylight.now(3 * day + div(day, 2)) == %{at: div(day, 2), length: day}
    assert Daylight.now(day - 1).at == day - 1
  end
end
