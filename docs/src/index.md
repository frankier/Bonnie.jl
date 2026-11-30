# Bonnie.jl

Bonnie embeds interactive, server-side [Bonito.jl](https://github.com/SimonDanisch/Bonito.jl)
apps (including WGLMakie figures) in web applications built on
[HTTP.jl](https://github.com/JuliaWeb/HTTP.jl) 2.x — **without Bonito opening
its own port**. The host server serves Bonito's assets and the per-session
websocket under a prefix (default `/bonito`), so one port, one auth story,
one reverse-proxy config. It mirrors the structure of
[mplbed](https://github.com/frankier/mplbed/) (the same idea for matplotlib
WebAgg figures).

## Some docs are machine-generated

While much of this documentation is human written, some has been written by
LLMs. Sections which are entirely or almost entirely LLM generated are
indicated with a Robot emoji: 🤖

## Quickstart: raw HTTP.jl

```julia
using HTTP, Bonito, Bonnie

embedding = Embedding()

function index(req)
    return app_page(App() do
        slider = Bonito.Slider(1:10)
        Bonito.DOM.div(slider, Bonito.DOM.div(slider.value))
    end)
end

# Wraps the handler: mounts Bonito's routes at the prefix and scopes the
# embedding per request. listen! (not serve): the middleware is a stream
# handler so it can upgrade the /bonito/ws/<session-id> websockets.
server = HTTP.listen!(bonnie_middleware(index, embedding), "127.0.0.1", 8080)
try
    wait(server)
finally
    close(embedding)   # terminal: ends sessions and transports
    close(server)
end
```

## Quickstart: Oxygen.jl

```julia
using Oxygen, Bonito, Bonnie

integration = Bonnie.setup!(Val(:oxygen))   # registers the asset + websocket routes

@get "/" function (req)
    app_page(App() do
        Bonito.Card(Bonito.Slider(1:10))
    end)
end

serve(middleware = [integration.middleware])
```

Pass an `Oxygen.instance()` module as `app` to `setup!` for instance mode.
Oxygen's `terminate()` closes the integration's embedding; `close(integration)`
does the same without stopping the server.

## Quickstart: WGLMakie

With WGLMakie loaded, `figure_page`/`figure_html` accept a figure directly:

```julia
using WGLMakie, Bonnie   # + the HTTP.jl or Oxygen setup above

@get "/plot" function (req)
    figure_page(WGLMakie.lines(cumsum(randn(100))))
end
```

## Embedding in your own templates

`render_page` opens an explicit page scope; `app_html` returns a fragment and
`head_content` the page-level bootstrap it plugs into. Every app on a page is
a subsession of one root session sharing a single websocket, so any number of
apps can coexist:

```julia
function index(req)
    return render_page(embedding; request = req) do page
        body = """
        <!doctype html><html><head><title>Two apps</title></head><body>
        $(head_content(page))
        <h1>Two apps</h1>
        $(app_html(page, app_a()))
        $(app_html(page, app_b()))
        $(iframe_for("/plot"))
        </body></html>
        """
        return HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8",
                                    "Cache-Control" => "no-store"]; body)
    end
end
```

`Bonnie.Safe.*` variants return `HTML(...)`-wrapped (pre-trusted) markup for
templating macros such as HypertextLiteral's `@htl`.

## Guide

### Partial updates with `attach_page`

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

### Authorization and transport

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

### Manual routing and stream composition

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

### Ownership, lifecycle and shutdown

The host owns the HTTP server; an `Embedding` owns the resources behind one
mount — its private registries, sweeper, sessions, and asset leases. There is
no process-wide Bonito backend configuration. Sharing an embedding
intentionally shares their lifetime. The middleware borrows it and has no
independent cleanup operation. Closing an embedding never closes another
server; create a new embedding to restart. A closed embedding rejects new
rendering, attachment, asset registration, and WebSocket admission.

```julia
embedding = Embedding(prefix = "/bonito")
handler(req) = app_page((session, request) -> Bonito.Slider(1:10))
server = HTTP.listen!(bonnie_middleware(handler, embedding), "127.0.0.1", 8080)
try
    wait(server)
finally
    close(embedding)   # before waiting for host connections to drain:
    close(server)       # also breaks stalled socket writes
end
```

For graceful service shutdown, first stop admitting application work at the
host/load balancer, then close the embedding, then drain the server.

A page owns one Bonito root session and transport. App fragments are child
sessions. Session closure disposes callbacks and children and releases asset
leases. Common JS modules remain available while any live session needs them;
unreferenced assets remain fetchable for `asset_grace` seconds before removal.

`stats(embedding)` reports root sessions, pending fragments, assets, leases,
and the sweep timer. `sweep!` can be called explicitly as well as by the timer.

### Background work and reconnects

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

### Dependency contract

HTTP 2.x only. Bonito is restricted to the tested 5.3 minor series because its
session, asset, and transport interfaces include private methods. CI checks
minimum and current dependency versions, core without Oxygen, common adapter
contracts, WGLMakie wire traffic, and browser rendering/replacement behavior.
