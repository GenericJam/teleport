defmodule Teleport.Style do
  @moduledoc """
  The design tokens (the owner's handoff, `design/tokens.json`): dark,
  quiet, one mint accent for anything that means "direct / safe / go".

  Colours are ARGB integers (`0xAARRGGBB`), which node colour props and
  `Mob.Canvas` ops take directly. Fonts are the bundled static files in
  `priv/fonts` (SIL OFL, see `priv/fonts/OFL.txt`), referenced by token:
  `:display` / `:display_bold` (Space Grotesk 600/700: wordmark, titles,
  safety words), `:default` / `:medium` / `:semibold` (Inter 400/500/600:
  everything else) and `:mono` (JetBrains Mono 500: codes, timers).
  """

  def bg, do: 0xFF0B0F14
  def bg_raised, do: 0xFF0E1319
  def surface, do: 0xFF151B23
  def surface_2, do: 0xFF1D2530
  def video_bg, do: 0xFF1A2029
  def control, do: 0xFF273140
  def text, do: 0xFFE8EDF2
  def muted, do: 0xFF93A1B0
  def accent, do: 0xFF5EEAD4
  def on_accent, do: 0xFF04211C
  def accent_soft, do: 0xFF10241F
  def danger, do: 0xFFE5484D
  def danger_text, do: 0xFFFF9592
  def danger_border, do: 0xFF5A2A2E
  def amber, do: 0xFFFBBF24
  def white, do: 0xFFFFFFFF
  def transparent, do: 0x00000000

  @avatars [0xFF24324A, 0xFF3A2A1E]

  @doc "An initials avatar's colour, picked by a stable hash of the name."
  def avatar(name), do: Enum.at(@avatars, :erlang.phash2(name || "", length(@avatars)))

  @doc ~S|Up to two initials for an avatar ("Maya R." → "MR").|
  def initials(nil), do: "?"

  def initials(name) do
    name
    |> String.split(~r/[\s.]+/u, trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
    |> case do
      "" -> "?"
      initials -> initials
    end
  end

  @fonts [
    default: "Inter-Regular",
    medium: "Inter-Medium",
    semibold: "Inter-SemiBold",
    display: "SpaceGrotesk-SemiBold",
    display_bold: "SpaceGrotesk-Bold",
    mono: "JetBrainsMono-Medium"
  ]

  @doc "The app theme: the palette above for the stock components, and the bundled fonts."
  def theme do
    Mob.Theme.build(
      primary: accent(),
      on_primary: on_accent(),
      secondary: surface(),
      on_secondary: text(),
      background: bg(),
      on_background: text(),
      surface: surface(),
      surface_raised: surface(),
      on_surface: text(),
      muted: muted(),
      error: danger(),
      on_error: white(),
      border: control(),
      radius_sm: 10,
      radius_md: 14,
      radius_lg: 20,
      fonts:
        Map.new(@fonts, fn {token, name} ->
          {token, Mob.Theme.font(name, from_file: "priv/fonts/#{name}.ttf")}
        end)
    )
  end
end
