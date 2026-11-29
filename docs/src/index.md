# Bonnie.jl

Bonnie embeds server-side Bonito apps in HTTP.jl 2.x hosts on the host's port.
The host owns the HTTP server; an `Embedding` owns the resources behind one
mount. There is no process-wide Bonito backend configuration.

## Ownership and shutdown

```julia
using HTTP, Bonito, Bonnie
embedding = Embedding(prefix = "/bonito")
handler(req) = app_page((session, request) -> Bonito.Slider(1:10))
server = HTTP.listen!(bonnie_middleware(handler, embedding), "127.0.0.1", 8080)
try
    wait(server)
finally
    close(embedding)
    close(server)
end
```

The embedding always owns its private registries, sweeper, sessions, and asset
leases. Sharing an embedding intentionally shares their lifetime. Middleware
borrows it and has no independent cleanup operation. Close the embedding
before waiting for host connections to drain; this also breaks stalled socket
writes. For graceful service shutdown, first stop admitting application work
at the host/load balancer. Closing an embedding never closes another server.
A closed embedding rejects new rendering, attachment, asset registration, and
WebSocket admission. Create a new embedding to restart.

A page owns one Bonito root session and transport. App fragments are child
sessions. Session closure disposes callbacks and children and releases asset
leases. Common JS modules remain available while any live session needs them.
A response already serving an asset keeps a strong reference; unreferenced
assets remain fetchable for `asset_grace` seconds before removal.

`stats(embedding)` reports root sessions, pending fragments, assets, leases,
and the sweep timer. `sweep!` can be called explicitly as well as by the timer.

## Independent documents and template composition

`app_page(app)` returns an HTTP response; `app_page_html(app)` returns a full
document. Every call creates an independent page, even within one HTTP request.
The response helper sets `Cache-Control: no-store`; apply this to custom
template responses too, because page IDs and HTML are specific to a visitor.

```julia
render_page(embedding; request = req) do page
    bootstrap = head_content(page)
    left = app_html(page, app_a())
    right = app_html(page, app_b())
    my_template(; head = bootstrap, body = left * right, id = page_id(page))
end
```

Include bootstrap before fragment scripts. It contains structural DOM, so put
it in the body rather than inside the head. If omitted, the first fragment
includes it inline. Rendering a body before calling `head_content` is safe:
that later call returns an empty string. Do not discard the first fragment.

`app_html` and `head_content` require an active `render_page` or `attach_page`
scope. They can omit the explicit page argument within that scope. A handle
cannot render after its callback returns, or from another task. Nested
`with_bonnie` scopes clear the outer page, so different embeddings cannot
silently share a transport. `with_bonnie` itself creates no page.

Any exception from an app or template rolls back the resources created by its
render scope. Bonito render errors become exceptions at this boundary rather
than retained interactive error pages. The callback's result is returned;
exceptions handled inside user code are the user's responsibility.

Function arguments to rendering helpers are Bonito callbacks returning DOM,
with zero arguments, a session, a typed request, or `(session, request)`.
For an app factory, call it explicitly: `app_page(make_app())`. The real host
request reaches the app callback. Offline rendering supplies an empty request.

`Safe.app_html`/`Safe.head_content` return Base `HTML` wrappers for MIME-aware
templates. Engines such as OteraEngine use their own trusted-string types;
convert Bonnie's generated markup explicitly at that engine boundary. Titles
and iframe attributes are escaped; head/body markup is trusted.

## Later HTTP requests and partial updates

Initial page rendering can publish `page_id(page)` in a form value or header.
A subsequent htmx/fetch request resolves it through `attach_page`:

```julia
id = HTTP.header(req, "X-Bonnie-Page", "")
try
    fragment = attach_page(embedding, id; request = req) do page
        app_html(page, make_app())
    end
    HTTP.Response(200, ["Content-Type" => "text/html", "Cache-Control" => "no-store"];
                  body = fragment)
catch err
    err isa PageUnavailable || rethrow()
    HTTP.Response(err.status, "Reload the full page")
end
```

Attachment never creates another root or silently replaces the page's socket.
An exception closes only fragments created by that request; earlier content
survives. A fragment that never acknowledges initialization expires after
`fragment_ttl`, even when the parent stays connected. Bonito's DOM-removal
observer closes mounted fragments when htmx or another client removes them.
For overlapping partial requests, the client decides which response to insert;
superseded fragments that never mounted expire automatically.

