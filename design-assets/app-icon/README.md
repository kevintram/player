# App icon: Coral glass (chosen 2026-12-03)

Design: Paper file "Player", section 05 App icon, round 3, R1.
`preview-flat.png` is a flat stand-in. The real glass only appears in Icon Composer.

## Layers (1024 × 1024, square, unmasked)

The system adds the rounded mask, highlights and shadows, so none are drawn in these files.

| Order | File | Fill | Opacity in Icon Composer |
|---|---|---|---|
| 1 (back) | `01-back-sheet.svg` | white | ~35% |
| 2 | `02-middle-sheet.svg` | white | ~55% |
| 3 | `03-front-sheet.svg` | white | 100% |
| 4 (top) | `04-play.svg` | `#FF3656` | 100% |

Background: set in Icon Composer as a linear gradient, top `#FF8E5E` to bottom `#FF2D55`.

## Icon Composer setup

1. Open Icon Composer (Xcode › Open Developer Tool), and start a new icon.
2. Set the background fill to the gradient above.
3. Drag in the four SVGs in order. Put each sheet in its own group, so each can have its own opacity and glass settings. Put the play symbol in a group with the front sheet.
4. Check Default, Dark, Clear and Tinted. In Dark, the sheets should take on the coral and the play turns white (see the Paper mock-up).
5. Save as `AppIcon.icon` in the Player target and select it in the target's App Icon setting.
