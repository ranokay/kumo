# Kumo assets

Float is Kumo's selected logo: an asymmetric cloud with two cutout eyes and a
continuous rounded underside. The logo uses iris `#7A67DE` on light surfaces
and light iris `#C4B5FF` on dark surfaces.

| Path | Use |
| --- | --- |
| `Kumo.icon/` | Editable app icon with default and dark appearances. Add the complete package to the app target and set its App Icon name to `Kumo`. |
| `Kumo.xcassets/` | Vector PDF images for the app's interface. Add this catalog to the app target. |
| `Logo/` | Light and dark SVG logo masters. |
| `Compatibility/` | Fixed light and dark `.icns` icons for manual or legacy app-bundle packaging. Each contains all sizes from 16 through 1024 px. |

The native `.icon` source scales to each required size and switches appearance
automatically. The compatibility `.icns` files are separate fixed choices.
Keep the native package's `Assets` directory beside its `icon.json`.

## Interface images

- `KumoLogo` selects the light or dark logo for the current appearance. Its PDF
  representations preserve vector rendering.
- `KumoMenuTemplate` is an 18 × 18 pt vector menu bar image, marked as a
  template. Load it with `NSImage(named: "KumoMenuTemplate")`; AppKit handles
  the rendered color for light, dark, selected, and contrast states.

Keep the SVG masters, PDF images, and native icon artwork aligned when changing
the silhouette. The eye holes remain transparent.

The native icon and asset catalog compile with Xcode's asset compiler. Wiring
them into the running app remains implementation work.