`PageUnavailable.status` is 403 for failed authorization, 410 for an absent or
expired page, or 503 for a closed embedding. Handle this by refreshing the
whole page or another host-specific response. The identifier is opaque and is
a bearer capability with the default authorization policy.

## Authorization and transport

```julia
embedding = Embedding(
    authorize = (request, id) -> may_use_page(request, id),
    transport = TransportPolicy(
        check_origin = request -> allowed_origin(request),
        maxframesize = 64 * 1024^2,
        maxfragmentation = 1024,
    ),
)
```

`authorize` runs before every WebSocket upgrade and later page attachment.
Capture owner information in the host application if IDs must be bound to an
authenticated user. Authenticated page routes alone do not authorize WebSocket
routes. Asset URLs inherit the host's serving policy; do not put confidential
data in publicly cacheable Bonito assets without an appropriate host boundary.

Default origin checking is HTTP's same-origin check, with HTTP's treatment of
clients that omit Origin. Frame/fragment limits are finite and configurable;
raise frame size explicitly for larger WGLMakie transfers. Raw HTTP and Oxygen
use the exact same upgrade implementation and settings. Asset/status routes
support GET/HEAD; WebSockets require GET; unsupported methods return 405.
Prefixes are normalized as URL paths and route parameters are escaped.

## Manual routing and stream composition

```julia
host_stream = function(stream)
    authorize_host_request(stream.message) || return reject(stream)
    dispatch(embedding, stream) && return
    my_other_stream_handler(stream)
end
mw = bonnie_middleware(my_request_handler, embedding;
    manage_routing = false, stream_handler = host_stream)
```

With `manage_routing=false`, Bonnie intercepts no routes or upgrades. The host
must call `dispatch` for both assets and sockets. `dispatch(embedding, stream)`
returns whether it handled the stream. The request overload returns a response
or `nothing`, but cannot upgrade a WebSocket and returns 426 for that route.
The optional `stream_handler` also supports unrelated host WebSockets.

## Oxygen

```julia
using Oxygen, Bonito, Bonnie
integration = setup!(Val(:oxygen); app = Oxygen)
@get "/" req -> app_page(() -> Bonito.Slider(1:10))
serve(middleware = [integration.middleware])
```

The handle owns its embedding. Passing `embedding=...` transfers ownership;
otherwise remaining keywords construct it. Pass an `@oxidize`/`instance()`
module as `app` for isolation. The middleware is an Oxygen lifecycle middleware:
`terminate()` closes the embedding before Oxygen drains its server. Closing
the returned HTTP server directly does not invoke Oxygen lifecycle hooks;
use `terminate()` or explicitly `close(integration)` first.

Setup rejects a second live integration on the same app and prefix. After
closure, a new setup replaces those routes. `manage_routing=false` skips route
registration; register stream routes delegating to `dispatch` yourself. Assets,
status, and upgrades share core routing, authorization, and transport policy.

## Background work and reconnects

```julia
App() do session
    timer = own!(session, Timer(_ -> update_data!(), 1; interval = 1))
    on_cleanup!(session) do
        cancel_background_work!()
    end
    Bonito.on(session, some_observable) do value
        consume(value)
    end
    Bonito.DOM.div("interactive content")
end
```

`own!` registers closeable resources atomically with teardown, including late
registration after closure. `on_cleanup!` supports cooperative task cancellation;
it does not forcibly interrupt arbitrary Julia tasks. Use Bonito's session-aware
`on`/`onany` and `bind_global` for listeners, especially shared observables.

A page that never initializes expires after `session_ttl` (300 seconds), even
if its socket connected. Disconnect soft-closes it for `reconnect_window`
(30 seconds); zero means immediate disposal. Resources remain owned during
that grace period. Pause/resume costly producers separately if desired.
A custom Bonito `CleanupPolicy` controls root expiration and soft-close behavior;
the explicit initialization and fragment deadlines remain enforced. Sweeping
runs every `sweep_interval`, so disposal may lag a deadline by that interval.

## Dependency contract

HTTP 2.x only. Bonito is restricted to the tested 5.3 minor series because its
session, asset, and transport interfaces include private methods. CI checks
minimum and current dependency versions, core without Oxygen, common adapter
contracts, WGLMakie wire traffic, and browser rendering/replacement behavior.
