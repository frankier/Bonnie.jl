# Internals 🤖

## Some docs are machine-generated

While much of this documentation is human written, some has been written by
LLMs. Sections which are entirely or almost entirely LLM generated are
indicated with a Robot emoji: 🤖

This page is entirely or almost entirely LLM generated. It describes Bonnie's
non-exported implementation surface. None of this is public API — it may
change in any release. Use the exported API (see [API](api.md)) instead.

## Connection and assets — `src/connection.jl`, `src/assets.jl`

- `EmbeddedConnection <: Bonito.AbstractWebsocketConnection` wraps a
  `WebSocketHandler` plus the owning `Embedding`; `claim_socket!` arbitrates
  registry admission and reconnects, `handle_websocket` runs the receive loop
  and hands teardown to Bonito's transport primitives.
- `EmbeddedAssetServer` lease-counts assets in the embedding's registry;
  `asset_url` mints content-addressed URLs under `<prefix>/assets/`,
  snapshotting ES-module bundles so a rebundle cannot change bytes behind an
  old URL; `serve_asset_response` serves them with Range/conditional support.

## Render machinery — `src/html.jl`, `src/context.jl`

- `bonnie_session` creates and registers a root session (lease count 1);
  `render_session` renders one app and turns Bonito render errors into
  exceptions; `render_scope` runs a `render_page`/`attach_page` callback with
  rollback (failed scopes close their fragments and, for fresh pages, the
  root) and registers never-initialized fragments with a `fragment_ttl`
  deadline; `check_page` enforces same-task, in-scope rendering.

## Routing — `src/router.jl`, `src/middleware.jl`

- `prefix_relative`/`route_parts`/`websocket_id` match requests under the
  normalized prefix; `authorized_root`/`upgrade_response` apply the
  `authorize` policy before any WebSocket upgrade; `status_response` and
  `without_body` implement the status page and HEAD handling;
  `BonnieMiddleware` scopes the embedding per request and delegates streams.

## Registry bookkeeping — `src/registry.jl`, `src/consts.jl`

- `Embedding` internals: `ensure_sweeper!` starts the TTL timer,
  `unregister!`/`expired`/`check_open`/`lookup` manage roots, pending
  fragments, and leases; the sweeper takes Bonito's `deletion_lock` before the
  registry lock so teardown can never deadlock admission.
- Small utilities: `DEFAULT_PREFIX`, `target_path`, `segment`, `escape_html`,
  `normalize_prefix`, `duration`.
