defmodule Teleport.AppTest do
  # async: false: Mob.State is one store.
  use ExUnit.Case, async: false

  alias Teleport.{App, HomeScreen, Settings}

  defmodule BackupNif do
    @moduledoc false
    def storage_exclude_from_backup(path) do
      send(self(), {:excluded, path})
      :ok
    end

    def platform, do: :ios
  end

  setup do
    Settings.put_keep_history(true)

    on_exit(fn ->
      Settings.put_keep_history(false)
      Settings.clear_recent_peers()
    end)
  end

  describe "chat history" do
    test "turning it off deletes every kept conversation, recent or not" do
      Settings.put_history("Maya", [%{text: "hi"}])
      Settings.put_history("Gone from recents", [%{text: "old"}])

      Settings.put_keep_history(false)
      Settings.put_keep_history(true)

      assert Settings.history("Maya") == []
      assert Settings.history("Gone from recents") == []
    end

    test "clearing recent peers deletes every kept conversation" do
      Settings.remember_peer("Maya")
      Settings.put_history("Maya", [%{text: "hi"}])
      Settings.put_history("Never in recents", [%{text: "x"}])
      Settings.clear_recent_peers()
      assert Settings.history("Maya") == []
      assert Settings.history("Never in recents") == []
    end

    test "a peer pushed off the recent list takes its history with it" do
      Settings.remember_peer("Oldest")
      Settings.put_history("Oldest", [%{text: "first"}])
      for n <- 1..10, do: Settings.remember_peer("Peer #{n}")

      refute Enum.any?(Settings.recent_peers(), &(&1.name == "Oldest"))
      assert Settings.history("Oldest") == []
    end
  end

  describe "backups" do
    test "the data directory is excluded from iCloud backups" do
      dir = Path.join(System.tmp_dir!(), "teleport-backup-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      assert Settings.exclude_from_backup(dir, BackupNif) == :ok
      assert_received {:excluded, ^dir}
      assert Settings.exclude_from_backup(nil, BackupNif) == :ok
    end
  end

  describe "foreground only" do
    test "the iOS app declares no background audio" do
      plist = File.read!("ios/Info.plist")
      refute plist =~ "UIBackgroundModes"
      refute plist =~ "<string>audio</string>"
    end
  end

  describe "startup" do
    test "a failing boot step is logged and then fails, not swallowed" do
      log = fn line -> send(self(), {:log, List.to_string(line)}) end

      assert :teleport.step(1, fn -> :ok end, log) == :ok
      assert_received {:log, "step 1 => ok"}

      assert_raise RuntimeError, "boom", fn -> :teleport.step(5, fn -> raise "boom" end, log) end
      assert_received {:log, "step 5 failed: error:" <> _}
    end

    test "the boot excludes the data directory from backups, then shows Home" do
      root = self()
      dir = System.tmp_dir!()
      assert {:ok, ^root} = App.show(dir, BackupNif, fn HomeScreen -> {:ok, root} end)
      assert_received {:excluded, ^dir}
    end

    test "no root screen fails the boot" do
      assert_raise MatchError, fn ->
        App.show(nil, BackupNif, fn HomeScreen -> {:error, :mount_failed} end)
      end
    end
  end

  # The video call sizes its video from the screen once, at mount
  # (Teleport.VideoScreen): no rotation or window resizing may follow.
  describe "layout" do
    test "iOS runs on iPhone only, in portrait" do
      mob_dev = Config.Reader.read!("mob.exs")[:mob_dev]
      assert mob_dev[:ios_target_devices] == [:iphone]
      assert mob_dev[:ios_orientations] == :portrait
    end

    test "Android's activity is locked to portrait" do
      manifest = File.read!("android/app/src/main/AndroidManifest.xml")
      assert manifest =~ ~s(android:screenOrientation="portrait")
    end
  end
end
