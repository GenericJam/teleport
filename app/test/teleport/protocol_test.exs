defmodule Teleport.ProtocolTest do
  use ExUnit.Case, async: true

  alias Teleport.{Code, Route, SafetyWords, Wire}
  alias Teleport.Signal.Message

  doctest Teleport.Code

  describe "Code.parse/1" do
    test "takes a bare code in any case, trimmed" do
      assert Code.parse("k7q2mx") == {:ok, "K7Q2MX"}
      assert Code.parse("  K7Q2MX\n") == {:ok, "K7Q2MX"}
    end

    test "takes a join link, a teleport:// link or a whole share message" do
      assert Code.parse("https://teleport.teleport-signal.workers.dev/j/K7Q2MX") ==
               {:ok, "K7Q2MX"}

      assert Code.parse("teleport://join/k7q2mx") == {:ok, "K7Q2MX"}

      assert Code.parse("Join me on Teleport: https://x.dev/j/K7Q2MX (code K7Q2MX)") ==
               {:ok, "K7Q2MX"}
    end

    test "refuses look-alike letters, wrong lengths and junk" do
      for bad <- [
            "K7Q2M0",
            "K7Q2MI",
            "K7Q2ML",
            "K7Q2MO",
            "K7Q2M1",
            "K7Q2M",
            "K7Q2MXX",
            "",
            "https://x.dev/j/K7Q2M"
          ],
          do: assert(Code.parse(bad) == :error, bad)
    end

    test "links only from the teleport scheme's join host" do
      assert Code.from_link("teleport://join/K7Q2MX") == {:ok, "K7Q2MX"}
      assert Code.from_link("teleport://settings/K7Q2MX") == :error
      assert Code.from_link("https://evil.example/join/K7Q2MX") == :error
      assert Code.from_link("teleport://join/K7Q2M0") == :error
    end
  end

  describe "signaling messages" do
    test "encode the client's messages" do
      assert JSON.decode!(Message.encode(:ping)) == %{"type" => "ping"}
      assert JSON.decode!(Message.encode(:bye)) == %{"type" => "bye"}

      offer = %{"type" => "offer", "sdp" => "v=0"}

      assert JSON.decode!(Message.encode({:signal, Message.offer(offer)})) ==
               %{"type" => "signal", "data" => %{"kind" => "offer", "description" => offer}}

      candidate = %{"candidate" => "candidate:1", "sdpMid" => "0", "sdpMLineIndex" => 0}

      assert Message.candidate(candidate) == %{"kind" => "candidate", "candidate" => candidate}
      assert Message.answer(%{"type" => "answer", "sdp" => "x"})["kind"] == "answer"
    end

    test "decode a welcome with TURN servers into ex_webrtc's shape" do
      text =
        JSON.encode!(%{
          type: "welcome",
          role: "guest",
          peer_present: true,
          ice_servers: [
            %{urls: ["stun:stun.cloudflare.com:3478"]},
            %{
              urls: ["turn:turn.cloudflare.com:3478?transport=udp"],
              username: "u",
              credential: "c"
            }
          ]
        })

      assert Message.decode(text) ==
               {:ok,
                {:welcome, :guest, true,
                 [
                   %{urls: ["stun:stun.cloudflare.com:3478"]},
                   %{
                     urls: ["turn:turn.cloudflare.com:3478?transport=udp"],
                     username: "u",
                     credential: "c"
                   }
                 ]}}
    end

    test "a welcome without peer_present means nobody was there" do
      assert {:ok, {:welcome, :host, false, []}} =
               Message.decode(~s({"type":"welcome","role":"host","ice_servers":[]}))
    end

    test "decode the rest" do
      assert Message.decode(~s({"type":"peer_joined"})) == {:ok, :peer_joined}
      assert Message.decode(~s({"type":"peer_left","reason":"bye"})) == {:ok, {:peer_left, :bye}}

      assert Message.decode(~s({"type":"peer_left","reason":"disconnected"})) ==
               {:ok, {:peer_left, :disconnected}}

      # A Worker without reasons: the phones' own `bye` reports a real departure.
      assert Message.decode(~s({"type":"peer_left"})) == {:ok, {:peer_left, :disconnected}}
      assert Message.decode(~s({"type":"pong"})) == {:ok, :pong}
      assert Message.decode(~s({"type":"error","reason":"bad"})) == {:ok, {:error, "bad"}}

      assert Message.decode(~s({"type":"signal","data":{"kind":"answer"}})) ==
               {:ok, {:signal, %{"kind" => "answer"}}}
    end

    test "reject malformed frames" do
      assert {:error, {:invalid_json, _}} = Message.decode("{nope")
      assert {:error, {:not_an_object, [1]}} = Message.decode("[1]")
      assert {:error, {:unknown_message, _}} = Message.decode(~s({"type":"what"}))

      assert {:error, {:invalid_ice_server, _}} =
               Message.decode(~s({"type":"welcome","role":"host","ice_servers":[{}]}))

      assert {:error, _} =
               Message.decode(
                 ~s({"type":"welcome","role":"host","peer_present":"yes","ice_servers":[]})
               )
    end
  end

  describe "tp channel messages" do
    test "round-trip every message" do
      for message <- [
            {:hello, "Maya R.", "0.1.0"},
            {:msg, "id-1", "hi", 1_700_000_000_000},
            {:ack, "id-1"},
            {:call, :start_voice},
            {:call, :accept},
            {:call, :decline},
            {:call, :end},
            {:media, true, false},
            {:media, false, true},
            :bye
          ],
          do: assert(Wire.decode(Wire.encode(message)) == {:ok, message})
    end

    test "speak the contract's JSON" do
      assert JSON.decode!(Wire.encode({:call, :start_voice})) == %{
               "type" => "call",
               "action" => "start-voice"
             }

      assert JSON.decode!(Wire.encode({:msg, "a", "t", 1})) == %{
               "type" => "msg",
               "id" => "a",
               "text" => "t",
               "ts" => 1
             }

      assert JSON.decode!(Wire.encode({:media, false, true})) == %{
               "type" => "media",
               "muted" => false,
               "camera" => true
             }
    end

    test "media from an app before video has no camera" do
      assert Wire.decode(~s({"type":"media","muted":true})) == {:ok, {:media, true, false}}
      assert {:error, _} = Wire.decode(~s({"type":"media","muted":true,"camera":"on"}))
    end

    test "ignore unknown types, reject broken known ones, cap text" do
      assert Wire.decode(~s({"type":"sticker"})) == :ignore
      assert {:error, _} = Wire.decode(~s({"type":"hello","name":"M","app":{}}))
      assert {:error, _} = Wire.decode(~s({"type":"hello","name":"M","app":3}))
      assert {:ok, {:hello, "M", ""}} = Wire.decode(~s({"type":"hello","name":"M"}))
      assert {:error, _} = Wire.decode(~s({"type":"msg","id":1}))
      assert {:error, _} = Wire.decode(~s({"type":"call","action":"dance"}))
      long = String.duplicate("a", 5000)

      assert {:ok, {:msg, "x", text, 1}} =
               Wire.decode(JSON.encode!(%{type: "msg", id: "x", text: long, ts: 1}))

      assert String.length(text) == Wire.max_text()
    end
  end

  describe "safety words" do
    @fp_a "sha-256 AA:BB:CC"
    @fp_b "sha-256 11:22:33"

    test "are four BIP-39 words, the same from either side" do
      words = SafetyWords.words(@fp_a, @fp_b)
      assert [_, _, _, _] = words
      assert words == SafetyWords.words(@fp_b, @fp_a)
      refute words == SafetyWords.words(@fp_a, "sha-256 11:22:34")
    end

    test "follow the handoff's derivation" do
      digest = :crypto.hash(:sha256, "teleport-sas-v1|" <> @fp_b <> "|" <> @fp_a)
      <<a::11, b::11, c::11, d::11, _::bitstring>> = digest

      list =
        "lib/teleport/bip39_english.txt" |> File.read!() |> String.split("\n", trim: true)

      assert SafetyWords.words(@fp_a, @fp_b) == Enum.map([a, b, c, d], &Enum.at(list, &1))
    end

    test "read and normalise the SDP fingerprint" do
      sdp =
        "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=fingerprint:SHA-256 ab:cd:ef\r\na=setup:actpass\r\n"

      assert SafetyWords.fingerprint(sdp) == {:ok, "sha-256 AB:CD:EF"}
      assert SafetyWords.fingerprint("v=0\r\n") == :error
      assert {:ok, [_, _, _, _]} = SafetyWords.from_sdp(sdp, "a=fingerprint:sha-256 01:02\r\n")
      assert SafetyWords.from_sdp(sdp, "v=0") == :error
    end
  end

  describe "route" do
    defp stats(local_type, remote_type, pair \\ %{}) do
      %{
        l1: %{id: "l1", type: :local_candidate, candidate_type: local_type},
        r1: %{id: "r1", type: :remote_candidate, candidate_type: remote_type},
        p1:
          Map.merge(
            %{
              id: "p1",
              type: :candidate_pair,
              local_candidate_id: "l1",
              remote_candidate_id: "r1",
              nominated: true,
              state: :succeeded
            },
            pair
          ),
        transport: %{id: :transport, type: :transport}
      }
    end

    test "classifies the selected pair" do
      assert Route.from_stats(stats(:host, :host)) == :local
      assert Route.from_stats(stats(:srflx, :host)) == :direct
      assert Route.from_stats(stats(:prflx, :srflx)) == :direct
      assert Route.from_stats(stats(:relay, :srflx)) == :relayed
      assert Route.from_stats(stats(:host, :relay)) == :relayed
    end

    test "is unknown before a pair is selected" do
      assert Route.from_stats(stats(:host, :host, %{nominated: false})) == nil
      assert Route.from_stats(%{engine: :fake}) == nil
    end
  end
end
