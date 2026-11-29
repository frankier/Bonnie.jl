# Bonnie.jl

Embed interactive [Bonito.jl](https://github.com/SimonDanisch/Bonito.jl) apps
and WGLMakie figures in an HTTP.jl 2.x host, without opening a second server.
Bonnie owns page sessions, WebSockets, and asset leases under one URL prefix.

```julia
using HTTP, Bonito, Bonnie

embedding = Embedding()
handler(req) = app_page() do session, request
    Bonito.Slider(1:10)
end
server = HTTP.listen!(bonnie_middleware(handler, embedding), "127.0.0.1", 8080)
try
    wait(server)
finally
    close(embedding)  # ends sessions and transports before server drain
    close(server)
end
```

`close(embedding)` is terminal. Middleware borrows its embedding; use a new
embedding for a new server lifetime. `stats(embedding)` exposes resource counts.

For templates, compose explicitly with `render_page`:

```julia
render_page(embedding; request = req) do page
    head = head_content(page)
    body = app_html(page, app_a()) * app_html(page, app_b())
    my_template(; head, body, page_id = page_id(page))
end
```

Each scope creates one root connection. `app_page`/`app_page_html` always
create an independent page. Later fragment requests use
`attach_page(callback, embedding, id; request)` to reuse an existing connection;
failed or undelivered renders are cleaned up. Function arguments to rendering
helpers are **Bonito callbacks returning DOM**, not factories returning apps.

Oxygen 1.11 integrates routing and shutdown through lifecycle middleware:

```julia
using Oxygen, Bonito, Bonnie
integration = setup!(Val(:oxygen))
@get "/" req -> app_page(() -> Bonito.Slider(1:10))
serve(middleware = [integration.middleware])
# terminate() closes the integration; close(integration) is also supported.
```

With WGLMakie loaded, `figure_page`, `figure_html`, and `figure_page_html`
wrap figures as apps. Create session-owned resources in `App` callbacks and
use `own!(session, timer)` or `on_cleanup!(callback, session)`. Use Bonito's
session-aware `on`/`onany` for observable listeners.

See [the guide](docs/src/index.md), [API](docs/src/api.md), and
[examples](docs/src/examples.md) for authorization, partial updates, manual
stream routing, transport limits, and ownership. This API intentionally
replaces the earlier context/router API. HTTP 1.x is not supported. Bonito's
private embedding interfaces are bounded to the tested 5.3 minor series.

## Tests

```sh
julia --project=. -e 'using Pkg; Pkg.test()'
BONNIE_E2E=1 julia --project=. -e 'using Pkg; Pkg.test()'
julia --project=examples/wglmakie test/test_wglmakie.jl
```

Browser tests use Playwright.jl (a test-only dependency). Install its driver
and browser using the checkout's `bin/install.jl`; put that checkout under
`$TMPDIR` or another disk-backed scratch directory. Set
`BONNIE_E2E_BROWSER=firefox` to select Firefox, `BONNIE_E2E_WGLMAKIE=1` for
rendered WGLMakie coverage, and `BONNIE_E2E_ARTIFACTS` for diagnostics. Artifacts
and subprocess logs use disk-backed scratch through `TMPDIR`.
