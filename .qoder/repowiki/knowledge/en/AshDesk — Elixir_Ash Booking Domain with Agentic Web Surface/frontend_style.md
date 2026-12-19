## What system / approach is used

AshDesk's frontend styling is built on Phoenix LiveView with a **Tailwind CSS 4** pipeline and the **daisyUI** component library layered on top. Styling lives in a single entry file (`assets/css/app.css`) that imports Tailwind, registers daisyUI, declares two daisyUI themes (light/dark), defines custom variants for LiveView states and `data-theme` toggling, and wires Heroicons via a plugin.

The project pulls dependencies through `mix.exs`: the `tailwind` Elixir package and `{:daisyui, github: "saadeghi/daisyui"}`. The compiled Tailwind binary is vendored under `_build/tailwind-windows-x64-4.3.3.exe`, confirming Tailwind 4 as the engine.