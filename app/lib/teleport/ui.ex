defmodule Teleport.UI do
  @moduledoc """
  The pieces every screen shares, drawn to the handoff's mockups
  (`design/screens/*.dc.html`, a 390 × 844 artboard): the page, the header
  with its round back button, buttons, cards, avatars and pills.

  Function composites returning Mob nodes, called from a screen's
  `render/1`, so `self()` is the screen and taps are `{self(), tag}`. Every
  tap target also carries `on_press_out={self(), :held}`: Mob's Android
  bridge can drop a plain tap whose handle came from an earlier render when a
  screen re-renders quickly (the call timer does, once a second), and a node
  with a press handler is matched by slot instead. Screens ignore
  `{:press_out, :held}`.
  """

  import Mob.Sigil

  alias Teleport.{Icons, Style}

  @doc "`{self(), :held}`, the press-out every tap target carries."
  def held, do: {self(), :held}

  @doc """
  A screen's page: the app background, 24 a side, `children` (nils dropped)
  `gap` apart. A `push_down/0` among the children pins what follows it (the
  footer) to the bottom. Options: `top` (padding, default 16), `bottom`
  (24), `gap` (20), `side` (24), `fill_height` (true; false inside a
  `Scroll`), `align`.

  The body scrolls (a `Scroll` with id `:page`, for `Mob.Test.scroll_info/2`),
  so a page taller than the screen (an iPhone SE's 667 points, a long list
  of recent peers) stays reachable, under the status bar rather than over
  it; the footer stays put below it. On a screen it fits, it looks as if
  nothing scrolled. Mob has no minimum height for a scroll's content, so the
  footer can't instead ride at the end of a too-long page and still be
  pinned on a tall one.
  """
  def page(children, opts \\ []) do
    top = Keyword.get(opts, :top, 16)
    bottom = Keyword.get(opts, :bottom, 24)
    gap = Keyword.get(opts, :gap, 20)
    side = Keyword.get(opts, :side, 24)
    align = Keyword.get(opts, :align)
    bg = Style.bg()

    {body, footer} =
      case children |> clean() |> Enum.split_while(&(&1 != :push_down)) do
        {body, [:push_down | footer]} -> {body, footer}
        {body, []} -> {body, []}
      end

    body = align_children(body, align)
    footer = align_children(footer, align)

    if Keyword.get(opts, :fill_height, true) do
      body_bottom = if footer == [], do: bottom, else: gap

      # The top padding sits outside the Scroll: a ScrollView that meets the
      # status bar's safe area draws its content up under the status bar.
      ~MOB"""
      <Column background={bg} fill_width={true} fill_height={true} padding_top={top}>
        <Scroll id={:page} weight={1}>
          <Column
            fill_width={true}
            padding_left={side}
            padding_right={side}
            padding_bottom={body_bottom}
            gap={gap}
          >
            {body}
          </Column>
        </Scroll>
        {footer_column(footer, side, bottom, gap)}
      </Column>
      """
    else
      # Inside the screen's own Scroll: one column, the footer after the body.
      ~MOB"""
      <Column
        background={bg}
        fill_width={true}
        padding_left={side}
        padding_right={side}
        padding_top={top}
        padding_bottom={bottom}
        gap={gap}
      >
        {body ++ footer}
      </Column>
      """
    end
  end

  defp footer_column([], _side, _bottom, _gap), do: nil

  # Its top padding keeps the scroll's edge, where content is cut off, clear
  # of the footer.
  defp footer_column(footer, side, bottom, gap) do
    ~MOB"""
    <Column
      fill_width={true}
      padding_left={side}
      padding_right={side}
      padding_top={12}
      padding_bottom={bottom}
      gap={gap}
    >
      {footer}
    </Column>
    """
  end

  @doc "A column of `children` (nils dropped) `gap` apart; `align: :center` centres each."
  def stack(children, gap, opts \\ []) do
    children = children |> clean() |> align_children(Keyword.get(opts, :align))

    ~MOB"""
    <Column fill_width={true} gap={gap}>
      {children}
    </Column>
    """
  end

  @doc "In `page/2`'s children: pins what follows to the bottom of the page."
  def push_down, do: :push_down

  @doc "A screen header: the round back button, then an overline (optional) over a title."
  def header(back_tap, back_label, overline, title) do
    accent = Style.accent()

    ~MOB"""
    <Row fill_width={true} gap={12} align={:center}>
      {icon_button(:back, back_tap, back_label)}
      <Column fill_width={false} gap={2}>
        <Text
          :if={overline}
          text={overline}
          font={:semibold}
          text_size={12}
          letter_spacing={1}
          text_color={accent}
        />
        {title_text(title, 20)}
      </Column>
    </Row>
    """
  end

  @doc "Space Grotesk 600 at `size`."
  def title_text(text, size, opts \\ []) do
    color = Keyword.get(opts, :color, Style.text())
    align = Keyword.get(opts, :align)
    spacing = Keyword.get(opts, :letter_spacing, if(size >= 28, do: -0.6, else: 0))

    ~MOB(<Text
  text={text}
  font={:display}
  text_size={size}
  letter_spacing={spacing}
  text_color={color}
  text_align={align}
/>)
  end

  @doc "Body copy: Inter at `size` (default 15), muted unless `color:` says otherwise."
  def body(text, opts \\ []) do
    size = Keyword.get(opts, :size, 15)
    color = Keyword.get(opts, :color, Style.muted())
    font = Keyword.get(opts, :font, :default)
    align = Keyword.get(opts, :align)

    ~MOB(<Text
  text={text}
  font={font}
  text_size={size}
  line_height={1.5}
  text_color={color}
  text_align={align}
/>)
  end

  @doc "An overline: 12, semibold, spaced, upper case, muted."
  def overline(text, color \\ Style.muted()) do
    text = String.upcase(text)

    ~MOB(<Text text={text} font={:semibold} text_size={12} letter_spacing={1} text_color={color} />)
  end

  @doc """
  A full-width button. `kind`: `:primary` (accent, 56 high), `:secondary`
  (outlined, 48 high), `:danger` (outlined in the destructive colours, 52
  high). Options: `icon`, `id`, `height`, `disabled`.
  """
  def button(label, tap, kind \\ :primary, opts \\ []) do
    {bg, fg, border, height, font, size} = button_style(kind)
    height = Keyword.get(opts, :height, height)
    disabled = Keyword.get(opts, :disabled, false)
    tap = if disabled, do: nil, else: tap
    opacity_bg = if disabled and kind == :primary, do: Style.control(), else: bg
    fg = if disabled and kind == :primary, do: Style.muted(), else: fg
    icon = Keyword.get(opts, :icon)

    ~MOB"""
    <Box
      id={opts[:id]}
      fill_width={true}
      height={height}
      corner_radius={if(kind == :primary, do: 16, else: 14)}
      background={opacity_bg}
      border_color={border}
      border_width={if(border, do: 1)}
      align="center"
      on_tap={tap}
      on_press_out={if(tap, do: held())}
      accessibility_label={label}
      accessibility_role="button"
    >
      <Row fill_width={false} gap={8} align={:center}>
        {if icon, do: Icons.canvas(icon, 18, fg)}
        <Text text={label} font={font} text_size={size} text_color={fg} fill_width={false} />
      </Row>
    </Box>
    """
  end

  defp button_style(:primary), do: {Style.accent(), Style.on_accent(), nil, 56, :semibold, 16}

  defp button_style(:secondary),
    do: {Style.transparent(), Style.text(), Style.control(), 48, :medium, 15}

  defp button_style(:danger),
    do: {Style.transparent(), Style.danger_text(), Style.danger_border(), 52, :medium, 15}

  @doc """
  A round icon-only button with an accessibility label. Options: `size`
  (44), `icon_size` (20), `background` (surface), `color` (text), `border`
  (control; nil for none), `id`.
  """
  def icon_button(icon, tap, label, opts \\ []) do
    size = Keyword.get(opts, :size, 44)
    icon_size = Keyword.get(opts, :icon_size, 20)
    bg = Keyword.get(opts, :background, Style.surface())
    color = Keyword.get(opts, :color, Style.text())
    border = Keyword.get(opts, :border, Style.control())

    ~MOB"""
    <Box
      id={opts[:id]}
      width={size}
      height={size}
      corner_radius={size / 2}
      background={bg}
      border_color={border}
      border_width={if(border, do: 1)}
      align="center"
      on_tap={tap}
      on_press_out={held()}
      accessibility_label={label}
      accessibility_role="button"
    >
      {Icons.canvas(icon, icon_size, color)}
    </Box>
    """
  end

  @doc "A round avatar with the name's initials, coloured by a hash of the name."
  def avatar(name, size \\ 40, opts \\ []) do
    initials = Keyword.get(opts, :initials, Style.initials(name))
    bg = Keyword.get(opts, :background, Style.avatar(name))
    font = if size >= 100, do: :display, else: :semibold
    text_size = Keyword.get(opts, :text_size, if(size >= 100, do: 44, else: 15))
    color = Style.text()

    ~MOB"""
    <Box width={size} height={size} corner_radius={size / 2} background={bg} align="center">
      <Text text={initials} font={font} text_size={text_size} text_color={color} fill_width={false} />
    </Box>
    """
  end

  @doc "A pill: `text` on `background` in `color`, with an optional leading icon."
  def pill(text, opts \\ []) do
    bg = Keyword.get(opts, :background, Style.accent_soft())
    color = Keyword.get(opts, :color, Style.accent())
    icon = Keyword.get(opts, :icon)

    ~MOB"""
    <Box
      fill_width={false}
      background={bg}
      corner_radius={999}
      padding_left={12}
      padding_right={12}
      padding_top={6}
      padding_bottom={6}
    >
      <Row fill_width={false} gap={6} align={:center}>
        {if icon, do: Icons.canvas(icon, 12, color, stroke: 2.4)}
        <Text text={text} font={:semibold} text_size={12} text_color={color} fill_width={false} />
      </Row>
    </Box>
    """
  end

  @doc """
  A bordered surface card holding `children` in a column. Options: `radius`
  (16), `padding` (0), `gap` (0), `align` (`:center` centres each child).
  """
  def card(children, opts \\ []) do
    radius = Keyword.get(opts, :radius, 16)
    padding = Keyword.get(opts, :padding, 0)
    gap = Keyword.get(opts, :gap, 0)
    children = children |> clean() |> align_children(Keyword.get(opts, :align))
    bg = Style.surface()
    border = Style.control()

    # The decoration sits on a Box: an iOS column draws no corners or border.
    ~MOB"""
    <Box
      fill_width={true}
      background={bg}
      corner_radius={radius}
      border_color={border}
      border_width={1}
      padding={padding}
    >
      <Column fill_width={true} gap={gap}>
        {children}
      </Column>
    </Box>
    """
  end

  @doc "`node` centred across the full width."
  def centered(node), do: ~MOB(<Box fill_width={true} align="center">
  {node}
</Box>)

  @doc "`node` pushed to the trailing edge of the full width."
  def trailing(node), do: ~MOB(<Box fill_width={true} align="trailing">
  {node}
</Box>)

  # An iOS column lays every child out from the leading edge whatever its
  # `align` says; a full-width box per child centres it on both platforms.
  defp align_children(children, :center), do: Enum.map(children, &centered/1)
  defp align_children(children, _align), do: children

  @doc "A label/value row inside a card, with a divider below unless it's the last."
  def detail_row(label, value, opts \\ []) do
    value_color = Keyword.get(opts, :color, Style.text())
    muted = Style.muted()

    row = ~MOB"""
    <Row
      fill_width={true}
      padding_left={16}
      padding_right={16}
      padding_top={12}
      padding_bottom={12}
      align={:center}
    >
      <Text text={label} text_size={14} text_color={muted} fill_width={false} />
      <Spacer />
      <Text
        text={value}
        text_size={14}
        text_color={value_color}
        fill_width={false}
        text_align="right"
      />
    </Row>
    """

    if Keyword.get(opts, :last, false), do: row, else: [row, divider()]
  end

  @doc "A 1 pt rule in the border colour."
  def divider do
    color = Style.control()
    ~MOB(<Divider color={color} />)
  end

  @doc "A notice box: accent on accent-soft (`:ok`) or danger text on surface (`:error`)."
  def notice(text, kind) do
    {bg, fg, icon} =
      case kind do
        :ok -> {Style.accent_soft(), Style.accent(), :check}
        :error -> {0xFF2A1416, Style.danger_text(), :alert}
        :info -> {Style.surface(), Style.muted(), nil}
      end

    ~MOB"""
    <Box
      fill_width={true}
      background={bg}
      corner_radius={12}
      padding_left={14}
      padding_right={14}
      padding_top={12}
      padding_bottom={12}
    >
      <Row fill_width={true} gap={8} align={:center}>
        {if icon, do: Icons.canvas(icon, 16, fg, stroke: 2.2)}
        <Text text={text} text_size={14} text_color={fg} />
      </Row>
    </Box>
    """
  end

  @doc "Drops nils and flattens nested lists of children."
  def clean(children), do: children |> List.wrap() |> List.flatten() |> Enum.reject(&is_nil/1)
end
