# MicroPhoenix

A minimal Phoenix implementation that runs on
[AtomVM](https://github.com/atomvm/AtomVM) — think of it as the **AtomVM
edition of Phoenix / Phoenix LiveView**: ordinary Phoenix / LiveView
application code runs on AtomVM without changes.

It is not a git fork — no upstream code is copied. Module names, macros and
the wire format follow upstream, and the internals are a minimal
reimplementation for AtomVM.

## The stack

- `micro_phoenix` (this repo) — the Phoenix subset: `Phoenix.Endpoint`,
  `Phoenix.Router`, `Phoenix.Controller`, templates (HEEx), `Phoenix.Socket`,
  plus an AtomVM-native HTTP layer.
- [`micro_phoenix_live_view`](https://github.com/bright-org/micro_phoenix_live_view)
  — the Phoenix LiveView subset (LiveView, LiveComponent, client JS).
- `phoenix_micro_example` — sample app; the same code runs on real Phoenix
  and here.

See `phoenix_micro_example` for setup and how to run it on AtomVM.
