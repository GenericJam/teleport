# Teleport.Settings writes through Mob.State, which the app's boot starts on a
# device; the host tests start it themselves.
if Process.whereis(Mob.State) == nil do
  {:ok, state} = Mob.State.start_link()
  Process.unlink(state)
end

ExUnit.start(capture_log: true)
