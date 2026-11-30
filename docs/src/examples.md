# Examples

Examples honor `PORT` and can be run as scripts or included to call `main(; port)`.
Their returned handles list the embedding/integration before the server so
`foreach(close, handle)` closes transports before waiting for server drain.

## Raw HTTP (`--project=.`)

- `examples/http/basic.jl`: a slider and a server-side probe.
- `examples/http/embed_raw.jl`: two apps in one explicit page render scope;
  both independently interactive over one root transport.
- `examples/http/fragments.jl`: later fetch requests attach through a page ID;
  replacement disposes the old fragment and its resources. The same server
  API works with htmx headers and swaps without a Bonnie-specific adapter.
- `examples/http/mount_app.jl`: host-owned stream routing, with all Bonnie
  interception disabled in the middleware.
- `examples/http/interactive.jl`: a shared server timer, using `bind_global`
  to tie page subscriptions to their sessions.

## Oxygen (`--project=examples/oxygen`)

- `basic.jl`: lifecycle integration, a slider, and a probe.
- `templates.jl`: explicit fragment composition plus an independent iframe.

Oxygen 1.11 is a registered dependency; no fork is needed.

## WGLMakie (`--project=examples/wglmakie`)

`streaming.jl` creates a figure and a timer in an app callback. `own!` closes
the timer and session-aware listeners are deregistered on page disposal.
The browser suite checks canvas rendering and a visible plot change.
