defmodule Sosh.Daylight do
  @moduledoc """
  The time of day, the same in every universe: a day and a night every 15
  minutes.

  It's only the clock read another way, so nothing runs for it, awake or
  asleep, and nothing is saved. Whoever joins is told where in the day it is
  (`now/0`, in the `actions:` join reply) and their game counts on from there
  (`client/scripts/light.lua`).
  """

  @length :timer.minutes(15)

  @doc "`at`: milliseconds since midnight, of a day `length` long."
  def now(ms \\ System.system_time(:millisecond)), do: %{at: Integer.mod(ms, @length), length: @length}
end
