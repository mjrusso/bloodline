# Changelog

## 0.1.0

Tested on Linux and Macs with Apple silicon. Requires Elixir 1.20 or later,
a C compiler and Blood 0.0.25.

Bloodline runs Blood programs from Elixir, each in its own operating system
process.

- `Bloodline.Terminal` runs interactive commands or displays recorded output.
  You can read the screen as text, HTML, a VT byte stream or structured data.
- `Bloodline` starts your own programs and sends them calls and casts. Programs
  send back replies, errors and events.
- The `:bloodline` compiler builds the programs during `mix compile`.
- The `bloodline` package lets Blood programs receive requests, send replies and emit events.
